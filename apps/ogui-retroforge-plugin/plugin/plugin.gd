extends Plugin

## RetroForge: ROM library with one library tab per system (plan Phase 4). Prototype: the PSX tab.
##
## OpenGamepadUI's library menu only fills its own two grids (Installed, All Games); a tab added
## through library_tabs_state gets placed in the TabContainer but its grid is ours to fill. Plugins
## are initialised BEFORE the library menu is ready (PluginManager comes first in card_ui.tscn), so
## tabs are added from library_loaded, which fires after the UI's first reload_library().

const LIBRARY_ID := "retroforge-roms"
## The Steam games, owned and installed (library_steam.gd, no second sign-in), and their tab.
const STEAM_LIBRARY_ID := "retroforge-steam"
const STEAM_TAB := "steam"
## The GOG and Epic games (library_store.gd, .claude/plans/stores.plan.md), and Xbox Cloud Gaming's
## (.claude/plans/xbox-cloud.plan.md): store -> its tab's title. Each store's library is
## "retroforge-<store>" and its tab is keyed by the store.
const STORE_TABS := {"gog": "GOG", "epic": "Epic Games", "xbox": "Xbox Cloud"}
## Play Together's tiles (library_playtogether.gd) and their tab, there while a host is joined.
const PLAYTOGETHER_LIBRARY_ID := "retroforge-playtogether"
const PLAYTOGETHER_TAB := "playtogether"
## PlayStation Remote Play's card (library_playstation.gd, .claude/plans/chiaki-ng.plan.md): chiaki-ng's
## UI, on the Apps tab, there while chiaki-ng is installed.
const PLAYSTATION_LIBRARY_ID := "retroforge-playstation"
## RetroArch's card (library_retroarch.gd), on the Apps tab while RetroArch is installed.
const RETROARCH_LIBRARY_ID := "retroforge-retroarch"
## OGUI's own library of .desktop files (core/systems/library/library_desktop.tscn).
const DESKTOP_LIBRARY_ID := "desktop"
## The Apps tab: applications, not games, gathered from their launch items' APP_TAG: the image's own
## desktop apps below, tagged as OGUI lists them, and the cards of PlayStation Remote Play
## (library_playstation.gd) and RetroArch (library_retroarch.gd). They stay on OGUI's Installed tab, not All Games (OGUI 0077). User
## request 2026-12-07.
const APPS_TAB := "apps"
const APP_TAG := "app"
const APP_DESKTOP_FILES := [
	"/usr/share/applications/com.moonlight_stream.Moonlight.desktop",
	"/usr/share/applications/tv-commander.desktop",
]
const SteamApps := preload("steam_apps.gd")
## Valve's Steam Link (Remote Play from a PC running Steam): retroforge-emu unpacks it here (catalog
## "steamlink", its emulator.json); Main menu > Steam Link is there while its program is.
const STEAMLINK := "steamlink"
const STEAMLINK_PROGRAM := ".local/share/retroforge/steamlink/bin/shell"
const EMU_LAUNCHER := "/usr/bin/retroforge-launch"
const StoreChoice := preload("store_choice.gd")
const PadTypes := preload("pad_types.gd")
const HotkeyRows := preload("hotkey_rows.gd")
## Seconds between two looks at ~/roms and an SD card's roms folder (rom_watch.gd): a copied ROM
## shows up 5-10 s after the copy ends, and a card's games 5-10 s after it is mounted or pulled out.
const RESCAN_INTERVAL := 5.0

var library_manager := load("res://core/global/library_manager.tres") as LibraryManager
var launch_manager := load("res://core/global/launch_manager.tres") as LaunchManager
var input_plumber := load("res://core/systems/input/input_plumber.tres") as InputPlumberInstance
var tabs_state := load("res://core/ui/card_ui/library/library_tabs_state.tres") as TabContainerState
var menu_state_machine := load("res://assets/state/state_machines/menu_state_machine.tres") as StateMachine
var launcher_state := load("res://assets/state/states/game_launcher.tres") as State
var main_menu_state := load("res://assets/state/states/main_menu.tres") as State
var card_scene := load("res://core/ui/components/card.tscn") as PackedScene
var scroller_scene := load("res://core/systems/input/scroller_joystick.tscn") as PackedScene

