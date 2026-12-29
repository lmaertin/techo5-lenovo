#!/bin/bash
# build-inputs-mac.sh — build Iris inputs on macOS using Docker (ARM native, no QEMU).
#
# On Apple Silicon the ARM container runs natively — much faster than QEMU on x86.
# Compilation runs in parallel; installs to the shared prefix run sequentially.
#
#   build-inputs-mac.sh [-i <inputs>]
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")" && pwd)
INPUTS=$(cd "$HERE/../../.." && pwd)/inputs

while [ $# -gt 0 ]; do
    case "$1" in
    -i) INPUTS=$2; shift 2;;
    *) echo "build-inputs-mac: unknown argument $1" >&2; exit 1;;
    esac
done

say() { echo "build-inputs-mac: $*"; }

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

IMAGE="iris-build-inputs"

command -v docker >/dev/null || { echo "build-inputs-mac: needs Docker (Docker Desktop or colima)" >&2; exit 1; }

say "building Docker image (alpine armv7, cached after first run)..."
docker build --platform linux/arm/v7 -t "$IMAGE" -f - . << 'DOCKERFILE'
FROM alpine:3.20
RUN apk add --no-cache \
    build-base cmake meson ninja pkgconf autoconf automake libtool \
    linux-headers git curl \
    openssl-dev alsa-lib-dev dbus-dev expat-dev gdbm-dev \
    glib-dev intltool gettext-dev xmltoman libcap-dev
RUN mkdir -p /out/airplay/bin /out/airplay/lib /out/ssh/bin /build
DOCKERFILE

say "starting parallel build..."
docker run --rm --platform linux/arm/v7 \
    -v "$INPUTS:/host-inputs" \
    -e SHAIRPORT_VERSION="$SHAIRPORT_VERSION" \
    -e NQPTP_VERSION="$NQPTP_VERSION" \
    -e AVAHI_VERSION="$AVAHI_VERSION" \
    -e DROPBEAR_VERSION="$DROPBEAR_VERSION" \
    -e LIBCONFIG_VERSION="$LIBCONFIG_VERSION" \
    -e LIBDAEMON_VERSION="$LIBDAEMON_VERSION" \
    -e LIBPOPT_VERSION="$LIBPOPT_VERSION" \
    -e LIBSOXR_VERSION="$LIBSOXR_VERSION" \
    -e LIBGCRYPT_VERSION="$LIBGCRYPT_VERSION" \
    -e LIBGPGERROR_VERSION="$LIBGPGERROR_VERSION" \
    "$IMAGE" /bin/sh -eux -c '
JOBS=$(nproc)
PREFIX=/usr/local
export CFLAGS="-O2"

# =====================================================================
# WAVE 1: compile all independent libraries in parallel
# =====================================================================

compile_libgpg_error() {
    echo "=== [wave1] libgpg-error ==="
    mkdir -p /build/gpgerr && cd /build/gpgerr
    curl -sL "https://gnupg.org/ftp/gcrypt/libgpg-error/libgpg-error-${LIBGPGERROR_VERSION}.tar.bz2" | tar xj
    cd "libgpg-error-${LIBGPGERROR_VERSION}"
    ./configure --prefix=$PREFIX --disable-static --enable-shared --disable-doc --disable-tests
    make -j$JOBS
}

compile_libdaemon() {
    echo "=== [wave1] libdaemon ==="
    mkdir -p /build/daemon && cd /build/daemon
    curl -sL "http://0pointer.de/lennart/projects/libdaemon/libdaemon-${LIBDAEMON_VERSION}.tar.gz" | tar xz
    cd "libdaemon-${LIBDAEMON_VERSION}"
    ./configure --prefix=$PREFIX --disable-static --enable-shared --disable-lynx --disable-examples
    make -j$JOBS
}

compile_libpopt() {
    echo "=== [wave1] libpopt ==="
    mkdir -p /build/popt && cd /build/popt
    curl -sL "http://ftp.rpm.org/popt/releases/popt-1.x/popt-${LIBPOPT_VERSION}.tar.gz" | tar xz
    cd "popt-${LIBPOPT_VERSION}"
    ./configure --prefix=$PREFIX --disable-static --enable-shared
    make -j$JOBS
}

compile_libconfig() {
    echo "=== [wave1] libconfig ==="
    mkdir -p /build/config && cd /build/config
    curl -fSL "https://github.com/hyperrealm/libconfig/archive/refs/tags/v${LIBCONFIG_VERSION}.tar.gz" | tar xz
    cd "libconfig-${LIBCONFIG_VERSION}"
    autoreconf -fi
    ./configure --prefix=$PREFIX --disable-static --enable-shared --disable-cxx --disable-doc
    make -j$JOBS
}

compile_libsoxr() {
    echo "=== [wave1] libsoxr ==="
    mkdir -p /build/soxr && cd /build/soxr
    curl -sL "https://sourceforge.net/projects/soxr/files/soxr-${LIBSOXR_VERSION}-Source.tar.xz/download" | tar xJ
    cd "soxr-${LIBSOXR_VERSION}-Source"
    cmake -B b -DCMAKE_INSTALL_PREFIX=$PREFIX -DBUILD_SHARED_LIBS=ON -DBUILD_TESTS=OFF -DWITH_OPENMP=OFF
    cmake --build b -j$JOBS
}

compile_nqptp() {
    echo "=== [wave1] nqptp ==="
    mkdir -p /build/nqptp && cd /build/nqptp
    git clone --depth 1 --branch "${NQPTP_VERSION}" https://github.com/mikebrady/nqptp.git
    cd nqptp
    autoreconf -fi
    ./configure --prefix=$PREFIX
    make -j$JOBS
}

