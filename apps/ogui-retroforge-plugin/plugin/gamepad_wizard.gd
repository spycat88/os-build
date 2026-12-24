extends VBoxContainer
## The calibration wizard on Settings > Controllers (gamepad_settings.gd), for the sticks and the
## analog triggers of one pad together (docs/gamepad-calibration.md):
##
##   1. Center: let go; the rest is averaged over a moment, its noise suggests the deadzone.
##   2. Range, one part at a time (left stick, right stick, left trigger, right trigger): rotate
##      the stick around its edge (a ring fills as it is covered) or press the trigger all the
##      way; the extremes are recorded. The part's outline turns green and a chime plays once it
##      is done, and letting go of it moves on to the next part (after the last, to the test). A
##      moves on early, but only once the part is done.
##   3. Test: the candidate is written with Preview, and the dots and bars show the pad's output.
##      A saves it, Y retries, B cancels (Revert).
##
## The raw values come from the pad's calibration/raw, read every frame (world readable; no D-Bus
## per sample). The output drawn is gamepad_math's copy of the kernel's mapping: OGUI's focus
## profile turns the sticks into ui_left/ui_right... while it has focus, so Godot's Input never
## sees their axes.
##
## While it runs it is a focus trap: it holds the focus (OGUI's InputManager otherwise finds a new
## one when a stick tilts past half way) and consumes every action that reaches it — the stick's
## ui_* directions, L1/R1/L2/R2, and B before the page's own Back pops the menu. A, B and Y act on
## release, so a press that started or ended the wizard never lands elsewhere. Guide, the quick bar
## and the keyboard are OGUI's InputManager's before this sees them: the main menu opens OVER the
## page (which stays visible), so what cancels the wizard is losing the focus to whatever opened,
## or the page being hidden.
##
## The texts name the buttons as OGUI's prompts do: A and B, X and Y trade letters with `swap_letters`
## (button_layout.gd's letters_swapped()). The actions need nothing: the loaded profile swaps them.
##
## No OGUI types: `client` is gamepad_client.gd or anything with its methods and `replied` signal.

signal finished(saved: bool)

const GamepadMath := preload("gamepad_math.gd")
const SAMPLE_S := 2.0
const SECTORS := 24
## A sector of the ring counts as covered past this share of the current range.
const COVER_RADIUS := 0.6
## A done part counts as let go once its output, through its candidate, is back under this.
const RELEASED := 0.25
const ACCEPT := ["ogui_south", "ui_accept"]
const CANCEL := ["ogui_east", "ui_cancel"]
const RETRY := ["ogui_west"]  # Y; ogui_north is X
const LINE := Color(1, 1, 1, 0.35)
const ACTIVE := Color(1, 1, 1, 0.85)
const DOT := Color(0.35, 0.7, 1.0)
const COVERED := Color(0.4, 0.9, 0.5)
## OGUI's own interface sound (exported with the shell: all_resources), played as each part of
## the range step is done. Missing (a stock Godot in the tests): no sound.
const DONE_SOUND := "res://assets/audio/interface/confirmation_002.ogg"
const STICK_AXES := {"left": ["left_x", "left_y"], "right": ["right_x", "right_y"]}

enum Step { CENTER, SAMPLING, RANGE, WAITING, TEST }

var client
var swap_letters := false  # set before start()
var active := false
var step := Step.CENTER
var device := {}
var _axes: Array = []  # the axes this run calibrates
var _current := {}  # axis -> the range in use when the wizard started
var _candidate := {}  # axis -> the range previewed
var _raw := {}  # axis -> the latest raw value
var _elapsed := 0.0
var _sum := {}
var _count := 0
var _low := {}  # axis -> lowest raw seen (sampling: at rest; range: overall)
var _high := {}
var _rest := {}
var _noise := {}
var _covered := {}  # stick -> PackedByteArray of SECTORS
var _items: Array = []  # the range step's parts in order: "left", "right", "left_trigger", "right_trigger"
var _item := 0  # the part the range step is on
var _chimed := {}  # part -> true once its done sound played this run
var _advanced := {}  # part -> true once letting go of it moved on (once: a failed Preview stays)
var done_sounds := 0  # how many played, for the tests
var _player: AudioStreamPlayer
var _previewed := false
var _waiting_for := ""
var _title: Label
var _text: Label
var _status: Label
var _hint: Label
var _view: Control


