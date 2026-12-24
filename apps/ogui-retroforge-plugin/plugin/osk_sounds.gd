extends RefCounted
## Settings > Controllers > "Keyboard sounds": whether a key press of the on-screen keyboard clicks
## (OGUI patch 0065: a click as a key goes down, no sound on focus moves). On by default. Sets the
## keyboard's key_sounds; without the patch there is none and the row is not added.
## Stored in OGUI's settings, section "retroforge", key "keyboard_sounds".

const SECTION := "retroforge"
const KEY := "keyboard_sounds"

var settings := load("res://core/global/settings_manager.tres") as SettingsManager
var toggle_scene := load("res://core/ui/components/toggle.tscn") as PackedScene
var logger := Log.get_logger("RetroForgeKeyboardSounds", Log.LEVEL.INFO)
var tree: SceneTree
var _toggle: Control  # OGUI Toggle
var _keyboards: Array[Node] = []


## Apply the stored choice to every on-screen keyboard (one, in card_ui).
func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	for node in tree.root.find_children("*", "Control", true, false):
		if node is OnScreenKeyboard and "key_sounds" in node:
			_keyboards.append(node)
	_apply()
	return self


func enabled() -> bool:
	return settings.get_value(SECTION, KEY, true) as bool


## Add the toggle under Settings > Controllers, after Keyboard vibration (else Nintendo button
## layout). False when the page is not laid out as expected or no keyboard has key_sounds.
func attach() -> bool:
	if _keyboards.is_empty():
		return false
	var menu: Node = tree.root.find_child("GeneralControllerSettings", true, false)
	var box: Node = menu.get_node_or_null("MarginContainer/VBoxContainer") if menu else null
	if not box:
		return false
	var after: Node = box.get_node_or_null("RetroForgeKeyboardVibration")
	if after == null:
		after = box.get_node_or_null("RetroForgeNintendoLayout")
	_toggle = toggle_scene.instantiate()
	_toggle.name = "RetroForgeKeyboardSounds"
	_toggle.text = "Keyboard sounds"
	_toggle.description = "A click when you press a key of the on-screen keyboard."
	box.add_child(_toggle)
	if after:
		box.move_child(_toggle, after.get_index() + 1)
	_toggle.button_pressed = enabled()  # the setter does not emit toggled
	_toggle.toggled.connect(_on_toggled)
	return true


func detach() -> void:
	if is_instance_valid(_toggle):
		_toggle.queue_free()


func _on_toggled(on: bool) -> void:
	settings.set_value(SECTION, KEY, on)
	logger.info("keyboard sounds: " + ("on" if on else "off"))
	_apply()


func _apply() -> void:
	var on := enabled()
	for node in _keyboards:
		if is_instance_valid(node):
			node.set("key_sounds", on)
