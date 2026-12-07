extends RefCounted
## The Settings menu's layout (chosen 2026-12-01). The tabs, in three groups:
##   General, Stores, Library, Games | Display, Audio, Controllers, Network, Bluetooth, Disks |
##   Developer, Logging, Processes
## Games and Developer are pages of ours (steam_settings.gd). Games: Pause game in menus and Fast
## cores only under "While playing", Steam's FEX under "Steam". Developer: Game crash dumps and
## Developer tools under "Debugging". Display: Screen (Scale and our resolution rows), Screensaver
## (its two rows and Pixel shift), Effects (OGUI's Animated Effects, moved here from General, and
## Blur). Each step is skipped when OGUI's layout differs, and the rows then stay where they were.

const GeneralBox := preload("general_box.gd")
const TAB_ORDER := [
	"GeneralButton", "RetroForgeStoresButton", "LibraryButton", "RetroForgeGamesButton", "|",
	"DisplayButton", "AudioButton", "ControllerButton", "NetworkButton", "BluetoothButton", "DisksButton", "|",
	"RetroForgeDeveloperButton", "LoggingButton", "ProcessesButton",
]

var section_scene := load("res://core/ui/components/section_label.tscn") as PackedScene
var tree: SceneTree
var _nodes: Array[Node] = []  # the headings and separators we added
var _moved: Node  # Animated Effects, while it is on Display
var _moved_from: Node
var _moved_index := -1


func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	return self


## The tab buttons in TAB_ORDER, OGUI's separators where "|" is. A button TAB_ORDER does not name
## stays after them.
func order_tabs() -> bool:
	var menu: Node = tree.get_first_node_in_group("settings_menu")
	var general: Node = menu.find_child("GeneralButton", true, false) if menu else null
	if not general:
		return false
	var buttons := general.get_parent()
	var separators: Array[Node] = []
	for child in buttons.get_children():
		if child is HSeparator:
			separators.append(child)
	var at := general.get_index()
	for entry in TAB_ORDER:
		var node: Node = (separators.pop_front() if not separators.is_empty() else null) if entry == "|" \
			else buttons.get_node_or_null(entry)
		if node:
			buttons.move_child(node, at)
			at += 1
	var focus := buttons.find_child("FocusGroup", false, false)
	if focus:
		focus.recalculate_focus()
	return true


## A heading and its line at the end of box, or before `before`. Returns the line: rows go after it.
func section(box: Node, text: String, before: Node = null) -> Node:
	var label = section_scene.instantiate()
	label.text = text
	var line := HSeparator.new()
	for node in [label, line]:
		box.add_child(node)
		if before:
			box.move_child(node, before.get_index())
		_nodes.append(node)
	return line


## Library: a line under OGUI's General and Home headings, like the one under each of our sections
## (ROM Art, PSN Packages, RetroAchievements), and no other line. False when the page differs.
func arrange_library() -> bool:
	var menu: Node = tree.root.find_child("LibrarySettingsMenu", true, false)
	var box: Node = menu.get_node_or_null("MarginContainer/VBoxContainer") if menu else null
	if not box or not box.has_node("GeneralLabel") or not box.has_node("HomeLabel"):
		return false
	for title in ["GeneralLabel", "HomeLabel"]:
		var line := HSeparator.new()
		box.add_child(line)
		box.move_child(line, box.get_node(title).get_index() + 1)
		_nodes.append(line)
	return true


## Display as Screen, Screensaver, Effects. Returns the Screensaver section's line, with Pixel shift
## already under it (the screensaver's rows go between the two), or null when the page differs.
func arrange_display() -> Node:
	var menu: Node = tree.root.find_child("DisplaySettings", true, false)
	var box: Node = menu.get_node_or_null("VBoxContainer") if menu else null
	var screen: Node = box.get_node_or_null("DisplayLabel") if box else null
	var effects: Node = box.get_node_or_null("OverlayLabel") if box else null
	var effects_line: Node = box.get_node_or_null("HSeparator2") if box else null
	if not (screen and effects and effects_line):
		return null
	screen.text = "Screen"  # the page's title already says Display
	var line := section(box, "Screensaver", effects)
	var shift: Node = box.get_node_or_null("RetroForgePixelShift")
	if shift:  # it sits above the section: moving it down, the line's index is the one after it
		box.move_child(shift, line.get_index() + (0 if shift.get_index() < line.get_index() else 1))
	effects.text = "Effects"
	var general: Node = GeneralBox.find(tree.root.find_child("GeneralSettings", true, false))
	var animated: Node = general.get_node_or_null("AnimatedEffectsToggle") if general else null
	if animated:
		_moved_from = general
		_moved_index = animated.get_index()
		_move(animated, box, effects_line.get_index() + 1)  # general_settings_menu.gd holds it in an @onready var
		_moved = animated
	return line


## OGUI 0.47.0's theme buttons point Up at "../../VBoxContainer/FocusGroup", the box's name before
## it became UpdateSection, so Up found nothing and stayed on the themes. Point it at the real one.
func fix_theme_focus() -> bool:
	var menu: Node = tree.root.find_child("GeneralSettings", true, false)
	var rows: Node = GeneralBox.find(menu)
	var above: Node = rows.get_node_or_null("FocusGroup") if rows else null
	var themes: Node = menu.get_node_or_null("MarginContainer/VBoxContainer/ThemeButtonContainer/FocusGroup") if menu else null
	if not (above and themes):
		return false
	themes.focus_neighbor_top = above
	themes.recalculate_focus()
	return true


## A moved node keeps its old get_path() in Godot 4.7.1 (reparent() or remove and add alike), and the
## FocusGroups link rows by path: Up from Blur went to where Animated Effects used to be. A rename
## makes Godot drop the cached path; the node keeps its name.
## The old page's FocusGroup follows its rows' focus_entered and would keep taking this row for its
## current one: General then opened on a row that is on Display, nothing had the focus, and presses
## there did nothing. Its link and its memory of the row go.
static func _move(node: Node, to: Node, index: int) -> void:
	var from := node.get_parent()
	from.remove_child(node)  # first: the group links the rows again as one leaves
	for c in node.get_signal_connection_list("focus_entered"):
		var target: Object = (c["callable"] as Callable).get_object()
		if target is Node and (target as Node).get_parent() == from:
			node.disconnect("focus_entered", c["callable"])
	for child in from.get_children():
		if "current_focus" in child and child.current_focus == node:
			child.current_focus = null
	to.add_child(node)
	var keep := node.name
	node.name = String(keep) + "Moved"
	node.name = keep
	to.move_child(node, mini(index, to.get_child_count() - 1))


func detach() -> void:
	if is_instance_valid(_moved) and is_instance_valid(_moved_from):
		_move(_moved, _moved_from, _moved_index)
	for node in _nodes:
		if is_instance_valid(node):
			node.queue_free()
	_nodes.clear()
