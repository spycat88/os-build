extends CanvasLayer
## The screensaver screen (screensaver.gd brings it up and takes it down), over all of OGUI's layers.
##
## "art": each game's wide art (BANNER: Steam's library hero, a ROM's fan art or screenshot, a store's
## hero) fills the screen for SLIDE_SECS with its logo, or its name, at the bottom left, then fades
## into the next: the recently played first, then the other unhidden games, installed or not, in a
## random order, and round again. Only art already on the device is shown: a game whose art was never
## fetched is passed over, as asking OGUI for it would fetch it (ScreenScraper counts every fetch
## against the account's daily quota). With no such art at all it is the logo instead.
## "logo": the RetroForge logo crosses the screen diagonally and bounces off its edges, as the DVD
## players' screensavers did.
## "off": black, and screensaver.gd turns the panel off once it is.
##
## OGUI draws only what changes (low-processor mode): the slides cost a frame only while they fade,
## the logo LOGO_HZ frames a second.
##
## The input that ends it does nothing else: this node is the root's last child, so its _input sees
## every event before OGUI's own nodes do, and marks it handled while the screen is up and for
## GRACE_MS after. A button pressed by then is let go later, so its release is eaten too, for up to
## RELEASE_MS; only its own: OGUI's A and B act on release, so eating every release ate the next press.

const ArtPaths := preload("art_paths.gd")
const SteamApps := preload("steam_apps.gd")
const LibraryStore := preload("library_store.gd")
const ROM_LIBRARY := "retroforge-roms"
const STORES := ["gog", "epic", "xbox"]
const LAYER := 120
const SLIDE_SECS := 10.0
const FADE_SECS := 1.5
const OPEN_SECS := 1.0
const GRACE_MS := 400
const FETCH_PER_SLIDE := 3  # banners fetched while looking for the next slide
const RELEASE_MS := 2000
const LOGO_HZ := 30.0
const LOGO_HEIGHT := 0.3  # of the screen's
const TRAVEL_SECS := 10.0  # to cross the screen's shorter side
const SCAN_BATCH := 50  # art lookups per frame while looking for the next game with art

var library_manager := load("res://core/global/library_manager.tres") as LibraryManager
var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
var boxart_manager := load("res://core/global/boxart_manager.tres") as BoxArtManager
var logger := Log.get_logger("RetroForgeScreensaver", Log.LEVEL.INFO)
var style := "art"
var logo_path := ""
var showing := true
var _root: Control
var _slides: Array[Control] = []
var _front := 0
var _queue: Array[LibraryItem] = []
var _slide_timer: Timer
var _advancing := false
var _tween: Tween
var _eat_until := 0
var _release_until := 0
var _held := {}  # _input_id -> true: pressed while eating, its release still to come
var _bouncer: Control
var _velocity := Vector2.ZERO
var _since_step := 0.0


func setup(screensaver_style: String, logo_file: String) -> void:
	style = screensaver_style
	logo_path = logo_file


func _ready() -> void:
	name = "RetroForgeScreensaver"
	layer = LAYER
	_root = ColorRect.new()
	(_root as ColorRect).color = Color.BLACK
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_STOP
	_root.modulate.a = 0.0
	add_child(_root)
	create_tween().tween_property(_root, "modulate:a", 1.0, OPEN_SECS)
	set_process(false)
	if style == "logo":
		_start_logo()
	elif style != "off":
		_start_art()


func _input(event: InputEvent) -> void:
	var now := Time.get_ticks_msec()
	var id := _input_id(event)
	var eat := showing or now < _eat_until
	if eat and event.is_pressed() and id != "":
		_held[id] = true
	elif event.is_released() and _held.erase(id):
		eat = eat or now < _release_until
	if eat:
		get_viewport().set_input_as_handled()


## What a press and its release share: the key, button, axis or touch.
static func _input_id(event: InputEvent) -> String:
	if event is InputEventKey:
		return "key %d" % (event.physical_keycode if event.physical_keycode else event.keycode)
	if event is InputEventJoypadButton:
		return "pad %d %d" % [event.device, event.button_index]
	if event is InputEventJoypadMotion:
		return "axis %d %d" % [event.device, event.axis]
	if event is InputEventMouseButton:
		return "mouse %d" % event.button_index
	if event is InputEventScreenTouch:
		return "touch %d" % event.index
	if event is InputEventAction:
		return "action " + event.action
	return ""


