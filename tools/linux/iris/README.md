# TECHO5 on the Lenovo Smart Clock Essential with Alexa (iris)

The Lenovo Smart Clock Essential with Alexa (CD-4N342Y) is a compact voice clock: an Amlogic
A113X AXG (four Cortex-A53 cores, 512 MB), a 7-segment LED display driven by an IS31FL3279, two
PDM microphones, a speaker behind an AD82128 (ESMT) amplifier, volume/action/alarm
buttons, a hardware mute switch, and an STK3311 light sensor. TECHO5 runs on it with the Dot build
(`layout.Iris`, build tag `dot,iris`) on Lenovo's stock 4.9.113 kernel.

Status: **experimental**, support for this clock is still being built. Installed on one unit, with the factory
firmware. Display, speaker, microphones, all four buttons, light sensor, WiFi,
AirPlay 1 and 2, music from a phone over Bluetooth, SSH (Dropbear), and Home Assistant integration are all
functional. Playing from the clock to a Bluetooth speaker has not been tried.

## Prerequisites

The Iris runs Buildroot, not Android. Before installing TECHO5 you need root ADB access, which
requires a hardware unlock:

1. Solder a USB connection to the 4 test pads on the power board
2. Use [iris-unlock](https://github.com/lmaertin/iris-unlock) to gain root via the Amlogic USB
   burn mode and optionally unlock the bootloader

See the [iris-unlock repository](https://github.com/lmaertin/iris-unlock) for the full unlock
guide and pad locations.

## How it boots

The Iris has no A/B slots. Its NAND flash holds a UBI volume (`/dev/ubi0_0`) mounted read-only at
`/rom`, with a persistent overlayfs layer at `/data/overlay/upper` providing writes to `/etc`,
`/usr` and other system paths. The stock init system is Buildroot's, with SysV-style scripts in
`/etc/init.d/`.

TECHO5's init script (`S99techo5`) runs last:

1. Stops the stock Alexa services and Lenovo daemons (ledscreen, MRMApp, tonly_*), and keeps the stock updater from
   starting ([below](#the-stock-programs))
2. Disables the unused Ethernet interface to free CPU
3. Sets up WiFi (wpa_supplicant) and syncs NTP
4. Starts Bluetooth audio (BlueZ and bluez-alsa) once the controller is there, in place of the stock bluetoothd
5. Creates Dropbear SSH symlinks and pre-generates host keys
6. Sets up AirPlay (shairport-sync, nqptp)
7. Starts `echod`, which takes over the display, speaker, buttons and microphones. Its log is
   `/data/techo5-linux/echod.log`, as on an Echo Dot
8. Starts a watchdog that restarts echod if it dies, and keeps the log to 1 MB, with the part before it in
   `echod.log.1`

### The stock programs

A stock update would replace the system TECHO5 lives in. `S99techo5` removes `tonly_ota` (Lenovo's updater),
`swupdate` (what it installs with) and `ffs_test_server` (Amazon's Wi-Fi setup) from the overlay, so that they do not
start at boot either. `/rom` keeps them, and `reset-iris.sh` brings them back with the rest of the stock system.

Lenovo's `tonlymain_Lv1.sh` starts the rest at boot, some of it only after `S99techo5` has run. So the script keeps
looking for Alexa's and Lenovo's programs for about a minute and a half and ends them. `eipcd`, `cm_acfg`, `tl_acfg` and
`StateMach` go last, with `tonlymain_Lv1.sh` itself, which waits for them while it sets up the system. After about
two minutes only `input_eventd` and `usb_monitor` are left. They do not use the network.

## Hardware map

| Subsystem | Hardware | Interface | Notes |
| --- | --- | --- | --- |
| SoC | Amlogic A113X AXG | 4× Cortex-A53 (aarch64 kernel, armhf userland) | 512 MB RAM |
| Display | IS31FL3279 | I2C bus 0 at 0x34 | 7-segment clock + weather + 5 RGB LEDs |
| Speaker | AD82128 (ESMT) | I2C bus 0 at 0x2d, PCM on hw:0,0 | Kernel driver: sn5805 |
| Microphones | 2, PDM | hw:0,1, S32_LE, 4 channels | On the first two channels; the other two have nothing on them ([sound](#sound)) |
| WiFi | BCM43430A1 (AP6212A) | SDIO | 2.4 GHz only, Broadcom's dhd driver |
| Bluetooth | The same chip | UART /dev/ttyS1 | Attached by brcm_patchram_plus; BlueZ and bluez-alsa are newer than the stock ones, in `/rom/usr/lib/techo5-bt` |
| Light sensor | STK3311 | I2C bus 1 at 0x48 | Ambient light + proximity via IIO |
| Buttons | 4× GPIO | Vol- (417), Vol+ (418), Action (504), Alarm (411) | |
| Mute switch | Hardware | Back of device | Cuts mic + display mute icon, not readable in software |

## Sound

This is echod's part, in techo5 (`device_iris.go`, `eq_iris.go`). techo5's
`main` does not have all of it yet: [the branch the guide names](../../../docs/install-iris.md#building) does.

**Microphones.** Samples fill all 32 bits, and a quiet room reads -79 dBFS. echod brings them up 12 dB, and **Microphone
gain** moves that. More would leave no room for the clock's own sound, which reaches the microphones about 4 dB over
what the speaker is sent.

**Echo cancellation.** echod takes what the clock plays out of what its microphones hear, so that the wake word is heard
over music and replies. It goes by its own copy of the sound. The card has a loopback too, `hw:0,2`, which Lenovo's
system records, but at 16 kHz that folds everything above 8 kHz back into the speech. Measured on one clock with noise:

| Reference | Echo taken off |
| --- | --- |
| The card's loopback, best possible filter | 13 dB |
| echod's own copy, best possible filter of the same length | 23 dB |
| echod's own copy, its canceller after a few seconds | 20 to 23 dB |

Only the **Built-in** canceller is there. WebRTC's needs a helper program that is not built for this clock.

**Speaker.** An EQ made for this speaker is always on. It is close to the stock firmware's, within about 1.5 dB, and
takes down the speaker's resonance at 2 kHz. **Bass** and **Treble** in Home Assistant work on top of it. **Speaker EQ**
and **Clearer speech** are not offered: they belong to the Echo devices' tuning.

## Building

Build echod and the AirPlay, Bluetooth and SSH programs first (outputs to `inputs/iris/`):

```bash
cd tools/linux/iris
./build-inputs.sh        # Linux: needs qemu-user-static with binfmt for arm, git, curl, python3 and Go (or Docker)
./build-inputs-mac.sh    # macOS: needs Docker Desktop (or colima), running
```

For all but echod, both run the same recipe, `build-inputs-alpine.sh`, inside Alpine armv7:
shairport-sync, nqptp, avahi and
Dropbear from source, linked statically, since the clock's own system is glibc and Alpine is musl. The
versions of shairport-sync and nqptp, and the patches for them, are the ones techo5 uses.

BlueZ and bluez-alsa are Alpine's packages, as in techo5's own images. The clock's (5.49 and 1.2.0) are too old:
echod talks to bluez-alsa over D-Bus, which 1.2.0 does not have. They come with their libraries and musl's loader.

## Installing

After unlocking with [iris-unlock](https://github.com/lmaertin/iris-unlock) and building, from the repository's top
folder:

```bash
python3 tools/install-iris.py --name "Kitchen Clock" --wifi "MyNetwork"   # asks for the passphrase
```

The [guide](../../../docs/install-iris.md#installing) has the steps. `install-iris.py` (over USB) and `deploy.sh` (over
USB or SSH) put the same files on the clock, the ones listed in `files`, and both leave the last step to `swap.sh`. That
runs on the clock, and goes on if the connection is lost:

1. It checks every file that arrived against its checksum. If one is damaged, nothing changes
2. It writes them out on `/rom` beside the old ones, and reads them back. If the flash is full or fails, they are
   removed again
3. It stops TECHO5, and each new file takes its target's place in one step, the init script last
4. It starts echod. If that does not stay up for ten seconds, the old files come back

`tools/test_install_iris.py` runs all of this on a simulated clock (busybox in Docker), with the connection lost and the
power cut at one step after the other.

## Building echod

`build-inputs.sh` and `build-inputs-mac.sh` build it too. On its own, into `inputs/iris/echod`:

```bash
./build-echod.sh
```

It builds the techo5 release [TECHO5_VERSION](../../../TECHO5_VERSION) names, or the checkout in `TECHO5_TREE`. That
has to have the Iris's board support, or the script stops: `go build -tags dot,iris` on another gives the Echo Dot's
program. It needs Go, or else Docker.

The Iris userspace is armhf (32-bit ARM) despite the aarch64 kernel.

## Files

| Path | What |
| --- | --- |
| `build-inputs.sh` | Builds echod and the AirPlay, Bluetooth and SSH programs into `inputs/iris/` (Linux) |
| `build-inputs-mac.sh` | The same on macOS, with Docker |
| `build-inputs-alpine.sh` | The recipe both of them run for all but echod, with the versions |
| `build-echod.sh` | Builds echod for the Iris into `inputs/iris/echod`, and fetches the wake word models |
| `fetch-models.py` | Fetches the wake word models techo5 names into `inputs/iris/models/` (run by `build-echod.sh`) |
| [`install-iris.py`](../../install-iris.py) | The installer, over USB |
| `install-iris.sh` | Runs it |
| `files` | What goes on the clock, and where |
| `swap.sh` | Runs on the clock for `install-iris.py` and `deploy.sh`: checks the files, swaps them, and goes back if echod does not run |
| [`test_install_iris.py`](../../test_install_iris.py) | Their tests |
| `deploy.sh` | Updates echod, wake word models, AirPlay, Bluetooth, watchdog and init script, over USB or SSH (`HOST=<address>`) |
| `reset-iris.sh` | Reset device to stock Alexa (keeps root/unlock intact) |
| `S99techo5` | Init script for `/rom/etc/init.d/` |
| `watchdog.sh` | Restarts echod when it dies, and sets the amplifier up again; keeps the log short |
| `overlay/etc/techo5/device.conf` | Board identity and boot configuration, for techo5's boot scripts. The installers do not use it |
| `overlay/etc/avahi-dbus.conf` | D-Bus policy for avahi-daemon |
| `overlay/etc/bluealsa-dbus.conf` | D-Bus policy for bluealsa |
| `overlay/etc/bluetooth-main.conf` | bluetoothd's settings |

## Known issues

- Tried on one unit only.
- The stock kernel and its services leave little CPU to spare. AirPlay and Music Assistant play smoothly since their
  lead fits the clock's short playback buffer (683 ms), but a load beside them can still be heard.
- An echod that hangs is not restarted, only one that has ended.
- No updates from Home Assistant: no release carries a build for this clock.
- The wake word is harder to catch from across a room that echoes, such as a bathroom. A lower **Wake word threshold**
  helps ([guide](../../../docs/install-iris.md#the-wake-word-is-missed)).
- No techo5 release has the board support yet, only its `main` ([techo5#1436](https://github.com/HuskerMinion/techo5/pull/1436)),
  so echod has to be built from a checkout ([guide](../../../docs/install-iris.md#building)). In `main` the microphones are
  cut off at full scale, **Microphone gain** does nothing, and there is no echo cancellation, **Bass** or **Treble**.
