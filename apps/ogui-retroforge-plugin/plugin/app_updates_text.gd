extends RefCounted
## The notification app_updates.gd posts, from `retroforge-emu updates --announce`'s answer
## ({"updates": {id: {"name", "installed", "latest", "new"}}, "feed"}). No OGUI types, so
## tests/test-plugin.sh runs it in a stock headless Godot.

const Credits := preload("credits.gd")


## "" when no update is new (announced before, or none at all): nothing is posted.
static func text_for(answer: Dictionary) -> String:
	var updates = answer.get("updates")
	if not updates is Dictionary:
		return ""
	var fresh := []
	for id in updates.keys():
		var u = updates[id]
		if u is Dictionary and u.get("new", false) == true:
			fresh.append(u)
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
