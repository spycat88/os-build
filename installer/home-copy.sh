#!/usr/bin/env bash
# retroforge internal install — carrying the SD card's /home across to the internal /home.
#
#   home-copy.sh plan <disk> <userdata-gib>   does the card's /home fit the /home this carve makes?
#   home-copy.sh copy <dest>                  copy the card's /home into <dest>, a mounted, empty
#                                             (freshly staged) home filesystem
#
# WHY IT IS ITS OWN COMPONENT. Two programs have to agree on whether the copy fits: the UI, which only
# asks the question when the answer is yes, and the spine, which checks again before consent because
# the UI is not trusted downstream. A rule written twice is how the halves drift apart (the 0 GiB the
# consent screen once quoted is the example every file here cites), so both ask this file.
#
# THE SOURCE IS THE RUNNING /home. The installer is started from a card, so /home is the card's home
# partition; the spine refuses a source on the disk being installed to, which is what makes "the card"
# true rather than assumed. The session user is gone by the time the copy runs (the installer's unit
# ends it, and the spine refuses consent while a process of it is alive), so nothing writes to it
# while it is read.
#
# THE CARD IS ONLY READ. Nothing here writes to the source: tar reads it, and df measures it.
#
# `plan` prints KEY=VALUE lines and exits 0 whenever it could answer, fits or not:
#   SOURCE        the device /home is mounted from
#   SOURCE_BYTES  what is in use on it (df's used, the filesystem's own figure)
#   SOURCE_GIB    the same, rounded UP, for a screen
#   HOME_MIB      the /home partition this carve would create (carve.sh plan, less the fixed layout)
#   HOME_GIB      the same, rounded down
#   FREE_GIB      roughly what the player has left on the new /home after the copy
#   FITS          1 or 0
#   REASON        when FITS=0, one line saying why
# and exits non-zero, with the reason on stderr, when it could not measure at all.
set -euo pipefail

PROG=${0##*/}
log() { printf '[%s] %s\n' "$PROG" "$1"; }
die() { printf '[%s] ERROR: %s\n' "$PROG" "$1" >&2; exit 1; }

SELFDIR="$(cd "$(dirname "$0")" && pwd)"
# Seams for the suites: the source directory, and carve.sh.
SRC=${RETROFORGE_HOME_SRC:-/home}
CARVE=${RETROFORGE_CARVE:-}
if [ -z "$CARVE" ]; then
  for c in "$SELFDIR/carve.sh" /usr/lib/retroforge/install/carve.sh; do
    [ -x "$c" ] && { CARVE="$c"; break; }
  done
fi
GENPART=${RETROFORGE_GENPART:-}
if [ -z "$GENPART" ]; then
  for c in "$SELFDIR/genpart.sh" /usr/lib/retroforge/install/genpart.sh "$SELFDIR/../image/genpart.sh"; do
    [ -x "$c" ] && { GENPART="$c"; break; }
  done
fi
# How often the copy reports progress, in seconds.
PROGRESS_EVERY=${RETROFORGE_HOME_COPY_PROGRESS:-3}

GIB=1073741824
MIB=1048576

# df's figures for the filesystem holding $SRC: "<source> <target> <used-bytes>".
src_df() {
  df -B1 --output=source,target,used "$SRC" 2>/dev/null | awk 'NR == 2 { print $1, $2, $3 }'
}

usage() {
  printf 'usage: %s plan <disk> <userdata-gib> | copy <dest>\n' "$PROG" >&2
  exit 2
}

# --- plan ------------------------------------------------------------------------------------------
# HEADROOM, and why it is two terms. The new filesystem's own overhead comes off the partition before
# anything is copied: ext4's inode tables are ~1.6% at the default inode ratio, and its journal is up
# to 1 GiB on a partition this size. Then the player needs room to keep playing -- a /home filled to
# the last block is a device whose next save fails. So: 2% and 1 GiB for the filesystem, and 1 GiB
# free for the player, at least. It errs towards not offering a copy that could run out of room
# halfway; the card is still there either way.
plan() {
  local disk="$1" gib="$2" df_line source target used carve_out window min home_bytes usable need

  [ -d "$SRC" ] || die "$SRC does not exist"
  df_line="$(src_df)"
  [ -n "$df_line" ] || die "df cannot measure $SRC"
  read -r source target used <<<"$df_line"
  case "$used" in ''|*[!0-9]*) die "df gave no usable figure for $SRC: '$used'" ;; esac
  # A /home that is not its own mount is the root's directory, not a home partition. On a card it is
  # always its own (fstab); anything else is not a situation this should guess about.
  [ "$target" = "$(cd "$SRC" && pwd -P)" ] || [ "$target" = "$SRC" ] \
    || die "$SRC is not a mounted filesystem of its own (it is part of $target)"

  [ -n "$CARVE" ] && [ -x "$CARVE" ] || die "cannot find carve.sh"
  [ -n "$GENPART" ] && [ -x "$GENPART" ] || die "cannot find genpart.sh"
  carve_out="$("$CARVE" plan "$disk" "$gib" 2>/dev/null)" \
    || die "carve.sh cannot plan a ${gib} GiB Android on $disk"
  window="$(printf '%s\n' "$carve_out" | sed -n 's/^RETROFORGE_MIB=//p')"
  case "$window" in ''|*[!0-9]*) die "carve.sh gave no RETROFORGE_MIB" ;; esac
  # /home is the layout's `rest`: everything RetroForge gets, less the fixed partitions. genpart.sh's
  # --min is exactly that sum (plus a MiB of slack), so the layout is not restated here.
  min="$("$GENPART" --min)"
  case "$min" in ''|*[!0-9]*) die "genpart.sh --min gave no figure" ;; esac
  [ "$window" -gt "$min" ] || die "carve.sh leaves ${window} MiB, less than the fixed layout's ${min} MiB"

  home_bytes=$(( (window - min) * MIB ))
  usable=$(( home_bytes - home_bytes / 50 - GIB ))
  need=$(( used + GIB ))

  printf 'SOURCE=%s\n' "$source"
  printf 'SOURCE_BYTES=%s\n' "$used"
  printf 'SOURCE_GIB=%s\n' "$(( (used + GIB - 1) / GIB ))"
  printf 'HOME_MIB=%s\n' "$(( window - min ))"
  printf 'HOME_GIB=%s\n' "$(( home_bytes / GIB ))"
  if [ "$need" -le "$usable" ]; then
    printf 'FREE_GIB=%s\n' "$(( (usable - used) / GIB ))"
    printf 'FITS=1\n'
  else
    printf 'FREE_GIB=0\n'
    printf 'FITS=0\n'
    printf 'REASON=the SD card'"'"'s /home uses %s GiB and the new /home would hold about %s GiB\n' \
      "$(( (used + GIB - 1) / GIB ))" "$(( usable > 0 ? usable / GIB : 0 ))"
  fi
}

