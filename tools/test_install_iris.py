#!/usr/bin/env python3
"""Offline tests for the Lenovo Smart Clock Essential (iris): install-iris.py, and swap.sh, deploy.sh and
reset-iris.sh in tools/linux/iris. No unit.

    python3 tools/test_install_iris.py

The clock is a container (Docker) with the clock's own version of busybox, a /rom and a /data. Its adb is a
stand-in that, as the clock's old adbd does, says nothing of a command that failed and ends with a command what
it left running, and that can lose the connection or damage a file on the way. Lenovo's mount and TECHO5's init script are stand-ins too; the
programs are made up, with the header the installer looks at. Without Docker those tests are skipped and say so.
"""
import contextlib
import hashlib
import importlib.util
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
_spec = importlib.util.spec_from_file_location('install_iris', os.path.join(HERE, 'install-iris.py'))
ii = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ii)
from techo5lib import Fail, valid_api_key  # noqa: E402

IMAGE = os.environ.get('TECHO5_TEST_BUSYBOX', 'busybox:1.31.1@sha256:95cf004f559831017cdf4628aaf1bb30133677be8702a8c5f2994629f637a209')
SERIAL = 'TEST0001'
ELF = b'\x7fELF\x01\x01'.ljust(18, b'\0') + b'\x28\x00'

INIT = '''#!/bin/sh
# %s
case $1 in
start)
    # Its log says what it was started with.
    head -c 200 /rom/echod | grep -a -q CRASH && exit
    printf '#!/bin/sh\\nwhile :; do /bin/sleep 1; done\\n' > /run/echod
    chmod 755 /run/echod
    start-stop-daemon -S -b -m -p /run/echod.pid -a /run/echod
    ;;
stop) killall -q echod ;;
esac
true
'''

ADB = r'''#!@@PYTHON@@
import os, subprocess, sys
D = os.path.dirname(os.path.abspath(__file__))
def state(name):
    p = os.path.join(D, name)
    return open(p).read() if os.path.exists(p) else ''
a = sys.argv[1:]
with open(os.path.join(D, 'log'), 'a') as f:
    f.write(repr(a) + '\n')
left = state('cut')
if left:
    if int(left) <= 0:
        sys.exit('error: device not found')
    open(os.path.join(D, 'cut'), 'w').write(str(int(left) - 1))
if a[:1] == ['devices']:
    print('List of devices attached\n@@SERIAL@@ device product:x model:y')
    sys.exit()
if a[:1] == ['-s']:
    a = a[2:]
C = ['docker', 'exec', '-i', state('container')]
if a[0] == 'shell':
    r = subprocess.run(C + ['sh', '-c', 'sh -c "$1"; trap "" HUP; kill -HUP -$$', '-', a[1]], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    sys.stdout.buffer.write(r.stdout.replace(b'\n', b'\r\n'))
elif a[0] == 'push':
    data = open(a[1], 'rb').read()
    if state('damage') and state('damage') in a[1]:
        data = data[:-1]
    r = subprocess.run(C + ['sh', '-c', 'cat > ' + a[2]], input=data)
    sys.exit(r.returncode)
elif a[0] == 'get-serialno':
    print('@@SERIAL@@')
'''


def write(path, data, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'wb') as f:
        f.write(data if isinstance(data, bytes) else data.encode())
    os.chmod(path, mode)


def sha(data):
    return hashlib.sha256(data).hexdigest()


