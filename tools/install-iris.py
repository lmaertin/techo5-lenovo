#!/usr/bin/env python3
"""Install TECHO5 on a Lenovo Smart Clock Essential with Alexa (CD-4N342Y, iris, Amlogic A113X) over ADB.

    python3 tools/install-iris.py --name Bedroom
    python3 tools/install-iris.py --name Bedroom --wifi MyNetwork --ssh-key ~/.ssh/id_ed25519.pub
    python3 tools/install-iris.py --for-someone-else
    python3 tools/install-iris.py --dry-run

Before this: the clock unlocked (iris-unlock, https://github.com/lmaertin/iris-unlock) and reachable over
ADB (adb devices shows it), and the programs built (tools/linux/iris/build-inputs.sh, or build-inputs-mac.sh
on macOS). This installer does not touch the bootloader or any partition: TECHO5's files go beside Lenovo's
system on the clock's /rom.

Each step is checked before the next:

  1. checks    the device is this clock, by Lenovo's own name for it; every file is there, whole, and for it
  2. settings  the name, the Home Assistant key and the Wi-Fi, all asked for before anything is sent
  3. send      the files that differ go to the clock's memory, and nothing on it changes
  4. install   the clock checks what arrived, writes it out beside the old files, checks it again, and only
               then swaps them (tools/linux/iris/swap.sh). If echod does not stay up, it goes back

It can be stopped at any time, and run again: until the swap the clock is as it was, and the swap finishes by
itself, with or without this computer.
"""
import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from techo5lib import (LET_ADD_HELP, LET_ADD_MARKER, Fail, ask_name, ask_wifi, check_gift,  # noqa: E402
                       check_let_add, default_dir, fail, hash_file, let_add_done, new_api_key, note,
                       pick_unit, run_main, step, valid_api_key, wifi_conf, write_private)

HERE = os.path.dirname(os.path.abspath(__file__))
BOARD = 'iris'
BOARD_NAME = 'Lenovo Smart Clock Essential with Alexa'
BOARD_DIR = os.path.join(HERE, 'linux', 'iris')
# ro.product.device in Lenovo's build.prop. The device tree only has the name of Amlogic's reference board.
MODEL = 'ClockIris'
DEFAULT_NAME = 'Smart Clock'
# Where echod keeps its name, key and settings on this clock. OLD_STATE is where the installers used to write
# the first two: echod never read them there.
STATE = '/data/misc/echolocal'
OLD_STATE = '/data/misc/techo5'
STAGE = '/tmp/techo5-install'
SWAP_LOCK = '/tmp/techo5-swap.pid'
# What build-echod.sh and build-inputs-alpine.sh write beside their files.
SUMS = ('SHA256SUMS.echod', 'SHA256SUMS.programs')
# In the program only when it was built for this clock.
ECHOD_MARK = b'Lenovo Smart Clock Essential (iris)'
BUILD_HINT = 'Build them first: bash tools/linux/iris/build-inputs.sh (on macOS: build-inputs-mac.sh)'
POLL = 2
SWAP_POLLS = 90

STOP_ALEXA = '''for svc in S48avs S47kvs S47eventmgr S47ffstestserver S38aipc S81spotify; do
[ -x /etc/init.d/$svc ] && /etc/init.d/$svc stop >/dev/null 2>&1; done
killall -q SampleApp avs_moniter.sh ace_eventmgr initDB
killall -q lightDaemon ledmngr lpsensor gsensor
killall -q tonly_button tonly_program tonly_base tonly_ota
killall -q ledscreen MRMApp intercom tl_miniplayer ffsd_test ffsd-check.sh wifisvc
sleep 1; killall -9 -q MRMApp wifisvc; true'''


class Lost(Fail):
    """The clock did not answer, or adb failed."""


