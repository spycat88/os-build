#!/bin/bash
# Mount an inserted SD card for the session user (ROMs, saves) — the other half of the storage path.
#
# CALLED BY TWO THINGS AND FILTERS FOR NEITHER: block-event.sh (the udev entry point, which has
# already decided this event deserves a mount) and format-device.sh (which has just made the
# filesystem on purpose). Every "should this event be acted on" question — the lock, udevadm settle,
# was-the-media-just-inserted — lives in block-event.sh, so nothing here can misapply one to a
# caller it was not meant for. That separation is not stylistic: holding those checks in this file
# refused the formatter's own post-format mount and left the card unmounted, twice in one afternoon.
#
#   /usr/lib/retroforge/storage/automount.sh add|remove <partition kernel name>
#
# WHY THE OS HAS TO DO THIS AT ALL. The client enumerates drives over UDisks2 — it carries generated
# bindings for the whole API and a CUDisksDrive::ThreadedAdopt — and on this hardware it does notice
# a card: the status bar shows one. What it does NOT do is mount it. Measured 2026-09-02 on an
# internally-installed device: card in, udisksd answering, nothing under /run/media and nothing in
# Settings > Storage.
#
# ONE MOUNT, AT /run/retroforge/sdcard, through a runtime systemd mount unit. It used to go through
# udisks2, which mounts at /run/media/<user>/<label> (a path that changes with every card), plus a
# bind of that at /run/retroforge/sdcard for the [sdcard] network share: one card, two mounts
# (asked for 2026-11-28: one, at the share's path). Everything that reads the card uses this path:
# the share, the plugin's rom_roots.gd, retroforge-scrape and retroforge-launch. udisks2 still sees
# the mount in the mount table, and OpenGamepadUI's Disks menu reads it from there (patch 0066).
#
# THE SESSION USER IS RESOLVED FROM uid 1000, not from `id -u player`. The name is ours to choose and
# the id is pinned in sysusers.d; a udev-triggered unit that dies because a name changed is a card
# that silently stops mounting.
set -euo pipefail

. /usr/lib/retroforge/storage/lib-storage.sh

PROG="${0##*/}"
ACTION="${1:-}"
DEVBASE="${2:-}"
DEVICE="/dev/$DEVBASE"

PLAYER_UID=1000
PLAYER_USER="$(id -nu "$PLAYER_UID" 2>/dev/null || echo player)"

log() { printf '%s: %s\n' "$PROG" "$*" >&2; }

[ -n "$ACTION" ] && [ -n "$DEVBASE" ] || { log "usage: $PROG add|remove <partition>"; exit 22; }

# Where the card is mounted: the [sdcard] network share's path (etc/ksmbd/ksmbd.conf) and the
# library's (rom_roots.gd). ksmbd resolves a share's path when a client connects, so with no card
# there is no folder and the share cannot be opened at all.
SHARE=/run/retroforge/sdcard
SHARE_UNIT=run-retroforge-sdcard.mount

# --- remove: the mount goes with the card ----------------------------------------------------------
if [ "$ACTION" = remove ]; then
    # The card's mount unit is BindsTo= the card and stops on its own; this is a fallback, and ONLY
    # FOR A CARD THAT IS GONE. retroforge-automount@.service is a
    # oneshot without RemainAfterExit, so its ExecStop (this path) runs the moment the add path
    # finishes, with the card still in: the first two versions of the share tore their own bind
    # down here every time (HW 2026-11-26, "Mounted" then "Unmounting" in the same second).
    # Lazy: an SMB client still connected holds the path, and the card is gone either way.
    if [ ! -b "$DEVICE" ] && [ "$(findmnt -rn -o SOURCE --mountpoint "$SHARE" 2>/dev/null | head -n1)" = "$DEVICE" ]; then
        systemctl stop "$SHARE_UNIT" 2>/dev/null || umount -l "$SHARE" 2>/dev/null || true
    fi
    [ -b "$DEVICE" ] || mountpoint -q "$SHARE" 2>/dev/null || rmdir "$SHARE" 2>/dev/null || true
    exit 0
fi

[ "$ACTION" = add ] || { log "unknown action: $ACTION"; exit 22; }
[ -b "$DEVICE" ] || { log "not a block device: $DEVICE"; exit 0; }

DISK="$(storage_disk_of "$DEVICE")" || exit 0

# THE SAME PREDICATES THE FORMATTER USES, for the same reason and in the same order. Mounting is not
# destructive, but adopting a partition off the disk we booted from — or off the vendor's internal
# storage — puts a filesystem the system depends on under the client's management, where the next
# thing offered is a format.
storage_is_sd "$DISK"          || { log "skipping $DEVICE: not a removable SD card"; exit 0; }
storage_is_system_disk "$DISK" && { log "skipping $DEVICE: this system runs from it"; exit 0; }
storage_is_retroforge_partition "$DEVICE" && { log "skipping $DEVICE: a RetroForge system's own partition"; exit 0; }

