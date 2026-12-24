# shellcheck shell=bash disable=SC2154  # srcdir and the like are makepkg's
# Shared helpers for the Rust overlay packages' PKGBUILDs (inputplumber, powerstation, scx-scheds).
# Sourced by a PKGBUILD, never run:
#
#   . "$startdir/rust.sh"
#
# A package opts in with `pkgbuild_libs: rust.sh` in its source.pin. build-overlay.sh then stages
# this file beside the PKGBUILD (makepkg's $startdir), and packages/inputhash.sh hashes it as one
# of that package's inputs, so a change here moves the lock row of every package that names it,
# and only those (packages/README.md, CPU baseline: a shared file outside the hashed set would let
# the bytes change while the lock and the build stamps stayed put).
#
# What a package does with them:
#
#   prepare()          cd into the tree; rf_cargo_fetch
#   _rf_cross_build()  cd into the tree; package settings; rf_cargo_cross_build <cargo args>
#   build()            cd into the tree; package settings; rf_cargo_build <cargo args>
#
# and in package(), it installs from target/release/ as for any native build. Defining
# _rf_cross_build() is what makes build-overlay.sh cross-compile the package on an x86_64 host
# ("Cross-compiling Rust" there, packages/cross-rust.sh); rf_cargo_build then only places what the
# cross compile produced. On CI, and wherever the cross compile is off or failed, rf_cargo_build
# compiles natively in the builder as before.

RF_CROSS_TARGET=aarch64-unknown-linux-gnu

# Fetch every crate now so build() can run --frozen: the one step that needs the network, and
# failing here is clearer than failing mid-compile. A cross build (RF_CROSS) also compiles build
# scripts and proc macros for x86_64, so it needs that platform's crates too, and it needs the flags
# makepkg set for this build, which only exist inside makepkg: they are saved for it here.
rf_cargo_fetch() {
  if [ -n "${RF_CROSS:-}" ]; then
    cargo fetch --locked --target "$RF_CROSS_TARGET" --target x86_64-unknown-linux-gnu
    declare -p CFLAGS RUSTFLAGS > "$srcdir/rf-cross.env"
  else
    cargo fetch --locked --target "$(rustc -vV | sed -n 's/host: //p')"
  fi
}

# Upstream's `lto = true` + `codegen-units = 1` (ShadowBlip's InputPlumber and PowerStation both
# carry them) leave the end of the build on ONE thread: the package's own crate compiled as a single
# codegen unit, then fat LTO over it and every dependency, again on one thread. inputplumber on a
# 4-core x86 box, native: 315 s, 260 s of it those two steps; thin LTO over 16 units: 180 s, and 53
# min under qemu. Thin LTO keeps the cross-crate inlining and spreads both steps over every core;
# the binary is larger (inputplumber 15 MB, not 11) and no slower in a way a daemon shows.
rf_cargo_thin_lto() {
  export CARGO_PROFILE_RELEASE_LTO=thin
  export CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
}

# The target dir. A dev box's build-overlay.sh hands in one that outlives the container
# (RF_CARGO_TARGET_DIR, beside its download caches; unset on CI), so a rebuild after a patch change
# reuses every dependency crate and compiles only the package's own. Its own sources are touched
# first: cargo goes by mtime for them, and a dropped or reverted patch leaves files at the
# tarball's older mtimes, which it would take as unchanged and keep the old object.
rf_cargo_target_dir() {
  export CARGO_TARGET_DIR=target
  if [ -n "${RF_CARGO_TARGET_DIR:-}" ]; then
    mkdir -p "$RF_CARGO_TARGET_DIR"
    rm -rf target
    ln -s "$RF_CARGO_TARGET_DIR" target
    find . -path ./target -prune -o -path ./vendor -prune -o -type f -exec touch {} +
  fi
}

# In _rf_cross_build(), from the tree: compile for aarch64 with the cross environment
# packages/cross-rust.sh set up.
rf_cargo_cross_build() {
  rf_cargo_target_dir
  cargo build --frozen --release --target "$RF_CROSS_TARGET" "$@"
}

# In build(), from the tree. After a cross compile (RF_CROSS_BUILT), place its executables in
# target/release/, where a native build leaves them and package() looks; otherwise compile.
rf_cargo_build() {
  if [ -n "${RF_CROSS_BUILT:-}" ]; then
    local f n=0
    mkdir -p target/release
    for f in "target/$RF_CROSS_TARGET/release"/*; do
      [ -f "$f" ] && [ -x "$f" ] || continue
      install -m755 "$f" target/release/
      n=$((n + 1))
    done
    [ "$n" -gt 0 ] || { echo "rust.sh: the cross compile left no executable in target/$RF_CROSS_TARGET/release" >&2; return 1; }
    return 0
  fi
  rf_cargo_target_dir
  cargo build --frozen --release "$@"
}