class Clock:
    def __init__(self, exe, serial):
        self.cmd = [exe, '-s', serial]

    def adb(self, *args, timeout=60):
        try:
            # Not this terminal's input: adb shell would swallow what is typed for a later question.
            r = subprocess.run(self.cmd + list(args), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, timeout=timeout)
        except subprocess.TimeoutExpired:
            raise Lost('the clock does not answer (adb %s)' % args[0]) from None
        if r.returncode != 0:
            why = (r.stderr or r.stdout).decode('utf-8', 'replace').strip()
            raise Lost('adb %s failed: %s' % (args[0], why or 'exit status %d' % r.returncode))
        return r.stdout.decode('utf-8', 'replace').replace('\r', '')

    def run(self, cmd, timeout=60):
        """A command line on the clock: (exit status, output). Its old adbd does not pass the status on, so
        it comes with the output; none at all is a lost connection."""
        out, mark, status = self.adb('shell', '( %s\n); echo techo5-status=$?' % cmd,
                                     timeout=timeout).rpartition('techo5-status=')
        if not mark or not status.strip().isdigit():
            raise Lost('the connection to the clock was lost')
        return int(status), out.strip()

    def sh(self, cmd, timeout=60):
        status, out = self.run(cmd, timeout)
        if status != 0:
            fail('a command failed on the clock (exit status %d): %s\n   %s' % (status, cmd.splitlines()[0], out))
        return out

    def push(self, local, remote):
        self.adb('push', local, remote, timeout=600)


# ---------------------------------------------------------------------------------------------- the files

def file_list(inputs, echod):
    """What tools/linux/iris/files names, as (path here, mode, path on the clock), in its order."""
    out = []
    with open(os.path.join(BOARD_DIR, 'files'), encoding='utf-8') as f:
        lines = [line.split() for line in f if line.strip() and not line.startswith('#')]
    for mode, src, to in lines:
        base, src = (BOARD_DIR, src[2:]) if src.startswith('./') else (inputs, src)
        path = echod if src == 'echod' else os.path.join(base, *src.split('/'))
        if src.endswith('/*'):
            folder = os.path.dirname(path)
            names = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
            found = [os.path.join(folder, n) for n in names if not n.startswith('.')]
            # None at all: named as it stands, for check_files to miss.
            out += [(p, mode, to + os.path.basename(p)) for p in found] or [(path, mode, to)]
        else:
            out.append((path, mode, to + os.path.basename(path) if to.endswith('/') else to))
    return out


def read_sums(inputs):
    sums = {}
    for name in SUMS:
        path = os.path.join(inputs, name)
        if not os.path.isfile(path):
            fail('%s is missing: the programs were not built, or before they had checksums.\n   %s' % (path, BUILD_HINT))
        with open(path, encoding='utf-8') as f:
            for line in f:
                m = re.match(r'^([0-9a-f]{64})[ *]+(\S+)$', line.strip())
                if not m:
                    fail('%s is damaged. %s' % (path, BUILD_HINT))
                sums[m.group(2)] = m.group(1)
    return sums


def program_problem(data):
    """Why a program would not run on the clock, or ''. Its programs are 32-bit ARM, on a 64-bit kernel."""
    if data[:2] == b'#!':
        return 'has Windows line ends' if b'\r\n' in data else ''
    if data[:4] != b'\x7fELF':
        return 'is not a program'
    if data[4:6] != b'\x01\x01' or data[18:20] != b'\x28\x00':
        return 'is not a program for 32-bit ARM'
    return ''


def check_files(files, inputs, own_echod=False):
    """Every file there, as it was built, and for this clock. Their checksums, by path here."""
    sums = read_sums(inputs)
    if own_echod:
        sums.pop('echod', None)
    problems, out, seen = [], {}, set()
    for path, mode, to in files:
        rel = os.path.relpath(path, inputs).replace(os.sep, '/')
        ours = path.startswith(BOARD_DIR + os.sep)
        if not os.path.isfile(path):
            problems.append('%s is missing' % path)
            seen.add(rel)
            continue
        out[path] = hash_file(path)
        with open(path, 'rb') as f:
            data = f.read()
        if to == '/rom/echod' and ECHOD_MARK not in data:
            problems.append('%s is not echod for this clock' % path)
        why = program_problem(data) if mode == '755' else ''
        if ours and not why and b'\r\n' in data:
            why = 'has Windows line ends'
        if not ours and not (own_echod and to == '/rom/echod'):
            seen.add(rel)
            if rel not in sums:
                why = 'did not come with the build'
            elif sums[rel] != out[path]:
                why = 'is not as it was built'
        if why:
            problems.append('%s %s' % (path, why))
    problems += ['%s is missing' % os.path.join(inputs, rel) for rel in sorted(set(sums) - seen)]
    if problems:
        fail('these files are not fit to install, and nothing was sent to the clock:\n   %s\n   %s'
             % ('\n   '.join(problems), BUILD_HINT))
    return out


# ---------------------------------------------------------------------------------------------- the clock

