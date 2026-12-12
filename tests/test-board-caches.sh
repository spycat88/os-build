#!/usr/bin/env bash
# Offline test for /usr/lib/retroforge/board-caches (a card moved to another board: the old board's
# GPU and CPU caches go) and the unit that runs it before the session.
#
#   tests/test-board-caches.sh
#
# Rules: the board is device-env's SoC class + GPU chip id, kept in ~/.cache/retroforge/cache-board.
# No record: written, nothing cleared. Same SoC and GPU (another model or not): nothing cleared. Another
# GPU: Mesa's caches, armN64's program binaries and Chromium's GPU caches go. Another SoC: FEX's code
# caches (every Steam library, the stores, ~/.cache/fex-emu) and RPCS3's LLVM objects go. Steam's own
# per-game caches, emulator caches, the shell's Godot cache, saves and settings always stay. Another model
# (any SoC/GPU): WirePlumber's saved sound state (~/.local/state/wireplumber) is reset.
#
# Runs on the host with no root, no device and no build (Linux: GNU find, du).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CLI="$ROOT/rootfs/overlay/usr/lib/retroforge/board-caches"
UNIT="$ROOT/rootfs/overlay/usr/lib/systemd/system/retroforge-board-caches.service"
SESSION_UNIT="$ROOT/rootfs/overlay/usr/lib/systemd/system/retroforge-session.service"
[ -x "$CLI" ] || { echo "missing or not executable: $CLI" >&2; exit 1; }

PASS=0; FAIL=0; CASE=""
ok()  { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }

T="$(mktemp -d)" && [ -d "$T" ] || { echo "mktemp -d failed" >&2; exit 1; }
trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT

H="$T/home"; C="$H/.cache"; D="$H/.local/share"; S="$D/Steam"; LIB2="$T/sdcard/SteamLibrary"
RECORD="$C/retroforge/cache-board"

board() {  # board SOC GPU NAME: device-env as that board prints it
  printf '#!/bin/sh\necho "RETROFORGE_DEVICE_NAME='"'"'%s'"'"'"\necho "RETROFORGE_SOC_CLASS=%s"\necho "RETROFORGE_GPU_CHIP_ID=%s"\n' \
    "$3" "$1" "$2" >"$T/device-env"
  chmod +x "$T/device-env"
}
RP5=(SM8250 0x5143:0x06050002 "Retroid Pocket 5")
POCKETMAX=(SM8250 0x5143:0x06050002 "MANGMI Pocket Max")
FIT=(SM8750 0x5143:0x44050001 "KONKR Pocket FIT Elite")

run() {  # run: ERR, RC
  env -i PATH="$PATH" HOME="$H" RETROFORGE_DEVICE_ENV="$T/device-env" bash "$CLI" 2>"$T/err"; RC=$?
  ERR="$(cat "$T/err")"
}
put() { local f; for f in "$@"; do mkdir -p "${f%/*}"; head -c 4096 /dev/zero >"$f"; done; }

