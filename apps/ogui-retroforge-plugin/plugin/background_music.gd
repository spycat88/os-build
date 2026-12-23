extends RefCounted
## Settings > Audio > "Background music": music behind OGUI's menus, picked at random from the
## player's roms/bgm folders (~/roms/bgm, and an SD card's roms/bgm while one is in, rom_roots.gd),
## subfolders included, a new track each time one ends. With no music there, nothing plays.
##
## At startup it waits for OGUI's boot video (card_ui's BootVideoPlayer) to finish, then
## START_DELAY seconds more, so the first track does not play over the video's own sound.
##
## A dropdown: Off (the default), Play in menus or Play in games and menus. In menus only, it stops
## as a game or app launches (LaunchManager.app_launched) and a new track starts once every one has
## exited (all_apps_stopped). In games and menus, it plays on under games too.
##
## ~/roms/bgm is made like the system folders (user tmpfiles, retroforge-home.conf), and the
## automounter gives a card's roms the same folders. Godot decodes MP3, Ogg Vorbis and WAV from a
## file at runtime; other files there are passed over. A track that does not load is skipped.
## Stored in OGUI's settings, section "retroforge", key "background_music": "off", "menus" or
## "always".

const RomRoots := preload("rom_roots.gd")
const SECTION := "retroforge"
const KEY := "background_music"
const MODES := ["off", "menus", "always"]
const MODE_NAMES := ["Off", "Play in menus", "Play in games and menus"]
const FOLDER := "bgm"
const EXTENSIONS := ["mp3", "ogg", "wav"]
## 12 dB under the system volume, where the menus' own sounds play.
const VOLUME_DB := -12.0
## Seconds after the boot video ends (or after setup, when it is not playing) before the first track.
const START_DELAY := 3.0
## Tracks tried before giving up when the ones picked do not load.
const MAX_TRIES := 5

var settings := load("res://core/global/settings_manager.tres") as SettingsManager
var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
var dropdown_scene := load("res://core/ui/components/dropdown.tscn") as PackedScene
var logger := Log.get_logger("RetroForgeBackgroundMusic", Log.LEVEL.INFO)
var tree: SceneTree
var _player: AudioStreamPlayer
var _separator: HSeparator  # the line above _row
var _row: Control  # OGUI Dropdown
var _last := ""


func setup(scene_tree: SceneTree) -> RefCounted:
	tree = scene_tree
	_player = AudioStreamPlayer.new()
	_player.name = "RetroForgeBackgroundMusic"
	_player.volume_db = VOLUME_DB
	_player.finished.connect(_play_next)
	tree.root.add_child(_player)
	launch_manager.app_launched.connect(_on_app_launched)
	launch_manager.all_apps_stopped.connect(_play_next)
	var video := tree.root.find_child("BootVideoPlayer", true, false) as VideoStreamPlayer
	if video and video.is_playing():
		video.finished.connect(_start_later, CONNECT_ONE_SHOT)
	else:
		_start_later()
	return self


func _start_later() -> void:
	tree.create_timer(START_DELAY).timeout.connect(_play_next)


## "off", "menus" or "always"; anything else stored reads as "off".
func mode() -> String:
	var value = settings.get_value(SECTION, KEY, "off")
	return value if value is String and value in MODES else "off"


func enabled() -> bool:
	return mode() != "off"


func in_games() -> bool:
	return mode() == "always"


## Add a line and the dropdown under Settings > Audio, after the output device. False when the page
## is not laid out as expected; the music still plays then, as stored.
func attach() -> bool:
	var menu: Node = tree.root.find_child("AudioSettingsMenu", true, false)
	var box: Node = menu.get_node_or_null("VBoxContainer") if menu else null
	if not box:
		return false
	var after: Node = box.get_node_or_null("OutputDevice")
	_separator = HSeparator.new()
	_separator.name = "RetroForgeBackgroundMusicLine"
	_row = dropdown_scene.instantiate()
	_row.name = "RetroForgeBackgroundMusic"
	_row.title = "Background music"
	_row.description = "Plays music at random from the roms/bgm folder (MP3, Ogg or WAV). Play in menus stops it while a game runs; Play in games and menus keeps it going."
	var rows: Array[Node] = [_separator, _row]
	for i in rows.size():
		box.add_child(rows[i])
		if after:
			box.move_child(rows[i], after.get_index() + 1 + i)
	# Only now, in the tree: a Dropdown's items before its _ready segfault OGUI (tests/test-plugin.sh).
	_row.clear()  # dropdown.tscn ships one placeholder item
	for mode_name in MODE_NAMES:
		_row.add_item(mode_name)
	_row.select(MODES.find(mode()))
	_row.item_selected.connect(_on_selected)
	return true


func detach() -> void:
	if launch_manager.app_launched.is_connected(_on_app_launched):
		launch_manager.app_launched.disconnect(_on_app_launched)
	if launch_manager.all_apps_stopped.is_connected(_play_next):
		launch_manager.all_apps_stopped.disconnect(_play_next)
	if is_instance_valid(_player):
		_player.stop()
		_player.queue_free()
	for row in [_separator, _row]:
		if is_instance_valid(row):
			row.queue_free()


## Every track in the roms/bgm folders of `roots` (rom_roots.gd list), sorted.
static func tracks(roots: Array) -> PackedStringArray:
	var found := PackedStringArray()
	for root in roots:
		_scan(String(root["path"]).path_join(FOLDER), found)
	found.sort()
	return found


static func _scan(dir: String, found: PackedStringArray) -> void:
	for file in DirAccess.get_files_at(dir):
		if file.get_extension().to_lower() in EXTENSIONS and not file.begins_with("."):
			found.append(dir.path_join(file))
	for sub in DirAccess.get_directories_at(dir):
		if not sub.begins_with("."):
			_scan(dir.path_join(sub), found)


## A random track of `list`, not `last` when there is another.
static func pick(list: PackedStringArray, last: String) -> String:
	if list.is_empty():
		return ""
	if list.size() == 1:
		return list[0]
	var others := Array(list).filter(func(t: String) -> bool: return t != last)
	return others[randi() % others.size()]


static func load_track(path: String) -> AudioStream:
	match path.get_extension().to_lower():
		"mp3":
			return AudioStreamMP3.load_from_file(path)
		"ogg":
			return AudioStreamOggVorbis.load_from_file(path)
		"wav":
			return AudioStreamWAV.load_from_file(path)
	return null


func _play_next() -> void:
	if not is_instance_valid(_player) or _player.playing or not enabled() or _game_holds():
		return
	var list := tracks(RomRoots.list(RomRoots.home_roms(), RomRoots.card_dir()))
	for i in mini(MAX_TRIES, list.size()):
		var path := pick(list, _last)
		var stream: AudioStream = load_track(path) if FileAccess.file_exists(path) else null
		_last = path
		if stream == null:
			logger.warn("could not load " + path)
			list.remove_at(list.find(path))
			continue
		_player.stream = stream
		_player.play()
		logger.info("playing " + path)
		return


## A game or app runs and the music is for the menus only.
func _game_holds() -> bool:
	return not in_games() and not launch_manager.get_running().is_empty()


func _on_app_launched(_app: RunningApp) -> void:
	if not in_games() and is_instance_valid(_player) and _player.playing:
		_player.stop()
		logger.info("stopped: a game runs")


func _on_selected(index: int) -> void:
	if index < 0 or index >= MODES.size():
		return
	settings.set_value(SECTION, KEY, MODES[index])
	logger.info("background music: " + MODES[index])
	if not enabled() or _game_holds():
		_player.stop()
	else:
		_play_next()
