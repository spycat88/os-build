extends RefCounted
## InputPlumber's virtual pad, as the plugin needs to know it: which joypad Godot sees is it (the
## on-screen keyboard's vibration, osk_haptics.gd), and which pad a Steam or store game gets (Game
## settings > Controller, controller_page.gd). Every board presents a DualSense Edge (InputPlumber
## target ds5-edge) since 2026-12-17, which emulators keep. A Steam or store game gets the Xbox 360 pad
## (xb360) while it runs, unless set to another (OGUI patches 0085, 0087): since 2026-12-20, when
## the Edge gave XInput-only, older-SDL and Rewired games no input. No OGUI types: a stock Godot runs
## it (tests/test-plugin.sh).

## InputPlumber's pads as Godot's SDL driver reports them (Input.get_joy_info, decimal strings), vendor
## -> products: the ds5-edge target (Sony 054c:0df2 = 1356:3570); the xb360 one (Microsoft 045e:028e =
## 1118:654), also every board's from 2026-12-12 to 12-17; the xbox-elite one (045e:0b00 = 1118:2816)
## on an image from before. (A DualSense, 054c:0ce6 = 3302, is the ds5 target, which no board
## presents.) A Play Together guest's pad (Sunshine's Series pad, 045e:0b13 = 1118:2835) is not ours.
const PADS := {"1356": ["3570"], "1118": ["654", "2816"]}

## Where a game's pad is kept: OGUI's own per-game gamepad type, section "game.<its name>", the key
## OGUI's per-game Gamepad Settings saves too and LaunchManager applies (patch 0085). None: the
## default, the Xbox 360 pad for a Steam or store game (patch 0087).
const CONTROLLER_KEY := "gamepad_profile_target"
## Game settings > Controller's items: [value, label], every pad InputPlumber offers but its 8BitDo
## (its sticks misbehaved in the 2026-12-20 tests): user decision 2026-12-20, the full list. "" erases
## the key: the default, Xbox 360. DualSense is the plain one, which games' older SDLs know (Hades);
## the Edge adds its back buttons.
const CONTROLLERS := [["", "Xbox 360"], ["xbox-elite", "Xbox One Elite"], ["xbox-series", "Xbox Series"],
	["ds5", "DualSense"], ["ds5-edge", "DualSense Edge"], ["hori-steam", "Horipad Steam"], ["deck", "Steam Deck"]]
## Every type the row names, a saved one it does not offer too (deck-uhid, which OGUI can save).
const CONTROLLER_LABELS := {"ds5-edge": "DualSense Edge", "ds5": "DualSense", "xb360": "Xbox 360",
	"xbox-elite": "Xbox One Elite", "xbox-series": "Xbox Series", "deck": "Steam Deck",
	"deck-uhid": "Steam Deck", "hori-steam": "Horipad Steam"}
## Types saved before every board was a DualSense Edge: OGUI saved the pad's type of the day beside
## every gamepad profile it saved (Settings > Gamepad, global or a game's), and kept, it would put
## those games, or with the global one Settings > Gamepad, back on an Xbox pad (migrate()).
const OLD_TYPES := ["xb360", "xbox-elite"]
## The setting that says migrate() has run (OGUI's settings, section "retroforge").
const MIGRATED_KEY := "gamepad_types_ds5"
## A game's DualSense Edge saved before 2026-12-20 was the default of the day, the board's own pad
## (OGUI's Gamepad Settings saved the pad in place beside every profile). Since then it means a game
## set to DualSense over a PC game's Xbox 360 default, so those go too, once (migrate()).
const DEFAULT_TYPES := ["ds5-edge"]
const DEFAULT_MIGRATED_KEY := "gamepad_types_pc"
## The libraries of PC games, which get the Xbox 360 pad by default (OGUI patch 0087's
## PC_GAME_LIBRARIES; tests/test-plugin.sh checks the two match).
const PC_GAME_LIBRARIES := ["retroforge-steam", "retroforge-gog", "retroforge-epic"]


## Whether a joypad (Input.get_joy_info) is InputPlumber's pad (PADS).
static func is_ours(info: Dictionary) -> bool:
	var products: Array = PADS.get(str(info.get("vendor_id", "")), [])
	return str(info.get("product_id", "")) in products


## The settings section of a game's pad: OGUI's, by the name of the launch item that runs it.
static func section(game_name: String) -> String:
	return "game." + game_name.to_lower()


## The Controller row's value for what is saved: "" for nothing or the default's own type (Xbox 360,
## saved before it was the default), else the type.
static func choice(saved: String) -> String:
	return "" if saved in ["", "xb360"] else saved


## The Controller row's items, [value, label] each, for what is saved: a type OGUI's own settings
## saved that the row does not offer stays offered, under its name.
static func items(saved: String) -> Array:
	var out := CONTROLLERS.duplicate(true)
	var mine := choice(saved)
	if not mine in CONTROLLERS.map(func(item: Array) -> String: return item[0]):
		out.append([mine, str(CONTROLLER_LABELS.get(mine, mine))])
	return out


## Whether migrate() has run, both of its steps.
static func migrated(config: ConfigFile) -> bool:
	return config.get_value("retroforge", MIGRATED_KEY, false) and config.get_value("retroforge", DEFAULT_MIGRATED_KEY, false)


## Once each: the types saved before 2026-12-17 (OLD_TYPES) are erased from OGUI's settings, the global
## one and every game's, and the DualSense Edges games saved before 2026-12-20 (DEFAULT_TYPES), so those
## games get their default pad: a PC game the Xbox 360 one, anything else the board's own. A type set
## after that stays. Returns how many went (0 when both have run before).
static func migrate(config: ConfigFile) -> int:
	return _erase_once(config, MIGRATED_KEY, OLD_TYPES, true) + _erase_once(config, DEFAULT_MIGRATED_KEY, DEFAULT_TYPES, false)


static func _erase_once(config: ConfigFile, done_key: String, types: Array, with_global: bool) -> int:
	if config.get_value("retroforge", done_key, false):
		return 0
	var erased := 0
	for name in config.get_sections():
		if not name.begins_with("game.") and not (with_global and name == "input"):
			continue
		if config.has_section_key(name, CONTROLLER_KEY) and str(config.get_value(name, CONTROLLER_KEY)) in types:
			config.erase_section_key(name, CONTROLLER_KEY)
			erased += 1
	config.set_value("retroforge", done_key, true)
	return erased


## Whether a running game can use the motion sensors: all but a PC game (its launch item's library,
## `library_id`) on the Xbox 360 pad (`saved_type` "" or xb360) with gyro aiming off (`gyro_output`
## ""). That pad has no motion device, so only gyro aiming (InputPlumber 0007) reads them there.
static func uses_motion(library_id: String, saved_type: String, gyro_output: String) -> bool:
	return not library_id in PC_GAME_LIBRARIES or choice(saved_type) != "" or gyro_output != ""
