extends RefCounted

## The player's Steam games, without Valve's client: steamcli (Settings > Stores) lists, installs and
## updates them, and retroforge-steam-direct starts one. No OGUI types, so
## tests/test-plugin.sh runs it in a stock headless Godot.
##
## Which games: `store steam games` (signed in to steamcli), else /usr/lib/retroforge/steam-library's
## installed ones from their app manifests; parse_library() takes either JSON. This file has what the
## plugin needs besides: how a game is launched, its install's state from its app manifest, its art
## (a cache an old client left, else Valve's CDN), and what a rescan depends on.

## A game is started by retroforge-steam-direct (`launch steam://rungameid/<appid>`). OGUI takes the game's
## Steam app id from that argument (LibraryLaunchItem.get_app_id): its window focus and gamescope's
## STEAM_GAME go by it.
const LAUNCHER := "/usr/bin/retroforge-steam-direct"
## StateFlags bits of an app manifest: fully installed (also while an update is pending), and the
## ones that say an install or update is still going (update required/running/paused/started,
## downloading, staging, committing).
const FULLY_INSTALLED := 4
const STILL_GOING := 2 | 256 | 512 | 1024 | 0x100000 | 0x200000 | 0x400000
## OGUI's BoxArtProvider.LAYOUT (GRID_PORTRAIT, GRID_LANDSCAPE, BANNER, LOGO) -> the client's files;
## the first of each is also the file's name on Valve's CDN. The client's newer cache names the
## portrait library_capsule.jpg (300x450, in a hashed folder): 19 of 161 games had only that one
## (Pocket FIT, 2026-10-29).
const ART := [
	["library_600x900.jpg", "library_600x900_2x.jpg", "library_capsule.jpg"],
	["header.jpg", "library_header.jpg"],
	["library_hero.jpg"],
	["logo.png"],
]
## Where Valve serves every app's library art (what the OGUI Steam plugin fetches too) under fixed
## names: what an app's own art URL (ART_KEYS) is not there for. Newer games keep theirs only in hashed
## folders, and old ones only as portrait.png, both elsewhere (28 of 165 games had no portrait here, Pocket FIT 2026-12-09).
const ART_CDN := "https://steamcdn-a.akamaihd.net/steam/apps"
## steamcli's art for a game (`apps list`'s "art", through `store steam games`), per OGUI layout as
## ART: URLs on Valve's CDN that app info and the store name, hashed folders and portrait.png included.
const ART_KEYS := ["portrait", "header", "hero", "logo"]
## s before art that could not be fetched is tried again.
const ART_RETRY := 86400
## OGUI's BANNER layout. A game Valve has no library hero for (Fable Anniversary, which has no logo
## either: Valve's app info lists only its capsules) gets, for its banner, the backdrop Valve makes for
## its store page out of the game's own art, under this fixed name on the same CDN, rather than the
## placeholder (user, 2026-12-18).
const BANNER := 2
const BACKDROP := "page_bg_generated_v6b.jpg"


## Steam's folder, where steamcli installs games: $XDG_DATA_HOME/Steam, else ~/.local/share/Steam.
static func steam_root() -> String:
	var data := OS.get_environment("XDG_DATA_HOME")
	if data == "":
		data = OS.get_environment("HOME").path_join(".local/share")
	return data.path_join("Steam")


## steam-library's JSON (or `store steam games`') -> [{"appid": int, "name": String, "installed": bool,
## "dir": String, "art": {ART_KEYS: url}}], the entries without an app id or a name dropped, art only its
## https URLs ({} without any); [] for anything that is not its JSON.
static func parse_library(text: String) -> Array:
	var parsed = JSON.parse_string(text)
	if not parsed is Dictionary or not parsed.get("games") is Array:
		return []
	var games := []
	for g in parsed["games"]:
		# JSON numbers come back as floats.
		if not g is Dictionary or not typeof(g.get("appid")) in [TYPE_INT, TYPE_FLOAT] or str(g.get("name", "")) == "":
			continue
		games.append({"appid": int(g["appid"]), "name": str(g["name"]), "installed": g.get("installed") == true,
				"dir": str(g.get("dir", "")), "art": _art_urls(g.get("art"))})
	return games


