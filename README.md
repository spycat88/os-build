# RetroForge

**A retro-emulation OS for Qualcomm Snapdragon handhelds.**

Turn an AYANEO Pocket, AYN Odin, Retroid Pocket, KONKR, MANGMI or Anbernic handheld into a
console-like games machine: boot straight into a gamepad UI, pick a system, pick a game, play.

---

## What you get

RetroForge boots into [OpenGamepadUI](https://github.com/ShadowBlip/OpenGamepadUI), running under
gamescope, with RetroForge's own plugin and patches on top. From there:

- **Emulators, installed on demand.** Main menu > Apps lists every emulator in the catalogue; each
  one is a pinned download (mostly AppImages) that is downloaded, checked against its sha256 and kept
  in your home, so the OS image stays small and an emulator can be updated or rolled back on its own.

  | Emulator | Systems |
  |---|---|
  | arqGBA | Game Boy, Game Boy Color, Game Boy Advance |
  | arqNES | NES |
  | arqSNES | SNES |
  | arqGEN | Mega Drive/Genesis, Mega-CD/Sega CD, 32X, Master System, Game Gear |
  | arqN64 | Nintendo 64 |
  | DuckStation | PlayStation |
  | ARMSX2 | PlayStation 2 |
  | RPCS3 | PlayStation 3 |
  | PPSSPP | PSP |
  | Flycast | Dreamcast |
  | Ymir | Saturn |
  | Dolphin | GameCube, Wii |
  | Cemu | Wii U |
  | DSperate | Nintendo DS |
  | Azahar | Nintendo 3DS |
  | Eden | Nintendo Switch |
  | hakuX | Xbox |
  | PortMaster | Ports |
  | RetroArch | None by itself: you download cores in it and load games there |

  The catalogue is [`rootfs/overlay/usr/share/retroforge/catalog.json`](rootfs/overlay/usr/share/retroforge/catalog.json).
- **A ROM library** with box art, screenshots and logos scraped from ScreenScraper, and
  **RetroAchievements** (with hardcore mode) for the emulators that support it.
- **PC games.** Valve's arm64 Steam client runs on the device, with Proton (arm64 builds of
  Proton-CachyOS) for Windows games and Steam's FEX tool for x86 Linux games. GOG and Epic libraries
  install and launch through the same Proton, with cloud saves, and Xbox Cloud Gaming streams in a
  browser.
- **Streaming.** Moonlight, PlayStation Remote Play (chiaki-ng), and **Play Together**: host your
  session over Sunshine for friends who join with Moonlight, or join theirs.
- **Handheld features.** Suspend and wake (on the lid where there is one), brightness, the fan curve,
  charge LEDs, gamepad and panel calibration, themes, Wi-Fi and Bluetooth, Tailscale, a network share
  of the SD card, and TV Commander, a two-pane file manager.
- **Updates over the air** on the Stable, Beta or Nightly channel, installed to the inactive slot and
  rolled back automatically if the new one does not boot.
- **Install to internal storage**, alongside Android, from Settings > General > Internal storage
  ([`docs/install-internal.md`](docs/install-internal.md)). Factory reset is in the same place.

RetroForge sends one small anonymous usage report per boot (device, SoC, release and update
channel) so the project knows what is in use. First boot asks, and Settings > Developer > Usage
data turns it off. See [`docs/insights.md`](docs/insights.md).

## Getting started

