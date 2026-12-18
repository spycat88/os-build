extends ScrollContainer

## Main menu > Downloads (.claude/plans/umu-steamcli.plan.md): the right side of a screen laid out as
## Apps (apps_screen.gd), whose list has three entries.
##
## DOWNLOADING. What OGUI's InstallManager is installing (any library: Steam, GOG, Epic) with its
## progress and step (install_step: steamcli's preparing, checking, downloading, finishing, then setting
## up what runs the game), and what waits behind it (it installs one at a time). Pause when the library
## can stop it (can_pause / pause_install: our store helper's runs):
## the game goes to Paused (install_pause.gd) with how far it got and Resume, which queues its install
## or update again and goes on from what is on disk. X cancels the focused row (named in OGUI's bottom
## bar): the download (cancel_install); on a paused Steam or GOG install, Delete, also its Cancel beside
## Resume: asked first, then what it downloaded is deleted (the library's discard); a paused update or Epic
## install only leaves the list (its files stay for its Install or update).
## Each game's row has its cover beside it.
##
## UPDATES. The background update of Steam's, GOG's and Epic's games, all the same way (store update,
## retroforge-session's schedule), from <state>/retroforge/update.json: the game it is on and how far,
## with Stop; else how the last run went, with Update now. A "running" file without the run's pid file
## is a run that ended without saying so (a reboot): shown as interrupted. Below it, each game with an
## update waiting, from every store (store check, asked again when the page opens and the last check is
## older than CHECK_AGE), with its own Update (OGUI's InstallManager, so it shows under Downloading).
##
## FINISHED. Installs, updates and uninstalls, newest first, and whether each worked: OGUI's, and the
## games the background update updated. Kept in <state>/retroforge/downloads-history.json. Clear all
## (its row at the top, or X on the gamepad, named in OGUI's bottom bar while the page shows) empties it.
##
## While a page is shown it is read again every POLL s; its rows are rebuilt only when what they are
## changed (a focused button keeps its focus), otherwise their texts change in place.

const Runner := preload("store_runner.gd")
const InstallPause := preload("install_pause.gd")
const POLL := 1.0
const HISTORY := 30
const SCHEDULE := "Steam, GOG and Epic games are checked for updates 15 minutes after the device starts, then every 6 hours, never while a game plays; with Install updates automatically on (Settings > Stores) they are installed too."
const CHECK_AGE := 600  # s: an older check is asked again when Updates opens
const ART_SIZE := Vector2(48, 72)
const STEPS := {"preparing": "Preparing", "checking": "Checking files", "downloading": "Downloading",
	"finishing": "Installing", "setting_up": "Setting up", "waiting": "Stopping the update"}
const STEAM_LIBRARY := "retroforge-steam"
## The libraries whose games update (Xbox Cloud Gaming installs nothing).
const UPDATE_LIBRARIES := {"retroforge-steam": "Steam", "retroforge-gog": "GOG", "retroforge-epic": "Epic Games"}
## The gamepad button for Clear all on Finished and Cancel on Downloading: X (OGUI gives Y to its search bar).
const CLEAR_ACTION := "ogui_west"
const HINTS := {"now": "Cancel", "done": "Clear all"}
var input_icon_script := load("res://core/ui/components/input_icon.gd") as GDScript

signal activity_changed
## The page lost its last selectable row while it had the focus (the download it showed ended):
## apps_screen.gd hands the focus back to the list, where Back works again.
signal nothing_to_select

var install_manager := load("res://core/global/install_manager.tres") as InstallManager
var library_manager := load("res://core/global/library_manager.tres") as LibraryManager
var boxart_manager := load("res://core/global/boxart_manager.tres") as BoxArtManager
var notification_manager := load("res://core/global/notification_manager.tres")
var section_scene := load("res://core/ui/components/section_label.tscn") as PackedScene
var row_scene := load("res://core/ui/components/card_button_setting.tscn") as PackedScene
var focus_group_scene := load("res://core/systems/input/focus_group.tscn") as PackedScene
var state_watcher_scene := load("res://core/systems/state/state_watcher.tscn") as PackedScene
var focus_group_setter_script := load("res://core/systems/input/focus_group_setter.gd") as GDScript

