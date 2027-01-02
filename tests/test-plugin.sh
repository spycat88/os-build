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
CASE="game settings title"
grep -q '^const TITLE_PC := "Graphics & compatibility"$' "$SRC/game_settings_page.gd" && ok "a PC game's section is Graphics & compatibility" || bad "game_settings_page.gd names a PC game's section otherwise"
grep -q '"missing-core":' "$SRC/library_roms.gd" && ok "a missing RetroArch core has its message" || bad "library_roms.gd has no missing-core message"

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
grep -q '_power_hold = load(plugin_base.path_join("power_hold.gd")).new().setup(get_tree())' "$SRC/plugin.gd" && grep -q '_power_hold.detach()' "$SRC/plugin.gd" \
  && ok "plugin.gd sets up and detaches power_hold.gd (a power key hold opens the power menu)" || bad "plugin.gd does not load power_hold.gd: a power key hold does nothing"
python3 - "$SRC/overlay_hiding.gd" <<'PY2' && ok "overlay_hiding.gd stops the shell drawing while its window is hidden, and starts it when it is shown" || bad "overlay_hiding.gd leaves the hidden shell drawing (its GPU memory comes back from zram behind the game), or a shown one not drawn"
import re, sys
src = open(sys.argv[1]).read()
apply = src.split("func _apply()", 1)[1].split("\nfunc ", 1)[0]
drawing = src.split("func _set_drawing(on: bool)", 1)[1].split("\nfunc ", 1)[0]
on, off = "RenderingServer.render_loop_enabled = true", "RenderingServer.render_loop_enabled = false"
# on at once; off only after a wait, and not if it was shown again meanwhile
sys.exit(0 if "_set_drawing(not hide)" in apply and src.count("render_loop_enabled =") == 2
         and re.search(r"if on:\n\t\t" + re.escape(on) + r"\n\t\treturn\n", drawing)
         and drawing.index("await ") < drawing.index("if change != _drawing_changes:\n\t\treturn") < drawing.index(off) else 1)