func _ready() -> void:
	name = "RetroForgeGamepadWizard"
	visible = false
	focus_mode = Control.FOCUS_ALL
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_title = _label(24)
	_text = _label(18)
	_view = Control.new()
	_view.custom_minimum_size = Vector2(0, 260)
	_view.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_view.draw.connect(_draw_view)
	add_child(_view)
	_status = _label(16)
	_hint = _label(16)
	_player = AudioStreamPlayer.new()
	if ResourceLoader.exists(DONE_SOUND):
		_player.stream = load(DONE_SOUND)
	add_child(_player)
	set_process(false)
	visibility_changed.connect(_on_visibility_changed)
	focus_exited.connect(_on_focus_exited)


func _label(font_size: int) -> Label:
	var label := Label.new()
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", font_size)
	add_child(label)
	return label


## Run for the sticks and triggers of `pad` (a device entry of Status()).
func start(pad: Dictionary) -> void:
	device = pad
	_axes = pad.get("sticks", []) + pad.get("triggers", [])
	_items = []
	for stick in STICK_AXES:
		if STICK_AXES[stick][0] in _axes:
			_items.append(stick)
	for axis in ["left_trigger", "right_trigger"]:
		if axis in _axes:
			_items.append(axis)
	_current = {}
	for axis in _axes:
		_current[axis] = pad.get("current", {}).get(axis, [])
	_previewed = false
	_waiting_for = ""
	if not client.replied.is_connected(_on_replied):
		client.replied.connect(_on_replied)
	active = true
	show()
	_set_step(Step.CENTER)
	set_process(true)
	grab_focus()


func _set_step(next: Step) -> void:
	step = next
	_status.text = ""
	var sticks := _has_sticks()
	var triggers := _has_triggers()
	var what := "the sticks and triggers" if sticks and triggers else ("both sticks" if sticks else "both triggers")
	match step:
		Step.CENTER:
			_title.text = "Calibrate · 1/3 Center"
			_text.text = _keys("Let go of %s, then press {a}." % what)
			_hint.text = _keys("{a} Start · {b} Cancel")
		Step.SAMPLING:
			_text.text = "Keep them still…"
			_hint.text = _keys("{b} Cancel")
			_elapsed = 0.0
			_count = 0
			for axis in _axes:
				_sum[axis] = 0
				_low[axis] = GamepadMath.VALUE_LIMIT
				_high[axis] = -GamepadMath.VALUE_LIMIT
		Step.RANGE:
			_item = 0
			_chimed = {}
			_advanced = {}
			_hint.text = _keys("{a} Next · {b} Cancel")
			for axis in _axes:
				_low[axis] = _rest[axis]
				_high[axis] = _rest[axis]
			for stick in STICK_AXES:
				_covered[stick] = PackedByteArray()
				_covered[stick].resize(SECTORS)
			_range_text()
		Step.TEST:
			_title.text = "Calibrate · 3/3 Test"
			var checks := PackedStringArray()
			if sticks:
				checks.append("Move the sticks: the dots should reach the ring and rest in the middle when you let go.")
			if triggers:
				checks.append("Press the triggers: the bars should fill all the way and empty when you let go.")
			_text.text = " ".join(checks)
			_hint.text = _keys("{a} Save · {y} Retry · {b} Cancel")
	_view.queue_redraw()


## `text` with {a}, {b} and {y} as the letters of the buttons that do the job.
func _keys(text: String) -> String:
	return text.format({"a": "B", "b": "A", "y": "X"} if swap_letters else {"a": "A", "b": "B", "y": "Y"})