## The https URLs of a game's "art", by ART_KEYS.
static func _art_urls(art) -> Dictionary:
	var urls := {}
	if art is Dictionary:
		for key in ART_KEYS:
			var url = art.get(key)
			if url is String and url.begins_with("https://"):
				urls[key] = url
	return urls


## The art URL a game's launch metadata (library_steam.gd's: "art") has for an OGUI layout, or "".
static func art_url(metadata: Dictionary, kind: int) -> String:
	var art = metadata.get("art")
	if kind < 0 or kind >= ART_KEYS.size() or not art is Dictionary:
		return ""
	var url = art.get(ART_KEYS[kind], "")
	return url if url is String else ""


## Every "key" "value" line of a text VDF (an .acf is one) as [depth, key, value], depth counting
## the braces it sits in. Values are unescaped (\" and \\).
static func vdf_pairs(text: String) -> Array:
	var re := RegEx.create_from_string('^\\s*"([^"]+)"\\s+"((?:[^"\\\\]|\\\\.)*)"\\s*$')
	var pairs := []
	var depth := 0
	for line in text.split("\n"):
		var s := line.strip_edges()
		if s == "{":
			depth += 1
			continue
		if s == "}":
			depth -= 1
			continue
		var m := re.search(line)
		if m:
			pairs.append([depth, m.get_string(1), m.get_string(2).replace('\\"', '"').replace("\\\\", "\\")])
	return pairs


## Steam's library folders: its own root, then each "path" of steamapps/libraryfolders.vdf
## (an SD card, another drive), each once.
static func library_dirs(root: String) -> PackedStringArray:
	var dirs := PackedStringArray([root.trim_suffix("/")])
	var vdf := root.path_join("steamapps/libraryfolders.vdf")
	if not FileAccess.file_exists(vdf):
		return dirs
	for pair in vdf_pairs(FileAccess.get_file_as_string(vdf)):
		var path: String = pair[2].trim_suffix("/")
		if pair[0] == 2 and pair[1] == "path" and path != "" and not path in dirs:
			dirs.append(path)
	return dirs


## An app's install as its manifest says it, in any library folder: {"flags", "done", "total",
## "to_stage"}, the download's bytes done and to do and the bytes it writes to disk (0 when not
## downloading); {} while it has no manifest.
static func app_state(root: String, appid: int) -> Dictionary:
	for lib in library_dirs(root):
		var path := lib.path_join("steamapps/appmanifest_%d.acf" % appid)
		if not FileAccess.file_exists(path):
			continue
		var fields := {}
		for pair in vdf_pairs(FileAccess.get_file_as_string(path)):
			if pair[0] == 1 and pair[1] in ["StateFlags", "BytesDownloaded", "BytesToDownload", "BytesToStage"] and not fields.has(pair[1]):
				fields[pair[1]] = str(pair[2]).to_int()
		return {"flags": fields.get("StateFlags", 0), "done": fields.get("BytesDownloaded", 0),
				"total": fields.get("BytesToDownload", 0), "to_stage": fields.get("BytesToStage", 0)}
	return {}


## True once an install has ended: fully installed, nothing still going.
static func install_complete(flags: int) -> bool:
	return flags & FULLY_INSTALLED != 0 and flags & STILL_GOING == 0


## The Steam app a launch's arguments start (steam://rungameid/<appid>), or 0: our library's, a
## desktop shortcut an old Steam client wrote, the OGUI Steam plugin's.
static func appid_of(args: PackedStringArray) -> int:
	for arg in args:
		if arg.begins_with("steam://rungameid/"):
			var id := arg.trim_prefix("steam://rungameid/")
			return id.to_int() if id.is_valid_int() else 0
	return 0


static func launch_args(appid: int) -> PackedStringArray:
	return PackedStringArray(["launch", "steam://rungameid/%d" % appid])


