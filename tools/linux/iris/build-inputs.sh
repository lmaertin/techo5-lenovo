#!/bin/bash
# build-inputs.sh — build echod and the Iris AirPlay + SSH binaries from source into inputs/iris/
#
# Produces (into inputs/iris/):
#   echod                               TECHO5's program, for the Iris (build-echod.sh)
#   models/                             the wake words it can listen for (fetch-models.py)
#   airplay/bin/techo5-shairport-sync   shairport-sync with AirPlay 2, metadata
#   airplay/bin/techo5-nqptp            nqptp (PTP for AirPlay 2)
#   airplay/bin/avahi-daemon            mDNS/DNS-SD daemon
#   ssh/bin/dropbearmulti               Dropbear (key-only, no password auth)
#   bluetooth/                          bluetoothd and bluealsa, with their libraries
#
# All but the last are static. The recipe of all but echod, with the versions, is build-inputs-alpine.sh, which
# build-inputs-mac.sh runs too. Here it runs inside Alpine's armv7 base under qemu-user and a user namespace — same approach as
# sparrow's build-inputs.sh.
#
# Requirements:
#   qemu-user-static + binfmt for arm (once: sudo pacman -S qemu-user-static-binfmt)
#   git, curl; go for echod (or Docker)
#
#   build-inputs.sh [-i <inputs>] [-w <workdir>]
set -euo pipefail
umask 022

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../../.." && pwd)
INPUTS=$REPO/inputs
WORK=${WORK:-$HOME/iris-build-inputs}
ALPINE_MIRROR="https://dl-cdn.alpinelinux.org/alpine/v3.20"
ALPINE_MINI="alpine-minirootfs-3.20.10-armv7.tar.gz"
ALPINE_MINI_SHA256=bb903f7e47b4991c91ebf5677bc8f66df5d8e8c24a9c093ba072222243c83b75
APK_STATIC="apk-tools-static-2.14.15-r0.apk"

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
die() { echo "build-inputs: $*" >&2; exit 1; }
# check FILE SHA256
check() { echo "$2  $1" | sha256sum -c --status - || die "$1 is not the file this script was written for (sha256)"; }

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
    mkdir -p "$WORK" "$INPUTS/iris"

    bash "$HERE/build-echod.sh" -i "$INPUTS"

    # techo5's patches for shairport-sync and nqptp
    TREE=$(bash "$REPO/tools/techo5-tree.sh")
    mkdir "$WORK/patches"
    cp "$TREE"/tools/linux/{shairport-sync,nqptp}-*.patch "$WORK/patches/"

    # Download Alpine minirootfs if not cached. Only this version: inputs/ may hold a newer one, for the other
    # devices, and build-inputs-mac.sh builds with Alpine 3.20 too.
    MINI="$INPUTS/$ALPINE_MINI"
    if [ -f "$MINI" ]; then
        say "using cached $MINI"
    else
        say "downloading Alpine minirootfs..."
        MINI="$WORK/$ALPINE_MINI"
        curl -fSL "$ALPINE_MIRROR/releases/armv7/$ALPINE_MINI" -o "$MINI"
    fi
    check "$MINI" "$ALPINE_MINI_SHA256"

    # Download apk.static if not available
    APK=${APK:-}
    if [ -z "$APK" ]; then
        for p in "$HOME/apk/apk.static" /usr/lib/apk/apk.static; do
            [ -x "$p" ] && APK="$p" && break
        done
    fi
    if [ -z "$APK" ]; then
        case "$(uname -m)" in
        x86_64) sum=887f790e36cfcd501117feaa9553767eca702e41c7863fb0a931349b1fc8944e;;
        aarch64) sum=ea3a5325382c1862c2f5630f45540f6ec57b3eb1fdf09a15c3c094372f55e557;;
        *) die "no apk.static known for $(uname -m): set APK to one";;
        esac
        say "downloading apk.static..."
        APK="$WORK/apk.static"
        curl -fSL "$ALPINE_MIRROR/main/$(uname -m)/$APK_STATIC" -o "$WORK/apk-static.apk"
        check "$WORK/apk-static.apk" "$sum"
        (cd "$WORK" && tar xzf apk-static.apk sbin/apk.static)
        mv "$WORK/sbin/apk.static" "$APK"
        chmod +x "$APK"
    fi
    say "apk: $APK"

    export MINI APK
    map=--map-auto; command -v newuidmap >/dev/null || map=
    exec unshare -Urm $map bash "$0" --inner -i "$INPUTS" -w "$WORK"
fi

# --- Inner (inside user and mount namespace) ---
R=$WORK/root
mkdir -p "$R"
tar -xzf "$MINI" -C "$R"
cp /etc/resolv.conf "$R/etc/resolv.conf"
# The minirootfs has an empty /dev, and without these /dev/null would be a file that fills up. They are
# mounted in this namespace only, and gone with it.
mount --rbind /dev "$R/dev"
mount --rbind /proc "$R/proc"

say "installing build tools in chroot..."
# shellcheck disable=SC2046 # a list of packages
"$APK" --root "$R" --arch armv7 --no-cache add $(sh "$HERE/build-inputs-alpine.sh" packages) >/dev/null

cp "$HERE/build-inputs-alpine.sh" "$R/recipe.sh"
cp -r "$WORK/patches" "$R/patches"

say "starting ARM build in chroot (this takes a while)..."
chroot "$R" /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME=/root /bin/sh /recipe.sh build /patches /out

OUT="$INPUTS/iris"
say "copying outputs..."
for f in airplay/bin/techo5-shairport-sync airplay/bin/techo5-nqptp airplay/bin/avahi-daemon \
         ssh/bin/dropbearmulti; do
    install -D -m 755 "$R/out/$f" "$OUT/$f"
done
rm -rf "$OUT/bluetooth"
cp -R "$R/out/bluetooth" "$OUT/bluetooth"
install -m 644 "$R/out/SHA256SUMS.programs" "$OUT/SHA256SUMS.programs"
# An earlier version of this script put musl libraries here, and the installers push whatever there is.
rm -f "$OUT/airplay/lib/"*.so*

say "done — run install-iris.sh to deploy"
