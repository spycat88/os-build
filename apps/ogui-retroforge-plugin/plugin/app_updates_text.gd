extends RefCounted
## The notification app_updates.gd posts, from `retroforge-emu updates`' answer
## ({"updates": {id: {"name", "installed", "latest"}}, "feed"}) and what it already announced
## (id -> version, kept in memory). No OGUI types, so tests/test-plugin.sh runs it in a stock
## headless Godot.

const Credits := preload("credits.gd")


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


## The text for the updates fresh() picked; "" for none: nothing is posted.
static func text_for(updates: Dictionary) -> String:
	var fresh := updates.values()
	if fresh.is_empty():
		return ""
	if fresh.size() == 1:
		return "%s %s is available: Apps" % [str(fresh[0].get("name", "An app")),
			Credits.version_text(str(fresh[0].get("latest", "")))]
	fresh.sort_custom(func(a, b): return str(a.get("name", "")) < str(b.get("name", "")))
	var names := []
	for u in fresh:
		names.append(str(u.get("name", "")))
	if fresh.size() == 2:
		return "Updates for %s and %s are available: Apps" % names
	return "Updates for %d apps are available: Apps" % fresh.size()