class Tree(unittest.TestCase):
    """A repository of its own, with the real scripts, and programs that are not."""

    def setUp(self):
        self.dir = tempfile.mkdtemp(prefix='iris test ')  # a space, as in many a folder's name
        self.addCleanup(shutil.rmtree, self.dir)
        self.board = os.path.join(self.dir, 'tools', 'linux', 'iris')
        shutil.copytree(ii.BOARD_DIR, self.board)
        for f in ('install-iris.py', 'techo5lib.py'):
            shutil.copy(os.path.join(HERE, f), os.path.join(self.dir, 'tools', f))
        self.inputs = os.path.join(self.dir, 'inputs', 'iris')
        self.build('one')
        p = mock.patch.object(ii, 'BOARD_DIR', self.board)
        p.start()
        self.addCleanup(p.stop)

    def build(self, version, echod=b''):
        v = version.encode()
        self.sums = {'echod': {}, 'programs': {}}
        self.program('echod', ELF + echod + ii.ECHOD_MARK + v)
        self.program('models/alexa.tflite', b'\0\0\0\0TFL3' + v)
        self.program('models/alexa.json', b'{}')
        for p in ('airplay/bin/avahi-daemon', 'airplay/bin/techo5-shairport-sync', 'airplay/bin/techo5-nqptp',
                  'ssh/bin/dropbearmulti', 'bluetooth/bluetoothd', 'bluetooth/libz.so.1'):
            self.program(p, ELF + p.encode() + v)
        write(os.path.join(self.board, 'S99techo5'), INIT % version, 0o755)
        write(os.path.join(self.board, 'watchdog.sh'), '#!/bin/sh\n# %s\n' % version, 0o755)

    def program(self, rel, data):
        write(os.path.join(self.inputs, *rel.split('/')), data)
        part = 'echod' if rel == 'echod' or rel.startswith('models/') else 'programs'
        self.sums[part][rel] = sha(data)
        write(os.path.join(self.inputs, 'SHA256SUMS.' + part),
              ''.join('%s  %s\n' % (s, r) for r, s in self.sums[part].items()))

    def files(self, echod=None):
        return ii.file_list(self.inputs, echod or os.path.join(self.inputs, 'echod'))

    def wanted(self):
        """What the clock has when it is all there: path to contents and mode."""
        out = {}
        for path, mode, to in self.files():
            with open(path, 'rb') as f:
                out[to] = (sha(f.read()), mode)
        return out


class Files(Tree):
    def refused(self, *words, echod=None):
        with self.assertRaises(Fail) as e:
            ii.check_files(self.files(echod), self.inputs, bool(echod))
        for w in words:
            self.assertIn(w, str(e.exception))

    def test_whole(self):
        self.assertEqual(len(ii.check_files(self.files(), self.inputs)), len(self.files()))

    def test_the_init_script_is_last(self):
        self.assertEqual(self.files()[-1][2], '/rom/etc/init.d/S99techo5')

    def test_reset_removes_all_of_it(self):
        with open(os.path.join(self.board, 'reset-iris.sh')) as f:
            reset = f.read()
        for _, _, to in self.files():
            parts = to.split('/')
            self.assertTrue(any('/'.join(parts[:n]) in re.findall(r'/rom/[^ "]+', reset)
                                for n in range(3, len(parts) + 1)), to)

    def test_missing(self):
        for rel in ('echod', 'bluetooth/libz.so.1', 'airplay/bin/techo5-nqptp'):
            self.build('one')
            os.remove(os.path.join(self.inputs, *rel.split('/')))
            self.refused(os.path.basename(rel), 'is missing')
        self.build('one')
        shutil.rmtree(os.path.join(self.inputs, 'models'))
        self.refused('alexa.tflite is missing')

    def test_changed_cut_short_or_not_ours(self):
        p = os.path.join(self.inputs, 'airplay', 'bin', 'techo5-nqptp')
        write(p, ELF + b'another')
        self.refused('techo5-nqptp is not as it was built')
        self.build('one')
        os.truncate(os.path.join(self.inputs, 'echod'), 0)
        self.refused('is not as it was built', 'is not echod for this clock')
        self.build('one')
        write(os.path.join(self.inputs, 'bluetooth', 'stray'), ELF)
        self.refused('stray did not come with the build')

    def test_for_another_machine(self):
        self.program('ssh/bin/dropbearmulti', b'\x7fELF\x02\x01'.ljust(18, b'\0') + b'\x3e\x00')
        self.refused('dropbearmulti is not a program for 32-bit ARM')
        self.build('one')
        self.program('echod', ELF + b'Echo Dot')
        self.refused('is not echod for this clock')

    def test_windows_line_ends(self):
        write(os.path.join(self.board, 'S99techo5'), '#!/bin/sh\r\n')
        self.refused('S99techo5 has Windows line ends')

    def test_no_or_damaged_checksums(self):
        write(os.path.join(self.inputs, 'SHA256SUMS.echod'), 'x\n')
        self.refused('is damaged')
        os.remove(os.path.join(self.inputs, 'SHA256SUMS.programs'))
        write(os.path.join(self.inputs, 'SHA256SUMS.echod'), '')
        self.refused('SHA256SUMS.programs is missing')

    def test_an_echod_of_ones_own(self):
        own = os.path.join(self.dir, 'mine')
        write(own, ELF + ii.ECHOD_MARK + b'mine')
        os.remove(os.path.join(self.inputs, 'echod'))
        self.assertIn(own, ii.check_files(self.files(own), self.inputs, True))
        write(own, ELF + b'Echo Dot')
        self.refused('is not echod for this clock', echod=own)


