#!/bin/bash
# build-inputs.sh — build Iris AirPlay + SSH binaries from source into inputs/iris/
#
# Produces (into inputs/iris/):
#   airplay/bin/techo5-shairport-sync   shairport-sync 4.3.5 with AirPlay 1+2, metadata
#   airplay/bin/techo5-nqptp            nqptp 1.2.5 (PTP for AirPlay 2)
#   airplay/bin/avahi-daemon            mDNS/DNS-SD daemon
#   ssh/bin/dropbearmulti               Dropbear 2024.86 (key-only, no password auth)
#   airplay/lib/*.so                    shared libraries for the above
#
# Built inside Alpine's armv7 base under qemu-user and a user namespace —
# same approach as sparrow's build-inputs.sh. No Docker needed.
#
# Requirements:
#   qemu-user-static + binfmt for arm (once: sudo pacman -S qemu-user-static-binfmt)
#   git, curl
#
#   build-inputs.sh [-i <inputs>] [-w <workdir>]
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")" && pwd)
INPUTS=$(cd "$HERE/../../.." && pwd)/inputs
WORK=${WORK:-$HOME/iris-build-inputs}
ALPINE_MIRROR="https://dl-cdn.alpinelinux.org/alpine/v3.20"
ALPINE_MINI="alpine-minirootfs-3.20.10-armv7.tar.gz"

SHAIRPORT_VERSION=4.3.5
NQPTP_VERSION=1.2.9
AVAHI_VERSION=0.8
DROPBEAR_VERSION=2024.86
LIBCONFIG_VERSION=1.7.3
LIBDAEMON_VERSION=0.14
LIBPOPT_VERSION=1.19
LIBSOXR_VERSION=0.1.3
LIBGCRYPT_VERSION=1.11.0
LIBGPGERROR_VERSION=1.51

INNER=
while [ $# -gt 0 ]; do
    case "$1" in
    -i) INPUTS=$2; shift 2;;
    -w) WORK=$2; shift 2;;
    --inner) INNER=1; shift;;
    *) echo "build-inputs: unknown argument $1" >&2; exit 1;;
    esac
done
say() { echo "build-inputs: $*"; }

if [ -z "$INNER" ]; then
    [ -e /proc/sys/fs/binfmt_misc/qemu-arm ] || {
        echo "build-inputs: no qemu-arm binfmt registered." >&2
        echo "  Arch:   sudo pacman -S qemu-user-static-binfmt && sudo systemctl restart systemd-binfmt" >&2
        echo "  Debian: sudo apt install qemu-user-static binfmt-support" >&2
        exit 1
    }
    command -v git >/dev/null || { echo "build-inputs: needs git" >&2; exit 1; }
    command -v curl >/dev/null || { echo "build-inputs: needs curl" >&2; exit 1; }

    rm -rf "$WORK"
    mkdir -p "$WORK"

    # Download Alpine minirootfs if not cached
    MINI="$WORK/$ALPINE_MINI"
    CACHED=$(ls "$INPUTS"/alpine-minirootfs-*-armv7.tar.gz 2>/dev/null | head -1) || true
    if [ -n "$CACHED" ]; then
        MINI="$CACHED"
        say "using cached $MINI"
    else
        say "downloading Alpine minirootfs..."
        curl -fSL "$ALPINE_MIRROR/releases/armv7/$ALPINE_MINI" -o "$MINI"
    fi

    # Download apk.static if not available
    APK=${APK:-}
    if [ -z "$APK" ]; then
        for p in "$HOME/apk/apk.static" /usr/lib/apk/apk.static; do
            [ -x "$p" ] && APK="$p" && break
        done
    fi
    if [ -z "$APK" ]; then
        say "downloading apk.static..."
        APK="$WORK/apk.static"
        curl -fSL "$ALPINE_MIRROR/main/x86_64/apk-tools-static-2.14.15-r0.apk" -o "$WORK/apk-static.apk"
        (cd "$WORK" && tar xzf apk-static.apk sbin/apk.static)
        mv "$WORK/sbin/apk.static" "$APK"
        chmod +x "$APK"
    fi
    say "apk: $APK"

    export MINI APK
    map=--map-auto; command -v newuidmap >/dev/null || map=
    exec unshare -Ur $map bash "$0" --inner -i "$INPUTS" -w "$WORK"
fi

# --- Inner (inside user namespace) ---
R=$WORK/root
mkdir -p "$R"
tar -xzf "$MINI" -C "$R"
cp /etc/resolv.conf "$R/etc/resolv.conf"

