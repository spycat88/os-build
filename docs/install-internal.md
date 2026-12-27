# Installing to internal storage

RetroForge normally runs from the SD card you flashed it to. **Settings > General > Internal
storage** puts it on the device's own internal storage instead, alongside Android, so the device boots
with no card in it.

> **The free slot holds ROMs too.** Once RetroForge runs from internal storage, a card in the slot
> (ext4, exFAT or FAT32) is mounted for the player, and every `roms/<system>/` folder on it joins the
> library beside `~/roms`: see [SD card ROMs](#sd-card-roms).

The installer is part of the card's own OS. It downloads the latest release from the channel picked in
**Updates**, from the same host `retroforge-update` uses, so there has to be a bundle published in that
channel ([ota.md](ota.md)). The card's OS itself is not copied. Connect to Wi-Fi in Settings first.

- [What it does to the device](#what-it-does-to-the-device)
- [The install, step by step](#the-install-step-by-step)
- [Copying your /home](#copying-your-home)
- [When it refuses](#when-it-refuses)
- [When it fails](#when-it-fails)
- [How it runs](#how-it-runs)
- [SD card ROMs](#sd-card-roms)
- [Testing it on a dev card](#testing-it-on-a-dev-card)
- [Factory reset](#factory-reset)
- [What it deliberately does not do](#what-it-deliberately-does-not-do)

---

## What it does to the device

**Android stays bootable and arrives factory-reset.** The bootloader on these handhelds is a chooser,
so the device keeps both systems.

**Android's user data is destroyed.** Apps, saves, photos: everything in its `userdata` partition.
There is no way around it: `userdata` cannot be shrunk in place, so the installer deletes it, recreates
it at the size you choose, and appends RetroForge's eight partitions into the space that frees. You
choose how much Android keeps, on screen, before anything is written.

**Nothing outside that span is touched.** The safety property is geometric, not a list of names: every
sector the installer writes falls inside the old `userdata`'s extent or in space that was already
unallocated. The firmware partitions (`xbl`, `abl`, `devinfo`, `super`, every OEM one) sit outside it
and are safe by construction, on any layout, including boards nobody has captured.

**RetroForge on your SD card is not touched.** Its partitions are refused as a target outright, and
nothing on it is ever written.

**Your games and saves can come across.** When the card's `/home` (ROMs, BIOS files, saves, save
states and settings) fits in the `/home` the install would create, the installer asks whether to copy
it; otherwise the new `/home` starts empty. See [Copying your /home](#copying-your-home).

**Your Wi-Fi networks do come across.** Every Wi-Fi profile NetworkManager has on the card (the
networks joined in Settings, and a dev card's baked-in one) is copied into the new slot's `/etc`
overlay, so the first internal boot joins the same network. Other connection types are left behind.
This is best-effort: a profile that cannot be copied is logged, and the install carries on.

**So does the SSH host key.** The card's `ssh_host_*_key` pairs are copied into the same `/etc` overlay
(`ssh/`), so a computer paired with the card does not see a changed host key on the internal install.
With [the /home copy](#copying-your-home) its `authorized_keys` comes across too, and it stays paired.
Best-effort as well: a key that is missing is generated at the first boot, as on a new card.

**On a device that already runs RetroForge internally**, the installer replaces it completely,
**including `/home`**. A repair that keeps `/home` is not offered yet; the pre-flight screen says so.

---

## The install, step by step

1. **Settings > General > Internal storage > Install.** The row appears only when the device booted
   from a card. It asks the update server what it would install, and stops here if it cannot find out.
2. **Confirmation dialog.** It names the version and says RetroForge closes. Nothing is erased yet.
3. **Pre-flight.** The session ends and the installer takes the panel: the target disk, its model and
   size, what Android keeps (**left/right to change**), what RetroForge gets, **every partition that
   will be destroyed, by index and name**, and what will be downloaded. Every figure is measured by the
   same programs that will act on it.
4. **Copy your games and saves?** Asked only when the card's `/home` fits: **Copy** (bottom button)
   brings it across, **Start empty** (right button) does not, SELECT goes back to the pre-flight.
5. **Consent.** A random four-button sequence, drawn as positions on a diamond and echoed back. The
   buttons are named by **position**, never by letter: `A` is a different physical button on an AYANEO
   Pocket ACE than on a Pocket S2. A wrong press re-randomises rather than locking you out. **SELECT
   aborts**, and it is never part of a sequence.
6. **Progress.** The spine's own steps, with the download percentage read off its output.
7. **Done.** Power off, remove the card, power on. It boots from internal storage from then on, with
   or without the card.

Nothing is written to the disk until after step 5. The bundle is verified *before* consent is asked,
so a download that will not verify costs you nothing. Cancel and Restart both reboot, back into the
card if the install did not finish.

Once an internal install exists, **Linux mode boots it and not the card: internal wins.** The
bootloader's **force external** option is the way back to the card, and to this installer. The very
last byte the installer writes is the internal bootloader entry, so an interrupted install still boots
the card.

---

## Copying your /home

`installer/home-copy.sh` decides whether the card's `/home` fits, and the UI and the spine both ask it,
so the question is only put when the spine will agree.

- **What fits.** The card's `/home` usage (df's used figure for its filesystem) plus 1 GiB of room to
  keep playing has to fit in the new `/home`, less 2% and 1 GiB for the new filesystem's own overhead.
  The new `/home` is what `carve.sh plan` gives RetroForge at the chosen Android share, less the fixed
  partitions (`genpart.sh --min`). The pre-flight says on the **RetroForge gets** line whether it
  fits, and giving Android less (left) is how to make room.
- **Checked twice.** The spine (`--copy-home`, fresh installs only) asks again before consent, and
  refuses with nothing written if it does not fit, or if `/home` is on the target disk rather than
  the card. The consent screen then says the card's `/home` is read.
- **The copy.** After the empty player home is staged and before the boot entry is written: `tar`
  to `tar`, numeric owners, xattrs and sparse files kept, `lost+found` left out, with a progress bar
  on the `/home` step. The card is only read.
- **Best-effort.** A copy that fails does not fail the install (Android's data is already gone by
  then, and the card still holds everything). The done screen says it did not finish, and the
  install record notes it; whatever was copied stays.

---

## When it refuses

The installer picks its own target and will not be argued with. What it says, and what it means:

| On screen | Why |
|---|---|
| `partition N (ROCKNIX) is a bootable ESP that is not ours` | Another distribution is installed on that disk. Remove it first: the installer will not take a disk it does not understand. |
| `no partition named 'userdata' -- this board is not supported yet` | Nothing on the disk is safe to shrink. |
| `userdata and the free space after it total N GiB` | Not enough room for both Android and RetroForge. |
| `sgdisk reports GPT problems` / `the GPT is damaged or absent` | The partition table is not readable. A damaged table is refused rather than repaired: "damaged" and "a layout we do not understand" cannot be told apart from here. |
| `a process of the session user is still running` | Something of `player`'s survived the session ending, and it could answer the consent screen. Restart and try again. |

A refusal always names the disk and the reason. There is no override flag, deliberately.

---

## When it fails

The screen says which of two states the device is in: nothing was written, or the disk was modified
and Android's data is gone. **Try again** re-runs from the top; it takes no backups, so a second run is
designed to be the recovery. **Restart** goes back to the card's own session, where you can reconnect
to Wi-Fi and start again from Settings.

The log is `/var/log/retroforge/install.log` on the card, written when the installer's unit stops: the
build identity, the installer's journal, NetworkManager's, the kernel ring and the install record. A
paired computer can read it over SSH (`player` can read it; [remote-access.md](remote-access.md)).

---

## How it runs

`retroforge-installer.service` runs as root; OGUI stays `player`. The one privileged step is
`50-retroforge-installer.rules`, which lets the active local session `start` that one unit. The unit has
no arguments and no `[Install]`. It runs gamescope with `installer/ui` as its only client, and it
reboots on every stop, except a finished install, which powers off.

**`player` must not outlive the session.** It lingers, it is in `input` so it can open `/dev/uinput`,
InputPlumber's bus takes calls from anyone, and the sequence is on `confirm-ui`'s command line, so a
leftover process could read the sequence and press it. The unit therefore conflicts with
`user@1000.service`, closes logins with `/run/nologin`, and ends every session of the user; the spine
then refuses to ask for consent if a process of that uid is alive.

The components live in `installer/` and ship into `/usr/lib/retroforge/install/`, listed in
`installer/shipped-files`. `rootfs/guard-rootfs.sh` checks a release root against that list and against
every tool the install path calls. `tests/test-installer-shipped.sh` checks the lists themselves.

---

## SD card ROMs

On an internal install the card slot is free, and a card in it is a second ROM library.

- **Layout.** Put games in `roms/<system>/` at the root of the card, the same folder names as
  `~/roms` (`roms/psx`, `roms/gba`, ...). Every card gets `roms/` and the system folders `~/roms`
  has, where missing, each time it is mounted read-write, so a new card is ready to fill. Ports stay
  in `~/roms/ports`: a port does not run from a card.
- **Filesystems.** ext4, exFAT and FAT32 are mounted (`/usr/lib/retroforge/storage/automount.sh`),
  each checked first (`fsck.ext4`, `fsck.exfat`, `fsck.fat`); one that cannot be repaired mounts
  read-only.
- **Settings > Disks** lists the card under /home's disk, even with nothing on it mounted (a new or
  NTFS card), and **Format SD Card** under its name and size (OGUI patch 0053; never on the card a
  card boot runs from). It asks first, then unmounts the card (the share with it), deletes every
  partition, writes one exFAT partition (MBR, label `RETROFORGE`) and mounts it again with `roms/`
  and the system folders (`retroforge-format-sdcard --exfat`, through polkit: only from the device's
  own screen).
- **Hot swap.** The library looks at the card every 5 seconds (the plugin's `rom_watch.gd`), so its
  games appear 5 to 10 seconds after the card goes in and disappear the same way after it comes out.
  Not while a game runs: the rescan waits for the game to exit. Starting a card's game after the
  card was pulled tells the player to put it back.
- **Names.** A game on both the card and internal storage shows twice, the card's copy as
  "Name (SD card)". Per-game settings and art are keyed by system and file name, so they are shared
  by the two copies and stay on internal storage when the card is out.
- **Art and emulators.** `retroforge-scrape` scrapes the card's ROMs into the same art folder, and the
  emulators start a card's ROM by its path like any other. The emulators' own game lists (Open from
  Main menu > Apps) still only show `~/roms`.
- **Where it is mounted.** At `/run/retroforge/sdcard`, once (`automount.sh`, a runtime systemd mount
  unit bound to the card), and unmounted when the card is pulled out. The library, the scraper, the
  launcher and the share all read it there.
- **Network share.** `[sdcard]` (`smb://retroforge.local/sdcard`) is the card itself, that mount.
  With no card the share cannot be opened. ksmbd restarts as a card goes in or out
  (`retroforge-sdcard-share.service`): every connected client drops for a moment and reconnects,
  to the card or to no card, instead of browsing a card that was pulled out.

The card that RetroForge itself runs from is never mounted, so none of this happens on a card boot.

---

## Testing it on a dev card

A dev image (`RETROFORGE_MODE=dev` in `/etc/retroforge-release`) installs **itself**: it does not ask
the update server. `release-info` answers with the root the card booted from
(`BUNDLE=running:<device>`), and `retroforge-install` copies that slot into root-a byte for byte, up to
the filesystem's size, then runs the same handler a bundle install does (`post-install-fresh.sh`
re-randomises the fsid and seeds var-a). Before the carve it checks that the device is the mounted
root, holds btrfs, and fits root-a. Only the OS slot is copied: `/home` is staged empty (or the card's copied, when asked) and `/var`
comes from the image's seed, exactly as with a bundle. The dev keyring and the `dev` channel pin
come along, so the installed device takes later dev bundles as updates.

To test a bundle instead, serve it (rauc streams it over NBD and needs `Range`, so
nginx, not `python3 -m http.server`) and name it to the unit:

```bash
make bundle
docker run --rm -p 8088:80 -v "$PWD/out/images:/usr/share/nginx/html:ro" nginx:alpine
```

```bash
# on the device, as root
systemctl edit retroforge-installer.service --stdin <<'CONF'
[Service]
Environment=RETROFORGE_INSTALL_BUNDLE=http://<host>:8088/<bundle>.raucb
CONF
```

Then use the Settings row. A dev card keeps root SSH while the installer runs, and the spine can be
driven from a root shell with `RETROFORGE_CONFIRM=/usr/lib/retroforge/install/confirm-tty` once the
session is stopped.

`installer/probe-internal.sh` is the read-only recon for a new board.

---

## Factory reset

An installed device no longer needs a card to start over. **Settings > General > Factory reset** has
two rows:

- **Reset settings, keep games** keeps `roms`, `bios`, `saves` and `states` (the four shared folders)
  and erases everything else: settings, Wi-Fi networks, Bluetooth pairings, sign-ins, downloaded
  emulators, ROM art, installed PC games, paired computers.
- **Erase everything** recreates `/home` empty.

Neither changes the RetroForge version or touches Android or the storage the device did not start
from (the SD card, or the internal storage). Both use the installer's gate: the
session ends and the reset screen asks for the four-button sequence before anything is written. The
device then restarts, and the initramfs carries the reset out before `/var` is mounted (both `var`
slots reseeded, `/home` emptied or recreated), so the next start is a first boot. A reset that is
interrupted runs again at the next boot; one that fails three times is given up and the device starts
as it is. Design and decisions: `.claude/plans/factory-reset.plan.md`.

---

## What it deliberately does not do

- **No repair that keeps `/home`.** A disk that already carries RetroForge gets a full replacement.
- **No backups.** A plain-text record of the pre-state goes into the log, best-effort, and it never
  blocks an install.
- **No target override.** The disk is chosen by the rules above or the install does not happen.
- **No network setup.** It starts from Settings, where Wi-Fi already is.

---

## See also

- [ota.md](ota.md) — the update server and the channels
- [internal-storage.md](internal-storage.md) — the captured partition layouts these rules were
  derived from
- [RUNBOOK.md](RUNBOOK.md#recovery-when-it-does-not-boot) — recovery for a device that will not boot
