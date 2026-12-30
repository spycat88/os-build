extends RefCounted
## Update notifications for installed apps (docs/ota.md "App update feed"), the same way the OS
## update check posts one (retroforge_os.gd): 4 min after the shell starts, then every 6 h, never
## while a game runs, it runs `retroforge-emu updates` and posts ONE notification for the apps with a
## version not announced since the shell started. It never installs anything: the player updates from
## Apps.
##
## The check costs one request to the OTA server (the nightly apps.json), never GitHub's 60 an hour.
## What was announced is kept in memory only, as retroforge_os.gd keeps its OS update toast: an update
## still waiting is announced once more after each reboot (or shell restart), and a newer version
## of an app is announced at the next check.

const AppUpdatesText := preload("app_updates_text.gd")
const EMU_TOOL := "/usr/bin/retroforge-emu"
const FIRST_CHECK_DELAY := 240.0  # s after start: a minute after the OS check, so the two toasts do not stack
const CHECK_INTERVAL := 6 * 3600.0
const IN_GAME_RETRY := 600.0  # s: a check skipped for a running game is tried again this soon
const CHECK_TIMEOUT := 90.0  # s: the feed fetch retries for at most ~60 s

var notification_manager := load("res://core/global/notification_manager.tres") as NotificationManager
var logger := Log.get_logger("RetroForgeAppUpdates", Log.LEVEL.INFO)
## Test seams.
var emu_tool := EMU_TOOL
var first_check_delay := FIRST_CHECK_DELAY
var in_game := _game_running
var _timer: Timer
var _checking := false
var _announced := {}  # app id -> the version this shell last announced


func setup(tree: SceneTree) -> RefCounted:
	if not FileAccess.file_exists(emu_tool):
		return self
	_timer = Timer.new()
	_timer.name = "RetroForgeAppUpdateTimer"
	_timer.one_shot = true
	_timer.timeout.connect(_on_timer)
	tree.root.add_child.call_deferred(_timer)
	_timer.ready.connect(func(): _timer.start(first_check_delay), CONNECT_ONE_SHOT)
	return self


func detach() -> void:
	if is_instance_valid(_timer):
		_timer.queue_free()
	_timer = null


func _on_timer() -> void:
	if _checking or in_game.call():
		_timer.start(IN_GAME_RETRY)
		return
	_timer.start(CHECK_INTERVAL)
	_checking = true
	var fresh := AppUpdatesText.fresh(await _updates(), _announced)
	_checking = false
	for id in fresh.keys():
		_announced[id] = fresh[id]["latest"]
	var text := AppUpdatesText.text_for(fresh)
	if text != "":
		notification_manager.show(Notification.new(text))


## `retroforge-emu updates`, parsed; {} when it fails.
func _updates() -> Dictionary:
	var cmd := Command.create(emu_tool, ["updates"])
	cmd.timeout = CHECK_TIMEOUT
	if cmd.execute() != OK or (await cmd.finished) != 0:
		logger.warn("retroforge-emu updates failed: %s" % cmd.stderr)
		return {}
	var parsed = JSON.parse_string(cmd.stdout)
	return parsed if parsed is Dictionary else {}


func _game_running() -> bool:
	var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
	return launch_manager.get_current_app() != null