say "installing build tools in chroot..."
"$APK" --root "$R" --arch armv7 --no-cache add \
    build-base cmake meson ninja pkgconf autoconf automake libtool \
    linux-headers git curl \
    openssl-dev alsa-lib-dev dbus-dev expat-dev gdbm-dev \
    glib-dev intltool gettext-dev xmltoman libcap-dev >/dev/null

mkdir -p "$R/out/airplay/bin" "$R/out/airplay/lib" "$R/out/ssh/bin"

cat > "$R/build.sh" << 'BUILDSCRIPT'
#!/bin/sh
set -eux
JOBS=$(nproc)
PREFIX=/usr/local
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
export LD_LIBRARY_PATH="$PREFIX/lib:${LD_LIBRARY_PATH:-}"
export CFLAGS="-O2"

mkdir -p /build
cd /build

# --- libgpg-error ---
echo "=== libgpg-error ==="
curl -sL "https://gnupg.org/ftp/gcrypt/libgpg-error/libgpg-error-${LIBGPGERROR_VERSION}.tar.bz2" | tar xj
cd "libgpg-error-${LIBGPGERROR_VERSION}"
./configure --prefix=$PREFIX --disable-static --enable-shared --disable-doc --disable-tests
make -j$JOBS && make install
cd /build

# --- libgcrypt ---
echo "=== libgcrypt ==="
curl -sL "https://gnupg.org/ftp/gcrypt/libgcrypt/libgcrypt-${LIBGCRYPT_VERSION}.tar.bz2" | tar xj
cd "libgcrypt-${LIBGCRYPT_VERSION}"
./configure --prefix=$PREFIX --disable-static --enable-shared --disable-doc --with-libgpg-error-prefix=$PREFIX
make -j$JOBS && make install
cd /build

# --- libdaemon ---
echo "=== libdaemon ==="
curl -sL "http://0pointer.de/lennart/projects/libdaemon/libdaemon-${LIBDAEMON_VERSION}.tar.gz" | tar xz
cd "libdaemon-${LIBDAEMON_VERSION}"
./configure --prefix=$PREFIX --disable-static --enable-shared --disable-lynx --disable-examples
make -j$JOBS && make install
cd /build

# --- libpopt ---
echo "=== libpopt ==="
curl -sL "http://ftp.rpm.org/popt/releases/popt-1.x/popt-${LIBPOPT_VERSION}.tar.gz" | tar xz
cd "popt-${LIBPOPT_VERSION}"
./configure --prefix=$PREFIX --disable-static --enable-shared
make -j$JOBS && make install
cd /build

# --- libconfig ---
echo "=== libconfig ==="
curl -fSL "https://github.com/hyperrealm/libconfig/archive/refs/tags/v${LIBCONFIG_VERSION}.tar.gz" | tar xz
cd "libconfig-${LIBCONFIG_VERSION}"
autoreconf -fi
./configure --prefix=$PREFIX --disable-static --enable-shared --disable-cxx --disable-doc
make -j$JOBS && make install
cd /build

# --- libsoxr ---
echo "=== libsoxr ==="
curl -sL "https://sourceforge.net/projects/soxr/files/soxr-${LIBSOXR_VERSION}-Source.tar.xz/download" | tar xJ
cd "soxr-${LIBSOXR_VERSION}-Source"
cmake -B build -DCMAKE_INSTALL_PREFIX=$PREFIX -DBUILD_SHARED_LIBS=ON -DBUILD_TESTS=OFF -DWITH_OPENMP=OFF
cmake --build build -j$JOBS
cmake --install build
cd /build

# --- Avahi ---
echo "=== avahi ==="
curl -sL "https://github.com/avahi/avahi/releases/download/v${AVAHI_VERSION}/avahi-${AVAHI_VERSION}.tar.gz" | tar xz
cd "avahi-${AVAHI_VERSION}"
./configure --prefix=$PREFIX \
    --disable-static --enable-shared \
    --disable-qt3 --disable-qt4 --disable-qt5 \
    --disable-gtk --disable-gtk3 \
    --disable-mono --disable-monodoc \
    --disable-python --disable-pygobject \
    --disable-manpages --disable-xmltoman \
    --enable-dbus --enable-libdaemon \
    --with-distro=none \
    --disable-libevent \
    --with-xml=expat \
    --sysconfdir=/etc \
    --localstatedir=/var
make -j$JOBS && make install
cd /build

# --- nqptp ---
echo "=== nqptp ==="
git clone --depth 1 --branch "${NQPTP_VERSION}" https://github.com/mikebrady/nqptp.git
cd nqptp
autoreconf -fi
./configure --prefix=$PREFIX
make -j$JOBS
cp nqptp /out/airplay/bin/techo5-nqptp
cd /build

