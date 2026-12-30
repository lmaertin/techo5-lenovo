#!/bin/bash
# deploy.sh — update echod, wake word models, tuning, AirPlay, Bluetooth, watchdog and init script on an Iris
# (Lenovo Smart Clock Essential) that install-iris.sh has set up. Not SSH itself, which this may run over.
#
#   ./deploy.sh [path-to-echod]                            over USB (adb)
#   HOST=<the clock's address> ./deploy.sh [path-to-echod] over SSH
#
# The default echod is inputs/iris/echod, from build-echod.sh. Only files that differ are sent.
#
# Environment: HOST (the clock; without it, adb), KEY (the SSH key the clock accepts; default TECHO5_SSH_KEY,
# else ~/.ssh/id_ed25519). SSH has to be on, and the key on the clock: docs/install-iris.md.
#
# The files go to the clock's memory first. The clock then checks and swaps them by itself, so a connection
# lost on the way leaves it with either the old version or the new one. If the new echod does not stay up,
# the clock goes back to the old files: echod also runs SSH, and there would be no other way in but USB.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INPUTS="$SCRIPT_DIR/../../../inputs/iris"
BINARY="${1:-$INPUTS/echod}"
HOST=${HOST:-}
KEY=${KEY:-${TECHO5_SSH_KEY:-$HOME/.ssh/id_ed25519}}

die() { echo "deploy: $*" >&2; exit 1; }

[ -f "$BINARY" ] || die "no echod at $BINARY. Build it first: $SCRIPT_DIR/build-echod.sh"
[ -f "$INPUTS/models/alexa.tflite" ] || die "no wake word models in $INPUTS/models. Fetch them first: $SCRIPT_DIR/build-echod.sh"

WORK=$(mktemp -d /tmp/t5.XXXXXX)
STAGE=
cleanup() {
    [ -z "$STAGE" ] || dev "rm -rf $STAGE" >/dev/null 2>&1 || true
    [ -z "$HOST" ] || "${SSH[@]}" -O exit >/dev/null 2>&1 || true
    rm -rf "$WORK"
}

# remote runs a command line on the clock, put copies a file there.
if [ -n "$HOST" ]; then
    # One connection for all of it, so that a passphrase is asked for once.
    SSH=(ssh -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=3
         -o ControlMaster=auto -o ControlPersist=60 -o "ControlPath=$WORK/ssh")
    [ ! -f "$KEY" ] || SSH+=(-i "$KEY")
    SSH+=("root@$HOST")
    remote() { "${SSH[@]}" "$1" </dev/null; }
    put() { "${SSH[@]}" "cat > '$2'" <"$1"; }
    WHERE="$HOST over SSH"
else
    command -v adb >/dev/null || die "adb is not installed. Over SSH: HOST=<the clock's address> $0"
    remote() { adb shell "$1" </dev/null; }
    put() { adb push "$1" "$2" >/dev/null; }
    WHERE="USB"
fi
trap cleanup EXIT

# dev is remote with the command's own exit status, which the clock's adbd does not pass on. No status at all
# (no connection) is a failure too.
dev() {
    local out
    out=$(remote "( $1 ); echo techo5-status=\$?" | tr -d '\r') || true
    printf '%s' "${out%techo5-status=*}"
    [ "${out##*techo5-status=}" = 0 ]
}

sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }

echo "--- Connecting to the clock ($WHERE)"
if [ -n "$HOST" ]; then
    # Not through dev: ssh may have to ask about the host key or for a passphrase, and says why it fails.
    "${SSH[@]}" true || die "no SSH connection to $HOST. Is SSH on, and your key on the clock? See docs/install-iris.md"
fi
BOARD=$(dev "tr -d '\\000' < /proc/device-tree/amlogic-dt-id") || die "the clock does not answer"
case "$BOARD" in
    axg_s420*) ;;
    *) die "this is not an Iris: ${BOARD:-unknown board}" ;;
esac
dev "[ -x /rom/etc/init.d/S99techo5 ]" || die "techo5 is not installed on this clock yet: run install-iris.sh"

