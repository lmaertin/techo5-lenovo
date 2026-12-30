#!/bin/bash
# Install techo5 on a Lenovo Smart Clock Essential (Iris)
#
# Prerequisite: iris_unlock.py --unlock-bootloader from iris-unlock has been run,
# and the device is reachable via ADB (adb devices shows it).
#
# Before running this, build the binaries:
#   ./build-inputs.sh          (Linux)
#   ./build-inputs-mac.sh      (macOS)
#
# This script:
#   1. Checks that build inputs exist (inputs/iris/)
#   2. Generates a device name and HA key (or uses existing ones)
#   3. Stops Alexa services
#   4. Sets up WiFi (wpa_supplicant symlink for echod/Improv)
#   5. Pushes echod, wake word models, tuning, and init script to /rom
#   6. Starts echod
#
# Usage:
#   ./install-iris.sh                       # interactive: asks for device name
#   ./install-iris.sh --name "Bedroom"      # non-interactive
#   ./install-iris.sh --name "Bedroom" --wifi "MyNetwork"     # asks for the passphrase

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/../../.." && pwd)"
INPUTS="$REPO_DIR/inputs/iris"

# adb shell would swallow what is typed here for a later question.
adb() { command adb "$@" </dev/null; }

# put_file PATH MODE: write stdin to a file on the clock. Not with "adb shell cat > PATH": the clock's old
# adbd never passes the end of the input on, and cat waits for ever.
put_file() {
    local tmp rc=0
    tmp=$(mktemp)
    cat > "$tmp"
    adb push "$tmp" /tmp/techo5-put >/dev/null || rc=1
    rm -f "$tmp"
    [ "$rc" = 0 ] || { echo "ERROR: could not write $1 on the clock"; exit 1; }
    adb shell "umask 077; cat /tmp/techo5-put > $1; chmod $2 $1; rm -f /tmp/techo5-put"
}

# Where echod keeps its name, key and settings on this clock. /data/misc/techo5 is where this script used to
# write the first two: echod never read them there.
STATE=/data/misc/echolocal

# --- Parse arguments ---
DEVICE_NAME=""
WIFI_SSID=""
WIFI_PASS=""
ECHOD_BINARY=""

while [ $# -gt 0 ]; do
    case "$1" in
        --name)       DEVICE_NAME="$2"; shift 2 ;;
        --wifi)       WIFI_SSID="$2"; shift 2 ;;
        --wifi-pass)  WIFI_PASS="$2"; shift 2 ;;
        --binary)     ECHOD_BINARY="$2"; shift 2 ;;
        -h|--help)
            echo "Usage: $0 [--name NAME] [--wifi SSID [--wifi-pass PASS]] [--binary PATH]"
            echo ""
            echo "  --name NAME        Device name for Home Assistant (default: asks)"
            echo "  --wifi SSID        WiFi network to configure"
            echo "  --wifi-pass PASS   WiFi password (default: asks, which keeps it out of the shell history)"
            echo "  --binary PATH      Path to echod binary (default: inputs/iris/echod)"
            exit 0
            ;;
        *)  echo "Unknown argument: $1"; exit 1 ;;
    esac
done

# --- Check build inputs ---
echo "--- Checking build inputs..."
MISSING=""
for f in airplay/bin/techo5-shairport-sync airplay/bin/techo5-nqptp airplay/bin/avahi-daemon \
         ssh/bin/dropbearmulti bluetooth/bluetoothd bluetooth/bluealsa models/alexa.tflite; do
    [ -f "$INPUTS/$f" ] || MISSING="$MISSING  $f"
done
if [ -n "$MISSING" ]; then
    echo "ERROR: $INPUTS/ missing:$MISSING"
    echo ""
    echo "Build them first:  ./build-inputs.sh (on macOS: ./build-inputs-mac.sh)"
    exit 1
fi
echo "    Build inputs OK"

# --- Check ADB ---
echo "--- Checking ADB connection..."
if ! adb get-state >/dev/null 2>&1; then
    echo "ERROR: No device found. Run 'adb devices' to check."
    echo "If the clock just booted, wait 30 seconds and try again."
    exit 1
fi
SERIAL=$(adb get-serialno 2>/dev/null)
echo "    Device: $SERIAL"

# --- Device name ---
if [ -z "$DEVICE_NAME" ]; then
    EXISTING_NAME=$(adb shell "cat $STATE/name 2>/dev/null || cat /data/misc/techo5/name 2>/dev/null" | tr -d '\r\n')
    if [ -n "$EXISTING_NAME" ]; then
        echo "    Existing name: $EXISTING_NAME"
        read -rp "    Keep this name? [Y/n] " yn
        case "$yn" in
            [nN]*) read -rp "    New device name: " DEVICE_NAME ;;
            *)     DEVICE_NAME="$EXISTING_NAME" ;;
        esac
    else
        read -rp "    Device name (e.g. 'Bedroom Clock'): " DEVICE_NAME
    fi