var state: State
var catalog := {"now": {"name": "Downloading"}, "updates": {"name": "Updates"}, "done": {"name": "Finished"}}
var emulator_id := ""
var logger := Log.get_logger("RetroForgeDownloads", Log.LEVEL.INFO)
## Test seams: the store helper, the update's status and pid files, the stores' sign-ins.
var store_tool := Runner.TOOL
var update_status_path := ""
var update_pid_path := ""
var steamcli_login := ""
var store_logins: Array = []
var history_path := ""
## {name, what, ok, at}, newest first.
var history: Array = []
var _rows: VBoxContainer
var _focus_group: FocusGroup
var _shape := ""
var _live := {}  # key -> the node whose text a poll changes
var _timer: Timer
var _busy := false  # an update-now / update-stop is running
var _checking := false  # a `store check` is running
var _hint: Control  # X: Clear all, in OGUI's bottom bar while Finished shows
var _deleting := {}  # "<library>:<id>" -> false while asked, true while its files are deleted
var _bg_seen := 0  # the last background run (its finished time) whose games are in history


func setup(page_state: State, _state_machine: StateMachine) -> void:
	state = page_state
	name = "RetroForgeDownloadsMenu"
	follow_focus = true
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side in ["left", "top", "right", "bottom"]:
		margin.add_theme_constant_override("margin_" + side, 5)
	add_child(margin)
	_rows = VBoxContainer.new()
	_rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_rows.add_theme_constant_override("separation", 10)
	margin.add_child(_rows)
	_focus_group = focus_group_scene.instantiate() as FocusGroup
	_rows.add_child(_focus_group)
	var watcher = state_watcher_scene.instantiate()
	watcher.state = state
	var setter: Node = focus_group_setter_script.new()
	setter.target = _focus_group
	setter.on_signal = "state_entered"
	watcher.add_child(setter)
	add_child(watcher)
	install_manager.install_started.connect(_on_activity)
	install_manager.install_queued.connect(_on_activity)
	install_manager.install_completed.connect(_on_install_completed)
	install_manager.uninstall_completed.connect(_on_uninstall_completed)
	_load_history()


func _ready() -> void:
	_timer = Timer.new()
	_timer.wait_time = POLL
	_timer.timeout.connect(_refresh)
	add_child(_timer)
	visibility_changed.connect(func() -> void:
		if is_visible_in_tree():
			_timer.start()
		else:
			_timer.stop()
		_show_hint())
	get_viewport().gui_focus_changed.connect(_on_focus_changed)


## InstallManager is OGUI's, and outlives this page (the plugin unloaded).
func _exit_tree() -> void:
	if is_instance_valid(_hint):
		_hint.queue_free()
	if get_viewport().gui_focus_changed.is_connected(_on_focus_changed):
		get_viewport().gui_focus_changed.disconnect(_on_focus_changed)
	for pair in [[install_manager.install_started, _on_activity], [install_manager.install_queued, _on_activity],
			[install_manager.install_completed, _on_install_completed],
			[install_manager.uninstall_completed, _on_uninstall_completed]]:
		if pair[0].is_connected(pair[1]):
			pair[0].disconnect(pair[1])


func _on_activity(_req) -> void:
	activity_changed.emit()


## apps_screen.gd calls this at every visit; the three entries never change.
func load_catalog() -> void:
	pass


func show_emulator(id: String) -> void:
	emulator_id = id
	_shape = ""
	_refresh()
	_show_hint()
	if id == "updates":
		_check()


## Installs going or waiting, and a running Steam update: the main menu entry's count.
func active_count() -> int:
	var n := (1 if install_manager.get_installing() else 0) + _queue().size()
	return n + (1 if _update_running(_update_status()) else 0)


# -- what is going on --------------------------------------------------------------------------------