if findmnt -rn -o SOURCE 2>/dev/null | grep -Fxq "$DEVICE"; then
    log "skipping $DEVICE: already mounted"
    exit 0
fi

# EXT4, EXFAT AND VFAT. Upstream mounted ext4 only, for the Steam library: "We need symlinks for
# Steam for now, so only automount ext4 as that's what Steam will format". That reason does not
# apply to a ROM card: the library reads <card>/roms/<system>/ (the plugin's rom_roots.gd), the
# emulators open a ROM by its path, and exFAT is what nearly every ROM card out there is (and what
# a PC writes without help). exfat and vfat have no owners: uid=/gid= below give every file to the
# player.
#
# Anything else (ntfs, btrfs, f2fs, no filesystem) is still left unmounted.
#
# EXIT 0, where upstream exits 2. Inserting a card from another system is a normal thing for a
# person to do, not a fault, and this runs as a templated systemd unit — a non-zero exit leaves a
# failed unit sitting in `systemctl --failed` for the rest of the boot. That distinction cost this
# branch three rounds of chasing failed units that meant nothing.
FSTYPE="$(lsblk -no FSTYPE "$DEVICE" 2>/dev/null | head -n1 | tr -d '[:space:]')"
case "$FSTYPE" in
    ext4|exfat|vfat) : ;;
    *)  log "skipping $DEVICE: ${FSTYPE:-no filesystem}, not ext4, exfat or vfat (only those cards are automounted)"
        exit 0 ;;
esac

# REPAIR BEFORE MOUNTING, and mount read-only if the repair could not finish. `fsck.ext4 -y` returns
# 0 when the filesystem was clean and 1 when it corrected errors; anything else means it could not
# be made consistent, and mounting such a card read-write is how a card with a damaged journal
# becomes a card with damaged games. Upstream also reported the failure to the Steam client
# (steam://system/devicemountresult); there is no client to tell here, so the read-only mount and
# the journal line are the whole answer.
#
# PER FILESYSTEM. fsck.ext4 -y, fsck.fat -a (dosfstools) and fsck.exfat -p (exfatprogs) all answer 0
# for clean and 1 for corrected; anything else mounts read-only. The exfat and vfat mount option
# errors=remount-ro (below) covers damage found later.
OPTS="noatime"
fsck_rc=0
case "$FSTYPE" in
    ext4)  FSCK=(fsck.ext4 -y) ;;
    vfat)  FSCK=(fsck.fat -a -w) ;;
    exfat) FSCK=(fsck.exfat -p) ;;
    *)     FSCK=() ;;
esac
if [ "${#FSCK[@]}" = 0 ]; then
    log "no checker for $FSTYPE on this image; mounting $DEVICE unchecked"
    OPTS="$OPTS,rw"
else
    "${FSCK[@]}" "$DEVICE" || fsck_rc=$?
    if [ "$fsck_rc" != 0 ] && [ "$fsck_rc" != 1 ]; then
        log "${FSCK[0]} could not repair $DEVICE (status $fsck_rc); mounting READ-ONLY"
        OPTS="$OPTS,ro"
    else
        [ "$fsck_rc" = 0 ] || log "${FSCK[0]} corrected errors on $DEVICE"
        OPTS="$OPTS,rw"
    fi
fi

# ONE CARD. A second partition, or a second card, is left unmounted rather than taking the path
# from the first.
if mountpoint -q "$SHARE" 2>/dev/null; then
    log "skipping $DEVICE: $SHARE already holds $(findmnt -rn -o SOURCE --mountpoint "$SHARE" | head -n1)"
    exit 0
fi

# THE OPTIONS udisks2 USED, which the card has been mounted with all along: nosuid,nodev for media
# anyone can hand the player; uid/gid and 0022 masks so the player owns every file on a card with no
# owners; errors=remount-ro, so damage found while mounted makes the card read-only rather than
# worse; vfat's shortname=mixed,utf8,flush. ext4 keeps its own owners (checked below).
MOUNT_OPTS="nosuid,nodev,$OPTS"
case "$FSTYPE" in
    exfat) MOUNT_OPTS="$MOUNT_OPTS,uid=$PLAYER_UID,gid=$PLAYER_UID,fmask=0022,dmask=0022,iocharset=utf8,errors=remount-ro" ;;
    vfat)  MOUNT_OPTS="$MOUNT_OPTS,uid=$PLAYER_UID,gid=$PLAYER_UID,fmask=0022,dmask=0022,shortname=mixed,utf8,flush,errors=remount-ro" ;;
esac

