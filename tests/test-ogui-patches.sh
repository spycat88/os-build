#!/usr/bin/env bash
# Offline test for the logic our OpenGamepadUI patches add, run on a stock Godot.
#
#   tests/test-ogui-patches.sh        (RETROFORGE_GODOT=<godot 4 binary>, or godot on PATH)
#
# WHY THIS EXISTS. A patch's GDScript only runs once the pck is rebuilt and booted, and what it
# gets wrong shows only on a device with the right library. A new file a patch adds needs no OGUI
# types to test, so it is taken out of the COMMITTED patch and run here:
#
#   - 0024 CardArtWindow: a card's art loads within a screen of the visible part and goes past three
#     screens or after the container has been hidden a while. Loading too little shows empty cards;
#     dropping too little keeps a whole library's art in GPU memory (872 MiB, 1,000 games, Air X).
#   - 0041 OguiIdCache: check_running() learns each process's OGUI_ID without reading every
#     environment every second. Reading too little misses a game's processes (OGUI loses the game);
#     reading too much is the 24-40 ms of main thread a second it replaces (Air X).
#   - 0042 InputPlumberRunning: InputManager knows whether InputPlumber runs without a DBus round
#     trip per input event. Asking too often is ~200 round trips a second during a game (Air X);
#     too seldom, or missing started / stopped, and OGUI handles a pad's input twice or not at all.
#   - 0047 SteamGameFocus: which window of a game a running Steam client started may have the focus.
#     Steam's hidden desktop window given the focus hid the game, which ran behind it (Air X); keeping
#     Steam's windows from it before the game has a window would hide Steam's launch dialogs instead.
#   - 0043 LoadingArt: what the game loading screen shows, in what order and how large. The game's
#     banner (with its logo or name), else its logo, else the icon of what runs it, else OGUI's own
#     screen; each shown as soon as it is found and never going back. Art blown up past what it can
#     take looked broken on the 1080p panels (a 640 px wheel stretched to 1150 px, a 320 px PS1
#     screenshot to 1920); RPCS3's icon is an SVG sized in pt, which read as its 4096 viewBox drew it
#     16 times too small.
#   - 0048 VolumeStep: what one press of a volume key does to the level. Between two of the fifteen
#     steps it must land on one, in the key's direction, and never pass full volume; a press wrote nine racing levels before, and the speaker moved by
#     0 to 10 (Air X).
#   - 0049 DeclaredProfile: whose game a launcher's declared gamepad profile is for. Given to any
#     focused app, a game started beside an emulator got the emulator's hotkeys (Air X); given to
#     none, an emulator loses them.
#   - 0051 FocusOffers: which windows gamescope has newly made focusable, by OGUI's own record. Told
#     by the signal's "from" list, half of a game's launches beside another game left it hidden behind
#     it for good (Air X); a record that never forgets would miss the next launch, whose windows get
#     the same ids.
#   - 0052 GameBeside: which game L1 or R1 shows next on a game's page. Stepping onto Home's Library
#     card, or a card a search has hidden, would open the page on no game; stepping past the ends of
#     a row or grid must do nothing.
#   - 0053 ShownDisks: which disks and partitions the Disks settings menu shows, from the mount table
#     and sysfs. /home's partition alone on its disk, and an internal install's mounted SD card; any
#     more is the vendor's ~85 internal partitions it listed before (Air X), any less hides the disk
#     RetroForge keeps its data on.
#     Its Format SD Card: which disk gets it (ShownDisks.formattable()). An internal install's SD
#     card, listed even with nothing on it mounted (a new or NTFS card); never /home's disk, which on
#     a card boot is the card the system runs from.
#     Its kept cards (patch lines only: the menu needs OGUI's types). Shown again with the same
#     partitions mounted and no disk come or gone, it keeps its cards and reads only their free space
#     again, df in the background: rebuilt at each show, they stalled the settings list as the focus
#     passed Disks (Air X). Kept too long, a swapped or formatted SD card would show the old card's.
#   - 0085 GamepadTarget: which gamepad a composite device presents while a game has the focus. A game's
#     own type (Game settings > Controller: DualSense) when it has one, else the device's own, as
#     OpenGamepadUI first saw it. Read only beside a profile of the game's own, the Controller row did
#     nothing; kept from the game before, one game on Xbox 360 left every game after it there.
#   - 0087 GamepadTarget.default_for: a Steam, GOG or Epic game without a type of its own gets the Xbox
#     360 pad (the DualSense Edge gave XInput-only and Rewired games no input); other apps none. When
#     a game stops with the menus in front every device goes back to its own type, and OGUI's Gamepad
#     Settings saves a game's type only when one is picked (patch lines only: they need OGUI's types).
#   - 0119 StorageHealth: the Disks menu's UFS Disk Health rows, from the UFS health and device
#     descriptors under /sys/bus/platform/devices/*ufs*/. Lifetime A and B in steps of 10% wear,
#     the end of life warning, the 0xMMYY manufacturing date; hidden with no UFS health descriptor
#     (an eMMC), a value it cannot read shown as such.
#   - 0120 ShownDisks.is_ufs: the disks whose card gets the UFS icon, by their /sys/class/block link
#     through the UFS host controller (udisks2 types them as SSDs); not an SD card, a USB disk or an
#     eMMC, and not a disk under the UFS PHY.
#   - 0088 GyroSettings.block: a game's gyro_* settings as the InputPlumber profile's `gyro` block
#     (InputPlumber patch 0007), which LaunchManager adds to the profile it loads (*_gyro.json).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATCHES="$ROOT/packages/opengamepadui/patches"
P0032="$PATCHES/0024-card-art-only-near-the-screen.patch"
P0055="$PATCHES/0043-game-loading-stays-until-the-game-has-focus-with-its-art.patch"
P0053="$PATCHES/0041-launch-manager-reads-a-process-environment-only-while-it-is-new.patch"
P0054="$PATCHES/0042-input-manager-does-not-ask-dbus-whether-inputplumber-runs-on-every-event.patch"
P0060="$PATCHES/0047-launch-manager-a-steam-window-never-takes-the-focus-from-the-game.patch"
P0061="$PATCHES/0048-audio-a-volume-key-press-is-written-once-on-the-5-grid.patch"
P0062="$PATCHES/0049-launch-manager-a-declared-profile-is-its-launchers-apps-a-missing-one-is-passed-over.patch"
P0064="$PATCHES/0051-launch-manager-a-newly-focusable-window-is-told-by-our-own-record.patch"
P0065="$PATCHES/0052-game-page-l1-and-r1-show-the-game-before-or-after.patch"
P0066="$PATCHES/0053-disks-menu-shows-home-and-the-sd-card-only.patch"
P0099="$PATCHES/0085-launch-manager-a-games-own-gamepad-type-and-the-gamepads-own-for-the-rest.patch"

