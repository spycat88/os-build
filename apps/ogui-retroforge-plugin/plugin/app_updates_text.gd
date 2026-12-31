extends RefCounted
## The notification app_updates.gd posts, from `retroforge-emu updates`' answer
## ({"updates": {id: {"name", "installed", "latest"}}, "feed"}) and what it already announced
## (id -> version, kept in memory), and the texts of Apps > Updates (apps_page.gd), from the same
## answer. No OGUI types, so tests/test-plugin.sh runs it in a stock headless Godot.

const Credits := preload("credits.gd")
const MAX_NAMED := 3  # apps a toast names; more are "and N more"
## Apps > Updates' Check row before the first check of this shell.
const NOT_CHECKED := "Asks the RetroForge update server which installed apps have a newer version."


## The updates in `answer` whose version is not the one `announced` holds for that app, by id.
static func fresh(answer: Dictionary, announced: Dictionary) -> Dictionary:
	var updates = answer.get("updates")
	var out := {}
	if not updates is Dictionary:
		return out
	for id in updates.keys():
		var u = updates[id]
		if u is Dictionary and u.get("latest") is String and announced.get(id) != u["latest"]:
			out[id] = u
	return out


## The text for the updates fresh() picked; "" for none: nothing is posted. "Update available for
## Dolphin"; "Updates available for Azahar, Dolphin and PPSSPP"; past MAX_NAMED, "Updates available for
## Azahar, Dolphin, PPSSPP and 3 more". By name, in order.
static func text_for(updates: Dictionary) -> String:
	var names := []
	for u in updates.values():
		names.append(str(u.get("name", "")))
	if names.is_empty():
		return ""
	names.sort()
	if names.size() == 1:
		return "Update available for %s" % names[0]
	return "Updates available for %s" % names_text(names)


## "A and B", "A, B and C"; past MAX_NAMED names, the first MAX_NAMED and "N more", so a toast for a
## long list stays short enough to read while it is up.
static func names_text(names: Array) -> String:
	var shown := names.duplicate()
	if names.size() > MAX_NAMED:
		shown = names.slice(0, MAX_NAMED)
		shown.append("%d more" % (names.size() - MAX_NAMED))
	if shown.size() == 1:
		return str(shown[0])
	return ", ".join(PackedStringArray(shown.slice(0, -1))) + " and " + str(shown[-1])


## Apps > Updates: the ids of an answer's "updates", by app name (as the toast names them).
static func ids_by_name(updates: Dictionary) -> Array:
	var ids := updates.keys()
	ids.sort_custom(func(a, b): return str(updates[a].get("name", a)).naturalnocasecmp_to(str(updates[b].get("name", b))) < 0)
	return ids


## Apps > Updates: one app's row under its name, the version it is on and the one it goes to:
## "From 2509 to 2512".
static func change_text(u: Dictionary) -> String:
	return "From %s to %s" % [_v(u.get("installed")), _v(u.get("latest"))]


## Apps > Updates: the Check row's text after a check at `at` (the clock, "15:02"). `feed` is the
## answer's: "fresh" (the server answered), "cached" (it did not: its last answer, kept on the device),
## null (neither: only the updates an OTA brought are known), or "failed" (`retroforge-emu updates`
## itself failed: nothing is known).
static func check_text(feed, count: int, at: String) -> String:
	var found := "Every app is up to date"
	if count > 0:
		found = "1 update found" if count == 1 else "%d updates found" % count
	match str(feed):  # null is "<null>"
		"fresh":
			return "%s. Checked at %s." % [found, at]
		"cached":
			return "%s. The update server could not be reached at %s: this is its last answer." % [found, at]
		"failed":
			return "Could not check for updates at %s." % at
	if count == 0:
		return "The update server could not be reached at %s: check the network connection." % at
	return "%s. The update server could not be reached at %s." % [found, at]


## Apps > Updates > Update all, when it is done: "3 apps updated", "2 of 3 apps updated".
static func update_all_text(done: int, total: int) -> String:
	if done == total:
		return "1 app updated" if total == 1 else "%d apps updated" % total
	return "%d of %d apps updated" % [done, total]


static func _v(tag) -> String:
	return Credits.version_text(str(tag)) if tag != null else "?"
