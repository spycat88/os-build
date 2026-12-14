# image/

Turning a built root into **partitions on a disk**: the A/B layout, the initramfs that mounts
the booted slot, the card assembler that populates both slots, and the verifier that reads the
result back. What goes *inside* the root is `rootfs/`; wrapping it for OTA is `ota/`.

A/B atomic updates, SteamOS-style: RAUC + Btrfs read-only root. The recipes consume the staged
kernel (`kernel/build.sh`), fetched firmware (`firmware/fetch-qcom-fw.sh` +
`firmware/fetch-linux-fw.sh`), and the assembled root, and emit a flashable card.

## The layout

| File | Purpose |
|---|---|
| `partition-table.txt` | The 8-partition A/B layout (ESP, A/B boot, A/B root, A/B /var, shared /home). Single source of truth for sizes, typecodes and labels. |
| `genpart.sh [target\|--min]` | Emit an `sgdisk` script from the table; apply it to a disk/image when `target` is given; print the fixed layout's minimum size in MiB with `--min`. |
| `lib-gpt.sh` | Sourced, never executed. The shared GPT reader — live partition index, type GUIDs, extents. Used by `genpart.sh` and `rootfs/guard-rootfs.sh` here, and by the installer's `select-target.sh`/`carve.sh` on the device, so both sides read a disk the same way. |

## Boot

| File | Purpose |
|---|---|
| `initramfs/init` | The initramfs `/init` (Phase 5): mounts the booted slot's root read-only + its `/var`, stacks the `/etc` overlay on `/var`, then `switch_root`s into systemd. Slot selection is not here — the bootloader chain did it. Degrades to a writable un-overlaid root (loudly, via `/dev/kmsg`) rather than bricking a device with no serial console. |
| `mkinitramfs.sh <base-rootfs>` | Stage `bash` + util-linux out of the base, resolve their libraries via `readelf`, and roll `init` into `out/initramfs.cpio.zst` (installed as `/boot/initramfs-retroforge.img`). No mkinitcpio/dracut, no modules — every filesystem and block driver we need is `=y`. |

## Assembly and verification

| File | Purpose |
|---|---|
| `make-sdcard.sh` | Lay the **full** GPT from the table and populate slot A, leaving B empty for the first update (Phase 5): the ESP carries `loader/loader.conf` and systemd-boot (`EFI/BOOT/BOOTAA64.EFI`); boot-a carries slot A's kernel, initramfs, DTBs and its Boot Loader Specification entry (three tries); boot-b carries an empty `/loader/entries` (the same as slot A's when built with `RETROFORGE_SLOT_B=1`); root-A/B + var-A/B + home. `/home` is pre-seeded with the native arm64 Steam client. → `out/images/sdcard.img.gz` (pigz -6). Unprivileged (mtools + sgdisk + `dd`, no loop). |
| `lib-homestage.sh` | Sourced, never executed. The player user's `/home`, built once and used by two writers — `make-sdcard.sh` at build time and `installer/retroforge-install` on the device — because the two must produce the same tree. The parts that drift silently are the `~/.steam` compat symlinks: a missing sdk64 does not stop Steam starting, it makes an x86 title's `SteamAPI_Init()` fail at launch, on that medium only. |
| `verify-card.sh` | Read the built card back and assert what actually landed: the GPT against the table, the ESP's loader.conf and systemd-boot, each slot's entries and slot files. `make verify-card`. |
| `card-meta.sh` | Emit the card's own metadata (version, git, mode, sizes) for the release workflows. |

## End-to-end

Build the root first (`rootfs/build-image.sh`), then:

```
image/make-sdcard.sh
gzip -dc out/images/sdcard.img.gz | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
```

For a throwaway card that joins your LAN and accepts SSH, see `rootfs/README.md` — the
credentials are injected during rootfs assembly, not here.

Individual tools (btrfs-progs, gdisk, dosfstools, mtools, rauc, casync, openssl) live in
the build image, so run them there:

```
docker run --rm -v "$PWD":/src -w /src retroforge-build image/make-sdcard.sh
```

**Done:** partition layout, read-only Btrfs root, Boot Loader Specification boot (OpenABL boots
the slot entry on that slot's boot partition, counting three tries per slot and falling back to
the other), slot A populated by `make-sdcard.sh` (B is written by the first update), and the offline suites in `make test`
(`tests/test-bls.sh`, `tests/test-units.sh`, `tests/test-bootctl.sh`,
`tests/test-post-install.sh`) plus `make verify-card` against the built image.
**Not yet validated on hardware:** the BLS chain end to end — the first boot's rewrite of the
booted entry with the board's args, a slot switch after an update, and the fall-back after three failed
boots. The GRUB chain it replaces was HW-validated as of 2026-08-02 (`docs/archive/phase5.md`).
`steamos-atomupd` remains out of scope.

_Phase 5._