var roms  # our Library subclass; untyped so roms.SYSTEMS resolves at runtime
var steam  # library_steam.gd
var stores := {}  # store -> its library_store.gd
var playtogether  # library_playtogether.gd: a tile per host this device joined
var playstation  # library_playstation.gd: one card while chiaki-ng is installed
var retroarch  # library_retroarch.gd: one card while RetroArch is installed
## system (or STEAM_TAB, or a store) -> {"tab": ScrollContainer, "grid": HFlowContainer}
var _tabs := {}
var _scroll_tween: Tween  # a library tab's scroll to its focused card (_scroll_to_card)
var _emulators_button: Control
var _emulators_screen: Control
var _steamlink_button: Control  # Main menu > Steam Link, while Steam Link is installed
var _playtogether_button: Control  # Main menu > Play Together
var _playtogether_screen: Control  # apps_screen.gd with playtogether_page.gd
var _downloads_button: Control  # Main menu > Downloads
var _downloads_screen: Control  # apps_screen.gd with downloads_page.gd
var _game_settings_page: Control
var _controller_page: Control
var _hotkey_hint: RefCounted  # hotkey_hint.gd: how to open the emulator's menu, as a game starts
var _hardware_card: Control
## Input boost (see _input): how long the UI renders every frame after the last input.
const INPUT_BOOST_SECS := 1.5
var _boost_timer: Timer
var _quiet_timer: Timer  # QUIET_AFTER_SECS after the last input: the idle shell slows to IDLE_SLEEP_QUIET_USEC
var _quiet := false
var _in_game := false
var _loading_screen: CanvasItem  # OGUI's GameLoading, once found
var _display: RefCounted  # display_settings.gd
var _panel: RefCounted  # panel_settings.gd: Settings > Display > Refresh rate, Panel calibration
var _screens: RefCounted  # screen_controls.gd: brightness and refresh rate per screen
var _upscaling: RefCounted  # upscaling.gd: Quick bar > Performance, the running game's upscaling and sharpness
var _overlay: RefCounted  # overlay_hiding.gd
var _osk_nav: RefCounted  # osk_navigation.gd
var _touch_keyboard: RefCounted  # touch_keyboard.gd
var _osk_haptics: RefCounted  # osk_haptics.gd: Settings > Controllers > Keyboard vibration
var _osk_sounds: RefCounted  # osk_sounds.gd: Settings > Controllers > Keyboard sounds
var _music: RefCounted  # background_music.gd: Settings > Audio > Background music
var _app_updates: RefCounted  # app_updates.gd: a notification when an installed app has a newer version
var _menu_sounds: RefCounted  # menu_sounds.gd: Settings > Audio > Menu sounds
var _buttons: RefCounted  # button_layout.gd
var _pause: RefCounted  # pause_on_menu.gd: Settings > Games > Pause game in menus
var _cloud: RefCounted  # cloud_conflict.gd: which saves to keep when Steam Cloud's and this device's differ
var _anticheat: RefCounted  # anticheat_warning.gd: a Steam game with an anti-cheat asks before its first start
var _game_keyboard: RefCounted  # game_keyboard.gd: the keyboard a Steam game asks Steam for
var _power_hold: RefCounted  # power_hold.gd: a hold of the power key opens the power menu
var _background: RefCounted  # background_freeze.gd: background work frozen while a game runs
var _motion: RefCounted  # motion_sensors.gd: the Sensor Core's accel and gyro stream while a game runs
var _fast_cores: RefCounted  # fast_cores_setting.gd: Settings > Games > Fast cores only
var _crash_dumps: RefCounted  # crash_dumps_setting.gd: Settings > Developer > Game crash dumps
var _devtools: RefCounted  # devtools_setting.gd: Settings > Developer > Developer tools
var _rgsx_web: RefCounted  # rgsx_web_setting.gd: RGSX's web interface, started at session start when on
var _insights: RefCounted  # insights_setting.gd: Settings > Developer > Usage data (last row)
var _screensaver: RefCounted  # screensaver.gd: Settings > Display > Screensaver
var _layout: RefCounted  # settings_layout.gd: the tabs' order, Display's sections
var _games_page: RefCounted  # steam_settings.gd: Settings > Games
var _developer_page: RefCounted  # steam_settings.gd: Settings > Developer
var _time_zone: RefCounted  # time_zone_settings.gd
var _scraper: RefCounted  # scraper_settings.gd
var _psn: RefCounted  # psn_settings.gd
var _cheevos: RefCounted  # cheevos_settings.gd
var _tailscale: RefCounted  # tailscale_settings.gd: Settings > Network > VPN
var _wifi_login: RefCounted  # wifi_login.gd: the login page of a guest Wi-Fi
var _art_fetch: RefCounted  # art_fetch.gd: new ROMs' art, fetched when their card asks for it
var _os: Resource  # retroforge_os.gd, installed as OGUI's platform.os
var _tool: RefCounted  # proton_tool.gd
var _fex: RefCounted  # steam_fex.gd
var _stores_page: RefCounted  # steam_settings.gd: Settings > Stores
var _store_rows: RefCounted  # store_settings.gd: GOG and Epic sign-in
var _ogui_settings := load("res://core/global/settings_manager.tres") as SettingsManager
var _search := ""  # the library search's text, lower case: our tabs show only cards that match
var _search_bar: Node  # OGUI's SearchBar (group global_search_bar), once found
var _gamepad: RefCounted  # gamepad_settings.gd: Settings > Controllers > Calibration
var _leds: RefCounted  # led_settings.gd: Settings > Controllers > Lighting
var _watch: RefCounted  # rom_watch.gd
var _steam_watch: RefCounted  # steam_watch.gd
var _chiaki_watch: RefCounted  # chiaki_watch.gd: chiaki-ng's install, for the PlayStation card
var _retroarch_watch: RefCounted  # chiaki_watch.gd over RetroArch's install, for its card
var _rescan_timer: Timer
var _rescanning := false
var _steam_rescanning := false
var _chiaki_rescanning := false
var _retroarch_rescanning := false
## Tabs whose library loaded since their cards were last built, in the order they asked
## (_on_library_loaded), built one at a time once _ready() is done, CARDS_USEC_PER_FRAME a frame.
## Built inside the library's signal, they held the main thread before the shell's first frames
## (565 Xbox Cloud cards: 523 ms in one go on the Pocket Max), gamescope kept the boot splash up
## until the shell drew frames back to back, and a library that loaded twice at startup built twice.
var _tabs_pending: Array[String] = []
var _tabs_building := false
var _setup_done := false
## Card building a frame, in µs: a card took ~1.2 ms on the Pocket Max, so 24 a frame made ~30 ms
## frames and a choppy Home while the tabs filled in; a time budget also fits slower SoCs.
const CARDS_USEC_PER_FRAME := 8000


