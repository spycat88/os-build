#!/usr/bin/env bash
# Offline test of what device-env REPORTS: run the shipped script against the shipped profiles
# with a faked devicetree model, and check the values userspace will eval.
#
#   tests/test-device-env.sh
#
# Focus: the second-panel block (RETROFORGE_SECONDARY_*) of dual-screen boards. gamescope drives that
# connector as its second output (--secondary-output) and routes its digitizer there
# (--secondary-touch-device, matched on the input device name). A wrong value here is a dark
# bottom panel or touches landing on the wrong screen, and nothing on the device would say why.
# Run via `make test`.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEVENV="$ROOT/rootfs/overlay/usr/lib/retroforge/device-env"
DEVICES="$ROOT/rootfs/overlay/usr/lib/retroforge/devices"
DTS="$ROOT/kernel/dts/qcom"

PASS=0; FAIL=0; CASE=""
ok()  { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }

SECONDARY=(RETROFORGE_SECONDARY_CONNECTOR RETROFORGE_SECONDARY_TOUCHSCREEN)

# What device-env reports for one model string, evaluated the way consumers do.
report() { (RETROFORGE_MODEL="$1" RETROFORGE_DEVICE_DIR="$DEVICES" bash "$DEVENV"); }
value()  { (eval "$(report "$1")"; eval "printf '%s' \"\${$2-<unset>}\""); }

# =================================================================================================
CASE="AYN Thor Lite"
m="AYN Thor Lite"
[ "$(value "$m" RETROFORGE_PRIMARY_CONNECTOR)" = DSI-1 ] && ok "primary stays DSI-1 (the 1080x1920 panel)" \
  || bad "primary is '$(value "$m" RETROFORGE_PRIMARY_CONNECTOR)', not DSI-1"
[ "$(value "$m" RETROFORGE_SECONDARY_CONNECTOR)" = DSI-2 ] && ok "second panel is DSI-2" \
  || bad "RETROFORGE_SECONDARY_CONNECTOR is '$(value "$m" RETROFORGE_SECONDARY_CONNECTOR)', not DSI-2"
[ "$(value "$m" RETROFORGE_SECONDARY_TOUCHSCREEN)" = bottom_touchscreen ] \
  && ok "bottom digitizer is the input device bottom_touchscreen" \
  || bad "RETROFORGE_SECONDARY_TOUCHSCREEN is '$(value "$m" RETROFORGE_SECONDARY_TOUCHSCREEN)'"

# =================================================================================================
# The SM8550 Thor has its panels the other way round: top on mdss_dsi1 (DSI-2), bottom on mdss_dsi0.
CASE="AYN Thor"
m="AYN Thor"
[ "$(value "$m" RETROFORGE_PRIMARY_CONNECTOR)" = DSI-2 ] && ok "primary stays DSI-2 (the 1080x1920 panel)" \
  || bad "primary is '$(value "$m" RETROFORGE_PRIMARY_CONNECTOR)', not DSI-2"
[ "$(value "$m" RETROFORGE_SECONDARY_CONNECTOR)" = DSI-1 ] && ok "second panel is DSI-1" \
  || bad "RETROFORGE_SECONDARY_CONNECTOR is '$(value "$m" RETROFORGE_SECONDARY_CONNECTOR)', not DSI-1"
[ "$(value "$m" RETROFORGE_SECONDARY_TOUCHSCREEN)" = bottom_touchscreen ] \
  && ok "bottom digitizer is the input device bottom_touchscreen" \
  || bad "RETROFORGE_SECONDARY_TOUCHSCREEN is '$(value "$m" RETROFORGE_SECONDARY_TOUCHSCREEN)'"

# =================================================================================================
CASE="single-panel boards"
for m in "AYANEO Pocket ACE" "KONKR Pocket FIT" "some board nobody knows"; do
  out="$(report "$m")"
  for v in "${SECONDARY[@]}"; do
    grep -qx "$v=''" <<<"$out" && ok "$m: $v is emitted, empty" \
      || bad "$m: $v is not emitted empty ($(grep "^$v=" <<<"$out" || echo missing))"
  done
done