# --- copy ------------------------------------------------------------------------------------------
# tar to tar, not cp: it keeps owners by number (the target is not resolving names through the card's
# passwd, and both sides are uid 1000 anyway), hard links, sparse files and xattrs, and it can leave
# out lost+found, which the new filesystem already has. --one-file-system so nothing mounted under
# /home (there should be nothing) is followed off the card.
#
# The progress line is the shape the UI already reads off the spine's pipe for rauc's stream
# ("NN% message"), so the /home phase gets a bar without the UI learning anything new. It is measured
# from the destination's used space against the source's, which is close enough for a bar and
# capped at 99 until tar says it is done.
copy() {
  local dest="$1" df_line source target total start now pct pid rc=0

  [ -d "$SRC" ] || die "$SRC does not exist"
  [ -d "$dest" ] || die "no destination at $dest"
  df_line="$(src_df)"
  read -r source target total <<<"${df_line:-- - 0}"
  case "$total" in ''|*[!0-9]*) total=0 ;; esac
  start="$(df -B1 --output=used "$dest" 2>/dev/null | awk 'NR == 2 { print $1 }')"
  case "$start" in ''|*[!0-9]*) start=0 ;; esac

  log "copying $SRC ($source, $(( (total + GIB - 1) / GIB )) GiB) into $dest"
  (
    set -o pipefail
    tar -C "$SRC" --one-file-system --xattrs --numeric-owner --sparse \
        --exclude=./lost+found -cf - . \
      | tar -C "$dest" --xattrs --xattrs-include='*' --numeric-owner -xpf -
  ) &
  pid=$!

  while kill -0 "$pid" 2>/dev/null; do
    if [ "$total" -gt 0 ]; then
      now="$(df -B1 --output=used "$dest" 2>/dev/null | awk 'NR == 2 { print $1 }')"
      case "$now" in ''|*[!0-9]*) now="$start" ;; esac
      pct=$(( (now - start) * 100 / total ))
      [ "$pct" -ge 0 ] || pct=0
      [ "$pct" -le 99 ] || pct=99
      printf '%3d%% copying your games and saves from the SD card\n' "$pct"
    fi
    sleep "$PROGRESS_EVERY"
  done
  wait "$pid" || rc=$?
  [ "$rc" = 0 ] || die "copying $SRC into $dest failed (tar exited $rc)"
  sync
  printf '100%% copying your games and saves from the SD card\n'
  log "copied $SRC into $dest"
}

case "${1:-}" in
  plan) [ $# -eq 3 ] || usage
        case "$3" in ''|*[!0-9]*) die "userdata size must be a whole number of GiB, got '$3'" ;; esac
        plan "$2" "$3" ;;
  copy) [ $# -eq 2 ] || usage; copy "$2" ;;
  *)    usage ;;
esac
