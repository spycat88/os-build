extends Library
## PlayStation Remote Play's card (.claude/plans/chiaki-ng.plan.md D1): one card, on OGUI's Installed tab
## and the plugin's Apps tab (tagged "app": OGUI 0077 keeps it off All Games), while chiaki-ng is
## installed (Apps > Download). It runs `retroforge-launch --gui chiaki-ng`,
## chiaki-ng's own UI, as Apps > chiaki-ng > Open does: the player pairs a console and streams from it
## there. Launched like any game, so chiaki-ng gets gamescope's focus, its gamepad profile and Exit.
## chiaki_watch.gd relists it when chiaki-ng is installed or removed.

const LibraryRoms := preload("library_roms.gd")
const LaunchArgs := preload("launch_args.gd")
const LIBRARY := "retroforge-playstation"
const APP := "chiaki-ng"
const NAME := "PlayStation Remote Play"

var emulators_dir := OS.get_environment("HOME").path_join("emulators")  # test seam
var launcher := LibraryRoms.LAUNCHER  # test seam


# Set in _ready, not _init: overriding _init skips Library._init, which registers the library.
func _ready() -> void:
	library_id = LIBRARY
	store_id = "retroforge"
	supports_uninstall = false
	logger = Log.get_logger("RetroForgePlayStation", Log.LEVEL.INFO)


## retroforge-launch's failures (chiaki-ng removed meanwhile...) as a popup, as ROM cards.
func get_app_lifecycle_hooks() -> Array[AppLifecycleHook]:
	var hooks: Array[AppLifecycleHook] = [LibraryRoms.LaunchFailure.new()]
	return hooks


## chiaki-ng's icon on OGUI's loading screen (patch 0043), as its Open has.
func get_launcher_icon(_item: LibraryLaunchItem) -> String:
	return LaunchArgs.emulator_icon(emulators_dir, APP)


func get_library_launch_items() -> Array[LibraryLaunchItem]:
	var items: Array[LibraryLaunchItem] = []
	if installed(emulators_dir):
		items.append(launch_item(launcher))
	_drop_stale(items)
	logger.info("PlayStation: chiaki-ng %s" % ("installed" if items else "not installed"))
	return items


## Whether chiaki-ng is installed: retroforge-emu's `current` link to its AppImage.
static func installed(emulators: String) -> bool:
	return FileAccess.file_exists(emulators.path_join(APP).path_join("current"))


static func launch_item(launcher_path: String) -> LibraryLaunchItem:
	var item := LibraryLaunchItem.new()
	item.name = NAME
	item.provider_app_id = APP
	item.command = launcher_path
	item.args = PackedStringArray(["--gui", APP])
	item.tags = PackedStringArray(["retroforge", "app"])
	item.categories = PackedStringArray(["game"])
	item.installed = true
	return item


## OGUI's load_library only ever adds: the card goes when chiaki-ng is removed.
func _drop_stale(items: Array[LibraryLaunchItem]) -> void:
	if not items.is_empty():
		return
	for app in library_manager.get_library_items([]):
		if app.get_launch_item(library_id):
			logger.info("PlayStation: chiaki-ng removed, its card goes")
			library_manager.remove_library_launch_item(library_id, app.name)
