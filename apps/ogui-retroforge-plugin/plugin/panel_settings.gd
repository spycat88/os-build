extends RefCounted
## Settings > Display, at the end of the Screen section: the panel's refresh rate and, on a panel
## with frame_len_* knobs, its calibration (docs/panel-calibration.md), through retroforge-paneld
## (panel_client.gd). Moved here from Quick bar > Hardware on 2026-12-01.
##
##   Refresh rate        the measured rate, "118.35 Hz · nominal 120 (-1.65)", read-only; on a
##                       panel with several rates it is the description of screen_controls.gd's list
##   Panel calibration   which rates are calibrated, and what the last run did      [Calibrate]
##
## Calibrate trims every rate the panel has a knob for and gamescope offers: the one running first,
## then the others highest first, each switched to through screen_controls.gd without storing it.
## After a switch paneld's measured Status is asked until the panel scans the new rate (a slow board
## or panel may take longer than gamescope's answer), up to SWITCH_WAIT_S, and only then Calibrate:
## a measurement of the old rate would trim the wrong knob. Then the screen goes back to the
## rate it ran at. A toast names each rate as its run starts, and the outcome at the end.
##
## The status is asked while the page shows, every REFRESH_SECS (each measured status waits
## ~0.5 s of vblanks in paneld, on panel_client's worker thread). Until the first answer the rows
## show the last one (STATUS_KEY), so nothing pops in after the page is up. The rows are added
## before Effects' heading right after display_settings.gd's rows, before settings_layout.gd puts
## the Screensaver section there: that leaves them last in Screen.

const PanelClient := preload("panel_client.gd")
const SECTION := "retroforge"
const STATUS_KEY := "panel_status"
const REFRESH_SECS := 5.0
const HINT := "Trims every refresh rate the screen offers, then returns to this one; stored for this unit."
## After a switch: how long the panel may take to scan the new rate, and the pause between two
## measured Status calls while it does not (each measures ~0.5 s of vblanks).
const SWITCH_WAIT_S := 10.0
const SWITCH_POLL_S := 0.25

var text_scene := load("res://core/ui/components/text.tscn") as PackedScene
var setting_scene := load("res://core/ui/components/card_button_setting.tscn") as PackedScene
var settings := load("res://core/global/settings_manager.tres") as SettingsManager
var notification_manager := load("res://core/global/notification_manager.tres")
var tree: SceneTree
var panel := PanelClient.new()
var screens: RefCounted  # screen_controls.gd, or null
var _page: Control
var _rate_row: Control  # OGUI SelectableText
var _calibrate_row: Control  # OGUI CardButtonSetting
var _timer: Timer
var _measured := 0.0  # Hz, 0 without a measurement
var _calibrating := false
var _knob_rates: Array = []  # the last status's "rates": those with a frame_len knob
var _queue: Array = []  # the rates still to calibrate, the one running first; 0 = unswitched
var _total := 0  # rates in this run
var _original := 0  # the rate the screen ran at when Calibrate was pressed, 0 if unknown
var _results: Array = []  # each rate's Calibrate() reply
var _want_calibrate := false  # the next rate is ready for Calibrate(), the client was busy
var _switched_to := 0  # the rate just switched to, until paneld measures the panel scanning it
var _switch_deadline := 0.0  # Time.get_ticks_msec() / 1000.0 by which it must
var _saved := ""  # "120 Hz: calibrated · 60 Hz: factory"
var _message := HINT  # the line under it: the hint, the run in progress, or its result


func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	return self


## The two rows, before Effects' heading. False when Settings > Display is not the expected page.
func attach() -> bool:
	_page = tree.root.find_child("DisplaySettings", true, false) as Control
	var box: Node = _page.get_node_or_null("MarginContainer/VBoxContainer") if _page else null
	var effects: Node = box.get_node_or_null("OverlayLabel") if box else null
	if not effects:
		return false
	_rate_row = text_scene.instantiate()
	_rate_row.name = "RetroForgeRefreshRate"
	# Read-only: OGUI's SelectableText takes the focus by default. Before the tree, so the page's
	# FocusGroup never links it.
	_rate_row.focus_mode = Control.FOCUS_NONE
	_add(box, _rate_row, effects)
	_rate_row.title = "Refresh rate"
	_rate_row.description = ""
	_calibrate_row = setting_scene.instantiate()
	_calibrate_row.name = "RetroForgePanelCalibration"
	# text and separator_visible are read only in _ready: set before the row enters the tree.
	_calibrate_row.text = "Panel calibration"
	_calibrate_row.separator_visible = false  # no line under a row, as the rest of Display
	_add(box, _calibrate_row, effects)
	_calibrate_row.button_text = "Calibrate"
	_calibrate_row.pressed.connect(_on_calibrate)
	if screens:
		screens.rates_changed.connect(_on_rates_changed)
	panel.status_received.connect(_on_status)
	panel.calibrated.connect(_on_calibrated)
	var last = settings.get_value(SECTION, STATUS_KEY, {})
	_apply(last if last is Dictionary else {})
	_timer = Timer.new()
	_timer.wait_time = REFRESH_SECS
	_timer.timeout.connect(_request)
	_page.add_child(_timer)
	_page.visibility_changed.connect(_on_page_visibility)
	return true


func _add(box: Node, node: Node, before: Node) -> void:
	# In the tree FIRST: a component's @onready children only exist once it is ready.
	box.add_child(node)
	box.move_child(node, before.get_index())