# --- What differs ---
# One line a file: where it is here, its mode, where it goes.
{
    echo "$BINARY|755|/rom/echod"
    echo "$SCRIPT_DIR/overlay/tuning/EQ_100.cfg|644|/rom/tuning/EQ_100.cfg"
    echo "$SCRIPT_DIR/overlay/tuning/MBCL.cfg|644|/rom/tuning/MBCL.cfg"
    for f in "$INPUTS"/models/*; do
        echo "$f|644|/rom/usr/share/techo5/models/$(basename "$f")"
    done
    # As far as they are built (build-inputs.sh, build-inputs-mac.sh).
    for f in avahi-daemon:/rom/usr/sbin techo5-shairport-sync:/rom/usr/local/bin techo5-nqptp:/rom/usr/local/bin; do
        [ ! -f "$INPUTS/airplay/bin/${f%%:*}" ] || echo "$INPUTS/airplay/bin/${f%%:*}|755|${f#*:}/${f%%:*}"
    done
    if [ -f "$INPUTS/bluetooth/bluealsa" ]; then
        for f in "$INPUTS"/bluetooth/*; do
            echo "$f|755|/rom/usr/lib/techo5-bt/$(basename "$f")"
        done
        echo "$SCRIPT_DIR/overlay/etc/bluealsa-dbus.conf|644|/rom/etc/bluealsa-dbus.conf"
        echo "$SCRIPT_DIR/overlay/etc/bluetooth-main.conf|644|/rom/etc/bluetooth-main.conf"
    fi
    echo "$SCRIPT_DIR/watchdog.sh|755|/rom/watchdog.sh"
    echo "$SCRIPT_DIR/S99techo5|755|/rom/etc/init.d/S99techo5"
} >"$WORK/files"

dev "sha256sum $(cut -d'|' -f3 "$WORK/files" | tr '\n' ' ') 2>/dev/null; true" >"$WORK/there" || die "the connection was lost"
: >"$WORK/manifest"
: >"$WORK/send"
n=0
while IFS='|' read -r from mode to; do
    sum=$(sha "$from")
    if grep -q "^$sum  *$to\$" "$WORK/there"; then continue; fi
    n=$((n + 1))
    echo "$n $sum $mode $to" >>"$WORK/manifest"
    echo "$n|$from|$to" >>"$WORK/send"
done <"$WORK/files"
if [ "$n" = 0 ]; then
    echo "--- The clock is up to date, nothing to do"
    exit 0
fi

# --- The clock's part ---
cat >"$WORK/install.sh" <<'EOF'
#!/bin/sh
# Runs on the clock, in the directory with the files (deploy.sh): manifest has a line for each, its number
# here, checksum, mode and target.
cd "${0%/*}" || exit 1
exec >log 2>&1 </dev/null
umask 022
NEW=/rom/.techo5-new
OLD=/rom/.techo5-old
INIT=/rom/etc/init.d/S99techo5

rom_ro() {
    sync
    # / is an overlay over /rom, and keeps the files replaced there: /rom would stay writable, and the old
    # init script would run.
    # Refused while a program still has a replaced file open.
    for i in 1 2 3 4 5 6 7 8 9 10; do
        echo 2 > /proc/sys/vm/drop_caches
        mount -o remount,ro /rom && return
        sleep 1
    done
    echo "/rom is still writable, until the next reboot"
}
finish() {
    echo "$1" > result.new
    mv result.new result
    exit
}
good() { [ "$(sha256sum < "$1" | cut -d' ' -f1)" = "$2" ]; }
# Up, and still the same process a while later.
echod_up() {
    sleep 3
    pid=$(pidof echod) || return 1
    sleep 7
    [ "$(pidof echod)" = "$pid" ]
}

while read -r n sum mode to; do
    good "$n" "$sum" || { echo "$to arrived damaged"; finish "nothing changed"; }
done < manifest

mount -o remount,rw /rom || { echo "/rom cannot be written"; finish "nothing changed"; }
rm -rf $NEW $OLD
mkdir -p $NEW $OLD
while read -r n sum mode to; do
    # Read back, for a full or failing flash.
    if ! { cp "$n" $NEW/"$n" && chmod "$mode" $NEW/"$n" && good $NEW/"$n" "$sum"; }; then
        echo "$to could not be written"
        rm -rf $NEW $OLD
        rom_ro
        finish "nothing changed"
    fi
done < manifest
sync

$INIT stop
# An init script from before it did so itself leaves these running, with the script open.
for pid in $(ps | grep -E "S99techo5 (keep-alexa-off|sync-ntp)" | grep -v grep | awk '{print $1}'); do
    kill "$pid"
done
killall -q avahi-daemon techo5-shairport-sync techo5-nqptp
while read -r n sum mode to; do
    mkdir -p "${to%/*}"
    [ ! -e "$to" ] || ln "$to" $OLD/"$n"
    mv -f $NEW/"$n" "$to"
done < manifest
rom_ro
$INIT start

if echod_up; then
    r=updated
else
    echo "the new echod does not stay up"
    $INIT stop
    mount -o remount,rw /rom
    while read -r n sum mode to; do
        if [ -e $OLD/"$n" ]; then mv -f $OLD/"$n" "$to"; else rm -f "$to"; fi
    done < manifest
    rom_ro
    $INIT start
    if echod_up; then r="went back"; else r="echod is down"; fi
fi
mount -o remount,rw /rom && rm -rf $NEW $OLD
rom_ro
finish "$r"
EOF

# --- Send ---
# A directory only root can write to: what is in it will run as root.
STAGE=$(dev "umask 077; mktemp -d /tmp/techo5-deploy.XXXXXX" | tr -d '\n') || die "no room in the clock's memory"
while IFS='|' read -r i from to <&3; do
    echo "--- Sending $to ($(du -h "$from" | cut -f1 | tr -d ' '))"
    put "$from" "$STAGE/$i" || die "the connection was lost. Nothing was changed on the clock"
done 3<"$WORK/send"
put "$WORK/manifest" "$STAGE/manifest" && put "$WORK/install.sh" "$STAGE/install.sh" ||
    die "the connection was lost. Nothing was changed on the clock"

echo "--- Installing (echod restarts, music stops for a moment)"
dir=$STAGE
STAGE= # from here on it is the clock's
# In a session of its own, which outlives this connection.
dev "setsid sh $dir/install.sh >/dev/null 2>&1 </dev/null &" >/dev/null || true

result=
for _ in $(seq 1 60); do
    sleep 2
    result=$(dev "cat $dir/result 2>/dev/null" 2>/dev/null | tr -d '\n') && [ -n "$result" ] && break
    result=
done
[ -n "$result" ] || die "no answer from the clock. It goes on by itself: run this again in a minute, to see whether it is up to date"
if [ "$result" != updated ] || dev "grep -q 'still writable' $dir/log"; then dev "cat $dir/log" >&2 || true; fi
STAGE=$dir

case "$result" in
    updated) echo "--- Updated, echod running (PID $(dev "pidof echod" | tr -d '\n'))" ;;
    "went back") die "the new version does not run. The clock is back on the old one" ;;
    *) die "$result" ;;
esac