PY2
grep -q '^const REQUEST := "/run/retroforge/power-menu"$' "$SRC/power_hold.gd" \
  && grep -q '^MENU_REQUEST=\$RUN/retroforge/power-menu$' "$ROOT/rootfs/overlay/usr/bin/retroforge-powerbuttond" \
  && grep -q 'retroforge/power-menu.pid' "$ROOT/rootfs/overlay/usr/bin/retroforge-powerbuttond" \
  && ok "power_hold.gd reads the ask where retroforge-powerbuttond writes it" || bad "power_hold.gd and retroforge-powerbuttond disagree on the ask's path"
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
# Asking OGUI for art fetches what is missing (ScreenScraper quota for a ROM): the screensaver asks for
# a ROM's or a desktop app's art only when local_art found it on the device; a Steam or store game's
# missing banner it may fetch (_fetchable), a few a slide; the logo only when it is on the device.
python3 - "$SRC/screensaver_screen.gd" <<'PY2' && ok "screensaver_screen.gd fetches only a Steam or store game's banner, a few a slide" || bad "screensaver_screen.gd may ask OGUI for a ROM's art that is not on the device (a fetch)"
import sys
s = open(sys.argv[1]).read()
nxt = s[s.find("func _next_item("):s.find("func _advance(")]
adv = s[s.find("func _advance("):s.find("func _drop_front(")]
fet = s[s.find("static func _fetchable("):s.find("func _next_item(")]
logo_check = adv.find('local_art(item, BoxArtProvider.LAYOUT.LOGO) != ""')
ok = ('local_art(item, BoxArtProvider.LAYOUT.BANNER) != ""' in nxt
      and nxt.count("get_boxart(") == 1 and "fetched < FETCH_PER_SLIDE and _fetchable(item)" in nxt
      and "ROM_LIBRARY" in fet and "DESKTOP_LIBRARY" in fet and fet.find("return false") < fet.find("for store in STORES")
      and s.count("get_boxart(") == 3 and adv.count("get_boxart(") == 2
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
# OGUI's own 60 fps cap gives way to the panel's rate in the menus and to none while cards are built (Godot sleeps
# for the longer of the cap and the pace), never with a game running, and PowerSaver's dimmed cap stands.
python3 - "$SRC/plugin.gd" <<'PYCAP' && ok "plugin.gd caps the menus at the panel's rate, builds uncapped, and leaves a game and the dimmed screen OGUI's cap" \
  || bad "plugin.gd leaves the menus or the card building at OGUI's 60 fps cap, or lifts it over a game or a dimmed screen"
import sys
s = open(sys.argv[1]).read()
pace = s[s.index("func _set_idle_pacing("):s.index("func _pick_frame_cap(")]
assert "_frame_cap = _pick_frame_cap(usec == IDLE_SLEEP_BUILDING_USEC)\n\t_keep_frame_cap()" in pace
pick = s[s.index("func _pick_frame_cap("):s.index("func _keep_frame_cap(")]
own = pick.index("if own != OGUI_MAX_FPS or _in_game or not launch_manager.get_running().is_empty():\n\t\treturn own")
assert own < pick.index("if building:\n\t\treturn 0") < pick.index("maxi(own, ceili(DisplayServer.screen_get_refresh_rate()))")
keep = s[s.index("func _keep_frame_cap("):s.index("func _on_running_changed(")]
assert "Engine.max_fps != OGUI_DIMMED_FPS" in keep
setup = s[s.index("func _setup_input_boost()"):s.index("func _watch_input_plumber(")]
assert "window_input.connect(_keep_frame_cap)" in setup
assert setup.count("connect(_on_running_changed)") == 2
PYCAP
# OGUI's loading screen (patch 0043) shows the icon of the emulator a launch runs in when the game has no
# art: a game's from launch.conf, an emulator's Open (apps_page.gd: `--gui <id>`) by its id.
grep -q '^func get_launcher_icon(item: LibraryLaunchItem) -> String:' "$SRC/library_roms.gd" \
  && grep -q 'item.args\[0\] == "--gui"' "$SRC/library_roms.gd" && grep -q 'emulator = emulator_of(item)' "$SRC/library_roms.gd" \
  && ok "library_roms.gd gives the loading screen the emulator's icon, for a game and for Open" \
  || bad "library_roms.gd has no get_launcher_icon for a game and an emulator's Open"

# A Revert row runs its own args (the row's ["rollback", id]), never a second hardcoded copy of them.
grep -q '_rollback.bind(id, name_text, args, row)' "$SRC/apps_page.gd" \
  && grep -q 'var cmd := Command.create(emu_tool, args)' "$SRC/apps_page.gd" \
  && ok "apps_page.gd reverts with the row's own args" \
  || bad "apps_page.gd does not revert with the row's own args"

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
grep -q 'item.args = PackedStringArray(\["--gui", id\])' "$SRC/library_playstation.gd" \
  && grep -q 'const APP := "chiaki-ng"' "$SRC/library_playstation.gd" \
  && grep -q 'return FileAccess.file_exists(emulators.path_join(id).path_join("current"))' "$SRC/library_playstation.gd" \
  && ok "PlayStation: one card while chiaki-ng is installed, running its UI (retroforge-launch --gui chiaki-ng)" \
  || bad "library_playstation.gd: one card, \`retroforge-launch --gui chiaki-ng\`, while ~/emulators/chiaki-ng/current exists"
grep -q 'LibraryRoms.LaunchFailure.new()' "$SRC/library_playstation.gd" \
  && ok "PlayStation: the card's launch failure is a popup (not-installed...)" || bad "the PlayStation card has no launch failure popup"
! grep -q 'PLAYSTATION_TAB' "$SRC/plugin.gd" && grep -q 'item.tags = PackedStringArray(\["retroforge", "app"\])' "$SRC/library_playstation.gd" \
  && grep -q 'library_manager.load_library(PLAYSTATION_LIBRARY_ID)' "$SRC/plugin.gd" \
  && ok "PlayStation: no tab of its own, the card is an app (Installed and Apps tabs, not All Games), listed again when chiaki-ng is installed or removed" \
  || bad "PlayStation: the card must not get its own tab (no PLAYSTATION_TAB), be tagged retroforge + app, and be relisted"
# RetroArch's card (user, 2026-12-29): the Library's Apps tab lists it while it is installed.
grep -q '^extends "library_playstation.gd"$' "$SRC/library_retroarch.gd" \
  && grep -q 'const RETROARCH := "retroarch"' "$SRC/library_retroarch.gd" && grep -q '	app = RETROARCH$' "$SRC/library_retroarch.gd" \
  && grep -q 'library_id = "retroforge-retroarch"' "$SRC/library_retroarch.gd" \
  && grep -q 'const RETROARCH_LIBRARY_ID := "retroforge-retroarch"' "$SRC/plugin.gd" \
  && grep -q 'add_library(retroarch)' "$SRC/plugin.gd" \
  && grep -q 'library_manager.load_library(RETROARCH_LIBRARY_ID)' "$SRC/plugin.gd" \
  && grep -A1 '_retroarch_rescanning = false$' "$SRC/plugin.gd" | grep -q '_queue_tab(APPS_TAB)' \
  && ok "RetroArch: one card on the Apps tab while it is installed, listed again when it is installed or removed" \
  || bad "library_retroarch.gd is not PlayStation's card library for RetroArch, or plugin.gd does not add and relist it"
# The Apps tab (user request 2026-12-07): Moonlight, TV Commander and PlayStation Remote Play, on the
# Apps and Installed tabs, not All Games. OGUI 0077 leaves a game whose launch items are all tagged
# "app" out of All Games only; the plugin tags the image's two desktop apps as OGUI lists them and
# fills the tab from the tag, refilled when the desktop library or the PlayStation card is listed again.
O="$ROOT/packages/opengamepadui/patches/0077-library-apps-stay-off-all-games.patch"
grep -q ' 0077-library-apps-stay-off-all-games.patch' "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+	var available := library_manager.get_library_items(\[_without_cloud, _without_apps, library_manager.sort_by_name\])$' "$O" \
  && grep -q '^+			if app and not cloud:$' "$O" \
  && ! grep -A4 'filter_installed,' "$O" | grep -q '_without_apps' \
  && ok "OGUI 0077: an app-tagged game stays off All Games and keeps its Installed card" \
  || bad "OGUI 0077 must keep app-tagged games off All Games only (Installed keeps them: user, 2026-12-07)"
for desktop in com.moonlight_stream.Moonlight tv-commander; do
  grep -q "\"/usr/share/applications/$desktop.desktop\"," "$SRC/plugin.gd" || bad "Apps tab: $desktop.desktop is not one of APP_DESKTOP_FILES"
  [ -f "$ROOT/rootfs/overlay/usr/share/retroforge/desktop-art/$desktop/portrait.png" ] || bad "Apps tab: $desktop has no art in the image"
done
grep -q 'library_manager.library_launch_item_added.connect(_tag_app)' "$SRC/plugin.gd" \
  && grep -q '			_tag_app(shortcut)' "$SRC/plugin.gd" \
  && grep -q 'if APP_TAG in launch.tags:' "$SRC/plugin.gd" \
  && grep -A2 'if library_id == DESKTOP_LIBRARY_ID:' "$SRC/plugin.gd" | grep -q '_queue_tab(APPS_TAB)' \
  && grep -B1 -A1 '_chiaki_rescanning = false' "$SRC/plugin.gd" | grep -q '_queue_tab(APPS_TAB)' \
  && grep -q 'return "Apps"' "$SRC/plugin.gd" \
  && ok "Apps tab: the image's desktop apps tagged app as OGUI lists them (and those listed before the plugin), the tab filled from the tag, refilled on each desktop or PlayStation listing" \
  || bad "Apps tab: _tag_app is not connected or not run on the items already listed, or the tab is not filled from APP_TAG, or not refilled"
# The shell's first frames: gamescope keeps the boot splash up until the shell draws frames back to back,
# and the plugin's startup held the main thread for seconds (Pocket Max, 2026-12-20: settings rows ~1.4 s,
# 565 Xbox Cloud cards 523 ms in one go). Startup does a step a frame; a library's load only queues its
# tab, built once _ready() is done, CARDS_USEC_PER_FRAME a frame, and once however often it was asked.
awk '/^func _on_library_loaded/,/^func _drop_steam_shortcut/' "$SRC/plugin.gd" | grep -q '_queue_tab(' \
  && ! awk '/^func _on_library_loaded/,/^func _drop_steam_shortcut/' "$SRC/plugin.gd" | grep -q '_refresh_system(' \
  && grep -A2 '^func _queue_tab' "$SRC/plugin.gd" | grep -q 'if not system in _tabs_pending:' \
  && grep -q '	if _setup_done and not _tabs_building:' "$SRC/plugin.gd" \
  && grep -A2 '	_setup_input_boost()$' "$SRC/plugin.gd" | grep -q '_setup_done = true' \
  && awk '/^func _refresh_system/,/^func _watch_steam_tab/' "$SRC/plugin.gd" | grep -q 'Time.get_ticks_usec() - chunk_started >= CARDS_USEC_PER_FRAME' \
  && [ "$(awk '/^func _ready/,/^func _migrate_pad_types/' "$SRC/plugin.gd" | grep -c 'await get_tree().process_frame')" -ge 10 ] \
  && ok "startup: a step a frame, library tabs queued until setup is done and built CARDS_USEC_PER_FRAME a frame, once per queue" \
  || bad "startup: a library's load builds its tab at once, before setup is done or in one go, or startup holds the main thread"
# Home gives the focus back to the card that had it (issue #81: back from a recent game's page, Home went
# to its first card): OGUI 0083. A game that starts clears it, so after playing Home starts at that game.
O="$ROOT/packages/opengamepadui/patches/0083-home-back-from-a-game-page-returns-to-its-card.patch"
grep -q ' 0083-home-back-from-a-game-page-returns-to-its-card.patch' "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+	_last_card = card$' "$O" \
  && grep -q '^+		_last_card.grab_focus.call_deferred()$' "$O" \
  && grep -q '^+	LaunchManager.app_launched.connect(on_app_launched)$' "$O" \
  && ok "OGUI 0083: Home gives the focus back to its last card (Back from a game's page, the main menu closed), the first after a game starts" \
  || bad "OGUI 0083 is missing or not listed, or Home does not give the focus back to the card that had it"
for f in portrait landscape hero logo; do
  [ -f "$ROOT/rootfs/overlay/usr/share/retroforge/stores/art/playstation-remoteplay/$f.png" ] || bad "PlayStation art: no $f.png in the image"
done
for f in portrait landscape hero logo; do
  [ -f "$ROOT/rootfs/overlay/usr/share/retroforge/stores/art/retroarch/$f.png" ] || bad "RetroArch art: no $f.png in the image"
done
grep -q 'stores/art/retroarch"' "$SRC/boxart_retroforge.gd" && ok "RetroArch: its card shows the image's art (4 layouts)" || bad "boxart_retroforge.gd does not read the RetroArch art"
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
grep -q 'if store != "steam" and not launch_manager.get_running().is_empty():' "$SRC/store_settings.gd" \
  && ok "Sign in waits for no game to run (the window takes its place; nothing gives it focus back); Steam's QR code opens no window" \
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
  && ok "a failed Steam listing keeps the Steam cards; signed in and offline, the installed games without dropping a card" \
  || bad "library_steam.gd drops every Steam card when its listing fails"
import sys
s = open(sys.argv[1]).read()
get = s[s.index("func get_library_launch_items()"):s.index("func steamcli_signed_in(")]
helper = s[s.index("func _run_helper("):s.index("func _drop_stale(")]
sys.exit(0 if "if games == null:" in get and get.index("if games == null:") < get.index("_drop_stale(items)")
         and get.index("if games == null and signed_in:") < get.index("games = await _run_helper(HELPER, [])\n\t\tpartial = true")
         < get.index("if not partial:\n\t\t_drop_stale(items)")
         and "return null" in helper else 1)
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
# The browser stores' old phone page is gone (stores plan D6); the one QR code is Steam's (steamcli's,
# scanned with the Steam app: .claude/plans/umu-steamcli.plan.md), a node only Steam's row has.
python3 - "$SRC/store_settings.gd" <<'PY2' \
  && ok "the Stores page's only QR code is Steam's (steamcli), shown under its row while it waits" \
  || bad "store_settings.gd has a QR code for a browser store, or Steam's is not shown/cleared"
import re, sys
s = open(sys.argv[1]).read()
attach = s[s.index("func attach("):s.index("func detach(")]
ok = (attach.index('if store == "steam":') < attach.index("TextureRect.new()")
      and 'if s["qr"] and image.load_png_from_buffer(Marshalls.base64_to_raw(str(data.get("png", "")))) == OK:' in s
      and 'if s["qr"] and not on:' in s and "qr.py" not in s and "LAN" not in s
      and '"steam": "Steam"' in s)
sys.exit(0 if ok else 1)
PY2
# Main menu > Downloads (.claude/plans/umu-steamcli.plan.md): the Apps screen's layout with Downloading
# (OGUI's InstallManager, any library), Updates (store update's status file, Update now / Stop, the waiting
# games of Steam, GOG and Epic alike) and Finished, with Clear all on its row and X (user, 2026-12-09); the
# entry counts what is going on, and goes with the plugin.
python3 - "$SRC" <<'PY2' \
  && ok "Main menu > Downloads: installs from InstallManager with Cancel, every store's updates with Update now / Stop, finished ones with Clear all (X)" \
  || bad "the Downloads screen is missing, or does not read InstallManager / update.json, or has no Clear all, or stays after unload"
import sys
src = sys.argv[1]
plugin = open(src + "/plugin.gd").read()
page = open(src + "/downloads_page.gd").read()
add = plugin[plugin.index("func _add_downloads_screen("):plugin.index("func _count_downloads(")]
unload = plugin[plugin.index("func unload()"):]
ok = ('load(plugin_base.path_join("downloads_page.gd"))' in add and '_screen_button("RetroForgeDownloadsButton", "Downloads", screen_state)' in add
      and "_add_downloads_screen(buttons, holder)" in plugin and "_count_downloads()" in plugin[plugin.index("func _show_app_buttons("):]
      and "_downloads_button, _downloads_screen]" in unload[:unload.index("queue_free()")]
      and "install_manager.get_installing()" in page and 'install_manager.get("_install_queue")' in page
      and 'provider.has_method("can_pause") and provider.can_pause(item)' in page and "provider.cancel_install(item)" in page
      and '_helper.bind(["update-now"])' in page and '_helper.bind(["update-stop"])' in page
      and 'path_join("update.json")' in page and 'path_join("retroforge/update.pid")' in page
      and '"retroforge-gog": "GOG", "retroforge-epic": "Epic Games"' in page and 'lib.updates_waiting()' in page
      and 'install_manager.update(InstallManager.Request.new(lib, launch))' in page
      and '["check", "--max-age", str(CHECK_AGE)]' in page
      and 'const CLEAR_ACTION := "ogui_west"' in page and '"button": "Clear all"' in page and '"action": clear_history' in page
      and 'event.is_action_released(CLEAR_ACTION)' in page and 'get_first_node_in_group("context_bar")' in page
      and "func _exit_tree()" in page and ".disconnect(pair[1])" in page
      and all(k in page for k in ('"now"', '"updates"', '"done"')))
sys.exit(0 if ok else 1)
PY2
for f in library_steam.gd library_store.gd; do
  python3 - "$SRC/$f" <<'PY2' && ok "$f: Downloads' Cancel stops its own runner, with no failure shown" || bad "$f cannot cancel an install, or shows a cancel as a failure"
import sys
s = open(sys.argv[1]).read()
cancel = s[s.index("func cancel_install("):]
sys.exit(0 if "func can_cancel(" in s and "_cancelled[item.provider_app_id] = true" in cancel and ".cancel()" in cancel
         and "if _cancelled.erase(item.provider_app_id):" in s else 1)
PY2
done
# Pause (user, 2026-12-09: "Can we add a pause install button?", and on the game page): a store download
# stops as Cancel stops it and is remembered (install_pause.gd, downloads-paused.json); Downloads shows it
# under Paused with Resume (its install or update queued again: the tools resume from disk) and X drops
# it; the game page's button says Pause while it downloads and Resume once paused (OGUI patch 0081); a
# pause is no failure in Finished or a notification.
python3 - "$SRC" "$ROOT/packages/opengamepadui" <<'PYPAUSE' \
  && ok "Pause: Downloads' Pause / Paused / Resume / X (Delete on a paused Steam or GOG install), the libraries' pause_install and discard, the game page's Pause and Resume (0081)" \
  || bad "a download cannot be paused, resumed, or dropped from Paused, or the game page has no Pause"
import os, sys
src, pkg = sys.argv[1], sys.argv[2]
page = open(src + "/downloads_page.gd").read()
pause = open(src + "/install_pause.gd").read()
assert 'const InstallPause := preload("install_pause.gd")' in page
assert '"button": "Pause"' in page and '"action": _stop.bind(key, "Pausing...", func() -> void: provider.pause_install(item)),' in page
assert '"cancel": _stop.bind(key, "Cancelling...", func() -> void: provider.cancel_install(item)) if can and stopping == "" else null' in page
assert '"text": "Paused"' in page and '"button": "Resume"' in page and 'else _unpause.bind(p["library"], p["id"])})' in page
resume = page[page.index("func _resume("):page.index("func _unpause(")]
assert "install_manager.update(req)" in resume and "install_manager.install(req)" in resume
assert 'const HINTS := {"now": "Cancel", "done": "Clear all"}' in page and 'node.get_meta("cancel", null)' in page
done = page[page.index("func _on_install_completed("):]
assert "if not req.success and InstallPause.has(req.item._provider_id, req.item.provider_app_id):" in done
# A cancelled install or update is listed under Finished as cancelled, not failed (user, 2026-12-21)
assert 'if not req.success and lib != null and lib.has_method("was_cancelled") and lib.was_cancelled(req.item):' in done
assert '_remember(req.item.name, "Update cancelled" if update else "Install cancelled", true)' in done
assert 'state.path_join("retroforge").path_join(FILE)' in pause and 'const FILE := "downloads-paused.json"' in pause
for f in ("library_store.gd", "library_steam.gd"):
    lib = open(src + "/" + f).read()
    pi = lib[lib.index("func pause_install("):]
    assert "func can_pause(" in lib and "func is_paused(" in lib, f
    assert "InstallPause.add(library_id, item.provider_app_id, item.name, update, percent)" in pi and "cancel_install(item)" in pi, f
    assert "InstallPause.remove(library_id, item.provider_app_id)  # started again: no longer paused" in lib, f
    # A cancelled run says cancelled on the game page's toast, not failed: kept until the next run starts
    assert "func was_cancelled(item: LibraryLaunchItem) -> bool:\n\treturn _was_cancelled.has(item.provider_app_id)" in lib, f
    assert "\t\t_was_cancelled[item.provider_app_id] = true" in lib and "\t_was_cancelled.erase(item.provider_app_id)" in lib, f
    # A run is kept on disk while it runs (not an uninstall's), so a restart leaves it paused, not lost
    assert "\t\tInstallPause.begin(library_id, item.provider_app_id, item.name, item.installed, was)" in lib, f
    assert "\t\tInstallPause.progress(library_id, item.provider_app_id, pct))" in lib, f
    assert "await runner.finished\n\tInstallPause.end(library_id, item.provider_app_id)" in lib, f
# Paused installs (issue #81: "Need to add delete partial game ability"): X on a paused Steam or GOG install
# is Delete (named in the bottom bar), asked first, then the library's discard; a paused update or Epic
# install only leaves the list. Resume shows the percent it was paused at until the tool says how far it is.
assert 'var deletable: bool = not p["update"] and lib != null and lib.has_method("can_discard")' in page
assert '"x": "Delete" if deletable else ""' in page and '_discard.bind(p["library"], p["id"], p["name"]) if deletable' in page
disc = page[page.index("func _discard("):page.index("func _unpause(")]
assert "await InstallPause.ask_and_discard(" in disc  # the asking and deleting, shared with the game page's bin
ask = pause[pause.index("static func ask_and_discard("):]
assert 'dialog.open(focus, "Delete what was downloaded of %s?" % game, "Delete", "Keep", false)  # B: Keep (OGUI 0098)' in ask
assert "var done: bool = await library.discard(id, game)" in ask and "remove(library.library_id, id)" in ask
assert ask.index("await dialog.choice_selected") < ask.index("await library.discard(id, game)")
assert '_hint.set("text", x if x != "" else HINTS[emulator_id])' in page and 'node.set_meta("x", r.get("x", ""))' in page
assert '"waiting": "Stopping the update"' in page
steam = open(src + "/library_steam.gd").read()
gog = open(src + "/library_store.gd").read()
assert 'runner.start(["steam", "discard", id])' in steam and 'runner.start([store, "discard", id])' in gog
assert 'func can_discard(_id: String) -> bool:\n\treturn store == "gog"' in gog
for lib in (steam, gog):
    assert "var was := InstallPause.percent_of(library_id, item.provider_app_id)" in lib
    assert 'if was > 0 and verb != "uninstall":' in lib and "install_progressed.emit(item, was / 100.0)" in lib
assert "static func percent_of(library: String, id: String) -> int:" in pause
patch = open(os.path.join(pkg, "patches", "0081-game-page-pause-on-the-button-while-a-store-download-runs.patch")).read()
assert "0081-game-page-pause-on-the-button-while-a-store-download-runs.patch" in open(os.path.join(pkg, "source.pin")).read()
assert '+		launch_button.text = tr("Pause") if _can_pause() else tr("Installing")' in patch
assert '+		launch_button.text = tr("Resume") if _is_paused() else tr("Install")' in patch
assert "+	launch_button.disabled = not _can_pause()" in patch and "+			_pausing_library().pause_install(launch_item)" in patch
assert '+			verb = "paused"' in patch
assert '+		elif provider.has_method("was_cancelled") and provider.was_cancelled(install_req.item):' in patch and '+			verb = "cancelled"' in patch
assert '"cancelled" if cancelled else "failed"' in patch
PYPAUSE
# Delete a paused download from the game page and beside Resume too (user, 2026-12-17: "add the
# bin/uninstall/remove icon next to the settings icon that will cancel the download and remove the files",
# "a Cancel button in the Downloading menu next to resume that does the same"): asked first, as X's Delete.
python3 - "$SRC" "$ROOT/packages/opengamepadui" <<'PYDISCARD' \
  && ok "Delete a paused download: the game page's bin (0084) and Cancel beside Resume, asked first as X's Delete" \
  || bad "a paused download cannot be deleted from the game page's bin or a Cancel beside Resume"
import os, sys
src, pkg = sys.argv[1], sys.argv[2]
page = open(src + "/downloads_page.gd").read()
pause = open(src + "/install_pause.gd").read()
assert 'rows[-1]["cancel_button"] = "Cancel"' in page and "cancel_action" not in page
assert "_add_cancel_button(node, r)" in page and 'cancel_button.button_up.connect(_on_row_pressed.bind(row, "cancel"))' in page
assert "cancel_button.focus_neighbor_left = cancel_button.get_path_to(resume_button)" in page
dp = pause[pause.index("static func ask_and_discard("):]
assert dp.index("await dialog.choice_selected") < dp.index("await library.discard(id, game)")
assert "remove(library.library_id, id)" in dp
disc = page[page.index("func _discard("):page.index("func _unpause(")]
assert "InstallPause.ask_and_discard(" in disc and "dialog" not in disc and "lib.discard(" not in disc
for f in ("library_steam.gd", "library_store.gd"):
    assert "await InstallPause.ask_and_discard(self, item.provider_app_id, item.name, focus)" in open(src + "/" + f).read(), f
name = "0084-game-page-the-bin-deletes-a-paused-download.patch"
assert name in open(os.path.join(pkg, "source.pin")).read()
patch = open(os.path.join(pkg, "patches", name)).read()
assert "+\t\tdelete_container.visible = _can_delete_paused()" in patch
assert "+\t\t\t_pausing_library().discard_paused(launch_item, delete_button)" in patch
assert "+\t\tand library.can_discard(launch_item.provider_app_id)" in patch
PYDISCARD
# A face button is named by its glyph in OGUI's bottom bar, never by a letter in a text: OGUI's action names
# do not say the letter (ogui_west is Y on an Xbox pad) and the Nintendo layout swaps them. Finished's Clear
# all row said "(X)" while Y cleared it and the bar showed Y.
python3 - "$SRC" <<'PYLETTER' \
  && ok "no plugin text names a face button by a letter in brackets (the bottom bar's glyph does)" \
  || bad "a plugin text names a face button by a letter, which can be the wrong one"
import glob, re, sys
found = [f"{f}: {m}" for f in sorted(glob.glob(sys.argv[1] + "/*.gd"))
         for m in re.findall(r'"[^"\n]*\([ABXY]\)[^"\n]*"', open(f).read())]
print("\n".join(found), file=sys.stderr)
sys.exit(1 if found else 0)
PYLETTER
# Finished names what did not work as a noun ("Update failed"); "Updated failed" was shown.
python3 - "$SRC" <<'PYFAILED' \
  && ok "Downloads > Finished: a failed install, update or uninstall reads Install/Update/Uninstall failed" \
  || bad "Downloads > Finished says \"Updated failed\" or \"Installed failed\""
import sys
page = open(sys.argv[1] + "/downloads_page.gd").read()
assert 'const FAILED := {"Installed": "Install failed", "Updated": "Update failed", "Uninstalled": "Uninstall failed"}' in page
assert 'var what: String = h["what"] if h["ok"] else FAILED.get(h["what"], h["what"] + " failed")' in page
assert '_add(str(game), "Updated", false, finished, str(reasons.get(game, "")))' in page and '_remember(req.item.name, "Updated" if update else "Installed", req.success, why)' in page
PYFAILED
# A game that does not fit is refused (the store's NoSpace); the notification goes after a few seconds, so Finished keeps the
# reason of every failed install and update (user, 2027-01-01).
python3 - "$SRC" <<'PYWHY' \
  && ok "Downloads > Finished keeps why an install or update failed, also the update run's" \
  || bad "Downloads > Finished does not say why an install or update failed"
import sys
src = sys.argv[1]
page = open(src + "/downloads_page.gd").read()
done = page[page.index("func _on_install_completed("):]
assert 'var why: String = lib.failure_reason(req.item) if not req.success and lib != null and lib.has_method("failure_reason") else ""' in done
assert '"why": str(h.get("why", ""))})' in page and '"ok": ok, "at": at, "why": why})' in page
assert '("\\n" + why.left(1).to_upper() + why.substr(1) if why != "" else "")' in page
assert 'status["reasons"] if status.get("reasons") is Dictionary else {}' in page
for f in ("library_store.gd", "library_steam.gd"):
    lib = open(src + "/" + f).read()
    run = lib[lib.index("InstallPause.remove(library_id, item.provider_app_id)  # started again"):lib.index("func can_cancel(")]
    assert run.index("_failures.erase(item.provider_app_id)") < run.index("await runner.finished") < run.index("_failures[item.provider_app_id] = Runner.failure_text("), f
    assert 'return _failures.get(item.provider_app_id, "")' in lib, f
PYWHY
# Guest Wi-Fi (user, 2026-12-22): a network with a login page opens it as it is joined, says so any other time, and
# Settings > Network has the button while it lasts. The window goes back to the page it was opened from.
python3 - "$SRC" <<'PYWIFI' \
  && ok "guest Wi-Fi: the login page opens as the network is joined, else a notification and a Sign in row" \
  || bad "guest Wi-Fi: a network's login page does not open, or opens over a game"
import sys
wifi, win, plugin = (open(sys.argv[1] + "/" + f).read() for f in ("wifi_login.gd", "signin_window.gd", "plugin.gd"))
assert "const PORTAL := 2\n" in wifi  # NetworkManager's number: OGUI's own constants are each one off
poll = wifi[wifi.index("func _poll()"):wifi.index("func _joining()")]
assert "if _joining() and launch_manager.get_running().is_empty():\n\t\topen()\n\telif not _in_first_boot():\n\t\t_notify(" in poll
assert "if arrived and now == PORTAL and not _open and not _offered:" in poll and poll.index("if arrived and") < poll.index("if now == _was:")
opened = wifi[wifi.index("func open()"):wifi.index("func _on_event(")]
assert opened.index("if not launch_manager.get_running().is_empty():") < opened.index("_runner.start(args)")
assert 'var args := ["wifi", "sign-in"]' in opened and "_row.visible = _was == PORTAL" in wifi
assert 'const NAMES := [NAME, WIFI_NAME]' in win and "_window.title = SigninWindow.WIFI_NAME" in wifi
adopt, release = win[win.index("func adopt("):win.index("func _on_windows_changed(")], win[win.index("func release("):win.index("func _back_to_page(")]
assert adopt.index("_back_menu = menu_state_machine.stack()") < adopt.index("state_machine.push_state(in_game_state)") and "\n\t_back_to_page()\n" in release
assert "_wifi_login.attach()" in plugin and "_wifi_login.detach()" in plugin
# Back on the row it was opened from, never on the page's first control (Steam's Sign out)
back, store = win[win.index("func _back_to_page("):win.index("func _settings_button(")], open(sys.argv[1] + "/store_settings.gd").read()
assert back.index('button.emit_signal("button_up")') < back.index("back_to.grab_focus()")
assert store.index('_window.back_to = s["row"]') < store.index("_window.adopt(") and wifi.index("_window.back_to = _row") < wifi.index("_window.adopt(")
PYWIFI
# The library at startup (user, 2026-12-22: "can we speed up library loading"): a store's kept list is shown at
# once and the store asked behind it, once; the library loads again only for another list, and never over a load
# that came in between. Cards are built without the idle pace between frames, not over a game.
python3 - "$SRC" <<'PYLIBFAST' \
  && ok "library: a store's kept list first, the store asked behind it, and no idle pace while cards are built" \
  || bad "library: a store's games wait for its answer, or cards for the idle pace"
import sys
lib, plugin = (open(sys.argv[1] + "/" + f).read() for f in ("library_store.gd", "plugin.gd"))
one = lib[lib.index("func _list() -> Variant:"):lib.index("func kept_file()")]
assert "\t_loads += 1\n" in one and one.index("if _answer != null:") < one.index("if _loads == 1:") < one.index("return await _games()")
assert "if games is Array and not games.is_empty():" in one and "\t\t\t_ask_behind(kept)\n\t\t\treturn games" in one
behind = lib[lib.index("func _ask_behind("):lib.index("func _games()")]
assert "if games == null or _loads != 1 or _listed_text == kept.strip_edges():\n\t\treturn" in behind
assert behind.index("_answer = games") < behind.index("library_manager.load_library(library_id)")
assert "\t_listed_text = \"\"\n" in lib and 'path_join("retroforge/stores/%s-library.json" % store)' in lib
pace = plugin[plugin.index("func _set_idle_pacing("):plugin.index("func _input(")]
assert "if not in_game and (_tabs_building or (_library_refresh != null and _library_refresh.is_refreshing)):\n\t\tusec = IDLE_SLEEP_BUILDING_USEC" in pace
build = plugin[plugin.index("func _build_pending_tabs("):plugin.index("func _refresh_system(")]
assert build.count("_set_idle_pacing(_in_game)") == 2
assert plugin.count("_library_refresh.refresh_started.connect") == 1 and plugin.count("_library_refresh.refresh_completed.connect") == 1
PYLIBFAST
# Quick bar > Hardware is filled before it is ever shown, so it opens to the rows the board has (it opened
# off the bottom of the screen, mostly empty: Mac VM, 2026-12-21), and refreshes only while it shows.
python3 - "$SRC" <<'PYHWCARD' \
  && ok "Quick bar > Hardware opens to the size of its rows" \
  || bad "Quick bar > Hardware is sized before it knows its rows"
import sys
card = open(sys.argv[1] + "/hardware_card.gd").read()
ready = card[card.index("func _ready("):card.index("func refresh(")]
assert "value.size.x = WRAP_WIDTH" in ready and ready.rstrip().endswith("_fill()")
assert "\tif is_visible_in_tree():\n\t\t_fill()" in card[card.index("func refresh("):card.index("func _fill(")]
PYHWCARD
# Pause or Cancel on the running install says so at once (Mac VM, 2026-12-21: gogdl took the store helper's
# whole 20 s to stop, and the row kept "Installing... 0%" with Pause and Cancel live: Cancel looked broken).
python3 - "$SRC" <<'PYSTOP' \
  && ok "Downloads: Pause or Cancel on the running install shows Pausing.../Cancelling... at once, nothing more to press" \
  || bad "Downloads: the running install's row says nothing while its store tool stops"
import sys
page = open(sys.argv[1] + "/downloads_page.gd").read()
assert '"action": _stop.bind(key, "Pausing...", func() -> void: provider.pause_install(item)),' in page
assert '"cancel": _stop.bind(key, "Cancelling...", func() -> void: provider.cancel_install(item)) if can and stopping == "" else null})' in page
assert '"description": stopping if stopping != "" else said, "button": "Pause",' in page
assert '"disabled": not can or stopping != "",' in page
stop = page[page.index("func _stop("):]
stop = stop[:stop.index("\nfunc ", 1)]
assert "_refresh()" in stop and "_show_hint()" in stop and "stop.call()" in stop
PYSTOP
# A on a Downloads tab enters it only when it has a button (user, 2026-12-12: "if there is no button like
# clear all or update then A should not work"): a text-only page left the focus on the list with the page
# state pushed. A page that loses its last button with the focus in it hands the focus back to the list.
python3 - "$SRC" <<'PYENTER' \
  && ok "Downloads: A enters a tab only with a button in it; a page left with none gives the list the focus" \
  || bad "A on a Downloads tab with nothing to select enters it, or a page that loses its last button keeps the focus"
import sys
src = sys.argv[1]
screen = open(src + "/apps_screen.gd").read()
page = open(src + "/downloads_page.gd").read()
op = screen[screen.index("func _open_page("):]
assert "entry.button_up.connect(_open_page)" in screen and "push.on_signal" not in screen
assert "if FocusGroup.find_focusable(page.get_children(), page) == null:" in op and "_page_machine.replace_state(page.state)" in op
assert 'if page.has_signal("nothing_to_select"):' in screen and "_page_machine.pop_state())" in screen
build = page[page.index("func _build("):page.index("func _set_art(")]
assert "signal nothing_to_select" in page
assert "if FocusGroup.find_focusable(_rows.get_children(), _rows) == null:" in build and "nothing_to_select.emit()" in build
PYENTER
# Back out of Downloads (issue #81): Up, Down and Right stay in a page (Godot's own search went on to the
# list with the page still open behind it), and a list entry taking the focus (the main menu closed over
# the screen) leaves the page, so the first Back closes the screen and A opens a page again. The
# "downloads back-ui" case below runs it in OGUI.
python3 - "$SRC" <<'PYBACK' \
  && ok "Downloads: the D-pad stays in a page, and the list taking the focus leaves the page (Back closes the screen)" \
  || bad "a page's Up, Down or Right can leave it, or the list can have the focus while the page stays open"
import sys
screen = open(sys.argv[1] + "/apps_screen.gd").read()
inp = screen[screen.index("func _input("):screen.index("static func _takes_dpad(")]
assert 'event.is_action_pressed("ui_up", true)' in inp and 'event.is_action_pressed("ui_down", true)' in inp
assert "var next := focus.find_valid_focus_neighbor(side)" in inp and "if next == null or not _right.is_ancestor_of(next):" in inp
assert "entry.focus_entered.connect(_leave_page, CONNECT_DEFERRED)" in screen
leave = screen[screen.index("func _leave_page("):]
assert "if _page_machine.current_state() and focus and _list.is_ancestor_of(focus):" in leave and "_page_machine.pop_state()" in leave
PYBACK
# Apps opened its list one entry down the first time after OGUI started: the entry took the focus before
# the never-shown screen was laid out and the scroll followed the stale place, hiding the first entry,
# the one shown. Every fill scrolls to the focused entry again a frame later.
python3 - "$SRC" <<'PYSCROLL' \
  && ok "Apps, Downloads, Play Together: a fill scrolls the list to its focused entry once laid out" \
  || bad "a list screen can open scrolled past its focused entry"
import sys
screen = open(sys.argv[1] + "/apps_screen.gd").read()
fill = screen[screen.index("func _fill("):screen.index("func _scroll_to_focus(")]
scroll = screen[screen.index("func _scroll_to_focus("):]
assert "_scroll = scroll" in screen and "scroll.follow_focus = true" in screen and "\t_scroll_to_focus()\n" in fill
assert scroll.index("await get_tree().process_frame") < scroll.index("_scroll.ensure_control_visible(focus)")
PYSCROLL
# Pause game in menus froze the store sign-in's Chromium whenever the Guide menu opened over it (Air X,
# 2026-12-10), and would freeze an Xbox Cloud stream's, which then drops: neither is frozen. A Steam
# game freezes as any app does (retroforge-steam-direct runs it in OGUI's tree): no retroforge-steam-keep.
python3 - "$SRC/pause_on_menu.gd" "$SRC/signin_window.gd" <<'PY2' \
  && ok "Pause game in menus never freezes the store sign-in or an Xbox Cloud stream (Chromium)" \
  || bad "Pause game in menus freezes the sign-in's or an Xbox Cloud stream's Chromium"
import sys
s = open(sys.argv[1]).read()
w = open(sys.argv[2]).read()
pause = s[s.index("func _pause() -> void:"):s.index("static func never_frozen(")]
never = s[s.index("static func never_frozen("):s.index("func _on_in_game_entered(")]
ok = ('const NAME := "RetroForge store sign-in"' in w
      and 'const SigninWindow := preload("signin_window.gd")' in s
      and 'NEVER_FROZEN_LIBRARIES := ["retroforge-xbox"]' in s
      and "item.name in SigninWindow.NAMES" in never and "item._provider_id in NEVER_FROZEN_LIBRARIES" in never
      and pause.index("if never_frozen(app.launch_item):") < pause.index("app.suspend(true)")
      and "retroforge-steam-keep" not in s and "KEEP" not in s and "is_steam_app()" not in s)
sys.exit(0 if ok else 1)
PY2
# The Steam Cloud save question over a launching game takes the controller (MANGMI Pocket Max, 2026-12-20:
# OGUI is in game from the launch on, the game's gamepad profile loaded): it is a popup on OGUI's popup
# machine, the launch runs under it (frozen, steam-direct's wait ran out and the answer was never read),
# and it goes when its steam-direct no longer waits. The "cloud question-ui" case runs it in OGUI.
python3 - "$SRC/cloud_conflict.gd" "$SRC/pause_on_menu.gd" "$ROOT/rootfs/overlay/usr/bin/retroforge-steam-direct" <<'PYCQ' \
  && ok "the Cloud save question is a popup over a launching game, the launch runs under it, and it goes with its launch" \
  || bad "the Cloud save question over a game does not take the controller, freezes the launch, or outlives it"
import sys
c, p, d = (open(f).read() for f in sys.argv[1:4])
ask = c[c.index("func _ask("):c.index("func _hold_input(")]
look = c[c.index("func _look("):c.index("static func waits(")]
close = c[c.index("func _close("):]
ok = ("popup_state_machine.allowed_states.append(asking_state)" in c
      and ask.index("if global_state_machine.has_state(in_game_state):") < ask.index("popup_state_machine.push_state(asking_state)") < ask.index("dialog.open(")
      and "if waits(_req, req):" in look and "_withdraw()" in look
      and 'DirAccess.dir_exists_absolute("/proc/%d" % pid)' in c
      and "popup_state_machine.remove_state(asking_state)" in close
      and 'const CloudConflict := preload("cloud_conflict.gd")' in p and "return [osk_state, CloudConflict.asking_state]" in p
      and "if popup_state_machine.current_state() in _runs_under():" in p
      and '"pid": os.getpid()' in d)
sys.exit(0 if ok else 1)
PYCQ
# The keyboard a Steam game asks Steam for: the plugin listens where steam-direct tells steamcli to ask, and
# the game runs under it (it is OGUI's keyboard: pause_on_menu.gd). The "game keyboard-ui" case runs it.
python3 - "$SRC/game_keyboard.gd" "$SRC/plugin.gd" "$ROOT/rootfs/overlay/usr/bin/retroforge-steam-direct" <<'PYGK' \
  && ok "a Steam game's keyboard: the plugin listens on the socket steam-direct gives steamcli" \
  || bad "game_keyboard.gd is not started, or listens where steam-direct does not send steamcli"
import sys
k, p, d = (open(f).read() for f in sys.argv[1:4])
sys.exit(0 if 'Xdg.runtime_dir().path_join("retroforge/text-input.sock")' in k and "popup_state_machine.push_state(osk_state)" in k
         and '_game_keyboard = load(plugin_base.path_join("game_keyboard.gd")).new().setup(get_tree())' in p
         and 'TEXT_INPUT = os.path.join(ASK_DIR, "text-input.sock")' in d and 'env["STEAMCLI_TEXT_INPUT"] = TEXT_INPUT' in d else 1)
PYGK
# Steam games list, install and uninstall through `store steam` (steamcli), never Valve's client (removed
# from the image, user 2026-12-10); signed out, steam-library's installed games, still launchable.
python3 - "$SRC/library_steam.gd" <<'PY2' \
  && ok "library_steam.gd: steamcli signed in, store steam games/install/uninstall; signed out, steam-library's installed games, no client" \
  || bad "library_steam.gd does not route Steam through steamcli, or still hands installs to Valve's client"
import sys
s = open(sys.argv[1]).read()
get = s[s.index("func get_library_launch_items()"):s.index("func steamcli_signed_in(")]
inst = s[s.index("func install("):s.index("func uninstall(")]
uninst = s[s.index("func uninstall("):s.index("func _through_steamcli(")]
cli = s[s.index("func _through_steamcli("):s.index("func can_cancel(")]
ok = (get.index("if signed_in:") < get.index('_run_helper(store_tool, ["steam", "games"])') < get.index("else:")
      < get.index("_run_helper(HELPER, [])")
      and all(b.index("if steamcli_signed_in()") < b.index("_through_steamcli(") for b in (inst, uninst))
      and 'runner.start(["steam", verb, item.provider_app_id])' in cli
      and "install_progressed.emit(item, pct / 100.0)" in cli
      and all("library_manager.load_library.call_deferred(library_id)" in b for b in (inst, uninst))
      and not any(x in s for x in ("_through_steam(", "func _follow(", "_steam_in_use", "ui_args", "client_pid",
                                    "client_running", "Big Picture", "the client's list")))
sys.exit(0 if ok else 1)
PY2
# Signed out of steamcli, no "Sign in to Steam" card (user, 2026-12-24; it was one from 2026-12-10): the
# sign-in is Settings > Stores' Steam row, as the other stores'. An Install while signed out opens that page.
python3 - "$SRC/library_steam.gd" "$SRC/plugin.gd" "$SRC/steam_settings.gd" "$SRC/store_settings.gd" <<'PY2' \
  && ok "signed out: no 'Sign in to Steam' card; the sign-in is in Settings > Stores, which an Install opens" \
  || bad "a 'Sign in to Steam' card is back, or Settings > Stores has no Steam row, or a signed-out Install does not open it"
import sys
s, p, t, r = (open(f).read() for f in sys.argv[1:5])
get = s[s.index("func get_library_launch_items()"):s.index("func steamcli_signed_in(")]
inst = s[s.index("func install("):s.index("func update(")]
opened = t[t.index("func open() -> bool:"):t.index("func detach()")]
ok = (not any(x in f for f in (s, p) for x in ("SIGN_IN_ID", "sign_in_item", "Sign in to Steam", "retroforge-steam-sign-in"))
      and get.count("items.append(") == 1 and "items.append(_launch_item(game))" in get
      and 'const STORES := {"steam": "Steam", ' in r
      and "signal sign_in_requested" in s
      and inst.index("if steamcli_signed_in():") < inst.index("else:") < inst.index("sign_in_requested.emit()")
      < inst.index("install_completed.emit(item, done)")
      and "steam.sign_in_requested.connect(_open_stores)" in p
      and '_store_rows.changed.connect(func(store: String) -> void: library_manager.load_library("retroforge-" + store))' in p
      and "if not (_stores_page and _stores_page.open()):" in p
      and opened.index("focus.current_focus = _button") < opened.index("menu_state_machine.push_state(settings_state)")
      < opened.index("settings_state_machine.replace_state(_state)")
      and 'load("res://assets/state/states/settings.tres")' in t)
sys.exit(0 if ok else 1)
PY2
# store_settings.gd says when the Steam sign-in (or sign-out) is done (`changed`), which reloads the
# Steam library.
grep -q 'changed.emit(store)' "$SRC/store_settings.gd" \
  && ok "a Steam sign-in or sign-out reloads the Steam library (store_settings.gd changed)" \
  || bad "store_settings.gd no longer says when a sign-in is done: the Steam tab would stay as it was"
# Main menu > Steam opened Valve's client's Big Picture; the client is gone, and so is the entry. The
# generic main menu entry helper stays: Main menu > Steam Link uses it.
python3 - "$SRC/plugin.gd" <<'PY2' \
  && ok "no Main menu > Steam: Steam Link, then Play Together and Downloads follow Apps" \
  || bad "plugin.gd still has Main menu > Steam (Valve's client), or Play Together/Downloads lost their place"
import re, sys
p = open(sys.argv[1]).read()
ok = (not any(re.search(r"\b%s\b" % x, p) for x in ("_steam_button", "RetroForgeSteamButton", "_open_steam", "bigpicture",
                                                     "client_installed", "install_running", "ui_args"))
      and "func _add_menu_button(buttons: Node, node_name: String, text: String, after: Control, on_press: Callable) -> Control:" in p
      and "buttons.move_child(_playtogether_button, _steamlink_button.get_index() + 1)" in p
      and "var after: Control = _playtogether_button if _playtogether_button else _emulators_button" in p
      and "func _show_app_buttons(_from: State) -> void:" in p and "\t_count_downloads()" in p)
sys.exit(0 if ok else 1)
PY2
# steamcli writes the app manifest before the install has fetched the runtime and Proton: the rescan
# that set off replaced the game's card under OGUI's running install, and OGUI crashed opening the
# game's settings (Retroid Pocket Duo, 2026-12-08). A busy game keeps the card it had until the end.
python3 - "$SRC/library_steam.gd" <<'PY2' \
  && ok "library_steam.gd: a rescan during an install or uninstall keeps that game's card; the one after it shows the change" \
  || bad "library_steam.gd replaces a game's card while its install or uninstall still runs"
import sys
s = open(sys.argv[1]).read()
scan = s[s.index("func get_library_launch_items("):s.index("func steamcli_signed_in(")]
inst = s[s.index("func install("):s.index("func uninstall(")]
uninst = s[s.index("func uninstall("):s.index("func _through_steamcli(")]
ok = ('if _busy.has(key):' in scan and 'game["installed"] = _busy[key]' in scan
      and scan.index('game["installed"] = _busy[key]') < scan.index("items.append(_launch_item(game))")
      and all(b.index("_busy[item.provider_app_id] = item.installed") < b.index("await _through_steamcli(")
              < b.index("_busy.erase(item.provider_app_id)") < b.index("_completed.emit(item, done)")
              < b.index("library_manager.load_library.call_deferred(library_id)") for b in (inst, uninst)))
sys.exit(0 if ok else 1)
PY2
# B from a game's page on a tab of ours (Steam) focused, and scrolled to, its first game: library_menu.gd
# refocuses the card it remembers per tab (_current_selection), which only its own cards told it.
python3 - "$SRC/plugin.gd" <<'PY2' \
  && ok "our tabs' cards are remembered by the library menu (B from a game's page keeps the place)" \
  || bad "our tabs' cards are not remembered: B from a game's page scrolls back to the first game"
import sys
s = open(sys.argv[1]).read()
b = s[s.index("func _build_card("):s.index("func _remember_card(")]
r = s[s.index("func _remember_card("):s.index("func _forget_cards(")]
f = s[s.index("func _refresh_system("):s.index("func _watch_steam_tab(")]
ok = ("card.focus_entered.connect(_remember_card.bind(card, tab))" in b
      and "(menu.get(\"_current_selection\") as Dictionary)[tab.get_index()] = card" in r
      and f.index("tabs_state.remove_tab(") < f.index("_forget_cards()"))
sys.exit(0 if ok else 1)
PY2
# A Steam game with no cover kept a blank card: its header is cropped to one. An unreadable file of
# ours is said and removed, so it is fetched again (art audit, Air X 2026-12-10).
python3 - "$SRC/boxart_retroforge.gd" <<'PY2' \
  && ok "a Steam card without a cover uses the game's header; unreadable art of ours is said and fetched again" \
  || bad "a Steam card without a cover stays blank, or unreadable art stays for good"
import sys
s = open(sys.argv[1]).read()
f = s[s.index("func _steam_art("):s.index("func _steam_path(")]
ok = (f.index("if path == \"\" and kind == LAYOUT.GRID_PORTRAIT:") < f.index("_steam_path(appid, LAYOUT.GRID_LANDSCAPE")
      and 'logger.warn("Unreadable art: " + path)' in f
      and "DirAccess.remove_absolute(path)" in f and "SteamApps.art_cache_dir()" in f)
sys.exit(0 if ok else 1)
PY2
# A game bought while `store steam games` serves its kept list (6 h) did not show (Braid, Air X
# 2026-12-10): the Steam tab, shown, lists the account's games again in the background and reloads
# when they changed; each time it is shown, never during a game, one listing at a time.
python3 - "$SRC/library_steam.gd" "$SRC/plugin.gd" <<'PY2' \
  && ok "the Steam tab shown: store steam owned in the background, the library reloaded when it changed" \
  || bad "the Steam tab does not list the account's games again when shown (a game bought stays hidden)"
import sys
s = open(sys.argv[1]).read()
p = open(sys.argv[2]).read()
f = s[s.index("func refresh_owned("):s.index("func _run_helper(")]
w = p[p.index("func _watch_steam_tab("):p.index("func _hook_search()")]
ok = ("if _owned_checking or not steamcli_signed_in() or not launch_manager.get_running().is_empty():" in f
      and "OWNED_RECHECK" not in f
      and 'OS.execute(store_tool, ["steam", "owned"], output)' in f
      and "WorkerThreadPool.add_task(" in f
      and f.index('parsed.get("changed") == true') < f.index("library_manager.load_library.call_deferred(library_id)")
      and "tab.visibility_changed.connect(" in w and "tab.is_visible_in_tree()" in w and "steam.refresh_owned()" in w
      and "_watch_steam_tab(_tabs[system][\"tab\"])" in p)
sys.exit(0 if ok else 1)
PY2
# Apps > Steam Client (retroforge-emu's "kind": "steam") is gone with Valve's client: no rows, no Open
# into Big Picture, no "Open it from Main menu > Steam". Proton ("kind": "proton") stays.
! grep -q -i 'kind") == "steam"\|steam_rows\|steam-client\|bigpicture\|Main menu > Steam\|Steam Client' \
    "$SRC/apps_page.gd" "$SRC/emu_state.gd" \
  && grep -q 'if emu.get("kind") == "proton":' "$SRC/apps_page.gd" \
  && ok "Apps has no Steam Client entry handling; Proton's stays" \
  || bad "apps_page.gd or emu_state.gd still handle the removed Steam Client"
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
# A Steam game starts as `retroforge-steam-direct launch steam://rungameid/<appid>`: OGUI's Steam handling
# keys on that argument. Nothing of Steam's runs in the background.
grep -q 'steam-install-app\|_quiet_install' "$SRC/library_steam.gd" \
  && bad "library_steam.gd still tries a background install (it needed the kept client)" \
  || ok "library_steam.gd has no background install through the client"

# Main menu > Steam Link (Valve's Steam Link, catalog "steamlink"): shown while its program is where
# retroforge-emu unpacks it and emulator.json runs it from; it opens through retroforge-launch --gui.
SL_TO="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["emulators"]["steamlink"]["unpack"]["to"])' "$ROOT/rootfs/overlay/usr/share/retroforge/catalog.json" 2>/dev/null)"
SL_DEF="$ROOT/rootfs/overlay/usr/share/retroforge/emulators/steamlink/emulator.json"
SL_BIN="$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["root"] + "/" + d["binary"])' "$SL_DEF" 2>/dev/null)"
[ -n "$SL_TO" ] && [ "$SL_BIN" = "$SL_TO/bin/shell" ] \
  && grep -q "^const STEAMLINK_PROGRAM := \"$SL_BIN\"$" "$SRC/plugin.gd" \
  && grep -q '_add_menu_button(buttons, "RetroForgeSteamLinkButton", "Steam Link", _emulators_button,' "$SRC/plugin.gd" \
  && grep -q 'item.args = PackedStringArray(\["--gui", STEAMLINK\])' "$SRC/plugin.gd" \
  && grep -q '_steamlink_button.visible = steamlink_installed()' "$SRC/plugin.gd" \
  && ok "Main menu > Steam Link: after Apps, shown while $SL_BIN is there, opens retroforge-launch --gui steamlink" \
  || bad "Main menu > Steam Link: button, its program path ($SL_BIN vs the catalog's $SL_TO) or its launch differ"

grep -q '^	item.command = SteamApps.LAUNCHER$' "$SRC/library_steam.gd" && grep -q '^	item.args = SteamApps.launch_args(game\["appid"\])$' "$SRC/library_steam.gd" \
  && grep -q '^const LAUNCHER := "/usr/bin/retroforge-steam-direct"$' "$SRC/steam_apps.gd" \
  && ok "a Steam game launches through retroforge-steam-direct launch" \
  || bad "library_steam.gd does not launch games through retroforge-steam-direct"
# What a launch left for the player (retroforge-steam-direct's and the store helper's notices), once it ended.
python3 - "$SRC" <<'PY2' && ok "Steam, GOG and Epic: why a game did not start is shown once its launch has ended" || bad "a launch's notices are not shown (library_steam.gd, library_store.gd, store_runner.gd)"
import sys
runner = open(sys.argv[1] + "/store_runner.gd").read()
take = runner[runner.index("static func take_notices("):]
assert '"retroforge/stores/notices-" + store' in take and take.index("get_file_as_string(path)") < take.index("DirAccess.remove_absolute(path)")
for name, mine in (("library_steam.gd", 'Runner.take_notices("steam")'), ("library_store.gd", "Runner.take_notices(store)")):
    s = open(f"{sys.argv[1]}/{name}").read()
    assert "\tlaunch_manager.app_stopped.connect(_on_app_stopped)" in s[s.index("func _ready()"):], name
    stopped = s[s.index("func _on_app_stopped("):]
    assert "app.launch_item._provider_id != library_id:\n\t\treturn" in stopped and mine in stopped, name
PY2
! grep -q 'steam_keep.gd\|steam_direct.gd\|steam_rows' "$SRC/plugin.gd" "$SRC/apps_page.gd" \
  && [ ! -e "$SRC/steam_keep.gd" ] && [ ! -e "$SRC/steam_direct.gd" ] \
  && ok "no keep-running or start-without-Steam toggles" \
  || bad "the background-Steam toggles are still there (steam_keep.gd, steam_direct.gd or steam_rows)"
# A Steam game's compatibility tool: the row takes its tools from retroforge-steam-direct and makes the
# choice through it (`set tool`), first of a Steam game's rows and never on a store game's page (no exit 3
# any more: nothing of Steam's runs to refuse it).
python3 - "$SRC/game_settings_page.gd" <<'PY4' \
  && ok "Game settings has a Steam game's Compatibility tool row, filled from and saved through retroforge-steam-direct" \
  || bad "game_settings_page.gd has no Compatibility tool row for Steam games, or it is not first"
import sys
s = open(sys.argv[1]).read()
assert s.index('_tool = _game_dropdown("Compatibility tool", TOOL_ABOUT, "tool")') < s.index('_tso = _game_dropdown("FEX TSO"')
steam = s[s.index("func _fill_steam("):s.index("func _fill_store(")]
store = s[s.index("func _fill_store("):s.index("func _fill_api(")]
assert "_fill_tool(data)" in steam and "_fill_tool(" not in store
fill = s[s.index("func _fill_tool("):s.index("func _fill_steam(")]
assert 'data.get("tool", {})' in fill and '_fill_row(_tool, "tool", items, mine, str(tool.get("other", "")))' in fill
assert "for row in [_build, _branch, _tool, _dxvk, _tso, " in s and "_focus_group.current_focus = _store_row if _store_row.visible else _build if _build.visible else _tool if _tool.visible else _tso" in s
choice = s[s.index("func _on_game_choice("):s.index("## The game's emulator options")]
assert 'args.append_array(["set", key, str(values[index])])' in choice and "code == 3" not in choice
PY4
# A game with both builds has a Build row first: a GOG game's (from `store gog game`, the installed one
# selected) and a Steam game's (`tool.builds`/`tool.build`: the tool that runs the build). Only the Build
# row swaps builds (user, 2026-12-01: "changing compat tool shouldn't switch windows/linux game builds"):
# the Compatibility tool row offers Default and the tools of the build the game runs. A Build change asks
# first (OGUI's dialog; a Steam game only when installed); cancelled, the row goes back; saved, the game
# (GOG, or an installed Steam game: its build is ours since steamcli, not Steam's tool) installs again
# through OGUI's InstallManager; a Steam game not installed refills the rows. Steam's pick is marked.
python3 - "$SRC/game_settings_page.gd" <<'PY6' \
  && ok "Game settings: a Build row (GOG and Steam) that alone swaps builds, after an are-you-sure, and reinstalls through OGUI's Install" \
  || bad "game_settings_page.gd has no Build row, or its tool row swaps builds, or it does not ask, or a Build change does not reinstall through InstallManager"
import sys
s = open(sys.argv[1]).read()
assert s.index('_build = _game_dropdown("Build", BUILD_ABOUT, "build")') < s.index('_tool = _game_dropdown("Compatibility tool"') < s.index('_tso = _game_dropdown("FEX TSO"')
store = s[s.index("func _fill_store("):s.index("func _fill_api(")]
assert 'data.get("builds", [])' in store and '_fill_row(_build, "build", builds, installed,' in store and "_build.visible = builds.size() > 1" in store
tool = s[s.index("func _fill_tool("):s.index("func _fill_steam(")]
assert 'tool.get("builds", [])' in tool and '_fill_row(_build, "build", builds, build,' in tool and "_build.description = STEAM_BUILD_ABOUT" in tool
assert 'if ours.call(str(tool.get("default_build", ""))):' in tool and 'ours.call(str(entry.get("build", "")))' in tool
choice = s[s.index("func _on_game_choice("):s.index("## The are-you-sure")]
ask, save = choice.index('dialog.open(row, question, "Switch", "Cancel")'), choice.index("var cmd := Command.create(")
assert 'var row: Control = _branch if key == "branch" else _build' in choice
assert choice.index("_swap_question(key, index)") < ask < save
assert "row.select(int(_picked.get(key, 0)))" in choice[ask:save] and "return" in choice[ask:save]
assert 'if key == "build" and (_store != "" or _steam_installed):\n\t\t\t_install_build(str(values[index]))' in choice
assert 'var steam_tool := key == "tool"\n' in choice
assert '" (Steam\'s choice)" if str(b) == steams' in tool
assert 'elif key == "build" and base == _rows_command():\n\t\t\t_fill_game_rows()' in choice
# The Build items say what runs each build (FEX is no per-game choice in Steam: it runs every x86 Linux
# build). While Steam takes a change (~10 s), its two rows are greyed out and the changing one says so;
# a notification says when Steam has it (user, Air X, 2026-12-01: "make it more obvious").
assert 'const BUILD_ITEMS := {"linux": "Linux, through FEX", "windows": "Windows, through Proton"}' in s
grey, run, back = choice.index("row.disabled = true"), choice.index("cmd.execute()"), choice.index("row.disabled = false")
assert grey < run < back and "changing.description = TOOL_CHANGING" in choice[grey:run] and '"%snow runs %s"' in choice[back:]
question = s[s.index("func _swap_question("):s.index("func _install_build(")]
assert 'not key in ["build", "branch"]' in question and "(_steam_app > 0 and not _steam_installed)" in question and "from == to" in question
install = s[s.index("func _install_build("):s.index("## The game's emulator options")]
assert 'library_manager.get_library_by_id(STEAM_LIBRARY_ID if _steam_app > 0 else "retroforge-" + _store)' in install
assert "var item := _steam_item if _steam_app > 0 else _store_item" in install
assert "var request := InstallManager.Request.new(provider, item)" in install and "install_manager.install(request)" in install
# A Branch row (user, 2026-12-09: every branch that needs no password): from tool.branches, the installed
# one picked; a change asks first and downloads that branch through the same install.
assert s.index('_build = _game_dropdown("Build"') < s.index('_branch = _game_dropdown("Branch", BRANCH_ABOUT, "branch")') < s.index('_tool = _game_dropdown(')
assert 'tool.get("branches", [])' in tool and '_fill_row(_branch, "branch", branches, branch, branch)' in tool and "if branches.size() > 1:" in tool
assert 'elif key == "branch" and _steam_installed:\n\t\t\t_install_build("", str(values[index]))' in choice
assert 'if key == "branch":' in question
# Once the other build is in, the open page's rows follow it (Linux -> Windows brings back Game fixes;
# Air X, 2026-12-01, the row stayed hidden until the page was opened again).
assert install.index("request.completed.connect(") < install.index("_fill_game_rows()") < install.index("install_manager.install(request)")
PY6
# A FEX version row for a Linux build (user, 2026-12-09: "move it to game settings", the Settings > Games
# row kept as the default): after FEX TSO, Default naming the global branch, then retroforge-steam-fex's
# branches; picking one fetches its copy in the background so the next start need not.
python3 - "$SRC/game_settings_page.gd" "$SRC/steam_fex.gd" <<'PYFEX' \
  && ok "Game settings: a FEX version row for a Linux build (Default = Settings > Games), its copy fetched on a pick" \
  || bad "game_settings_page.gd has no per-game FEX version row, or shows it for a Windows build"
import sys
s = open(sys.argv[1]).read()
assert s.index('_tso = _game_dropdown("FEX TSO"') < s.index('_fex = _game_dropdown("FEX version", FEX_ABOUT, "fex")') < s.index('_proton = _game_dropdown(')
assert "for row in [_build, _branch, _tool, _dxvk, _tso, _fex, " in s
rows = s[s.index("func _fill_game_rows("):s.index("## The Store row")]
assert '(str(tool.get("build", "")) == "linux" if _steam_app > 0 else data.get("linux", false) == true)' in rows
assert '_fill_fex(str((data.get("settings", {}) as Dictionary).get("fex", "default")), cmd)' in rows
fex = s[s.index("func _fill_fex("):s.index("## DXVK-Sarek or upstream DXVK")]
assert '_output_of(FEX_TOOL, ["status"] as Array[String])' in fex and "if cmd != _rows_command()" in fex
assert 'items.push_front(["default", "Default (%s)" % global if global != "" else "Default"])' in fex
assert '_fill_row(_fex, "fex", items, mine)' in fex and "_fex.visible = true" in fex
assert 'Spawn.run(FEX_TOOL, ["get", str(values[index])])' in s
assert "Game settings" in open(sys.argv[2]).read()
PYFEX
# A Windows build's DXVK (user, 2026-12-01): a row after Compatibility tool for Steam and store games,
# Default (the GPU's: upstream DXVK everywhere since 2026-12-04), DXVK-Sarek, DXVK; hidden for a
# Linux build and where the helpers send no choices (every GPU gets both since Mesa 0043, 2026-12-04).
python3 - "$SRC/game_settings_page.gd" <<'PY7' \
  && ok "Game settings: a DXVK row (Default, DXVK-Sarek, DXVK) for a Steam or store game's Windows build, hidden without choices" \
  || bad "game_settings_page.gd has no DXVK row, or shows it for a Linux build or without choices"
import sys
s = open(sys.argv[1]).read()
assert s.index('_tool = _game_dropdown("Compatibility tool"') < s.index('_dxvk = _game_dropdown("DXVK", DXVK_ABOUT, "dxvk")') < s.index('_tso = _game_dropdown("FEX TSO"')
assert "for row in [_build, _branch, _tool, _dxvk, _tso, " in s
fill = s[s.index("func _fill_dxvk("):s.index("func _fill_api(")]
assert 'data.get("dxvk", {})' in fill and '"Default (%s)" % DXVK_LABELS.get(gpu_default, gpu_default)' in fill
assert '_fill_row(_dxvk, "dxvk", items, mine,' in fill and "_dxvk.visible = windows and not choices.is_empty()" in fill
steam = s[s.index("func _fill_steam("):s.index("func _fill_store(")]
store = s[s.index("func _fill_store("):s.index("## DXVK-Sarek or upstream DXVK")]
assert '_fill_dxvk(data, str(tool.get("build", "")) != "linux")' in steam and '_fill_dxvk(data, data.get("linux", false) != true)' in store
PY7
# Multithreaded PhysX (user, 2026-12-29): a row for every Steam or store game's Windows build, whatever the
# game, last; Default is Off, On for the games tested (python/physx.py), which the helpers say.
python3 - "$SRC/game_settings_page.gd" <<'PYPX' \
  && ok "Game settings: a Multithreaded PhysX row (Default, On, Off) for every Windows build, Default as the helper says" \
  || bad "game_settings_page.gd has no Multithreaded PhysX row, or not for every Windows build"
import sys
s = open(sys.argv[1]).read()
assert s.index('_game_cpus = _game_dropdown("Run on fast cores"') < s.index('_physx = _game_dropdown("Multithreaded PhysX", PHYSX_ABOUT, "physx")')
assert "_game_cpus, _physx," in s
fill = s[s.index("func _fill_game_rows("):s.index("func _fill_store_row(")]
assert 'var physx := str(data.get("physx", ""))' in fill and '"Default (On)" if physx == "on" else "Default (Off)"' in fill
assert '_physx.visible = physx != ""' in fill
PYPX
# Upscaler in the game (python/game_upscaler.py): a row after it for every Windows build, only once the
# image has SGSR 2 for games, which the helpers say.
python3 - "$SRC/game_settings_page.gd" <<'PYUP' \
  && ok "Game settings: an Upscaler in the game row (the game's own, SGSR 2), only when the helper offers SGSR 2" \
  || bad "game_settings_page.gd has no Upscaler in the game row, or shows it without SGSR 2"
import sys
s = open(sys.argv[1]).read()
assert s.index('_physx = _game_dropdown("Multithreaded PhysX"') < s.index('_upscaler = _game_dropdown("Upscaler in the game", UPSCALER_ABOUT, "upscaler")')
assert "_physx, _upscaler]:" in s
fill = s[s.index("func _fill_game_rows("):s.index("func _fill_store_row(")]
assert '[["default", "Default (the game\'s own)"], ["sgsr2", "SGSR 2"]]' in fill
assert '_upscaler.visible = "sgsr2" in upscalers' in fill and 'data.get("upscaler", [])' in fill
PYUP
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
assert '_layout.section(games, "Steam")\n\t\t_fex.attach(games)' in plugin
assert "page.visibility_changed.connect(_on_page_shown.bind(page))" in row
assert 'const TOOL := "/usr/bin/retroforge-steam-fex"' in row
assert 'Command.create(TOOL, ["status"])' in row and 'Command.create(TOOL, ["set", want])' in row
assert row.index("_row.disabled = true") < row.index("target.add_child(_row)") < row.index("_row.clear()")
chosen = row[row.index("func _on_selected("):row.index("func _notify(")]
assert "3: _notify(" in chosen and "4: _notify(" in chosen
PY5

# Game settings > Controller (controller_page.gd; user decision 2026-12-20: one place for a game's
# pad, gyro and button remapping): a Steam or store game's pad from InputPlumber's full list, saved as
# OGUI's per-game gamepad type in the section of the launch item that runs it, which LaunchManager
# applies when the game has the screen (OGUI patch 0085); Default erases it, and OGUI patch 0087 gives
# such a game the Xbox 360 pad. Never a ROM's. The Gamepad buttons open the section (OGUI patch 0089),
# and its Button remapping opens OGUI's gamepad page, Back returning to it. The RetroForge section has
# none of it. The plugin clears the Xbox types OGUI saved before 2026-12-17 once, as it starts.
python3 - "$SRC/controller_page.gd" "$SRC/plugin.gd" "$ROOT/packages/opengamepadui/source.pin" "$ROOT/packages/opengamepadui/patches/0087-launch-manager-pc-games-get-the-xbox-360-pad-by-default.patch" "$SRC/pad_types.gd" "$SRC/game_settings_page.gd" "$ROOT/packages/opengamepadui/patches/0089-game-settings-the-gamepad-buttons-open-the-games-controller-section.patch" <<'PYCTL' \
  && ok "Game settings > Controller: the pad (full list, Default Xbox 360) for Steam and store games, gyro, Button remapping; the Gamepad buttons open it" \
  || bad "controller_page.gd lacks a row, is not OGUI's per-game gamepad type, a ROM gets a pad, the Gamepad buttons do not open it, or the RetroForge section still has it"
import re, sys
s, plugin, pin, p0101, pad_types, rf, p0103 = (open(p).read() for p in sys.argv[1:8])
assert 'const PadTypes := preload("pad_types.gd")' in s and 'const SECTION := "controller"' in s
build = s[s.index("func _build_page("):s.index("func _row(")]
order = [build.index('_row("%s", ' % title) for title in ["Controller", "Gyro", "Gyro on", "Gyro sensitivity", "Invert gyro"]]
assert order == sorted(order) and order[0] < build.index('_remap.text = "Button remapping"') < order[1], "the rows: Controller, Button remapping, then the gyro"
assert "_in_game = global_state_machine.has_state(in_game_state)" in s and "IN_GAME_WARNING" in s, "no warning when the pad changes in game"
assert "if _in_game and _card:" in s[s.index("func _on_controller_selected("):s.index("## Gyro, for a PC game")], "a change in game says nothing"
entered = s[s.index("func _on_game_settings_entered("):s.index("## This section shown")]
assert entered.index("if from == gamepad_settings_state:") < entered.index("_fill_controller()") < entered.index("_fill_gyro()")
assert '_section = PadTypes.section(launch.name) if launch else ""' in entered
assert entered.index("_card = library_manager.get_app_by_name(_card.name)") < entered.index("var launch := _pc_launch_item(_card)"), \
    "over a running game the page gets a launch-item-less LibraryItem: no pad or gyro rows"
assert 'game_settings_state.remove_meta("section")' in entered and "_open.call_deferred()" in entered
fill = s[s.index("func _fill_controller("):s.index("func _on_controller_selected(")]
assert '_controller.visible = _section != ""' in fill
assert '_ogui_settings.get_value(_section, PadTypes.CONTROLLER_KEY, "")' in fill and "PadTypes.items(saved)" in fill
assert '"Default (%s)" % item[1] if item[0] == "" else item[1]' in fill
chosen = s[s.index("func _on_controller_selected("):s.index("## Gyro, for a PC game")]
assert "_ogui_settings.erase_section_key(_section, PadTypes.CONTROLLER_KEY)" in chosen
assert "_ogui_settings.set_value(_section, PadTypes.CONTROLLER_KEY, value)" in chosen
remap = s[s.index("func _on_remap("):]
assert 'gamepad_settings_state.set_meta("item", _card)' in remap and "menu_state_machine.push_state(gamepad_settings_state)" in remap
assert 'gamepad_settings_state.set_meta("dbus_path", paths[0])' in remap, "Remap names no pad: OGUI's page says No gamepad to configure"
for word in ["_controller", "GyroAim", "PadTypes", "_gyro"]:
    assert word not in rf, "the RetroForge section still has " + word
assert plugin.index("\t_add_game_settings_page()\n") < plugin.index("\t_add_controller_page()\n")
assert "_controller_page.detach()" in plugin
ready = plugin[plugin.index("func _ready("):plugin.index("func _migrate_pad_types(")]
assert ready.index("_migrate_pad_types()") < ready.index("add_library(roms)")
migrate = plugin[plugin.index("func _migrate_pad_types("):plugin.index("func unload(")]
assert "PadTypes.migrate(config)" in migrate and "_ogui_settings.save()" in migrate
assert "PadTypes.migrated(config)" in migrate, "the plugin skips migrate() only once both steps ran"
# OGUI 0089: the game page's, the running game card's and the quick bar's Gamepad buttons ask for it
added = "\n".join(l[1:] for l in p0103.splitlines() if l.startswith("+") and not l.startswith("+++"))
assert added.count('set_meta("section", "controller")') + added.count('set_meta(\\"section\\", \\"controller\\")') == 3, added
assert "gamepad_type_dropdown.visible = false" in added
# PC games are the same libraries everywhere: OGUI 0087's, pad_types.gd's, the page's
def libraries(text, name):
    return re.findall(r'"([^"]+)"', re.search(r'const %s := \[([^\]]*)\]' % name, text).group(1))
assert libraries(p0101, "PC_GAME_LIBRARIES") == libraries(pad_types, "PC_GAME_LIBRARIES"), "0087 and pad_types.gd name other PC libraries"
assert [re.search(r'const STEAM_LIBRARY_ID := "([^"]+)"', s).group(1)] + libraries(s, "STORE_LIBRARY_IDS") == libraries(pad_types, "PC_GAME_LIBRARIES"), "the page's libraries are not the PC ones"
for patch in ["0085-launch-manager-a-games-own-gamepad-type-and-the-gamepads-own-for-the-rest.patch",
              "0087-launch-manager-pc-games-get-the-xbox-360-pad-by-default.patch",
              "0089-game-settings-the-gamepad-buttons-open-the-games-controller-section.patch"]:
    assert patch in pin, patch
PYCTL

# =================================================================================================
CASE="zip"
"$BUILD" "$T" >/dev/null && [ -f "$T/retroforge.zip" ] && ok "build.sh writes retroforge.zip" || bad "build.sh failed"
sum1="$(sha256sum "$T/retroforge.zip" | cut -d' ' -f1)"
mapfile -t files < <(python3 -c 'import sys,zipfile; print("\n".join(zipfile.ZipFile(sys.argv[1]).namelist()))' "$T/retroforge.zip")
mapfile -t want < <(cd "$SRC" && find . -type f | sed 's|^\./|plugins/retroforge/|')
[ "$(printf '%s\n' "${files[@]}" | sort)" = "$(printf '%s\n' "${want[@]}" | sort)" ] \
  && ok "holds exactly plugin/* under plugins/retroforge/ (where PluginLoader looks)" \
  || bad "zip contents: ${files[*]}"
"$BUILD" "$T" >/dev/null
[ "$(sha256sum "$T/retroforge.zip" | cut -d' ' -f1)" = "$sum1" ] \
  && ok "rebuilding gives the same bytes (store sha256 stays valid)" || bad "the zip changes between builds"

CASE="buttons"
mkdir -p "$T/buttons" && python3 "$ROOT/apps/ogui-retroforge-plugin/make-buttons.py" "$T/buttons" && diff -r "$T/buttons" "$SRC/buttons" >/dev/null \
  && ok "plugin/buttons is what make-buttons.py draws" || bad "plugin/buttons is out of date: run apps/ogui-retroforge-plugin/make-buttons.py"

CASE="image"
# The assembler puts the zip where OGUI patch 0118 mounts system plugins from.
mkdir -p "$T/stage" "$T/out/plugins"
cp "$T/retroforge.zip" "$T/out/plugins/retroforge.zip"
(stage="$T/stage"; ROOT="$ROOT"; OUT="$T/out"; . "$ROOT/rootfs/lib-assemble-plugin.sh") >/dev/null \
  && ok "lib-assemble-plugin.sh stages the plugin" || bad "lib-assemble-plugin.sh failed"
staged="$T/stage/usr/share/retroforge/opengamepadui/plugins/retroforge.zip"
cmp -s "$T/retroforge.zip" "$staged" && [ "$(stat -c %a "$staged")" = 644 ] \
  && ok "the image holds the zip at plugins/retroforge.zip, byte for byte, mode 644" || bad "staged zip differs or missing"
grep -q 'SYSTEM_PLUGINS_DIR = "/usr/share/retroforge/opengamepadui/plugins"' \
  "$ROOT/packages/opengamepadui/patches/0118-plugin-loader-system-plugins-mount-in-place-from-the-image.patch" \
  && ok "OGUI 0118 mounts plugins from the folder the image puts it in" || bad "0118's SYSTEM_PLUGINS_DIR is not the staged folder"

# install_pause.gd on a stock Godot: the list survives a reload from its file, one entry per game, newest
# first, and remove says whether it was there.
CASE="paused downloads"
GODOT="${RETROFORGE_GODOT:-$(command -v godot || true)}"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  cat >"$T/pause_test.gd" <<GD
extends SceneTree

const InstallPause := preload("$SRC/install_pause.gd")
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _init() -> void:
	InstallPause.path = "$T/paused/downloads-paused.json"
	check("nothing paused at first", InstallPause.entries(), [])
	InstallPause.add("retroforge-epic", "bb40", "Horizon Chase Turbo", false, 42)
	InstallPause.add("retroforge-steam", "1145360", "Hades", true, 7)
	InstallPause.add("retroforge-epic", "bb40", "Horizon Chase Turbo", false, 60)
	InstallPause.reread()
	var e := InstallPause.entries()
	check("one entry per game, newest first, read back from its file", [e.size(), e[0]["id"], e[0]["percent"], e[1]["update"]], [2, "bb40", 60, true])
	check("has", [InstallPause.has("retroforge-steam", "1145360"), InstallPause.has("retroforge-gog", "1145360")], [true, false])
	check("percent_of: how far it got, -1 when not paused", [InstallPause.percent_of("retroforge-epic", "bb40"), InstallPause.percent_of("retroforge-gog", "bb40")], [60, -1])
	check("remove says whether it was there", [InstallPause.remove("retroforge-steam", "1145360"), InstallPause.remove("retroforge-steam", "1145360")], [true, false])
	InstallPause.reread()
	check("and the file follows", InstallPause.entries().size(), 1)
	# A run the session cut off (user, 2026-12-21: it left Downloads): paused when a new session reads the list
	InstallPause.begin("retroforge-gog", "1901", "A Plague Tale", false, 0)
	InstallPause.progress("retroforge-gog", "1901", 37)
	InstallPause.begin("retroforge-steam", "620", "Portal 2", true, 12)
	InstallPause.end("retroforge-steam", "620")
	check("a run is not paused while it runs", InstallPause.has("retroforge-gog", "1901"), false)
	InstallPause.reread()
	check("a run cut off is paused at its percent, newest first", [InstallPause.has("retroforge-gog", "1901"), InstallPause.percent_of("retroforge-gog", "1901"), InstallPause.entries()[0]["id"]], [true, 37, "1901"])
	check("a run that ended is not", InstallPause.has("retroforge-steam", "620"), false)
	InstallPause.reread()
	check("and only once", InstallPause.entries().size(), 2)
	quit(1 if failed else 0)
GD
  out="$(timeout 300 "$GODOT" --headless --script "$T/pause_test.gd" 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  PASS=$((PASS + $(printf '%s\n' "$out" | grep -c '^  ok ')))
  FAIL=$((FAIL + $(printf '%s\n' "$out" | grep -c '^  FAIL ')))
  [ "$rc" = 0 ] || [ "$(printf '%s\n' "$out" | grep -c '^  FAIL ')" != 0 ] || { FAIL=$((FAIL+1)); printf '  FAIL %s -- godot exited %s\n%s\n' "$CASE" "$rc" "$out" | tail -5; }
fi

# =================================================================================================
# pad_types.gd on a stock Godot: which joypad is InputPlumber's pad, for the on-screen keyboard's buzz
# (osk_haptics.gd). The DualSense Edge every board presents since 2026-12-17 (Sony 054c:0df2), the Xbox
# 360 pad a PC game has while it runs (045e:028e) and an old image's Elite (045e:0b00); never a Play
# Together guest's Series pad (045e:0b13) or a plain DualSense (054c:0ce6), as Godot's get_joy_info
# reports them (decimal strings). And Game settings > Controller: OGUI's per-game gamepad type, in the
# section of the game's launch item; Default (Xbox 360, OGUI 0087) erases it, the rest are every
# InputPlumber pad (DualSense the plain one, the Edge apart); a type the list does not have stays offered; the Xbox types saved before
# 2026-12-17 and the DualSense Edges saved before 2026-12-20 (OGUI wrote the pad's type beside every
# profile it saved, the default of the day) go once each, a type set later stays. And which running
# game can use the motion sensors: not a PC game on the Xbox 360 pad with gyro aiming off.
CASE="pad types"
GODOT="${RETROFORGE_GODOT:-$(command -v godot || true)}"
grep -q '^const PadTypes := preload("pad_types.gd")$' "$SRC/osk_haptics.gd" && grep -q 'if PadTypes.is_ours(Input.get_joy_info(id)):' "$SRC/osk_haptics.gd" \
  && ok "the keyboard's buzz goes to the pad pad_types.gd names" || bad "osk_haptics.gd does not ask pad_types.gd which pad is ours"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  cat >"$T/pad_types_test.gd" <<GD
extends SceneTree

const PadTypes := preload("$SRC/pad_types.gd")
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _init() -> void:
	check("the DualSense Edge (1356:3570) is ours", PadTypes.is_ours({"vendor_id": "1356", "product_id": "3570", "name": "DualSense Edge Wireless Controller"}), true)
	check("the Xbox 360 pad (1118:654) is ours", PadTypes.is_ours({"vendor_id": "1118", "product_id": "654"}), true)
	check("an old image's Elite (1118:2816) is ours", PadTypes.is_ours({"vendor_id": "1118", "product_id": "2816"}), true)
	check("a Play Together guest's Series pad (1118:2835) is not", PadTypes.is_ours({"vendor_id": "1118", "product_id": "2835"}), false)
	check("a plain DualSense (1356:3302) is not", PadTypes.is_ours({"vendor_id": "1356", "product_id": "3302"}), false)
	check("Sony's vendor with the 360 pad's product is not", PadTypes.is_ours({"vendor_id": "1356", "product_id": "654"}), false)
	check("ids as ints are read the same", PadTypes.is_ours({"vendor_id": 1356, "product_id": 3570}), true)
	check("a joypad with no ids is not", PadTypes.is_ours({}), false)
	check("a game's section is OGUI's, by its launch item's name", PadTypes.section("Hades II"), "game.hades ii")
	check("nothing saved: the row says the default", PadTypes.choice(""), "")
	check("Xbox 360 saved (before it was the default): the default too", PadTypes.choice("xb360"), "")
	check("a DualSense Edge saved: itself", PadTypes.choice("ds5-edge"), "ds5-edge")
	var full := [["", "Xbox 360"], ["xbox-elite", "Xbox One Elite"], ["xbox-series", "Xbox Series"], ["ds5", "DualSense"],
		["ds5-edge", "DualSense Edge"], ["hori-steam", "Horipad Steam"], ["deck", "Steam Deck"]]
	check("the row: Xbox 360 (the default), then every InputPlumber pad but its 8BitDo", PadTypes.items(""), full)
	check("DualSense is the plain one (Hades knows it), the Edge apart", [PadTypes.CONTROLLER_LABELS["ds5"], PadTypes.CONTROLLER_LABELS["ds5-edge"]], ["DualSense", "DualSense Edge"])
	check("a Steam Deck saved by OGUI as deck-uhid stays offered, by name", PadTypes.items("deck-uhid"), full + [["deck-uhid", "Steam Deck"]])
	var config := ConfigFile.new()
	config.set_value("input", "gamepad_profile_target", "xb360")
	config.set_value("input", "gamepad_profile", "/home/player/.local/share/opengamepadui/data/gamepad/profiles/global_default.json")
	config.set_value("game.hades", "gamepad_profile_target", "xb360")
	config.set_value("game.braid", "gamepad_profile_target", "xbox-elite")
	config.set_value("game.megabonk", "gamepad_profile_target", "deck")
	config.set_value("game.hollow knight", "gamepad_profile_target", "ds5-edge")
	config.set_value("game.hollow knight", "gamepad_profile", "/x.json")
	config.set_value("display", "gamepad_profile_target", "xb360")
	config.set_value("game.celeste", "gamepad_profile_target", "ds5")
	config.set_value("input", "gamepad_profile_target", "xb360")
	check("not migrated yet", PadTypes.migrated(config), false)
	check("migrate: the global and every game's old Xbox type go, and the games' DualSense Edges", PadTypes.migrate(config), 4)
	check("migrated: both steps", PadTypes.migrated(config), true)
	check("migrate: those keys are gone, the rest of the sections kept",
		[config.has_section_key("input", "gamepad_profile_target"), config.has_section_key("input", "gamepad_profile"),
		config.has_section_key("game.hades", "gamepad_profile_target"), config.has_section_key("game.braid", "gamepad_profile_target"),
		config.has_section_key("game.hollow knight", "gamepad_profile_target"), config.has_section_key("game.hollow knight", "gamepad_profile")],
		[false, true, false, false, false, true])
	check("migrate: another type and a plain DualSense stay, and a section that is no game's is not read",
		[config.get_value("game.megabonk", "gamepad_profile_target"), config.get_value("game.celeste", "gamepad_profile_target"),
		config.get_value("display", "gamepad_profile_target")], ["deck", "ds5", "xb360"])
	config.set_value("game.hades", "gamepad_profile_target", "xb360")
	config.set_value("game.hollow knight", "gamepad_profile_target", "ds5-edge")
	check("migrate: once; a game set to Xbox 360 or DualSense after it keeps it",
		[PadTypes.migrate(config), config.get_value("game.hades", "gamepad_profile_target"), config.get_value("game.hollow knight", "gamepad_profile_target")], [0, "xb360", "ds5-edge"])
	var only_first := ConfigFile.new()
	only_first.set_value("retroforge", PadTypes.MIGRATED_KEY, true)
	only_first.set_value("game.hades", "gamepad_profile_target", "ds5-edge")
	only_first.set_value("input", "gamepad_profile_target", "ds5-edge")
	check("an image that ran the first step: only the second runs, on games only",
		[PadTypes.migrated(only_first), PadTypes.migrate(only_first), only_first.has_section_key("game.hades", "gamepad_profile_target"), only_first.get_value("input", "gamepad_profile_target")],
		[false, 1, false, "ds5-edge"])
	check("motion: an emulator's game uses it", PadTypes.uses_motion("retroforge-roms", "", ""), true)
	check("motion: an app with no library uses it", PadTypes.uses_motion("", "", ""), true)
	check("motion: a Steam game on the Xbox 360 pad with Gyro off does not", PadTypes.uses_motion("retroforge-steam", "", ""), false)
	check("motion: nor one with Xbox 360 saved", PadTypes.uses_motion("retroforge-gog", "xb360", ""), false)
	check("motion: a PC game aiming with the gyro does", PadTypes.uses_motion("retroforge-epic", "", "right_stick"), true)
	check("motion: a PC game set to DualSense does", PadTypes.uses_motion("retroforge-steam", "ds5-edge", ""), true)
	quit(1 if failed else 0)
GD
  out="$(timeout 300 "$GODOT" --headless --script "$T/pad_types_test.gd" 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  PASS=$((PASS + $(printf '%s\n' "$out" | grep -c '^  ok ')))
  FAIL=$((FAIL + $(printf '%s\n' "$out" | grep -c '^  FAIL ')))
  [ "$rc" = 0 ] || [ "$(printf '%s\n' "$out" | grep -c '^  FAIL ')" != 0 ] || { FAIL=$((FAIL+1)); printf '  FAIL %s -- godot exited %s\n%s\n' "$CASE" "$rc" "$out" | tail -5; }
fi

# =================================================================================================
# Gyro aiming (gyro_aim.gd): Game settings > Controller's Gyro, Gyro on, Gyro sensitivity and Invert
# gyro for a Steam or store game on a pad with a gyro, kept in the game's section under the keys OGUI
# patch 0102 turns into the profile's `gyro` block (InputPlumber patch 0007 aims). Off by default; Gyro
# on offers the pad's own back buttons, held, held to turn it off, or pressed to toggle it. A tilt
# output (user decision 2026-12-20) is one OGUI 0088 sends as InputPlumber's position mode.
CASE="gyro aiming"
python3 - "$SRC/controller_page.gd" "$SRC/gyro_aim.gd" "$ROOT/packages/opengamepadui/patches/0088-launch-manager-a-games-gyro-aiming-goes-into-its-profile.patch" "$ROOT/packages/opengamepadui/source.pin" "$ROOT/packages/inputplumber/source.pin" "$ROOT/packages/inputplumber/patches/0007-feat-Gyro-a-device-profile-can-aim-with-the-gyro-as-a-stick-or-the-mouse.patch" <<'PYGYRO' \
  && ok "Game settings > Controller: Gyro rows for a Steam or store game with a gyro, saved under OGUI 0088's keys, tilt as position mode" \
  || bad "the Gyro rows are missing, are not the Controller section's, their keys or outputs are not OGUI 0088's, or InputPlumber has no position mode"
import re, sys
page, gyro, p0102, ogui_pin, ip_pin, p0007 = (open(p).read() for p in sys.argv[1:7])
assert 'const GyroAim := preload("gyro_aim.gd")' in page
build = page[page.index("func _build_page("):page.index("func _row(")]
for title, handler in [("Gyro", "_on_gyro_selected"), ("Gyro on", "_on_gyro_on_selected"),
                       ("Gyro sensitivity", "_on_gyro_speed_selected"), ("Invert gyro", "_on_gyro_invert_selected")]:
    assert '_row("%s", ' % title in build and handler in build, title
fill = page[page.index("func _fill_gyro("):page.index("func _fill_gyro_details(")]
assert '_gyro.visible = _section != "" and GyroAim.has_gyro(capabilities)' in fill
assert "_back_buttons = GyroAim.back_buttons(capabilities)" in fill
details = page[page.index("func _fill_gyro_details("):page.index("func _output(")]
assert "_gyro.visible and _gyro.selected > 0" in details
assert "GyroAim.activation_items(_back_buttons, GyroAim.is_tilt(output))" in details and "GyroAim.sensitivities(output)" in details
chosen = page[page.index("func _on_gyro_selected("):page.index("func _on_remap(")]
assert chosen.count("GyroAim.save_recentre(_ogui_settings, _section, _back_buttons)") == 2
assert "GyroAim.carried_sensitivity(" in chosen
# The plugin's keys and outputs are OGUI 0088's (gyro_settings.gd, as the patch adds it)
added = "\n".join(l[1:] for l in p0102.split("+++ b/core/systems/launcher/gyro_settings.gd", 1)[1].splitlines() if l.startswith("+"))
for key in ["OUTPUT", "ACTIVATION", "BUTTON", "SENSITIVITY", "INVERT_X", "INVERT_Y", "TILT"]:
    ours = re.search(r'^const %s := "([^"]+)"' % key, gyro, re.M).group(1)
    theirs = re.search(r'^const %s := "([^"]+)"' % key, added, re.M).group(1)
    assert ours == theirs, (key, ours, theirs)
outputs = re.findall(r'"([^"]+)"', re.search(r"^const OUTPUTS := \[([^\]]*)\]", added, re.M).group(1))
modes = re.findall(r'\["([a-z_]+)", "', gyro[gyro.index("const MODES := "):gyro.index("const TILT := ")])
assert modes == outputs, (modes, outputs)
assert 'out["mode"] = "position"' in added
assert '"position"' in p0007 and "mode" in p0007, "InputPlumber 0007 has no position mode"
assert "0088-launch-manager-a-games-gyro-aiming-goes-into-its-profile.patch" in ogui_pin
assert "0007-feat-Gyro-a-device-profile-can-aim-with-the-gyro-as-a-stick-or-the-mouse.patch" in ip_pin
PYGYRO
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  cat >"$T/gyro_aim_test.gd" <<GD
extends SceneTree

const GyroAim := preload("$SRC/gyro_aim.gd")
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _init() -> void:
	var pocket_max := ["Gamepad:Button:South", "Gamepad:Button:LeftPaddle2", "Gamepad:Button:RightPaddle2", "Gyroscope:Center", "Accelerometer:Center"]
	check("a pad with a gyro has one", GyroAim.has_gyro(pocket_max), true)
	check("a pad without one has none", GyroAim.has_gyro(["Gamepad:Button:South"]), false)
	check("its back buttons (M1/M2 are Paddle2, capability_maps.d), in order", GyroAim.back_buttons(pocket_max), [["LeftPaddle2", "the left back button"], ["RightPaddle2", "the right back button"]])
	var micro2 := ["Gamepad:Button:LeftPaddle1", "Gamepad:Button:RightPaddle1", "Gamepad:Button:LeftPaddle2", "Gamepad:Button:RightPaddle2", "Gyroscope:Center"]
	check("back buttons first, then the extra ones (the Micro 2's LC/RC, Paddle1)", GyroAim.back_buttons(micro2).map(func(b): return b[1]),
		["the left back button", "the right back button", "the left extra button", "the right extra button"])
	check("no back buttons: Gyro on is Always only", GyroAim.activation_items([]), [["", "Always"]])
	var items := GyroAim.activation_items(GyroAim.back_buttons(pocket_max))
	check("each back button held, held off, and toggled", items.size(), 7)
	check("the first button held", items[1], ["hold|LeftPaddle2", "While holding the left back button"])
	check("held to turn it off", items[2], ["hold_off|LeftPaddle2", "Off while holding the left back button"])
	check("toggled", items[3], ["toggle|LeftPaddle2", "Press the left back button to turn it on and off"])
	check("nothing saved: Always", GyroAim.activation_choice("", ""), "")
	check("always saved: Always", GyroAim.activation_choice("always", "LeftPaddle1"), "")
	check("a hold saved", GyroAim.activation_choice("hold", "RightPaddle1"), "hold|RightPaddle1")
	var config := ConfigFile.new()
	GyroAim.save_value(config, "game.hades", GyroAim.OUTPUT, "right_stick")
	GyroAim.save_activation(config, "game.hades", "toggle|RightPaddle1")
	GyroAim.save_value(config, "game.hades", GyroAim.SENSITIVITY, "1.5")
	GyroAim.save_value(config, "game.hades", GyroAim.INVERT_Y, true)
	check("saved under OGUI 0088's keys", [config.get_value("game.hades", "gyro_output"), config.get_value("game.hades", "gyro_activation"),
		config.get_value("game.hades", "gyro_button"), config.get_value("game.hades", "gyro_sensitivity"), config.get_value("game.hades", "gyro_invert_y")],
		["right_stick", "toggle", "RightPaddle1", "1.5", true])
	GyroAim.save_activation(config, "game.hades", "")
	GyroAim.save_value(config, "game.hades", GyroAim.SENSITIVITY, "")
	GyroAim.save_value(config, "game.hades", GyroAim.INVERT_Y, false)
	GyroAim.save_value(config, "game.hades", GyroAim.OUTPUT, "")
	check("the defaults erase their keys (an unset key twice is fine)", config.has_section("game.hades"), false)
	GyroAim.save_value(config, "game.hades", GyroAim.INVERT_X, false)
	check("the invert row: off, up and down, left and right, both", [GyroAim.invert_index(false, false), GyroAim.invert_index(false, true), GyroAim.invert_index(true, false), GyroAim.invert_index(true, true)], [0, 1, 2, 3])
	check("Gyro is off by default", GyroAim.MODES[0], ["", "Off"])
	check("sensitivity Medium is the default", GyroAim.SENSITIVITIES[1], ["", "Medium"])
	check("a tilt is one of the outputs, right and left", [GyroAim.is_tilt("right_stick_tilt"), GyroAim.is_tilt("left_stick_tilt"), GyroAim.is_tilt("right_stick"), GyroAim.is_tilt("")], [true, true, false, false])
	check("a tilt has its own sensitivity steps (about 30, 20, 12, 8 degrees)", GyroAim.sensitivities("right_stick_tilt"), GyroAim.TILT_SENSITIVITIES)
	check("a turn keeps the speed steps", GyroAim.sensitivities("mouse"), GyroAim.SENSITIVITIES)
	check("changing Gyro keeps the step: Low to Low, Very high to Very high, Medium to Medium",
		[GyroAim.carried_sensitivity("0.5", "right_stick", "right_stick_tilt"), GyroAim.carried_sensitivity("2.5", "left_stick_tilt", "mouse"),
		GyroAim.carried_sensitivity("", "right_stick", "left_stick_tilt"), GyroAim.carried_sensitivity("9", "right_stick", "right_stick_tilt")], ["0.67", "2", "", ""])
	check("with a tilt, Always says which button recentres", GyroAim.activation_items(GyroAim.back_buttons(pocket_max), true)[0], ["", "Always, holding the left back button recentres"])
	check("a tilt on a pad without back buttons: plain Always", GyroAim.activation_items([], true), [["", "Always"]])
	var tilt := ConfigFile.new()
	var buttons := GyroAim.back_buttons(pocket_max)
	GyroAim.save_value(tilt, "game.west of loathing", GyroAim.OUTPUT, "right_stick_tilt")
	GyroAim.save_recentre(tilt, "game.west of loathing", buttons)
	check("a tilt always on keeps the left back button to recentre", [tilt.get_value("game.west of loathing", "gyro_button", ""), tilt.has_section_key("game.west of loathing", "gyro_activation")], ["LeftPaddle2", false])
	GyroAim.save_activation(tilt, "game.west of loathing", "hold|RightPaddle2")
	GyroAim.save_recentre(tilt, "game.west of loathing", buttons)
	check("a tilt held on a button keeps that button", [tilt.get_value("game.west of loathing", "gyro_activation"), tilt.get_value("game.west of loathing", "gyro_button")], ["hold", "RightPaddle2"])
	GyroAim.save_activation(tilt, "game.west of loathing", "")
	GyroAim.save_value(tilt, "game.west of loathing", GyroAim.OUTPUT, "right_stick")
	GyroAim.save_recentre(tilt, "game.west of loathing", buttons)
	check("a turn always on keeps no button", tilt.has_section_key("game.west of loathing", "gyro_button"), false)
	quit(1 if failed else 0)
GD
  out="$(timeout 300 "$GODOT" --headless --script "$T/gyro_aim_test.gd" 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  PASS=$((PASS + $(printf '%s\n' "$out" | grep -c '^  ok ')))
  FAIL=$((FAIL + $(printf '%s\n' "$out" | grep -c '^  FAIL ')))
  [ "$rc" = 0 ] || [ "$(printf '%s\n' "$out" | grep -c '^  FAIL ')" != 0 ] || { FAIL=$((FAIL+1)); printf '  FAIL %s -- godot exited %s\n%s\n' "$CASE" "$rc" "$out" | tail -5; }
fi

# =================================================================================================
# OGUI keys its library by item name across every provider: two ROMs with the same name became one
# card and the second ROM was lost; a rescan never dropped a deleted ROM. rom_names.gd has no OGUI
# types, so a stock Godot runs it (RETROFORGE_GODOT=<godot 4 binary>, or godot on PATH; skipped without).
CASE="rom helpers"
GODOT="${RETROFORGE_GODOT:-$(command -v godot || true)}"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  # Apps > Delete (emu_cleanup.gd) reads retroforge-emu's dry run: one made by the real tool, so the
  # two cannot drift apart. A dummy with settings, a cache, data, and an emptied data folder.
  CH="$T/cleanup-home"; CD="$T/cleanup-defs/dummy"; mkdir -p "$CD" "$CH/.config/dummy" "$CH/.cache/dummy" \
    "$CH/.local/share/dummy/states" "$CH/.local/share/dummy/empty"
  printf '{"format": "appimage", "binary": "x", "args": ["{rom}"], "footprint": {"settings": [".config/dummy"], "cache": [".cache/dummy"], "data": [".local/share/dummy/states", ".local/share/dummy/empty"]}}\n' > "$CD/emulator.json"
  head -c 3000 /dev/zero > "$CH/.config/dummy/a.ini"; head -c 5000 /dev/zero > "$CH/.local/share/dummy/states/1.st"
  HOME="$CH" RETROFORGE_EMU_DIR="$T/cleanup-emus" RETROFORGE_EMU_DATA_DIR="$T/cleanup-defs" RETROFORGE_CATALOG="$T/none.json" \
    python3 "$ROOT/rootfs/overlay/usr/bin/retroforge-emu" remove dummy --everything --dry-run > "$T/cleanup-dry.json" 2>/dev/null \
    || echo "{}" > "$T/cleanup-dry.json"
  # Left over (plan D3): a retired emulator with settings, a download and an armN64-like shared folder.
  printf '{"schema": 1, "emulators": {"oldemu": {"name": "Old Emu", "replaced_by": ["dummy", "x", "y"], "footprint": {"settings": [".config/oldemu"]}, "shared": ["saves/n64/OldCore"]}}}\n' > "$T/cleanup-retired.json"
  mkdir -p "$CH/.config/oldemu" "$CH/saves/n64/OldCore" "$T/cleanup-emus/oldemu"; echo c > "$CH/.config/oldemu/c.cfg"
  echo pak > "$CH/saves/n64/OldCore/pak"; head -c 9000 /dev/zero > "$T/cleanup-emus/oldemu/1.AppImage"
  for a in leftovers "remove oldemu --everything --dry-run"; do
    HOME="$CH" RETROFORGE_EMU_DIR="$T/cleanup-emus" RETROFORGE_EMU_DATA_DIR="$T/cleanup-defs" RETROFORGE_CATALOG="$T/none.json" \
      RETROFORGE_RETIRED="$T/cleanup-retired.json" python3 "$ROOT/rootfs/overlay/usr/bin/retroforge-emu" $a 2>/dev/null || echo "{}"
  done > "$T/cleanup-retired.out"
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
const AppUpdatesText := preload("$SRC/app_updates_text.gd")
const ArtPaths := preload("$SRC/art_paths.gd")
const UpdateStates := preload("$SRC/update_states.gd")
const InternalInstall := preload("$SRC/internal_install.gd")
const SteamApps := preload("$SRC/steam_apps.gd")
const SteamWatch := preload("$SRC/steam_watch.gd")
const ChiakiWatch := preload("$SRC/chiaki_watch.gd")
const CheevosText := preload("$SRC/cheevos_text.gd")
const EmuReset := preload("$SRC/emu_reset.gd")
const EmuCleanup := preload("$SRC/emu_cleanup.gd")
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
		LaunchArgs.emulator_for("gamecube", launch_conf), "")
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
	# Game settings > Emulator: the game's own conf, named after the ROM file like retroforge-launch's.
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
	test_disc_folders()
	test_sd_cards()
	test_credits()
	test_emu_options()
	test_emu_state()
	test_app_updates()
	test_art_paths()
	test_update_states()
	test_internal_install()
	test_steam_apps()
	test_cheevos_text()
	test_emu_reset()
	test_emu_cleanup()
	quit(1 if failed else 0)

# Apps > Delete (emu_cleanup.gd): one question per kind the dry run found files of, each naming its
# size; the data step names the folders. Saves and states are said to be kept at every step.
func test_emu_cleanup() -> void:
	var s := EmuCleanup.summarize(FileAccess.get_file_as_string("$T/cleanup-dry.json"))
	check("cleanup: the real dry run: settings and cache counted, the emptied data folder not named",
		[s.get("clean_files"), s.get("data_files"), s.get("data_paths")], [1, 1, [".local/share/dummy/states"]])
	var st := EmuCleanup.steps("Dummy", s)
	check("cleanup: three steps, levels download, clean, everything",
		st.map(func(x): return x.level), ["download", "clean", "everything"])
	check("cleanup: every step says saves and states are kept",
		st.all(func(x): return EmuCleanup.KEPT_TEXT in x.text), true)
	check("cleanup: the data step names its folder", "~/.local/share/dummy/states" in st[2].text, true)
	check("cleanup: buttons", [st[0].confirm, st[0].cancel, st[1].confirm, st[1].cancel], ["Delete", "Cancel", "Remove", "Keep"])
	var no_data := EmuCleanup.summarize('{"entries": [{"path": ".config/x", "kind": "settings", "bytes": 4096, "files": 2}, {"path": ".local/share/x", "kind": "data", "bytes": 4096, "files": 0}]}')
	check("cleanup: data with no files: no third step", EmuCleanup.steps("X", no_data).size(), 2)
	var links_only := EmuCleanup.summarize('{"entries": [{"path": ".config/x/L", "kind": "links", "bytes": 0, "files": 0}]}')
	check("cleanup: only a login link left: Delete alone", EmuCleanup.steps("X", links_only).size(), 1)
	check("cleanup: a failed dry run: Delete alone", [EmuCleanup.steps("X", EmuCleanup.summarize("")).size(),
		EmuCleanup.summarize("not json"), EmuCleanup.summarize('{"entries": "x"}')], [1, {}, {}])
	check("cleanup: args", [EmuCleanup.remove_args("x", "download"), EmuCleanup.remove_args("x", "clean"),
		EmuCleanup.remove_args("x", "everything")],
		[PackedStringArray(["remove", "x"]), PackedStringArray(["remove", "x", "--clean"]), PackedStringArray(["remove", "x", "--everything"])])
	check("cleanup: sizes", [EmuCleanup.size_text(0), EmuCleanup.size_text(3000), EmuCleanup.size_text(120 << 20),
		EmuCleanup.size_text(1536 << 20), EmuCleanup.size_text(20 << 30)],
		["less than 1 KB", "2.9 KB", "120 MB", "1.5 GB", "20 GB"])
	var lines := FileAccess.get_file_as_string("$T/cleanup-retired.out").split("\n")
	var left = JSON.parse_string(lines[0])
	var entry: Dictionary = left.get("leftovers", {}).get("oldemu", {}) if left is Dictionary else {}
	var text := EmuCleanup.leftover_text(entry, {"dummy": "Dummy"})
	check("left over: the real list: its name, who replaced it, the shared folder for the player to delete",
		["Old Emu is no longer part of RetroForge (Dummy, x and y took its place)" in text,
		"~/saves/n64/OldCore" in text, "delete it yourself" in text], [true, true, true])
	check("left over: one replacement reads alone", "(Dummy took its place)" in EmuCleanup.leftover_text(
		{"name": "O", "replaced_by": ["dummy"], "bytes": 1}, {"dummy": "Dummy"}), true)
	var cs := EmuCleanup.cleanup_steps("Old Emu", EmuCleanup.summarize(lines[1]))
	check("left over: Clean up is one step (download, settings, caches), Remove / Cancel, at --clean",
		[cs.size(), cs[0].level if cs.size() else "", cs[0].cancel if cs.size() else ""], [1, "clean", "Cancel"])
	var sm := EmuCleanup.summarize(lines[1])
	check("left over: Clean up counts the download with the settings",
		[int(sm.get("download_files", 0)), cs.size() > 0 and ("(%s)" % EmuCleanup.size_text(int(sm["clean_bytes"]) + int(sm["download_bytes"]))) in cs[0].text],
		[1, true])
	var data_only := EmuCleanup.cleanup_steps("O", {"data_files": 2, "data_bytes": 4096, "data_paths": [".local/share/o"]})
	check("left over: only data left: its step comes first, with Cancel", [data_only.size(), data_only[0].level, data_only[0].cancel],
		[1, "everything", "Cancel"])
	check("left over: nothing left: no step", EmuCleanup.cleanup_steps("O", {}).size(), 0)
	var kept := EmuCleanup.leftover_text({"name": "Kept", "in_catalog": true, "bytes": 2048, "replaced_by": []}, {})
	check("left over: a catalog emulator with nothing installed: not installed, Download picks them up",
		["Kept is not installed" in kept, "Downloading it" in kept, "no longer part" in kept], [true, true, false])
	var no_dl := EmuCleanup.cleanup_steps("Kept", {"clean_files": 2, "clean_bytes": 4096})
	check("left over: no download: Clean up names only settings and caches",
		[no_dl.size(), "Its settings and caches are removed." in no_dl[0].text, "download" in no_dl[0].text], [1, true, false])
	check("cleanup: results", [EmuCleanup.result_text("X", "download", 0), EmuCleanup.result_text("X", "clean", 0),
		EmuCleanup.result_text("X", "everything", 5), EmuCleanup.result_text("X", "download", 5)],
		["X deleted", "X and its settings are deleted", "X is deleted, but some of its files could not be removed",
		"X could not be deleted"])

# Apps > <emulator> > Reset settings (emu_reset.gd): shown for an emulator whose definition or
# options.json names a settings file; the shipped definitions decide which.
func test_emu_reset() -> void:
	check("reset: a seed is something to reset", EmuReset.has_settings('{"seed": [{"file": "a", "to": "b"}]}', ""), true)
	check("reset: a reset folder alone too", EmuReset.has_settings('{"reset": [".config/x/y"]}', ""), true)
	check("reset: an options file alone too", EmuReset.has_settings('{}', '{"files": {"main": {"path": "x"}}}'), true)
	check("reset: nothing named, no row (PortMaster)", EmuReset.has_settings('{"seed": [], "sync": [{"file": "a", "to": "b"}]}', ""), false)
	check("reset: unreadable files, no row", [EmuReset.has_settings("", ""), EmuReset.has_settings("{", "[")], [false, false])
	var data := "$ROOT/rootfs/overlay/usr/share/retroforge/emulators"
	check("reset: the shipped definitions: arqGBA and PPSSPP have a row, PortMaster none",
		[EmuReset.for_emulator("arqgba", data), EmuReset.for_emulator("ppsspp", data), EmuReset.for_emulator("portmaster", data)],
		[true, true, false])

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
		"Signed in as Player1. Game Boy, NES, SNES, Mega Drive, N64, PlayStation, PS2, PSP, GameCube, Wii and Dreamcast games earn achievements.")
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
## load_art(): the marks OGUI's loading screen (patch 0043) reads. Lossy art is enlarged less before it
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

