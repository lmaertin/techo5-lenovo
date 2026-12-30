# TECHO5 Lenovo

**TECHO5 for Lenovo's smart displays.** It replaces their Android with a small Linux system that talks to Home
Assistant. It's the same TECHO5 that runs on the [Echo Shows](https://github.com/HuskerMinion/techo5), the
[Echo Spot](https://github.com/HuskerMinion/techo5-spot) and the
[Echo Dots](https://github.com/HuskerMinion/techo5-dot).

## Which one do you have?

| Device | Model | Install guide | How it's going |
| --- | --- | --- | --- |
| **ThinkSmart View**, no unlock | CD-18781Y | [install-thinksmart.md](docs/install-thinksmart.md) | Working on several units. Updates come from Home Assistant. |
| **Smart Clock, 1st gen** (`sparrow`) | CD-24501F | [install-sparrow.md](docs/install-sparrow.md) | Working on two units. You unlock it first, and the installer builds the image on your computer. |
| **Smart Display 7** (`ivy`) | CD-17302F | [install-ivy.md](docs/install-ivy.md) | Installed on one unit, with the factory firmware. Nobody has tried the installer on the retail firmware yet. [What works so far](tools/linux/ivy/README.md). |
| **Smart Clock Essential, Alexa** (`iris`) | CD-4N342Y | [install-iris.md](docs/install-iris.md) | **Experimental**, still being built. Installed on one unit, with the factory firmware. Requires a [hardware unlock](https://github.com/lmaertin/iris-unlock) first (soldering). [What works so far](tools/linux/iris/README.md). |
| **Smart Display 8** (`amber`) | SD-8501F | [install-amber.md](docs/install-amber.md) | Working on one unit. The installer starts from Lenovo's software, and you build the image. |

Each guide has every step in order, from the stock device to Home Assistant, and the way back to Android.

## Using it

These devices run the same program as the Echo Shows, so the Show's guides are yours too:

- [Setup](https://github.com/HuskerMinion/techo5/blob/main/docs/setup.md): music, screens, alarms, add-ons and
  everything else on the setup page.
- [What's new](https://github.com/HuskerMinion/techo5/blob/main/docs/whats-new.md) in each release.
- [Devices](https://github.com/HuskerMinion/techo5/blob/main/docs/devices.md): what each device has and can do.

## Questions and problems

Something wrong on one of these devices? [Open an issue here](https://github.com/HuskerMinion/techo5-lenovo/issues).
Please take out anything personal first: serial numbers, addresses, Wi-Fi names and people's names.

Questions and ideas go to [TECHO5's Discussions](https://github.com/HuskerMinion/techo5/discussions).

## For developers

| Where | What's there |
| --- | --- |
| [tools/linux/thinksmart/](tools/linux/thinksmart/) | The ThinkSmart View's kernel, boot layer and images |
| [tools/linux/sparrow/](tools/linux/sparrow/) | The Smart Clock's image tools |
| [tools/linux/ivy/](tools/linux/ivy/) | The Smart Display 7's image tools |
| [tools/linux/iris/](tools/linux/iris/) | The Smart Clock Essential (Alexa)'s installer and support files |
| [docs/thinksmart-details.md](docs/thinksmart-details.md) | How the ThinkSmart View is laid out, how it updates, and building your own image |
| [tools/linux/amber/](tools/linux/amber/) | The Smart Display 8's kernel, lk2nd and image tools |
| [docs/amber-details.md](docs/amber-details.md) | How the Smart Display 8 is laid out, how it starts and updates |

The program itself, `echod`, is in [techo5](https://github.com/HuskerMinion/techo5), with the parts of it that
are only for these devices. So are the root filesystem and the slot tools. This repository builds with one techo5
release, the one [TECHO5_VERSION](TECHO5_VERSION) names. `tools/techo5-tree.sh` downloads it into `.techo5/` the
first time you build. To build with your own techo5 checkout, set `TECHO5_TREE` to its folder.

`tools/techo5lib.py` is a copy of techo5's. Change it there, not here.

## Credits

- The ThinkSmart View was ported by [@tfitts](https://github.com/tfitts). It builds on work by rickx, m0s4ik,
  Jetha Chan and the msm8953-mainline and lk2nd projects.
- The Smart Clock and the Smart Display 7 were ported by [@SwayneManor](https://github.com/SwayneManor).
- The Smart Clock Essential (Alexa) was ported by [@lmaertin](https://github.com/lmaertin).
- The Smart Display 8 was ported by [@trader987](https://github.com/trader987). It builds on the ThinkSmart View's
  kernel and lk2nd, and on [lenovo-display-ha-kiosk](https://github.com/TRusselo/lenovo-display-ha-kiosk) by
  Tristyn Russelo for the unlock.
- `echod` began as [EchoLocal](https://github.com/ygelfand/echolocal)'s daemon, by Yuri Gelfand (MIT).

[NOTICE](NOTICE) has the full list.

## License

MIT. See [LICENSE](LICENSE), and [NOTICE](NOTICE) for the other projects this builds on. The ThinkSmart View's
kernel is GPL-2.0, and each release has its source.

TECHO5 is not affiliated with Lenovo, Google or Amazon. ThinkSmart is a trademark of Lenovo.