# Everything a well-used card holds; each test case starts from it.
GPU_CACHES=(
  "$C/mesa_shader_cache_db/part1/mesa_cache.db"
  "$C/mesa_shader_cache/index"
  "$H/bios/armN64/cache/0123456789abcdef.bin"
  "$S/config/htmlcache/GrShaderCache/data_0"
  "$S/config/htmlcache/GraphiteDawnCache/data_0"
  "$S/config/htmlcache/ShaderCache/data_0"
  "$S/config/htmlcache/Default/GPUCache/data_0"
  "$S/config/htmlcache/Default/DawnWebGPUCache/data_0"
  "$S/config/htmlcache/Default/DawnGraphiteCache/data_0"
  "$D/retroforge/stores/xbox/profile/GrShaderCache/data_0"
  "$D/retroforge/stores/xbox/profile/Default/GPUCache/data_0"
  "$D/retroforge/stores/xbox/profile/Profile 1/DawnCache/data_0"
  "$H/.config/chromium/Default/GPUCache/data_0"
)
CPU_CACHES=(
  "$S/steamapps/shadercache/3405340/fex-emu/DiskCache/0d6632a2f3008c7c/RWCacheDB_84b51b29b55e00e9.foz"
  "$S/steamapps/shadercache/4427310/fex-emu/DiskCache/0d6632a2f3008c7c/RWCacheDB_84b51b29b55e00e9_idx.foz"
  "$LIB2/steamapps/shadercache/1145360/fex-emu/DiskCache/0d6632a2f3008c7c/RWCacheDB_1.foz"
  "$D/retroforge/stores/shadercache/gog-1207658924/fex-emu/DiskCache/889ff72b73bbbdee/RWCacheDB_2.foz"
  "$C/fex-emu/DiskCache/889ff72b73bbbdee/RWCacheDB_3.foz"
  "$C/rpcs3/cache/BLUS30443/ppu-Dk8nB2gvPm3s-EBOOT.BIN/v7-kusa-abc-cortex-a77.obj"
  "$C/rpcs3/cache/BLUS30443/llvm/spu-xyz-cortex-a77.obj"
)
KEPT=(
  "$S/steamapps/shadercache/3405340/mesa_shader_cache_sf/51bc3c6c/index"
  "$S/steamapps/shadercache/3405340/fozpipelinesv6/steam_pipeline_cache.foz"
  "$S/steamapps/shadercache/3405340/DXVK_state_cache/Megabonk.dxvk-cache"
  "$S/steamapps/shadercache/3405340/fex-emu/AppConfig/keep.json"
  "$S/steamapps/compatdata/3405340/fex-emu/Config.json"
  "$S/config/htmlcache/Default/Cookies"
  "$S/config/htmlcache/Default/Code Cache/js/index"
  "$S/config/htmlcache/Local State"
  "$S/config/config.vdf"
  "$D/retroforge/stores/xbox/profile/Default/Cookies"
  "$H/.config/chromium/Local State"
  "$H/bios/armN64/pifdata.bin"
  "$H/bios/scph5501.bin"
  "$C/rpcs3/cache/BLUS30443/spu-§-v1-tane.dat"
  "$C/rpcs3/cache/BLUS30443/shaders_cache/v1.95/raw/fp.bin"
  "$C/rpcs3/RPCS3.log"
  "$D/dolphin-emu/Cache/Shaders/vulkan-pipelines.cache"
  "$H/.config/ppsspp/PSP/SYSTEM/CACHE/ULUS10041.vkshadercache"
  "$D/hakux/cache/hle_pipeline_cache/4d530004.bin"
  "$D/opengamepadui/shader_cache/CanvasShaderRD/1ac5f6c8/vulkan.cache"
  "$C/retroforge/steam-library.json"
  "$H/saves/psx/game.srm"
  "$H/.config/retroforge/insights.conf"
)
populate() {
  rm -rf "$H" "$T/sdcard"; mkdir -p "$H"
  put "${GPU_CACHES[@]}" "${CPU_CACHES[@]}" "${KEPT[@]}"
  mkdir -p "$S/steamapps"
  printf '"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"%s"\n\t}\n\t"1"\n\t{\n\t\t"path"\t\t"%s/"\n\t}\n}\n' \
    "$S" "$LIB2" >"$S/steamapps/libraryfolders.vdf"
}
record() { printf '# test\nSOC=%s\nGPU=%s\nMODEL=%s\n' "$1" "$2" "$3" >"$RECORD"; }
field() { sed -n "s/^$1=//p" "$RECORD" 2>/dev/null; }
gone()  { local f n=0; for f in "$@"; do [ -e "$f" ] && { n=$((n+1)); echo "  still there: $f" >&2; }; done; [ "$n" = 0 ]; }
there() { local f n=0; for f in "$@"; do [ -e "$f" ] || { n=$((n+1)); echo "  missing: $f" >&2; }; done; [ "$n" = 0 ]; }

# =================================================================================================
CASE="a home with no record"
populate; board "${RP5[@]}"; run
[ "$RC" = 0 ] && there "${GPU_CACHES[@]}" "${CPU_CACHES[@]}" "${KEPT[@]}" \
  && ok "nothing cleared: nothing tells which board built the caches" || bad "rc $RC, caches touched: $ERR"