# =================================================================================================
# Every profile that declares a second panel declares the whole block, on a different connector,
# and its touchscreen name is a `label` in that board's DTS: kernel patch 0705 makes edt-ft5x06
# name the input device after that label, and gamescope matches the name.
CASE="second-panel profiles"
n=0
for conf in "$DEVICES"/*.conf; do
  [ "$(basename "$conf")" = defaults.conf ] && continue
  name="$(sed -n "s/^RETROFORGE_DEVICE_NAME=//p" "$conf" | tr -d "'\"")"
  out="$(report "$name")"
  get() { sed -n "s/^$1=//p" <<<"$out" | tr -d "'"; }
  [ -n "$(get RETROFORGE_SECONDARY_CONNECTOR)" ] || continue
  n=$((n+1)); id="$(basename "$conf" .conf)"
  missing=""
  for v in "${SECONDARY[@]}"; do [ -n "$(get "$v")" ] || missing="$missing $v"; done
  [ -z "$missing" ] && ok "$id declares the whole second-panel block" || bad "$id is missing:$missing"
  [ "$(get RETROFORGE_SECONDARY_CONNECTOR)" != "$(get RETROFORGE_PRIMARY_CONNECTOR)" ] \
    && ok "$id: second panel is not the primary connector" \
    || bad "$id: RETROFORGE_SECONDARY_CONNECTOR equals the primary ($(get RETROFORGE_PRIMARY_CONNECTOR))"
  ts="$(get RETROFORGE_SECONDARY_TOUCHSCREEN)"
  dts="$(grep -l "model = \"$name\";" "$DTS"/*.dts 2>/dev/null | head -1)"
  if [ -z "$dts" ]; then
    bad "$id: no DTS declares model \"$name\""
  elif grep -q "label = \"$ts\";" "$dts"; then
    ok "$id: $ts is a touchscreen label in $(basename "$dts")"
  else
    bad "$id: '$ts' is not a label in $(basename "$dts") -- gamescope would never match it"
  fi
done
[ "$n" -ge 1 ] && ok "$n board(s) declare a second panel" || bad "no board declares a second panel"

# =================================================================================================
CASE="GPU chip id (RETROFORGE_GPU_CHIP_ID)"
# The id mesa's vram-report-limit layer matches, as Turnip reports it: the GPU node's compatible, hex
# on A7xx, core/major/minor.patch on the older Adreno. Read live from the devicetree.
DT=$(mktemp -d); trap 'rm -rf "$DT"' EXIT
chip() {  # chip <parent dir|-> <compatible...>  -> what device-env reports
  rm -rf "$DT"/*; local parent=$1; shift
  if [ "$parent" != - ]; then mkdir -p "$DT/$parent/gpu@3d00000"; printf '%s\0' "$@" > "$DT/$parent/gpu@3d00000/compatible"; fi
  (eval "$(RETROFORGE_MODEL="AYN Thor" RETROFORGE_DEVICE_DIR="$DEVICES" RETROFORGE_DEVICE_TREE="$DT" bash "$DEVENV")"
   printf '%s' "$RETROFORGE_GPU_CHIP_ID")
}
for row in "soc@0 qcom,adreno-43051401 0x5143:0x43051401" "soc@0 qcom,adreno-43050a01 0x5143:0x43050a01" \
           "soc@0 qcom,adreno-650.2 0x5143:0x06050002" "soc@0 qcom,adreno-610.0 0x5143:0x06010000" \
           "soc qcom,adreno-650.2 0x5143:0x06050002" "soc@0 qcom,adreno-gmu-wrapper -" "- - -"; do
  read -r parent compat want <<<"$row"; [ "$want" = - ] && want=""
  got=$(chip "$parent" "$compat" qcom,adreno)
  [ "$got" = "$want" ] && ok "$parent/$compat -> '${want:-none}'" || bad "$parent/$compat -> '$got', want '${want:-none}'"
done
# The four SoCs we ship, from the DTS the kernel builds: each board's GPU node must yield an id.
for soc in sm6115 sm8250 sm8550 sm8650; do
  f=$(find "$ROOT/work" -path "*/arch/arm64/boot/dts/qcom/$soc.dtsi" 2>/dev/null | head -1)
  [ -n "$f" ] || { ok "skipped: no unpacked kernel tree with $soc.dtsi"; continue; }
  c=$(grep -o 'qcom,adreno-[0-9a-f.]*"' "$f" | head -1 | tr -d '"')
  got=$(chip soc@0 "$c" qcom,adreno)
  [ -n "$got" ] && ok "$soc ($c) -> $got" || bad "$soc's compatible '$c' yields no chip id"
