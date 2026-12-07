extends RefCounted
## Settings > Display > "Screensaver" and "Screensaver style": after the chosen time with no input in
## OGUI's menus, a screensaver in the manner of Steam's Big Picture one covers the screen
## (screensaver_screen.gd): the art of the games on the device, the RetroForge logo bouncing around,
## or black with the panel turned off (Power off). Any input takes it away and does nothing else.
##
## Not while a game or app runs: its own screen is what the player left there. With Power off the
## panel still turns off then, after GAME_OFF_MINUTES without input (the input that wakes it reaches
## the game too). On the charger as on battery. OGUI's PowerSaver is left as it is, so the screen
## still dims after 5 minutes without input and the board suspends after 20 on battery.
##
## Input is watched as PowerSaver watches it (0048): the root window's window_input, emitted before
## any node handles the event, and a stick resting below 0.2 is not activity; during a game also
## gamescope's input counters (keyboard, mouse and touch reach the game, not OGUI).
## A wake from sleep counts as input too: PowerSaver suspends the board with the screensaver up, and
## the power key press that wakes it is grabbed by retroforge-suspend, so OGUI never sees it. While
## the screensaver is up or the panel is off, the stamp retroforge-suspend writes at each resume is
## watched; when it changes the screensaver goes, as for a button.
## Stored in OGUI's settings, section "retroforge": screensaver_minutes (0 is off) and
## screensaver_style ("art", "logo" or "off"). Absent: 3 minutes of game art, or on an OLED panel
## (RETROFORGE_PANEL_OLED) Power off after 1 minute.

const GeneralBox := preload("general_box.gd")
const SECTION := "retroforge"
const KEY_MINUTES := "screensaver_minutes"
const KEY_STYLE := "screensaver_style"
const MINUTES := [0, 1, 3, 5, 10]
const STYLES := ["art", "logo", "off"]
const STYLE_NAMES := ["Game art", "Bouncing logo", "Power off"]
const STICK_ACTIVITY := 0.2
const GAME_OFF_MINUTES := 10  # after PowerSaver's dim at 5
const OFF_AFTER_SECS := 1.0  # Power off: the screen fades to black first
const INPUT_POLL_SECS := 1.0
const WAKE_POLL_SECS := 1.0

var settings := load("res://core/global/settings_manager.tres") as SettingsManager
var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
var gamescope := load("res://core/systems/gamescope/gamescope.tres") as GamescopeInstance
## Turns the panel off and on (gamescope's drm_sleep_internal_screen; with it a dual-screen board's
## second panel, gamescope 0061). A seam for tests.
var panel_tool := "gamescopectl"
## Stamped by retroforge-suspend at every resume (RETROFORGE_RESUMED_FILE there). A seam for tests.
var resumed_file := "/run/retroforge/resumed"
var dropdown_scene := load("res://core/ui/components/dropdown.tscn") as PackedScene
var logger := Log.get_logger("RetroForgeScreensaver", Log.LEVEL.INFO)
var tree: SceneTree
var _screen_script: Script
var _logo_path := ""
var _timer: Timer
var _game_timer: Timer  # Power off during a game
var _poll_timer: Timer  # gamescope's input counters, while _game_timer runs
var _counters := {}
var _wake_timer: Timer  # resumed_file, while the screensaver is up or the panel is off
var _resumed_seen := ""
var _panel_off := false
var _screen: Node  # screensaver_screen.gd, while it is up
var _minutes_row: Control  # OGUI Dropdown
var _style_row: Control  # OGUI Dropdown


func setup(scene_tree: SceneTree, plugin_base: String) -> RefCounted:
	tree = scene_tree
	_screen_script = load(plugin_base.path_join("screensaver_screen.gd"))
	_logo_path = plugin_base.path_join("screensaver_logo.png")
	_timer = Timer.new()
	_timer.name = "RetroForgeScreensaverTimer"
	_timer.one_shot = true
	_timer.timeout.connect(_on_idle)
	tree.root.add_child(_timer)
	_game_timer = Timer.new()
	_game_timer.name = "RetroForgeScreenOffTimer"
	_game_timer.one_shot = true
	_game_timer.timeout.connect(_on_game_idle)
	tree.root.add_child(_game_timer)
	_poll_timer = Timer.new()
	_poll_timer.name = "RetroForgeInputCounterTimer"
	_poll_timer.wait_time = INPUT_POLL_SECS
	_poll_timer.timeout.connect(_on_poll)
	tree.root.add_child(_poll_timer)
	_wake_timer = Timer.new()
	_wake_timer.name = "RetroForgeWakeTimer"
	_wake_timer.wait_time = WAKE_POLL_SECS
	_wake_timer.timeout.connect(_on_wake_poll)
	tree.root.add_child(_wake_timer)
	tree.root.window_input.connect(_on_input)
	launch_manager.app_launched.connect(_on_app_launched)
	launch_manager.all_apps_stopped.connect(_restart)
	_restart()
	return self


