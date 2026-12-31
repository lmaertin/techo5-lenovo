#!/bin/bash
# deploy.sh — update echod, wake word models, AirPlay, Bluetooth, watchdog and init script on an Iris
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
# The Echo Dot's program would start on the clock too, and drive none of it.
grep -a -q 'Lenovo Smart Clock Essential (iris)' "$BINARY" || die "$BINARY is not the Iris's echod"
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
# Lenovo's own name for it. The device tree only has the name of Amlogic's reference board.
MODEL=$(dev "sed -n 's/^ro.product.device=//p' /rom/etc/build.prop 2>/dev/null; true") || die "the clock does not answer"
[ "$MODEL" = ClockIris ] || die "this is not a Smart Clock Essential with Alexa (iris): ${MODEL:-unknown device}"
dev "[ -x /rom/etc/init.d/S99techo5 ]" || die "techo5 is not installed on this clock yet: run install-iris.sh"

# --- What differs ---
# One line a file: where it is here, its mode, where it goes.
while read -r mode from to; do
    case "$mode" in ''|'#'*) continue;; esac
    case "$from" in
        ssh/*) continue;; # this may run over it
        echod) echo "$BINARY|$mode|$to"; continue;;
        ./*) from=$SCRIPT_DIR/${from#./};;
        *) from=$INPUTS/$from;;
    esac
    case "$from" in
        */\*) for f in "${from%/\*}"/*; do [ ! -f "$f" ] || echo "$f|$mode|$to$(basename "$f")"; done;;
        # As far as they are built (build-inputs.sh, build-inputs-mac.sh).
        *) [ ! -f "$from" ] || echo "$from|$mode|$to$(basename "$from")";;
    esac
done <"$SCRIPT_DIR/files" >"$WORK/files"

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

# --- Send ---
# A directory only root can write to: what is in it will run as root.
STAGE=$(dev "umask 077; mktemp -d /tmp/techo5-deploy.XXXXXX" | tr -d '\n') || die "no room in the clock's memory"
while IFS='|' read -r i from to <&3; do
    echo "--- Sending $to ($(du -h "$from" | cut -f1 | tr -d ' '))"
    put "$from" "$STAGE/$i" || die "the connection was lost. Nothing was changed on the clock"
done 3<"$WORK/send"
put "$WORK/manifest" "$STAGE/manifest" && put "$SCRIPT_DIR/swap.sh" "$STAGE/swap.sh" ||
    die "the connection was lost. Nothing was changed on the clock"

echo "--- Installing (echod restarts, music stops for a moment)"
dir=$STAGE
STAGE= # from here on it is the clock's
# In a session of its own, which outlives this connection. Not back before it has that (its log is there): with
# the command, the clock's adbd ends all it left running.
dev "setsid sh $dir/swap.sh >/dev/null 2>&1 </dev/null &
for i in 1 2 3 4 5 6 7 8 9 10; do [ -e $dir/log ] && break; sleep 1; done" >/dev/null || true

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
    busy) die "another update or install is still running on the clock. Wait a minute, and run this again" ;;
    "went back") die "the new version does not run. The clock is back on the old one" ;;
    *) die "$result" ;;
esac
