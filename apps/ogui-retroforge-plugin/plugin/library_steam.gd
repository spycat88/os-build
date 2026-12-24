extends Library

## The player's Steam games, without Valve's client (.claude/plans/umu-steamcli.plan.md). Signed in to
## Steam in Settings > Stores (steamcli), the list is `store steam games`: every game the account owns,
## installed or not. Install, Update and Uninstall are `store steam install|uninstall <appid>`, into
## Steam's folder, their progress on the card. An installed game launches as
## `retroforge-steam-direct launch steam://rungameid/<appid>`: OGUI takes the Steam app id from that argument
## (LibraryLaunchItem.get_app_id), so gamescope focuses the game's window, and runs its Steam handling
## (RunningApp.is_steam_app).
##
## Signed out, the list is /usr/lib/retroforge/steam-library's (no arguments): the games installed in
## Steam's folder, from their app manifests, so they stay playable; an Install opens Settings > Stores
## and nothing uninstalls. The tab then also has one card, "Sign in to Steam" (SIGN_IN_ID): never installed, tagged "cloud" so
## OGUI 0071 keeps it off Installed and All Games; pressing it opens Settings > Stores (plugin.gd
## _build_card, or install() here through sign_in_requested). Signing in reloads this library, and the
## card goes.

const SteamApps := preload("steam_apps.gd")
const Runner := preload("store_runner.gd")
const InstallPause := preload("install_pause.gd")
const RomNames := preload("rom_names.gd")
const BoxArt := preload("boxart_retroforge.gd")
const Xdg := preload("xdg.gd")
const HELPER := "/usr/lib/retroforge/steam-library"
## The "Sign in to Steam" card's provider_app_id: no Steam app id (those are numbers), so no install,
## update, art or Downloads entry is ever looked up for it.
const SIGN_IN_ID := "retroforge-steam-sign-in"
const SIGN_IN_NAME := "Sign in to Steam"

## An Install that needs Steam's sign-in (the "Sign in to Steam" card's, any while signed out): plugin.gd
## opens Settings > Stores.
signal sign_in_requested

var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
var notification_manager := load("res://core/global/notification_manager.tres")
## The store helper (store_runner.gd's), and steamcli's login (its credentials.json): test seams.
var store_tool := Runner.TOOL
var steamcli_login := ""
var _runs := {}  # provider_app_id -> Runner, an install or uninstall through steamcli
var _cancelled := {}  # provider_app_id -> true: Main menu > Downloads' Cancel, no failure shown
## provider_app_id -> true: its last run was cancelled (or paused), what the game page's toast says
## instead of "failed" (OGUI patch 0081). Cleared when the game's next run starts.
var _was_cancelled := {}
## provider_app_id -> installed state its card had when the install or uninstall began, while it runs
## through steamcli. A rescan meanwhile keeps that card: steamcli writes the app manifest, so
## the steamapps watcher rescans, before the install has fetched what the game runs in (80-99%), and
## OGUI's install request and progress then pointed at a card that was gone: an error at every progress
## event, and OGUI crashed opening the game's settings (Retroid Pocket Duo, 2026-12-08). The rescan at
## the end (install_completed) shows the new state.
var _busy := {}
var _steps := {}  # provider_app_id -> the step an install through steamcli is at (install_step)
## The store helper's list of games with an update waiting (`store steam check`): a test seam.
var updates_path := ""
var _updates := {}  # app id (String) -> true, read again when the file changes
var _updates_stamp := -1
var _checking := false  # a check_updates run is going
var _owned_checking := false  # a refresh_owned listing is going
var _prefetching := false  # a prefetch_art pass is going


# Set in _ready, not _init: overriding _init skips Library._init, which is what registers the
# library with the LibraryManager (on ready). Ready handlers run before ready is emitted.
func _ready() -> void:
	library_id = "retroforge-steam"
	store_id = "retroforge"
	supports_uninstall = true
	logger = Log.get_logger("RetroForgeSteam", Log.LEVEL.INFO)
	launch_manager.app_stopped.connect(_on_app_stopped)