## A disc in a folder of its own (~/roms/dreamcast/<game>/<game>.cue with its tracks): it was never listed.
func test_disc_folders() -> void:
	var roms := "$T/discs/roms"
	var dc := roms + "/dreamcast"
	var dc_exts := ["cdi", "chd", "cue", "gdi"]
	for f in ["/Flat.cue", "/Crazy Taxi (USA)/Crazy Taxi (USA).cue", "/Crazy Taxi (USA)/Crazy Taxi (USA) (Track 1).bin",
			"/Sonic/disc.gdi", "/Sonic/track01.bin", "/Shenmue/disc.gdi", "/Hacks/Mod.CDI", "/.hidden/No.cue",
			"/Crazy Taxi (USA)/._Crazy Taxi (USA).cue", "/Deep/er/No.cue", "/Empty/readme.txt"]:
		write(dc + f, "x")
	var found := GameDirs.scan_discs(dc, dc_exts)
	check("disc folders: each folder's discs, one level down; tracks, hidden files and the system folder's own are not",
		found.map(func(d): return str(d["path"]).trim_prefix(dc)),
		["/Crazy Taxi (USA)/Crazy Taxi (USA).cue", "/Hacks/Mod.CDI", "/Shenmue/disc.gdi", "/Sonic/disc.gdi"])
	check("disc folders: a card is named after the file, or the folder when the file says nothing",
		found.map(func(d): return d["name"]), ["Crazy Taxi (USA)", "Mod", "Shenmue", "Sonic"])
	check("disc folders: two generic discs keep both names, a Wii id is its folder's title",
		[GameDirs.disc_name("Baten Kaitos [GKBEAF]", "disc2.iso", false), GameDirs.disc_name("Mario Kart [RMCE01]", "RMCE01.wbfs", true),
			GameDirs.disc_name("RPGs", "Xenogears.chd", true)], ["Baten Kaitos [GKBEAF] (disc2)", "Mario Kart [RMCE01]", "Xenogears"])
	var psx := roms + "/psx"
	var psx_exts := ["ccd", "chd", "cue", "img", "iso", "m3u"]
	for f in ["/FF7/Disc 1.cue", "/FF7/Disc 2.cue", "/FF8/FF8 (Disc 1).chd", "/FF8/FF8 (Disc 2).chd", "/Clone/Clone.ccd", "/Clone/Clone.img", "/Raw/Raw.img"]:
		write(psx + f, "x")
	write(psx + "/FF7.m3u", "# set\nFF7/Disc 1.cue\nFF7\\\\Disc 2.cue\n")
	write(psx + "/FF8/FF8.m3u", "FF8 (Disc 1).chd\nFF8 (Disc 2).chd\n")
	check("disc folders: a playlist beside the folder or in it hides its discs; a .ccd its .img, a lone .img stays",
		GameDirs.scan_discs(psx, psx_exts).map(func(d): return str(d["path"]).trim_prefix(psx)),
		["/Clone/Clone.ccd", "/FF8/FF8.m3u", "/Raw/Raw.img"])
	check("disc folders: no such system folder lists none", GameDirs.scan_discs(roms + "/none", psx_exts).size(), 0)
	check("disc folders: two disc.gdi share no app id, conf or art",
		[LaunchArgs.rom_id("dreamcast", dc + "/Sonic/disc.gdi"), LaunchArgs.game_conf_path("dreamcast", dc + "/Shenmue/disc.gdi").get_slice("/games/", 1),
			ArtPaths.card_cache_path("/c", "dreamcast", dc + "/Sonic/disc.gdi")],
		["dreamcast/Sonic/disc.gdi", "dreamcast/Shenmue/disc.gdi.conf", "/c/dreamcast/Sonic/disc.gdi.jpg"])
	check("disc folders: a game directly in the system folder keeps its key", LaunchArgs.rom_id("dreamcast", dc + "/Flat.cue"), "dreamcast/Flat.cue")
	check("disc folders: a game's settings are saved and read back",
		[LaunchArgs.set_game_cpus("dreamcast", dc + "/Sonic/disc.gdi", "big"), LaunchArgs.game_cpus("dreamcast", dc + "/Sonic/disc.gdi"),
			LaunchArgs.game_cpus("dreamcast", dc + "/Shenmue/disc.gdi")], [true, "big", ""])
	write("$T/discs/media/dreamcast/Sonic/disc.gdi-box.png", "png")
	check("disc folders: art is found under the folder",
		[ArtPaths.path_for("$T/discs/media", "dreamcast", dc + "/Sonic/disc.gdi", 0), ArtPaths.path_for("$T/discs/media", "dreamcast", dc + "/Shenmue/disc.gdi", 0)],
		["$T/discs/media/dreamcast/Sonic/disc.gdi-box.png", ""])
	var watch = RomWatch.new().setup(roms, ["dreamcast", "snes"], {}, "", ["dreamcast"])
	watch.mark_loaded()
	write(dc + "/New/New.cue", "x")
	write(dc + "/New/New.bin", "x")
	watch.poll(false)
	append(dc + "/New/New.bin", "y")
	check("disc folders: a track still copying keeps the rescan waiting, then it is due", [watch.poll(false), watch.poll(false)], [false, true])
	watch.mark_loaded()
	write(roms + "/snes/Sub/G.sfc", "x")
	check("disc folders: another system's subfolder is no change", [watch.poll(false), watch.poll(false)], [false, false])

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