done

# =================================================================================================
# Wi-Fi power save (issue #27). The SM4450 boards' WLAN firmware (inside wpss.mbn) keeps dozing between
# beacons whatever power save is set to (the same under Anbernic's Android); with power save on, too,
# pings to the RG55G1 took 129 ms on average, 582 ms at worst, against 70 / 205 ms with it off.
# Those boards ask for it off; the rest keep NetworkManager's default. wifi-powersave turns the
# answer into a NetworkManager drop-in under /run, before NetworkManager reads its config.
CASE="wifi power save"
WPS="$ROOT/rootfs/overlay/usr/lib/retroforge/wifi-powersave"
for m in "Anbernic RG 47G1" "Anbernic RG 55G1" "Retroid Pocket Classic" "Retroid Pocket Classic Rev Q" "Retroid Pocket Classic 6" \
         "Retroid Pocket Classic 6 Rev Q"; do
  [ "$(value "$m" RETROFORGE_WIFI_POWERSAVE)" = off ] && ok "$m: off" \
    || bad "$m: RETROFORGE_WIFI_POWERSAVE is '$(value "$m" RETROFORGE_WIFI_POWERSAVE)', not off"
done
[ "$(value "MANGMI Air X MQ66" RETROFORGE_WIFI_POWERSAVE)" = "" ] && ok "another board: unset (NetworkManager's default)" \
  || bad "MANGMI Air X MQ66: RETROFORGE_WIFI_POWERSAVE is '$(value "MANGMI Air X MQ66" RETROFORGE_WIFI_POWERSAVE)'"
NMD=$(mktemp -d); trap 'rm -rf "$NMD"' EXIT
run_wps() { RETROFORGE_MODEL="$1" RETROFORGE_DEVICE_DIR="$DEVICES" RETROFORGE_DEVICE_ENV="$DEVENV" \
            RETROFORGE_NM_CONF_DIR="$NMD" bash "$WPS"; }
if [ ! -f "$WPS" ]; then
  bad "no $WPS"
else
  run_wps "Anbernic RG 55G1"
  grep -qx 'wifi.powersave=2' "$NMD/50-retroforge-wifi-powersave.conf" 2>/dev/null \
    && grep -qx '\[connection\]' "$NMD/50-retroforge-wifi-powersave.conf" \
    && ok "RG55G1: the drop-in sets wifi.powersave=2 (disable) under [connection]" \
    || bad "RG55G1: no drop-in with wifi.powersave=2: $(cat "$NMD"/* 2>&1)"
  run_wps "MANGMI Air X MQ66"
  [ ! -e "$NMD/50-retroforge-wifi-powersave.conf" ] && ok "another board: no drop-in (a stale one is removed)" \
    || bad "the drop-in is still there for a board that does not ask for it"
fi

# =================================================================================================
# OLED panels: retroforge-session turns gamescope's pixel shift on for them (gamescope 0061) and the
# screensaver defaults to Power off. From each board's published specs: an LCD missed here only
# loses pixel shift, an OLED missed keeps its static pictures where they burn.
CASE="OLED panels"
for m in "Retroid Pocket 5" "Retroid Pocket 5 Visionox" "Retroid Pocket 6" "Retroid Pocket 6 TOP-DPAD" \
         "Retroid Pocket Classic" "Retroid Pocket Classic Rev Q" "Retroid Pocket Classic 6" \
         "Retroid Pocket Classic 6 Rev Q" "Retroid Pocket Flip2" "Retroid Pocket Flip2 Visionox" \
         "Retroid Pocket Mini" "Retroid Pocket Mini V2" "Retroid Pocket Nova" "Retroid Pocket Duo" "AYN Thor" "AYN Thor Lite" \
         "AYN Odin 2 Portal" "AYN Odin 2 Portal Visionox" "AYN Odin 3" "AYN Odin 3 Portal" "AYANEO Pocket DS" "AYANEO Pocket DMG" "AYANEO Pocket EVO" \
         "MANGMI Pocket Max"; do
  [ "$(value "$m" RETROFORGE_PANEL_OLED)" = 1 ] && ok "$m: OLED" || bad "$m: RETROFORGE_PANEL_OLED is '$(value "$m" RETROFORGE_PANEL_OLED)'"
