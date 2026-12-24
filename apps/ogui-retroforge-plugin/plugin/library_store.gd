extends Library
## The player's GOG or Epic games (.claude/plans/stores.plan.md): every game the account owns,
## installed or not, from `store <gog|epic> games`. One instance per store, `store` set before it is
## added. An installed game launches as `store <s> launch <id>`, which syncs its cloud saves around the
## game and runs it through our Proton. Install and Uninstall run the store's tool through `store`,
## with its progress on the card (install_progressed). Signed out, the library is empty.
## Xbox Cloud Gaming (.claude/plans/xbox-cloud.plan.md) is listed the same way: its games are played
## from a stream, so each card is "installed", tagged "cloud" (OGUI 0071 keeps it on its own tab) and
## has no Uninstall; `store xbox launch <id>` becomes the stream's Chromium. A tile is never one card
## with another library's game (OGUI joins launch items by name): one whose title another library
## lists is named "<title> (Cloud)", in whichever order the libraries load (user, 2026-12-04).

const Runner := preload("store_runner.gd")
const InstallPause := preload("install_pause.gd")
const Spawn := preload("spawn.gd")
const Xdg := preload("xdg.gd")
const TOOL := "/usr/lib/retroforge/store"
const BACKGROUND := "/usr/lib/retroforge/background"
const TITLES := {"gog": "GOG", "epic": "Epic Games", "xbox": "Xbox Cloud Gaming"}
## `store games`' art keys, by OGUI BoxArtProvider.LAYOUT (as steam_apps.gd ART).
const ART_KEYS := ["portrait", "landscape", "hero", "logo"]
## Where the image keeps art of its own for a tile a store has none for (`store games` names the file).
const SHIPPED_ART := "/usr/share/retroforge/stores/art/"
## s before art that could not be fetched is tried again.
const ART_RETRY := 86400

var store := "gog"
var tool := TOOL
var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
var notification_manager := load("res://core/global/notification_manager.tres")
var _installs := {}  # provider_app_id -> Runner
var _cancelled := {}  # provider_app_id -> true: Main menu > Downloads' Cancel, no failure shown
## provider_app_id -> true: its last run was cancelled (or paused), what the game page's toast says
## instead of "failed" (OGUI patch 0081). Cleared when the game's next run starts.
var _was_cancelled := {}
var _relist_pending := false
## Updates (as library_steam.gd's): the store helper's list of the installed games with one waiting.
var updates_path := ""
var _updates := {}  # id -> name, read again when the file changes
var _updates_stamp := -1
## Test seam: the store's list as last printed (else <data>/retroforge/stores/<store>-library.json).
var kept_path := ""
var _loads := 0          # lists asked for since OGUI started
var _answer = null       # the store's answer _ask_behind() has the library load
var _listed_text := ""   # the list `store <s> games` printed last, as printed
var _checking := false  # a check_updates run is going  # Xbox: a listing asked for, a title having come up in another library
const CLOUD_SUFFIX := " (Cloud)"


# Set in _ready, not _init: overriding _init skips Library._init, which is what registers the
# library with the LibraryManager (on ready). Ready handlers run before ready is emitted.
func _ready() -> void:
	library_id = "retroforge-" + store
	store_id = "retroforge"
	supports_uninstall = store != "xbox"
	logger = Log.get_logger("RetroForge" + store.capitalize(), Log.LEVEL.INFO)
	launch_manager.app_stopped.connect(_on_app_stopped)
	if store == "xbox":
		library_manager.library_launch_item_added.connect(_on_launch_item_added)


## What `store launch` left for the player (a cloud save that did not sync), shown once its game has
## stopped: the launch's process ends after the upload, so this comes after it.
func _on_app_stopped(app: RunningApp) -> void:
	if not app.launch_item or app.launch_item._provider_id != library_id:
		return
	for line in Runner.take_notices(store):
		notification_manager.show(Notification.new("%s: %s" % [app.launch_item.name, line]))


func get_library_launch_items() -> Array[LibraryLaunchItem]:
	var items: Array[LibraryLaunchItem] = []
	if not FileAccess.file_exists(tool):
		return items
	var games = await _list()
	# A failed listing is not an empty library: dropping the store's cards for it emptied the library
	# and its Installed tab (two loads at once at startup, an install running: issue #32).
	if games == null:
		logger.warn("%s library not listed: its games stay as they were" % TITLES[store])
		return items
	var installed := 0
	for game in games:
		if game is Dictionary and str(game.get("id", "")) != "" and str(game.get("title", "")) != "":
			items.append(launch_item(store, tool, game, _tile_name(str(game["title"]))))
			installed += 1 if game.get("installed", false) else 0
	_drop_stale(items)
	logger.info("Found %d %s game(s), %d installed" % [items.size(), TITLES[store], installed])
	if not items.is_empty():
		# The covers into the cache before the cards ask (store's ART), as background work: frozen while a
		# game runs (/usr/lib/retroforge/background).
		if FileAccess.file_exists(BACKGROUND):
			Spawn.run(BACKGROUND, ["run", "--", tool, store, "art"])
		else:
			Spawn.run(tool, [store, "art"])
	return items