# No _init override: Plugin._init adds the node to the "plugin" group.
func _ready() -> void:
	logger = Log.get_logger("RetroForge", Log.LEVEL.INFO)
	_migrate_pad_types()
	roms = load(plugin_base.path_join("library_roms.gd")).new()
	add_library(roms)
	steam = load(plugin_base.path_join("library_steam.gd")).new()
	add_library(steam)
	for store in STORE_TABS:
		stores[store] = load(plugin_base.path_join("library_store.gd")).new()
		stores[store].store = store
		add_library(stores[store])
	playtogether = load(plugin_base.path_join("library_playtogether.gd")).new()
	add_library(playtogether)
	playstation = load(plugin_base.path_join("library_playstation.gd")).new()
	add_library(playstation)
	retroarch = load(plugin_base.path_join("library_retroarch.gd")).new()
	add_library(retroarch)
	library_manager.library_launch_item_added.connect(_drop_steam_shortcut)
	library_manager.library_launch_item_added.connect(_tag_app)
	for app in library_manager.get_library_items([]):
		var shortcut := app.get_launch_item(DESKTOP_LIBRARY_ID)
		if shortcut:
			_drop_steam_shortcut(shortcut)
			_tag_app(shortcut)
	# Before the library loads: the first ROM cards already ask for their art.
	_art_fetch = load(plugin_base.path_join("art_fetch.gd")).new()
	if not load(plugin_base.path_join("art_paths.gd")).load_jpeg_decoder():
		logger.info("No NEON JPEG decoder; art is decoded by Godot's")
	var art = load(plugin_base.path_join("boxart_retroforge.gd")).new()
	art.fetcher = _art_fetch
	add_boxart(art)
	library_manager.library_loaded.connect(_on_library_loaded)
	logger.info("ROM library registered: %s" % library_manager.has_library(LIBRARY_ID))
	_watch = load(plugin_base.path_join("rom_watch.gd")).new().setup(roms.roms_dir(), roms.SYSTEMS.keys(), roms.dir_markers(), roms.sd_card_dir(), roms.subfolder_systems())
	_steam_watch = load(plugin_base.path_join("steam_watch.gd")).new().watch_steam(steam.steam_root())
	var chiaki_watch = load(plugin_base.path_join("chiaki_watch.gd"))
	_chiaki_watch = chiaki_watch.new().watch_chiaki(chiaki_watch.default_dir())
	_retroarch_watch = chiaki_watch.new().watch_chiaki(chiaki_watch.default_dir(retroarch.RETROARCH))
	_rescan_timer = Timer.new()
	_rescan_timer.wait_time = RESCAN_INTERVAL
	_rescan_timer.timeout.connect(_on_rescan_timer)
	add_child(_rescan_timer)
	_rescan_timer.start()
	# Before the steps below: a hold of the power key opens the menu from the first frame.
	_power_hold = load(plugin_base.path_join("power_hold.gd")).new().setup(get_tree())
	# The settings menu is not ready yet when plugins initialise: add our page a frame later.
	# From here on one step a frame, in the same order: done in one go these steps held the main
	# thread ~1.4 s (each script compiled from the zip, each page and row built), and gamescope keeps
	# the boot splash up until the shell draws frames back to back.
	await get_tree().process_frame
	_add_emulators_screen()
	await get_tree().process_frame
	_add_game_settings_page()
	await get_tree().process_frame
	_add_controller_page()
	await get_tree().process_frame
	if not HotkeyRows.add_to_help(get_tree()):
		logger.warn("OGUI help layout not found; no emulator shortcuts in Help")
	_hotkey_hint = load(plugin_base.path_join("hotkey_hint.gd")).new().setup(get_tree(), roms)
	await get_tree().process_frame
	_add_hardware_card()
	_apply_render_mode()
	await get_tree().process_frame
	_overlay = load(plugin_base.path_join("overlay_hiding.gd")).new().setup(get_tree())
	_osk_nav = load(plugin_base.path_join("osk_navigation.gd")).new().setup(get_tree())
	await get_tree().process_frame
	_touch_keyboard = load(plugin_base.path_join("touch_keyboard.gd")).new().setup(get_tree())
	await get_tree().process_frame
	_buttons = load(plugin_base.path_join("button_layout.gd")).new().setup(get_tree())
	if not _buttons.attach():
		logger.warn("OGUI controller settings layout not found; no Nintendo layout toggle")
	await get_tree().process_frame
	_osk_haptics = load(plugin_base.path_join("osk_haptics.gd")).new().setup(get_tree())
	if not _osk_haptics.attach():
		logger.warn("OGUI controller settings layout not found; no Keyboard vibration row (it buzzes at the stored level)")
	await get_tree().process_frame
	_osk_sounds = load(plugin_base.path_join("osk_sounds.gd")).new().setup(get_tree())
	if not _osk_sounds.attach():
		logger.warn("no keyboard key_sounds or OGUI controller settings layout not found; no Keyboard sounds row")
	await get_tree().process_frame
	_app_updates = load(plugin_base.path_join("app_updates.gd")).new().setup(get_tree())
	_music = load(plugin_base.path_join("background_music.gd")).new().setup(get_tree())
	if not _music.attach():
		logger.warn("OGUI audio settings layout not found; no Background music row (it plays as stored)")
	await get_tree().process_frame
	# After the music's rows: both go right under the output device, the last one on top.
	_menu_sounds = load(plugin_base.path_join("menu_sounds.gd")).new().setup(get_tree())
	if not _menu_sounds.attach():
		logger.warn("OGUI audio settings layout not found; no Menu sounds row (they play as stored)")
	await get_tree().process_frame
	# Settings > Games and Developer (settings_layout.gd); without them the rows stay in General.
	_layout = load(plugin_base.path_join("settings_layout.gd")).new().setup(get_tree())
	_games_page = load(plugin_base.path_join("steam_settings.gd")).new().setup(get_tree(), "Games")
	var games: Node = _games_page.box if _games_page.attach("LibraryButton") else null
	_developer_page = load(plugin_base.path_join("steam_settings.gd")).new().setup(get_tree(), "Developer")
	var developer: Node = _developer_page.box if _developer_page.attach("DisksButton") else null
	if games:
		_layout.section(games, "While playing")
	if developer:
		_layout.section(developer, "Debugging")
	await get_tree().process_frame
	_background = load(plugin_base.path_join("background_freeze.gd")).new().setup()
	_motion = load(plugin_base.path_join("motion_sensors.gd")).new().setup()
	await get_tree().process_frame
	_pause = load(plugin_base.path_join("pause_on_menu.gd")).new().setup(get_tree())
	_cloud = load(plugin_base.path_join("cloud_conflict.gd")).new().setup(get_tree())
	_anticheat = load(plugin_base.path_join("anticheat_warning.gd")).new().setup(get_tree())
	_game_keyboard = load(plugin_base.path_join("game_keyboard.gd")).new().setup(get_tree())
	if not _pause.attach(games):
		logger.warn("OGUI general settings layout not found; no pause-in-menus toggle")
	await get_tree().process_frame
	_fast_cores = load(plugin_base.path_join("fast_cores_setting.gd")).new().setup(get_tree())
	if not _fast_cores.attach(games):
		logger.warn("OGUI general settings layout not found; no Fast cores only toggle")
	_crash_dumps = load(plugin_base.path_join("crash_dumps_setting.gd")).new().setup(get_tree())
	if not _crash_dumps.attach(developer):
		logger.warn("OGUI general settings layout not found; no Game crash dumps toggle")
	await get_tree().process_frame
	_rgsx_web = load(plugin_base.path_join("rgsx_web_setting.gd")).new().setup()
	_devtools = load(plugin_base.path_join("devtools_setting.gd")).new().setup(get_tree())
	if not _devtools.attach(developer):
		logger.warn("OGUI general settings layout not found; no Developer tools toggle")
	_insights = load(plugin_base.path_join("insights_setting.gd")).new().setup(get_tree())
	if not _insights.attach(developer):
		logger.warn("OGUI general settings layout not found; no Usage data toggle (the report runs unless insights.conf says off)")
	await get_tree().process_frame
	var screensaver_line: Node = _layout.arrange_display()
	_screensaver = load(plugin_base.path_join("screensaver.gd")).new().setup(get_tree(), plugin_base)
	if not _screensaver.attach(screensaver_line.get_parent() if screensaver_line else null,
			screensaver_line.get_index() + 1 if screensaver_line else -1):
		logger.warn("OGUI general settings layout not found; no Screensaver rows (it runs with the stored settings)")
	if not _layout.fix_theme_focus():
		logger.warn("OGUI general settings layout not found; theme buttons keep OGUI's Up")
	await get_tree().process_frame
	_time_zone = load(plugin_base.path_join("time_zone_settings.gd")).new().setup(get_tree())
	if not _time_zone.attach():
		logger.warn("no tzdata, or OGUI general settings layout not found; no Time zone row")
	await get_tree().process_frame
	# Every Library section inserts right after Refresh Library, so the later one lands on top:
	# RetroAchievements first (the bottom), then PSN, then ROM art.
	_cheevos = load(plugin_base.path_join("cheevos_settings.gd")).new().setup(get_tree())
	if not _cheevos.attach():
		logger.warn("OGUI library settings layout not found; no RetroAchievements section")
	await get_tree().process_frame
	_psn = load(plugin_base.path_join("psn_settings.gd")).new().setup(get_tree())
	if not _psn.attach():
		logger.warn("OGUI library settings layout not found; no PSN packages row")
	await get_tree().process_frame
	_scraper = load(plugin_base.path_join("scraper_settings.gd")).new().setup(get_tree())
	if not _scraper.attach():
		logger.warn("OGUI library settings layout not found; no ROM art section")
	if not _layout.arrange_library():
		logger.warn("OGUI library settings layout not found; no lines under General and Home")
	# Until here no card fetches (allowed unset): the setting lives in the Settings section. No
	# card is built before _setup_done either (_queue_tab).
	_art_fetch.other = _scraper.runner
	_art_fetch.allowed = _scraper.can_fetch
	await get_tree().process_frame
	_tailscale = load(plugin_base.path_join("tailscale_settings.gd")).new().setup(get_tree())
	if not _tailscale.attach():
		logger.warn("no tailscale, or OGUI network settings layout not found; no VPN section")
	_wifi_login = load(plugin_base.path_join("wifi_login.gd")).new().setup(get_tree())
	if not _wifi_login.attach():
		logger.warn("OGUI network settings layout not found; no login row for a guest Wi-Fi")
	await get_tree().process_frame
	_install_os_platform()
	await get_tree().process_frame
	_tool = load(plugin_base.path_join("proton_tool.gd")).new().setup(get_tree())
	_fex = load(plugin_base.path_join("steam_fex.gd")).new().setup(get_tree())
	if games and FileAccess.file_exists(_fex.TOOL):
		_layout.section(games, "Steam")
		_fex.attach(games)
	if is_instance_valid(_emulators_screen):
		_emulators_screen.page.proton_entry = _tool.entry
		_emulators_screen.page.proton_rows = _add_proton_rows
	else:
		logger.warn("no Apps screen; no Proton")
	await get_tree().process_frame
	_stores_page = load(plugin_base.path_join("steam_settings.gd")).new().setup(get_tree(), "Stores")
	_store_rows = load(plugin_base.path_join("store_settings.gd")).new().setup(get_tree())
	if _stores_page.attach() and _store_rows.attach(_stores_page.box):
		# A sign-in or sign-out lists the store's games again.
		_store_rows.changed.connect(func(store: String) -> void: library_manager.load_library("retroforge-" + store))
		steam.sign_in_requested.connect(_open_stores)
	else:
		_stores_page.detach()
		logger.warn("OGUI settings menu layout or the store tool not found; no Settings > Stores")
	await get_tree().process_frame
	_gamepad = load(plugin_base.path_join("gamepad_settings.gd")).new().setup(get_tree())
	if not _gamepad.attach():
		logger.info("no calibratable pad or no Settings > Controllers page; no calibration rows")
	# After Calibration: the Lighting section must be the page's last rows (led_settings.gd).
	_leds = load(plugin_base.path_join("led_settings.gd")).new().setup(get_tree())
	if not _leds.attach():
		logger.warn("OGUI controller settings layout not found; no Lighting rows")
	if not _layout.order_tabs():
		logger.warn("OGUI settings menu layout not found; tabs keep OGUI's order")
	_setup_input_boost()
	_setup_done = true
	if not _tabs_pending.is_empty():
		_build_pending_tabs()