## Add both rows to `into` at index `at` (Settings > Display's Screensaver section), else under
## Settings > General's Animated Effects. False when the layout differs; the screensaver still runs
## then, with the stored settings.
func attach(into: Node = null, at := -1) -> bool:
	var box: Node = into if into else GeneralBox.find(tree.root.find_child("GeneralSettings", true, false))
	var after: Node = box.get_node_or_null("AnimatedEffectsToggle") if box and not into else null
	if not (into or after):
		return false
	if not into:
		at = after.get_index() + 1
	elif at < 0:
		at = box.get_child_count()
	_minutes_row = dropdown_scene.instantiate()
	_minutes_row.name = "RetroForgeScreensaver"
	_minutes_row.title = "Screensaver"
	_minutes_row.description = "Comes up after this long without input in the menus. With Power off, a game's screen also turns off after %d minutes without input. Any button brings it back." % GAME_OFF_MINUTES
	_style_row = dropdown_scene.instantiate()
	_style_row.name = "RetroForgeScreensaverStyle"
	_style_row.title = "Screensaver style"
	_style_row.description = "Game art: your library's games, installed or not, the last played first. Bouncing logo: the RetroForge logo. Power off: the screen turns off, which spares an OLED panel."
	box.add_child(_minutes_row)
	box.add_child(_style_row)
	box.move_child(_minutes_row, at)
	box.move_child(_style_row, at + 1)
	# Only now, in the tree: a Dropdown's items before its _ready segfault OGUI (tests/test-plugin.sh).
	_minutes_row.clear()  # dropdown.tscn ships one placeholder item
	for m in MINUTES:
		_minutes_row.add_item("Off" if m == 0 else "After %d minute%s" % [m, "" if m == 1 else "s"])
	_style_row.clear()
	for style_name in STYLE_NAMES:
		_style_row.add_item(style_name)
	_show_rows()
	_minutes_row.item_selected.connect(_on_minutes_selected)
	_style_row.item_selected.connect(_on_style_selected)
	return true


func detach() -> void:
	if tree.root.window_input.is_connected(_on_input):
		tree.root.window_input.disconnect(_on_input)
	if launch_manager.app_launched.is_connected(_on_app_launched):
		launch_manager.app_launched.disconnect(_on_app_launched)
	if launch_manager.all_apps_stopped.is_connected(_restart):
		launch_manager.all_apps_stopped.disconnect(_restart)
	_set_panel_off(false)
	for node in [_timer, _game_timer, _poll_timer, _wake_timer, _screen, _minutes_row, _style_row]:
		if is_instance_valid(node):
			node.queue_free()


## An OLED panel (the board profile's RETROFORGE_PANEL_OLED, exported by retroforge-session).
static func oled() -> bool:
	return OS.get_environment("RETROFORGE_PANEL_OLED") == "1"


static func default_minutes() -> int:
	return 1 if oled() else 3


static func default_style() -> String:
	return "off" if oled() else "art"


## Minutes without input before it comes up; 0 is off.
func minutes() -> int:
	var m := settings.get_value(SECTION, KEY_MINUTES, default_minutes()) as int
	return m if m in MINUTES else default_minutes()


func style() -> String:
	var s := str(settings.get_value(SECTION, KEY_STYLE, default_style()))
	return s if s in STYLES else default_style()


func _show_rows() -> void:
	_minutes_row.select(MINUTES.find(minutes()))
	_style_row.select(STYLES.find(style()))
	_style_row.disabled = minutes() == 0


func _on_minutes_selected(index: int) -> void:
	if index >= 0 and index < MINUTES.size():
		settings.set_value(SECTION, KEY_MINUTES, MINUTES[index])
		logger.info("screensaver: " + ("off" if MINUTES[index] == 0 else "after %d min" % MINUTES[index]))
	_show_rows()
	_restart()


func _on_style_selected(index: int) -> void:
	if index >= 0 and index < STYLES.size():
		settings.set_value(SECTION, KEY_STYLE, STYLES[index])
	_show_rows()
	_restart()