[ "$(field SOC)" = SM8250 ] && [ "$(field GPU)" = 0x5143:0x06050002 ] && [ "$(field MODEL)" = "Retroid Pocket 5" ] \
  && ok "the board is recorded (SoC class, GPU chip id, model)" || bad "record: $(tr '\n' '|' <"$RECORD" 2>/dev/null)"
grep -q "recorded this board (Retroid Pocket 5: SM8250, GPU 0x5143:0x06050002); no caches cleared" <<<"$ERR" \
  && ok "and logged" || bad "log: $ERR"

# =================================================================================================
CASE="the same board again"
before="$(cat "$RECORD")"; run
[ "$RC" = 0 ] && [ -z "$ERR" ] && [ "$(cat "$RECORD")" = "$before" ] && there "${GPU_CACHES[@]}" "${CPU_CACHES[@]}" "${KEPT[@]}" \
  && ok "nothing cleared, nothing logged, the record as it was" || bad "rc $RC, log '$ERR'"

# =================================================================================================
CASE="another model with the same SoC and GPU"
board "${POCKETMAX[@]}"; run
[ "$RC" = 0 ] && there "${GPU_CACHES[@]}" "${CPU_CACHES[@]}" "${KEPT[@]}" \
  && ok "Retroid Pocket 5 -> Pocket Max (both SM8250/A650): every cache kept" || bad "caches touched: $ERR"
[ "$(field MODEL)" = "MANGMI Pocket Max" ] && [ "$(field SOC)" = SM8250 ] \
  && ok "the record follows the model" || bad "record: $(tr '\n' '|' <"$RECORD")"
grep -q "moved from Retroid Pocket 5 to MANGMI Pocket Max: same SoC and GPU, caches kept" <<<"$ERR" \
  && ok "and the move is logged" || bad "log: $ERR"

# =================================================================================================
CASE="a card moved to another SoC and GPU"
populate; board "${RP5[@]}"; mkdir -p "${RECORD%/*}"; record "${RP5[@]}"; board "${FIT[@]}"; run
[ "$RC" = 0 ] && gone "${GPU_CACHES[@]}" && ok "the GPU caches are gone (Mesa, armN64, Chromium in Steam, Xbox, ~/.config/chromium)" \
  || bad "GPU caches left (rc $RC): $ERR"
gone "${CPU_CACHES[@]}" && ok "the CPU caches are gone (FEX in both Steam libraries, the stores, ~/.cache/fex-emu; RPCS3 objects)" \
  || bad "CPU caches left: $ERR"
there "${KEPT[@]}" && ok "Steam's own caches, emulator caches, the shell's, saves and settings stay" || bad "something kept was removed"
[ -d "$S/steamapps/shadercache/3405340/fex-emu" ] && [ -d "$H/bios/armN64" ] && [ -d "$C/rpcs3/cache/BLUS30443" ] \
  && ok "only the caches themselves go, not the folders around them" || bad "a parent folder went"
[ "$(field SOC)" = SM8750 ] && [ "$(field GPU)" = 0x5143:0x44050001 ] && [ "$(field MODEL)" = "KONKR Pocket FIT Elite" ] \
  && ok "the record now names the new board" || bad "record: $(tr '\n' '|' <"$RECORD")"
grep -q "moved from Retroid Pocket 5 (SM8250, GPU 0x5143:0x06050002) to KONKR Pocket FIT Elite (SM8750, GPU 0x5143:0x44050001): clearing the old board's GPU and CPU caches" <<<"$ERR" \
  && grep -qE "removed ~/.cache/mesa_shader_cache_db \([0-9]+ KiB\)$" <<<"$ERR" \
  && grep -qE "removed ~/.local/share/Steam/steamapps/shadercache/3405340/fex-emu/DiskCache \([0-9]+ KiB\)$" <<<"$ERR" \
  && grep -q "removed 2 RPCS3 LLVM objects under ~/.cache/rpcs3/cache" <<<"$ERR" \
  && grep -q "freed " <<<"$ERR" \
  && ok "the journal names the move, each removal with its size (disk use: 4 KiB on tmpfs, 8-12 on the runner's ext4), and the total" || bad "log: $ERR"
