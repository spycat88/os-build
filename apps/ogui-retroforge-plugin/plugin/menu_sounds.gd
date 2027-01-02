extends RefCounted
## Settings > Audio > "Menu sounds": whether OGUI's menus sound as the focus moves and as something is
## pressed. On by default. OGUI patch 0120 plays those sounds on the audio bus BUS, in OGUI's default
## bus layout; this mutes it when off (and adds it, should the layout lack it). Background music and the boot video play on Master, and the on-screen
## keyboard's click has a switch of its own (osk_sounds.gd): none of them is affected.
## Stored in OGUI's settings, section "retroforge", key "menu_sounds".

const SECTION := "retroforge"
const KEY := "menu_sounds"
const BUS := &"Interface"

var settings := load("res://core/global/settings_manager.tres") as SettingsManager
var toggle_scene := load("res://core/ui/components/toggle.tscn") as PackedScene
var logger := Log.get_logger("RetroForgeMenuSounds", Log.LEVEL.INFO)
var tree: SceneTree
var _toggle: Control  # OGUI Toggle


func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	_apply()
	return self


func enabled() -> bool:
	return settings.get_value(SECTION, KEY, true) as bool


## Add the toggle under Settings > Audio, after the output device and before Background music (which
## goes after the output device too: attach this one last). False when the page is not laid out as
## expected; the stored choice still applies then.
func attach() -> bool:
	var menu: Node = tree.root.find_child("AudioSettingsMenu", true, false)
	var box: Node = menu.get_node_or_null("VBoxContainer") if menu else null
	if not box:
		return false
	var after: Node = box.get_node_or_null("OutputDevice")
	_toggle = toggle_scene.instantiate()
	_toggle.name = "RetroForgeMenuSounds"
	_toggle.text = "Menu sounds"
	_toggle.description = "Sounds as you move around the menus and select things."
	box.add_child(_toggle)
	if after:
		box.move_child(_toggle, after.get_index() + 1)
	_toggle.button_pressed = enabled()  # the setter does not emit toggled
	_toggle.toggled.connect(_on_toggled)
	return true


## Without the plugin there is no switch, so the sounds come back.
func detach() -> void:
	if is_instance_valid(_toggle):
		_toggle.queue_free()
	set_bus_muted(false)


func _on_toggled(on: bool) -> void:
	settings.set_value(SECTION, KEY, on)
	logger.info("menu sounds: " + ("on" if on else "off"))
	_apply()


func _apply() -> void:
	set_bus_muted(not enabled())


## Mute or unmute the menus' bus, adding it (into Master) when it is not there yet.
static func set_bus_muted(muted: bool) -> void:
	var index := AudioServer.get_bus_index(BUS)
	if index < 0:
		index = AudioServer.bus_count
		AudioServer.add_bus()
		AudioServer.set_bus_name(index, BUS)
		AudioServer.set_bus_send(index, &"Master")
	AudioServer.set_bus_mute(index, muted)
