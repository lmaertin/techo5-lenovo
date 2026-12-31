#!/bin/sh
# build-inputs-alpine.sh — the recipe for the Iris AirPlay + SSH binaries. Runs inside Alpine armv7; not
# called by hand: build-inputs.sh (Linux, chroot) and build-inputs-mac.sh (macOS, Docker) both run it, so
# there is one recipe.
#
#   build-inputs-alpine.sh packages              print the Alpine packages the build needs
#   build-inputs-alpine.sh build PATCHES OUT     build, and put airplay/bin, ssh/bin and bluetooth into OUT
#
# Everything that is built here is linked statically. The clock's own system is glibc (/lib/ld-linux-armhf.so.3) and Alpine is
# musl, so a dynamic Alpine binary does not start there, and Alpine's libraries must not get into its /usr/lib.
#
# shairport-sync and nqptp are the versions techo5 builds (tools/linux/build-shairport-sync.sh there), with its
# patches: echod gives nqptp -u and shairport-sync SPS_STDOUT_DELAY_FILE, which only the patched ones know. The
# two share memory whose layout has a version, so they only ever move on together.
#
# BlueZ and bluez-alsa are Alpine's own, as techo5 has them. The clock's (5.49 and 1.2.0) are too old: echod talks
# to bluealsa over D-Bus, which that one does not know, and a newer one needs a newer bluetoothd. Alpine has no
# static ones, so they come with their libraries, and musl's loader, in a folder of their own, BT_DIR on the clock.
set -euo pipefail

SHAIRPORT_VERSION=5.6.3
SHAIRPORT_SHA256=670f9cefdb9c2d70f7df71890e63ab0a31d08a815dd0734245d935bfd01e766e
NQPTP_VERSION=1.2.9
NQPTP_SHA256=6aa1d73b8ee760bf19378c319db0d0537a867ff961764b150e19f87d96a02210
FFMPEG_VERSION=8.1.2
FFMPEG_SHA256=464beb5e7bf0c311e68b45ae2f04e9cc2af88851abb4082231742a74d97b524c
AVAHI_VERSION=0.8
AVAHI_SHA256=060309d7a333d38d951bc27598c677af1796934dbd98e1024e7ad8de798fedda
DROPBEAR_VERSION=2024.86
DROPBEAR_SHA256=e78936dffc395f2e0db099321d6be659190966b99712b55c530dd0a1822e0a5e

PACKAGES="build-base linux-headers pkgconf autoconf automake libtool gettext-dev gettext-static intltool curl xz patch xxd
	libplist-util libplist-dev libplist-static libsodium-dev libsodium-static
	libgcrypt-dev libgcrypt-static libgpg-error-dev libgpg-error-static
	util-linux-dev util-linux-static openssl-dev openssl-libs-static zlib-dev zlib-static
	libconfig-dev libconfig-static popt-dev popt-static soxr-dev soxr-static
	avahi-dev libdaemon-dev dbus-dev expat-dev expat-static libcap-dev libcap-static
	bluez bluez-alsa patchelf"
BT_DIR=/rom/usr/lib/techo5-bt

case "${1:-}" in
packages) echo $PACKAGES; exit;;
build) PATCHES=$2 OUT=$3;;
*) echo "usage: $0 packages | build PATCHES OUT" >&2; exit 1;;
esac

B=/build
LOGS=$B/logs
FF=$B/ffmpeg-out
JOBS=$(nproc)
export CFLAGS=-O2
rm -rf "$B"
mkdir -p "$LOGS"

say() { echo "build: $*"; }

# unpack NAME URL SHA256: fetch, check and unpack a source into $B/NAME
unpack() {
	curl -fsSL --retry 3 -o "$B/$1.tar" "$2"
	echo "$3  $B/$1.tar" | sha256sum -c - || { echo "$1: not the source this script was written for" >&2; return 1; }
	mkdir -p "$B/$1"
	tar -xf "$B/$1.tar" -C "$B/$1" --strip-components=1
	cd "$B/$1"
}

# AirPlay 2 decodes with FFmpeg. Alpine has no static one, and only these parts are used.
build_ffmpeg() {
	unpack ffmpeg "https://ffmpeg.org/releases/ffmpeg-$FFMPEG_VERSION.tar.xz" "$FFMPEG_SHA256"
	./configure --prefix="$FF" --arch=arm --enable-neon \
		--disable-autodetect --disable-everything --disable-doc --disable-debug --disable-programs \
		--disable-avdevice --disable-avfilter --disable-swscale --disable-network \
		--enable-static --disable-shared --enable-pthreads \
		--enable-avcodec --enable-avformat --enable-avutil --enable-swresample \
		--enable-decoder=alac,aac
	make -j"$JOBS"
	make install
}

build_nqptp() {
	unpack nqptp "https://github.com/mikebrady/nqptp/archive/refs/tags/$NQPTP_VERSION.tar.gz" "$NQPTP_SHA256"
	patch -p1 --forward < "$PATCHES/nqptp-run-as-user.patch"
	autoreconf -fi
	./configure --prefix=/usr LDFLAGS=-static
	make -j"$JOBS"
}

