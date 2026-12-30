extends RefCounted
## The notification app_updates.gd posts, from `retroforge-emu updates`' answer
## ({"updates": {id: {"name", "installed", "latest"}}, "feed"}) and what it already announced
## (id -> version, kept in memory). No OGUI types, so tests/test-plugin.sh runs it in a stock
## headless Godot.

const MAX_NAMED := 3  # apps a toast names; more are "and N more"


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
