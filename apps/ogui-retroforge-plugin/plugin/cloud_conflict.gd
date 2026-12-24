extends RefCounted
## Asks which saves to keep when a Steam game's saves changed here and in Steam Cloud since the last
## sync (user, 2026-12-09: ask before launch, as Steam does). retroforge-steam-direct finds the
## conflict before the game starts, writes $XDG_RUNTIME_DIR/retroforge/cloud-conflict.json
## ({token, pid, appid, name, local, remote, files}: pid the steam-direct that waits, each side's newest
## time, Unix s) and waits for cloud-conflict.answer ({token, side: "local" | "remote"}). The other copy
## is kept in ~/.local/share/retroforge/save-backups/steam-<appid>/. Unanswered, the launch goes on
## after a few minutes on this device's saves, nothing synced.
##
## The question comes during the launch, over OGUI's loading screen, and OGUI is in its in-game state
## from the moment it launches: the game's gamepad profile is loaded (OGUI 0017) and OGUI's window has
## no gamescope input focus, so the controller never reached the dialog (MANGMI Pocket Max, 2026-12-20,
## Megabonk). Over a game the question is a popup, as the power menu is: asking_state on OGUI's popup
## state machine puts OGUI in its popup state (its focus profile on the gamepads, the input focus on
## its window) until the question is answered, and then the game's profile is back. A popup pushed over
## it (the main menu) goes back to it; the popups cleared under it (a menu's Resume), it is pushed again
## at the next look.
##
## A question nobody waits for any more is closed: steam-direct's wait ran out, a newer launch asks
## instead, or the launch was ended (Exit game kills steam-direct, which leaves its question behind).
## Left open, it kept the controller away from the game that started anyway.

const Xdg := preload("xdg.gd")

const POLL := 1.0  # s between looks for a question, and at the open one

## The popup the question is while a game launches. Pause game in menus lets the launch run under it
## (pause_on_menu.gd): frozen, steam-direct's wait ran out under it and the answer was never read.
static var asking_state := _new_asking_state()

var notification_manager := load("res://core/global/notification_manager.tres") as NotificationManager
var global_state_machine := load("res://assets/state/state_machines/global_state_machine.tres") as StateMachine
var popup_state_machine := load("res://assets/state/state_machines/popup_state_machine.tres") as StateMachine
var in_game_state := load("res://assets/state/states/in_game.tres") as State
var logger := Log.get_logger("RetroForgeCloud", Log.LEVEL.INFO)
var _tree: SceneTree
var _req := {}  # the question open now, {} with none open
var _seen := ""  # the last token handled (asked, or no dialog to ask with)
var _dialog: Dialog
var _cancel_was_visible := true


static func _new_asking_state() -> State:
	var state := State.new()
	state.name = "retroforge_cloud_conflict"
	return state


func setup(tree: SceneTree) -> RefCounted:
	_tree = tree
	# OGUI's popup machine takes only the popups it lists (an assert for any other)
	if not asking_state in popup_state_machine.allowed_states:
		popup_state_machine.allowed_states.append(asking_state)
	_look.call_deferred()
	return self


static func ask_dir() -> String:
	return Xdg.runtime_dir().path_join("retroforge")


func _look() -> void:
	while is_instance_valid(_tree.root):
		await _tree.create_timer(POLL).timeout
		var path := ask_dir().path_join("cloud-conflict.json")
		var req = JSON.parse_string(FileAccess.get_file_as_string(path)) if FileAccess.file_exists(path) else null
		if not req is Dictionary:
			req = {}
		if not _req.is_empty():
			if waits(_req, req):
				_hold_input()
			else:
				_withdraw()
			continue
		if str(req.get("token", "")) not in ["", _seen] and waits(req, req):
			_ask(req)


