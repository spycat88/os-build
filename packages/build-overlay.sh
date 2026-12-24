#!/usr/bin/env bash
# retroforge overlay package builder — rebuild holo packages FROM SOURCE with retroforge patches.
#
# For every packages/<name>/source.pin: fetch the holo PKGBUILD (raw, at the pinned commit —
# anonymous read), drop our patches in, bump pkgrel so the build outranks the holo binary, and
# `makepkg` it inside the pinned base-devel image under arm64 qemu emulation. The built
# packages + a repo db land in work/repo/<arch>/, a local pacman repo that customize-base.sh
# prepends ahead of the holo repos so the patched build is what actually gets installed.
#
# INCREMENTAL: each package carries a content hash of ITS OWN inputs (source.pin + patches +
# local PKGBUILD) under work/repo/<arch>/.stamps/<name>.hash. A package is rebuilt only when
# that hash changes (or its built artifacts are missing) — so a one-line gamescope patch no
# longer drags mesa/sddm/… through a full emulated recompile. The repo db is re-indexed from
# whatever package artifacts are present. The Makefile still lists the union of all overlay
# inputs as $(OVERLAY_DB) prerequisites; that just re-triggers this (now cheap) script, which
# self-selects which packages actually need the slow build.
#
# That hash is computed by packages/inputhash.sh, NOT here, because it has a second job: it is
# also what rootfs/manifest.lock records for the `retroforge` rows (our builds are not
# bit-reproducible, so the lock pins the sources rather than the artifact bytes — see that script
# and rootfs/fetchlock.sh). Three readers, one formula.
#
# Host-side (drives docker, like customize-base.sh). Network required: the PKGBUILD comes from
# the GitLab raw endpoint and makepkg clones the actual sources from public GitHub/freedesktop.
# Reads build/builder.pin (via build/lib-pins.sh). Re-run is cheap to invoke but an emulated build itself is slow.
#
#   packages/build-overlay.sh [--only <name>]... [--no-index] [--prune-retired]
#
# --only    build ONLY the named package(s), instead of every package whose inputs changed.
#           Repeatable. This is what lets the CI compile pass fan out one package per job
#           (.github/workflows/overlay.yml) — the builds were already independent, since each runs
#           in its own fresh container. Handy locally too, to re-run a single slow package without
#           re-examining the rest.
# --no-index  skip the closing repo-add. A single-package job holds only its own artifacts, and
#           the index is rebuilt from scratch over EVERYTHING present — indexing there would
#           produce a db describing a subset. Whoever assembles the full repo indexes it.
# --prune-retired  purge artifacts + stamps of packages no packages/*/source.pin names any more.
#           CI passes it over a cache-restored repo; see the purge loop below for why it is opt-in.
# --jobs N  build up to N packages at once, each still in its own container. Default: auto locally
#           (from cores and RAM, see "How many at once" below), 1 on CI. RETROFORGE_OVERLAY_JOBS
#           sets the same. With more than one, each build logs to work/overlay-build/<arch>/.logs/.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

ONLY=()
DO_INDEX=1
PRUNE_RETIRED=0
JOBS="${RETROFORGE_OVERLAY_JOBS:-}"
while [ $# -gt 0 ]; do
  case "$1" in
    --only) [ $# -ge 2 ] || { echo "--only needs a package name" >&2; exit 2; }; ONLY+=("$2"); shift 2 ;;
    --no-index) DO_INDEX=0; shift ;;
    --prune-retired) PRUNE_RETIRED=1; shift ;;
    --jobs) [ $# -ge 2 ] || { echo "--jobs needs a number" >&2; exit 2; }; JOBS="$2"; shift 2 ;;
    --jobs=*) JOBS="${1#--jobs=}"; shift ;;
    -h|--help) sed -n '2,41p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument '$1' (try --help)" >&2; exit 2 ;;
  esac
done

