#!/usr/bin/env bash
# Offline test for the RetroForge OpenGamepadUI plugin's packaging (plan Phase 4).
#
#   tests/test-plugin.sh
#
# WHY THIS EXISTS. OGUI loads a plugin with no feedback when it is subtly wrong, and none of it
# shows until a card fails to appear on a device:
#
#   - a zip without plugins/<id>/plugin.json, or a plugin.json missing one of the fields
#     PluginLoader requires, is skipped with a warning nobody sees;
#   - a min-api-version OGUI's API (2.0.0 in v0.46.1) is not feature-compatible with: skipped;
#   - an entrypoint that is not in the zip: "Unable to load plugin";
#   - a script that overrides _init() replaces its base class's constructor: Library._init is what
#     registers a library on ready, so the ROM library silently never loaded (HW, 2026-10-04).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/apps/ogui-retroforge-plugin/plugin"
BUILD="$ROOT/apps/ogui-retroforge-plugin/build.sh"
OGUI_API="2.0.0"   # PluginLoader.PLUGIN_API_VERSION in the pinned OGUI (packages/opengamepadui)

PASS=0; FAIL=0; CASE=""
ok()  { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }

[ -f "$SRC/plugin.json" ] && [ -x "$BUILD" ] || { echo "missing plugin sources or build.sh" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 1; }
T="$(mktemp -d)" && [ -d "$T" ] || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