## App update notifications (app_updates.gd): one toast for the versions not announced before, and the
## Apps page's Update from the nightly feed before any Check.
func test_app_updates() -> void:
	var one := {"name": "Dolphin", "installed": "2509", "latest": "2512"}
	var answer := {"updates": {"dolphin": one}, "feed": "fresh"}
	check("app updates: one, never announced: names it",
		AppUpdatesText.text_for(AppUpdatesText.fresh(answer, {})), "Update available for Dolphin")
	check("app updates: that version already announced by this shell: nothing posted",
		AppUpdatesText.text_for(AppUpdatesText.fresh(answer, {"dolphin": "2512"})), "")
	check("app updates: an older version announced: the newer one is posted",
		AppUpdatesText.fresh(answer, {"dolphin": "2511"}).keys(), ["dolphin"])
	check("app updates: none, or a broken answer: nothing posted",
		[AppUpdatesText.text_for(AppUpdatesText.fresh({"updates": {}}, {})), AppUpdatesText.text_for(AppUpdatesText.fresh({}, {}))], ["", ""])
	var two := {"dolphin": one, "azahar": {"name": "Azahar", "latest": "2124"},
		"ppsspp": {"name": "PPSSPP", "latest": "v1.19"}}
	check("app updates: two fresh (one announced): both named, in order",
		AppUpdatesText.text_for(AppUpdatesText.fresh({"updates": two}, {"ppsspp": "v1.19"})),
		"Updates available for Azahar and Dolphin")
	check("app updates: three: all named, in order",
		AppUpdatesText.text_for(AppUpdatesText.fresh({"updates": two}, {})),
		"Updates available for Azahar, Dolphin and PPSSPP")
	check("app updates: four or more: the first three and how many more",
		[AppUpdatesText.names_text(["A", "B", "C", "D"]), AppUpdatesText.names_text(["A", "B", "C", "D", "E", "F"])],
		["A, B, C and 1 more", "A, B, C and 3 more"])
	var inst := {"tested": "v1", "follows_latest": true, "installed": "v1", "previous": null, "size": 50 * 1048576}
	check("app updates: the page's feed answer before a Check",
		[EmuState.feed_check(inst.merged({"newest": "v3"}, true)), EmuState.feed_check(inst.merged({"newest": null}, true)),
			EmuState.feed_check(inst)], [{"latest": "v3", "error": null}, {}, {}])
	var r := EmuState.rows("x", inst.merged({"newest": "v3"}, true), EmuState.feed_check(inst.merged({"newest": "v3"}, true)))
	check("app updates: a feed answer newer than installed: Update", [r.main.button, r.main.args], ["Update", ["install", "x"]])
	# Apps > Updates (apps_page.gd): each app by name, from the version it is on to the one it goes to.
	check("Apps > Updates: the apps by name", AppUpdatesText.ids_by_name(two), ["azahar", "dolphin", "ppsspp"])
	check("Apps > Updates: an app's row says from and to",
		[AppUpdatesText.change_text(one), AppUpdatesText.change_text({"installed": "nightly-abc123", "latest": "nightly-def456"})],
		["From 2509 to 2512", "From Nightly abc123 to Nightly def456"])
	check("Apps > Updates: the Check row after a check",
		[AppUpdatesText.check_text("fresh", 0, "15:02"), AppUpdatesText.check_text("fresh", 1, "15:02"),
			AppUpdatesText.check_text("fresh", 3, "15:02"), AppUpdatesText.check_text("failed", 0, "15:02")],
		["Every app is up to date. Checked at 15:02.", "1 update found. Checked at 15:02.",
			"3 updates found. Checked at 15:02.", "Could not check for updates at 15:02."])
	check("Apps > Updates: the server not reached: its kept answer, or none",
		[AppUpdatesText.check_text("cached", 2, "15:02"), AppUpdatesText.check_text(null, 0, "15:02"), AppUpdatesText.check_text(null, 1, "15:02")],
		["2 updates found. The update server could not be reached at 15:02: this is its last answer.",
			"The update server could not be reached at 15:02: check the network connection.",
			"1 update found. The update server could not be reached at 15:02."])
	check("Apps > Updates > Update all: how many it updated",
		[AppUpdatesText.update_all_text(1, 1), AppUpdatesText.update_all_text(3, 3), AppUpdatesText.update_all_text(2, 3)],
		["1 app updated", "3 apps updated", "2 of 3 apps updated"])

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
	var plain := {"tested": "1.22", "follows_latest": true, "installed": "1.22", "previous": null, "size": mb}
	check("state: an install that changed nothing", EmuState.unchanged(plain, plain.duplicate(true)), true)
	check("state: ... a new build is a change", EmuState.unchanged(plain, plain.merged({"installed": "1.23"}, true)), false)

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
	# An option for some systems (an N64-only resolution): offered to games of those only.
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