## Once, before any game starts: the Xbox pad types OGUI saved before every board's pad was a
## DualSense Edge (2026-12-17) go, and the DualSense Edges saved before PC games got the Xbox 360 pad
## (2026-12-20), so those games get their default pad (pad_types.gd migrate).
func _migrate_pad_types() -> void:
	var config = _ogui_settings.get("_config")
	if not config is ConfigFile or PadTypes.migrated(config):
		return
	var erased := PadTypes.migrate(config)
	_ogui_settings.save()
	logger.info("%d saved pad type(s) cleared: those games get their default pad" % erased)


func unload() -> void:
	if library_manager.library_launch_item_added.is_connected(_drop_steam_shortcut):
		library_manager.library_launch_item_added.disconnect(_drop_steam_shortcut)
	if library_manager.library_launch_item_added.is_connected(_tag_app):
		library_manager.library_launch_item_added.disconnect(_tag_app)
	if is_instance_valid(_rescan_timer):
		_rescan_timer.stop()
	_tabs_pending.clear()  # a tab being built stops at its next frame: its grid is no longer in _tabs
	for system in _tabs.keys():
		tabs_state.remove_tab(_tab_text(system))
	_tabs.clear()
	if main_menu_state.state_entered.is_connected(_show_app_buttons):
		main_menu_state.state_entered.disconnect(_show_app_buttons)
	for node in [_emulators_button, _emulators_screen, _steamlink_button, _playtogether_button, _playtogether_screen,
			_downloads_button, _downloads_screen]:
		if is_instance_valid(node):
			node.queue_free()
	if is_instance_valid(_game_settings_page):
		_game_settings_page.detach()
	if is_instance_valid(_controller_page):
		_controller_page.detach()
	HotkeyRows.remove_from_help(get_tree())
	if _hotkey_hint:
		_hotkey_hint.detach()
	if _display:
		_display.detach()
	if _panel:
		_panel.detach()
	if _screens:
		_screens.detach()
	if _upscaling:
		_upscaling.detach()
	if _overlay:
		_overlay.detach()
	if _touch_keyboard:
		_touch_keyboard.detach()
	if _buttons:
		_buttons.detach()
	if _osk_haptics:
		_osk_haptics.detach()
	if _osk_sounds:
		_osk_sounds.detach()
	if _music:
		_music.detach()
	if _app_updates:
		_app_updates.detach()
	if _menu_sounds:
		_menu_sounds.detach()
	if _pause:
		_pause.detach()
	if _power_hold:
		_power_hold.detach()
	if _background:
		_background.detach()
	if _motion:
		_motion.detach()
	if _fast_cores:
		_fast_cores.detach()
	if _crash_dumps:
		_crash_dumps.detach()
	if _devtools:
		_devtools.detach()
	if _insights:
		_insights.detach()
	if _screensaver:
		_screensaver.detach()
	if _time_zone:
		_time_zone.detach()
	if _scraper:
		_scraper.detach()
	if _psn:
		_psn.detach()
	if _cheevos:
		_cheevos.detach()
	if _tailscale:
		_tailscale.detach()
	if _wifi_login:
		_wifi_login.detach()
	if _art_fetch:
		_art_fetch.allowed = Callable()
		_art_fetch.runner.cancel()
	if _os:
		_os.detach()
	if _tool:
		_tool.detach()
	if _fex:
		_fex.detach()
	if _store_rows:
		_store_rows.detach()
	if _gamepad:
		_gamepad.detach()
	if _leds:
		_leds.detach()
	if _stores_page:
		_stores_page.detach()
	if _layout:
		_layout.detach()
	for page in [_games_page, _developer_page]:
		if page:
			page.detach()
	if is_instance_valid(_hardware_card):
		var qb_card: Node = _hardware_card.find_parent("QuickBarCard*")
		(qb_card if qb_card else _hardware_card).queue_free()


## OGUI knows no `retroforge` OS (core/global/platform.gd's fixed list), so platform.os is null and
## nothing would call an OS platform's ready(): install ours and call it, as Platform.load() does.
## Never over an OS platform OGUI detected itself.
func _install_os_platform() -> void:
	var platform := load("res://core/global/platform.tres") as Platform
	if platform.os or not platform.os_info or platform.os_info.id != "retroforge":
		logger.info("OS platform left to OGUI")
		return
	_os = load(plugin_base.path_join("retroforge_os.gd")).new()
	platform.os = _os
	_os.ready(get_tree().root)
	logger.info("RetroForge OS platform installed")


## Game settings > Emulator, or Graphics & compatibility for a PC game (the gear on a game's launch menu): per-game options.
func _add_game_settings_page() -> void:
	var menu: Node = get_tree().root.find_child("GameSettingsMenu", true, false)
	var page = load(plugin_base.path_join("game_settings_page.gd")).new()
	if not menu or not page.attach(menu, roms, _emulators_screen):
		page.free()
		logger.warn("OGUI game settings layout not found; no per-game emulator options")
		return
	_game_settings_page = page
	logger.info("Game settings > Emulator added")


## Game settings > Controller (controller_page.gd): a game's pad, gyro and button remapping, which
## the Gamepad buttons open (OGUI patch 0089). Its button follows the Emulator section's.
func _add_controller_page() -> void:
	var menu: Node = get_tree().root.find_child("GameSettingsMenu", true, false)
	var page = load(plugin_base.path_join("controller_page.gd")).new()
	var after: Control = _game_settings_page.button if is_instance_valid(_game_settings_page) else null
	if not menu or not page.attach(menu, after):
		page.free()
		logger.warn("OGUI game settings layout not found; no Game settings > Controller")
		return
	_controller_page = page
	logger.info("Game settings > Controller added")


## Main menu > Apps: an entry after Library, wired like OGUI's own (main_menu.tscn): it pushes
## the screen's state on the menu state machine and the menu state on the global one, and clears
## the popup machine, which closes the main menu. The screen (apps_screen.gd) sits beside
## Settings in card_ui.tscn's AboveContextBarMargin.
func _add_emulators_screen() -> void:
	var main_menu: Node = get_tree().root.find_child("MainMenu", true, false)
	var buttons: Node = main_menu.find_child("ButtonContainer", true, false) if main_menu else null
	var settings: Node = get_tree().get_first_node_in_group("settings_menu")
	var holder: Node = settings.get_parent() if settings else null
	if not (buttons and holder):
		logger.warn("OGUI main menu layout not found; no Apps screen")
		return

	var screen_state := State.new()
	screen_state.name = "retroforge_emulators"
	_emulators_screen = load(plugin_base.path_join("apps_screen.gd")).new()
	_emulators_screen.setup(screen_state, load(plugin_base.path_join("apps_page.gd")))
	holder.add_child(_emulators_screen)

	_emulators_button = _screen_button("RetroForgeEmulatorsButton", "Apps", screen_state)
	var library_button := buttons.find_child("LibraryButton", false, false)
	buttons.add_child(_emulators_button)
	if library_button:
		buttons.move_child(_emulators_button, library_button.get_index() + 1)
	_steamlink_button = _add_menu_button(buttons, "RetroForgeSteamLinkButton", "Steam Link", _emulators_button,
		_open_steamlink)
	_add_playtogether_screen(buttons, holder)
	_add_downloads_screen(buttons, holder)
	main_menu_state.state_entered.connect(_show_app_buttons)
	_show_app_buttons(null)
	var focus_group := buttons.find_child("FocusGroup", false, false)
	if focus_group:
		focus_group.recalculate_focus()
	logger.info("Main menu > Apps added")