func detach() -> void:
	if is_instance_valid(_page) and _page.visibility_changed.is_connected(_on_page_visibility):
		_page.visibility_changed.disconnect(_on_page_visibility)
	if screens and screens.rates_changed.is_connected(_on_rates_changed):
		screens.rates_changed.disconnect(_on_rates_changed)
	for node in [_rate_row, _calibrate_row, _timer]:
		if is_instance_valid(node):
			node.queue_free()


func _on_page_visibility() -> void:
	if _page.is_visible_in_tree():
		_request()
		_timer.start()
	else:
		_timer.stop()


## Ask paneld for the measured status; never during a calibration.
func _request() -> void:
	if not _calibrating:
		panel.request_status(true)


func _on_status(status: Dictionary) -> void:
	if _calibrating:
		if _switched_to:
			_on_switch_status(status)
		# Calibrate was pressed while this status was in flight: the client is free now.
		elif _want_calibrate and panel.request_calibrate():
			_want_calibrate = false
		return
	# No paneld (an older image) or a refused poll: keep what the rows show, hidden or not.
	if status.has("error"):
		return
	_apply(status)
	if settings.get_value(SECTION, STATUS_KEY, {}) != status:
		settings.set_value(SECTION, STATUS_KEY, status)


## The rows from a status; both hidden before the first one.
func _apply(status: Dictionary) -> void:
	_rate_row.text = PanelClient.format_rate(status) if not status.is_empty() else ""
	_measured = float(status["measuredHz"]) if status.get("measuredHz") != null else 0.0
	_show_rate()
	_saved = PanelClient.format_saved(status)
	_knob_rates = []
	for rate in status.get("rates", []):
		_knob_rates.append(int(rate))
	_calibrate_row.visible = _saved != ""
	_describe()


func _on_rates_changed() -> void:
	_show_rate()
	if _page.is_visible_in_tree():
		_request()


## The measured rate, under the list of rates where there is one, else on its own row. The last
## measurement may be of the rate before: panels run within 2% of their nominal rates.
func _show_rate() -> void:
	var list: Control = screens.main_rate_row() if screens else null
	_rate_row.visible = _rate_row.text != "" and list == null
	if not list:
		return
	var picked := float(screens.rates["main"]["current"])
	if _measured == 0.0:
		list.description = _rate_row.text  # nothing yet, or why it could not be measured
	elif absf(_measured - picked) < 0.05 * picked:
		list.description = "Measured: " + _rate_row.text
	else:
		list.description = "Measuring…"


func _describe() -> void:
	_calibrate_row.description = "%s\n%s" % [_saved, _message] if _saved != "" else _message


func _on_calibrate() -> void:
	if _calibrating:
		return
	_calibrating = true
	var main: Dictionary = screens.rates.get("main", {}) if screens else {}
	_original = int(main.get("current", 0))
	_queue = PanelClient.calibration_order(_knob_rates, main.get("rates", []), _original)
	_total = _queue.size()
	_results.clear()
	_calibrate_row.disabled = true
	_calibrate_row.button_text = "Calibrating…"
	_next_rate()


## Switch to the queue's first rate if the screen is not on it, let it settle, then calibrate it.
func _next_rate() -> void:
	if _queue.is_empty():
		_finish()
		return
	var rate: int = _queue[0]
	var step := _total - _queue.size() + 1
	var hz: String = "%d Hz" % rate if rate else "the current rate"
	_message = "Calibrating %s (%d of %d): up to a minute each. Keep the screen on." % [hz, step, _total]
	_describe()
	_toast("Calibrating the display at %s (%d of %d)…" % [hz, step, _total])
	if rate == 0 or rate == _current():
		_start_calibrate()
		return
	if not screens.pick("main", rate, false):
		_queue.pop_front()
		_results.append({"error": "the screen would not switch to %d Hz" % rate})
		_next_rate()
		return
	_switched_to = rate
	_switch_deadline = Time.get_ticks_msec() / 1000.0 + SWITCH_WAIT_S
	panel.request_status(true)  # false while a status is in flight: its answer lands in _on_status


## A measured status after a switch: Calibrate once the panel scans the new rate, else ask again
## until SWITCH_WAIT_S has passed.
func _on_switch_status(status: Dictionary) -> void:
	var rate := _switched_to
	if status.get("nominalHz") != null and int(status["nominalHz"]) == rate:
		_switched_to = 0
		_start_calibrate()
	elif Time.get_ticks_msec() / 1000.0 < _switch_deadline:
		tree.create_timer(SWITCH_POLL_S).timeout.connect(func() -> void: panel.request_status(true))
	else:
		_switched_to = 0
		_queue.pop_front()
		var seen: String = PanelClient.format_rate(status)
		_results.append({"error": "the panel did not reach %d Hz within %d s (%s)" % [rate, int(SWITCH_WAIT_S), seen if seen != "" else "not measured"]})
		_next_rate()


func _start_calibrate() -> void:
	_want_calibrate = not panel.request_calibrate()  # a status in flight: _on_status starts it


func _current() -> int:
	return int(screens.rates.get("main", {}).get("current", 0)) if screens else 0


func _on_calibrated(result: Dictionary) -> void:
	_queue.pop_front()
	_results.append(result)
	_next_rate()


## Back to the rate the screen ran at, then the outcome under the button and in a toast.
func _finish() -> void:
	if _original and screens and _current() != _original and not screens.pick("main", _original, false):
		_results.append({"error": "the screen would not switch back to %d Hz" % _original})
	_calibrating = false
	_calibrate_row.disabled = false
	_calibrate_row.button_text = "Calibrate"
	_message = PanelClient.format_results(_results)
	_describe()
	_toast(PanelClient.toast_text(_results))
	_request()


func _toast(text: String) -> void:
	notification_manager.show(Notification.new(text))