func _queue() -> Array:
	var queue = install_manager.get("_install_queue")
	return queue if queue is Array else []


func _state_dir() -> String:
	var dir := OS.get_environment("XDG_STATE_HOME")
	if dir == "":
		dir = OS.get_environment("HOME").path_join(".local/state")
	return dir.path_join("retroforge")


func _update_status() -> Dictionary:
	var path := update_status_path if update_status_path != "" else _state_dir().path_join("update.json")
	if not FileAccess.file_exists(path):
		return {}
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	return data if data is Dictionary else {}


func _update_running(status: Dictionary) -> bool:
	if status.get("state", "") != "running":
		return false
	var pid := update_pid_path
	if pid == "":
		var run := OS.get_environment("XDG_RUNTIME_DIR")
		pid = (run if run != "" else "/tmp").path_join("retroforge/update.pid")
	return FileAccess.file_exists(pid)


## Whether a store whose games update is signed in: steamcli's login, GOG's or Epic's (the store
## helper's files: no tool run).
func _signed_in() -> bool:
	var config := OS.get_environment("XDG_CONFIG_HOME")
	if config == "":
		config = OS.get_environment("HOME").path_join(".config")
	var logins: Array = store_logins.duplicate()
	if logins.is_empty():
		logins = [steamcli_login if steamcli_login != "" else config.path_join("steamcli/credentials.json"),
			config.path_join("retroforge/stores/gog-auth.json"), config.path_join("retroforge/stores/legendary/user.json")]
	for path in logins:
		if FileAccess.file_exists(str(path)):
			return true
	return false


static func ago(at: int, now: int) -> String:
	var s := maxi(now - at, 0)
	if s < 60:
		return "just now"
	if s < 3600:
		return "%d min ago" % (s / 60)
	if s < 86400:
		return "%d h ago" % (s / 3600)
	return "%d days ago" % (s / 86400)


## How the last Steam update went, in one line ("" when none has run).
static func last_update_text(status: Dictionary, now: int) -> String:
	var when := ago(int(status.get("finished", status.get("started", now))), now)
	var text := ""
	match str(status.get("state", "")):
		"done":
			var updated: Array = status.get("updated", [])
			if updated.is_empty():
				text = "Last checked %s: everything was up to date." % when
			else:
				text = "Last checked %s: updated %s." % [when, ", ".join(updated)]
			var failed: Array = status.get("failed", [])
			if not failed.is_empty():
				text += " Could not update %s." % ", ".join(failed)
		"failed":
			text = "The last update (%s) failed: %s" % [when, str(status.get("message", ""))]
		"stopped":
			text = "The last update (%s) was stopped." % when
		"checked":
			var waiting: Array = status.get("waiting", [])
			if waiting.is_empty():
				text = "Last checked %s: everything was up to date." % when
			else:
				text = "Last checked %s: %d update%s waiting." % [when, waiting.size(), "" if waiting.size() == 1 else "s"]
		"running":
			text = "The last update (%s) was interrupted." % when
	if status.has("skipped"):
		var skipped := "Skipped %s: %s" % [ago(int(status.get("skipped_at", now)), now), str(status["skipped"]).to_lower()]
		text = skipped if text == "" else text + " " + skipped
	return text


