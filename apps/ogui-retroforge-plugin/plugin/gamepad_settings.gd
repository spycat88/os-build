extends RefCounted
## Settings > Controllers: a Calibration section under OGUI's Gamepad Settings button, on boards
## whose pad calibrates (an input device with calibration/axes: the MCU pads of kernel patch 0742;
## docs/gamepad-calibration.md).
##
##   Calibrate Gamepad     Gamepad calibrated / not calibrated                   [Calibrate]
##   Left/Right stick deadzone (%)   0-15 % of the axis' shorter side, saved as it moves
##   Reset calibration     back to the driver's defaults, saved values deleted   [Reset]
##
## Calibrate runs gamepad_wizard.gd in place of the page's rows. Everything goes through
## retroforge-gamepadd (gamepad_client.gd); the rows follow its Status() each time the page shows
## and after every change.

const GamepadMath := preload("gamepad_math.gd")
const GamepadClient := preload("gamepad_client.gd")
const GamepadWizard := preload("gamepad_wizard.gd")
const INPUT_DIR := "/sys/class/input"
## A deadzone change is saved once the slider rests this long.
const SAVE_DELAY_S := 0.6

var section_scene := load("res://core/ui/components/section_label.tscn") as PackedScene
var setting_scene := load("res://core/ui/components/card_button_setting.tscn") as PackedScene
var slider_scene := load("res://core/ui/components/slider.tscn") as PackedScene
var logger := Log.get_logger("RetroForgeGamepad", Log.LEVEL.INFO)
var tree: SceneTree
var input_dir := INPUT_DIR
var client := GamepadClient.new()
var _page: Control
var _box: Node
var _nodes: Array[Node] = []
var _calibrate_row: Control
var _reset_row: Control
var _sliders := {}  # "left"/"right" -> OGUI Slider
var _wizard: GamepadWizard
var _device := {}  # Status()'s first pad
var _hidden: Array[Control] = []  # rows hidden while the wizard runs
var _syncing := false  # setting the sliders from a status, not from the player
var _pending := {}  # stick -> deadzone % waiting to be saved
var _save_generation := 0


func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	return self


## Whether any input device under `dir` has a calibration group.
static func has_calibratable_pad(dir: String) -> bool:
	var names := PackedStringArray()
	names.append_array(DirAccess.get_directories_at(dir))
	names.append_array(DirAccess.get_files_at(dir))  # sysfs class entries are symlinks
	for entry in names:
		if entry.begins_with("input") and FileAccess.file_exists(dir.path_join(entry).path_join("device/calibration/axes")):
			return true
	return false


## The rows on Settings > Controllers. False when the page is not the expected one or no pad
## calibrates.
func attach() -> bool:
	_page = tree.root.find_child("GeneralControllerSettings", true, false) as Control
	_box = _page.get_node_or_null("MarginContainer/VBoxContainer") if _page else null
	if not _box or not has_calibratable_pad(input_dir):
		return false
	var label = section_scene.instantiate()
	label.text = "Calibration"
	_add(label)
	_calibrate_row = _row("RetroForgeCalibrate", "Calibrate Gamepad", "Calibrate")
	_calibrate_row.pressed.connect(_start_wizard)
	for stick in ["left", "right"]:
		var slider = slider_scene.instantiate()
		slider.name = "RetroForge%sStickDeadzone" % stick.capitalize()
		slider.text = "%s stick deadzone (%%)" % stick.capitalize()
		_add(slider)
		slider.min_value = 0
		slider.max_value = GamepadMath.DEADZONE_MAX_PCT
		slider.step = 1
		slider.value_changed.connect(_on_deadzone_changed.bind(stick))
		_sliders[stick] = slider
	_reset_row = _row("RetroForgeResetCalibration", "Reset calibration", "Reset")
	_reset_row.description = "Removes the calibration data and resets the controller."
	_reset_row.pressed.connect(_on_reset)
	_wizard = GamepadWizard.new()
	_wizard.client = client
	_wizard.finished.connect(_on_wizard_finished)
	_add(_wizard)
	_show_rows(false)
	client.replied.connect(_on_replied)
	# The rows show once the page is first shown and Status() answers: nothing wakes the daemon
	# at the shell's start.
	_page.visibility_changed.connect(_on_page_visibility)
	return true


