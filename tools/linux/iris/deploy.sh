#!/bin/bash
# Deploy echod + tuning to Iris (Lenovo Smart Clock Essential)
# Usage: ./deploy.sh [path-to-echod-binary]   (default: inputs/iris/echod, from build-echod.sh)
#
# Remounts /rom read-write, pushes the binary and tuning files,
# copies S99techo5, remounts read-only, and restarts echod.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BINARY="${1:-$SCRIPT_DIR/../../../inputs/iris/echod}"

if [ ! -f "$BINARY" ]; then
    echo "Binary not found: $BINARY"
    echo "Build first:  $SCRIPT_DIR/build-echod.sh"
    exit 1
fi

echo "--- Stopping echod on device"
# Through the init script, which stops the watchdog first: it would start echod again meanwhile.
adb shell "[ -x /etc/init.d/S99techo5 ] && /etc/init.d/S99techo5 stop >/dev/null 2>&1; killall -q echod SampleApp avs_moniter.sh tl_miniplayer 2>/dev/null || true"
sleep 1

echo "--- Remounting /rom read-write"
adb shell "mount -o remount,rw /rom"

echo "--- Pushing echod binary ($(du -h "$BINARY" | cut -f1))"
adb push "$BINARY" /rom/echod
adb shell "chmod +x /rom/echod"

echo "--- Pushing tuning files"
adb shell "mkdir -p /rom/tuning"
adb push "$SCRIPT_DIR/overlay/tuning/EQ_100.cfg" /rom/tuning/EQ_100.cfg
adb push "$SCRIPT_DIR/overlay/tuning/MBCL.cfg" /rom/tuning/MBCL.cfg

echo "--- Pushing init script"
adb push "$SCRIPT_DIR/S99techo5" /rom/etc/init.d/S99techo5
adb shell "chmod +x /rom/etc/init.d/S99techo5"

echo "--- Remounting /rom read-only"
# / is an overlay over /rom, and keeps the files replaced there: /rom would stay writable, and the old init
# script would run.
adb shell "sync; echo 2 > /proc/sys/vm/drop_caches; mount -o remount,ro /rom"

echo "--- Starting echod"
adb shell "/rom/etc/init.d/S99techo5 restart"
sleep 3

PID=$(adb shell "pidof echod" 2>/dev/null)
if [ -n "$PID" ]; then
    echo "--- echod running (PID $PID)"
else
    echo "--- WARNING: echod not running! Check logs with: adb shell logcat"
    exit 1
fi
