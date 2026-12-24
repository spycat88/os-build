extends RefCounted
## Gyro aiming for a Steam or store game (Game settings > Controller, controller_page.gd), as Steam
## Input's gyro settings: the gyro moves the right stick, the left stick or the mouse as the handheld
## turns, or holds a stick where it is tilted (a cursor or crosshair a game moves with a stick: West of
## Loathing), always or with a back button (held, held to turn it off, or pressed to toggle it), at a
## sensitivity, inverted or not. Kept in OGUI's settings, in the game's section, under the keys OGUI
## patch 0088 turns into the `gyro` block of the profile it loads (core/systems/launcher/
## gyro_settings.gd); InputPlumber patch 0007 does the aiming. Off by default (user decision
## 2026-12-20). No OGUI types: a stock Godot runs it (tests/test-plugin.sh).

## OGUI patch 0088's keys (gyro_settings.gd).
const OUTPUT := "gyro_output"
const ACTIVATION := "gyro_activation"
const BUTTON := "gyro_button"
const SENSITIVITY := "gyro_sensitivity"
const INVERT_X := "gyro_invert_x"
const INVERT_Y := "gyro_invert_y"

## The Gyro row: [value of OUTPUT, label]; "" erases it, the default: off. A TILT output holds the
## stick where the handheld points, its centre where it is when the gyro turns on (OGUI 0088 sends it
## as InputPlumber's position mode; user decision 2026-12-20).
const MODES := [["", "Off"], ["right_stick", "Right stick"], ["left_stick", "Left stick"], ["mouse", "Mouse"],
	["right_stick_tilt", "Right stick (tilt)"], ["left_stick_tilt", "Left stick (tilt)"]]
const TILT := "_tilt"
## The buttons InputPlumber may have that games do without, as it names them and as the rows name
## them. The boards send their back buttons to Paddle2, the DualSense Edge's back paddles (Pocket Max
## M1/M2, the Micro 2's), and their extra face buttons to Paddle1, the Edge's Fn buttons (the Micro 2's
## and the Evo's LC/RC): capability_maps.d.
const BACK_BUTTONS := [["LeftPaddle2", "the left back button"], ["RightPaddle2", "the right back button"],
	["LeftPaddle1", "the left extra button"], ["RightPaddle1", "the right extra button"]]
## The Gyro sensitivity row: [value of SENSITIVITY, label]; "" erases it, the default: 1. It
## multiplies how fast a turn moves the aim.
const SENSITIVITIES := [["0.5", "Low"], ["", "Medium"], ["1.5", "High"], ["2", "Very high"]]
## The same row for a TILT output: InputPlumber's full stick is 20 degrees of tilt over the
## sensitivity, so Low is about 30 degrees, Medium 20, High 12, Very high 8 (user decision 2026-12-20).
const TILT_SENSITIVITIES := [["0.67", "Low"], ["", "Medium"], ["1.67", "High"], ["2.5", "Very high"]]
## The Invert gyro row: [invert_x, invert_y, label].
const INVERTS := [[false, false, "Off"], [false, true, "Up and down"], [true, false, "Left and right"], [true, true, "Both"]]

const GYRO_CAPABILITY := "Gyroscope:Center"
const BUTTON_CAPABILITY := "Gamepad:Button:"


## Whether a pad with these InputPlumber capabilities (CompositeDevice.capabilities) has a gyro.
static func has_gyro(capabilities: Array) -> bool:
	return GYRO_CAPABILITY in capabilities


## The back buttons among those capabilities, as BACK_BUTTONS lists them ([name, label] each).
static func back_buttons(capabilities: Array) -> Array:
	return BACK_BUTTONS.filter(func(button: Array) -> bool: return BUTTON_CAPABILITY + button[0] in capabilities)


## Whether a Gyro row value is a TILT output.
static func is_tilt(output: String) -> bool:
	return output.ends_with(TILT)


## The Gyro sensitivity row's items for a Gyro row value.
static func sensitivities(output: String) -> Array:
	return TILT_SENSITIVITIES if is_tilt(output) else SENSITIVITIES


## A sensitivity saved for one output as the same step of another's list ("0.5", Low for a turn, is
## "0.67", Low for a tilt), so changing Gyro keeps the step; "" (Medium) for one it cannot place.
static func carried_sensitivity(saved: String, from_output: String, to_output: String) -> String:
	var from := sensitivities(from_output)
	var to := sensitivities(to_output)
	for i in from.size():
		if from[i][0] == saved:
			return to[i][0]
	return ""


## The Gyro on row's items, [value, label] each, for these back buttons: always, then each button
## held, held to turn it off, and pressed to toggle it. A value is "<activation>|<button>". With a
## tilt, Always says which button sets the centre again (save_recentre()).
static func activation_items(buttons: Array, tilt := false) -> Array:
	var always := "Always"
	if tilt and not buttons.is_empty():
		always = "Always, holding %s recentres" % buttons[0][1]
	var out := [["", always]]
	for button in buttons:
		out.append(["hold|" + button[0], "While holding " + button[1]])
		out.append(["hold_off|" + button[0], "Off while holding " + button[1]])
		out.append(["toggle|" + button[0], "Press " + button[1] + " to turn it on and off"])
	return out


## The Gyro on row's value for what is saved: "" for always (or nothing), else "<activation>|<button>".
static func activation_choice(activation: String, button: String) -> String:
	if activation in ["", "always"] or button.is_empty():
		return ""
	return activation + "|" + button


## Saves a Gyro on value to `config` (OGUI's settings) in `section`.
static func save_activation(config: Object, section: String, value: String) -> void:
	var parts := value.split("|")
	if value.is_empty() or parts.size() != 2:
		_erase(config, section, ACTIVATION)
		_erase(config, section, BUTTON)
		return
	config.set_value(section, ACTIVATION, parts[0])
	config.set_value(section, BUTTON, parts[1])


## With a TILT output always on, the button whose hold sets the tilt's centre again: the first of
## these back buttons (BACK_BUTTONS' order: the left back button on every board that has one), saved
## as BUTTON beside no ACTIVATION, as OGUI 0088 reads it. Any other always-on gyro keeps no button.
## Call after Gyro or Gyro on is saved.
static func save_recentre(config: Object, section: String, buttons: Array) -> void:
	if not str(config.get_value(section, ACTIVATION, "")) in ["", "always"]:
		return
	if is_tilt(str(config.get_value(section, OUTPUT, ""))) and not buttons.is_empty():
		config.set_value(section, BUTTON, buttons[0][0])
	else:
		_erase(config, section, BUTTON)


## Saves a plain value to `config` in `section`: "" or false erases the key.
static func save_value(config: Object, section: String, key: String, value: Variant) -> void:
	if (value is String and value == "") or (value is bool and not value):
		_erase(config, section, key)
	else:
		config.set_value(section, key, value)


## The Invert gyro row's index for what is saved.
static func invert_index(invert_x: bool, invert_y: bool) -> int:
	for i in INVERTS.size():
		if INVERTS[i][0] == invert_x and INVERTS[i][1] == invert_y:
			return i
	return 0


## OGUI's SettingsManager erases a missing key quietly (patch 0008); a plain ConfigFile complains.
static func _erase(config: Object, section: String, key: String) -> void:
	if config.has_method("has_section_key") and not config.has_section_key(section, key):
		return
	config.erase_section_key(section, key)