func _process(delta: float) -> void:
	var raw := read_raw()
	if raw.is_empty():
		return
	_raw = raw
	match step:
		Step.SAMPLING:
			_sample(delta)
		Step.RANGE:
			_track_range()
			_chime_if_done()
			_advance_if_released()
			if step == Step.RANGE:
				_range_text()
	_view.queue_redraw()


## The pad's raw values now, {axis: raw}; {} when the file is gone (pad unbound).
func read_raw() -> Dictionary:
	var f := FileAccess.open(str(device.get("path", "")).path_join("raw"), FileAccess.READ)
	if f == null:
		return {}
	return GamepadMath.parse_raw(f.get_line(), device.get("axes", []))


func _sample(delta: float) -> void:
	_count += 1
	for axis in _axes:
		_sum[axis] += _raw[axis]
		_low[axis] = mini(_low[axis], _raw[axis])
		_high[axis] = maxi(_high[axis], _raw[axis])
	_elapsed += delta
	if _elapsed < SAMPLE_S:
		return
	for axis in _axes:
		_rest[axis] = roundi(float(_sum[axis]) / _count)
		_noise[axis] = maxi(_rest[axis] - _low[axis], _high[axis] - _rest[axis])
	_set_step(Step.RANGE)


## Only the part the range step is on records: moving another one does nothing.
func _track_range() -> void:
	var item: String = _items[_item]
	for axis in _item_axes(item):
		_low[axis] = mini(_low[axis], _raw[axis])
		_high[axis] = maxi(_high[axis], _raw[axis])
	if item in STICK_AXES:
		var pos := _stick_pos(item, _current)
		if pos.length() >= COVER_RADIUS:
			var sector := int(fposmod(pos.angle(), TAU) / TAU * SECTORS) % SECTORS
			_covered[item][sector] = 1


## The done sound, once per part, the moment it is done.
func _chime_if_done() -> void:
	var item: String = _items[_item]
	if _chimed.has(item) or not item_done(item):
		return
	_chimed[item] = true
	done_sounds += 1
	if _player.stream:
		_player.play()


## A done part let go moves on by itself, once per part: as A would, to the next part or, after
## the last, to the Preview. A Preview that fails leaves it on the range step for A to retry.
func _advance_if_released() -> void:
	var item: String = _items[_item]
	if _advanced.has(item) or not item_done(item) or not item_released(item):
		return
	_advanced[item] = true
	accept()


## Whether a part is back at rest: its output through its candidate inside RELEASED.
func item_released(item: String) -> bool:
	for axis in _item_axes(item):
		var r := _axis_candidate(axis)
		if r.is_empty() or not _raw.has(axis):
			return false
		var out := GamepadMath.map_trigger(r, _raw[axis]) if GamepadMath.is_trigger(axis) else absf(GamepadMath.map_stick(r, _raw[axis]))
		if out > RELEASED:
			return false
	return true


static func _item_axes(item: String) -> Array:
	return STICK_AXES[item] if item in STICK_AXES else [item]


static func _item_name(item: String) -> String:
	return "%s stick" % item.capitalize() if item in STICK_AXES else item.capitalize()


## Whether a part of the range step is done: a stick's ring fully covered and both of its axes
## moved far enough, a trigger pressed far enough.
func item_done(item: String) -> bool:
	for axis in _item_axes(item):
		if not _low.has(axis) or _axis_candidate(axis).is_empty():
			return false
	if item in STICK_AXES:
		return _covered.get(item, PackedByteArray()).count(1) == SECTORS
	return true


## The range step's title and instruction for the part it is on.
func _range_text() -> void:
	var item: String = _items[_item]
	var name_ := _item_name(item)
	var title := "Calibrate · 2/3 %s (%d/%d)" % [name_, _item + 1, _items.size()]
	var text: String
	if item_done(item):
		text = "%s done. Let go for the %s." % [name_, _item_name(_items[_item + 1]).to_lower() if _item + 1 < _items.size() else "test"]
	elif item in STICK_AXES:
		text = "Rotate the %s slowly around its edge until the ring is full, then let go." % name_.to_lower()
	else:
		text = "Press the %s all the way, then let go." % name_.to_lower()
	text = _keys(text)
	if _title.text != title:
		_title.text = title
	if _text.text != text:
		_text.text = text