## Whether the question `asked` is still waited for: `now` (the request file as it is now) is the same
## question, and the steam-direct that asked still runs (a request without a pid: as long as it is there).
static func waits(asked: Dictionary, now: Dictionary) -> bool:
	if str(asked.get("token", "")) == "" or str(now.get("token", "")) != str(asked.get("token", "")):
		return false
	var pid := int(asked.get("pid", 0))
	return pid <= 0 or DirAccess.dir_exists_absolute("/proc/%d" % pid)


## "2026-12-09 07:21" in this device's time zone, or "unknown" for 0.
static func when(unix: int) -> String:
	if unix <= 0:
		return "unknown"
	var bias := int(Time.get_time_zone_from_system().get("bias", 0))
	return Time.get_datetime_string_from_unix_time(unix + bias * 60, true).left(16)


static func question(req: Dictionary) -> String:
	var here := int(req.get("local", 0))
	var cloud := int(req.get("remote", 0))
	return "%s: your saves changed on this device and in Steam Cloud.\n\nThis device: %s%s\nSteam Cloud: %s%s\n\nThe other copy is kept as a backup." % [
		str(req.get("name", "This game")), when(here), " (newer)" if here > cloud else "",
		when(cloud), " (newer)" if cloud > here else ""]


func _ask(req: Dictionary) -> void:
	_seen = str(req["token"])
	var dialog := _tree.get_first_node_in_group("dialog") as Dialog
	if not dialog:
		logger.warn("no OGUI dialog to ask about %s's Cloud conflict; the launch goes on after its wait" % req.get("name", ""))
		return
	logger.info("%s: Cloud conflict, asking" % req.get("name", ""))
	_req = req
	_dialog = dialog
	_cancel_was_visible = dialog.cancel_visible
	dialog.cancel_visible = true
	# Over a launching game: the controller comes to OGUI for the question
	if global_state_machine.has_state(in_game_state):
		popup_state_machine.push_state(asking_state)
	dialog.choice_selected.connect(_on_choice, CONNECT_ONE_SHOT)
	dialog.open(null, question(req), "Use Steam Cloud", "Use this device")


## Back on top when the popups were cleared under the open question (a menu's Resume): the game
## would have the controller again, with the question still up and the launch waiting on it.
func _hold_input() -> void:
	if global_state_machine.current_state() == in_game_state:
		popup_state_machine.push_state(asking_state)


func _on_choice(cloud: bool) -> void:
	var req := _req
	_close()
	var answer := ask_dir().path_join("cloud-conflict.answer")
	var f := FileAccess.open(answer + ".tmp", FileAccess.WRITE)
	if f == null:
		logger.warn("could not answer the Cloud conflict: %s" % error_string(FileAccess.get_open_error()))
		return
	f.store_string(JSON.stringify({"token": str(req["token"]), "side": "remote" if cloud else "local"}))
	f.close()
	DirAccess.rename_absolute(answer + ".tmp", answer)
	logger.info("%s: keeping %s's saves" % [req.get("name", ""), "Steam Cloud" if cloud else "this device"])
	notification_manager.show(Notification.new("%s: keeping %s saves; the other copy is backed up" % [
		str(req.get("name", "")), "Steam Cloud's" if cloud else "this device's"]))


## The launch no longer waits for an answer: the question goes, unanswered.
func _withdraw() -> void:
	logger.info("%s: the launch no longer waits for an answer, question closed" % _req.get("name", ""))
	if is_instance_valid(_dialog):
		if _dialog.choice_selected.is_connected(_on_choice):
			_dialog.choice_selected.disconnect(_on_choice)
		_dialog.closed.emit()  # the Dialog's own fade out, as a choice does
	_close()


## The open question is over: the popup goes (OGUI hands the game its profile back once the in-game
## state is current again) and the dialog gets its Cancel back as it was, once it has faded out.
func _close() -> void:
	var dialog := _dialog
	var cancel_was_visible := _cancel_was_visible
	_req = {}
	_dialog = null
	popup_state_machine.remove_state(asking_state)
	if not is_instance_valid(dialog):
		return
	if dialog.visible:
		await dialog.visibility_changed
	dialog.cancel_visible = cancel_was_visible