## The list for one load. The first since OGUI started is the list kept from the last time, at once, and
## the store is asked behind it (_ask_behind): its answer takes 1 to 2 s, and with no network 6.5 s went
## by before the kept list was used (Mac VM, 2026-12-22). Any later load asks the store.
func _list() -> Variant:
	_loads += 1
	if _answer != null:
		var answer = _answer
		_answer = null
		return answer
	if _loads == 1:
		var kept := FileAccess.get_file_as_string(kept_file()) if FileAccess.file_exists(kept_file()) else ""
		var games = JSON.parse_string(kept) if kept.begins_with("[") else null
		if games is Array and not games.is_empty():
			logger.info("%s: %d game(s) as last listed, the store asked behind them" % [TITLES[store], games.size()])
			_ask_behind(kept)
			return games
	return await _games()


## `store <s> games` keeps what it prints here (sign-out deletes it).
func kept_file() -> String:
	if kept_path != "":
		return kept_path
	return Xdg.data_home().path_join("retroforge/stores/%s-library.json" % store)


## The store's own list, behind the kept one: the library loads again only when it is another (a game
## bought or installed since, signed out). Dropped when a load came in between: that one asked too.
func _ask_behind(kept: String) -> void:
	var games = await _games()
	if games == null or _loads != 1 or _listed_text == kept.strip_edges():
		return
	_answer = games
	library_manager.load_library(library_id)


## `store <s> games` on a worker thread: it may ask the store's servers. Its stderr comes too
## (`store: ` lines), for the store refusing the sign-in (exit 3 with "sign in again": the stored
## refresh token was revoked or expired, and the helper signed the store out): the player is told,
## where never having signed in is just an empty library. [] when signed out (exit 3), null when the
## listing failed otherwise.
func _games() -> Variant:
	var out := []
	var args := [store, "games"]
	var task := WorkerThreadPool.add_task(func() -> void:
		var output: Array = []
		out.append(OS.execute(tool, args, output, true))
		out.append("".join(output)))
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	var text: String = out[1] if out.size() > 1 else ""
	var lines := text.split("\n", false)
	_listed_text = ""
	if out.size() < 2 or out[0] != 0:
		var code: int = out[0] if out.size() > 0 else -1
		var refused := ""
		for line in lines:
			if line.begins_with(Runner.PREFIX) and "sign in again" in line:
				refused = line.trim_prefix(Runner.PREFIX)
		if refused != "":
			logger.warn("store %s games: %s" % [store, refused])
			notification_manager.show(Notification.new(refused[0].to_upper() + refused.substr(1) + "."))
		elif code != 3:  # 3: not signed in, an empty library
			logger.warn("store %s games failed (exit %d)" % [store, code])
			return null
		return []
	for line in lines:
		if line.begins_with("["):
			var data = JSON.parse_string(line)
			_listed_text = line.strip_edges()
			return data if data is Array else null
	return null


## OGUI's load_library only ever adds: remove our cards whose game is gone (signed out, a license
## removed), or whose install state changed, before LibraryManager adds this scan's items (deferred).
func _drop_stale(items: Array[LibraryLaunchItem]) -> void:
	var wanted := {}
	for item in items:
		wanted[item.name] = "%s %s" % [item.provider_app_id, item.installed]
	for app in library_manager.get_library_items([]):
		var launch := app.get_launch_item(library_id)
		if launch and wanted.get(app.name, "") != "%s %s" % [launch.provider_app_id, launch.installed]:
			logger.info("%s game changed or gone: %s" % [TITLES[store], app.name])
			library_manager.remove_library_launch_item(library_id, app.name)


## A cloud tile's name: its title, unless another library lists that title (CLOUD_SUFFIX then).
func _tile_name(title: String) -> String:
	if store != "xbox" or not library_manager.has_app(title):
		return title
	var app := library_manager.get_app_by_name(title)
	if app != null:
		for launch in app.launch_items:
			if launch != null and launch._provider_id != library_id:
				return title + CLOUD_SUFFIX
	return title