build_avahi() {
	unpack avahi "https://github.com/avahi/avahi/releases/download/v$AVAHI_VERSION/avahi-$AVAHI_VERSION.tar.gz" "$AVAHI_SHA256"
	./configure --prefix=/usr --sysconfdir=/etc --localstatedir=/var \
		--enable-static --disable-shared \
		--disable-glib --disable-gobject --disable-gdbm --disable-dbm --disable-libevent \
		--disable-qt3 --disable-qt4 --disable-qt5 --disable-gtk --disable-gtk3 \
		--disable-mono --disable-monodoc --disable-python --disable-pygobject \
		--disable-manpages --disable-xmltoman --disable-autoipd \
		--enable-dbus --enable-libdaemon --with-xml=expat --with-distro=none \
		PKG_CONFIG="pkg-config --static" LIBS=-lintl
	# Only the daemon and what it is made of. -all-static is libtool's, so make is given it, not configure.
	make -j"$JOBS" -C avahi-common
	make -j"$JOBS" -C avahi-core
	make -j"$JOBS" -C avahi-daemon avahi-daemon LDFLAGS=-all-static
}

build_dropbear() {
	unpack dropbear "https://matt.ucc.asn.au/dropbear/releases/dropbear-$DROPBEAR_VERSION.tar.bz2" "$DROPBEAR_SHA256"
	# Keys only: the server's password login is not built in.
	echo '#define DROPBEAR_SVR_PASSWORD_AUTH 0' > localoptions.h
	./configure --prefix=/usr --enable-static --disable-wtmp --disable-lastlog --disable-syslog
	make -j"$JOBS" MULTI=1 PROGRAMS="dropbear dropbearkey dbclient scp"
}

build_shairport() {
	unpack shairport "https://github.com/mikebrady/shairport-sync/archive/refs/tags/$SHAIRPORT_VERSION.tar.gz" "$SHAIRPORT_SHA256"
	for p in shairport-sync-stdout-delay shairport-sync-ssrc0-fallback shairport-sync-ma-format; do
		patch -p1 --forward < "$PATCHES/$p.patch"
	done
	autoreconf -fi
	PKG_CONFIG_PATH="$FF/lib/pkgconfig" ./configure --prefix=/usr --sysconfdir=/etc \
		--with-airplay-2 --with-avahi --with-ssl=openssl --with-soxr --with-stdout --with-metadata \
		PKG_CONFIG="pkg-config --static" LDFLAGS=-static \
		LIBS="-lavahi-common -ldbus-1 -lintl -lgomp"
	make -j"$JOBS"
}

# together NAME...: build these at the same time, each into its own log; stop at any that fails
together() {
	started=
	for n in "$@"; do
		say "$n..."
		(set -x; "build_$n") > "$LOGS/$n.log" 2>&1 &
		started="$started $n:$!"
	done
	failed=
	for s in $started; do
		if wait "${s#*:}"; then say "${s%:*} ok"; else failed="$failed ${s%:*}"; fi
	done
	for n in $failed; do
		echo "=== $n FAILED, the end of its log: ===" >&2
		tail -40 "$LOGS/$n.log" >&2
	done
	[ -z "$failed" ] || exit 1
}

together ffmpeg nqptp avahi dropbear
together shairport

say "checking"
die() { echo "build: $*" >&2; exit 1; }
smi() { sed -n 's/^#define NQPTP_SHM_STRUCTURES_VERSION \([0-9]*\).*/\1/p' "$1/nqptp-shm-structures.h"; }
[ -n "$(smi $B/nqptp)" ] && [ "$(smi $B/nqptp)" = "$(smi $B/shairport)" ] ||
	die "shairport-sync wants nqptp's interface $(smi $B/shairport), nqptp has $(smi $B/nqptp)"
grep -q '^#define CONFIG_AIRPLAY_2 1' $B/shairport/config.h || die "shairport-sync was built without AirPlay 2"
grep -q '^#define CONFIG_STDOUT 1' $B/shairport/config.h || die "shairport-sync was built without its stdout backend"
nm $B/dropbear/dropbearmulti > $B/dropbear.syms
grep -q svr_auth_pubkey $B/dropbear.syms || die "cannot read dropbear's symbols"
! grep -q svr_auth_password $B/dropbear.syms || die "dropbear was built with password login"

mkdir -p "$OUT/airplay/bin" "$OUT/ssh/bin"
put() {
	! readelf -l "$1" | grep -q INTERP || die "$1 is not static"
	strip -o "$2" "$1"
	chmod 755 "$2"
}
put $B/shairport/shairport-sync "$OUT/airplay/bin/techo5-shairport-sync"
put $B/nqptp/nqptp "$OUT/airplay/bin/techo5-nqptp"
put $B/avahi/avahi-daemon/avahi-daemon "$OUT/airplay/bin/avahi-daemon"
put $B/dropbear/dropbearmulti "$OUT/ssh/bin/dropbearmulti"
# An earlier version of this build put musl libraries here, and the installers push whatever there is.
rm -f "$OUT"/airplay/lib/*.so*

say "bluetooth..."
BT=$OUT/bluetooth
rm -rf "$BT"
mkdir -p "$BT"
for b in /usr/lib/bluetooth/bluetoothd /usr/bin/bluealsa; do
	cp "$b" "$BT/"
	for lib in $(ldd "$b" | grep -oE '/[^ ]+' | sort -u); do
		cp -L "$lib" "$BT/"
	done
done
chmod 755 "$BT"/*
for f in "$BT"/*; do
	case $f in */ld-musl-*) ;; *) patchelf --set-rpath $BT_DIR "$f";; esac
done
for b in bluetoothd bluealsa; do
	patchelf --set-interpreter $BT_DIR/ld-musl-armhf.so.1 "$BT/$b"
	v=$("$BT/ld-musl-armhf.so.1" --library-path "$BT" "$BT/$b" --version) || die "$b does not start with its own libraries"
	say "$b $v"
done

say "checksums:"
# For the installer too, which checks every file against it.
(cd "$OUT" && sha256sum airplay/bin/* ssh/bin/* bluetooth/* | tee SHA256SUMS.programs)
