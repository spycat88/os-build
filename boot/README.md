# boot/

The UEFI boot chain is one step:

```
ABL (OpenABL)  →  kernel + initramfs + DTB of one Boot Loader Specification entry,
                  \loader\entries\retroforge-<slot>+N.conf on that slot's boot partition,
                  picked by the ESP's loader.conf default and the entry's boot counter
```

With OpenABL there is no second-stage loader; systemd-boot sits on the ESP only for a loader that
does not read the entries itself (see [systemd-boot on the ESP](#systemd-boot-on-the-esp)). OpenABL reads Boot Loader Specification Type #1 entries
(`\loader\entries\*.conf`) and starts the kernel an entry names, with that entry's `initrd`,
`devicetree` and `options`. Each slot has its own FAT partition for what boots it, and an entry's
paths resolve on the partition the entry sits on:

```
boot-a  \loader\entries\retroforge-a+3.conf      slot A's entry, three tries left
        \vmlinuz-<kernel version>            slot A's kernel, initramfs and DTBs, copied out of root A
        \initramfs-<kernel version>.img
        \dtbs\<board>.dtb
boot-b  the same for B
ESP     \loader\loader.conf                    default retroforge-<primary>.conf
        \EFI\BOOT\BOOTAA64.EFI                 systemd-boot, for a loader that reads no entries
```

A slot entry looks like this:

```
title RetroForge (A)
version <build version>
sort-key retroforge
linux /vmlinuz-<kernel version>
initrd /initramfs-<kernel version>.img
options <kernel command line>
```

An entry names no `devicetree`. OpenABL installs the DTB of its **Device model** setting, read from
the `\dtbs` of the partition the entry it boots sits on (`HandoverPrepare` with the entry's own
filesystem, `Efi/Models.c`), so slot A boots with boot-a's DTBs and slot B with boot-b's. Set the
Device model in OpenABL's menu once per device.

OpenABL ranks the entries of every FAT filesystem on the boot drive as one list, as the
specification does for an ESP plus an XBOOTLDR partition, and reads `loader.conf` from whichever of
them has one. Without that, the ranking and the default would be per partition, and a slot out of
tries would still be booted first whenever the firmware listed its partition first.

The booted system mounts the ESP at `/esp` and the two boot partitions at
`/run/retroforge/bootfs/a` and `/run/retroforge/bootfs/b`, all from `/etc/fstab` (the boot partitions
by automount).

| File | Purpose |
|---|---|
| `gen-bls.sh <out>` | Generate `boards.tsv` (id⇥name⇥dtb⇥model⇥bootargs, one row per bootable board) and `cmdline` (the args every entry carries). No toolchain — `tests/test-bls.sh` runs it directly. Both are installed in the root under `/usr/lib/retroforge/boot/`. |
| `boards.map` | Build-time board catalog: `id⇥name⇥dtb⇥bootargs`. Cross-checked against the runtime device profiles by `tests/test-bls.sh`. |
| `splash-dtbs.sh <out> <dtb>...` | The DTBs with a splash region added where a tree has none: each boot partition's `dtbs\` (see below). |
| `../packages/systemd-boot/` | systemd-boot for the ESP's `\EFI\BOOT\BOOTAA64.EFI` (see [systemd-boot on the ESP](#systemd-boot-on-the-esp)). |

The entries themselves are written on the device, or into the card image, by one set of functions
in `rootfs/overlay/usr/lib/retroforge/install/lib-bls.sh`, because what goes in them is per disk
(the PARTUUIDs of the slot's partitions) and per device (the board).

## The slot state: three tries, then the other slot

The A/B state is in the entry file names, as in systemd's Automatic Boot Assessment, which OpenABL
implements. Before it boots a counted entry, OpenABL renames it: `retroforge-a+3.conf` becomes
`retroforge-a+2-1.conf`, then `+1-2`, then `+0-3`. An entry with no tries left is "bad": OpenABL
sorts it last and the `loader.conf` default no longer matches it, so the other slot boots.

Every boot is counted. `retroforge-boot-good.service` confirms a healthy boot with
`retroforge-bootctl mark-good`, which runs `rauc status mark-good booted` and so puts the booted
slot's counter back to `+3`. Three boots in a row that never get that far and the other slot takes
over. `systemd-bless-boot.service`, which would strip the counter and end the counting, is masked.

RAUC drives this through `bootloader=custom`, with `retroforge-bootctl` as the backend:

| RAUC asks | retroforge-bootctl does |
|---|---|
| `get-primary` | the `loader.conf` default if that slot is good, else the other slot if it is |
| `set-primary X` | X's counter back to `+3`, then `default retroforge-x.conf` |
| `get-state X` | `good` while X's entry has tries left, `bad` when it has none or there is no entry |
| `set-state X good` | X's counter back to `+3` |
| `set-state X bad` | X's counter to `+0`: OpenABL boots the other slot |
| `get-current` | the booted slot, from `retroforge.slot=` on the kernel command line |

## An update

RAUC writes the inactive slot's root, then runs `/usr/lib/rauc/post-install.sh`, which:

1. removes the target slot's entries from its boot partition, so nothing boots a half-written slot;
2. seeds the target's `/var`;
3. builds the new entries from the NEW root's `boards.tsv`, `cmdline` and `release` (build and
   kernel version), for the board the running devicetree names, and replaces the target's boot
   partition's kernel, initramfs and DTBs with the new root's;
4. writes `retroforge-<slot>+3.conf` there, and makes the slot the
   `loader.conf` default on the ESP.

The new slot then gets its three tries. If none reaches `mark-good`, OpenABL falls back to the old
slot, whose entry was never touched.

A root from before this boot chain has no `boards.tsv` or `release` to write an entry from, so the
hook refuses it, and the GRUB-era hook refuses a BLS root (it has no `grub-esp.efi`). Moving between
the two is a reflash.

## A fresh card, and the board

One image serves every board. So a card leaves the build with one entry per populated slot,
`retroforge-a+3.conf` (and `retroforge-b+3.conf` only when built with `RETROFORGE_SLOT_B=1`), on
that slot's own boot partition, and a `loader.conf` on the ESP saying `default retroforge-a.conf`. The
entries carry only the command line every board shares; the DTB is OpenABL's Device model setting.
The first healthy boot's `mark-good` then rewrites the booted slot's entry with the
board's own arguments added (looked up by the running devicetree's `model` in `boards.tsv`), in
place, so the counter is RAUC's to reset. On a board the root does not know it warns and confirms
the boot anyway.

The internal installer and the update hook run on a device that has already booted, so they read
the board off the running devicetree and write the board's entries straight away.

The boot partitions' `\dtbs` are also what OpenABL lists its Device models from (the name, the
panel rotation). They are the real DTBs plus a `/reserved-memory/splash_region` where a tree has
none, because OpenABL 1.2 powers the display down at the hand-over when the tree it installed has no
splash region.