## The page's rows: [{key, kind (section|row|label), text, description, button, action, disabled}].
func _view(id: String) -> Array:
	var rows: Array = []
	match id:
		"now":
			var req = install_manager.get_installing()
			if req:
				var verb := "Updating" if req.get("_type") == InstallManager.REQUEST_TYPE.UPDATE else "Installing"
				var provider = req.provider
				var item = req.item
				var step := str(provider.install_step(item)) if provider != null and provider.has_method("install_step") else ""
				verb = STEPS.get(step, verb)
				var can: bool = provider != null and provider.has_method("can_pause") and provider.can_pause(item)
				var said := "%s..." % verb if step == "setting_up" or step == "preparing" else "%s... %d%%" % [verb, int(req.progress * 100.0)]
				rows.append({"key": "current", "kind": "row", "text": item.name, "art": item.name,
					"description": said, "button": "Pause",
					"disabled": not can, "action": func() -> void: provider.pause_install(item),
					"cancel": (func() -> void: provider.cancel_install(item)) if can else null})
			var paused := _paused()
			if not paused.is_empty():
				rows.append({"key": "paused", "kind": "section", "text": "Paused"})
				for p in paused:
					var launch: LibraryLaunchItem = p["launch"]
					var lib := library_manager.get_library_by_id(p["library"])
					var deletable: bool = not p["update"] and lib != null and lib.has_method("can_discard") \
						and lib.can_discard(p["id"])
					var deleting: bool = _deleting.get("%s:%s" % [p["library"], p["id"]], false)
					rows.append({"key": "p%s:%s" % [p["library"], p["id"]], "kind": "row", "text": p["name"], "art": p["name"],
						"description": "Deleting what was downloaded..." if deleting else
							("Update paused at %d%%." if p["update"] else "Paused at %d%%.") % p["percent"]
							+ ("" if launch != null else " Not in the library now."),
						"button": "Resume", "disabled": launch == null or deleting,
						"action": _resume.bind(p["library"], p["id"], p["name"]),
						"x": "Delete" if deletable else "",
						"cancel": _discard.bind(p["library"], p["id"], p["name"]) if deletable
							else _unpause.bind(p["library"], p["id"])})
					if deletable:  # Cancel beside Resume: the row's X (its "cancel": asked first, then deleted)
						rows[-1]["cancel_button"] = "Cancel"
			var queue := _queue()
			if not queue.is_empty():
				rows.append({"key": "waiting", "kind": "section", "text": "Waiting"})
				for i in queue.size():
					rows.append({"key": "q%d" % i, "kind": "label", "text": queue[i].item.name, "art": queue[i].item.name})
			if rows.is_empty():
				rows.append({"key": "none", "kind": "label", "text": "Nothing is downloading."})
		"updates":
			var status := _update_status()
			var now := int(Time.get_unix_time_from_system())
			if _update_running(status):
				var current: Dictionary = status.get("current", {})
				var on_game := current.has("name")
				rows.append({"key": "run", "kind": "row",
					"text": "Updating %s" % current.get("name", "") if on_game else "Checking for updates",
					"description": "%d%%" % int(current.get("percent", 0)) if on_game else "Asking the stores which games have updates...",
					"button": "Stop", "disabled": _busy, "action": _helper.bind(["update-stop"])})
			else:
				var signed_in := _signed_in()
				var last := last_update_text(status, now)
				var said := "Sign in to Steam, GOG or Epic Games in Settings > Stores first."
				if signed_in:
					said = last if last != "" else "No update has run yet."
				rows.append({"key": "run", "kind": "row", "text": "Update now", "description": said,
					"button": "Update now", "disabled": _busy or not signed_in,
					"action": _helper.bind(["update-now"])})
			var waiting := _waiting()
			if not waiting.is_empty():
				rows.append({"key": "waiting", "kind": "section", "text": "Updates waiting"})
				for w in waiting:
					var launch := _launch_of(w["library"], w["id"], w["name"])
					var queued := launch != null and install_manager.is_queued_or_installing(launch)
					rows.append({"key": "u%s:%s" % [w["library"], w["id"]], "kind": "row", "text": w["name"], "art": w["name"],
						"description": "Updating..." if queued else "An update is waiting (%s)." % w["store"], "button": "Update",
						"disabled": queued or launch == null or _update_running(status),
						"action": _update_one.bind(w["library"], w["id"], w["name"])})
			elif _checking:
				rows.append({"key": "checking", "kind": "label", "text": "Checking for updates..."})
			rows.append({"key": "schedule", "kind": "label", "text": SCHEDULE})
		"done":
			_note_background(_update_status())
			var now := int(Time.get_unix_time_from_system())
			if not history.is_empty():
				rows.append({"key": "clear", "kind": "row", "text": "Clear all", "description": "Empties this list (X).",
					"button": "Clear all", "disabled": false, "action": clear_history})
			for i in history.size():
				var h: Dictionary = history[i]
				var what: String = h["what"] if h["ok"] else h["what"] + " failed"
				rows.append({"key": "h%d" % i, "kind": "label", "text": "%s: %s, %s" % [h["name"], what, ago(h["at"], now)],
					"art": h["name"]})
			if rows.is_empty():
				rows.append({"key": "none", "kind": "label", "text": "Nothing has finished yet."})
	return rows


