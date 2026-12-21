extends RefCounted
## Apps > RGSX > "Start the web interface at boot": on, retroforge-rgsx-web.service runs RGSX's web
## server (rgsx_web.py, port 5000 on the LAN) from the session start, so downloads can be browsed and
## queued from a phone or PC without opening RGSX; off, it runs only while RGSX is open (RGSX starts
## its own copy beside its UI). The choice is kept in OGUI's settings (default off) and the unit is
## started again at each session start while it is on, as tailscale_settings.gd does for tailscaled.
## polkit 50-retroforge-rgsx-web.rules allows exactly start and stop. The unit's ConditionPathExists
## makes a start without RGSX installed a clean no-op.

const ID := "rgsx"  # the catalog entry whose Apps page shows the switch (apps_page.gd)
const UNIT := "retroforge-rgsx-web.service"
const SECTION := "retroforge"
const KEY := "rgsx_web_at_boot"

var settings := load("res://core/global/settings_manager.tres") as SettingsManager
var notification_manager := load("res://core/global/notification_manager.tres")
var logger := Log.get_logger("RetroForgeRGSXWeb", Log.LEVEL.INFO)

## Test seams.
var systemctl := "systemctl"
var unit_path := "/usr/lib/systemd/system/" + UNIT


## Starts the server when the player left it on. Not awaited: the session does not wait for it.
func setup() -> RefCounted:
	if available() and enabled():
		_start_at_session_start()
	return self


func available() -> bool:
	return FileAccess.file_exists(unit_path)


func enabled() -> bool:
	return settings.get_value(SECTION, KEY, false) as bool


func _start_at_session_start() -> void:
	if not await _systemctl("start"):
		notification_manager.show(Notification.new("Could not start the RGSX web interface"))


## `systemctl start|stop retroforge-rgsx-web.service`, off the main thread. True when it worked.
func _systemctl(verb: String) -> bool:
	var cmd := Command.create(systemctl, [verb, UNIT])
	var code := -1
	if cmd.execute() == OK:
		code = await cmd.finished as int
	if code != 0:
		logger.warn("systemctl %s %s exited %d: %s" % [verb, UNIT, code, cmd.stderr.strip_edges()])
	return code == 0


## The switch for RGSX's Apps page (apps_page.gd), already set to the saved choice; null when the
## image has no unit.
func make_toggle(toggle_scene: PackedScene) -> Control:
	if not available():
		return null
	var toggle = toggle_scene.instantiate()
	toggle.name = "RetroForgeRGSXWeb"
	toggle.text = "Start the web interface at boot"
	toggle.description = "Runs RGSX's web interface from startup, so you can browse and download from a phone or computer at http://<this device's address>:5000 without opening RGSX. Anyone on your network can reach it while it is on."
	toggle.separator_visible = false  # read in _ready, so before add_child
	toggle.button_pressed = enabled()  # the setter does not emit toggled
	toggle.toggled.connect(_on_toggled.bind(toggle))
	return toggle


## The Toggle only emits on the player's input. It takes effect now too: on starts the server, off
## stops it. A failed start or stop puts the choice and the toggle back.
func _on_toggled(on: bool, toggle: Control) -> void:
	settings.set_value(SECTION, KEY, on)
	if await _systemctl("start" if on else "stop"):
		logger.info("RGSX web interface at boot: " + ("on" if on else "off"))
		return
	settings.set_value(SECTION, KEY, not on)
	notification_manager.show(Notification.new("Could not turn the RGSX web interface " + ("on" if on else "off")))
	if is_instance_valid(toggle):
		toggle.button_pressed = not on