# =================================================================================================
CASE="plugin.json"
meta() { python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print(m.get(sys.argv[2], ""))' "$SRC/plugin.json" "$1"; }
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$SRC/plugin.json" 2>/dev/null \
  && ok "is valid JSON" || bad "does not parse"
for field in plugin.id plugin.name plugin.version plugin.min-api-version entrypoint; do
  [ -n "$(meta "$field")" ] && ok "has $field (PluginLoader requires it)" || bad "lacks $field: OGUI skips the plugin"
done
[ "$(meta plugin.id)" = retroforge ] && ok "id is retroforge (the zip must be retroforge.zip)" || bad "id is '$(meta plugin.id)'"
[[ $(meta plugin.version) =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && ok "version is semver (upgrades compare it)" || bad "version '$(meta plugin.version)' is not x.y.z"
# SemanticVersion.is_feature_compatible: same major, and min-api minor/patch not above OGUI's.
api="$(meta plugin.min-api-version)"
python3 - "$api" "$OGUI_API" <<'PY' && ok "min-api-version $api works with OGUI's API $OGUI_API" || bad "min-api-version $api is not compatible with OGUI's API $OGUI_API"
import sys
want, have = ([int(x) for x in v.split(".")] for v in sys.argv[1:3])
sys.exit(0 if want[0] == have[0] and want[1:] <= have[1:] else 1)
PY
[ -f "$SRC/$(meta entrypoint)" ] && ok "entrypoint $(meta entrypoint) exists" || bad "entrypoint $(meta entrypoint) is not in plugin/"

# =================================================================================================
CASE="scripts"
for gd in "$SRC"/*.gd; do
  name="$(basename "$gd")"
  head -1 "$gd" | grep -Eq '^extends ' && ok "$name starts with extends" || bad "$name has no extends line"
  grep -Eq '^func _init\(' "$gd" \
    && bad "$name overrides _init(): it replaces the base constructor (Library._init registers the library)" \
    || ok "$name does not override _init()"
done
grep -q '^extends Plugin$' "$SRC/$(meta entrypoint)" && ok "the entrypoint extends Plugin" || bad "the entrypoint does not extend Plugin"
# OGUI is a release export: a component's method called before it is in the tree (its @onready
# children still null) segfaults OGUI instead of erroring. scraper_settings.gd filled its dropdown
# before add_child and OGUI crashed at every start (ACE, 2026-10-17).
python3 - "$SRC/scraper_settings.gd" <<'PY2' && ok "scraper_settings.gd fills its dropdown only once it is in the tree" || bad "scraper_settings.gd calls the dropdown before add_child: OGUI segfaults"
import sys
s = open(sys.argv[1]).read()
add, fill = s.find("box.add_child(node)"), s.find("_region.clear()")
sys.exit(0 if 0 <= add < fill and s.find("_region.add_item") > add else 1)
PY2
# The same crash rule for the Updates section: the channel dropdown is filled after add_child.
python3 - "$SRC/retroforge_os.gd" <<'PY2' && ok "retroforge_os.gd fills its dropdown only once it is in the tree" || bad "retroforge_os.gd calls the dropdown before add_child: OGUI segfaults"
import sys
s = open(sys.argv[1]).read()
add, fill = s.find("box.add_child(node)"), s.find("_channel.item_selected.connect(_on_channel_selected)\n\t_load_state()")
sys.exit(0 if 0 <= add < fill and s.find("await _fill_channels()") > s.find("func _load_state()") > 0
         and s.find("_channel.clear()") > 0 and s.find("_channel.add_item") > 0 else 1)
PY2
# And for the Time zone dropdown, filled at the first visit of its page.
python3 - "$SRC/time_zone_settings.gd" <<'PY2' && ok "time_zone_settings.gd touches its dropdown's items only outside attach" || bad "time_zone_settings.gd fills the dropdown in attach: OGUI segfaults before it is in the tree"
import sys
s = open(sys.argv[1]).read()
attach = s[s.find("func attach("):s.find("func detach(")]
sys.exit(0 if "box.add_child(_row)" in attach and not any(c in attach for c in ("_row.clear", "_row.add_item", "_row.select")) else 1)
PY2
grep -q 'load(plugin_base.path_join("time_zone_settings.gd"))' "$SRC/plugin.gd" && grep -q '_time_zone.detach()' "$SRC/plugin.gd" \
  && ok "plugin.gd attaches and detaches the Time zone row" || bad "plugin.gd does not load time_zone_settings.gd"
# The Screensaver rows: the same crash rule, both dropdowns filled after both are in the tree.
python3 - "$SRC/screensaver.gd" <<'PY2' && ok "screensaver.gd fills its dropdowns only once they are in the tree" || bad "screensaver.gd calls a dropdown before add_child: OGUI segfaults"
import sys
s = open(sys.argv[1]).read()
attach = s[s.find("func attach("):s.find("func detach(")]
adds = [attach.find("box.add_child(_minutes_row)"), attach.find("box.add_child(_style_row)")]
first = min(attach.find(c) for c in ("_minutes_row.clear()", "_style_row.clear()", "_show_rows()"))
sys.exit(0 if min(adds) >= 0 and max(adds) < first else 1)
PY2
grep -q 'load(plugin_base.path_join("screensaver.gd")).new().setup(get_tree(), plugin_base)' "$SRC/plugin.gd" && grep -q '_screensaver.detach()' "$SRC/plugin.gd" \
  && ok "plugin.gd sets up and detaches the screensaver" || bad "plugin.gd does not load screensaver.gd"
# Settings > Controllers > Lighting (led_settings.gd): the same crash rule (every component in the
# tree before it is touched), the brightness listened to only once the slider's range is set (else
# building the page writes one), after Calibration (the swatches' FocusGroup is the page's bottom
# neighbour: the section must be its last rows), and gone from Quick bar > Hardware.
python3 - "$SRC/led_settings.gd" "$SRC/plugin.gd" "$SRC/hardware_card.gd" <<'PY2' && ok "led_settings.gd: Lighting on Settings > Controllers, after Calibration, built in the tree first" || bad "led_settings.gd touches a component before add_child, listens to the slider before its range, is not attached after Calibration, or the LED controls are still on Quick bar > Hardware"
import sys
leds, plugin, card = (open(p).read() for p in sys.argv[1:4])
attach = leds[leds.find("func attach("):leds.find("func _swatch(")]
def after_add(var, *props):
    add = attach.find("_add(%s)" % var)
    return add >= 0 and all(add < attach.find("%s.%s" % (var, p)) for p in props)
# Toggle and Slider read `text` only in _ready (no setter): set after add_child, it never shows.
def before_add(var, *props):
    add = attach.find("_add(%s)" % var)
    return add >= 0 and all(0 <= attach.find("%s.%s" % (var, p)) < add for p in props)
ok = (after_add("label", "text") and after_add("_groups_row", "title", "description", "text")
      and before_add("_toggle", "text") and before_add("_slider", "text")
      and after_add("_slider", "min_value", "max_value", "step")
      and attach.find("_slider.step") < attach.find("_slider.value_changed.connect")
      and '_page_group.set("focus_neighbor_bottom", _swatch_group if on else null)' in leds
      and 0 < plugin.find("_gamepad.attach()") < plugin.find("_leds.attach()") and "_leds.detach()" in plugin
      and "power_client" not in card and '"leds"' not in card)
sys.exit(0 if ok else 1)
PY2
# Settings > Display > Refresh rate and Panel calibration (panel_settings.gd): the row's text set
# before it enters the tree (card_button_setting reads it only in _ready), attached right after
# display_settings.gd's rows and before settings_layout.gd builds the Screensaver section before
# Effects (so the rows end Screen), and gone from Quick bar > Hardware.
python3 - "$SRC/panel_settings.gd" "$SRC/plugin.gd" "$SRC/hardware_card.gd" <<'PY2' && ok "panel_settings.gd: Refresh rate and Panel calibration at the end of Display > Screen, text set before the tree" || bad "panel_settings.gd sets the row's text after add_child, is attached after the Screensaver section, or the panel rows are still on Quick bar > Hardware"
import sys
rows, plugin, card = (open(p).read() for p in sys.argv[1:4])
attach = rows[rows.find("func attach("):rows.find("func _add(")]
add = attach.find("_add(box, _calibrate_row, effects)")
ok = (0 <= attach.find('_calibrate_row.text = "Panel calibration"') < add
      and 0 <= attach.find("_calibrate_row.separator_visible = false") < add
      and 0 < plugin.find("\t_apply_render_mode()") < plugin.find("_layout.arrange_display()")
      and 0 < plugin.find("func _apply_render_mode(") < plugin.find("_display.attach()") < plugin.find("_panel.attach()")
      and "_panel.detach()" in plugin and "panel_client" not in card and '"panel"' not in card)
sys.exit(0 if ok else 1)
PY2
# Asking OGUI for art fetches what is missing (ScreenScraper quota): the screensaver asks only for a
# game whose art local_art found on the device, for both layouts it shows.
python3 - "$SRC/screensaver_screen.gd" <<'PY2' && ok "screensaver_screen.gd asks OGUI only for art already on the device" || bad "screensaver_screen.gd may ask OGUI for art that is not on the device (a fetch)"
import sys
s = open(sys.argv[1]).read()
nxt = s[s.find("func _next_item("):s.find("func _advance(")]
adv = s[s.find("func _advance("):s.find("func _drop_front(")]
logo_check = adv.find('local_art(item, BoxArtProvider.LAYOUT.LOGO) != ""')
ok = ('local_art(item, BoxArtProvider.LAYOUT.BANNER) != ""' in nxt
      and s.count("get_boxart(") == 2 and adv.count("get_boxart(") == 2
      and 0 <= logo_check < adv.find("get_boxart(item, BoxArtProvider.LAYOUT.LOGO)"))
sys.exit(0 if ok else 1)
PY2

# retroforge-launch's missing-file status names every choice of a system_requires "any" (the Mega CD
# BIOS of any region): the message must take them all, not only exactly one path.
grep -q 'if words.size() < 3:' "$SRC/library_roms.gd" && grep -q 'for file_path in words.slice(2):' "$SRC/library_roms.gd" \
  && grep -q '"one of " + ", ".join(files)' "$SRC/library_roms.gd" \
  && ok "library_roms.gd names every file a missing-file status lists" \
  || bad "library_roms.gd reads only one missing-file path (system_requires lists choices)"
# missing-files (gui_requires: DSperate's Open needs the DS BIOS and firmware dumps) lists files that
# are ALL needed: the message names them as a list ("a, b and c"), not as choices.
grep -q '"missing-files":' "$SRC/library_roms.gd" && grep -q 'needs %s and %s' "$SRC/library_roms.gd" \
  && ok "library_roms.gd turns a missing-files status into one message naming every file" \
  || bad "library_roms.gd has no missing-files message (gui_requires)"
# A launch enters the in-game state at once; the 50 ms idle pace waits until OGUI's loading screen is down,
# or its spinner gets ~20 uneven frames a second.
grep -q 'IDLE_SLEEP_IN_GAME_USEC if in_game and not loading else IDLE_SLEEP_MENU_USEC' "$SRC/plugin.gd" \
  && grep -q 'find_child("GameLoading", true, false)' "$SRC/plugin.gd" \
  && ok "plugin.gd keeps the menu pace while OGUI's loading screen shows" || bad "plugin.gd paces the loading screen as a game"
# The menus untouched for QUIET_AFTER_SECS slow to IDLE_SLEEP_QUIET_USEC (30 passes a second; 60 cost ~115 ms of
# CPU a second on the idle Air X, 2026-12-04), never in game or while loading; any input brings 60 back.
python3 - "$SRC/plugin.gd" <<'PYQ' && ok "plugin.gd slows the untouched menus to 30 passes a second, and input brings 60 back" \
  || bad "plugin.gd has no quiet pace, or it applies in game or while loading, or input does not end it"
import sys
s = open(sys.argv[1]).read()
assert "const IDLE_SLEEP_QUIET_USEC := 33333" in s and "const QUIET_AFTER_SECS := 5.0" in s
pace = s[s.index("func _set_idle_pacing("):s.index("func _input(")]
assert "if _quiet and not in_game and not loading:" in pace and "usec = IDLE_SLEEP_QUIET_USEC" in pace
boost = s[s.index("func _boost() -> void:"):]
assert "_quiet_timer.start()" in boost and "_quiet = false" in boost and "_set_idle_pacing(_in_game)" in boost
setup = s[s.index("func _setup_input_boost()"):s.index("func _watch_input_plumber(")]
assert "_quiet_timer.wait_time = QUIET_AFTER_SECS" in setup and "_quiet = true" in setup
PYQ
# OGUI's loading screen (patch 0055) shows the icon of the emulator a launch runs in when the game has no
# art: a game's from launch.conf, an emulator's Open (apps_page.gd: `--gui <id>`) by its id.
grep -q '^func get_launcher_icon(item: LibraryLaunchItem) -> String:' "$SRC/library_roms.gd" \
  && grep -q 'item.args\[0\] == "--gui"' "$SRC/library_roms.gd" && grep -q 'emulator = emulator_of(item)' "$SRC/library_roms.gd" \
  && ok "library_roms.gd gives the loading screen the emulator's icon, for a game and for Open" \
  || bad "library_roms.gd has no get_launcher_icon for a game and an emulator's Open"

# A Revert row runs its own args: a RetroArch core's carries --core=<core>, which a hardcoded
# ["rollback", id] would drop (and revert RetroArch itself instead).
grep -q '_rollback.bind(id, name_text, args, row)' "$SRC/apps_page.gd" \
  && grep -q 'var cmd := Command.create(EMU_TOOL, args)' "$SRC/apps_page.gd" \
  && ! grep -q 'Command.create(EMU_TOOL, \["rollback", id\])' "$SRC/apps_page.gd" \
  && ok "apps_page.gd reverts with the row's own args (a core's --core=)" \
  || bad "apps_page.gd reverts with a fixed [rollback, id]: a core's Revert would revert RetroArch"

# The RetroAchievements password goes to retroforge-cheevos on stdin (the runner's second argument),
# never in its argv, and the field is emptied after every attempt.
grep -q '_login.start(\["login", user\], password)' "$SRC/cheevos_settings.gd" \
  && ! grep -qE 'OS.execute\(TOOL, \[[^]]*password' "$SRC/cheevos_settings.gd" \
  && grep -q '_password.text = ""' "$SRC/cheevos_settings.gd" \
  && ok "cheevos_settings.gd hands the password over on stdin only, then clears it" \
  || bad "cheevos_settings.gd: the password must go on stdin (start(args, password)) and be cleared"
grep -q 'load(plugin_base.path_join("cheevos_settings.gd"))' "$SRC/plugin.gd" && grep -q '_cheevos.detach()' "$SRC/plugin.gd" \
  && ok "plugin.gd attaches and detaches the RetroAchievements section" || bad "plugin.gd does not load cheevos_settings.gd"

# Settings > Network > VPN (tailscale_settings.gd). `tailscale up` refuses a run that does not repeat
# every non-default setting, so each run must pass the netfilter mode the first one set; the sign-in
# QR code comes from `up --json` (a PNG data URL), and our dialog copy must stay out of the group
# OGUI looks its own dialog up by.
grep -q 'load(plugin_base.path_join("tailscale_settings.gd"))' "$SRC/plugin.gd" && grep -q '_tailscale.detach()' "$SRC/plugin.gd" \
  && ok "plugin.gd attaches and detaches the Tailscale section" || bad "plugin.gd does not load tailscale_settings.gd"
grep -q 'const UP_FLAGS := \["--netfilter-mode=off"\]' "$SRC/tailscale_settings.gd" \
  && grep -q 'args.append_array(PackedStringArray(UP_FLAGS))' "$SRC/tailscale_settings.gd" \
  && grep -q '"up", "--json"' "$SRC/tailscale_settings.gd" \
  && ok "tailscale_settings.gd runs up --json with the same netfilter mode every time" \
  || bad "tailscale_settings.gd: every tailscale up must pass --json and UP_FLAGS"
grep -q 'if line == "{":' "$SRC/tailscale_settings.gd" && grep -A1 'if line == "{":' "$SRC/tailscale_settings.gd" | grep -q 'buffer = ""' \
  && ok "tailscale up's warning lines before a JSON object are dropped, not parsed with it" \
  || bad "tailscale_settings.gd must restart its buffer at each '{' line: the netfilter warning hid the sign-in URL"
grep -q '_dialog.remove_from_group(group)' "$SRC/tailscale_settings.gd" \
  && ok "the Tailscale sign-in dialog leaves OGUI's dialog group" || bad "the Tailscale sign-in dialog stays in group dialog"
grep -q '^ExecStartPost=-/usr/bin/tailscale set --operator=player$' "$ROOT/rootfs/overlay/usr/lib/systemd/system/tailscaled.service.d/retroforge.conf" \
  && ok "tailscaled makes player its operator (the switch runs the CLI as the session user)" \
  || bad "tailscaled.service.d does not set --operator=player: the switch would be refused"
# Off by default: nothing may start tailscaled at boot (no preset, no enable link); the switch
# starts and stops it through polkit, and that rule grants exactly start/stop of this one unit.
ts_enabled=0
grep -rqsE '^enable[[:space:]]+tailscaled' "$ROOT/rootfs/overlay/usr/lib/systemd/system-preset" && ts_enabled=1
[ -n "$(find "$ROOT/rootfs/overlay" -path '*.wants/tailscaled.service' 2>/dev/null)" ] && ts_enabled=1
[ "$ts_enabled" = 0 ] && ok "tailscaled is not enabled at boot (no preset, no .wants link)" \
  || bad "something enables tailscaled at boot: Tailscale must stay off until the player turns it on"
grep -q 'settings.get_value(SECTION, KEY, false)' "$SRC/tailscale_settings.gd" \
  && ok "the Tailscale switch defaults to off" || bad "tailscale_settings.gd: the stored choice must default to off"
TS_RULE="$ROOT/rootfs/overlay/usr/share/polkit-1/rules.d/50-retroforge-tailscale.rules"
if [ ! -f "$TS_RULE" ]; then
  bad "missing: ${TS_RULE#"$ROOT"/}"
elif ! command -v node >/dev/null; then
  printf '  skip %s -- no node to evaluate %s\n' "$CASE" "${TS_RULE#"$ROOT"/}"
else
  verdicts="$(node - "$TS_RULE" <<'JS'
const fs = require("fs");
let rule;
global.polkit = { Result: { YES: "yes", NO: "no" }, addRule: f => { rule = f; } };
eval(fs.readFileSync(process.argv[2], "utf8"));
const ask = (id, unit, verb, active = true, wheel = true, local = true) =>
  rule({ id, lookup: k => ({ unit, verb })[k] }, { active, local, isInGroup: g => g === "wheel" && wheel }) || "pass";
const M = "org.freedesktop.systemd1.manage-units", U = "tailscaled.service";
console.log([
  ask(M, U, "start"), ask(M, U, "stop"), ask(M, U, "restart"), ask(M, "sshd.service", "start"),
  ask(M, U, "start", false), ask(M, U, "start", true, false), ask(M, U, "start", true, true, false),
  ask("org.freedesktop.systemd1.manage-unit-files", U, "enable"),
].join(" "));
JS
)"
  [ "$verdicts" = "yes yes pass pass pass pass pass pass" ] \
    && ok "polkit grants start/stop of tailscaled to the active local wheel session, nothing else" \
    || bad "50-retroforge-tailscale.rules verdicts: $verdicts"
fi

# Developer tools: off until the switch starts retroforge-devtools.target, the same shape as Tailscale.
# Dev images only: the units live in rootfs/devpack (rootfs/lib-assemble-devpack.sh), not the overlay.
DT_UNITS="$ROOT/rootfs/devpack"
[ -z "$(find "$ROOT/rootfs/overlay" \( -name 'retroforge-devtools*' -o -name 'retroforge-traced*' \
         -o -name 'retroforge-pps-producer*' -o -name '50-retroforge-devtools.rules' -o -name 'retroforge-trace' \
         -o -path '*/retroforge/perfetto' \) 2>/dev/null)" ] \
  && ok "the release overlay carries no developer-tools unit, rule or script" \
  || bad "a developer-tools file is in rootfs/overlay: release images would carry it"
grep -q 'if not available():' "$SRC/devtools_setting.gd" && grep -q 'if available() and enabled():' "$SRC/devtools_setting.gd" \
  && grep -q 'unit_path := "/usr/lib/systemd/system/" + UNIT' "$SRC/devtools_setting.gd" \
  && ok "no switch, and nothing started, where the target is not installed (release images)" \
  || bad "devtools_setting.gd shows the switch or starts the target on an image without the target"
dt_enabled=0
grep -qs '^\[Install\]' "$DT_UNITS/retroforge-devtools.target" && dt_enabled=1
grep -rqsE '^enable[[:space:]]+retroforge-(devtools|traced|pps-producer)' "$ROOT/rootfs/overlay/usr/lib/systemd/system-preset" && dt_enabled=1
[ -n "$(find "$ROOT/rootfs/overlay" -path '*.wants/retroforge-devtools*' -o -path '*.wants/retroforge-traced*' -o -path '*.wants/retroforge-pps-producer*' 2>/dev/null)" ] && dt_enabled=1
[ "$dt_enabled" = 0 ] && ok "nothing starts retroforge-devtools.target at boot" \
  || bad "something enables the developer tools at boot: they must stay off until the player turns them on"
dt_partof=1
for u in retroforge-devtools-pack retroforge-devtools-access retroforge-traced retroforge-traced-probes retroforge-pps-producer; do
  grep -q "Wants=.*$u.service" "$DT_UNITS/retroforge-devtools.target" || dt_partof=0
  grep -qx 'PartOf=retroforge-devtools.target' "$DT_UNITS/$u.service" || dt_partof=0
done
[ "$dt_partof" = 1 ] && ok "the target wants each developer-tools unit and each stops with it (PartOf)" \
  || bad "a developer-tools unit is not wanted by, or not PartOf, retroforge-devtools.target"
grep -q 'settings.get_value(SECTION, KEY, false)' "$SRC/devtools_setting.gd" \
  && grep -q 'devtools_setting.gd' "$SRC/plugin.gd" \
  && ok "plugin.gd adds the Developer tools switch, off by default" \
  || bad "devtools_setting.gd: not wired in plugin.gd, or the stored choice does not default to off"
DT_RULE="$ROOT/rootfs/devpack/50-retroforge-devtools.rules"
if [ ! -f "$DT_RULE" ]; then
  bad "missing: ${DT_RULE#"$ROOT"/}"
elif ! command -v node >/dev/null; then
  printf '  skip %s -- no node to evaluate %s\n' "$CASE" "${DT_RULE#"$ROOT"/}"
else
  verdicts="$(node - "$DT_RULE" <<'JS'
const fs = require("fs");
let rule;
global.polkit = { Result: { YES: "yes", NO: "no" }, addRule: f => { rule = f; } };
eval(fs.readFileSync(process.argv[2], "utf8"));
const ask = (id, unit, verb, active = true, wheel = true, local = true) =>
  rule({ id, lookup: k => ({ unit, verb })[k] }, { active, local, isInGroup: g => g === "wheel" && wheel }) || "pass";
const M = "org.freedesktop.systemd1.manage-units", U = "retroforge-devtools.target";
console.log([
  ask(M, U, "start"), ask(M, U, "stop"), ask(M, U, "restart"), ask(M, "retroforge-traced.service", "start"),
  ask(M, U, "start", false), ask(M, U, "start", true, false), ask(M, U, "start", true, true, false),
  ask("org.freedesktop.systemd1.manage-unit-files", U, "enable"),
].join(" "));
JS
)"
  [ "$verdicts" = "yes yes pass pass pass pass pass pass" ] \
    && ok "polkit grants start/stop of retroforge-devtools.target to the active local wheel session, nothing else" \
    || bad "50-retroforge-devtools.rules verdicts: $verdicts"
fi

# Play Together (.claude/plans/play-together.plan.md): what Nova-Deck's panel checks asserted, on our page.
PT="$SRC/playtogether_page.gd"
grep -q 'func _remove_guest' "$PT" && grep -A2 'func _remove_guest' "$PT" | grep -q '_confirm(' \
  && ok "Play Together: removing a guest asks first" || bad "playtogether_page.gd removes a guest without asking"
grep -A2 'func _forget' "$PT" | grep -q '_confirm(' \
  && ok "Play Together: forgetting a host asks first" || bad "playtogether_page.gd forgets a host without asking"
grep -A4 'func _on_host_toggled' "$PT" | grep -q 'streaming' && grep -q 'Stop hosting?' "$PT" \
  && ok "Play Together: turning hosting off while someone plays asks first" || bad "hosting can be turned off under a guest without a question"
grep -q '"Device at %s" % address' "$PT" && ! grep -qE 'asking(\.get\("name"|\["name"\])' "$PT" \
  && ok "Play Together: a guest who asks is shown by address, never by the name their device sends" \
  || bad "playtogether_page.gd shows the name a guest's device sent (every Moonlight sends the same one)"
grep -q 'menus included' "$PT" && grep -q 'run programs' "$PT" && grep -q 'Anyone on this network can ask to join' "$PT" \
  && ok "Play Together: the page says guests reach the menus and can run programs, and who can ask" \
  || bad "playtogether_page.gd understates what a guest can do"
grep -A3 'func _poll' "$PT" | grep -q 'if _polling' && ! grep -q 'Timer.new' "$PT" \
  && ok "Play Together: one state read at a time, no free-running timer" || bad "Play Together polls can overlap"
grep -A8 'func show_emulator' "$PT" | grep -q '_search()' \
  && ok "Play Together: the join page searches when it opens" || bad "the join page waits for the player to search"
grep -q 'set_block_signals(true)' "$PT" \
  && ok "Play Together: showing the host's state never acts on it" || bad "setting the switch from the state would start or stop hosting"
# A host that removed this guest is still in this guest's list, and joining it again is the only way
# back (Nova-Deck keeps the button too): a joined host's Join row stays enabled.
! grep -A6 'for host in _found:' "$PT" | grep -q 'disabled = joined' \
  && ok "Play Together: a host already joined can be joined again (after the host removed this guest)" \
  || bad "playtogether_page.gd disables Join on a joined host, so a removed guest cannot pair again"
grep -q 'item.args = PackedStringArray(\["--gui", APP\])' "$SRC/library_playstation.gd" \
  && grep -q 'const APP := "chiaki-ng"' "$SRC/library_playstation.gd" \
  && grep -q 'return FileAccess.file_exists(emulators.path_join(APP).path_join("current"))' "$SRC/library_playstation.gd" \
  && ok "PlayStation: one card while chiaki-ng is installed, running its UI (retroforge-launch --gui chiaki-ng)" \
  || bad "library_playstation.gd: one card, \`retroforge-launch --gui chiaki-ng\`, while ~/emulators/chiaki-ng/current exists"
grep -q 'LibraryRoms.LaunchFailure.new()' "$SRC/library_playstation.gd" \
  && ok "PlayStation: the card's launch failure is a popup (not-installed...)" || bad "the PlayStation card has no launch failure popup"
! grep -q 'PLAYSTATION_TAB' "$SRC/plugin.gd" && grep -q 'item.tags = PackedStringArray(\["retroforge", "app"\])' "$SRC/library_playstation.gd" \
  && grep -q 'library_manager.load_library(PLAYSTATION_LIBRARY_ID)' "$SRC/plugin.gd" \
  && ok "PlayStation: no tab of its own, the card is an app (Installed and Apps tabs, not All Games), listed again when chiaki-ng is installed or removed" \
  || bad "PlayStation: the card must not get its own tab (no PLAYSTATION_TAB), be tagged retroforge + app, and be relisted"
# The Apps tab (user request 2026-12-07): Moonlight, TV Commander and PlayStation Remote Play, on the
# Apps and Installed tabs, not All Games. OGUI 0091 leaves a game whose launch items are all tagged
# "app" out of All Games only; the plugin tags the image's two desktop apps as OGUI lists them and
# fills the tab from the tag, refilled when the desktop library or the PlayStation card is listed again.
O="$ROOT/packages/opengamepadui/patches/0091-library-apps-stay-off-all-games.patch"
grep -q ' 0091-library-apps-stay-off-all-games.patch' "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+	var available := library_manager.get_library_items(\[_without_cloud, _without_apps, library_manager.sort_by_name\])$' "$O" \
  && grep -q '^+			if app and not cloud:$' "$O" \
  && ! grep -A4 'filter_installed,' "$O" | grep -q '_without_apps' \
  && ok "OGUI 0091: an app-tagged game stays off All Games and keeps its Installed card" \
  || bad "OGUI 0091 must keep app-tagged games off All Games only (Installed keeps them: user, 2026-12-07)"
for desktop in com.moonlight_stream.Moonlight tv-commander; do
  grep -q "\"/usr/share/applications/$desktop.desktop\"," "$SRC/plugin.gd" || bad "Apps tab: $desktop.desktop is not one of APP_DESKTOP_FILES"
  [ -f "$ROOT/rootfs/overlay/usr/share/retroforge/desktop-art/$desktop/portrait.png" ] || bad "Apps tab: $desktop has no art in the image"
done
grep -q 'library_manager.library_launch_item_added.connect(_tag_app)' "$SRC/plugin.gd" \
  && grep -q '			_tag_app(shortcut)' "$SRC/plugin.gd" \
  && grep -q 'if APP_TAG in launch.tags:' "$SRC/plugin.gd" \
  && grep -A2 'if library_id == DESKTOP_LIBRARY_ID:' "$SRC/plugin.gd" | grep -q '_refresh_system(APPS_TAB)' \
  && grep -B1 -A1 '_chiaki_rescanning = false' "$SRC/plugin.gd" | grep -q '_refresh_system(APPS_TAB)' \
  && grep -q 'return "Apps"' "$SRC/plugin.gd" \
  && ok "Apps tab: the image's desktop apps tagged app as OGUI lists them (and those listed before the plugin), the tab filled from the tag, refilled on each desktop or PlayStation listing" \
  || bad "Apps tab: _tag_app is not connected or not run on the items already listed, or the tab is not filled from APP_TAG, or not refilled"
for f in portrait landscape hero logo; do
  [ -f "$ROOT/rootfs/overlay/usr/share/retroforge/stores/art/playstation-remoteplay/$f.png" ] || bad "PlayStation art: no $f.png in the image"
done
grep -q 'stores/art/playstation-remoteplay"' "$SRC/boxart_retroforge.gd" && ok "PlayStation: its card shows the image's art (4 layouts)" || bad "boxart_retroforge.gd does not read the PlayStation art"
grep -q 'PackedStringArray(\["join", "stream", str(host\["uuid"\])\])' "$SRC/library_playtogether.gd" \
  && ok "Play Together: a tile streams its host by id" || bad "library_playtogether.gd: a tile must run \`playtogether join stream <id>\`"
grep -A2 'func _add_playtogether_screen' "$SRC/plugin.gd" | grep -q 'cli.available()' \
  && ok "Play Together: no menu entry without the CLI in the image" || bad "plugin.gd adds Play Together without its CLI"
grep -A3 'func _on_visibility_changed' "$PT" | grep -q 'pair.cancel()' \
  && ok "Play Together: leaving the screen ends a join in progress" || bad "a PIN window outlives the screen"
grep -q 'OS.execute("kill", \["-TERM", str(_pid)\])' "$SRC/playtogether_pair.gd" \
  && ok "Play Together: Cancel ends the pairing CLI (SIGTERM, which stops Moonlight)" || bad "playtogether_pair.gd cannot cancel a join"
! grep -qE 'RichTextLabel|bbcode' "$PT" "$SRC/playtogether_pair.gd" "$SRC/library_playtogether.gd" \
  && ok "Play Together: names from the LAN are shown as plain text (no BBCode)" || bad "a LAN host's name reaches a BBCode label"

# OGUI never calls ready() on our OS platform (it knows no `retroforge` OS): plugin.gd must, and
# only where OGUI detected none.
grep -q 'if platform.os or not platform.os_info or platform.os_info.id != "retroforge":' "$SRC/plugin.gd" \
  && grep -q '_os.ready(get_tree().root)' "$SRC/plugin.gd" \
  && ok "plugin.gd installs the RetroForge OS platform only over none, and calls its ready()" \
  || bad "plugin.gd does not install retroforge_os.gd as platform.os (or would replace OGUI's)"
grep -q '^extends OSPlatform$' "$SRC/retroforge_os.gd" && ok "retroforge_os.gd extends OSPlatform" || bad "retroforge_os.gd does not extend OSPlatform"

# BoxArtManager refuses a provider whose provider_id is empty when it becomes ready.
grep -q 'load(plugin_base.path_join("boxart_retroforge.gd"))' "$SRC/plugin.gd" && grep -q 'add_boxart(art)' "$SRC/plugin.gd" \
  && grep -q '^	provider_id = "retroforge"$' "$SRC/boxart_retroforge.gd" \
  && ok "the art provider is added, with an id (BoxArtManager refuses an empty one)" || bad "boxart_retroforge.gd is not added by plugin.gd, or has no provider_id"
# The desktop apps' tile art (image/desktop-art/<app>.sh): one PNG per OGUI layout, at OGUI's sizes,
# the logo with alpha, in the folder named after the .desktop file the package installs (art_paths.gd
# desktop_art finds it by that name).
while read -r _app _pkg; do
python3 - "$ROOT" "$_pkg" <<'PY2' && ok "$_app's art: four PNGs at OGUI's sizes, under its .desktop file's name" || bad "$_app's art is missing, the wrong size, or not under the name of the .desktop file $_pkg installs"
import os, re, struct, sys
root, pkg = sys.argv[1], sys.argv[2]
m = re.search(r'/usr/share/applications/([\w.-]+)\.desktop', open(os.path.join(root, "packages", pkg, "PKGBUILD")).read())
art = os.path.join(root, "rootfs/overlay/usr/share/retroforge/desktop-art", m.group(1) if m else "-")
want = {"portrait": (600, 900), "landscape": (920, 430), "hero": (1920, 620), "logo": (1660, 320)}
def ihdr(path):  # (width, height, colour type) of a PNG, else None
    try:
        with open(path, "rb") as f:
            head = f.read(26)
    except OSError:
        return None
    return struct.unpack(">II", head[16:24]) + (head[25],) if head[:8] == b"\x89PNG\r\n\x1a\n" else None
got = {k: ihdr(os.path.join(art, k + ".png")) for k in want}
ok = m and all(got[k] and got[k][:2] == v for k, v in want.items()) and got["logo"][2] == 6
sys.exit(0 if ok else 1)
PY2
done <<'APPS'
Moonlight moonlight-qt
tv-commander tv-commander
APPS
# A download's progress poll outlives the page's rows (the player leaves Emulators and comes back):
# it finds the row by emulator id on every tick. Bound to a row, every tick errored on the freed
# row and the shown progress froze, and an install looked stuck (HW, Pocket FIT, 2026-10-19).
grep -q '_show_progress_file.bind(str(emu.get("progress")), id)' "$SRC/apps_page.gd" \
  && grep -q '_show_progress.bind(part, int(emu.get("size", 0)), id)' "$SRC/apps_page.gd" \
  && ! grep -qE '_show_progress(_file)?\.bind\(.*, row\)' "$SRC/apps_page.gd" \
  && ok "the download progress poll finds its row by emulator id, not a row the page may have freed" \
  || bad "apps_page.gd binds a row to its progress poll: it freezes once the page rebuilds its rows"
# The store sign-in's window (.claude/plans/store-signin-window.plan.md, D3): Chromium opens on OGUI's
# game display and is adopted as one of OGUI's running apps, so OGUI focuses it as a game. Its windows
# were orphans behind OGUI otherwise (black screen, Pocket FIT 2026-10-29). OGUI's own is_running()
# (OS.is_process_running) only knows Godot's children and its kill() (Reaper) spares the pid it is
# given: signin_app.gd overrides both.
grep -q 'args.append_array(\["--display", display\])' "$SRC/store_settings.gd" \
  && grep -q '_window.adopt(int(data.get("pid", 0)), _on_cancel.bind(store))' "$SRC/store_settings.gd" \
  && [ "$(grep -c '_window.release()' "$SRC/store_settings.gd")" -ge 3 ] \
  && ok "store_settings.gd opens the sign-in on the game display, adopts its window and releases it" \
  || bad "store_settings.gd does not pass --display, adopt the window on open, or release it on closed/finish/detach"
grep -q 'launch_manager._add_running(app)' "$SRC/signin_window.gd" && grep -q 'state_machine.push_state(in_game_state)' "$SRC/signin_window.gd" \
  && grep -q 'xwayland.set_app_id(window, app.app_id)' "$SRC/signin_window.gd" \
  && ok "signin_window.gd makes Chromium a running app, in the in-game state, its windows carrying the app id" \
  || bad "signin_window.gd does not register Chromium with OGUI as a running app"
grep -q '^extends RunningApp$' "$SRC/signin_app.gd" && grep -q '^func is_running() -> bool:$' "$SRC/signin_app.gd" \
  && grep -q '^func kill(_sig: Reaper.SIG = Reaper.SIG.TERM) -> void:$' "$SRC/signin_app.gd" \
  && ok "signin_app.gd overrides RunningApp's is_running() and kill() with their signatures" \
  || bad "signin_app.gd does not override is_running()/kill() as RunningApp declares them"
# OGUI's Main menu frees a running-game card only on app_killed, which its own stop emits after the
# state: release() must too, or every sign-in left a "RetroForge store sign-in" card behind.
python3 - "$SRC/signin_window.gd" <<'PY2' && ok "release() stops the app as OGUI does: STOPPED, then app_killed" || bad "signin_window.gd release() does not emit app_killed after STOPPED: a stale running-game card stays"
import sys
s = open(sys.argv[1]).read()
body = s[s.index("func release()"):]
st, kill = body.find("app.state = RunningApp.STATE.STOPPED"), body.find("app.app_killed.emit()")
sys.exit(0 if 0 <= st < kill else 1)
PY2
grep -q 'if not launch_manager.get_running().is_empty():' "$SRC/store_settings.gd" \
  && ok "Sign in waits for no game to run (the window takes its place; nothing gives it focus back)" \
  || bad "store_settings.gd signs in over a running game"
# Nothing tells OGUI that a web page's text field has the focus: the helper's `typing` events do, and
# the keyboard comes up as Guide+X brings it up over a game (on the popup stack), only when no other
# popup is up, and goes with the field unless the player opened it; never left behind. It types into a
# hidden field of ours (GODOT context), not the window (X11: no InputPlumber keyboard found after a
# fresh boot, Air X 2026-11-01); each edit, and Enter, goes to the helper on its stdin (say).
grep -q '_window.typing(bool(data.get("on", false)), s\["runner"\].say)' "$SRC/store_settings.gd" \
  && python3 - "$SRC/signin_window.gd" <<'PY2' \
  && ok "a page's text field taking the focus opens OGUI's keyboard, typing through the helper; losing it closes ours" \
  || bad "the sign-in's typing events do not open/close OGUI's keyboard into the helper, or leave it up after"
import sys
s = open(sys.argv[1]).read()
body = s[s.index("func typing(on: bool, say: Callable)"):s.index("func _close_osk()")]
rel = s[s.index("func release()"):]
sys.exit(0 if all(x in body for x in ("if on and popup_state_machine.current_state() == null:",
                                      "popup_state_machine.push_state(osk_state)", "state_machine.push_state(popup_state)",
                                      "KeyboardContext.new(KeyboardContext.TYPE.GODOT, _field)", "osk.open(context)",
                                      "context.submitted.connect(_on_submitted)", "elif not on and _osk_ours:",
                                      '"type": "text", "delete": _sent.length() - same, "insert": now.substr(same)',
                                      '"type": "key", "key": "Enter"', "_field.focus_mode = Control.FOCUS_NONE"))
         and "TYPE.X11" not in body
         and "if popup_state_machine.current_state() == osk_state:" in s and "if _osk_ours:" in rel
         and "_field.queue_free()" in rel else 1)
PY2
# OGUI's keyboard hands gamescope's input focus to OGUI's window only for an X11 context; ours is GODOT,
# so without this touches went to Chromium, the field blurred and the keyboard closed (issue #34).
python3 - "$SRC/signin_window.gd" <<'PY2' \
  && ok "the sign-in's keyboard takes the touches (OGUI's window gets gamescope's input focus, 2)" \
  || bad "signin_window.gd opens its GODOT keyboard without giving OGUI's window the touches: a tap closes it"
import sys
s = open(sys.argv[1]).read()
body = s[s.index("func typing(on: bool, say: Callable)"):s.index("func _open_field()")]
take = s[s.index("func _osk_takes_touch()"):]
sys.exit(0 if body.index("osk.open(context)") < body.index("_osk_takes_touch()")
         and "gamescope.get_xwayland(gamescope.XWAYLAND_TYPE_OGUI)" in take
         and "get_windows_for_pid(OS.get_process_id())" in take
         and "set_input_focus(windows[0], 2)" in take else 1)
PY2
# A store refusing the stored refresh token (revoked, expired) signs it out and is exit 3, like never
# having signed in: the library reads the helper's stderr so the player is told to sign in again.
grep -q 'out.append(OS.execute(tool, args, output, true))' "$SRC/library_store.gd" \
  && grep -q '"sign in again" in line' "$SRC/library_store.gd" \
  && ok "a store that ended the sign-in says so when its library loads" \
  || bad "library_store.gd does not tell the player a store ended the sign-in (an empty library, silently)"
# A listing that FAILED (exit 1: two loads at once at startup raced, Pocket FIT 2026-11-02; the Air X
# during an install) is not an empty library: _drop_stale removed every card of the store, and the
# Installed tab emptied until the next load (issue #32). Only exit 3 (signed out, or the sign-in
# refused) empties it; a failure keeps the cards there are.
python3 - "$SRC/library_store.gd" <<'PY2' \
  && ok "a failed store listing keeps the store's cards; only signed out (exit 3) empties the library" \
  || bad "library_store.gd drops every card of a store when its listing fails (issue #32)"
import sys
s = open(sys.argv[1]).read()
get = s[s.index("func get_library_launch_items()"):s.index("func _games()")]
games = s[s.index("func _games()"):s.index("func _drop_stale(")]
sys.exit(0 if "if games == null:" in get and get.index("if games == null:") < get.index("_drop_stale(items)")
         and "return null" in games and "return []" in games else 1)
PY2
python3 - "$SRC/library_steam.gd" <<'PY2' \
  && ok "a failed Steam listing keeps the Steam cards" \
  || bad "library_steam.gd drops every Steam card when steam-library fails"
import sys
s = open(sys.argv[1]).read()
get = s[s.index("func get_library_launch_items()"):s.index("func _games()")]
games = s[s.index("func _games()"):s.index("func _drop_stale(")]
sys.exit(0 if "if games == null:" in get and get.index("if games == null:") < get.index("_drop_stale(items)")
         and "return null" in games else 1)
PY2
# The runners read a tool's pipes for as long as it runs (an install: minutes). On WorkerThreadPool
# that held both of its low-priority threads (30% of 8), and every card's art load (shared_art.gd)
# waited behind them: all tabs showed empty cards until the install ended (issue #32). They run on
# threads of their own.
for f in store_runner.gd psn_runner.gd scrape_runner.gd; do
  if ! grep -q "WorkerThreadPool" "$SRC/$f" && grep -q "_thread = Thread.new()" "$SRC/$f" \
     && grep -q "_thread.wait_to_finish()" "$SRC/$f" && grep -q "err_thread.wait_to_finish()" "$SRC/$f"; then
    ok "$f reads its tool on threads of its own, not the shared pool"
  else
    bad "$f holds WorkerThreadPool threads for its tool's whole run: art loads starve (issue #32)"
  fi
done
! grep -qiE 'qr|phone' "$SRC/store_settings.gd" && ok "no QR code or phone left on the Stores page (plan D4)" \
  || bad "store_settings.gd still mentions the QR/phone sign-in"
# Steam's download ends with the client updated and closed: nothing said the next step is opening it,
# where Steam's own sign-in (QR) comes up.
grep -q 'elif code == 0 and emu.get("kind") == "steam" and before == null:' "$SRC/apps_page.gd" \
  && grep -q 'Open it from Main menu > Steam to sign in' "$SRC/apps_page.gd" \
  && ok "Steam's first download says to open it from Main menu > Steam to sign in" \
  || bad "Steam's first download ends without saying where to sign in"
# OGUI's desktop library lists the shortcut Steam writes for each game it installs, on the same card
# as our entry: launched through it Steam came up in its desktop mode, and Home showed the game twice,
# once without its cover (HW, Pocket FIT, 2026-10-21). The plugin drops those entries as they arrive,
# deferred (LibraryManager is emitting), and sweeps the ones that came before it.
grep -q 'library_manager.library_launch_item_added.connect(_drop_steam_shortcut)' "$SRC/plugin.gd" \
  && grep -q 'library_manager.remove_library_launch_item.call_deferred(DESKTOP_LIBRARY_ID, item.name)' "$SRC/plugin.gd" \
  && grep -q 'const DESKTOP_LIBRARY_ID := "desktop"' "$SRC/plugin.gd" \
  && ok "Steam's desktop shortcuts leave the library as they arrive (deferred): one entry per Steam game, ours" \
  || bad "plugin.gd does not drop the desktop library's Steam shortcuts"
# The installed Steam games' library id is spelled in three files: a mismatch leaves the Steam tab
# empty (plugin.gd) or its cards without art (boxart_retroforge.gd).
[ "$(grep -ho '"retroforge-steam"' "$SRC/library_steam.gd" "$SRC/plugin.gd" "$SRC/boxart_retroforge.gd" | wc -l)" -eq 3 ] \
  && grep -q 'add_library(steam)' "$SRC/plugin.gd" \
  && ok "the Steam games' library is added, under the id the tab and the art provider look for" \
  || bad "library_steam.gd is not added, or its id differs between library_steam.gd, plugin.gd and boxart_retroforge.gd"
# Starting Steam games without the client (retroforge-steam-direct) is /usr/bin/steam's choice at each
# launch, so a game's launch item stays `steam ... steam://rungameid/<appid>` (OGUI's Steam handling
# keys on that argument) and the setting applies from the next launch without a rescan. Its toggle
# is attached and detached like the other Steam toggles, after keep-running, with no separator of its
# own (bfd3f38: the rows there draw none).
# Steam's own install returns to OGUI once Steam has queued the download (/usr/bin/steam): the
# install's card follows it while the client runs, instead of failing when that launch ends (Dispatch,
# MANGMI Air X, 2026-11-25).
grep -q 'if verb == "install" and SteamApps.client_running() and (not state.is_empty() or not launched and waited < MANIFEST_WAIT):' "$SRC/library_steam.gd" \
  && ok "an install Steam has queued is followed after Steam's UI closes, while the client runs" \
  || bad "library_steam.gd fails an install once Steam's UI closes, though the client has it downloading"
# An Install is Steam's own in the background first (nothing of Steam's shown), Steam's UI only when
# Steam has to ask: steam-install-app --quiet, before the steam launch.
python3 - "$SRC/library_steam.gd" <<'PY3' \
  && ok "an Install runs steam-install-app --quiet before any Steam launch, and follows it without one when Steam queued it" \
  || bad "library_steam.gd opens Steam's UI for every install, or follows a background install as a launch"
import re, sys
src = open(sys.argv[1]).read()
body = src[src.index("func _through_steam("):src.index("func _quiet_install(")]
quiet, launch = body.index("_quiet_install(appid)"), body.index("launch_manager.launch(steam)")
assert quiet < launch
assert "return await _follow(item, verb, appid, pid, base, false)" in body[quiet:launch]
assert 'OS.execute(INSTALL_APP, ["--quiet", str(appid)])' in src
PY3

grep -q '^	item.command = "steam"$' "$SRC/library_steam.gd" && grep -q '^	item.args = SteamApps.launch_args(game\["appid"\])$' "$SRC/library_steam.gd" \
  && ok "a Steam game launches through /usr/bin/steam, which decides whether the client starts" \
  || bad "library_steam.gd no longer launches games through steam: the start-without-Steam setting would be bypassed"
grep -q 'load(plugin_base.path_join("steam_direct.gd")).new().setup(get_tree())' "$SRC/plugin.gd" \
  && grep -q '_direct.detach()' "$SRC/plugin.gd" && grep -q '^const TOOL := "/usr/bin/retroforge-steam-direct"$' "$SRC/steam_direct.gd" \
  && ok "the start-without-Steam toggle is attached and detached, and runs retroforge-steam-direct" \
  || bad "plugin.gd does not attach steam_direct.gd, or it runs another command"
python3 - "$SRC/steam_direct.gd" <<'PY2' && ok "steam_direct.gd turns its separator off before add_child, after the keep-running toggle" || bad "steam_direct.gd draws its own separator, or is not placed after the keep-running toggle"
import sys
s = open(sys.argv[1]).read()
sep, add = s.find("_toggle.separator_visible = false"), s.find("box.add_child(_toggle)")
sys.exit(0 if 0 <= sep < add and s.find('["RetroForgeSteamKeep", ') > 0 else 1)
PY2
# A Steam game's compatibility tool is Steam's own setting (its Properties > Compatibility): the row
# takes its tools from retroforge-steam-direct and makes the choice through it (`set tool`), first of a
# Steam game's rows and never on a store game's page, and says why nothing changed while Steam runs a
# game (exit 3) instead of "could not save".
python3 - "$SRC/game_settings_page.gd" <<'PY4' \
  && ok "Game settings has a Steam game's Compatibility tool row, filled from and saved through retroforge-steam-direct" \
  || bad "game_settings_page.gd has no Compatibility tool row for Steam games, or it is not first, or a refusal reads as a failed save"
import sys
s = open(sys.argv[1]).read()
assert s.index('_tool = _game_dropdown("Compatibility tool", TOOL_ABOUT, "tool")') < s.index('_tso = _game_dropdown("FEX TSO"')
steam = s[s.index("func _fill_steam("):s.index("func _fill_store(")]
store = s[s.index("func _fill_store("):s.index("func _fill_api(")]
assert "_fill_tool(data)" in steam and "_fill_tool(" not in store
fill = s[s.index("func _fill_tool("):s.index("func _fill_steam(")]
assert 'data.get("tool", {})' in fill and '_fill_row(_tool, "tool", items, mine, str(tool.get("other", "")))' in fill
assert "for row in [_build, _tool, _dxvk, _tso, " in s and "_focus_group.current_focus = _store_row if _store_row.visible else _build if _build.visible else _tool if _tool.visible else _tso" in s
choice = s[s.index("func _on_game_choice("):s.index("## The game's emulator options")]
assert 'args.append_array(["set", key, str(values[index])])' in choice and "if code == 3" in choice
PY4
# A game with both builds has a Build row first: a GOG game's (from `store gog game`, the installed one
# selected) and a Steam game's (`tool.builds`/`tool.build`: the tool that runs the build). Only the Build
# row swaps builds (user, 2026-12-01: "changing compat tool shouldn't switch windows/linux game builds"):
# the Compatibility tool row offers Default and the tools of the build the game runs. A Build change asks
# first (OGUI's dialog; a Steam game only when installed); cancelled, the row goes back; saved, a GOG one
# installs again through OGUI's InstallManager, a Steam one refills the rows.
python3 - "$SRC/game_settings_page.gd" <<'PY6' \
  && ok "Game settings: a Build row (GOG and Steam) that alone swaps builds, after an are-you-sure; GOG reinstalls through OGUI's Install" \
  || bad "game_settings_page.gd has no Build row, or its tool row swaps builds, or it does not ask, or GOG does not reinstall through InstallManager"
import sys
s = open(sys.argv[1]).read()
assert s.index('_build = _game_dropdown("Build", BUILD_ABOUT, "build")') < s.index('_tool = _game_dropdown("Compatibility tool"') < s.index('_tso = _game_dropdown("FEX TSO"')
store = s[s.index("func _fill_store("):s.index("func _fill_api(")]
assert 'data.get("builds", [])' in store and '_fill_row(_build, "build", builds, installed,' in store and "_build.visible = builds.size() > 1" in store
tool = s[s.index("func _fill_tool("):s.index("func _fill_steam(")]
assert 'tool.get("builds", [])' in tool and '_fill_row(_build, "build", builds, build,' in tool and "_build.description = STEAM_BUILD_ABOUT" in tool
assert 'if ours.call(str(tool.get("default_build", ""))):' in tool and 'ours.call(str(entry.get("build", "")))' in tool
choice = s[s.index("func _on_game_choice("):s.index("## The are-you-sure")]
ask, save = choice.index('dialog.open(_build, question, "Switch", "Cancel")'), choice.index("var cmd := Command.create(")
assert choice.index("_swap_question(key, index)") < ask < save
assert "_build.select(int(_picked.get(key, 0)))" in choice[ask:save] and "return" in choice[ask:save]
assert 'if key == "build" and _store != "":\n\t\t\t_install_build(str(values[index]))' in choice
assert 'elif key == "build" and base == _rows_command():\n\t\t\t_fill_game_rows()' in choice
# The Build items say what runs each build (FEX is no per-game choice in Steam: it runs every x86 Linux
# build). While Steam takes a change (~10 s), its two rows are greyed out and the changing one says so;
# a notification says when Steam has it (user, Air X, 2026-12-01: "make it more obvious").
assert 'const BUILD_ITEMS := {"linux": "Linux, through FEX", "windows": "Windows, through Proton"}' in s
grey, run, back = choice.index("row.disabled = true"), choice.index("cmd.execute()"), choice.index("row.disabled = false")
assert grey < run < back and "changing.description = TOOL_CHANGING" in choice[grey:run] and '"%sSteam now runs %s"' in choice[back:]
question = s[s.index("func _swap_question("):s.index("func _install_build(")]
assert 'key != "build"' in question and "(_steam_app > 0 and not _steam_installed)" in question and "from == to" in question
install = s[s.index("func _install_build("):s.index("## The game's emulator options")]
assert 'library_manager.get_library_by_id("retroforge-" + _store)' in install
assert "var request := InstallManager.Request.new(provider, _store_item)" in install and "install_manager.install(request)" in install
# Once the other build is in, the open page's rows follow it (Linux -> Windows brings back Game fixes;
# Air X, 2026-12-01, the row stayed hidden until the page was opened again).
assert install.index("request.completed.connect(") < install.index("_fill_game_rows()") < install.index("install_manager.install(request)")
PY6
# A Windows build's DXVK (user, 2026-12-01): a row after Compatibility tool for Steam and store games,
# Default (the GPU's: upstream DXVK everywhere since 2026-12-04), DXVK-Sarek, DXVK; hidden for a
# Linux build and where the helpers send no choices (every GPU gets both since Mesa 0043, 2026-12-04).
python3 - "$SRC/game_settings_page.gd" <<'PY7' \
  && ok "Game settings: a DXVK row (Default, DXVK-Sarek, DXVK) for a Steam or store game's Windows build, hidden without choices" \
  || bad "game_settings_page.gd has no DXVK row, or shows it for a Linux build or without choices"
import sys
s = open(sys.argv[1]).read()
assert s.index('_tool = _game_dropdown("Compatibility tool"') < s.index('_dxvk = _game_dropdown("DXVK", DXVK_ABOUT, "dxvk")') < s.index('_tso = _game_dropdown("FEX TSO"')
assert "for row in [_build, _tool, _dxvk, _tso, " in s
fill = s[s.index("func _fill_dxvk("):s.index("func _fill_api(")]
assert 'data.get("dxvk", {})' in fill and '"Default (%s)" % DXVK_LABELS.get(gpu_default, gpu_default)' in fill
assert '_fill_row(_dxvk, "dxvk", items, mine,' in fill and "_dxvk.visible = windows and not choices.is_empty()" in fill
steam = s[s.index("func _fill_steam("):s.index("func _fill_store(")]
store = s[s.index("func _fill_store("):s.index("## DXVK-Sarek or upstream DXVK")]
assert '_fill_dxvk(data, str(tool.get("build", "")) != "linux")' in steam and '_fill_dxvk(data, data.get("linux", false) != true)' in store
PY7
# The FEX tool's branch (x86 Linux games) is Steam's own setting too, one for every game: its row is
# Settings > Games' "Steam" section (not Apps > Steam Client's page), shows what retroforge-steam-fex
# says and changes it through that command, and says why nothing changed while Steam runs a game
# (exit 3) or is not running (exit 4).
python3 - "$SRC/plugin.gd" "$SRC/steam_fex.gd" <<'PY5' \
  && ok "Settings > Games ends with the FEX tool's branch row, read from and changed through retroforge-steam-fex" \
  || bad "plugin.gd does not attach steam_fex.gd to Settings > Games, or the row does not go through retroforge-steam-fex"
import sys
plugin, row = (open(p).read() for p in sys.argv[1:3])
assert 'load(plugin_base.path_join("steam_fex.gd")).new().setup(get_tree())' in plugin and "_fex.detach()" in plugin
assert "for row in [_keep, _direct]:" in plugin
assert '_layout.section(games, "Steam")\n\t\t_fex.attach(games)' in plugin
assert "page.visibility_changed.connect(_on_page_shown.bind(page))" in row
assert 'const TOOL := "/usr/bin/retroforge-steam-fex"' in row
assert 'Command.create(TOOL, ["status"])' in row and 'Command.create(TOOL, ["set", want])' in row
assert row.index("_row.disabled = true") < row.index("target.add_child(_row)") < row.index("_row.clear()")
chosen = row[row.index("func _on_selected("):row.index("func _notify(")]
assert "3: _notify(" in chosen and "4: _notify(" in chosen
PY5

# =================================================================================================
CASE="zip"
"$BUILD" "$T" >/dev/null && [ -f "$T/retroforge.zip" ] && ok "build.sh writes retroforge.zip" || bad "build.sh failed"
sum1="$(sha256sum "$T/retroforge.zip" | cut -d' ' -f1)"
mapfile -t files < <(python3 -c 'import sys,zipfile; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$T/retroforge.zip")
want=(); for f in "$SRC"/*; do want+=("plugins/retroforge/$(basename "$f")"); done
[ "$(printf '%s\n' "${files[@]}" | sort)" = "$(printf '%s\n' "${want[@]}" | sort)" ] \
  && ok "holds exactly plugin/* under plugins/retroforge/ (where PluginLoader looks)" \
  || bad "zip contents: ${files[*]}"
"$BUILD" "$T" >/dev/null
[ "$(sha256sum "$T/retroforge.zip" | cut -d' ' -f1)" = "$sum1" ] \
  && ok "rebuilding gives the same bytes (store sha256 stays valid)" || bad "the zip changes between builds"

# =================================================================================================
# OGUI keys its library by item name across every provider: two ROMs with the same name became one
# card and the second ROM was lost; a rescan never dropped a deleted ROM. rom_names.gd has no OGUI
# types, so a stock Godot runs it (RETROFORGE_GODOT=<godot 4 binary>, or godot on PATH; skipped without).
CASE="rom helpers"
GODOT="${RETROFORGE_GODOT:-$(command -v godot || true)}"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  cat >"$T/names_test.gd" <<GD
extends SceneTree

const RomNames := preload("$SRC/rom_names.gd")
const LaunchArgs := preload("$SRC/launch_args.gd")
const RomWatch := preload("$SRC/rom_watch.gd")
const Credits := preload("$SRC/credits.gd")
const GameDirs := preload("$SRC/game_dirs.gd")
const RomRoots := preload("$SRC/rom_roots.gd")
const EmuOptions := preload("$SRC/emu_options.gd")
const EmuState := preload("$SRC/emu_state.gd")
const ArtPaths := preload("$SRC/art_paths.gd")
const UpdateStates := preload("$SRC/update_states.gd")
const InternalInstall := preload("$SRC/internal_install.gd")
const SteamApps := preload("$SRC/steam_apps.gd")
const SteamWatch := preload("$SRC/steam_watch.gd")
const ChiakiWatch := preload("$SRC/chiaki_watch.gd")
const CheevosText := preload("$SRC/cheevos_text.gd")
const EmuReset := preload("$SRC/emu_reset.gd")
const SYSTEMS := {"psx": "PlayStation", "ps2": "PlayStation 2"}
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func names(roms: Array) -> PackedStringArray:
	var list := []
	for r in roms:
		list.append({"system": r[0], "path": "/home/player/roms/%s/%s" % r})
	return RomNames.names_for(list, SYSTEMS)

func _init() -> void:
	check("a unique ROM keeps its file name",
		names([["psx", "Crash Bandicoot.chd"], ["ps2", "Jak.iso"]]),
		PackedStringArray(["Crash Bandicoot", "Jak"]))
	check("the same name on two systems gets the system",
		names([["psx", "Tetris.chd"], ["ps2", "Tetris.iso"]]),
		PackedStringArray(["Tetris (PlayStation)", "Tetris (PlayStation 2)"]))
	check("the same name in one system gets the extension",
		names([["psx", "Tetris.cue"], ["psx", "Tetris.chd"]]),
		PackedStringArray(["Tetris (CUE)", "Tetris (CHD)"]))
	check("names differing only in case collide (OGUI settings are lower-cased)",
		names([["psx", "tetris.chd"], ["ps2", "TETRIS.iso"]]),
		PackedStringArray(["tetris (PlayStation)", "TETRIS (PlayStation 2)"]))
	check("both rules together stay unique",
		names([["psx", "T.cue"], ["psx", "T.chd"], ["ps2", "T.iso"]]),
		PackedStringArray(["T (PlayStation) (CUE)", "T (PlayStation) (CHD)", "T (PlayStation 2)"]))
	check("names still equal after both rules are numbered",
		names([["psx", "A.chd"], ["psx", "a.chd"], ["psx", "B (CUE).chd"], ["psx", "B.cue"], ["psx", "B.chd"]]),
		PackedStringArray(["A (CHD)", "a (CHD) (2)", "B (CUE)", "B (CUE) (2)", "B (CHD)"]))
	check("a ROM still there is kept",
		RomNames.stale({"A": "/r/A.chd"}, {"A": "/r/A.chd", "B": "/r/B.chd"}), PackedStringArray())
	check("a deleted ROM is dropped",
		RomNames.stale({"A": "/r/A.chd", "B": "/r/B.chd"}, {"A": "/r/A.chd"}), PackedStringArray(["B"]))
	check("a name now meaning another file is dropped (re-added with the new ROM)",
		RomNames.stale({"A": "/r/A.cue"}, {"A": "/r/A.chd"}), PackedStringArray(["A"]))
	# Every choice is in the player confs (retroforge-launch reads them): a card is just system + ROM.
	var rom := "/home/player/roms/psx/Crash Team Racing (USA).chd"
	check("launch args: system and ROM, nothing else (choices live in the confs)",
		LaunchArgs.for_rom("psx", rom), PackedStringArray(["psx", rom]))
	check("options are saved per system + file, not per card name",
		LaunchArgs.rom_id("psx", rom), "psx/Crash Team Racing (USA).chd")
	var launch_conf := "# system=emulator\npsx=duckstation\nps2=armsx2\npsx=other  \npsxx=nope\n"
	check("launch.conf: last system=emulator line wins, like retroforge-launch",
		LaunchArgs.emulator_for("psx", launch_conf), "other")
	check("launch.conf: an unmapped system has no emulator",
		LaunchArgs.emulator_for("gc", launch_conf), "")
	# The icon retroforge-emu / retroforge-launch copy out of an AppImage (emu_icon.py), for OGUI's
	# loading screen.
	var emus := "$T/emus"
	write(emus + "/armsx2/icon.png", "png")
	write(emus + "/rpcs3/icon.svg", "svg")
	write(emus + "/hakux/hakux-linux.AppImage", "binary")
	check("emulator icon: the PNG or SVG beside the emulator",
		[LaunchArgs.emulator_icon(emus, "armsx2"), LaunchArgs.emulator_icon(emus, "rpcs3")],
		[emus + "/armsx2/icon.png", emus + "/rpcs3/icon.svg"])
	check("emulator icon: none copied, none installed, no emulator, or a path: none",
		[LaunchArgs.emulator_icon(emus, "hakux"), LaunchArgs.emulator_icon(emus, "ppsspp"),
			LaunchArgs.emulator_icon(emus, ""), LaunchArgs.emulator_icon(emus, "../emus/armsx2")],
		["", "", "", ""])
	check("player conf: CPUS read like retroforge-launch (last line)",
		LaunchArgs.conf_cpus("CPUS=all\n# x\nCPUS=big\n"), "big")
	check("player conf: an unknown CPUS value reads as unset",
		LaunchArgs.conf_cpus("CPUS=fast\n"), "")
	check("player conf: CPUS rewritten once, other lines kept",
		LaunchArgs.conf_with("# mine\nCPUS=all\nFOO=1\nCPUS=all\n", "CPUS", "big"), "# mine\nFOO=1\nCPUS=big\n")
	check("player conf: an empty value removes the key",
		LaunchArgs.conf_with("CPUS=all\naspect=4:3\n", "CPUS", ""), "aspect=4:3\n")
	check("player conf: removing the last key leaves nothing",
		LaunchArgs.conf_with("CPUS=all\n", "CPUS", ""), "")
	check("player conf: any key read like retroforge-launch (last line, prefix-safe)",
		LaunchArgs.conf_value("aspect_x=1\naspect=4:3\naspect=16:9\n", "aspect"), "16:9")
	check("player conf: written under XDG_CONFIG_HOME, where retroforge-launch looks",
		LaunchArgs.player_conf_path("duckstation"), OS.get_environment("XDG_CONFIG_HOME") + "/retroforge/emulators/duckstation.conf")
	check("emulator default: off before anything is saved", LaunchArgs.emulator_fast_cores("duckstation"), false)
	check("emulator default: saving On succeeds", LaunchArgs.set_emulator_fast_cores("duckstation", true), true)
	check("emulator default: reads back On", LaunchArgs.emulator_fast_cores("duckstation"), true)
	check("emulator default: the file holds CPUS=big",
		FileAccess.get_file_as_string(LaunchArgs.player_conf_path("duckstation")), "CPUS=big\n")
	LaunchArgs.set_emulator_fast_cores("duckstation", false)
	check("emulator default: Off reads back off", LaunchArgs.emulator_fast_cores("duckstation"), false)
	# Game settings > RetroForge: the game's own conf, named after the ROM file like retroforge-launch's.
	check("game conf: under XDG_CONFIG_HOME/retroforge/games/<system>/<rom file>.conf",
		LaunchArgs.game_conf_path("psx", rom), OS.get_environment("XDG_CONFIG_HOME") + "/retroforge/games/psx/Crash Team Racing (USA).chd.conf")
	check("game conf: a folder ROM (PS3 dump) is named after the folder",
		LaunchArgs.game_conf_path("ps3", "/home/player/roms/ps3/GAME/"), OS.get_environment("XDG_CONFIG_HOME") + "/retroforge/games/ps3/GAME.conf")
	check("game fast cores: the emulator default before anything is saved", LaunchArgs.game_cpus("psx", rom), "")
	check("game fast cores: choosing the default writes no file",
		LaunchArgs.set_game_cpus("psx", rom, "") and not FileAccess.file_exists(LaunchArgs.game_conf_path("psx", rom)), true)
	check("game fast cores: saving On succeeds", LaunchArgs.set_game_cpus("psx", rom, "big"), true)
	check("game fast cores: reads back On", LaunchArgs.game_cpus("psx", rom), "big")
	check("game fast cores: the file holds CPUS=big", FileAccess.get_file_as_string(LaunchArgs.game_conf_path("psx", rom)), "CPUS=big\n")
	LaunchArgs.set_game_cpus("psx", rom, "")
	check("game fast cores: back to the emulator default", LaunchArgs.game_cpus("psx", rom), "")
	check("game fast cores: an unknown value saves the default", LaunchArgs.set_game_cpus("psx", rom, "fast") and LaunchArgs.game_cpus("psx", rom) == "", true)
	check("game screen size: saved as SCREEN=WxH beside CPUS",
		[LaunchArgs.set_game_cpus("psx", rom, "big"), LaunchArgs.set_game_value("psx", rom, LaunchArgs.SCREEN_KEY, "960x540"),
			LaunchArgs.game_value("psx", rom, "SCREEN"), FileAccess.get_file_as_string(LaunchArgs.game_conf_path("psx", rom))],
		[true, true, "960x540", "CPUS=big\nSCREEN=960x540\n"])
	LaunchArgs.set_game_value("psx", rom, LaunchArgs.SCREEN_KEY, "")
	LaunchArgs.set_game_cpus("psx", rom, "")
	check("game screen size: Default removes the line, and the empty conf",
		[LaunchArgs.game_value("psx", rom, "SCREEN"), FileAccess.file_exists(LaunchArgs.game_conf_path("psx", rom))], ["", false])
	test_rom_watch()
	test_game_dirs()
	test_sd_cards()
	test_credits()
	test_emu_options()
	test_emu_state()
	test_art_paths()
	test_update_states()
	test_internal_install()
	test_steam_apps()
	test_cheevos_text()
	test_emu_reset()
	quit(1 if failed else 0)

# Apps > <emulator> > Reset settings (emu_reset.gd): shown for an emulator whose definition or
# options.json names a settings file; the shipped definitions decide which.
func test_emu_reset() -> void:
	check("reset: a seed is something to reset", EmuReset.has_settings('{"seed": [{"file": "a", "to": "b"}]}', ""), true)
	check("reset: a reset folder alone too", EmuReset.has_settings('{"reset": [".config/x/y"]}', ""), true)
	check("reset: an options file alone too", EmuReset.has_settings('{}', '{"files": {"main": {"path": "x"}}}'), true)
	check("reset: nothing named, no row (PortMaster)", EmuReset.has_settings('{"seed": [], "sync": [{"file": "a", "to": "b"}]}', ""), false)
	check("reset: unreadable files, no row", [EmuReset.has_settings("", ""), EmuReset.has_settings("{", "[")], [false, false])
	var data := "$ROOT/rootfs/overlay/usr/share/retroforge/emulators"
	check("reset: the shipped definitions: RetroArch and PPSSPP have a row, PortMaster none",
		[EmuReset.for_emulator("retroarch", data), EmuReset.for_emulator("ppsspp", data), EmuReset.for_emulator("portmaster", data)],
		[true, true, false])
	check("reset: RetroArch's text says every core's options go too",
		EmuReset.description("retroarch").contains("every core's options"), true)
	check("reset: the others' text does not", EmuReset.description("ppsspp").contains("core"), false)

# Settings > Library > RetroAchievements (cheevos_settings.gd): retroforge-cheevos' exit codes and
# status -> what the player reads.
func test_cheevos_text() -> void:
	check("cheevos: wrong password", CheevosText.failure_text(7, "retroforge-cheevos: Invalid user/password combination."),
		"RetroAchievements refused your user name or password.")
	check("cheevos: offline", CheevosText.failure_text(3, "retroforge-cheevos: retroachievements.org not reached"),
		"RetroAchievements could not be reached. Check the network and try again.")
	check("cheevos: a local failure (the sign-in file)", CheevosText.failure_text(5, "retroforge-cheevos: cannot save the RetroAchievements sign-in: x"),
		"Your RetroAchievements sign-in could not be saved.")
	check("cheevos: a strange answer", CheevosText.failure_text(8, ""), "RetroAchievements did not answer as expected. Try again later.")
	check("cheevos: the tool missing (-1)", CheevosText.failure_text(-1, ""), "This build has no RetroAchievements sign-in.")
	check("cheevos: signed in", CheevosText.account_text({"signed_in": true, "user": "Player1"}),
		"Signed in as Player1. Game Boy, SNES, Mega Drive, N64, PlayStation, PS2, PSP, GameCube, Wii and Dreamcast games earn achievements.")
	check("cheevos: signed out", CheevosText.account_text({"signed_in": false, "user": null}),
		"Not signed in. A free account from retroachievements.org.")
	check("cheevos: no status (tool missing)", CheevosText.account_text({}), "Not signed in. A free account from retroachievements.org.")

# Settings > General > Internal storage (retroforge_os.gd): release-info's answer -> what is shown.
func test_internal_install() -> void:
	var ok := InternalInstall.parse_release("URL=https://x/stable/latest.json\nCHANNEL=stable\nSTATE=ok\nVERSION=0.0.6\nDETAIL=a=b\n")
	check("release: key=value lines", [ok["STATE"], ok["VERSION"], ok["DETAIL"]], ["ok", "0.0.6", "a=b"])
	check("release: a published version can be installed", InternalInstall.can_install(ok), true)
	check("release: no output cannot", InternalInstall.can_install(InternalInstall.parse_release("")), false)
	check("release: a failed resolve cannot", InternalInstall.can_install({"STATE": "unreachable"}), false)
	check("confirmation: names the version", InternalInstall.confirmation(ok).contains("0.0.6"), true)
	check("confirmation: says it closes the session and erases nothing yet",
		[InternalInstall.confirmation(ok).contains("closes RetroForge"), InternalInstall.confirmation(ok).contains("Nothing is erased")], [true, true])
	var dev := InternalInstall.parse_release("CHANNEL=dev\nSOURCE=running\nSTATE=ok\nVERSION=dev\nBUILD=20261109T120000Z\nBUNDLE=running:/dev/mmcblk0p4\n")
	check("release: a dev image's running root can be installed", InternalInstall.can_install(dev), true)
	check("confirmation: a dev image says it installs itself, by build",
		[InternalInstall.confirmation(dev).contains("this running"), InternalInstall.confirmation(dev).contains("20261109T120000Z")], [true, true])
	check("refusal: the channel with nothing in it is named", InternalInstall.refusal({"STATE": "no-release", "CHANNEL": "beta"}).contains("beta"), true)
	check("refusal: unreachable points at the network", InternalInstall.refusal({"STATE": "unreachable"}).contains("Wi-Fi"), true)
	check("refusal: nothing from the tool still says something", InternalInstall.refusal({}) != "", true)


# Settings > General > Updates (retroforge_os.gd): retroforge-update's answers -> what is shown.
func test_update_states() -> void:
	check("channels: stable and beta, not pinned",
		UpdateStates.parse_channels("stable\nbeta\n"), {"channels": ["stable", "beta"], "pinned": "", "labels": {}, "descriptions": {}})
	check("channels: a dev card's pin is listed and named",
		UpdateStates.parse_channels("stable\nbeta\ndev\npinned\t/etc/retroforge/ota.conf\n"),
		{"channels": ["stable", "beta", "dev"], "pinned": "/etc/retroforge/ota.conf", "labels": {}, "descriptions": {}})
	check("channel: the name before the tab", UpdateStates.parse_channel("beta\t/home/player/.config/retroforge/ota.conf\n"), "beta")
	check("channel: nothing read is empty", UpdateStates.parse_channel(""), "")
	check("channels: stable, beta and nightly, not pinned",
		UpdateStates.parse_channels("stable\nbeta\nnightly\n"), {"channels": ["stable", "beta", "nightly"], "pinned": "", "labels": {}, "descriptions": {}})
	check("channels: an unreachable list (no output) is no channels, which the dropdown reports",
		UpdateStates.parse_channels("")["channels"], [])
	# A channel from the hosted list brings its own label and description; a bare line still works.
	var hosted := UpdateStates.parse_channels("stable\tStable\nrc\tRelease candidate\tAlmost stable.\nbeta\n")
	check("channels: the hosted list's labels and descriptions are read",
		hosted, {"channels": ["stable", "rc", "beta"], "pinned": "",
			"labels": {"stable": "Stable", "rc": "Release candidate"}, "descriptions": {"rc": "Almost stable."}})
	check("channel names: a hosted label wins, a missing one falls back",
		[UpdateStates.channel_name("rc", hosted["labels"]), UpdateStates.channel_name("beta", hosted["labels"])],
		["Release candidate", "Beta"])
	check("channel description: the hosted text for the current channel",
		UpdateStates.channel_description("", "rc", hosted["descriptions"]), "Almost stable.")
	check("channel description: a pin still outranks the hosted text",
		UpdateStates.channel_description("/etc/retroforge/ota.conf", "rc", hosted["descriptions"]),
		"Set by /etc/retroforge/ota.conf on this device.")
	check("channel names: Stable, Beta, Nightly, others as they are",
		[UpdateStates.channel_name("stable"), UpdateStates.channel_name("beta"), UpdateStates.channel_name("nightly"),
		 UpdateStates.channel_name("dev")], ["Stable", "Beta", "Nightly", "dev"])
	var S := UpdateStates.Step
	check("button: one button walks Check -> Install -> Restart now",
		[UpdateStates.button_for(S.IDLE, "0.0.3")["button"], UpdateStates.button_for(S.AVAILABLE, "0.0.3", "0.0.4")["button"],
		 UpdateStates.button_for(S.STAGED, "0.0.3", "0.0.4")["button"]],
		["Check for updates", "Install", "Restart now"])
	check("button: pressable only when it does something",
		[UpdateStates.button_for(S.IDLE, "1")["disabled"], UpdateStates.button_for(S.CHECKING, "1")["disabled"],
		 UpdateStates.button_for(S.AVAILABLE, "1", "2")["disabled"], UpdateStates.button_for(S.INSTALLING, "1", "2")["disabled"],
		 UpdateStates.button_for(S.STAGED, "1", "2")["disabled"]],
		[false, true, false, true, false])
	check("button: the install's progress is in its description",
		"42%" in UpdateStates.button_for(S.INSTALLING, "0.0.3", "0.0.4", 42)["description"], true)
	check("button: both versions when one is available",
		UpdateStates.button_for(S.AVAILABLE, "0.0.4-beta.1", "0.0.3")["description"], "RetroForge 0.0.3 is available (you have 0.0.4-beta.1).")
	check("background check: only when idle and no game runs",
		[UpdateStates.background_check_wanted(S.IDLE, false), UpdateStates.background_check_wanted(S.IDLE, true),
		 UpdateStates.background_check_wanted(S.CHECKING, false), UpdateStates.background_check_wanted(S.AVAILABLE, false),
		 UpdateStates.background_check_wanted(S.INSTALLING, false), UpdateStates.background_check_wanted(S.STAGED, false)],
		[true, false, false, false, false, false])
	check("background check: the notification names the version and where to install it",
		UpdateStates.available_text("0.0.4"), "RetroForge 0.0.4 is available: Settings > General > Updates")
	check("channel description: says what pins it",
		UpdateStates.channel_description("/etc/retroforge/ota.conf"), "Set by /etc/retroforge/ota.conf on this device.")
	check("channel description: nightly says its builds are untested",
		"untested" in UpdateStates.channel_description("", "nightly"), true)
	check("channel description: stable and beta keep the plain text",
		[UpdateStates.channel_description("", "stable"), UpdateStates.channel_description("", "beta")],
		["Beta gets new versions first. You can switch back to Stable at any time.",
		 "Beta gets new versions first. You can switch back to Stable at any time."])
	check("channel description: a pin wins over nightly",
		UpdateStates.channel_description("/etc/retroforge/ota.conf", "nightly"), "Set by /etc/retroforge/ota.conf on this device.")

## OGUI's card is 2:3 and draws its texture whole, top-left: a SNES box (wider than tall) left two
## thirds of the card empty (ACE, 2026-10-17). A card image is the box scaled to cover the card,
## its centre cut out (user decision 2026-10-17, over a fitted box on a blurred backdrop); cached
## as a small JPEG until the box changes.
## load_art(): the marks OGUI's loading screen (patch 0055) reads. Lossy art is enlarged less before it
## is blurred; a logo with no transparent pixel is key art, not a logo.
func test_art_marks(media: String) -> void:
	var logo := Image.create(8, 4, false, Image.FORMAT_RGBA8)
	logo.fill_rect(Rect2i(2, 1, 4, 2), Color.WHITE)
	logo.save_png(media + "/psx/Marks-alpha.png")
	var solid := Image.create(8, 4, false, Image.FORMAT_RGBA8)
	solid.fill(Color.RED)
	solid.save_png(media + "/psx/Marks-solid.png")
	solid.save_jpg(media + "/psx/Marks.jpg")
	solid.save_webp(media + "/psx/Marks-lossy.webp", true)
	solid.save_webp(media + "/psx/Marks-lossless.webp", false)
	check("art marks: a PNG logo with transparency: lossless, not opaque", art_marks(media + "/psx/Marks-alpha.png"), [false, false])
	check("art marks: a PNG with no transparent pixel: opaque", art_marks(media + "/psx/Marks-solid.png"), [false, true])
	check("art marks: a JPEG: lossy and opaque", art_marks(media + "/psx/Marks.jpg"), [true, true])
	check("art marks: WebP, lossy or lossless", [art_marks(media + "/psx/Marks-lossy.webp")[0], art_marks(media + "/psx/Marks-lossless.webp")[0]], [true, false])
	check("art marks: not an image -> null", ArtPaths.load_art(media + "/psx/Game.chd-box.png"), null)


func art_marks(path: String) -> Array:
	var image: Image = ArtPaths.load_art(path)
	return [image.get_meta("lossy", null), image.get_meta("opaque", null)] if image else []


func test_card_images(media: String) -> void:
	# A wide box in thirds, red | blue | green: the card keeps the middle, cut at both sides.
	var wide := Image.create(640, 468, false, Image.FORMAT_RGBA8)
	wide.fill_rect(Rect2i(0, 0, 214, 468), Color(1, 0, 0))
	wide.fill_rect(Rect2i(214, 0, 213, 468), Color(0, 0, 1))
	wide.fill_rect(Rect2i(427, 0, 213, 468), Color(0, 1, 0))
	var card := ArtPaths.card_image(wide)
	check("card: a wide box becomes a 300x450 card", card.get_size(), Vector2i(300, 450))
	var mid := card.get_pixel(150, 225)
	var left := card.get_pixel(1, 225)
	var right := card.get_pixel(298, 225)
	check("card: the box's centre, full height, cut at both sides",
		[mid.b > 0.9, left.r > 0.9, right.g > 0.9, card.get_pixel(150, 1).b > 0.9, card.get_pixel(150, 448).b > 0.9],
		[true, true, true, true, true])
	# A tall box: top and bottom bands, cut; the middle row fills the card's width.
	var tall := Image.create(200, 600, false, Image.FORMAT_RGB8)
	tall.fill(Color(0, 1, 0))
	tall.fill_rect(Rect2i(0, 200, 200, 200), Color(0, 0, 1))
	var card2 := ArtPaths.card_image(tall)
	check("card: a tall box fills the width, its middle kept",
		[card2.get_size(), card2.get_pixel(1, 225).b > 0.9, card2.get_pixel(298, 225).b > 0.9, card2.get_pixel(150, 1).g > 0.9],
		[Vector2i(300, 450), true, true, true])
	var exact := Image.create(600, 900, false, Image.FORMAT_RGB8)
	exact.fill(Color(1, 1, 0))
	check("card: a 2:3 box is only scaled", ArtPaths.card_image(exact).get_pixel(0, 0).is_equal_approx(Color(1, 1, 0)), true)
	var box_path := media + "/snes/Wide.zip-box.png"
	DirAccess.make_dir_recursive_absolute(box_path.get_base_dir())
	wide.save_png(box_path)
	var cache := ArtPaths.card_cache_path("$T/art/cards", "snes", "/r/snes/Wide.zip")
	check("card cache: under <cards>/<system>/<rom>.jpg", cache, "$T/art/cards/snes/Wide.zip.jpg")
	check("card cache: nothing cached yet", ArtPaths.cached_card(cache, box_path), null)
	var made: Image = ArtPaths.make_card(box_path, cache)
	check("card cache: made and saved", [made.get_size() if made else null, FileAccess.file_exists(cache)], [Vector2i(300, 450), true])
	var again: Image = ArtPaths.cached_card(cache, box_path)
	check("card cache: read back (a JPEG, by its bytes)", again.get_size() if again else null, Vector2i(300, 450))
	var webp := Image.create(5, 4, false, Image.FORMAT_RGBA8)
	webp.save_webp(media + "/psx/Webp-named.png")
	var w: Image = ArtPaths.load_image(media + "/psx/Webp-named.png")
	check("art: a WebP loads too, by its bytes", w.get_size() if w else null, Vector2i(5, 4))
	OS.delay_msec(1100)  # file times are in seconds
	wide.save_png(box_path)
	check("card cache: a newer box makes it stale", ArtPaths.cached_card(cache, box_path), null)
	check("card cache: no box -> no card", ArtPaths.make_card(media + "/snes/None.zip-box.png", cache + ".x"), null)
	# Steam's own card art (600x900, or 1200x1800 as _2x) becomes a CARD_SIZE card image too.
	var steam_cache := ArtPaths.steam_card_cache_path("$T/art/cards", 1145360)
	check("steam card cache: under <cards>/steam/<appid>.jpg", steam_cache, "$T/art/cards/steam/1145360.jpg")
	var capsule := Image.create(1200, 1800, false, Image.FORMAT_RGB8)
	capsule.fill(Color(0, 0, 1))
	capsule.save_jpg("$T/art/library_600x900_2x.jpg")
	var steam_card: Image = ArtPaths.make_card("$T/art/library_600x900_2x.jpg", steam_cache)
	check("steam card: a 1200x1800 capsule is cached as a 300x450 card",
		[steam_card.get_size() if steam_card else null, FileAccess.file_exists(steam_cache)], [Vector2i(300, 450), true])


## PortMaster ports are never scraped: each port PortMaster installs carries a gameinfo.xml (ES
## gameList) whose <path> is the launch script and <image> its screenshot, both relative to
## ~/roms/ports (seen for Apotris and 8-Bit Buccaneer, 2026-10-17). Every layout but the logo uses it.
func test_port_art(media: String) -> void:
	var ports := "$T/art/roms/ports"
	write(ports + "/8bitbuccaneer/gameinfo.xml", '<?xml version="1.0" encoding="utf-8"?>\n<gameList>\n  <game>\n    <path>./8-BIT BUCCANEER.sh</path>\n    <name>8-BIT BUCCANEER</name>\n    <image>./8bitbuccaneer/screenshot.png</image>\n  </game>\n</gameList>\n')
	write(ports + "/8bitbuccaneer/screenshot.png", "png")
	write(ports + "/apotris/gameinfo.xml", "<?xml version='1.0' encoding='utf-8'?>\n<gameList><game><path>./Apotris.sh</path><name>Apotris</name><image>./apotris/screenshot.png</image></game></gameList>")
	write(ports + "/apotris/screenshot.png", "png")
	write(ports + "/evil/gameinfo.xml", "<gameList><game><path>./Evil.sh</path><image>../../../etc/passwd</image></game></gameList>")
	write(ports + "/gone/gameinfo.xml", "<gameList><game><path>./Gone.sh</path><image>./gone/screenshot.png</image></game></gameList>")
	write(ports + "/broken/gameinfo.xml", "<gameList><game><path>./Broken.sh</pa")
	check("ports: a card is the port's screenshot",
		ArtPaths.path_for(media, "ports", ports + "/8-BIT BUCCANEER.sh", 0, ports), ports + "/8bitbuccaneer/screenshot.png")
	check("ports: the wide layouts too, no logo",
		[ArtPaths.path_for(media, "ports", ports + "/Apotris.sh", 1, ports), ArtPaths.path_for(media, "ports", ports + "/Apotris.sh", 2, ports), ArtPaths.path_for(media, "ports", ports + "/Apotris.sh", 3, ports)],
		[ports + "/apotris/screenshot.png", ports + "/apotris/screenshot.png", ""])
	check("ports: an image outside ~/roms/ports, a missing image, a broken file, an unknown port -> none",
		[ArtPaths.path_for(media, "ports", ports + "/Evil.sh", 0, ports), ArtPaths.path_for(media, "ports", ports + "/Gone.sh", 0, ports),
		 ArtPaths.path_for(media, "ports", ports + "/Broken.sh", 0, ports), ArtPaths.path_for(media, "ports", ports + "/Other.sh", 0, ports)],
		["", "", "", ""])
	check("ports: the default ports folder is ~/roms/ports", ArtPaths.ports_dir(), OS.get_environment("HOME").path_join("roms/ports"))


## Art retroforge-scrape fetched, per OGUI layout (0 portrait, 1 landscape, 2 banner, 3 logo).
## Keyed by the ROM's file (or folder) name, so Game.cue and Game.chd never share art.
func test_art_paths() -> void:
	var media := "$T/art/media"
	write(media + "/psx/Game.chd-box.png", "png")
	write(media + "/psx/Game.chd-screen.png", "png")
	write(media + "/psx/Game.chd-wheel.jpg", "jpg")
	write(media + "/psx/Other.cue-fanart.jpg", "jpg")
	write(media + "/psx/Other.cue-screen.png", "png")
	write(media + "/ps3/Flower-box.png", "png")
	var rom := "/home/player/roms/psx/Game.chd"
	check("art: a card is the box", ArtPaths.path_for(media, "psx", rom, 0), media + "/psx/Game.chd-box.png")
	check("art: wide layouts fall back to the screenshot without fan art",
		[ArtPaths.path_for(media, "psx", rom, 1), ArtPaths.path_for(media, "psx", rom, 2)],
		[media + "/psx/Game.chd-screen.png", media + "/psx/Game.chd-screen.png"])
	check("art: wide layouts prefer fan art", ArtPaths.path_for(media, "psx", "/r/psx/Other.cue", 2), media + "/psx/Other.cue-fanart.jpg")
	check("art: the logo is the wheel, as .jpg too", ArtPaths.path_for(media, "psx", rom, 3), media + "/psx/Game.chd-wheel.jpg")
	check("art: none scraped -> no path (OGUI shows its placeholder)", ArtPaths.path_for(media, "psx", "/r/psx/Other.cue", 0), "")
	check("art: same name, other extension: not shared", ArtPaths.path_for(media, "psx", "/r/psx/Game.cue", 0), "")
	check("art: same file, other system: not shared", ArtPaths.path_for(media, "ps2", rom, 0), "")
	check("art: a game folder by its name (trailing slash too)",
		[ArtPaths.path_for(media, "ps3", "/r/ps3/Flower", 0), ArtPaths.path_for(media, "ps3", "/r/ps3/Flower/", 0)],
		[media + "/ps3/Flower-box.png", media + "/ps3/Flower-box.png"])
	# Loaded by the file's bytes, not its name (a PNG saved as .jpg loaded nothing in Godot).
	var img := Image.create(4, 3, false, Image.FORMAT_RGBA8)
	img.save_png(media + "/psx/Png-named.jpg")
	img.save_jpg(media + "/psx/Jpg-named.png")
	var a: Image = ArtPaths.load_image(media + "/psx/Png-named.jpg")
	var b: Image = ArtPaths.load_image(media + "/psx/Jpg-named.png")
	check("art: a PNG named .jpg and a JPEG named .png both load", [a.get_size() if a else null, b.get_size() if b else null], [Vector2i(4, 3), Vector2i(4, 3)])
	check("art: not an image, or no file -> null",
		[ArtPaths.load_image(media + "/psx/Game.chd-box.png"), ArtPaths.load_image(media + "/nothing.png")], [null, null])
	test_card_images(media)
	test_port_art(media)
	test_art_marks(media)
	check("art: no system or ROM, or an unknown layout -> no path",
		[ArtPaths.path_for(media, "", rom, 0), ArtPaths.path_for(media, "psx", "", 0), ArtPaths.path_for(media, "psx", rom, 9)],
		["", "", ""])

## Games that are folders: a PS3 disc dump is PS3_GAME/USRDIR/EBOOT.BIN in a folder RPCS3 boots.
func test_game_dirs() -> void:
	var ps3 := "$T/dirs/roms/ps3"
	var markers := ["PS3_GAME/USRDIR/EBOOT.BIN", "USRDIR/EBOOT.BIN"]
	write(ps3 + "/Demon's Souls [BLUS30443]/PS3_GAME/USRDIR/EBOOT.BIN", "elf")
	write(ps3 + "/Flower/USRDIR/EBOOT.BIN", "elf")
	write(ps3 + "/Half copied/PS3_GAME/PARAM.SFO", "sfo")
	write(ps3 + "/.hidden/PS3_GAME/USRDIR/EBOOT.BIN", "elf")
	check("game folders: a disc dump and a bare PS3_GAME count; a folder with no EBOOT.BIN and a hidden one do not",
		GameDirs.scan(ps3, markers), PackedStringArray([ps3 + "/Demon's Souls [BLUS30443]", ps3 + "/Flower"]))
	check("game folders: a system without markers lists none", GameDirs.scan(ps3, []), PackedStringArray())
	check("game folders: a folder keeps its whole name (no extension cut at a dot)",
		RomNames.names_for([{"system": "ps3", "path": ps3 + "/Uncharted 2. Among Thieves", "dir": true}], {"ps3": "PlayStation 3"}),
		PackedStringArray(["Uncharted 2. Among Thieves"]))
	check("game folders: a folder and an .iso of one game are told apart",
		RomNames.names_for([{"system": "ps3", "path": ps3 + "/Flower", "dir": true}, {"system": "ps3", "path": ps3 + "/Flower.iso"}],
			{"ps3": "PlayStation 3"}),
		PackedStringArray(["Flower (FOLDER)", "Flower (ISO)"]))
	var watch = RomWatch.new().setup("$T/dirs/roms", ["ps3"], {"ps3": markers})
	watch.mark_loaded()
	write(ps3 + "/Half copied/PS3_GAME/USRDIR/EBOOT.BIN", "e")
	check("rescan: a game folder is due once its EBOOT.BIN arrived and settled",
		[watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	append(ps3 + "/Half copied/PS3_GAME/USRDIR/EBOOT.BIN", "lf")
	check("rescan: an EBOOT.BIN still growing keeps it waiting", [watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	write(ps3 + "/Other/PS3_GAME/PARAM.SFO", "sfo")
	check("rescan: a folder without its marker is no change", [watch.poll(false), watch.poll(false)], [false, false])

## The SD card on an internal install: <card>/roms/<system>/ holds games beside ~/roms, and a card
## going in or out is a change the rescan sees (hot swap). The card is mounted at one path
## (/run/retroforge/sdcard); "$T/sd/card/GAMES" stands for it.
func test_sd_cards() -> void:
	var home := "$T/sd/home/roms"
	var mounts := "$T/sd/card"
	var card := mounts + "/GAMES"
	write(home + "/psx/A.chd", "a")
	check("sd: the card's default path is the share's", RomRoots.card_dir(), "/run/retroforge/sdcard")
	check("sd: no card mounted -> ~/roms only", RomRoots.list(home, card), [{"path": home, "sd": false}])
	check("sd: no card path at all -> ~/roms only", RomRoots.list(home, ""), [{"path": home, "sd": false}])
	DirAccess.make_dir_recursive_absolute(card + "/DCIM")
	check("sd: a card without a roms folder is left alone", RomRoots.list(home, card).size(), 1)
	write(card + "/roms/psx/B.chd", "b")
	check("sd: the card's roms folder is a root after ~/roms",
		RomRoots.list(home, card), [{"path": home, "sd": false}, {"path": card + "/roms", "sd": true}])
	check("sd: ports are never read from a card",
		[RomRoots.reads({"path": home, "sd": false}, "ports"), RomRoots.reads({"path": "/c/roms", "sd": true}, "ports"),
			RomRoots.reads({"path": "/c/roms", "sd": true}, "psx")], [true, false, true])
	check("sd: the same game on the card and internally: the card's copy says so",
		RomNames.names_for([{"system": "psx", "path": home + "/psx/T.chd"}, {"system": "psx", "path": "/c/roms/psx/T.chd", "sd": true}], SYSTEMS),
		PackedStringArray(["T", "T (SD card)"]))
	check("sd: two of one game on the card alone get the extension, not the card",
		RomNames.names_for([{"system": "psx", "path": "/c/roms/psx/T.cue", "sd": true}, {"system": "psx", "path": "/c/roms/psx/T.chd", "sd": true}], SYSTEMS),
		PackedStringArray(["T (CUE)", "T (CHD)"]))
	check("sd: a game only on the card keeps its name",
		RomNames.names_for([{"system": "psx", "path": "/c/roms/psx/U.chd", "sd": true}], SYSTEMS), PackedStringArray(["U"]))
	DirAccess.remove_absolute(mounts + "/GAMES/roms/psx/B.chd")
	DirAccess.remove_absolute(mounts + "/GAMES/roms/psx")
	DirAccess.remove_absolute(mounts + "/GAMES/roms")
	DirAccess.remove_absolute(mounts + "/GAMES")
	var watch = RomWatch.new().setup(home, ["psx", "ports"], {}, card)
	watch.mark_loaded()
	check("sd: nothing changes while no card is in", [watch.poll(false), watch.poll(false)], [false, false])
	write(mounts + "/GAMES/roms/psx/B.chd", "b")
	check("sd: a card inserted is due once two polls agree", [watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	write(mounts + "/GAMES/roms/ports/P.sh", "p")
	check("sd: a port on the card is no change", [watch.poll(false), watch.poll(false)], [false, false])
	OS.execute("rm", ["-rf", mounts + "/GAMES"])
	check("sd: a card pulled out is due too", [watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	write(mounts + "/GAMES/roms/psx/A.chd", "a")
	check("sd: the same file name on the card as in ~/roms is still a change", [watch.poll(false), watch.poll(false)], [false, true])

## Attribution the emulators' licences ask for (DuckStation: CC BY-NC-ND, link duckstation.org).
func test_credits() -> void:
	var lic := {"name": "CC BY-NC-ND 4.0", "url": "https://x.org/LICENSE"}
	check("credits: author, homepage and licence on one short line",
		Credits.credit_text({"author": "A. Dev", "homepage": "https://www.x.org/", "licence": lic}),
		"By A. Dev · x.org · Licence CC BY-NC-ND 4.0")
	check("credits: no author still shows the homepage",
		Credits.credit_text({"homepage": "https://x.org/", "licence": lic}), "x.org · Licence CC BY-NC-ND 4.0")
	check("credits: JSON nulls (retroforge-emu list of an old catalog) are skipped",
		Credits.credit_text({"author": null, "homepage": null, "licence": null}), "")
	check("version: a pkgforge tag shows its version and build date (rebuilds of one version differ)",
		[Credits.version_text("2609@2026-10-01_1790876487"), Credits.version_text("2.7@2026-12-02_1796196824"),
			Credits.version_text("2.7-1@2026-09-01_1788274795"), Credits.version_text("2609b@2026-11-22_1795373059")],
		["2609 (2026-10-01)", "2.7 (2026-12-02)", "2.7-1 (2026-09-01)", "2609b (2026-11-22)"])
	check("version: an @ tag that is not pkgforge's <date>_<id> is shown as it is",
		Credits.version_text("1.0@beta"), "1.0@beta")
	check("version: other tags are shown as they are",
		Credits.version_text("v0.1-11894"), "v0.1-11894")
	check("version: a nightly build (retroforge-emu's nightly-<id>) says Nightly",
		[Credits.version_text("nightly-cc6fea125"), Credits.version_text("nightly")], ["Nightly cc6fea125", "Nightly"])
	check("version: a rolling latest build (retroforge-emu's latest-<12 hex>) says Latest with 8",
		[Credits.version_text("latest-3cd9e8465a69"), Credits.version_text("latest")], ["Latest 3cd9e846", "Latest"])
	check("version: an RPCS3 build-<commit> keeps 8 digits",
		Credits.version_text("build-64ba740c27be6946074cd91db85be4d48146d768"), "Build 64ba740c")

## The Emulators page's rows (plan emulator-latest Phase 2): latest by default, tested kept, Revert.
func test_emu_state() -> void:
	var mb := 50 * 1048576
	var follows := {"tested": "v1", "follows_latest": true, "installed": null, "previous": null, "size": mb}
	var r := EmuState.rows("x", follows, {})
	check("state: not installed, no check yet: Download the newest, tested named",
		[r.main.text, r.main.button, r.main.args, r.main.description],
		["Not installed", "Download", ["install", "x"], "The newest version from upstream, about 50 MB. RetroForge tested v1."])
	check("state: not installed: Install tested offered right below Download, nothing else",
		[r.tested, r.extra], [{"text": "Install tested version (v1)", "button": "Install",
			"description": "The version RetroForge tested, 50 MB.", "args": ["install", "x", "--tested"]}, []])
	r = EmuState.rows("x", follows, {"latest": "v3", "error": null})
	check("state: not installed, check answered: names the newest", r.main.description,
		"Version v3, the newest from upstream, about 50 MB. RetroForge tested v1.")
	var inst := follows.merged({"installed": "v1"}, true)
	r = EmuState.rows("x", inst, {"latest": "v1", "error": null})
	check("state: the tested build installed and newest: Open, Tested, Check says up to date",
		[r.main.text, r.main.button, r.main.args, r.extra.map(func(e): return [e.args, e.description])],
		["Version v1 · Tested", "Open", [], [[["check", "x", "--refresh"], "Up to date: v1 is the newest from upstream."]]])
	r = EmuState.rows("x", inst, {})
	check("state: installed, never checked: no Update, a Check row that asks upstream on demand",
		[r.main.button, r.extra.map(func(e): return [e.button, e.description])],
		["Open", [["Check", "Asks upstream whether a newer version is out."]]])
	r = EmuState.rows("x", inst, {"latest": "v3", "error": null})
	check("state: a newer build upstream: Update to it (and no Check row)",
		[r.main.text, r.main.button, r.main.args, r.main.description],
		["Version v1 · Tested", "Update", ["install", "x"], "Update to v3 available, about 50 MB."])
	check("state: ... with no Check row beside the Update", r.extra.map(func(e): return e.button), [])
	r = EmuState.rows("x", inst, {"latest": null, "error": "GitHub answered HTTP 403"})
	check("state: a failed check (offline, rate limit): no Update, Check stays offered",
		[r.main.button, r.main.description, r.extra.map(func(e): return e.button)], ["Open", "Installed.", ["Check"]])
	var newer := follows.merged({"installed": "v3", "previous": "v1"}, true)
	r = EmuState.rows("x", newer, {"latest": "v3", "error": null})
	check("state: an untested build installed: says so, Install tested below it, Check and Revert before Delete",
		[r.main.text, r.main.description, r.tested.args, r.extra.map(func(e): return e.args)],
		["Version v3", "Installed straight from upstream. RetroForge tested v1.", ["install", "x", "--tested"],
			[["check", "x", "--refresh"], ["rollback", "x"]]])
	var cemu := {"tested": null, "follows_latest": true, "installed": "nightly-abc", "previous": "nightly-def", "size": mb}
	r = EmuState.rows("x", cemu, {"latest": "nightly-123", "error": null})
	check("state: a nightly-only entry: Update to the newer nightly (no Check beside it), Revert, never Install tested",
		[r.main.text, r.main.button, r.tested, r.extra.map(func(e): return e.text)],
		["Nightly abc", "Update", null, ["Revert to Nightly def"]])
	var duck := {"tested": null, "follows_latest": true, "installed": null, "previous": null, "size": mb}
	r = EmuState.rows("x", duck, {"latest": "latest-3cd9e8465a69", "error": null})
	var duck_before: String = r.main.description
	duck.installed = "latest-3cd9e8465a69"
	r = EmuState.rows("x", duck, {"latest": "latest-3cd9e8465a69", "error": null})
	check("state: no tested build (DuckStation's rolling latest): the text says untested, never nightly",
		[duck_before, r.main.text, r.main.description],
		["Newest upstream build, about 50 MB. Not tested by RetroForge.", "Latest 3cd9e846",
			"Installed. Builds come straight from upstream, untested by RetroForge."])
	var pinned := {"tested": "v2", "follows_latest": false, "installed": "v1", "update": true, "previous": null, "size": mb}
	r = EmuState.rows("x", pinned, {})
	check("state: a pinned-only entry keeps the offline Update to its pin, no Install tested",
		[r.main.button, r.main.description, r.tested, r.extra], ["Update", "Update to v2 available, 50 MB.", null, []])
	var pm := {"tested": "2026.1", "follows_latest": true, "self_update": true, "installed": "2026.9", "previous": null, "size": mb}
	r = EmuState.rows("x", pm, {"latest": "2026.10", "error": null})
	check("state: PortMaster installed updates itself: Open only, no Update, no Install tested",
		[r.main.button, r.main.description, r.tested, r.extra], ["Open", "Installed. Updates itself: open it to check.", null, []])
	# Steam Client (retroforge-emu's "kind": "steam"): Valve's client updates itself, so a check
	# answer is ignored and there is never an Update, Check or Revert.
	var steam := {"kind": "steam", "installed": null, "size": 2110 * 1048576}
	r = EmuState.rows("steam-client", steam, {"latest": "v9", "error": null})
	check("state: Steam Client not installed: Download, no tested or extra rows",
		[r.main.text, r.main.button, r.main.args, r.tested, r.extra],
		["Not installed", "Download", ["install", "steam-client"], null, []])
	check("state: ... its description gives the download's size", r.main.description.contains("about 2110 MB"), true)
	r = EmuState.rows("steam-client", steam.merged({"installed": "1791918634"}, true), {"latest": "v9", "error": null})
	check("state: Steam Client installed: Open (Steam's UI) and a Repair row, nothing else",
		[r.main.text, r.main.button, r.main.args, r.tested, r.extra.map(func(e): return [e.button, e.args])],
		["Installed", "Open", [], null, [["Repair", ["install", "steam-client"]]]])

	# RetroArch (catalog "cores"): its libretro cores are installed and updated with it, and each one
	# can go back to the build kept beside it. A missing core (a failed install, a deleted file)
	# makes every game of its system stop with "download it again": the page offers Repair.
	var ra := {"tested": "1.22", "follows_latest": true, "installed": "1.22", "previous": null, "size": mb,
		"cores": {"snes9x": {"installed": "nightly-2026-11-07-aa", "previous": "nightly-2026-11-01-bb",
				"tested": null, "follows_latest": true, "source": "buildbot"},
			"armgba": {"installed": "v1.5", "previous": null, "tested": "v1.5", "follows_latest": true,
				"source": "github"}}}
	r = EmuState.rows("retroarch", ra, {"latest": "1.22", "error": null,
		"cores": {"snes9x": {"latest": "nightly-2026-11-07-aa", "error": null}, "armgba": {"latest": "v1.5", "error": null}}})
	check("state: cores up to date: Open, Check says up to date, a Revert row for the core that kept one",
		[r.main.button, r.extra.map(func(e): return [e.button, e.args])],
		["Open", [["Check", ["check", "retroarch", "--refresh"]], ["Revert", ["rollback", "retroarch", "--core=snes9x"]]]])
	check("state: ... the core's Revert row names the core and the build",
		r.extra[1].text, "Revert the snes9x core to Nightly 2026-11-01-bb")
	r = EmuState.rows("retroarch", ra, {"latest": "1.22", "error": null,
		"cores": {"snes9x": {"latest": "nightly-2026-11-08-cc", "error": null}, "armgba": {"latest": "v1.5", "error": null}}})
	check("state: a newer core nightly (RetroArch itself current): Update, naming the core",
		[r.main.button, r.main.args, r.main.description],
		["Update", ["install", "retroarch"], "Newer cores available: snes9x."])
	r = EmuState.rows("retroarch", ra, {"latest": "1.23", "error": null,
		"cores": {"snes9x": {"latest": "nightly-2026-11-08-cc", "error": null}, "armgba": {"latest": "v1.5", "error": null}}})
	check("state: RetroArch and a core newer: one Update, RetroArch's version first",
		[r.main.button, r.main.description], ["Update", "Update to 1.23 available, about 50 MB. Newer cores too."])
	r = EmuState.rows("retroarch", ra, {"latest": "1.22", "error": null,
		"cores": {"snes9x": {"latest": null, "error": "not on the libretro buildbot today"}, "armgba": {"latest": "v1.5", "error": null}}})
	check("state: a core whose check failed offers no Update and no 'up to date'",
		[r.main.button, r.extra[0].description], ["Open", "Asks upstream whether a newer version is out."])
	var broken := ra.duplicate(true)
	broken.cores.armgba.installed = null
	r = EmuState.rows("retroarch", broken, {})
	check("state: a missing core: Repair (install fetches only what is missing), naming it",
		[r.main.button, r.main.args, r.main.description],
		["Repair", ["install", "retroarch"], "The armgba core is missing: its games will not start. Repair downloads it."])
	var fresh := ra.merged({"installed": null}, true)
	r = EmuState.rows("retroarch", fresh, {})
	check("state: RetroArch not installed: Download as for any emulator (its cores come with it)",
		[r.main.button, r.main.args], ["Download", ["install", "retroarch"]])
	# Its shader presets (catalog "folders"): a device that had RetroArch before them is offered them.
	var shaders := ra.duplicate(true).merged({"folders": {"Shader presets": {"due": true, "size": 52 * 1048576}}}, true)
	r = EmuState.rows("retroarch", shaders, {})
	check("state: installed without its shader presets: Update, naming them and their size",
		[r.main.button, r.main.args, r.main.description],
		["Update", ["install", "retroarch"], "To download: Shader presets, about 52 MB."])
	shaders["folders"]["Shader presets"]["due"] = false
	r = EmuState.rows("retroarch", shaders, {})
	check("state: shader presets in place: Open", [r.main.button, r.main.args], ["Open", []])
	shaders["folders"]["Shader presets"]["due"] = true
	shaders["cores"]["armgba"]["installed"] = null
	r = EmuState.rows("retroarch", shaders, {})
	check("state: a missing core still comes first (Repair fetches both)", r.main.button, "Repair")
	r = EmuState.rows("retroarch", shaders.merged({"installed": null}, true), {})
	check("state: not installed: Download, whatever is due", r.main.button, "Download")
	check("state: an install that changed nothing", EmuState.unchanged(ra, ra.duplicate(true)), true)
	var after := ra.duplicate(true)
	after["cores"]["snes9x"]["installed"] = "nightly-2026-11-08-cc"
	check("state: ... a newer core alone is a change", EmuState.unchanged(ra, after), false)
	var due := ra.duplicate(true).merged({"folders": {"Shader presets": {"due": true, "size": mb}}}, true)
	after = due.duplicate(true)
	after["folders"]["Shader presets"]["due"] = false
	check("state: ... and so are the shader presets alone", EmuState.unchanged(due, after), false)

## Per-emulator options: what the pages offer from options.json, and the choice at each level.
func test_emu_options() -> void:
	var json := JSON.stringify({"files": {"main": {"path": "x.ini", "format": "ini"}},
		"options": [{"id": "aspect", "label": "Aspect ratio", "description": "How the picture fills the screen.",
			"choices": [{"value": "4:3", "label": "4:3", "set": [{"args": ["-a"]}]},
				{"value": "16:9", "label": "16:9 (widescreen)", "set": [{"args": ["-w"]}]}]}]})
	var opts := EmuOptions.parse(json)
	check("options: parsed in order, choices without their actions",
		opts, [{"id": "aspect", "label": "Aspect ratio", "description": "How the picture fills the screen.",
			"choices": [{"value": "4:3", "label": "4:3"}, {"value": "16:9", "label": "16:9 (widescreen)"}]}])
	check("options: none without an options.json", EmuOptions.parse(""), [])
	check("options: an option missing its choices hides them all (never offer what cannot apply)",
		EmuOptions.parse('{"options": [{"id": "a", "label": "A"}]}'), [])
	check("options: not JSON", EmuOptions.parse("{"), [])
	# What the launcher refuses is never offered: a saved value would not apply (or would break the conf).
	var bad_cases := {
		"an id that is the CPUS key": {"id": "CPUS"},
		"an uppercase id": {"id": "Aspect"},
		"an id with =": {"id": "a=b"},
		"an empty value (it is the unset item)": {"choices": [{"value": "", "label": "x", "set": [{"args": ["-x"]}]}]},
		"a value with a space": {"choices": [{"value": "a b", "label": "x", "set": [{"args": ["-x"]}]}]},
		"a value with a newline": {"choices": [{"value": "a\nCPUS=big", "label": "x", "set": [{"args": ["-x"]}]}]},
		"a repeated value": {"choices": [{"value": "a", "label": "x", "set": [{"args": ["-x"]}]},
			{"value": "a", "label": "y", "set": [{"args": ["-y"]}]}]},
		"a choice with nothing to do": {"choices": [{"value": "a", "label": "x", "set": []}]},
		"a choice without set": {"choices": [{"value": "a", "label": "x"}]},
		"a two-line label": {"label": "A\nB"},
	}
	for what in bad_cases:
		var option := {"id": "aspect", "label": "A", "choices": [{"value": "a", "label": "x", "set": [{"args": ["-x"]}]}]}
		option.merge(bad_cases[what], true)
		check("options: refused with " + what, EmuOptions.parse(JSON.stringify({"options": [option]})), [])
	var one := {"id": "aspect", "label": "A", "choices": [{"value": "a", "label": "x", "set": [{"args": ["-x"]}]}]}
	check("options: refused with a repeated option id", EmuOptions.parse(JSON.stringify({"options": [one, one]})), [])
	# An option for some systems (RetroArch's N64 resolution): offered to games of those only.
	var n64 := one.duplicate(true)
	n64.merge({"id": "n64_res", "systems": ["n64"]}, true)
	var some := EmuOptions.parse(JSON.stringify({"options": [one, n64]}))
	check("systems: carried to the pages", some[1].get("systems"), ["n64"])
	check("systems: a game of another system does not get it, one of those does",
		[EmuOptions.for_system(some, "snes").map(func(o): return o["id"]), EmuOptions.for_system(some, "n64").map(func(o): return o["id"])],
		[["aspect"], ["aspect", "n64_res"]])
	for wrong in ["n64", [], ["../n64"], [3]]:
		var bad := n64.duplicate(true)
		bad["systems"] = wrong
		check("systems: refused when %s" % str(wrong), EmuOptions.parse(JSON.stringify({"options": [bad]})), [])
	write(OS.get_environment("XDG_CONFIG_HOME") + "/../data/fakeemu/options.json", json)
	check("options: read from <data dir>/<emulator>/options.json",
		EmuOptions.options_for("fakeemu", OS.get_environment("XDG_CONFIG_HOME") + "/../data").size(), 1)
	# Every options.json the image ships: the pages offer it in full (emuopts loads them in test-emuopts.sh).
	var data_dir := "$ROOT/rootfs/overlay/usr/share/retroforge/emulators"
	for emu in DirAccess.get_directories_at(data_dir):
		var path := data_dir.path_join(emu).path_join("options.json")
		if FileAccess.file_exists(path):
			var raw = JSON.parse_string(FileAccess.get_file_as_string(path))
			check("image %s/options.json: every option offered" % emu, EmuOptions.options_for(emu, data_dir).size(), raw["options"].size())
	check("options: an emulator without options.json has none",
		EmuOptions.options_for("nope", OS.get_environment("XDG_CONFIG_HOME") + "/../data"), [])
	var aspect: Dictionary = opts[0]
	check("emulator level: the emulator's own setting first, then the choices",
		EmuOptions.emulator_items(aspect), PackedStringArray(["Emulator's setting", "4:3", "16:9 (widescreen)"]))
	check("game level: the emulator's choice named in the default",
		EmuOptions.game_items(aspect, "16:9"), PackedStringArray(["Emulator default (16:9 (widescreen))", "4:3", "16:9 (widescreen)"]))
	check("game level: no emulator choice",
		EmuOptions.game_items(aspect, "")[0], "Emulator default (emulator's setting)")
	check("items stand for: unset, then each value", EmuOptions.values(aspect), ["", "4:3", "16:9"])
	check("a saved value selects its item", EmuOptions.index_of(aspect, "16:9"), 2)
	check("an unknown saved value selects unset", EmuOptions.index_of(aspect, "21:9"), 0)
	check("conf: the option id is the key, last line wins",
		EmuOptions.conf_choice("aspect=4:3\nCPUS=big\naspect=16:9\n", aspect), "16:9")
	check("conf: a value the option does not have reads as unset", EmuOptions.conf_choice("aspect=21:9\n", aspect), "")
	# An option with a default (the picture-sized window, On): no "Emulator's setting" item, and the
	# default is what is selected, and named, when nothing is saved.
	var raw_sized := {"id": "picture_window", "label": "Picture-sized window", "default": "on", "choices": [
		{"value": "on", "label": "On", "set": [{"window_size": true}]},
		{"value": "off", "label": "Off", "set": [{"window_size": false}]}]}
	var sized: Dictionary = EmuOptions.parse(JSON.stringify({"options": [raw_sized]}))[0]
	check("default: the emulator level offers the choices only",
		[EmuOptions.emulator_items(sized), EmuOptions.emulator_values(sized)], [PackedStringArray(["On", "Off"]), ["on", "off"]])
	check("default: selected when nothing, or an unknown value, is saved; a saved choice wins",
		[EmuOptions.emulator_index(sized, ""), EmuOptions.emulator_index(sized, "maybe"), EmuOptions.emulator_index(sized, "off")], [0, 0, 1])
	check("default: the game level names it", EmuOptions.game_items(sized, ""), PackedStringArray(["Emulator default (On)", "On", "Off"]))
	check("default: ... or the emulator's choice", EmuOptions.game_items(sized, "off")[0], "Emulator default (Off)")
	check("default: the game level keeps its unset item", EmuOptions.values(sized), ["", "on", "off"])
	check("no default: the emulator level's items and values line up",
		[EmuOptions.emulator_values(aspect), EmuOptions.emulator_index(aspect, "16:9"), EmuOptions.emulator_index(aspect, "x")], [["", "4:3", "16:9"], 2, 0])
	for wrong in ["maybe", true, ""]:
		check("default: refused when it is not a choice (%s)" % str(wrong),
			EmuOptions.parse(JSON.stringify({"options": [raw_sized.merged({"default": wrong}, true)]})), [])
	var rom := "/home/player/roms/psx/Crash Team Racing (USA).chd"
	check("emulator choice: unset at first", EmuOptions.emulator_choice("duckstation", aspect), "")
	EmuOptions.set_emulator_choice("duckstation", aspect, "4:3")
	LaunchArgs.set_emulator_fast_cores("duckstation", true)
	check("emulator choice: saved beside CPUS", FileAccess.get_file_as_string(LaunchArgs.player_conf_path("duckstation")),
		"aspect=4:3\nCPUS=big\n")
	EmuOptions.set_game_choice("psx", rom, aspect, "16:9")
	check("game choice: in the game's conf", EmuOptions.game_choice("psx", rom, aspect), "16:9")
	EmuOptions.set_game_choice("psx", rom, aspect, "")
	check("game choice: back to the emulator default, no file left", FileAccess.file_exists(LaunchArgs.game_conf_path("psx", rom)), false)
	LaunchArgs.set_game_cpus("psx", rom, "big")
	EmuOptions.set_game_choice("psx", rom, aspect, "16:9")
	EmuOptions.set_game_choice("psx", rom, aspect, "")
	check("game choice: clearing an option keeps the game's CPUS line",
		FileAccess.get_file_as_string(LaunchArgs.game_conf_path("psx", rom)), "CPUS=big\n")
	LaunchArgs.set_game_cpus("psx", rom, "")
	write(LaunchArgs.game_conf_path("psx", rom), "# mine\naspect=4:3\nother=1\naspect=21:9\n")
	EmuOptions.set_game_choice("psx", rom, aspect, "16:9")
	check("game choice: other lines kept, repeated lines collapse to one",
		FileAccess.get_file_as_string(LaunchArgs.game_conf_path("psx", rom)), "# mine\nother=1\naspect=16:9\n")
	DirAccess.remove_absolute(LaunchArgs.game_conf_path("psx", rom))
	EmuOptions.set_emulator_choice("duckstation", aspect, "")
	LaunchArgs.set_emulator_fast_cores("duckstation", false)
	check("emulator choice: back to the emulator's setting", EmuOptions.emulator_choice("duckstation", aspect), "")


## The Steam games, from the signed-in client's own files (library_steam.gd, steam_apps.gd): no
## second sign-in, as the OGUI Steam plugin's steamcmd needs. Which games is steam-library's to say
## (tests/test-steam-library.sh); here its JSON, an install's progress, launching, art and rescans.
func acf(appid: String, name: String, flags: int, dir: String, extra := "") -> String:
	var nested := '\t"UserConfig"\n\t{\n\t\t"StateFlags"\t\t"999"\n\t}\n'
	var top := '\t"appid"\t\t"%s"\n\t"name"\t\t"%s"\n\t"StateFlags"\t\t"%d"\n\t"installdir"\t\t"%s"\n' % [appid, name, flags, dir]
	return '"AppState"\n{\n' + nested + top + extra + '}\n'

func test_steam_apps() -> void:
	var root := "$T/steam"
	var sd := "$T/sdcard/SteamLibrary"
	var apps := root + "/steamapps"
	write(apps + "/libraryfolders.vdf", '"libraryfolders"\n{\n\t"0"\n\t{\n\t\t"path"\t\t"%s"\n\t\t"apps"\n\t\t{\n\t\t\t"1145360"\t\t"1"\n\t\t}\n\t}\n\t"1"\n\t{\n\t\t"path"\t\t"%s/"\n\t}\n}\n' % [root, sd])
	write(apps + "/appmanifest_1145360.acf", acf("1145360", "Hades", 4, "Hades"))
	check("steam: library folders are the client's root, then libraryfolders.vdf's other paths, once",
		SteamApps.library_dirs(root), PackedStringArray([root, sd]))
	var games := SteamApps.parse_library('{"games": [{"appid": 1145360, "name": "Hades", "installed": true, "dir": "/x/Hades"}, {"appid": 413150, "name": "Stardew Valley", "installed": false, "dir": ""}, {"appid": "x", "name": "No Id"}, {"appid": 9, "name": ""}], "owned_known": true}')
	check("steam library: steam-library's games, installed or not; an entry without an id or a name dropped",
		games, [{"appid": 1145360, "name": "Hades", "installed": true, "dir": "/x/Hades"}, {"appid": 413150, "name": "Stardew Valley", "installed": false, "dir": ""}])
	check("steam library: anything that is not its JSON is no games",
		[SteamApps.parse_library(""), SteamApps.parse_library("[1]"), SteamApps.parse_library('{"games": 3}')], [[], [], []])
	write(sd + "/steamapps/appmanifest_268910.acf", acf("268910", "Cuphead", 1026, "Cuphead", '\t"BytesToDownload"\t\t"4000"\n\t"BytesDownloaded"\t\t"1000"\n'))
	check("steam install: progress from the manifest, in any library folder (a nested section's flags are not the app's)",
		SteamApps.app_state(root, 268910), {"flags": 1026, "done": 1000, "total": 4000, "to_stage": 0})
	check("steam install: no manifest yet, no state", SteamApps.app_state(root, 413150), {})
	check("steam install: done once fully installed with nothing still going",
		[SteamApps.install_complete(4), SteamApps.install_complete(6), SteamApps.install_complete(1026), SteamApps.install_complete(4 | 0x100000), SteamApps.install_complete(0)],
		[true, false, false, false, false])
	var dl := {"flags": 1026, "done": 100, "total": 1000, "to_stage": 2000}
	check("steam install: progress is the manifest's, or the client's writes of the bytes to stage when more (Steam writes the manifest only at the start and the end)",
		[SteamApps.install_progress(dl, 0), SteamApps.install_progress(dl, 1000), SteamApps.install_progress(dl, -5),
		 SteamApps.install_progress({"flags": 1026, "done": 0, "total": 1000, "to_stage": 0}, 500)],
		[0.1, 0.5, 0.1, 0.5])
	check("steam install: below 1 until the manifest says installed, 1 once it does, 0 without a manifest",
		[SteamApps.install_progress(dl, 5000), SteamApps.install_progress({"flags": 4, "done": 0, "total": 0, "to_stage": 0}, 0), SteamApps.install_progress({}, 900)],
		[0.99, 1.0, 0.0])
	write("$T/pid/proc/4242/io", "rchar: 10\nwchar: 20\nsyscr: 1\nsyscw: 2\nread_bytes: 30\nwrite_bytes: 18979475456\ncancelled_write_bytes: 0\n")
	check("steam client: the bytes a process has written (/proc/<pid>/io), -1 when unreadable or no process",
		[SteamApps.written(4242, "$T/pid/proc"), SteamApps.written(4243, "$T/pid/proc"), SteamApps.written(0, "$T/pid/proc")],
		[18979475456, -1, -1])
	write("$T/pid/steam/.steam/steam.pid", "4242\n")
	write("$T/pid/proc/4242/comm", "steam\n")
	write("$T/pid/other/.steam/steam.pid", "4243\n")
	write("$T/pid/proc/4243/comm", "bash\n")
	write("$T/pid/gone/.steam/steam.pid", "4244\n")
	write("$T/pid/junk/.steam/steam.pid", "x\n")
	check("steam client: its PID while steam.pid names a live process called steam, else 0",
		[SteamApps.client_pid("$T/pid/steam", "$T/pid/proc"), SteamApps.client_pid("$T/pid/other", "$T/pid/proc")], [4242, 0])
	check("steam client: running while steam.pid names a live process called steam (an install it has queued is followed)",
		[SteamApps.client_running("$T/pid/steam", "$T/pid/proc"), SteamApps.client_running("$T/pid/none", "$T/pid/proc"),
		 SteamApps.client_running("$T/pid/other", "$T/pid/proc"), SteamApps.client_running("$T/pid/gone", "$T/pid/proc"),
		 SteamApps.client_running("$T/pid/junk", "$T/pid/proc")],
		[true, false, false, false, false])
	check("steam: launched as the OGUI Steam plugin does, with the rungameid OGUI takes the app id from",
		SteamApps.launch_args(1145360),
		PackedStringArray(["-gamepadui", "-steamos3", "-steampal", "-steamdeck", "-silent", "steam://rungameid/1145360"]))
	check("steam: the app a launch starts, from its rungameid: ours, a Steam shortcut's, the Steam plugin's; none otherwise",
		[SteamApps.appid_of(SteamApps.launch_args(1145360)), SteamApps.appid_of(PackedStringArray(["-silent", "steam://rungameid/413150"])),
		 SteamApps.appid_of(PackedStringArray(["steam://open/bigpicture"])), SteamApps.appid_of(PackedStringArray(["steam://rungameid/x"])), SteamApps.appid_of(PackedStringArray())],
		[1145360, 413150, 0, 0, 0])
	check("steam: an install or uninstall opens Steam's own UI at the steam:// URI, not silent",
		SteamApps.ui_args("steam://install/413150"),
		PackedStringArray(["-gamepadui", "-steamos3", "-steampal", "-steamdeck", "steam://install/413150"]))
	check("steam client: not installed without the client's arm64 binary", SteamApps.client_installed(root), false)
	write(root + "/steamrtarm64/steam", "elf")
	check("steam client: not installed while the x86 guest is missing", SteamApps.client_installed(root), false)
	OS.set_environment("RETROFORGE_STEAM_X86_GUEST", "0")
	check("steam client: installed without the x86 guest when it is off", SteamApps.client_installed(root), true)
	OS.set_environment("RETROFORGE_STEAM_X86_GUEST", "")
	write("$T/retroforge/fex-guest/current", "1")
	check("steam client: installed with the x86 guest beside the client's folder", SteamApps.client_installed(root), true)
	OS.set_environment("XDG_CACHE_HOME", "$T/cache")
	check("steam client: no install running without steam-install's progress file", SteamApps.install_running(), false)
	write("$T/cache/retroforge/steam-install-steam-client.progress", "63\n")
	check("steam client: its install running while the progress file is there (Main menu > Steam hidden)",
		SteamApps.install_running(), true)
	OS.set_environment("XDG_CACHE_HOME", "$T/cache-old")
	check("steam client: not for a progress file from before this boot (an install cut off)", SteamApps.install_running(), false)
	OS.set_environment("XDG_CACHE_HOME", "")
	var cache := root + "/appcache/librarycache"
	write(cache + "/1145360/library_600x900.jpg", "p")
	write(cache + "/1145360/0a1b2c/logo.png", "l")
	write(cache + "/268910_header.jpg", "h")
	check("steam art: the client's cached art per OGUI layout: in the app's folder, one folder down, or flat (older clients)",
		[SteamApps.art_path(root, 1145360, 0), SteamApps.art_path(root, 1145360, 3), SteamApps.art_path(root, 268910, 1)],
		[cache + "/1145360/library_600x900.jpg", cache + "/1145360/0a1b2c/logo.png", cache + "/268910_header.jpg"])
	check("steam art: none cached, or a layout OGUI does not have: none",
		[SteamApps.art_path(root, 268910, 2), SteamApps.art_path(root, 1145360, 7)], ["", ""])
	# Valve's CDN, played by a folder: <cdn>/<appid>/<file>.
	var cdn := "$T/cdn"
	var art := "$T/steam-art"
	OS.set_environment("RETROFORGE_STEAM_ART_CDN", "file://" + cdn)
	write(cdn + "/413150/library_600x900.jpg", "card")
	var got := SteamApps.fetch_art(art, 413150, 0)
	check("steam art fetch: an owned game's card art from Valve's CDN, kept in the cache",
		[got, FileAccess.get_file_as_string(got)], [art + "/413150/library_600x900.jpg", "card"])
	DirAccess.remove_absolute(cdn + "/413150/library_600x900.jpg")
	check("steam art fetch: kept art is not fetched again", SteamApps.fetch_art(art, 413150, 0), art + "/413150/library_600x900.jpg")
	check("steam art fetch: art the CDN does not have: none, and a mark", [SteamApps.fetch_art(art, 413150, 3), FileAccess.file_exists(art + "/413150/logo.png.missing")], ["", true])
	write(cdn + "/413150/logo.png", "logo")
	check("steam art fetch: not asked again for a day", SteamApps.fetch_art(art, 413150, 3), "")
	check("steam art fetch: no app id or no such layout: nothing asked", [SteamApps.fetch_art(art, 0, 0), SteamApps.fetch_art(art, 413150, 9)], ["", ""])
	OS.set_environment("RETROFORGE_STEAM_ART_CDN", "http://127.0.0.1:9")
	check("steam art fetch: an unreachable CDN (a network stall): none, no mark, asked again next time",
		[SteamApps.fetch_art(art, 413150, 2), FileAccess.file_exists(art + "/413150/library_hero.jpg.missing")], ["", false])
	write(cache + "/2073850/bde08dae/library_capsule.jpg", "c")
	check("steam art: the newer cache's portrait (library_capsule.jpg, in a hashed folder)",
		SteamApps.art_path(root, 2073850, 0), cache + "/2073850/bde08dae/library_capsule.jpg")
	OS.set_environment("RETROFORGE_STEAM_ART_CDN", "")
	var watch = SteamWatch.new().watch_steam(root)
	check("steam rescan: nothing before OGUI's first library load", [watch.poll(false), watch.poll(false)], [false, false])
	watch.mark_loaded()
	check("steam rescan: nothing while the client's files match the library", [watch.poll(false), watch.poll(false)], [false, false])
	write(sd + "/steamapps/appmanifest_413150.acf", acf("413150", "Stardew Valley", 4, "Stardew Valley"))
	check("steam rescan: a game installed (another library folder too) is due once two polls agree",
		[watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	write(root + "/appcache/packageinfo.vdf", "licenses")
	check("steam rescan: a new license in the client's cache (a game bought elsewhere) is due",
		[watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	var shards := root + "/appcache/appinfo"
	write(shards + "/appinfo_00.vdf", "apps")
	OS.execute("touch", ["-d", "@1700000000", shards])  # Godot's mtimes are whole seconds
	check("steam rescan: the current client's app cache shards appearing is due",
		[watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	write(shards + "/appinfo_00.vdf.tmp", "apps, more")
	DirAccess.rename_absolute(shards + "/appinfo_00.vdf.tmp", shards + "/appinfo_00.vdf")
	check("steam rescan: a shard written aside and renamed in, as the client does, is due (the folder's mtime)",
		[watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	DirAccess.remove_absolute(apps + "/appmanifest_1145360.acf")
	check("steam rescan: never while a game (or Steam's UI) runs", [watch.poll(true), watch.poll(true)], [false, false])
	check("steam rescan: an uninstall is due after it", [watch.poll(false), watch.poll(false)], [false, true])
	# chiaki-ng's install (chiaki_watch.gd, plan chiaki-ng D1): downloaded or removed from Apps, the
	# PlayStation tab shows or hides.
	var chiaki := root + "/emulators/chiaki-ng"
	var cw = ChiakiWatch.new().watch_chiaki(chiaki)
	cw.mark_loaded()
	check("chiaki rescan: not installed: nothing due", [cw.poll(false), cw.poll(false)], [false, false])
	write(chiaki + "/v1.10.1.AppImage", "appimage")
	check("chiaki rescan: a download not yet switched to (no current link): nothing due", [cw.poll(false), cw.poll(false)], [false, false])
	OS.execute("ln", ["-s", "v1.10.1.AppImage", chiaki + "/current"])
	check("chiaki rescan: installed (retroforge-emu's current link) is due once two polls agree",
		[cw.poll(false), cw.poll(false)], [false, true])
	cw.mark_loaded()
	check("chiaki rescan: nothing more while it stays installed", [cw.poll(false), cw.poll(false)], [false, false])
	DirAccess.remove_absolute(chiaki + "/v1.10.1.AppImage")
	check("chiaki rescan: never while a game (chiaki-ng itself) runs; a removal (dangling link) is due after it",
		[cw.poll(true), cw.poll(true), cw.poll(false), cw.poll(false)], [false, false, false, true])
	check("chiaki rescan: chiaki-ng's folder is ~/emulators/chiaki-ng (retroforge-emu)",
		ChiakiWatch.default_dir(), OS.get_environment("HOME").path_join("emulators/chiaki-ng"))

func write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	f.store_string(text)
	f.close()

func append(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.READ_WRITE)
	f.seek_end()
	f.store_string(text)
	f.close()

## Automatic rescan: ROMs copied over SMB only showed after Refresh Library or a restart.
func test_rom_watch() -> void:
	var roms := "$T/roms"
	write(roms + "/psx/A.chd", "aaaa")
	var watch = RomWatch.new().setup(roms, ["psx", "ps2"])
	check("rescan: nothing before OGUI's first library load", [watch.poll(false), watch.poll(false)], [false, false])
	watch.mark_loaded()
	check("rescan: nothing while the folders match the library", [watch.poll(false), watch.poll(false)], [false, false])
	write(roms + "/psx/B.chd", "bb")
	check("rescan: a new ROM waits one poll (copy may still run)", watch.poll(false), false)
	check("rescan: then it is due once two polls agree", watch.poll(false), true)
	watch.mark_loaded()
	check("rescan: not again after the reload", watch.poll(false), false)
	write(roms + "/psx/C.chd", "c")
	watch.poll(false)
	append(roms + "/psx/C.chd", "cc")
	check("rescan: a file still growing keeps it waiting", watch.poll(false), false)
	check("rescan: due once the file stopped growing", watch.poll(false), true)
	watch.mark_loaded()
	OS.execute("touch", ["-d", "@1000000000", roms + "/psx/C.chd"])
	watch.poll(false)
	OS.execute("touch", ["-d", "@1000000100", roms + "/psx/C.chd"])
	check("rescan: same size but a new mtime (SMB copy into a preallocated file) keeps it waiting", watch.poll(false), false)
	check("rescan: due once the mtime settled", watch.poll(false), true)
	watch.mark_loaded()
	DirAccess.remove_absolute(roms + "/psx/A.chd")
	check("rescan: a deleted ROM is due too", [watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	write(roms + "/ps2/J.iso", "j")
	check("rescan: a system folder created later is watched", [watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	write(roms + "/gc/G.iso", "g")
	write(roms + "/psx/sub/D.chd", "d")
	check("rescan: other folders and subfolders are not ROMs", [watch.poll(false), watch.poll(false)], [false, false])
	write(roms + "/psx/E.chd", "e")
	check("rescan: never while a game runs", [watch.poll(false), watch.poll(true), watch.poll(true)], [false, false, false])
	check("rescan: after the game, two settled polls again", [watch.poll(false), watch.poll(false)], [false, true])
	write(roms + "/psx/F.chd", "f")
	watch.mark_loaded()
	check("rescan: a ROM copied between our scan and library_loaded is still picked up",
		[watch.poll(false), watch.poll(false)], [false, true])
GD
  # steam-install's progress file from before this boot (install_running).
  mkdir -p "$T/cache-old/retroforge"; echo 63 >"$T/cache-old/retroforge/steam-install-steam-client.progress"
  touch -d '2000-01-01 00:00:00' "$T/cache-old/retroforge/steam-install-steam-client.progress"
  out="$(XDG_CONFIG_HOME="$T/config" "$GODOT" --headless --script "$T/names_test.gd" 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed: $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
  # Godot exits 0 when a preloaded script does not compile: the checks using it just never run.
  if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
    bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
  fi

  # time_zones.gd reads /usr/share/zoneinfo itself (Godot never rereads /etc/localtime); Python's
  # zoneinfo, over the same files, is the reference. The image's tzdata when there is a base here.
  CASE="time zones"
  ZONEINFO="$ROOT/work/base/usr/share/zoneinfo"
  [ -f "$ZONEINFO/zonenow.tab" ] || ZONEINFO=/usr/share/zoneinfo
  if [ ! -f "$ZONEINFO/zonenow.tab" ]; then
    printf '  skip %s -- no tzdata with a zonenow.tab\n' "$CASE"
  else
    mkdir -p "$T/zones"
    PYTHONTZPATH="$ZONEINFO" python3 - "$ZONEINFO" >"$T/zones/offsets" <<'PY2' || bad "could not compute the reference offsets"
import sys, datetime, zoneinfo
zones = [l.split("\t")[2].strip() for l in open(sys.argv[1] + "/zonenow.tab") if not l.startswith("#")]
for z in zones + ["UTC", "Europe/Brussels"]:
    # Now-ish in every season up to the last years of the files' tables, and before and after a switch.
    for t in (0, 1774745999, 1774746000, 1782000000, 1792889999, 1792890000, 1798000000, 1988000000, 2100000000):
        off = datetime.datetime.fromtimestamp(t, zoneinfo.ZoneInfo(z)).utcoffset()
        print(z, t, int(off.total_seconds()), sep="\t")
PY2
    cat >"$T/zones_test.gd" <<GD
extends SceneTree

const TimeZones := preload("$SRC/time_zones.gd")
const ZONEINFO := "$ZONEINFO"
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _init() -> void:
	var wrong := []
	var lines := FileAccess.get_file_as_string("$T/zones/offsets").split("\n", false)
	for line in lines:
		var p := line.split("\t")
		var got: int = TimeZones.offset_at(TimeZones.read(ZONEINFO, p[0]), int(p[1]))
		if got != int(p[2]):
			wrong.append([p[0], p[1], got, int(p[2])])
	check("%d offsets are Python zoneinfo's" % lines.size(), [lines.size() > 500, wrong], [true, []])
	check("no such zone: UTC", TimeZones.offset_at(TimeZones.read(ZONEINFO, "Nowhere/Else"), 0), 0)
	check("not a zone file: UTC", TimeZones.offset_at(TimeZones.read(ZONEINFO, "zonenow.tab"), 0), 0)
	check("a cut-off zone file: UTC", TimeZones.offset_at(TimeZones.read(ZONEINFO, "Europe/Paris").slice(0, 60), 1782000000), 0)
	check("offset text", [TimeZones.offset_text(0), TimeZones.offset_text(3600), TimeZones.offset_text(-12600), TimeZones.offset_text(20700)],
		["UTC+00:00", "UTC+01:00", "UTC-03:30", "UTC+05:45"])
	check("zone of a localtime link", [TimeZones.zone_of_link("../usr/share/zoneinfo/Europe/Brussels"), TimeZones.zone_of_link("/usr/share/zoneinfo/UTC"), TimeZones.zone_of_link(""), TimeZones.zone_of_link("/somewhere/else")],
		["Europe/Brussels", "UTC", "UTC", "UTC"])
	check("table: comments and short lines are skipped",
		TimeZones.parse_table("# c\nXX\t+4852+00220\tEurope/Paris\tcentral Europe (CET/CEST)\n\nbad line\nXX\t+3736-00853\tPacific/Niue\tNiue\nXX\t+1\tAmerica/New_York\n"),
		[{"zone": "Europe/Paris", "name": "Paris - central Europe (CET/CEST)"}, {"zone": "Pacific/Niue", "name": "Niue"}, {"zone": "America/New_York", "name": "New York"}])
	var winter: Array = TimeZones.choices(ZONEINFO, "Europe/Paris", 1798000000)
	var zones := winter.map(func(c): return c["zone"])
	check("choices: UTC is one, each zone once", [zones.has("UTC"), zones.size() > 80, zones.all(func(z): return zones.count(z) == 1)], [true, true, true])
	check("choices: from west to east", range(1, winter.size()).all(func(i): return winter[i - 1]["offset"] <= winter[i]["offset"]), true)
	check("choices: labelled with the offset in force", winter[zones.find("Europe/Paris")]["label"], "UTC+01:00  Paris - central Europe (CET/CEST)")
	var summer: Array = TimeZones.choices(ZONEINFO, "Europe/Paris", 1782000000)
	check("choices: and in summer", summer[summer.map(func(c): return c["zone"]).find("Europe/Paris")]["label"], "UTC+02:00  Paris - central Europe (CET/CEST)")
	var ssh: Array = TimeZones.choices(ZONEINFO, "Europe/Brussels", 1798000000)
	check("choices: a zone set elsewhere that the table lacks is listed too",
		[ssh.size(), ssh.filter(func(c): return c["zone"] == "Europe/Brussels").map(func(c): return c["label"])], [winter.size() + 1, ["UTC+01:00  Europe/Brussels"]])
	check("choices: no tzdata, only the current zone and UTC", TimeZones.choices("/nonexistent", "UTC", 0).size(), 1)
	check("local time", TimeZones.local_time(TimeZones.read(ZONEINFO, "Asia/Kathmandu"), 1782000000), Time.get_datetime_dict_from_unix_time(1782000000 + 20700))
	quit(failed)
GD
    out="$(XDG_CONFIG_HOME="$T/config" timeout 120 "$GODOT" --headless --script "$T/zones_test.gd" 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi
  fi

  # scrape_runner.gd runs /usr/bin/retroforge-scrape on a worker thread; here against a fake tool
  # that behaves like it (progress lines, a JSON summary, warnings on stderr, an exit code). Its
  # signals arrive over frames, so this is a script of its own that awaits them.
  CASE="scrape runner"
  cat >"$T/fake-scrape" <<'SH'
#!/bin/bash
# $FAKE_MODE: ok | quota | login (reads the password on stdin) | slow (until SIGTERM)
printf '%s\n' "$*" > "$FAKE_ARGS"
printf '%s\n' "$*" >> "${FAKE_LOG:-/dev/null}"
case $FAKE_MODE in
  rom) echo "100%"; echo '{"scraped": 1, "not_found": 0, "skipped": 0, "failed": 0, "quota_left": 9}'; exit 0 ;;
  lost) echo "100%"; echo '{"scraped": 0, "not_found": 0, "skipped": 0, "failed": 1, "quota_left": 9}'; exit 0 ;;
  login) read -r pw; [ "$pw" = pw-secret ] && exit 0; echo "retroforge-scrape: ScreenScraper refused the player's login" >&2; exit 7 ;;
  slow) trap 'echo "{\"scraped\": 1, \"not_found\": 0, \"skipped\": 0, \"failed\": 0, \"quota_left\": 9}"; echo "retroforge-scrape: cancelled" >&2; exit 5' TERM
        echo "10%"; while :; do sleep 0.1; done ;;
esac
for i in $(seq 1 3000); do echo "retroforge-scrape: warning: $i: no image (200 text/html)" >&2; done
echo "50%"; echo "100%"
echo '{"scraped": 3, "not_found": 1, "skipped": 5, "failed": 1, "quota_left": 9000}'
[ "$FAKE_MODE" = quota ] && { echo "retroforge-scrape: ScreenScraper's daily request quota is used up: try again tomorrow" >&2; exit 6; }
exit 0
SH
  chmod +x "$T/fake-scrape"
  cat >"$T/runner_test.gd" <<GD
extends SceneTree

const ScrapeRunner := preload("$SRC/scrape_runner.gd")
const ArtFetch := preload("$SRC/art_fetch.gd")
const SharedArt := preload("$SRC/shared_art.gd")
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run()

func job(mode: String, args: Array, stdin_text := "", cancel_at := -1) -> Dictionary:
	OS.set_environment("FAKE_MODE", mode)
	OS.set_environment("FAKE_ARGS", "$T/fake-args")
	var r := ScrapeRunner.new()
	r.tool = "$T/fake-scrape"
	var seen: Array[int] = []
	r.progressed.connect(func(p: int) -> void:
		seen.append(p)
		if p == cancel_at:
			r.cancel())
	check(mode + ": starts", r.start(args, stdin_text), true)
	check(mode + ": a second start while running is refused", r.start(args), false)
	var res: Array = await r.finished
	return {"code": res[0], "summary": res[1], "error": res[2], "seen": seen, "running": r.running}

func run() -> void:
	check("line: progress", ScrapeRunner.parse_line("42%"), {"percent": 42})
	check("line: the summary (JSON numbers are floats)", ScrapeRunner.parse_line('{"scraped": 1}'), {"summary": {"scraped": 1.0}})
	check("line: anything else is ignored", [ScrapeRunner.parse_line("x"), ScrapeRunner.parse_line("101%"), ScrapeRunner.parse_line("[1]")], [{}, {}, {}])
	check("summary text", ScrapeRunner.summary_text({"scraped": 3, "not_found": 1, "skipped": 5, "failed": 1}),
		"Art for 3 games. 1 not found on ScreenScraper. 1 failed: try again later.")
	check("summary text: nothing new", ScrapeRunner.summary_text({"scraped": 0, "not_found": 0, "skipped": 5, "failed": 0}), "No new art: every game is up to date.")
	check("failure: no developer login in this build", "cannot scrape" in ScrapeRunner.failure_text(9, ""), true)
	check("failure: login refused", "user name or password" in ScrapeRunner.failure_text(7, ""), true)
	check("failure: network", "network" in ScrapeRunner.failure_text(3, "retroforge-scrape: ScreenScraper unreachable (curl exit 6)"), true)
	check("failure: quota and closed say the tool's own reason, without its prefix",
		[ScrapeRunner.failure_text(6, "retroforge-scrape: warning: x\nretroforge-scrape: ScreenScraper's daily request quota is used up: try again tomorrow"),
		 ScrapeRunner.failure_text(8, "retroforge-scrape: ScreenScraper is closed for maintenance")],
		["ScreenScraper's daily request quota is used up: try again tomorrow", "ScreenScraper is closed for maintenance"])
	check("failure: cancelled", ScrapeRunner.failure_text(5, "retroforge-scrape: cancelled"), "Cancelled.")

	var a := await job("ok", ["run", "--all"])
	check("ok: exit 0, progress in order, the summary", [a.code, a.seen, a.summary.get("scraped")], [0, [50, 100], 3.0])
	check("ok: arguments reach the tool", FileAccess.get_file_as_string("$T/fake-args").strip_edges(), "run --all")
	check("ok: 3,000 warnings on stderr did not stall it, and are not the error", a.error, "")
	check("ok: not running any more", a.running, false)
	var b := await job("quota", ["run"])
	check("quota: exit 6 with the tool's last stderr line", [b.code, b.error], [6, "retroforge-scrape: ScreenScraper's daily request quota is used up: try again tomorrow"])
	var c := await job("login", ["login", "good"], "pw-secret")
	check("login: the password goes on stdin", c.code, 0)
	check("login: never in the arguments", FileAccess.get_file_as_string("$T/fake-args").strip_edges(), "login good")
	var d := await job("login", ["login", "good"], "wrong")
	check("login: refused is exit 7", d.code, 7)
	var e := await job("slow", ["run"], "", 10)
	check("cancel: SIGTERM, the tool's summary and exit 5", [e.code, e.summary.get("scraped"), e.seen], [5, 1.0, [10]])
	var r := ScrapeRunner.new()
	r.tool = "$T/no-such-tool"
	r.start(["run"])
	var f: Array = await r.finished
	check("a tool that cannot start: exit -1", f[0], -1)
	await test_art_fetch()
	await test_shared_art()
	quit(1 if failed else 0)

# shared_art.gd: one texture per art file for every card showing it, held only while a card holds it.
func test_shared_art() -> void:
	var art := SharedArt.new()
	var src := "$T/shared-art.png"
	Image.create(4, 6, false, Image.FORMAT_RGBA8).save_png(src)
	var decodes := []
	var job := func() -> Image:
		decodes.append(1)
		return Image.load_from_file(src)
	var both := []
	var ask := func() -> void: both.append(await art.texture("card:" + src, src, job))
	ask.call()
	ask.call()
	while both.size() < 2:
		await process_frame
	check("shared art: two cards asking at once get one texture, decoded once",
		[both[0] != null, both[0] == both[1], decodes.size()], [true, true, 1])
	var held: Texture2D = both[0]
	both.clear()
	var later: Texture2D = await art.texture("card:" + src, src, job)
	check("shared art: a later card gets the one a card still holds", [later == held, decodes.size()], [true, 1])
	later = null
	held = null
	var fresh: Texture2D = await art.texture("card:" + src, src, job)
	check("shared art: once no card holds it, the file is decoded again", [fresh != null, decodes.size()], [true, 2])
	var marked_job := func() -> Image:
		var image := Image.load_from_file(src)
		image.set_meta("lossy", true)
		return image
	var marked: Texture2D = await art.texture("file:" + src, src, marked_job)
	check("shared art: what the decode marked (load_art) is on the texture", marked.get_meta("lossy", false) if marked else null, true)
	marked = null
	OS.execute("touch", ["-m", "-d", "2001-01-01", src])
	var newer: Texture2D = await art.texture("card:" + src, src, job)
	check("shared art: a changed file is decoded again, while a card holds the old one", [newer != fresh, decodes.size()], [true, 3])
	var none: Texture2D = await art.texture("card:none", "$T/none.png", func() -> Image: return null)
	check("shared art: no image, no texture", none, null)

# art_fetch.gd: a card of a ROM with no art fetches it (run --rom) and awaits it, as Steam's do.
func fetcher(mode: String, allowed := true) -> ArtFetch:
	OS.set_environment("FAKE_MODE", mode)
	var a := ArtFetch.new()
	a.runner.tool = "$T/fake-scrape"
	a.cache_path = "$T/scrape.json"
	a.allowed = func() -> bool: return allowed
	return a

func runs() -> PackedStringArray:
	var text := FileAccess.get_file_as_string("$T/fake-log").strip_edges()
	return PackedStringArray() if text == "" else text.split("\n")

func test_art_fetch() -> void:
	OS.set_environment("FAKE_LOG", "$T/fake-log")
	FileAccess.open("$T/scrape.json", FileAccess.WRITE).store_string('{"roms": {"snes/Known.zip": {"status": "not_found"}}}')
	check("fetch: the key is the tool's (system/file, a game folder's name)",
		[ArtFetch.key_of("snes", "/r/snes/A (USA).zip"), ArtFetch.key_of("ps3", "/r/ps3/Game/")], ["snes/A (USA).zip", "ps3/Game"])
	var a := fetcher("rom")
	await a.fetch("snes", "/r/snes/New.zip")
	check("fetch: a ROM never tried is scraped, alone, and awaited", runs(), PackedStringArray(["run --rom /r/snes/New.zip"]))
	await a.fetch("snes", "/r/snes/Known.zip")
	await a.fetch("ports", "/r/ports/Port.sh")
	check("fetch: not a ROM the tool already tried, nor a port (PortMaster's art)", runs().size(), 1)
	a.fetch("snes", "/r/snes/Twice.zip")
	a.fetch("snes", "/r/snes/Twice.zip")
	a.fetch("snes", "/r/snes/Other.zip")
	while not a._pending.is_empty():
		await a.fetched
	check("fetch: a ROM asked for twice runs once; one run at a time, in order", runs().slice(1),
		PackedStringArray(["run --rom /r/snes/Twice.zip", "run --rom /r/snes/Other.zip"]))
	await fetcher("rom", false).fetch("snes", "/r/snes/Off.zip")
	check("fetch: nothing when not allowed (setting off, no developer login)", runs().size(), 3)
	var b := fetcher("rom")
	b.other = ScrapeRunner.new()
	b.other.tool = "$T/fake-scrape"
	OS.set_environment("FAKE_MODE", "slow")
	b.other.start(["run", "--all"])
	b.fetch("snes", "/r/snes/Wait.zip")
	await create_timer(0.3).timeout
	check("fetch: waits for a Settings run going", runs()[-1], "run --all")
	OS.set_environment("FAKE_MODE", "rom")
	b.other.cancel()
	while not b._pending.is_empty():
		await b.fetched
	check("fetch: then runs", runs()[-1], "run --rom /r/snes/Wait.zip")
	for mode in ["quota", "lost"]:
		var c := fetcher(mode)
		await c.fetch("snes", "/r/snes/%s.zip" % mode)
		var n := runs().size()
		await c.fetch("snes", "/r/snes/%s-next.zip" % mode)
		check("fetch: after a %s run, every fetch is held (offline, cards would wait on curl)" % mode, runs().size(), n)
GD
  out="$(XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --script "$T/runner_test.gd" 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
  if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
    bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
  fi

  # psn_runner.gd runs `retroforge-launch --psn-install` on a worker thread (plan psn-pkg Phase 3);
  # here against a fake verb that prints tab-separated result lines, noise on stderr, and exits as
  # the real one does (0 all ok, 3 when something failed).
  CASE="psn runner"
  cat >"$T/fake-psn" <<'SH'
#!/bin/bash
# $FAKE_PSN_MODE: ok | mixed | empty
echo "retroforge-launch: psn-install: dev_hdd0 at /x" >&2
case $FAKE_PSN_MODE in
  ok)    printf 'ok\tA Game.pkg\tNPUB30024\tA Game.psn\n'; printf 'ok\tA.rap\t-\t-\n'; exit 0 ;;
  mixed) printf 'ok\tUpdate.pkg\tNPUB30024\t-\n'; printf 'failed\tBroken.pkg\tNPUB11111\t-\n'
         echo "retroforge-launch: psn-install: Broken.pkg: no PARAM.SFO" >&2; exit 3 ;;
  empty) echo "nothing-to-do"; exit 0 ;;
esac
SH
  chmod +x "$T/fake-psn"
  cat >"$T/psn_runner_test.gd" <<GD
extends SceneTree

const PsnRunner := preload("$SRC/psn_runner.gd")
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run()

func job(mode: String) -> Dictionary:
	OS.set_environment("FAKE_PSN_MODE", mode)
	var r := PsnRunner.new()
	r.tool = "$T/fake-psn"
	check(mode + ": starts", r.start(), true)
	check(mode + ": a second start while running is refused", r.start(), false)
	var res: Array = await r.finished
	return {"code": res[0], "results": res[1], "error": res[2], "running": r.running}

func run() -> void:
	check("line: ok", PsnRunner.parse_line("ok\tA Game.pkg\tNPUB30024\tA Game.psn"),
		{"status": "ok", "file": "A Game.pkg", "title_id": "NPUB30024", "stub": "A Game.psn"})
	check("line: anything else is ignored",
		[PsnRunner.parse_line("nothing-to-do"), PsnRunner.parse_line("noise"), PsnRunner.parse_line("ok\tx\ty")],
		[{}, {}, {}])
	check("results text", PsnRunner.results_text([
		{"status": "ok", "file": "A.pkg", "stub": "A.psn"}, {"status": "ok", "file": "B.PKG", "stub": "-"},
		{"status": "ok", "file": "A.rap", "stub": "-"}, {"status": "failed", "file": "C.pkg", "stub": "-"}]),
		"Installed 2 packages. 1 licence. 1 failed and stays in roms/ps3/psn.")
	check("results text: empty inbox", PsnRunner.results_text([]), "Nothing to install: the PSN folder is empty.")
	check("a stub means the library reloads", [PsnRunner.any_stub([{"status": "ok", "stub": "A.psn"}]),
		PsnRunner.any_stub([{"status": "ok", "stub": "-"}, {"status": "failed", "stub": "x.psn"}])], [true, false])
	check("failure: concurrent", PsnRunner.failure_text(3, "retroforge-launch: a PSN install or a PlayStation 3 game is already running"),
		"A PSN install or a PlayStation 3 game is already running.")
	check("failure: rpcs3 missing", "Apps" in PsnRunner.failure_text(3, "retroforge-launch: rpcs3 is not installed (x)"), true)

	var a := await job("ok")
	check("ok: exit 0, both result lines, stderr noise is not the error",
		[a.code, a.results.size(), a.error, a.running], [0, 2, "", false])
	var b := await job("mixed")
	check("mixed: exit 3, the last stderr line is the error",
		[b.code, b.results.size(), "Broken.pkg" in b.error], [3, 2, true])
	var c := await job("empty")
	check("empty: exit 0 with no results", [c.code, c.results], [0, []])
	var r := PsnRunner.new()
	r.tool = "$T/no-such-tool"
	r.start()
	var f: Array = await r.finished
	check("a tool that cannot start: exit -1", f[0], -1)
	quit(1 if failed else 0)
GD
  out="$(XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --script "$T/psn_runner_test.gd" 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
  if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
    bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
  fi

  # panel_client.gd: Settings > Display's busctl to retroforge-paneld (panel_settings.gd), on a worker thread. Against
  # the REAL daemon on a dbus-run-session bus over a fabricated sysfs (busctl --user), so what is
  # pinned is busctl's actual --json=short reply and its "Call failed:" text, not a guess at them.
  # No display here: a measured status carries measureError and Calibrate fails, which is the path
  # the card must show rather than swallow.
  CASE="panel client"
  PANELD="$ROOT/rootfs/overlay/usr/bin/retroforge-paneld"
  if ! command -v dbus-run-session >/dev/null || ! command -v busctl >/dev/null || ! python3 -c 'import gi' 2>/dev/null; then
    printf '  skip %s -- no dbus-run-session, busctl or python gi\n' "$CASE"
  else
    mkdir -p "$T/panel/sys/ae94000.dsi.0" "$T/panel/dri"
    echo 76 > "$T/panel/sys/ae94000.dsi.0/frame_len_120"; echo 2006 > "$T/panel/sys/ae94000.dsi.0/frame_len_60"
    printf 'SERIAL-P\0' > "$T/panel/serial"
    echo '{"SERIAL-P": {"120": 48}}' > "$T/panel/state.json"
    cat >"$T/panel_test.gd" <<GD
extends SceneTree

const PanelClient := preload("$SRC/panel_client.gd")
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run()

func run() -> void:
	var c := PanelClient.new()
	c.bus = "--user"
	check("a call starts", c.request_status(false), true)
	check("one call at a time", c.request_status(false), false)
	var s: Dictionary = await c.status_received
	check("quick status: supported", s.get("supported"), true)
	check("quick status: saved line, highest rate first", PanelClient.format_saved(s), "120 Hz: calibrated · 60 Hz: factory")
	c.request_status(true)
	s = await c.status_received
	check("measured status without a display: the reason, not an error", PanelClient.format_rate(s).begins_with("no CRTC"), true)
	c.request_calibrate()
	var r: Dictionary = await c.calibrated
	check("a failed Calibrate carries paneld's reason", str(r.get("error", "")).begins_with("no CRTC"), true)
	check("free again after a reply", c.busy, false)
	check("rate line", PanelClient.format_rate({"measuredHz": 118.35, "nominalHz": 120}), "118.35 Hz · nominal 120 (-1.65)")
	check("rate line above nominal", PanelClient.format_rate({"measuredHz": 120.1, "nominalHz": 120}), "120.10 Hz · nominal 120 (+0.10)")
	check("rate line, no knob", PanelClient.format_rate({"measuredHz": 59.94, "nominalHz": null}), "59.94 Hz")
	check("no saved line without knobs", PanelClient.format_saved({"supported": false}), "")
	check("result line", PanelClient.format_result({"rate": 120, "startHz": 118.35, "endHz": 120.08}), "120 Hz calibrated: 118.35 → 120.08 Hz")
	check("busctl failure text", PanelClient.parse_reply(1, "Call failed: a measurement or calibration is running\n"), {"error": "a measurement or calibration is running"})
	check("garbage reply", PanelClient.parse_reply(0, "nope").has("error"), true)
	quit(1 if failed else 0)
GD
    out="$(RETROFORGE_PANEL_SYSFS_GLOB="$T/panel/sys/*" RETROFORGE_PANEL_SERIAL="$T/panel/serial" \
      RETROFORGE_PANEL_STATE="$T/panel/state.json" RETROFORGE_PANEL_DRM_GLOB="$T/panel/dri/card*" \
      RETROFORGE_PANEL_LIB="$ROOT/rootfs/overlay/usr/lib/retroforge" RETROFORGE_PANELD_BUS=session PYTHONDONTWRITEBYTECODE=1 XDG_CONFIG_HOME="$T/config" GODOT="$GODOT" \
      timeout 60 dbus-run-session -- bash -c '"$1" & for _ in $(seq 100); do busctl --user list 2>/dev/null | grep -q "^org.retroforge.Panel " && break; sleep 0.1; done; exec "$GODOT" --headless --script "$2"' _ "$PANELD" "$T/panel_test.gd" 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi
  fi


  # gamepad_math.gd and gamepad_wizard.gd: Settings > Controllers' calibration. The maths is the
  # kernel helper's (patch 0742) copied, so the wizard's live test shows what the pad will report:
  # pinned against values measured on HW (Pocket Max: center moved 500 -> X = -15263). The wizard
  # is driven step by step against a fake client and a fake calibration/raw: the candidate it
  # previews, the travel check, retry/cancel reverting what was previewed (also a Preview still in
  # flight), the trap acting on B's release, and a hidden page cancelling.
  CASE="gamepad wizard"
  mkdir -p "$T/gp/cal"
  cat >"$T/gamepad_test.gd" <<GD
extends SceneTree

const GamepadMath := preload("$SRC/gamepad_math.gd")
const GamepadWizard := preload("$SRC/gamepad_wizard.gd")
const RAW := "$T/gp/cal/raw"
var failed := 0

class FakeClient:
	extends RefCounted
	signal replied(method: String, result: Dictionary)
	var calls := []
	func preview(r: Dictionary) -> void: calls.append(["Preview", r])
	func save(r: Dictionary) -> void: calls.append(["Save", r])
	func revert() -> void: calls.append(["Revert", null])

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func raw(values: Array) -> void:
	var f := FileAccess.open(RAW, FileAccess.WRITE)
	f.store_line(" ".join(values.map(func(v): return str(v))))
	f.close()

func pad() -> Dictionary:
	return {"id": "mangmi,pocket-max-joypad", "path": "$T/gp/cal",
		"axes": ["left_x", "left_y", "right_x", "right_y", "left_trigger", "right_trigger"],
		"sticks": ["left_x", "left_y", "right_x", "right_y"], "triggers": ["left_trigger", "right_trigger"],
		"current": {"left_x": [1075, 2075, 3075, 64], "left_y": [1109, 2109, 3109, 64],
			"right_x": [1003, 2003, 3003, 64], "right_y": [1113, 2113, 3113, 64],
			"left_trigger": [1758, 0, 40], "right_trigger": [1741, 0, 40]}}

func released(action: String) -> InputEventAction:
	var e := InputEventAction.new()
	e.action = action
	e.pressed = false
	return e

func _initialize() -> void:
	run()

func run() -> void:
	maths()
	await wizard()
	quit(1 if failed else 0)

func maths() -> void:
	check("map: the HW-measured offset", int(GamepadMath.map_stick([1575, 2575, 3575, 64], 2075) * 32767), -15263)
	check("map: inside the deadzone", GamepadMath.map_stick([1075, 2075, 3075, 64], 2139), 0.0)
	check("map: clamped past the edge", GamepadMath.map_stick([1075, 2075, 3075, 64], 3500), 1.0)
	check("map: asymmetric sides", GamepadMath.map_stick([1000, 2000, 2500, 0], 2250), 0.5)
	check("trigger falling: rest", GamepadMath.map_trigger([1758, 0, 40], 1758), 0.0)
	check("trigger falling: full", GamepadMath.map_trigger([1758, 0, 40], 0), 1.0)
	check("trigger rising: half way past the deadzone", GamepadMath.map_trigger([2900, 4000, 40], 3470), 0.5)
	check("trigger: beyond rest reads 0", GamepadMath.map_trigger([1758, 0, 40], 1900), 0.0)
	check("valid stick", GamepadMath.valid("left_x", [1075, 2075, 3075, 64]), true)
	check("invalid: deadzone = shorter side", GamepadMath.valid("left_x", [1975, 2075, 3075, 100]), false)
	check("invalid: min = center", GamepadMath.valid("left_x", [2075, 2075, 3075, 0]), false)
	check("invalid: three values for a stick", GamepadMath.valid("left_x", [1, 2, 3]), false)
	check("invalid: a float", GamepadMath.valid("left_x", [1.0, 2, 3, 0]), false)
	check("invalid: beyond the int bound", GamepadMath.valid("left_x", [-(1 << 31), 0, 1, 0]), false)
	check("valid trigger either way", [GamepadMath.valid("left_trigger", [1758, 0, 40]), GamepadMath.valid("left_trigger", [2900, 4000, 40])], [true, true])
	check("invalid trigger: rest = full", GamepadMath.valid("left_trigger", [5, 5, 0]), false)
	check("raw parsed in axes order", GamepadMath.parse_raw("3 -5\n", ["left_x", "left_y"]), {"left_x": 3, "left_y": -5})
	check("raw: count mismatch", GamepadMath.parse_raw("3", ["left_x", "left_y"]), {})
	check("raw: not numbers", GamepadMath.parse_raw("3 x", ["left_x", "left_y"]), {})
	check("deadzone %", GamepadMath.deadzone_pct("left_x", [1075, 2075, 3075, 64]), 6)
	check("deadzone % to raw", GamepadMath.with_deadzone_pct("left_x", [1075, 2075, 3075, 64], 10), [1075, 2075, 3075, 100])
	check("deadzone % capped", GamepadMath.with_deadzone_pct("left_x", [1075, 2075, 3075, 64], 50), [1075, 2075, 3075, 150])
	check("trigger deadzone %", GamepadMath.with_deadzone_pct("left_trigger", [1758, 0, 40], 5), [1758, 0, 88])
	check("stick candidate: edges pulled in 3%", GamepadMath.stick_candidate(2085, 10, 700, 3400, [1075, 2075, 3075, 64]), [742, 2085, 3360, 64])
	check("stick candidate: noise raises the deadzone", GamepadMath.stick_candidate(2085, 60, 700, 3400, [1075, 2075, 3075, 64])[3], 120)
	check("stick candidate: a side not reached", GamepadMath.stick_candidate(2085, 10, 1800, 3400, [1075, 2075, 3075, 64]), [])
	check("trigger candidate: falling", GamepadMath.trigger_candidate(1758, 5, 20, [1758, 0, 40]), [1758, 73, 40])
	check("trigger candidate: rising", GamepadMath.trigger_candidate(2900, 5, 4080, [2900, 4000, 40]), [2900, 4044, 40])
	check("trigger candidate: not pulled", GamepadMath.trigger_candidate(1758, 5, 1500, [1758, 0, 40]), [])

func to_range(w: GamepadWizard) -> void:
	raw([2080, 2105, 2000, 2110, 1758, 1740])
	w.accept()  # center: start sampling
	for i in 4:  # 4 x 0.5 s = the 2 s sample, exactly
		raw([2080 + (i % 2) * 10, 2105, 2000, 2110, 1758, 1740])
		w._process(0.5)

const REST := [2085, 2105, 2000, 2110, 1758, 1740]

## One part of the range step: a stick rotated around its edge (and its corners for the extremes),
## or a trigger pressed all the way; then back to rest.
func move(w: GamepadWizard, item: String) -> void:
	var rows := []
	if item == "left" or item == "right":
		var i := 0 if item == "left" else 2
		for k in 48:
			var r: Array = REST.duplicate()
			r[i] = REST[i] + int(1250 * cos(TAU * k / 48))
			r[i + 1] = REST[i + 1] + int(1250 * sin(TAU * k / 48))
			rows.append(r)
		var low: Array = REST.duplicate()
		var high: Array = REST.duplicate()
		if item == "left":
			low[0] = 700; low[1] = 750; high[0] = 3400; high[1] = 3450
		else:
			low[2] = 650; low[3] = 700; high[2] = 3350; high[3] = 3400
		rows.append_array([low, high])
	else:
		var pressed: Array = REST.duplicate()
		pressed[4 if item == "left_trigger" else 5] = 20 if item == "left_trigger" else 30
		rows.append(pressed)
	rows.append(REST)
	for r in rows:
		raw(r)
		w._process(0.016)

## Every part in turn, A between them; the caller's A after it previews.
func sweep(w: GamepadWizard) -> void:
	for item in ["left", "right", "left_trigger", "right_trigger"]:
		move(w, item)
		if item != "right_trigger":
			w.accept()

func wizard() -> void:
	var holder := Control.new()
	var c := FakeClient.new()
	var w := GamepadWizard.new()
	w.client = c
	holder.add_child(w)
	root.add_child(holder)
	await process_frame  # in the tree (and _ready) only after _initialize
	check("hidden until started", w.visible, false)
	var done := []
	w.finished.connect(func(saved: bool): done.append(saved))

	w.start(pad())
	check("starts on the center step, holding the focus", [w.active, w.step, w.visible, w.has_focus()], [true, GamepadWizard.Step.CENTER, true, true])
	to_range(w)
	check("the rest is averaged after the sample time", [w.step, w._rest["left_x"], w._noise["left_x"]], [GamepadWizard.Step.RANGE, 2085, 5])
	w.accept()
	check("A before moving: refused, nothing written", [w.step, w._item, c.calls.size(), w._status.text.begins_with("Not far enough")], [GamepadWizard.Step.RANGE, 0, 0, true])
	check("the parts in order, the left stick first", [w._items, w._title.text.contains("Left stick (1/4)")], [["left", "right", "left_trigger", "right_trigger"], true])
	move(w, "right")
	check("moving another part records nothing", [w._high["right_x"], w._covered["right"].count(1), w.item_done("right")], [2000, 0, false])
	move(w, "left_trigger")
	w.accept()
	check("a trigger pressed during the stick's turn does not move on", [w._item, w.done_sounds], [0, 0])
	move(w, "left")
	check("a full rotation completes the left stick, once chimed", [w._covered["left"].count(1), w.item_done("left"), w.done_sounds, w._text.text.contains("done")], [GamepadWizard.SECTORS, true, 1, true])
	move(w, "left")
	check("the chime plays once per part", w.done_sounds, 1)
	w.accept()
	check("A after it: the right stick", [w._item, w._title.text.contains("Right stick (2/4)")], [1, true])
	w.accept()
	check("A on an unfinished right stick: refused", [w._item, w._status.text.contains("right stick")], [1, true])
	move(w, "right")
	w.accept()
	move(w, "left_trigger")
	check("the left trigger done", [w._item, w.item_done("left_trigger"), w.done_sounds], [2, true, 3])
	w.accept()
	w.accept()
	check("A on an unpressed right trigger: refused, nothing written", [w._item, c.calls.size()], [3, 0])
	move(w, "right_trigger")
	check("every part chimed", w.done_sounds, 4)
	w.accept()
	check("A after the sweep previews the candidate", c.calls[0][0], "Preview")
	var req: Dictionary = c.calls[0][1]
	check("the preview names the pad", req["device"], "mangmi,pocket-max-joypad")
	check("the left x candidate", req["axes"]["left_x"], [742, 2085, 3360, 64])
	var all_valid := true
	for axis in req["axes"]:
		all_valid = all_valid and GamepadMath.valid(axis, req["axes"][axis])
	check("every axis valid for the kernel", [all_valid, req["axes"].size()], [true, 6])
	check("the trigger candidates in the same run", [req["axes"]["left_trigger"], req["axes"]["right_trigger"]], [[1758, 73, 40], [1740, 82, 40]])
	check("waiting for the preview", w.step, GamepadWizard.Step.WAITING)
	c.replied.emit("Preview", {"applied": {}})
	check("the preview reply opens the test", w.step, GamepadWizard.Step.TEST)
	check("at rest the test dot is centred", w._stick_pos("left", w._candidate), Vector2.ZERO)
	w.retry()
	check("Y reverts and starts over", [c.calls[-1][0], w.step], ["Revert", GamepadWizard.Step.CENTER])

	to_range(w)
	sweep(w)
	w.accept()
	c.replied.emit("Preview", {"error": "left_x rejected the write"})
	check("a failed preview goes back to the range step with the reason", [w.step, w._status.text.contains("rejected")], [GamepadWizard.Step.RANGE, true])
	w.accept()
	c.replied.emit("Preview", {"applied": {}})
	w.accept()
	check("A on the test saves the same candidate", [c.calls[-1][0], c.calls[-1][1]["axes"]["left_x"]], ["Save", [742, 2085, 3360, 64]])
	c.replied.emit("Save", {"saved": {}})
	check("a saved reply finishes", [done, w.active, w.visible], [[true], false, false])

	c.calls.clear()
	w.start(pad())
	w._input(released("ui_left"))
	check("a stick direction is swallowed", [w.active, w.step], [true, GamepadWizard.Step.CENTER])
	w._input(released("ogui_east"))
	check("B before anything was written: cancelled, nothing reverted", [done, c.calls], [[true, false], []])

	w.start(pad())
	to_range(w)
	sweep(w)
	w.accept()
	check("a preview in flight", c.calls[-1][0], "Preview")
	w.cancel()
	check("B while the preview is in flight still reverts", [c.calls[-1][0], done], ["Revert", [true, false, false]])

	w.start(pad())
	holder.hide()
	check("the page hidden cancels", [w.active, done], [false, [true, false, false, false]])

	holder.show()
	var menu := Button.new()  # Guide's main menu opens over the page and takes the focus
	root.add_child(menu)
	w.start(pad())
	to_range(w)
	sweep(w)
	w.accept()
	c.replied.emit("Preview", {"applied": {}})
	c.calls.clear()
	menu.grab_focus()
	check("losing the focus cancels and reverts the preview", [w.active, c.calls, done.size()], [false, [["Revert", null]], 5])
GD
  out="$("$GODOT" --headless --script "$T/gamepad_test.gd" 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
  if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
    bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
  fi

  # gamepad_client.gd: Settings > Controllers' busctl to retroforge-gamepadd, against the REAL daemon
  # on a dbus-run-session bus over a fabricated sysfs (busctl --user): its actual --json=short
  # replies and "Call failed:" text, and calls queued back to back answered in order.
  CASE="gamepad client"
  GAMEPADD="$ROOT/rootfs/overlay/usr/bin/retroforge-gamepadd"
  if ! command -v dbus-run-session >/dev/null || ! command -v busctl >/dev/null || ! python3 -c 'import gi' 2>/dev/null; then
    printf '  skip %s -- no dbus-run-session, busctl or python gi\n' "$CASE"
  else
    GP="$T/gpsys"
    mkdir -p "$GP/class/input/input5" "$GP/devices/spi19.0/calibration" "$GP/devices/spi19.0/of_node"
    ln -s "$GP/devices/spi19.0" "$GP/class/input/input5/device"
    echo "MANGMI Pocket Max Joypad" > "$GP/class/input/input5/name"
    printf 'mangmi,pocket-max-joypad\0' > "$GP/devices/spi19.0/of_node/compatible"
    echo "left_x left_y left_trigger" > "$GP/devices/spi19.0/calibration/axes"
    echo "2075 2108 1759" > "$GP/devices/spi19.0/calibration/raw"
    echo "1075 2075 3075 64" > "$GP/devices/spi19.0/calibration/left_x"
    echo "1108 2108 3108 64" > "$GP/devices/spi19.0/calibration/left_y"
    echo "1758 0 40" > "$GP/devices/spi19.0/calibration/left_trigger"
    : > "$GP/devices/spi19.0/calibration/reset"
    printf 'SERIAL-G\0' > "$T/gpserial"
    cat >"$T/gamepad_client_test.gd" <<GD
extends SceneTree

const GamepadClient := preload("$SRC/gamepad_client.gd")
const CAL := "$GP/devices/spi19.0/calibration/"
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run()

func reply(c: GamepadClient) -> Array:
	return await c.replied

func run() -> void:
	var c := GamepadClient.new()
	c.bus = "--user"
	c.status()
	check("busy while a call runs", c.busy(), true)
	var r: Array = await reply(c)
	check("Status: the pad", [r[0], r[1]["devices"][0]["id"], r[1]["devices"][0]["triggers"]], ["Status", "mangmi,pocket-max-joypad", ["left_trigger"]])
	c.preview({"device": "mangmi,pocket-max-joypad", "axes": {"left_x": [1100, 2080, 3050, 64]}})
	c.status()
	r = await reply(c)
	check("Preview answered first", [r[0], r[1]["applied"]["left_x"]], ["Preview", [1100, 2080, 3050, 64]])
	r = await reply(c)
	check("then the queued Status sees the write", [r[0], r[1]["devices"][0]["current"]["left_x"]], ["Status", [1100, 2080, 3050, 64]])
	check("free once the queue is empty", c.busy(), false)
	c.save({"device": "mangmi,pocket-max-joypad", "axes": {"left_trigger": [1750, 20, 40]}})
	r = await reply(c)
	check("Save persists", r[1]["saved"], {"left_trigger": [1750, 20, 40]})
	c.save({"axes": {"left_x": [0, 0, 1, 0]}})
	r = await reply(c)
	check("an invalid range: retroforge-gamepadd's reason", str(r[1].get("error", "")).contains("min < center"), true)
	c.revert()
	r = await reply(c)
	check("Revert re-applies the saved trigger", r[1], {"applied": {"mangmi,pocket-max-joypad": {"left_trigger": [1750, 20, 40]}}})
	c.reset()
	r = await reply(c)
	check("Reset drops the saved entry", r[1], {"reset": ["mangmi,pocket-max-joypad"]})
	check("whole numbers back to ints, fractions kept", GamepadClient.whole_numbers({"a": [1100.0, -3.0], "b": 0.5, "c": "x"}), {"a": [1100, -3], "b": 0.5, "c": "x"})
	check("whole numbers really are ints", typeof(GamepadClient.whole_numbers([2.0])[0]), TYPE_INT)
	check("typed arguments: only words and integers",
		GamepadClient.typed_args({"device": "gamepad,rsinput", "axes": {"left_x": [-1500, 0, 1500, 96]}}),
		["sa{sai}", "gamepad,rsinput", "1", "left_x", "4", "-1500", "0", "1500", "96"])
	quit(1 if failed else 0)
GD
    out="$(RETROFORGE_GAMEPAD_SYSFS_GLOB="$GP/class/input/input*" RETROFORGE_GAMEPAD_SERIAL="$T/gpserial" \
      RETROFORGE_GAMEPAD_STATE="$T/gpstate/gamepad-calibration.json" \
      RETROFORGE_GAMEPAD_LIB="$ROOT/rootfs/overlay/usr/lib/retroforge" RETROFORGE_GAMEPADD_BUS=session PYTHONDONTWRITEBYTECODE=1 XDG_CONFIG_HOME="$T/config" GODOT="$GODOT" \
      timeout 60 dbus-run-session -- bash -c '"$1" & for _ in $(seq 100); do busctl --user list 2>/dev/null | grep -q "^org.retroforge.Gamepad " && break; sleep 0.1; done; exec "$GODOT" --headless --script "$2"' _ "$GAMEPADD" "$T/gamepad_client_test.gd" 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi
  fi

  # =================================================================================================
  # store_runner.gd against a fake /usr/lib/retroforge/store: N% lines, JSON events, a line written to
  # its stdin, the exit code and the last stderr line.
  CASE="store runner"
  cat >"$T/fake-store" <<'SH'
#!/bin/bash
echo "store: noise" >&2
echo "10%"; echo '{"event": "page", "url": "http://x/y"}'
read -r answer
printf '{"event": "said", "line": "%s"}\n' "$answer"
echo "55%"
[ "$2" = fail ] && { echo "store: GOG did not take the code" >&2; exit 4; }
exit 0
SH
  chmod +x "$T/fake-store"
  cat >"$T/store_runner_test.gd" <<GD
extends SceneTree

const StoreRunner := preload("$SRC/store_runner.gd")
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run()

func job(verb: String) -> Dictionary:
	var r := StoreRunner.new()
	r.tool = "$T/fake-store"
	var seen := {"percent": [], "events": []}
	r.progressed.connect(func(p: int) -> void: seen["percent"].append(p))
	r.event.connect(func(e: Dictionary) -> void:
		seen["events"].append(e)
		if e.get("event") == "page":
			r.say("accept"))
	check(verb + ": starts", r.start(["gog", verb]), true)
	check(verb + ": a second start while running is refused", r.start(["gog", verb]), false)
	var res: Array = await r.finished
	return {"code": res[0], "error": res[1], "percent": seen["percent"], "events": seen["events"], "running": r.running}

func run() -> void:
	check("line: percent", StoreRunner.parse_line("42%"), {"percent": 42})
	check("line: event", StoreRunner.parse_line('{"event": "code", "sender": "1.2.3.4"}'), {"event": {"event": "code", "sender": "1.2.3.4"}})
	check("line: anything else is ignored", [StoreRunner.parse_line("101%"), StoreRunner.parse_line("noise"), StoreRunner.parse_line("[1]")], [{}, {}, {}])
	check("failure: not signed in", StoreRunner.failure_text("GOG", 3, "x"), "Sign in to GOG first: Settings > Stores.")
	check("failure: offline", "could not be reached" in StoreRunner.failure_text("Epic Games", 4, "x"), true)
	check("failure: the tool's reason", StoreRunner.failure_text("GOG", 1, "it is not installed"), "it is not installed")

	var a := await job("sign-in")
	check("progress lines", a.percent, [10, 55])
	check("events, and the line said to stdin comes back", a.events, [{"event": "page", "url": "http://x/y"}, {"event": "said", "line": "accept"}])
	check("exit 0: no error, stderr noise is not one", [a.code, a.error, a.running], [0, "", false])
	var b := await job("fail")
	check("a failure: its exit code and its last stderr line, unprefixed", [b.code, b.error], [4, "GOG did not take the code"])
	var r := StoreRunner.new()
	r.tool = "$T/no-such-tool"
	r.start(["gog", "status"])
	var f: Array = await r.finished
	check("a tool that cannot start: exit -1", f[0], -1)
	quit(1 if failed else 0)
GD
  out="$(XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --script "$T/store_runner_test.gd" 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
  if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
    bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
  fi

  # =================================================================================================
  # Settings > General > Updates (retroforge_os.gd) in OGUI's own settings scene, against a fake
  # retroforge-update: OGUI's updater goes, the one button walks Check -> Install -> Restart now, the
  # channel switch checks at once, and a session restarted with an update waiting offers Restart now.
  # Needs OGUI's classes, so a copy of the pinned OGUI source tree whose addons/core/bin also holds
  # upstream's x86_64 core library (from the same release's opengamepadui-x86_64.tar.gz, named
  # template_debug and template_release): RETROFORGE_OGUI_PROJECT=<dir>. Skipped without. The plugin
  # is copied into <dir>/plugins/retroforge on every run.
  # =================================================================================================
  # Every plugin script parses against OGUI's classes. Most use OGUI types, so the stock-Godot suites
  # above never load them: a parse error (a loop variable shadowing a local, 2026-11-09 in
  # library_roms.gd) would ship and take the whole ROM library down. Same OGUI project as below.
  CASE="compile"
  if [ -z "${RETROFORGE_OGUI_PROJECT:-}" ] || [ ! -f "${RETROFORGE_OGUI_PROJECT:-}/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    mkdir -p "$RETROFORGE_OGUI_PROJECT/plugins/retroforge"
    cp "$SRC"/* "$RETROFORGE_OGUI_PROJECT/plugins/retroforge/"
    for gd in "$SRC"/*.gd; do
      name="${gd##*/}"
      err="$("$GODOT" --headless --path "$RETROFORGE_OGUI_PROJECT" --check-only \
        --script "res://plugins/retroforge/$name" 2>&1 | grep -E 'Parse Error|Failed to load script' | head -2)"
      [ -z "$err" ] && ok "$name parses" || bad "$name: $err"
    done
  fi

  CASE="updates-ui"
  OGUI_PROJECT="${RETROFORGE_OGUI_PROJECT:-}"
  if [ -z "$OGUI_PROJECT" ] || [ ! -f "$OGUI_PROJECT/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    mkdir -p "$OGUI_PROJECT/plugins/retroforge" "$T/updates/d"
    cp "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
    cat >"$T/updates/fake-update" <<'SH'
#!/bin/bash
# Fake retroforge-update. State in $FAKE_DIR: channel, staged (version), latest.<channel>, and
# pinned: a dev card, whose /etc/retroforge/ota.conf pins `dev` and refuses set-channel.
D=$FAKE_DIR; echo "$*" >> $D/calls
ch=$(cat $D/channel 2>/dev/null || echo stable); src=/home/player/.config/retroforge/ota.conf
[ -e $D/pinned ] && { ch=dev; src=/etc/retroforge/ota.conf; }
case "$1" in
  version) echo 0.0.3 ;;
  channels) printf 'stable\nbeta\n'; if [ -e $D/pinned ]; then printf 'dev\npinned\t%s\n' "$src"; fi ;;
  channel) printf '%s\t%s\n' "$ch" "$src" ;;
  set-channel) [ -e $D/pinned ] && exit 1; [ -e $D/slow-set ] && sleep 0.5; echo "$2" > $D/channel ;;
  staged) [ -s $D/staged ] && { cat $D/staged; exit 0; }; exit 7 ;;
  check) [ -s $D/staged ] && { cat $D/staged; exit 0; }
         v=$(cat $D/latest.$ch 2>/dev/null); [ -n "$v" ] && [ "$v" != 0.0.3 ] && { echo "$v"; exit 0; }; exit 7 ;;
  "") v=$(cat $D/latest.$ch); for p in 10 50 100; do echo "$p%"; sleep 0.2; done; echo "$v" > $D/staged ;;