# Is this package in the caller's --only filter? No filter means everything, which is the
# default `make overlay` behaviour and has to stay byte-identical.
selected() {
  [ ${#ONLY[@]} -eq 0 ] && return 0
  local n; for n in "${ONLY[@]}"; do [ "$n" = "$1" ] && return 0; done
  return 1
}

# Overlay packages are ARCH-scoped, NOT SoC-scoped: a rebuilt holo package (e.g. gamescope) is a
# plain aarch64 binary every aarch64 SoC shares, so ONE build serves all devices — and the
# patches under packages/*/patches/ are generic too. ARCH matches the base-devel image platform;
# customize-base.sh reads this same work/repo/<arch>/ path no matter which SoC's base it builds.
ARCH="aarch64"
GL="https://gitlab.steamos.cloud"
REPO_DIR="$ROOT/work/repo/$ARCH"
STAMPS="$REPO_DIR/.stamps"
STAGE="$ROOT/work/overlay-build/$ARCH"
. "$ROOT/build/lib-pins.sh"

shopt -s nullglob
PINS=("$ROOT"/packages/*/source.pin)
if [ ${#PINS[@]} -eq 0 ]; then
  echo "[overlay] no packages/*/source.pin — nothing to build" >&2
  exit 0
fi

ctr_require "the overlay build"
# Who the containers below hand their output back to: the host user, as the runtime maps it.
HOST_OWNER="$(ctr_host_owner)"
DEVEL_REF="$(pins_builder_ref)"

pin_field() { sed -n "s/^$2:[[:space:]]*//p" "$1" | head -1; }

# Persist the repo + per-package stamps across runs (incremental); only re-stage what we rebuild.
mkdir -p "$STAGE" "$REPO_DIR" "$STAMPS"

# Compiler cache shared by every package build, the Arch way: the ccache package plus `ccache`
# in makepkg.conf's BUILDENV, which makes makepkg put /usr/lib/ccache/bin first on PATH so
# meson/cmake/autotools pick the wrappers up as cc/c++. Rust packages see no benefit (cargo does
# not go through cc for its own crates). Host-side and per-arch, beside the repo it feeds, so it
# outlives the throwaway containers; srcdir is /stage/<pkg>/src on every run, so paths line up.
# Not an input of inputhash.sh: the cache only decides how fast an object is produced, never
# what it is. RETROFORGE_CCACHE=0 builds without it. OFF by default on CI (CI=true): a runner's
# cache dies with it, and carrying one in actions/cache would crowd the repo quota (see Makefile).
CCACHE_HOST="${RETROFORGE_CCACHE_DIR:-$ROOT/work/ccache/overlay-$ARCH}"
if [ -n "${CI:-}" ]; then USE_CCACHE="${RETROFORGE_CCACHE:-0}"; else USE_CCACHE="${RETROFORGE_CCACHE:-1}"; fi
CCACHE_MOUNT=()
# The host directory is created here because podman, unlike `docker -v`, refuses to bind-mount a
# source that does not exist ("statfs ...: no such file or directory"). The Makefile creates
# work/ccache on the host before the kernel container can make it root-owned, so this mkdir of a
# sibling no longer meets EACCES. The build below chowns /ccache to its builder user, so who owns
# the host directory never matters.
if [ "$USE_CCACHE" != 0 ]; then
  mkdir -p "$CCACHE_HOST"
  CCACHE_MOUNT=(-v "$CCACHE_HOST":/ccache)
fi

# Download caches. Every package builds in a throwaway container, so without these each build
# downloads again what the last one already fetched: ccache and the makedepends from the snapshot
# (Go alone is 56M), and for the Go packages (tailscale, upterm) the Go toolchain and every module.
# All live under work/dlcache/overlay-<arch>/:
#   <snapshot>-<builder sha12>/pacman  -> /var/cache/pacman/pkg   downloaded packages
#   <snapshot>-<builder sha12>/sync    -> /var/lib/pacman/sync    the package databases
#   go                                 -> /gocache                GOMODCACHE (modules and toolchains)
#                                                                 and GOCACHE (compile cache)
#   cargo                              -> /cargohome              CARGO_HOME (crates and git deps)
#   <snapshot>-<builder sha12>/cargo-target -> /cargotarget       per package, the cargo target dir
#                                                                 a Rust PKGBUILD links in as ./target
#                                                                 (RF_CARGO_TARGET_DIR; inputplumber)
#   cross-x86/pacman                   -> the cross container's /var/cache/pacman/pkg (see below)
#
# The cargo target dir is what makes a patch-only rebuild of a Rust package cheap: the ~320
# dependency crates are reused and only the package's own crate and the link run again. Cargo
# fingerprints dependencies by version, features, flags and rustc, so reuse is safe; the PKGBUILD
# touches its own sources so that its crate is always rebuilt (a dropped patch puts files back to
# the tarball's older mtimes, which cargo alone would take as unchanged). Keyed on the builder like
# the pacman folders, since a new rustc invalidates it anyway.
# None is an input of inputhash.sh: like ccache they change how fast a package builds, never what
# it is built from. Off on CI (a runner's cache dies with it) unless RETROFORGE_DLCACHE=1;
# RETROFORGE_DLCACHE=0 turns them off locally.
#
# The pacman folders are keyed on the snapshot AND the builder pin, because those are what decide
# their contents: the builder image's mirrorlist is written from the snapshot when it is imported,
# and an image already imported keeps its own even if snapshot.pin has moved on. So a bump, or a
# snapshot.pin changed before builder.pin, always starts from empty folders and never offers pacman
# another snapshot's bytes. When a new folder is created, the other snapshots' folders are deleted.
# The Go cache is shared: it is content-addressed and checked against go.sum.
#
# Cached databases: the snapshot is frozen (lib-pins.sh accepts only a fixed mash-YYYYMMDD.N[.pvt]),
# so after one successful `pacman -Sy` the container skips it, and a build whose makedepends are all
# cached needs no pacman network: it still works while the snapshot host is down. The marker
# sync/.rf-synced is written only after a -Sy succeeds. Valve has republished a mash under the same
# name before (mash-20260528.1.pvt's rootfs, 2026-11-06), so if an install fails on cached databases
# the container runs -Sy once and retries; a failed retry leaves the marker in place, so one missing
# package while the host is down fails only that build. Sources makepkg fetches are rf-fetch's and
# rf-seed's business (source-mirror first) and are not covered here.
#
# Clear them with `make clean-dlcache`. Go writes the toolchains it extracts read-only, which is why
# that target runs chmod -R u+w before rm -rf.
if [ -n "${CI:-}" ]; then USE_DLCACHE="${RETROFORGE_DLCACHE:-0}"; else USE_DLCACHE="${RETROFORGE_DLCACHE:-1}"; fi
DLCACHE_HOST="${RETROFORGE_DLCACHE_DIR:-$ROOT/work/dlcache/overlay-$ARCH}"
DLCACHE_MOUNT=()
if [ "$USE_DLCACHE" != 0 ]; then
  pkgcache="$(pins_snapshot)"; pkgcache="${pkgcache##*/}-$(pins_builder_sha | cut -c1-12)"
  if [ ! -d "$DLCACHE_HOST/$pkgcache" ]; then
    for old in "$DLCACHE_HOST"/mash-*; do
      [ -d "$old" ] || continue
      echo "[overlay] removing the download cache of a previous snapshot: ${old##*/}" >&2
      rm -rf "$old" || echo "[overlay] could not remove $old; make clean-dlcache clears it" >&2
    done
  fi
  mkdir -p "$DLCACHE_HOST/$pkgcache/pacman" "$DLCACHE_HOST/$pkgcache/sync" "$DLCACHE_HOST/go" \
           "$DLCACHE_HOST/$pkgcache/cargo-target" "$DLCACHE_HOST/cargo" "$DLCACHE_HOST/cross-x86/pacman"
  DLCACHE_MOUNT=(-v "$DLCACHE_HOST/$pkgcache/pacman":/var/cache/pacman/pkg
                 -v "$DLCACHE_HOST/$pkgcache/cargo-target":/cargotarget
                 -v "$DLCACHE_HOST/cargo":/cargohome
                 -v "$DLCACHE_HOST/$pkgcache/sync":/var/lib/pacman/sync
                 -v "$DLCACHE_HOST/go":/gocache)
fi

# --- Cross-compiling Rust --------------------------------------------------------------------
# On an x86_64 host every arm64 build runs under qemu, and for a big Rust crate that is the whole
# cost: inputplumber took 53 min on a 4-core x86 box against 3 min for the same compile run
# natively there. So a Rust package whose PKGBUILD defines _rf_cross_build() is built in three
# steps, the middle one native:
#
#   1. the arm64 builder runs `makepkg -o` with RF_CROSS=1: sources fetched, extracted and patched,
#      crates fetched (prepare() also saves makepkg's CFLAGS and RUSTFLAGS for step 2). It then
#      leaves .rf-cross-request in the staging dir (its `pacman -Q rust` and makepkg's uid) and waits.
#   2. packages/cross-rust.sh, in the buildroot's pinned x86_64 Arch container
#      (packages/mesa-x86/builder.pin, with build/cross-rust.pin's rust over it), compiles the tree in
#      place with `cargo --target aarch64-unknown-linux-gnu`. Its rustc must be the builder's own
#      release (Arch's rust + rust-aarch64-gnu at the same pkgver), and its sysroot is the builder
#      rootfs tarball itself (work/builder/, build/builder.pin): the same headers, glibc, libudev
#      and gcc runtime a native build links. clang compiles the C (the cc crate) and links (lld).
#   3. the builder runs `makepkg -e` with RF_CROSS_BUILT=1: build() only places the binary, and
#      package() runs as it always does.
#
# If step 2 fails for any reason (a rust version the pin does not match, no tarball, a compile
# error), it says so and step 3 runs without RF_CROSS_BUILT: the package compiles under qemu as
# before. Off on aarch64 hosts (CI) and with RETROFORGE_CROSS_RUST=0. Not an input of inputhash.sh:
# the rustc release and flags are the builder's and only the C compiler differs (clang for gcc, for
# hidapi's hid.c), the same class as ccache: a dev box's build, not what a release (CI, native
# arm64) is built with. Cross builds run one at a time (they use every core).
CROSS_RUST=0
if [ "$(uname -m)" = x86_64 ] && [ "${RETROFORGE_CROSS_RUST:-1}" != 0 ]; then
  CROSS_RUST=1
  CROSS_IMAGE="$(pin_field "$ROOT/packages/mesa-x86/builder.pin" image)"
  CROSS_SNAPSHOT="$(pin_field "$ROOT/packages/mesa-x86/builder.pin" snapshot)"
  CROSS_RUST_PKG="$(pin_field "$ROOT/build/cross-rust.pin" rust)"
  CROSS_RUST_STD="$(pin_field "$ROOT/build/cross-rust.pin" rust-aarch64-gnu)"
  : "${CROSS_IMAGE:?packages/mesa-x86/builder.pin: missing image}"
  : "${CROSS_SNAPSHOT:?packages/mesa-x86/builder.pin: missing snapshot}"
  : "${CROSS_RUST_PKG:?build/cross-rust.pin: missing rust}" "${CROSS_RUST_STD:?build/cross-rust.pin: missing rust-aarch64-gnu}"
fi

# Step 2 for one package. Returns non-zero on any failure, and the caller falls back to qemu.
cross_one() {
  local name="$1" req="$STAGE/$1/.rf-cross-request" want uid tarball m e
  want="$(sed -n 1p "$req")"; uid="$(sed -n 2p "$req")"
  tarball="$ROOT/work/builder/system.rootfs.$(pins_builder_sha).zst"
  [ -f "$tarball" ] || { echo "[overlay] $name: no builder tarball at ${tarball#"$ROOT"/} to cross-compile against" >&2; return 1; }
  m=(-v "$ROOT":/repo:ro -v "$STAGE/$name":"/stage/$name" -v "$tarball":/builder.rootfs.zst:ro)
  e=(-e PKG="$name" -e SNAPSHOT="$CROSS_SNAPSHOT" -e WANT_RUST="$want" -e BUILDER_UID="$uid"
     -e RUST_PKG="$CROSS_RUST_PKG" -e RUST_STD_PKG="$CROSS_RUST_STD")
  if [ "$USE_DLCACHE" != 0 ]; then
    # The same host directories at the same paths as in the builder, so the target-dir symlink
    # in the prepared tree resolves in both.
    m+=(-v "$DLCACHE_HOST/cargo":/cargohome -v "$DLCACHE_HOST/$pkgcache/cargo-target":/cargotarget
        -v "$DLCACHE_HOST/cross-x86/pacman":/var/cache/pacman/pkg)
    e+=(-e CARGO_HOME=/cargohome -e RF_CARGO_TARGET_DIR="/cargotarget/$name-cross")
  else
    e+=(-e CARGO_HOME="/stage/$name/cargohome")
  fi
  echo "[overlay] $name: cross-compiling natively in ${CROSS_IMAGE%%@*} (snapshot $CROSS_SNAPSHOT)" >&2
  # flock on a descriptor, not `flock FILE ctr ...`: that would exec containerd's own `ctr` binary,
  # not the ctr() runtime wrapper.
  (
    if command -v flock >/dev/null 2>&1; then flock 8; fi
    ctr run --rm --platform linux/amd64 "${e[@]}" "${m[@]}" "$CROSS_IMAGE" bash /repo/packages/cross-rust.sh
  ) 8>"$STAGE/.rf-cross.lock"
}

# --- decide which packages need a (re)build ------------------------------------------------
# A package is up-to-date when its stored input hash matches AND every artifact it last produced
# is still present in the repo. Otherwise it is staged (PKGBUILD fetched/patched) and queued.
declare -A HASH        # name -> content hash of this package's inputs (recorded after a good build)
BUILD_NAMES=()

for pin in "${PINS[@]}"; do
  pdir="$(dirname "$pin")"
  name="$(pin_field "$pin" name)"
  repo="$(pin_field "$pin" pkgbuild_repo)"
  path="$(pin_field "$pin" pkgbuild_path)"
  ref="$(pin_field "$pin" pkgbuild_ref)"
  local_pb="$(pin_field "$pin" pkgbuild_local)"
  suffix="$(pin_field "$pin" pkgrel_suffix)"
  patches="$(pin_field "$pin" patches)"
  : "${name:?$pin: missing name}"

  # Hash this package's committed inputs (source.pin + its patches + a local PKGBUILD), fail-fast
  # on a missing one. The pin carries pkgbuild_ref, so a bumped holo PKGBUILD or upstream source
  # pin flows into the hash; anything makepkg fetches is downstream of these inputs.
  #
  # Delegated to packages/inputhash.sh rather than computed here, because this value is no longer
  # only a local cache key: rootfs/genmanifest.sh writes the same digest into manifest.lock as the
  # `retroforge` rows' pin and rootfs/fetchlock.sh re-derives it, so all three have to agree byte for
  # byte. That script also documents why it is deliberately path-independent — the formula that
  # used to be inlined here was not, which was harmless for a per-machine stamp and would have
  # quietly broken the lock across machines.
  hash="$("$ROOT/packages/inputhash.sh" "$pdir")"
  HASH["$name"]="$hash"

  # Filter AFTER hashing, not before: the hash is cheap (three sha256sums over committed files)
  # and computing it for every package keeps this loop's accounting — and any message it prints —
  # the same whether or not a filter is in play.
  if ! selected "$name"; then
    echo "[overlay] $name: not selected (--only) — skip" >&2
    continue
  fi

  # WHY this package is being built, distinguished rather than lumped together. The three reasons
  # mean very different things, and in CI only ever ONE of them is true:
  #
  #   not built here yet   no stamp at all — a fresh runner or a clean clone. Nothing CHANGED;
  #                        there is simply no previous build to compare against. This is the
  #                        normal case for every CI build now that the overlay is compiled in-run.
  #   inputs changed       source.pin, a patch or the local PKGBUILD moved. The dev-box case.
  #   artifact missing     the stamp agrees, but a file it names is gone from the repo.
  #
  # These shared one message until 2026-08-04 ("inputs changed / artifacts missing"), which was
  # tolerable while a store-pulled repo made the up-to-date path the CI norm — and actively
  # confusing now that it is not. That exact string also used to be a FAILURE signal: the retired
  # overlay.yml `verify` job grepped for it to assert a pulled repo had compiled nothing. Reading
  # it as an alarm is a trained reflex worth disarming, since it is now the expected output.
  why=""
  if [ ! -f "$STAMPS/$name.hash" ] || [ ! -f "$STAMPS/$name.files" ]; then
    why="not built in this tree yet"
  elif [ "$(cat "$STAMPS/$name.hash")" != "$hash" ]; then
    why="inputs changed ($(cut -c1-12 "$STAMPS/$name.hash") -> ${hash:0:12})"
  else
    # The stamp agrees, so the only way to need a build is a file it names being absent. Name the
    # FIRST one: "something is missing" without saying what sends you reading ten filenames.
    # A blank line counts as missing — it did before this change too (the old one-liner's
    # `[ -n "$f" ] && … || fresh=0` treated it that way), and a stamp that cannot say what it
    # produced is not a stamp to trust.
    while read -r f; do
      [ -n "$f" ] || { why="stamp has a blank artifact line"; break; }
      [ -f "$REPO_DIR/$f" ] || { why="artifact missing: $f"; break; }
    done < "$STAMPS/$name.files"
  fi
  if [ -z "$why" ]; then
    echo "[overlay] $name: up-to-date (${hash:0:12}) — skip" >&2
    continue
  fi
  echo "[overlay] $name: $why — building" >&2

  # Stage: fetch (or copy) the PKGBUILD, drop patches in, edit the PKGBUILD. Fresh per-package
  # staging dir so a re-stage never mixes with a prior attempt.
  # chmod first: Go extracts a GOTOOLCHAIN download into the module cache read-only even under
  # -modcacherw (tailscale), and a plain rm -rf of the previous attempt then fails.
  bd="$STAGE/$name"
  [ -d "$bd" ] && chmod -R u+w "$bd"
  rm -rf "$bd"; mkdir -p "$bd"
  if [ -n "$local_pb" ]; then
    # Local PKGBUILD: a retroforge-owned recipe checked in at packages/<name>/<pkgbuild_local>,
    # used when there is no suitable holo PKGBUILD to fetch (e.g. a version bump or a
    # driver-trimmed build the holo recipe doesn't cover). makepkg still pulls the upstream
    # source the PKGBUILD names (e.g. a release tarball) just the same.
    echo "[overlay] $name: local PKGBUILD ${local_pb}" >&2
    cp "$pdir/$local_pb" "$bd/PKGBUILD"
    # Its install scriptlets (PKGBUILD install=), which makepkg reads from beside the PKGBUILD.
    # Hashed by inputhash.sh.
    for f in "$pdir"/*.install; do
      [ -f "$f" ] && cp "$f" "$bd/"
    done
    # Its own files that are not patches (source.pin local_sources, e.g. an image), which the
    # PKGBUILD names as local sources and checks in prepare(). Hashed by inputhash.sh.
    for f in $(pin_field "$pin" local_sources); do
      [ -f "$pdir/$f" ] || { echo "[overlay] $name: missing local source $pdir/$f" >&2; exit 1; }
      cp "$pdir/$f" "$bd/"
    done
    # The shared helpers it sources from makepkg's $startdir (source.pin pkgbuild_libs, from
    # packages/lib/, e.g. rust.sh). Hashed by inputhash.sh.
    for f in $(pin_field "$pin" pkgbuild_libs); do
      [ -f "$ROOT/packages/lib/$f" ] || { echo "[overlay] $name: missing PKGBUILD library packages/lib/$f" >&2; exit 1; }
      cp "$ROOT/packages/lib/$f" "$bd/"
    done
  else
    : "${repo:?$pin: missing pkgbuild_repo}"
    : "${path:?$pin: missing pkgbuild_path}"; : "${ref:?$pin: missing pkgbuild_ref}"
    echo "[overlay] $name: fetch PKGBUILD ${repo}@${ref:0:12} ($path)" >&2
    # source-mirror first when mirror/sources.lock pins this URL (tools/source-mirror/rf-fetch)
    "$ROOT/tools/source-mirror/rf-fetch" "$bd/PKGBUILD" "$GL/$repo/-/raw/$ref/$path/PKGBUILD"
  fi

  for p in $patches; do
    cp "$pdir/patches/$p" "$bd/$p"
  done

  # PRE-SEED an upstream source the package provides its own fetcher for. Convention, not
  # configuration: if packages/<name>/fetch-source.sh exists and is executable, run it with the
  # staging dir as its destination and let it put the tarball there before makepkg looks.
  #
  # WHY THIS EXISTS. makepkg has no mirror fallback -- one URL per source entry, and a dead host
  # is a dead build. But it does skip downloading a source file that is ALREADY in the build
  # directory, so a fetcher that drops the right filename there is all it takes. packages/mesa is
  # the one user today: its tarball comes from a single un-CDN'd freedesktop machine that was
  # unreachable for over half an hour on 2026-08-23.
  #
  # The helper owns verification (it checks the PKGBUILD's sha256 whichever host answered), which
  # matters here because makepkg runs with --skipinteg -- so without this, the host mesa tarball
  # was the one input in this pipeline nothing checked at all.
  if [ -x "$pdir/fetch-source.sh" ]; then
    echo "[overlay] $name: pre-seeding source via fetch-source.sh" >&2
    "$pdir/fetch-source.sh" "$bd"
  fi
  # Every other remote source, the same way: tarballs from source-mirror first and checked
  # against their sha256 (which --skipinteg below would not do), git sources as makepkg's own
  # bare clones from the mirror's bundles (tools/source-mirror/rf-seed).
  "$ROOT/tools/source-mirror/rf-seed" "$bd" "$ARCH"

  # Edit the PKGBUILD: bump pkgrel, register our patches as local sources (so makepkg copies
  # them into $srcdir), and apply them right after the first `cd <dir>` in prepare().
  PATCHES="$patches" SUFFIX="$suffix" python3 - "$bd/PKGBUILD" <<'PY'
import os, re, sys
pkgbuild = sys.argv[1]
patches  = os.environ.get("PATCHES", "").split()
suffix   = os.environ.get("SUFFIX", "").strip()
lines    = open(pkgbuild).read().splitlines()

out, in_prepare, applied = [], False, False
for line in lines:
    m = re.match(r'^pkgrel=(\S+)', line)
    if m and suffix:
        out.append('pkgrel=%s.%s' % (m.group(1), suffix)); continue
    out.append(line)
    if re.match(r'^prepare\s*\(\)', line):
        in_prepare = True
    if in_prepare and not applied and re.match(r'^\s*cd\s+\S+', line):
        for p in patches:
            out.append('  patch -p1 < "$srcdir/%s"' % p)
        applied = True

text = "\n".join(out) + "\n"
if patches:
    text += "\nsource+=(%s)\n" % " ".join("'%s'" % p for p in patches)
open(pkgbuild, "w").write(text)
if patches and not applied:
    sys.stderr.write("ERROR: no 'cd <dir>' found in prepare(); cannot place patch step\n")
    sys.exit(3)
PY
  BUILD_NAMES+=("$name")
done

# --prune-retired: stamps for a package that no longer HAS a source.pin — an overlay retired back
# to the upstream build. Nothing above visits it, so its artifacts would stay in the repo and be
# re-indexed forever, and since [retroforge] sits AHEAD of core/extra (rootfs/conf/pacman.conf), that
# stale build would keep winning the install over the package it was retired in favour of.
# image.yml restores this repo from a cache whose fallback key can be an older package set, so CI
# passes this. Opt-in because on a dev box the stamps are shared by every BRANCH in the checkout:
# a package missing from this branch is usually just another branch's, and purging it would cost a
# rebuild on every branch hop. Purged entries force the re-index like a foreign-arch artifact.
# HASH is filled for EVERY pin before the --only filter, so it is the full current set even then.
retired=0
[ "$PRUNE_RETIRED" -eq 1 ] && for st in "$STAMPS"/*.hash; do
  name="$(basename "$st" .hash)"
  [ -n "${HASH[$name]:-}" ] && continue
  echo "[overlay] $name: no packages/*/source.pin names it any more — purging its artifacts" >&2
  if [ -f "$STAMPS/$name.files" ]; then
    while read -r old; do
      [ -n "$old" ] && rm -f "$REPO_DIR/$old"
    done < "$STAMPS/$name.files"
  fi
  rm -f "$STAMPS/$name.hash" "$STAMPS/$name.files"
  retired=$((retired + 1))
done

# Foreign-arch artifacts left in this arch-scoped repo by an older build (see the index step at
# the end of this file). They are not a package whose inputs changed, so nothing above selects
# them for rebuild — but leaving them indexed is exactly the bug, so their presence alone has to
# be enough to reach the re-index below.
stale_foreign=0
for f in "$REPO_DIR"/*.pkg.tar.zst; do
  case "$f" in
    *-"$ARCH".pkg.tar.zst|*-any.pkg.tar.zst) ;;
    *) stale_foreign=$((stale_foreign + 1)) ;;
  esac
done

# The db's presence is part of this condition, and it stays that way even though the case that
# forced it is gone. A repo pulled from the retired GHCR store arrived with every stamp fresh and
# NO db, because the index was rebuilt locally rather than shipped — a state this early exit never
# used to anticipate. Any other route to fresh-stamps-no-db (a deleted db, an interrupted index)
# lands in exactly the same trap, so the `-f` test earns its place on its own.
#
# Without the `-f` test, that state took this branch and the script exited 0 having built NOTHING
# and indexed nothing: it printed "all overlay packages up-to-date" and "repo: <dir>", which reads
# as a completely successful run. (The bare `[ -f ... ] && touch` was not itself fatal — `set -e`
# exempts a failing AND-OR list — it just quietly did nothing.) The damage landed later and
# elsewhere: make's $(OVERLAY_DB) target does not exist after a recipe that succeeded, so
# $(OVERLAY_STAMP)'s sha256sum fails, or customize-base.sh's "no usable overlay repo" check fires.
# Falling through to the index step instead is both the fix and exactly what a freshly pulled repo
# needs: one cheap container, no compiles.
if [ ${#BUILD_NAMES[@]} -eq 0 ] && [ "$stale_foreign" -eq 0 ] && [ "$retired" -eq 0 ] \
   && [ -f "$REPO_DIR/retroforge.db.tar.zst" ]; then
  echo "[overlay] all overlay packages up-to-date — nothing to rebuild" >&2
  # Bump the db mtime so make sees $(OVERLAY_DB) as satisfied against the touched inputs and
  # does not keep re-invoking this script every build.
  touch "$REPO_DIR/retroforge.db.tar.zst"
  echo "[overlay] repo: ${REPO_DIR#"$ROOT"/}" >&2
  exit 0
fi

# Build inside the pinned base-devel image: under arm64 qemu emulation on an x86 dev box, natively on
# an aarch64 host (the CI runners). makepkg refuses to run as
# root, so create an unprivileged builder with passwordless sudo (makepkg -s installs the
# makedepends via pacman). --skipinteg skips checksum validation for our added patch sources;
# the upstream gamescope is still pinned by the PKGBUILD's git #commit=<tag>.
pins_builder_ensure >/dev/null

# ONE FRESH CONTAINER PER PACKAGE. An earlier design built every package in a single shared
# container (one `pacman -Sy`, then a loop over /stage/*/). That poisoned the LAST build, sddm:
# its Qt6 find_package failed with Qt6Quick -> Qt6QmlMeta -> Qt6QmlWorkerScript all NOT FOUND,
# even though sddm builds fine in isolation with the exact same cmake 4.1.2 + qt6 6.10 (proven:
# the standalone build-sddm-only.sh, and a clean-container configure probe). The makedepends
# installed for gamescope/mesa left the container in a state that broke sddm's transitive
# Qt6 module resolution. Isolating each build removes that cross-contamination at the cost of a
# per-package dep re-sync (the emulated compile dwarfs it anyway).
if [ ${#BUILD_NAMES[@]} -eq 0 ]; then
  echo "[overlay] no package changed — re-indexing only ($stale_foreign foreign-arch artifact(s) to drop, $retired retired package(s) purged)" >&2
else
  case "$(uname -m)" in
    aarch64|arm64) how="native arm64" ;;
    *)             how="arm64 qemu — emulated, slow" ;;
  esac
  echo "[overlay] building ${#BUILD_NAMES[@]} changed package(s) in isolated containers ($how)" >&2
fi
# --- How many at once ----------------------------------------------------------------------------
# The builds are independent: each container installs its makedepends from the snapshot only, never
# from /repo, so no overlay package builds against another one's output (CI's matrix already builds
# them one per job). So several can run at once. What they share is handled below: the pacman
# download cache and package databases (a lock), the compiler and Go caches (handed back to the
# host once, at the end), and /repo (each copies in only its own files).
#
# Why it pays even though most builds already use every core (ninja, cargo, go): under qemu a build
# spends long stretches on ONE core, in configure scripts, pacman, makepkg's packaging and
# compression, and links. Another package's compile fills those. The cap is memory, not cores:
# an emulated compile is heavier than a native one, and mesa alone with a full ninja fan-out is the
# biggest. Auto takes one job per 4 cores and per 8 GB of installed RAM, whichever is lower, at most 4.
# CI stays at 1 unless asked: a hosted runner has 4 cores and 16 GiB, and its runs fan out by
# package (--only) anyway.
if [ -z "$JOBS" ] || [ "$JOBS" = auto ]; then
  if [ -n "${CI:-}" ]; then
    JOBS=1
  else
    cores="$(nproc 2>/dev/null || echo 1)"
    # Jobs by RAM, counting the installed size rather than MemTotal: the kernel reserves some at
    # boot, so a 32 GB machine reports about 31 GiB (31759 MiB on the build box) and a plain
    # MemTotal / 8 GiB gave it 3 jobs, not 4. Dividing by 7.5 GiB absorbs up to ~6% reserved.
    mem_jobs="$(awk '/^MemTotal:/ { print int($2 / (7.5 * 1048576)) }' /proc/meminfo 2>/dev/null || echo 0)"
    JOBS=$(( cores / 4 )); [ "${mem_jobs:-0}" -lt "$JOBS" ] && JOBS="${mem_jobs:-0}"
    [ "$JOBS" -gt 4 ] && JOBS=4
    [ "$JOBS" -lt 1 ] && JOBS=1
  fi
fi
case "$JOBS" in ''|*[!0-9]*|0) echo "--jobs / RETROFORGE_OVERLAY_JOBS must be a positive number (got '$JOBS')" >&2; exit 2 ;; esac
if [ ${#BUILD_NAMES[@]} -gt 0 ] && [ "$JOBS" -gt "${#BUILD_NAMES[@]}" ]; then JOBS=${#BUILD_NAMES[@]}; fi
# wait -n -p (bash 5.1) is how the pool learns WHICH build finished.
if [ "$JOBS" -gt 1 ] && { [ "${BASH_VERSINFO[0]}" -lt 5 ] || { [ "${BASH_VERSINFO[0]}" -eq 5 ] && [ "${BASH_VERSINFO[1]}" -lt 1 ]; }; }; then
  echo "[overlay] bash ${BASH_VERSION} cannot run builds side by side (needs 5.1); building one at a time" >&2
  JOBS=1
fi

# Threads for the builds that do NOT pick their own: plain make (ffmpeg, moonlight-qt, sdl2_mixer,
# rmtfs, ...) runs one job unless MAKEFLAGS says otherwise, and so does `cmake --build` over a Makefile
# generator (sunshine) unless CMAKE_BUILD_PARALLEL_LEVEL does. ninja, cargo and go already use every
# core. Every core per build even when several run at once: make's -l (load limit) holds back new
# jobs while the machine is busy, so it fills idle cores without piling on. Not an input of
# inputhash.sh: it changes how fast a package builds, never what it is.
THREADS="${RETROFORGE_OVERLAY_THREADS:-$(nproc 2>/dev/null || echo 1)}"
case "$THREADS" in ''|*[!0-9]*|0) echo "RETROFORGE_OVERLAY_THREADS must be a positive number (got '$THREADS')" >&2; exit 2 ;; esac

if [ ${#BUILD_NAMES[@]} -gt 0 ] && [ "$JOBS" -gt 1 ]; then
  echo "[overlay] up to $JOBS builds at once (--jobs / RETROFORGE_OVERLAY_JOBS), make -j$THREADS each" >&2
fi

# Longest first, so the long pole (mesa, under qemu) starts at once and the short ones pack around it
# instead of mesa starting last and running alone. Each successful build records how long it took in
# .stamps/<name>.secs; a package never built here falls back to a rough guess below.
est_secs() {
  if [ -f "$STAMPS/$1.secs" ]; then cat "$STAMPS/$1.secs"; return; fi
  case "$1" in
    mesa) echo 14400 ;;
    ffmpeg|sunshine|gamescope|scx-scheds) echo 3600 ;;
    moonlight-qt|inputplumber|powerstation|mangohud|tailscale|upterm) echo 1800 ;;
    *) echo 600 ;;
  esac
}
if [ ${#BUILD_NAMES[@]} -gt 1 ]; then
  mapfile -t BUILD_NAMES < <(for n in "${BUILD_NAMES[@]}"; do printf '%s %s\n' "$(est_secs "$n")" "$n"; done \
                               | sort -k1,1nr -k2,2 | cut -d' ' -f2)
fi

# The caches every build shares are handed back to the host ONCE, after the last build, not by each
# container on its way out: a build that finished early would otherwise chown /ccache or /gocache
# away from the builder user of one still compiling (under rootless podman the host owner is root in
# the container, the builder a subordinate uid), and its compiler and Go cache writes would fail.
# Runs on any exit, failed builds and Ctrl-C included, so the host can always remove them.
handback_shared() {
  local m=()
  [ ${#CCACHE_MOUNT[@]} -eq 0 ] || m+=(-v "$CCACHE_HOST":/hb/ccache)
  if [ ${#DLCACHE_MOUNT[@]} -gt 0 ]; then
    m+=(-v "$DLCACHE_HOST/$pkgcache/pacman":/hb/pacman -v "$DLCACHE_HOST/$pkgcache/sync":/hb/sync
        -v "$DLCACHE_HOST/go":/hb/go -v "$DLCACHE_HOST/$pkgcache/cargo-target":/hb/cargotarget
        -v "$DLCACHE_HOST/cargo":/hb/cargohome -v "$DLCACHE_HOST/cross-x86":/hb/cross-x86)
  fi
  [ ${#m[@]} -gt 0 ] || return 0
  ctr run --rm --platform linux/arm64 -e HOSTUID="${HOST_OWNER%%:*}" -e HOSTGID="${HOST_OWNER#*:}" \
    "${m[@]}" "$DEVEL_REF" bash -c 'chown -R "$HOSTUID:$HOSTGID" /hb' >&2 || true
  # `|| true` and no message on failure: this runs as the EXIT trap, where ctr's bare `return`
  # hands back the status the script was exiting with, not the container's, so a failed build would
  # read as a failed handback. The runtime prints its own error if the container really fails.
}

LOGS="$STAGE/.logs"
mkdir -p "$LOGS"

# One package: its own fresh container, then its stamps. Runs in the background (a subshell), so it
# touches nothing but its own files: /stage/<name>, its artifacts in /repo, .stamps/<name>.*.
# The builder container for one package (build_one below). CROSS=1 runs makepkg in the two halves
# around a cross compile (see "Cross-compiling Rust").
builder_run() {
  local name="$1" cross="$2"
  ctr run --rm --platform linux/arm64 \
    -e HOSTUID="${HOST_OWNER%%:*}" -e HOSTGID="${HOST_OWNER#*:}" -e PKG="$name" -e USE_CCACHE="$USE_CCACHE" \
    -e CROSS="$cross" \
    -e USE_DLCACHE="$USE_DLCACHE" -e BUILDER_SHA="$(pins_builder_sha)" -e THREADS="$THREADS" \
    -v "$STAGE":/stage -v "$REPO_DIR":/repo "${CCACHE_MOUNT[@]}" "${DLCACHE_MOUNT[@]}" "$DEVEL_REF" \
    bash -euo pipefail -c '
      useradd -m builder 2>/dev/null || true
      # Hand what this container wrote back to the host user on ANY exit. The chown at the end only
      # ran when the build succeeded; a failed one used to leave /stage/<pkg> owned by builder,
      # which under rootless podman is a subordinate host uid, and the next run could not even
      # remove it. The shared caches are not in this list: the host hands them back once, after
      # every build is done (handback_shared).
      handback() {
        chown -R "$HOSTUID:$HOSTGID" "/stage/$PKG" /repo 2>/dev/null || true
      }
      trap handback EXIT
      printf "builder ALL=(ALL) NOPASSWD: ALL\n" > /etc/sudoers.d/builder
      chmod 0440 /etc/sudoers.d/builder
      # PKGDEST separates what makepkg PRODUCED from what it merely DOWNLOADED. Without it the
      # copy below is a glob over the build directory, which also matches any .pkg.tar.zst a
      # PKGBUILD fetches as a SOURCE (e.g. a foreign-arch sysroot assembled in prepare()) — and a
      # from-packages bootstrap would then resolve those as installable [retroforge] packages.
      # Only /stage/<pkg> goes to the builder: makepkg never writes /repo (root copies into it
      # below), and chowning all of /repo away from the host here would race the host writing
      # another package`s stamps under /repo/.stamps while builds run side by side.
      mkdir -p "/stage/$PKG/out"
      chown -R builder "/stage/$PKG"
      # Only the pkgbase section of .SRCINFO, as makepkg -s itself: a split package`s own depends
      # can name a sibling the same build produces (mesa`s vulkan-mesa-device-select), which no repo
      # has yet. The split sections are DELETED rather than quit on: sed quitting early would close
      # the pipe under makepkg, and with pipefail its SIGPIPE fails the whole build (exit 141).
      deps=$(cd "/stage/$PKG" && sudo -u builder makepkg --printsrcinfo \
               | sed -n -e "/^pkgname = /,\$d" -e "s/^[[:space:]]*\(make\)\{0,1\}depends\(_aarch64\)\{0,1\} = //p" \
               | sort -u)
      # Everything pacman does happens under ONE lock, shared by every build through the download
      # cache mount: builds side by side would otherwise run -Sy into the same sync directory and
      # download the same package into the same cache file at once. Without the download caches
      # the lock file is private to this container and never waits. Compiling, the long part, runs
      # outside it.
      exec 9>>/var/cache/pacman/pkg/.rf-pacman.lock
      if command -v flock >/dev/null 2>&1; then
        flock -n 9 || { echo "[overlay] waiting for another build to finish with pacman" >&2; flock 9; }
      else
        echo "[overlay] no flock in the builder image; pacman runs unlocked" >&2
      fi
      # Cached package databases (see "Download caches" in the host script). rf_sync first: the
      # cache is not trusted, so drop the marker before -Sy. rf_sync retry: an install missed on
      # trusted databases, so keep the marker unless -Sy succeeds and rewrites it.
      sync_marker=/var/lib/pacman/sync/.rf-synced
      synced_now=0
      rf_sync() {
        [ "$1" = retry ] || rm -f "$sync_marker"
        pacman -Sy --noconfirm
        synced_now=1
        [ "$USE_DLCACHE" = 0 ] || printf "builder=%s\n" "$BUILDER_SHA" > "$sync_marker"
      }
      pacman_S() {
        pacman -S "$@" && return 0
        [ "$synced_now" = 0 ] || return 1
        echo "[overlay] install failed on cached package databases; refreshing them and retrying" >&2
        rf_sync retry
        pacman -S "$@"
      }
      if [ "$USE_DLCACHE" != 0 ] && [ "$(cat "$sync_marker" 2>/dev/null)" = "builder=$BUILDER_SHA" ]; then
        echo "[overlay] package databases: cached, no -Sy" >&2
      else
        rf_sync first
      fi
      [ "$USE_CCACHE" = 0 ] || pacman_S --needed --noconfirm ccache
      # The build dependencies go in HERE, as root, rather than through makepkg -s, which installs
      # them with `sudo pacman` as builder. sudo needs its setuid bit honoured, and under qemu-user
      # emulation that takes a binfmt registration with the C flag; Fedora registers qemu-aarch64
      # with F only, so on an x86 podman box sudo stays unprivileged and every package with a
      # dependency missing from the builder image failed. -s stays on below: with everything already
      # installed it has nothing to do, and it still fails loudly if this list missed something.
      if [ -n "$deps" ]; then
        # zlib-ng-compat is the image`s zlib (rootfs/customize-base.sh). The builder has core/zlib,
        # which conflicts, and --noconfirm says no to removing it. --ask=4 says yes to that one
        # question, in a transaction of its own, so any other conflict still fails.
        if grep -qx zlib-ng-compat <<<"$deps"; then
          pacman_S --needed --noconfirm --ask=4 zlib-ng-compat
        fi
        # shellcheck disable=SC2086  # one dependency per word, as makepkg passes them
        pacman_S --needed --noconfirm --asdeps $deps
      fi
      exec 9>&-
      # The shared caches go to the builder, who compiles into them, while the builds beside this
      # one are already using them: ccache creates and deletes lock files (stats.lock is a symlink)
      # and temp files in /ccache all the time, Go its .partial and .tmp files in /gocache. A
      # `chown -R` that met a file gone between listing it and chowning it failed the whole build
      # ("changing ownership of /ccache/9/stats.lock: No such file or directory": mangohud beside
      # mesa on an empty cache, 2026-12-16). So only what is not the builder`s already is chowned
      # (after the first build of a run, nothing: the walk rewrites no metadata), and a file that
      # vanished mid-walk is no error, it needs no owner. Any other error still fails the build.
      chown_shared() {
        local errs others rc=0
        [ -d "$1" ] || { echo "[overlay] $1 is missing" >&2; return 1; }
        errs=$(LC_ALL=C find "$1" -ignore_readdir_race ! -user builder \
                 -exec chown -h builder {} + 2>&1 >/dev/null) || rc=$?
        others=$(grep -v -e ": No such file or directory\$" <<<"$errs" || true)
        [ -z "$others" ] || printf "%s\n" "$others" >&2
        if [ "$rc" -ne 0 ] && { [ -n "$others" ] || [ -z "$errs" ]; }; then
          echo "[overlay] could not give $1 to the builder (find exit $rc)" >&2
          return 1
        fi
      }
      ccache_env=()
      if [ "$USE_CCACHE" != 0 ]; then
        sed -i "s/^\(BUILDENV=.*\)!ccache/\1ccache/" /etc/makepkg.conf
        grep -q "^BUILDENV=.* ccache" /etc/makepkg.conf \
          || { echo "[overlay] could not enable ccache in makepkg.conf BUILDENV" >&2; exit 1; }
        chown_shared /ccache
        ccache_env=(CCACHE_DIR=/ccache CCACHE_MAXSIZE=20G)
        # No --zero-stats: with builds side by side it would wipe another build`s numbers mid-run,
        # so the stats printed at the end are the cache`s running totals.
      fi
      # The Go caches go to the builder, who runs makepkg; GOMODCACHE and GOCACHE set explicitly
      # win over the GOPATH="$srcdir/gopath" the Go PKGBUILDs export, so those need no change.
      dl_env=()
      if [ "$USE_DLCACHE" != 0 ]; then
        mkdir -p /gocache/mod /gocache/build "/cargotarget/$PKG"
        chown_shared /gocache
        chown_shared /cargohome
        chown_shared "/cargotarget/$PKG"
        dl_env=(GOMODCACHE=/gocache/mod GOCACHE=/gocache/build
                CARGO_HOME=/cargohome RF_CARGO_TARGET_DIR="/cargotarget/$PKG")
      elif [ "$CROSS" = 1 ]; then
        # The cross container reads the crates prepare() fetches, so they go where both can see.
        dl_env=(CARGO_HOME="/stage/$PKG/cargohome")
      fi
      # Parallel make (see THREADS in the host script). Written into makepkg.conf as well as the
      # environment, because makepkg.conf is read after the environment and would win if it set
      # MAKEFLAGS itself.
      jobs_env=(MAKEFLAGS="-j$THREADS -l$THREADS" CMAKE_BUILD_PARALLEL_LEVEL="$THREADS")
      printf "MAKEFLAGS=\"-j%s -l%s\"\n" "$THREADS" "$THREADS" >> /etc/makepkg.conf
      if [ -d /etc/makepkg.conf.d ]; then
        printf "MAKEFLAGS=\"-j%s -l%s\"\n" "$THREADS" "$THREADS" > /etc/makepkg.conf.d/zz-retroforge-jobs.conf
      fi
      echo "[overlay] makepkg in /stage/$PKG" >&2
      # Git sources clone over HTTP/1.1: this image`s git 2.53 sends its protocol-v2 POST over
      # HTTP/2 and GitHub answers 103 then 401 ("could not read Username") on every GitHub source.
      #
      # --holdver: a git source that is ALREADY cloned is used as it is, not fetched into. The only
      # clones present here are the ones tools/source-mirror/rf-seed put down from source-mirror
      # (the staging dir is fresh per package, above), and rf-seed only keeps one that contains the
      # lock`s commit. Without the flag makepkg ran `git fetch --all -p` in it, and rf-seed`s clone
      # is a --mirror clone (+refs/*:refs/*) re-pointed at upstream, so that fetch pulled EVERY
      # upstream ref -- for tailscale, every branch and thousands of refs/pull/*, ~1,400 lines of
      # log and the network trip the seeding exists to avoid -- then pruned the seeded rf-mirror
      # ref. Every git source we build is pinned to a #commit= or #tag= the seeded clone already
      # has, so the fetch never had anything to add. A source the mirror lacks is not seeded, and
      # makepkg still clones it from upstream as before. (--holdver also skips pkgver(); none of
      # our PKGBUILDs has one, every version is pinned.)
      #
      # MAKEFLAGS (jobs_env above): makepkg.conf in this image leaves it unset, so a make-built package
      # compiled one file at a time (ffmpeg was still compiling after 50 min under qemu on a 16-core host).
      #
      # run_makepkg [VAR=value ...] -- [makepkg flags]: the extra variables go to makepkg alone.
      run_makepkg() {
        local envs=()
        while [ "$1" != -- ]; do envs+=("$1"); shift; done; shift
        ( cd "/stage/$PKG" && sudo -u builder \
            env PKGDEST="/stage/$PKG/out" "${ccache_env[@]}" "${dl_env[@]}" "${jobs_env[@]}" \
                GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.version GIT_CONFIG_VALUE_0=HTTP/1.1 "${envs[@]}" \
            makepkg --holdver --noconfirm --nocheck --skipinteg --noprogressbar "$@" )
      }
      if [ "$CROSS" = 1 ]; then
        # Cross-compiling Rust (host script): prepare here, compile natively on the host, package here.
        run_makepkg RF_CROSS=1 -- -sfo
        printf "%s\n%s\n" "$(pacman -Q rust)" "$(id -u builder)" > "/stage/$PKG/.rf-cross-request"
        echo "[overlay] $PKG: sources prepared, waiting for the x86 cross compile" >&2
        while [ ! -e "/stage/$PKG/.rf-cross-ok" ] && [ ! -e "/stage/$PKG/.rf-cross-fail" ]; do sleep 2; done
        if [ -e "/stage/$PKG/.rf-cross-ok" ]; then
          run_makepkg RF_CROSS_BUILT=1 -- -sfe
        else
          echo "[overlay] $PKG: the cross compile failed, compiling under qemu instead" >&2
          run_makepkg -- -sfe
        fi
      else
        run_makepkg -- -sf
      fi
      cp "/stage/$PKG/out"/*.pkg.tar.zst /repo/
      if [ "$USE_CCACHE" != 0 ]; then
        sudo -u builder env "${ccache_env[@]}" ccache --show-stats >&2
      fi
    '
}

build_one() {
  local name="$1" start=$SECONDS cross=0 cpid f
  if [ "$CROSS_RUST" = 1 ] && grep -q '^_rf_cross_build()' "$STAGE/$name/PKGBUILD"; then cross=1; fi
  for f in request ok fail; do rm -f "${STAGE:?}/${name:?}/.rf-cross-$f"; done
  if [ "$cross" = 0 ]; then
    builder_run "$name" 0
  else
    # The builder runs in the background and asks for the cross compile with .rf-cross-request;
    # the answer is .rf-cross-ok or .rf-cross-fail. If it exits first (a failed prepare), its status
    # is the build's.
    builder_run "$name" 1 &
    cpid=$!
    while kill -0 "$cpid" 2>/dev/null; do
      if [ -e "$STAGE/$name/.rf-cross-request" ] && [ ! -e "$STAGE/$name/.rf-cross-ok" ] \
         && [ ! -e "$STAGE/$name/.rf-cross-fail" ]; then
        if cross_one "$name"; then touch "$STAGE/$name/.rf-cross-ok"; else touch "$STAGE/$name/.rf-cross-fail"; fi
      fi
      sleep 2
    done
    wait "$cpid"
  fi

  # Record this package's artifacts and purge any it produced last time but no longer does
  # (e.g. a pkgver/pkgrel bump renamed the file) so stale versions never linger in the repo.
  # Only after a SUCCESSFUL build do we write the stamp — a failed build (set -e) leaves the
  # old hash so the next run retries.
  local produced=("$STAGE/$name"/out/*.pkg.tar.zst) new_basenames=() f old keep b
  [ ${#produced[@]} -gt 0 ] || { echo "[overlay] $name: makepkg produced no package" >&2; return 1; }
  for f in "${produced[@]}"; do new_basenames+=("$(basename "$f")"); done
  if [ -f "$STAMPS/$name.files" ]; then
    while read -r old; do
      [ -n "$old" ] || continue
      keep=0; for b in "${new_basenames[@]}"; do [ "$b" = "$old" ] && keep=1 && break; done
      [ "$keep" = 0 ] && rm -f "${REPO_DIR:?}/${old:?}"
    done < "$STAMPS/$name.files"
  fi
  printf '%s\n' "${new_basenames[@]}" > "$STAMPS/$name.files"
  printf '%s\n' "${HASH[$name]}"      > "$STAMPS/$name.hash"
  printf '%s\n' "$(( SECONDS - start ))" > "$STAMPS/$name.secs"
}

# The pool. Every build runs to the end even when another fails: they are independent, and a good
# build's stamp is kept, so the next run redoes only what failed. Any failure still fails the run
# before the index step. One at a time, a build's output streams as it always has (and is copied to
# .logs/<name>.log); side by side it goes only to .logs/<name>.log (tail -f it to follow one), and a
# failed build's last lines are printed here.
FAILED=()
declare -A RUNNING=()
started_at=$SECONDS
fmt_secs() { printf '%dh%02dm' $(( $1 / 3600 )) $(( $1 % 3600 / 60 )); }
reap_one() {
  local pid="" rc=0 name
  wait -n -p pid || rc=$?
  name="${RUNNING[$pid]}"; unset "RUNNING[$pid]"
  if [ "$rc" -eq 0 ]; then
    echo "[overlay] === $name: built in $(fmt_secs "$(cat "$STAMPS/$name.secs")") (${#RUNNING[@]} still running) ===" >&2
  else
    FAILED+=("$name")
    echo "[overlay] === $name: FAILED (exit $rc); last lines of ${LOGS#"$ROOT"/}/$name.log: ===" >&2
    tail -n 40 "$LOGS/$name.log" | sed "s/^/[$name] /" >&2
  fi
}
if [ ${#BUILD_NAMES[@]} -gt 0 ]; then
  trap handback_shared EXIT
  # A Ctrl-C reaches the docker/podman clients too (same process group), which stop their containers.
  trap 'kill $(jobs -p) 2>/dev/null; exit 130' INT TERM
fi
for name in "${BUILD_NAMES[@]}"; do
  if [ "$JOBS" -eq 1 ]; then
    echo "[overlay] === build $name (isolated container) ===" >&2
    build_one "$name" > >(tee "$LOGS/$name.log" >&2) 2>&1 &
    if wait $!; then
      echo "[overlay] === $name: built in $(fmt_secs "$(cat "$STAMPS/$name.secs")") ===" >&2
    else
      FAILED+=("$name"); echo "[overlay] === $name: FAILED ===" >&2
    fi
    continue
  fi
  while [ ${#RUNNING[@]} -ge "$JOBS" ]; do reap_one; done
  echo "[overlay] === start $name (est. $(fmt_secs "$(est_secs "$name")"), log: ${LOGS#"$ROOT"/}/$name.log) ===" >&2
  build_one "$name" > "$LOGS/$name.log" 2>&1 &
  RUNNING[$!]="$name"
done
while [ ${#RUNNING[@]} -gt 0 ]; do reap_one; done
if [ ${#BUILD_NAMES[@]} -gt 0 ]; then
  echo "[overlay] builds done in $(fmt_secs $(( SECONDS - started_at ))): $(( ${#BUILD_NAMES[@]} - ${#FAILED[@]} )) built, ${#FAILED[@]} failed" >&2
fi
if [ ${#FAILED[@]} -gt 0 ]; then
  echo "[overlay] FAILED: ${FAILED[*]}. Not indexing the repo; their old stamps stay, so the next run retries them" >&2
  exit 1
fi

# Re-index the repo db from ALL present artifacts (repo-add is an arm64 tool). Rebuild it from
# scratch each time so entries for purged/renamed packages never linger. Hand the artifacts back
# to the host build user so re-runs and make clean-overlay work WITHOUT root.
#
# This repo is ARCH-SCOPED (work/repo/$ARCH), so an artifact for another architecture in it is
# wrong by construction — index only $ARCH and `any`, and DELETE anything else rather than leave
# a file the db no longer mentions. That is a second line behind the PKGDEST fix above: PKGDEST
# stops foreign packages arriving, this clears any an older build already deposited without
# waiting for a rebuild of the package that brought them to purge them by file manifest.
#
# --no-index exists BECAUSE this step is global. A per-package CI job holds only its own
# artifacts, so indexing there would write a db describing a subset — and the foreign-arch purge
# above would delete every OTHER package's artifacts as "not mine" if they ever shared a workspace.
# The job publishes its package and stops; the consumer that reassembles the full repo indexes it.
if [ "$DO_INDEX" -eq 0 ]; then
  echo "[overlay] --no-index: skipping the repo db (caller will index the assembled repo)" >&2
else
echo "[overlay] indexing repo db" >&2
ctr run --rm --platform linux/arm64 \
  -e HOSTUID="${HOST_OWNER%%:*}" -e HOSTGID="${HOST_OWNER#*:}" -e ARCH="$ARCH" \
  -v "$REPO_DIR":/repo "$DEVEL_REF" \
  bash -euo pipefail -c '
    cd /repo
    shopt -s nullglob
    for f in *.pkg.tar.zst; do
      case "$f" in
        *-"$ARCH".pkg.tar.zst|*-any.pkg.tar.zst) ;;
        *) echo "[overlay] dropping foreign-arch artifact from an $ARCH repo: $f" >&2; rm -f "$f" ;;
      esac
    done
    rm -f retroforge.db.tar.zst retroforge.db retroforge.files.tar.zst retroforge.files
    repo-add retroforge.db.tar.zst *.pkg.tar.zst
    chown -R "$HOSTUID:$HOSTGID" /repo
  ' >&2
fi

# NOTE: we do NOT advance work/repo/<arch>/.overlay.stamp here. The Makefile's $(OVERLAY_STAMP) rule
# owns it, keyed on the CONTENT hash of the re-indexed retroforge.db — so a real re-index (db content
# changed) advances the stamp and rebuilds the base within the SAME make run, while the db-mtime bump
# on a no-op run (above) does not cascade. Touching it here too was redundant AND could only advance
# it as a side effect the same make invocation never re-stat'd (the stale-mtime miss the rule fixes).
echo "[overlay] built repo: ${REPO_DIR#"$ROOT"/}" >&2
ls -1 "$REPO_DIR"/*.pkg.tar.zst >&2
