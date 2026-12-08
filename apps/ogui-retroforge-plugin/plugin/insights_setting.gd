extends RefCounted
## Settings > Developer > "Usage data", the last row of the page: on, the once-per-boot anonymous
## device report runs (retroforge-insights, docs/insights.md); off, it never runs. Saved as
## INSIGHTS=on|off in ~/.config/retroforge/insights.conf, which first boot's Finished page (OGUI 0088)
## writes first. No answer saved is on. A change starts retroforge-insights.path's unit, so switching
## it on reports in this boot.

const GeneralBox := preload("general_box.gd")
const KEY := "INSIGHTS"

var notification_manager := load("res://core/global/notification_manager.tres")
var toggle_scene := load("res://core/ui/components/toggle.tscn") as PackedScene
var logger := Log.get_logger("RetroForgeInsights", Log.LEVEL.INFO)
var tree: SceneTree
var _toggle: Control  # OGUI Toggle


func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	return self


## ~/.config/retroforge/insights.conf ($XDG_CONFIG_HOME when set). The report reads the player's
## /home/player/.config one; on a device the two are the same file.
static func conf_path() -> String:
	var config := OS.get_environment("XDG_CONFIG_HOME")
	if config == "":
		config = OS.get_environment("HOME").path_join(".config")
	return config.path_join("retroforge").path_join("insights.conf")


## On with no INSIGHTS line saved, else when the last one says on (or 1/yes/true/enabled), as
## retroforge-insights reads it once first boot has finished.
static func enabled() -> bool:
	var file := FileAccess.open(conf_path(), FileAccess.READ)
	if not file:
		return true
	var value := "on"
	for line in file.get_as_text().split("\n"):
		var parts := line.split("=", true, 1)
		if parts.size() == 2 and parts[0].strip_edges() == KEY:
			value = parts[1].strip_edges().trim_prefix("\"").trim_suffix("\"").to_lower()
	return value == "" or value in ["on", "1", "yes", "true", "enabled"]


## Add the toggle at the end of `into` (Settings > Developer), else at the end of Settings > General.
## False when the layout differs.
func attach(into: Node = null) -> bool:
	var box: Node = into if into else GeneralBox.find(tree.root.find_child("GeneralSettings", true, false))
	if not box:
		return false
	_toggle = toggle_scene.instantiate()
	_toggle.name = "RetroForgeInsights"
	_toggle.text = "Usage data"
	_toggle.description = "Help improve RetroForge by sending anonymous usage data. You can view this at https://insights.retroforge.org."
	_toggle.separator_visible = false  # as the rows around it; read in _ready, so before add_child
	box.add_child(_toggle)
	_toggle.button_pressed = enabled()  # the setter does not emit toggled
	_toggle.toggled.connect(_on_toggled)
	return true


func detach() -> void:
	if is_instance_valid(_toggle):
		_toggle.queue_free()


## The Toggle only emits on the player's input. A failed save puts the toggle back and says so.
func _on_toggled(on: bool) -> void:
	var path := conf_path()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file:
		file.store_string("# Settings > Developer > Usage data (retroforge-insights). INSIGHTS=off stops the report.\n%s=%s\n" % [KEY, "on" if on else "off"])
		file.close()
	if enabled() == on:
		logger.info("Usage data: " + ("on" if on else "off"))
		return
	logger.warn("could not save " + path)
	notification_manager.show(Notification.new("Could not save Usage data"))
	if is_instance_valid(_toggle):
		_toggle.button_pressed = enabled()