## Why a game did not start (retroforge-steam-direct launch), shown once its launch has ended: without it
## the shell only came back (a card from another device with no Proton for this CPU, 2026-12-22).
func _on_app_stopped(app: RunningApp) -> void:
	if not app.launch_item or app.launch_item._provider_id != library_id:
		return
	for line in Runner.take_notices("steam"):
		notification_manager.show(Notification.new("%s: %s" % [app.launch_item.name, line]))


func steam_root() -> String:
	return SteamApps.steam_root()


func get_library_launch_items() -> Array[LibraryLaunchItem]:
	var signed_in := steamcli_signed_in()
	var games: Variant = null
	if signed_in:
		games = await _run_helper(store_tool, ["steam", "games"])
	else:
		games = await _run_helper(HELPER, [])
	# Signed in, with no network and no list kept: the installed games at least, and no card dropped.
	var partial := false
	if games == null and signed_in:
		logger.warn("store steam games failed: the installed games only, the other cards kept")
		games = await _run_helper(HELPER, [])
		partial = true
	var items: Array[LibraryLaunchItem] = []
	if not signed_in:
		items.append(sign_in_item())
	if games == null:  # a failed listing is not an empty library (as library_store.gd, issue #32)
		logger.warn("Steam library not listed: its games stay as they were")
		return items
	var installed := 0
	for game in games:
		var key := str(game["appid"])
		if _busy.has(key):
			game = game.duplicate()
			game["installed"] = _busy[key]
		items.append(_launch_item(game))
		installed += 1 if game["installed"] else 0
	if not partial:
		_drop_stale(items)
	if signed_in and not partial:
		_update_art(items)
	if signed_in:
		_prefetch_art(games)
	logger.info("Found %d Steam game(s), %d installed%s" % [items.size() - (0 if signed_in else 1), installed,
		"" if signed_in else ", signed out of Steam"])
	return items


## The "Sign in to Steam" card (SIGN_IN_ID), listed while steamcli is signed out.
static func sign_in_item() -> LibraryLaunchItem:
	var item := LibraryLaunchItem.new()
	item.name = SIGN_IN_NAME
	item.provider_app_id = SIGN_IN_ID
	item.tags = PackedStringArray(["retroforge", "steam", "cloud"])
	item.installed = false
	item.metadata = {}
	return item


## Whether steamcli is signed in (no network): its saved login is there.
func steamcli_signed_in() -> bool:
	var path := steamcli_login
	if path == "":
		var config := Xdg.config_home()
		path = config.path_join("steamcli/credentials.json")
	return FileAccess.file_exists(path) and FileAccess.file_exists(store_tool)


## The Steam tab was shown: the account's games listed again in the background (`store steam owned`,
## 0.9 s on the Air X), each time, one listing at a time, and the library reloaded when they changed.
## `store steam games` serves its kept list for 6 h, so a game bought meanwhile only showed after
## that (Braid, Air X 2026-12-10). Not while a game runs, nor signed out of steamcli.
func refresh_owned() -> void:
	if _owned_checking or not steamcli_signed_in() or not launch_manager.get_running().is_empty():
		return
	_owned_checking = true
	var out := []
	var task := WorkerThreadPool.add_task(func() -> void:
		var output: Array = []
		out.append(OS.execute(store_tool, ["steam", "owned"], output))
		out.append("".join(output)))
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_owned_checking = false
	if out.size() < 2 or out[0] != 0:
		logger.info("store steam owned failed (exit %s): the Steam tab stays as listed" % [out[0] if out.size() > 0 else "?"])
		return
	var parsed = JSON.parse_string(str(out[1]).strip_edges())
	if parsed is Dictionary and parsed.get("changed") == true:
		logger.info("The account's Steam games changed: reloading")
		library_manager.load_library.call_deferred(library_id)


