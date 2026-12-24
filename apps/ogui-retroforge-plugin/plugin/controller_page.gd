extends ScrollContainer

## Game settings > Controller: a game's pad, its gyro aiming and its button remapping, in one place
## (user decision 2026-12-20: one page, two ways in). The game page's Gamepad button, the running
## game card's and the quick bar's open Game settings here (OGUI patch 0089 puts SECTION in the
## game-settings state's "section" meta); its own button sits in Game settings' list.
## - Controller, for a Steam, GOG or Epic game: the pad it sees (pad_types.gd), the Xbox 360 pad by
##   default (OGUI patch 0087) or any other InputPlumber pad, kept as OGUI's per-game gamepad type,
##   which LaunchManager applies while the game has the screen (patch 0085). A ROM gets none: its
##   emulator's seeded mapping names the handheld's own DualSense Edge.
## - Gyro, Gyro on, Gyro sensitivity, Invert gyro, for such a game on a pad with a gyro (gyro_aim.gd;
##   OGUI patch 0088 puts them in the game's profile, InputPlumber patch 0007 aims).
## - Button remapping: OGUI's gamepad page for the game (its own pad type hidden, patch 0089), whose
##   Back returns here.
## Wired as game_settings_page.gd: the button replaces the game-settings state with this page's on
## focus and hands the page the focus when pressed; the page fades with its State.

const TITLE := "Controller"
## What OGUI patch 0089's Gamepad buttons put in the game-settings state's "section" meta.
const SECTION := "controller"
const STEAM_LIBRARY_ID := "retroforge-steam"
const STORE_LIBRARY_IDS := ["retroforge-gog", "retroforge-epic"]

const PadTypes := preload("pad_types.gd")
const GyroAim := preload("gyro_aim.gd")
const StoreChoice := preload("store_choice.gd")

const CONTROLLER_ABOUT := "The pad this game sees. Xbox 360 is the one every game knows, with Xbox buttons. DualSense gives PlayStation buttons and motion to a game made for it; DualSense Edge adds its back buttons, which older games do not know (Hades). Default: Xbox 360."
## While the game runs, first: a change reaches it at once (user, 2026-12-20: allowed, with a warning).
const IN_GAME_WARNING := "The game is running: it gets the new pad as soon as you return to it, as one pad unplugged and another plugged in. Some games only notice after a restart."
const GYRO_ABOUT := "Aims with the handheld's motion, as Steam Input does. Right stick, Left stick and Mouse move as the handheld turns: Right stick suits most games; Mouse is the most precise, but some games then show keyboard buttons or ignore it. A tilt holds the stick where the handheld points, for a cursor or crosshair a game moves with a stick (West of Loathing): its centre is how the handheld is held when the gyro turns on. Default: Off."
const GYRO_ON_ABOUT := "When the gyro aims: always, or with one of the handheld's back or extra buttons: while it is held, except while it is held, or each press turning it on or off. With a tilt always on, holding the left back button sets the centre again. On the Xbox 360 pad the game never sees those buttons."
const GYRO_SPEED_ABOUT := "How far the aim moves for a turn of the handheld. With a tilt, how far to tilt it for the stick's edge: Low about 30 degrees, Medium 20, High 12. Default: Medium."
const GYRO_INVERT_ABOUT := "Turns the gyro's up and down, or its left and right, the other way. Default: Off."
const REMAP_ABOUT := "Changes what the handheld's buttons do in this game, with the buttons of the pad it sees."
const REMAP_ROM_ABOUT := "Changes what the handheld's buttons do in this game. Emulators get the handheld's own pad, a DualSense Edge, which their controls are set up for."

var game_settings_state := load("res://assets/state/states/game_settings.tres") as State
var global_state_machine := load("res://assets/state/state_machines/global_state_machine.tres") as StateMachine
var in_game_state := load("res://assets/state/states/in_game.tres") as State
var notification_manager := load("res://core/global/notification_manager.tres")
var library_manager := load("res://core/global/library_manager.tres") as LibraryManager
var gamepad_settings_state := load("res://assets/state/states/gamepad_settings.tres") as State
var settings_state_machine := load("res://assets/state/state_machines/game_settings_state_machine.tres") as StateMachine
var menu_state_machine := load("res://assets/state/state_machines/menu_state_machine.tres") as StateMachine
var focus_stack := load("res://core/ui/card_ui/launch/game_settings_focus.tres")
var dropdown_scene := load("res://core/ui/components/dropdown.tscn") as PackedScene
var button_scene := load("res://core/ui/components/card_button.tscn") as PackedScene
var setting_button_scene := load("res://core/ui/components/card_button_setting.tscn") as PackedScene
var focus_group_scene := load("res://core/systems/input/focus_group.tscn") as PackedScene
var state_updater_scene := load("res://core/systems/state/state_updater.tscn") as PackedScene
var state_watcher_scene := load("res://core/systems/state/state_watcher.tscn") as PackedScene
var _ogui_settings := load("res://core/global/settings_manager.tres") as SettingsManager
var _input_plumber := load("res://core/systems/input/input_plumber.tres") as InputPlumberInstance
var logger := Log.get_logger("RetroForgeController", Log.LEVEL.INFO)

