# TECHO5 on the Lenovo Smart Clock Essential with Alexa (iris)

The Lenovo Smart Clock Essential with Alexa (CD-4N342Y) is a compact voice clock: an Amlogic
A113X AXG (four Cortex-A53 cores, 512 MB), a 7-segment LED display driven by an IS31FL3279, four
PDM microphones (two active), a speaker behind an AD82128 (ESMT) amplifier, volume/action/alarm
buttons, a hardware mute switch, and an STK3311 light sensor. TECHO5 runs on it with the Dot build
(`layout.Iris`, build tag `dot,iris`) on Lenovo's stock 4.9.113 kernel.

Status: working on one unit. Display, speaker, microphones, all four buttons, light sensor, WiFi,
AirPlay 1 and 2, SSH (Dropbear), and Home Assistant integration are all functional.

## Prerequisites

The Iris runs Buildroot, not Android. Before installing TECHO5 you need root ADB access, which
requires a hardware unlock:

1. Solder a USB connection to the 4 test pads on the power board
2. Use [iris-unlock](https://github.com/lmaertin/iris-unlock) to gain root via the Amlogic USB
   burn mode and optionally unlock the bootloader

See the [iris-unlock repository](https://github.com/lmaertin/iris-unlock) for the full unlock
guide, hardware photos and pad locations.

## How it boots

The Iris has no A/B slots. Its NAND flash holds a UBI volume (`/dev/ubi0_0`) mounted read-only at
`/rom`, with a persistent overlayfs layer at `/data/overlay/upper` providing writes to `/etc`,
`/usr` and other system paths. The stock init system is Buildroot's, with SysV-style scripts in
`/etc/init.d/`.

TECHO5's init script (`S99techo5`) runs last:

1. Stops the stock Alexa services and Lenovo daemons (ledscreen, MRMApp, tonly_*)
2. Disables the unused Ethernet interface to free CPU
3. Sets up WiFi (wpa_supplicant) and syncs NTP
4. Creates Dropbear SSH symlinks and pre-generates host keys
5. Sets up AirPlay (shairport-sync, nqptp)
6. Starts `echod`, which takes over the display, speaker, buttons and microphones
7. Starts a watchdog that restarts echod if it dies or hangs

## Hardware map

| Subsystem | Hardware | Interface | Notes |
| --- | --- | --- | --- |
| SoC | Amlogic A113X AXG | 4× Cortex-A53 (aarch64 kernel, armhf userland) | 512 MB RAM |
| Display | IS31FL3279 | I2C bus 0 at 0x34 | 7-segment clock + weather + 5 RGB LEDs |
| Speaker | AD82128 (ESMT) | I2C bus 0 at 0x2d, PCM on hw:0,0 | Kernel driver: sn5805 |
| Microphones | PDM array | hw:0,1, S32_LE, 4 channels | 2 active + 2 dead lanes |
| WiFi | BCM43456 (AP6256) | SDIO | Dual-band, rtl88x2cs driver |
| Bluetooth | BCM43430A1 | UART /dev/ttyS1 | Attached by brcm_patchram_plus |
| Light sensor | STK3311 | I2C bus 0 at 0x48 | Ambient light + proximity via IIO |
| Buttons | 4× GPIO | Vol- (417), Vol+ (418), Action (504), Alarm (411) | |
| Mute switch | Hardware | Back of device | Cuts mic + display mute icon, not readable in software |

## Installing

After unlocking with [iris-unlock](https://github.com/lmaertin/iris-unlock):

```bash
cd tools/linux/iris
./install-iris.sh --name "Kitchen Clock" --wifi "MyNetwork" --wifi-pass "secret"
```

The installer stops Alexa, deploys echod and all support files (tuning, AirPlay, SSH, init script),
configures WiFi, generates a Home Assistant encryption key, and starts echod. Add the device in
Home Assistant as an ESPHome device using the printed key.

## Building echod

From the techo5 `echod/` module directory:

```bash
CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -tags 'dot,iris' -ldflags="-s -w" -o echod-iris ./cmd/echod/
```

The Iris userspace is armhf (32-bit ARM) despite the aarch64 kernel.

## Files

| Path | What |
| --- | --- |
| `install-iris.sh` | Full installer: deploy echod, tuning, AirPlay, SSH, WiFi, init script |
| `S99techo5` | Init script for `/rom/etc/init.d/` |
| `watchdog.sh` | Monitors echod and restarts it on crash or hang |
| `overlay/etc/techo5/device.conf` | Board identity and boot configuration |
| `speaker/` | Speaker tuning files (FIR EQ coefficients from stock tonlyeq) |
| `airplay/` | AirPlay binaries and libs (built by `build-inputs.sh`) |
| `ssh/bin/` | Dropbear SSH (built by `build-inputs.sh`) |
| `build-inputs.sh` | Builds all AirPlay and SSH binaries from source in Docker |
| `echod/` | Iris board hooks for echod (Go, build tag `dot,iris`) |

## Building the support binaries

The AirPlay stack (shairport-sync, nqptp, avahi-daemon, shared libraries) and Dropbear SSH are
built from source inside an ARM Alpine container. No cross compiler needed — only Docker and QEMU
binfmt:

```bash
# One-time: register QEMU ARM binfmt
docker run --rm --privileged multiarch/qemu-user-static --reset -p yes

# Build everything
./build-inputs.sh
```

This produces `airplay/bin/`, `airplay/lib/` and `ssh/bin/` from upstream sources. The built
binaries are not checked in.

## Known issues

- Audio streaming (AirPlay, Music Assistant) occasionally has brief stutters due to CPU load from
  the stock kernel's background services. A custom minimal kernel (as used on other techo5 devices)
  would fix this but is not yet built for iris. A watchdog restarts echod if playback hangs
  completely.