## Hides it at once; the node stays RELEASE_MS to eat the rest of the press, then goes.
func dismiss() -> void:
	if not showing:
		return
	showing = false
	visible = false
	set_process(false)
	if _slide_timer:
		_slide_timer.stop()
	if _tween:
		_tween.kill()
	var now := Time.get_ticks_msec()
	_eat_until = now + GRACE_MS
	_release_until = now + RELEASE_MS
	get_tree().create_timer(RELEASE_MS / 1000.0).timeout.connect(queue_free)


# --- Game art -------------------------------------------------------------------------------------

func _start_art() -> void:
	for i in 2:
		var slide := _make_slide()
		slide.modulate.a = 0.0
		_root.add_child(slide)
		_slides.append(slide)
	_slide_timer = Timer.new()
	_slide_timer.one_shot = true  # restarted once each slide is up
	_slide_timer.wait_time = SLIDE_SECS
	_slide_timer.timeout.connect(_advance)
	add_child(_slide_timer)
	_build_queue()
	_advance(true)


## A slide: the art covering the screen, a shade at the bottom, and the logo or the name over it.
func _make_slide() -> Control:
	var slide := Control.new()
	slide.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	slide.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var art := TextureRect.new()
	art.name = "Art"
	art.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	art.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	art.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_COVERED
	slide.add_child(art)
	var gradient := Gradient.new()
	gradient.set_color(0, Color(0, 0, 0, 0))
	gradient.set_color(1, Color(0, 0, 0, 0.75))
	var shade_texture := GradientTexture2D.new()
	shade_texture.gradient = gradient
	shade_texture.fill_from = Vector2(0, 0)
	shade_texture.fill_to = Vector2(0, 1)
	var shade := TextureRect.new()
	shade.texture = shade_texture
	shade.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	shade.stretch_mode = TextureRect.STRETCH_SCALE
	shade.anchor_top = 0.55
	shade.anchor_right = 1.0
	shade.anchor_bottom = 1.0
	slide.add_child(shade)
	var logo := TextureRect.new()
	logo.name = "Logo"
	logo.anchor_left = 0.05
	logo.anchor_top = 0.66
	logo.anchor_right = 0.42
	logo.anchor_bottom = 0.92
	logo.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	logo.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT
	slide.add_child(logo)
	var label := Label.new()
	label.name = "Name"
	label.anchor_left = 0.05
	label.anchor_top = 0.66
	label.anchor_right = 0.9
	label.anchor_bottom = 0.92
	label.vertical_alignment = VERTICAL_ALIGNMENT_BOTTOM
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.add_theme_font_size_override("font_size", 48)
	label.add_theme_color_override("font_color", Color.WHITE)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.add_theme_constant_override("outline_size", 10)
	slide.add_child(label)
	return slide


## The recently played first, then the rest in a random order.
func _build_queue() -> void:
	_queue.clear()
	var seen := {}
	for app_name in launch_manager.get_recent_apps():
		var item := library_manager.get_app_by_name(str(app_name))
		if item and _shows(item) and not seen.has(item.name):
			seen[item.name] = true
			_queue.append(item)
	var rest: Array[LibraryItem] = []
	for item in library_manager.get_library_items([]):
		if _shows(item) and not seen.has(item.name) and not _cloud(item):
			rest.append(item)
	rest.shuffle()
	_queue.append_array(rest)


## Installed or not: a library of owned games shows more than the few on the device.
static func _shows(item: LibraryItem) -> bool:
	return not item.is_hidden


## A cloud game (all its launch items tagged "cloud": Xbox's catalog) is not owned: shown once played.
static func _cloud(item: LibraryItem) -> bool:
	if item.launch_items.is_empty():
		return false
	for launch in item.launch_items:
		if not "cloud" in launch.tags:
			return false
	return true