var button: Control  # this section's entry in Game settings' list
var _state := State.new()
var _rows: VBoxContainer
var _focus_group: FocusGroup
var _card: LibraryItem  # the game, for Button remapping
var _section := ""  # the OGUI settings section of the launch item that runs it, "" for no PC game
var _controller: Control
var _controller_values: Array = []  # what each item saves ("" erases: the default, Xbox 360)
var _gyro: Control
var _gyro_on: Control
var _gyro_speed: Control
var _gyro_invert: Control
var _gyro_on_values: Array = []  # what each Gyro on item saves (GyroAim.activation_items())
var _back_buttons: Array = []  # the pad's back buttons (GyroAim.back_buttons())
var _remap: Control
var _in_game := false  # Game settings opened over the running game


## Add the page and its button to OGUI's game settings screen, after `after` (the RetroForge
## section's button) or the Library one. False when its layout is not the one this was written
## against (then nothing is added).
func attach(menu: Node, after: Control = null) -> bool:
	var buttons: Node = menu.find_child("ButtonsContainer", true, false)
	var library_page: Node = menu.find_child("LibrarySettings", true, false)
	if not (buttons and library_page):
		return false
	_state.name = SECTION
	_build_page()
	library_page.get_parent().add_child(self)
	_build_button(buttons, after)
	game_settings_state.state_entered.connect(_on_game_settings_entered)
	return true


func detach() -> void:
	if game_settings_state.state_entered.is_connected(_on_game_settings_entered):
		game_settings_state.state_entered.disconnect(_on_game_settings_entered)
	if is_instance_valid(button):
		button.queue_free()
	queue_free()


func _build_page() -> void:
	name = "RetroForgeController"
	visible = false
	follow_focus = true
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL

	var watcher = state_watcher_scene.instantiate()
	watcher.state = _state
	var fade := FadeEffect.new()
	fade.target = self
	fade.on_signal = "state_entered"
	fade.fade_out_signal = "state_exited"
	watcher.add_child(fade)
	add_child(watcher)

	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	for side in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 4)
	add_child(margin)
	_rows = VBoxContainer.new()
	margin.add_child(_rows)

	_focus_group = focus_group_scene.instantiate() as FocusGroup
	_focus_group.focus_stack = focus_stack
	_rows.add_child(_focus_group)
	# Controller, Button remapping, then the gyro rows (user, 2026-12-20)
	_controller = _row("Controller", CONTROLLER_ABOUT, _on_controller_selected)
	_remap = setting_button_scene.instantiate()
	_remap.text = "Button remapping"
	_remap.button_text = "Remap"
	_remap.description = REMAP_ABOUT
	_remap.pressed.connect(_on_remap)
	_rows.add_child(_remap)
	_gyro = _row("Gyro", GYRO_ABOUT, _on_gyro_selected)
	_gyro_on = _row("Gyro on", GYRO_ON_ABOUT, _on_gyro_on_selected)
	_gyro_speed = _row("Gyro sensitivity", GYRO_SPEED_ABOUT, _on_gyro_speed_selected)
	_gyro_invert = _row("Invert gyro", GYRO_INVERT_ABOUT, _on_gyro_invert_selected)
	_focus_group.current_focus = _remap


func _row(title: String, description: String, selected: Callable) -> Control:
	var row = dropdown_scene.instantiate()
	row.title = title
	row.description = description
	row.visible = false
	row.item_selected.connect(selected)
	_rows.add_child(row)
	return row


func _build_button(buttons: Node, after: Control) -> void:
	button = button_scene.instantiate()
	button.name = "RetroForgeControllerButton"
	button.text = TITLE
	var show_page = state_updater_scene.instantiate()
	show_page.state_machine = settings_state_machine
	show_page.state = _state
	show_page.action = 3  # StateUpdater.ACTION.REPLACE, as the screen's own buttons
	show_page.on_signal = "focus_entered"
	button.add_child(show_page)
	var enter := FocusGroupSetter.new()
	enter.target = _focus_group
	enter.on_signal = "pressed"
	button.add_child(enter)

	if not is_instance_valid(after):
		after = buttons.find_child("LibraryButton", false, false)
	buttons.add_child(button)
	if after:
		buttons.move_child(button, after.get_index() + 1)
	var group := buttons.find_child("FocusGroup", false, false)
	if group:
		group.recalculate_focus()


