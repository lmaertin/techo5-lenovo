#!/bin/bash
# build-inputs.sh — build all Iris AirPlay + SSH binaries from source
#
# Produces (into airplay/bin, airplay/lib, ssh/bin):
#   techo5-shairport-sync   shairport-sync 4.3.5 with AirPlay 1+2, metadata support
#   techo5-nqptp            nqptp (PTP implementation for AirPlay 2)
#   avahi-daemon             mDNS/DNS-SD daemon
#   dropbearmulti            Dropbear SSH 2024.86 (key-only, no password auth)
#   libavahi-*.so, libdaemon, libcap, libconfig, libpopt, libsoxr, libgcrypt, libgpg-error
#
# Requirements: docker (or podman) on the host. No cross compiler needed —
# everything is built natively inside an armv7 Alpine container via QEMU user
# emulation.
#
#   build-inputs.sh [-w <workdir>]
#
# To set up QEMU binfmt (once, needs root):
#   docker run --rm --privileged multiarch/qemu-user-static --reset -p yes
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")" && pwd)
WORK=${WORK:-/tmp/iris-build-inputs}
CONTAINER_CMD=${CONTAINER_CMD:-docker}

SHAIRPORT_VERSION=4.3.5
NQPTP_VERSION=1.2.5
AVAHI_VERSION=0.8
DROPBEAR_VERSION=2024.86
LIBCONFIG_VERSION=1.7.3
LIBDAEMON_VERSION=0.14
LIBPOPT_VERSION=1.19
LIBSOXR_VERSION=0.1.3
LIBGCRYPT_VERSION=1.11.0
LIBGPGERROR_VERSION=1.51

while [ $# -gt 0 ]; do
    case "$1" in
    -w) WORK=$2; shift 2;;
    *) echo "build-inputs: unknown argument $1" >&2; exit 1;;
    esac
done

say() { echo "build-inputs: $*"; }

say "output goes to $HERE/airplay/ and $HERE/ssh/"
say "work directory: $WORK"

# Register QEMU binfmt if not already set up
if [ ! -e /proc/sys/fs/binfmt_misc/qemu-arm ]; then
    say "setting up QEMU binfmt for ARM..."
    $CONTAINER_CMD run --rm --privileged multiarch/qemu-user-static --reset -p yes
fi

rm -rf "$WORK"
mkdir -p "$WORK/out/airplay/bin" "$WORK/out/airplay/lib" "$WORK/out/ssh/bin"

cat > "$WORK/build.sh" << 'BUILDSCRIPT'
#!/bin/sh
set -eux
apk add --no-cache \
    build-base cmake meson ninja pkgconf autoconf automake libtool \
    linux-headers git curl \
    openssl-dev alsa-lib-dev dbus-dev expat-dev \
    glib-dev intltool gettext-dev xmltoman

JOBS=$(nproc)
PREFIX=/usr/local
export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
export LD_LIBRARY_PATH="$PREFIX/lib:${LD_LIBRARY_PATH:-}"
export CFLAGS="-O2"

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
./configure --prefix=$PREFIX --disable-static --enable-shared --disable-lynx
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
curl -sL "https://hyperrealm.github.io/libconfig/dist/libconfig-${LIBCONFIG_VERSION}.tar.gz" | tar xz
cd "libconfig-${LIBCONFIG_VERSION}"
./configure --prefix=$PREFIX --disable-static --enable-shared --disable-cxx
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

# --- libcap ---
echo "=== libcap ==="
apk add --no-cache libcap-dev
# use Alpine's libcap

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
# Disable password auth at compile time
sed -i 's/^#define DROPBEAR_SVR_PASSWORD_AUTH 1/#define DROPBEAR_SVR_PASSWORD_AUTH 0/' default_options.h 2>/dev/null || \
sed -i 's/^#define ENABLE_SVR_PASSWORD_AUTH 1/#define ENABLE_SVR_PASSWORD_AUTH 0/' localoptions.h 2>/dev/null || true
make -j$JOBS MULTI=1 PROGRAMS="dropbear dropbearkey dbclient scp"
cp dropbearmulti /out/ssh/bin/dropbearmulti
cd /build

# --- Collect outputs ---
echo "=== collecting ==="
strip /out/airplay/bin/* /out/ssh/bin/*

# Copy the avahi daemon
cp $PREFIX/sbin/avahi-daemon /out/airplay/bin/avahi-daemon
strip /out/airplay/bin/avahi-daemon

# Collect only the shared libs we actually need
for lib in \
    libavahi-client.so.3 libavahi-common.so.3 libavahi-core.so.7 \
    libdaemon.so.0 libconfig.so libpopt.so.0 libsoxr.so.0 \
    libgcrypt.so.20 libgpg-error.so.0; do
    # Find the actual file (may be a symlink)
    real=$(find $PREFIX/lib -name "${lib}*" -not -type d | head -1)
    if [ -n "$real" ]; then
        target=$(readlink -f "$real")
        cp "$target" "/out/airplay/lib/$(basename "$real")"
        strip "/out/airplay/lib/$(basename "$real")" 2>/dev/null || true
    fi
done
# libcap from Alpine
cp /usr/lib/libcap.so.2* /out/airplay/lib/
strip /out/airplay/lib/libcap.so.2* 2>/dev/null || true

echo "=== done ==="
ls -la /out/airplay/bin/ /out/airplay/lib/ /out/ssh/bin/
BUILDSCRIPT

chmod +x "$WORK/build.sh"

# Pass version variables into the container
say "starting ARM build container..."
$CONTAINER_CMD run --rm \
    --platform linux/arm/v7 \
    -v "$WORK:/build" \
    -v "$WORK/out:/out" \
    -e "LIBGPGERROR_VERSION=$LIBGPGERROR_VERSION" \
    -e "LIBGCRYPT_VERSION=$LIBGCRYPT_VERSION" \
    -e "LIBDAEMON_VERSION=$LIBDAEMON_VERSION" \
    -e "LIBPOPT_VERSION=$LIBPOPT_VERSION" \
    -e "LIBCONFIG_VERSION=$LIBCONFIG_VERSION" \
    -e "LIBSOXR_VERSION=$LIBSOXR_VERSION" \
    -e "AVAHI_VERSION=$AVAHI_VERSION" \
    -e "NQPTP_VERSION=$NQPTP_VERSION" \
    -e "SHAIRPORT_VERSION=$SHAIRPORT_VERSION" \
    -e "DROPBEAR_VERSION=$DROPBEAR_VERSION" \
    alpine:3.20 /bin/sh /build/build.sh

say "copying outputs..."
# Install built binaries
install -m 755 "$WORK/out/airplay/bin/techo5-shairport-sync" "$HERE/airplay/bin/techo5-shairport-sync"
install -m 755 "$WORK/out/airplay/bin/techo5-nqptp"          "$HERE/airplay/bin/techo5-nqptp"
install -m 755 "$WORK/out/airplay/bin/avahi-daemon"           "$HERE/airplay/bin/avahi-daemon"
install -m 755 "$WORK/out/ssh/bin/dropbearmulti"              "$HERE/ssh/bin/dropbearmulti"

# Install libs
rm -f "$HERE/airplay/lib/"*.so*
for lib in "$WORK/out/airplay/lib/"*.so*; do
    install -m 644 "$lib" "$HERE/airplay/lib/$(basename "$lib")"
done

say "checksums:"
(cd "$HERE" && sha256sum airplay/bin/* airplay/lib/* ssh/bin/*)
say "done"