fi
[ -z "$DEVICE_NAME" ] && { echo "ERROR: Device name required."; exit 1; }

# --- WiFi passphrase ---
if [ -n "$WIFI_SSID" ]; then
    if [ -z "$WIFI_PASS" ]; then
        read -rsp "    Passphrase for '$WIFI_SSID': " WIFI_PASS
        echo
    fi
    if [ ${#WIFI_PASS} -lt 8 ] || [ ${#WIFI_PASS} -gt 63 ]; then
        echo "ERROR: a WPA passphrase is 8 to 63 characters."
        exit 1
    fi
fi

# --- HA key ---
echo "--- Setting up Home Assistant key..."
BACKUP_DIR="$REPO_DIR/backups/$SERIAL"
mkdir -p "$BACKUP_DIR"
EXISTING_KEY=$(adb shell "cat $STATE/psk 2>/dev/null" | tr -d '\r\n')
if [ -n "$EXISTING_KEY" ]; then
    echo "    Existing HA key found (keeping it)."
    HA_KEY="$EXISTING_KEY"
else
    HA_KEY=$(head -c 32 /dev/urandom | base64)
    echo "    Generated new HA key."
fi
echo "$HA_KEY" > "$BACKUP_DIR/home-assistant.key"

# --- Find or build echod ---
if [ -n "$ECHOD_BINARY" ]; then
    if [ ! -f "$ECHOD_BINARY" ]; then
        echo "ERROR: Binary not found: $ECHOD_BINARY"
        exit 1
    fi
else
    ECHOD_BINARY="$INPUTS/echod"
    [ -f "$ECHOD_BINARY" ] || bash "$SCRIPT_DIR/build-echod.sh"
fi

# --- Stop Alexa ---
echo "--- Stopping Alexa services..."
# An echod from before through its init script, which stops the watchdog first.
adb shell '[ -x /etc/init.d/S99techo5 ] && /etc/init.d/S99techo5 stop >/dev/null 2>&1
for svc in S48avs S47kvs S47eventmgr S47ffstestserver S38aipc S81spotify; do
    [ -x /etc/init.d/$svc ] && /etc/init.d/$svc stop >/dev/null 2>&1
done
killall -q SampleApp avs_moniter.sh ace_eventmgr initDB 2>/dev/null
killall -q lightDaemon ledmngr lpsensor gsensor 2>/dev/null
killall -q tonly_button tonly_program tonly_base tonly_ota 2>/dev/null
killall -q ledscreen MRMApp intercom tl_miniplayer ffsd_test 2>/dev/null
killall -q ffsd-check.sh wifisvc 2>/dev/null
killall -q echod 2>/dev/null
sleep 1
killall -9 -q MRMApp wifisvc 2>/dev/null
true'

# --- WiFi ---
echo "--- Setting up WiFi..."
if [ -n "$WIFI_SSID" ]; then
    # The file the clock's wpa_supplicant is started with (S42wifi).
    put_file /etc/wpa_supplicant.conf 600 <<WPAEOF
ctrl_interface=/var/run/wpa_supplicant
ap_scan=1
update_config=1

network={
    ssid="$WIFI_SSID"
    psk="$WIFI_PASS"
    key_mgmt=WPA-PSK
}
WPAEOF
    echo "    Configured WiFi: $WIFI_SSID"
    adb shell 'wpa_cli -i wlan0 reconfigure >/dev/null 2>&1; true'
fi
adb shell 'mkdir -p /run/wpa; [ -S /var/run/wpa_supplicant/wlan0 ] && [ ! -S /run/wpa/wlan0 ] && ln -sf /var/run/wpa_supplicant/wlan0 /run/wpa/wlan0; true'

# --- Write name and key ---
echo "--- Writing device name and HA key..."
adb shell "mkdir -p $STATE; chmod 755 /data/misc $STATE"
printf '%s\n' "$DEVICE_NAME" | put_file $STATE/name 644
printf '%s\n' "$HA_KEY" | put_file $STATE/psk 600
adb shell "rm -f /data/misc/techo5/name /data/misc/techo5/psk; rmdir /data/misc/techo5 2>/dev/null; true"

# --- Deploy ---
echo "--- Deploying to /rom..."
adb shell "mount -o remount,rw /rom"

echo "    Pushing echod binary ($(du -h "$ECHOD_BINARY" | cut -f1))..."
adb push "$ECHOD_BINARY" /rom/echod
adb shell "chmod 755 /rom/echod"

echo "    Pushing tuning files..."
adb shell "mkdir -p /rom/tuning"
adb push "$SCRIPT_DIR/overlay/tuning/EQ_100.cfg" /rom/tuning/EQ_100.cfg
adb push "$SCRIPT_DIR/overlay/tuning/MBCL.cfg" /rom/tuning/MBCL.cfg

echo "    Pushing wake word models..."
adb shell "mkdir -p /rom/usr/share/techo5/models"
for f in "$INPUTS"/models/*; do
    adb push "$f" "/rom/usr/share/techo5/models/$(basename "$f")"
done
adb shell "chmod 644 /rom/usr/share/techo5/models/*"

echo "    Pushing SSH (dropbear)..."
adb push "$INPUTS/ssh/bin/dropbearmulti" /rom/usr/sbin/dropbearmulti
adb shell "chmod 755 /rom/usr/sbin/dropbearmulti"

echo "    Pushing AirPlay binaries and libraries..."
adb shell "mkdir -p /rom/usr/sbin /rom/usr/local/bin /rom/usr/lib/airplay"
adb push "$INPUTS/airplay/bin/avahi-daemon" /rom/usr/sbin/avahi-daemon
adb push "$INPUTS/airplay/bin/techo5-shairport-sync" /rom/usr/local/bin/techo5-shairport-sync
adb push "$INPUTS/airplay/bin/techo5-nqptp" /rom/usr/local/bin/techo5-nqptp
adb shell "chmod 755 /rom/usr/sbin/avahi-daemon /rom/usr/local/bin/techo5-shairport-sync /rom/usr/local/bin/techo5-nqptp"
for lib in "$INPUTS"/airplay/lib/*.so*; do
    [ -f "$lib" ] || continue
    adb push "$lib" "/rom/usr/lib/airplay/$(basename "$lib")"
done
adb shell "mkdir -p /rom/etc"
adb push "$SCRIPT_DIR/overlay/etc/avahi-dbus.conf" /rom/etc/avahi-dbus.conf

echo "    Pushing Bluetooth..."
adb shell "mkdir -p /rom/usr/lib/techo5-bt"
for f in "$INPUTS"/bluetooth/*; do
    adb push "$f" "/rom/usr/lib/techo5-bt/$(basename "$f")"
done
adb shell "chmod 755 /rom/usr/lib/techo5-bt/*"
adb push "$SCRIPT_DIR/overlay/etc/bluealsa-dbus.conf" /rom/etc/bluealsa-dbus.conf
adb push "$SCRIPT_DIR/overlay/etc/bluetooth-main.conf" /rom/etc/bluetooth-main.conf

echo "    Pushing watchdog..."
adb push "$SCRIPT_DIR/watchdog.sh" /rom/watchdog.sh
adb shell "chmod 755 /rom/watchdog.sh"

echo "    Pushing init script..."
adb push "$SCRIPT_DIR/S99techo5" /rom/etc/init.d/S99techo5
adb shell "chmod 755 /rom/etc/init.d/S99techo5"

# / is an overlay over /rom, and keeps the files replaced there: /rom would stay writable, and the old init
# script would run.
adb shell "sync; echo 2 > /proc/sys/vm/drop_caches; mount -o remount,ro /rom"

# --- Start ---
echo "--- Starting echod..."
adb shell "/rom/etc/init.d/S99techo5 start"
sleep 3

PID=$(adb shell "pidof echod" 2>/dev/null | tr -d '\r\n')

# --- WiFi result ---
if [ -n "$WIFI_SSID" ]; then
    echo "--- Waiting for WiFi..."
    IP=""
    for _ in $(seq 1 20); do
        IP=$(adb shell "ifconfig wlan0" | tr -d '\r' | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
        [ -n "$IP" ] && break
        sleep 2
    done
    if [ -n "$IP" ]; then
        echo "    Connected: $IP"
    else
        echo "    WARNING: no address from '$WIFI_SSID' yet:" \
            "$(adb shell 'wpa_cli -i wlan0 status' | tr -d '\r' | grep '^wpa_state=' || true)"
        echo "    Wrong passphrase or out of range? Run this again with --wifi."
    fi
fi
if [ -n "$PID" ]; then
    echo ""
    echo "=== Setup complete ==="
    echo "  Device:  $DEVICE_NAME"
    echo "  Serial:  $SERIAL"
    echo "  PID:     $PID"
    echo "  HA key:  $HA_KEY"
    echo "  Backup:  $BACKUP_DIR/home-assistant.key"
    echo ""
    echo "Next: Add this device in Home Assistant as an ESPHome device."
    echo "      Use the HA key above when prompted for the encryption key."
else
    echo ""
    echo "WARNING: echod is not running! Check with:"
    echo "  adb shell 'cat /tmp/echod.log'"
    exit 1
fi