## A main menu entry that opens one of our screens, wired like OGUI's own (main_menu.tscn).
func _screen_button(node_name: String, text: String, screen_state: State) -> Control:
	var button: Control = load("res://core/ui/components/card_button.tscn").instantiate()
	button.name = node_name
	button.text = text
	button.click_focuses = false
	for step in [
		[menu_state_machine, screen_state, 0],  # PUSH
		[load("res://assets/state/state_machines/global_state_machine.tres"), load("res://assets/state/states/menu.tres"), 0],
		[load("res://assets/state/state_machines/popup_state_machine.tres"), null, 6],  # CLEAR
	]:
		var updater = load("res://core/systems/state/state_updater.tscn").instantiate()
		updater.state_machine = step[0]
		updater.state = step[1]
		updater.action = step[2]
		updater.on_signal = "button_up"
		button.add_child(updater)
	return button


## Main menu > Play Together (.claude/plans/play-together.plan.md, D5), under Apps and Steam Link: the Apps
## screen's layout with two entries, Host and Join (playtogether_page.gd). Left out when the image
## has no Play Together CLI.
func _add_playtogether_screen(buttons: Node, holder: Node) -> void:
	if not playtogether or not playtogether.cli.available():
		return
	var screen_state := State.new()
	screen_state.name = "retroforge_playtogether"
	_playtogether_screen = load(plugin_base.path_join("apps_screen.gd")).new()
	_playtogether_screen.setup(screen_state, load(plugin_base.path_join("playtogether_page.gd")),
		"Play Together", "RetroForgePlayTogetherScreen")
	holder.add_child(_playtogether_screen)
	_playtogether_screen.page.hosts_changed.connect(func() -> void: library_manager.load_library(PLAYTOGETHER_LIBRARY_ID))
	_playtogether_button = _screen_button("RetroForgePlayTogetherButton", "Play Together", screen_state)
	buttons.add_child(_playtogether_button)
	buttons.move_child(_playtogether_button, _steamlink_button.get_index() + 1)
	logger.info("Main menu > Play Together added")


## Main menu > Downloads, under Play Together (or Apps): the Apps screen's layout with three
## entries, Downloading, Updates and Finished (downloads_page.gd). The entry counts what is going
## on: "Downloads (2)".
func _add_downloads_screen(buttons: Node, holder: Node) -> void:
	var screen_state := State.new()
	screen_state.name = "retroforge_downloads"
	_downloads_screen = load(plugin_base.path_join("apps_screen.gd")).new()
	_downloads_screen.setup(screen_state, load(plugin_base.path_join("downloads_page.gd")),
		"Downloads", "RetroForgeDownloadsScreen")
	holder.add_child(_downloads_screen)
	_downloads_button = _screen_button("RetroForgeDownloadsButton", "Downloads", screen_state)
	buttons.add_child(_downloads_button)
	var after: Control = _playtogether_button if _playtogether_button else _emulators_button
	buttons.move_child(_downloads_button, after.get_index() + 1)
	_downloads_screen.page.activity_changed.connect(_count_downloads)
	logger.info("Main menu > Downloads added")


func _count_downloads() -> void:
	if not is_instance_valid(_downloads_button):
		return
	var n: int = _downloads_screen.page.active_count()
	_downloads_button.text = "Downloads (%d)" % n if n > 0 else "Downloads"


## Apps > Proton's page, built at each visit: the tool with its Download / Update, which Steam, GOG
## and Epic games share.
func _add_proton_rows(box: Node) -> void:
	_tool.attach(box)


## A main menu entry that calls `on_press`, after `after`: the popup machine is cleared, which closes
## the main menu, as OGUI's own buttons do.
func _add_menu_button(buttons: Node, node_name: String, text: String, after: Control, on_press: Callable) -> Control:
	var button: Control = load("res://core/ui/components/card_button.tscn").instantiate()
	button.name = node_name
	button.text = text
	button.click_focuses = false
	var updater = load("res://core/systems/state/state_updater.tscn").instantiate()
	updater.state_machine = load("res://assets/state/state_machines/popup_state_machine.tres")
	updater.action = 6  # CLEAR
	updater.on_signal = "button_up"
	button.add_child(updater)
	button.button_up.connect(on_press)
	buttons.add_child(button)
	buttons.move_child(button, after.get_index() + 1)
	return button


## The main menu opens: Downloads' count is read again, and Steam Link's entry shows while it is installed.
func _show_app_buttons(_from: State) -> void:
	if is_instance_valid(_steamlink_button):
		_steamlink_button.visible = steamlink_installed()
	_count_downloads()


static func steamlink_installed() -> bool:
	return FileAccess.file_exists(OS.get_environment("HOME").path_join(STEAMLINK_PROGRAM))


## Main menu > Steam Link: its own UI, as Apps > Steam Link > Open starts it.
func _open_steamlink() -> void:
	var item := LibraryLaunchItem.new()
	item.name = "Steam Link"
	item.command = EMU_LAUNCHER
	item.args = PackedStringArray(["--gui", STEAMLINK])
	item.installed = true
	item._provider_id = LIBRARY_ID  # its EXIT hook reports a missing emulator
	launch_manager.launch(item)


## Automatic rescan: reload our library once ~/roms or an SD card's ROMs changed and settled
## (rom_watch.gd; a card inserted or removed is such a change), and the
## Steam games once their app manifests did (steam_watch.gd). Never while a game runs, nor while our
## own reload of that library is still going.
func _on_rescan_timer() -> void:
	var running := not launch_manager.get_running().is_empty()
	if _watch.poll(_rescanning or running):
		logger.info("ROM folders changed: rescanning")
		_rescanning = true
		library_manager.load_library(LIBRARY_ID)
	if _steam_watch.poll(_steam_rescanning or running):
		logger.info("Installed Steam games changed: rescanning")
		_steam_rescanning = true
		library_manager.load_library(STEAM_LIBRARY_ID)
	if _chiaki_watch.poll(_chiaki_rescanning or running):
		logger.info("chiaki-ng installed or removed: listing its card again")
		_chiaki_rescanning = true
		library_manager.load_library(PLAYSTATION_LIBRARY_ID)
	if _retroarch_watch.poll(_retroarch_rescanning or running):
		logger.info("RetroArch installed or removed: listing its card again")
		_retroarch_rescanning = true
		library_manager.load_library(RETROARCH_LIBRARY_ID)