You need an **unlockable bootloader**, an **SD card** of 16 GB or more (64 GB+ for a real ROM
collection), and the device already running
**[OpenABL](https://github.com/OpenHandheldCollective/OpenABL)**, the custom bootloader that can
start a Linux system on these handhelds at all (the community continuation of the ROCKNIX ABL; if
you already run ROCKNIX you have a compatible one). RetroForge does not ship one: on a stock Android
bootloader a card simply does nothing. RetroForge runs from the card and does not touch your Android
install unless you choose to install it to internal storage.

1. Download `retroforge-<version>.img.gz` and `sha256sums.txt` from the latest
   [release](../../releases) (the `image/v*` tags).
2. Write it to the card with balenaEtcher, Raspberry Pi Imager or `dd`.
3. Put OpenABL in Linux mode and boot. One image serves every device: the running system identifies
   the board and configures itself, and on first boot the home partition grows to fill the card.

If the device has another Linux install on internal storage (ROCKNIX, say), it keeps winning the
boot until you tell OpenABL to boot from the card. That and the rest of the flash, reach, update
and recover path are in [`docs/RUNBOOK.md`](docs/RUNBOOK.md).

## Supported devices

<!-- AUTO-GENERATED from rootfs/overlay/usr/lib/retroforge/devices/*.conf — regenerate with /ecc:update-docs -->

| Board | SoC | Profile |
|---|---|---|
| AYN Odin 3 | SM8750 | `ayn-odin-3` |
| AYN Odin 3 Portal | SM8750 | `ayn-odin-3-portal` |
| KONKR Pocket FIT Elite | SM8750 | `konkr-pocket-fit-elite` |
| AYANEO Pocket S2 | SM8650 | `ayaneo-pocket-s2` |
| KONKR Pocket FIT | SM8650 | `konkr-pocket-fit` |
| AYANEO Pocket ACE | SM8550 | `ayaneo-pocket-ace` |
| AYN Odin 2 | SM8550 | `ayn-odin-2` |
| AYN Thor | SM8550 | `ayn-thor` |
| Retroid Pocket Nova | SM8550 | `retroid-pocket-nova` |
| Retroid Pocket Duo | SM7750 | `retroid-pocket-duo` |
| Retroid Pocket Duo Lite Plus | SM7750 | `retroid-pocket-duo-lite-plus` |
| Retroid Pocket Duo Lite | SM6125 | `retroid-pocket-duo-lite` |
| Anbernic RG DDS | SM7675 | `anbernic-rg-dds` |
| AYN Thor Lite | SM8250 | `ayn-thor-lite` |
| MANGMI Pocket Max | SM8250 | `mangmi-pocket-max` |
| Retroid Pocket 5 | SM8250 | `retroid-pocket-5` |
| Retroid Pocket 5 Visionox | SM8250 | `retroid-pocket-5-visionox` |
| Retroid Pocket Flip2 | SM8250 | `retroid-pocket-flip2` |
| Retroid Pocket Flip2 Visionox | SM8250 | `retroid-pocket-flip2-visionox` |
| AYANEO Pocket DMG | SM8550 | `ayaneo-pocket-dmg` |
| AYANEO Pocket DS | SM8550 | `ayaneo-pocket-ds` |
| AYANEO Pocket EVO | SM8550 | `ayaneo-pocket-evo` |
| AYANEO Pocket S 1K | SM8550 | `ayaneo-pocket-s1k` |
| AYANEO Pocket S 2K | SM8550 | `ayaneo-pocket-s2k` |
| AYANEO Pocket S Mini | SM8550 | `ayaneo-pocket-s-mini` |
| AYN Odin 2 Mini | SM8550 | `ayn-odin-2-mini` |
| AYN Odin 2 Portal | SM8550 | `ayn-odin-2-portal` |
| AYN Odin 2 Portal Visionox | SM8550 | `ayn-odin-2-portal-visionox` |
| Retroid Pocket 6 | SM8550 | `retroid-pocket-6` |
| Retroid Pocket Mini | SM8250 | `retroid-pocket-mini` |
| Retroid Pocket Mini V2 | SM8250 | `retroid-pocket-mini-v2` |
| MANGMI Air Y Pro | SM8250 | `mangmi-air-y-pro` |
| AYANEO Pocket MICRO 2 | SM8250 | `ayaneo-pocket-micro2` |
| MANGMI Air X MQ65 | SM6115 | `mangmi-air-x-mq65` |
| MANGMI Air X MQ66 | SM6115 | `mangmi-air-x-mq66` |
| MANGMI Air X MQ66B | SM6115 | `mangmi-air-x-mq66b` |
| MANGMI Air Y | SM6115 | `mangmi-air-y` |
| Anbernic RG 47G1 | SM4450 | `anbernic-rg47g1` |
| Anbernic RG 55G1 | SM4450 | `anbernic-rg55g1` |
| Retroid Pocket Classic | SM4450 | `retroid-pocket-classic` |
| Retroid Pocket Classic 6 | SM4450 | `retroid-pocket-classic-6` |
| Retroid Pocket Classic 6 Rev Q | SM4450 | `retroid-pocket-classic-6-revq` |
| Retroid Pocket Classic Rev Q | SM4450 | `retroid-pocket-classic-revq` |
| AYN Odin M0 | SDM845 | `ayn-odin-m0` |
| AYN Odin M2 | SDM845 | `ayn-odin-m2` |

<!-- END AUTO-GENERATED -->

The kernel, device trees and per-board data for most of these boards come from upstream work that was
validated there (see *Acknowledgements*). RetroForge itself has been run on hardware across the
SM8250, SM8550, SM8650, SM8750, SM6115 and SM4450 generations; the boards each kernel bump is checked on are
listed in [`kernel/README.md`](kernel/README.md). Not every row in the table has been booted on a
RetroForge build.

> **SM8250 boards have no sensor DSP.** The `slpi.mbn` firmware for that SoC is published in no
> open source, so every Snapdragon 865 board is without its accelerometer, and so without
> auto-rotation.

> **The Retroid Pocket Duo (SM7750) is the newest port** and is still being brought up. Its kernel
> patches, panels, sound, Wi-Fi, Bluetooth, rumble and suspend are under active work, and it loads
> its Wi-Fi firmware from its own Android partitions.
> The Duo Lite Plus, the same board with two LCDs, has its own DTB and panel drivers.

> **The Retroid Pocket Duo Lite (SM6125, Snapdragon 665)** came over from ROCKNIX's SM6115 tree in
> December 2026: the SM6125 clock, pinctrl, DisplayPort and venus support, the WL818S bridge that
> drives its bottom screen off DisplayPort, and the PMI632 charger. It boots and runs RetroForge,
> with sound, Wi-Fi and the pad (January 2027).

> **SM6115 (MANGMI Air X, Air Y) and the MANGMI Air Y Pro** came over from ROCKNIX's trees in
> October 2026. Valve's arm64 Steam client needs ARMv8.1 LSE atomics, which the Air X's
> Cortex-A73/A53 cores lack; the kernel emulates them ([`docs/steam-arm64.md`](docs/steam-arm64.md)).

> **SM4450 (Anbernic RG 55G1 / RG 47G1, Retroid Pocket Classic) is a port in progress**, brought over
> from ROCKNIX's SM4450 device in October 2026. The RG 55G1 runs RetroForge; the RG 47G1 (December
> 2026, from its stock device tree) and the Retroid Pocket Classic boards have not been booted on it
> yet.

> **The Anbernic RG DDS (SM7675) is a port in progress** (December 2026): the SoC drivers come from
> ROCKNIX, the voltages, fan and supplies from the stock firmware. It boots and runs RetroForge.

## For developers

### What it is

An immutable, A/B-updatable aarch64 Linux distribution on Qualcomm mobile silicon (**SM4450 /
SM6115 / SM7750 / SM8250 / SM8550 / SM8650 / SM8750**), built on Valve's Steam Frame ("deckard")
aarch64 Arch Linux port, pinned to a snapshot ([`docs/base-pin.md`](docs/base-pin.md)). The root is
read-only, bootstrapped from a locked package closure into a sealed, zstd-compressed Btrfs image.
`/etc` is an overlay on the per-slot `/var`, and `/home` is shared.

The build is **unified**: one image for every supported SoC, one mainline-based kernel carrying the
union of drivers and DTBs. There is no `SOC` argument.

OpenABL boots one Boot Loader Specification entry per slot, off that slot's own boot partition: it
counts three tries before it falls back to the other slot, and loads the DTB of its Device model
setting ([`boot/README.md`](boot/README.md)). Updates are signed RAUC bundles installed to the inactive slot
and published to `https://ota.retroforge.org` ([`docs/ota.md`](docs/ota.md)).

The card carries eight partitions, mirroring SteamOS's layout
([`image/partition-table.txt`](image/partition-table.txt)):

| # | Partition | Size | Holds |
|---|---|---|---|
| 1 | `esp` | 128M | `loader.conf`: the primary slot |
| 2-3 | `boot-a`, `boot-b` | 128M each | Each slot's boot entries, kernel, initramfs and DTBs |
| 4-5 | `rootfs-a`, `rootfs-b` | 2G each | The read-only Btrfs root |
| 6-7 | `var-a`, `var-b` | 256M each | Per-slot `/var`, and `/etc`'s overlay |
| 8 | `home` | the rest | The player's home: ROMs, BIOS, saves, emulators, Steam |

### Build

Everything goes through the top-level `Makefile`, which wires the per-stage scripts into one
incremental graph and pins where each stage runs. Kernel, rootfs assembly, boot packaging and
bundling all cross-compile inside the `retroforge-build` Docker image. **Never invoke the stage
scripts by hand.**

```sh
make help                       # every target and knob
make sdcard                     # full image -> out/images/sdcard.img.gz
make kernel                     # vmlinuz (Image.gz) + dtbs + modules
make overlay                    # the from-source packages in packages/ -> a local pacman repo
make bundle                     # a RAUC update bundle (PKIDIR= to sign for real)
make test                       # offline suites: no build, no container, no root, no device
make verify-lock                # the lock's retroforge rows against packages/ (seconds, offline)
```

Dev vs release is selected by **environment**, not by a make knob, and it must be sourced before
*every* invocation; a bare `make` afterwards flips the mode and rebuilds the other one:

```sh
set -a; . ./dev.env; set +a
```

`RETROFORGE_DEV=1` is the developer path: Wi-Fi creds, an SSH key and the dev package set baked in. See
`make help` and the header of the `Makefile` for every knob.

Every download the build makes is pinned by hash and read first from
[retroforge-linux/source-mirror](https://github.com/retroforge-linux/source-mirror)
([`tools/source-mirror/README.md`](tools/source-mirror/README.md)), so one upstream host going down
does not stop a build. Changing anything under `packages/<pkg>/` moves that package's row in
`rootfs/manifest.lock`; run `bash packages/verify-lock-rows.sh` before committing.

Releases are cut by CI: an `image/vX.Y.Z` tag publishes a card, an `ota/vX.Y.Z` tag publishes an
update (a `-beta.N` suffix goes to the Beta channel), and `main` is published to Nightly every night.
See [`docs/ci.md`](docs/ci.md) and [`docs/RUNBOOK.md`](docs/RUNBOOK.md).

### Repository layout

The tree follows the order a build happens in: assemble a root, lay it onto a disk, ship it to a
device.

| Path | Purpose |
|---|---|
| `rootfs/` | **What is inside a root.** The package closure (`manifest.lock` + its generator and materializer), the bootstrap that lays it down, and the seal/trim/guard trio that says what a release root must not be able to do |
| `rootfs/overlay/` | The payload injected into every root with a single `cp -a`, one tree mirroring the device's own filesystem: the `retroforge-*` services and tools, device profiles, the emulator catalogue, the Steam and store glue |
| `rootfs/conf/` | The declarative inputs: `pacman.conf`, `os-release`, `trim.list`, `seal.list` |
| `image/` | **Turning a root into partitions.** The A/B layout and its `sgdisk` emitter, the initramfs, the splash and art, the card assembler, and the verifier that reads the result back |
| `boot/` | UEFI boot: the board table and common cmdline every Boot Loader Specification entry is written from; OpenABL boots one entry per slot off that slot's boot partition (`loader.conf` on the ESP names the default), counts its tries and falls back to the other slot; boards without OpenABL start our loader off the ESP (`packages/retroforge-blsboot`), which does the same |
| `ota/` | **Getting an image onto a device already in the field.** Signed RAUC bundles, the signing CA and nightly cert, the update channels and the publisher to the R2 bucket |
| `installer/` | The internal-storage installer, shipped in the root and started from Settings: target selection, the partition carve, the on-device UI and the read-only board probe |
| `kernel/` | The unified kernel: source pin, config fragments, patches, all device trees, firmware embed list |
| `firmware/` | Fetch-and-verify recipes for the open `linux-firmware` blobs and the device-proprietary vendor blobs, and their pins |
| `packages/` | From-source overlay: PKGBUILDs, source pins and patches for what we patch or version-bump (OpenGamepadUI, gamescope, Mesa, InputPlumber, Sunshine, ...), plus the builder that turns them into a local pacman repo |
| `apps/` | Our own programs: the OpenGamepadUI plugin (`ogui-retroforge-plugin`), the boot splash drawer (`retroforge-splash`), PortMaster's gamepad interposer (`retroforge-gptk-interpose`) and the plugin's JPEG decoder (`retroforge-jpeg`) |
| `insights-server/` | The PHP + SQLite server and stats page behind the anonymous usage report. Not part of the image |
| `mirror/`, `tools/` | The source-mirror lock, and developer tools: the mirror's scripts, the LSE emulation shim, perf helpers, the hardware-path checker |
| `tests/` | Every offline suite. `make test` runs the host ones (all but `test-emuopts.sh`); the signing and disk suites need a container |
| `build/` | Where the build itself is pinned: the cross-compile `Dockerfile`, the builder digest and the repo snapshot |
| `docs/` | Operational and design notes: the runbook, OTA, CI, remote access, internal install, the hardware map, calibration |

Most of those directories carry their own `README.md` documenting them file by file.

### Adding a board

Three pieces of data: a DTS under `kernel/dts/qcom/`, a device
profile under `rootfs/overlay/usr/lib/retroforge/devices/` plus its `model` case in `device-env`
and its row in `boot/boards.map`, and, if the gamepad is not already covered, an InputPlumber
config. An unmatched board falls through to `defaults.conf` and still boots.

## Acknowledgements

RetroForge is a derived work. Its build system, A/B update path, installer, hardware layer and most of
its tooling started as a copy of **[Nova-Deck/os-build](https://github.com/Nova-Deck/os-build)**
(GPL-2.0-or-later), adapted for a retro-emulation focus. The notices of that work travel with it.

**[ROCKNIX](https://rocknix.org/)** — their **ABL work is the foundation everything here stands on**:
these handhelds ship an Android bootloader that will not load an ordinary Linux boot flow, and
solving that gates every other problem. Beyond that: the kernel enablement, the device trees, and
the device-by-device bring-up this class of hardware depends on.

**Armada** showed that a console-style handheld experience on this hardware was a real target. The
boot splash's design derives from its `armada-splash`, and the Retroid Pocket Duo's port leans on
its work for that board.

Thanks also to Valve and Collabora, whose aarch64 Arch port RetroForge builds on and whose arm64
Steam client and FEX tool it runs; to the Mesa, gamescope, InputPlumber, OpenGamepadUI, RAUC, FEX,
Proton-CachyOS, Sunshine, Moonlight and PortMaster projects; and to the authors of every emulator in
the catalogue.

## License

RetroForge's own code is **GPL-2.0-or-later**. The full text of GPL-2.0 is in [LICENSE](LICENSE); "or
later" is stated here and applies to everything in this repository that is ours — you may use this
work under GPL-2.0 or, at your option, any later version published by the Free Software Foundation.

Third-party material in the tree keeps its own license, and a few cases are worth naming because
the LICENSE file alone would misrepresent them:

| What | License |
|---|---|
| `kernel/patches/*` | derivatives of Linux — **GPL-2.0-only**, not "or later" |
| `packages/*/patches/*` | each carries the license of the project it patches |
| UnhobbleX's `PhysXLoader.dll` (`packages/unhobblex/prebuilt.pin`, fetched, not in the tree) | **MIT**, its licence file ships beside it |
| OptiScaler's `OptiScaler.dll` (`packages/optiscaler/prebuilt.pin`, fetched, not in the tree) | **GPL-3.0**, built by Vela from the source the pin names; its licence files ship beside it |
| `apps/retroforge-splash/src/stb_truetype.h` | stb_truetype v1.26, **public domain** (Sean Barrett), vendored verbatim |
| `packages/retroforge-blsboot/` | **GPL-3.0-or-later**: the loader compiles in OpenABL's code (GPL-3.0-or-later), so the program is under that license; its source is [retroforge-linux/blsboot](https://github.com/retroforge-linux/blsboot) |

`apps/retroforge-splash` is a from-scratch implementation whose design is derived from Armada's
`armada-splash` (GPL-2.0-or-later).

## Firmware

Proprietary Qualcomm firmware is **never** committed to this repo. `firmware/` holds only
fetch-and-verify recipes against two pinned sources, both landing in gitignored trees: open
firmware from upstream `linux-firmware`, and device-proprietary vendor blobs — extracted from each
device's Android vendor image and published at
[retroforge-linux/qcom-firmwares](https://github.com/retroforge-linux/qcom-firmwares) — at a pinned commit,
verified against that repo's `sha256sums.txt`.

Respect per-device bootloader-unlock terms and upstream package licenses.

## Help us out

Join our [Discord](https://discord.gg/K4SQ6jz82r)

Follow and star us on [GitHub](https://github.com/retroforge-linux/os-build), and post bugs and feedback with your device model and what happened. Every report helps.

We welcome all feedback and suggestions to help improve the project.