## Another library listed a title a cloud tile has: OGUI just joined them on one card. Listing the
## tiles again names that one "... (Cloud)" and takes it off the card (_drop_stale). Once per frame.
func _on_launch_item_added(item: LibraryLaunchItem) -> void:
	if item == null or item._provider_id == library_id or _relist_pending:
		return
	var app := library_manager.get_app_by_name(item.name) if library_manager.has_app(item.name) else null
	if app == null or not app.has_launch_item(library_id):
		return
	_relist_pending = true
	(func() -> void:
		_relist_pending = false
		library_manager.load_library(library_id)).call_deferred()


static func launch_item(store_name: String, tool_path: String, game: Dictionary, name := "") -> LibraryLaunchItem:
	var item := LibraryLaunchItem.new()
	item.name = name if name != "" else str(game["title"])
	item.provider_app_id = str(game["id"])
	item.command = tool_path
	item.args = PackedStringArray([store_name, "launch", str(game["id"])])
	item.tags = PackedStringArray(["retroforge", store_name, "cloud"] if game.get("cloud", false) else ["retroforge", store_name])
	item.categories = PackedStringArray(["game"])
	item.installed = bool(game.get("installed", false))
	item.metadata = {"store": store_name, "art": game.get("art", {}), "dir": str(game.get("dir", ""))}
	return item


## OGUI's Install (Library.install_to calls this).
func install(item: LibraryLaunchItem) -> void:
	install_completed.emit(item, await _run(item, "install"))


func uninstall(item: LibraryLaunchItem) -> void:
	uninstall_completed.emit(item, await _run(item, "uninstall"))


## OGUI's Update (InstallManager.update: the game's page, Main menu > Downloads > Updates): `store <s>
## update <id>`, the installed build brought to the store's newest, its progress on the card.
func update(item: LibraryLaunchItem) -> void:
	var done := await _run(item, "update")
	_updates_stamp = -1
	update_completed.emit(item, done)


## Whether the last check (`store check` / `store <s> check`: the scheduled run, Updates, a game's page)
## found an update for the game. Read from the file the store helper keeps, no network.
func has_update(item: LibraryLaunchItem) -> bool:
	if store == "xbox" or not item.installed:
		return false
	_read_updates()
	return _updates.has(item.provider_app_id)


## {id: name} of the installed games with an update waiting.
func updates_waiting() -> Dictionary:
	if store == "xbox":
		return {}
	_read_updates()
	return _updates.duplicate()


## Ask the store which installed games have updates (`store <s> check`, its own 10-minute limit), on a
## worker thread: OGUI's game page calls it as it opens.
func check_updates() -> void:
	if store == "xbox" or _checking:
		return
	_checking = true
	var args := [store, "check", "--max-age", "600"]
	var path := tool
	var task := WorkerThreadPool.add_task(func() -> void: OS.execute(path, args, [], false))
	var tree := Engine.get_main_loop() as SceneTree
	while not WorkerThreadPool.is_task_completed(task):
		await tree.process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_checking = false


func updates_file() -> String:
	if updates_path != "":
		return updates_path
	var dir := Xdg.state_home()
	return dir.path_join("retroforge/%s-updates.json" % store)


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
		if app is Dictionary and app.get("update", false) and str(app.get("app_id", "")) != "":
			_updates[str(app["app_id"])] = str(app.get("name", ""))


## `store <s> <verb> <id>`, its progress on the card: true once it is done.
func _run(item: LibraryLaunchItem, verb: String) -> bool:
	if _installs.has(item.provider_app_id):
		return false
	var was := InstallPause.percent_of(library_id, item.provider_app_id)
	InstallPause.remove(library_id, item.provider_app_id)  # started again: no longer paused
	_was_cancelled.erase(item.provider_app_id)
	var runner := Runner.new()
	runner.tool = tool
	_installs[item.provider_app_id] = runner
	runner.progressed.connect(func(pct: int) -> void:
		install_progressed.emit(item, pct / 100.0)
		InstallPause.progress(library_id, item.provider_app_id, pct))
	if verb != "uninstall":  # kept on disk while it runs: cut off by a restart, it is paused, not lost
		InstallPause.begin(library_id, item.provider_app_id, item.name, item.installed, was)
	logger.info("%s: %s from %s" % [item.name, verb, TITLES[store]])
	runner.start([store, verb, item.provider_app_id])
	if was > 0 and verb != "uninstall":  # Resume: where it stopped, not 0 %, until the store's tool says how far it is
		install_progressed.emit(item, was / 100.0)
	var result: Array = await runner.finished
	InstallPause.end(library_id, item.provider_app_id)
	_installs.erase(item.provider_app_id)
	var code: int = result[0]
	if _cancelled.erase(item.provider_app_id):
		_was_cancelled[item.provider_app_id] = true
		logger.info("%s: %s cancelled" % [item.name, verb])
	elif code != 0:
		logger.warn("store %s %s %s exited %d: %s" % [store, verb, item.provider_app_id, code, result[1]])
		notification_manager.show(Notification.new("%s: %s" % [item.name, Runner.failure_text(TITLES[store], code, result[1])]))
	# The card's installed state, also after a failure: an install fails after the game is in when
	# what it runs in could not be fetched (DOOM 64 kept its Install button, Pocket FIT 2026-10-29).
	library_manager.load_library.call_deferred(library_id)
	return code == 0


