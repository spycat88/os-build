#!/usr/bin/env bash
# retroforge read-only root assembler — stages `xenia-keys`.
#
# SOURCED by rootfs/assemble-rootfs.sh, never executed.
#
# Runs on EVERY build, release included.
#
# Reads the assembler's globals rather than taking arguments -- $stage (the staged tree), $ROOT
# (repo root), $OUT (build outputs).

# STAGE xenia-keys — /usr/lib/retroforge/xenia-edge/libretroforge-xenia-keys.so, preloaded into
# Xenia Edge (its emulator.json env LD_PRELOAD): its key events carry Windows virtual keys and the
# typed character, so text can be typed into its ImGui boxes (apps/retroforge-xenia-keys).
#
# Built by `make xenia-keys` (a $(ROOTFS) prerequisite). Missing means a stale invocation bypassed
# make; fail rather than assemble an image where Xenia's profiles cannot be named.
xenia_keys_lib="$ROOT/apps/retroforge-xenia-keys/build/libretroforge-xenia-keys.so"
[ -s "$xenia_keys_lib" ] || {
  echo "xenia keys library missing: ${xenia_keys_lib#"$ROOT"/} (run: make xenia-keys)" >&2
  exit 1
}
echo "  injecting xenia keys library -> /usr/lib/retroforge/xenia-edge/libretroforge-xenia-keys.so"
install -D -m 0644 "$xenia_keys_lib" "$stage/usr/lib/retroforge/xenia-edge/libretroforge-xenia-keys.so"
unset xenia_keys_lib