## A game whose art our provider can fetch (a Steam app, a store's game); a ROM's comes from scraping.
static func _fetchable(item: LibraryItem) -> bool:
	if item.get_launch_item(ROM_LIBRARY) or item.get_launch_item(ArtPaths.DESKTOP_LIBRARY):
		return false
	for store in STORES:
		if item.get_launch_item("retroforge-" + store):
			return true
	for launch in item.launch_items:
		if SteamApps.appid_of(launch.args) > 0:
			return true
	return false


## The next game with art on the device (or fetched now), or null when a whole pass found none.
func _next_item() -> LibraryItem:
	var rebuilt := false
	var looked := 0
	var fetched := 0
	while true:
		if _queue.is_empty():
			if rebuilt:
				return null
			_build_queue()
			rebuilt = true
			if _queue.is_empty():
				return null
		var item: LibraryItem = _queue.pop_front()
		if local_art(item, BoxArtProvider.LAYOUT.BANNER) != "":
			return item
		# Not on the device yet: fetched, a few a slide. Without Steam's client nothing fetches a game's
		# banner before its page opens, so only the games opened lately were shown (RG 55G1, 2026-12-09:
		# 2 banners for 70 games). Our art provider keeps what it fetched, and what is not there.
		if fetched < FETCH_PER_SLIDE and _fetchable(item):
			fetched += 1
			var art: Texture2D = await boxart_manager.get_boxart(item, BoxArtProvider.LAYOUT.BANNER)
			if not showing:
				return null
			if art:
				return item
		looked += 1
		if looked % SCAN_BATCH == 0:
			await get_tree().process_frame
			if not showing:
				return null
	return null


## The next game's art fades in over the current one's.
func _advance(first := false) -> void:
	if _advancing or not showing:
		return
	_advancing = true
	var item: LibraryItem = await _next_item()
	var art: Texture2D = null
	var logo: Texture2D = null
	if item and showing:
		art = await boxart_manager.get_boxart(item, BoxArtProvider.LAYOUT.BANNER)
		if showing and local_art(item, BoxArtProvider.LAYOUT.LOGO) != "":
			logo = await boxart_manager.get_boxart(item, BoxArtProvider.LAYOUT.LOGO)
	_advancing = false
	if not showing:
		return
	if not art:
		if first:
			logger.info("no game art on the device; the logo instead")
			_start_logo()
		else:
			_slide_timer.start()
		return
	var back := _slides[1 - _front]
	(back.get_node("Art") as TextureRect).texture = art
	(back.get_node("Logo") as TextureRect).texture = logo
	(back.get_node("Name") as Label).text = "" if logo else item.name
	back.move_to_front()
	if _tween:
		_tween.kill()
	_tween = create_tween()
	_tween.tween_property(back, "modulate:a", 1.0, FADE_SECS)
	_tween.tween_callback(_drop_front.bind(_slides[_front]))
	_front = 1 - _front
	_slide_timer.start()


## The slide now hidden lets go of its textures, so they are freed with the cards' (shared_art.gd).
func _drop_front(slide: Control) -> void:
	slide.modulate.a = 0.0
	(slide.get_node("Art") as TextureRect).texture = null
	(slide.get_node("Logo") as TextureRect).texture = null


