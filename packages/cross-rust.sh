#!/usr/bin/env bash
# Cross-compile one Rust overlay package for aarch64, natively on x86_64. Runs INSIDE the
# packages/mesa-x86/builder.pin image, started by packages/build-overlay.sh between the package's
# `makepkg -o` (download, extract, patch, cargo fetch: in the arm64 builder under qemu) and its
# `makepkg -e` (build and package, same builder). Only the compile moves here: the PKGBUILD's
# _rf_cross_build() is sourced and run against the extracted, patched tree in /stage/$PKG/src,
# with every tool that produces aarch64 code pointed at the arm64 builder's own root as the
# sysroot. See "Cross-compiling Rust" in build-overlay.sh for why and what it costs.
#
# Expects, in the environment:
#   PKG            the package (its staging dir is /stage/$PKG)
#   SNAPSHOT       packages/mesa-x86/builder.pin's Arch Linux Archive date
#   RUST_PKG, RUST_STD_PKG  build/cross-rust.pin's rust and rust-aarch64-gnu: "<sha256> <url>"
#   WANT_RUST      the builder's `pacman -Q rust`, e.g. "rust 1:1.98.0-1": ours must equal it
#   BUILDER_UID    the uid makepkg runs as in the builder, to hand the tree back to
#   CARGO_HOME     the cargo home the builder's prepare() fetched into (mounted here as well)
#   RF_CARGO_TARGET_DIR  optional: where the package keeps its cargo target dir between builds
# and mounted: the repo read-only at /repo, the builder rootfs tarball at /builder.rootfs.zst.
#
# Exits non-zero on any failure; build-overlay.sh then builds the package under qemu as before.
set -euo pipefail
: "${PKG:?}" "${SNAPSHOT:?}" "${WANT_RUST:?}" "${BUILDER_UID:?}" "${CARGO_HOME:?}"
log() { printf '[cross-rust] %s: %s\n' "$PKG" "$*" >&2; }

STAGE="/stage/$PKG"
# Whatever this run wrote goes back to the builder's makepkg user, on any exit: makepkg -e must be
# able to write in the tree and the target dir, and the next build in the shared caches.
handback() {
  chown -R "$BUILDER_UID" "$STAGE/src" "$CARGO_HOME" ${RF_CARGO_TARGET_DIR:+"$RF_CARGO_TARGET_DIR"} 2>/dev/null || true
}
trap handback EXIT

# --- toolchain ------------------------------------------------------------------------------------
/repo/packages/mesa-x86/pacman-snapshot.sh "$SNAPSHOT" >/dev/null
# elfutils: libelf headers for the x86_64 copy of libbpf-sys that scx-scheds' build scripts link.
pacman -S --needed --noconfirm clang lld llvm pkgconf elfutils >/dev/null
# rust from build/cross-rust.pin, by file over the snapshot: it has to be the builder's release.
fetch_pkg() {
  local sha="${1%% *}" url="${1#* }" out="/tmp/${2}.pkg.tar.zst"
  curl -fsSL --retry 3 -o "$out" "$url" || { log "could not fetch $url"; return 1; }
  printf '%s  %s
' "$sha" "$out" | sha256sum -c --quiet - || { log "sha256 mismatch: $url"; return 1; }
}
fetch_pkg "$RUST_PKG" rust
fetch_pkg "$RUST_STD_PKG" rust-aarch64-gnu
pacman -U --needed --noconfirm /tmp/rust.pkg.tar.zst /tmp/rust-aarch64-gnu.pkg.tar.zst >/dev/null
have="$(pacman -Q rust)"
if [ "$have" != "$WANT_RUST" ]; then
  log "build/cross-rust.pin installs $have, the builder has $WANT_RUST: not cross-compiling (bump build/cross-rust.pin)"
  exit 3
fi
[ "$(pacman -Q rust-aarch64-gnu | cut -d' ' -f2)" = "${have#rust }" ] \
  || { log "rust-aarch64-gnu is not at ${have#rust }"; exit 3; }
log "$(rustc -V), $(clang --version | head -1)"

# --- sysroot: the arm64 builder itself --------------------------------------------------------
# The same bytes the builder container runs from (build/builder.pin's tarball), so headers,
# libudev, glibc and gcc's crt files and libgcc are exactly the ones a native build links against.
# Only what a link and a compile read: no /usr/share, /var or device nodes. About 10 s.
SYSROOT=/sysroot
mkdir -p "$SYSROOT"
zstd -dc /builder.rootfs.zst | tar -x -C "$SYSROOT" --no-same-owner \
  --exclude=./dev --exclude=./proc --exclude=./sys --exclude=./var --exclude=./usr/share \
  --exclude=./etc --exclude=./home --exclude=./root --exclude=./tmp --exclude=./run 2>/dev/null || true
[ -e "$SYSROOT/usr/lib/libc.so.6" ] || { log "sysroot extraction failed"; exit 1; }

# --- cross environment ----------------------------------------------------------------------------
T=aarch64-unknown-linux-gnu
CT="--target=$T --sysroot=$SYSROOT"
# What makepkg set for this build in the builder (saved by the PKGBUILD's prepare()): RUSTFLAGS is
# what a native build compiles every crate with, CFLAGS what the cc crate compiles C with.
# shellcheck disable=SC1091
. "$STAGE/src/rf-cross.env"
# RUSTFLAGS reaches only the target's crates when cargo is given --target (_rf_cross_build passes
# it): build scripts and proc macros are built for x86_64 with the defaults.
export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=clang
export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=--target=$T -C link-arg=--sysroot=$SYSROOT -C link-arg=-fuse-ld=lld"
export CC_aarch64_unknown_linux_gnu=clang
export CFLAGS_aarch64_unknown_linux_gnu="$CT ${CFLAGS:-}"
export AR_aarch64_unknown_linux_gnu=llvm-ar
# bindgen passes --target from cargo's TARGET itself, and a crate may choose another (scx-scheds
# generates its BPF interface with -target bpf, which a --target here would override): the sysroot
# only.
export BINDGEN_EXTRA_CLANG_ARGS_aarch64_unknown_linux_gnu="--sysroot=$SYSROOT"
# pkg-config for aarch64 only (the pkg-config crate reads the target-suffixed names first). Set
# plainly they would also reach the x86_64 build-script crates, which then compile against the
# arm64 headers: scx-scheds' host libbpf-sys died on `struct pt_regs` from the sysroot's ptrace.h.
export PKG_CONFIG_SYSROOT_DIR_aarch64_unknown_linux_gnu="$SYSROOT"
export PKG_CONFIG_LIBDIR_aarch64_unknown_linux_gnu="$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig"
export PKG_CONFIG_ALLOW_CROSS_aarch64_unknown_linux_gnu=1
unset CFLAGS

# --- build ----------------------------------------------------------------------------------------
# The PKGBUILD is sourced the way makepkg sources it: from its own directory, with srcdir set.
cd "$STAGE"
# shellcheck disable=SC2034  # read by the sourced PKGBUILD
srcdir="$STAGE/src" startdir="$STAGE"
# shellcheck disable=SC1091
. ./PKGBUILD
declare -F _rf_cross_build >/dev/null || { log "PKGBUILD has no _rf_cross_build"; exit 1; }
start=$SECONDS
_rf_cross_build
log "compiled in $((SECONDS - start)) s"