# -- the rows ----------------------------------------------------------------------------------------

func _refresh() -> void:
	if emulator_id == "":
		return
	var rows := _view(emulator_id)
	var keys: Array = []
	for r in rows:
		keys.append("%s:%s:%s:%s:%s" % [r["key"], r["kind"], r.get("button", ""), r.get("cancel_button", ""), r.get("art", "")])
	var shape := ";".join(keys)
	if shape != _shape:
		_build(rows)
		_shape = shape
		return
	for r in rows:
		var node = _live.get(r["key"])
		if not is_instance_valid(node):
			continue
		node.text = r["text"]
		if r["kind"] == "row":
			node.description = r["description"]
			node.disabled = r["disabled"]
			node.set_meta("action", r["action"])
			node.set_meta("cancel", r.get("cancel"))
			node.set_meta("x", r.get("x", ""))
	_show_hint()


func _build(rows: Array) -> void:
	# The rows go, the focused one too (Pause on the current row moves it under Paused): the group kept
	# pointing at the freed button, and the gamepad could not get back into the page (Air X,
	# 2026-12-11). It forgets it, and the focus, if it was in the list, goes to the first row.
	var owner_now: Control = get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	var had_focus: bool = owner_now != null and _rows.is_ancestor_of(owner_now)
	_focus_group.current_focus = null
	for child in _rows.get_children():
		if child != _focus_group:
			_rows.remove_child(child)
			child.queue_free()
	_live.clear()
	for r in rows:
		var node: Control
		match r["kind"]:
			"section":
				node = section_scene.instantiate()
				node.text = r["text"]
			"row":
				node = row_scene.instantiate()
				node.text = r["text"]
				node.description = r["description"]
				node.button_text = r["button"]
				node.separator_visible = false
				node.disabled = r["disabled"]
				node.set_meta("action", r["action"])
				node.set_meta("cancel", r.get("cancel"))
				node.set_meta("x", r.get("x", ""))
				node.button_up.connect(_on_row_pressed.bind(node))
			_:
				var label := Label.new()
				label.text = r["text"]
				label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
				label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
				node = label
		_live[r["key"]] = node
		if r.has("art"):
			var line := HBoxContainer.new()
			line.add_theme_constant_override("separation", 12)
			line.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			var art := TextureRect.new()
			art.custom_minimum_size = ART_SIZE
			art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			art.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			line.add_child(art)
			node.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			node.size_flags_vertical = Control.SIZE_SHRINK_CENTER
			line.add_child(node)
			_rows.add_child(line)
			_set_art(art, str(r["art"]))
		else:
			_rows.add_child(node)
		if str(r.get("cancel_button", "")) != "":
			_add_cancel_button(node, r)
	_focus_group.recalculate_focus()
	if had_focus:
		if FocusGroup.find_focusable(_rows.get_children(), _rows) == null:
			nothing_to_select.emit()
		else:
			_focus_group.grab_focus()


## The game's cover (its library entry's, by name), when the library has it.
func _set_art(rect: TextureRect, game: String) -> void:
	var item := library_manager.get_app_by_name(game)
	if item == null:
		return
	var texture: Texture2D = await boxart_manager.get_boxart(item, BoxArtProvider.LAYOUT.GRID_PORTRAIT)
	if is_instance_valid(rect):
		rect.texture = texture


## The action of the latest read, not of the build: a row stays across polls.
func _on_row_pressed(row: Control, meta := "action") -> void:
	var action = row.get_meta(meta, null)
	if action is Callable and action.is_valid():
		action.call()