## `<path> <args>`'s games (SteamApps.parse_library), run on a worker thread: on a large account
## `store steam games` reads tens of MB. null when it failed.
func _run_helper(path: String, args: Array) -> Variant:
	var out := []
	var task := WorkerThreadPool.add_task(func() -> void:
		var output: Array = []
		out.append(OS.execute(path, args, output))
		out.append("".join(output)))
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	if out.size() < 2 or out[0] != 0:
		logger.warn("%s failed (exit %s)" % [path, out[0] if out.size() > 0 else "?"])
		return null
	return SteamApps.parse_library(out[1])


## The listed games' banners and logos fetched in the background (SteamApps.prefetch_art), one pass at
## a time, on a worker thread.
func _prefetch_art(games: Array) -> void:
	if _prefetching:
		return
	_prefetching = true
	var root := steam_root()
	var cache := SteamApps.art_cache_dir()
	var out := []
	var task := WorkerThreadPool.add_task(func() -> void: out.append(SteamApps.prefetch_art(root, cache, games)))
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_prefetching = false
	if out.size() > 0 and out[0] > 0:
		logger.info("Steam art: %d banner(s) and logo(s) fetched ahead" % out[0])


## OGUI's load_library only ever adds: remove our cards whose game is gone (a refund, a license
## removed), or whose install state changed, before LibraryManager adds this scan's items (deferred).
func _drop_stale(items: Array[LibraryLaunchItem]) -> void:
	var wanted := {}
	for item in items:
		wanted[item.name] = "%s %s" % [item.provider_app_id, item.installed]
	var current := {}
	for app in library_manager.get_library_items([]):
		var launch := app.get_launch_item(library_id)
		if launch:
			current[app.name] = "%s %s" % [launch.provider_app_id, launch.installed]
	for name in RomNames.stale(current, wanted):
		logger.info("Steam game changed or gone: " + name)
		library_manager.remove_library_launch_item(library_id, name)


## steamcli's art URLs into the games already listed, whose cards then ask for their art again. OGUI
## keeps the first launch item a game gets and drops the later ones (add_library_launch_item), so a game
## first listed without them (signed out, or before `store steam games` could list) or with art
## steamcli has since replaced kept the old URLs, and its card no art, until OGUI restarted.
func _update_art(items: Array[LibraryLaunchItem]) -> void:
	var changed: Array = []
	for item in items:
		if not library_manager.has_app(item.name):
			continue
		var app := library_manager.get_app_by_name(item.name)
		var launch := app.get_launch_item(library_id)
		if launch == null or launch == item or launch.provider_app_id != item.provider_app_id:
			continue
		var art: Dictionary = item.metadata.get("art", {})
		if launch.metadata.get("art", {}) == art:
			continue
		launch.metadata["art"] = art
		changed.append(app)
	if not changed.is_empty():
		logger.info("Steam art: new art URLs for %d game(s)" % changed.size())
		BoxArt.reload_cards(get_tree(), changed)


func _launch_item(game: Dictionary) -> LibraryLaunchItem:
	var item := LibraryLaunchItem.new()
	item.name = game["name"]
	item.provider_app_id = str(game["appid"])
	item.command = SteamApps.LAUNCHER
	item.args = SteamApps.launch_args(game["appid"])
	item.tags = PackedStringArray(["retroforge", "steam"])
	item.categories = PackedStringArray(["game"])
	item.installed = game["installed"]
	# "art": steamcli's URLs of the game's art (boxart_retroforge.gd fetches them), {} without steamcli.
	item.metadata = {"steam_app": game["appid"], "dir": game["dir"], "art": game.get("art", {})}
	return item


## OGUI's Install (Library.install_to calls this): through steamcli. The "Sign in to Steam" card's
## Install opens Settings > Stores instead, and so does any Install while signed out.
func install(item: LibraryLaunchItem) -> void:
	if item.provider_app_id == SIGN_IN_ID:
		sign_in_requested.emit()
		install_completed.emit(item, false)
		return
	var done := false
	_busy[item.provider_app_id] = item.installed
	if steamcli_signed_in():
		done = await _through_steamcli(item, "install")
	else:
		logger.info("%s: not installed: signed out of Steam" % item.name)
		sign_in_requested.emit()
	_busy.erase(item.provider_app_id)
	install_completed.emit(item, done)
	library_manager.load_library.call_deferred(library_id)


