# Installing TECHO5 on the Lenovo Smart Clock Essential with Alexa

The **Lenovo Smart Clock Essential with Alexa** (CD-4N342Y, codename "iris") is an Amlogic A113X
clock with a 7-segment LED display, two microphones, a speaker, and four buttons. TECHO5 replaces
the Alexa software and turns it into a Home Assistant voice satellite.

## Before you start

The Iris runs Buildroot (not Android). To install TECHO5, you need:

1. **Root ADB access** via a hardware unlock. The clock has no exposed USB port — you solder
   four wires to test pads on the power board to get a USB connection, then use
   [iris-unlock](https://github.com/lmaertin/iris-unlock) to write a data partition overlay
   that enables ADB root. See that repository's [HOWTO](https://github.com/lmaertin/iris-unlock/blob/main/HOWTO.md)
   for the full hardware guide with photos of the solder points.

2. **ADB** (`adb`) installed on your computer and the clock reachable over USB.

3. **Docker** with QEMU binfmt for ARM (to build the binaries from source).

4. **A built `echod` binary** for armhf. From a techo5 checkout:
   ```bash
   cd echod
   CGO_ENABLED=0 GOOS=linux GOARCH=arm GOARM=7 go build -tags 'dot,iris' -ldflags="-s -w" -o ../echod-iris ./cmd/echod/
   ```
   Place the binary where the installer expects it, or pass its path.

## Building

Build the AirPlay and SSH binaries first (one-time QEMU setup, then `build-inputs.sh`):

```bash
docker run --rm --privileged multiarch/qemu-user-static --reset -p yes
cd tools/linux/iris
./build-inputs.sh
```

This builds shairport-sync, nqptp, avahi, Dropbear and all shared libraries from source inside
an armv7 Alpine container. Outputs land in `inputs/iris/`.

## Installing

Connect the clock over USB (ADB) and run:

```bash
cd tools/linux/iris
./install-iris.sh --name "Kitchen Clock"
```

With WiFi credentials (so the clock connects without Home Assistant):

```bash
./install-iris.sh --name "Kitchen Clock" --wifi "MyNetwork" --wifi-pass "secret"
```

The installer:

1. Stops the stock Alexa services and Lenovo daemons
2. Mounts `/rom` read-write and deploys:
   - `echod` to `/rom/echod`
   - Speaker tuning files to `/rom/tuning/`
   - AirPlay binaries (shairport-sync, nqptp, avahi) to `/rom/` and `/usr/local/`
   - Dropbear SSH binary to `/rom/usr/sbin/`
   - Init script to `/rom/etc/init.d/S99techo5`
   - Watchdog to `/rom/watchdog.sh`
3. Generates a Home Assistant encryption key (backed up to `backups/<serial>/`)
4. Configures WiFi if credentials were given
5. Starts echod

## Adding to Home Assistant

After installation, the clock advertises itself over mDNS. In Home Assistant:

1. Go to **Settings → Devices & Services → ESPHome**
2. The clock should appear as a discovered device
3. Enter the encryption key printed by the installer (also in `backups/<serial>/home-assistant.key`)

## What you get

- Clock display with time, temperature, humidity, weekday, weather icons
- Voice assistant (wake word detection, Home Assistant Assist pipeline)
- Music playback via Music Assistant (sendspin streaming)
- AirPlay 1 and AirPlay 2 streaming
- Volume control (physical buttons and from Home Assistant / AirPlay)
- Adaptive display brightness via the light sensor
- SSH access (enable in Home Assistant, then send your key with the `ssh_keys` action)

## Updating echod

To deploy a new echod build without redoing the full install:

```bash
./deploy.sh /path/to/echod-iris
```

## The way back

TECHO5 only writes to `/rom` (overlayfs) and `/data`. To restore the stock Alexa firmware:

1. Connect over USB (ADB or USB burn mode)
2. Clear the overlay: `adb shell rm -rf /data/overlay/upper/*`
3. Remove the init script: `adb shell rm /rom/etc/init.d/S99techo5`
4. Reboot — the stock Alexa services start again

For a full factory reset, re-flash the original firmware via Amlogic USB burn mode.

## Troubleshooting

**No sound after a crash**: The AD82128 amplifier sometimes enters a corrupt state after echod
crashes. The watchdog (`watchdog.sh`) re-initialises the amp registers before restarting echod.
If sound is still missing after a watchdog restart, power-cycle the clock.

**AirPlay stops working**: shairport-sync may crash under heavy use. The watchdog detects when
echod hangs (no log output for 2 minutes) and restarts it, which also restarts shairport-sync.

**SSH not starting**: SSH is managed by echod's security feature. It requires:
1. An encrypted Home Assistant connection (the device must have an API key)
2. The SSH switch enabled in Home Assistant
3. At least one authorized key sent via the `ssh_keys` action