def check_device(clock):
    _, model = clock.run("sed -n 's/^ro.product.device=//p' /rom/etc/build.prop 2>/dev/null")
    if model != MODEL:
        fail('this is not a %s: it calls itself %r, not %r. Nothing was changed on it.'
             % (BOARD_NAME, model or 'nothing', MODEL))


def differing(clock, files, sums):
    """The files the clock does not have as they are here."""
    there = {}
    targets = [to for _, _, to in files]
    for i in range(0, len(targets), 20):  # its adbd takes no long command lines
        _, out = clock.run('sha256sum %s 2>/dev/null; true' % ' '.join(targets[i:i + 20]))
        for line in out.splitlines():
            m = re.match(r'^([0-9a-f]{64}) [ *](/\S+)$', line)
            if m:
                there[m.group(2)] = m.group(1)
    return [f for f in files if there.get(f[2]) != sums[f[0]]]


def new_stage(clock):
    """An empty directory in the clock's memory, where only root can write: what is in it will run as root."""
    status, _ = clock.run('p=$(cat %s 2>/dev/null) && [ -n "$p" ] && kill -0 "$p" 2>/dev/null' % SWAP_LOCK)
    if status == 0:
        fail('an install or update from before is still finishing on the clock. Wait a minute, and run this again')
    return clock.sh('umask 077; rm -rf %s.*; mktemp -d %s.XXXXXX' % (STAGE, STAGE))