## Fill the rows for the game Game settings opened on; open this section when its opener asked.
func _on_game_settings_entered(from: State) -> void:
	if from == gamepad_settings_state:
		# Back from Button remapping: OGUI patch 0089 keeps the game and this section
		_remap.grab_focus.call_deferred()
		return
	# Same lookup order as game_settings.gd, so the page always configures the titled game.
	var item = game_settings_state.get_meta("item") if game_settings_state.has_meta("item") \
		else game_settings_state.data.get("item")
	_card = item if item is LibraryItem else null
	# Over a running game OGUI hands over LibraryItem.new_from_launch_item(), a name with no launch
	# items, so no row found the game's store: the library's own item of that name has them.
	if _card and _card.launch_items.is_empty() and library_manager.has_app(_card.name):
		_card = library_manager.get_app_by_name(_card.name)
	var launch := _pc_launch_item(_card)
	_section = PadTypes.section(launch.name) if launch else ""
	_in_game = global_state_machine.has_state(in_game_state)
	_controller.description = (IN_GAME_WARNING + "\n" + CONTROLLER_ABOUT) if _in_game else CONTROLLER_ABOUT
	_fill_controller()
	_fill_gyro()
	_remap.description = REMAP_ABOUT if _section != "" else REMAP_ROM_ABOUT
	_focus_group.current_focus = _controller if _controller.visible else _remap
	_focus_group.recalculate_focus()
	if game_settings_state.has_meta("section"):
		var asked := str(game_settings_state.get_meta("section"))
		game_settings_state.remove_meta("section")
		if asked == SECTION:
			# After game_settings.gd's own deferred focus on the first section: ours is queued later.
			_open.call_deferred()


## This section shown, its first row focused, as a press on its button does.
func _open() -> void:
	button.grab_focus()
	button.pressed.emit()


## The launch item a Steam, GOG or Epic game starts from (the copy its Store row picks, as the
## RetroForge section's rows), or null for anything else.
func _pc_launch_item(card: LibraryItem) -> LibraryLaunchItem:
	if card == null:
		return null
	var active := StoreChoice.active(card, _ogui_settings)
	var steam_item: LibraryLaunchItem = card.get_launch_item(STEAM_LIBRARY_ID)
	if steam_item and (active == "" or active == STEAM_LIBRARY_ID) \
			and steam_item.metadata and int(steam_item.metadata.get("steam_app", 0)) > 0:
		return steam_item
	var order := STORE_LIBRARY_IDS.duplicate()
	if active in order:
		order.erase(active)
		order.push_front(active)
	for library_id in order:
		var store_item: LibraryLaunchItem = card.get_launch_item(library_id)
		if store_item and store_item.installed:
			return store_item
	return null


## Controller: the type saved in OGUI's settings for the launch item that runs the game, the default
## (Xbox 360) when none. select() does not emit item_selected, so loading never saves.
func _fill_controller() -> void:
	_controller.visible = _section != ""
	_controller_values.clear()
	_controller.clear()
	if _section == "":
		return
	var saved := str(_ogui_settings.get_value(_section, PadTypes.CONTROLLER_KEY, ""))
	for item in PadTypes.items(saved):
		_controller_values.append(item[0])
		_controller.add_item("Default (%s)" % item[1] if item[0] == "" else item[1])
	_controller.select(_controller_values.find(PadTypes.choice(saved)))


func _on_controller_selected(index: int) -> void:
	if _section == "" or index < 0 or index >= _controller_values.size():
		return
	var value: String = _controller_values[index]
	if value == "":
		_ogui_settings.erase_section_key(_section, PadTypes.CONTROLLER_KEY)
	else:
		_ogui_settings.set_value(_section, PadTypes.CONTROLLER_KEY, value)
	logger.info("%s: controller %s" % [_section, value if value != "" else "the default (Xbox 360)"])
	if _in_game and _card:
		notification_manager.show(Notification.new("%s gets the %s pad when you return to it. If it does not respond, restart the game." % [
			_card.name, str(PadTypes.CONTROLLER_LABELS.get(value if value != "" else "xb360", value))]))


## Gyro, for a PC game on a pad with a gyro (gyro_aim.gd), saved in the Controller row's section.
## Gyro on offers the back buttons the pad has. The rows after Gyro show only while it is on.
## select() does not emit item_selected, so loading never saves.
func _fill_gyro() -> void:
	var capabilities := []
	for device in _input_plumber.get_composite_devices():
		capabilities.append_array(Array(device.capabilities))
	_back_buttons = GyroAim.back_buttons(capabilities)
	_gyro.visible = _section != "" and GyroAim.has_gyro(capabilities)
	_gyro.clear()
	if _gyro.visible:
		var modes: Array = GyroAim.MODES.map(func(item: Array) -> String: return item[0])
		for item in GyroAim.MODES:
			_gyro.add_item("Default (Off)" if item[0] == "" else item[1])
		_gyro.select(maxi(0, modes.find(_output())))
	_fill_gyro_details()