func _axis_candidate(axis: String) -> Array:
	var cur: Array = _current[axis]
	if GamepadMath.is_trigger(axis):
		var extreme: int = _high[axis] if cur[1] > cur[0] else _low[axis]
		return GamepadMath.trigger_candidate(_rest[axis], _noise[axis], extreme, cur)
	return GamepadMath.stick_candidate(_rest[axis], _noise[axis], _low[axis], _high[axis], cur)


## The candidate for each axis of this run; {} and the reason in the status line when an axis
## was not moved far enough.
func build_candidate() -> Dictionary:
	var out := {}
	var short := PackedStringArray()
	for axis in _axes:
		var r := _axis_candidate(axis)
		if r.is_empty():
			short.append(axis.replace("_", " "))
		out[axis] = r
	if not short.is_empty():
		_status.text = _keys("Not far enough: %s. Keep going, then press {a}." % ", ".join(short))
		return {}
	return out


func _input(event: InputEvent) -> void:
	if not active:
		return
	if not (event is InputEventAction or event is InputEventKey or event is InputEventJoypadButton \
			or event is InputEventJoypadMotion):
		return
	get_viewport().set_input_as_handled()
	if _released(event, CANCEL):
		cancel()
	elif _released(event, ACCEPT):
		accept()
	elif _released(event, RETRY):
		retry()


static func _released(event: InputEvent, actions: Array) -> bool:
	for action in actions:
		if InputMap.has_action(action) and event.is_action_released(action) \
				or event is InputEventAction and event.action == action and not event.pressed:
			return true
	return false


## A: the current step's action.
func accept() -> void:
	match step:
		Step.CENTER:
			_set_step(Step.SAMPLING)
		Step.RANGE:
			var item: String = _items[_item]
			if not item_done(item):
				_status.text = "Not far enough yet: keep going with the %s." % _item_name(item).to_lower()
				return
			_status.text = ""
			if _item + 1 < _items.size():
				_item += 1
				_range_text()
				_view.queue_redraw()
				return
			var candidate := build_candidate()
			if candidate.is_empty():
				return
			_candidate = candidate
			_wait("Preview", "Writing…")
			client.preview({"device": device.get("id", ""), "axes": candidate})
		Step.TEST:
			_wait("Save", "Saving…")
			client.save({"device": device.get("id", ""), "axes": _candidate})


## Y on the test step: back to the start, the previewed candidate dropped.
func retry() -> void:
	if step != Step.TEST:
		return
	_revert()
	_set_step(Step.CENTER)


## B, or the page hidden: drop what was previewed and leave.
func cancel() -> void:
	if not active:
		return
	_revert()
	_finish(false)


## A Preview still in flight lands before this Revert: the client runs calls in order.
func _revert() -> void:
	if _previewed or _waiting_for == "Preview":
		_previewed = false
		client.revert()


func _wait(method: String, text: String) -> void:
	_waiting_for = method
	step = Step.WAITING
	_status.text = text
	_hint.text = _keys("{b} Cancel")


func _on_replied(method: String, result: Dictionary) -> void:
	if not active or method != _waiting_for:
		return
	_waiting_for = ""
	if method == "Preview":
		if result.has("error"):
			_resume(Step.RANGE, "Could not write it: %s" % result["error"])
			return
		_previewed = true
		_set_step(Step.TEST)
	elif method == "Save":
		if result.has("error"):
			_resume(Step.TEST, "Could not save it: %s" % result["error"])
			return
		_previewed = false
		_finish(true)


## Back to `to` after a failed call, keeping what was recorded (no new sweep needed).
func _resume(to: Step, reason: String) -> void:
	step = to
	_status.text = reason
	_hint.text = _keys("{a} Save · {y} Retry · {b} Cancel" if to == Step.TEST else "{a} Next · {b} Cancel")