PASS=0; FAIL=0; CASE=""
ok()  { PASS=$((PASS+1)); printf '  ok   %s -- %s\n' "$CASE" "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL %s -- %s\n' "$CASE" "$1"; }

for f in "$P0032" "$P0055" "$P0053" "$P0054" "$P0060" "$P0061" "$P0062" "$P0064" "$P0065" "$P0066" "$P0099"; do [ -f "$f" ] || { echo "missing input: $f" >&2; exit 1; }; done
T="$(mktemp -d)" && [ -d "$T" ] || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$T"' EXIT

# A file the patch adds, as the patch has it: the "+" lines after its "+++ b/<path>" header.
added_file() {
  awk -v path="+++ b/$2" '$0 == path { f = 1; next } f && /^@@/ { next } f && /^\+/ { print substr($0, 2); next } f { exit }' "$1"
}

CASE="card art window (0024)"
GODOT="${RETROFORGE_GODOT:-$(command -v godot || true)}"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  added_file "$P0032" core/ui/components/card_art_window.gd > "$T/card_art_window.gd"
  grep -q '^class_name CardArtWindow$' "$T/card_art_window.gd" \
    && ok "the patch adds core/ui/components/card_art_window.gd" || bad "card_art_window.gd not found in the patch"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$T/project.godot"
  cat > "$T/card_art_test.gd" <<GD
extends SceneTree
# 60 fake cards, 100 px high, in a 300 px ScrollContainer.

const CardArtWindow := preload("res://card_art_window.gd")
var failed := 0


class FakeCard extends Control:
	var loads := 0
	var releases := 0
	var shown := false

	func _enter_tree() -> void:
		var window = CardArtWindow.of(self)
		if window:
			window.add(self)

	func load_art() -> void:
		loads += 1
		shown = true

	func release_art() -> void:
		releases += 1
		shown = false


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func shown(cards: Array) -> Array:
	var out := []
	for i in cards.size():
		if cards[i].shown:
			out.append(i)
	return out


func frames(n := 3) -> void:
	for i in n:
		await process_frame


func _initialize() -> void:
	run()


func run() -> void:
	var holder := Control.new()
	root.add_child(holder)
	var scroll := ScrollContainer.new()
	scroll.size = Vector2(200, 300)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	holder.add_child(scroll)
	var grid := VBoxContainer.new()
	grid.add_theme_constant_override("separation", 0)
	scroll.add_child(grid)
	var cards := []
	for i in 60:
		var card := FakeCard.new()
		card.custom_minimum_size = Vector2(100, 100)
		grid.add_child(card)
		cards.append(card)
	await frames()
	check("only the cards within a screen of the visible part load (rows 0-5 of 60)", shown(cards), range(0, 6))
	scroll.scroll_vertical = 3000
	await frames()
	var now := shown(cards)
	check("scrolled to row 30: the rows within a screen load, edges exclusive",
		[27 in now, 30 in now, 35 in now, 26 in now, 36 in now], [true, true, true, false, false])
	check("and the first rows, past three screens, drop their art", [cards[0].shown, cards[0].releases], [false, 1])
	scroll.scroll_vertical = 2400
	await frames()
	check("rows past a screen but within three keep theirs", [cards[35].shown, cards[35].releases], [true, 0])
	# The engine frees dropped art only as frames are drawn, and nothing else draws one here, as
	# behind a game (the headless window never does).
	var drawn := [0]
	var count_draw := func() -> void: drawn[0] += 1
	RenderingServer.frame_post_draw.connect(count_draw)
	CardArtWindow.of(cards[0]).hidden_release = 0.3
	holder.visible = false
	await create_timer(0.1).timeout
	check("a hidden container (its parent hidden) keeps its art a while", shown(cards).is_empty(), false)
	check("and draws nothing for it yet", drawn[0], 0)
	await create_timer(0.4).timeout
	check("then drops it all", shown(cards), [])
	check("and draws the three frames that free it", drawn[0], 3)
	RenderingServer.frame_post_draw.disconnect(count_draw)  # still connected as Godot exits, it crashes
	holder.visible = true
	await frames()
	check("shown again, the rows on screen load again", 24 in shown(cards), true)
	cards[25].visible = false
	cards[26].visible = false
	await frames()
	scroll.scroll_vertical = 0
	await frames()
	check("hidden cards are skipped and the window still finds its rows", shown(cards).slice(0, 3), [0, 1, 2])
	# A tab built while hidden: its grid never placed its cards (all at 0) until it is shown. Read
	# then, every card looked on screen and all 1,000 loaded at once (Air X, 2026-10-24).
	var holder2 := Control.new()
	holder2.visible = false
	root.add_child(holder2)
	var scroll2 := ScrollContainer.new()
	scroll2.size = Vector2(200, 300)
	scroll2.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	holder2.add_child(scroll2)
	var grid2 := VBoxContainer.new()
	grid2.add_theme_constant_override("separation", 0)
	scroll2.add_child(grid2)
	var cards2 := []
	for i in 60:
		var card := FakeCard.new()
		card.custom_minimum_size = Vector2(100, 100)
		grid2.add_child(card)
		cards2.append(card)
	await frames()
	holder2.visible = true
	await frames(5)
	var loads := 0
	for card in cards2:
		loads += card.loads
	check("a tab built while hidden, then shown: only its first rows ever load, not all 60", [loads, shown(cards2)], [6, range(0, 6)])
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$T" --script res://card_art_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="OGUI_ID cache (0041)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P53="$T/p53"; mkdir -p "$P53"
  added_file "$P0053" core/systems/launcher/ogui_id_cache.gd > "$P53/ogui_id_cache.gd"
  grep -q '^func sweep(pids: PackedInt64Array)' "$P53/ogui_id_cache.gd" \
    && ok "the patch adds core/systems/launcher/ogui_id_cache.gd" || bad "ogui_id_cache.gd not found in the patch"
  grep -q '_ogui_ids.sweep(all_pids)' "$P0053" && ! grep -q '^-.*_ogui_ids' "$P0053" \
    && ok "and check_running() takes its OGUI_ID -> pids map from it" || bad "check_running() does not use the cache"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P53/project.godot"
  cat > "$P53/ogui_id_test.gd" <<GD
extends SceneTree
# A fake /proc: pid -> its environment. read_env() records what is read.

const OguiIdCache := preload("res://ogui_id_cache.gd")
var failed := 0
var envs := {}


func check(what: String, got, want) -> void:
	if str(got) == str(want):
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func read_env(pid: int) -> Dictionary:
	return envs.get(pid, {})


func _initialize() -> void:
	for pid in range(1000, 1300):
		envs[pid] = {"HOME": "/home/player"}
	envs[1100] = {"OGUI_ID": "Hades"}
	envs[1101] = {"OGUI_ID": "Hades", "SteamGameId": "1145360"}
	envs.erase(1102)   # a root process: its environment cannot be read
	var pids := PackedInt64Array(range(1000, 1300))
	var cache = OguiIdCache.new(read_env)
	var got: Dictionary = cache.sweep(pids)
	check("first check: every environment read, the app's processes found by OGUI_ID",
		[cache.reads, got], [300, {"Hades": PackedInt64Array([1100, 1101])}])
	cache.sweep(pids)
	cache.sweep(pids)
	check("a pid is read again in its first 3 checks (a fork that execs with its own environment)", cache.reads, 900)
	var before: int = cache.reads
	for i in 30:
		got = cache.sweep(pids)
	check("then once every 30 checks: 300 reads over 30 checks instead of 9,000, the same map",
		[cache.reads - before, got], [300, {"Hades": PackedInt64Array([1100, 1101])}])
	envs[2000] = {}   # forked, not exec'd yet
	pids.push_back(2000)
	cache.sweep(pids)
	envs[2000] = {"OGUI_ID": "Steam"}   # exec'd as the kept Steam unit
	got = cache.sweep(pids)
	check("a new process that execs with OGUI_ID set by its next check is found", got.get("Steam"), PackedInt64Array([2000]))
	envs[1200] = {"OGUI_ID": "Late"}
	var seen := -1
	for i in 30:
		got = cache.sweep(pids)
		if "Late" in got and seen < 0:
			seen = i
	check("an old process whose environment changes is found within 30 checks", seen >= 0, true)
	got = cache.sweep(PackedInt64Array([1100, 2000]))
	check("processes that have gone are forgotten; the rest keep their OGUI_ID",
		[cache.size(), got], [2, {"Hades": PackedInt64Array([1100]), "Steam": PackedInt64Array([2000])}])
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P53" --script res://ogui_id_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="InputPlumber running cache (0042)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P54="$T/p54"; mkdir -p "$P54"
  added_file "$P0054" core/systems/input/input_plumber_running.gd > "$P54/input_plumber_running.gd"
  grep -q '^func is_running() -> bool:$' "$P54/input_plumber_running.gd" \
    && ok "the patch adds core/systems/input/input_plumber_running.gd" || bad "input_plumber_running.gd not found in the patch"
  # Every per-event call goes through the cache: none of the removed lines' direct calls is added back.
  if grep -q '^-.*input_plumber\.is_running()' "$P0054" && ! grep -q '^+.*input_plumber\.is_running()' "$P0054" \
      && [ "$(grep -c '^+.*input_plumber_running\.is_running()' "$P0054")" -eq 4 ]; then
    ok "both input managers' _input(), is_action_pressed() and the D-Pad check use it"
  else
    bad "a direct input_plumber.is_running() is left in the patched input managers"
  fi
  # The joypad drop comes first in _input(), before the debug message is built.
  awk '/^\+\+\+ b\/core\/systems\/input\/(input|overlay_mode_input)_manager.gd/ { f = 1 } f && /func _input\(event: InputEvent\)/ { inside = 1; next }
       inside && /logger\.debug\("Got input event/ { print (seen ? "first" : "late"); inside = 0; seen = 0 }
       inside && /input_plumber_running\.is_running\(\) and not/ { seen = 1 }' "$P0054" | sort | uniq -c | grep -q '^ *2 first$' \
    && ok "in both _input()s the joypad drop comes before the debug message" || bad "a joypad event still builds the debug message first"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P54/project.godot"
  cat > "$P54/ip_running_test.gd" <<GD
extends SceneTree
# A fake InputPlumberInstance that counts its DBus checks, and a fake clock.

const InputPlumberRunning := preload("res://input_plumber_running.gd")
var failed := 0
var now_ms := 5000


class FakePlumber extends RefCounted:
	signal started
	signal stopped
	var running := true
	var calls := 0

	func is_running() -> bool:
		calls += 1
		return running


func clock() -> int:
	return now_ms


func check(what: String, got, want) -> void:
	if str(got) == str(want):
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func _initialize() -> void:
	var plumber := FakePlumber.new()
	var cache = InputPlumberRunning.new(plumber, clock)
	var answers := []
	for i in 200:
		answers.append(cache.is_running())
		now_ms += 4
	check("200 events in 0.8 s: one DBus check, the same answer", [plumber.calls, answers.count(true)], [1, 200])
	plumber.running = false
	now_ms += 250
	check("a second after the last check it asks again and sees InputPlumber gone", [cache.is_running(), plumber.calls], [false, 2])
	plumber.running = true
	plumber.started.emit()
	check("started: running at once, without asking", [cache.is_running(), plumber.calls], [true, 2])
	plumber.running = false
	plumber.stopped.emit()
	check("stopped: not running at once, without asking", [cache.is_running(), plumber.calls], [false, 2])
	now_ms += 999
	cache.is_running()
	check("the signal's answer counts as a check (next ask a second after it)", plumber.calls, 2)
	now_ms += 1
	cache.is_running()
	check("and then it asks", plumber.calls, 3)
	var plain = InputPlumberRunning.new(FakePlumber.new())
	check("with no clock given it runs on Time.get_ticks_msec()", plain.is_running(), true)
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P54" --script res://ip_running_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="Steam game focus (0047)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P60="$T/p60"; mkdir -p "$P60"
  added_file "$P0060" core/systems/launcher/steam_game_focus.gd > "$P60/steam_game_focus.gd"
  grep -q '^static func may_focus(' "$P60/steam_game_focus.gd" \
    && ok "the patch adds core/systems/launcher/steam_game_focus.gd" || bad "steam_game_focus.gd not found in the patch"
  # Every place OGUI picks a window of a running app asks it: a new window, a newly focusable one,
  # the window focused when focusable windows change, the dropped-focus fallback, and grab_focus().
  [ "$(grep -c '^+.*may_focus(' "$P0060" | tr -d ' ')" -ge 5 ] && grep -q '^+.*newest: int = app.steam_game_window(to)' "$P0060" \
    && ok "new, newly focusable and already focused windows, the fallback and grab_focus() all ask it" \
    || bad "a window choice in launch_manager.gd or running_app.gd does not go through it"
  # Asked inside gamescope's signal, godot-rust refuses the call and any window may have the focus
  # (1,554 panics in one launch, Air X): the choice of a window runs deferred. The focused window
  # that is gone still loses the focus inside the signal: decided later, a check in between has
  # already cleared it and no other app's window gets the screen.
  grep -q '^+.*_focus_focusable_window\.call_deferred(from, to, dropped)' "$P0060" \
    && grep -q '^+func _focus_focusable_window(from: PackedInt64Array, to: PackedInt64Array, dropped: bool) -> void:$' "$P0060" \
    && ok "the choice of a focusable window asks out of gamescope's signal (deferred)" \
    || bad "the focusable-windows handler still chooses inside gamescope's signal"
  ! grep -q '^-.*_xwayland_primary.remove_baselayer_window()' "$P0060" && ! grep -q '^-.*dropped = true' "$P0060" \
    && ok "a focused window that is gone still loses the focus at once" \
    || bad "the focus of a window that is gone is no longer dropped inside the signal"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P60/project.godot"
  cat > "$P60/steam_focus_test.gd" <<GD
extends SceneTree
# Window 10: Steam's desktop window. 20 and 30: the game's (a process with its SteamGameId). 40: another
# window of the app's, neither Steam's nor the game's.

const SteamGameFocus := preload("res://steam_game_focus.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func _init() -> void:
	var steam := PackedInt64Array([10])
	var game := PackedInt64Array([20])
	var all := PackedInt64Array([10, 20, 40])
	check("no game window: none", SteamGameFocus.game_window(all, all, PackedInt64Array(), steam), -1)
	check("the game's window once gamescope can focus it", SteamGameFocus.game_window(all, all, game, steam), 20)
	check("not before", SteamGameFocus.game_window(all, PackedInt64Array([10, 40]), game, steam), -1)
	check("the newest of the game's windows",
		SteamGameFocus.game_window(PackedInt64Array([10, 20, 30]), PackedInt64Array([10, 20, 30]), PackedInt64Array([20, 30]), steam), 30)
	check("a Steam window is never the game's",
		SteamGameFocus.game_window(PackedInt64Array([10, 20]), PackedInt64Array([10, 20]), PackedInt64Array([10, 20]), steam), 20)
	check("while the game has a window, Steam's never gets the focus", SteamGameFocus.may_focus(10, 20, steam), false)
	check("the game's window does", SteamGameFocus.may_focus(20, 20, PackedInt64Array()), true)
	check("and another window of the app that is not Steam's", SteamGameFocus.may_focus(40, 20, PackedInt64Array()), true)
	check("before the game has a window, Steam's does (its launch dialogs, a prompt)", SteamGameFocus.may_focus(10, -1, steam), true)
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P60" --script res://steam_focus_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="loading art (0043)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P55="$T/p55"; mkdir -p "$P55"
  added_file "$P0055" core/ui/common/game/loading_art.gd > "$P55/loading_art.gd"
  grep -q '^static func pick(' "$P55/loading_art.gd" \
    && ok "the patch adds core/ui/common/game/loading_art.gd" || bad "loading_art.gd not found in the patch"
  # The three are asked for at once, not one after the other, and a library says what runs a launch.
  grep -q '^+		_load_banner(app, item)$' "$P0055" && grep -q '^+		_load_logo(app, item)$' "$P0055" && grep -q '^+	_load_icon(app)$' "$P0055" \
    && ! grep -q '^+	var \(banner\|logo\)_texture: Texture2D = await' "$P0055" \
    && ok "the banner, the logo and the icon are asked for at once" || bad "the art is still asked for one piece after another"
  # With art up the big spinner goes and a round one turns above "Starting...": never a still screen.
  grep -q '^+	spinner.visible = false$' "$P0055" && grep -q '^+	_fade(throbber, true)$' "$P0055" \
    && grep -q '^+\[node name="Throbber" type="Control" parent="."\]$' "$P0055" && grep -q '^+script = ExtResource("4_ring")$' "$P0055" \
    && ok "a screen with art turns a round spinner above the text" || bad "a screen with art has no round spinner"
  # Placed once the text is laid out: on the first launch art can be found in the frame the screen
  # first shows, and the spinner went to the top left of the screen (Air X).
  grep -A1 '^+func _place_throbber() -> void:$' "$P0055" | grep -q '^+	await get_tree().process_frame$' \
    && ! grep -q '_place_throbber.call_deferred()' "$P0055" \
    && ok "the spinner is placed once the text is laid out" || bad "the spinner is placed before the text is laid out"
  added_file "$P0055" core/ui/common/game/loading_ring.gd > "$P55/loading_ring.gd"
  grep -q '^+func get_launcher_icon(_item: LibraryLaunchItem) -> String:$' "$P0055" \
    && ok "Library.get_launcher_icon() is there for a library to override" || bad "no Library.get_launcher_icon()"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P55/project.godot"
  # RPCS3's own icon: an SVG whose size is in pt, with a 4096 viewBox
  printf '<svg height="256pt" viewBox="0 0 4096 4096" width="256pt" xmlns="http://www.w3.org/2000/svg"><rect width="4096" height="4096" rx="800" fill="#5040c0"/></svg>\n' > "$P55/rpcs3.svg"
  cat > "$P55/loading_art_test.gd" <<GD
extends SceneTree

const LoadingArt := preload("res://loading_art.gd")
const LoadingRing := preload("res://loading_ring.gd")
const A := LoadingArt.Art
const S := LoadingArt.Screen
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func _init() -> void:
	check("banner and logo: the banner (the logo on it)", LoadingArt.pick(A.FOUND, A.FOUND, A.FOUND, true), S.BANNER)
	check("banner, no logo: the banner (the name on it)", LoadingArt.pick(A.FOUND, A.NONE, A.NONE, true), S.BANNER)
	check("logo while the banner is still coming: the logo", LoadingArt.pick(A.PENDING, A.FOUND, A.FOUND, true), S.LOGO)
	check("logo, no banner: the logo", LoadingArt.pick(A.NONE, A.FOUND, A.NONE, false), S.LOGO)
	check("only the icon, the game's art still coming: OGUI's screen for ICON_WAIT_S",
		[LoadingArt.pick(A.PENDING, A.PENDING, A.FOUND, false), LoadingArt.pick(A.PENDING, A.NONE, A.FOUND, false)], [S.PLAIN, S.PLAIN])
	check("only the icon, after ICON_WAIT_S: the icon", LoadingArt.pick(A.PENDING, A.PENDING, A.FOUND, true), S.ICON)
	check("the game has no art: the icon at once", LoadingArt.pick(A.NONE, A.NONE, A.FOUND, false), S.ICON)
	check("nothing: OGUI's own screen", [LoadingArt.pick(A.NONE, A.NONE, A.NONE, true), LoadingArt.pick(A.PENDING, A.PENDING, A.PENDING, true)], [S.PLAIN, S.PLAIN])
	check_orders()
	# 1920x1080 (the Air X's window), and 1280x720
	var hd := Vector2(1920, 1080)
	var sd := Vector2(1280, 720)
	check("banner: Steam's 1920x620 hero (JPEG, 1.74x) is sharp", LoadingArt.blur_banner(Vector2(1920, 620), hd, true), false)
	check("banner: GOG's 1600x900 and a 1280x720 fan art are sharp",
		[LoadingArt.blur_banner(Vector2(1600, 900), hd, true), LoadingArt.blur_banner(Vector2(1280, 720), hd, true)], [false, false])
	check("banner: a PS2 640x448 PNG screenshot (2.4x) is sharp, a JPEG one blurred",
		[LoadingArt.blur_banner(Vector2(640, 448), hd, false), LoadingArt.blur_banner(Vector2(640, 448), hd, true)], [false, true])
	check("banner: a PS1 320x240 screenshot (4.5x) is blurred, even lossless", LoadingArt.blur_banner(Vector2(320, 240), hd, false), true)
	check("banner: 3x lossless is still sharp", LoadingArt.blur_banner(Vector2(640, 360), hd, false), false)
	check("banner: no size, nothing to blur", LoadingArt.blur_banner(Vector2.ZERO, hd, true), false)
	var shot := Image.create(320, 240, false, Image.FORMAT_RGBA8)
	shot.fill(Color.ORANGE)
	var soft := LoadingArt.blurred(shot)
	check("blurred: the shape kept, its colours kept, small", [soft.get_size(), soft.get_format(), soft.get_pixel(128, 96).to_html(false) == Color.ORANGE.to_html(false)],
		[Vector2i(256, 192), Image.FORMAT_RGB8, true])
	var box := Vector2(0.6, 0.35) * hd
	check("logo: a 640x200 wheel is drawn at 1.25x at most", LoadingArt.logo_size(Vector2(640, 200), box, hd), Vector2(800, 250))
	check("logo: a 2000x500 one is shrunk into its box", LoadingArt.logo_size(Vector2(2000, 500), box, hd), Vector2(1152, 288))
	check("logo: a 250x80 one goes up to a fifth of the width", LoadingArt.logo_size(Vector2(250, 80), box, hd).round(), Vector2(384, 123))
	check("logo: a 150x50 one is too small even at 2x: none", LoadingArt.logo_size(Vector2(150, 50), box, hd), Vector2.ZERO)
	check("logo: a tall 300x600 one fills the box's height, narrow as it is", LoadingArt.logo_size(Vector2(300, 600), box, hd), Vector2(189, 378))
	check("logo: Half-Life 2's 640x50 is drawn 800x63", LoadingArt.logo_size(Vector2(640, 50), box, hd).round(), Vector2(800, 63))
	check("icon: a 512 px bitmap is drawn a quarter of the height", [LoadingArt.icon_size(Vector2(512, 512), hd, false), LoadingArt.icon_size(Vector2(512, 512), sd, false)],
		[Vector2(270, 270), Vector2(180, 180)])
	check("icon: a 128 px bitmap is enlarged 1.5x at most", LoadingArt.icon_size(Vector2(128, 128), hd, false), Vector2(192, 192))
	check("icon: a 64 px bitmap is not used, an SVG of any size is", [LoadingArt.icon_size(Vector2(64, 64), hd, false), LoadingArt.icon_size(Vector2(48, 48), hd, true)],
		[Vector2.ZERO, Vector2(270, 270)])
	check("svg size: width and height in pt (RPCS3), in px, plain", [
		LoadingArt.svg_size('<svg height="256pt" viewBox="0 0 4096 4096" width="256pt">').round(),
		LoadingArt.svg_size("<?xml version='1.0'?><svg xmlns='x' width='64px' height='32px'>"),
		LoadingArt.svg_size('<svg width="48" height="48">')], [Vector2(341, 341), Vector2(64, 32), Vector2(48, 48)])
	check("svg size: a percentage or nothing: the viewBox; neither: none", [
		LoadingArt.svg_size('<svg width="100%" height="100%" viewBox="0 0 512 256">'),
		LoadingArt.svg_size('<svg viewBox="0,0,24,24">'), LoadingArt.svg_size('<svg>'), LoadingArt.svg_size("not svg")],
		[Vector2(512, 256), Vector2(24, 24), Vector2.ZERO, Vector2.ZERO])
	check_icons(hd)


## The ring needs the tree running (the root is in it only after the first frame): its _ready()
## follows its visibility
func _initialize() -> void:
	await process_frame
	check_ring()
	quit(1 if failed else 0)


## The round spinner turns once a second and runs only while it is shown: a hidden one costs nothing.
func check_ring() -> void:
	var ring: Control = LoadingRing.new()
	ring.visible = false
	root.add_child(ring)
	check("ring: hidden, it does not run", ring.is_processing(), false)
	ring.visible = true
	check("ring: shown, it runs", ring.is_processing(), true)
	ring._process(0.25)
	check("ring: a quarter of a second turns it a quarter", is_equal_approx(ring._angle, TAU / 4), true)
	ring.visible = false
	check("ring: hidden again, it stops", ring.is_processing(), false)
	check("ring: 60 redraws a second unless told otherwise", ring.rate, 60.0)
	ring.queue_free()


## Whatever order the art settles in, and whenever the icon's wait ends: once art is up the screen only
## moves up the list (banner, logo, icon), never back to OGUI's own.
func check_orders() -> void:
	var outcomes := [A.FOUND, A.NONE]
	var orders := [[0, 1, 2], [0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]]
	var bad := []
	for b in outcomes:
		for l in outcomes:
			for i in outcomes:
				for order in orders:
					for wait_at in 4:
						var art := [A.PENDING, A.PENDING, A.PENDING]
						var waited := false
						var last: int = S.PLAIN
						var final := [b, l, i]
						for step in 4:
							if step == wait_at:
								waited = true
							if step < 3:
								art[order[step]] = final[order[step]]
							var screen := LoadingArt.pick(art[0], art[1], art[2], waited)
							if screen > last and last != S.PLAIN:
								bad.append([final, order, wait_at, last, screen])
							last = mini(last, screen) if last != S.PLAIN else screen
	check("every arrival order and icon wait, every outcome: once art is up the screen never goes back", bad, [])


## The icon files as they come from the AppImages: ARMSX2's opaque 512 px PNG tile, RPCS3's SVG
func check_icons(screen: Vector2) -> void:
	var tile := Image.create(512, 512, false, Image.FORMAT_RGBA8)
	tile.fill(Color(0.1, 0.1, 0.5))
	tile.save_png("res://tile.png")
	var small := Image.create(64, 64, false, Image.FORMAT_RGBA8)
	small.fill(Color.WHITE)
	small.save_png("res://small.png")
	var png := LoadingArt.load_icon(ProjectSettings.globalize_path("res://tile.png"), screen)
	check("icon: ARMSX2's 512 px tile is drawn 270 px, its square corners rounded",
		[png.get_size() if png else null, png.get_pixel(0, 0).a if png else -1.0, png.get_pixel(135, 0).a if png else -1.0, png.get_pixel(135, 135).a if png else -1.0],
		[Vector2i(270, 270), 0.0, 1.0, 1.0])
	var svg := LoadingArt.load_icon(ProjectSettings.globalize_path("res://rpcs3.svg"), screen)
	check("icon: RPCS3's SVG (256pt, 4096 viewBox) is drawn 270 px, its own rounded corners kept",
		[svg.get_size() if svg else null, svg.get_pixel(135, 135).a if svg else -1.0], [Vector2i(270, 270), 1.0])
	check("icon: a 64 px bitmap, or no file: none",
		[LoadingArt.load_icon(ProjectSettings.globalize_path("res://small.png"), screen), LoadingArt.load_icon("/nonexistent/icon.png", screen)], [null, null])
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P55" --script res://loading_art_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="volume key step (0048)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P61="$T/p61"; mkdir -p "$P61"
  added_file "$P0061" core/global/volume_step.gd > "$P61/volume_step.gd"
  grep -q '^static func next(' "$P61/volume_step.gd" \
    && ok "the patch adds core/global/volume_step.gd" || bad "volume_step.gd not found in the patch"
  # The keys go through it, and a slider shown a level does not write it back (both menus).
  [ "$(grep -c '^+.*audio_manager.call_deferred("step_volume", -\{0,1\}1)' "$P0061" | tr -d ' ')" -eq 4 ] \
    && ! grep -q '^+.*set_volume.*VOLUME.RELATIVE' "$P0061" \
    && ok "both input managers' volume keys call step_volume()" || bad "a volume key still makes a relative change"
  [ "$(grep -c '^+	if _showing_volume:$' "$P0061" | tr -d ' ')" -eq 2 ] \
    && ok "neither menu writes back a level it is shown" || bad "a volume slider still writes back the level it is shown"
  mkdir -p "$P61/core/global"; mv "$P61/volume_step.gd" "$P61/core/global/"
  added_file "$P0061" core/global/volume_curve.gd > "$P61/core/global/volume_curve.gd"
  grep -q '^+const volume_limit := "1.0"$' "$P0061" \
    && ok "nothing sets a volume above 100" || bad "AudioManager's limit is not 1.0"
  RP5="$ROOT/rootfs/overlay/usr/lib/retroforge/devices/retroid-pocket-5.conf"
  CURVE="$(sed -n 's/^RETROFORGE_VOLUME_CURVE_SPEAKER="\(.*\)"$/\1/p' "$RP5")"
  HP_CURVE="$(sed -n 's/^RETROFORGE_VOLUME_CURVE_HEADPHONES="\(.*\)"$/\1/p' "$RP5")"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P61/project.godot"
  cat > "$P61/volume_step_test.gd" <<GD
extends SceneTree

const VolumeStep := preload("res://core/global/volume_step.gd")
const VolumeCurve := preload("res://core/global/volume_curve.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func _init() -> void:
	check("up from a step: the next", roundi(VolumeStep.next(8 / 15.0, 1) * 15), 9)
	check("down from a step: the one before", roundi(VolumeStep.next(8 / 15.0, -1) * 15), 7)
	check("up from between steps: the one above", roundi(VolumeStep.next(0.50, 1) * 15), 8)
	check("down from between steps: the one below", roundi(VolumeStep.next(0.50, -1) * 15), 7)
	check("never below silence", VolumeStep.next(0.0, -1), 0.0)
	check("never above full", VolumeStep.next(1.0, 1), 1.0)
	check("from above full, up: full", VolumeStep.next(1.55, 1), 1.0)
	check("from above full, down: one step below full", roundi(VolumeStep.next(1.55, -1) * 15), 14)
	check("a level above full reads as full", VolumeCurve.from_system(1.55, PackedVector2Array()), 1.0)
	for text in ["", "20:-40", "20:-40 x", "20:-40 10:-50", "20:-40 60:-50"]:
		check("no curve from '%s'" % text, VolumeCurve.parse(text).size(), 0)
	var speaker := VolumeCurve.parse("$CURVE")
	check("the Pocket 5's speaker curve is read whole", speaker.size(), 17)
	check("its headphone curve too", VolumeCurve.parse("$HP_CURVE").size(), 4)
	check("stock's 20 % is -29.91 dB", snappedf(60 * log(VolumeCurve.to_system(0.2, speaker)) / log(10), 0.01), -29.91)
	check("silence is silence", VolumeCurve.to_system(0.0, speaker), 0.0)
	check("full is full", VolumeCurve.to_system(1.0, speaker), 1.0)
	# Fifteen presses each way, each read back through wpctl's two decimals.
	for curve: PackedVector2Array in [PackedVector2Array(), speaker, VolumeCurve.parse("$HP_CURVE")]:
		for direction in [1, -1]:
			var level := 0.0 if direction > 0 else 1.0
			var seen := []
			for i in 15:
				level = VolumeStep.next(level, direction)
				level = VolumeCurve.from_system(("%.2f" % VolumeCurve.to_system(level, curve)).to_float(), curve)
				seen.append(roundi(level * 15))
			check("fifteen presses %s, %d-point curve" % ["up" if direction > 0 else "down", curve.size()], seen,
				range(1, 16) if direction > 0 else range(14, -1, -1))
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P61" --script res://volume_step_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="declared profile owner (0049)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P62="$T/p62"; mkdir -p "$P62"
  added_file "$P0062" core/systems/launcher/declared_profile.gd > "$P62/declared_profile.gd"
  grep -q '^static func applies(' "$P62/declared_profile.gd" \
    && ok "the patch adds core/systems/launcher/declared_profile.gd" || bad "declared_profile.gd not found in the patch"
  grep -q '^+.*DeclaredProfile.applies(declarer_id, app != null' "$P0062" && grep -q '^+	var declared := _get_declared_profile(app)$' "$P0062" \
    && ok "the declared profile is asked for the focused app" || bad "the declared profile is still loaded for any app"
  # A game profile that is gone is passed over before it is asked for (nothing was loaded: no input).
  grep -q '^+	if not profile_path.is_empty() and not (profile_path.ends_with(".json") and FileAccess.file_exists(profile_path)):$' "$P0062" \
    && ok "a game's own profile that is gone is passed over" || bad "a missing game profile is still asked for"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P62/project.godot"
  cat > "$P62/declared_profile_test.gd" <<GD
extends SceneTree
# applies(declarer's OGUI_ID, an app has the focus, its OGUI_ID, OpenGamepadUI started it)

const DeclaredProfile := preload("res://declared_profile.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func _init() -> void:
	check("the emulator its launcher started", DeclaredProfile.applies("shadowdemo", true, "shadowdemo", true), true)
	check("not a game started beside it", DeclaredProfile.applies("shadowdemo", true, "Hollow Knight", true), false)
	check("not an app OpenGamepadUI took up beside it", DeclaredProfile.applies("shadowdemo", true, "", false), false)
	check("not when OpenGamepadUI cannot name the focused app", DeclaredProfile.applies("shadowdemo", false, "", false), false)
	check("a launcher started elsewhere: the app OpenGamepadUI did not start", DeclaredProfile.applies("", true, "", false), true)
	check("and the app it cannot name", DeclaredProfile.applies("", false, "", false), true)
	check("but not a game OpenGamepadUI started", DeclaredProfile.applies("", true, "Hollow Knight", true), false)
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P62" --script res://declared_profile_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="focus offers (0051)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P64="$T/p64"; mkdir -p "$P64"
  added_file "$P0064" core/systems/launcher/focus_offers.gd > "$P64/focus_offers.gd"
  grep -q '^static func fresh(' "$P64/focus_offers.gd" \
    && ok "the patch adds core/systems/launcher/focus_offers.gd" || bad "focus_offers.gd not found in the patch"
  # The handler no longer asks the signal's "from" list, and a window focused as it is first listed
  # is recorded, so it is not given the focus a second time later.
  grep -q '^-			if window in from or not window in app.window_ids:$' "$P0064" && grep -q '^+		for window in fresh:$' "$P0064" \
    && ok "a newly focusable window is told by the record, not by the signal's from list" \
    || bad "the handler still tells a newly focusable window by the signal's from list"
  grep -q '^+				_focus_offered.append(window)$' "$P0064" \
    && ok "a window focused as it is first listed is recorded" || bad "switch_to_new_window does not record the window it focuses"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P64/project.godot"
  cat > "$P64/focus_offers_test.gd" <<GD
extends SceneTree
# gamescope's list: window id, app id, pid for each window. 67108865: Hollow Knight's window (the same
# id at every launch), 23068679: the emulator's.

const FocusOffers := preload("res://focus_offers.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func ids(a: Array) -> PackedInt64Array:
	return PackedInt64Array(a)


func _init() -> void:
	var both := ids([67108865, 367520, 126829, 23068679, 212526005, 125947])
	check("the list's window ids, without app ids and pids", FocusOffers.windows(both), ids([67108865, 23068679]))
	check("a list that is not in threes is taken as it is", FocusOffers.windows(ids([5, 6])), ids([5, 6]))
	check("an empty list has none", FocusOffers.windows(ids([])), ids([]))
	var emulator := ids([23068679])
	var game := ids([67108865])
	var known := ids([23068679, 67108865, 33554434])
	# The emulator has the screen; the game's window becomes focusable. The signal's from list
	# already had it: only the record says it is new.
	check("a window gamescope lists that was not offered the focus is new", FocusOffers.fresh(ids([67108865, 23068679]), known, emulator), game)
	check("in gamescope's order when there are several", FocusOffers.fresh(ids([67108865, 23068679]), known, ids([])), ids([67108865, 23068679]))
	check("one already offered is not", FocusOffers.fresh(ids([67108865, 23068679]), known, ids([67108865, 23068679])), ids([]))
	check("a window no app has listed yet is not offered", FocusOffers.fresh(ids([67108865, 23068679]), emulator, emulator), ids([]))
	check("nor remembered, so it is new once its app lists it",
		FocusOffers.fresh(ids([67108865, 23068679]), known, FocusOffers.remember(ids([67108865, 23068679]), emulator)), game)
	var record := FocusOffers.remember(ids([67108865, 23068679]), known)
	check("the record holds the apps' focusable windows", record, ids([67108865, 23068679]))
	# The game ends: its window leaves the list. The next launch's window gets the same id.
	record = FocusOffers.remember(ids([23068679]), known)
	check("a window gamescope can no longer focus is forgotten", record, emulator)
	check("so the next launch's window with that id is new again", FocusOffers.fresh(ids([67108865, 23068679]), known, record), game)
	check("an empty list forgets all", FocusOffers.remember(ids([]), known), ids([]))
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P64" --script res://focus_offers_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="game beside (0052)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P65="$T/p65"; mkdir -p "$P65"
  added_file "$P0065" core/ui/card_ui/launch/game_beside.gd > "$P65/game_beside.gd"
  grep -q '^static func beside(' "$P65/game_beside.gd" \
    && ok "the patch adds core/ui/card_ui/launch/game_beside.gd" || bad "game_beside.gd not found in the patch"
  # The page takes L1 and R1 (OGUI's tab actions) only while it is the menu shown, and the library's
  # tab header, which has them in the library, is left alone.
  grep -q '^+	var step := int(event.is_action_pressed("ogui_tab_right")) - int(event.is_action_pressed("ogui_tab_left"))$' "$P0065" \
    && [ "$(grep -c '^+	set_process_input(false)$' "$P0065" | tr -d ' ')" -eq 2 ] \
    && ok "the game page steps on L1 and R1, and only while it is shown" || bad "the game page does not take L1 and R1, or takes them while hidden"
  ! grep -q '^diff --git a/core/ui/components/tabs_header' "$P0065" \
    && ok "the tab header's own script is untouched: L1 and R1 still change tab in the library" || bad "the patch touches the tab header's script"
  # The header fades out for a moment after the library is left and took an R1 pressed then (the
  # library changed tab behind the page, Air X): its input stops with the library.
  grep -q '^+	tabs_container.set_process_input(false)$' "$P0065" && grep -q '^+	tabs_container.set_process_input(true)$' "$P0065" \
    && ok "the library's tabs give up L1 and R1 as the library is left and take them back when it is entered" \
    || bad "the library's tabs still take L1 and R1 while they fade out"
  # The bottom bar names the two buttons, hidden until the page says a game is that way, and the
  # page says so each time it shows a game and takes them away as it is left.
  grep -q '^+func show_game_steps(previous: bool, next: bool) -> void:$' "$P0065" \
    && [ "$(grep -c '^+visible = false$' "$P0065" | tr -d ' ')" -eq 2 ] \
    && grep -q '^+text = "Previous"$' "$P0065" && grep -q '^+text = "Next"$' "$P0065" \
    && ok "the bottom bar has Previous and Next, hidden until asked for" || bad "the bottom bar's Previous and Next are missing or shown everywhere"
  grep -q '^+	_hint_steps(true)$' "$P0065" && grep -q '^+	_hint_steps(false)$' "$P0065" \
    && ok "the page shows them with each game and hides them as it is left" || bad "the page does not show or does not hide the bottom bar's hints"
  # Two games' art can load at once now: the one no longer shown must not set its art.
  [ "$(grep -c '^+	if launcher_state.data.get("item") != library_item:$' "$P0065" | tr -d ' ')" -eq 2 ] \
    && ok "art that arrives for a game no longer shown is dropped" || bad "a late logo or banner can still land on another game's page"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P65/project.godot"
  cat > "$P65/game_beside_test.gd" <<GD
extends SceneTree
# Home's row: a spacer, the games' cards, the Library card, a spacer. A game is any object here.

const GameBeside := preload("res://game_beside.gd")
var failed := 0


class FakeCard extends Control:
	var library_item: Object


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func card(row: Array, game: Object) -> FakeCard:
	var c := FakeCard.new()
	c.library_item = game
	row.append(c)
	return c


func _init() -> void:
	var games := []
	for i in 8:
		games.append(RefCounted.new())
	var row := [Control.new()]
	var cards := []
	for i in 4:
		cards.append(card(row, games[i]))
	row.append(Control.new())  # the Library card: no game
	row.append(Control.new())
	check("R1: the game after", GameBeside.beside(row, games[0], 1), cards[1])
	check("L1: the game before", GameBeside.beside(row, games[1], -1), cards[0])
	check("L1 on the first game: none (the spacer is no game)", GameBeside.beside(row, games[0], -1), null)
	check("R1 on the last game: none (the Library card is no game)", GameBeside.beside(row, games[3], 1), null)
	check("a game with no card in the row: none", GameBeside.beside(row, games[7], 1), null)
	check("no game: none", GameBeside.beside(row, null, 1), null)
	cards[2].visible = false
	check("a card a search has hidden is passed over", GameBeside.beside(row, games[1], 1), cards[3])
	check("in both directions", GameBeside.beside(row, games[3], -1), cards[1])
	check("and has no neighbours itself", GameBeside.beside(row, games[2], 1), null)
	cards[2].visible = true
	cards[1].queue_free()
	check("a card being removed is passed over", GameBeside.beside(row, games[0], 1), cards[2])
	# A library grid, six cards to a row: the order its cards are laid out in.
	var grid := []
	var grid_cards := []
	for i in 8:
		grid_cards.append(card(grid, games[i]))
	check("R1 at the end of a grid's row: the first game of the next row", GameBeside.beside(grid, games[5], 1), grid_cards[6])
	check("L1 at the start of a row: the last game of the row above", GameBeside.beside(grid, games[6], -1), grid_cards[5])
	check("card_of: the game's card", GameBeside.card_of(grid, games[4]), grid_cards[4])
	check("card_of: none for a game not there", GameBeside.card_of(row, games[6]), null)
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P65" --script res://game_beside_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="shown disks (0053)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P66="$T/p66"; mkdir -p "$P66"
  added_file "$P0066" core/systems/disks/shown_disks.gd > "$P66/shown_disks.gd"
  grep -q '^static func partitions(' "$P66/shown_disks.gd" \
    && ok "the patch adds core/systems/disks/shown_disks.gd" || bad "shown_disks.gd not found in the patch"
  # The menu builds from ShownDisks, not from udisks2's unprotected devices (which leave out the disk
  # holding /home and are read over D-Bus partition by partition), and a drive card shows only the
  # partitions it is given.
  grep -q '^+	var shown := ShownDisks.partitions(ShownDisks.read_file("/proc/self/mountinfo"))$' "$P0066" \
    && grep -q '^-	_on_drives_updated(udisks2.get_unprotected_devices())$' "$P0066" \
    && ! grep -q '^+.*get_unprotected_devices' "$P0066" \
    && ok "the menu shows what ShownDisks names, without udisks2's unprotected devices" \
    || bad "the menu still builds from udisks2's unprotected devices"
  grep -q '^+		if not shown_partitions.is_empty() and partition.dbus_path not in shown_partitions:$' "$P0066" \
    && ok "a drive card shows only the partitions it is given" || bad "a drive card still shows every partition"
  grep -q '^+		partition_card.setup(partition, shown_partitions.get(partition.dbus_path, ""))$' "$P0066" \
    && grep -q '^+		mounts = PackedStringArray(\[main_mount\])$' "$P0066" \
    && ok "a partition card shows its main mount point alone, not udisks2's bind mounts" \
    || bad "a partition card still lists every bind mount (/opt, /root, /var/log, ...)"
  grep -q '^+		card.size_label.text = space$' "$P0066" \
    && ok "a mounted partition's size is its free space of its size" || bad "a partition card shows no free space"
  # An SD card is mounted after udisks2 reports it, with no signal: the mount table is read at each show.
  grep -q '^-	if not _stale or not is_visible_in_tree():$' "$P0066" && ! grep -q '^+.*_stale' "$P0066" \
    && ok "the menu reads the mount table again each time it is shown" || bad "the menu keeps cards built before an SD card was mounted"
  grep -q '^+	if _built and shown == _shown:$' "$P0066" \
    && grep -q '^+		_mounts_timer.stop()$' "$P0066" && grep -q '^+	_mounts_timer.start()$' "$P0066" \
    && ok "and while it is shown, so a card mounted then (inserted, or formatted here) appears" \
    || bad "a card mounted while the menu is shown stays missing until it is shown again"
  # Shown again, the menu keeps its cards while they are up to date, and runs df in the background.
  grep -q '^+	if _built and shown == _shown:$' "$P0066" \
    && ! grep -q '^-	udisks2.unprotected_devices_updated.connect(_on_devices_updated)$' "$P0066" \
    && awk '/^\+func _on_devices_updated\(/ { f = 1; next } f && /^\+	_built = false$/ { found = 1 } { f = 0 } END { exit !found }' "$P0066" \
    && ok "the cards are rebuilt only when the mount table names other partitions or a disk came or went" \
    || bad "the cards are rebuilt on every show, or a swapped card keeps the old card's"
  grep -q '^+	if not _refresh() and is_visible_in_tree():$' "$P0066" && grep -q '^+		_update_space()$' "$P0066" \
    && ok "a show that keeps them reads their free space again" || bad "kept cards show stale free space"
  grep -q '^+	var cmd := Command.create("df", ShownDisks.df_args(card.main_mount))$' "$P0066" \
    && ! grep -q '^+.*OS.execute' "$P0066" && grep -q '^+	if not space.is_empty() and is_instance_valid(card):$' "$P0066" \
    && ok "df runs in the background (Command), not on the menu's frame, and a card gone meanwhile is left alone" \
    || bad "df runs on the main thread, or writes into a freed card"
  awk '/^\+	_built = false$/ { f = 1; next } f && /^\+	_refresh\(\)$/ { found = 1 } { f = 0 } END { exit !found }' "$P0066" \
    && ok "a format rebuilds them (the card comes back under its old names)" || bad "a formatted card keeps its old cards"
  # The button is the drive card's own, shown under the card ShownDisks says may be formatted,
  # and the menu runs the format (the card is rebuilt under it), confirmed first, not rebuilt meanwhile.
  grep -q '^+	var rom_card := ShownDisks.formattable(device_path.get_file(), shown_partitions)$' "$P0066" \
    && grep -q '^+	if not rom_card and steam_disks.format_capable:$' "$P0066" \
    && ok "Format SD Card shows on the card ShownDisks.formattable() names, and on no other disk" \
    || bad "the Format button is not tied to ShownDisks.formattable()"
  grep -q '^+		drive_card.format_rom_card.connect(_format_rom_card)$' "$P0066" \
    && grep -q '^+	if await dialog.choice_selected:$' "$P0066" \
    && grep -qF '+const FORMAT_ARGS: Array[String] = ["--exfat", "--skip-validation", "--label", "RETROFORGE"]' "$P0066" \
    && ok "the menu confirms, then runs retroforge-format-sdcard --exfat" || bad "the format is not confirmed or not run as exFAT"
  grep -q '^+	if _formatting:$' "$P0066" && grep -q '^+	_formatting = false$' "$P0066" \
    && ok "and does not rebuild the cards while the card is unmounted under it" || bad "the cards are rebuilt mid-format"

  # Fake /sys and /dev. part <disk> <partition> <host path>: a partition in sysfs, its class/block link
  # relative like the kernel's. disk <disk> [SD|MMC]: a disk, with the MMC core's type for mmcblk.
  SYS="$P66/sys"; DEV="$P66/dev"; mkdir -p "$SYS/block" "$SYS/class/block" "$DEV/disk/by-partlabel"
  disk() {
    mkdir -p "$SYS/devices/$1/block/$1"
    ln -s "../devices/$1/block/$1" "$SYS/block/$1"
    ln -s "../../devices/$1/block/$1" "$SYS/class/block/$1"
    if [ -n "${2:-}" ]; then mkdir -p "$SYS/devices/$1/device"; echo "$2" > "$SYS/devices/$1/device/type"
      ln -s ../../device "$SYS/devices/$1/block/$1/device"; fi
  }
  part() {
    mkdir -p "$SYS/devices/$1/block/$1/$2"; echo "${2##*[a-z]}" > "$SYS/devices/$1/block/$1/$2/partition"
    ln -s "../../devices/$1/block/$1/$2" "$SYS/class/block/$2"
  }
  disk sda; for n in 1 2 17; do part sda sda$n; done      # UFS LUN 0: the vendor's, and an install's /home
  disk sde; part sde sde4                                 # UFS LUN 4: firmware
  disk mmcblk0 MMC; part mmcblk0 mmcblk0p70               # SM6115 eMMC: an install's /home
  disk mmcblk1 SD; for n in 1 2 8; do part mmcblk1 mmcblk1p$n; done   # SD card
  ln -s ../../sda17 "$DEV/disk/by-partlabel/retroforge-home"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P66/project.godot"
  cat > "$P66/shown_disks_test.gd" <<GD
extends SceneTree

const ShownDisks := preload("res://shown_disks.gd")
const SYS := "$SYS"
const DEV := "$DEV"
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


## mountinfo lines for "<device> <mount point>" pairs, each mounting its filesystem's root.
func shown(mounts: Array) -> Dictionary:
	var lines := []
	for m in mounts:
		var f: PackedStringArray = m.split(" ")
		lines.append("%d 1 0:0 / %s rw shared:1 - %s %s rw" % [lines.size() + 30, f[1], f[2], f[0]])
	return ShownDisks.partitions("\n".join(lines) + "\n", SYS, DEV)


func _init() -> void:
	var common := ["proc /proc proc", "tmpfs /tmp tmpfs", "overlay /etc overlay"]
	# Booted from the SD card: its root, ESP and /home are all on it.
	check("a card boot: /home's partition alone, not the card's system partitions",
		shown(common + ["/dev/mmcblk1p2 / erofs", "/dev/mmcblk1p1 /esp vfat",
			"/dev/mmcblk1p8 /home ext4"]), {"mmcblk1": {"mmcblk1p8": "/home"}})
	# Installed on UFS, an SD card mounted for the player (and bound for the network share).
	var ufs := common + ["/dev/sda2 / erofs", "/dev/sda1 /esp vfat",
		"/dev/sde4 /usr/lib/firmware/qcom vfat", "/dev/sda17 /home ext4"]
	check("a UFS install: /home's partition, then the SD card's at its own mount, not the share's bind",
		shown(ufs + ["/dev/mmcblk1p1 /run/media/player/GAMES exfat",
			"/dev/mmcblk1p1 /run/retroforge/sdcard exfat"]),
		{"sda": {"sda17": "/home"}, "mmcblk1": {"mmcblk1p1": "/run/media/player/GAMES"}})
	check("the order is /home's disk first whatever the mount order",
		shown(["/dev/mmcblk1p1 /run/media/player/GAMES exfat"] + ufs).keys(), ["sda", "mmcblk1"])
	# A card in the slot with nothing on it mounted is listed too, alone, so it can be formatted.
	check("an SD card with nothing on it mounted: listed with no partitions", shown(ufs),
		{"sda": {"sda17": "/home"}, "mmcblk1": {}})
	check("each of an SD card's mounted partitions, once",
		shown(ufs + ["/dev/mmcblk1p1 /run/media/player/A ext4", "/dev/mmcblk1p2 /run/media/player/B ext4"]),
		{"sda": {"sda17": "/home"}, "mmcblk1": {"mmcblk1p1": "/run/media/player/A", "mmcblk1p2": "/run/media/player/B"}})
	# Installed on the eMMC of an SM6115 board: an mmcblk too, typed MMC.
	check("an eMMC install: the eMMC is not taken for an SD card",
		shown(common + ["/dev/mmcblk0p70 /home ext4", "/dev/mmcblk1p1 /run/media/player/GAMES exfat"]),
		{"mmcblk0": {"mmcblk0p70": "/home"}, "mmcblk1": {"mmcblk1p1": "/run/media/player/GAMES"}})
	check("/home mounted through a /dev/disk link", shown(["/dev/disk/by-partlabel/retroforge-home /home ext4"]),
		{"sda": {"sda17": "/home"}, "mmcblk1": {}})
	check("nothing at /home: nothing", shown(common + ["/dev/mmcblk1p1 /run/media/player/GAMES exfat"]), {})
	check("a whole disk at /home is no partition: nothing", shown(["/dev/sde /home ext4"]), {})
	check("an empty mount table: nothing", ShownDisks.partitions("", SYS, DEV), {})
	check("disk_of: the partition's disk", ShownDisks.disk_of("sda17", SYS), "sda")
	check("disk_of: none for a disk", ShownDisks.disk_of("sda", SYS), "")
	check("disk_of: none for an unknown name", ShownDisks.disk_of("nvme9n1p1", SYS), "")
	check("is_sd_card: a card", ShownDisks.is_sd_card("mmcblk1", SYS), true)
	check("is_sd_card: not an eMMC", ShownDisks.is_sd_card("mmcblk0", SYS), false)
	check("is_sd_card: not UFS", ShownDisks.is_sd_card("sda", SYS), false)
	check("sd_cards: the card, not the eMMC or UFS", ShownDisks.sd_cards(SYS), ["mmcblk1"])
	check("sd_cards: none without sysfs", ShownDisks.sd_cards(SYS + "/none"), [])
	check("formattable: an internal install's card", ShownDisks.formattable("mmcblk1", {"x": "/run/media/player/GAMES"}, SYS), true)
	check("formattable: a card with nothing mounted", ShownDisks.formattable("mmcblk1", {}, SYS), true)
	check("formattable: not the card a card boot runs from", ShownDisks.formattable("mmcblk1", {"x": "/home"}, SYS), false)
	check("formattable: not the eMMC", ShownDisks.formattable("mmcblk0", {}, SYS), false)
	check("formattable: not UFS", ShownDisks.formattable("sda", {"x": "/home"}, SYS), false)
	# /proc/self/mountinfo on an internal install: /home's partition, then its offload binds (of its
	# directories), a card at a path with a space, then the share's bind of it.
	var info := "\n".join([
		"33 1 0:30 / / ro,relatime shared:1 - btrfs /dev/sda2 ro",
		"110 33 8:17 / /home rw,relatime shared:222 - ext4 /dev/disk/by-partlabel/retroforge-home rw",
		"116 33 8:17 /.retroforge/offload/root /root rw,relatime shared:222 - ext4 /dev/sda17 rw",
		"299 33 8:17 /.retroforge/offload/opt /opt rw,relatime shared:222 - ext4 /dev/sda17 rw",
		"300 33 0:40 / /tmp rw shared:5 - tmpfs tmpfs rw",
		"301 40 179:1 / /run/media/player/MY\\\\040GAMES rw,nosuid shared:7 - exfat /dev/mmcblk1p1 rw",
		"302 40 179:1 / /run/retroforge/sdcard rw,nosuid shared:7 - exfat /dev/mmcblk1p1 rw"]) + "\n"
	check("main mounts: /home, not the binds of its directories, and the card's own mount, spaces decoded",
		ShownDisks.partitions(info, SYS, DEV), {"sda": {"sda17": "/home"}, "mmcblk1": {"mmcblk1p1": "/run/media/player/MY GAMES"}})
	check("space_text: free of total in binary units, as df -h (206G of 207G), from df --output=size,avail",
		ShownDisks.space_text("     1B-blocks        Avail\n221869621248 221108465664\n"), "205.9 GiB free of 206.6 GiB")
	check("space_text: nothing from df's error output", ShownDisks.space_text("df: /x: No such file or directory\n"), "")
	check("space_text: nothing from a header alone", ShownDisks.space_text("1B-blocks Avail\n"), "")
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P66" --script res://shown_disks_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="gamepad type per game (0085)"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P99="$T/p99"; mkdir -p "$P99"
  added_file "$P0099" core/systems/launcher/gamepad_target.gd > "$P99/gamepad_target.gd"
  grep -q '^static func for_game(' "$P99/gamepad_target.gd" \
    && ok "the patch adds core/systems/launcher/gamepad_target.gd" || bad "gamepad_target.gd not found in the patch"
  # The game's own type reaches set_gamepad_profile with the global profile too, not only beside its own.
  grep -q '^+	set_gamepad_profile("", profile_gamepad)$' "$P0099" \
    && ok "a game's own type applies without a profile of its own" || bad "a type set alone is still dropped"
  grep -q '^+		var gamepad := GamepadTarget.for_game(target_gamepad, _own_gamepads.get(device.dbus_path, ""), GamepadTarget.current(targets))$' "$P0099" \
    && ok "each device gets the game's type, else its own" || bad "a device still keeps the type the game before set"
  grep -q '^+			GamepadTarget.remember(_own_gamepads, device.dbus_path, device.get_target_devices())$' "$P0099" \
    && ok "the device's own type is recorded with the focus profile, before any game can change it" || bad "the own type is not recorded at the focus profile"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P99/project.godot"
  cat > "$P99/gamepad_target_test.gd" <<GD
extends SceneTree
# Targets as CompositeDevice.get_target_devices() lists them: GamepadDevice, KeyboardDevice, MouseDevice
# and DBusDevice objects (OpenGamepadUI's inputplumber extension) with dbus_path and device_type
# properties. Not Dictionaries: a check written against those passed while the device never matched.

const GamepadTarget := preload("res://gamepad_target.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


class Target:
	extends RefCounted
	var dbus_path := ""
	var device_type := ""

	func _init(path: String, type: String) -> void:
		dbus_path = path
		device_type = type


func _init() -> void:
	var edge := [
		Target.new("/org/shadowblip/InputPlumber/devices/target/keyboard0", "keyboard"),
		Target.new("/org/shadowblip/InputPlumber/devices/target/gamepad0", "ds5-edge"),
	]
	var xbox := [Target.new("/org/shadowblip/InputPlumber/devices/target/gamepad1", "xb360")]
	var dev := "/org/shadowblip/InputPlumber/CompositeDevice0"
	check("the gamepad among the targets", GamepadTarget.current(edge), "ds5-edge")
	check("no gamepad target: none", GamepadTarget.current([edge[0]]), "")
	check("nothing listed: none", GamepadTarget.current([]), "")
	check("an object without the properties: none", GamepadTarget.current([RefCounted.new()]), "")
	var own := {}
	GamepadTarget.remember(own, dev, edge)
	check("the first look records the device's own", own, {dev: "ds5-edge"})
	GamepadTarget.remember(own, dev, xbox)
	check("a later look (a game's type in place) keeps it", own, {dev: "ds5-edge"})
	var none := {}
	GamepadTarget.remember(none, dev, [edge[0]])
	check("a device seen without a gamepad has no own type yet", none, {})
	GamepadTarget.remember(none, dev, xbox)
	check("and gets one when it has a gamepad", none, {dev: "xb360"})
	check("a game set to Xbox 360 gets it", GamepadTarget.for_game("xb360", "ds5-edge", "ds5-edge"), "xb360")
	check("the next game, with no type, gets the device's own back", GamepadTarget.for_game("", "ds5-edge", "xb360"), "ds5-edge")
	check("no own type known: what it has", GamepadTarget.for_game("", "", "xb360"), "xb360")
	check("nothing known: nothing (targets stay)", GamepadTarget.for_game("", "", ""), "")
	check("a DualSense Edge brings its own touchpad", GamepadTarget.target_devices("ds5-edge"), PackedStringArray(["ds5-edge", "keyboard", "mouse"]))
	check("an Xbox 360 pad gets one beside it", GamepadTarget.target_devices("xb360"), PackedStringArray(["xb360", "keyboard", "mouse", "touchpad"]))
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P99" --script res://gamepad_target_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="PC games get the Xbox 360 pad (0087)"
P0101="$PATCHES/0087-launch-manager-pc-games-get-the-xbox-360-pad-by-default.patch"
if [ ! -f "$P0101" ]; then
  bad "missing $P0101"
elif [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
else
  P100="$T/p100"; mkdir -p "$P100/core/systems/launcher"
  added_file "$P0099" core/systems/launcher/gamepad_target.gd > "$P100/core/systems/launcher/gamepad_target.gd"
  (cd "$P100" && git apply --include=core/systems/launcher/gamepad_target.gd "$P0101") \
    && ok "it applies to 0085's gamepad_target.gd" || bad "it does not apply to 0085's gamepad_target.gd"
  grep -q '^+			profile_gamepad = GamepadTarget.default_for(app.launch_item._provider_id)$' "$P0101" \
    && ok "a game without a type of its own gets its library's default" || bad "LaunchManager does not ask default_for"
  # The restore runs after the stopped app has left the running list and, with no app left, after
  # the in-game state went (its exit loads the focus profile), so the menus are in front by then.
  awk '/^@@ .*func _on_app_state_changed/{f=1} f&&/^\+	if _ogui_focused:$/{getline; if ($0 ~ /^\+		_restore_own_gamepads\(\)$/) print "ok"; exit}' "$P0101" | grep -q ok \
    && ok "a stopped game's devices go back to their own type with the menus in front" || bad "nothing puts the devices back on their own type when a game stops"
  grep -q '^+		if own.is_empty() or own == GamepadTarget.current(device.get_target_devices()):$' "$P0101" \
    && ok "only a device on another type is set again" || bad "_restore_own_gamepads sets devices already on their own type"
  grep -q '^+	if _gamepad_type_picked:$' "$P0101" && grep -q '^-	settings_manager.set_value(section, "gamepad_profile_target", self.profile_gamepad)$' "$P0101" \
    && ok "Gamepad Settings saves a game's type only when one is picked" || bad "Gamepad Settings saves the pad in place as the game's type"
  grep -q '^+		var default_gamepad := GamepadTarget.default_for_item(self.library_item.launch_items)$' "$P0101" \
    && ok "Gamepad Settings shows a game's default type" || bad "Gamepad Settings shows the pad in place for a game with no type"
  cp "$P100/core/systems/launcher/gamepad_target.gd" "$P100/gamepad_target.gd"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P100/project.godot"
  cat > "$P100/default_test.gd" <<GD
extends SceneTree

const GamepadTarget := preload("res://gamepad_target.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func _init() -> void:
	for library in ["retroforge-steam", "retroforge-gog", "retroforge-epic"]:
		check(library + ": the Xbox 360 pad", GamepadTarget.default_for(library), "xb360")
	check("an emulator's game: none (the device's own)", GamepadTarget.default_for("retroforge-roms"), "")
	check("an app with no library: none", GamepadTarget.default_for(""), "")
	check("a Steam game with no type: the Xbox 360 pad over the Edge", GamepadTarget.for_game(GamepadTarget.default_for("retroforge-steam"), "ds5-edge", "ds5-edge"), "xb360")
	check("an emulator after it: the device's own back", GamepadTarget.for_game(GamepadTarget.default_for("retroforge-roms"), "ds5-edge", "xb360"), "ds5-edge")
	check("a library item with a Steam launch item: the Xbox 360 pad", GamepadTarget.default_for_item([{"_provider_id": "retroforge-roms"}, {"_provider_id": "retroforge-steam"}]), "xb360")
	check("a library item of ROMs only: none", GamepadTarget.default_for_item([{"_provider_id": "retroforge-roms"}]), "")
	check("a library item with no launch items: none", GamepadTarget.default_for_item([]), "")
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P100" --script res://default_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="a game's gyro aiming (0088)"
P0102="$PATCHES/0088-launch-manager-a-games-gyro-aiming-goes-into-its-profile.patch"
if [ ! -f "$P0102" ]; then
  bad "missing $P0102"
else
  grep -q '^+		gyro = GyroSettings.block(func(key: String): return settings_manager.get_value(section, key, ""))$' "$P0102" \
    && ok "the game's section is read for its gyro" || bad "LaunchManager does not read the game's gyro settings"
  grep -q '^+			_load_profile(device, _with_gyro(_with_guide_layer(modified), gyro))$' "$P0102" \
    && ok "the gyro goes into the profile loaded, after the Guide layer" || bad "the gyro block is not added to the loaded profile"
  grep -q '^+		set_gamepad_profile(profile_path, profile_gamepad, gyro)$' "$P0102" && grep -q '^+	set_gamepad_profile("", profile_gamepad, gyro)$' "$P0102" \
    && ok "with the game's own profile and with the global one" || bad "one of the profile paths drops the gyro"
  if [ -z "$GODOT" ]; then
    printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
  else
    P101="$T/p101"; mkdir -p "$P101"
    added_file "$P0102" core/systems/launcher/gyro_settings.gd > "$P101/gyro_settings.gd"
    printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P101/project.godot"
    cat > "$P101/gyro_test.gd" <<GD
extends SceneTree

const GyroSettings := preload("res://gyro_settings.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func block(values: Dictionary) -> Dictionary:
	return GyroSettings.block(func(key: String): return values.get(key, ""))


func _init() -> void:
	check("no settings: no gyro", block({}), {})
	check("an unknown output: no gyro", block({"gyro_output": "nose"}), {})
	check("right stick, always", block({"gyro_output": "right_stick"}), {"output": "right_stick"})
	check("held with a back button", block({"gyro_output": "mouse", "gyro_activation": "hold", "gyro_button": "LeftPaddle1"}),
		{"output": "mouse", "activation": "hold", "button": "LeftPaddle1"})
	check("an activation without a button is always", block({"gyro_output": "mouse", "gyro_activation": "toggle"}), {"output": "mouse"})
	check("always with a button stays always", block({"gyro_output": "left_stick", "gyro_activation": "always", "gyro_button": "RightPaddle1"}), {"output": "left_stick"})
	check("sensitivity and inverts, as OGUI's settings keep them", block({"gyro_output": "right_stick", "gyro_sensitivity": "1.5", "gyro_invert_y": true, "gyro_invert_x": false}),
		{"output": "right_stick", "sensitivity": 1.5, "invert_y": true})
	check("a sensitivity saved as a number", block({"gyro_output": "right_stick", "gyro_sensitivity": 2.0}), {"output": "right_stick", "sensitivity": 2.0})
	check("a bad sensitivity is left out", block({"gyro_output": "right_stick", "gyro_sensitivity": "fast"}), {"output": "right_stick"})
	check("a tilt: the stick in InputPlumber's position mode", block({"gyro_output": "right_stick_tilt"}), {"output": "right_stick", "mode": "position"})
	check("a tilt always on keeps the button that recentres", block({"gyro_output": "left_stick_tilt", "gyro_button": "LeftPaddle2"}),
		{"output": "left_stick", "mode": "position", "button": "LeftPaddle2"})
	check("a tilt held on a button", block({"gyro_output": "right_stick_tilt", "gyro_activation": "hold", "gyro_button": "RightPaddle2"}),
		{"output": "right_stick", "mode": "position", "activation": "hold", "button": "RightPaddle2"})
	check("a turn always on drops a stray button", block({"gyro_output": "mouse", "gyro_button": "LeftPaddle2"}), {"output": "mouse"})
	quit(1 if failed else 0)
GD
    out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P101" --script res://gyro_test.gd 2>&1)"; rc=$?
    printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
    n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
    PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
    if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
      bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
    fi
  fi
fi

# 0089: the game page's, the running game card's and the quick bar's Gamepad buttons open the game's
# Game settings at the plugin's Controller section (2026-12-20, user: one place for a game's pad, gyro
# and remapping); OGUI's gamepad page stays for remapping without a pad type of its own, opaque over a
# game, and Back from it keeps Game settings' game and section.
CASE="the Gamepad buttons open Game settings > Controller (0089)"
P0103="$PATCHES/0089-game-settings-the-gamepad-buttons-open-the-games-controller-section.patch"
if [ ! -f "$P0103" ]; then
  bad "missing $P0103"
else
  [ "$(grep -c 'set_meta("section", "controller")' "$P0103")" -eq 3 ] \
    && ok "all three Gamepad buttons ask for the Controller section" || bad "a Gamepad button does not ask for the Controller section"
  [ "$(grep -c '^+var gamepad_state := load("res://assets/state/states/game_settings.tres") as State$' "$P0103")" -eq 2 ] \
    && grep -q '^+state = ExtResource("19_b21vy")$' "$P0103" \
    && ok "and push Game settings, not OGUI's gamepad page" || bad "a Gamepad button still pushes OGUI's gamepad page"
  grep -q '^+	gamepad_type_dropdown.visible = false$' "$P0103" && grep -q '^-modulate = Color(1, 1, 1, 0.698039)$' "$P0103" \
    && ok "the remapping page has no pad type of its own and is opaque over a game" || bad "the remapping page keeps its pad type or its 70% panel"
  grep -q '^+	if _from == gamepad_settings_state:$' "$P0103" && grep -q '^+	if _to == gamepad_settings_state:$' "$P0103" \
    && ok "Back from remapping keeps Game settings' game and section" || bad "Game settings forgets its game when remapping opens"
  grep -q '^+	in_game_panel.visible = global_state_machine.has_state(in_game_state)$' "$P0103" \
    && grep -q '^+	in_game_panel.visible = game_state_machine.has_state(in_game_state)$' "$P0103" \
    && grep -q '^+var game_state_machine := load("res://assets/state/state_machines/global_state_machine.tres") as StateMachine$' "$P0103" \
    && ok "both have a backdrop over a running game, found on the global state machine, where the game is" \
    || bad "a backdrop looks for the game on the menu state machine, which never holds it: the game shows through"
fi

# 0090: the last game ending with only the main menu, its power menu or the quick bar open closes them
# (Mac VM, 2026-12-21: Exit in the menu's game card left the menu open with no focus, the game's page
# behind it focused, and the next A started the game again). Any other popup stays.
CASE="a game that ends under the main menu closes it (0090)"
P0104="$PATCHES/0090-card-ui-a-game-that-ends-under-the-main-menu-closes-it.patch"
if [ ! -f "$P0104" ]; then
  bad "missing $P0104"
else
  grep -q "^patches: .* 0089-[^ ]* 0090-card-ui-a-game-that-ends-under-the-main-menu-closes-it.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series, after 0089" || bad "it is not in source.pin's series after 0089"
  awk '/^@@ .*func _on_game_state_removed/{f=1} f&&/^\+	if not popups.is_empty\(\) and popups.all\(func\(s: State\) -> bool:$/{getline; if ($0 ~ /^\+			return s in \[main_menu_state, power_state, quick_bar_state\]\)?:$/) {getline; if ($0 ~ /^\+		popup_state_machine.clear_states\(\)$/) print "ok"}; exit}' "$P0104" | grep -q ok \
    && ok "when the last game ends, only those menus close" || bad "_on_game_state_removed does not close the main menu, or closes other popups too"
fi

# 0091: a game page whose game has no logo art shows the game's name in the logo's place (Mac VM,
# 2026-12-21: a ROM with nothing scraped got a page that named no game, with L1/R1 stepping games).
CASE="a game with no logo shows its name (0091)"
P0105="$PATCHES/0091-game-page-a-game-with-no-logo-shows-its-name.patch"
if [ ! -f "$P0105" ]; then
  bad "missing $P0105"
else
  grep -q "^patches: .* 0091-game-page-a-game-with-no-logo-shows-its-name.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  grep -q '^+	var logo_texture: Texture2D = await BoxArtManager.get_boxart(library_item, BoxArtProvider.LAYOUT.LOGO)$' "$P0105" \
    && grep -q '^-		BoxArtManager.get_boxart_or_placeholder(library_item, BoxArtProvider.LAYOUT.LOGO)$' "$P0105" \
    && grep -q '^+	_show_logo(logo_texture, library_item.name)$' "$P0105" \
    && ok "the page asks for the logo itself, not its placeholder" || bad "the page still takes the empty placeholder for a missing logo"
  grep -q '^+	_name_label.visible = texture == null$' "$P0105" && grep -q '^+	logo.visible = texture != null$' "$P0105" \
    && grep -q '^+	if _name_label:$' "$P0105" \
    && ok "the name shows only with no logo, and goes while the next game's art loads" || bad "the name and the logo can show together, or an old name stays"
fi

# 0092: disabled controls are greyed out and passed over (Mac VM, 2026-12-21: Scrape on a build with no
# ScreenScraper login, Update now while signed out, looked like buttons that work and did nothing on A;
# user on the Pocket Max, same day: greyed-out rows still took the focus, and the disabled "Scrape new
# games automatically" switch sat on a box that looked like a tick box).
CASE="disabled controls are greyed out and passed over (0092)"
P0106="$PATCHES/0092-disabled-controls-are-greyed-out-and-passed-over.patch"
if [ ! -f "$P0106" ]; then
  bad "missing $P0106"
else
  grep -q "^patches: .* 0092-disabled-controls-are-greyed-out-and-passed-over.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  grep -q '^+@export var disabled := false:$' "$P0106" && grep -q '^+		modulate.a = DISABLED_ALPHA if v else 1.0$' "$P0106" \
    && grep -q '^+const DISABLED_ALPHA := 0.5$' "$P0106" \
    && ok "setting disabled dims the card button, clearing it restores it" || bad "a disabled CardButton still looks enabled"
  [ "$(grep -c '^+		FocusGroup.skip_while_disabled(self, v)$' "$P0106")" = 4 ] \
    && grep -q '^+			FocusGroup.skip_while_disabled(option_button, v)$' "$P0106" \
    && grep -q '^+	FocusGroup.skip_while_disabled(option_button, disabled)$' "$P0106" \
    && grep -q '^+			FocusGroup.skip_while_disabled(check_button, v)$' "$P0106" \
    && grep -q '^+	FocusGroup.skip_while_disabled(check_button, disabled)$' "$P0106" \
    && ok "card buttons, setting rows, toggles and dropdowns (and the switch or list button inside) are passed over while disabled" \
    || bad "a disabled card button, setting row, toggle or dropdown still takes the focus"
  grep -q '^+	check_button.add_theme_stylebox_override("disabled", check_button.get_theme_stylebox("normal"))$' "$P0106" \
    && ok "a disabled switch is drawn without Godot's disabled box (it looked like a tick box)" \
    || bad "a disabled toggle's switch sits on a box"
  grep -q '^+	if not current_focus or current_focus.focus_mode != Control.FOCUS_ALL or not current_focus.is_visible_in_tree():$' "$P0106" \
    && ok "a FocusGroup coming back to a child that can no longer take the focus finds one that can" \
    || bad "a FocusGroup grabs the focus on a disabled child, and nothing has it"
  grep -q '^+	card_button.disabled = disabled$' "$P0106" \
    && ok "a setting row disabled before it was ready disables its button" || bad "a row disabled early leaves its button working"
  if [ -z "$GODOT" ]; then
    printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
  else
    # The helper as the patch adds it to FocusGroup, beside a stand-in group that counts its rebuilds.
    { printf 'extends Node\n\nclass FakeGroup extends Node:\n\tvar rebuilt := 0\n\tfunc recalculate_focus() -> void:\n\t\trebuilt += 1\n\n'
      awk '/^\+## Takes a disabled control out of the D-pad/ { f = 1 } f && /^[ +]# Recursively searches/ { exit } f { print substr($0, 2) }' "$P0106" \
        | sed 's/FocusGroup/FakeGroup/g'; } > "$T/skip.gd"
    grep -q '^static func skip_while_disabled(control: Control, disabled: bool) -> void:$' "$T/skip.gd" \
      && ok "the patch adds FocusGroup.skip_while_disabled" || bad "skip_while_disabled not found in the patch"
    printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$T/project.godot"
    cat > "$T/skip_test.gd" <<GD
extends SceneTree
# Three buttons in a box, chained as a FocusGroup chains them, and a fourth that never takes the focus.

const Skip := preload("res://skip.gd")
var failed := 0

func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)

func _initialize() -> void:
	run.call_deferred()

func run() -> void:
	var box := VBoxContainer.new()
	box.size = Vector2(200, 400)
	root.add_child(box)
	var b: Array[Button] = []
	for i in 4:
		var button := Button.new()
		button.text = "b%d" % i
		button.custom_minimum_size = Vector2(100, 40)
		box.add_child(button)
		b.append(button)
	b[3].focus_mode = Control.FOCUS_NONE
	var group := Skip.FakeGroup.new()
	box.add_child(group)
	for i in 2:
		b[i].focus_neighbor_bottom = b[i + 1].get_path()
		b[i + 1].focus_neighbor_top = b[i].get_path()
	await process_frame

	b[1].disabled = true
	Skip.skip_while_disabled(b[1], true)
	check("a disabled button takes no focus", b[1].focus_mode, Control.FOCUS_NONE)
	check("its box's FocusGroup is rebuilt", group.rebuilt, 1)
	check("the D-pad goes from the one before it to the one after", b[0].find_valid_focus_neighbor(SIDE_BOTTOM), b[2])
	check("and back", b[2].find_valid_focus_neighbor(SIDE_TOP), b[0])
	Skip.skip_while_disabled(b[1], true)
	check("disabled again: nothing more happens", group.rebuilt, 1)
	b[1].disabled = false
	Skip.skip_while_disabled(b[1], false)
	check("enabled again, it takes the focus as before", b[1].focus_mode, Control.FOCUS_ALL)
	check("and the group is rebuilt", group.rebuilt, 2)

	b[1].grab_focus()
	await process_frame
	b[1].disabled = true
	Skip.skip_while_disabled(b[1], true)
	check("the focused one keeps the focus when it is disabled", [b[1].has_focus(), b[1].focus_mode], [true, Control.FOCUS_ALL])
	b[2].grab_focus()
	await process_frame
	check("and is passed over once the focus moves on", b[1].focus_mode, Control.FOCUS_NONE)
	b[1].disabled = false
	Skip.skip_while_disabled(b[1], false)

	b[3].disabled = true
	Skip.skip_while_disabled(b[3], true)
	b[3].disabled = false
	Skip.skip_while_disabled(b[3], false)
	check("one that never took the focus does not take it once enabled", b[3].focus_mode, Control.FOCUS_NONE)
	quit(failed)
GD
    out="$(cd "$T" && timeout 60 "$GODOT" --headless --path . --script res://skip_test.gd 2>&1)"; rc=$?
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

# 0031 holds the mappings it loads as Resources (Mac VM, 2026-12-21): typed InputIconMapping, the
# keyboard's (an InputIconKeyboardMapping) loaded as null and every prompt went blank on keyboard input.
CASE="icon mappings are held whatever their class (0031)"
P0041="$PATCHES/0031-input-icon-manager-loads-each-mapping-once.patch"
if [ ! -f "$P0041" ]; then
  bad "missing $P0041"
else
  grep -q '^+func _load_mapping(path: String) -> Resource:$' "$P0041" && grep -q '^+		var mapping := load(path)$' "$P0041" \
    && grep -q '^+			mapping = _load_mapping("res://assets/keyboard/icon_mappings/keyboard.tres")$' "$P0041" \
    && ok "the keyboard's mapping loads through the same cache" || bad "the cache casts to InputIconMapping and drops the keyboard's mapping"
  grep -q 'class_name InputIconKeyboardMapping' "$P0041" && bad "0031 changed the keyboard mapping's class" || true
  [ "$(grep -c '^+.*_load_mapping(.*) as InputIconMapping$' "$P0041")" -eq 5 ] \
    && ok "the gamepad lookups still get InputIconMappings" || bad "a gamepad lookup returns an untyped mapping"
fi

# 0093: Help shows the on-screen keyboard's real Guide combo (Guide + North = X; it said Guide + B, the
# main menu) and every shortcut the keyboard has (Mac VM, 2026-12-21).
CASE="Help: the keyboard combo and all its shortcuts (0093)"
P0107="$PATCHES/0093-help-the-keyboard-combo-and-all-the-keyboards-shortcuts.patch"
if [ ! -f "$P0107" ]; then
  bad "missing $P0107"
else
  grep -q '^+			"fallback": \["joypad/guide", "joypad/x"\],$' "$P0107" && grep -q '^-			"fallback": \["joypad/guide", "joypad/b"\],$' "$P0107" \
    && ok "the keyboard's Guide combo shows Guide + X" || bad "the keyboard's Guide combo still shows Guide + B"
  grep -q 'const GUIDE_COMBOS := \[\["South", "ui_quick"\], \["North", "ui_osk"\]\]' "$PATCHES/0017-input-focus-profile-instead-of-intercept-mode.patch" \
    && ok "as the Guide layer has it (0017: Guide + North)" || bad "0017's Guide layer no longer opens the keyboard on North: check 0093's icon"
  for p in joypad/y joypad/lb joypad/rb joypad/l_stick_click joypad/r_stick_click; do
    grep -q "^+path = \"$p\"$" "$P0107" || { bad "Help lists no keyboard shortcut on $p"; continue; }
    ok "Help lists the keyboard's $p shortcut"
  done
fi

# 0094: the keyboard's keys with no character are named without String.chr(0), which Godot 4.7 logs as
# "Unexpected NUL character" (68 lines at every start, Mac VM 2026-12-21).
CASE="keys with no character log no Unicode errors (0094)"
P0108="$PATCHES/0094-osk-keys-with-no-character-log-no-unicode-errors.patch"
if [ ! -f "$P0108" ]; then
  bad "missing $P0108"
else
  grep -q "^patches: .* 0094-osk-keys-with-no-character-log-no-unicode-errors.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  awk '/^\+	if event.unicode == 0:$/{getline; if ($0 ~ /^\+		return event.as_text\(\)$/) {getline; if ($0 ~ /^\+	var display := String.chr\(event.unicode\)$/) print "ok"}}' "$P0108" | grep -q ok \
    && ok "a key's name checks for no character before String.chr" || bad "a key's name still calls String.chr(0)"
  grep -q '^+	var character := String.chr(event.unicode) if event.unicode != 0 else ""$' "$P0108" \
    && ok "a special key's press makes no String.chr(0)" || bad "a special key's press still calls String.chr(0)"
fi

# 0095: a tap or click on a bottom bar prompt sends its action, as its button does (user, 2026-12-21:
# the prompts were labels only, and with no pad at hand the quick bar could not be opened).
CASE="a tap on a bottom bar prompt does what its button does (0095)"
P0109="$PATCHES/0095-context-bar-a-tap-on-a-prompt-does-what-its-button-does.patch"
if [ ! -f "$P0109" ]; then
  bad "missing $P0109"
else
  grep -q "^patches: .* 0095-context-bar-a-tap-on-a-prompt-does-what-its-button-does.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  grep -q '^+func _gui_input(event: InputEvent) -> void:$' "$P0109" \
    && grep -q '^+	if _prompt_at(click.global_position) != prompt:$' "$P0109" \
    && grep -q '^+		action.action = prompt.path$' "$P0109" && grep -q '^+		Input.parse_input_event(action)$' "$P0109" \
    && ok "a tap that lifts on the prompt it went down on sends the prompt's action" \
    || bad "a tap on a prompt sends nothing"
  grep -q '^+		if prompt and prompt.is_visible_in_tree() and InputMap.has_action(prompt.path) \\$' "$P0109" \
    && grep -q '^+	for node in find_children("\*", "", true, false):$' "$P0109" \
    && ok "only shown prompts that name an action are tappable, the plugin's own included" \
    || bad "a hidden prompt, or one naming a key, can be tapped"
fi

# 0110: a raised card's shadow rises with it (user, Pocket Max, 2026-12-21: a pale box under the focused
# card, the shadow's ring around nothing where the card had rested; 0026 draws no centre). Folded into 0026.
CASE="a raised card's shadow rises with it (0026, was 0110)"
P0110="$PATCHES/0026-card-art-rounds-its-own-corners-shadows-skip-their-hidden-centre.patch"
if [ ! -f "$P0110" ]; then
  bad "missing $P0110"
else
  grep -q "^patches: .* 0026-card-art-rounds-its-own-corners-shadows-skip-their-hidden-centre.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  grep -q '^+		tween.parallel().tween_property(shadow, "theme_override_styles/panel:shadow_offset", orig_shadow_offset + raise_to_position, raise_speed)$' "$P0110" \
    && grep -q '^+		tween.parallel().tween_property(shadow, "theme_override_styles/panel:shadow_offset", orig_shadow_offset, raise_speed)$' "$P0110" \
    && grep -q '^+		orig_shadow_offset = panel_style.get("shadow_offset")$' "$P0110" \
    && ok "raising moves the shadow with the card, lowering puts it back" || bad "the shadow stays where the card rested"
fi

# 0096: notifications show above the bottom bar, not over the page title (user, 2026-12-21).
CASE="notifications above the bottom bar (0096)"
P0111="$PATCHES/0096-notifications-show-above-the-bottom-bar-not-over-the-page-title.patch"
if [ ! -f "$P0111" ]; then
  bad "missing $P0111"
else
  grep -q "^patches: .* 0096-notifications-show-above-the-bottom-bar-not-over-the-page-title.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  grep -q '^+size_flags_vertical = 8$' "$P0111" && grep -q '^+theme_override_constants/margin_bottom = 66$' "$P0111" \
    && ok "the toast sits at the bottom right, clear of the bottom bar" || bad "the toast still sits at the top right"
  grep -q '^+anchor_top = 1.0$' "$P0111" && grep -q '^+offset_top = -48.0$' "$P0111" && grep -q '^+grow_vertical = 0$' "$P0111" \
    && ok "its panel hangs up from that corner, on screen" || bad "the toast's panel hangs below the screen's bottom"
fi

# 0097: Home's row shows the card before the focused one whole (user, 2026-12-21: cut in half at the edge).
CASE="Home: the card before the focused one shows whole (0097)"
P0112="$PATCHES/0097-home-the-card-before-the-focused-one-shows-whole.patch"
if [ ! -f "$P0112" ]; then
  bad "missing $P0112"
else
  grep -q "^patches: .* 0097-home-the-card-before-the-focused-one-shows-whole.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  grep -q '^+			target = before.position.x - container.get_theme_constant("separation") if before else 0.0$' "$P0112" \
    && grep -q '^-	tween.tween_property(scroll_container, "scroll_horizontal", node.position.x - node.size.x/2, 0.15)$' "$P0112" \
    && ok "the row scrolls to the card before, one gap from the edge, not half a card" || bad "Home still scrolls to half a card before the focused one"
fi

# 0098: the game page's bin asks before it uninstalls (user, 2026-12-21: it uninstalled at once).
CASE="game page: the bin asks before it uninstalls (0098)"
P0113="$PATCHES/0098-game-page-the-bin-asks-before-it-uninstalls.patch"
if [ ! -f "$P0113" ]; then
  bad "missing $P0113"
else
  grep -q "^patches: .* 0098-game-page-the-bin-asks-before-it-uninstalls.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  grep -q '^+	if not await _uninstall_confirmed(item):$' "$P0113" \
    && grep -q '^+	dialog.open(delete_button, question, "Uninstall", "Keep", false)$' "$P0113" \
    && grep -q '^+	if item != launch_item or not item.installed or InstallManager.is_queued_or_installing(item):$' "$P0113" \
    && ok "Uninstall <game>? is asked, and the uninstall runs only on Uninstall for a game still installed" \
    || bad "the bin uninstalls without asking"
  grep -q '^+	if _back_choice == null or not visible or not event.is_action("ogui_east"):$' "$P0113" \
    && grep -q '^+		_on_selected(_back_choice)$' "$P0113" \
    && grep -q '^+func open(return_node: Control, message: String = "", confirm_txt: String = "", cancel_txt: String = "", back_choice: Variant = null) -> void:$' "$P0113" \
    && ok "B answers a question that says what B means, and does nothing on the others" \
    || bad "B on the dialog does not answer Keep"
fi

# 0099 and 0100: the search bar and the top bar with a keyboard and B (user, 2026-12-21: keyboard on search).
CASE="search bar: Down and Enter reach the results, B goes back from the top bar (0099, 0100)"
P0114="$PATCHES/0099-search-bar-down-and-enter-go-to-the-results-b-goes-back.patch"
P0115="$PATCHES/0100-b-in-the-top-bar-goes-back-as-from-the-page.patch"
if [ ! -f "$P0114" ] || [ ! -f "$P0115" ]; then
  bad "missing 0099 or 0100"
else
  grep -q "^patches: .* 0099-search-bar-down-and-enter-go-to-the-results-b-goes-back.patch 0100-b-in-the-top-bar-goes-back-as-from-the-page.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "both are in the series" || bad "they are not in source.pin's series"
  grep -q '^+	if state_machine.current_state() == home_state and event.is_action_pressed("ui_down"):$' "$P0114" \
    && grep -q '^+	if control == global_search and event.is_action_pressed("ui_down"):$' "$P0114" \
    && ok "Down from the search bar goes to Home's cards or the library's results" || bad "Down from the search bar stays in it"
  grep -q '^+		global_search.text_submitted.connect(func(_text: String) -> void: _to_results(true))$' "$P0114" \
    && grep -q '^+	while after_enter and Input.is_action_pressed("ui_text_submit"):$' "$P0114" \
    && ok "Enter goes to the results once it is released, so it does not open the first card" || bad "Enter does not reach the results, or opens a game"
  grep -q '^+	if event.is_action_pressed("ogui_east"):$' "$P0115" \
    && grep -q '^+	if focus == null or not top_bar.is_ancestor_of(focus):$' "$P0115" \
    && grep -q '^+		_page_focus.grab_focus()$' "$P0115" \
    && ok "B pressed in the top bar puts focus back on the page, whose Back acts on the release" || bad "B in the top bar does nothing"
fi

# 0101: a page gets focus back when a menu over it closes (Mac VM, 2026-12-21: a game's page did not).
CASE="a page gets focus back when a menu over it closes (0101)"
P0116="$PATCHES/0101-a-page-gets-focus-back-when-a-menu-over-it-closes.patch"
if [ ! -f "$P0116" ]; then
  bad "missing $P0116"
else
  grep -q "^patches: .* 0101-a-page-gets-focus-back-when-a-menu-over-it-closes.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "it is in the series" || bad "it is not in source.pin's series"
  grep -q '^+		if from == popup_state:$' "$P0116" && grep -q '^+			_refocus_page()$' "$P0116" \
    && grep -q '^+		if state_machine.current_state() == menu_state and popup_state_machine.current_state() == null:$' "$P0116" \
    && ok "focus goes back to what had it before the menu opened" || bad "a closed menu leaves the page with nothing focused"
  grep -q '^+	if focus != null and focus != closing:$' "$P0116" \
    && grep -q '^+	if state_machine.current_state() != menu_state or menu_state_machine.current_state() != _menu_focus_page:$' "$P0116" \
    && ok "not when the page took it itself, or the menu opened another page" || bad "it takes focus from a page that has it"
fi

# 0102-0123: the walk through Settings, the bars and the remaining pages (Mac VM, 2026-12-21).
CASE="Settings: a page with nothing to select stays on the list (0102)"
P0117="$PATCHES/0102-settings-a-page-with-nothing-to-select-stays-on-the-list.patch"
if [ -f "$P0117" ] && grep -q "^patches: .* 0102-settings-a-page-with-nothing-to-select-stays-on-the-list.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+	settings_state_machine.state_changed.connect(_on_page_changed)$' "$P0117" \
  && grep -q '^+		settings_state_machine.pop_state()$' "$P0117"; then ok "focus goes back to the list"; else bad "a page with nothing to select leaves nothing focused"; fi
CASE="cards open as tall as their content (0103)"
P0118="$PATCHES/0103-cards-open-as-tall-as-their-content.patch"
if [ -f "$P0118" ] && grep -q "^patches: .* 0103-cards-open-as-tall-as-their-content.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+		content_size = int(content_container.get_combined_minimum_size().y)$' "$P0118" \
  && grep -q '^+	tween.tween_property(target, "custom_minimum_size", Vector2(0, 0), 0)$' "$P0118" \
  && grep -q '^+	target.custom_minimum_size = Vector2(0, target.size.y)$' "$P0118"; then ok "a card grows to what its content needs, follows it, and closes from the height it has"; else bad "a card grows by the size its content last had"; fi
CASE="Performance starts on its first row (0104)"
P0119="$PATCHES/0104-performance-starts-on-its-first-row.patch"
if [ -f "$P0119" ] && grep -q "^patches: .* 0104-performance-starts-on-its-first-row.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+		if is_visible_in_tree():$' "$P0119" \
  && grep -q '^+			focus_group.current_focus = mode_toggle$' "$P0119"; then ok "Advanced Mode is marked only while the card shows"; else bad "Performance starts on Advanced Mode"; fi
CASE="Help: the D-pad moves nothing behind it (0105)"
P0120="$PATCHES/0105-help-the-d-pad-scrolls-help-and-moves-nothing-behind-it.patch"
if [ -f "$P0120" ] && grep -q "^patches: .* 0105-help-the-d-pad-scrolls-help-and-moves-nothing-behind-it.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+	for action in \["ui_up", "ui_down", "ui_left", "ui_right", "ui_accept"\]:$' "$P0120" \
  && grep -q '^+			scroll.scroll_vertical += 80 if action == "ui_down" else -80$' "$P0120"; then ok "Up and Down scroll Help, the rest stops there"; else bad "the D-pad moves the page behind Help"; fi
CASE="Audio: no output device, none selected (0106)"
P0121="$PATCHES/0106-audio-no-output-device-selects-none.patch"
if [ -f "$P0121" ] && grep -q "^patches: .* 0106-audio-no-output-device-selects-none.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+	if output_device.item_count > 0:$' "$P0121"; then ok "an empty list selects nothing"; else bad "an empty list selects its first entry"; fi
CASE="feature flags: an unset variable is no bad value (0107)"
P0122="$PATCHES/0107-feature-flags-an-unset-variable-is-not-a-bad-value.patch"
if [ -f "$P0122" ] && grep -q "^patches: .* 0107-feature-flags-an-unset-variable-is-not-a-bad-value.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+		if raw == "":$' "$P0122"; then ok "an unset variable is passed over"; else bad "an unset variable is logged as a bad value"; fi
CASE="input icons: one warning per unknown controller (0108)"
P0123="$PATCHES/0108-input-icons-one-warning-per-unknown-controller.patch"
if [ -f "$P0123" ] && grep -q "^patches: .* 0108-input-icons-one-warning-per-unknown-controller.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+	if not device_name.is_empty() and not device_name in _unmapped_devices:$' "$P0123"; then ok "one warning per controller"; else bad "one warning per icon"; fi

# 0109 and 0110: the library at startup (user, 2026-12-22: 8 s to the last card, 1.9 s with both).
CASE="library: several cards a frame, each library loaded once (0109, 0110)"
P0124="$PATCHES/0109-library-several-cards-a-frame.patch"
P0125="$PATCHES/0110-library-each-library-loads-once-at-startup.patch"
if [ ! -f "$P0124" ] || [ ! -f "$P0125" ]; then
  bad "missing 0109 or 0110"
else
  grep -q "^patches: .* 0109-library-several-cards-a-frame.patch 0110-library-each-library-loads-once-at-startup.patch" "$ROOT/packages/opengamepadui/source.pin" \
    && ok "both are in the series" || bad "they are not in source.pin's series"
  grep -q '^+	card.set_library_item(item)  # not awaited' "$P0124" \
    && grep -q '^+		if Time.get_ticks_usec() - chunk_started >= CARDS_USEC_PER_FRAME:$' "$P0124" \
    && grep -q '^+	await get_tree().process_frame  # every item added this frame shares this refresh$' "$P0124" \
    && ok "cards are built by time, and a refresh still starts with a frame of its own" || bad "a card waits a frame each, or every added item runs a refresh"
  grep -q '^+	library_manager.load_missing_libraries()$' "$P0125" && grep -q '^+		if not library.library_id in _loads:$' "$P0125" \
    && ok "the shell loads only the libraries that have not loaded" || bad "every library loads twice at startup"
fi

# 0111 and 0112: the quick bar's cards and Settings > Display (user, 2026-12-22, on the Pocket Max).
CASE="quick bar cards keep the D-pad while they open, and scroll (0111)"
P0126="$PATCHES/0111-cards-keep-the-d-pad-while-open-and-scroll.patch"
if [ -f "$P0126" ] && grep -q "^patches: .* 0111-cards-keep-the-d-pad-while-open-and-scroll.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+		var opening := effect_in_progress$' "$P0126" && grep -q '^+	if _takes_dpad(event):$' "$P0126" \
  && grep -q '^+		return event.is_pressed() and action in \["ui_up", "ui_down"\] and _scroll_card(action == "ui_down")$' "$P0126"; then
  ok "a press waits for an opening card's controls; an open card with none scrolls before the focus moves on"
else bad "Down on an opening card goes to the next one, or a tall card cannot be scrolled"; fi
CASE="Settings > Display keeps clear of its scroll bar (0112)"
P0127="$PATCHES/0112-display-settings-keep-clear-of-the-scroll-bar.patch"
# Only the plugin files that look the Display page up: Audio's rows still sit in a VBoxContainer of its own.
DISPLAY_PAGE="$(grep -rlF 'find_child("DisplaySettings"' "$ROOT/apps/ogui-retroforge-plugin/plugin")"
if [ -f "$P0127" ] && [ -n "$DISPLAY_PAGE" ] && grep -q "^patches: .* 0112-display-settings-keep-clear-of-the-scroll-bar.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+theme_override_constants/margin_right = 5$' "$P0127" && ! grep -q '^+.*parent="VBoxContainer' "$P0127" \
  && ! grep -qF 'get_node_or_null("VBoxContainer")' $DISPLAY_PAGE; then
  ok "it has the other pages' margin, and the plugin finds its rows there"
else bad "Display's rows touch the scroll bar, or the plugin looks for them where they were"; fi

# 0113: B on a page of a game's settings (Mac VM, 2026-12-22: it closed the settings).
CASE="game settings: B on a page goes back to the list (0113)"
P0128="$PATCHES/0113-game-settings-b-goes-back-to-the-list.patch"
if [ -f "$P0128" ] && grep -q "^patches: .* 0113-game-settings-b-goes-back-to-the-list.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+			buttons_focus_group.focus_stack.clear()$' "$P0128" && grep -q '^+		buttons_focus_group.grab_focus()$' "$P0128"; then
  ok "the list is on the focus stack, alone, as the settings open"
else bad "a page of a game's settings has no list to go back to"; fi

# 0114: Guide with the on-screen keyboard up over a game (Mac VM, 2026-12-22: the menu opened unseen).
CASE="Guide from the keyboard over a game shows the menu (0114)"
P0129="$PATCHES/0114-guide-from-the-keyboard-over-a-game-shows-the-menu.patch"
if [ -f "$P0129" ] && grep -q "^patches: .* 0114-guide-from-the-keyboard-over-a-game-shows-the-menu.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+			if from == osk_state and to != osk_state and state_machine.has_state(in_game_state):$' "$P0129" \
  && [ "$(grep -c '^+.*_show_over_game()' "$P0129")" = 3 ]; then
  ok "a popup that takes the keyboard's place over a game shows the interface"
else bad "the main menu opens unseen from the keyboard over a game"; fi

# 0115: a game that ended is noticed at once (Pocket Max, 2026-12-22: the menus came back 3.4 s after Hades' last process).
CASE="a game that ended is noticed at once (0115)"
P0130="$PATCHES/0115-launch-manager-a-game-that-ended-is-noticed-at-once.patch"
if [ -f "$P0130" ] && grep -q "^patches: .* 0115-launch-manager-a-game-that-ended-is-noticed-at-once.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+	ended_timer.wait_time = 0.1$' "$P0130" && grep -q '^+	ended_timer.timeout.connect(launch_manager.check_ended)$' "$P0130" \
  && grep -q '^+	return has_reaper and state != STATE.STOPPED and not is_running()$' "$P0130" \
  && grep -q '^+	self.has_reaper = process_id > 0 and not Reaper.get_reaper_command().is_empty()$' "$P0130" \
  && ! grep -q '^-.*not_running_count' "$P0130"; then
  ok "its reaper's exit ends it; an app without one keeps the four checks"
else bad "the menus wait for four checks after a game has ended"; fi

# 0116: audio is mixed at PipeWire's 48 kHz (Pocket Max, 2026-12-22: resampling OGUI's always-playing stream took 2.6% of a core).
CASE="audio is mixed at 48 kHz (0116)"
P0131="$PATCHES/0116-audio-mix-at-48-khz.patch"
if [ -f "$P0131" ] && grep -q "^patches: .* 0116-audio-mix-at-48-khz.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+\[audio\]$' "$P0131" && grep -q '^+driver/mix_rate=48000$' "$P0131"; then
  ok "project.godot sets the mix rate PipeWire runs at"
else bad "PipeWire resamples OGUI's stream from 44.1 kHz all the time"; fi

# 0117: input after a dim gave every backlight the first one's level: two screens set apart came back the same.
CASE="each screen wakes from a dim to its own brightness (0117)"
P0132="$PATCHES/0117-power-saver-each-screen-wakes-to-its-own-brightness.patch"
if [ -f "$P0132" ] && grep -q "^patches: .* 0117-power-saver-each-screen-wakes-to-its-own-brightness.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^-				display.set_brightness(percent)$' "$P0132" && grep -q '^+				if percent >= 0.0:$' "$P0132" \
  && grep -q '^+					display.set_brightness(percent, DisplayManager.VALUE.ABSOLUTE, backlight)$' "$P0132"; then
  ok "every backlight gets the level it had, one that could not be read none"
else bad "a dim leaves both screens at the first one's brightness"; fi

# 0077 (folded from 0134): apps but no games (a freshly flashed card) left All Games with no card list; reading it crashed OGUI at every start.
CASE="a library with apps but no games does not crash the refresh (0077)"
P0091="$PATCHES/0077-library-apps-stay-off-all-games.patch"
if [ -f "$P0091" ] && grep -q "^patches: .* 0077-library-apps-stay-off-all-games.patch" "$ROOT/packages/opengamepadui/source.pin" \
  && grep -q '^+var _library := {0: {}, 1: {}}' "$P0091"; then
  ok "Installed and All Games have a card list before their first card"
else bad "the refresh reads a card list All Games does not have, and OGUI restarts forever"; fi

CASE="storage health (0119)"
P0134="$PATCHES/0119-disks-menu-storage-health-of-the-internal-ufs.patch"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
elif [ ! -f "$P0134" ] || ! grep -q "^patches: .* 0119-disks-menu-storage-health-of-the-internal-ufs.patch" "$ROOT/packages/opengamepadui/source.pin"; then
  bad "0119 is not in source.pin's patches"
else
  P134="$T/p134"; mkdir -p "$P134"
  added_file "$P0134" core/systems/disks/storage_health.gd > "$P134/storage_health.gd"
  grep -q '^static func parse(' "$P134/storage_health.gd" \
    && ok "the patch adds core/systems/disks/storage_health.gd" || bad "storage_health.gd not found in the patch"
  # The menu reads it in the background at each show, and keeps its rows below rebuilt cards.
  grep -q '^+	var cmd := Command.create("sh", StorageHealth.sh_args())$' "$P0134" \
    && grep -q '^+		_update_health()$' "$P0134" && ! grep -q '^+.*OS.execute' "$P0134" \
    && grep -q '^+	keep_nodes.append_array(health_rows.values())$' "$P0134" \
    && ok "the menu reads the health in the background and keeps its rows through a rebuild" \
    || bad "the menu reads the health on its own frame, or a rebuild drops its rows"
  # /sys/bus/platform/devices: a non-UFS device, a UFS controller without descriptors, the one with
  # them (its eol_info unreadable in the second tree).
  DEVS="$P134/devices"; mkdir -p "$DEVS/a600000.usb" "$DEVS/1d80000.ufsphy" \
    "$DEVS/1d84000.ufshc/health_descriptor" "$DEVS/1d84000.ufshc/device_descriptor"
  printf '0x01\n' > "$DEVS/1d84000.ufshc/health_descriptor/life_time_estimation_a"
  printf '0x0B\n' > "$DEVS/1d84000.ufshc/health_descriptor/life_time_estimation_b"
  printf '0x02\n' > "$DEVS/1d84000.ufshc/health_descriptor/eol_info"
  printf '0x0824\n' > "$DEVS/1d84000.ufshc/device_descriptor/manufacturing_date"
  cp -r "$DEVS" "$P134/devices-noeol"; rm "$P134/devices-noeol/1d84000.ufshc/health_descriptor/eol_info"
  mkdir -p "$P134/devices-emmc/4744000.mmc"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P134/project.godot"
  cat > "$P134/storage_health_test.gd" <<GD
extends SceneTree

const StorageHealth := preload("res://storage_health.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


# Run as Command runs it, the arguments as they are: OS.execute goes through a shell, which would
# expand the script's variables first.
func read(devices: String) -> Dictionary:
	var sh := OS.execute_with_pipe("sh", StorageHealth.sh_args(devices), false)
	while OS.is_process_running(sh["pid"]):
		OS.delay_msec(10)
	var pipe: FileAccess = sh["stdio"]
	var out := PackedByteArray()
	while true:
		var chunk := pipe.get_buffer(4096)
		if chunk.is_empty():
			break
		out.append_array(chunk)
	return StorageHealth.parse(out.get_string_from_utf8())


func _initialize() -> void:
	check("the UFS controller's descriptors, not the PHY's or another device's",
		read("$DEVS"), {"lifetime_a": "0x01", "lifetime_b": "0x0B", "eol": "0x02", "manufacturing_date": "0x0824"})
	check("a file it cannot read is empty, the others in place",
		read("$P134/devices-noeol"), {"lifetime_a": "0x01", "lifetime_b": "0x0B", "eol": "", "manufacturing_date": "0x0824"})
	check("no UFS health descriptor (an eMMC): nothing, and the rows stay hidden", read("$P134/devices-emmc"), {})
	check("no devices directory: nothing", read("$P134/none"), {})
	check("the default is the kernel's platform devices", StorageHealth.sh_args().size(), 3)
	check("lifetime 0x00: unknown", StorageHealth.lifetime_text("0x00"), "Unknown")
	check("lifetime 0x01: 0-10%", StorageHealth.lifetime_text("0x01"), "0-10% wear")
	check("lifetime 0x02: 10-20%", StorageHealth.lifetime_text("0x02"), "10-20% wear")
	check("lifetime 0x09: 80-90%", StorageHealth.lifetime_text("0x09"), "80-90% wear")
	check("lifetime 0x0A: 90-100%", StorageHealth.lifetime_text("0x0A"), "90-100% wear")
	check("lifetime 0x0a, lower case, the same", StorageHealth.lifetime_text("0x0a"), "90-100% wear")
	check("lifetime 0x0B: past its endurance", StorageHealth.lifetime_text("0x0B"), "Exceeded its endurance")
	check("lifetime out of range: as written", StorageHealth.lifetime_text("0x0C"), "0x0C")
	check("lifetime unreadable", StorageHealth.lifetime_text(""), "Not available")
	check("eol 0x01: normal", StorageHealth.eol_text("0x01"), "Normal")
	check("eol 0x02: warning", StorageHealth.eol_text("0x02"), "Warning (80% wear)")
	check("eol 0x03: critical", StorageHealth.eol_text("0x03"), "Critical (90% wear)")
	check("eol 0x00: unknown", StorageHealth.eol_text("0x00"), "Unknown")
	check("eol out of range: as written", StorageHealth.eol_text("0x04"), "0x04")
	check("date 0xMMYY: month and year", StorageHealth.date_text("0x0824"), "August 2024")
	check("date: January", StorageHealth.date_text("0x0119"), "January 2019")
	check("date: December", StorageHealth.date_text("0x1225"), "December 2025")
	check("date with no month: as written", StorageHealth.date_text("0x2408"), "0x2408")
	check("date not in BCD: as written", StorageHealth.date_text("0x0A24"), "0x0A24")
	check("date unreadable", StorageHealth.date_text(""), "Not available")
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P134" --script res://storage_health_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

CASE="UFS icon (0120)"
P0120="$PATCHES/0120-drive-card-a-ufs-icon-for-ufs-storage.patch"
if [ -z "$GODOT" ]; then
  printf '  skip %s -- no Godot (set RETROFORGE_GODOT to a Godot 4 binary)\n' "$CASE"
elif [ ! -f "$P0120" ] || ! grep -q "^patches: .* 0120-drive-card-a-ufs-icon-for-ufs-storage.patch" "$ROOT/packages/opengamepadui/source.pin"; then
  bad "0120 is not in source.pin's patches"
else
  # shown_disks.gd as 0053 adds it, then as 0120 changes it
  P120="$T/p120"; mkdir -p "$P120/core/systems/disks"
  added_file "$P0066" core/systems/disks/shown_disks.gd > "$P120/core/systems/disks/shown_disks.gd"
  if (cd "$P120" && git apply --include=core/systems/disks/shown_disks.gd "$P0120"); then
    ok "0120 applies to shown_disks.gd as 0053 adds it"
  else bad "0120 does not apply to shown_disks.gd"; fi
  grep -q '^+	if ShownDisks.is_ufs(device_path.get_file()):$' "$P0120" \
    && grep -q '^+const ufs_icon = preload("res://assets/icons/interface-ufs.svg")$' "$P0120" \
    && grep -q '^+++ b/assets/icons/interface-ufs.svg.import$' "$P0120" \
    && ok "the drive card picks the UFS icon, which the patch adds with its import" \
    || bad "the drive card does not pick interface-ufs.svg, or the patch lacks it"
  # /sys/class/block as the kernel links it: a UFS LUN and its partition, the same in a newer DT's
  # naming, an SD card, a USB disk, an eMMC, and a disk under the UFS PHY's name.
  SYS="$P120/sys"; mkdir -p "$SYS/class/block"
  link() { mkdir -p "$SYS/devices/$2"; ln -s "../../devices/$2" "$SYS/class/block/$1"; }
  link sda "platform/soc@0/1d84000.ufshc/host0/target0:0:0/0:0:0:0/block/sda"
  link sda17 "platform/soc@0/1d84000.ufshc/host0/target0:0:0/0:0:0:0/block/sda/sda17"
  link sdb "platform/soc@0/1d84000.ufs/host0/target0:0:0/0:0:0:1/block/sdb"
  link mmcblk0 "platform/soc@0/8804000.mmc/mmc_host/mmc0/mmc0:aaaa/block/mmcblk0"
  link sdc "platform/soc@0/a600000.usb/xhci-hcd.0.auto/usb1/1-1/1-1:1.0/host1/target1:0:0/1:0:0:0/block/sdc"
  link mmcblk1 "platform/soc@0/4744000.mmc/mmc_host/mmc1/mmc1:0001/block/mmcblk1"
  link sdd "platform/soc@0/1d80000.ufsphy/block/sdd"
  printf 'config_version=5\n[application]\nconfig/name="ogui-patches-test"\n' > "$P120/project.godot"
  cat > "$P120/ufs_icon_test.gd" <<GD
extends SceneTree

const ShownDisks := preload("res://core/systems/disks/shown_disks.gd")
var failed := 0


func check(what: String, got, want) -> void:
	if got == want:
		print("  ok   $CASE -- ", what)
	else:
		failed += 1
		print("  FAIL $CASE -- ", what, ": got ", got, ", want ", want)


func _initialize() -> void:
	check("a LUN under 1d84000.ufshc is UFS", ShownDisks.is_ufs("sda", "$SYS"), true)
	check("its partition too", ShownDisks.is_ufs("sda17", "$SYS"), true)
	check("a LUN under 1d84000.ufs (newer DTs) is UFS", ShownDisks.is_ufs("sdb", "$SYS"), true)
	check("an SD card is not", ShownDisks.is_ufs("mmcblk0", "$SYS"), false)
	check("a USB disk (an sd* too) is not", ShownDisks.is_ufs("sdc", "$SYS"), false)
	check("an eMMC is not", ShownDisks.is_ufs("mmcblk1", "$SYS"), false)
	check("a name under the UFS PHY is not", ShownDisks.is_ufs("sdd", "$SYS"), false)
	check("a disk not in sysfs is not", ShownDisks.is_ufs("sdz", "$SYS"), false)
	check("no disk is not", ShownDisks.is_ufs("", "$SYS"), false)
	check("no sysfs is not", ShownDisks.is_ufs("sda", "$P120/none"), false)
	quit(1 if failed else 0)
GD
  out="$(HOME="$T/home" XDG_CONFIG_HOME="$T/config" timeout 60 "$GODOT" --headless --path "$P120" --script res://ufs_icon_test.gd 2>&1)"; rc=$?
  printf '%s\n' "$out" | grep -E '^  (ok|FAIL) '
  n_ok="$(printf '%s\n' "$out" | grep -c '^  ok ')"; n_bad="$(printf '%s\n' "$out" | grep -c '^  FAIL ')"
  PASS=$((PASS + n_ok)); FAIL=$((FAIL + n_bad))
  if [ "$rc" -ne 0 ] && [ "$n_bad" -eq 0 ]; then
    bad "Godot failed (rc $rc): $(printf '%s\n' "$out" | grep -E 'ERROR|error' | head -3)"
  fi
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