## A game's art file for an OGUI layout if it is already on the device, else "": what our box art
## provider (boxart_retroforge.gd) would read without fetching. An OGUI desktop app has only the art
## the image ships for it (Moonlight's).
static func local_art(item: LibraryItem, kind: int) -> String:
	var rom := item.get_launch_item(ROM_LIBRARY)
	if rom:
		return ArtPaths.path_for(ArtPaths.media_dir(), str(rom.metadata.get("system", "")), str(rom.metadata.get("rom", "")), kind)
	for store in STORES:
		var store_launch := item.get_launch_item("retroforge-" + store)
		if store_launch:
			var dest := LibraryStore.art_dest(LibraryStore.art_cache_dir(), store_launch, kind)
			return dest if dest != "" and FileAccess.file_exists(dest) else ""
	var desktop := item.get_launch_item(ArtPaths.DESKTOP_LIBRARY)
	var shipped := ArtPaths.desktop_art(desktop.provider_app_id, kind) if desktop else ""
	if shipped != "":
		return shipped
	var appid := 0
	var url := ""
	for launch in item.launch_items:
		appid = SteamApps.appid_of(launch.args)
		if appid > 0:
			url = SteamApps.art_url(launch.metadata, kind)
			break
	if appid <= 0 or kind < 0 or kind >= SteamApps.ART.size():
		return ""
	var path := SteamApps.art_path(SteamApps.steam_root(), appid, kind)
	if path != "":
		return path
	# What fetch_art kept: from the game's own art URL, else under the layout's fixed name, else
	# SteamGridDB's (a hero or logo), else a banner's stand-in (the store page's backdrop).
	var cache := SteamApps.art_cache_dir()
	var kept := [SteamApps.fetched_path(cache, appid, kind)]
	if url != "":
		kept.push_front(SteamApps.fetched_path(cache, appid, kind, url))
	if SteamApps.SGDB_KINDS.has(kind):
		kept.append(SteamApps.sgdb_path(cache, appid, kind))
	if kind == SteamApps.BANNER:
		kept.append(SteamApps.backdrop_path(cache, appid))
	for fetched in kept:
		if FileAccess.file_exists(fetched):
			return fetched
	return ""


# --- Bouncing logo --------------------------------------------------------------------------------

func _start_logo() -> void:
	for slide in _slides:
		slide.queue_free()
	_slides.clear()
	var texture := _logo_texture()
	if texture:
		var rect := TextureRect.new()
		rect.texture = texture
		rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
		rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
		_bouncer = rect
	else:
		var label := Label.new()
		label.text = "RetroForge"
		label.add_theme_font_size_override("font_size", 64)
		_bouncer = label
	_bouncer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(_bouncer)
	_root.resized.connect(_place_logo)
	_place_logo.call_deferred(true)


func _logo_texture() -> Texture2D:
	var bytes := FileAccess.get_file_as_bytes(logo_path)
	var image := Image.new()
	if bytes.is_empty() or image.load_png_from_buffer(bytes) != OK:
		logger.warn("no screensaver logo at " + logo_path)
		return null
	return ImageTexture.create_from_image(image)


## Sizes the logo for the screen, and with `start` puts it somewhere in the middle with a random
## heading. Its speed crosses the shorter side in TRAVEL_SECS.
func _place_logo(start := false) -> void:
	var screen := _root.size
	if screen.x <= 0 or screen.y <= 0 or not is_instance_valid(_bouncer):
		return
	var rect := _bouncer as TextureRect
	if rect:
		var tex_size := rect.texture.get_size()
		var height := screen.y * LOGO_HEIGHT
		rect.size = Vector2(height * tex_size.x / tex_size.y, height)
	else:
		_bouncer.size = _bouncer.get_minimum_size()
	var room := screen - _bouncer.size
	var speed := minf(room.x, room.y) / TRAVEL_SECS
	_velocity = Vector2(signf(_velocity.x) if _velocity.x else 1.0, signf(_velocity.y) if _velocity.y else 1.0) * speed
	if start:
		_bouncer.position = Vector2(randf_range(0.2, 0.8) * room.x, randf_range(0.2, 0.8) * room.y)
		_velocity *= Vector2(1 if randf() < 0.5 else -1, 1 if randf() < 0.5 else -1)
	_bouncer.position = _bouncer.position.clamp(Vector2.ZERO, room.max(Vector2.ZERO))
	set_process(showing)


func _process(delta: float) -> void:
	_since_step += delta
	if _since_step < 1.0 / LOGO_HZ:
		return
	var step := minf(_since_step, 0.1)  # a hitch does not throw it across the screen
	_since_step = 0.0
	var room := _root.size - _bouncer.size
	var pos := _bouncer.position + _velocity * step
	if pos.x <= 0.0 or pos.x >= room.x:
		_velocity.x = -_velocity.x
		pos.x = clampf(pos.x, 0.0, maxf(room.x, 0.0))
	if pos.y <= 0.0 or pos.y >= room.y:
		_velocity.y = -_velocity.y
		pos.y = clampf(pos.y, 0.0, maxf(room.y, 0.0))
	_bouncer.position = pos