esac
SH
    printf '#!/bin/sh\ntouch "$FAKE_DIR/rebooted"\n' >"$T/updates/fake-reboot"
    cat >"$T/updates/fake-systemctl" <<'SH'
#!/bin/bash
# Fake systemctl for retroforge-pairingd: the unit runs while $FAKE_DIR/pairing exists.
echo "$*" >> "$FAKE_DIR/systemctl-calls"
case "$1" in
  is-active) [ -e "$FAKE_DIR/pairing" ] ;;
  --no-block) ;;
  start) touch "$FAKE_DIR/pairing" ;;
  stop) rm -f "$FAKE_DIR/pairing" ;;
  *) exit 1 ;;
esac
SH
    printf '#!/bin/sh\ncat "$FAKE_DIR/medium"\n' >"$T/updates/fake-boot-medium"
    cat >"$T/updates/fake-release-info" <<'SH'
#!/bin/bash
if [ -e "$FAKE_DIR/no-release" ]; then printf 'CHANNEL=stable\nSTATE=no-release\n'; else printf 'CHANNEL=stable\nSTATE=ok\nVERSION=0.0.6\n'; fi
SH
    chmod +x "$T/updates/fake-update" "$T/updates/fake-reboot" "$T/updates/fake-systemctl" \
      "$T/updates/fake-boot-medium" "$T/updates/fake-release-info"
    cat >"$OGUI_PROJECT/retroforge_updates_test.gd" <<'GD'