done
for m in "Anbernic RG 47G1" "Anbernic RG 55G1" "Anbernic RG DDS" "AYANEO Pocket ACE" "AYANEO Pocket S 1K" "AYANEO Pocket S 2K" "AYANEO Pocket S Mini" "AYANEO Pocket S2" \
         "AYN Odin 2" "AYN Odin 2 Mini" "KONKR Pocket FIT" "KONKR Pocket FIT Elite" "MANGMI Air X MQ65" \
         "MANGMI Air X MQ66" "MANGMI Air X MQ66B" "MANGMI Air Y" "MANGMI Air Y Pro" "AYANEO Pocket MICRO 2" \
         "Retroid Pocket Duo Lite" "Retroid Pocket Duo Lite Plus" \
         "some board nobody knows"; do
  [ "$(value "$m" RETROFORGE_PANEL_OLED)" = 0 ] && ok "$m: not OLED" || bad "$m: RETROFORGE_PANEL_OLED is '$(value "$m" RETROFORGE_PANEL_OLED)'"
done
for m in "AYN Thor" "AYN Thor Lite"; do
  [ "$(value "$m" RETROFORGE_SECONDARY_PANEL_OLED)" = 1 ] && ok "$m: the second panel is OLED too" \
    || bad "$m: RETROFORGE_SECONDARY_PANEL_OLED is '$(value "$m" RETROFORGE_SECONDARY_PANEL_OLED)'"
done
[ "$(value "AYANEO Pocket DS" RETROFORGE_SECONDARY_PANEL_OLED)" = 0 ] && ok "AYANEO Pocket DS: the bottom IPS panel is not" \
  || bad "AYANEO Pocket DS: RETROFORGE_SECONDARY_PANEL_OLED is not 0"
