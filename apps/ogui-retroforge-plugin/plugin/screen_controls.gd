extends RefCounted
## Brightness and refresh rate, per screen on a dual-screen board (asked for 2026-12-22):
##
##   Quick bar > Quick Settings    OGUI's Brightness slider sets every backlight at once. On a
##                                 dual-screen board it becomes the top screen's, with one for the
##                                 bottom screen under it. Then a Refresh rate list per screen.
##   Settings > Display > Screen   the Refresh rate lists again.
##
## A screen with a single rate gets no list. The rates come from gamescope (`gamescopectl
## refresh_rates`, its patch 0068), which has them from the panel drivers. A rate picked goes to
## gamescope at once and to display.conf, which retroforge-session starts gamescope with. The levels
## are the backlights' own: systemd-backlight keeps each over a reboot, and OGUI 0117 wakes each
## screen from a dim to its own.
##
## The bottom panel is off while no window is on it. The kernel keeps a level written meanwhile, and
## gamescope a rate, for when it comes on.

const DisplayConf := preload("display_conf.gd")
## gamescope's name for a screen -> its ConVar, its display.conf key and the row's name.
const SCREENS := {
	"main": ["refresh_rate", "REFRESH_RATE", "RetroForgeMainRate"],
	"secondary": ["refresh_rate_secondary", "SECONDARY_REFRESH_RATE", "RetroForgeSecondaryRate"],
}

## The lists were filled, or a rate was picked.
signal rates_changed

var display := load("res://core/global/display_manager.tres") as DisplayManager
var dropdown_scene := load("res://core/ui/components/dropdown.tscn") as PackedScene
var slider_scene := load("res://core/ui/components/slider.tscn") as PackedScene
var logger := Log.get_logger("RetroForgeScreens", Log.LEVEL.INFO)
var tree: SceneTree
var gamescope_tool := "gamescopectl"  # a seam for tests
var rates := {}  # screen -> {"rates": Array[int], "current": int}
var _lists := {"main": [], "secondary": []}  # screen -> its OGUI Dropdowns
var _task := -1
var _nodes: Array[Node] = []
var _undo: Array[Callable] = []


func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	return self


static func is_dual() -> bool:
	return OS.get_environment("RETROFORGE_SECONDARY_CONNECTOR") != ""


## "Refresh rate", or on a dual-screen board "Top screen refresh rate", which is too wide for the
## quick bar (its card would cut every row at both edges): "Top refresh rate" there.
static func title(screen: String, what: String, quick: bool) -> String:
	if not is_dual():
		return what
	return ("Top " if screen == "main" else "Bottom ") + ("" if quick else "screen ") + what.to_lower()


## The [top, bottom] backlights on a dual-screen board: the profile names the top one
## (RETROFORGE_HW_BACKLIGHT), the only other one is the bottom's. [] when they cannot be told apart.
static func screen_backlights(backlights: PackedStringArray) -> Array:
	var top := OS.get_environment("RETROFORGE_HW_BACKLIGHT")
	if not is_dual() or top == "" or backlights.size() != 2:
		return []
	for i in 2:
		if backlights[i].get_file() == top:
			return [backlights[i], backlights[1 - i]]
	return []


## Adds the rows; the lists stay hidden until gamescope has named the rates. False when neither
## menu is the expected one.
func attach() -> bool:
	var found := false
	for menu in tree.root.find_children("QuickSettingsMenu", "Control", true, false):
		var box: Node = menu.get_node_or_null("QuickVBoxContainer")
		var slider: Node = box.get_node_or_null("BrightnessSlider") if box else null
		if not slider:
			continue
		found = true
		var last := _split_brightness(menu, box, slider)
		for screen: String in SCREENS:
			last = _add_list(box, screen, last.get_index() + 1, true)
		# The menu is no container: the card reads the height it needs from its minimum size.
		var fit := func() -> void: menu.custom_minimum_size.y = box.get_combined_minimum_size().y
		box.minimum_size_changed.connect(fit)
		_undo.append(func() -> void:
			if is_instance_valid(box):
				box.minimum_size_changed.disconnect(fit))
		fit.call()
	var page: Node = tree.root.find_child("DisplaySettings", true, false)
	var page_box: Node = page.get_node_or_null("MarginContainer/VBoxContainer") if page else null
	var effects: Node = page_box.get_node_or_null("OverlayLabel") if page_box else null
	if effects:
		found = true
		for screen: String in SCREENS:
			_add_list(page_box, screen, effects.get_index(), false)
	if found:
		_task = WorkerThreadPool.add_task(_ask.bind(self))
	return found


func detach() -> void:
	for undo in _undo:
		undo.call()
	_undo.clear()
	for node in _nodes:
		if is_instance_valid(node):
			node.queue_free()
	_nodes.clear()
	_lists = {"main": [], "secondary": []}


