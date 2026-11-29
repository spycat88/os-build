#!/usr/bin/env bash
# Offline test for the GRUB fallback: the two configs it runs and the state the OS keeps for it.
#
#   tests/test-grub-fallback.sh
#
# A loader that does not read the Boot Loader Specification entries boots the ESP's
# \EFI\BOOT\BOOTAA64.EFI, a GRUB that picks the slot (boot/gen-esp-cfg.sh) and then the board
# (boot/gen-grub-cfg.sh) and boots the same kernel, initramfs and DTB the slot's entry names. GRUB
# cannot rename files, so it keeps the slot state in the ESP's \EFI\retroforge\grubenv, which
# lib-bls.sh writes beside the entries' counters. This checks:
#
#   1. the board menu: one entry per board, the files the entry names, the model map
#   2. the slot picker: what it reads and the order it counts a try in
#   3. both configs parse (grub-script-check, when the host has it)
#   4. lib-bls.sh's GRUB environment blocks, against grub-editenv when the host has it
#   5. the slot state the OS writes for GRUB, and how it reads GRUB's back
#
# No root, no device, no cross-build: the board table is generated here. Run via `make test`.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BLSLIB="$ROOT/rootfs/overlay/usr/lib/retroforge/install/lib-bls.sh"
GEN_ESP="$ROOT/boot/gen-esp-cfg.sh"
GEN_MENU="$ROOT/boot/gen-grub-cfg.sh"

PASS=0; FAIL=0; CASE=""
ok()   { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }
skip() { printf '  skip %s -- %s\n' "$CASE" "$1"; }

for f in "$BLSLIB" "$GEN_ESP" "$GEN_MENU" "$ROOT/boot/gen-bls.sh"; do
  [ -e "$f" ] || { echo "missing input: $f" >&2; exit 1; }
done
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

bash "$ROOT/boot/gen-bls.sh" "$T/boot" >/dev/null || { echo "boot/gen-bls.sh failed" >&2; exit 1; }
TSV="$T/boot/boards.tsv"

# --- 1. the board menu -------------------------------------------------------------------------
CASE="board menu"
if bash "$GEN_MENU" "$TSV" "$T/grub.cfg" >/dev/null; then ok "generated"; else bad "boot/gen-grub-cfg.sh failed"; fi
nboards=$(grep -vc '^#' "$TSV")
nentries=$(grep -c '^menuentry ' "$T/grub.cfg")
[ "$nentries" = "$nboards" ] && ok "one menu entry per board ($nboards)" \
  || bad "$nentries menu entries for $nboards boards"