func _on_library_loaded(library_id: String) -> void:
	# A game in more than one store launches from the one that installed it first (store_choice.gd).
	(func() -> void: StoreChoice.apply_all(library_manager, _ogui_settings)).call_deferred()
	# Any load counts (start, Refresh Library, ours): it read what is on disk now.
	if library_id == STEAM_LIBRARY_ID:
		_steam_watch.mark_loaded()
		_steam_rescanning = false
		_queue_tab(STEAM_TAB)
		return
	for store in STORE_TABS:
		if library_id == "retroforge-" + store:
			_queue_tab(store)
			return
	if library_id == PLAYTOGETHER_LIBRARY_ID:
		_queue_tab(PLAYTOGETHER_TAB)
		return
	if library_id == PLAYSTATION_LIBRARY_ID:
		_chiaki_watch.mark_loaded()
		_chiaki_rescanning = false
		_queue_tab(APPS_TAB)
		return
	if library_id == RETROARCH_LIBRARY_ID:
		_retroarch_watch.mark_loaded()
		_retroarch_rescanning = false
		_queue_tab(APPS_TAB)
		return
	if library_id == DESKTOP_LIBRARY_ID:
		_queue_tab(APPS_TAB)
		return
	if library_id != LIBRARY_ID:
		return
	_watch.mark_loaded()
	_rescanning = false
	for system in roms.SYSTEMS:
		_queue_tab(system)


## Leftovers of Valve's client, which the image no longer has: it wrote a desktop shortcut for each
## game it installed (~/.local/share/applications/<Game>.desktop, `steam steam://rungameid/<appid>`),
## and players' homes may keep them. OGUI's desktop library lists one beside our Steam library's entry
## for the same game, on the same card, which then launched through the shortcut, and Hades showed on
## Home twice, once without its cover (HW, KONKR Pocket FIT, 2026-10-21). Our library lists every Steam
## game, so the shortcut's entry is dropped as it arrives: one entry per Steam game, ours. Deferred:
## this runs inside LibraryManager's own signal.
func _drop_steam_shortcut(item: LibraryLaunchItem) -> void:
	if item._provider_id == DESKTOP_LIBRARY_ID and item.command == "steam" and SteamApps.appid_of(item.args) > 0:
		library_manager.remove_library_launch_item.call_deferred(DESKTOP_LIBRARY_ID, item.name)


## The image's own desktop apps (APP_DESKTOP_FILES) go on the Apps tab: their launch item gets
## APP_TAG as OGUI lists it. Called inside LibraryManager's signal; the tags are set again whole (a
## PackedStringArray property is a copy).
func _tag_app(item: LibraryLaunchItem) -> void:
	if item._provider_id != DESKTOP_LIBRARY_ID or not item.provider_app_id in APP_DESKTOP_FILES or APP_TAG in item.tags:
		return
	var tags := item.tags
	tags.append(APP_TAG)
	item.tags = tags


## Library items of one tab, sorted by name: the ROMs whose retroforge-roms launch item is tagged
## with the system, or for STEAM_TAB the Steam games, or for a store its games, or for APPS_TAB the
## games with a launch item tagged APP_TAG, whatever its library.
func _items_for(system: String) -> Array[LibraryItem]:
	if system == APPS_TAB:
		var apps: Array[LibraryItem] = []
		for item in library_manager.get_library_items():
			for launch in item.launch_items:
				if APP_TAG in launch.tags:
					apps.append(item)
					break
		return apps
	var library := STEAM_LIBRARY_ID if system == STEAM_TAB else ("retroforge-" + system if system in STORE_TABS or system == PLAYTOGETHER_TAB else LIBRARY_ID)
	var items: Array[LibraryItem] = []
	for item in library_manager.get_library_items():
		var launch := item.get_launch_item(library)
		if launch and system in launch.tags:
			items.append(item)
	return items


## A tab's cards to build again (_tabs_pending). A tab asked for again before its turn is built once.
func _queue_tab(system: String) -> void:
	if not system in _tabs_pending:
		_tabs_pending.append(system)
	if _setup_done and not _tabs_building:
		_build_pending_tabs()


func _build_pending_tabs() -> void:
	_tabs_building = true
	_set_idle_pacing(_in_game)
	while not _tabs_pending.is_empty() and is_inside_tree():
		await _refresh_system(_tabs_pending.pop_front())
	_tabs_building = false
	_set_idle_pacing(_in_game)


## The tab's cards, CARDS_USEC_PER_FRAME a frame. Asked for again while building, it stops: the next
## build lists the tab as it is then.
func _refresh_system(system: String) -> void:
	var items := _items_for(system)
	# Remote Play first, before the Xbox catalog's games.
	if system == "xbox":
		for i in items.size():
			var launch := items[i].get_launch_item("retroforge-xbox")
			if launch != null and launch.provider_app_id == "remoteplay":
				items.push_front(items.pop_at(i))
				break
	if items.is_empty():
		if system in _tabs:
			tabs_state.remove_tab(_tab_text(system))
			_tabs.erase(system)
			_forget_cards()  # the tabs after it moved down one: the remembered cards are by position
		return
	if not system in _tabs:
		_tabs[system] = _make_tab()
		tabs_state.add_tab(_tab_text(system), _tabs[system]["tab"])
		if system == STEAM_TAB:
			_watch_steam_tab(_tabs[system]["tab"])
	var started := Time.get_ticks_msec()
	var tab: ScrollContainer = _tabs[system]["tab"]
	var grid: HFlowContainer = _tabs[system]["grid"]
	for child in grid.get_children():
		child.queue_free()
	var built := 0
	var frames := 0
	var chunk_started := Time.get_ticks_usec()
	for item in items:
		grid.add_child(_build_card(item, tab))
		built += 1
		if built < items.size() and Time.get_ticks_usec() - chunk_started >= CARDS_USEC_PER_FRAME:
			await get_tree().process_frame
			frames += 1
			if not is_inside_tree() or _tabs.get(system, {}).get("grid") != grid:
				return
			if system in _tabs_pending:
				logger.info("%s tab: asked again after %d of %d card(s); building it again" % [_tab_text(system), built, items.size()])
				return
			chunk_started = Time.get_ticks_usec()
	logger.info("%s tab: %d game(s), cards built in %d ms over %d frame(s)" % [_tab_text(system), items.size(), Time.get_ticks_msec() - started, frames + 1])
	_hook_search()
	_filter_tab(system)


## The Steam tab shown (picked, or the library opened on it): its games listed again in the
## background (library_steam.gd refresh_owned), so a game just bought shows.
func _watch_steam_tab(tab: Control) -> void:
	tab.visibility_changed.connect(func() -> void:
		if is_instance_valid(tab) and tab.is_visible_in_tree():
			steam.refresh_owned())


## OGUI's library search filters only its own grids (Installed, All Games): our tabs follow it too,
## the Xbox Cloud tab's tiles being on no other grid (OGUI 0071). A card shows while its name holds
## the search's text, case ignored, as library_menu.gd's _on_search.
func _hook_search() -> void:
	if _search_bar != null and is_instance_valid(_search_bar):
		return
	_search_bar = get_tree().get_first_node_in_group("global_search_bar")
	if _search_bar != null and _search_bar.has_signal("search_submitted"):
		_search_bar.search_submitted.connect(_on_search)


func _on_search(text: String) -> void:
	_search = text.to_lower()
	for system in _tabs:
		_filter_tab(system)


func _filter_tab(system: String) -> void:
	if not system in _tabs:
		return
	var grid: HFlowContainer = _tabs[system]["grid"]
	for card in grid.get_children():
		var item = card.get("library_item")
		card.visible = _search == "" or (item != null and str(item.name).to_lower().contains(_search))


func _tab_text(system: String) -> String:
	if system == STEAM_TAB:
		return "Steam"
	if system == PLAYTOGETHER_TAB:
		return "Play Together"
	if system == APPS_TAB:
		return "Apps"
	return STORE_TABS[system] if system in STORE_TABS else roms.SYSTEMS[system]["name"]