## The art a Steam client cached for an app for an OGUI layout (a home it ran in), or "". Where it keeps it:
## librarycache/<appid>/<file>, or one folder further down (newer clients put some art under a
## hashed folder), or librarycache/<appid>_<file> (older clients).
static func art_path(root: String, appid: int, kind: int) -> String:
	if kind < 0 or kind >= ART.size():
		return ""
	var cache := root.path_join("appcache/librarycache")
	var app_dir := cache.path_join(str(appid))
	for file in ART[kind]:
		var direct := app_dir.path_join(file)
		if FileAccess.file_exists(direct):
			return direct
		if DirAccess.dir_exists_absolute(app_dir):
			for sub in DirAccess.get_directories_at(app_dir):
				if FileAccess.file_exists(app_dir.path_join(sub).path_join(file)):
					return app_dir.path_join(sub).path_join(file)
		var flat := cache.path_join("%d_%s" % [appid, file])
		if FileAccess.file_exists(flat):
			return flat
	return ""


## Where fetched art is kept: $XDG_CACHE_HOME/retroforge/steam-art, else ~/.cache/...
static func art_cache_dir() -> String:
	var cache := OS.get_environment("XDG_CACHE_HOME")
	if cache == "":
		cache = OS.get_environment("HOME").path_join(".cache")
	return cache.path_join("retroforge/steam-art")


## Where fetch_art keeps an app's art for a layout: cache_dir/<appid>/<the layout's file name>, or, for
## its own art URL, that name with the URL's hash in it (art Valve replaces comes down again).
static func fetched_path(cache_dir: String, appid: int, kind: int, url := "") -> String:
	if kind < 0 or kind >= ART.size() or appid <= 0:
		return ""
	var file: String = ART[kind][0]
	if url != "":
		file = "%s-%s.%s" % [file.get_basename(), url.md5_text().left(12), file.get_extension()]
	return cache_dir.path_join(str(appid)).path_join(file)


## Where fetch_art keeps an app's store-page backdrop (BACKDROP), or "".
static func backdrop_path(cache_dir: String, appid: int) -> String:
	return cache_dir.path_join(str(appid)).path_join(BACKDROP) if appid > 0 else ""


## A failure to reach the CDN is said once per run: offline, every card near the screen asks again.
static var _unreachable_said := false


## An app's art for a layout, kept at fetched_path(): from its own art URL (art_url) when it has one,
## else from Valve's CDN under the layout's fixed name. Its path, or "" when it could not be fetched.
## Only the CDN saying it has no such file (gone()) is not tried again for ART_RETRY, so a game without
## that art stays without it; a network failure or a busy server is tried again at the next ask. Only
## an image is kept (is_image): a Wi-Fi sign-in page answering for the CDN was art forever after. Once
## kept, the layout's other copies for the app go (drop_other_art). Each failure is said on stderr
## (OGUI's journal). With `backdrop`, the BANNER's stand-in instead (BACKDROP, at backdrop_path), from
## the CDN; nothing else is dropped for it. Blocks for the download: call it off the main thread.
## TEST SEAM: RETROFORGE_STEAM_ART_CDN (the fixed names' CDN).
static func fetch_art(cache_dir: String, appid: int, kind: int, url := "", backdrop := false) -> String:
	if backdrop and (kind != BANNER or url != ""):
		return ""
	var dest := backdrop_path(cache_dir, appid) if backdrop else fetched_path(cache_dir, appid, kind, url)
	if dest == "":
		return ""
	if url == "":
		var base := OS.get_environment("RETROFORGE_STEAM_ART_CDN")
		if base == "":
			base = ART_CDN
		url = "%s/%d/%s" % [base, appid, BACKDROP if backdrop else ART[kind][0]]
	var what := "app %d's %s (%s)" % [appid, (BACKDROP if backdrop else ART[kind][0]).get_basename(), url]
	return _download(dest, url, what, -1 if backdrop else kind)


## Whether a fresh mark says `dest` was answered missing (not asked again for ART_RETRY).
static func _marked(dest: String) -> bool:
	var mark := dest + ".missing"
	return FileAccess.file_exists(mark) and Time.get_unix_time_from_system() - FileAccess.get_modified_time(mark) < ART_RETRY