# --- shairport-sync ---
echo "=== shairport-sync ==="
git clone --depth 1 --branch "${SHAIRPORT_VERSION}" https://github.com/mikebrady/shairport-sync.git
cd shairport-sync
autoreconf -fi
./configure --prefix=$PREFIX \
    --with-avahi --with-ssl=openssl --with-soxr --with-metadata \
    --with-alsa --with-dbus-interface --with-airplay-2 \
    --with-libdaemon-prefix=$PREFIX \
    PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig"
make -j$JOBS
cp shairport-sync /out/airplay/bin/techo5-shairport-sync
cd /build

# --- Dropbear ---
echo "=== dropbear ==="
curl -sL "https://matt.ucc.asn.au/dropbear/releases/dropbear-${DROPBEAR_VERSION}.tar.bz2" | tar xj
cd "dropbear-${DROPBEAR_VERSION}"
./configure --prefix=$PREFIX --disable-wtmp --disable-lastlog --disable-syslog
sed -i 's/^#define DROPBEAR_SVR_PASSWORD_AUTH 1/#define DROPBEAR_SVR_PASSWORD_AUTH 0/' default_options.h 2>/dev/null || \
sed -i 's/^#define ENABLE_SVR_PASSWORD_AUTH 1/#define ENABLE_SVR_PASSWORD_AUTH 0/' localoptions.h 2>/dev/null || true
make -j$JOBS MULTI=1 PROGRAMS="dropbear dropbearkey dbclient scp"
cp dropbearmulti /out/ssh/bin/dropbearmulti
cd /build

# --- Collect outputs ---
echo "=== collecting ==="
strip /out/airplay/bin/* /out/ssh/bin/*

cp $PREFIX/sbin/avahi-daemon /out/airplay/bin/avahi-daemon
strip /out/airplay/bin/avahi-daemon

for lib in \
    libavahi-client.so.3 libavahi-common.so.3 libavahi-core.so.7 \
    libdaemon.so.0 libconfig.so libpopt.so.0 libsoxr.so.0 \
    libgcrypt.so.20 libgpg-error.so.0; do
    real=$(find $PREFIX/lib -name "${lib}*" -not -type d | head -1)
    if [ -n "$real" ]; then
        target=$(readlink -f "$real")
        cp "$target" "/out/airplay/lib/$(basename "$real")"
        strip "/out/airplay/lib/$(basename "$real")" 2>/dev/null || true
    fi
done
cp /usr/lib/libcap.so.2* /out/airplay/lib/
strip /out/airplay/lib/libcap.so.2* 2>/dev/null || true

echo "=== done ==="
ls -la /out/airplay/bin/ /out/airplay/lib/ /out/ssh/bin/
BUILDSCRIPT

chmod +x "$R/build.sh"

say "starting ARM build in chroot (this takes a while)..."
chroot "$R" /bin/sh -c "
    export LIBGPGERROR_VERSION=$LIBGPGERROR_VERSION
    export LIBGCRYPT_VERSION=$LIBGCRYPT_VERSION
    export LIBDAEMON_VERSION=$LIBDAEMON_VERSION
    export LIBPOPT_VERSION=$LIBPOPT_VERSION
    export LIBCONFIG_VERSION=$LIBCONFIG_VERSION
    export LIBSOXR_VERSION=$LIBSOXR_VERSION
    export AVAHI_VERSION=$AVAHI_VERSION
    export NQPTP_VERSION=$NQPTP_VERSION
    export SHAIRPORT_VERSION=$SHAIRPORT_VERSION
    export DROPBEAR_VERSION=$DROPBEAR_VERSION
    /bin/sh /build.sh
"

OUT="$INPUTS/iris"
say "copying outputs..."
mkdir -p "$OUT/airplay/bin" "$OUT/airplay/lib" "$OUT/ssh/bin"
install -m 755 "$R/out/airplay/bin/techo5-shairport-sync" "$OUT/airplay/bin/techo5-shairport-sync"
install -m 755 "$R/out/airplay/bin/techo5-nqptp"          "$OUT/airplay/bin/techo5-nqptp"
install -m 755 "$R/out/airplay/bin/avahi-daemon"           "$OUT/airplay/bin/avahi-daemon"
install -m 755 "$R/out/ssh/bin/dropbearmulti"              "$OUT/ssh/bin/dropbearmulti"

rm -f "$OUT/airplay/lib/"*.so*
for lib in "$R/out/airplay/lib/"*.so*; do
    install -m 644 "$lib" "$OUT/airplay/lib/$(basename "$lib")"
done

say "checksums:"
(cd "$OUT" && sha256sum airplay/bin/* airplay/lib/* ssh/bin/*)
say "done — run install-iris.sh to deploy"