extends SceneTree

var failed := 0
var D := OS.get_environment("FAKE_DIR")

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   updates-ui -- ", what)
	else:
		failed += 1
		print("  FAIL updates-ui -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func wait(sec: float) -> void:
	await create_timer(sec).timeout

func put(name: String, text: String) -> void:
	var f := FileAccess.open(D.path_join(name), FileAccess.WRITE)
	f.store_string(text)
	f.close()

# OGUI's shared dialog, reduced to what the row uses; `answer` is the press.
class FakeDialog extends Node:
	signal choice_selected(accepted: bool)
	var message := ""
	var answer := false
	func open(_return_node, text := "", _confirm := "", _cancel := "") -> void:
		message = text
		(func(): choice_selected.emit(answer)).call_deferred()

# Factory reset (issue #40): two rows at the very bottom of General, in OGUI's System Information box under its
# version rows (moved there 2026-12-04, 80a8fac9); each confirms, then starts its level's unit.
func test_factory_reset(os, menu: Node, box: Node) -> void:
	var info: Node = menu.get_node_or_null("MarginContainer/VBoxContainer/VBoxContainer3")
	var soft: Node = info.get_node_or_null("RetroForgeResetSoft") if info else null
	var hard: Node = info.get_node_or_null("RetroForgeResetHard") if info else null
	check("both factory reset rows are there, in System Information", [soft != null, hard != null], [true, true])
	if soft == null or hard == null:
		return
	check("the page's end: under the version rows, keep games, then erase everything",
		[soft.get_index() > info.get_node("SystemLabel").get_index(), hard.get_index() == info.get_child_count() - 1,
			soft.get_index() == hard.get_index() - 1], [true, true, true])
	check("not among the rows above Appearance any more", [box.has_node("RetroForgeResetSoft"), box.has_node("RetroForgeResetHard")],
		[false, false])
	# A General page without that box (OGUI's layout differs): just above Appearance, as before. Appended, the
	# section landed between OGUI's Theme title and its buttons (HW, Pocket S2, 2026-11-15).
	var bare_menu := Control.new()
	var bare := VBoxContainer.new()
	for n in ["RetroForgePairing", "Appearance", "ThemeButtons"]:
		var child := Control.new()
		child.name = n
		bare.add_child(child)
	bare_menu.add_child(bare)
	root.add_child(bare_menu)
	os._add_factory_reset(bare_menu, bare)
	await wait(0.2)
	var fsoft: Node = bare.get_node_or_null("RetroForgeResetSoft")
	var fhard: Node = bare.get_node_or_null("RetroForgeResetHard")
	var fappearance: Node = bare.get_node("Appearance")
	check("no System Information box: just above Appearance, keep games, then erase everything",
		[fsoft != null and fhard != null and fhard.get_index() == fappearance.get_index() - 1
			and fsoft.get_index() == fhard.get_index() - 1], [true])
	bare_menu.queue_free()
	check("labels", [soft.text, soft.button_text, hard.text, hard.button_text],
		["Reset settings, keep games", "Reset", "Erase everything", "Erase"])
	var calls := D.path_join("systemctl-calls")
	var dialog := FakeDialog.new()
	dialog.add_to_group("dialog")
	root.add_child(dialog)
	for pair in [[soft, "soft"], [hard, "hard"]]:
		dialog.answer = false
		pair[0].button_up.emit()
		await wait(0.3)
		check(pair[1] + ": the dialog says the consent comes next", dialog.message.contains("You confirm on the next screen"), true)
		check(pair[1] + ": Cancel starts nothing", FileAccess.get_file_as_string(calls).contains("retroforge-reset@" + pair[1]), false)
		dialog.answer = true
		pair[0].button_up.emit()
		await wait(0.3)
		check(pair[1] + ": confirmed, its unit starts without blocking",
			FileAccess.get_file_as_string(calls).contains("--no-block start retroforge-reset@%s.service" % pair[1]), true)
	check("the soft dialog keeps the games, the hard one does not", dialog.message.contains("erased for good"), true)
	dialog.queue_free()


func test_internal_install(os, box: Node, channel: Node) -> void:
	var row: Node = box.get_node_or_null("RetroForgeInternalInstall")
	check("booted from a card, the row sits under the Updates rows", row != null and row.get_index() > channel.get_index(), true)
	var pairing_at: int = box.get_node("RetroForgePairing").get_index()
	check("and above Remote access", row.get_index() < pairing_at, true)
	var calls := D.path_join("systemctl-calls")
	var dialog := FakeDialog.new()
	dialog.add_to_group("dialog")
	root.add_child(dialog)
	put("no-release", "")
	row.button_up.emit()
	await wait(0.4)
	check("nothing published: no dialog, and the row says why", [dialog.message, row.description.contains("nothing")], ["", true])
	DirAccess.remove_absolute(D.path_join("no-release"))
	row.button_up.emit()
	await wait(0.4)
	check("the dialog names the version", dialog.message.contains("0.0.6"), true)
	check("Cancel starts nothing", FileAccess.get_file_as_string(calls).contains("retroforge-installer"), false)
	dialog.answer = true
	row.button_up.emit()
	await wait(0.4)
	check("Install starts the unit without blocking on it",
		FileAccess.get_file_as_string(calls).contains("--no-block start retroforge-installer.service"), true)
	dialog.queue_free()
	var other = load("res://plugins/retroforge/retroforge_os.gd").new()
	other.boot_medium = D.path_join("../fake-boot-medium")
	var bare := VBoxContainer.new()
	root.add_child(bare)
	put("medium", "internal")
	other._add_internal_install(bare)
	await wait(0.3)
	check("booted from internal storage, there is no row", bare.get_child_count(), 0)
	bare.queue_free()

func run() -> void:
	var processor := ResourceProcessor.new()  # card_ui.tscn has one: it drives every Command
	processor.registry = load("res://core/systems/resource/resource_registry.tres") as ResourceRegistry
	root.add_child(processor)
	var menu: Node = load("res://core/ui/card_ui/settings/general_settings_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	var os = load("res://plugins/retroforge/retroforge_os.gd").new()
	os.tool = D.path_join("../fake-update")
	os.reboot_command.assign([D.path_join("../fake-reboot")])
	os.systemctl = D.path_join("../fake-systemctl")
	os.boot_medium = D.path_join("../fake-boot-medium")
	os.release_info = D.path_join("../fake-release-info")
	put("medium", "card")
	put("latest.stable", "0.0.3")
	put("latest.beta", "0.0.4-beta.1")
	os.ready(root)
	await wait(0.5)
	var box: Node = menu.get_node("MarginContainer/VBoxContainer/UpdateSection")
	check("OGUI's updater controls are gone", [box.has_node("AutoUpdateToggle"), box.has_node("CheckUpdateButton"), box.has_node("UpdateButton"), menu.has_node("SoftwareUpdater"), menu.has_node("UpdateTimer")], [false, false, false, false, false])
	var button: Node = box.get_node_or_null("RetroForgeUpdateButton")
	var channel: Node = box.get_node_or_null("RetroForgeUpdateChannel")
	check("the button and dropdown sit right under the Updates label",
		[box.get_node("UpdatesLabel").get_index() + 2, box.get_node("UpdatesLabel").get_index() + 3], [button.get_index(), channel.get_index()])
	check("focus starts on the button", box.get_node("FocusGroup").current_focus, button)
	check("idle: Check for updates, version shown", [button.button_text, button.description], ["Check for updates", "RetroForge 0.0.3."])
	check("dropdown: Stable, Beta; Stable selected", [channel.option_button.item_count, channel.option_button.get_item_text(0), channel.option_button.get_item_text(1), channel.selected], [2, "Stable", "Beta", 0])
	await test_pairing(box, channel)
	await test_internal_install(os, box, channel)
	await test_factory_reset(os, menu, box)
	button.button_up.emit()
	await wait(0.5)
	check("stable is up to date: still Check, says so", [button.button_text, button.description], ["Check for updates", "No update found on the Stable channel."])
	put("slow-set", "")
	channel.option_button.select(1)
	channel.item_selected.emit(1)
	await wait(0.2)
	check("while the channel is being written, the button and the dropdown wait", [button.disabled, channel.disabled], [true, true])
	DirAccess.remove_absolute(D.path_join("slow-set"))
	await wait(1.2)
	check("switching to Beta writes it and checks at once", FileAccess.get_file_as_string(D.path_join("channel")).strip_edges(), "beta")
	check("beta offers 0.0.4-beta.1: Install", [button.button_text, button.disabled], ["Install", false])
	button.button_up.emit()
	await wait(0.3)
	check("installing: disabled, channel locked", [button.button_text, button.disabled, channel.disabled], ["Installing...", true, true])
	await wait(1.5)
	check("installed: Restart now", [button.button_text, button.disabled, channel.disabled], ["Restart now", false, false])
	button.button_up.emit()
	await wait(0.3)
	check("Restart now runs the reboot command", FileAccess.file_exists(D.path_join("rebooted")), true)
	# A new session with the update still waiting: Restart now from the start.
	var menu2: Node = load("res://core/ui/card_ui/settings/general_settings_menu.tscn").instantiate()
	menu.queue_free()
	await process_frame
	root.add_child(menu2)
	await process_frame
	var os2 = load("res://plugins/retroforge/retroforge_os.gd").new()
	os2.tool = os.tool
	os2.systemctl = os.systemctl
	os2.ready(root)
	await wait(0.5)
	var b2: Node = menu2.get_node("MarginContainer/VBoxContainer/UpdateSection/RetroForgeUpdateButton")
	check("restarted session: staged update shows Restart now", [b2.button_text, b2.description], ["Restart now", "RetroForge 0.0.4-beta.1 is installed. Restart to use it."])
	check("restarted session: Beta still selected", menu2.get_node("MarginContainer/VBoxContainer/UpdateSection/RetroForgeUpdateChannel").selected, 1)
	var menu3: Node = await test_background_check(menu2)
	await test_pinned(menu3)
	quit(1 if failed else 0)

# A background check (here 0.3 s after start instead of 3 min) finds an update: Install, and one
# notification naming it -- never an install.
func test_background_check(previous: Node) -> Node:
	DirAccess.remove_absolute(D.path_join("staged"))
	put("channel", "stable")
	put("latest.stable", "0.0.5")
	var menu3: Node = load("res://core/ui/card_ui/settings/general_settings_menu.tscn").instantiate()
	previous.queue_free()
	await process_frame
	root.add_child(menu3)
	await process_frame
	# A method, disconnected before quit: lambdas left on the NotificationManager resource abort
	# Godot's teardown ("double free").
	var nm = load("res://core/global/notification_manager.tres")
	nm.notification_queued.connect(note)
	nm.notification_sent.connect(note)
	var os3 = load("res://plugins/retroforge/retroforge_os.gd").new()
	os3.tool = D.path_join("../fake-update")
	os3.systemctl = D.path_join("../fake-systemctl")
	os3.first_check_delay = 0.3
	os3.in_game = func() -> bool: return false  # LaunchManager needs InputPlumber, absent here
	os3.ready(root)
	await wait(1.2)
	var b3: Node = menu3.get_node("MarginContainer/VBoxContainer/UpdateSection/RetroForgeUpdateButton")
	check("background check: found 0.0.5, offers Install", [b3.button_text, b3.description], ["Install", "RetroForge 0.0.5 is available (you have 0.0.3)."])
	nm.notification_queued.disconnect(note)
	nm.notification_sent.disconnect(note)
	check("background check: one notification naming it", notes.has("RetroForge 0.0.5 is available: Settings > General > Updates"), true)
	check("background check: nothing installed", FileAccess.file_exists(D.path_join("staged")), false)
	return menu3

# A dev card: /etc/retroforge/ota.conf pins `dev`. The dropdown shows it, greyed out with the file
# that pins it, and a check asks the dev channel only -- never stable or beta, never a set-channel.
func test_pinned(previous: Node) -> void:
	put("pinned", "")
	put("latest.dev", "")
	var sets_before := FileAccess.get_file_as_string(D.path_join("calls")).count("set-channel")
	var menu4: Node = load("res://core/ui/card_ui/settings/general_settings_menu.tscn").instantiate()
	previous.queue_free()
	await process_frame
	root.add_child(menu4)
	await process_frame
	var os4 = load("res://plugins/retroforge/retroforge_os.gd").new()
	os4.tool = D.path_join("../fake-update")
	os4.systemctl = D.path_join("../fake-systemctl")
	os4.ready(root)
	await wait(0.5)
	var box: Node = menu4.get_node("MarginContainer/VBoxContainer/UpdateSection")
	var b4: Node = box.get_node("RetroForgeUpdateButton")
	var c4: Node = box.get_node("RetroForgeUpdateChannel")
	check("pinned: dropdown lists dev after Stable and Beta, dev selected",
		[c4.option_button.item_count, c4.option_button.get_item_text(2), c4.selected], [3, "dev", 2])
	check("pinned: dropdown greyed out, names the file that pins it",
		[c4.disabled, c4.description], [true, "Set by /etc/retroforge/ota.conf on this device."])
	b4.button_up.emit()
	await wait(0.5)
	check("pinned: nothing on dev -- no offer, the dropdown stays greyed out",
		[b4.button_text, b4.description, c4.disabled], ["Check for updates", "No update found on the dev channel.", true])
	put("latest.dev", "20261018.1200")
	b4.button_up.emit()
	await wait(0.5)
	check("pinned: a bundle seeded on dev is offered", [b4.button_text, b4.description],
		["Install", "RetroForge 20261018.1200 is available (you have 0.0.3)."])
	check("pinned: no set-channel was ever asked",
		FileAccess.get_file_as_string(D.path_join("calls")).count("set-channel"), sets_before)

var notes: Array[String] = []
func note(n) -> void:
	notes.append(n.text)

# A player's press on an OGUI Toggle, as its _gui_input does on ui_accept.
func press(toggle: Node) -> void:
	toggle.button_pressed = not toggle.button_pressed
	toggle.toggled.emit(toggle.button_pressed)

# Remote access: the switch starts and stops retroforge-pairingd and shows its real state.
func test_pairing(box: Node, channel: Node) -> void:
	var pairing: Node = box.get_node_or_null("RetroForgePairing")
	check("pairing: a Remote access switch under the update channel and, on a card, Internal storage", pairing.get_index(), channel.get_index() + 6)
	check("pairing: off at start, says how to turn it on", [pairing.button_pressed, "Turn on" in pairing.description], [false, true])
	press(pairing)
	await wait(0.5)
	check("pairing: on starts the unit", FileAccess.file_exists(D.path_join("pairing")), true)
	check("pairing: on says where to send the key", [pairing.button_pressed, ":32000/register" in pairing.description], [true, true])
	DirAccess.remove_absolute(D.path_join("pairing"))  # stopped elsewhere (a crash, ssh)
	load("res://assets/state/states/settings_general.tres").state_entered.emit(null)
	await wait(0.2)
	check("pairing: reopening Settings > General shows a stop made elsewhere, without acting on it",
		[pairing.button_pressed, FileAccess.get_file_as_string(D.path_join("systemctl-calls")).count("stop")], [false, 0])
	press(pairing)
	await wait(0.5)
	press(pairing)
	await wait(0.5)
	check("pairing: off stops the unit", [FileAccess.file_exists(D.path_join("pairing")), pairing.button_pressed], [false, false])
	check("pairing: only start, stop and is-active are asked",
		Array(FileAccess.get_file_as_string(D.path_join("systemctl-calls")).split("\n", false)).filter(func(l): return not (l.begins_with("is-active") or l == "start retroforge-pairingd.service" or l == "stop retroforge-pairingd.service")), [])
GD
    out="$(cd "$OGUI_PROJECT" && FAKE_DIR="$T/updates/d" timeout 120 "$GODOT" --headless --path . --script res://retroforge_updates_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_updates_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi

    # ===============================================================================================
    # Settings > Display > Reduced UI resolution (display_settings.gd), against a fake xprop: on, the
    # shell's own display (gamescope's Xwayland 0) is set to the design size at the output's aspect
    # and Godot draws it 1:1; the viewport stretch is left for a full-size shell behind a game. The
    # stretch drew the same pixels and then copied them, scaled, into an output-sized window every
    # frame (1.9 ms more GPU per frame on the Air X's Adreno 610). The Vulkan renderer switch below it.
    CASE="display"
    mkdir -p "$T/display/bin" "$T/display/d" "$T/display/home"
    printf '#!/bin/sh\nfor a; do last=$a; done\necho "$last" >> "$FAKE_DIR/xprop-calls"\n' >"$T/display/bin/xprop"
    printf '#!/bin/sh\necho "$*" >> "$FAKE_DIR/gamescopectl-calls"\n' >"$T/display/bin/gamescopectl"
    chmod +x "$T/display/bin/xprop" "$T/display/bin/gamescopectl"
    cat >"$OGUI_PROJECT/retroforge_display_test.gd" <<'GD'
extends SceneTree

var failed := 0
var D := OS.get_environment("FAKE_DIR")

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   display -- ", what)
	else:
		failed += 1
		print("  FAIL display -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func calls() -> Array:
	return Array(FileAccess.get_file_as_string(D.path_join("xprop-calls")).split("\n", false))

func run() -> void:
	var DisplaySettings = load("res://plugins/retroforge/display_settings.gd")
	DisplaySettings._output = Vector2i(1920, 1080)  # a headless Godot has no screen
	root.content_scale_size = Vector2i(1280, 800)
	var settings := load("res://core/global/settings_manager.tres") as SettingsManager
	settings.set_value("retroforge", "reduced_ui_resolution", true)
	var d = DisplaySettings.new()
	d.apply_all(self)
	check("reduced: the shell's display is the design size at the output's aspect", calls(), ["1,1920,1080,0", "0,1422,800,0"])
	check("reduced: Godot draws it 1:1", root.content_scale_mode, Window.CONTENT_SCALE_MODE_CANVAS_ITEMS)
	d.set_backgrounded(true)
	check("reduced, behind a game: no display change, still 1:1", [calls().size(), root.content_scale_mode], [2, Window.CONTENT_SCALE_MODE_CANVAS_ITEMS])
	d.set_backgrounded(false)
	d._on_reduced_ui_toggled(false)
	check("off: the shell's display goes back to the output size", calls().back(), "0,1920,1080,0")
	check("off: Game resolution's Native is still the output size", d.size_for("native"), Vector2i(1920, 1080))
	d.set_backgrounded(true)
	check("off, behind a game: the design size through Godot's stretch, no display change", [calls().size(), root.content_scale_mode], [3, Window.CONTENT_SCALE_MODE_VIEWPORT])
	d.set_backgrounded(false)
	check("off, brought up over the game: the output size again", root.content_scale_mode, Window.CONTENT_SCALE_MODE_CANVAS_ITEMS)
	DisplaySettings._output = Vector2i(1280, 960)
	check("a panel no bigger than the design size (Air Y, 1280x960) keeps its size", d.reduced_size(), Vector2i(1280, 960))
	await test_renderer(DisplaySettings)
	await test_pixel_shift(DisplaySettings)
	quit(failed)

func gamescopectl_calls() -> Array:
	return Array(FileAccess.get_file_as_string(D.path_join("gamescopectl-calls")).split("\n", false))

# Pixel shift: offered only on a board with an OLED panel; gamescope starts with it on there, so a
# switch turned off is turned off again at every start of the shell.
func test_pixel_shift(DisplaySettings) -> void:
	OS.set_environment("RETROFORGE_UI_RENDERER", "")
	root.get_node("DisplaySettings").free()  # test_renderer's; attach() finds the first one
	var menu: Node = load("res://core/ui/common/settings/display_settings_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	OS.set_environment("RETROFORGE_PANEL_OLED", "0")
	var lcd = DisplaySettings.new()
	lcd.tree = self
	lcd.attach()
	check("pixel shift: no switch on an LCD", menu.find_child("RetroForgePixelShift", true, false), null)
	lcd.detach()
	await process_frame
	OS.set_environment("RETROFORGE_PANEL_OLED", "1")
	OS.set_environment("RETROFORGE_SECONDARY_PANEL_OLED", "1")
	var d = DisplaySettings.new()
	d.tree = self
	d.attach()
	var toggle: Node = menu.find_child("RetroForgePixelShift", true, false)
	check("pixel shift: on an OLED, on by default, under Reduced UI resolution", [toggle != null, toggle.button_pressed if toggle else null, toggle.get_index() if toggle else -1], [true, true, menu.find_child("RetroForgeReducedUI", true, false).get_index() + 1])
	check("pixel shift: gamescope is left as it started", gamescopectl_calls(), [])
	toggle.button_pressed = false
	toggle.toggled.emit(false)
	check("pixel shift: off turns both OLED panels' shift off, and is stored", [gamescopectl_calls(), d.pixel_shift_enabled()], [["pixel_shift 0", "pixel_shift_secondary 0"], false])
	DisplaySettings.new().apply_all(self)
	check("pixel shift: stored off is turned off again at the shell's start", gamescopectl_calls().slice(2), ["pixel_shift 0", "pixel_shift_secondary 0"])
	toggle.button_pressed = true
	toggle.toggled.emit(true)
	check("pixel shift: on again", gamescopectl_calls().slice(4), ["pixel_shift 1", "pixel_shift_secondary 1"])
	d.detach()

# Vulkan renderer: offered only where the board starts the shell on OpenGL; the choice goes to
# ~/.config/retroforge/display.conf as UI_RENDERER=, which retroforge-session reads.
func test_renderer(DisplaySettings) -> void:
	var conf := OS.get_environment("HOME").path_join(".config/retroforge/display.conf")
	var menu: Node = load("res://core/ui/common/settings/display_settings_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	OS.set_environment("RETROFORGE_UI_RENDERER", "")
	var plain = DisplaySettings.new()
	plain.tree = self
	plain.attach()
	check("renderer: no Vulkan switch on a board with no default", menu.find_child("RetroForgeVulkanRenderer", true, false), null)
	plain.detach()
	await process_frame
	OS.set_environment("RETROFORGE_UI_RENDERER", "opengl")
	DirAccess.make_dir_recursive_absolute(conf.get_base_dir())
	FileAccess.open(conf, FileAccess.WRITE).store_string("OTHER=1\n")
	var d = DisplaySettings.new()
	d.tree = self
	d.attach()
	var toggle: Node = menu.find_child("RetroForgeVulkanRenderer", true, false)
	check("renderer: the switch is offered, off (OpenGL, the board's default)", [toggle != null, toggle.button_pressed if toggle else null, d.chosen_renderer()], [true, false, "opengl"])
	check("renderer: right under Reduced UI resolution", toggle.get_index(), menu.find_child("RetroForgeReducedUI", true, false).get_index() + 1)
	toggle.button_pressed = true
	toggle.toggled.emit(true)  # as a press does (OGUI's Toggle)
	check("renderer: on writes UI_RENDERER=vulkan, keeping the file's other lines", FileAccess.get_file_as_string(conf), "OTHER=1\nUI_RENDERER=vulkan\n")
	toggle.button_pressed = false
	toggle.toggled.emit(false)  # as a press does (OGUI's Toggle)
	check("renderer: off writes UI_RENDERER=opengl, once", FileAccess.get_file_as_string(conf), "OTHER=1\nUI_RENDERER=opengl\n")
	FileAccess.open(conf, FileAccess.WRITE).store_string("UI_RENDERER=vulkan\n")
	check("renderer: a stored vulkan shows the switch on", DisplaySettings.new().chosen_renderer(), "vulkan")
GD
    out="$(cd "$OGUI_PROJECT" && FAKE_DIR="$T/display/d" HOME="$T/display/home" PATH="$T/display/bin:$PATH" timeout 120 "$GODOT" --headless --path . --script res://retroforge_display_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_display_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi

    # ===============================================================================================
    # The Settings menu's layout (settings_layout.gd, 2026-12-01) in OGUI's own settings_menu.tscn, set
    # up as plugin.gd does: the tabs in three groups with Games and Developer pages of ours; Pause game
    # in menus and Fast cores only on Games, Game crash dumps on Developer; Display as Screen,
    # Screensaver, Effects, with OGUI's Animated Effects moved there from General; the theme buttons'
    # Up reaching the rows above them (OGUI 0.47.0 pointed it at a node that no longer exists).
    CASE="settings-layout"
    mkdir -p "$T/layout/home"
    cat >"$OGUI_PROJECT/retroforge_layout_test.gd" <<'GD'
extends SceneTree

const P := "res://plugins/retroforge/"
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   settings-layout -- ", what)
	else:
		failed += 1
		print("  FAIL settings-layout -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

## A box's rows: "Heading:" for a section label, "|" for a line, else the node's name.
func rows(box: Node) -> Array:
	var out := []
	for c in box.get_children():
		if c is HSeparator:
			out.append("|")
		elif c.scene_file_path.ends_with("section_label.tscn"):
			out.append(str(c.text) + ":")
		elif c is Control:
			out.append(str(c.name))
	return out

func run() -> void:
	OS.set_environment("RETROFORGE_PANEL_OLED", "1")
	OS.set_environment("RETROFORGE_UI_RENDERER", "")
	var menu: Node = load("res://core/ui/card_ui/settings/settings_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	var display = load(P + "display_settings.gd").new()
	display.tree = self
	display.attach()
	var layout = load(P + "settings_layout.gd").new().setup(self)
	var games_page = load(P + "steam_settings.gd").new().setup(self, "Games")
	var games: Node = games_page.box if games_page.attach("LibraryButton") else null
	var dev_page = load(P + "steam_settings.gd").new().setup(self, "Developer")
	var dev: Node = dev_page.box if dev_page.attach("DisksButton") else null
	layout.section(games, "While playing")
	layout.section(dev, "Debugging")
	load(P + "pause_on_menu.gd").new().setup(self).attach(games)
	load(P + "fast_cores_setting.gd").new().setup(self).attach(games)
	load(P + "crash_dumps_setting.gd").new().setup(self).attach(dev)
	load(P + "insights_setting.gd").new().setup(self).attach(dev)
	var line: Node = layout.arrange_display()
	var saver = load(P + "screensaver.gd").new().setup(self, P)
	check("the screensaver's rows go to Display", saver.attach(line.get_parent(), line.get_index() + 1), true)
	check("the theme buttons' Up is fixed", layout.fix_theme_focus(), true)
	check("the tabs are put in order", layout.order_tabs(), true)

	var buttons: Node = menu.find_child("GeneralButton", true, false).get_parent()
	check("tabs: General, (Stores), Library, Games | Display, Audio, Controllers, Network, Bluetooth, Disks | Developer, Logging, Processes",
		rows(buttons), ["GeneralButton", "LibraryButton", "RetroForgeGamesButton", "|", "DisplayButton", "AudioButton",
		"ControllerButton", "NetworkButton", "BluetoothButton", "DisksButton", "|", "RetroForgeDeveloperButton",
		"LoggingButton", "ProcessesButton"])
	check("Games: While playing, with Pause game in menus and Fast cores only",
		rows(games), ["While playing:", "|", "RetroForgePauseInMenus", "RetroForgeFastCores"])
	check("Developer: Debugging, with Game crash dumps (Developer tools only on dev images), Usage data last",
		rows(dev), ["Debugging:", "|", "RetroForgeCrashDumps", "RetroForgeInsights"])
	check("Usage data is on with no answer saved (only INSIGHTS=off stops it)",
		dev.get_node("RetroForgeInsights").button_pressed, true)
	var box: Node = menu.find_child("DisplaySettings", true, false).get_node("VBoxContainer")
	check("Display: Screen, Screensaver (with Pixel shift on OLED), Effects (Animated Effects, Blur)",
		rows(box), ["Screen:", "|", "ScaleSlider", "RetroForgeGameResolution", "RetroForgeReducedUI",
		"Screensaver:", "|", "RetroForgeScreensaver", "RetroForgeScreensaverStyle", "RetroForgePixelShift",
		"Effects:", "|", "AnimatedEffectsToggle", "BlurToggle"])
	var lines := []
	for c in box.get_children():
		if c is Control and "hsep" in c and c.hsep and c.hsep.visible:
			lines.append(str(c.name))
	check("Display: no row draws a line of its own; only the headings have one", lines, [])
	var general: Node = menu.find_child("GeneralSettings", true, false).get_node("MarginContainer/VBoxContainer/UpdateSection")
	var left := []
	for n in ["AnimatedEffectsToggle", "RetroForgePauseInMenus", "RetroForgeFastCores", "RetroForgeCrashDumps", "RetroForgeScreensaver"]:
		if general.get_node_or_null(n):
			left.append(n)
	check("none of them is left in General", left, [])
	# Up and Down walk the whole Display page, the moved Animated Effects included.
	for i in 3:
		await process_frame
	var ups := []
	var at: Control = box.get_node("BlurToggle")
	for i in 12:
		ups.append(str(at.name))
		var next: Node = at.get_node_or_null(at.focus_neighbor_top)
		if next == null or next == at or next.name == "BlurToggle":
			break
		at = next
	check("Display: Up from Blur walks every row to the top", ups, ["BlurToggle", "AnimatedEffectsToggle",
		"RetroForgePixelShift", "RetroForgeScreensaverStyle", "RetroForgeScreensaver", "RetroForgeReducedUI",
		"RetroForgeGameResolution", "ScaleSlider"])
	# The moved row's focus is Display's: General's FocusGroup, which followed it there, would open
	# General on a row it no longer has (nothing focused, presses lost).
	var animated: Control = box.get_node("AnimatedEffectsToggle")
	animated.focus_entered.emit()
	check("focusing Animated Effects is Display's current row, not General's",
		[box.get_node("FocusGroup").current_focus == animated, general.get_node("FocusGroup").current_focus == animated], [true, false])
	# A press on every row saves its setting where its consumer reads it.
	var sm := load("res://core/global/settings_manager.tres") as SettingsManager
	var press := InputEventAction.new()
	press.action = "ui_accept"
	press.pressed = true
	var saved := []
	for row in [["BlurToggle", "display", "enable_overlay_blur"], ["AnimatedEffectsToggle", "general", "animated_effects"]]:
		var t: Control = box.get_node(row[0])
		var before := sm.get_value(row[1], row[2], false) as bool
		t._gui_input(press)
		saved.append(sm.get_value(row[1], row[2], false) as bool != before)
	var pause: Control = games.get_node("RetroForgePauseInMenus")
	var paused := sm.get_value("retroforge", "pause_in_menus", true) as bool
	pause._gui_input(press)
	saved.append(sm.get_value("retroforge", "pause_in_menus", true) as bool != paused)
	var minutes: Control = box.get_node("RetroForgeScreensaver")
	minutes.item_selected.emit(2)
	saved.append(sm.get_value("retroforge", "screensaver_minutes", 0) == saver.MINUTES[2])
	check("a press saves Blur, Animated Effects, Pause game in menus; a choice saves the screensaver's minutes", saved, [true, true, true, true])
	var gs: Node = menu.find_child("GeneralSettings", true, false)
	var astray := []
	for c in general.get_children():
		if c is Control and c.focus_mode == Control.FOCUS_ALL:
			for p in [c.focus_neighbor_top, c.focus_neighbor_bottom]:
				var n: Node = c.get_node_or_null(p)
				if n == null or not gs.is_ancestor_of(n):
					astray.append("%s -> %s" % [c.name, p])
	check("General: Up and Down from every row stay on General", astray, [])
	var themes: Node = menu.find_child("ThemeButtonContainer", true, false)
	var first: Control = null
	for c in themes.get_children():
		if c is Control:
			first = c
			break
	var up: Node = first.get_node_or_null(first.focus_neighbor_top)
	check("Up from the first theme button leaves the themes", up != null and not themes.is_ancestor_of(up), true)
	layout.detach()
	check("detach puts Animated Effects back in General", general.get_node_or_null("AnimatedEffectsToggle") != null, true)
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$T/layout/home" timeout 120 "$GODOT" --headless --path . --script res://retroforge_layout_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_layout_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi

    # ===============================================================================================
    # First boot's Finished page (OGUI patch 0088) against the plugin's Settings row: its toggle, "Help
    # improve RetroForge by sending anonymous usage data", is on by default, and Start playing saves it
    # as what the row (and retroforge-insights) read: on as on, off as off. With no answer saved the
    # row is on.
    CASE="first-boot-insights"
    mkdir -p "$T/fbi/home"
    cat >"$OGUI_PROJECT/retroforge_fbi_test.gd" <<'GD'
extends SceneTree

const P := "res://plugins/retroforge/"
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   first-boot-insights -- ", what)
	else:
		failed += 1
		print("  FAIL first-boot-insights -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func run() -> void:
	var row = load(P + "insights_setting.gd")
	check("no answer saved: the Settings row is on", row.enabled(), true)
	var menu: Node = load("res://core/ui/card_ui/ootbe/first_boot_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	check("no page of its own any more", menu.find_child("InsightsSelect", true, false), null)
	var finish: Node = menu.find_child("FinishMenu", true, false)
	var toggle: Node = finish.get_node("%InsightsToggle")
	check("Finished has the toggle", toggle.text, "Help improve RetroForge by sending anonymous usage data")
	check("the toggle is on by default", toggle.button_pressed, true)
	check("the toggle sits just above Start playing, a space either side", toggle.get_index() + 2, finish.get_node("%NextButton").get_index())
	var sm := load("res://assets/state/state_machines/first_boot_state_machine.tres") as StateMachine
	sm.push_state(load("res://assets/state/states/first_boot_finished.tres"))
	await create_timer(1.5).timeout
	check("Start playing has the focus when Finished shows", root.gui_get_focus_owner() == finish.get_node("%NextButton"), true)
	finish.get_node("%NextButton").button_up.emit()
	check("Start playing with it on writes INSIGHTS=on", FileAccess.get_file_as_string(row.conf_path()).contains("\nINSIGHTS=on\n"), true)
	check("on: the Settings row reads on", row.enabled(), true)
	toggle.button_pressed = false
	finish.get_node("%NextButton").button_up.emit()
	check("Start playing with it off writes INSIGHTS=off", FileAccess.get_file_as_string(row.conf_path()).contains("\nINSIGHTS=off\n"), true)
	check("off: the Settings row reads off", row.enabled(), false)
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$T/fbi/home" XDG_CONFIG_HOME="$T/fbi/home/.config" timeout 120 "$GODOT" --headless --path . --script res://retroforge_fbi_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_fbi_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi

    # ===============================================================================================
    # Settings > General > Time zone (time_zone_settings.gd) in OGUI's own scenes, against a fake
    # timedatectl: the row sits under Language, lists the zones at the page's first visit, sets one
    # through timedatectl and moves OGUI's clock to it at once.
    CASE="time-zone"
    if [ -f "$ZONEINFO/zonenow.tab" ]; then
    mkdir -p "$T/tz/etc" "$T/tz/d"
    ln -sfn ../usr/share/zoneinfo/Europe/London "$T/tz/etc/localtime"
    cat >"$T/tz/timedatectl" <<'SH'
#!/bin/bash
# Fake timedatectl: set-timezone moves the link, unless $FAKE_DIR/refuse (polkit said no).
echo "$*" >> "$FAKE_DIR/calls"
[ -e "$FAKE_DIR/refuse" ] && { echo "Failed to set time zone: Access denied" >&2; exit 1; }
[ "$1 $2" = "--no-ask-password set-timezone" ] || exit 2
ln -sfn "../usr/share/zoneinfo/$3" "$FAKE_DIR/../etc/localtime"
SH
    chmod +x "$T/tz/timedatectl"
    cat >"$OGUI_PROJECT/retroforge_time_zone_test.gd" <<'GD'
extends SceneTree

var failed := 0
var D := OS.get_environment("FAKE_DIR")
var notes: Array[String] = []

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   time-zone -- ", what)
	else:
		failed += 1
		print("  FAIL time-zone -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func wait(sec: float) -> void:
	await create_timer(sec).timeout

func note(n) -> void:
	if not notes.has(n.text):  # queued, then sent
		notes.append(n.text)

func calls() -> Array:
	return Array(FileAccess.get_file_as_string(D.path_join("calls")).split("\n", false))

func link(zone: String) -> void:
	OS.execute("ln", ["-sfn", "../usr/share/zoneinfo/" + zone, D.path_join("../etc/localtime")])

# OGUI's context bar, reduced to what its script and the clock use (the scene brings InputPlumber).
func context_bar() -> Node:
	var bar := PanelContainer.new()
	bar.name = "ContextBar"
	for label_name in ["TimeLabel", "DebugLabel"]:
		var label := Label.new()
		label.name = label_name
		bar.add_child(label)
		label.owner = bar
		label.unique_name_in_owner = true
	bar.set_script(load("res://core/ui/card_ui/navigation/context_bar_menu.gd"))
	return bar

func clock_in(bar: Node, tz: GDScript, zone: String) -> bool:
	var now := int(Time.get_unix_time_from_system())
	var data: PackedByteArray = tz.read(OS.get_environment("ZONEINFO"), zone)
	return [0, 2].any(func(s): return bar._format_time(tz.local_time(data, now - s)) == bar.get_node("%TimeLabel").text)

func run() -> void:
	root.size = Vector2i(1280, 800)
	var processor := ResourceProcessor.new()  # card_ui.tscn has one: it drives every Command
	processor.registry = load("res://core/systems/resource/resource_registry.tres") as ResourceRegistry
	root.add_child(processor)
	var nm = load("res://core/global/notification_manager.tres")
	nm.notification_queued.connect(note)
	nm.notification_sent.connect(note)
	var TimeZones: GDScript = load("res://plugins/retroforge/time_zones.gd")
	var general_state = load("res://assets/state/states/settings_general.tres")
	# Settings > Logging has a row per logger, named after it: one is a ContextBar too, and comes first
	# in OGUI's tree, so a lookup by name found it and no clock (HW, Pocket ACE, 2026-11-25).
	var logging_row := VBoxContainer.new()
	logging_row.name = "ContextBar"
	var settings_page := Control.new()
	settings_page.add_child(logging_row)
	root.add_child(settings_page)
	var bar := context_bar()
	root.add_child(bar)
	var menu: Node = load("res://core/ui/card_ui/settings/general_settings_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	var tz = load("res://plugins/retroforge/time_zone_settings.gd").new()
	tz.timedatectl = D.path_join("../timedatectl")
	tz.zoneinfo = OS.get_environment("ZONEINFO")
	tz.localtime = D.path_join("../etc/localtime")
	tz.setup(self)
	check("attaches to OGUI's layout", tz.attach(), true)
	await process_frame
	var box: Node = menu.get_node("MarginContainer/VBoxContainer/UpdateSection")
	var row: Node = box.get_node_or_null("RetroForgeTimeZone")
	check("the row sits right under Language", row.get_index(), box.get_node("LanguageDropdown").get_index() + 1)
	general_state.state_entered.emit(null)
	await process_frame
	var options: OptionButton = row.option_button
	check("a visit lists the zones, the current one selected", [options.item_count > 80, options.get_item_metadata(row.selected)], [true, "Europe/London"])
	var ogui_timer: Timer = bar.get_children().filter(func(n): return n is Timer)[0]
	check("the zone OGUI started in: its clock is left alone", ogui_timer.timeout.is_connected(bar._on_update_time), true)
	options.show_popup()
	await process_frame
	check("the list fits the screen and scrolls", [options.get_popup().visible, options.get_popup().size.y <= root.size.y], [true, true])
	options.get_popup().hide()
	link("Europe/Brussels")  # timedatectl over ssh
	general_state.state_entered.emit(null)
	await process_frame
	check("a zone set elsewhere is shown at the next visit", [options.get_item_text(row.selected).ends_with("Europe/Brussels"), calls()], [true, []])
	check("and OGUI's clock follows it", clock_in(bar, TimeZones, "Europe/Brussels"), true)

	var zones := range(options.item_count).map(func(i): return options.get_item_metadata(i))
	var tokyo := zones.find("Asia/Tokyo")
	options.select(tokyo)
	row.item_selected.emit(tokyo)
	check("locked while it is set", row.disabled, true)
	await wait(1.0)
	check("a choice goes to timedatectl, without a password prompt", calls(), ["--no-ask-password set-timezone Asia/Tokyo"])
	check("then it is selected and unlocked", [options.get_item_metadata(row.selected), row.disabled], ["Asia/Tokyo", false])
	check("OGUI's clock shows it at once", clock_in(bar, TimeZones, "Asia/Tokyo"), true)
	await wait(1.5)
	check("and after OGUI's own clock tick", clock_in(bar, TimeZones, "Asia/Tokyo"), true)
	tokyo = range(options.item_count).filter(func(i): return options.get_item_metadata(i) == "Asia/Tokyo")[0]
	row.item_selected.emit(tokyo)
	row.item_selected.emit(-1)  # OGUI's Dropdown with no item focused in the popup
	await wait(0.5)
	check("the zone already set, or no item, asks nothing", calls().size(), 1)

	FileAccess.open(D.path_join("refuse"), FileAccess.WRITE).store_string("")
	var lima: int = range(options.item_count).filter(func(i): return options.get_item_metadata(i) == "America/Lima")[0]
	options.select(lima)
	row.item_selected.emit(lima)
	await wait(1.0)
	check("a refusal says so and goes back to the zone in force", [notes, options.get_item_metadata(row.selected), row.disabled], [["Could not set the time zone"], "Asia/Tokyo", false])
	check("and the clock keeps it", clock_in(bar, TimeZones, "Asia/Tokyo"), true)

	tz.detach()
	await process_frame
	check("detach: the row goes, OGUI's clock is its own again",
		[box.has_node("RetroForgeTimeZone"), ogui_timer.timeout.is_connected(bar._on_update_time), ogui_timer.timeout.get_connections().size()], [false, true, 1])
	# OGUI's watchdog thread still looped while the engine freed its singletons, and Godot aborted.
	load("res://core/systems/threading/watchdog_thread.tres").stop()
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && TZ=UTC FAKE_DIR="$T/tz/d" ZONEINFO="$ZONEINFO" timeout 120 "$GODOT" --headless --path . --script res://retroforge_time_zone_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_time_zone_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi
    fi

    # The screensaver (screensaver.gd, screensaver_screen.gd): its rows, the input that ends it, the
    # art it shows (only what is on the device, the recently played first) and the bouncing logo.
    CASE="screensaver"
    SS="$T/screensaver"
    mkdir -p "$SS/home" "$SS/data" "$SS/bin"
    printf '#!/bin/sh\necho "$*" >> "$FAKE_DIR/gamescopectl-calls"\n' >"$SS/bin/gamescopectl"
    chmod +x "$SS/bin/gamescopectl"
    cat >"$OGUI_PROJECT/retroforge_screensaver_test.gd" <<'GD'
extends SceneTree

var failed := 0
var H := OS.get_environment("HOME")
var D := OS.get_environment("FAKE_DIR")

func panel_calls() -> Array:
	return Array(FileAccess.get_file_as_string(D.path_join("gamescopectl-calls")).split("\n", false))

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   screensaver -- ", what)
	else:
		failed += 1
		print("  FAIL screensaver -- ", what, ": got ", got, ", want ", want)

class Probe extends Node:
	var got: Array[String] = []
	func _input(event: InputEvent) -> void:
		got.append(("release " if event.is_released() else "") + (event as InputEventAction).action)

func _initialize() -> void:
	run.call_deferred()

func wait(sec: float) -> void:
	await create_timer(sec).timeout

func action(pressed: bool, name := "ui_accept") -> InputEventAction:
	var ev := InputEventAction.new()
	ev.action = name
	ev.pressed = pressed
	return ev

func image(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var img := Image.create(64, 36, false, Image.FORMAT_RGB8)
	img.fill(Color.DARK_SLATE_BLUE)
	if path.ends_with(".jpg"):
		img.save_jpg(path)
	else:
		img.save_png(path)

func rom(item_name: String, file: String, installed := true) -> LibraryItem:
	var launch := LibraryLaunchItem.new()
	launch._provider_id = "retroforge-roms"
	launch.name = item_name
	launch.installed = installed
	launch.metadata = {"system": "snes", "rom": "/r/snes/" + file}
	var item := LibraryItem.new()
	item.name = item_name
	item.launch_items = [launch]
	return item

func steam(item_name: String, appid: int) -> LibraryItem:
	var launch := LibraryLaunchItem.new()
	launch._provider_id = "retroforge-steam"
	launch.installed = true
	launch.args = PackedStringArray(["steam://rungameid/%d" % appid])
	var item := LibraryItem.new()
	item.name = item_name
	item.launch_items = [launch]
	return item

func store(item_name: String, id: String, hero: String) -> LibraryItem:
	var launch := LibraryLaunchItem.new()
	launch._provider_id = "retroforge-gog"
	launch.provider_app_id = id
	launch.installed = true
	launch.metadata = {"store": "gog", "art": {"hero": hero}}
	var item := LibraryItem.new()
	item.name = item_name
	item.launch_items = [launch]
	return item

## An app OGUI lists from a .desktop file (library_desktop.gd: provider_app_id is the file's path).
func desktop(item_name: String, file: String) -> LibraryItem:
	var launch := LibraryLaunchItem.new()
	launch._provider_id = "desktop"
	launch.provider_app_id = file
	launch.installed = true
	var item := LibraryItem.new()
	item.name = item_name
	item.launch_items = [launch]
	return item

func screen(screen_style: String) -> Node:
	var s: Node = load("res://plugins/retroforge/screensaver_screen.gd").new()
	s.setup(screen_style, "res://plugins/retroforge/screensaver_logo.png")
	root.add_child(s)
	return s

func run() -> void:
	root.size = Vector2i(1280, 800)
	var Screen: GDScript = load("res://plugins/retroforge/screensaver_screen.gd")
	var media := H.path_join(".local/share/retroforge/media/snes")
	image(media.path_join("Alpha.sfc-fanart.png"))
	image(media.path_join("Alpha.sfc-wheel.png"))
	image(media.path_join("Bravo.sfc-screen.png"))
	image(media.path_join("Hidden.sfc-fanart.png"))
	image(media.path_join("Away.sfc-fanart.png"))
	var steam_root := OS.get_environment("XDG_DATA_HOME").path_join("Steam")
	image(steam_root.path_join("appcache/librarycache/620/library_hero.jpg"))
	image(H.path_join(".cache/retroforge/steam-art/400/library_hero.jpg"))
	var hero_url := "https://example.invalid/hero.jpg"
	image(H.path_join(".cache/retroforge/store-art/gog/123/hero-" + hero_url.sha1_text().left(12)))

	var hero := BoxArtProvider.LAYOUT.BANNER
	var logo := BoxArtProvider.LAYOUT.LOGO
	check("a ROM's fan art, and its wheel as the logo", [Screen.local_art(rom("Alpha", "Alpha.sfc"), hero) != "", Screen.local_art(rom("Alpha", "Alpha.sfc"), logo) != ""], [true, true])
	check("a ROM with only a screenshot: that, and no logo", [Screen.local_art(rom("Bravo", "Bravo.sfc"), hero).ends_with("Bravo.sfc-screen.png"), Screen.local_art(rom("Bravo", "Bravo.sfc"), logo)], [true, ""])
	check("a ROM without art: none (never fetched)", Screen.local_art(rom("Charlie", "Charlie.sfc"), hero), "")
	check("a Steam game: the client's cached hero", Screen.local_art(steam("Portal 2", 620), hero), steam_root.path_join("appcache/librarycache/620/library_hero.jpg"))
	check("a Steam game: a hero we fetched before", Screen.local_art(steam("Dota", 400), hero), H.path_join(".cache/retroforge/steam-art/400/library_hero.jpg"))
	check("a Steam game with neither: none", Screen.local_art(steam("Other", 500), hero), "")
	check("a store game: its fetched hero", Screen.local_art(store("Gog", "123", hero_url), hero) != "", true)
	check("a store game not fetched: none", Screen.local_art(store("Gog2", "124", hero_url), hero), "")
	var Store: GDScript = load("res://plugins/retroforge/library_store.gd")
	var shipped := "/usr/share/retroforge/stores/art/xbox-remoteplay/hero.png"
	check("a tile's art the image ships: read where it is; no other local file, none outside the folder",
		[Store.art_dest("/c", store("Remote", "remoteplay", shipped).launch_items[0], hero),
		Store.art_dest("/c", store("Odd", "125", "/etc/passwd").launch_items[0], hero),
		Store.art_dest("/c", store("Up", "126", "/usr/share/retroforge/stores/art/../../../../etc/passwd").launch_items[0], hero)],
		[shipped, "", ""])
	check("shipped art the image lacks: none, and nothing is fetched for it",
		[Store.fetch_art(H.path_join(".cache/retroforge/store-art"), store("Remote", "remoteplay", shipped).launch_items[0], hero),
		FileAccess.file_exists(shipped + ".missing")], ["", false])
	# The repo's copy of /usr/share/retroforge/desktop-art (image/desktop-art/moonlight.sh).
	var Paths: GDScript = load("res://plugins/retroforge/art_paths.gd")
	Paths.desktop_art_dir = OS.get_environment("DESKTOP_ART")
	var moon_file := "/usr/share/applications/com.moonlight_stream.Moonlight.desktop"
	var moon_art := OS.get_environment("DESKTOP_ART").path_join("com.moonlight_stream.Moonlight")
	check("Moonlight's desktop app: the art the image ships, for every layout",
		[Screen.local_art(desktop("Moonlight", moon_file), BoxArtProvider.LAYOUT.GRID_PORTRAIT),
		Screen.local_art(desktop("Moonlight", moon_file), BoxArtProvider.LAYOUT.GRID_LANDSCAPE),
		Screen.local_art(desktop("Moonlight", moon_file), hero), Screen.local_art(desktop("Moonlight", moon_file), logo)],
		[moon_art.path_join("portrait.png"), moon_art.path_join("landscape.png"), moon_art.path_join("hero.png"), moon_art.path_join("logo.png")])
	check("no shipped art: the same name in the player's own applications, an app without a folder, a path out of /usr/share/applications, not a .desktop",
		[Screen.local_art(desktop("Moonlight", H.path_join(".local/share/applications/com.moonlight_stream.Moonlight.desktop")), hero),
		Screen.local_art(desktop("Other", "/usr/share/applications/org.example.Other.desktop"), hero),
		Screen.local_art(desktop("Up", "/usr/share/applications/../applications/com.moonlight_stream.Moonlight.desktop"), hero),
		Paths.desktop_art("/usr/share/applications/com.moonlight_stream.Moonlight", hero)], ["", "", "", ""])

	var art: Node = load("res://plugins/retroforge/boxart_retroforge.gd").new()
	root.add_child(art)
	var moon := desktop("Moonlight", moon_file)
	var moon_card: Texture2D = await art.get_boxart(moon, BoxArtProvider.LAYOUT.GRID_PORTRAIT)
	var moon_logo: Texture2D = await art.get_boxart(moon, logo)
	check("the art provider: Moonlight's card (a card image, cached under desktop/) and its logo",
		[moon_card != null and moon_card.get_size() == Vector2(300, 450),
		FileAccess.file_exists(H.path_join(".cache/retroforge/cards/desktop/com.moonlight_stream.Moonlight.jpg")),
		moon_logo != null and moon_logo.get_size() == Vector2(1660, 320)], [true, true, true])
	check("the art provider: a desktop app without shipped art gets none from it",
		await art.get_boxart(desktop("Other", "/usr/share/applications/org.example.Other.desktop"), hero), null)
	var probe := Probe.new()
	root.add_child(probe)
	var library_manager := load("res://core/global/library_manager.tres") as LibraryManager
	var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
	var hidden := rom("Hidden", "Hidden.sfc")
	hidden.is_hidden = true
	for item in [rom("Alpha", "Alpha.sfc"), rom("Bravo", "Bravo.sfc"), rom("Charlie", "Charlie.sfc"), hidden, rom("Away", "Away.sfc", false)]:
		library_manager._available_apps[item.name] = item
	launch_manager._persist_data["recent"] = ["Bravo"]

	var s := screen("art")
	await wait(2.0)
	var front: Control = s._slides[s._front]
	check("art: the last played first, its name where it has no logo",
		[front.get_node("Name").text, front.get_node("Art").texture != null, front.get_node("Logo").texture == null, front.modulate.a], ["Bravo", true, true, 1.0])
	check("art: the slide changes in SLIDE_SECS", [s._slide_timer.is_stopped(), s._slide_timer.wait_time], [false, 10.0])
	s._advance()
	await wait(2.0)
	front = s._slides[s._front]
	check("art: the slide before is cleared once faded out",
		[s._slides[1 - s._front].modulate.a, s._slides[1 - s._front].get_node("Art").texture == null], [0.0, true])
	# Alpha's wheel stands in for its name; Away is not installed but has art.
	var others := ["logo" if front.get_node("Logo").texture != null else front.get_node("Name").text]
	s._advance()
	await wait(2.0)
	front = s._slides[s._front]
	others.append("logo" if front.get_node("Logo").texture != null else front.get_node("Name").text)
	others.sort()
	check("art: then the others with art, installed or not, with their logo (hidden and art-less ones passed over)", others, ["Away", "logo"])
	s._advance()
	await wait(2.0)
	check("art: and round again", s._slides[s._front].get_node("Name").text, "Bravo")

	root.push_input(action(true))
	check("the input while it shows reaches nothing else", probe.got, [])
	s.dismiss()
	check("dismiss hides it at once", [s.visible, s.showing], [false, false])
	root.push_input(action(true, "ui_cancel"))
	check("a press in GRACE_MS reaches nothing either", probe.got, [])
	await wait(0.6)
	root.push_input(action(false))
	root.push_input(action(false, "ui_cancel"))
	check("their releases, after GRACE_MS, are eaten too", probe.got, [])
	root.push_input(action(true))
	root.push_input(action(false))
	check("the next press and its release go through (OGUI's A and B act on the release)", probe.got, ["ui_accept", "release ui_accept"])
	await wait(1.6)
	check("and the screen is gone", is_instance_valid(s), false)

	library_manager._available_apps.clear()
	s = screen("art")
	await wait(0.5)
	check("art with no art on the device: the logo instead", [s._slides.size(), is_instance_valid(s._bouncer)], [0, true])
	s.dismiss()
	await wait(2.2)

	s = screen("logo")
	await wait(0.3)
	var b: Control = s._bouncer
	var room: Vector2 = Vector2(root.size) - b.size
	check("logo: 30% of the screen's height, inside it", [is_equal_approx(b.size.y, 240.0), b.position.x >= 0 and b.position.y >= 0 and b.position.x <= room.x and b.position.y <= room.y ], [true, true])
	var at := b.position
	var inside := true
	for i in 30:
		await wait(0.1)
		inside = inside and b.position.x >= 0 and b.position.y >= 0 and b.position.x <= room.x + 0.01 and b.position.y <= room.y + 0.01
	check("logo: it moves, at the speed that crosses the shorter side in 10 s", [b.position != at, is_equal_approx(s._velocity.length(), minf(room.x, room.y) / 10.0 * sqrt(2.0))], [true, true])
	check("logo: never leaves the screen", inside, true)
	s._bouncer.position = Vector2(room.x - 1, 10)
	s._velocity = Vector2(absf(s._velocity.x), absf(s._velocity.y))
	await wait(0.3)
	check("logo: bounces off an edge", [s._velocity.x < 0, b.position.x <= room.x], [true, true])
	s.dismiss()
	await wait(2.2)

	var menu: Node = load("res://core/ui/card_ui/settings/general_settings_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	var settings := load("res://core/global/settings_manager.tres") as SettingsManager
	var saver = load("res://plugins/retroforge/screensaver.gd").new().setup(self, "res://plugins/retroforge")
	check("rows: attach to OGUI's layout", saver.attach(), true)
	await process_frame
	var box: Node = menu.get_node("MarginContainer/VBoxContainer/UpdateSection")
	var rows: Node = box.get_node("RetroForgeScreensaver")
	var style_row: Node = box.get_node("RetroForgeScreensaverStyle")
	var effects := box.get_node("AnimatedEffectsToggle").get_index()
	check("rows: under Animated Effects", [rows.get_index(), style_row.get_index()], [effects + 1, effects + 2])
	check("rows: 3 minutes and game art by default", [rows.option_button.get_item_text(rows.selected), style_row.option_button.get_item_text(style_row.selected), style_row.disabled, saver._timer.time_left > 170], ["After 3 minutes", "Game art", false, true])
	rows.item_selected.emit(0)
	check("rows: Off stops the countdown, greys the style, is stored", [saver._timer.is_stopped(), style_row.disabled, settings.get_value("retroforge", "screensaver_minutes", -1)], [true, true, 0])
	rows.item_selected.emit(1)
	style_row.item_selected.emit(1)
	check("rows: 1 minute, bouncing logo", [saver._timer.time_left > 50 and saver._timer.time_left <= 60, settings.get_value("retroforge", "screensaver_style", ""), style_row.disabled], [true, "logo", false])
	saver._on_idle()
	var up: Node = saver._screen
	check("idle: it comes up as the root's last child, in the chosen style", [is_instance_valid(up), up.get_index() == root.get_child_count() - 1, up.style], [true, true, "logo"])
	var drift := InputEventJoypadMotion.new()
	drift.axis_value = 0.1
	saver._on_input(drift)
	check("a resting stick does not end it", up.showing, true)
	saver._on_input(action(true))
	check("a button ends it, and the countdown starts over", [up.showing, saver._timer.time_left > 50], [false, true])
	await wait(2.2)

	# Power off: black, then the panel off through gamescope; any input turns it back on.
	check("Power off: the third style", [style_row.option_button.item_count, style_row.option_button.get_item_text(2)], [3, "Power off"])
	style_row.item_selected.emit(2)
	saver._on_idle()
	var dark: Node = saver._screen
	check("Power off: a black screen first, the panel still on", [dark.style, dark._slides.size(), is_instance_valid(dark._bouncer), panel_calls()], ["off", 0, false, []])
	await wait(1.3)
	check("Power off: then the panel goes off", panel_calls(), ["drm_sleep_internal_screen 1"])
	saver._on_input(action(true))
	check("Power off: a button turns it on and takes the screen away", [panel_calls(), dark.showing], [["drm_sleep_internal_screen 1", "drm_sleep_internal_screen 0"], false])
	await wait(2.2)
	# During a game the game's screen stays, and goes off after GAME_OFF_MINUTES without input.
	launch_manager._running.append(RunningApp.new(LibraryLaunchItem.new(), ":1"))
	saver._restart()
	check("in a game: a 10-minute countdown, gamescope's input counters watched", [saver._game_timer.time_left > 590, saver._poll_timer.is_stopped()], [true, false])
	saver._on_idle()
	check("in a game: no screensaver over it", is_instance_valid(saver._screen), false)
	saver._on_game_idle()
	check("in a game: the panel goes off when the 10 minutes are up", panel_calls().back(), "drm_sleep_internal_screen 1")
	saver._on_input(drift)
	check("in a game: a resting stick leaves it off", panel_calls().size(), 3)
	saver._on_input(action(true))
	check("in a game: a button turns it on, the countdown starts over", [panel_calls().back(), saver._game_timer.time_left > 590], ["drm_sleep_internal_screen 0", true])
	style_row.item_selected.emit(1)
	check("in a game with another style: no screen-off countdown", saver._game_timer.is_stopped(), true)
	launch_manager._running.clear()
	OS.set_environment("RETROFORGE_PANEL_OLED", "1")
	check("an OLED panel: Power off after 1 minute by default", [saver.default_minutes(), saver.default_style()], [1, "off"])
	OS.set_environment("RETROFORGE_PANEL_OLED", "0")
	check("an LCD: game art after 3 minutes by default", [saver.default_minutes(), saver.default_style()], [3, "art"])

	saver.detach()
	await wait(2.2)
	check("detach: rows, timers and screen go", [box.has_node("RetroForgeScreensaver"), box.has_node("RetroForgeScreensaverStyle"), is_instance_valid(saver._timer), is_instance_valid(saver._game_timer), is_instance_valid(up)], [false, false, false, false, false])
	load("res://core/systems/threading/watchdog_thread.tres").stop()
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && FAKE_DIR="$SS" DESKTOP_ART="$ROOT/rootfs/overlay/usr/share/retroforge/desktop-art" PATH="$SS/bin:$PATH" HOME="$SS/home" XDG_DATA_HOME="$SS/data" XDG_CONFIG_HOME="$SS/home/.config" timeout 120 "$GODOT" --headless --path . --script res://retroforge_screensaver_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_screensaver_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile or failed: $(printf '%s\n' "$out" | grep -A2 'SCRIPT ERROR' | head -6)"
    fi
  fi
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