## A paused install's Cancel, right of its Resume: the row's "cancel", what X does on it. Left from it goes
## back to Resume, not out to the list; Right stays on it.
func _add_cancel_button(row: Control, r: Dictionary) -> void:
	var resume_button := row.get_node_or_null("%CardButton") as Control
	if resume_button == null:
		return
	var cancel_button := (load("res://core/ui/components/card_button.tscn") as PackedScene).instantiate() as Control
	cancel_button.name = "CancelButton"
	cancel_button.text = r["cancel_button"]
	cancel_button.disabled = r["disabled"]
	cancel_button.custom_minimum_size = resume_button.custom_minimum_size
	cancel_button.size_flags_horizontal = resume_button.size_flags_horizontal
	cancel_button.size_flags_vertical = resume_button.size_flags_vertical
	resume_button.add_sibling(cancel_button)
	resume_button.focus_neighbor_right = resume_button.get_path_to(cancel_button)
	cancel_button.focus_neighbor_left = cancel_button.get_path_to(resume_button)
	cancel_button.focus_neighbor_right = NodePath(".")
	cancel_button.button_up.connect(_on_row_pressed.bind(row, "cancel"))


## `store <args>` on a worker thread (update-now, update-stop), then the page again.
func _helper(args: Array) -> void:
	if _busy:
		return
	_busy = true
	_refresh()
	var out := []
	var task := WorkerThreadPool.add_task(func() -> void:
		var output: Array = []
		out.append(OS.execute(store_tool, args, output, true))
		out.append("".join(output)))
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_busy = false
	if out.size() < 2 or out[0] != 0:
		var lines: PackedStringArray = str(out[1] if out.size() > 1 else "").strip_edges().split("\n")
		var said: String = lines[-1].trim_prefix("store: ") if not lines.is_empty() else ""
		logger.warn("store %s failed: %s" % [" ".join(args), said])
		notification_manager.show(Notification.new(said.left(1).to_upper() + said.substr(1) if said != "" else "Could not start the update."))
	# The run's first status write comes a moment after its start.
	await get_tree().create_timer(0.5).timeout
	_refresh()
	activity_changed.emit()


# -- paused ------------------------------------------------------------------------------------------

## The paused games (install_pause.gd) not downloading again, each with its launch item in OGUI's loaded
## library (null when the library no longer lists it): [{library, id, name, update, percent, launch}].
func _paused() -> Array:
	var out: Array = []
	for e in InstallPause.entries():
		var launch := _launch_of(e["library"], e["id"], e["name"])
		if launch != null and install_manager.is_queued_or_installing(launch):
			continue
		if launch != null and launch.installed and not e["update"]:
			InstallPause.remove(e["library"], e["id"])  # installed some other way meanwhile
			continue
		e["launch"] = launch
		out.append(e)
	return out


## Resume: the game's install or update queued again; the store's tool goes on from what is on disk.
func _resume(lib_id: String, id: String, game: String) -> void:
	var launch := _launch_of(lib_id, id, game)
	var lib := library_manager.get_library_by_id(lib_id)
	if launch == null or lib == null or install_manager.is_queued_or_installing(launch):
		return
	var update := false
	for e in InstallPause.entries():
		if e["library"] == lib_id and e["id"] == id:
			update = e["update"]
	logger.info("%s: resumed" % game)
	var req := InstallManager.Request.new(lib, launch)
	if update:
		install_manager.update(req)
	else:
		install_manager.install(req)
	activity_changed.emit()
	_refresh()


