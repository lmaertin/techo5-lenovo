#!/bin/sh
# Runs on the clock: checks the files install-iris.py or deploy.sh sent, and puts them in place. It is in the
# directory with the files; manifest has a line for each, its number here, checksum, mode and target.
#
# It runs by itself, so a connection lost meanwhile does not stop it. Nothing on the clock changes before all
# files are checked and written out beside their targets. Each then takes its target's place in one step: after a
# power cut every file is the old one or the new one, never part of one, and a first install has no init script
# yet, so that the clock starts Lenovo's system. Installing again finishes it.
#
# The outcome is one line in result, what went wrong is in log:
#   updated          the new files are in place, and echod runs
#   nothing changed  the files on the clock are as they were
#   went back        the new echod did not stay up; the old files are back, and echod runs
#   taken off        the same on a first install: TECHO5's files are gone again
#   echod is down    the same, but the old echod does not run either
#   busy             another one is running
cd "${0%/*}" || exit 1
exec >log 2>&1 </dev/null
umask 022
NEW=/rom/.techo5-new
OLD=/rom/.techo5-old
INIT=/rom/etc/init.d/S99techo5
LOCK=/tmp/techo5-swap.pid

finish() {
    [ "$1" = busy ] || rm -f $LOCK
    echo "$1" > result.new
    mv result.new result
    exit
}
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
unchanged() {
    echo "$1"
    rm -rf $NEW $OLD
    rom_ro
    finish "nothing changed"
}
good() { [ "$(sha256sum < "$1" | cut -d' ' -f1)" = "$2" ]; }
# Up, and still the same process a while later.
echod_up() {
    sleep 3
    pid=$(pidof echod) || return 1
    sleep 7
    [ "$(pidof echod)" = "$pid" ]
}
replace() {
    while read -r n sum mode to; do
        mv -f $NEW/"$n" "$to" || return 1
    done < manifest
}

if other=$(cat $LOCK 2>/dev/null) && [ -n "$other" ] && kill -0 "$other" 2>/dev/null; then
    finish busy
fi
echo $$ > $LOCK

while read -r n sum mode to; do
    good "$n" "$sum" || { echo "$to arrived damaged"; finish "nothing changed"; }
done < manifest

mount -o remount,rw /rom || { echo "/rom cannot be written"; finish "nothing changed"; }
rm -rf $NEW $OLD
mkdir -p $NEW $OLD || unchanged "/rom cannot be written"
while read -r n sum mode to; do
    # Read back, for a full or failing flash.
    { cp "$n" $NEW/"$n" && chmod "$mode" $NEW/"$n" && good $NEW/"$n" "$sum"; } ||
        unchanged "$to could not be written"
    mkdir -p "${to%/*}" || unchanged "$to has no place to go"
    [ ! -e "$to" ] || ln "$to" $OLD/"$n" || unchanged "$to could not be kept"
done < manifest
sync

[ ! -x $INIT ] || $INIT stop
# An init script from before it did so itself leaves these running, with the script open.
for pid in $(ps | grep -E "S99techo5 (keep-alexa-off|sync-ntp)" | grep -v grep | awk '{print $1}'); do
    kill "$pid"
done
killall -q avahi-daemon techo5-shairport-sync techo5-nqptp

if replace; then
    rom_ro
    $INIT start
    if echod_up; then r=updated; else r=; echo "the new echod does not stay up"; fi
else
    r=
    echo "a file could not be put in place"
fi
if [ -z "$r" ]; then
    [ ! -x $INIT ] || $INIT stop
    mount -o remount,rw /rom
    while read -r n sum mode to; do
        if [ -e $OLD/"$n" ]; then mv -f $OLD/"$n" "$to"; else rm -f "$to"; fi
    done < manifest
    rom_ro
    if [ -x $INIT ]; then
        $INIT start
        if echod_up; then r="went back"; else r="echod is down"; fi
    else
        r="taken off"
    fi
fi
mount -o remount,rw /rom && rm -rf $NEW $OLD
rom_ro
finish "$r"