## The Steam games, without Valve's client (library_steam.gd, steam_apps.gd): `store steam games` or,
## signed out, steam-library's installed ones (tests/test-steam-library.sh); here their JSON, an install's
## state, launching, art and rescans.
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
		games, [{"appid": 1145360, "name": "Hades", "installed": true, "dir": "/x/Hades", "art": {}}, {"appid": 413150, "name": "Stardew Valley", "installed": false, "dir": "", "art": {}}])
	var with_art := SteamApps.parse_library('{"games": [{"appid": 3527290, "name": "PEAK", "installed": false, "dir": "", "art": {"portrait": "https://cdn/3527290/480bd8/library_600x900.jpg", "header": "", "hero": "file:///etc/passwd", "logo": 5, "other": "https://x"}}]}')
	check("steam library: steamcli's art kept, its https URLs only, by layout",
		with_art[0]["art"], {"portrait": "https://cdn/3527290/480bd8/library_600x900.jpg"})
	var meta := {"art": with_art[0]["art"]}
	check("steam art: the URL a card's metadata has for a layout; none for the others, a bad layout, or no art",
		[SteamApps.art_url(meta, 0), SteamApps.art_url(meta, 3), SteamApps.art_url(meta, 9), SteamApps.art_url({}, 0)],
		["https://cdn/3527290/480bd8/library_600x900.jpg", "", "", ""])
	# Same-named games were one card, the others never shown (a fake 1,600-game account, 2026-12-24).
	var names := func(list: Array) -> Array: return SteamApps.parse_library(JSON.stringify({"games": list})).map(func(g): return g["name"])
	check("steam library: same-named games (case ignored): the lowest app id keeps the name, the others get theirs in it",
		names.call([{"appid": 3970, "name": "Prey"}, {"appid": 480490, "name": "PREY"}, {"appid": 5, "name": "Braid"}, {"appid": 700000, "name": "Prey"}]),
		["Prey", "PREY (480490)", "Braid", "Prey (700000)"])
	check("steam library: the names stay when the other copy is listed first (installed)",
		names.call([{"appid": 480490, "name": "Prey", "installed": true}, {"appid": 3970, "name": "Prey"}]), ["Prey (480490)", "Prey"])
	check("steam library: anything that is not its JSON is no games",
		[SteamApps.parse_library(""), SteamApps.parse_library("[1]"), SteamApps.parse_library('{"games": 3}')], [[], [], []])
	write(sd + "/steamapps/appmanifest_268910.acf", acf("268910", "Cuphead", 1026, "Cuphead", '\t"BytesToDownload"\t\t"4000"\n\t"BytesDownloaded"\t\t"1000"\n'))
	check("steam install: progress from the manifest, in any library folder (a nested section's flags are not the app's)",
		SteamApps.app_state(root, 268910), {"flags": 1026, "done": 1000, "total": 4000, "to_stage": 0})
	check("steam install: no manifest yet, no state", SteamApps.app_state(root, 413150), {})
	check("steam install: done once fully installed with nothing still going",
		[SteamApps.install_complete(4), SteamApps.install_complete(6), SteamApps.install_complete(1026), SteamApps.install_complete(4 | 0x100000), SteamApps.install_complete(0)],
		[true, false, false, false, false])
	check("steam: launched by retroforge-steam-direct launch, with the rungameid OGUI takes the app id from",
		SteamApps.launch_args(1145360),
		PackedStringArray(["launch", "steam://rungameid/1145360"]))
	check("steam: the app a launch starts, from its rungameid: ours, a Steam shortcut's, the Steam plugin's; none otherwise",
		[SteamApps.appid_of(SteamApps.launch_args(1145360)), SteamApps.appid_of(PackedStringArray(["-silent", "steam://rungameid/413150"])),
		 SteamApps.appid_of(PackedStringArray(["steam://open/bigpicture"])), SteamApps.appid_of(PackedStringArray(["steam://rungameid/x"])), SteamApps.appid_of(PackedStringArray())],
		[1145360, 413150, 0, 0, 0])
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
	var webp := "RIFF0000WEBP"  # an image's first bytes (is_image), in plain text
	write(cdn + "/413150/library_600x900.jpg", webp + "card")
	var got := SteamApps.fetch_art(art, 413150, 0)
	check("steam art fetch: an owned game's card art from Valve's CDN, kept in the cache",
		[got, FileAccess.get_file_as_string(got)], [art + "/413150/library_600x900.jpg", webp + "card"])
	DirAccess.remove_absolute(cdn + "/413150/library_600x900.jpg")
	check("steam art fetch: kept art is not fetched again", SteamApps.fetch_art(art, 413150, 0), art + "/413150/library_600x900.jpg")
	check("steam art fetch: art the CDN does not have: none, and a mark", [SteamApps.fetch_art(art, 413150, 3), FileAccess.file_exists(art + "/413150/logo.png.missing")], ["", true])
	write(cdn + "/413150/logo.png", webp + "logo")
	check("steam art fetch: not asked again for a day", SteamApps.fetch_art(art, 413150, 3), "")
	check("steam art fetch: marked_missing: the layout's fixed name was answered missing",
		[SteamApps.marked_missing(art, 413150, 3), SteamApps.marked_missing(art, 413150, 0)], [true, false])
	# Only a not-found answer marks art missing for a day: a busy CDN (429, 5xx) or none is asked again.
	check("steam art fetch: gone: 403, 404, 410 (and the file:// seam's 37), not 429, 503 or no answer",
		[SteamApps.gone(22, "404"), SteamApps.gone(22, "410"), SteamApps.gone(22, "403"), SteamApps.gone(37, "000"),
		 SteamApps.gone(22, "429"), SteamApps.gone(22, "503"), SteamApps.gone(7, "000"), SteamApps.gone(28, "000")],
		[true, true, true, true, false, false, false, false])
	check("steam art fetch: no app id or no such layout: nothing asked", [SteamApps.fetch_art(art, 0, 0), SteamApps.fetch_art(art, 413150, 9)], ["", ""])
	# A game's own art URL (steamcli's): fetched from there, kept under a name with the URL's hash.
	write("$T/own/3527290/480bd8/library_600x900.jpg", webp + "own")
	write("$T/own/220900/portrait.png", webp + "old")
	var own := "file://$T/own/3527290/480bd8/library_600x900.jpg"
	var own_got := SteamApps.fetch_art(art, 3527290, 0, own)
	check("steam art fetch: from the game's own URL (a hashed folder), kept apart from the fixed name",
		[own_got, FileAccess.get_file_as_string(own_got), own_got == SteamApps.fetched_path(art, 3527290, 0)],
		[SteamApps.fetched_path(art, 3527290, 0, own), webp + "own", false])
	check("steam art fetch: kept per URL: the same URL from the cache, a new one (art Valve replaced) fetched anew",
		[SteamApps.fetch_art(art, 3527290, 0, own) == own_got,
		 FileAccess.get_file_as_string(SteamApps.fetch_art(art, 3527290, 0, "file://$T/own/220900/portrait.png"))],
		[true, webp + "old"])
	check("steam art fetch: the replaced URL's copy goes once the new one is kept (nothing reads it again)",
		FileAccess.file_exists(own_got), false)
	write(art + "/3527290/library_600x900.jpg", webp + "fixed")
	write("$T/own/3527290/new/library_600x900.jpg", webp + "new")
	var newest := SteamApps.fetch_art(art, 3527290, 0, "file://$T/own/3527290/new/library_600x900.jpg")
	check("steam art fetch: and the fixed name's copy too, and only that layout's",
		[DirAccess.get_files_at(art + "/3527290").has("library_600x900.jpg"), FileAccess.file_exists(newest)], [false, true])
	# A Wi-Fi sign-in page answering for the CDN was kept as art for good.
	write("$T/own/4000/portal.jpg", "<html>Sign in to the Wi-Fi</html>")
	check("steam art fetch: what is not an image is not kept, nor marked (asked again)",
		[SteamApps.fetch_art(art, 4000, 0, "file://$T/own/4000/portal.jpg"),
		 FileAccess.file_exists(SteamApps.fetched_path(art, 4000, 0, "file://$T/own/4000/portal.jpg")),
		 FileAccess.file_exists(SteamApps.fetched_path(art, 4000, 0, "file://$T/own/4000/portal.jpg") + ".missing")],
		["", false, false])
	# Every listed game's banner and logo fetched ahead (the background pass after a listing).
	write("$T/own/5000/hero.jpg", webp + "hero5000")
	write(cdn + "/5000/logo.png", webp + "logo5000")
	write(cdn + "/5001/library_hero.jpg", webp + "hero5001")
	write(cdn + "/1145360/library_hero.jpg", webp + "hero1145360")
	var listed := [{"appid": 5000, "art": {"hero": "file://$T/own/5000/hero.jpg"}}, {"appid": 5001}, {"appid": 1145360}]
	check("steam art prefetch: banners and logos fetched ahead: the game's own URL, else the CDN; the client's kept art and art the CDN lacks skipped",
		[SteamApps.prefetch_art(root, art, listed),
		 FileAccess.get_file_as_string(SteamApps.fetched_path(art, 5000, 2, "file://$T/own/5000/hero.jpg")),
		 FileAccess.get_file_as_string(art + "/5000/logo.png"), FileAccess.get_file_as_string(art + "/5001/library_hero.jpg"),
		 FileAccess.file_exists(art + "/5001/logo.png.missing"), FileAccess.file_exists(art + "/1145360/logo.png")],
		[4, webp + "hero5000", webp + "logo5000", webp + "hero5001", true, false])
	check("steam art prefetch: a second pass fetches nothing", SteamApps.prefetch_art(root, art, listed), 0)
	OS.set_environment("RETROFORGE_STEAM_ART_CDN", "http://127.0.0.1:9")
	check("steam art prefetch: unreachable: stops at the first game, nothing marked",
		[SteamApps.prefetch_art(root, art, [{"appid": 6000}, {"appid": 6001}]), FileAccess.file_exists(art + "/6000/library_hero.jpg.missing"),
		 DirAccess.dir_exists_absolute(art + "/6001")], [0, false, false])
	OS.set_environment("RETROFORGE_STEAM_ART_CDN", "file://" + cdn)
	check("steam art: JPEG, PNG and WebP are images, text is not",
		[SteamApps.is_image(own_got if FileAccess.file_exists(own_got) else newest), SteamApps.is_image("$T/own/4000/portal.jpg")],
		[true, false])
	check("steam art fetch: a URL with nothing there: none, marked for that URL only",
		[SteamApps.fetch_art(art, 3527290, 3, "file://$T/own/3527290/no/logo.png"),
		 FileAccess.file_exists(SteamApps.fetched_path(art, 3527290, 3, "file://$T/own/3527290/no/logo.png") + ".missing"),
		 FileAccess.file_exists(SteamApps.fetched_path(art, 3527290, 3) + ".missing")],
		["", true, false])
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
	check("chiaki rescan: RetroArch's folder is ~/emulators/retroarch",
		ChiakiWatch.default_dir("retroarch"), OS.get_environment("HOME").path_join("emulators/retroarch"))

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
	write(roms + "/gamecube/G.iso", "g")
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
	check("calibration order: the running rate first, then the rest highest first", PanelClient.calibration_order([60, 90, 120], [60, 90, 120], 90), [90, 120, 60])
	check("calibration order: only rates with a knob, and gamescope's", PanelClient.calibration_order([60, 120], [60, 90, 120, 144], 90), [120, 60])
	check("calibration order: no rates from gamescope calibrates what runs", PanelClient.calibration_order([60, 120], [], 0), [0])
	check("calibration order: no knob among gamescope's rates still asks paneld", PanelClient.calibration_order([60, 120], [90], 90), [0])
	check("results lines", PanelClient.format_results([{"rate": 120, "startHz": 118.35, "endHz": 120.08}, {"error": "no stable value"}]), "120 Hz calibrated: 118.35 → 120.08 Hz\nCalibration failed: no stable value")
	check("toast: the rates calibrated", PanelClient.toast_text([{"rate": 120}, {"rate": 60}]), "Display calibrated: 120 Hz, 60 Hz")
	check("toast: the first failure", PanelClient.toast_text([{"rate": 120}, {"error": "no stable value"}]), "Display calibration failed: no stable value")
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
## or a trigger pressed all the way; then back to rest, unless hold is set.
func move(w: GamepadWizard, item: String, hold := false) -> void:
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
	if not hold:
		rows.append(REST)
	for r in rows:
		raw(r)
		w._process(0.016)

## Every part in turn, each let go: that moves on, and after the last it previews.
func sweep(w: GamepadWizard) -> void:
	for item in ["left", "right", "left_trigger", "right_trigger"]:
		move(w, item)