while IFS=$'\t' read -r id _name dtb model bargs; do
  case "$id" in ''|'#'*) continue ;; esac
  block="$(awk -v id="$id" '$0 ~ "^menuentry .* --id " id " \\{$" {p=1} p {print} p && /^}/ {exit}' "$T/grub.cfg")"
  [ -n "$block" ] || { bad "$id: no menu entry"; continue; }
  printf '%s\n' "$block" | grep -qxF "  devicetree (\$slotboot)/dtbs/$dtb.dtb" || bad "$id: does not load dtbs/$dtb.dtb"
  printf '%s\n' "$block" | grep -qxF "  linux (\$slotboot)/vmlinuz-\$rf_kver \$rf_options${bargs:+ $bargs}" \
    || bad "$id: the linux line does not carry the command line and its board arguments"
  printf '%s\n' "$block" | grep -qxF "  initrd (\$slotboot)/initramfs-\$rf_kver.img" || bad "$id: wrong initrd"
  grep -qxF "if [ \"\$abl_model\" = \"$model\" ]; then set abl_board=$id; fi" "$T/grub.cfg" \
    || bad "$id: the firmware model '$model' does not pick it"
done <"$TSV"
ok "every entry boots its board's DTB, the slot's kernel and initramfs, and the board's arguments"
grep -q 'load_env -f ($slotboot)/EFI/retroforge/slot.env rf_slot rf_kver rf_options' "$T/grub.cfg" \
  && ok "reads the kernel and command line from the slot's slot.env" || bad "does not load slot.env"
grep -q 'set env="($esp)/EFI/retroforge/grubenv"' "$T/grub.cfg" \
  && ok "remembers the board in the ESP's grubenv" || bad "saved_entry is not in the ESP's grubenv"
grep -q 'retroforge_radiomac' "$T/grub.cfg" && ok "sets the stable Wi-Fi/Bluetooth addresses" \
  || bad "no retroforge_radiomac"
grep -v '^[[:space:]]*#' "$T/grub.cfg" | grep -Eq '= *"?[AB]"?( |;|$)|grub-[ab]\.cfg' \
  && bad "the board menu names a slot -- one config serves both" || ok "names no slot"

# A quote in a board name would end GRUB's quoted title.
printf "q\tIt's\tsm8550-x\tm\t\n" >"$T/quote.tsv"
if bash "$GEN_MENU" "$T/quote.tsv" "$T/quote.cfg" >/dev/null 2>&1; then bad "a quote in a name was accepted"
else ok "a quote in a board name is refused"; fi

# --- 2. the slot picker ------------------------------------------------------------------------
CASE="slot picker"
if bash "$GEN_ESP" "$T/esp.cfg" >/dev/null; then ok "generated"; else bad "boot/gen-esp-cfg.sh failed"; fi
grep -q 'for p in ($bootdisk,gpt\*); do' "$T/esp.cfg" && ok "looks at every partition of its own disk" \
  || bad "does not scan the boot disk's partitions"
grep -q 'load_env -f "$env" ORDER A_OK A_TRY B_OK B_TRY' "$T/esp.cfg" && ok "reads ORDER and each slot's OK/TRY" \
  || bad "does not read the slot state"
# The try is counted BEFORE the hand-over: save_env comes ahead of the source.
save=$(grep -n 'save_env -f "$env" $tryvar' "$T/esp.cfg" | head -1 | cut -d: -f1)
src=$(grep -n '^source \$prefix/grub.cfg' "$T/esp.cfg" | cut -d: -f1)
[ -n "$save" ] && [ -n "$src" ] && [ "$save" -lt "$src" ] && ok "counts the try before it hands over" \
  || bad "the try is not saved before the board menu runs"
grep -q 'if \[ -n "$t" -a "$t" != 0 -a "$t" != 1 -a "$t" != 2 \]; then continue; fi' "$T/esp.cfg" \
  && ok "a slot with three tries spent is passed over" || bad "no three-try limit"
grep -q '^set prefix="($slotboot)/EFI/retroforge"' "$T/esp.cfg" && ok "the board menu's prefix is the slot's" \
  || bad "prefix is not the slot's EFI/retroforge"

# --- 3. both parse ------------------------------------------------------------------------------
CASE="grub-script-check"
if command -v grub-script-check >/dev/null 2>&1; then
  for c in esp.cfg grub.cfg; do
    grub-script-check "$T/$c" && ok "$c parses" || bad "$c does not parse"
  done
else
  skip "grub-script-check not installed"
fi

# --- 4. environment blocks ----------------------------------------------------------------------
# shellcheck source=/dev/null
. "$BLSLIB"
CASE="grubenv blocks"
bls_grubenv_text "ORDER=A B" A_OK=1 >"$T/env"
[ "$(wc -c <"$T/env")" = 1024 ] && ok "1024 bytes" || bad "$(wc -c <"$T/env") bytes"
[ "$(head -1 "$T/env")" = '# GRUB Environment Block' ] && ok "starts with the signature" || bad "no signature"
[ "$(bls_grubenv_get "$T/env" ORDER)" = "A B" ] && ok "a value with a space reads back" || bad "ORDER reads back wrong"
( bls_grubenv_text "k=$(printf '%01100d' 0)" >/dev/null ) 2>/dev/null && bad "an oversized block was accepted" \
  || ok "a block that cannot fit is refused"
bls_grubenv_set "$T/env" A_OK=0 B_OK=1
[ "$(bls_grubenv_get "$T/env" A_OK)" = 0 ] && [ "$(bls_grubenv_get "$T/env" B_OK)" = 1 ] \
  && [ "$(bls_grubenv_get "$T/env" ORDER)" = "A B" ] && [ "$(wc -c <"$T/env")" = 1024 ] \
  && ok "set changes one key, adds another, keeps the rest, stays 1024 bytes" || bad "bls_grubenv_set: $(tr -d '#' <"$T/env")"
[ "$(grep -c '^A_OK=' "$T/env")" = 1 ] && ok "no key twice" || bad "A_OK appears twice"
if command -v grub-editenv >/dev/null 2>&1; then
  grub-editenv "$T/env" list >"$T/list" 2>&1 && grep -qx 'ORDER=A B' "$T/list" && grep -qx 'A_OK=0' "$T/list" \
    && ok "grub-editenv reads our block" || bad "grub-editenv cannot read it: $(cat "$T/list")"
  # GRUB's save_env leaves the size alone; so must a round trip through GRUB's own tool.
  grub-editenv "$T/env" set A_TRY=2
  [ "$(bls_grubenv_get "$T/env" A_TRY)" = 2 ] && [ "$(bls_grubenv_get "$T/env" ORDER)" = "A B" ] \
    && ok "and we read a block GRUB wrote" || bad "a GRUB-written block reads back wrong"
else
  skip "grub-editenv not installed"
fi
bls_write_slot_env "$T/slotfs" B 6.18.0-rf "quiet root=PARTUUID=r ro"
f="$T/slotfs/EFI/retroforge/slot.env"
[ "$(wc -c <"$f")" = 1024 ] && [ "$(bls_grubenv_get "$f" rf_slot)" = B ] && [ "$(bls_grubenv_get "$f" rf_kver)" = 6.18.0-rf ] \
  && [ "$(bls_grubenv_get "$f" rf_options)" = "quiet root=PARTUUID=r ro" ] \
  && ok "slot.env names the slot, kernel and command line" || bad "slot.env: $(tr -d '#' <"$f")"
mkdir -p "$T/slotfs/loader/entries"
bls_remove "$T/slotfs" B
[ -e "$f" ] && bad "bls_remove leaves slot.env, so GRUB would boot a slot being rewritten" \
  || ok "bls_remove takes slot.env away with the entries"

CASE="bls_slot_env_args"
mkdir -p "$T/bootdir"
printf 'version=1.2\nkernel=6.18.0-rf\n' >"$T/bootdir/release"
printf 'quiet splash\n' >"$T/bootdir/cmdline"
{ read -r kv; read -r opts; } < <(bls_slot_env_args "$T/bootdir" A ru vu)
[ "$kv" = 6.18.0-rf ] && ok "the kernel version" || bad "kver '$kv'"
[ "$opts" = "$(bls_cmdline 'quiet splash' '' A ru vu)" ] && ok "the command line, without board arguments" \
  || bad "options '$opts'"

# --- 5. the slot state the OS keeps for GRUB ----------------------------------------------------
CASE="grub slot state"
E="$T/esp"; mkdir -p "$E"
[ "$(bls_grub_state "$E" A)" = good ] && ok "no grubenv: no opinion (good)" || bad "no grubenv reads bad"
bls_grub_mark "$E" A bad
[ -e "$E/$BLS_GRUBENV" ] && bad "mark created a grubenv" || ok "mark leaves an ESP without one alone"

mkdir -p "$T/root/usr/lib/retroforge/boot/grub"
printf 'stage1' >"$T/root/usr/lib/retroforge/boot/grub/grub-esp.efi"
bls_install_esp_grub "$E" "$T/root" A
[ "$(cat "$E/$BLS_GRUB_STAGE1")" = stage1 ] && ok "the slot picker at EFI/BOOT/BOOTAA64.EFI" || bad "no stage 1"
[ ! -e "$E/$BLS_GRUB_STAGE1.new" ] && ok "no .new left behind" || bad "a .new is left behind"
[ "$(bls_grubenv_get "$E/$BLS_GRUBENV" ORDER)" = "A B" ] && [ "$(bls_grubenv_get "$E/$BLS_GRUBENV" A_OK)" = 1 ] \
  && [ "$(bls_grubenv_get "$E/$BLS_GRUBENV" B_OK)" = 0 ] && ok "a new grubenv: A first and OK, B not" \
  || bad "new grubenv: $(tr -d '#' <"$E/$BLS_GRUBENV")"
bls_grubenv_set "$E/$BLS_GRUBENV" B_OK=1
bls_install_esp_grub "$E" "$T/root" A
[ "$(bls_grubenv_get "$E/$BLS_GRUBENV" B_OK)" = 1 ] && ok "an existing grubenv is kept" || bad "the grubenv was reset"

bls_grubenv_set "$E/$BLS_GRUBENV" A_TRY=2
[ "$(bls_grub_state "$E" A)" = good ] && ok "two tries spent: still good" || bad "TRY=2 reads bad"
bls_grubenv_set "$E/$BLS_GRUBENV" A_TRY=3
[ "$(bls_grub_state "$E" A)" = bad ] && ok "three tries spent: bad" || bad "TRY=3 reads good"
bls_grub_mark "$E" A good
[ "$(bls_grubenv_get "$E/$BLS_GRUBENV" A_TRY)" = 0 ] && [ "$(bls_grub_state "$E" A)" = good ] \
  && ok "good puts the tries back to 0" || bad "good did not clear A_TRY"
bls_grub_mark "$E" B bad
[ "$(bls_grub_state "$E" B)" = bad ] && ok "bad demotes" || bad "B is not bad"
bls_grub_mark "$E" B primary
[ "$(bls_grubenv_get "$E/$BLS_GRUBENV" ORDER)" = "B A" ] && [ "$(bls_grub_state "$E" B)" = good ] \
  && [ "$(bls_grubenv_get "$E/$BLS_GRUBENV" A_OK)" = 1 ] \
  && ok "primary puts B first and OK, and leaves A alone" || bad "primary: $(tr -d '#' <"$E/$BLS_GRUBENV")"
[ "$(wc -c <"$E/$BLS_GRUBENV")" = 1024 ] && ok "still 1024 bytes" || bad "grubenv changed size"

CASE="grub stage 2"
printf 'menu\n' >"$T/root/usr/lib/retroforge/boot/grub/grub.cfg"
mkdir -p "$T/root/usr/lib/retroforge/boot/grub/fonts"; printf 'font' >"$T/root/usr/lib/retroforge/boot/grub/fonts/dejavu-mono.pf2"
bls_install_grub_stage2 "$T/slotfs" "$T/root"
[ "$(cat "$T/slotfs/EFI/retroforge/grub.cfg")" = menu ] && [ -f "$T/slotfs/EFI/retroforge/fonts/dejavu-mono.pf2" ] \
  && ok "the board menu and font onto the slot's boot partition" || bad "stage 2 not installed"
bls_install_grub_stage2 "$T/slotfs2" "$T/nowhere" && [ ! -e "$T/slotfs2" ] \
  && ok "a root with no GRUB: nothing, and no failure" || bad "a root with no GRUB failed or wrote something"

echo
echo "test-grub-fallback.sh: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