## Same node layout as the library menu's AllGamesTab: library_menu.gd focuses the first card of a
## tab through get_child(1).get_child(0), so ScrollerJoystick first, then MarginContainer > grid.
func _make_tab() -> Dictionary:
	var tab := ScrollContainer.new()
	tab.visible = false
	tab.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	tab.add_child(scroller_scene.instantiate())
	var margin := MarginContainer.new()
	margin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	margin.size_flags_vertical = Control.SIZE_EXPAND_FILL
	margin.add_theme_constant_override("margin_left", 15)
	margin.add_theme_constant_override("margin_top", 116)  # a lifted card clears the top bar (OGUI 0125)
	margin.add_theme_constant_override("margin_right", 15)
	tab.add_child(margin)
	var grid := HFlowContainer.new()
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	grid.add_theme_constant_override("h_separation", 26)
	grid.add_theme_constant_override("v_separation", 16)
	grid.alignment = FlowContainer.ALIGNMENT_CENTER
	margin.add_child(grid)
	return {"tab": tab, "grid": grid}


## As library_menu.gd's _build_card: pressing the card opens OGUI's game launch menu. Its art is
## not awaited: the card goes in the grid at once and its texture lands when ready, so cards whose
## card image must be composed (boxart_retroforge.gd, on worker threads) build in parallel instead
## of one after another (300 new cards: 15.9 s one by one on the ACE, 2026-10-17).
## A focused card scrolls its tab to it, as library_menu.gd does for its own tabs: without that the
## Steam tab left the focused card below the screen's edge.
func _build_card(item: LibraryItem, tab: ScrollContainer) -> Control:
	var card = card_scene.instantiate()
	card.set_library_item(item)
	var on_button_up := func():
		launcher_state.data = {"item": item}
		menu_state_machine.push_state(launcher_state)
	card.button_up.connect(on_button_up)
	card.focus_entered.connect(_scroll_to_card.bind(card, tab))
	card.focus_entered.connect(_remember_card.bind(card, tab))
	return card


## Settings > Stores, where Steam's sign-in is (store_settings.gd): opened by an Install while
## signed out.
func _open_stores() -> void:
	if not (_stores_page and _stores_page.open()):
		logger.warn("no Settings > Stores to open for Steam's sign-in")


## The card goes in library_menu.gd's _current_selection, as its own cards do (_on_focus_updated),
## which it focuses again when the library is back from a game's page: without it, B from a game
## on the Steam tab put the focus, and the tab's scroll, back on its first game (Air X, 2026-12-10).
## By the tab's position, as the library menu keeps it.
func _remember_card(card: Control, tab: ScrollContainer) -> void:
	var menu := _library_menu(tab)
	if menu:
		(menu.get("_current_selection") as Dictionary)[tab.get_index()] = card


func _forget_cards() -> void:
	for system in _tabs:
		var menu := _library_menu(_tabs[system]["tab"])
		if menu:
			(menu.get("_current_selection") as Dictionary).clear()
			return


## The library menu (library_menu.gd) a tab of ours is in: the first node above it keeping
## _current_selection.
func _library_menu(tab: Node) -> Node:
	var node := tab.get_parent()
	while node and not "_current_selection" in node:
		node = node.get_parent()
	return node


## library_menu.gd's _on_focus_updated: a smooth scroll that puts the card a third of its height
## from the top, except while touch or the mouse is in use.
## Within 500 ms of a touch only (OGUI patch 0028's InputManager.pointer_recent): the touch count
## stayed above zero after a release it never saw, and the tab stopped following the D-pad for good.
func _scroll_to_card(card: Control, tab: ScrollContainer) -> void:
	var input_manager := get_tree().get_first_node_in_group("input_manager")
	if input_manager and input_manager.has_method("pointer_recent"):
		if input_manager.pointer_recent():
			return
	elif input_manager and ((input_manager as InputManager).current_touches > 0 or Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)):
		return
	if _scroll_tween:
		_scroll_tween.kill()
	_scroll_tween = get_tree().create_tween()
	_scroll_tween.tween_property(tab, "scroll_vertical", card.position.y - card.size.y / 3, 0.25)


## Quick bar > Hardware: the board's battery, temperatures, fan, clocks and backlight, read from the standard tree /run/retroforge/hw that /usr/lib/retroforge/hw-map resolves from
## the board profile -- the one path every board exposes them at, so this card has no per-board
## code. Rows the map did not resolve stay hidden.
func _add_hardware_card() -> void:
	var card = load(plugin_base.path_join("hardware_card.gd")).new()
	card.setup(plugin_base)
	var icon := load("res://assets/ui/icons/battery-full.svg") as Texture2D
	# Straight to the quick bar with an explicit title, NOT Plugin.add_to_quick_bar: that passes no
	# title, so add_child_menu falls back to find_child("SectionLabel") and frees what it finds,
	# which on a code-built card either throws on null or frees a live node (OGUI SIGSEGV, Air X).
	var qb := get_tree().get_first_node_in_group("quick-bar")
	if not qb:
		card.free()
		logger.warn("OGUI quick bar not found; no Hardware card")
		return
	qb.add_child_menu(card, icon, null, "Hardware")
	_hardware_card = card
	logger.info("Quick bar > Hardware added")


## Settings > Display: Game resolution and Reduced UI resolution (display_settings.gd), then the
## refresh rates (screen_controls.gd, which also has the quick settings menu's) and panel calibration
## (panel_settings.gd); and a game's upscaling, in the quick bar (upscaling.gd). The stored choices
## (or the board profile's defaults) are applied at startup whether or not the menu exists.
func _apply_render_mode() -> void:
	_display = load(plugin_base.path_join("display_settings.gd")).new()
	_display.apply_all(get_tree())
	if _display.attach():
		logger.info("Settings > Display: game resolution added")
	else:
		logger.warn("OGUI display settings layout not found; resolution settings not shown")
	# Here, before settings_layout.gd adds the Screensaver section before Effects: last in Screen.
	_screens = load(plugin_base.path_join("screen_controls.gd")).new().setup(get_tree())
	if not _screens.attach():
		logger.warn("OGUI quick settings and display settings layouts not found; no refresh rate rows")
	_screens.rates_changed.connect(_on_refresh_rate_changed)
	_upscaling = load(plugin_base.path_join("upscaling.gd")).new().setup(get_tree())
	if not _upscaling.attach():
		logger.warn("OGUI performance card layout not found; no Upscaling rows")
	_panel = load(plugin_base.path_join("panel_settings.gd")).new().setup(get_tree())
	_panel.screens = _screens
	if not _panel.attach():
		logger.warn("OGUI display settings layout not found; no Refresh rate or Panel calibration rows")