## X on a paused Steam or GOG install: asked first, then what it downloaded is deleted (the library's
## discard, `store <s> discard`) and the game leaves the list. Kept on the list when that fails (said).
func _discard(lib_id: String, id: String, game: String) -> void:
	var key := "%s:%s" % [lib_id, id]
	if _deleting.has(key):
		return
	_deleting[key] = false
	var deleting := func() -> void:
		_deleting[key] = true
		_refresh()
	var done: bool = await InstallPause.ask_and_discard(library_manager.get_library_by_id(lib_id), id, game,
		get_viewport().gui_get_focus_owner(), deleting)
	var started: bool = _deleting[key]
	_deleting.erase(key)
	if not started:  # kept, resumed meanwhile, or nothing to ask with: the row stays as it was
		return
	if done:
		_remember(game, "Download deleted", true)
	if is_instance_valid(_focus_group):
		_focus_group.current_focus = null
	_refresh()
	activity_changed.emit()


## X on a paused update or Epic install: off the list (what it downloaded stays: its Install or update
## goes on from there).
func _unpause(lib_id: String, id: String) -> void:
	InstallPause.remove(lib_id, id)
	if is_instance_valid(_focus_group):
		_focus_group.current_focus = null
	_refresh()
	activity_changed.emit()


# -- updates waiting ---------------------------------------------------------------------------------

## The games with an update waiting, from every library that keeps a list (updates_waiting: its reading of
## the store helper's file), by store then name: [{library, store, id, name}].
func _waiting() -> Array:
	var out: Array = []
	for lib_id in UPDATE_LIBRARIES:
		var lib := library_manager.get_library_by_id(lib_id)
		if lib == null or not lib.has_method("updates_waiting"):
			continue
		var waiting: Dictionary = lib.updates_waiting()
		var ids: Array = waiting.keys()
		ids.sort_custom(func(x, y) -> bool: return str(waiting[x]) < str(waiting[y]))
		for id in ids:
			out.append({"library": lib_id, "store": UPDATE_LIBRARIES[lib_id], "id": str(id), "name": str(waiting[id])})
	return out


## The game's launch item of that library in OGUI's loaded library (no rescan): by its name, then its id.
func _launch_of(lib_id: String, id: String, game: String) -> LibraryLaunchItem:
	var item := library_manager.get_app_by_name(game)
	var launch: LibraryLaunchItem = item.get_launch_item(lib_id) if item else null
	return launch if launch != null and launch.provider_app_id == id else null


func _update_one(lib_id: String, id: String, game: String) -> void:
	var launch := _launch_of(lib_id, id, game)
	var lib := library_manager.get_library_by_id(lib_id)
	if launch == null or lib == null or install_manager.is_queued_or_installing(launch):
		return
	install_manager.update(InstallManager.Request.new(lib, launch))
	activity_changed.emit()
	_refresh()


## `store check --max-age CHECK_AGE` on a worker thread: the lists asked again of the stores when they are
## old, then the page again.
func _check() -> void:
	if _checking or not _signed_in():
		return
	_checking = true
	var task := WorkerThreadPool.add_task(func() -> void:
		OS.execute(store_tool, ["check", "--max-age", str(CHECK_AGE)], [], false))
	while not WorkerThreadPool.is_task_completed(task):
		await get_tree().process_frame
	WorkerThreadPool.wait_for_task_completion(task)
	_checking = false
	_refresh()
	activity_changed.emit()


# -- history -----------------------------------------------------------------------------------------

func _history_file() -> String:
	return history_path if history_path != "" else _state_dir().path_join("downloads-history.json")


func _load_history() -> void:
	var path := _history_file()
	if not FileAccess.file_exists(path):
		return
	var data = JSON.parse_string(FileAccess.get_file_as_string(path))
	if not data is Dictionary:
		return
	_bg_seen = int(data.get("background_seen", 0))
	history.clear()
	for h in data.get("entries", []):
		if h is Dictionary and h.has("name"):
			history.append({"name": str(h["name"]), "what": str(h.get("what", "")), "ok": bool(h.get("ok", true)),
				"at": int(h.get("at", 0))})


func _save_history() -> void:
	var path := _history_file()
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var f := FileAccess.open(path + ".part", FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify({"entries": history, "background_seen": _bg_seen}))
	f.close()
	DirAccess.rename_absolute(path + ".part", path)


