# Installing TECHO5 on the Lenovo Smart Clock Essential with Alexa

The **Lenovo Smart Clock Essential with Alexa** (CD-4N342Y, codename "iris") is an Amlogic A113X
clock with a 7-segment LED display, two microphones, a speaker, and four buttons. TECHO5 replaces
the Alexa software and turns it into a Home Assistant voice satellite.

> **Experimental.** Support for this clock is still being built, so expect things to change or not to work yet.
> Installed on one unit, with the factory firmware.

## Before you start

The Iris runs Buildroot (not Android). To install TECHO5, you need:

1. **Root ADB access** via a hardware unlock. The clock has no exposed USB port — you solder
   four wires to test pads on the power board to get a USB connection, then use
   [iris-unlock](https://github.com/lmaertin/iris-unlock) to write a data partition overlay
   that enables ADB root. See that repository's [HOWTO](https://github.com/lmaertin/iris-unlock/blob/main/HOWTO.md)
   for the full hardware guide.

2. **ADB** (`adb`) installed on your computer and the clock reachable over USB.

3. To build the binaries from source: on Linux, **qemu-user-static** with binfmt for ARM, git, curl, Python 3 and
   Go (or Docker); on macOS, **Docker Desktop** (or colima), git and Python 3.

4. A **2.4 GHz** Wi-Fi network. The clock's radio has no 5 GHz.

## Building

Build echod and the AirPlay, Bluetooth and SSH programs first. It takes several minutes.

techo5 has this clock's board support ([techo5#1436](https://github.com/HuskerMinion/techo5/pull/1436)), but no release
with it is out yet. Until this repository builds with one ([TECHO5_VERSION](../TECHO5_VERSION)), get a techo5 that has it,
and name it in `TECHO5_TREE`:

```bash
git clone -b iris-audio https://github.com/lmaertin/techo5.git ../techo5-iris
export TECHO5_TREE="$PWD/../techo5-iris"
```

That branch is techo5's `main` with this clock's echo cancellation, a working **Microphone gain**, and **Bass** and
**Treble**, which `main` does not have yet.

Then, from the repository's top folder:

```bash
tools/linux/iris/build-inputs.sh        # on Linux
tools/linux/iris/build-inputs-mac.sh    # on macOS
```

This builds echod for the clock, and shairport-sync, nqptp, avahi and Dropbear inside Alpine armv7, all
from source and static. BlueZ and bluez-alsa, for Bluetooth, are Alpine's own. Outputs land in `inputs/iris/`,
with their checksums, which the installer checks them against.

Both scripts run the same recipe. The Linux one was tried in Debian 13 on an ARM computer, and gave the same files as
the macOS one, byte for byte. It has not been run on an x86 computer yet.

## Installing

Connect the clock over USB (ADB) and run, from the repository's top folder:

```bash
python3 tools/install-iris.py --name "Kitchen Clock"
```

With Wi-Fi (so the clock connects without Home Assistant):

```bash
python3 tools/install-iris.py --name "Kitchen Clock" --wifi "MyNetwork"   # asks for the passphrase
```

`--dry-run` checks everything and changes nothing. `--help` lists the other options, such as `--ssh-key`.
`tools/linux/iris/install-iris.sh` takes the same ones.

The installer:

1. Checks that every file is there, as it was built, and for this clock, and that the device is one: Lenovo's
   system on it has to call itself `ClockIris`. If not, it stops, and nothing was changed
2. Asks for what it needs, and saves the Home Assistant key in `backups/iris-<serial>/`
3. Stops Alexa on a first install, and sends what differs to the clock's memory
4. Writes the name, the key and the Wi-Fi
5. Has the clock check what arrived, write it out beside the old files, and check it again. Only then it swaps them:
   - `echod` to `/rom/echod`
   - Wake word models to `/rom/usr/share/techo5/models/` (copied to `/data` when echod starts)
   - AirPlay programs (shairport-sync, nqptp, avahi) to `/rom/usr/local/bin/` and `/rom/usr/sbin/`
   - Bluetooth programs (BlueZ, bluez-alsa) to `/rom/usr/lib/techo5-bt/`
   - Dropbear SSH binary to `/rom/usr/sbin/`
   - Watchdog to `/rom/watchdog.sh`
   - Init script to `/rom/etc/init.d/S99techo5`, last
6. Starts echod, and sees that it stays up. If not, the old files come back, or, on a first install, TECHO5's are
   removed

### If it is stopped halfway

Run it again: it sends only what is missing.

- **The cable comes off, or you press Ctrl+C, before step 5**: TECHO5's files on the clock are as they were. After a
  first install that got no further, restart the clock and Alexa is back.
- **During step 5**: the clock goes on by itself.
- **The power goes during step 5**: each file is the old one or the new one, never part of one. On a first install the
  clock starts Lenovo's system, as the init script comes last.

## Adding to Home Assistant

After installation, the clock advertises itself over mDNS. In Home Assistant:

1. Go to **Settings → Devices & Services → ESPHome**
2. The clock should appear as a discovered device
3. Enter the encryption key printed by the installer (also in `backups/iris-<serial>/home-assistant.key`)

### Weather

The clock shows the weather of `weather.forecast_home`, Home Assistant's own forecast. If yours has another
name (look for `weather.` under **Developer Tools → States**), tell the clock once, under **Developer Tools →
Actions**; it remembers it:

```yaml
action: esphome.<clock>_home_weather
data:
  entity: weather.your_entity
```

°C or °F is as Home Assistant has it, unless the clock's **Temperature unit** is set.

## What you get

- Clock display with time, temperature, humidity, weekday, weather icons
- Voice assistant (wake word detection, Home Assistant Assist pipeline)
- Music playback via Music Assistant (sendspin streaming)
- AirPlay 1 and AirPlay 2 streaming, with the **AirPlay** switch in Home Assistant
- Bluetooth: play from a phone to the clock ([below](#bluetooth))
- Echo cancellation, so the wake word is heard over music and replies, and **Bass** and **Treble** in Home Assistant
  ([from the branch above](#building))
- Volume control (physical buttons and from Home Assistant / AirPlay)
- Buttons: volume, the action button (hold it for five seconds for Bluetooth pairing), and the alarm button, which
  snoozes
- Adaptive display brightness via the light sensor
- SSH access (enable in Home Assistant, then send your key with the `ssh_keys` action)

Updates do not come from Home Assistant on this clock: no release carries its program. Build and
[deploy](#updating-echod) them yourself.

Lenovo's own firmware updates are blocked while TECHO5 is installed, and nothing of Alexa's keeps running
([details](../tools/linux/iris/README.md#the-stock-programs)).

### Bluetooth

To play from a phone, turn on the clock's **Bluetooth phone** switch in Home Assistant, and choose the clock in the
phone's Bluetooth settings. The clock can be found for two minutes, its LEDs pulsing blue, and anyone nearby can pair
meanwhile. The switch stays on while the phone is connected, and turning it off disconnects it. **Bluetooth forget
phones** forgets them all. **Bluetooth pairing** is for a speaker or headphones the clock should play to.

Leave the **Bluetooth proxy** off for this: it scans on the same radio, and the phone's sound stutters.

## Updating echod

To deploy a new echod build without redoing the full install:

```bash
./build-echod.sh
./deploy.sh                                # over USB
HOST=<the clock's address> ./deploy.sh     # over SSH, without a cable
```

It sends echod, the wake word models, AirPlay's and Bluetooth's programs, the watchdog and the init script, and only
those that differ from what the clock has. SSH's own program comes with the installer only.

Over SSH, the clock has to have SSH on and your key (see [SSH access](#ssh-access)). `KEY` names another key than
`~/.ssh/id_ed25519`. The first time, `ssh` shows the clock's fingerprint and asks whether to trust it.

The clock checks everything it was sent before it replaces anything, and finishes by itself if the connection is
lost meanwhile. If the new echod does not keep running, it goes back to the old files.

### SSH access

1. In Home Assistant, turn on the clock's **SSH** switch.
2. Send your public key under **Developer Tools → Actions** with the clock's `ssh_keys` action.
3. `ssh root@<the clock's address>`

## The way back

To restore the stock Alexa firmware (ADB root stays intact):

```bash
cd tools/linux/iris
./reset-iris.sh
```

This removes all techo5 files from `/rom`, clears the data overlay, and reboots.
The stock Alexa services start again, and with them the stock firmware updates. You can install again any time.

## Troubleshooting

**Finding out what happened**: echod's log is in `/data/techo5-linux/echod.log`, and what is older in `echod.log.1`.
Both outlast a restart. Read it over SSH, or over USB:

```
adb shell tail -200 /data/techo5-linux/echod.log
```

It names networks, addresses and devices. The diagnostics on the setup page have the log with those taken out: use
them for an issue.

**No sound after a crash**: The AD82128 amplifier sometimes enters a corrupt state after echod
crashes. The watchdog (`watchdog.sh`) re-initialises the amp registers before restarting echod.
If sound is still missing after a watchdog restart, power-cycle the clock.

### The wake word is missed

Up close it is heard well. From further away the room's echo gets in the way, most of all in a tiled one. In Home
Assistant, under the clock's settings:

1. Check that **Microphone echo cancellation** and **Microphone leveling** are on, and **Microphone gain** is at 20.
   **Microphone noise reduction** helps against a fan, and can stay off otherwise.
2. Lower **Wake word threshold** from 0.85 to 0.75, or to 0.70. If the clock then wakes by itself, go back up a little.
3. Try another wake word, or put the clock nearer and not into a corner.

The log has a line for each time it was close: `wake near miss`, with the score it reached (`peak`) and the one it
needed (`cutoff`).

### Other problems

**The clock does not join the Wi-Fi**: it sees 2.4 GHz networks only.

**AirPlay stops working**: turn the **AirPlay** switch in Home Assistant off and on again, or restart the clock.

**A phone does not find the clock**: it can be found for two minutes after **Bluetooth phone** was turned on. Turn it
off and on again.

**SSH not starting**: SSH is managed by echod's security feature. It requires:
1. An encrypted Home Assistant connection (the device must have an API key)
2. The SSH switch enabled in Home Assistant
3. At least one authorized key sent via the `ssh_keys` action