## systemd-boot on the ESP

A loader that does not read Boot Loader Specification entries (an ABL or other UEFI firmware that
starts `\EFI\BOOT\BOOTAA64.EFI` by content) gets systemd-boot there. OpenABL tries a disk's
default files only after all of that disk's entries, so with OpenABL it is reached only when no entry
boots, or when it is picked from OpenABL's menu.

It is `packages/systemd-boot`: `systemd-bootaa64.efi` built from the base's own systemd release
(261.2), installed in the root as `/usr/lib/retroforge/boot/systemd-bootaa64.efi`, with two patches:

| Patch | Why |
|---|---|
| `0001` entries off every partition of the boot disk | Stock systemd-boot reads the ESP and the first XBOOTLDR partition. Ours are on boot-a/boot-b (basic data), so it reads every filesystem on the disk it was started from, ranks their entries as one list as OpenABL does, and resolves each entry's paths on its own partition. `loader.conf` is still the ESP's. |
| `0002` the DTB by the firmware's model | An entry names no devicetree. When the firmware installed one, systemd-boot takes the DTB in the entry's own `\dtbs` whose root `model` (else first `compatible`) is the firmware tree's, so the kernel boots with the DTB of its own build. No firmware tree or no match: the firmware's tree stays. |

The kernel needs no patch: `vmlinuz` is an EFI zboot image (`kernel/kernel.config`), which
systemd-boot, like OpenABL, starts as an ordinary EFI program.

The slot state is the same under either loader. systemd-boot implements the Automatic Boot
Assessment that OpenABL copies: it renames `retroforge-a+3.conf` to `+2-1` before the boot, skips the
`loader.conf` default when that entry has no tries left, and sorts it last, so `mark-good` and RAUC
work unchanged. `loader.conf` sets no timeout, so it boots the default without a menu.

**Who writes it** (`bls_install_sdboot` in `lib-bls.sh`): a card gets it from `image/make-sdcard.sh`
(out of `out/boot`, where `rootfs/lib-assemble-boot.sh` leaves the root's copy); an update's
`post-install.sh` copies it out of the root it just wrote, after the slot's files; the internal
installer copies it last, after the entry, because an ABL that tries internal storage first takes a
disk on `\EFI\BOOT\BOOTAA64.EFI` alone. A root from before it carries none, and then the ESP's copy
is left as it is.

**What it does not do.** OpenABL installs its Device model's DTB from the partition of what it starts,
and for systemd-boot that is the ESP, which carries no `\dtbs`: under OpenABL, systemd-boot sees
whatever tree the firmware had, and keeps it when that tree is no board it knows.

## The kernel command line

The EFI stub **overwrites** `/chosen/bootargs` with the loader's command line, so every argument
has to be on the entry's `options` line or it is silently dropped — which is why the board args are
not in the DTS `/chosen/bootargs`. They come together in `bls_cmdline`:

| Part | Source |
|---|---|
| common args | `BOOT_CMDLINE` + `SESSION_CMDLINE` in `gen-bls.sh`, shipped as `cmdline` |
| board args | the fourth column of `boards.map` |
| `root=` `retroforge.var=` | per slot, as `PARTUUID=`, read off the disk the entry is written for |
| `retroforge.slot=` `rauc.slot=` | per slot, stated outright — a PARTUUID carries no slot letter, and RAUC finds the booted slot from `rauc.slot=` |

The specs are `PARTUUID=` because every retroforge medium carries the same eight GPT names: with a
card inserted on a device installed to internal storage, `PARTLABEL=` resolves to whichever disk
enumerates first.

## Building

```sh
make bootdata
```

`boards.tsv`, `cmdline` and `release` reach the root through `rootfs/lib-assemble-boot.sh`, and a card through
`image/make-sdcard.sh`. An updated slot takes them from inside the root it just installed, so a
root and the entry that boots it always come from one build.