def send(clock, stage, files, sums):
    manifest = ''
    for i, (path, mode, to) in enumerate(files, 1):
        note('sending %s (%d KiB)' % (to, (os.path.getsize(path) + 1023) // 1024))
        clock.push(path, '%s/%d' % (stage, i))
        manifest += '%d %s %s %s\n' % (i, sums[path], mode, to)
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, 'manifest')
        with open(path, 'w', encoding='utf-8', newline='\n') as f:
            f.write(manifest)
        clock.push(path, stage + '/manifest')
        # Without a line of it the clock would skip a file and say all is well.
        clock.sh('[ "$(sha256sum < %s/manifest | cut -d" " -f1)" = %s ]' % (stage, hash_file(path)))
    swap = os.path.join(BOARD_DIR, 'swap.sh')
    clock.push(swap, stage + '/swap.sh')
    clock.sh('[ "$(sha256sum < %s/swap.sh | cut -d" " -f1)" = %s ]' % (stage, hash_file(swap)))


def put(clock, stage, text, to, mode):
    """Writes one of the settings: whole or not at all, and never on a command line, where a quote in a name
    would end it and other programs could read a key."""
    data = text.encode('utf-8')
    with tempfile.TemporaryDirectory() as tmp:
        path = os.path.join(tmp, 'setting')
        write_private(path, data)
        clock.push(path, stage + '/setting')
    clock.sh('umask 077; cat %s/setting > %s.new && [ "$(sha256sum < %s.new | cut -d" " -f1)" = %s ] && '
             'chmod %s %s.new && mv -f %s.new %s; r=$?; rm -f %s/setting; [ $r = 0 ]'
             % (stage, to, to, hashlib.sha256(data).hexdigest(), mode, to, to, to, stage))


def swap(clock, stage):
    """Starts swap.sh in a session of its own, which outlives this connection, and waits for its outcome."""
    try:
        # Not back before it has its session (its log is there): with the command, adbd ends all it left running.
        status, _ = clock.run('setsid sh %s/swap.sh >/dev/null 2>&1 </dev/null &\n'
                              'for i in 1 2 3 4 5 6 7 8 9 10; do [ -e %s/log ] && break; sleep 1; done; [ -e %s/log ]'
                              % (stage, stage, stage))
        if status != 0:
            return 'nothing changed', 'the swap did not start'
    except Lost:
        pass  # it may have started; its outcome tells
    result = ''
    for _ in range(SWAP_POLLS):
        time.sleep(POLL)
        try:
            _, result = clock.run('cat %s/result 2>/dev/null' % stage, timeout=20)
        except Lost:
            continue
        if result:
            break
    if not result:
        fail('no answer from the clock. If it got as far as swapping the files, it goes on by itself.\n'
             '   Run this again in a minute: it finishes what is left.')
    _, log = clock.run('cat %s/log 2>/dev/null' % stage)
    return result, log


def swap_failed(result, log):
    said = {
        'nothing changed': "the clock refused the files, and TECHO5's files on it are as they were",
        'went back': 'the new echod does not stay up. The clock is back on the old one',
        'taken off': "echod does not stay up. TECHO5's files are off the clock again: restart it, and Lenovo's "
                     'system is back',
        'busy': 'an install or update from before is still finishing on the clock. Wait a minute, and run this again',
    }.get(result, result)
    log = ''.join('\n   the clock says: ' + line for line in log.splitlines()[-5:])
    if result in ('went back', 'taken off', 'echod is down'):
        log += '\n   echod\'s own log: adb shell tail -50 /data/techo5-linux/echod.log'
    fail(said + log)


def wait_wifi(clock, ssid):
    note('waiting for the Wi-Fi')
    for _ in range(20):
        _, out = clock.run('ifconfig wlan0 2>/dev/null')
        m = re.search(r'inet addr:([0-9.]+)', out)
        if m:
            note('connected: %s' % m.group(1))
            return
        time.sleep(POLL)
    note('no address from %r yet. Wrong passphrase, or out of range? The clock has no 5 GHz.\n'
         '   Run this again with --wifi.' % ssid)


# ---------------------------------------------------------------------------------------------- main

def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--name', help='the name Home Assistant shows, e.g. Bedroom')
    ap.add_argument('--ssh-key', help='an SSH public key the device accepts from the start')
    ap.add_argument('--wifi', help='a Wi-Fi network to join (its passphrase is asked for)')
    ap.add_argument('--wifi-passphrase-file', help='a file holding the --wifi passphrase')
    ap.add_argument('--for-someone-else', action='store_true',
                    help='no Wi-Fi, name or key; the device starts its own setup')
    ap.add_argument('--let-home-assistant-add', action='store_true', help=LET_ADD_HELP)
    ap.add_argument('--echod', help='an echod binary you built (default: inputs/iris/echod)')
    ap.add_argument('--dry-run', action='store_true', help='check everything, send and change nothing')
    ap.add_argument('--serial', help='adb serial, when several devices are connected')
    ap.add_argument('--inputs', default=default_dir('TECHO5_INPUTS', 'inputs'),
                    help='the build inputs (default: inputs/)')
    ap.add_argument('--backups', default=default_dir('TECHO5_BACKUPS', 'backups'))
    ap.add_argument('--adb', default='adb', help='adb binary (default: adb on the PATH)')
    a = ap.parse_args(argv)
    check_gift(a, **{'--name': a.name, '--wifi': a.wifi, '--wifi-passphrase-file': a.wifi_passphrase_file,
                     '--ssh-key': a.ssh_key})
    check_let_add(a, **{'--for-someone-else': a.for_someone_else})
    if a.wifi_passphrase_file and not a.wifi:
        fail('--wifi-passphrase-file goes with --wifi')
    inputs = os.path.join(a.inputs, BOARD)

    # --------------------------------------------------------------------- 1. checks
    step('checks')
    if not shutil.which(a.adb):
        fail('adb not found: install the Android platform tools')
    ssh_pub = None
    if a.ssh_key:
        path = os.path.expanduser(a.ssh_key)
        if not os.path.isfile(path):
            fail('SSH key not found: %s' % path)
        with open(path, encoding='utf-8', errors='replace') as f:
            ssh_pub = f.read().strip()
        if not re.match(r'^(ssh|ecdsa|sk-ssh|sk-ecdsa)-\S+ \S+[^\n]*$', ssh_pub):
            fail('%s does not look like one SSH public key' % path)

    files = file_list(inputs, a.echod or os.path.join(inputs, 'echod'))
    sums = check_files(files, inputs, bool(a.echod))
    note('%d files, all as they were built' % len(files))

    serial = pick_unit(a.serial, a.adb, ('device',), BOARD_NAME)
    clock = Clock(a.adb, serial)
    check_device(clock)
    note('the clock: %s' % serial)
    changed = differing(clock, files, sums)
    installed = clock.run('[ -x /rom/etc/init.d/S99techo5 ]')[0] == 0
    note('%d of them are new to the clock' % len(changed))

    # --------------------------------------------------------------------- 2. settings
    step('settings')
    _, old_name = clock.run('cat %s/name 2>/dev/null || cat %s/name 2>/dev/null' % (STATE, OLD_STATE))
    _, old_key = clock.run('cat %s/psk 2>/dev/null' % STATE)
    settings = []  # text, path on the clock, mode
    name = api_key = None
    if a.for_someone_else:
        if old_name or old_key:
            fail('this clock already has a name or a key, which someone else would get with it. Clear it first:\n'
                 '   bash tools/linux/iris/reset-iris.sh')
        note('--for-someone-else: no name, key or Wi-Fi')
    else:
        name = ask_name(a.name, old_name or DEFAULT_NAME)
        note('name: %s' % name)
        settings.append((name + '\n', STATE + '/name', '644'))
        if a.let_home_assistant_add:
            settings.append(('', '%s/%s' % (STATE, LET_ADD_MARKER), '600'))
            note('no key: Home Assistant sets one when it adds the clock')
        else:
            api_key = old_key if valid_api_key(old_key) else new_api_key()
            note('keeping the Home Assistant key it has' if api_key == old_key else 'a new Home Assistant key')
            settings.append((api_key + '\n', STATE + '/psk', '600'))
    if ssh_pub:
        settings.append((ssh_pub + '\n', STATE + '/ssh/authorized_keys', '600'))
        note('SSH key: %s' % ssh_pub.split()[0])
    if a.wifi:
        if a.wifi_passphrase_file:
            with open(os.path.expanduser(a.wifi_passphrase_file), encoding='utf-8') as f:
                passphrase = f.read().rstrip('\r\n')
        else:
            passphrase = ask_wifi(a.wifi)
        # The file the clock's wpa_supplicant is started with (S42wifi), with the name and key in hex.
        lines = ''.join('\t%s\n' % line for line in wifi_conf(a.wifi, passphrase).splitlines())
        settings.append(('ctrl_interface=/var/run/wpa_supplicant\nap_scan=1\nupdate_config=1\n\n'
                         'network={\n%s\tkey_mgmt=WPA-PSK\n}\n' % lines, '/etc/wpa_supplicant.conf', '600'))
        note('Wi-Fi: %s' % a.wifi)

    if a.dry_run:
        for _, _, to in changed:
            note('would install %s' % to)
        note('--dry-run: nothing was sent or changed')
        return

    key_file = None
    if api_key:
        # Before the clock has it: stopped after that, this would be the only copy.
        folder = os.path.join(a.backups, BOARD + '-' + re.sub(r'[^A-Za-z0-9._-]', '_', serial))
        os.makedirs(folder, exist_ok=True)
        key_file = os.path.join(folder, 'home-assistant.key')
        write_private(key_file, api_key + '\n')

    # --------------------------------------------------------------------- 3. send
    step('send')
    stage = new_stage(clock)
    swapping = False
    try:
        if not installed:
            note('stopping Alexa, until the clock restarts')
            clock.run(STOP_ALEXA)
        send(clock, stage, changed, sums)

        # ----------------------------------------------------------------- 4. install
        step('install')
        clock.sh('umask 022; mkdir -p %s && chmod 755 /data/misc %s' % (STATE, STATE))
        if ssh_pub:
            clock.sh('umask 077; mkdir -p %s/ssh && chmod 700 %s/ssh' % (STATE, STATE))
        for text, to, mode in settings:
            put(clock, stage, text, to, mode)
        if a.let_home_assistant_add:
            clock.sh('rm -f %s/psk' % STATE)
        if name:
            clock.run('rm -f %s/name %s/psk; rmdir %s 2>/dev/null' % (OLD_STATE, OLD_STATE, OLD_STATE))
        if a.wifi:
            clock.run('wpa_cli -i wlan0 reconfigure >/dev/null 2>&1')
        note('the clock checks the files and swaps them: about half a minute')
        swapping = True
        result, log = swap(clock, stage)
        swapping = False
        if result != 'updated':
            swap_failed(result, log)
        if 'still writable' in log:
            note(log.splitlines()[-1])
    except Lost as e:
        raise Fail("%s.\n   TECHO5's files on the clock are as they were. Run this again." % e if not swapping
                   else str(e)) from None
    finally:
        # Not while the clock works with it.
        if not swapping:
            try:
                clock.run('rm -rf %s' % stage, timeout=10)
            except Fail:
                pass  # its memory is empty after a restart
    note('echod runs (PID %s)' % clock.run('pidof echod')[1])
    if a.wifi:
        wait_wifi(clock, a.wifi)

    print()
    print('== installed')
    if name:
        print('   name:   %s' % name)
    print('   device: %s' % serial)
    if api_key:
        print('   key:    %s' % api_key)
        print('           (also in %s)' % key_file)
        print()
        print('   Add it in Home Assistant as an ESPHome device, with this key.')
    if a.let_home_assistant_add:
        print()
        print(let_add_done(name))


if __name__ == '__main__':
    run_main(main)
