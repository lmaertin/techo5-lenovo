#!/bin/bash
# Deploy echod + tuning to Iris (Lenovo Smart Clock Essential)
# Usage: ./deploy.sh [path-to-echod-binary]
#
# Remounts /rom read-write, pushes the binary and tuning files,
# copies S99techo5, remounts read-only, and restarts echod.

set -euo pipefail

BINARY="${1:-echod-iris}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

if [ ! -f "$BINARY" ]; then
    echo "Binary not found: $BINARY"
    echo "Build first:  cd echod && CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -tags 'dot,iris' -o ../echod-iris ./cmd/echod"
    exit 1
fi

echo "--- Stopping echod on device"
adb shell "killall -q echod SampleApp avs_moniter.sh tl_miniplayer 2>/dev/null || true"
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
adb shell "mount -o remount,ro /rom"

echo "--- Starting echod"
adb shell "/etc/init.d/S99techo5 restart"
sleep 3

PID=$(adb shell "pidof echod" 2>/dev/null)
if [ -n "$PID" ]; then
    echo "--- echod running (PID $PID)"
else
    echo "--- WARNING: echod not running! Check logs with: adb shell logcat"
    exit 1
fi
