#!/bin/bash
# Reset an Iris device to stock Alexa firmware (keeps root/unlock intact).
#
# Removes all techo5 files from /rom and clears the data overlay so the
# stock Alexa services start again on next boot. ADB root access from
# iris-unlock is NOT affected — you can re-run install-iris.sh afterwards.
#
# Usage:
#   ./reset-iris.sh           # reset and reboot
#   ./reset-iris.sh --no-reboot   # reset without rebooting

set -euo pipefail

REBOOT=1
while [ $# -gt 0 ]; do
    case "$1" in
        --no-reboot) REBOOT=0; shift ;;
        -h|--help)
            echo "Usage: $0 [--no-reboot]"
            echo "Resets the Iris to stock Alexa. ADB root stays intact."
            exit 0
            ;;
        *) echo "Unknown argument: $1"; exit 1 ;;
    esac
done

# Check ADB
if ! adb get-state >/dev/null 2>&1; then
    echo "ERROR: No device found. Run 'adb devices' to check."
    exit 1
fi
SERIAL=$(adb get-serialno 2>/dev/null)
# Another device would lose files of its own.
MODEL=$(adb shell "sed -n 's/^ro.product.device=//p' /rom/etc/build.prop 2>/dev/null" </dev/null | tr -d '\r\n')
if [ "$MODEL" != ClockIris ]; then
    echo "ERROR: this is not a Smart Clock Essential with Alexa (iris): ${MODEL:-unknown device}"
    exit 1
fi

echo "This will remove all techo5 files from Iris ($SERIAL) and restore stock Alexa."
echo "ADB root access will NOT be affected."
read -rp "Continue? [y/N] " yn
case "$yn" in
    [yY]*) ;;
    *) echo "Aborted."; exit 0 ;;
esac

echo "--- Resetting Iris ($SERIAL) to stock..."

# Stop techo5 services first so /rom is not busy
echo "    Stopping techo5 services..."
# The init script's own stop ends its helpers too. They hold the script open, and /rom could not go back to
# read-only once it is deleted.
adb shell "[ ! -x /rom/etc/init.d/S99techo5 ] || /rom/etc/init.d/S99techo5 stop >/dev/null 2>&1; true"
adb shell "killall -q echod 2>/dev/null; true"
adb shell "for pid in \$(ps | grep watchdog.sh | grep -v grep | awk '{print \$1}'); do kill \$pid 2>/dev/null; done; true"
adb shell "killall -q techo5-shairport-sync techo5-nqptp avahi-daemon nqptp dropbear bluetoothd bluealsa 2>/dev/null; true"
sleep 2

# Remount /rom writable
echo "    Remounting /rom read-write..."
# The clock's adb does not pass on whether a command failed, so this goes by what it says.
if [ "$(adb shell "mount -o remount,rw /rom 2>/dev/null && echo writable" </dev/null | tr -d '\r\n')" != writable ]; then
    echo "ERROR: /rom cannot be written. Nothing was removed; restart the clock and try again."
    exit 1
fi

# Remove techo5 files from /rom
echo "    Removing techo5 files from /rom..."
adb shell "rm -f /rom/echod /rom/watchdog.sh /rom/etc/init.d/S99techo5"
# /rom/tuning: earlier installers put files there.
adb shell "rm -rf /rom/tuning /rom/usr/share/techo5"
adb shell "rm -f /rom/usr/local/bin/techo5-shairport-sync /rom/usr/local/bin/techo5-nqptp"
adb shell "rm -f /rom/usr/sbin/avahi-daemon /rom/usr/sbin/dropbearmulti"
adb shell "rm -rf /rom/usr/lib/airplay"
adb shell "rm -rf /rom/usr/lib/techo5-bt"
adb shell "rm -f /rom/etc/avahi-dbus.conf /rom/etc/bluealsa-dbus.conf /rom/etc/bluetooth-main.conf"

# Back to read-only, as swap.sh does it: refused while a program still has a deleted file open. The reset goes on
# either way.
adb shell "sync
for i in 1 2 3 4 5 6 7 8 9 10; do
    echo 2 > /proc/sys/vm/drop_caches
    mount -o remount,ro /rom && exit
    sleep 1
done 2>/dev/null
echo '    /rom is still writable, until the next reboot'" || true

# Clear data overlay and techo5 state
echo "    Clearing data overlay and techo5 state..."
adb shell "rm -rf /data/overlay/upper/*"
adb shell "rm -rf /data/misc/techo5 /data/misc/echolocal"
adb shell "rm -f /data/techo5-linux/echod.log /data/techo5-linux/echod.log.1"

echo ""
echo "=== Reset complete ==="
echo "    All techo5 files removed. ADB root is still active."

if [ "$REBOOT" -eq 1 ]; then
    echo "    Rebooting — Alexa will start after boot."
    adb reboot
else
    echo "    Reboot the device to start stock Alexa:"
    echo "      adb reboot"
fi