func _finish(saved: bool) -> void:
	active = false
	set_process(false)
	_waiting_for = ""
	hide()
	finished.emit(saved)


func _on_visibility_changed() -> void:
	if active and not is_visible_in_tree():
		cancel()


## Guide's main menu, the quick bar, the keyboard or a tap elsewhere took the focus.
func _on_focus_exited() -> void:
	if active:
		cancel()


## A stick's position from raw, through `ranges` (axis -> range), -1..1 per axis; y down.
func _stick_pos(stick: String, ranges: Dictionary) -> Vector2:
	var pair: Array = STICK_AXES[stick]
	if not (_raw.has(pair[0]) and ranges.has(pair[0]) and ranges.has(pair[1])):
		return Vector2.ZERO
	return Vector2(GamepadMath.map_stick(ranges[pair[0]], _raw[pair[0]]),
		GamepadMath.map_stick(ranges[pair[1]], _raw[pair[1]]))


func _ranges_drawn() -> Dictionary:
	return _candidate if step == Step.TEST else _current


func _has_sticks() -> bool:
	return _axes.any(func(axis): return not GamepadMath.is_trigger(axis))


func _has_triggers() -> bool:
	return _axes.any(func(axis): return GamepadMath.is_trigger(axis))


## Left to right as they sit on the pad: left trigger, left stick, right stick, right trigger.
func _draw_view() -> void:
	var items := []
	for side in ["left", "right"]:
		var parts := []
		if STICK_AXES[side][0] in _axes:
			parts.append(side)
		if "%s_trigger" % side in _axes:
			parts.append("%s_trigger" % side)
		if side == "left":
			parts.reverse()
		items.append_array(parts)
	if items.is_empty():
		return
	# A trigger bar takes half the width of a stick ring.
	var units := 0.0
	for item in items:
		units += 0.5 if item.ends_with("_trigger") else 1.0
	var unit := _view.size.x / units
	var x := 0.0
	for item in items:
		var w := unit * (0.5 if item.ends_with("_trigger") else 1.0)
		if item.ends_with("_trigger"):
			_draw_trigger(item, x, w)
		else:
			_draw_stick(item, x, w)
		x += w


## The outline: green once the part is done on the range step, bright for the part it is on.
func _outline(item: String) -> Array:
	if step != Step.RANGE:
		return [LINE, 2.0]
	if item_done(item):
		return [COVERED, 4.0]
	return [ACTIVE, 3.0] if _items[_item] == item else [LINE, 2.0]


func _draw_stick(stick: String, x: float, cell: float) -> void:
	var radius := minf(cell, _view.size.y) * 0.4
	var centre := Vector2(x + cell / 2, _view.size.y / 2)
	var outline := _outline(stick)
	_view.draw_arc(centre, radius, 0, TAU, 64, outline[0], outline[1])
	if step == Step.RANGE:
		var covered: PackedByteArray = _covered.get(stick, PackedByteArray())
		for s in covered.size():
			if covered[s]:
				_view.draw_arc(centre, radius, TAU * s / SECTORS, TAU * (s + 1) / SECTORS, 4, COVERED, 6.0)
	var pos := _stick_pos(stick, _ranges_drawn()).limit_length(1.0)
	_view.draw_circle(centre + pos * radius, 10.0, DOT)


func _draw_trigger(axis: String, x: float, cell: float) -> void:
	var height := _view.size.y * 0.8
	var width := minf(cell * 0.4, 60.0)
	var ranges := _ranges_drawn()
	var rect := Rect2(x + cell / 2 - width / 2, (_view.size.y - height) / 2, width, height)
	var outline := _outline(axis)
	_view.draw_rect(rect, outline[0], false, outline[1])
	if not (_raw.has(axis) and ranges.has(axis)):
		return
	var fill := GamepadMath.map_trigger(ranges[axis], _raw[axis]) * height
	_view.draw_rect(Rect2(rect.position.x, rect.end.y - fill, width, fill), DOT)