# A RUNTIME MOUNT UNIT, not a bare mount(8): BindsTo= the card's device unit, so when the card is
# pulled out systemd unmounts it at once and nothing keeps a vanished card mounted. (The remove path
# above must not do it for a card still in: see there.) LazyUnmount, because an SMB client or a game
# still holding a file would otherwise make that stop fail, and the card is gone either way. The
# folder is made 0000 before the mount, so if it is ever left behind it can be neither listed nor
# written; the remove path deletes it. DEVBASE is a kernel name (mmcblk0p1): no character in it
# needs escaping in a unit name. retroforge-sdcard-share.service makes the network share follow it.
mkdir -p "${SHARE%/*}"
[ -d "$SHARE" ] || mkdir -m 0000 "$SHARE"
cat > "/run/systemd/system/$SHARE_UNIT" <<UNIT
# Written by $0 for $DEVICE: the SD card, the [sdcard] network share (etc/ksmbd/ksmbd.conf).
[Unit]
Description=SD card
BindsTo=dev-$DEVBASE.device
After=dev-$DEVBASE.device
Wants=retroforge-sdcard-share.service

[Mount]
What=$DEVICE
Where=$SHARE
Type=$FSTYPE
Options=$MOUNT_OPTS
LazyUnmount=yes
UNIT

# STDERR IS KEPT: a failure arrives in the journal with its own reason, never a blanket one (the
# udisks call this replaces once logged every failure as "udisks refused to mount", HW 2026-09-03).
err="$(mktemp)"
mount_rc=0
{ systemctl daemon-reload && systemctl start "$SHARE_UNIT"; } 2>"$err" || mount_rc=$?
reason="$(tr -d '\r' < "$err" | tr '\n' ' ')"; rm -f "$err"
if [ "$mount_rc" != 0 ] || ! mountpoint -q "$SHARE"; then
    log "could not mount $DEVICE: ${reason:-$SHARE_UNIT did not mount it}"
    exit 1
fi
mountpoint="$SHARE"
log "mounted $DEVICE at $mountpoint ($MOUNT_OPTS)"

# THE MOUNTPOINT MUST BE WRITABLE BY player, or the card mounts and then nothing can install to it.
# root_owner= at mkfs time covers cards WE formatted; this covers everything else — a card formatted
# by another system whose root directory belongs to some other uid. Tested as player rather than
# assumed from the mode bits, because the answer depends on ownership, mode and the filesystem.
if ! setpriv --clear-groups --reuid "$PLAYER_UID" --regid "$PLAYER_UID" test -w "$mountpoint" 2>/dev/null; then
    log "$mountpoint is not writable by $PLAYER_USER; opening it up"
    chmod 777 "$mountpoint" 2>/dev/null || log "could not chmod $mountpoint — installs to this card will fail"
fi

# --- THE ROM FOLDERS ON THE CARD -----------------------------------------------------------------
# The library reads <card>/roms/<system>/ (the plugin's rom_roots.gd, retroforge-scrape's rom_roots).
# Every card mounted read-write gets it, and the system folders ~/roms has, wherever missing, so a
# card put in the slot is ready to fill over the [sdcard] share with no setup (asked for 2026-11-26;
# only cards with a roms folder, or our own formatted ones, used to get any). Ports aside: a port
# only runs from ~/roms/ports. Created as the player, so the folders are theirs on ext4 too (exfat
# and vfat belong to the player by mount option); never fatal, the mount is what matters.
if [[ "$OPTS" == *,rw ]]; then
    card_roms="$mountpoint/roms"
    if [ ! -d "$card_roms" ]; then
        setpriv --clear-groups --reuid "$PLAYER_UID" --regid "$PLAYER_UID" mkdir "$card_roms" 2>/dev/null \
            && log "created $card_roms" || log "could not create $card_roms"
    fi
    if [ -d "$card_roms" ]; then
        player_home="$(getent passwd "$PLAYER_UID" | cut -d: -f6)"
        for sysdir in "${player_home:-/home/$PLAYER_USER}"/roms/*/; do
            sys="$(basename "$sysdir")"
            [ "$sys" = ports ] && continue
            [ -d "$card_roms/$sys" ] && continue
            setpriv --clear-groups --reuid "$PLAYER_UID" --regid "$PLAYER_UID" mkdir "$card_roms/$sys" 2>/dev/null || true
        done
        log "$card_roms holds ROMs: the library lists them while the card is in"
    fi
fi

# --- NOBODY IS TOLD ABOUT THE MOUNT --------------------------------------------------------------
# The Steam-era announcements (steam://addlibraryfolder after a mount, devicemountresult on a
# failed fsck) went with the client; the reasoning behind dropping them is in git history.
# OpenGamepadUI's Disks menu reads the mount table, and the RetroForge plugin finds its roms
# folder by looking (rom_watch.gd polls every few seconds), so no signal is needed for hot swap.
