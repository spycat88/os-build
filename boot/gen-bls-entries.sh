#!/usr/bin/env bash
# retroforge Boot Loader Specification (BLS) entry generator.
#
#   boot/gen-bls-entries.sh <outdir>
#
# Writes one Type #1 BLS entry per board, <outdir>/<board-id>.conf, which rootfs/assemble-rootfs.sh
# installs as /boot/loader/entries/ in the root. The stage-2 grub.cfg (boot/gen-grub-cfg.sh) turns
# them into its menu with GRUB's own `blscfg` (the upstream blsuki module, embedded by boot/grub.sh).
# Pure text, like the two config generators, so tests/test-stage2-grub.sh runs it on a bare host.
#
# WHY THE ENTRIES LIVE IN THE ROOT. RAUC writes a root image verbatim, so entries that ship inside it
# always describe the kernel, initramfs and DTBs beside them: no update step has to keep a menu in
# step with a root, and a rollback boots the old root's own entries.
#
# ONE ROOT IMAGE SERVES BOTH SLOTS, so nothing slot-specific can be written here. The slot letter
# and the three partition specs are GRUB variables in `options`, which blscfg expands when it builds
# the menu: $rootspec/$varspec/$efispec (PARTUUID=, else PARTLABEL=) and $rf_slot, all set by the
# per-slot stage-2 grub.cfg before it calls blscfg.
#
# THE PATHS ARE RELATIVE TO THE ROOT'S FILESYSTEM, where /boot is a plain directory. blscfg emits
# them as written, so they resolve against GRUB's $root when the entry runs; the stage-2 config sets
# $root to this slot's root partition before it calls blscfg.
#
# THE FILE NAME IS THE MENU ENTRY ID. blscfg uses the name without .conf as the entry's id, so the
# names are the boards.map ids — the values the grubenv's saved_entry already holds, and the ones
# the stage-2 config maps OpenABL's Device model to. A saved board keeps working across the switch.
set -euo pipefail
shopt -s nullglob