## Its mark that `dest` was answered missing, and the reason on stderr.
static func _mark_missing(dest: String, why: String) -> void:
	DirAccess.make_dir_recursive_absolute(dest.get_base_dir())
	var mark := FileAccess.open(dest + ".missing", FileAccess.WRITE)
	if mark:
		mark.close()
	printerr("RetroForge Steam art: no %s: not asked again for a day" % why)


## A network failure, said once per run.
static func _say_unreached(text: String) -> void:
	if not _unreachable_said:
		_unreachable_said = true
		printerr("RetroForge Steam art: " + text)


## `url` kept at `dest` as fetch_art keeps art (see there); `drop_kind` >= 0 drops that layout's other
## copies once it is kept.
static func _download(dest: String, url: String, what: String, drop_kind: int) -> String:
	if FileAccess.file_exists(dest):
		return dest
	if _marked(dest):
		return ""
	DirAccess.make_dir_recursive_absolute(dest.get_base_dir())
	# Its own part file: the background pass (prefetch_art) and a card can fetch the same art at once.
	var part := "%s.%d.part" % [dest, OS.get_thread_caller_id()]
	var answer := []
	var code := OS.execute("curl", ["-fsSL", "--max-time", "20", "-w", "%{http_code}", "-o", part, "--", url], answer)
	if code == 0 and FileAccess.file_exists(part) and FileAccess.get_size(part) > 0:
		if not is_image(part):
			DirAccess.remove_absolute(part)
			_say_unreached("%s is not an image (a Wi-Fi sign-in page?): not kept" % what)
			return ""
		DirAccess.rename_absolute(part, dest)
		DirAccess.remove_absolute(dest + ".missing")
		if drop_kind >= 0:
			drop_other_art(dest, drop_kind)
		return dest
	DirAccess.remove_absolute(part)
	if gone(code, "".join(answer).strip_edges()):
		_mark_missing(dest, "%s (curl exit %d)" % [what, code])
	else:
		_say_unreached("%s not fetched (curl exit %d): asked again next time" % [what, code])
	return ""


## SteamGridDB's API: art its community made, for the games Valve has no hero or logo for (Fable
## Anniversary had both in the old client's cache; Valve's CDN and app info have neither since,
## 2026-12-18; user decision: SteamGridDB). OGUI layout -> its kind of art and the query that picks
## a still image that is neither NSFW nor a joke (its best-voted first).
const SGDB_API := "https://www.steamgriddb.com/api/v2"
const SGDB_KINDS := {2: "heroes", 3: "logos"}
const SGDB_QUERY := "?types=static&nsfw=false&humor=false"
## Its API key: the player's own (a free account's, Preferences > API on steamgriddb.com) in
## $XDG_CONFIG_HOME/retroforge/steamgriddb.key, else the one the image ships
## (rootfs/lib-assemble-steamgriddb.sh). Without one, nothing is asked. TEST SEAM: sgdb_image_key.
static var sgdb_image_key := "/usr/share/retroforge/steamgriddb/key"


static func sgdb_key() -> String:
	var config := OS.get_environment("XDG_CONFIG_HOME")
	if config == "":
		config = OS.get_environment("HOME").path_join(".config")
	for path in [config.path_join("retroforge/steamgriddb.key"), sgdb_image_key]:
		if FileAccess.file_exists(path):
			var key := FileAccess.get_file_as_string(path).strip_edges()
			if RegEx.create_from_string("^[A-Za-z0-9]+$").search(key):
				return key
	return ""


## Where fetch_sgdb keeps an app's art for a layout: the fixed name with "-sgdb" in it (so a hero or
## logo Valve adds later drops it, drop_other_art), or "" for a layout SteamGridDB is not asked for.
static func sgdb_path(cache_dir: String, appid: int, kind: int) -> String:
	if appid <= 0 or not SGDB_KINDS.has(kind):
		return ""
	var file: String = ART[kind][0]
	return cache_dir.path_join(str(appid)).path_join("%s-sgdb.%s" % [file.get_basename(), file.get_extension()])