## OGUI's Update (InstallManager.update): the game brought up to date through steamcli, as an install of
## it is (steamcli install of an installed game fetches only what changed).
func update(item: LibraryLaunchItem) -> void:
	var done := false
	_busy[item.provider_app_id] = item.installed
	if steamcli_signed_in() and item.provider_app_id != SIGN_IN_ID:
		done = await _through_steamcli(item, "install")
	_busy.erase(item.provider_app_id)
	_updates_stamp = -1
	update_completed.emit(item, done)
	library_manager.load_library.call_deferred(library_id)


## Whether the last check (`store steam check`: the scheduled run, Downloads > Updates, a game's
## page) found an update for the game. Read from the file the store helper keeps, no network.
func has_update(item: LibraryLaunchItem) -> bool:
	if not item.installed:
		return false
	_read_updates()
	return _updates.has(item.provider_app_id)


## Ask Steam whether the installed games have updates (`store steam check`, its own 10-minute limit), on a
## worker thread: OGUI's game page calls it as it opens; has_update reads the file it writes.
func check_updates() -> void:
	if _checking:
		return
	_checking = true
	var tool := store_tool
	var task := WorkerThreadPool.add_task(func() -> void:
		OS.execute(tool, ["steam", "check", "--max-age", "600"], [], false))
	var tree := Engine.get_main_loop() as SceneTree
	while not WorkerThreadPool.is_task_completed(task):
		await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_checking = false


## The games with an update waiting, by app id: {app id: name}.
func updates_waiting() -> Dictionary:
	_read_updates()
	return _updates.duplicate()


func updates_file() -> String:
	if updates_path != "":
		return updates_path
	var dir := Xdg.state_home()
	return dir.path_join("retroforge/steam-updates.json")


func _read_updates() -> void:
	var path := updates_file()
	var stamp := FileAccess.get_modified_time(path) if FileAccess.file_exists(path) else 0
	if stamp == _updates_stamp:
		return
	_updates_stamp = stamp
	_updates.clear()
	if stamp == 0:
		return
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary or not data.get("apps") is Array:
		return
	for app in data["apps"]:
		if app is Dictionary and app.get("update", false):
			_updates[str(int(app.get("app_id", 0)))] = str(app.get("name", ""))


## The step an install or update through steamcli is at, for Downloads: "preparing", "checking",
## "downloading", "finishing" (steamcli's), "setting_up" (what runs the build), else "".
func install_step(item: LibraryLaunchItem) -> String:
	return str(_steps.get(item.provider_app_id, ""))


func uninstall(item: LibraryLaunchItem) -> void:
	var done := false
	_busy[item.provider_app_id] = item.installed
	if steamcli_signed_in() and item.provider_app_id != SIGN_IN_ID:
		done = await _through_steamcli(item, "uninstall")
	else:
		logger.info("%s: not uninstalled: signed out of Steam" % item.name)
	_busy.erase(item.provider_app_id)
	uninstall_completed.emit(item, done)
	library_manager.load_library.call_deferred(library_id)


