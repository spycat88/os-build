extends RefCounted
## Paused downloads (user, 2026-12-09: "Can we add a pause install button?"), shared by the store
## libraries (library_store.gd, library_steam.gd: pause_install), Main menu > Downloads (its Paused
## section, Resume) and the game page (OGUI patch 0081: Pause / Resume on its button).
##
## A pause stops the download the way Cancel does (the store helper's run gets TERM) and remembers the
## game. What it downloaded stays on disk: steamcli keeps a resume record, gogdl its .gogdl-resume,
## legendary its resume file, so the next install or update of the game goes on from there. Resume is
## that install or update, queued again, shown from the percent it was paused at until the store's tool
## says how far it is. A game leaves the list when its install or update starts again (from Resume, its
## card's Install or an update), or when the player drops it (Downloads, X: a paused Steam or GOG install
## is deleted, `store <s> discard`; an update or an Epic install only leaves the list). The background
## update (store update) leaves the paused games alone.
##
## Kept in <state>/retroforge/downloads-paused.json: [{library, id, name, update, percent, at}], newest
## first. Static, so every script that preloads this shares one list, read from the file once.
##
## A download the session cut off (a restart, a crash, the power) is paused too (user, 2026-12-21: it
## left Downloads, what it downloaded left on disk). Each install or update is kept in
## downloads-running.json while it runs (begin, progress, end); the first read of the list in a session
## pauses every run still kept there, at the percent it had got to.

const Xdg := preload("xdg.gd")

const FILE := "downloads-paused.json"
const RUNNING := "downloads-running.json"

## Test seam: the file (else <state>/retroforge/FILE).
static var path := ""
static var _entries: Array = []
static var _loaded := false
static var _running: Array = []  # [{library, id, name, update, percent}]: this session's runs


static func _file() -> String:
	if path != "":
		return path
	var state := Xdg.state_home()
	return state.path_join("retroforge").path_join(FILE)


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	_entries.clear()
	_running.clear()
	var cut_off := _read(_file().get_base_dir().path_join(RUNNING))
	for e in _read(_file()):
		_entries.append(e)
	if cut_off.is_empty():
		return
	var now := int(Time.get_unix_time_from_system())
	for e in cut_off:
		_drop(e["library"], e["id"])
		e["at"] = now
		_entries.push_front(e)
	_save()
	_save_running()


## The entries of a list file, [] when it is missing or unreadable.
static func _read(file: String) -> Array:
	var out := []
	if not FileAccess.file_exists(file):
		return out
	var data = JSON.parse_string(FileAccess.get_file_as_string(file))
	if not data is Array:
		return out
	for e in data:
		if e is Dictionary and str(e.get("library", "")) != "" and str(e.get("id", "")) != "":
			out.append({"library": str(e["library"]), "id": str(e["id"]), "name": str(e.get("name", "")),
				"update": bool(e.get("update", false)), "percent": int(e.get("percent", 0)), "at": int(e.get("at", 0))})
	return out


static func _save() -> void:
	_write(_file(), _entries)


static func _save_running() -> void:
	_write(_file().get_base_dir().path_join(RUNNING), _running)


static func _write(file: String, entries: Array) -> void:
	DirAccess.make_dir_recursive_absolute(file.get_base_dir())
	var f := FileAccess.open(file + ".part", FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify(entries))
	f.close()
	DirAccess.rename_absolute(file + ".part", file)


## An install or update started (the libraries' runs): kept on disk until end(), so a session cut off
## while it runs finds it paused. percent: where it starts from (a Resume's), 0 for a new one.
static func begin(library: String, id: String, game: String, update: bool, percent: int) -> void:
	_load()
	for i in _running.size():
		if _running[i]["library"] == library and _running[i]["id"] == id:
			_running.remove_at(i)
			break
	_running.append({"library": library, "id": id, "name": game, "update": update, "percent": maxi(percent, 0)})
	_save_running()


## How far a run has got, from the store's tool: written when the percent moves.
static func progress(library: String, id: String, percent: int) -> void:
	_load()
	for e in _running:
		if e["library"] == library and e["id"] == id:
			if e["percent"] != percent:
				e["percent"] = percent
				_save_running()
			return


## The run stopped, however: done, failed, cancelled or paused (pause_install adds its own entry).
static func end(library: String, id: String) -> void:
	_load()
	for i in _running.size():
		if _running[i]["library"] == library and _running[i]["id"] == id:
			_running.remove_at(i)
			_save_running()
			return


## The paused games, newest first (copies).
static func entries() -> Array:
	_load()
	return _entries.duplicate(true)


static func has(library: String, id: String) -> bool:
	_load()
	for e in _entries:
		if e["library"] == library and e["id"] == id:
			return true
	return false


## Remember a pause: the game, whether it was an update, and how far it had got.
static func add(library: String, id: String, game: String, update: bool, percent: int) -> void:
	_load()
	_drop(library, id)
	_entries.push_front({"library": library, "id": id, "name": game, "update": update, "percent": percent,
		"at": int(Time.get_unix_time_from_system())})
	_save()


## How far it had got when paused (0..100), -1 when it is not paused.
static func percent_of(library: String, id: String) -> int:
	_load()
	for e in _entries:
		if e["library"] == library and e["id"] == id:
			return e["percent"]
	return -1


## Delete a paused install's download (Downloads' X and Cancel, the game page's bin: OGUI 0084): asked
## first, then the library's discard, and off Paused once it is gone. Not when it is no longer paused, or
## was resumed while asked. on_deleting runs once the player said yes. Untyped (no OGUI types).
static func ask_and_discard(library, id: String, game: String, focus, on_deleting := Callable()) -> bool:
	var tree := Engine.get_main_loop() as SceneTree
	var dialog = tree.get_first_node_in_group("dialog") if tree else null
	if library == null or dialog == null or not has(library.library_id, id):
		return false
	dialog.open(focus, "Delete what was downloaded of %s?" % game, "Delete", "Keep", false)  # B: Keep (OGUI 0098)
	var yes: bool = await dialog.choice_selected
	var installs = load("res://core/global/install_manager.tres")
	var item = library.library_manager.get_app_by_name(game)
	var launch = item.get_launch_item(library.library_id) if item else null
	if not yes or not has(library.library_id, id) \
			or (launch != null and installs.is_queued_or_installing(launch)):  # kept, or resumed meanwhile
		return false
	if on_deleting.is_valid():
		on_deleting.call()
	var done: bool = await library.discard(id, game)
	if done:
		remove(library.library_id, id)
	return done


## Forget it (its download started again, or the player dropped it): true when it was there.
static func remove(library: String, id: String) -> bool:
	_load()
	if not _drop(library, id):
		return false
	_save()
	return true


static func _drop(library: String, id: String) -> bool:
	for i in _entries.size():
		if _entries[i]["library"] == library and _entries[i]["id"] == id:
			_entries.remove_at(i)
			return true
	return false


## Test seam: read the files again at the next call, as a new session would: this session's runs
## become paused ones.
static func reread() -> void:
	_loaded = false
