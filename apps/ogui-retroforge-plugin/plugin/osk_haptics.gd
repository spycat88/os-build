extends RefCounted
## Settings > Controllers > "Keyboard vibration": a short buzz from the handheld's motor when a key of
## the on-screen keyboard goes down, by touch, by A on the focused key or by its gamepad shortcut
## (X Backspace, L2 Shift, R2 Enter), as OGUI's key_down signal reports it (patch 0059). Off, Light,
## Medium (the default) or Strong. Enter buzzes longer, Shift shorter. Moving between keys never
## buzzes: on these motors a buzz per D-pad step is noise, and Plasma's keyboard does not either.
##
## The buzz goes through Godot: start_joy_vibration -> SDL -> InputPlumber's pad, the one games rumble
## through (a DualSense Edge: an output report on its hidraw node, or EVIOCSFF on hid-playstation's
## evdev node, which sends the same report), and InputPlumber plays it on the board's motor. SDL stops
## it at its first poll after the duration, the next main-loop pass, which the plugin's input boost
## keeps at the display rate while someone types. On a board with no motor the pad has no force
## feedback and the call does nothing.
## Stored in OGUI's settings, section "retroforge", key "keyboard_vibration".

const SECTION := "retroforge"
const KEY := "keyboard_vibration"
const DEFAULT := "medium"
const LEVELS := ["off", "light", "medium", "strong"]
const LABELS := ["Off", "Light", "Medium", "Strong"]
## [strength, seconds]. The buzz lasts a few ms longer than asked (it stops on a main-loop pass), more
## after a pause, when OGUI idles slower. At 28 ms on Medium (~33 ms on the Air X's motor) some keys
## felt weak and others fine: the motor stops before it is up to speed, so those few ms showed. At 45
## (45-51 ms measured) every key felt the same (HW 2026-12-03). The Air X's duty: Light 67%, Medium 79%,
## Strong 94% (40% floor). Weak = strong: pwm-vibrator plays the strong magnitude, the weak one only
## when strong is 0.
const PULSE := {"light": [0.45, 0.035], "medium": [0.65, 0.045], "strong": [0.9, 0.055]}
const ENTER_SCALE := 1.5
const SHIFT_SCALE := 0.75
## InputPlumber's pad, which joypad Godot sees is it (pad_types.gd): the DualSense Edge every board
## presents, or the Xbox 360 pad a PC game has while it runs (the keyboard can open over it). A Play
## Together guest's pad is not ours to buzz.
const PadTypes := preload("pad_types.gd")

var settings := load("res://core/global/settings_manager.tres") as SettingsManager
var dropdown_scene := load("res://core/ui/components/dropdown.tscn") as PackedScene
var logger := Log.get_logger("RetroForgeKeyboardVibration", Log.LEVEL.INFO)
var tree: SceneTree
var _level := DEFAULT
var _dropdown: Control  # OGUI Dropdown
var _keyboards: Array[Node] = []


## Listen to every on-screen keyboard (one, in card_ui). Without patch 0059 there is no key_down
## and nothing buzzes.
func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	_level = stored_level()
	for node in tree.root.find_children("*", "Control", true, false):
		if node is OnScreenKeyboard and node.has_signal("key_down"):
			node.connect("key_down", _on_key_down)
			_keyboards.append(node)
	if _keyboards.is_empty():
		logger.warn("no on-screen keyboard with key_down; no keyboard vibration")
	return self


func stored_level() -> String:
	var level := str(settings.get_value(SECTION, KEY, DEFAULT))
	return level if level in LEVELS else DEFAULT


## Add the row under Settings > Controllers, after Nintendo button layout. False when the page is
## not laid out as expected.
func attach() -> bool:
	var menu: Node = tree.root.find_child("GeneralControllerSettings", true, false)
	var box: Node = menu.get_node_or_null("MarginContainer/VBoxContainer") if menu else null
	if not box:
		return false
	var after: Node = box.get_node_or_null("RetroForgeNintendoLayout")
	_dropdown = dropdown_scene.instantiate()
	_dropdown.name = "RetroForgeKeyboardVibration"
	_dropdown.title = "Keyboard vibration"
	_dropdown.description = "A short buzz when you press a key of the on-screen keyboard."
	box.add_child(_dropdown)
	if after:
		box.move_child(_dropdown, after.get_index() + 1)
	_dropdown.clear()  # the dropdown scene ships a "None" placeholder item
	for text in LABELS:
		_dropdown.add_item(text)
	_dropdown.select(LEVELS.find(_level))
	_dropdown.item_selected.connect(_on_selected)
	return true


func detach() -> void:
	for node in _keyboards:
		if is_instance_valid(node) and node.is_connected("key_down", _on_key_down):
			node.disconnect("key_down", _on_key_down)
	_keyboards.clear()
	if is_instance_valid(_dropdown):
		_dropdown.queue_free()


## Saves the choice and buzzes once at the new strength.
func _on_selected(index: int) -> void:
	if index < 0 or index >= LEVELS.size():
		return
	_level = LEVELS[index]
	settings.set_value(SECTION, KEY, _level)
	logger.info("keyboard vibration: " + _level)
	_on_key_down(null)


func _on_key_down(key) -> void:
	if not PULSE.has(_level):
		return
	var strength: float = PULSE[_level][0]
	var seconds: float = PULSE[_level][1]
	var code: int = key.input.keycode if key is KeyboardKeyConfig and key.input else KEY_NONE
	if code == KEY_ENTER:
		seconds *= ENTER_SCALE
	elif code == KEY_SHIFT or code == KEY_CAPSLOCK:
		seconds *= SHIFT_SCALE
	for id in Input.get_connected_joypads():
		if PadTypes.is_ours(Input.get_joy_info(id)):
			Input.start_joy_vibration(id, strength, strength, seconds)
