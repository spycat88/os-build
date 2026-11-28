extends RefCounted
## Apps > <emulator> > "Reset settings": whether an emulator has settings RetroForge can reset, and
## the texts. The reset itself is `retroforge-launch --reset <emulator>` (its emu_reset module: the
## files the emulator's definition names, seeded again at the next launch; saves, states and the
## choices on the Apps page are kept).

const DATA_DIR := "/usr/share/retroforge/emulators"
const DEFINITION_LISTS := ["seed", "achievements", "system_settings", "reset"]


## Whether the definition (emulator.json text) or its options.json text names any settings file.
static func has_settings(definition_text: String, options_text: String) -> bool:
	var d = JSON.parse_string(definition_text) if definition_text != "" else null
	if d is Dictionary:
		for key in DEFINITION_LISTS:
			if d.get(key) is Array and not (d[key] as Array).is_empty():
				return true
	var o = JSON.parse_string(options_text) if options_text != "" else null
	return o is Dictionary and o.get("files") is Dictionary and not (o["files"] as Dictionary).is_empty()


static func for_emulator(id: String, data_dir: String = DATA_DIR) -> bool:
	var dir := data_dir.path_join(id)
	return has_settings(_read(dir.path_join("emulator.json")), _read(dir.path_join("options.json")))


static func _read(path: String) -> String:
	return FileAccess.get_file_as_string(path) if FileAccess.file_exists(path) else ""


## The row's description; RetroArch's reset takes every core's options with it.
static func description(id: String) -> String:
	var what := ", every core's options included" if id == "retroarch" else ""
	return ("Puts the emulator's own settings back to RetroForge's%s, for when a setting changed in the "
			+ "emulator keeps it from starting. Saves, states and the choices on this page are kept.") % what


static func confirm_text(name_text: String) -> String:
	return "Reset %s's settings?\nIts saves, states and the choices on this page are kept." % name_text