func _row(node_name: String, text: String, button: String) -> Control:
	var row = setting_scene.instantiate()
	row.name = node_name
	row.text = text
	row.button_text = button
	_add(row)
	return row


func _add(node: Node) -> void:
	# In the tree FIRST: a component's @onready children only exist once it is ready.
	_box.add_child(node)
	_nodes.append(node)


func detach() -> void:
	if is_instance_valid(_wizard) and _wizard.active:
		_wizard.cancel()
	if is_instance_valid(_page) and _page.visibility_changed.is_connected(_on_page_visibility):
		_page.visibility_changed.disconnect(_on_page_visibility)
	for node in _nodes:
		if is_instance_valid(node):
			node.queue_free()
	_nodes.clear()


func _on_page_visibility() -> void:
	if _page.is_visible_in_tree() and not _wizard.active:
		client.status()


func _on_replied(method: String, result: Dictionary) -> void:
	if result.has("error"):
		logger.warn("%s: %s" % [method, result["error"]])
	if method == "Status":
		_apply_status(result)
	elif method in ["Save", "Reset"] and not _wizard.active:
		client.status()


## The rows from a Status() reply.
func _apply_status(status: Dictionary) -> void:
	var devices: Array = status.get("devices", [])
	if devices.is_empty():
		_device = {}
		_show_rows(false)
		return
	_device = devices[0]
	_show_rows(true)
	var saved: Dictionary = _device.get("saved", {})
	var current: Dictionary = _device.get("current", {})
	for stick in ["left", "right"]:
		var x := "%s_x" % stick
		var slider: Control = _sliders[stick]
		slider.visible = x in _device.get("sticks", [])
		if not slider.visible:
			continue
		_syncing = true
		slider.value = maxi(GamepadMath.deadzone_pct(x, current[x]), GamepadMath.deadzone_pct("%s_y" % stick, current["%s_y" % stick]))
		_syncing = false
	var axes: Array = _device.get("sticks", []) + _device.get("triggers", [])
	_calibrate_row.description = "Gamepad calibrated" if is_calibrated(saved, axes) else "Gamepad not calibrated"


## Calibrated once every stick and trigger axis has a saved entry (the wizard saves them all).
static func is_calibrated(saved: Dictionary, axes: Array) -> bool:
	if axes.is_empty():
		return false
	for axis in axes:
		if not saved.has(axis):
			return false
	return true


func _show_rows(on: bool) -> void:
	for node in [_calibrate_row, _reset_row] + _sliders.values():
		node.visible = on
	_nodes[0].visible = on  # the section label


func _on_deadzone_changed(value: float, stick: String) -> void:
	if _syncing or _device.is_empty():
		return
	_pending[stick] = int(value)
	_save_generation += 1
	var generation := _save_generation
	await tree.create_timer(SAVE_DELAY_S).timeout
	if generation == _save_generation:
		_save_deadzones()


func _save_deadzones() -> void:
	var current: Dictionary = _device.get("current", {})
	var axes := {}
	for stick in _pending:
		for axis in ["%s_x" % stick, "%s_y" % stick]:
			if current.has(axis):
				axes[axis] = GamepadMath.with_deadzone_pct(axis, current[axis], _pending[stick])
	_pending.clear()
	if not axes.is_empty():
		client.save({"device": _device.get("id", ""), "axes": axes})


func _on_reset() -> void:
	if not _device.is_empty() and not client.busy():
		client.reset()


func _start_wizard() -> void:
	if _device.is_empty() or client.busy() or _wizard.active:
		return
	_hidden.clear()
	for child in _box.get_children():
		if child is Control and child != _wizard and child.visible:
			child.visible = false
			_hidden.append(child)
	_wizard.start(_device)


func _on_wizard_finished(saved: bool) -> void:
	for child in _hidden:
		if is_instance_valid(child):
			child.visible = true
	_hidden.clear()
	logger.info("calibration %s" % ("saved" if saved else "cancelled"))
	client.status()
	if is_instance_valid(_calibrate_row) and _calibrate_row.is_visible_in_tree():
		_calibrate_row.grab_focus.call_deferred()