## `store steam <verb> <appid>`, its progress on the card: true once it is done. The card's installed
## state is read again either way.
func _through_steamcli(item: LibraryLaunchItem, verb: String) -> bool:
	if _runs.has(item.provider_app_id):
		return false
	var was := InstallPause.percent_of(library_id, item.provider_app_id)
	InstallPause.remove(library_id, item.provider_app_id)  # started again: no longer paused
	_was_cancelled.erase(item.provider_app_id)
	var runner := Runner.new()
	runner.tool = store_tool
	_runs[item.provider_app_id] = runner
	runner.progressed.connect(func(pct: int) -> void:
		install_progressed.emit(item, pct / 100.0)
		InstallPause.progress(library_id, item.provider_app_id, pct))
	if verb != "uninstall":  # kept on disk while it runs: cut off by a restart, it is paused, not lost
		InstallPause.begin(library_id, item.provider_app_id, item.name, item.installed, was)
	runner.event.connect(func(ev: Dictionary) -> void:
		if ev.has("step"):
			_steps[item.provider_app_id] = str(ev["step"]))
	logger.info("%s: %s through steamcli" % [item.name, verb])
	runner.start(["steam", verb, item.provider_app_id])
	if was > 0 and verb != "uninstall":  # Resume: where it stopped, not 0 %, while steamcli checks what is on disk
		install_progressed.emit(item, was / 100.0)
	var result: Array = await runner.finished
	InstallPause.end(library_id, item.provider_app_id)
	_runs.erase(item.provider_app_id)
	_steps.erase(item.provider_app_id)
	var code: int = result[0]
	if _cancelled.erase(item.provider_app_id):
		_was_cancelled[item.provider_app_id] = true
		logger.info("%s: %s cancelled" % [item.name, verb])
	elif code != 0:
		logger.warn("store steam %s %s exited %d: %s" % [verb, item.provider_app_id, code, result[1]])
		notification_manager.show(Notification.new("%s: %s" % [item.name, Runner.failure_text("Steam", code, result[1])]))
	return code == 0


## Main menu > Downloads (downloads_page.gd): an install through steamcli can be stopped.
func can_cancel(item: LibraryLaunchItem) -> bool:
	return _runs.has(item.provider_app_id)


func cancel_install(item: LibraryLaunchItem) -> void:
	if _runs.has(item.provider_app_id):
		_cancelled[item.provider_app_id] = true
		_runs[item.provider_app_id].cancel()


## Pause (install_pause.gd): the download stopped as Cancel stops it, the game remembered; what it
## downloaded stays for the next install or update (the game page's Resume, Main menu > Downloads).
func can_pause(item: LibraryLaunchItem) -> bool:
	return can_cancel(item)


func is_paused(item: LibraryLaunchItem) -> bool:
	return InstallPause.has(library_id, item.provider_app_id)


## Whether the game's last install or update was cancelled: the game page's toast (OGUI patch 0081).
func was_cancelled(item: LibraryLaunchItem) -> bool:
	return _was_cancelled.has(item.provider_app_id)


func pause_install(item: LibraryLaunchItem) -> void:
	if not can_cancel(item):
		return
	var installs := load("res://core/global/install_manager.tres") as InstallManager
	var req := installs.get_installing()
	var update: bool = req != null and req.item == item and req.get("_type") == InstallManager.REQUEST_TYPE.UPDATE
	var percent := int(req.progress * 100.0) if req != null and req.item == item else 0
	InstallPause.add(library_id, item.provider_app_id, item.name, update, percent)
	logger.info("%s: paused at %d%%" % [item.name, percent])
	cancel_install(item)

## Downloads, X on a paused install: what it downloaded deleted (`store steam discard`, an install that
## never finished only). True once it is gone; a failure is said.
func can_discard(_id: String) -> bool:
	return true


func discard(id: String, game: String) -> bool:
	if _runs.has(id):
		return false
	var runner := Runner.new()
	runner.tool = store_tool
	runner.start(["steam", "discard", id])
	var result: Array = await runner.finished
	if result[0] != 0:
		logger.warn("store steam discard %s exited %d: %s" % [id, result[0], result[1]])
		notification_manager.show(Notification.new("%s: %s" % [game, Runner.failure_text("Steam", result[0], result[1])]))
		return false
	logger.info("%s: what was downloaded is deleted" % game)
	return true


## The game page's bin on a paused install (OGUI 0084): as Downloads' Delete (InstallPause.ask_and_discard),
## then the library read again.
func discard_paused(item: LibraryLaunchItem, focus: Control) -> bool:
	var done: bool = await InstallPause.ask_and_discard(self, item.provider_app_id, item.name, focus)
	if done:
		library_manager.load_library.call_deferred(library_id)
	return done
