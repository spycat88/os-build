#!/usr/bin/env bash
# retroforge cross toolchain ("xtc") -- x86_64-hosted gcc, binutils and ccache for the arm64 builder.
#
# WHY. The overlay packages (packages/build-overlay.sh) are built by makepkg in the arm64 builder
# under qemu-user on an x86_64 box, and qemu runs the COMPILER too: every cc1, as, ld, lto1 and strip
# is emulated, which is what makes mesa, ffmpeg and friends take hours. This makes the same compiler,
# built to run on x86_64, and build-overlay.sh drops it into each build container over the aarch64
# one (build/xtc/install.sh). Configure scripts, meson, make, python, bash stay emulated, so nothing a
# PKGBUILD does has to know it is being cross-compiled: it still sees an aarch64 machine with an
# aarch64 gcc in /usr/bin. Only the time the compiler takes changes.
#
# SAME COMPILER, NOT JUST A CROSS COMPILER. A distro aarch64-linux-gnu-gcc would be another version
# with other defaults and other include paths, and the packages would quietly differ from a native
# build. This one is built from the builder's own snapshot: the gcc and binutils SOURCE PACKAGES
# ($SNAPSHOT/sources/packages/, prepared by their own PKGBUILD's prepare(), so with Valve's/Arch's
# patches), configured with the options `gcc -v` reports for the builder's gcc, with the builder's
# root as the sysroot and its include directories. The x86_64 ccache is the snapshot's own x86_64
# package, the same version as the aarch64 one. So the objects it produces are the ones the aarch64
# gcc produces, and a ccache filled by one serves the other (build-overlay.sh keys ccache on the gcc
# and binutils versions instead of the compiler binary's mtime, on every kind of host).
#
# ONLY ON x86_64 HOSTS. An aarch64 host (the CI runners) builds natively as before and never calls
# this. RETROFORGE_XTC=0 turns it off on x86_64 too (fully emulated, the old behaviour).
#
# CACHED. The toolchain lands in work/xtc/<key>/, keyed on the gcc, binutils and ccache versions,
# gcc's configure line, this directory's scripts and builder.pin; a snapshot bump builds a new one
# and removes the old. First build: about 3 GB of source packages (they carry gcc's and binutils' full
# git history) and roughly 15-40 minutes of native compiling, once. `make clean-xtc` removes it all.
#
#   build/xtc/build.sh          build if needed, print the toolchain directory on stdout
#   build/xtc/build.sh --key    print the key only (no build)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
XTC="$ROOT/build/xtc"
WORK="$ROOT/work/xtc"
. "$ROOT/build/lib-pins.sh"

log() { printf '[xtc] %s\n' "$*" >&2; }
die() { printf '[xtc] ERROR: %s\n' "$*" >&2; exit 1; }
pin_field() { sed -n "s/^$2:[[:space:]]*//p" "$1" | head -1; }

ctr_require "the cross toolchain"
SNAP="$(pins_snapshot)"
REF="$(pins_builder_ensure)"

# --- what the builder has --------------------------------------------------------------------------
# One short emulated run: the installed gcc and binutils, gcc's target and configure options.
info="$(ctr run --rm --platform linux/arm64 "$REF" bash -c '
  printf "gcc=%s\n" "$(pacman -Q gcc | cut -d" " -f2)"
  printf "binutils=%s\n" "$(pacman -Q binutils | cut -d" " -f2)"
  printf "target=%s\n" "$(gcc -dumpmachine)"
  printf "conf=%s\n" "$(gcc -v 2>&1 | sed -n "s/^Configured with: [^ ]*configure //p")"
')" || die "could not query the arm64 builder ($REF)"
field() { sed -n "s/^$1=//p" <<<"$info" | head -1; }
GCC_VER="$(field gcc)"; BIN_VER="$(field binutils)"; TARGET="$(field target)"; GCC_CONF="$(field conf)"
[ -n "$GCC_VER" ] && [ -n "$BIN_VER" ] && [ -n "$TARGET" ] && [ -n "$GCC_CONF" ] \
  || die "unexpected answer from the builder: $info"

# --- the x86_64 build image -------------------------------------------------------------------------
# An x86_64 root from the same snapshot (bootstrap.sh), imported as an image once per snapshot and
# base image. Its gcc builds the toolchain and its libraries are the ones bundled with it.
IMAGE="$(pin_field "$XTC/builder.pin" image)"
[ -n "$IMAGE" ] || die "build/xtc/builder.pin needs an image: line"
XIMG="retroforge/xtc-builder:${SNAP##*/}-$( { printf '%s\n' "$IMAGE"; cat "$XTC/bootstrap.sh"; } | sha256sum | cut -c1-12)"
if ! ctr image inspect "$XIMG" >/dev/null 2>&1; then
  log "making the x86_64 build image from ${SNAP##*/} ($XIMG)"
  ctr run --rm --platform linux/amd64 -e SNAPSHOT="$SNAP" -v "$XTC/bootstrap.sh":/bootstrap.sh:ro \
      "$IMAGE" bash /bootstrap.sh \
    | ctr import --platform linux/amd64 - "$XIMG" >/dev/null \
    || die "could not make the x86_64 build image"