[ "$(value "Anbernic RG DDS" RETROFORGE_PANEL_OVERDRIVE)" = 0.8 ] && ok "Anbernic RG DDS: overdrive offered at 0.8" || bad "Anbernic RG DDS: RETROFORGE_PANEL_OVERDRIVE is not 0.8"
[ "$(value "Anbernic RG DDS" RETROFORGE_SECONDARY_PANEL_OVERDRIVE)" = 0.8 ] && ok "Anbernic RG DDS: overdrive offered on the bottom panel" || bad "Anbernic RG DDS: RETROFORGE_SECONDARY_PANEL_OVERDRIVE is not 0.8"
[ "$(value "Anbernic RG 55G1" RETROFORGE_PANEL_OVERDRIVE)" = 0 ] && ok "another LCD: overdrive not offered" || bad "Anbernic RG 55G1: RETROFORGE_PANEL_OVERDRIVE is not 0"
for conf in "$DEVICES"/*.conf; do
  grep -qx 'RETROFORGE_SECONDARY_PANEL_OLED=1' "$conf" || continue
  grep -q '^RETROFORGE_SECONDARY_CONNECTOR=.' "$conf" && ok "$(basename "$conf" .conf): an OLED second panel it drives" \
    || bad "$(basename "$conf" .conf): RETROFORGE_SECONDARY_PANEL_OLED=1 with no RETROFORGE_SECONDARY_CONNECTOR"
done

# =================================================================================================
# Printed face-button letters (docs/face-button-labels.md, from product photos): the plugin's button
# prompts follow them. A board missed here shows the other letter set on its prompts.
CASE="face-button labels"
for m in "Anbernic RG 47G1" "Anbernic RG 55G1" "Anbernic RG DDS" "AYANEO Pocket ACE" "AYANEO Pocket DMG" "AYANEO Pocket MICRO 2" "AYANEO Pocket S Mini" \
         "AYN Odin 2" "AYN Odin 3" "AYN Odin M0" "AYN Odin M2" "AYN Thor" "AYN Thor Lite" "MANGMI Air X MQ65" \
         "MANGMI Air X MQ66" \
         "MANGMI Air X MQ66B" "MANGMI Air Y" "MANGMI Air Y Pro" "Retroid Pocket 5" "Retroid Pocket 5 Visionox" \
         "Retroid Pocket 6" "Retroid Pocket 6 TOP-DPAD" "Retroid Pocket Classic" "Retroid Pocket Classic Rev Q" \
         "Retroid Pocket Duo" "Retroid Pocket Duo Lite" "Retroid Pocket Duo Lite Plus" "Retroid Pocket Flip2" \
         "Retroid Pocket Flip2 Visionox" \
         "Retroid Pocket Mini" "Retroid Pocket Mini V2" "Retroid Pocket Nova"; do
  [ "$(value "$m" RETROFORGE_FACE_LABELS)" = nintendo ] && ok "$m: Nintendo-printed" \
    || bad "$m: RETROFORGE_FACE_LABELS is '$(value "$m" RETROFORGE_FACE_LABELS)'"
done
for m in "AYANEO Pocket DS" "AYANEO Pocket EVO" "AYANEO Pocket S 1K" "AYANEO Pocket S 2K" "AYANEO Pocket S2" \
         "AYN Odin 2 Mini" "AYN Odin 2 Portal" "AYN Odin 2 Portal Visionox" "AYN Odin 3 Portal" "KONKR Pocket FIT" \
         "KONKR Pocket FIT Elite" "MANGMI Pocket Max" "Retroid Pocket Classic 6" "Retroid Pocket Classic 6 Rev Q" \
         "some board nobody knows"; do
  [ "$(value "$m" RETROFORGE_FACE_LABELS)" = xbox ] && ok "$m: Xbox-printed (or no ABXY)" \
    || bad "$m: RETROFORGE_FACE_LABELS is '$(value "$m" RETROFORGE_FACE_LABELS)'"
done

# The menu buttons as printed (RETROFORGE_BUTTON_ICONS): known slots, icons the plugin has, and only on boards.
CASE="button icons"
icons_dir="$ROOT/apps/ogui-retroforge-plugin/plugin/buttons"; wrong=""; boards=0
while IFS= read -r m; do
  v="$(value "$m" RETROFORGE_BUTTON_ICONS)"
  [ -n "$v" ] && boards=$((boards+1))
  for pair in $v; do
    case "${pair%%=*}" in guide|quickaccess|keyboard|start|select) ;; *) wrong="$wrong $m:$pair" ;; esac
    [ -f "$icons_dir/${pair#*=}.svg" ] || wrong="$wrong $m:$pair"
  done
done < <(sed -n 's/^ *"\([^"]*\)") *profile=[a-z0-9-][a-z0-9-]* ;;$/\1/p' "$DEVENV")
[ -z "$wrong" ] && [ "$boards" -ge 38 ] && ok "$boards boards name icons the plugin has" || bad "$boards boards;$wrong"
[ "$(value "Anbernic RG DDS" RETROFORGE_BUTTON_ICONS)" = "guide=dev_r quickaccess=home start=dev_st select=dev_se" ] \
  && ok "RG DDS: R is the main menu, the house the quick bar" || bad "RG DDS: '$(value "Anbernic RG DDS" RETROFORGE_BUTTON_ICONS)'"
[ "$(value "KONKR Pocket FIT Elite" RETROFORGE_BUTTON_ICONS)" = "guide=dev_quad quickaccess=dev_screen_arrow keyboard=dev_equals start=dev_menu_lines select=dev_windows" ] \
  && ok "Pocket FIT Elite: the four squares are the main menu, the screen with an arrow the quick bar" \
  || bad "Pocket FIT Elite: '$(value "KONKR Pocket FIT Elite" RETROFORGE_BUTTON_ICONS)'"
RG47_KEYS="$(awk '/event_code:/{c=$2} /button: (Guide|QuickAccess)/{printf "%s=%s ", $2, c}' "$ROOT/rootfs/overlay/etc/inputplumber/capability_maps.d/sm4450-rg47g1_keys.yaml")"
[ "$RG47_KEYS" = "Guide=KEY_BACK QuickAccess=KEY_F10 " ] \
  && ok "RG 47G1: the middle Home/Back key is the main menu" || bad "RG 47G1 menu keys: '$RG47_KEYS'"
[ -z "$(value "some board nobody knows" RETROFORGE_BUTTON_ICONS)" ] && ok "an unknown board keeps the plain icons" || bad "an unknown board has icons"

# =================================================================================================
# Automatic GPU ceiling (powerstation 0005 through powerstation-start): every SM8250 board shares the
# sm8250.dtsi GPU table (kernel 1120/1122, up to 905 MHz) and runs it automatically only up to 800.
# Every model device-env knows is checked, by the SoC its profile names, so a new SM8250 board
# without the line fails here.
CASE="automatic GPU ceiling"
n8250=0
while IFS= read -r m; do
  soc="$(value "$m" RETROFORGE_SOC_CLASS)"; cap="$(value "$m" RETROFORGE_GPU_AUTO_MAX_MHZ)"
  if [ "$soc" = SM8250 ]; then
    n8250=$((n8250+1))
    [ "$cap" = 800 ] && ok "$m: automatic GPU clock tops out at 800 MHz" \
      || bad "$m (SM8250): RETROFORGE_GPU_AUTO_MAX_MHZ is '$cap', not 800"
  else
    [ -z "$cap" ] && ok "$m ($soc): no automatic GPU ceiling" \
      || bad "$m ($soc): RETROFORGE_GPU_AUTO_MAX_MHZ is '$cap'"
  fi
done < <(sed -n 's/^ *"\([^"]*\)") *profile=[a-z0-9-][a-z0-9-]* ;;$/\1/p' "$DEVENV")
[ "$n8250" -ge 10 ] && ok "$n8250 SM8250 models checked" || bad "only $n8250 SM8250 models found in device-env"
grep -qx "RETROFORGE_GPU_AUTO_MAX_MHZ=''" <<<"$(report "some board nobody knows")" \
  && ok "an unknown board reports it, empty" || bad "an unknown board does not report RETROFORGE_GPU_AUTO_MAX_MHZ empty"


# =================================================================================================
CASE="controller configs"
# etc/inputplumber: a wrong name or id there fails silently (the pad or a button is just missing). Each
# config is for a board we build, no board has two, and each source's map and gpio-keys/pad name exist.
out="$(python3 - "$ROOT" <<'PYIP'
import glob, os, re, sys
root = sys.argv[1]; ip = root + "/rootfs/overlay/etc/inputplumber/"
read = lambda f: re.sub(r"(?m)^\s*#.*$", "", open(f).read())
UPSTREAM = {"rsinput1", "dinput_generic", "aya9"}  # maps InputPlumber ships that our configs use
bad = []
dts = "".join(open(f).read() for f in glob.glob(root + "/kernel/dts/qcom/*.dts*"))
patches = "".join(open(f, errors="replace").read() for f in glob.glob(root + "/kernel/patches/*.patch"))
boards = set(re.findall(r'(?m)^\tmodel = "([^"]+)"', dts)) | set(re.findall(r'"([a-z0-9]+,[a-z0-9-]+)"', dts))
maps, used, seen = {}, set(), {}
for f in glob.glob(ip + "capability_maps.d/*.yaml"):
    id = re.search(r"(?m)^id: (\S+)", read(f)).group(1)
    if id in maps or id in UPSTREAM: bad.append(f"map id {id} twice")
    maps[id] = f
for f in sorted(glob.glob(ip + "devices.d/50-*.yaml")):
    t = read(f); name = os.path.basename(f)
    head, sources = t.split("source_devices:")
    for value in re.findall(r"value: (.+)", head):
        value = value.strip()
        if value not in boards: bad.append(f"{name}: no board {value}")
        if value in seen: bad.append(f"{name}: {value} is in {seen[value]} too")
        seen[value] = name
    for id in re.findall(r"capability_map_id: (\S+)", sources):
        used.add(id)
        if id not in maps and id not in UPSTREAM: bad.append(f"{name}: no map {id}")
    for source in re.findall(r"evdev:\s*\n\s+name: ([^\n]+)", sources):
        source = source.strip().strip('"')
        if source in ("AYANEO Controller", "AYANEO DEVICE", "adc-joystick", "pwm-vibrator", "pm8xxx_vib_ffmemless", "aw86927-haptics"):
            continue  # a USB pad's own name, or a mainline driver's
        if f'"{source}"' not in dts and source + " {" not in dts and f'"{source}"' not in patches:
            bad.append(f"{name}: nothing is called {source}")
bad += [f"map {id} is not used" for id in maps if id not in used]
print("\n".join(bad))
PYIP
)"
[ -z "$out" ] && ok "every config, map and input device name fits the boards we build" || bad "$out"

echo
echo "test-device-env.sh: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