func let_go(w: GamepadWizard) -> void:
	raw(REST)
	w._process(0.016)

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
	move(w, "left", true)
	check("a full rotation completes the left stick, once chimed; still held, it stays", [w._item, w._covered["left"].count(1), w.item_done("left"), w.done_sounds, w._text.text], [0, GamepadWizard.SECTORS, true, 1, "Left stick done. Let go for the right stick."])
	move(w, "left", true)
	check("the chime plays once per part", w.done_sounds, 1)
	let_go(w)
	check("letting go of it moves on to the right stick", [w._item, w._title.text.contains("Right stick (2/4)")], [1, true])
	w.accept()
	check("A on an unfinished right stick: refused", [w._item, w._status.text.contains("right stick")], [1, true])
	let_go(w)
	check("an unfinished part let go stays", w._item, 1)
	move(w, "right", true)
	w.accept()
	check("A on a done part still held moves on early", w._item, 2)
	let_go(w)
	check("letting go of it then leaves the next part alone", [w._item, w.done_sounds], [2, 2])
	move(w, "left_trigger", true)
	check("the left trigger done, still held", [w._item, w.item_done("left_trigger"), w.done_sounds], [2, true, 3])
	let_go(w)
	check("let go: the right trigger", [w._item, c.calls.size()], [3, 0])
	w.accept()
	check("A on an unpressed right trigger: refused, nothing written", [w._item, c.calls.size()], [3, 0])
	move(w, "right_trigger")
	check("every part chimed", w.done_sounds, 4)
	check("letting go of the last part previews the candidate", c.calls[0][0], "Preview")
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
	c.replied.emit("Preview", {"error": "left_x rejected the write"})
	check("a failed preview goes back to the range step with the reason", [w.step, w._status.text.contains("rejected")], [GamepadWizard.Step.RANGE, true])
	var n_calls := c.calls.size()
	let_go(w)
	let_go(w)
	check("a failed preview is not written again by itself", [c.calls.size(), w.step], [n_calls, GamepadWizard.Step.RANGE])
	w.accept()
	c.replied.emit("Preview", {"applied": {}})
	w.accept()
	check("A on the test saves the same candidate", [c.calls[-1][0], c.calls[-1][1]["axes"]["left_x"]], ["Save", [742, 2085, 3360, 64]])
	c.replied.emit("Save", {"saved": {}})
	check("a saved reply finishes", [done, w.active, w.visible], [[true], false, false])

	c.calls.clear()
	w.start(pad())
	check("the texts name A and B", [w._text.text.ends_with("then press A."), w._hint.text], [true, "A Start · B Cancel"])
	w.cancel()
	w.swap_letters = true
	w.start(pad())
	check("letters swapped: B starts, A cancels", [w._text.text.ends_with("then press B."), w._hint.text], [true, "B Start · A Cancel"])
	to_range(w)
	check("letters swapped: the range step", [w._text.text.ends_with("then let go."), w._hint.text], [true, "B Next · A Cancel"])
	sweep(w)
	c.replied.emit("Preview", {"applied": {}})
	check("letters swapped: the test step", w._hint.text, "B Save · X Retry · A Cancel")
	w._input(released("ogui_north"))
	check("X's action does not retry", w.step, GamepadWizard.Step.TEST)
	w._input(released("ogui_west"))
	check("Y's action retries", w.step, GamepadWizard.Step.CENTER)
	w.cancel()
	w.swap_letters = false
	done.assign([true])
	c.calls.clear()

	w.start(pad())
	w._input(released("ui_left"))
	check("a stick direction is swallowed", [w.active, w.step], [true, GamepadWizard.Step.CENTER])
	w._input(released("ogui_east"))
	check("B before anything was written: cancelled, nothing reverted", [done, c.calls], [[true, false], []])

	w.start(pad())
	to_range(w)
	sweep(w)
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
    cp -R "$SRC"/* "$RETROFORGE_OGUI_PROJECT/plugins/retroforge/"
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
    cp -R "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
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
	check("pairing: off says there is no password and who to log in as",
		["no password" in pairing.description, "log in as player" in pairing.description], [true, true])
	press(pairing)
	await wait(0.5)
	check("pairing: on starts the unit", FileAccess.file_exists(D.path_join("pairing")), true)
	check("pairing: on says where to send the key", [pairing.button_pressed, ":32000/register\n" in pairing.description], [true, true])
	check("pairing: on says how to log in", "ssh player@" in pairing.description, true)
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
	await test_overdrive(DisplaySettings)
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

# LCD overdrive: offered only where the board's profile sets a strength (the RG DDS); gamescope starts
# with it off, so a switch turned on is turned on again at every start of the shell.
func test_overdrive(DisplaySettings) -> void:
	OS.set_environment("RETROFORGE_PANEL_OLED", "0")
	OS.set_environment("RETROFORGE_SECONDARY_PANEL_OLED", "0")
	var menu: Node = root.get_node("DisplaySettings")
	await process_frame
	var had := gamescopectl_calls().size()
	for strength in ["", "0"]:
		OS.set_environment("RETROFORGE_PANEL_OVERDRIVE", strength)
		var other = DisplaySettings.new()
		other.tree = self
		other.attach()
		check("overdrive: no switch on another board (strength '%s')" % strength, menu.find_child("RetroForgeOverdrive", true, false), null)
		other.apply_overdrive(false)
		other.detach()
		await process_frame
	check("overdrive: and gamescope is not called there", gamescopectl_calls().size(), had)
	OS.set_environment("RETROFORGE_PANEL_OVERDRIVE", "0.8")
	var d = DisplaySettings.new()
	d.tree = self
	d.attach()
	var toggle: Node = menu.find_child("RetroForgeOverdrive", true, false)
	check("overdrive: on the RG DDS, off by default, under Reduced UI resolution", [toggle != null, toggle.button_pressed if toggle else null, toggle.get_index() if toggle else -1], [true, false, menu.find_child("RetroForgeReducedUI", true, false).get_index() + 1])
	DisplaySettings.new().apply_all(self)
	check("overdrive: gamescope is left as it started", gamescopectl_calls().slice(had).filter(func(c): return "overdrive" in c), [])
	had = gamescopectl_calls().size()
	OS.set_environment("RETROFORGE_SECONDARY_PANEL_OVERDRIVE", "0.5")
	var both := ["drm_overdrive 0.8", "drm_overdrive_secondary 0.5"]
	toggle.button_pressed = true
	toggle.toggled.emit(true)
	check("overdrive: on is applied at the profile's strength on both panels, and stored", [gamescopectl_calls().slice(had), d.overdrive_enabled()], [both, true])
	DisplaySettings.new().apply_all(self)
	check("overdrive: stored on is turned on again at the shell's start", gamescopectl_calls().slice(had + 2), both)
	toggle.button_pressed = false
	toggle.toggled.emit(false)
	check("overdrive: off again", [gamescopectl_calls().slice(had + 4), d.overdrive_enabled()], [["drm_overdrive 0", "drm_overdrive_secondary 0"], false])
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
    # Brightness and refresh rate per screen (screen_controls.gd) in OGUI's own quick settings and
    # Settings > Display scenes, against a fake brightnessctl and a fake gamescopectl that keep the
    # levels and rates: on a dual-screen board each slider and each list changes its own screen only;
    # with one screen OGUI's slider stays as it was and one list is added; a panel with one rate gets
    # no list; a rate the display refuses is not kept.
    CASE="screens"
    mkdir -p "$T/screens/bin" "$T/screens/home"
    cat >"$T/screens/bin/brightnessctl" <<'SH'
#!/bin/bash
# $FAKE_DIR/bl/<name> holds a percentage.
dev=""; op=""
while [ $# -gt 0 ]; do case "$1" in --device) dev=$2; shift ;; --class) shift ;; --machine) ;; --list) op=list ;; info) op=info ;; set) op=set; v=${2%%%}; shift ;; esac; shift; done
cd "$FAKE_DIR/bl" || exit 1
show() { echo "$1,backlight,$(cat "$1"),$(cat "$1")%,100"; }
case "$op" in
  list) for f in *; do show "$f"; done ;;
  info) show "${dev:-$(ls | head -1)}" ;;
  set) echo "$dev $v" >>"$FAKE_DIR/bl-sets"; echo "${v%.*}" >"$dev" ;;
esac
SH
    cat >"$T/screens/bin/gamescopectl" <<'SH'
#!/bin/bash
# $FAKE_DIR/rates.<screen> holds "connector|rates|current". 90 Hz is refused.
D=$FAKE_DIR
[ "$1" = refresh_rates ] || echo "$*" >>"$D/gs-calls"
set_rate() { [ "$2" = 90 ] && return; IFS='|' read -r c r _ <"$D/rates.$1"; echo "$c|$r|$2" >"$D/rates.$1"; }
case "$1" in
  refresh_rate) set_rate main "$2" ;;
  refresh_rate_secondary) set_rate secondary "$2" ;;
  refresh_rates)
    echo "gamescopectl version 3.17.0" >&2
    for s in main secondary; do
      [ -e "$D/rates.$s" ] && IFS='|' read -r c r n <"$D/rates.$s" && echo "$s: connector=$c rates=$r current=$n" >&2
    done ;;
esac
exit 0
SH
    chmod +x "$T/screens/bin/brightnessctl" "$T/screens/bin/gamescopectl"
    cat >"$OGUI_PROJECT/retroforge_screens_test.gd" <<'GD'
extends SceneTree

const P := "res://plugins/retroforge/"
var failed := 0
var D := OS.get_environment("FAKE_DIR")
## quick_bar_menu.tscn's panel is at least 300 px wide, less its margins (20) and a card's (16).
const CARD_WIDTH := 300 - 2 * 20 - 2 * 16
var conf := OS.get_environment("HOME").path_join(".config/retroforge/display.conf")

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   screens -- ", what)
	else:
		failed += 1
		print("  FAIL screens -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func put(file: String, text: String) -> void:
	FileAccess.open(D.path_join(file), FileAccess.WRITE).store_string(text + "\n")

func lines(file: String) -> Array:
	if not FileAccess.file_exists(D.path_join(file)):
		return []
	return Array(FileAccess.get_file_as_string(D.path_join(file)).split("\n", false))

func levels() -> Array:
	return ["ae94000.dsi.0", "ae96000.dsi.0"].map(func(n): return lines("bl/" + n)[0].to_int())

func items(list: Node) -> Array:
	return range(list.option_button.item_count).map(func(i): return list.option_button.get_item_text(i))

func shown(list: Node) -> String:
	return list.option_button.get_item_text(list.selected)

## The visible rows with their titles, in order.
func rows(box: Node) -> Array:
	var out := []
	for c in box.get_children():
		if c is Control and c.visible and "label" in c and c.label:
			out.append(c.label.text)
	return out

func menus(rates_main: String, rates_secondary: String) -> Array:
	put("rates.main", rates_main)
	DirAccess.remove_absolute(D.path_join("rates.secondary"))
	if rates_secondary != "":
		put("rates.secondary", rates_secondary)
	for f in ["gs-calls", "bl-sets"]:
		DirAccess.remove_absolute(D.path_join(f))
	DirAccess.remove_absolute(conf)
	var quick: Node = load("res://core/ui/common/quick_bar/quick_settings_menu.tscn").instantiate()
	var page: Node = load("res://core/ui/common/settings/display_settings_menu.tscn").instantiate()
	root.add_child(quick)
	root.add_child(page)
	await process_frame
	var s = load(P + "screen_controls.gd").new().setup(self)
	check("the rows are added", s.attach(), true)
	await s.rates_changed
	await process_frame
	return [quick, page, s]

func close(m: Array) -> void:
	m[2].detach()
	m[0].free()
	m[1].free()
	await process_frame

func run() -> void:
	DirAccess.make_dir_recursive_absolute(conf.get_base_dir())
	await test_dual()
	await test_one_rate_below()
	await test_single()
	quit(failed)

func test_dual() -> void:
	# The Thor: the top panel's backlight is the later one by name.
	OS.set_environment("RETROFORGE_SECONDARY_CONNECTOR", "DSI-2")
	OS.set_environment("RETROFORGE_HW_BACKLIGHT", "ae96000.dsi.0")
	put("bl/ae94000.dsi.0", "30")
	put("bl/ae96000.dsi.0", "80")
	var m := await menus("DSI-1|60,120|120", "DSI-2|60,120|60")
	var box: Node = m[0].get_node("QuickVBoxContainer")
	check("dual: a brightness and a refresh rate per screen", rows(box),
		["Volume", "Top brightness", "Bottom brightness", "Top refresh rate", "Bottom refresh rate"])
	var top: Node = box.get_node("BrightnessSlider")
	var bottom: Node = box.get_node("RetroForgeBottomBrightness")
	check("dual: each slider shows its own panel's level", [top.value, bottom.value, top.step, bottom.step], [80.0, 30.0, 5.0, 5.0])
	check("dual: building the rows sets nothing", [lines("bl-sets"), lines("gs-calls")], [[], []])
	top.slider.value = 55
	check("dual: the top slider sets the top panel only", levels(), [30, 55])
	bottom.slider.value = 10
	check("dual: the bottom slider sets the bottom panel only", levels(), [10, 55])
	check("dual: the menu is as tall as its rows", m[0].custom_minimum_size.y, box.get_combined_minimum_size().y)
	top.slider.value = 100
	bottom.slider.value = 100
	var width: float = box.get_combined_minimum_size().x
	check("dual: no row is wider than the quick bar's card, which would cut them all (%d px)" % width, width <= CARD_WIDTH, true)
	var main_list: Node = box.get_node("RetroForgeMainRate")
	var second_list: Node = box.get_node("RetroForgeSecondaryRate")
	check("dual: the lists have the panels' rates, at the current ones",
		[items(main_list), shown(main_list), items(second_list), shown(second_list)], [["60 Hz", "120 Hz"], "120 Hz", ["60 Hz", "120 Hz"], "60 Hz"])
	second_list.item_selected.emit(1)
	check("dual: the bottom's rate is set alone, and stored",
		[lines("gs-calls"), FileAccess.get_file_as_string(conf)], [["refresh_rate_secondary 120"], "SECONDARY_REFRESH_RATE=120\n"])
	var page: Node = m[1].get_node("MarginContainer/VBoxContainer")
	check("dual: they are named by screen there", [page.get_node("RetroForgeMainRate").title, page.get_node("RetroForgeSecondaryRate").title],
		["Top screen refresh rate", "Bottom screen refresh rate"])
	check("dual: Settings > Display has both lists, above Effects, showing the same",
		[shown(page.get_node("RetroForgeMainRate")), shown(page.get_node("RetroForgeSecondaryRate")),
		page.get_node("RetroForgeSecondaryRate").get_index() + 1], ["120 Hz", "120 Hz", page.get_node("OverlayLabel").get_index()])
	page.get_node("RetroForgeMainRate").item_selected.emit(0)
	check("dual: the top's rate from Settings, the bottom's line kept; quick settings follows",
		[lines("gs-calls").back(), FileAccess.get_file_as_string(conf), shown(main_list), shown(second_list)],
		["refresh_rate 60", "SECONDARY_REFRESH_RATE=120\nREFRESH_RATE=60\n", "60 Hz", "120 Hz"])
	# Enter in the open list: Godot's popup and OGUI's Dropdown each report the pick, Dropdown with no
	# item (-1) as the popup has closed by then. It counted as the last rate (Pocket Max, 2026-12-22).
	root.gui_embed_subwindows = true  # so the root window passes the key on to the popup
	var popup: PopupMenu = second_list.option_button.get_popup()
	second_list.option_button.show_popup()
	await process_frame
	popup.set_focused_item(0)
	var enter := InputEventKey.new()
	enter.keycode = KEY_ENTER
	enter.physical_keycode = KEY_ENTER
	enter.pressed = true
	var reported := []
	second_list.item_selected.connect(func(i: int) -> void: reported.append(i))
	root.push_input(enter)
	check("dual: Enter in the open list is reported twice, the second time without an item", reported, [0, -1])
	check("dual: Enter picks the rate it is on, once, and the list shows it",
		[lines("gs-calls").slice(2), shown(second_list) if second_list.selected >= 0 else "", popup.visible],
		[["refresh_rate_secondary 60"], "60 Hz", false])
	# Down from the volume reaches every row.
	var walk := []
	var at: Control = box.get_node("VolumeSlider")
	for i in 8:
		walk.append(str(at.name))
		var next := at.find_valid_focus_neighbor(SIDE_BOTTOM)
		if next == null or str(next.name) in walk:
			break
		at = next
	check("dual: Down walks every row", walk,
		["VolumeSlider", "BrightnessSlider", "RetroForgeBottomBrightness", "RetroForgeMainRate", "RetroForgeSecondaryRate"])
	await close(m)

# The Thor's bottom panel has 60 Hz only.
func test_one_rate_below() -> void:
	var m := await menus("DSI-1|60,90,120|120", "DSI-2|60|60")
	var box: Node = m[0].get_node("QuickVBoxContainer")
	check("a bottom panel with one rate has no list", rows(box),
		["Volume", "Top brightness", "Bottom brightness", "Top refresh rate"])
	var list: Node = box.get_node("RetroForgeMainRate")
	list.item_selected.emit(1)
	check("a rate the display refuses is not stored, and the list goes back",
		[lines("gs-calls"), FileAccess.file_exists(conf), shown(list)], [["refresh_rate 90"], false, "120 Hz"])
	await close(m)

func test_single() -> void:
	OS.set_environment("RETROFORGE_SECONDARY_CONNECTOR", "")
	DirAccess.remove_absolute(D.path_join("bl/ae96000.dsi.0"))
	var m := await menus("DSI-1|60,120|120", "")
	var box: Node = m[0].get_node("QuickVBoxContainer")
	check("single: one brightness, one refresh rate", rows(box), ["Volume", "Brightness", "Refresh rate"])
	box.get_node("BrightnessSlider").slider.value = 45
	check("single: OGUI's slider works as before", lines("bl/ae94000.dsi.0"), ["45"])
	# The measured rate goes under the list instead of a second "Refresh rate" row.
	var settings := load("res://core/global/settings_manager.tres") as SettingsManager
	settings.set_value("retroforge", "panel_status", {"measuredHz": 118.35, "nominalHz": 120.0})
	var panel = load(P + "panel_settings.gd").new().setup(self)
	panel.screens = m[2]
	panel.attach()
	var page: Node = m[1].get_node("MarginContainer/VBoxContainer")
	var rate: Node = page.get_node("RetroForgeMainRate")
	check("single: the measured rate is under the list, with no row of its own",
		[rate.description, page.get_node("RetroForgeRefreshRate").visible], ["Measured: 118.35 Hz · nominal 120 (-1.65)", false])
	rate.item_selected.emit(0)
	check("single: another rate picked, the measurement of the old one is not shown for it", [shown(rate), rate.description], ["60 Hz", "Measuring…"])
	panel._on_status({"measuredHz": 60.25, "nominalHz": null})
	check("single: until the new rate is measured", rate.description, "Measured: 60.25 Hz")
	panel.detach()
	await close(m)
	m = await menus("DSI-1|60|60", "")
	box = m[0].get_node("QuickVBoxContainer")
	check("single, one rate: quick settings as OGUI has them", rows(box), ["Volume", "Brightness"])
	panel = load(P + "panel_settings.gd").new().setup(self)
	panel.screens = m[2]
	panel.attach()
	panel._on_status({"measuredHz": 60.02, "nominalHz": null})
	check("single, one rate: the measured rate keeps its row", m[1].get_node("MarginContainer/VBoxContainer/RetroForgeRefreshRate").visible, true)
	panel.detach()
	await close(m)
GD
    mkdir -p "$T/screens/d/bl"; echo 50 >"$T/screens/d/bl/ae94000.dsi.0"
    out="$(cd "$OGUI_PROJECT" && FAKE_DIR="$T/screens/d" HOME="$T/screens/home" PATH="$T/screens/bin:$PATH" timeout 120 "$GODOT" --headless --path . --script res://retroforge_screens_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_screens_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if { [ "$rc" -ne 0 ] || [ "$n_ok" -eq 0 ]; } && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile: $(printf '%s\n' "$out" | grep 'SCRIPT ERROR' | head -3)"
    fi

    # ===============================================================================================
    # Settings > Audio > Menu sounds (menu_sounds.gd) in OGUI's own audio page: OGUI patch 0120's bus is
    # there and muted while it is off, whatever sounds in the menus plays on it, and nothing else does.
    CASE="menu-sounds"
    cat >"$OGUI_PROJECT/retroforge_menu_sounds_test.gd" <<'GD'
extends SceneTree

const P := "res://plugins/retroforge/"
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   menu-sounds -- ", what)
	else:
		failed += 1
		print("  FAIL menu-sounds -- ", what, ": got ", got, ", want ", want)

func _init() -> void:
	run.call_deferred()

func muted() -> bool:
	return AudioServer.is_bus_mute(AudioServer.get_bus_index(&"Interface"))

func run() -> void:
	var settings := load("res://core/global/settings_manager.tres") as SettingsManager
	var menu: Node = load("res://core/ui/common/settings/audio_settings_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	# In the project's default layout, not only added by the plugin: the export stores a player's bus as
	# get_bus() returns it, "Master" for a bus the editor does not know, and the pck lost them all.
	check("the project's bus layout has the bus before the plugin runs", AudioServer.get_bus_index(&"Interface"), 1)
	var music = load(P + "background_music.gd").new().setup(self)
	music.attach()
	var sounds = load(P + "menu_sounds.gd").new().setup(self)
	check("the row is added", sounds.attach(), true)
	var box := menu.get_node("VBoxContainer")
	var row: Node = box.get_node("RetroForgeMenuSounds")
	check("right under the output device, above Background music",
		[row.get_index() - box.get_node("OutputDevice").get_index(), row.get_index() < box.get_node("RetroForgeBackgroundMusic").get_index()], [1, true])
	check("on by default: the bus is there and not muted", [row.button_pressed, AudioServer.get_bus_index(&"Interface") > 0, muted()], [true, true, false])
	var elsewhere := []
	for scene in ["ui/components/button", "ui/components/card_button", "ui/components/card_icon_button",
			"ui/components/card_input_icon_button", "ui/components/poster", "systems/effects/play_audio_effect"]:
		var node: Node = load("res://core/%s.tscn" % scene).instantiate()
		if node.get_node("AudioStreamPlayer").bus != &"Interface":
			elsewhere.append(scene)
		node.free()
	check("every menu sound plays on it", elsewhere, [])
	check("the music does not", music._player.bus, &"Master")
	row.toggled.emit(false)
	check("off: muted and stored; Master is not", [muted(), settings.get_value("retroforge", "menu_sounds"), AudioServer.is_bus_mute(0)], [true, false, false])
	var again = load(P + "menu_sounds.gd").new().setup(self)
	check("a restart keeps it off, on the same bus", [again.enabled(), muted(), AudioServer.bus_count], [false, true, 2])
	row.toggled.emit(true)
	check("on again: heard again", muted(), false)
	row.toggled.emit(false)
	sounds.detach()
	check("the plugin unloaded: the sounds are back", muted(), false)
	music.detach()
	quit(1 if failed else 0)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$T/menu-sounds-home" timeout 120 "$GODOT" --headless --path . --script res://retroforge_menu_sounds_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_menu_sounds_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if { [ "$rc" -ne 0 ] || [ "$n_ok" -eq 0 ]; } && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi

    CASE="hotkeys-ui"
    # Help's part, an emulator's page, the hint as a game starts, and Game settings > Emulator's way to that
    # page and back to the same game (OGUI's Game settings forgets its game when it closes).
    cat >"$OGUI_PROJECT/retroforge_hotkeys_test.gd" <<'GD'
extends SceneTree

const P := "res://plugins/retroforge/"
var failed := 0

class Roms extends RefCounted:
	func emulator_of(item) -> String:
		return {"n64": "arqn64", "ports": "portmaster"}.get(item.metadata["system"], "")
	func emulator_fast_cores(_item) -> bool:
		return false
	func get_cpus(_item) -> String:
		return ""

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   hotkeys-ui -- ", what)
	else:
		failed += 1
		print("  FAIL hotkeys-ui -- ", what, ": got ", got, ", want ", want)

func _init() -> void:
	run.call_deferred()

func frames(n := 5) -> void:
	for i in n:
		await process_frame

func rom(title: String, system: String) -> LibraryItem:
	var launch := LibraryLaunchItem.new()
	launch.name = title
	launch._provider_id = "retroforge-roms"
	launch.metadata = {"system": system, "rom": "/r/%s/%s.z64" % [system, title]}
	var item := LibraryItem.new_from_launch_item(launch)
	item.name = title
	item.launch_items = [launch] as Array[LibraryLaunchItem]
	return item

func run() -> void:
	var Rows = load(P + "hotkey_rows.gd")
	var help: Node = load("res://core/ui/card_ui/help/help_menu.tscn").instantiate()
	root.add_child(help)
	await frames()
	check("Help takes the part", Rows.add_to_help(self), true)
	await frames()
	var part: Node = help.find_child("RetroForgeEmulatorShortcuts", true, false)
	check("a title, five combos, a note", part.get_child_count(), 7)
	var blank := []
	for icon in part.find_children("*", "InputIcon", true, false):
		var label: Label = icon.get_parent().get_child(icon.get_index() + 1)
		if icon.textures.is_empty() != label.visible:
			blank.append(icon.path)
	check("every button shows as an icon or its name", blank, [])

	var menu_sm := load("res://assets/state/state_machines/menu_state_machine.tres") as StateMachine
	var gs_state := load("res://assets/state/states/game_settings.tres") as State
	var apps_state := State.new()
	apps_state.name = "retroforge_emulators"
	var screen = load(P + "apps_screen.gd").new()
	var with_catalog := GDScript.new()  # there is no retroforge-emu here to list them
	with_catalog.source_code = """extends "%sapps_page.gd"
func load_catalog() -> void:
	catalog = {"arqgba": {"name": "arqGBA", "installed": null}, "arqn64": {"name": "arqN64", "installed": null}}
""" % P
	with_catalog.reload()
	screen.setup(apps_state, with_catalog)
	root.add_child(screen)
	var menu: Node = load("res://core/ui/card_ui/launch/game_settings.tscn").instantiate()
	root.add_child(menu)
	await frames()
	var page = load(P + "game_settings_page.gd").new()
	check("Game settings takes the section", page.attach(menu, Roms.new(), screen), true)
	await frames()
	var game := rom("Wave Race 64", "n64")
	gs_state.data = {"item": game}
	menu_sm.push_state(gs_state)
	await frames()
	check("a ROM's section is Emulator", [page.button.visible, page.button.text], [true, "Emulator"])
	check("it leads to the emulator's page and names the menu's buttons",
		[page._apps.visible, page._apps.label.text, "Home + Select" in page._apps.description], [true, "Settings for all arqN64 games", true])
	page.button.text = page.TITLE_PC
	await frames()
	check("the longer PC name wraps, never wider than the list", page.button.get_combined_minimum_size().x < 200, true)
	page.button.text = page.TITLE_ROM
	page._apps.pressed.emit()
	await frames()
	check("the link opens Apps on that emulator", [menu_sm.current_state() == apps_state, screen.page.emulator_id, screen._list_focus.current_focus.get_meta("emulator")], [true, "arqn64", "arqn64"])
	check("Game settings let go of its game", gs_state.data.has("item"), false)
	menu_sm.pop_state()
	await frames(8)
	check("Back: the same game, in the Emulator section", [menu_sm.current_state() == gs_state, page._item == game.launch_items[0],
		menu.game_name_label.text, menu.section_label.text], [true, true, "Wave Race 64", "Emulator"])
	menu_sm.pop_state()
	await frames()
	check("closed: nothing kept for the next game", [gs_state.has_meta("item"), gs_state.has_meta("section"), page._return_item], [false, false, null])
	gs_state.data = {"item": rom("Celeste", "ports")}
	menu_sm.push_state(gs_state)
	await frames()
	check("a port: no menu buttons to name", "During a game" in page._apps.description, false)
	menu_sm.pop_state()
	await frames()

	# "Run with" (run_with.gd): a game or a system in RetroArch with a downloaded core
	var RunWith = load(P + "run_with.gd")
	var LaunchArgs = load(P + "launch_args.gd")
	RunWith.data_dir = OS.get_environment("RF_EMU_DATA")
	var home := OS.get_environment("HOME")
	var put := func(path: String, text: String):
		DirAccess.make_dir_recursive_absolute(home.path_join(path).get_base_dir())
		FileAccess.open(home.path_join(path), FileAccess.WRITE).store_string(text)
	var labels := func(items: Array): return items.map(func(i): return i["label"])
	const ROM_PATH := "/r/n64/Wave Race 64.z64"
	check("no core: nothing to choose", [RunWith.game_items("n64", ROM_PATH, "arqN64"), RunWith.system_items("n64", "arqN64")], [[], []])
	gs_state.data = {"item": game}
	menu_sm.push_state(gs_state)
	await frames()
	check("no core: no Run with row", page._run_with.visible, false)
	menu_sm.pop_state()
	await frames()
	put.call(".config/retroarch/info/parallel_n64_libretro.info", 'corename = "ParaLLEl N64"\ndatabase = "Nintendo - Nintendo 64"\n')
	put.call(".config/retroarch/info/mupen64plus_next_libretro.info", 'display_name = "x"\ncorename="Mupen64Plus-Next"\ndatabase   =  "Nintendo - Nintendo 64|Nintendo - Nintendo 64DD"\n')
	put.call(".config/retroarch/info/gambatte_libretro.info", 'corename = "Gambatte"\ndatabase = "Nintendo - Game Boy|Nintendo - Game Boy Color"\n')
	for core in ["mupen64plus_next", "gambatte", "noinfo"]:
		put.call(".config/retroarch/cores/%s_libretro.so" % core, "x")
	check("RetroArch not installed: its cores are not offered", RunWith.system_items("n64", "arqN64"), [])
	put.call("emulators/retroarch/current", "x")
	check("a system lists the downloaded cores that play it", labels.call(RunWith.system_items("n64", "arqN64")), ["arqN64 (default)", "RetroArch: Mupen64Plus-Next"])
	check("one core, both its systems", [RunWith.cores_for("gb").size(), RunWith.cores_for("gbc").size(), RunWith.cores_for("gba").size()], [1, 1, 0])
	check("Switch, PS3, Wii U, Xbox and Ports: never", ["switch", "ps3", "wiiu", "xbox", "ports"].filter(func(s): return not RunWith.cores_for(s).is_empty()), [])
	gs_state.data = {"item": game}
	menu_sm.push_state(gs_state)
	await frames()
	check("a game's Run with row comes first", [page._run_with.visible, page._focus_group.current_focus == page._run_with, page._run_with_values],
		[true, true, ["", "own", "retroarch:mupen64plus_next"]])
	page._run_with.item_selected.emit(2)
	await frames()
	check("choosing a core is saved for the game", LaunchArgs.game_value("n64", ROM_PATH, "RUN_WITH"), "retroarch:mupen64plus_next")
	check("only that game runs in RetroArch", [RunWith.emulator_of("n64", ROM_PATH, "arqn64"), RunWith.emulator_of("n64", "/r/n64/Other.z64", "arqn64")], ["retroarch", "arqn64"])
	page._run_with.item_selected.emit(0)
	await frames()
	check("System default takes it out again", LaunchArgs.game_value("n64", ROM_PATH, "RUN_WITH"), "")
	menu_sm.pop_state()
	await frames()

	var ra_rows := func() -> Array:
		screen.page.show_emulator("retroarch")
		await frames()
		return screen.page._rows.get_children().filter(func(n): return "title" in n and n.title == "Nintendo 64" and not n.is_queued_for_deletion())
	screen.page.catalog = {"retroarch": {"name": "RetroArch", "installed": "1", "pinned": "1"}}
	var row: Node = (await ra_rows.call())[0]
	row.item_selected.emit(1)
	check("RetroArch's page sets a system", RunWith.system_choice("n64"), "retroarch:mupen64plus_next")
	check("its games follow, and say so", [RunWith.emulator_of("n64", ROM_PATH, "arqn64"), labels.call(RunWith.game_items("n64", ROM_PATH, "arqN64"))],
		["retroarch", ["System default (RetroArch: Mupen64Plus-Next)", "arqN64", "RetroArch: Mupen64Plus-Next"]])
	RunWith.set_game_choice("n64", ROM_PATH, "own")
	check("a game can keep the system's own", RunWith.emulator_of("n64", ROM_PATH, "arqn64"), "arqn64")
	RunWith.set_game_choice("n64", ROM_PATH, "")
	# A game whose emulator is not installed: RetroArch is offered when a core there plays it
	RunWith.set_system_choice("n64", "")
	var hook = load(P + "library_roms.gd").LaunchFailure.new()
	var started := []
	hook.start = func(i): started.append(i.name)
	var dialog = load("res://core/ui/components/dialog.tscn").instantiate()
	root.add_child(dialog)
	await frames()
	var fail := func(words: String, accept: bool) -> Array:
		FileAccess.open(hook.status_path(), FileAccess.WRITE).store_string(words)
		hook.execute(game.launch_items[0])
		await frames()
		var shown := [dialog.text.split("\n")[1], dialog.cancel_visible]
		await create_timer(1.0).timeout
		dialog.choice_selected.emit(accept)
		dialog.closed.emit()
		await create_timer(1.0).timeout
		return shown
	check("emulator missing, a core there: asked", await fail.call("not-installed arqn64", false), ["Run this game in RetroArch (Mupen64Plus-Next) instead?", true])
	check("Cancel: nothing saved or started", [RunWith.game_choice("n64", ROM_PATH), started], ["", []])
	await fail.call("not-installed arqn64", true)
	check("Use RetroArch: saved for that game only, and started", [RunWith.game_choice("n64", ROM_PATH), RunWith.system_choice("n64"), started],
		["retroarch:mupen64plus_next", "", ["Wave Race 64"]])
	RunWith.set_game_choice("n64", ROM_PATH, "")
	check("RetroArch itself missing: told, not asked", await fail.call("not-installed retroarch", true), ["Download it from Apps in the main menu first.", false])
	put.call(".config/retroarch/cores/parallel_n64_libretro.so", "x")
	check("two cores: sent to Run with", await fail.call("not-installed arqn64", true),
		["RetroArch can run this game: choose a core under Run with, in the game's settings under Emulator.", false])
	DirAccess.remove_absolute(home.path_join(".config/retroarch/cores/parallel_n64_libretro.so"))
	DirAccess.remove_absolute(home.path_join(".config/retroarch/cores/mupen64plus_next_libretro.so"))
	check("no core: told to download the emulator", await fail.call("not-installed arqn64", true), ["Download it from Apps in the main menu first.", false])
	check("only the one start", [RunWith.game_choice("n64", ROM_PATH), started.size()], ["", 1])
	dialog.queue_free()
	RunWith.set_system_choice("n64", "retroarch:mupen64plus_next")
	check("a deleted core stays, as missing", labels.call(RunWith.system_items("n64", "arqN64")), ["arqN64 (default)", "RetroArch: Mupen64Plus-Next (missing)"])
	row.item_selected.emit(0)
	check("and the system's own emulator can be set again", [RunWith.system_choice("n64"), RunWith.system_items("n64", "arqN64")], ["", []])

	screen.page.load_catalog()
	screen.page.show_emulator("arqn64")
	await frames()
	var texts := []
	for label in screen.page._rows.find_children("*", "Label", true, false):
		texts.append(label.text)
	check("the emulator's page lists its buttons above its settings",
		[texts.has("Buttons in a game"), texts.has("Emulator menu"), texts.find("Buttons in a game") < texts.find("Settings"),
		texts.any(func(s): return s.begins_with("For every arqN64 game."))], [true, true, true, true])

	# Our button icons in every gamepad's icon set: one size, and each pad's own face buttons
	var icons := load("res://core/systems/input/input_icon_manager.tres") as InputIconManager
	var sets := ["XBox 360", "PS5", "Switch", "Steam Deck", "Ayaneo 2021"]
	var drawn := func(set_name: String, path: String): return icons.parse_path("joypad/" + path, set_name, InputIconManager.InputType.GAMEPAD)
	var stock := {}
	for s in sets:
		stock[s] = drawn.call(s, "a") + drawn.call(s, "guide")
	var ours = load(P + "button_icons.gd").new().setup()
	check("our icons go into the loaded sets, once", [ours.sync(), ours.sync()], [true, false])
	check("A is the bottom button's own mark on each", sets.map(func(s): return drawn.call(s, "a")[0] == ours.icon({"PS5": "cross", "Switch": "b"}.get(s, "a"))),
		[true, true, true, true, true])
	check("Guide is the house on all", sets.map(func(s): return drawn.call(s, "guide")[0] == ours.icon("home")), [true, true, true, true, true])
	check("a set with no quick bar button still has none", drawn.call("XBox 360", "quickaccess").is_empty(), true)
	var off_size := []
	for slot in ours.SLOTS + ["a", "b", "x", "y", "cross", "circle", "square", "triangle"]:
		var texture: Texture2D = ours.icon(ours.NAMES.get(slot, slot))
		var used := texture.get_image().get_used_rect() if texture else Rect2i()
		if not texture or texture.get_size() != Vector2(64, 64) or used.size[used.size.max_axis_index()] not in range(46, 51):
			off_size.append([slot, used])
	check("every icon is there, 64 x 64 with its shape 48 across", off_size, [])
	ours.detach()
	# The board's own menu buttons, only while its own pad is in use
	ours.detach()
	OS.set_environment("RETROFORGE_BUTTON_ICONS", "guide=dev_r quickaccess=home start=dev_st bogus=home select=nope")
	OS.set_environment("RETROFORGE_DEVICE_NAME", "Anbernic RG DDS")
	ours = load(P + "button_icons.gd").new().setup()
	var slots := ["guide", "quickaccess", "start", "select"]
	var shown := func(): return slots.map(func(slot): return drawn.call("XBox 360", slot))
	var last_pad: String = icons.last_input_device
	icons.last_input_device = "Anbernic RG DDS"
	ours.sync()
	check("the board's own pad: its buttons as printed", [shown.call(), load(P + "hotkeys.gd").hint("arqn64")],
		[[[ours.icon("dev_r")], [ours.icon("home")], [ours.icon("dev_st")], [ours.icon("select")]], "arqN64: R + Select opens the emulator's menu"])
	icons.last_input_device = "Xbox Wireless Controller"
	icons.refresh()
	await frames()
	check("another pad: the plain ones, and no quick bar button", [shown.call(), load(P + "hotkeys.gd").hint("arqn64")],
		[[[ours.icon("home")], [], [ours.icon("start")], [ours.icon("select")]], "arqN64: Home + Select opens the emulator's menu"])
	icons.last_input_device = "Anbernic RG DDS"
	icons.refresh()
	await frames()
	check("and back", drawn.call("XBox 360", "guide"), [ours.icon("dev_r")])
	ours.detach()
	check("unloaded: no quick bar button added", drawn.call("XBox 360", "quickaccess").is_empty(), true)
	icons.last_input_device = last_pad
	OS.unset_environment("RETROFORGE_BUTTON_ICONS")
	OS.unset_environment("RETROFORGE_DEVICE_NAME")
	check("unloaded: OGUI's icons again", sets.map(func(s): return drawn.call(s, "a") + drawn.call(s, "guide") == stock[s]), [true, true, true, true, true])

	var hint = load(P + "hotkey_hint.gd").new().setup(self, Roms.new())
	var settings := load("res://core/global/settings_manager.tres") as SettingsManager
	var launch: LibraryLaunchItem = game.launch_items[0]
	check("a game's hint", hint.text_for(launch), "arqN64: Home + Select opens the emulator's menu")
	check("none for a port", hint.text_for(rom("Celeste", "ports").launch_items[0]), "")
	check("none for an emulator's Open", hint.text_for(LibraryLaunchItem.new()), "")
	var sent := []
	var note_sent := func(n): sent.append(n.text)
	hint.notification_manager.notification_queued.connect(note_sent)
	var app := RunningApp.create(launch, {"DISPLAY": ":0"}, "true", [])
	hint.launch_manager._running.append(app)
	hint.launch_manager.app_launched.emit(app)
	await create_timer(1.5).timeout
	check("shown once the game is up, and counted", [sent, settings.get_value("retroforge", "hotkey_hint_arqn64", 0)],
		[["arqN64: Home + Select opens the emulator's menu"], 1])
	hint.launch_manager._running.erase(app)
	hint.launch_manager.app_launched.emit(app)
	await create_timer(1.5).timeout
	check("not for a game that did not start", sent.size(), 1)
	settings.set_value("retroforge", "hotkey_hint_arqn64", 3)
	check("three times, then no more", hint.text_for(launch), "")
	# Left connected, the lambda aborts Godot as it exits (heap corruption)
	hint.notification_manager.notification_queued.disconnect(note_sent)
	hint.detach()
	Rows.remove_from_help(self)
	page.detach()
	await frames()
	check("the plugin unloaded: Help is OGUI's again", help.find_child("RetroForgeEmulatorShortcuts", true, false), null)
	quit(1 if failed else 0)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$T/hotkeys-home" RF_EMU_DATA="$ROOT/rootfs/overlay/usr/share/retroforge/emulators" timeout 120 "$GODOT" --headless --path . --script res://retroforge_hotkeys_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_hotkeys_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if { [ "$rc" -ne 0 ] || [ "$n_ok" -eq 0 ]; } && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -A3 'SCRIPT ERROR' | grep -q 'plugins/retroforge/'; then
      bad "a plugin script failed: $(printf '%s\n' "$out" | grep -A3 'SCRIPT ERROR' | head -6)"
    fi

    # ===============================================================================================
    # A game's upscaling and sharpness (upscaling.gd) in OGUI's own performance menu, against a fake
    # gamescopectl and fake detail enhancer parameters: the rows are there while a game runs; what is
    # picked is that game's, comes back with it, and ends with it; a game with nothing kept sends
    # gamescope nothing and leaves the board's display sharpness.
    CASE="upscaling"
    mkdir -p "$T/upscaling/bin" "$T/upscaling/home" "$T/upscaling/run" "$T/upscaling/msm"
    cat >"$T/upscaling/bin/gamescopectl" <<'SH'
#!/bin/bash
echo "$*" >>"$FAKE_DIR/gs-calls"
[ ! -e "$FAKE_DIR/gs-down" ]
SH
    chmod +x "$T/upscaling/bin/gamescopectl"
    cat >"$OGUI_PROJECT/retroforge_upscaling_test.gd" <<'GD'
extends SceneTree

const P := "res://plugins/retroforge/"
var failed := 0
var D := OS.get_environment("FAKE_DIR")
var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
var settings := load("res://core/global/settings_manager.tres") as SettingsManager
var menu: Node
var u

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   upscaling -- ", what)
	else:
		failed += 1
		print("  FAIL upscaling -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

## What gamescope was told since the last time this asked.
func calls() -> Array:
	var f := D.path_join("gs-calls")
	if not FileAccess.file_exists(f):
		return []
	var out := Array(FileAccess.get_file_as_string(f).split("\n", false))
	DirAccess.remove_absolute(f)
	return out

func put(name: String, text: String) -> void:
	FileAccess.open(D.path_join("msm").path_join(name), FileAccess.WRITE).store_string(text + "\n")

func strengths() -> Array:
	return ["dpu_de_sharpen1", "dpu_de_sharpen2"].map(func(n): return FileAccess.get_file_as_string(D.path_join("msm").path_join(n)).strip_edges().to_int())

## `name` has the focus, or no game runs ("").
func play(name: String) -> void:
	var from: RunningApp = launch_manager._current_app
	var app: RunningApp = null
	if name != "":
		var item := LibraryLaunchItem.new()
		item.name = name
		app = RunningApp.new(item, ":1")
	launch_manager._current_app = app
	if app:
		launch_manager.app_switched.emit(from, app)
	else:
		launch_manager.all_apps_stopped.emit()

func list() -> Node:
	return menu.get_node("RetroForgeUpscaling")

func slider() -> Node:
	return menu.get_node("RetroForgeSharpness")

## [the filter shown, the sharpness shown (-1: no slider), its maximum]
func shown() -> Array:
	return [list().option_button.get_item_text(list().selected), int(slider().value) if slider().visible else -1, int(slider().max_value)]

func move(value: int) -> void:
	slider().slider.value = value
	await create_timer(0.4).timeout

func start() -> void:
	menu = load("res://core/ui/common/quick_bar/performance_menu.tscn").instantiate()
	root.add_child(menu)
	await process_frame
	u = load(P + "upscaling.gd").new()
	u.enhancer_dir = D.path_join("msm")
	u.setup(self)
	check("the rows are added", u.attach(), true)

func stop() -> void:
	u.detach()
	menu.free()
	await process_frame

func run() -> void:
	await test_games()
	await test_restart()
	await test_no_enhancer()
	quit(failed)

func test_games() -> void:
	put("dpu_de", "Y")
	put("dpu_de_sharpen1", "2")
	put("dpu_de_sharpen2", "2")
	await start()
	check("no row without a game", [list().visible, slider().visible], [false, false])
	check("they are under Performance Overlay", [list().get_index(), slider().get_index()],
		[menu.get_node("MangoAppSlider").get_index() + 1, menu.get_node("MangoAppSlider").get_index() + 2])
	play("Hades")
	check("a game starts on Display, at the board's own sharpness", [list().visible, shown()], [true, ["Display", 2, 16]])
	check("which tells gamescope and the display nothing", [calls(), strengths()], [[], [2, 2]])
	list().item_selected.emit(1)
	check("SGSR: gamescope's filter, at its own sharpness", [calls(), shown()], [["scaling_filter sgsr"], ["SGSR", 18, 20]])
	await move(12)
	check("the slider is then the filter's sharpness, 20 the most (gamescope's 0)", calls(), ["scaling_sharpness 8"])
	list().item_selected.emit(2)
	check("FSR takes the same sharpness", [calls(), shown()], [["scaling_filter fsr"], ["FSR", 12, 20]])
	play("Celeste")
	check("another game is on Display", [calls(), shown()], [["scaling_filter linear"], ["Display", 2, 16]])
	await move(9)
	check("its slider is the display's sharpness", [calls(), strengths()], [[], [9, 9]])
	play("Hades")
	check("back in the first, its own; the display has the board's again", [calls(), shown(), strengths()],
		[["scaling_filter fsr"], ["FSR", 12, 20], [2, 2]])
	list().item_selected.emit(-1)
	check("Enter's second report, with no item, changes nothing", [calls(), shown()], [[], ["FSR", 12, 20]])
	slider().slider.value = 5
	play("Celeste")
	await create_timer(0.4).timeout
	check("a move just before a game switch is kept for the game it was made in",
		[settings.get_value("game.hades", "upscaling_sharpness"), settings.get_value("game.celeste", "upscaling_sharpness")], [5, null])
	check("and not shown in the other", shown(), ["Display", 9, 16])
	list().item_selected.emit(0)
	await move(2)
	check("the defaults are not kept", [settings.get_value("game.celeste", "upscaling"), settings.get_value("game.celeste", "display_sharpness")], [null, null])
	play("Hades")
	calls()
	play("")
	check("no game: Display, the board's sharpness, no rows", [calls(), strengths(), list().visible, slider().visible],
		[["scaling_filter linear"], [2, 2], false, false])
	FileAccess.open(D.path_join("gs-down"), FileAccess.WRITE).store_string("")
	play("Hades")
	calls()
	DirAccess.remove_absolute(D.path_join("gs-down"))
	list().item_selected.emit(2)
	check("a command gamescope did not take is sent again", calls(), ["scaling_filter fsr"])
	# Down from the overlay's slider reaches both rows.
	var at: Control = menu.get_node("MangoAppSlider")
	var walk := []
	for i in 2:
		at = at.find_valid_focus_neighbor(SIDE_BOTTOM)
		walk.append(str(at.name) if at else "")
	check("Down walks both rows", walk, ["RetroForgeUpscaling", "RetroForgeSharpness"])
	await stop()
	check("unloading puts gamescope back", calls(), ["scaling_filter linear"])

## The shell restarted while a game's strength was set: the board's is the one noted at first.
func test_restart() -> void:
	play("")
	put("dpu_de_sharpen1", "9")
	put("dpu_de_sharpen2", "9")
	await start()
	check("restart: the board's sharpness is back, not taken from the last game", strengths(), [2, 2])
	await stop()

func test_no_enhancer() -> void:
	DirAccess.remove_absolute(D.path_join("msm/dpu_de"))
	OS.set_environment("RETROFORGE_SOC_CLASS", "SM6115")
	await start()
	play("Hades")
	list().item_selected.emit(0)
	check("no enhancer: Display has no slider", shown(), ["Display", -1, 20])
	list().item_selected.emit(1)
	check("no enhancer: SGSR has one", shown(), ["SGSR", 5, 20])
	check("an SM6115 says what the filters cost", "FSR most of it" in list().description, true)
	play("")
	await stop()
GD
    out="$(cd "$OGUI_PROJECT" && FAKE_DIR="$T/upscaling" HOME="$T/upscaling/home" XDG_RUNTIME_DIR="$T/upscaling/run" PATH="$T/upscaling/bin:$PATH" timeout 120 "$GODOT" --headless --path . --script res://retroforge_upscaling_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_upscaling_test.gd"
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if { [ "$rc" -ne 0 ] || [ "$n_ok" -eq 0 ]; } && [ "$n_bad" -eq 0 ]; then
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
	var box: Node = menu.find_child("DisplaySettings", true, false).get_node("MarginContainer/VBoxContainer")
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
    # First boot's Finished page (OGUI patch 0074) against the plugin's Settings row: its toggle, "Help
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
  # =================================================================================================
  # A hold of the power key opens the power menu (power_hold.gd; user, 2026-12-21, as on Android):
  # it tells retroforge-powerbuttond it listens (OGUI's pid), opens the menu on a fresh ask only (not
  # one from before it started, nor a stale one), the hold reaching the window as input (what wakes
  # the screensaver and the dimmed screen), a second hold leaving the open menu as it is.
  CASE="power hold"
  if [ -z "$OGUI_PROJECT" ] || [ ! -f "$OGUI_PROJECT/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    PH="$T/power-hold"
    mkdir -p "$PH/run"
    cp -R "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
    cat >"$OGUI_PROJECT/retroforge_power_hold_test.gd" <<'GD'
extends SceneTree

const P := "res://plugins/retroforge/"
var failed := 0
var D := OS.get_environment("FAKE_DIR")

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   power hold -- ", what)
	else:
		failed += 1
		print("  FAIL power hold -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

## The daemon's ask: the hold's time, Unix ms.
func ask(ms: int) -> void:
	var f := FileAccess.open(D.path_join("power-menu"), FileAccess.WRITE)
	f.store_string("%d\n" % ms)
	f.close()

func now_ms() -> int:
	return int(Time.get_unix_time_from_system() * 1000.0)

func wait(s: float) -> void:
	await create_timer(s).timeout

func run() -> void:
	var got: Array[String] = []
	root.window_input.connect(func(e: InputEvent):
		if e is InputEventAction:
			got.append(("release " if e.is_released() else "") + str(e.action)))
	var popups := load("res://assets/state/state_machines/popup_state_machine.tres") as StateMachine
	var power := load("res://assets/state/states/power_menu.tres") as State
	ask(now_ms())  # left from before OGUI started
	var hold = load(P + "power_hold.gd").new()
	hold.request_path = D.path_join("power-menu")
	hold.setup(self)
	var pid_file: String = hold.listening_path()
	check("it listens: OGUI's pid where retroforge-powerbuttond looks", [pid_file, FileAccess.get_file_as_string(pid_file).strip_edges()],
		[OS.get_environment("XDG_RUNTIME_DIR").path_join("retroforge/power-menu.pid"), str(OS.get_process_id())])
	await wait(0.5)
	check("an ask from before it started opens nothing", popups.stack_length(), 0)
	await wait(1.1)  # the next ask is written in a later second (the file's modified time)
	ask(now_ms() - 10000)
	await wait(0.5)
	check("a stale ask opens nothing", popups.stack_length(), 0)
	await wait(1.1)
	ask(now_ms())
	await wait(0.5)
	check("a fresh ask opens the power menu", popups.current_state(), power)
	check("the hold reaches the window as input", got, ["retroforge_power_hold", "release retroforge_power_hold"] as Array[String])
	await wait(1.1)
	ask(now_ms())
	await wait(0.5)
	check("a second hold leaves the open menu as it is", popups.stack_length(), 1)
	hold.detach()
	check("detach: it no longer listens", FileAccess.file_exists(pid_file), false)
	popups.clear_states()
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && FAKE_DIR="$PH" XDG_RUNTIME_DIR="$PH/run" HOME="$PH" timeout 120 "$GODOT" --headless --path . --script res://retroforge_power_hold_test.gd 2>&1)"; rc=$?
    rm -f "$OGUI_PROJECT/retroforge_power_hold_test.gd"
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
  # =================================================================================================
  # Apps > Delete and Left over > Clean up (plan emulator-cleanup D2/D3) in OGUI: the real Apps screen
  # and page against the repo's retroforge-emu on a scratch home, OGUI's Dialog pressed by a stand-in.
  # The steps asked, what each answer removes, the Left over entry going once nothing is left, a Delete
  # that kept files adding one -- and with no dialog to ask, never more than the download.
  CASE="apps cleanup-ui"
  if [ -z "$OGUI_PROJECT" ] || [ ! -f "$OGUI_PROJECT/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    CU="$T/cleanup-ui"
    cp -R "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
    cu_home() {
      rm -rf "$CU"; mkdir -p "$CU/home/.config/oldemu" "$CU/home/.local/share/oldemu" "$CU/home/saves/n64/OldCore" "$CU/emus/oldemu" \
        "$CU/emus/dummy" "$CU/home/.config/dummy" "$CU/home/.local/share/dummy" "$CU/defs/dummy"
      echo c > "$CU/home/.config/oldemu/a.cfg"; echo s > "$CU/home/.local/share/oldemu/1.st"; echo p > "$CU/home/saves/n64/OldCore/pak"
      echo b > "$CU/emus/oldemu/1.AppImage"; echo b > "$CU/emus/dummy/v1.AppImage"; ln -s v1.AppImage "$CU/emus/dummy/current"
      echo d > "$CU/home/.config/dummy/d.ini"; echo s > "$CU/home/.local/share/dummy/s.st"
      printf '{"format": "appimage", "binary": "x", "args": ["{rom}"], "footprint": {"settings": [".config/dummy"], "data": [".local/share/dummy"]}}\n' > "$CU/defs/dummy/emulator.json"
      printf '{"schema": 1, "emulators": {"oldemu": {"name": "Old Emu", "replaced_by": ["dummy"], "footprint": {"settings": [".config/oldemu"], "data": [".local/share/oldemu"]}, "shared": ["saves/n64/OldCore"]}}}\n' > "$CU/retired.json"
      printf '{"schema": 1, "emulators": {"dummy": {"name": "Dummy", "author": "A", "systems": ["psx"], "github": "e/d", "tag": "v1", "asset": "^x$", "sha256": "00", "size": 1, "homepage": "https://e/", "licence": {"name": "MIT", "url": "https://e/"}}}}\n' > "$CU/catalog.json"
    }
    cat > "$OGUI_PROJECT/retroforge_cleanup_test.gd" <<GD
extends SceneTree

const MODE := "\$MODE"
var failed := 0

class FakeDialog extends Dialog:
	var messages := []
	var answers := []
	func _ready() -> void:
		pass
	func open(_r: Control, msg: String = "", _c: String = "", _x: String = "") -> void:
		messages.append(msg.split("\\n")[0])
		var a = answers.pop_front() if not answers.is_empty() else false
		(func(): choice_selected.emit(a)).call_deferred()

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func entries(screen) -> Array:
	var out := []
	for c in screen._list.get_children():
		if c is HSeparator:
			out.append("---")
		elif not c is FocusGroup:
			out.append(str(c.get("text")))
	return out

func press(screen, id: String, row_text: String) -> void:
	screen._show(id)
	await create_timer(0.4).timeout
	for c in screen.page._rows.get_children():
		if c.get("text") == row_text:
			c.button_up.emit()
	await create_timer(2.5).timeout

func run() -> void:
	var processor := ResourceProcessor.new()  # card_ui.tscn has one: it drives every Command
	processor.registry = load("res://core/systems/resource/resource_registry.tres") as ResourceRegistry
	root.add_child(processor)
	var screen = load("res://plugins/retroforge/apps_screen.gd").new()
	screen.setup(State.new(), load("res://plugins/retroforge/apps_page.gd"))
	screen.page.emu_tool = "$ROOT/rootfs/overlay/usr/bin/retroforge-emu"
	root.add_child(screen)
	var dialog := FakeDialog.new()
	if MODE != "nodialog":
		dialog.add_to_group("dialog")
	root.add_child(dialog)
	screen._fill()
	await create_timer(0.4).timeout
	check(MODE + ": the list: the catalog, then Left over and the retired emulator", entries(screen), ["Updates", "---", "Dummy", "Left over", "Old Emu"])
	match MODE:
		"clean", "everything":
			dialog.answers = [true, MODE == "everything"]
			await press(screen, "leftover:oldemu", "Clean up")
			check(MODE + ": Clean up asks the download and settings, then the data",
				dialog.messages.map(func(m): return m.get_slice(" (", 0)), ["Clean up Old Emu", "Also remove what Old Emu keeps in its own folders"])
		"delete":
			dialog.answers = [true, true, false]
			await press(screen, "dummy", "Delete")
			check("delete: three steps", dialog.messages.map(func(m): return m.get_slice(" (", 0)),
				["Delete Dummy?", "Also remove Dummy's settings and caches", "Also remove what Dummy keeps in its own folders"])
		"nodialog":
			await press(screen, "leftover:oldemu", "Clean up")
			await press(screen, "dummy", "Delete")
	await create_timer(0.4).timeout  # no _fill(): the page's list_changed rebuilds the list
	# A Delete that kept Dummy's files (delete: its data; nodialog: all of it) lists it under Left over too.
	var after := {"clean": ["Updates", "---", "Dummy", "Left over", "Old Emu"], "everything": ["Updates", "---", "Dummy"],
			"delete": ["Updates", "---", "Dummy", "Left over", "Dummy", "Old Emu"], "nodialog": ["Updates", "---", "Dummy", "Left over", "Dummy", "Old Emu"]}
	check(MODE + ": the list after", entries(screen), after[MODE])
	if MODE == "everything":
		check("everything: the Left over entry went: back on the list, on the first entry",
			[screen._page_machine.current_state() == null, screen.page.emulator_id], [true, "dummy"])
	quit(failed)
GD
    for MODE in clean everything delete nodialog; do
      cu_home
      sed "s/\\\$MODE/$MODE/" "$OGUI_PROJECT/retroforge_cleanup_test.gd" > "$OGUI_PROJECT/retroforge_cleanup_run.gd"
      out="$(cd "$OGUI_PROJECT" && HOME="$CU/home" RETROFORGE_EMU_DIR="$CU/emus" RETROFORGE_EMU_DATA_DIR="$CU/defs" RETROFORGE_CATALOG="$CU/catalog.json" \
        RETROFORGE_RETIRED="$CU/retired.json" timeout 120 "$GODOT" --headless --path . --script res://retroforge_cleanup_run.gd 2>&1)"; rc=$?
      printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
      n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
      PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
      if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
        bad "$MODE: Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR' | head -3)"
      fi
      if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
        bad "$MODE: a script did not compile or failed: $(printf '%s\n' "$out" | grep -A2 'SCRIPT ERROR' | head -6)"
      fi
      left="$(cd "$CU" && find home/.config/oldemu home/.local/share/oldemu home/.config/dummy home/.local/share/dummy home/saves emus/oldemu emus/dummy/current -type f -o -type l 2>/dev/null | sort | tr '\n' ' ')"
      case $MODE in
        clean)      want="home/.config/dummy/d.ini home/.local/share/dummy/s.st home/.local/share/oldemu/1.st home/saves/n64/OldCore/pak emus/dummy/current " ;;
        everything) want="home/.config/dummy/d.ini home/.local/share/dummy/s.st home/saves/n64/OldCore/pak emus/dummy/current " ;;
        delete)     want="home/.config/oldemu/a.cfg home/.local/share/dummy/s.st home/.local/share/oldemu/1.st home/saves/n64/OldCore/pak emus/oldemu/1.AppImage " ;;
        nodialog)   want="home/.config/dummy/d.ini home/.config/oldemu/a.cfg home/.local/share/dummy/s.st home/.local/share/oldemu/1.st home/saves/n64/OldCore/pak emus/oldemu/1.AppImage " ;;
      esac
      want="$(tr ' ' '\n' <<<"$want" | grep . | sort | tr '\n' ' ')"
      [ "$left" = "$want" ] && ok "$MODE: what is left on disk" || bad "$MODE: left $left, want $want"
    done
    rm -f "$OGUI_PROJECT/retroforge_cleanup_test.gd" "$OGUI_PROJECT/retroforge_cleanup_run.gd"
  fi

  # =================================================================================================
  # Main menu > Downloads (issue #81, "not able to back out of download menu"): the real screen and page
  # with paused games and a history, focusable controls around it as OGUI's other menus have. Up, Down
  # and Right stay in a page; the main menu closing over the screen leaves the page with the focus on
  # the list, so A opens a page again and the first Back closes the screen. The page stayed open behind
  # the list before: A did nothing, and the first Back only left the hidden page.
  CASE="downloads back-ui"
  if [ -z "$OGUI_PROJECT" ] || [ ! -f "$OGUI_PROJECT/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    DB="$T/downloads-back"
    mkdir -p "$DB/state/retroforge"
    cp -R "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
    printf '[{"library": "retroforge-steam", "id": "2608970", "name": "Mirage", "update": false, "percent": 37, "at": 2}, {"library": "retroforge-gog", "id": "1207658924", "name": "Fable", "update": true, "percent": 12, "at": 1}]\n' \
      > "$DB/state/retroforge/downloads-paused.json"
    printf '{"entries": [{"name": "Hades", "what": "Installed", "ok": true, "at": 1}], "background_seen": 0}\n' \
      > "$DB/state/retroforge/downloads-history.json"
    cat > "$OGUI_PROJECT/retroforge_downloads_back_test.gd" <<GD
extends SceneTree

var failed := 0
var menu_sm := load("res://assets/state/state_machines/menu_state_machine.tres") as StateMachine
var screen

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func frames(n := 3) -> void:
	for i in n:
		await process_frame

func press(action: String) -> void:
	for down in [true, false]:
		var ev := InputEventAction.new()
		ev.action = action
		ev.pressed = down
		Input.parse_input_event(ev)
		await frames(3)

func where() -> String:
	var f := root.gui_get_focus_owner()
	if f == null:
		return "nowhere"
	if screen._list.is_ancestor_of(f):
		return "list"
	return "page" if screen.page.is_ancestor_of(f) else "outside"

func run() -> void:
	var ui := Control.new()
	ui.size = Vector2(1280, 800)
	root.add_child(ui)
	for p in [Vector2(40, 760), Vector2(1200, 760), Vector2(1200, 20), Vector2(640, 790)]:
		var b := Button.new()
		b.position = p
		b.size = Vector2(60, 30)
		ui.add_child(b)
	var bar := MarginContainer.new()  # OGUI's bottom bar, where the page puts Y's hint
	bar.add_to_group("context_bar")
	var margin := MarginContainer.new()
	margin.name = "MarginContainer"
	var hbox := HBoxContainer.new()
	hbox.name = "HBoxContainer"
	var row := HBoxContainer.new()
	row.name = "HBoxContainer"
	hbox.add_child(row)
	margin.add_child(hbox)
	bar.add_child(margin)
	ui.add_child(bar)
	var state := State.new()
	screen = load("res://plugins/retroforge/apps_screen.gd").new()
	screen.setup(state, load("res://plugins/retroforge/downloads_page.gd"), "Downloads", "RetroForgeDownloadsScreen")
	screen.page.store_logins = ["/nonexistent"]
	ui.add_child(screen)
	menu_sm.push_state(state)
	await create_timer(1.0).timeout
	check("the screen opens on its list", where(), "list")
	for tab in ["Downloading", "Updates", "Finished"]:
		for c in screen._list.get_children():
			if c.get("text") == tab:
				c.grab_focus()
		await frames()
		await press("ui_accept")
		await create_timer(0.3).timeout
		check(tab + ": A opens the page", where(), "page")
		var went := []
		for dir in ["ui_up", "ui_up", "ui_down", "ui_down", "ui_down", "ui_right"]:
			await press(dir)
			went.append(where())
		check(tab + ": Up, Down and Right stay in the page", went, ["page", "page", "page", "page", "page", "page"])
		menu_sm.refresh()  # the main menu closed over the screen
		await create_timer(0.3).timeout
		check(tab + ": the main menu closed: the list, and the page left", [where(), screen._page_machine.current_state() == null], ["list", true])
		await press("ui_accept")
		await create_timer(0.3).timeout
		check(tab + ": A on the list opens the page again", where(), "page")
		await press("ogui_east")
		await create_timer(0.3).timeout
		check(tab + ": Back from the page: the list", [where(), screen._page_machine.current_state() == null], ["list", true])
	# Y on Finished (Clear all) is the page's only while it is in front: a popup over it (the quick bar,
	# the main menu) keeps Y, and the bottom bar's hint goes while it is open and once nothing is left.
	var popup_sm := load("res://assets/state/state_machines/popup_state_machine.tres") as StateMachine
	for c in screen._list.get_children():
		if c.get("text") == "Finished":
			c.grab_focus()
	await frames()
	await press("ui_accept")
	await create_timer(0.3).timeout
	var page = screen.page
	check("Finished with history: Y's hint shows", is_instance_valid(page._hint) and page._hint.is_visible_in_tree(), true)
	var over := State.new()
	if not popup_sm.allowed_states.is_empty() and not over in popup_sm.allowed_states:
		popup_sm.allowed_states.append(over)
	popup_sm.push_state(over)
	await frames()
	check("a popup over Finished: no hint", is_instance_valid(page._hint) and page._hint.is_visible_in_tree(), false)
	await press("ogui_west")
	check("a popup over Finished: Y leaves the history", page.history.size(), 1)
	popup_sm.remove_state(over)
	await frames()
	check("the popup gone: the hint is back", is_instance_valid(page._hint) and page._hint.is_visible_in_tree(), true)
	await press("ogui_west")
	await create_timer(0.3).timeout
	check("Y empties Finished, and the hint goes", [page.history.size(), page._hint.is_visible_in_tree(), where()], [0, false, "list"])
	# Leaving Downloads for another menu through the main menu takes the hint away for good.
	page.history.append({"name": "Hades", "what": "Installed", "ok": true, "at": 1})
	page._refresh()
	for c in screen._list.get_children():
		if c.get("text") == "Finished":
			c.grab_focus()
	await frames()
	await press("ui_accept")
	await create_timer(0.3).timeout
	check("Finished again: the hint shows", page._hint.is_visible_in_tree(), true)
	popup_sm.push_state(over)
	await frames()
	var other := State.new()
	menu_sm.push_state(other)
	popup_sm.remove_state(over)
	await create_timer(1.0).timeout
	check("another menu chosen from the main menu: no hint", [screen.is_visible_in_tree(), page._hint.is_visible_in_tree()], [false, false])
	# OGUI's InputIcon makes itself visible at every change of input (a tap, then a button): the hint
	# came back in the bottom bar of every page.
	var icons := load("res://core/systems/input/input_icon_manager.tres") as InputIconManager
	icons.input_type_changed.emit(InputIconManager.InputType.KEYBOARD_MOUSE)
	icons.input_type_changed.emit(InputIconManager.InputType.GAMEPAD)
	await frames()
	check("a tap, then a button: still no hint", page._hint.is_visible_in_tree(), false)
	# Why an install or update failed (a game that does not fit) stays in Finished and on disk.
	var lib = load("res://plugins/retroforge/library_store.gd").new()
	lib._failures["7"] = "not enough space: it needs 120.4 GB"
	var big := LibraryLaunchItem.new()
	big.name = "Big"
	big.provider_app_id = "7"
	var req := InstallManager.Request.new(lib, big)
	req.success = false
	page._on_install_completed(req)
	var finished: Array = page._view("done").filter(func(r): return r.get("art", "") == "Big")
	check("Finished says why an install failed", finished[0]["text"] if finished.size() == 1 else finished, "Big: Install failed, just now\\nNot enough space: it needs 120.4 GB")
	page._note_background({"state": "done", "finished": 9999999999, "failed": ["Upd"], "reasons": {"Upd": "too big"}})
	page.history.clear()
	page._load_history()
	check("and the update run's, read back from disk", page.history.slice(0, 2).map(func(h): return [h["name"], h["ok"], h["why"]]),
		[["Upd", false, "too big"], ["Big", false, "not enough space: it needs 120.4 GB"]])
	lib.free()
	menu_sm.remove_state(other)
	await create_timer(1.0).timeout
	await press("ogui_east")
	check("Back on the list closes the screen", menu_sm.current_state() == null, true)
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$DB" XDG_STATE_HOME="$DB/state" timeout 120 "$GODOT" --headless --path . --script res://retroforge_downloads_back_test.gd 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    PASS=$((PASS + $(printf '%s\n' "$out" | grep -c '^  ok '))); n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"; FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'SCRIPT ERROR|ERROR' | head -3)"
    fi
    rm -f "$OGUI_PROJECT/retroforge_downloads_back_test.gd"
  fi

  # =================================================================================================
  # Steam card art (issue #81, "some artworks not downloading"): the real Steam library against a fake
  # `store steam games`, a GameCard and our provider. A card asks for its art once: one the CDN did not
  # answer for asks again (STEAM_RETRY), and art URLs a later listing brings reach the game already
  # listed (OGUI keeps a game's first launch item) and its card asks again.
  CASE="steam art-ui"
  if [ -z "$OGUI_PROJECT" ] || [ ! -f "$OGUI_PROJECT/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    SA="$T/steam-art-ui"
    mkdir -p "$SA/home" "$SA/cdn" "$SA/own"
    cp -R "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
    printf '#!/bin/sh\n[ "$1 $2" = "steam games" ] && exec cat "%s/games.json"\nexit 0\n' "$SA" > "$SA/store"
    chmod +x "$SA/store"
    echo '{}' > "$SA/creds.json"
    printf '{"games": [{"appid": 288470, "name": "Fable", "installed": false, "dir": "", "art": {}}, {"appid": 1145360, "name": "Hades", "installed": false, "dir": "", "art": {}}]}\n' \
      > "$SA/games.json"
    cat > "$OGUI_PROJECT/retroforge_steam_art_test.gd" <<GD
extends SceneTree

var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func jpg(path: String) -> void:
	var img := Image.create(60, 90, false, Image.FORMAT_RGB8)
	img.fill(Color.RED)
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	img.save_jpg(path)

func card_of(app: LibraryItem):
	var card = load("res://core/ui/components/card.tscn").instantiate()
	root.add_child(card)
	card.set_library_item(app)
	return card

func run() -> void:
	var placeholder := (load("res://core/global/boxart_manager.tres") as BoxArtManager).get_placeholder(BoxArtProvider.LAYOUT.GRID_PORTRAIT)
	var lm := load("res://core/global/library_manager.tres") as LibraryManager
	var provider = load("res://plugins/retroforge/boxart_retroforge.gd").new()
	root.add_child(provider)
	var steam = load("res://plugins/retroforge/library_steam.gd").new()
	steam.store_tool = "$SA/store"
	steam.steamcli_login = "$SA/creds.json"
	OS.set_environment("RETROFORGE_STEAM_ART_CDN", "http://127.0.0.1:9")  # not reached
	root.add_child(steam)
	await create_timer(1.0).timeout
	var fable := lm.get_app_by_name("Fable")
	var hades := lm.get_app_by_name("Hades")
	var fable_card = card_of(fable)
	var hades_card = card_of(hades)
	await create_timer(2.0).timeout
	check("the CDN not reached: placeholders, the games asked again later",
		[fable_card.texture.texture == placeholder, hades_card.texture.texture == placeholder, provider._unreached.has(hades),
		 provider._retry.is_stopped()], [true, true, true, false])
	# The network is up: the CDN has Hades' cover.
	jpg("$SA/cdn/1145360/library_600x900.jpg")
	OS.set_environment("RETROFORGE_STEAM_ART_CDN", "file://$SA/cdn")
	provider._ask_again()  # STEAM_RETRY s on
	await create_timer(2.0).timeout
	check("asked again: Hades' card gets its cover", hades_card.texture.texture != placeholder and hades_card.texture.texture != null, true)
	check("Fable, which the CDN has no cover for, keeps its placeholder and is not asked again",
		[fable_card.texture.texture == placeholder, provider._unreached.has(fable)], [true, false])
	# steamcli lists Fable's own art now: it reaches the game listed before it, whose card asks again;
	# Hades' card, whose art did not change, does not.
	var asked := [fable_card._art_gen, hades_card._art_gen]
	var games := FileAccess.get_file_as_string("$SA/games.json").replace('"Fable", "installed": false, "dir": "", "art": {}',
		'"Fable", "installed": false, "dir": "", "art": {"portrait": "https://127.0.0.1:9/288470/portrait.jpg"}')
	var f := FileAccess.open("$SA/games.json", FileAccess.WRITE)
	f.store_string(games)
	f.close()
	lm.load_library("retroforge-steam")
	await create_timer(1.0).timeout
	check("a listing with art URLs: they reach the game listed before them",
		fable.get_launch_item("retroforge-steam").metadata["art"], {"portrait": "https://127.0.0.1:9/288470/portrait.jpg"})
	check("and its card asks for its art again, the other card not", [fable_card._art_gen > asked[0], hades_card._art_gen == asked[1]], [true, true])
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$SA/home" XDG_DATA_HOME="$SA/home/.local/share" XDG_CACHE_HOME="$SA/home/.cache" \
      timeout 120 "$GODOT" --headless --path . --script res://retroforge_steam_art_test.gd 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    PASS=$((PASS + $(printf '%s\n' "$out" | grep -c '^  ok '))); n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"; FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'SCRIPT ERROR|ERROR' | head -3)"
    fi
    rm -f "$OGUI_PROJECT/retroforge_steam_art_test.gd"
  fi

  # =================================================================================================
  # The Steam Cloud save question during a launch (MANGMI Pocket Max, 2026-12-20: "the cloud save vs
  # local save question doesn't get controller"): OGUI is in its in-game state from the launch on, with
  # the game's gamepad profile loaded, so the dialog over the loading screen got no input. The real
  # state machines, Dialog, LaunchManager and Pause game in menus; card_ui's popup -> global popup state
  # wiring stood in for. The question is a popup over the game (OGUI's focus profile, A answers it), the
  # launch runs under it, and it goes, unanswered, when no launch waits for it any more.
  CASE="cloud question-ui"
  if [ -z "$OGUI_PROJECT" ] || [ ! -f "$OGUI_PROJECT/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    CQ="$T/cloud-question-ui"
    mkdir -p "$CQ/home" "$CQ/run/retroforge"
    cp -R "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
    cat >"$OGUI_PROJECT/retroforge_cloud_question_test.gd" <<'GD'
extends SceneTree

var failed := 0
var ask_dir := OS.get_environment("XDG_RUNTIME_DIR").path_join("retroforge")
var global_sm := load("res://assets/state/state_machines/global_state_machine.tres") as StateMachine
var popup_sm := load("res://assets/state/state_machines/popup_state_machine.tres") as StateMachine
var in_game := load("res://assets/state/states/in_game.tres") as State
var menu := load("res://assets/state/states/menu.tres") as State
var popup := load("res://assets/state/states/popup.tres") as State
var main_menu := load("res://assets/state/states/main_menu.tres") as State
var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   cloud question-ui -- ", what)
	else:
		failed += 1
		print("  FAIL cloud question-ui -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func wait(sec: float) -> void:
	await create_timer(sec).timeout

## What steam-direct writes when it asks (its pid: `pid`).
func ask(token: String, pid: int) -> void:
	var f := FileAccess.open(ask_dir.path_join("cloud-conflict.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({"token": token, "pid": pid, "appid": 3405340, "name": "Megabonk",
		"local": 1766200000, "remote": 1766203600, "files": 3}))
	f.close()

func answer() -> Dictionary:
	var path := ask_dir.path_join("cloud-conflict.answer")
	var got = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
	DirAccess.remove_absolute(path)
	return got if got is Dictionary else {}

## The controller's A with OGUI's focus profile loaded: ui_accept, pressed and let go.
func press_a() -> void:
	for pressed in [true, false]:
		var ev := InputEventAction.new()
		ev.action = "ui_accept"
		ev.pressed = pressed
		Input.parse_input_event(ev)
		await process_frame
		await process_frame

func run() -> void:
	# card_ui.gd: a popup on the popup machine puts the global machine in its popup state
	popup_sm.state_changed.connect(func(_from: State, to: State) -> void:
		if to:
			global_sm.push_state(popup)
		else:
			global_sm.remove_state(popup))
	var dialog: Dialog = load("res://core/ui/components/dialog.tscn").instantiate()
	root.add_child(dialog)
	var cloud = load("res://plugins/retroforge/cloud_conflict.gd").new().setup(self)
	var asking: State = cloud.asking_state
	var pause = load("res://plugins/retroforge/pause_on_menu.gd").new().setup(self)
	check("the question's popup is one OGUI's popup machine takes", asking in popup_sm.allowed_states, true)
	var game := RunningApp.new(LibraryLaunchItem.new(), ":1")
	game.pid = OS.create_process("sleep", ["300"])
	game.state = RunningApp.STATE.RUNNING
	launch_manager._current_app = game
	var asker := OS.create_process("sleep", ["300"])

	# A launch: OGUI in game with the game's profile, then steam-direct asks.
	global_sm.set_state([in_game])
	check("launching: the game's gamepad profile, before any question", launch_manager._ogui_focused, false)
	ask("t1", asker)
	await wait(1.6)
	check("the question is up over the launching game", [dialog.visible, dialog.label.text.begins_with("Megabonk: your saves changed")], [true, true])
	check("as a popup: OGUI's popup state, its focus profile on the gamepads",
		[popup_sm.current_state() == asking, global_sm.current_state() == popup, launch_manager._ogui_focused], [true, true, true])
	check("the dialog's Use Steam Cloud has the focus", root.gui_get_focus_owner() == dialog.confirm_button, true)
	check("Pause game in menus leaves the launch running under it", pause._paused == null, true)
	popup_sm.push_state(main_menu)
	check("the main menu over the question: frozen as under any menu", pause._paused == game, true)
	popup_sm.pop_state()
	check("the main menu closed: the question again, the launch running", [popup_sm.current_state() == asking, pause._paused == null], [true, true])
	dialog.confirm_button.grab_focus()
	await press_a()
	check("A answers it: Use Steam Cloud", answer(), {"token": "t1", "side": "remote"})
	check("answered: the game has the state and its gamepad profile back",
		[popup_sm.has_state(asking), global_sm.current_state() == in_game, launch_manager._ogui_focused], [false, true, false])
	await wait(0.6)
	check("and the dialog is gone", dialog.visible, false)

	# A menu's Resume clears the popups under the open question: it takes the controller back.
	ask("t2", asker)
	await wait(1.6)
	popup_sm.clear_states()
	check("the popups cleared under the question: the game has the controller", global_sm.current_state() == in_game, true)
	await wait(1.3)
	check("until the next look: the question on top again", [popup_sm.current_state() == asking, launch_manager._ogui_focused], [true, true])
	dialog.cancel_button.button_up.emit()
	check("Use this device", answer(), {"token": "t2", "side": "local"})
	await wait(0.6)

	# Questions nobody waits for any more go, unanswered, and give the game its controller back.
	ask("t3", asker)
	await wait(1.6)
	check("a third question up", popup_sm.current_state() == asking, true)
	DirAccess.remove_absolute(ask_dir.path_join("cloud-conflict.json"))
	await wait(1.6)
	check("steam-direct's wait ran out (its question gone): closed, the game's state and profile back",
		[dialog.visible, popup_sm.has_state(asking), global_sm.current_state() == in_game, launch_manager._ogui_focused, answer()],
		[false, false, true, false, {}])
	var asker2 := OS.create_process("sleep", ["300"])
	ask("t4", asker2)
	await wait(1.6)
	check("a fourth question up", [dialog.visible, popup_sm.current_state() == asking], [true, true])
	OS.kill(asker2)
	OS.is_process_running(asker2)  # reaps it
	await wait(1.6)
	check("the launch ended (steam-direct killed, its question left behind): closed",
		[dialog.visible, popup_sm.has_state(asking), global_sm.current_state() == in_game, answer()], [false, false, true, {}])
	await wait(1.2)
	check("and that left-behind question is not asked again", dialog.visible, false)
	ask("t5", 999999)
	await wait(1.6)
	check("a question whose steam-direct is gone is never asked", [dialog.visible, popup_sm.has_state(asking)], [false, false])

	# Not in a game (the menus already have the controller): asked as before, no popup.
	global_sm.set_state([menu])
	ask("t6", asker)
	await wait(1.6)
	check("in the menus: asked, no popup pushed", [dialog.visible, popup_sm.has_state(asking)], [true, false])
	dialog.confirm_button.button_up.emit()
	check("and answered", answer(), {"token": "t6", "side": "remote"})

	OS.kill(asker)
	OS.kill(game.pid)
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$CQ/home" XDG_DATA_HOME="$CQ/home/.local/share" XDG_RUNTIME_DIR="$CQ/run" \
      timeout 120 "$GODOT" --headless --path . --script res://retroforge_cloud_question_test.gd 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    PASS=$((PASS + $(printf '%s\n' "$out" | grep -c '^  ok '))); n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"; FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'SCRIPT ERROR|ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile or failed: $(printf '%s\n' "$out" | grep -A2 'SCRIPT ERROR' | head -6)"
    fi
    rm -f "$OGUI_PROJECT/retroforge_cloud_question_test.gd"
  fi

  # =================================================================================================
  # The anti-cheat warning before a Steam game's first start (user, 2026-12-29): the save question's popup
  # (the case above) with its own words, "Don't start" focused and what B answers.
  CASE="anti-cheat warning-ui"
  if [ -z "$OGUI_PROJECT" ] || [ ! -f "$OGUI_PROJECT/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    AQ="$T/anticheat-ui"
    mkdir -p "$AQ/home" "$AQ/run/retroforge"
    cp -R "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
    cat >"$OGUI_PROJECT/retroforge_anticheat_test.gd" <<'GD'
extends SceneTree

const TEXT := "Left 4 Dead 2 uses Valve Anti-Cheat (VAC).\n\nThis device runs it without Valve's Steam client. The anti-cheat could take that for cheating and ban your Steam account."

var failed := 0
var ask_dir := OS.get_environment("XDG_RUNTIME_DIR").path_join("retroforge")
var global_sm := load("res://assets/state/state_machines/global_state_machine.tres") as StateMachine
var popup_sm := load("res://assets/state/state_machines/popup_state_machine.tres") as StateMachine
var in_game := load("res://assets/state/states/in_game.tres") as State
var popup := load("res://assets/state/states/popup.tres") as State
var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   anti-cheat warning-ui -- ", what)
	else:
		failed += 1
		print("  FAIL anti-cheat warning-ui -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func wait(sec: float) -> void:
	await create_timer(sec).timeout

func ask(token: String, pid: int, names: Array) -> void:
	var f := FileAccess.open(ask_dir.path_join("anticheat-warning.json"), FileAccess.WRITE)
	f.store_string(JSON.stringify({"token": token, "pid": pid, "appid": 550, "name": "Left 4 Dead 2", "anticheat": names}))
	f.close()

func answer() -> Dictionary:
	var path := ask_dir.path_join("anticheat-warning.answer")
	var got = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
	DirAccess.remove_absolute(path)
	return got if got is Dictionary else {}

func press(action: String) -> void:
	for pressed in [true, false]:
		var ev := InputEventAction.new()
		ev.action = action
		ev.pressed = pressed
		Input.parse_input_event(ev)
		await process_frame
		await process_frame

func run() -> void:
	popup_sm.state_changed.connect(func(_from: State, to: State) -> void:
		if to:
			global_sm.push_state(popup)
		else:
			global_sm.remove_state(popup))
	var dialog: Dialog = load("res://core/ui/components/dialog.tscn").instantiate()
	root.add_child(dialog)
	var cloud = load("res://plugins/retroforge/cloud_conflict.gd").new().setup(self)
	var script := load("res://plugins/retroforge/anticheat_warning.gd")
	var warning = script.new().setup(self)
	var pause = load("res://plugins/retroforge/pause_on_menu.gd").new().setup(self)
	var game := RunningApp.new(LibraryLaunchItem.new(), ":1")
	game.pid = OS.create_process("sleep", ["300"])
	game.state = RunningApp.STATE.RUNNING
	launch_manager._current_app = game
	var asker := OS.create_process("sleep", ["300"])
	check("two anti-cheats, and three, in one sentence", [script.listed(["A", "B"]), script.listed(["A", "B", "C"])], ["A and B", "A, B and C"])

	global_sm.set_state([in_game])
	ask("t1", asker, ["Valve Anti-Cheat (VAC)"])
	await wait(1.6)
	check("the warning is up over the launching game, in the words agreed", [dialog.visible, dialog.label.text], [true, TEXT])
	check("its buttons, both shown", [dialog.confirm_button.text, dialog.cancel_button.text, dialog.cancel_button.visible], ["Don't start", "Start anyway", true])
	check("OGUI's focus profile on the gamepads, the launch running under it", [launch_manager._ogui_focused, pause._paused == null], [true, true])
	check("Don't start has the focus", root.gui_get_focus_owner() == dialog.confirm_button, true)
	check("it is this warning, not the save question", [warning._req.get("token", ""), cloud._req], ["t1", {}])
	await press("ui_accept")
	check("A on it: not started", answer(), {"token": "t1", "choice": "stop"})
	check("answered: the game has the gamepad back", [global_sm.current_state() == in_game, launch_manager._ogui_focused], [true, false])
	await wait(0.6)

	ask("t2", asker, ["Valve Anti-Cheat (VAC)"])
	await wait(1.6)
	await press("ogui_east")
	check("B: not started", answer(), {"token": "t2", "choice": "stop"})
	await wait(0.6)

	ask("t3", asker, ["Easy Anti-Cheat", "BattlEye"])
	await wait(1.6)
	check("both named", dialog.label.text.begins_with("Left 4 Dead 2 uses Easy Anti-Cheat and BattlEye."), true)
	dialog.cancel_button.grab_focus()
	await press("ui_accept")
	check("Start anyway", answer(), {"token": "t3", "choice": "start"})
	await wait(0.6)

	ask("t4", asker, ["BattlEye"])
	await wait(1.6)
	DirAccess.remove_absolute(ask_dir.path_join("anticheat-warning.json"))
	await wait(1.6)
	check("the launch no longer waits: closed, unanswered, the game's profile back",
		[dialog.visible, global_sm.current_state() == in_game, launch_manager._ogui_focused, answer()], [false, true, false, {}])

	OS.kill(asker)
	OS.kill(game.pid)
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$AQ/home" XDG_DATA_HOME="$AQ/home/.local/share" XDG_RUNTIME_DIR="$AQ/run" \
      timeout 120 "$GODOT" --headless --path . --script res://retroforge_anticheat_test.gd 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    PASS=$((PASS + $(printf '%s\n' "$out" | grep -c '^  ok '))); n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"; FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'SCRIPT ERROR|ERROR' | head -3)"
    fi
    if printf '%s\n' "$out" | grep -q 'SCRIPT ERROR'; then
      bad "a script did not compile or failed: $(printf '%s\n' "$out" | grep -A2 'SCRIPT ERROR' | head -6)"
    fi
    rm -f "$OGUI_PROJECT/retroforge_anticheat_test.gd"
  fi

  # The keyboard a Steam game asks Steam for (game_keyboard.gd), in OGUI with its own keyboard: asked as
  # steamcli asks (its README, "Showing a keyboard"), answered with what is typed, or closed.
  CASE="game keyboard-ui"
  if [ -z "$OGUI_PROJECT" ] || [ ! -f "$OGUI_PROJECT/project.godot" ]; then
    printf '  skip %s -- no OGUI project (set RETROFORGE_OGUI_PROJECT)\n' "$CASE"
  else
    GK="$T/game-keyboard-ui"
    mkdir -p "$GK/home" "$GK/run/retroforge"
    # A socket the last session left behind: nobody listens on it
    python3 -c 'import socket,sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$GK/run/retroforge/text-input.sock"
    cp "$SRC"/* "$OGUI_PROJECT/plugins/retroforge/"
    cat >"$OGUI_PROJECT/retroforge_game_keyboard_test.gd" <<'GD'
extends SceneTree

var failed := 0
var path := OS.get_environment("XDG_RUNTIME_DIR").path_join("retroforge/text-input.sock")
var global_sm := load("res://assets/state/state_machines/global_state_machine.tres") as StateMachine
var popup_sm := load("res://assets/state/state_machines/popup_state_machine.tres") as StateMachine
var in_game := load("res://assets/state/states/in_game.tres") as State
var menu := load("res://assets/state/states/menu.tres") as State
var popup := load("res://assets/state/states/popup.tres") as State
var osk_state := load("res://assets/state/states/osk.tres") as State
var main_menu := load("res://assets/state/states/main_menu.tres") as State
var osk := load("res://core/global/keyboard_instance.tres") as KeyboardInstance
var keyboard: OnScreenKeyboard
var ours: RefCounted

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   game keyboard-ui -- ", what)
	else:
		failed += 1
		print("  FAIL game keyboard-ui -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func wait(sec: float) -> void:
	await create_timer(sec).timeout

## steamcli's end of one request.
func ask(more := {}) -> StreamPeerUDS:
	var conn := StreamPeerUDS.new()
	conn.connect_to_host(path)
	conn.poll()
	var req := {"app_id": 480, "pid": 4242, "floating": false, "password": false, "multiline": false, "email": false,
		"numeric": false, "description": "Your name", "text": "Bob", "max_chars": 6, "field": [0, 0, 0, 0]}
	req.merge(more, true)
	conn.put_data((JSON.stringify(req) + "\n").to_utf8_buffer())
	await wait(0.6)
	return conn

## What came back since the last look, and whether the connection is still open.
func heard(conn: StreamPeerUDS) -> Array:
	conn.poll()
	var n := conn.get_available_bytes() if conn.get_status() == StreamPeerSocket.STATUS_CONNECTED else 0
	var said: String = conn.get_data(n)[1].get_string_from_utf8() if n > 0 else ""
	conn.poll()
	return [said, conn.get_status() == StreamPeerSocket.STATUS_CONNECTED]

func field() -> Control:
	return root.find_child("RetroForgeGameKeyboardField", true, false) as Control

func press(code: Key, character := "") -> void:
	var key := KeyboardKeyConfig.new()
	key.input = InputEventKey.new()
	key.input.keycode = code
	if character != "":
		key.input.unicode = character.unicode_at(0)
	keyboard._on_key_pressed(key)

## game_keyboard.gd, with InputPlumber's virtual keyboard there (a test has none).
func floats() -> GDScript:
	var script := GDScript.new()
	script.source_code = FileAccess.get_file_as_string("res://plugins/retroforge/game_keyboard.gd").replace(
		"if floating and not _has_virtual_keyboard():", "if false:").replace('preload("xdg.gd")', 'preload("res://plugins/retroforge/xdg.gd")')
	script.reload()
	return script

func key_goes_down(code: Key) -> void:
	var key := KeyboardKeyConfig.new()
	key.input = InputEventKey.new()
	key.input.keycode = code
	keyboard.key_down.emit(key)

func press_accept(down: bool) -> void:
	var event := InputEventAction.new()
	event.action = "ui_accept"
	event.pressed = down
	Input.parse_input_event(event)

func run() -> void:
	# card_ui.gd: a popup on the popup machine puts the global machine in its popup state
	popup_sm.state_changed.connect(func(_from: State, to: State) -> void:
		if to:
			global_sm.push_state(popup)
		else:
			global_sm.remove_state(popup))
	keyboard = load("res://core/ui/common/osk/on_screen_keyboard.tscn").instantiate()
	root.add_child(keyboard)
	global_sm.set_state([in_game])
	ours = load("res://plugins/retroforge/game_keyboard.gd").new().setup(self)
	await wait(0.1)

	var game := await ask()
	check("the game is told the keyboard is up", heard(game), ['{"shown":true}\n', true])
	check("over the game, as OGUI's own keyboard", [popup_sm.current_state() == osk_state, global_sm.current_state() == popup], [true, true])
	check("the field starts with the game's text, under its words for it",
		[field().text, root.find_child("RetroForgeGameKeyboard", true, false).find_children("*", "Label", true, false)[0].text], ["Bob", "Your name"])
	press(KEY_BACKSPACE)
	for c in "ëb12":
		press(KEY_NONE, c)
	check("typed into it, no longer than the game takes", field().text, "Boëb12")
	press(KEY_ENTER)
	await wait(0.4)
	check("Enter sends it, once, and ends the request", heard(game)[0], '{"text":"Boëb12"}\n')
	check("the connection is closed", heard(game)[1], false)
	check("the game has the controller again, the box is gone",
		[popup_sm.current_state() == null, global_sm.current_state() == in_game, field() == null], [true, true, true])

	game = await ask({"password": true, "text": ""})
	check("a password is not shown", field().secret, true)
	heard(game)
	osk.close()
	await wait(0.4)
	check("B closes it: cancelled, no text", heard(game), ["", false])

	game = await ask({"multiline": true, "text": "one\ntwo", "max_chars": 0, "description": ""})
	check("several lines", [field() is TextEdit, field().text], [true, "one\ntwo"])
	game.disconnect_from_host()
	await wait(0.8)
	check("the game took it back (or ended): the keyboard closes",
		[popup_sm.current_state() == null, global_sm.current_state() == in_game, field() == null], [true, true, true])

	game = await ask({"floating": true})
	check("one that types into the game, with no virtual keyboard: told no", [heard(game), popup_sm.current_state()], [["", false], null])
	# With one: Steam's floating keyboard closes on Enter, unless the game asked for several lines
	ours = null
	await wait(0.1)
	ours = floats().new().setup(self)
	await wait(0.1)
	game = await ask({"floating": true})
	check("one that types into the game: up, with no box of ours", [heard(game), osk.context != null and osk.context.type == KeyboardContext.TYPE.X11, field() == null],
		[['{"shown":true}\n', true], true, true])
	key_goes_down(KEY_A)
	await wait(0.1)
	check("a letter leaves it open", osk.context != null, true)
	key_goes_down(KEY_ENTER)  # R2: sent at once
	await wait(0.4)
	check("Enter closes it", [heard(game), osk.context == null, popup_sm.current_state() == null], [["", false], true, true])
	game = await ask({"floating": true})
	heard(game)
	var enter: Button = keyboard.find_children("*", "Button", true, false).filter(func(b: Button) -> bool: return b.text == "Enter")[0]
	enter.grab_focus()
	press_accept(true)
	await wait(0.2)
	check("Enter by A or a touch: open while the key is down, as it is not sent yet", osk.context != null, true)
	press_accept(false)
	await wait(0.4)
	check("closed once it is let go", [osk.context == null, heard(game)], [true, ["", false]])
	game = await ask({"floating": true, "multiline": true})
	heard(game)
	key_goes_down(KEY_ENTER)
	await wait(0.4)
	check("several lines: Enter leaves it open", [osk.context != null, heard(game)], [true, ["", true]])
	osk.close()
	await wait(0.4)
	check("until the player closes it", heard(game), ["", false])

	popup_sm.push_state(main_menu)
	game = await ask()
	check("under the Guide menu: told no, the menu stays", [heard(game), popup_sm.current_state() == main_menu], [["", false], true])
	popup_sm.clear_states()
	global_sm.set_state([menu])
	game = await ask()
	await wait(1.0)  # looked for less often with no game
	check("with no game in front: told no", [heard(game), popup_sm.current_state()], [["", false], null])
	global_sm.set_state([in_game])
	await wait(1.0)
	game = await ask()
	check("and the next request is answered as ever", heard(game), ['{"shown":true}\n', true])
	osk.close()
	game = StreamPeerUDS.new()
	game.connect_to_host(path)
	game.put_data('{"text":""}\n'.to_utf8_buffer())
	while osk.context == null:
		await process_frame
	osk.close()  # at once: a script error here is a FAIL below
	await wait(0.6)
	check("closed as soon as it opens: nothing left behind", field() == null, true)
	quit(failed)
GD
    out="$(cd "$OGUI_PROJECT" && HOME="$GK/home" XDG_DATA_HOME="$GK/home/.local/share" XDG_RUNTIME_DIR="$GK/run" \
      timeout 40 "$GODOT" --headless --path . --script res://retroforge_game_keyboard_test.gd 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    PASS=$((PASS + $(printf '%s\n' "$out" | grep -c '^  ok '))); n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"; FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'SCRIPT ERROR|ERROR' | head -3)"
    fi
    # OGUI's keyboard asks gamescope for its window when it types into a game: there is none here
    if printf '%s\n' "$out" | grep 'SCRIPT ERROR' | grep -qv "Cannot call method 'get_windows_for_pid' on a null value"; then
      bad "a script did not compile or failed: $(printf '%s\n' "$out" | grep -A2 'SCRIPT ERROR' | grep -v get_windows_for_pid | head -6)"
    fi
    rm -f "$OGUI_PROJECT/retroforge_game_keyboard_test.gd"
  fi
fi

# Updates (user, 2026-12-09): an Update button beside Play while one waits (OGUI 0080: the library's
# has_update, InstallManager.update; check_updates as the page opens, store steam check's own limit), and
# Settings > Stores' Install updates automatically writes what `store steam auto-update` reads.
python3 - "$SRC/library_steam.gd" "$SRC/store_settings.gd" "$ROOT/packages/opengamepadui" <<'PY8' \
  && ok "updates: OGUI 0080's Update button, check_updates as a game page opens, the auto-update and Update while playing switches" \
  || bad "library_steam.gd has no check_updates, or 0080 is missing or not listed, or the auto-update switch does not write update-settings.json"
import os, sys
lib, sets = (open(p).read() for p in sys.argv[1:3])
pkg = sys.argv[3]
chk = lib[lib.index("func check_updates("):lib.index("## The games with an update waiting")]
assert '["steam", "check", "--max-age", "600"]' in chk and "WorkerThreadPool.add_task(" in chk and "if _checking:" in chk
name = "0080-game-page-an-update-button-beside-play-while-an-update-waits.patch"
patch = open(os.path.join(pkg, "patches", name)).read()
assert name in open(os.path.join(pkg, "source.pin")).read()
assert "library.has_update(launch_item)" in patch and "InstallManager.update(req)" in patch and 'library.has_method("check_updates")' in patch
assert 'auto.text = "Install updates automatically"' in sets and 'retroforge/update-settings.json' in sets
# Saved beside each other (Update while playing, user 2026-12-10): one switch never drops the other's key.
assert 'settings[key] = on' in sets and 'file.store_string(JSON.stringify(settings))' in sets and 'return _update_setting("auto", true)' in sets
assert 'playing.text = "Update while playing"' in sets and '_update_setting("while_playing", false)' in sets
assert sets.index('playing.name = "RetroForgePlayUpdates"') > sets.index('auto.name = "RetroForgeAutoUpdate"')
# One switch under all the stores, not Steam's row only.
assert sets.index('auto.name = "RetroForgeAutoUpdate"') > sets.index("for store in STORES:") and 'if store == "steam":\n\t\t\tvar auto' not in sets
PY8
# GOG and Epic update as Steam does: OGUI's Update runs `store <s> update <id>`, has_update reads
# <state>/retroforge/<s>-updates.json, check_updates is `store <s> check`; Xbox Cloud Gaming has none.
python3 - "$SRC/library_store.gd" <<'PY9' \
  && ok "library_store.gd: GOG and Epic games update, show an update waiting and check, as Steam's do" \
  || bad "library_store.gd has no update / has_update / updates_waiting / check_updates, or offers them for Xbox"
import sys
s = open(sys.argv[1]).read()
upd = s[s.index("func update("):s.index("func has_update(")]
assert '_run(item, "update")' in upd and "update_completed.emit(item, done)" in upd
assert 'if store == "xbox" or not item.installed:' in s and '"retroforge/%s-updates.json" % store' in s
assert '[store, "check", "--max-age", "600"]' in s and "func updates_waiting()" in s
PY9

# =================================================================================================
# The emulators' button combos (hotkeys.gd: Apps, Help, the hint as a game starts) are written by hand:
# held here to every guide-hotkeys.yaml, to the seeded Select + Start, and to the catalog's names.
CASE="hotkeys"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  cat >"$T/hotkeys_test.gd" <<GD
extends SceneTree
const Hotkeys := preload("$SRC/hotkeys.gd")
func _init() -> void:
	var rows := {}
	var hints := {}
	for id in Hotkeys.EMULATORS:
		rows[id] = Hotkeys.rows(id)
		hints[id] = Hotkeys.hint(id)
	print("HOTKEYS " + JSON.stringify({"rows": rows, "hints": hints, "emulators": Hotkeys.EMULATORS, "icons": Hotkeys.ICONS,
		"help": Hotkeys.help_rows(), "unknown": [Hotkeys.rows("nope"), Hotkeys.hint("nope"), Hotkeys.display_name("nope")]}))
	quit()
GD
  "$GODOT" --headless --path "$T" --script "$T/hotkeys_test.gd" 2>&1 | sed -n 's/^HOTKEYS //p' > "$T/hotkeys.json"
  if python3 - "$T/hotkeys.json" "$ROOT/rootfs/overlay/usr/share/retroforge" <<'PYHK'
import glob, json, os, re, sys
d = json.load(open(sys.argv[1])); share = sys.argv[2]; emus = d["emulators"]
catalog = json.load(open(share + "/catalog.json"))["emulators"]
assert {k: v["name"] for k, v in emus.items()} == {k: v["name"] for k, v in catalog.items()}, "names"
for id in emus:
    path = f"{share}/emulators/{id}/guide-hotkeys.yaml"
    sent = {}
    if os.path.exists(path):
        for button, what in re.findall(r"name: \"?Guide\+(\w+)(?: \((?:analog|button)\))? -> (.*)", open(path).read()):
            if button not in ("A", "X"):
                sent[button] = what.lower()
    guide = emus[id]["guide"]
    assert set(guide) == set(sent), (id, sorted(guide), sorted(sent))
    for button, what in guide.items():
        does = sent[button]
        assert ("(hold)" in what) == ("held" in does), (id, button, what, does)
        assert ("menu" in what) == ("menu" in does), (id, button, what, does)
        assert not what.startswith("Load") or re.search("load|newest savestate", does), (id, button, does)
        assert not what.startswith(("Save", "Create")) or "save" in does, (id, button, does)
seed = lambda p: open(f"{share}/emulators/{p}").read()
both = {"Emulator menu": set(), "Quit the game": set()}
for id, e in emus.items():
    if "both" in e: both[e["both"]].add(id)
assert both == {"Emulator menu": set(), "Quit the game": {"azahar", "dolphin"}}, both
# One menu combo everywhere, Guide + Select; where the emulator's own is Select + Start, the layer presses that.
menus = {id: r["buttons"] for id, rows in d["rows"].items() for r in rows if r["what"] == "Emulator menu"}
assert set(menus) == {"armsx2", "arqgba", "arqgen", "arqn64", "arqnes", "arqsnes", "dsperate", "duckstation", "flycast", "ppsspp", "retroarch", "rpcs3"}, menus
assert all(b == ["Guide", "Select"] for b in menus.values()), menus
assert "OpenPauseMenu = SDL-0/Back & SDL-0/Start" in seed("armsx2/PCSX2.ini") and "OpenPauseMenu = SDL-0/Back & SDL-0/Start" in seed("duckstation/settings.ini")
assert "4,6:btn_menu" in seed("flycast/pad.cfg") and "Pause = 10-196:10-197" in seed("ppsspp/controls.ini")
assert "PS Button: Back&Start" in seed("rpcs3/Default.yml") and "General/Stop = @(Back+Start)" in seed("dolphin/Hotkeys.ini")
used = {b for rows in d["rows"].values() for r in rows for b in r["buttons"]}
assert used <= set(d["icons"]), used - set(d["icons"])
assert d["rows"]["arqn64"][0] == {"what": "Emulator menu", "buttons": ["Guide", "Select"]}
assert d["hints"]["arqn64"] == "arqN64: Home + Select opens the emulator's menu"
assert d["hints"]["dolphin"] == "Dolphin: Home + Start quits the game" and d["hints"]["portmaster"] == d["hints"]["chiaki-ng"] == ""
assert d["unknown"] == [[], "", "nope"]
assert [r["buttons"] for r in d["help"][:2]] == [["Guide", "Select"], ["Guide", "L1"]] and len(d["help"]) == 5, d["help"]
PYHK
  then ok "every emulator's combos, names and menu match what the image ships"
  else bad "hotkeys.gd does not match the guide-hotkeys.yaml files, the seeds or the catalog"; fi
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