fi
CC_VER="$(ctr run --rm --platform linux/amd64 "$XIMG" pacman -Q ccache | cut -d' ' -f2)" \
  || die "the x86_64 build image does not run"

VERSIONS="$(printf 'gcc=%s\nbinutils=%s\nccache=%s\ntarget=%s\nsnapshot=%s' \
  "$GCC_VER" "$BIN_VER" "$CC_VER" "$TARGET" "$SNAP")"
KEY="$( { printf '%s\n%s\n%s\n' "$VERSIONS" "$GCC_CONF" "$XIMG"; cat "$XTC/container-build.sh"; } \
        | sha256sum | cut -c1-16)"
if [ "${1:-}" = --key ]; then printf '%s\n' "$KEY"; exit 0; fi

OUT="$WORK/$KEY"
if [ -f "$OUT/.done" ]; then
  printf '%s\n' "$OUT"; exit 0
fi

log "building the x86_64 cross toolchain (gcc $GCC_VER, binutils $BIN_VER, ccache $CC_VER) -> work/xtc/$KEY"
log "one-time: ~3 GB of source packages and a native gcc build; later builds reuse it"

# --- downloads ------------------------------------------------------------------------------------
# Everything downloaded depends on the snapshot alone, so edits to these scripts never re-download.
DL="$WORK/dl/${SNAP##*/}"
mkdir -p "$DL"
fetch() {  # <url> <dest>
  [ -s "$2" ] && return 0
  log "fetching ${1##*/}"
  # source-mirror first when mirror/sources.lock names the URL, like every other pinned download
  "$ROOT/tools/source-mirror/rf-fetch" "$2.part" "$1" || die "download failed: $1"
  mv "$2.part" "$2"
}
urlenc() { sed 's/+/%2B/g' <<<"$1"; }
fetch "$SNAP/sources/packages/$(urlenc "gcc-$GCC_VER.src.tar.gz")" "$DL/gcc-$GCC_VER.src.tar.gz"
fetch "$SNAP/sources/packages/$(urlenc "binutils-$BIN_VER.src.tar.gz")" "$DL/binutils-$BIN_VER.src.tar.gz"

# The builder's root, for gcc's build sysroot. Exporting an image needs no emulation.
if [ ! -s "$DL/sysroot.tar" ]; then
  log "exporting the arm64 builder root"
  cid="$(ctr create --platform linux/arm64 "$REF" /bin/true)"
  ctr export "$cid" > "$DL/sysroot.tar.part" || { ctr rm -f "$cid" >/dev/null 2>&1; die "export of $REF failed"; }
  ctr rm -f "$cid" >/dev/null 2>&1 || true
  mv "$DL/sysroot.tar.part" "$DL/sysroot.tar"
fi

# --- build ----------------------------------------------------------------------------------------
OWNER="$(ctr_host_owner)"
rm -rf "$OUT.tmp"; mkdir -p "$OUT.tmp"
ctr run --rm --platform linux/amd64 \
  -e TARGET="$TARGET" -e GCC_CONF="$GCC_CONF" -e VERSIONS="$VERSIONS" \
  -e JOBS="${RETROFORGE_XTC_JOBS:-$(nproc)}" -e HOST_UID="${OWNER%%:*}" -e HOST_GID="${OWNER#*:}" \
  -v "$XTC/container-build.sh":/container-build.sh:ro -v "$DL":/dl:ro -v "$OUT.tmp":/out \
  "$XIMG" bash /container-build.sh >&2 \
  || die "toolchain build failed (work/xtc/$KEY.tmp kept for a look)"
[ -x "$OUT.tmp/overlay/usr/bin/gcc" ] || die "toolchain build produced no gcc"
touch "$OUT.tmp/.done"
rm -rf "$OUT"; mv "$OUT.tmp" "$OUT"

# Older toolchains (another snapshot, or an edit of these scripts) and other snapshots' downloads.
for old in "$WORK"/*/ "$WORK"/dl/*/; do
  old="${old%/}"
  case "$old" in "$OUT"|"$WORK/dl"|"$DL") continue ;; esac
  log "removing ${old#"$ROOT"/}"
  chmod -R u+w "$old" 2>/dev/null || true
  rm -rf "$old" || true
done
log "toolchain ready: work/xtc/$KEY"
printf '%s\n' "$OUT"
