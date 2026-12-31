# TECHO5 on the Lenovo Smart Clock Essential with Alexa (iris)

The Lenovo Smart Clock Essential with Alexa (CD-4N342Y) is a compact voice clock: an Amlogic
A113X AXG (four Cortex-A53 cores, 512 MB), a 7-segment LED display driven by an IS31FL3279, four
PDM microphones (two active), a speaker behind an AD82128 (ESMT) amplifier, volume/action/alarm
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
| Microphones | PDM array | hw:0,1, S32_LE, 4 channels | 2 active + 2 dead lanes |
| WiFi | BCM43430A1 (AP6212A) | SDIO | 2.4 GHz only, Broadcom's dhd driver |
| Bluetooth | The same chip | UART /dev/ttyS1 | Attached by brcm_patchram_plus; BlueZ and bluez-alsa are newer than the stock ones, in `/rom/usr/lib/techo5-bt` |
| Light sensor | STK3311 | I2C bus 1 at 0x48 | Ambient light + proximity via IIO |
| Buttons | 4× GPIO | Vol- (417), Vol+ (418), Action (504), Alarm (411) | |
| Mute switch | Hardware | Back of device | Cuts mic + display mute icon, not readable in software |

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

After unlocking with [iris-unlock](https://github.com/lmaertin/iris-unlock) and building inputs:

```bash
cd tools/linux/iris
./install-iris.sh --name "Kitchen Clock" --wifi "MyNetwork"   # asks for the passphrase
```

The installer stops Alexa, deploys echod and all support files (AirPlay, Bluetooth, SSH, init script),
configures WiFi, generates a Home Assistant encryption key, and starts echod. Add the device in
Home Assistant as an ESPHome device using the printed key.

## Building echod

`build-inputs.sh` and `build-inputs-mac.sh` build it too. On its own, into `inputs/iris/echod`:

```bash
./build-echod.sh
```

techo5's releases do not know the Iris: `go build -tags dot,iris` on one gives the Echo Dot's program. The
script takes the release [TECHO5_VERSION](../../../TECHO5_VERSION) names, adds the files in `echod/`, and
applies `echod-shared.patch`, which attaches them to techo5's own files. When `TECHO5_VERSION` moves on and
the patch no longer fits, the script says so and stops. It needs Go, or else Docker.

The Iris userspace is armhf (32-bit ARM) despite the aarch64 kernel.

## Files

| Path | What |
| --- | --- |
| `build-inputs.sh` | Builds echod and the AirPlay, Bluetooth and SSH programs into `inputs/iris/` (Linux) |
| `build-inputs-mac.sh` | The same on macOS, with Docker |
| `build-inputs-alpine.sh` | The recipe both of them run for all but echod, with the versions |
| `build-echod.sh` | Builds echod for the Iris into `inputs/iris/echod`, and fetches the wake word models |
| `fetch-models.py` | Fetches the wake word models techo5 names into `inputs/iris/models/` (run by `build-echod.sh`) |
| `install-iris.sh` | Full installer: deploy echod, AirPlay, Bluetooth, SSH, WiFi, init script |
| [`install-iris.py`](../../install-iris.py) | The same, with the options of the other devices' installers |
| `deploy.sh` | Updates echod, wake word models, AirPlay, Bluetooth, watchdog and init script, over USB or SSH (`HOST=<address>`) |
| `reset-iris.sh` | Reset device to stock Alexa (keeps root/unlock intact) |
| `S99techo5` | Init script for `/rom/etc/init.d/` |
| `watchdog.sh` | Restarts echod when it dies, and sets the amplifier up again; keeps the log short |
| `overlay/etc/techo5/device.conf` | Board identity and boot configuration, for techo5's boot scripts. The installers do not use it |
| `overlay/etc/avahi-dbus.conf` | D-Bus policy for avahi-daemon |
| `overlay/etc/bluealsa-dbus.conf` | D-Bus policy for bluealsa |
| `overlay/etc/bluetooth-main.conf` | bluetoothd's settings |
| `echod/` | Iris board hooks for echod (Go, build tag `dot,iris`) |
| `echod-shared.patch` | Where they attach to techo5's own files |

## Known issues

- Tried on one unit only.
- The stock kernel and its services leave little CPU to spare. AirPlay and Music Assistant play smoothly since their
  lead fits the clock's short playback buffer (683 ms), but a load beside them can still be heard.
- An echod that hangs is not restarted, only one that has ended.
- No updates from Home Assistant: no release carries a build for this clock.
- `echod/` and `echod-shared.patch` belong in techo5, where the other devices' board support is. Until they are there,
  each new techo5 release may need the patch brought up to it.