func _on_input(event: InputEvent) -> void:
	var motion := event as InputEventJoypadMotion
	if motion and absf(motion.axis_value) < STICK_ACTIVITY:
		return
	if _is_stream_guest_event(event):
		return
	_on_activity()


func _on_activity() -> void:
	_set_panel_off(false)
	if is_instance_valid(_screen) and _screen.showing:
		_screen.dismiss()
		logger.info("screensaver closed by input")
	_restart()


## A Play Together guest's gamepad: Sunshine plugs each guest in as an Xbox Series pad (045e:0b13),
## which Godot's joypad driver reads too. Its input is the guest's play, not this device's user, so it
## neither closes the screensaver, turns the panel back on, nor restarts the countdowns (as OGUI
## 0048's PowerSaver).
static func _is_stream_guest_event(event: InputEvent) -> bool:
	if not (event is InputEventJoypadButton or event is InputEventJoypadMotion):
		return false
	var info := Input.get_joy_info(event.device)
	return info.get("vendor_id", "") == "1118" and info.get("product_id", "") == "2835"


## The idle countdowns start over (or stop, when the screensaver is off).
func _restart() -> void:
	_timer.stop()
	_game_timer.stop()
	_poll_timer.stop()
	if minutes() == 0:
		return
	_timer.start(minutes() * 60)
	if style() == "off" and not launch_manager.get_running().is_empty():
		_game_timer.start(GAME_OFF_MINUTES * 60)
		_poll_timer.start()


func _on_idle() -> void:
	if minutes() == 0 or is_instance_valid(_screen) or not launch_manager.get_running().is_empty():
		return
	_screen = _screen_script.new()
	_screen.setup(style(), _logo_path)
	tree.root.add_child(_screen)  # the last child: its _input sees every event first
	logger.info("screensaver up (%s) after %d min without input" % [style(), minutes()])
	_watch_wake()
	if style() == "off":
		tree.create_timer(OFF_AFTER_SECS).timeout.connect(_off_if_showing.bind(_screen))


func _off_if_showing(screen: Node) -> void:
	if is_instance_valid(screen) and screen == _screen and screen.showing:
		_set_panel_off(true)


## Power off during a game: no input for GAME_OFF_MINUTES.
func _on_game_idle() -> void:
	_poll_timer.stop()
	if style() == "off" and minutes() > 0 and not launch_manager.get_running().is_empty():
		logger.info("screen off after %d min without input in a game" % GAME_OFF_MINUTES)
		_set_panel_off(true)


## Keyboard, mouse and touch input go to the game, not OGUI: gamescope counts them per Xwayland.
func _on_poll() -> void:
	if not gamescope:
		return
	var moved := false
	for type in [gamescope.XWAYLAND_TYPE_PRIMARY, gamescope.XWAYLAND_TYPE_OGUI]:
		var xwayland := gamescope.get_xwayland(type)
		if not xwayland:
			continue
		var count := xwayland.get_input_counter()
		moved = moved or (type in _counters and _counters[type] != count)
		_counters[type] = count
	if moved:
		_on_activity()


func _set_panel_off(off: bool) -> void:
	if off == _panel_off:
		return
	_panel_off = off
	if off:
		_watch_wake()
	var out := []
	if OS.execute(panel_tool, ["drm_sleep_internal_screen", "1" if off else "0"], out, true) != 0:
		logger.warn("could not turn the panel %s: %s" % ["off" if off else "on", "".join(out).strip_edges()])
	else:
		logger.info("panel " + ("off" if off else "on"))


## A launch while it is up (from another device over OGUI's socket): the game's screen, not ours.
func _on_app_launched(_app: RunningApp) -> void:
	_set_panel_off(false)
	if is_instance_valid(_screen) and _screen.showing:
		_screen.dismiss()
	_restart()


## Start watching resumed_file, from the stamp it holds now: only a resume after this counts.
func _watch_wake() -> void:
	if _wake_timer.is_stopped():
		_resumed_seen = _read_resumed()
		_wake_timer.start()


## The device woke from sleep (fake or kernel suspend): the screensaver goes and the panel comes on,
## as for a button. The timer stops once neither is up.
func _on_wake_poll() -> void:
	if not (_panel_off or (is_instance_valid(_screen) and _screen.showing)):
		_wake_timer.stop()
		return
	var stamp := _read_resumed()
	if stamp == _resumed_seen:
		return
	_resumed_seen = stamp
	logger.info("woke from sleep: screensaver closed")
	_on_activity()


func _read_resumed() -> String:
	if not FileAccess.file_exists(resumed_file):
		return ""
	return FileAccess.get_file_as_string(resumed_file).strip_edges()