## Whether fetch_sgdb was told SteamGridDB has no such art for the app (its mark, fresh).
static func sgdb_marked(cache_dir: String, appid: int, kind: int) -> bool:
	var dest := sgdb_path(cache_dir, appid, kind)
	return dest != "" and _marked(dest)


## An app's hero or logo from SteamGridDB (SGDB_KINDS), kept at sgdb_path(): the API names its best,
## which is fetched as fetch_art fetches. "" when there is no key, no such art (marked as fetch_art
## marks: an answer with none, or a 404 for an app it does not know) or no answer. Blocks: call it off
## the main thread. TEST SEAM: RETROFORGE_STEAM_SGDB_API (the API's base).
static func fetch_sgdb(cache_dir: String, appid: int, kind: int) -> String:
	var dest := sgdb_path(cache_dir, appid, kind)
	if dest == "":
		return ""
	if FileAccess.file_exists(dest):
		return dest
	if _marked(dest):
		return ""
	var key := sgdb_key()
	if key == "":
		return ""
	var base := OS.get_environment("RETROFORGE_STEAM_SGDB_API")
	if base == "":
		base = SGDB_API
	var api := "%s/%s/steam/%d%s" % [base, SGDB_KINDS[kind], appid, SGDB_QUERY]
	var what := "app %d's SteamGridDB %s" % [appid, SGDB_KINDS[kind]]
	var answer := []
	var code := OS.execute("curl", ["-sSL", "--max-time", "20", "-H", "Authorization: Bearer " + key,
			"-w", "\n%{http_code}", "--", api], answer)
	var text := "".join(answer)
	var http := text.get_slice("\n", text.get_slice_count("\n") - 1).strip_edges()
	var body := text.left(text.rfind("\n"))
	# A 404 is an app it does not know (37: the file:// seam's missing file).
	if http == "404" or code == 37:
		_mark_missing(dest, what + " (not known to it)")
		return ""
	if code != 0 or not http in ["200", "000"]:
		_say_unreached("%s not asked (curl exit %d, HTTP %s): asked again next time" % [what, code, http])
		return ""
	var parsed = JSON.parse_string(body)
	if not parsed is Dictionary or not parsed.get("data") is Array:
		_say_unreached("%s: an answer that is not its JSON: asked again next time" % what)
		return ""
	for entry in parsed["data"]:
		var url = entry.get("url") if entry is Dictionary else null
		if url is String and (url.begins_with("https://") or url.begins_with("file://")):
			return _download(dest, url, what, kind)
	_mark_missing(dest, what + " (it has none)")
	return ""


## Whether a failed fetch means the CDN has no such file: an HTTP 403, 404 or 410 (curl exit 22), or the
## file:// test seam's missing file (37). Any other answer (a 429, a 5xx) is asked again, not for a day.
static func gone(curl_code: int, http_code: String) -> bool:
	return curl_code == 37 or (curl_code == 22 and http_code in ["403", "404", "410"])


## Whether fetch_art was told the app has no art for the layout under its fixed name (its mark, fresh).
static func marked_missing(cache_dir: String, appid: int, kind: int) -> bool:
	var mark := fetched_path(cache_dir, appid, kind) + ".missing"
	return FileAccess.file_exists(mark) and Time.get_unix_time_from_system() - FileAccess.get_modified_time(mark) < ART_RETRY


## Every listed game's banner and logo (LAYOUT BANNER, LOGO) fetched ahead, one at a time: OGUI asks
## for them only on the game page (and home's focused card), and without Valve's client, which kept
## every owned game's art, each page opened on a placeholder while its art downloaded (Air X,
## 2026-12-11; user: all in the background). Art already there or marked missing costs nothing; the
## pass stops at the first fetch that neither kept nor marked anything (offline). Blocks: call it off
## the main thread. A hero or logo Valve has none of comes from SteamGridDB (fetch_sgdb), and a banner
## neither has is the store page's backdrop (BACKDROP). How many it fetched.
const PREFETCH_KINDS := [2, 3]