## On a dual-screen board, OGUI's slider for the top backlight alone and one for the bottom's under
## it. Returns the last brightness slider.
func _split_brightness(menu: Node, box: Node, slider: Node) -> Node:
	if not display.supports_brightness():
		return slider
	var backlights := screen_backlights(display.get_backlight_paths())
	if backlights.is_empty():
		return slider
	var all := Callable(menu, "_on_brightness_slider_changed")
	if not slider.value_changed.is_connected(all):
		return slider
	slider.value_changed.disconnect(all)
	_bind_slider(slider, "main", backlights[0])
	_undo.append(func() -> void:
		if is_instance_valid(slider):
			for c in slider.value_changed.get_connections():
				slider.value_changed.disconnect(c["callable"])
			slider.label.text = "Brightness"
			slider.value_changed.connect(all))
	var bottom := slider_scene.instantiate()
	bottom.name = "RetroForgeBottomBrightness"
	_insert(box, bottom, slider.get_index() + 1)
	bottom.step = slider.step
	_bind_slider(bottom, "secondary", backlights[1])
	return bottom


## Connected last: the slider announces the level it is given to show.
func _bind_slider(slider: Node, screen: String, backlight: String) -> void:
	slider.label.text = title(screen, "Brightness", true)
	slider.value = display.get_brightness(backlight) * 100
	slider.value_changed.connect(func(value: float) -> void:
		display.set_brightness(value * 0.01, DisplayManager.VALUE.ABSOLUTE, backlight))


func _add_list(box: Node, screen: String, index: int, quick: bool) -> Node:
	var list := dropdown_scene.instantiate()
	list.name = SCREENS[screen][2]
	list.title = title(screen, "Refresh rate", quick)
	list.description = ""
	list.visible = false
	_insert(box, list, index)
	list.item_selected.connect(_on_selected.bind(screen))
	_lists[screen].append(list)
	return list


## Enter in the open list is reported twice: Godot's popup picks the item and closes, then OGUI's Dropdown
## reports the item focused in it, none by then (-1), and empties the row.
func _on_selected(index: int, screen: String) -> void:
	if index < 0:
		_show_rates(rates)
		return
	pick(screen, rates[screen]["rates"][index])


func _insert(box: Node, node: Node, index: int) -> void:
	box.add_child(node)
	box.move_child(node, index)
	_nodes.append(node)


# Worker thread: gamescopectl takes a few round trips to gamescope, as the shell draws its first
# frames. `_keep` holds this object until it is done.
func _ask(_keep: RefCounted) -> void:
	_answered.call_deferred(_read_rates())


func _answered(found: Dictionary) -> void:
	WorkerThreadPool.wait_for_task_completion(_task)  # it is ending; never waited for, Godot crashes as it quits
	_show_rates(found)


## What gamescope says of each screen: "main: connector=DSI-1 rates=60,120 current=120".
func _read_rates() -> Dictionary:
	var out := []
	OS.execute(gamescope_tool, ["refresh_rates"], out, true)
	return parse_rates("".join(out))


static func parse_rates(text: String) -> Dictionary:
	var line := RegEx.create_from_string("(main|secondary): connector=\\S+ rates=([0-9,]+) current=([0-9]+)")
	var found := {}
	for m in line.search_all(text):
		var hz: Array[int] = []
		for rate in m.get_string(2).split(",", false):
			hz.append(rate.to_int())
		found[m.get_string(1)] = {"rates": hz, "current": m.get_string(3).to_int()}
	return found


func _show_rates(found: Dictionary) -> void:
	rates = found
	for screen: String in _lists:
		var hz: Array = found[screen]["rates"] if screen in found else []
		for list in _lists[screen]:
			list.clear()  # the scene's "None" too
			for rate in hz:
				list.add_item("%d Hz" % rate)
			if screen in found:
				list.select(hz.find(found[screen]["current"]))
			list.visible = hz.size() > 1
	rates_changed.emit()


## Runs the screen at `rate` and, with `keep`, keeps it for the next start. The lists then show what
## gamescope made of it: a rate the display refuses is not kept. Without `keep` the rate only runs
## (panel_settings.gd's calibration walks every rate and comes back to the one picked). True when the
## screen runs at `rate`.
func pick(screen: String, rate: int, keep := true) -> bool:
	var out := []
	var rc := OS.execute(gamescope_tool, [SCREENS[screen][0], str(rate)], out, true)
	var now := _read_rates()
	var ok: bool = rc == 0 and screen in now and now[screen]["current"] == rate
	if not ok:
		logger.warn("%s screen: %d Hz not set: %s" % [screen, rate, "".join(out).strip_edges()])
	else:
		logger.info("%s screen: %d Hz" % [screen, rate])
		var err: Error = DisplayConf.write(SCREENS[screen][1], str(rate)) if keep else OK
		if err != OK:
			logger.warn("could not write %s: %s" % [DisplayConf.path(), error_string(err)])
	_show_rates(now if not now.is_empty() else rates)
	return ok


## The main screen's list on Settings > Display while it is offered, else null (panel_settings.gd
## writes the measured rate under it instead of on a row of its own).
func main_rate_row() -> Control:
	var page: Node = tree.root.find_child("DisplaySettings", true, false)
	for list in _lists["main"]:
		if is_instance_valid(list) and list.visible and page and page.is_ancestor_of(list):
			return list
	return null