! grep -q "warning" <<<"$ERR" && ok "no warnings" || bad "warnings: $ERR"
before="$(cat "$RECORD")"; run
[ -z "$ERR" ] && [ "$(cat "$RECORD")" = "$before" ] && ok "the next boot on the new board does nothing" || bad "second run: $ERR"

# =================================================================================================
CASE="another GPU on the same SoC class"
populate; mkdir -p "${RECORD%/*}"; record SM8650 0x5143:0x43050a01 "AYN Odin 3"; board SM8650 0x5143:0x43050b00 "KONKR Pocket FIT"
run
gone "${GPU_CACHES[@]}" && there "${CPU_CACHES[@]}" "${KEPT[@]}" \
  && ok "the GPU caches go, the CPU code caches stay" || bad "GPU-only move: $ERR"
grep -q "clearing the old board's GPU caches" <<<"$ERR" && ok "logged as GPU only" || bad "log: $ERR"

# =================================================================================================
CASE="another SoC with the same GPU"
populate; mkdir -p "${RECORD%/*}"; record SM6115 0x5143:0x06010000 "MANGMI Air X MQ66"; board SM6125 0x5143:0x06010000 "Some SM6125 board"
run
gone "${CPU_CACHES[@]}" && there "${GPU_CACHES[@]}" "${KEPT[@]}" \
  && ok "the CPU code caches go, the GPU caches stay" || bad "SoC-only move: $ERR"
grep -q "clearing the old board's CPU caches" <<<"$ERR" && ok "logged as CPU only" || bad "log: $ERR"

# =================================================================================================
CASE="a record without a GPU chip id"
# A field the old record left empty is no evidence of a move: it is filled in, nothing cleared.
populate; mkdir -p "${RECORD%/*}"; record SM8250 "" "Retroid Pocket 5"; board "${RP5[@]}"; run
there "${GPU_CACHES[@]}" "${CPU_CACHES[@]}" "${KEPT[@]}" && [ "$(field GPU)" = 0x5143:0x06050002 ] && [ -z "$ERR" ] \
  && ok "nothing cleared, the chip id filled in quietly" || bad "empty GPU field: $ERR / $(tr '\n' '|' <"$RECORD")"

# =================================================================================================
CASE="a board device-env cannot name"
populate; mkdir -p "${RECORD%/*}"; record "${RP5[@]}"; board "" "" unknown; before="$(cat "$RECORD")"; run
[ "$RC" = 0 ] && there "${GPU_CACHES[@]}" "${CPU_CACHES[@]}" && [ "$(cat "$RECORD")" = "$before" ] \
  && grep -q "no SoC class or GPU chip id" <<<"$ERR" \
  && ok "no SoC class and no chip id: nothing cleared, the record left alone" || bad "unknown board: $ERR"
printf '#!/bin/sh\nexit 1\n' >"$T/device-env"; run
[ "$RC" = 0 ] && there "${GPU_CACHES[@]}" "${CPU_CACHES[@]}" && ok "a device-env that fails: the same" || bad "failing device-env: rc $RC $ERR"

# =================================================================================================
CASE="a cache that cannot be removed"
if [ "$(id -u)" = 0 ]; then
  ok "skipped as root (a read-only folder does not stop root)"
else
  populate; mkdir -p "${RECORD%/*}"; record "${RP5[@]}"; board "${FIT[@]}"
  chmod a-w "$C/mesa_shader_cache_db/part1"; run; chmod u+w "$C/mesa_shader_cache_db/part1"
  [ "$RC" = 0 ] && grep -q "warning: could not remove ~/.cache/mesa_shader_cache_db" <<<"$ERR" \
    && ok "a warning, exit 0" || bad "rc $RC, log: $ERR"
  gone "${CPU_CACHES[@]}" "$C/mesa_shader_cache/index" "$S/config/htmlcache/GrShaderCache/data_0" \
    && ok "the other caches still go" || bad "one failure stopped the rest"
  [ "$(field SOC)" = SM8750 ] && grep -q "some of the old board's caches could not be removed" <<<"$ERR" \
    && ok "the record moves on all the same (no wipe of the new board's caches at every boot)" || bad "record: $(tr '\n' '|' <"$RECORD")"