## Main menu > Downloads (downloads_page.gd): whether this install can be stopped, and stopping it.
func can_cancel(item: LibraryLaunchItem) -> bool:
	return _installs.has(item.provider_app_id)


func cancel_install(item: LibraryLaunchItem) -> void:
	if _installs.has(item.provider_app_id):
		_cancelled[item.provider_app_id] = true
		_installs[item.provider_app_id].cancel()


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

## Downloads, X on a paused install: what it downloaded deleted (`store gog discard`). GOG only: legendary
## keeps no unfinished install to name, so a paused Epic install only leaves the list.
func can_discard(_id: String) -> bool:
	return store == "gog"


func discard(id: String, game: String) -> bool:
	if not can_discard(id) or _installs.has(id):
		return false
	var runner := Runner.new()
	runner.tool = tool
	runner.start([store, "discard", id])
	var result: Array = await runner.finished
	if result[0] != 0:
		logger.warn("store %s discard %s exited %d: %s" % [store, id, result[0], result[1]])
		notification_manager.show(Notification.new("%s: %s" % [game, Runner.failure_text(TITLES[store], result[0], result[1])]))
		return false
	logger.info("%s: what was downloaded is deleted" % game)
	return true


## Where fetched art is kept: $XDG_CACHE_HOME/retroforge/store-art, else ~/.cache/...
static func art_cache_dir() -> String:
	var cache := Xdg.cache_home()
	return cache.path_join("retroforge/store-art")


## Where fetch_art keeps a store game's art for a layout, or "" when the store gave no URL for it.
## Art the image ships (SHIPPED_ART: Xbox Remote Play's tile) is read where it is.
static func art_dest(cache_dir: String, launch: LibraryLaunchItem, kind: int) -> String:
	if kind < 0 or kind >= ART_KEYS.size():
		return ""
	var url := str((launch.metadata.get("art", {}) as Dictionary).get(ART_KEYS[kind], ""))
	if url.begins_with(SHIPPED_ART) and not ".." in url:
		return url
	if not url.begins_with("https://"):
		return ""
	return cache_dir.path_join(str(launch.metadata.get("store", ""))).path_join(launch.provider_app_id.validate_filename()).path_join(
		"%s-%s" % [ART_KEYS[kind], url.sha1_text().left(12)])


## A store game's art for a layout, from the URL `store games` gave (already sized for it), kept in
## cache_dir/<store>/<id>/<key>-<url hash>, so a new URL is fetched anew: its path, or "" when there is
## none or it could not be fetched. Only an HTTP error (curl exit 22: the store has no such file) is
## not tried again for ART_RETRY; a timeout or a dropped connection is tried at the card's next ask.
## curl runs at a low priority, behind OGUI. Blocks for the download: call it off the main thread.
static func fetch_art(cache_dir: String, launch: LibraryLaunchItem, kind: int) -> String:
	var dest := art_dest(cache_dir, launch, kind)
	if dest == "":
		return ""
	var url := str((launch.metadata.get("art", {}) as Dictionary).get(ART_KEYS[kind], ""))
	if FileAccess.file_exists(dest):
		return dest
	if not url.begins_with("https://"):
		return ""
	var missing := dest + ".missing"
	if FileAccess.file_exists(missing) and Time.get_unix_time_from_system() - FileAccess.get_modified_time(missing) < ART_RETRY:
		return ""
	DirAccess.make_dir_recursive_absolute(dest.get_base_dir())
	var part := dest + ".part"
	var code := OS.execute("nice", ["-n", "10", "curl", "-fsSL", "--max-time", "20", "-o", part, url])
	if code == 0 and FileAccess.file_exists(part) and FileAccess.get_size(part) > 0:
		DirAccess.rename_absolute(part, dest)
		DirAccess.remove_absolute(missing)
		return dest
	DirAccess.remove_absolute(part)
	if code == 22:
		var mark := FileAccess.open(missing, FileAccess.WRITE)
		if mark:
			mark.close()
	return ""


## The game page's bin on a paused install (OGUI 0084): as Downloads' Delete (InstallPause.ask_and_discard),
## then the library read again.
func discard_paused(item: LibraryLaunchItem, focus: Control) -> bool:
	var done: bool = await InstallPause.ask_and_discard(self, item.provider_app_id, item.name, focus)
	if done:
		library_manager.load_library.call_deferred(library_id)
	return done