compile_dropbear() {
    echo "=== [wave1] dropbear ==="
    mkdir -p /build/dropbear && cd /build/dropbear
    curl -sL "https://matt.ucc.asn.au/dropbear/releases/dropbear-${DROPBEAR_VERSION}.tar.bz2" | tar xj
    cd "dropbear-${DROPBEAR_VERSION}"
    ./configure --prefix=$PREFIX --disable-wtmp --disable-lastlog --disable-syslog
    sed -i "s/^#define DROPBEAR_SVR_PASSWORD_AUTH 1/#define DROPBEAR_SVR_PASSWORD_AUTH 0/" default_options.h 2>/dev/null || \
    sed -i "s/^#define ENABLE_SVR_PASSWORD_AUTH 1/#define ENABLE_SVR_PASSWORD_AUTH 0/" localoptions.h 2>/dev/null || true
    make -j$JOBS MULTI=1 PROGRAMS="dropbear dropbearkey dbclient scp"
}

mkdir -p /tmp/buildlogs
compile_libgpg_error >/tmp/buildlogs/libgpg_error.log 2>&1 &
compile_libdaemon    >/tmp/buildlogs/libdaemon.log    2>&1 &
compile_libpopt      >/tmp/buildlogs/libpopt.log      2>&1 &
compile_libconfig    >/tmp/buildlogs/libconfig.log    2>&1 &
compile_libsoxr      >/tmp/buildlogs/libsoxr.log      2>&1 &
compile_nqptp        >/tmp/buildlogs/nqptp.log        2>&1 &
compile_dropbear     >/tmp/buildlogs/dropbear.log     2>&1 &
FAIL=0
for job in $(jobs -p); do wait "$job" || FAIL=1; done
if [ "$FAIL" = 1 ]; then
    echo "=== wave 1 FAILED — logs: ==="
    for f in /tmp/buildlogs/*.log; do
        if grep -qiE "error|fatal|failed" "$f" 2>/dev/null; then
            echo "--- $(basename "$f") (last 20 lines) ---"
            tail -20 "$f"
        fi
    done
    exit 1
fi
echo "=== wave 1 compile done ==="

# Install sequentially (libtool installs to the same prefix must not race)
echo "=== installing wave 1 ==="
(cd /build/gpgerr/libgpg-error-${LIBGPGERROR_VERSION} && make install)
(cd /build/daemon/libdaemon-${LIBDAEMON_VERSION} && make install)
(cd /build/popt/popt-${LIBPOPT_VERSION} && make install)
(cd /build/config/libconfig-${LIBCONFIG_VERSION} && make install)
(cd /build/soxr/soxr-${LIBSOXR_VERSION}-Source && cmake --install b)
cp /build/nqptp/nqptp/nqptp /out/airplay/bin/techo5-nqptp
cp /build/dropbear/dropbear-${DROPBEAR_VERSION}/dropbearmulti /out/ssh/bin/dropbearmulti

export PKG_CONFIG_PATH="$PREFIX/lib/pkgconfig:${PKG_CONFIG_PATH:-}"
export LD_LIBRARY_PATH="$PREFIX/lib:${LD_LIBRARY_PATH:-}"

# =====================================================================
# WAVE 2: libgcrypt (needs libgpg-error) + avahi (needs libdaemon)
# =====================================================================

compile_libgcrypt() {
    echo "=== [wave2] libgcrypt ==="
    mkdir -p /build/gcrypt && cd /build/gcrypt
    curl -sL "https://gnupg.org/ftp/gcrypt/libgcrypt/libgcrypt-${LIBGCRYPT_VERSION}.tar.bz2" | tar xj
    cd "libgcrypt-${LIBGCRYPT_VERSION}"
    ./configure --prefix=$PREFIX --disable-static --enable-shared --disable-doc --with-libgpg-error-prefix=$PREFIX
    make -j$JOBS
}

compile_avahi() {
    echo "=== [wave2] avahi ==="
    mkdir -p /build/avahi && cd /build/avahi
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
    make -j$JOBS
}

compile_libgcrypt >/tmp/buildlogs/libgcrypt.log 2>&1 &
compile_avahi     >/tmp/buildlogs/avahi.log     2>&1 &
FAIL=0
for job in $(jobs -p); do wait "$job" || FAIL=1; done
if [ "$FAIL" = 1 ]; then
    echo "=== wave 2 FAILED — logs: ==="
    for f in /tmp/buildlogs/libgcrypt.log /tmp/buildlogs/avahi.log; do
        if grep -qiE "error|fatal|failed" "$f" 2>/dev/null; then
            echo "--- $(basename "$f") (last 20 lines) ---"
            tail -20 "$f"
        fi
    done
    exit 1
fi
echo "=== wave 2 compile done ==="

(cd /build/gcrypt/libgcrypt-${LIBGCRYPT_VERSION} && make install)
(cd /build/avahi/avahi-${AVAHI_VERSION} && make install)

# =====================================================================
# WAVE 3: shairport-sync (needs everything above)
# =====================================================================

echo "=== [wave3] shairport-sync ==="
mkdir -p /build/shairport && cd /build/shairport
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

# =====================================================================
# Collect outputs
# =====================================================================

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

echo "=== copying to host ==="
mkdir -p /host-inputs/iris/airplay/bin /host-inputs/iris/airplay/lib /host-inputs/iris/ssh/bin
cp /out/airplay/bin/* /host-inputs/iris/airplay/bin/
cp /out/airplay/lib/* /host-inputs/iris/airplay/lib/
cp /out/ssh/bin/* /host-inputs/iris/ssh/bin/

echo "=== done ==="
ls -la /out/airplay/bin/ /out/airplay/lib/ /out/ssh/bin/
'

say "done — outputs in $INPUTS/iris/"