static func prefetch_art(root: String, cache_dir: String, games: Array) -> int:
	var fetched := 0
	for game in games:
		var appid := int(game.get("appid", 0))
		if appid <= 0:
			continue
		var meta := {"art": game.get("art", {})}
		for kind in PREFETCH_KINDS:
			if art_path(root, appid, kind) != "":
				continue
			var url := art_url(meta, kind)
			var paths := [fetched_path(cache_dir, appid, kind, url), fetched_path(cache_dir, appid, kind),
					sgdb_path(cache_dir, appid, kind)]
			if paths.any(func(p: String) -> bool: return FileAccess.file_exists(p)):
				continue
			if url != "" and fetch_art(cache_dir, appid, kind, url) != "":
				fetched += 1
				continue
			if fetch_art(cache_dir, appid, kind) != "":
				fetched += 1
				continue
			if not FileAccess.file_exists(paths[1] + ".missing"):
				return fetched  # not reached: the cards ask again, and the next listing goes on
			if fetch_sgdb(cache_dir, appid, kind) != "":
				fetched += 1
				continue
			if sgdb_key() != "" and not sgdb_marked(cache_dir, appid, kind):
				return fetched
			var backdrop := backdrop_path(cache_dir, appid)
			if kind != BANNER or FileAccess.file_exists(backdrop):
				continue
			if fetch_art(cache_dir, appid, kind, "", true) != "":
				fetched += 1
			elif not FileAccess.file_exists(backdrop + ".missing"):
				return fetched
	return fetched


## Whether the file starts as a JPEG, PNG or WebP image does.
static func is_image(path: String) -> bool:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var head := f.get_buffer(12)
	if head.size() >= 3 and head[0] == 0xFF and head[1] == 0xD8 and head[2] == 0xFF:
		return true
	if head.size() >= 4 and head.slice(0, 4) == PackedByteArray([0x89, 0x50, 0x4E, 0x47]):
		return true
	return head.size() >= 12 and head.slice(0, 4).get_string_from_ascii() == "RIFF" \
		and head.slice(8, 12).get_string_from_ascii() == "WEBP"


## The layout's other copies of the app's art, once `kept` is: its fixed name, and other URLs' (art
## Valve replaced; each URL is kept under its own hash), which nothing reads again, and for a banner
## the backdrop that stood in for it (a hero Valve added since).
static func drop_other_art(kept: String, kind: int) -> void:
	var fixed: String = ART[kind][0]
	var hashed: String = fixed.get_basename() + "-"
	for file in DirAccess.get_files_at(kept.get_base_dir()):
		if file == kept.get_file() or file.ends_with(".part") or file.ends_with(".missing"):
			continue
		if file == fixed or file.begins_with(hashed) or (kind == BANNER and file == BACKDROP):
			DirAccess.remove_absolute(kept.get_base_dir().path_join(file))


## What a rescan depends on, for steam_watch.gd, as "path size mtime", sorted: the client's caches
## of the account's licenses and apps (a game bought elsewhere), libraryfolders.vdf, and every app
## manifest (steamcli rewrites one when an install starts, progresses and ends). The current client's
## app cache is a folder of 256 shards, each written aside and renamed in: the folder's own mtime
## moves with every one, so it counts by that (size 0) instead of 256 files every poll.
static func snapshot(root: String) -> PackedStringArray:
	var lines := PackedStringArray()
	for file in ["appcache/packageinfo.vdf", "appcache/appinfo.vdf", "steamapps/libraryfolders.vdf"]:
		var path := root.path_join(file)
		if FileAccess.file_exists(path):
			lines.append("%s %d %d" % [path, FileAccess.get_size(path), FileAccess.get_modified_time(path)])
	var shards := root.path_join("appcache/appinfo")
	if DirAccess.dir_exists_absolute(shards):
		lines.append("%s 0 %d" % [shards, FileAccess.get_modified_time(shards)])
	for lib in library_dirs(root):
		var apps := lib.path_join("steamapps")
		if not DirAccess.dir_exists_absolute(apps):
			continue
		for file in DirAccess.get_files_at(apps):
			if file.begins_with("appmanifest_") and file.ends_with(".acf"):
				var path := apps.path_join(file)
				lines.append("%s %d %d" % [path, FileAccess.get_size(path), FileAccess.get_modified_time(path)])
	lines.sort()
	return lines
