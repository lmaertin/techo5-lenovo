#!/usr/bin/env python3
"""Install TECHO5 on a Lenovo Smart Clock Essential with Alexa (CD-4N342Y, iris, Amlogic A113X) over ADB.

    python3 tools/install-iris.py --name Bedroom
    python3 tools/install-iris.py --name Bedroom --wifi MyNetwork --ssh-key ~/.ssh/id_ed25519.pub
    python3 tools/install-iris.py --for-someone-else
    python3 tools/install-iris.py --dry-run

Before this: the bootloader unlocked (iris-unlock, https://github.com/lmaertin/iris-unlock) and the
device reachable over ADB (adb devices shows it). The unlock enables ADB; this installer does not touch
the bootloader or any partition — it pushes TECHO5's binaries onto the device's persistent /rom, stops
Alexa and starts echod.

The device keeps its stock kernel (4.9.113 aarch64) and root filesystem. TECHO5 lives on /rom
(a UBIFS volume), which survives factory resets. The init script S99techo5 stops Alexa's services on
every boot and starts echod, SSH (dropbear), AirPlay (shairport-sync) and mDNS (avahi).

Each step is checked before the next:

  1. checks    adb reaches the device; it is an iris (Amlogic A113X); the build inputs are there
  2. name      a name for Home Assistant: given, existing on the device, or asked for
  3. deploy    Alexa stopped; echod, AirPlay, SSH, tuning and init pushed to /rom over adb
  4. start     S99techo5 start; echod confirmed running

Linux (ADB over the USB gadget the unlock enables). The build inputs come from
tools/linux/iris/build-inputs.sh (Linux with qemu-user-static for armv7) or build-inputs-mac.sh (macOS with
Docker).
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from techo5lib import (LET_ADD_HELP, ask_name, ask_wifi, check_gift, check_let_add,  # noqa: E402
                       default_dir, fail, interactive, let_add_done, new_api_key, note,
                       pick_unit, run_main, step, valid_api_key, wifi_conf, write_private)

HERE = os.path.dirname(os.path.abspath(__file__))
BOARD = 'iris'
BOARD_DIR = os.path.join(HERE, 'linux', 'iris')
DEFAULT_NAME = 'Smart Clock'
# Where echod keeps its name, key and settings on this clock. OLD_STATE is where the installers used to write
# the first two: echod never read them there.
STATE = '/data/misc/echolocal'
OLD_STATE = '/data/misc/techo5'

INPUTS_NEEDED = (
    'airplay/bin/techo5-shairport-sync',
    'airplay/bin/techo5-nqptp',
    'airplay/bin/avahi-daemon',
    'ssh/bin/dropbearmulti',
    'bluetooth/bluetoothd',
    'bluetooth/bluealsa',
    'models/alexa.tflite',
)

OVERLAY_FILES = {
    'tuning/EQ_100.cfg': '/rom/tuning/EQ_100.cfg',
    'tuning/MBCL.cfg': '/rom/tuning/MBCL.cfg',
    'etc/bluealsa-dbus.conf': '/rom/etc/bluealsa-dbus.conf',
    'etc/bluetooth-main.conf': '/rom/etc/bluetooth-main.conf',
    'etc/avahi-dbus.conf': '/rom/etc/avahi-dbus.conf',
}


def adb(*args, exe='adb', serial=None, check=True):
    cmd = [exe]
    if serial:
        cmd += ['-s', serial]
    cmd += list(args)
    r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if check and r.returncode != 0:
        err = r.stderr.decode('utf-8', 'replace').strip()
        fail('adb %s failed: %s' % (args[0], err or 'exit %d' % r.returncode))
    return r.stdout.decode('utf-8', 'replace').strip()


def adb_shell(cmd, exe='adb', serial=None, check=True):
    return adb('shell', cmd, exe=exe, serial=serial, check=check)


def adb_push(local, remote, exe='adb', serial=None, dry=False):
    if dry:
        note('would push %s -> %s' % (local, remote))
        return
    note('pushing %s' % os.path.basename(local))
    args = [exe]
    if serial:
        args += ['-s', serial]
    args += ['push', local, remote]
    r = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if r.returncode != 0:
        fail('adb push %s failed: %s' % (local, r.stderr.decode('utf-8', 'replace').strip()))


def check_device(serial, exe):
    # Not getprop: the clock runs Buildroot, not Android.
    board = adb_shell('cat /proc/device-tree/amlogic-dt-id 2>/dev/null', exe=exe, serial=serial, check=False)
    board = board.replace('\0', '').strip()
    if not board.startswith('axg_s420'):
        note('board: %s' % (board or 'unknown'))
        note('this does not look like a Lenovo Smart Clock Essential (iris)')
        fail('expected an Amlogic AXG board (iris). Pass --force to override')


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--name', help='the name Home Assistant shows, e.g. Bedroom')
    ap.add_argument('--ssh-key', help='an SSH public key the device accepts from the start')
    ap.add_argument('--wifi', help='a Wi-Fi network to join (its passphrase is asked for)')
    ap.add_argument('--wifi-passphrase-file', help='a file holding the --wifi passphrase')
    ap.add_argument('--for-someone-else', action='store_true',
                    help='no Wi-Fi, name or key; the device starts its own setup')
    ap.add_argument('--let-home-assistant-add', action='store_true', help=LET_ADD_HELP)
    ap.add_argument('--echod', help='an echod binary you built (default: inputs/iris/echod)')
    ap.add_argument('--dry-run', action='store_true', help='check everything, push nothing')
    ap.add_argument('--force', action='store_true', help='skip the board check')
    ap.add_argument('--serial', help='adb serial, when several devices are connected')
    ap.add_argument('--inputs', default=default_dir('TECHO5_INPUTS', 'inputs'),
                    help='the build inputs (default: inputs/)')
    ap.add_argument('--backups', default=default_dir('TECHO5_BACKUPS', 'backups'))
    ap.add_argument('--adb', default='adb', help='adb binary (default: adb on the PATH)')
    a = ap.parse_args()
    check_gift(a, **{'--name': a.name, '--wifi': a.wifi, '--wifi-passphrase-file': a.wifi_passphrase_file,
                     '--ssh-key': a.ssh_key})
    check_let_add(a, **{'--for-someone-else': a.for_someone_else})
    gift = a.for_someone_else
    dry = a.dry_run
    exe = a.adb
    inputs = os.path.join(a.inputs, BOARD)

    # --------------------------------------------------------------------- 1. checks
    step('checks')
    if not shutil.which(exe):
        fail('adb not found: install android-tools (pacman -S android-tools)')

    serial = pick_unit(a.serial, exe, ('device',), 'Lenovo Smart Clock Essential')
    note('device: %s' % serial)

    if not a.force:
        check_device(serial, exe)

    missing = [f for f in INPUTS_NEEDED if not os.path.isfile(os.path.join(inputs, f))]
    if missing:
        fail('build inputs missing in %s:\n   %s\n   Build them first: bash tools/linux/iris/build-inputs.sh (on macOS: build-inputs-mac.sh)'
             % (inputs, '\n   '.join(missing)))

    echod = a.echod
    if echod:
        if not os.path.isfile(echod):
            fail('echod binary not found: %s' % echod)
    else:
        echod = os.path.join(inputs, 'echod')
        if not os.path.isfile(echod):
            note('building echod (tools/linux/iris/build-echod.sh)')
            r = subprocess.run(['bash', os.path.join(BOARD_DIR, 'build-echod.sh'), '-i', a.inputs])
            if r.returncode != 0:
                fail('building echod failed: see above, or pass --echod with one you built')
        note('echod: %s (%d KiB)' % (echod, os.path.getsize(echod) // 1024))

    # --------------------------------------------------------------------- 2. name
    step('name and settings')
    if gift:
        name = None
        api_key = None
        note('--for-someone-else: no name, key or Wi-Fi written')
    else:
        existing = adb_shell('cat %s/name 2>/dev/null || cat %s/name 2>/dev/null' % (STATE, OLD_STATE), exe=exe, serial=serial, check=False).strip()
        default = existing if existing else DEFAULT_NAME
        name = ask_name(a.name, default)
        note('name: %s' % name)

        existing_key = adb_shell('cat %s/psk 2>/dev/null' % STATE, exe=exe, serial=serial, check=False).strip()
        if existing_key and valid_api_key(existing_key):
            api_key = existing_key
            note('keeping the existing Home Assistant key')
        else:
            api_key = new_api_key()
            note('generated a new Home Assistant key')

    ssh_pub = None
    if a.ssh_key:
        ssh_path = os.path.expanduser(a.ssh_key)
        if not os.path.isfile(ssh_path):
            fail('SSH key not found: %s' % ssh_path)
        ssh_pub = open(ssh_path).read().strip()
        if not ssh_pub.startswith('ssh-'):
            fail('%s does not look like an SSH public key' % ssh_path)
        note('SSH key: %s' % ssh_pub.split()[0])

    wifi = None
    if a.wifi:
        if a.wifi_passphrase_file:
            passphrase = open(os.path.expanduser(a.wifi_passphrase_file)).read().strip()
        else:
            passphrase = ask_wifi(a.wifi)
        wifi = wifi_conf(a.wifi, passphrase)

    # --------------------------------------------------------------------- 3. deploy
    step('deploy')

    if not dry:
        note('stopping Alexa services')
        adb_shell(
            '[ -x /etc/init.d/S99techo5 ] && /etc/init.d/S99techo5 stop >/dev/null 2>&1; '
            'for svc in S48avs S47kvs S47eventmgr S47ffstestserver S38aipc S81spotify; do '
            '[ -x /etc/init.d/$svc ] && /etc/init.d/$svc stop >/dev/null 2>&1; done; '
            'killall -q SampleApp avs_moniter.sh ace_eventmgr initDB 2>/dev/null; '
            'killall -q lightDaemon ledmngr lpsensor gsensor 2>/dev/null; '
            'killall -q tonly_button tonly_program tonly_base tonly_ota 2>/dev/null; '
            'killall -q ledscreen MRMApp intercom tl_miniplayer ffsd_test 2>/dev/null; '
            'killall -q ffsd-check.sh wifisvc echod 2>/dev/null; '
            'sleep 1; killall -9 -q MRMApp wifisvc 2>/dev/null; true',
            exe=exe, serial=serial, check=False)
    else:
        note('would stop Alexa services')

    if not dry:
        adb_shell('mount -o remount,rw /rom', exe=exe, serial=serial)

    adb_push(echod, '/rom/echod', exe=exe, serial=serial, dry=dry)
    if not dry:
        adb_shell('chmod 755 /rom/echod', exe=exe, serial=serial)

    for rel_path, rom_path in OVERLAY_FILES.items():
        src = os.path.join(BOARD_DIR, 'overlay', rel_path)
        if os.path.isfile(src):
            parent = os.path.dirname(rom_path)
            if not dry:
                adb_shell('mkdir -p %s' % parent, exe=exe, serial=serial)
            adb_push(src, rom_path, exe=exe, serial=serial, dry=dry)

    if not dry:
        adb_shell('mkdir -p /rom/usr/sbin /rom/usr/local/bin /rom/usr/lib/airplay', exe=exe, serial=serial)

    if not dry:
        adb_shell('mkdir -p /rom/usr/share/techo5/models', exe=exe, serial=serial)
    models = os.path.join(inputs, 'models')
    for f in sorted(os.listdir(models)):
        adb_push(os.path.join(models, f), '/rom/usr/share/techo5/models/%s' % f,
                 exe=exe, serial=serial, dry=dry)
    if not dry:
        adb_shell('chmod 644 /rom/usr/share/techo5/models/*', exe=exe, serial=serial)

    adb_push(os.path.join(inputs, 'ssh/bin/dropbearmulti'), '/rom/usr/sbin/dropbearmulti',
             exe=exe, serial=serial, dry=dry)
    if not dry:
        adb_shell('chmod 755 /rom/usr/sbin/dropbearmulti', exe=exe, serial=serial)

    adb_push(os.path.join(inputs, 'airplay/bin/avahi-daemon'), '/rom/usr/sbin/avahi-daemon',
             exe=exe, serial=serial, dry=dry)
    adb_push(os.path.join(inputs, 'airplay/bin/techo5-shairport-sync'), '/rom/usr/local/bin/techo5-shairport-sync',
             exe=exe, serial=serial, dry=dry)
    adb_push(os.path.join(inputs, 'airplay/bin/techo5-nqptp'), '/rom/usr/local/bin/techo5-nqptp',
             exe=exe, serial=serial, dry=dry)
    if not dry:
        adb_shell('chmod 755 /rom/usr/sbin/avahi-daemon /rom/usr/local/bin/techo5-shairport-sync '
                   '/rom/usr/local/bin/techo5-nqptp', exe=exe, serial=serial)

    lib_dir = os.path.join(inputs, 'airplay/lib')
    if os.path.isdir(lib_dir):
        for lib in os.listdir(lib_dir):
            if lib.endswith('.so') or '.so.' in lib:
                adb_push(os.path.join(lib_dir, lib), '/rom/usr/lib/airplay/%s' % lib,
                         exe=exe, serial=serial, dry=dry)

    if not dry:
        adb_shell('mkdir -p /rom/usr/lib/techo5-bt', exe=exe, serial=serial)
    bluetooth = os.path.join(inputs, 'bluetooth')
    for f in sorted(os.listdir(bluetooth)):
        adb_push(os.path.join(bluetooth, f), '/rom/usr/lib/techo5-bt/%s' % f, exe=exe, serial=serial, dry=dry)
    if not dry:
        adb_shell('chmod 755 /rom/usr/lib/techo5-bt/*', exe=exe, serial=serial)

    adb_push(os.path.join(BOARD_DIR, 'watchdog.sh'), '/rom/watchdog.sh', exe=exe, serial=serial, dry=dry)
    if not dry:
        adb_shell('chmod 755 /rom/watchdog.sh', exe=exe, serial=serial)

    adb_push(os.path.join(BOARD_DIR, 'S99techo5'), '/rom/etc/init.d/S99techo5', exe=exe, serial=serial, dry=dry)
    if not dry:
        adb_shell('chmod 755 /rom/etc/init.d/S99techo5', exe=exe, serial=serial)

    if not dry:
        # / is an overlay over /rom, and keeps the files replaced there: /rom would stay writable, and the
        # old init script would run.
        adb_shell('sync; echo 2 > /proc/sys/vm/drop_caches; mount -o remount,ro /rom', exe=exe, serial=serial)

    if name and not dry:
        adb_shell('mkdir -p %s; chmod 755 /data/misc %s' % (STATE, STATE), exe=exe, serial=serial)
        adb_shell("printf '%%s\\n' '%s' > %s/name" % (name.replace("'", "'\\''"), STATE),
                  exe=exe, serial=serial)
    if api_key and not dry:
        adb_shell("sh -c 'umask 077; printf \"%s\\n\" > %s/psk; chmod 600 %s/psk'" % (api_key, STATE, STATE),
                  exe=exe, serial=serial)
        adb_shell('rm -f %s/name %s/psk; rmdir %s 2>/dev/null; true' % (OLD_STATE, OLD_STATE, OLD_STATE),
                  exe=exe, serial=serial, check=False)

    if wifi and not dry:
        note('configuring Wi-Fi: %s' % a.wifi)
        # The file the clock's wpa_supplicant is started with (S42wifi); wifi is ssid= and psk= in hex.
        conf = ('ctrl_interface=/var/run/wpa_supplicant\nap_scan=1\nupdate_config=1\n\n'
                'network={\n%s\tkey_mgmt=WPA-PSK\n}\n' % ''.join('\t%s\n' % l for l in wifi.splitlines()))
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, 'wpa_supplicant.conf')
            write_private(path, conf)
            adb_push(path, '/tmp/techo5-put', exe=exe, serial=serial)
        adb_shell('umask 077; cat /tmp/techo5-put > /etc/wpa_supplicant.conf; '
                  'chmod 600 /etc/wpa_supplicant.conf; rm -f /tmp/techo5-put; '
                  'wpa_cli -i wlan0 reconfigure >/dev/null 2>&1; true', exe=exe, serial=serial, check=False)

    if ssh_pub and not dry:
        note('writing SSH key')
        adb_shell('mkdir -p /data/misc/echolocal/ssh && chmod 700 /data/misc/echolocal/ssh',
                  exe=exe, serial=serial)
        adb_shell("printf '%s\\n' > /data/misc/echolocal/ssh/authorized_keys" % ssh_pub,
                  exe=exe, serial=serial)

    # --------------------------------------------------------------------- 4. start
    step('start')
    if dry:
        note('--dry-run: would start S99techo5')
        note('done (dry run)')
        return

    note('starting techo5')
    adb_shell('/rom/etc/init.d/S99techo5 start', exe=exe, serial=serial, check=False)

    import time
    time.sleep(3)
    pid = adb_shell('pidof echod', exe=exe, serial=serial, check=False).strip()
    if pid:
        note('echod running (PID %s)' % pid)
    else:
        fail('echod did not start — check with: adb shell cat /tmp/echod.log')

    backup_dir = os.path.join(a.backups, BOARD + '-' + serial)
    os.makedirs(backup_dir, exist_ok=True)
    if api_key:
        key_path = os.path.join(backup_dir, 'home-assistant.key')
        write_private(key_path, api_key + '\n')
        note('Home Assistant key saved to %s' % key_path)

    print()
    print('== installed')
    if name:
        print('   name:  %s' % name)
    print('   device: %s' % serial)
    if api_key:
        print('   HA key: %s' % api_key)
    if ssh_pub:
        print('   SSH: enabled')
    print()
    print('   Add this device in Home Assistant as an ESPHome device.')
    if api_key:
        print('   Use the key above when prompted for the encryption key.')
    if a.let_home_assistant_add:
        let_add_done(name)


if __name__ == '__main__':
    run_main(main)
