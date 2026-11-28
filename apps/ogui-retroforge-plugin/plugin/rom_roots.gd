extends RefCounted

## Where ROMs are: ~/roms always, plus the roms folder of an SD card. No OGUI types, so
## tests/test-plugin.sh runs it in a stock headless Godot.
##
## A card counts when the automounter mounted it (usr/lib/retroforge/storage/automount.sh: one card,
## at /run/retroforge/sdcard, the [sdcard] network share's path too) and it holds a `roms` folder at
## its root, laid out like ~/roms: roms/<system>/<game>. The automounter makes that folder on every
## card it mounts read-write. It refuses the disk RetroForge runs from, so a card only ever shows up
## here on an internal install, where the slot is free: no "am I on internal storage" test needed.
##
## Read every time, never cached: a card comes and goes (hot swap), and the rescan (rom_watch.gd)
## notices it by the ROMs that appear or vanish with it. retroforge-scrape has the same rule
## (rom_roots there), and retroforge-launch the same path (card-missing); keep the three in step.

## The folder on a card that holds its systems.
const CARD_ROMS := "roms"
## Systems never read from a card. Ports: a PortMaster port's launch script finds PortMaster and its
## own files through /roms/ports (the image's symlink to ~/roms/ports), so a port on a card would
## start the internal copy or nothing.
const CARD_SKIP := ["ports"]


## ~/roms.
static func home_roms() -> String:
	return OS.get_environment("HOME").path_join("roms")


## Where the SD card is mounted. RETROFORGE_SD_CARD overrides it (tests).
static func card_dir() -> String:
	var dir := OS.get_environment("RETROFORGE_SD_CARD")
	return dir if dir != "" else "/run/retroforge/sdcard"


## Every ROM root, internal first: [{"path": ".../roms", "sd": bool}]. card "" lists none.
static func list(home: String, card: String) -> Array:
	var roots := [{"path": home, "sd": false}]
	var path := card.path_join(CARD_ROMS)
	if card != "" and DirAccess.dir_exists_absolute(path):
		roots.append({"path": path, "sd": true})
	return roots


## The roots of this device as it is now.
static func current() -> Array:
	return list(home_roms(), card_dir())


## Whether a system's folder under this root holds games.
static func reads(root: Dictionary, system: String) -> bool:
	return not (root.get("sd", false) and system in CARD_SKIP)