## Gyro on, Gyro sensitivity and Invert gyro for the saved Gyro: a tilt has its own sensitivity
## steps and says which button recentres.
func _fill_gyro_details() -> void:
	for row in [_gyro_on, _gyro_speed, _gyro_invert]:
		row.clear()
	_gyro_on_values.clear()
	var on: bool = _gyro.visible and _gyro.selected > 0
	for row in [_gyro_on, _gyro_speed, _gyro_invert]:
		row.visible = on
	if on:
		var output := _output()
		for item in GyroAim.activation_items(_back_buttons, GyroAim.is_tilt(output)):
			_gyro_on_values.append(item[0])
			_gyro_on.add_item(item[1])
		var activation := GyroAim.activation_choice(str(_ogui_settings.get_value(_section, GyroAim.ACTIVATION, "")),
			str(_ogui_settings.get_value(_section, GyroAim.BUTTON, "")))
		_gyro_on.select(maxi(0, _gyro_on_values.find(activation)))
		var steps := GyroAim.sensitivities(output)
		var values: Array = steps.map(func(item: Array) -> String: return item[0])
		for item in steps:
			_gyro_speed.add_item("Default (%s)" % item[1] if item[0] == "" else item[1])
		_gyro_speed.select(maxi(0, values.find(str(_ogui_settings.get_value(_section, GyroAim.SENSITIVITY, "")))))
		for item in GyroAim.INVERTS:
			_gyro_invert.add_item("Default (Off)" if item[2] == "Off" else item[2])
		_gyro_invert.select(GyroAim.invert_index(_ogui_settings.get_value(_section, GyroAim.INVERT_X, false) == true,
			_ogui_settings.get_value(_section, GyroAim.INVERT_Y, false) == true))
	_focus_group.recalculate_focus()


func _output() -> String:
	return str(_ogui_settings.get_value(_section, GyroAim.OUTPUT, ""))


func _on_gyro_selected(index: int) -> void:
	if _section == "" or index < 0 or index >= GyroAim.MODES.size():
		return
	var before := _output()
	var output: String = GyroAim.MODES[index][0]
	GyroAim.save_value(_ogui_settings, _section, GyroAim.OUTPUT, output)
	# The same sensitivity step for the new kind of aim (a tilt's are degrees, a turn's a speed)
	if GyroAim.is_tilt(before) != GyroAim.is_tilt(output):
		var saved := str(_ogui_settings.get_value(_section, GyroAim.SENSITIVITY, ""))
		GyroAim.save_value(_ogui_settings, _section, GyroAim.SENSITIVITY, GyroAim.carried_sensitivity(saved, before, output))
	GyroAim.save_recentre(_ogui_settings, _section, _back_buttons)
	logger.info("%s: gyro %s" % [_section, GyroAim.MODES[index][1]])
	_fill_gyro_details()


func _on_gyro_on_selected(index: int) -> void:
	if _section == "" or index < 0 or index >= _gyro_on_values.size():
		return
	GyroAim.save_activation(_ogui_settings, _section, _gyro_on_values[index])
	GyroAim.save_recentre(_ogui_settings, _section, _back_buttons)


func _on_gyro_speed_selected(index: int) -> void:
	var steps := GyroAim.sensitivities(_output())
	if _section == "" or index < 0 or index >= steps.size():
		return
	GyroAim.save_value(_ogui_settings, _section, GyroAim.SENSITIVITY, steps[index][0])


func _on_gyro_invert_selected(index: int) -> void:
	if _section == "" or index < 0 or index >= GyroAim.INVERTS.size():
		return
	GyroAim.save_value(_ogui_settings, _section, GyroAim.INVERT_X, GyroAim.INVERTS[index][0])
	GyroAim.save_value(_ogui_settings, _section, GyroAim.INVERT_Y, GyroAim.INVERTS[index][1])


## OGUI's gamepad page for this game, over Game settings: Back returns here (OGUI patch 0089). It
## remaps the pad Settings > Controllers last opened while it is there, else the handheld's own
## (InputPlumber's first): the page needs one ("dbus_path"), which only that menu set, so after a
## boot it said "No gamepad to configure".
func _on_remap() -> void:
	if _card == null:
		return
	var paths: Array = _input_plumber.get_composite_devices().map(func(device) -> String: return device.dbus_path)
	if not str(gamepad_settings_state.get_meta("dbus_path", "")) in paths and not paths.is_empty():
		gamepad_settings_state.set_meta("dbus_path", paths[0])
	gamepad_settings_state.set_meta("item", _card)
	menu_state_machine.push_state(gamepad_settings_state)