OUTDIR="${1:-}"
[ -n "$OUTDIR" ] || { echo "usage: boot/gen-bls-entries.sh <outdir>" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BOARDS="$ROOT/boot/boards.map"
DTS="$ROOT/kernel/dts/qcom"
[ -f "$BOARDS" ] || { echo "missing input: $BOARDS" >&2; exit 1; }

# --- the common kernel command line -------------------------------------------------------------
# Board-specific args come from boards.map; root=/retroforge.var=/retroforge.efi=/retroforge.slot= are
# per-slot, and reach each entry's `options` as GRUB variables the stage-2 grub.cfg sets. This replaces the old boot/cmdline file, which the android-bootimg backend
# baked into the image header: with a UEFI chain the EFI stub OVERWRITES /chosen/bootargs with
# GRUB's command line, so every argument has to be in `options` or it is not applied.
# loglevel=3 is NOT redundant with `quiet`, and the difference is visible on the panel: `quiet`
# raises the console level to 4, which still prints KERN_ERR. drm/msm emits a steady run of
# `*ERROR*` lines during DPU bring-up, and every one of them lands on top of the boot splash.
# 3 keeps the genuinely fatal ones and drops the rest. Nothing is lost — the journal still has
# them all, which is the only place anyone reads them on a board with no serial console.
# cpuidle.governor=teo picks the TEO idle governor over menu, which would otherwise win on rating;
# see the cpuidle block in kernel/kernel.config for why.
# NOT audit=0. Kernel auditing is kept off by journald instead (usr/lib/systemd/journald.conf.d/
# 10-retroforge-audit.conf): audit=0 never registers the audit netlink socket, so every record PAM,
# sshd or dbus-broker sent made the kernel exec modprobe and wait for it.
# cgroup_favordynmods=1: moving a process between cgroups otherwise waits out an RCU grace period,
# 10-20 ms on the Air X with lazy RCU, and every login, scope and game launch moves one; with it the
# move is ~free, for a slightly costlier fork and exit (2026-10-31).
# fsck.repair=yes: systemd-fsck answers yes for /home and the ESP. In its default preen mode,
# damage it will not fix alone fails the check, and /home (nofail) is then simply not mounted:
# a session with no ROMs, saves or Steam, and nobody at a console to run fsck.
BOOT_CMDLINE="quiet loglevel=3 video=efifb:off console=tty0 cgroup.memory=nokmem,nosocket nosoftlockup panic=5 cpuidle.governor=teo cgroup_favordynmods=1 fsck.repair=yes"

# The installed system only, not the installer (which prints its failure log to tty1 and so needs
# the console there): no fbdev emulation, so the kernel puts nothing on the panel itself and the boot
# splash's modeset is the first. fbdev's own lit the panel black at ~1.2 s, and the splash's then had
# to be a second, full one: msm reserves its colour blocks (DSPPs) only in a modeset, and the splash
# sets the colour matrix gamescope later keeps, so that gamescope's first frame is not a modeset too.
# Each was ~0.7 s of the panel off (Air X, 2026-11-01). With no fbdev there is no kernel console either,
# which was already kept off tty1, the session's VT: bound there, it took the panel back the moment the
# splash let go of DRM master.
SESSION_CMDLINE="drm_kms_helper.fbdev_emulation=0"

# --- board catalog ------------------------------------------------------------------------------
declare -a pids=() pnames=() pdtbs=() pbootargs=()
while IFS=$'\t' read -r id name dtb bootargs; do
  [ -n "$id" ] || continue
  [[ $id == \#* ]] && continue
  [ -n "$dtb" ] || continue
  pids+=( "$id" ); pnames+=( "$name" ); pdtbs+=( "$dtb" ); pbootargs+=( "$bootargs" )
done < "$BOARDS"
[ "${#pids[@]}" -gt 0 ] || { echo "no board rows in ${BOARDS#"$ROOT"/}" >&2; exit 1; }

# Filename-derived entries: any board .dts with no catalog row. The RP6's top-dpad variant is a
# hardware revision with its own DTB but the same board otherwise, so it inherits its parent's
# bootargs by stripping the suffix. Anything else is a catalog gap and fails the build rather than
# shipping a board nobody can select.
declare -a dbases=() dparents=()
for dts in "$DTS"/*.dts; do
  base="$(basename "$dts" .dts)"
  printf '%s\n' "${pdtbs[@]}" | grep -qx "$base" && continue
  parent="${base%-top-dpad}"
  printf '%s\n' "${pdtbs[@]}" | grep -qx "$parent" || {
    echo "no catalog row for DTB $base and no parent to derive from — add it to boot/boards.map" >&2
    exit 1
  }
  dbases+=( "$base" ); dparents+=( "$parent" )
done

mkdir -p "$OUTDIR"
rm -f "$OUTDIR"/*.conf

emit_entry() {  # <id> <name> <dtb> <board bootargs>
  local eid=$1 ename=$2 edtb=$3 ebootargs=$4 opts
  opts="$BOOT_CMDLINE $SESSION_CMDLINE $ebootargs root=\$rootspec rootfstype=btrfs rootwait ro retroforge.var=\$varspec retroforge.efi=\$efispec retroforge.slot=\$rf_slot rauc.slot=\$rf_slot"
  opts="$(printf '%s' "$opts" | tr -s ' ')"
  cat >"$OUTDIR/$eid.conf" <<EOF
# retroforge BLS entry — GENERATED by boot/gen-bls-entries.sh; do not edit.
title      ${ename:-$eid}
linux      /boot/vmlinuz.efi
initrd     /boot/initramfs-retroforge.img
devicetree /boot/dtbs/${edtb}.dtb
options    $opts
EOF
}

n=0
for i in "${!pids[@]}"; do
  emit_entry "${pids[$i]}" "${pnames[$i]}" "${pdtbs[$i]}" "${pbootargs[$i]}"; n=$((n+1))
  for j in "${!dbases[@]}"; do
    [ "${dparents[$j]}" = "${pdtbs[$i]}" ] || continue
    base="${dbases[$j]}"
    derived_name="$(sed -n 's/^[[:space:]]*model = "\(.*\)";/\1/p' "$DTS/$base.dts" | head -1)"
    [ -n "$derived_name" ] || derived_name="${pnames[$i]} (${base#*-})"
    emit_entry "$base" "$derived_name" "$base" "${pbootargs[$i]}"; n=$((n+1))
  done
done

echo "  ok   BLS entries -> ${OUTDIR#"$ROOT"/}  ($n entries)"
