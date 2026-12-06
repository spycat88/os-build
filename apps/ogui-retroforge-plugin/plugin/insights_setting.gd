extends RefCounted
## Settings > Developer > "Anonymous insights", at the bottom of the page: on, the once-per-boot anonymous
## device report runs (rootfs retroforge-insights, docs/insights.md); off, it never runs.
## INSIGHTS=on|off in ~/.config/retroforge/insights.conf, which first boot's Anonymous insights page
## (OGUI 0088) writes first and the report's unit checks before it starts (ExecCondition). INSIGHTS=on
## sends, any other value does not. No file is on once first boot has finished (a device set up before
## first boot asked) and off before it, as retroforge-insights reads it. Changing it starts retroforge-insights.path's unit, so switching
## it on reports in this boot and switching it off stops a report still waiting to retry.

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


## On when the conf's last INSIGHTS line says on (or 1/yes/true/enabled), as retroforge-insights reads
## it. With no conf, on once first boot has finished ([general] first_boot false): a device set up before
## first boot asked, which reports until switched off here.
static func enabled() -> bool:
	var file := FileAccess.open(conf_path(), FileAccess.READ)
	if not file:
		var settings := load("res://core/global/settings_manager.tres") as SettingsManager
		return settings != null and settings.get_value("general", "first_boot", true) == false
	var value := ""
	for line in file.get_as_text().split("\n"):
		var parts := line.split("=", true, 1)
		if parts.size() == 2 and parts[0].strip_edges() == KEY:
			value = parts[1].strip_edges().trim_prefix("\"").trim_suffix("\"").to_lower()
	return value in ["on", "1", "yes", "true", "enabled"]


## Add the toggle at the end of `into` (Settings > Developer), else at the end of Settings > General.
## False when the layout differs.
func attach(into: Node = null) -> bool:
	var box: Node = into if into else GeneralBox.find(tree.root.find_child("GeneralSettings", true, false))
	if not box:
		return false
	_toggle = toggle_scene.instantiate()
	_toggle.name = "RetroForgeInsights"
	_toggle.text = "Anonymous insights"
	# Names everything retroforge-insights sends (its collect()), as first boot's page does (OGUI 0088).
	_toggle.description = "Once each time it starts, send an anonymous report: an ID made by one-way hashing the chip's serial number, the device model, chip and CPU cores, the RetroForge version, build and update channel, the kernel version and architecture, memory and storage size, SD card or internal storage, the update slot and uptime. No games, files, accounts or network names. Helps us decide which devices and versions to support."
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
		file.store_string("# Settings > Developer > Anonymous insights (retroforge-insights). Only INSIGHTS=on sends the report.\n%s=%s\n" % [KEY, "on" if on else "off"])
		file.close()
	if enabled() == on:
		logger.info("Anonymous insights: " + ("on" if on else "off"))
		return
	logger.warn("could not save " + path)
	notification_manager.show(Notification.new("Could not save Anonymous insights"))
	if is_instance_valid(_toggle):
		_toggle.button_pressed = enabled()
