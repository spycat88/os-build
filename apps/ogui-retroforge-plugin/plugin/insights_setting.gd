extends "conf_toggle.gd"
## Settings > Developer > "Usage data", the last row of the page: on, the once-per-boot anonymous
## device report runs (retroforge-insights, docs/insights.md); off, it never runs. Saved as
## INSIGHTS=on|off in ~/.config/retroforge/insights.conf, which first boot's Finished page (OGUI 0074)
## writes first. No answer saved is on. A change starts retroforge-insights.path's unit, so switching
## it on reports in this boot.

const KEY := "INSIGHTS"


func setup(scene_tree: SceneTree) -> RefCounted:
	logger = Log.get_logger("RetroForgeInsights", Log.LEVEL.INFO)
	row_name = "RetroForgeInsights"
	title = "Usage data"
	description = "Help improve RetroForge by sending anonymous usage data. You can view this at https://insights.retroforge.org."
	return super(scene_tree)


## ~/.config/retroforge/insights.conf ($XDG_CONFIG_HOME when set). The report reads the player's
## /home/player/.config one; on a device the two are the same file.
static func conf_path() -> String:
	return conf_file("insights.conf")


## On with no INSIGHTS line saved, else when the last one says on (or 1/yes/true/enabled), as
## retroforge-insights reads it once first boot has finished.
static func enabled() -> bool:
	var value: Variant = last_value(conf_path(), KEY)
	if value == null:
		return true
	value = str(value).trim_prefix("\"").trim_suffix("\"").to_lower()
	return value == "" or value in ["on", "1", "yes", "true", "enabled"]


func is_on() -> bool:
	return enabled()


func path() -> String:
	return conf_path()


func text(on: bool) -> String:
	return "# Settings > Developer > Usage data (retroforge-insights). INSIGHTS=off stops the report.\n%s=%s\n" % [KEY, "on" if on else "off"]