fi

# =================================================================================================
CASE="nothing to clear"
rm -rf "$H"; mkdir -p "$H"; mkdir -p "${RECORD%/*}"; record "${RP5[@]}"; board "${FIT[@]}"; run
[ "$RC" = 0 ] && [ "$(field SOC)" = SM8750 ] && grep -q "freed 0 KiB" <<<"$ERR" && ! grep -q "warning" <<<"$ERR" \
  && ok "a fresh home on another board: the record moves, nothing else" || bad "empty home: $ERR"

# =================================================================================================
CASE="WirePlumber's sound state"
WP="$H/.local/state/wireplumber"
wp() { mkdir -p "$WP"; printf '[default-profile]\nalsa_card.platform-sound=HiFi\n' >"$WP/default-profile"; }
DUO=(SM7750 0x5143:0x07030001 "Retroid Pocket Duo")
PORTAL=(SM8750 0x5143:0x44050001 "AYN Odin 3 Portal")
rm -rf "$H"; mkdir -p "$H"; wp; board "${DUO[@]}"; run
[ "$RC" = 0 ] && [ -e "$WP/default-profile" ] && ok "no record: kept" || bad "no record: $ERR"
run; [ -e "$WP/default-profile" ] && ok "the same model again: kept" || bad "same model: $ERR"
board "${PORTAL[@]}"; run
[ "$RC" = 0 ] && [ ! -e "$WP" ] && grep -q "moved from Retroid Pocket Duo to AYN Odin 3 Portal: reset WirePlumber's saved sound state" <<<"$ERR" \
  && ok "Duo -> Odin 3 Portal: reset, and logged" || bad "Duo -> Portal: $ERR"
wp; board "${POCKETMAX[@]}"; mkdir -p "${RECORD%/*}"; record "${RP5[@]}"; run
[ "$RC" = 0 ] && [ ! -e "$WP" ] && ! grep -q "clearing" <<<"$ERR" \
  && ok "another model with the same SoC and GPU: reset too, caches kept" || bad "same SoC: $ERR"
wp; board "${RP5[@]}"; record "${RP5[@]}"; run
[ -e "$WP/default-profile" ] && ok "the same model with a record: kept" || bad "same model with record: $ERR"

# =================================================================================================
CASE="the unit"
grep -qx 'User=player' "$UNIT" && ok "runs as player, never as root in player's home" || bad "not User=player"
grep -qx 'ExecStart=/usr/lib/retroforge/board-caches' "$UNIT" && ok "runs board-caches" || bad "ExecStart"
grep -qx 'Type=oneshot' "$UNIT" && ok "a oneshot the session waits for" || bad "not Type=oneshot"
grep -Eq '^After=.*\bhome\.mount\b' "$UNIT" && ok "after /home is mounted" || bad "not After=home.mount"
grep -Eq '^Before=.*\bretroforge-session\.service\b' "$UNIT" && grep -Eq '^Before=.*\buser@1000\.service\b' "$UNIT" \
  && ok "before the session and player's user manager" || bad "not Before= the session and user@1000"
grep -qx 'Wants=retroforge-board-caches.service' "$SESSION_UNIT" && grep -qx 'After=retroforge-board-caches.service' "$SESSION_UNIT" \
  && ok "the session pulls it in and waits for it (Wants=, After=)" || bad "the session does not pull it in"
! grep -Eq '^(Requires|BindsTo|Requisite)=.*retroforge-board-caches' "$SESSION_UNIT" \
  && ok "and only Wants= it: a failure never stops the session" || bad "the session Requires= it"

echo
echo "board-caches: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