@unittest.skipUnless(shutil.which('docker') or os.environ.get('CI'), 'needs Docker')
class Clock(Tree):
    ROM = '8m'

    def setUp(self):
        super().setUp()
        r = subprocess.run(['docker', 'run', '-d', '--rm', '--init', '-e', 'PATH=/stub:/bin:/usr/bin:/sbin:/usr/sbin',
                            '--tmpfs', '/rom:exec,size=' + self.ROM, '--tmpfs', '/data:exec', '--tmpfs', '/tmp:exec',
                            '--tmpfs', '/run:exec', IMAGE, '/bin/sleep', '1200'], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError('docker run %s failed: %s' % (IMAGE, r.stderr.strip()))
        self.container = r.stdout.strip()
        self.addCleanup(subprocess.run, ['docker', 'rm', '-f', self.container], capture_output=True)
        self.sh(r'''mkdir -p /stub /state /rom/etc/init.d /rom/usr/bin /data/misc
printf 'ro.product.brand=Lenovo\nro.product.device=ClockIris\n' > /rom/etc/build.prop
echo lenovo > /rom/usr/bin/tonly_base
cat > /stub/mount <<'EOF'
#!/bin/sh
[ ! -e /state/norw ] || exit 1
# As the kernel does: not read-only while a program has a file open that was deleted or replaced.
if [ "$2" = remount,ro ] && ls -l /proc/[0-9]*/fd 2>/dev/null | grep -q -e '-> /rom/.* (deleted)'; then
    exit 1
fi
echo "$2" > /state/rom
EOF
printf '#!/bin/sh\nexec /bin/sleep 0.2\n' > /stub/sleep
printf '#!/bin/sh\n/bin/sleep 0.1\nexec /bin/setsid "$@"\n' > /stub/setsid
printf '#!/bin/sh\necho "$@" >> /state/wpa_cli\n' > /stub/wpa_cli
printf '#!/bin/sh\necho "          inet addr:192.0.2.7  Bcast:192.0.2.255"\n' > /stub/ifconfig
cat > /stub/mv <<'EOF'
#!/bin/sh
# /state/power: the power goes at this many moves from now.
if [ -e /state/power ]; then
    n=$(($(cat /state/power) - 1))
    echo $n > /state/power
    [ $n -gt 0 ] || { rm /state/power; kill -9 $PPID; exit; }
fi
exec /bin/mv "$@"
EOF
chmod 755 /stub/*''')
        self.adb_dir = os.path.join(self.dir, 'adb')
        self.adb = os.path.join(self.adb_dir, 'adb')
        write(self.adb, ADB.replace('@@PYTHON@@', sys.executable).replace('@@SERIAL@@', SERIAL), 0o755)
        self.set('container', self.container)
        for name, value in (('POLL', 0.1), ('SWAP_POLLS', 150)):
            p = mock.patch.object(ii, name, value)
            p.start()
            self.addCleanup(p.stop)

    def set(self, name, value):
        write(os.path.join(self.adb_dir, name), str(value))

    def calls(self):
        with open(os.path.join(self.adb_dir, 'log')) as f:
            return f.read().splitlines()

    def sh(self, script, check=True):
        r = subprocess.run(['docker', 'exec', '-i', self.container, 'sh', '-c', script], capture_output=True, text=True)
        if check:
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        return r.stdout.strip()

    def install(self, *args, name='Bedroom'):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            ii.main(['--adb', self.adb, '--inputs', os.path.dirname(self.inputs), '--backups',
                     os.path.join(self.dir, 'backups')] + (['--name', name] if name else []) + list(args))
        return out.getvalue()

    def refused(self, *args, says='', **kw):
        with self.assertRaises(Fail) as e:
            self.install(*args, **kw)
        self.assertIn(says, str(e.exception))
        return str(e.exception)

    def on_clock(self):
        """Every file on /rom that is not Lenovo's: path to contents and mode."""
        out = {}
        for line in self.sh(r"find /rom -type f ! -name build.prop ! -name tonly_base -exec sh -c "
                            r"'echo $(sha256sum < $1 | cut -c1-64) $(stat -c %a $1) $1' - {} \;").splitlines():
            s, mode, path = line.split(' ', 2)
            out[path] = (s, mode)
        return out

    def settled(self):
        """After a swap that may still be running."""
        for _ in range(200):
            if not self.sh('ps | grep "[s]wap.sh"', check=False):
                return
            time.sleep(0.1)
        self.fail('swap.sh does not end')

    def assertInstalled(self):
        self.assertEqual(self.on_clock(), self.wanted())
        self.assertTrue(self.sh('pidof echod', check=False), 'echod does not run')
        self.assertEqual(self.sh('cat /state/rom'), 'remount,ro')
        self.assertEqual(self.sh('ls /tmp'), '')


class OnTheClock(Clock):
    # ------------------------------------------------------------------------------------------ installing

    def test_first_install(self):
        out = self.install()
        self.assertInstalled()
        self.assertEqual(self.sh('cat /data/misc/echolocal/name'), 'Bedroom')
        key = self.sh('cat /data/misc/echolocal/psk')
        self.assertTrue(valid_api_key(key))
        self.assertEqual(self.sh('stat -c %a /data/misc/echolocal/psk'), '600')
        self.assertIn(key, out)
        with open(os.path.join(self.dir, 'backups', 'iris-' + SERIAL, 'home-assistant.key')) as f:
            self.assertEqual(f.read().strip(), key)

    def test_update_sends_what_differs_and_keeps_the_settings(self):
        self.install()
        key = self.sh('cat /data/misc/echolocal/psk')
        self.build('two')
        open(os.path.join(self.adb_dir, 'log'), 'w').close()
        self.install(name='Kitchen')
        self.assertInstalled()
        self.assertEqual(self.sh('cat /data/misc/echolocal/name'), 'Kitchen')
        self.assertEqual(self.sh('cat /data/misc/echolocal/psk'), key)
        self.assertFalse([c for c in self.calls() if "'push'" in c and 'alexa.json' in c])
        # And once more, with nothing to send.
        self.install(name='Kitchen')
        self.assertInstalled()

    def test_settings(self):
        name = "Lukas' \"clock\" $(id)"
        pw = os.path.join(self.dir, 'pw')
        write(pw, 'correct horse\n')
        pub = os.path.join(self.dir, 'key.pub')
        write(pub, "ssh-ed25519 AAAA it's mine\n")
        self.sh('mkdir -p /data/misc/techo5; echo old > /data/misc/techo5/name')
        out = self.install('--wifi', 'My Net', '--wifi-passphrase-file', pw, '--ssh-key', pub, name=name)
        self.assertEqual(self.sh('cat /data/misc/echolocal/name'), name)
        self.assertEqual(self.sh('cat /data/misc/echolocal/ssh/authorized_keys'), "ssh-ed25519 AAAA it's mine")
        conf = self.sh('cat /etc/wpa_supplicant.conf')
        self.assertIn('ssid=' + b'My Net'.hex(), conf)
        self.assertNotIn('correct horse', conf + ''.join(self.calls()))
        self.assertEqual(self.sh('stat -c %a /etc/wpa_supplicant.conf'), '600')
        self.assertIn('reconfigure', self.sh('cat /state/wpa_cli'))
        self.assertIn('192.0.2.7', out)
        self.sh('[ ! -e /data/misc/techo5 ]')

    def test_wifi_passphrase_typed_in(self):
        pw = os.path.join(self.dir, 'pw')
        write(pw, 'correct horse\n')
        self.install('--wifi', 'My Net', '--wifi-passphrase-file', pw)
        from_file = self.sh('cat /etc/wpa_supplicant.conf; rm /etc/wpa_supplicant.conf')
        with mock.patch('getpass.getpass', return_value='correct horse') as asked:
            out = self.install('--wifi', 'My Net')
        asked.assert_called_once()
        self.assertEqual(self.sh('cat /etc/wpa_supplicant.conf'), from_file)
        self.assertNotIn('correct horse', out + ''.join(self.calls()))
        with mock.patch('getpass.getpass', return_value='short'):
            self.refused('--wifi', 'My Net', says='a WPA passphrase is 8 to 63 characters')

    def test_let_home_assistant_add(self):
        out = self.install('--let-home-assistant-add')
        self.sh('[ -e /data/misc/echolocal/%s ] && [ ! -e /data/misc/echolocal/psk ]' % ii.LET_ADD_MARKER)
        self.assertIn('Discovered', out)

    def test_for_someone_else(self):
        self.install('--for-someone-else', name=None)
        self.assertInstalled()
        self.assertEqual(self.sh('ls /data/misc/echolocal'), '')
        self.sh('echo Bedroom > /data/misc/echolocal/name')
        self.refused('--for-someone-else', name=None, says='already has a name or a key')

    def test_dry_run(self):
        self.assertIn('would install /rom/echod', self.install('--dry-run'))
        self.assertEqual(self.on_clock(), {})
        self.assertFalse([c for c in self.calls() if "'push'" in c])

    def test_the_shell_installer(self):
        r = subprocess.run(['bash', os.path.join(self.board, 'install-iris.sh'), '--name', 'Living room', '--wifi',
                            'My Net', '--wifi-pass', 'correct horse', '--binary', os.path.join(self.inputs, 'echod')],
                           capture_output=True, text=True, env=dict(os.environ, PATH=self.adb_dir + ':' + os.environ['PATH']))
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertInstalled()
        self.assertEqual(self.sh('cat /data/misc/echolocal/name'), 'Living room')
        self.assertNotIn('correct horse', ''.join(self.calls()))

    # ------------------------------------------------------------------------------------------ refusing

    def test_another_device(self):
        for prop in ('ro.product.device=ClockSomething', 'ro.product.device=NotClockIris', 'x=ClockIris', ''):
            self.sh("echo '%s' > /rom/etc/build.prop" % prop)
            self.refused(says='this is not a Lenovo Smart Clock Essential with Alexa')
        self.sh('rm /rom/etc/build.prop')
        self.refused(says='this is not a Lenovo Smart Clock Essential with Alexa')
        self.assertEqual(self.on_clock(), {})
        self.assertFalse([c for c in self.calls() if "'push'" in c])
        self.assertEqual(self.sh('ls /data/misc /tmp /state'), '/data/misc:\n\n/state:\n\n/tmp:')

    def test_bad_files_send_nothing(self):
        os.truncate(os.path.join(self.inputs, 'bluetooth', 'bluetoothd'), 10)
        self.refused(says='is not as it was built')
        self.assertFalse(os.path.exists(os.path.join(self.adb_dir, 'log')))

    # ------------------------------------------------------------------------------------------ going wrong

    def test_damaged_on_the_way(self):
        for f, says in (('techo5-nqptp', 'techo5-nqptp arrived damaged'), ('manifest', '/manifest'),
                        ('swap.sh', '/swap.sh')):
            self.set('damage', f)
            self.refused(says=says)
            self.assertEqual(self.on_clock(), {}, f)
        self.set('damage', '')
        self.install()
        self.assertInstalled()

    def test_rom_not_writable(self):
        self.sh('touch /state/norw')
        self.refused(says='/rom cannot be written')
        self.assertEqual(self.on_clock(), {})

    def test_echod_that_ends_goes_back(self):
        self.install()
        old = self.on_clock()
        self.build('two', echod=b'CRASH')
        self.refused(says='The clock is back on the old one')
        self.assertEqual(self.on_clock(), old)
        self.assertTrue(self.sh('pidof echod', check=False))
        self.assertEqual(self.sh('cat /state/rom'), 'remount,ro')

    def test_echod_that_ends_on_a_first_install_is_taken_off(self):
        self.build('one', echod=b'CRASH')
        self.refused(says="TECHO5's files are off the clock again")
        self.assertEqual(self.on_clock(), {})
        self.assertEqual(self.sh('cat /rom/usr/bin/tonly_base'), 'lenovo')

    def test_connection_lost_anywhere(self):
        self.install()
        total = len(self.calls())
        old = self.wanted()
        cuts = sorted(set(range(1, total, 5)) | set(range(total - 6, total)))
        for i, cut in enumerate(cuts):
            with self.subTest(cut=cut, of=total):
                self.build('build %d' % i)
                self.set('cut', cut)
                with mock.patch.object(ii, 'SWAP_POLLS', 3):
                    with contextlib.suppress(Fail):
                        self.install()
                self.settled()
                self.set('cut', '')
                now = self.on_clock()
                self.assertIn(now, (old, self.wanted()))
                self.assertTrue(self.sh('pidof echod', check=False))
                self.install()
                self.assertInstalled()
                old = self.wanted()

    def test_two_at_once(self):
        self.install()
        self.sh('/bin/sleep 60 & echo $! > ' + ii.SWAP_LOCK)
        self.build('two')
        self.refused(says='still finishing on the clock')

    def swap_with_power_cut(self, n):
        """swap.sh by itself, with the power gone at its nth move. Whether it got that far."""
        lines = []
        self.sh('rm -rf /tmp/s; mkdir /tmp/s')
        for i, (path, mode, to) in enumerate(self.files(), 1):
            with open(path, 'rb') as f:
                data = f.read()
            subprocess.run(['docker', 'exec', '-i', self.container, 'sh', '-c', 'cat > /tmp/s/%d' % i], input=data, check=True)
            lines.append('%d %s %s %s\n' % (i, sha(data), mode, to))
        for name, data in (('manifest', ''.join(lines).encode()), ('swap.sh', open(ii.BOARD_DIR + '/swap.sh', 'rb').read())):
            subprocess.run(['docker', 'exec', '-i', self.container, 'sh', '-c', 'cat > /tmp/s/' + name], input=data, check=True)
        self.sh('echo %d > /state/power; sh /tmp/s/swap.sh; rm -f /state/power' % n, check=False)
        cut = not self.sh('cat /tmp/s/result 2>/dev/null', check=False)
        # A restart: the memory is empty, and no program runs.
        self.sh('killall -q echod; rm -rf /tmp/* /run/*', check=False)
        return cut

    def test_power_cut_on_a_first_install(self):
        new = self.wanted()
        order = [to for _, _, to in self.files()]
        for n in range(1, len(order) + 1):
            with self.subTest(move=n):
                self.sh('rm -rf /rom/echod /rom/watchdog.sh /rom/usr/share /rom/usr/sbin /rom/usr/local /rom/usr/lib '
                        '/rom/etc/*.conf /rom/etc/init.d/* /rom/.techo5-*')
                self.assertTrue(self.swap_with_power_cut(n))
                now = {p: v for p, v in self.on_clock().items() if '/.techo5-' not in p}
                self.assertEqual(now, {p: new[p] for p in order[:n - 1]})
                self.assertNotIn('/rom/etc/init.d/S99techo5', now)  # so Lenovo's system starts
        self.install()
        self.assertInstalled()

    def test_power_cut_on_an_update(self):
        self.install()
        old = self.wanted()
        for n in range(1, len(old) + 1, 2):
            with self.subTest(move=n):
                self.build('build %d' % n)
                new = self.wanted()
                self.assertTrue(self.swap_with_power_cut(n))
                now = {p: v for p, v in self.on_clock().items() if '/.techo5-' not in p}
                self.assertEqual(set(now), set(new))
                for p in now:
                    self.assertIn(now[p], (old[p], new[p]), p)
                self.install()
                self.assertInstalled()
                old = new

    # ------------------------------------------------------------------------------------------ the other scripts

    def script(self, name, *args, stdin=''):
        r = subprocess.run(['bash', os.path.join(self.board, name)] + list(args), input=stdin, capture_output=True,
                           text=True, env=dict(os.environ, HOST='', PATH=self.adb_dir + ':' + os.environ['PATH']))
        return r.returncode, r.stdout + r.stderr

    def test_deploy(self):
        st, out = self.script('deploy.sh')
        self.assertIn('not installed on this clock yet', out)
        self.install()
        ssh = self.wanted()['/rom/usr/sbin/dropbearmulti']
        self.build('two')
        st, out = self.script('deploy.sh')
        self.assertEqual(st, 0, out)
        self.assertEqual(self.on_clock(), dict(self.wanted(), **{'/rom/usr/sbin/dropbearmulti': ssh}))
        st, out = self.script('deploy.sh')
        self.assertIn('up to date', out)
        old = self.on_clock()
        self.build('three', echod=b'CRASH')
        st, out = self.script('deploy.sh')
        self.assertNotEqual(st, 0)
        self.assertIn('back on the old one', out)
        self.assertEqual(self.on_clock(), old)

    def test_deploy_and_reset_refuse_another_device(self):
        self.install()
        old = self.on_clock()
        self.build('two')
        self.sh('echo ro.product.device=Other > /rom/etc/build.prop; mkdir -p /data/overlay/upper/etc')
        for name in ('deploy.sh', 'reset-iris.sh'):
            st, out = self.script(name, stdin='y\n')
            self.assertNotEqual(st, 0, name)
            self.assertIn('this is not a Smart Clock Essential with Alexa', out)
        self.assertEqual(self.on_clock(), old)
        self.sh('[ -d /data/overlay/upper/etc ]')

    def test_deploy_refuses_another_devices_echod(self):
        self.program('echod', ELF + b'Echo Dot')
        self.assertIn("is not the Iris's echod", self.script('deploy.sh')[1])

    def test_reset(self):
        self.install()
        st, out = self.script('reset-iris.sh', '--no-reboot', stdin='y\n')
        self.assertEqual(st, 0, out)
        self.assertEqual(self.on_clock(), {})
        self.assertEqual(self.sh('cat /rom/usr/bin/tonly_base; ls /data/misc'), 'lenovo')
        self.assertEqual(self.sh('cat /state/rom'), 'remount,ro')

    def test_reset_while_the_init_scripts_helpers_run(self):
        self.install()
        with open(os.path.join(ii.HERE, 'linux', 'iris', 'S99techo5'), 'rb') as f:  # the real one
            subprocess.run(['docker', 'exec', '-i', self.container, 'sh', '-c', 'cat > /rom/etc/init.d/S99techo5'],
                           input=f.read(), check=True)
        # It waits for a network, which there is none of here, with the script open.
        self.sh('mkdir -p /data/overlay/upper/etc; start-stop-daemon -S -q -b -m -p /run/techo5-ntp.pid -a /bin/sh -- '
                '/rom/etc/init.d/S99techo5 sync-ntp; /bin/sleep 0.5; ps | grep -q "[S]99techo5 sync-ntp"')
        st, out = self.script('reset-iris.sh', '--no-reboot', stdin='y\n')
        self.assertEqual(st, 0, out)
        self.assertEqual(self.sh('ps | grep "[S]99techo5"', check=False), '')
        self.assertEqual(self.sh('cat /state/rom'), 'remount,ro')
        self.assertEqual(self.on_clock(), {})
        self.assertEqual(self.sh('ls /data/overlay/upper'), '')

    def test_reset_when_rom_stays_writable(self):
        self.install()
        # Somebody else's program, which nothing here stops.
        self.sh('mkdir -p /data/overlay/upper/etc; /bin/sleep 300 < /rom/watchdog.sh > /dev/null 2>&1 &')
        st, out = self.script('reset-iris.sh', '--no-reboot', stdin='y\n')
        self.assertEqual(st, 0, out)
        self.assertIn('still writable, until the next reboot', out)
        self.assertEqual(self.on_clock(), {})
        self.assertEqual(self.sh('ls /data/overlay/upper'), '')

    def test_reset_when_rom_is_not_writable(self):
        self.install()
        old = self.on_clock()
        self.sh('mkdir -p /data/overlay/upper/etc; touch /state/norw')
        st, out = self.script('reset-iris.sh', '--no-reboot', stdin='y\n')
        self.assertNotEqual(st, 0)
        self.assertIn('/rom cannot be written', out)
        self.assertEqual(self.on_clock(), old)
        self.sh('[ -d /data/overlay/upper/etc ]')


class FullFlash(Clock):
    """/rom with room for one copy of the files, not for two."""
    ROM = '300k'

    def test_full(self):
        self.build('one', echod=b'.' * 100000)
        self.install()
        old = self.on_clock()
        self.build('two', echod=b'.' * 200000)
        self.refused(says='/rom/echod could not be written')
        self.assertEqual(self.on_clock(), old)
        self.assertTrue(self.sh('pidof echod', check=False))


if __name__ == '__main__':
    unittest.main()