## OpenGamepadUI runs in Godot's low-processor mode, which draws only when something changed --
## the reason the idle shell costs nothing. It also paces animations: menu and card transitions
## reached the screen at ~35 fps on the Air X however cheap each frame was, and at 60+ with the
## mode off. So for INPUT_BOOST_SECS after every input event the mode is off (transitions run at
## the display rate), then back on (the idle shell draws nothing again).
func _setup_input_boost() -> void:
	_boost_timer = Timer.new()
	_boost_timer.one_shot = true
	_boost_timer.wait_time = INPUT_BOOST_SECS
	_boost_timer.timeout.connect(func(): OS.low_processor_usage_mode = true)
	add_child(_boost_timer)
	# After QUIET_AFTER_SECS without input the menus slow to IDLE_SLEEP_QUIET_USEC (_set_idle_pacing).
	_quiet_timer = Timer.new()
	_quiet_timer.one_shot = true
	_quiet_timer.wait_time = QUIET_AFTER_SECS
	_quiet_timer.timeout.connect(func() -> void:
		_quiet = true
		_set_idle_pacing(_in_game))
	add_child(_quiet_timer)
	_quiet_timer.start()
	if _library_refresh != null:
		_library_refresh.refresh_started.connect(func() -> void: _set_idle_pacing(_in_game))
		_library_refresh.refresh_completed.connect(func() -> void: _set_idle_pacing(_in_game))
	# Idle main-loop pacing. In low-processor mode Godot still wakes every
	# low_processor_usage_mode_sleep_usec (6.9 ms by default, ~145 times a second) and runs every
	# node's _process -- OGUI's main thread cost ~13% of a core on the Air X doing nothing. 16.7 ms
	# in the menus keeps a 60 Hz input response; 50 ms while a game covers the shell, where the
	# shell only has to notice the Guide button. Input still switches to full rate (above).
	var in_game_state := load("res://assets/state/states/in_game.tres") as State
	in_game_state.state_entered.connect(func(_from): _set_in_game(true))
	in_game_state.state_exited.connect(func(_to): _set_in_game(false))
	_set_idle_pacing(false)
	# After PowerSaver's own handler (connected when OGUI started), which puts OGUI's cap back on undim.
	get_tree().root.window_input.connect(_keep_frame_cap)
	launch_manager.app_launched.connect(_on_running_changed)
	launch_manager.app_stopped.connect(_on_running_changed)
	# The gamepad reaches OGUI as InputPlumber D-Bus signals, which OGUI turns into a chain of
	# Godot input events, one main-loop pass per hop (Guide -> ogui_guide -> ogui_menu -> state).
	# OGUI marks those events handled, so _input below never sees them and every hop slept the
	# full idle pace -- the in-game menu took ~200 ms of sleeping to open (Air Y, 2026-10-11).
	# Boost from the signal itself: the pass that receives it no longer sleeps.
	for device in input_plumber.get_composite_devices():
		_watch_input_plumber(device)
	input_plumber.composite_device_added.connect(_watch_input_plumber)


func _watch_input_plumber(device) -> void:
	for target in device.dbus_devices:
		if not target.input_event.is_connected(_on_input_plumber_event):
			target.input_event.connect(_on_input_plumber_event)


## Runs inside InputPlumberInstance.process(), which is bound while it emits: nothing here may
## reach code that calls back into it. The pointer park injects an input event (every _input
## handler runs), so it goes after process() returns.
func _on_input_plumber_event(event: String, value: float) -> void:
	_boost()
	if _touch_keyboard:
		_touch_keyboard.pointer_left.call_deferred()
	if event == "ui_guide" and value == 1.0 and _overlay:
		_overlay.expect_ui()


## The in-game state is current only while the game has the foreground: opening the quick bar
## or the in-game menu over it pushes another state (state_exited), closing it re-enters.
func _set_in_game(in_game: bool) -> void:
	_in_game = in_game
	_set_idle_pacing(in_game)
	if _display:
		_display.set_backgrounded(in_game)
	if _overlay:
		_overlay.set_in_game(in_game)


const IDLE_SLEEP_MENU_USEC := 16666
const IDLE_SLEEP_IN_GAME_USEC := 50000
## The menus untouched for QUIET_AFTER_SECS: every main-loop pass runs every node's _process (the Rust
## core's managers among them, each entered through a lock), ~1.9 ms a pass on the Air X, so the idle
## home screen cost ~115 ms of CPU a second at 60 passes (2026-12-04). At 30 the first press after a
## quiet spell waits at most 33 ms more; that press (_boost) brings the menu pace straight back.
const IDLE_SLEEP_QUIET_USEC := 33333
const QUIET_AFTER_SECS := 5.0
## While cards are built (our tabs, and OGUI's Installed and All Games): they are built for up to 8 ms a
## frame, so an idle pace between frames was most of the wait. Not over a game.
const IDLE_SLEEP_BUILDING_USEC := 1000
var _library_refresh = load("res://core/ui/card_ui/library/library_refresh_state.tres")

## A launch enters the in-game state at once, but the game covers the shell only once OGUI's loading
## screen is down (patch 0043): until then it is on screen with its spinner turning, which the
## in-game pace held to ~20 uneven frames a second (Air X). The menu pace lasts until it goes.
func _set_idle_pacing(in_game: bool) -> void:
	if not _loading_screen:
		_loading_screen = get_tree().root.find_child("GameLoading", true, false) as CanvasItem
		if _loading_screen:
			_loading_screen.visibility_changed.connect(func() -> void: _set_idle_pacing(_in_game))
	var loading := _loading_screen != null and _loading_screen.is_visible_in_tree()
	var usec := IDLE_SLEEP_IN_GAME_USEC if in_game and not loading else IDLE_SLEEP_MENU_USEC
	if _quiet and not in_game and not loading:
		usec = IDLE_SLEEP_QUIET_USEC
	if not in_game and (_tabs_building or (_library_refresh != null and _library_refresh.is_refreshing)):
		usec = IDLE_SLEEP_BUILDING_USEC
	OS.low_processor_usage_mode_sleep_usec = usec
	_frame_cap = _pick_frame_cap(usec == IDLE_SLEEP_BUILDING_USEC)
	_keep_frame_cap()


## OGUI caps itself at 60 fps (general/max_fps, which no page offers), so its menus moved at 60 on a
## 120 or 144 Hz panel. The cap also outlasts the building pace, Godot sleeping for the longer of the two:
## seven library tabs took 1.95 s to build, and 1.2 s without it (Pocket Max, 144 Hz, 2026-12-22).
## So: the panel's rate, and no cap while cards are built. A running game keeps OGUI's own cap, the
## shell over it being drawn with the game's GPU time; so does a cap set by hand.
const OGUI_MAX_FPS := 60
## PowerSaver's cap while the screen is dimmed: left alone.
const OGUI_DIMMED_FPS := 10
var _frame_cap := OGUI_MAX_FPS


func _pick_frame_cap(building: bool) -> int:
	var own := _ogui_settings.get_value("general", "max_fps", OGUI_MAX_FPS) as int
	if own != OGUI_MAX_FPS or _in_game or not launch_manager.get_running().is_empty():
		return own
	if building:
		return 0
	return maxi(own, ceili(DisplayServer.screen_get_refresh_rate()))  # -1 when it is not known


## The menus' cap follows the refresh rate, once gamescope has switched and its X display says so.
func _on_refresh_rate_changed() -> void:
	await get_tree().create_timer(1.0).timeout
	_set_idle_pacing(_in_game)


func _keep_frame_cap(_event: InputEvent = null) -> void:
	if Engine.max_fps != _frame_cap and Engine.max_fps != OGUI_DIMMED_FPS:
		Engine.max_fps = _frame_cap


func _on_running_changed(_app: RunningApp) -> void:
	_set_idle_pacing.call_deferred(_in_game)


func _input(event: InputEvent) -> void:
	if _touch_keyboard:
		_touch_keyboard.note_input(event)
	if _boost_timer == null:
		return
	if event is InputEventMouseMotion and (event as InputEventMouseMotion).relative.length() < 1.0:
		return
	if event is InputEventJoypadMotion and absf((event as InputEventJoypadMotion).axis_value) < 0.2:
		return
	_boost()


func _boost() -> void:
	if _boost_timer == null:
		return
	OS.low_processor_usage_mode = false
	_boost_timer.start()
	if _quiet_timer:
		_quiet_timer.start()
	if _quiet:
		_quiet = false
		_set_idle_pacing(_in_game)