## The games a background update run updated (or failed to), once per run.
func _note_background(status: Dictionary) -> void:
	var finished := int(status.get("finished", 0))
	if finished <= _bg_seen or _update_running(status):
		return
	_bg_seen = finished
	for game in status.get("updated", []):
		_add(str(game), "Updated", true, finished)
	for game in status.get("failed", []):
		_add(str(game), "Updated", false, finished)
	_save_history()


## Finished emptied (Clear all): the background runs already noted stay noted, so none comes back.
func clear_history() -> void:
	if history.is_empty():
		return
	history.clear()
	_save_history()
	if is_instance_valid(_focus_group):
		_focus_group.current_focus = null
	_refresh()
	activity_changed.emit()


## X on Finished is Clear all; on Downloading it cancels the focused row (the download, or a paused
## game off the list). OGUI gives X nothing in its menus (only the on-screen keyboard's space).
func _input(event: InputEvent) -> void:
	if not emulator_id in HINTS or not is_visible_in_tree() or not event.is_action(CLEAR_ACTION):
		return
	var osk := get_tree().get_first_node_in_group("osk")
	if osk and osk.is_visible_in_tree():
		return
	get_viewport().set_input_as_handled()
	if not event.is_action_released(CLEAR_ACTION):
		return
	if emulator_id == "done":
		clear_history()
		return
	var node: Node = get_viewport().gui_get_focus_owner()
	while node != null and node != self and not node.has_meta("cancel"):
		node = node.get_parent()
	var cancel = node.get_meta("cancel", null) if node != null and node != self else null
	if cancel is Callable and cancel.is_valid():
		cancel.call()


func _on_focus_changed(_node: Control) -> void:
	if emulator_id == "now" and is_visible_in_tree():
		_show_hint()


## What X does on the focused row ("" when the row does not say): the nearest node with the meta.
func _focused_x() -> String:
	var node: Node = get_viewport().gui_get_focus_owner() if is_inside_tree() else null
	while node != null and node != self and not node.has_meta("x"):
		node = node.get_parent()
	return str(node.get_meta("x", "")) if node != null and node != self else ""


## X's icon in OGUI's bottom bar (its context_bar group, beside Accept and Back) with what X does on the
## page shown: Clear all on Finished, Cancel on Downloading (Delete on a paused Steam or GOG install).
func _show_hint() -> void:
	var on: bool = emulator_id in HINTS and is_visible_in_tree()
	if not on:
		if is_instance_valid(_hint):
			_hint.visible = false
		return
	if not is_instance_valid(_hint):
		var bar := get_tree().get_first_node_in_group("context_bar")
		var row: Node = bar.get_node_or_null("MarginContainer/HBoxContainer/HBoxContainer") if bar else null
		if row == null or input_icon_script == null:
			return
		_hint = HBoxContainer.new()
		_hint.set_script(input_icon_script)
		_hint.name = "RetroForgeClearAll"
		row.add_child(_hint)
		_hint.set("path", CLEAR_ACTION)
	var x := _focused_x() if emulator_id == "now" else ""
	_hint.set("text", x if x != "" else HINTS[emulator_id])
	_hint.visible = true


func _add(item_name: String, what: String, ok: bool, at: int) -> void:
	history.push_front({"name": item_name, "what": what, "ok": ok, "at": at})
	if history.size() > HISTORY:
		history.resize(HISTORY)


func _remember(item_name: String, what: String, ok: bool) -> void:
	_add(item_name, what, ok, int(Time.get_unix_time_from_system()))
	_save_history()
	activity_changed.emit()


func _on_install_completed(req) -> void:
	if not req.success and InstallPause.has(req.item._provider_id, req.item.provider_app_id):
		activity_changed.emit()
		return  # paused, not failed: it shows under Paused
	var what := "Updated" if req.get("_type") == InstallManager.REQUEST_TYPE.UPDATE else "Installed"
	_remember(req.item.name, what, req.success)


func _on_uninstall_completed(req) -> void:
	_remember(req.item.name, "Uninstalled", true)
