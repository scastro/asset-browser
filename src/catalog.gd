extends RefCounted
## Everything the app remembers: sources, packages, and what it learned about each asset.
##
## Kept in the app's own data folder. A light index is always in memory, and the cards of a
## package are read only when needed, so a catalog of 200,000 assets opens quickly.

signal changed

const Formats := preload("res://src/formats.gd")
const Scanner := preload("res://src/scanner.gd")
const VERSION := 1
const KEEP_LOADED := 40

var home: String
var sources: Array = []     # { "id", "name", "path", "scanned", "rules", "unpacked" }. "scanned" is false until a first scan has finished.
var packages: Array = []    # light entries, see _light()
var overrides: Dictionary = {}  # "source id|asset key" -> { "cols", "rows", "fps", "still" }

## What the person corrected about packages: source id -> { "places": folder or zip -> package path,
## "names": package path -> name }. Every scan follows it.
var edits: Dictionary = {}

var text_stale := true  # The plain text copy is older than the catalog. Saved, so closing early is noticed.
var revision := 0       # Goes up whenever the text copy needs writing again.

var closing := false    # Tells background work to stop.

var _loaded: Dictionary = {}    # package id -> full package
var _order: Array[String] = []
var _dirty: Dictionary = {}


func _init(folder: String = "user://catalog") -> void:
	home = folder
	DirAccess.make_dir_recursive_absolute(home.path_join("packages"))
	DirAccess.make_dir_recursive_absolute(home.path_join("thumbs"))
	var data: Variant = _read(home.path_join("index.bin"))
	if data is Dictionary and data.get("version", 0) == VERSION:
		sources = data["sources"]
		packages = data["packages"]
		text_stale = data.get("text_stale", true)
		for s: Dictionary in sources:
			if not s.has("scanned"):
				s["scanned"] = packages.any(func(p: Dictionary) -> bool: return p["source"] == s["id"])
	var saved: Variant = _read(home.path_join("overrides.bin"))
	if saved is Dictionary:
		overrides = saved
	saved = _read(home.path_join("package_edits.bin"))
	if saved is Dictionary:
		edits = saved
	sweep()


static func key_of(card: Dictionary) -> String:
	return str(card["p"]) + "|" + str(card["z"])


func add_source(path: String) -> Dictionary:
	path = path.replace("\\", "/").trim_suffix("/")
	for s: Dictionary in sources:
		if s["path"] == path:
			return s
	var stamp := int(Time.get_unix_time_from_system() * 1000)
	while not source("%x" % stamp).is_empty():
		stamp += 1  # Two folders added at once still get ids of their own.
	var entry := {"id": "%x" % stamp, "name": path.get_file(), "path": path, "scanned": false}
	sources.append(entry)
	save_index()
	return entry


## Forgets a folder and everything saved about it. The folder itself is never touched.
func remove_source(id: String) -> void:
	for key: String in corrections_of(id):
		overrides.erase(key)
	_write(home.path_join("overrides.bin"), overrides)
	if edits.erase(id):
		_write(home.path_join("package_edits.bin"), edits)
	sources = sources.filter(func(s: Dictionary) -> bool: return s["id"] != id)
	_forget_packages(id)


## Forgets what the app worked out about a folder, so the next scan starts from nothing.
## The folder stays in the list, and so does everything the person set by hand.
func clear_source(id: String) -> void:
	var entry := source(id)
	for key in ["rules", "unpacked"]:
		entry.erase(key)
	entry["scanned"] = false
	_forget_packages(id)


## The images of a folder whose sprite sheet grid was set by hand.
func corrections_of(id: String) -> Array:
	return overrides.keys().filter(func(key: String) -> bool: return key.begins_with(id + "|"))


func _forget_packages(id: String) -> void:
	var gone := packages.filter(func(p: Dictionary) -> bool: return p["source"] == id)
	packages = packages.filter(func(p: Dictionary) -> bool: return p["source"] != id)
	_text_changed()
	save_index()  # First, so a crash half way leaves spare files instead of broken entries.
	for p: Dictionary in gone:
		_loaded.erase(p["id"])
		_dirty.erase(p["id"])
		DirAccess.remove_absolute(_file(p["id"]))
	# Moving the thumbnails aside is instant. Deleting thousands of files is left to a thread.
	var thumbs := home.path_join("thumbs")
	if DirAccess.dir_exists_absolute(thumbs.path_join(id)):
		DirAccess.rename_absolute(thumbs.path_join(id), thumbs.path_join("old_%d" % Time.get_ticks_usec()))
	sweep()
	changed.emit()


## Deletes thumbnail folders that belong to no source, in the background.
func sweep() -> void:
	var thumbs := home.path_join("thumbs")
	var spare: Array[String] = []
	for folder in DirAccess.get_directories_at(thumbs):
		if source(folder).is_empty():
			spare.append(thumbs.path_join(folder))
	if not spare.is_empty():
		WorkerThreadPool.add_task(func() -> void:
			for folder in spare:
				_wipe(folder))


func _wipe(folder: String) -> void:
	for f in DirAccess.get_files_at(folder):
		if closing:
			return  # The rest is swept the next time the app opens.
		DirAccess.remove_absolute(folder.path_join(f))
	for d in DirAccess.get_directories_at(folder):
		_wipe(folder.path_join(d))
	DirAccess.remove_absolute(folder)

func source(id: String) -> Dictionary:
	for s: Dictionary in sources:
		if s["id"] == id:
			return s
	return {}


func root_of(of: Dictionary) -> String:
	return str(source(of["source"]).get("path", ""))


## Where a package or asset is on the disk, written the way the system does. For things in a zip, that is the zip.
func disk_path(of: Dictionary, inside: String) -> String:
	var path := root_of(of).path_join(inside).trim_suffix("/")
	return path.replace("/", "\\") if OS.get_name() == "Windows" else path


## The source a path on the disk belongs to, and the path inside it: { "source", "p" }. Empty if there is none.
func place_of(path: String) -> Dictionary:
	var best: Dictionary = {}
	var longest := -1
	for s: Dictionary in sources:
		var root: String = s["path"]
		if root.length() > longest and (path == root or path.begins_with(root + "/")):
			longest = root.length()
			best = {"source": s["id"], "p": path.trim_prefix(root).trim_prefix("/")}
	return best


## A card to picture a file or folder with, as [package id, card index]. Empty if the catalog has none.
func card_at(path: String, folder: bool) -> Array:
	var at := place_of(path)
	if at.is_empty():
		return []
	var inside: String = at["p"]
	var owner_entry: Dictionary = {}
	for entry: Dictionary in packages:
		var own: String = entry["path"]
		if entry["source"] != at["source"] or entry.get("missing", false):
			continue
		if folder and entry["cover"] >= 0 and (own == inside or own.begins_with(inside + "/")):
			return [entry["id"], entry["cover"]]
		if (own == "" or inside.begins_with(own + "/")) and own.length() >= str(owner_entry.get("path", "")).length():
			owner_entry = entry
	if owner_entry.is_empty():
		return []
	var cards: Array = package(owner_entry["id"])["cards"]
	for i in cards.size():
		var p: String = cards[i]["p"]
		if (p == inside or (folder and p.begins_with(inside + "/"))) and cards[i]["k"] != Formats.Kind.UNSUPPORTED:
			return [owner_entry["id"], i]
	return []


## True when a folder is a package or has packages in it, so it is not just a part of one.
func holds_package(path: String) -> bool:
	var at := place_of(path)
	return not at.is_empty() and packages.any(func(p: Dictionary) -> bool:
		return p["source"] == at["source"] and (p["path"] == at["p"] or str(p["path"]).begins_with(str(at["p"]) + "/")))


## After the app itself deleted copies, their entries go too, instead of being reported as missing.
## "gone" holds the paths of deleted files and folders in lower case.
func forget_deleted(gone: Dictionary) -> void:
	var empty: Array = []
	for entry: Dictionary in packages.duplicate():
		if not entry.get("missing", false) and entry["gone"] == 0:
			continue
		var root := root_of(entry)
		var full := package(entry["id"])
		var left: Array = full["cards"].filter(func(c: Dictionary) -> bool:
			return not ((entry.get("missing", false) or c.get("gone", false)) and _was_deleted(root.path_join(c["p"]), gone)))
		if left.size() == full["cards"].size():
			continue
		if left.is_empty():
			empty.append(entry["id"])
		else:
			_keep_cards(entry["id"], full, left)
	if not empty.is_empty():
		remove_packages(empty)


static func _was_deleted(path: String, gone: Dictionary) -> bool:
	path = path.to_lower()
	while path != "" and path != path.get_base_dir():
		if gone.has(path):
			return true
		path = path.get_base_dir()
	return false


## A sprite sheet that was corrected by hand stays corrected in the copy that is left.
func move_corrections(from: Dictionary, to: Dictionary) -> void:
	var changed_any := false
	for key: String in corrections_of(from["source"]):
		var inside := key.trim_prefix(str(from["source"]) + "|")
		var path := inside.get_slice("|", 0)
		if path == from["p"] or path.begins_with(str(from["p"]) + "/"):
			var other := "%s|%s%s|%s" % [to["source"], to["p"], path.trim_prefix(from["p"]), inside.get_slice("|", 1)]
			if not overrides.has(other):
				overrides[other] = overrides[key]
			overrides.erase(key)
			changed_any = true
	if changed_any:
		_write(home.path_join("overrides.bin"), overrides)


func is_online(id: String) -> bool:
	return DirAccess.dir_exists_absolute(str(source(id).get("path", "?")))


## Signatures from the last scan, so the scanner can skip packages that did not change.
func known(source_id: String) -> Dictionary:
	var result: Dictionary = {}
	for p: Dictionary in packages:
		if p["source"] == source_id and not p.get("missing", false):
			result[p["path"]] = p["sig"]
	return result


## Adds new and changed packages while a scan is still running, and saves them straight away,
## so closing the app half way loses nothing. Returns { "added", "updated" } counts.
func store_batch(source_id: String, batch: Array) -> Dictionary:
	var tally := {"added": 0, "updated": 0}
	var first_time: bool = not source(source_id).get("scanned", false)
	var at: Dictionary = {}
	for i in packages.size():
		at[packages[i]["id"]] = i
	for full: Dictionary in batch:
		full["source"] = source_id
		full["id"] = (source_id + "/" + str(full["path"])).md5_text()
		full["name"] = edits_of(source_id)["names"].get(full["path"], full["name"])
		var is_new := not at.has(full["id"])
		if is_new:
			tally["added"] += 1
		else:
			_carry_over(package(full["id"]), full)
			tally["updated"] += 1
		_loaded.erase(full["id"])
		_dirty.erase(full["id"])
		_write(_file(full["id"]), full)
		var fresh := _light(full)
		fresh["new"] = is_new and not first_time
		if is_new:
			at[full["id"]] = packages.size()
			packages.append(fresh)
		else:
			packages[at[full["id"]]] = fresh
	packages.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["name"]).naturalnocasecmp_to(b["name"]) < 0)
	_text_changed()
	save_index()
	changed.emit()
	return tally


## Closes a scan and returns how many packages went missing since the last one.
## Things that are gone from the disk are marked missing, never removed without asking.
func finish_scan(source_id: String, report: Dictionary) -> int:
	var missing := 0
	var same: Dictionary = {}
	for path: String in report["same"]:
		same[path] = true
	# Only a scan that read everything can say what is gone. An empty answer means the
	# folder could not be read, not that everything was deleted.
	var trusted: bool = report["complete"] and not report["seen"].is_empty()
	# When the app itself has learned to divide folders better, old entries whose folder is still there
	# were merged into others. They are not missing, so they are dropped.
	var from := source(source_id)
	var redrawn: bool = trusted and from.get("rules", 0) != report["rules"]
	var merged: Array = []
	for p: Dictionary in packages:
		if p["source"] != source_id:
			continue
		if same.has(p["path"]):
			p["new"] = false
		elif trusted and not report["seen"].has(p["path"]) and not _in_unread(p["path"], report["unsure"]):
			if redrawn and _on_disk(str(from["path"]).path_join(p["path"])):
				merged.append(p["id"])
				continue
			if not p.get("missing", false):
				missing += 1
				_text_changed()
			p["missing"] = true
	if report["complete"] and not from.is_empty():
		from["scanned"] = true
		from["rules"] = report["rules"]
		from["unpacked"] = report["unpacked"]
	if not merged.is_empty():
		remove_packages(merged)
		return missing
	save_index()
	changed.emit()
	return missing


static func _on_disk(path: String) -> bool:
	return DirAccess.dir_exists_absolute(path) or FileAccess.file_exists(path)


static func _in_unread(path: String, unread: Array) -> bool:
	for folder: String in unread:
		if path == folder or path.begins_with(folder + "/"):
			return true
	return false

## Keeps thumbnails and notes for assets that are still there, and marks the ones that are gone.
func _carry_over(before: Dictionary, full: Dictionary) -> void:
	var keys: Dictionary = {}
	var names: Dictionary = {}
	for card: Dictionary in full["cards"]:
		keys[key_of(card)] = true
		names[str(card["k"]) + str(card["n"])] = true
	for card: Dictionary in before["cards"]:
		var k := key_of(card)
		if before["info"].has(k):
			full["info"][k] = before["info"][k]
		# A file that is still on the disk was not deleted. It went to another package.
		if not keys.has(k) and not names.has(str(card["k"]) + str(card["n"])) and not FileAccess.file_exists(root_of(full).path_join(card["p"])):
			var gone := card.duplicate()
			gone["gone"] = true
			full["cards"].append(gone)


# --- Packages corrected by hand -------------------------------------------------------------

func edits_of(source_id: String) -> Dictionary:
	return edits.get(source_id, {"places": {}, "names": {}})


func has_edits(id: String) -> bool:
	var entry := light(id)
	if entry.is_empty():
		return false
	var own := edits_of(entry["source"])
	return own["names"].has(entry["path"]) or own["places"].has(entry["path"]) or entry["path"] in own["places"].values()


func edit_count(source_id: String) -> int:
	return edits_of(source_id)["places"].size() + edits_of(source_id)["names"].size()


func _change_edits(source_id: String, places: Dictionary, names: Dictionary) -> void:
	edits[source_id] = {"places": places, "names": names}
	_write(home.path_join("package_edits.bin"), edits)


## The name a package has when nobody renamed it.
func plain_name(entry: Dictionary) -> String:
	return str(entry["path"]).get_file().trim_suffix(".zip") if entry["path"] != "" else str(source(entry["source"])["name"])


func rename_package(id: String, title: String) -> void:
	var full := package(id)
	var own := edits_of(full["source"]).duplicate(true)
	title = title.strip_edges()
	if title == "" or title == plain_name(full):
		title = plain_name(full)
		own["names"].erase(full["path"])
	else:
		own["names"][full["path"]] = title
	_change_edits(full["source"], own["places"], own["names"])
	full["name"] = title
	_keep([full], [])


## Puts packages into another one of the same source. Works at once, and the next check builds the cards anew.
func merge_packages(into: String, ids: Array) -> void:
	var full := package(into)
	var own := edits_of(full["source"]).duplicate(true)
	var gone: Array = []
	for id: String in ids:
		var other := package(id)
		if id == into or other["source"] != full["source"]:
			continue
		for place: String in own["places"]:
			if own["places"][place] == other["path"]:
				own["places"][place] = full["path"]
		own["places"][other["path"]] = full["path"]
		own["names"].erase(other["path"])
		full["cards"].append_array(other["cards"])
		full["info"].merge(other["info"])
		full["failed"].merge(other["failed"])
		gone.append(id)
	_change_edits(full["source"], own["places"], own["names"])
	_keep([full], gone)


## The folders and zips in a package that could be packages of their own, as [path, number of assets].
func parts_of(id: String) -> Array:
	var full := package(id)
	var count: Dictionary = {}
	for card: Dictionary in full["cards"]:
		var part: String = card["p"] if card["z"] != "" else str(card["p"]).get_base_dir()
		while part != "" and part != full["path"]:
			count[part] = count.get(part, 0) + 1
			part = part.get_base_dir()
			if not (part + "/").begins_with(str(full["path"]) + "/") and full["path"] != "" and not _is_merged_in(full, part):
				break  # Above a folder that was merged in. That is not part of this package.
	var parts: Array = count.keys().map(func(p: String) -> Array: return [p, count[p]])
	parts.sort_custom(func(a: Array, b: Array) -> bool: return str(a[0]).naturalnocasecmp_to(b[0]) < 0)
	return parts


func _is_merged_in(full: Dictionary, part: String) -> bool:
	var places: Dictionary = edits_of(full["source"])["places"]
	while part != "":
		if places.get(part, "") == full["path"] and part != full["path"]:
			return true
		part = part.get_base_dir()
	return false


## Makes folders or zips of a package into packages of their own.
func split_package(id: String, parts: Array) -> void:
	var full := package(id)
	var own := edits_of(full["source"]).duplicate(true)
	var fresh: Dictionary = {}   # path -> new package
	for part: String in parts:
		own["places"][part] = part
		fresh[part] = {"id": (str(full["source"]) + "/" + part).md5_text(), "source": full["source"], "path": part,
			"cards": [], "info": {}, "failed": {}, "cover": -1, "sig": ""}
		fresh[part]["name"] = own["names"].get(part, plain_name(fresh[part]))
	var stay: Array = []
	for card: Dictionary in full["cards"]:
		var home_part: String = card["p"]
		while home_part != "" and not fresh.has(home_part):
			home_part = home_part.get_base_dir()
		if home_part == "":
			stay.append(card)
			continue
		var to: Dictionary = fresh[home_part]
		to["cards"].append(card)
		for field in ["info", "failed"]:
			if full[field].has(key_of(card)):
				to[field][key_of(card)] = full[field][key_of(card)]
				full[field].erase(key_of(card))
	full["cards"] = stay
	full["cover"] = -1
	_change_edits(full["source"], own["places"], own["names"])
	var made: Array = fresh.values().filter(func(p: Dictionary) -> bool: return not p["cards"].is_empty())
	if stay.is_empty():
		_keep(made, [id])
	else:
		_keep(made + [full], [])


## Forgets every correction about a package. The next check divides the folder the way the app sees it.
func undo_edits(id: String) -> void:
	var entry := light(id)
	# Packages that were merged into this one are taken out first, so nothing looks deleted or new.
	var places: Dictionary = edits_of(entry["source"])["places"]
	var guests := places.keys().filter(func(p: String) -> bool: return places[p] == entry["path"] and p != entry["path"])
	if not guests.is_empty():
		split_package(id, guests)
		if light(id).is_empty():
			return
	var own := edits_of(entry["source"]).duplicate(true)
	for guest: String in guests:
		own["places"].erase(guest)
	own["names"].erase(entry["path"])
	for place: String in own["places"].keys():
		if place == entry["path"] or own["places"][place] == entry["path"]:
			own["places"].erase(place)
	_change_edits(entry["source"], own["places"], own["names"])
	var full := package(id)
	full["name"] = plain_name(full)
	_keep([full], [])


## Saves packages that were changed here, and drops those that went into others.
func _keep(full_packages: Array, gone: Array) -> void:
	for id: String in gone:
		_loaded.erase(id)
		_dirty.erase(id)
		DirAccess.remove_absolute(_file(id))
	var replaced: Array = gone + full_packages.map(func(f: Dictionary) -> String: return f["id"])
	var was: Dictionary = {}
	for p: Dictionary in packages:
		if p["id"] in replaced:
			was[p["id"]] = p
	packages = packages.filter(func(p: Dictionary) -> bool: return not p["id"] in replaced)
	for full: Dictionary in full_packages:
		full["sig"] = ""  # So the next check builds it again from the files.
		if full["cover"] < 0 or full["cover"] >= full["cards"].size():
			full["cover"] = Scanner._cover(full["cards"], full["path"])
		_dirty.erase(full["id"])
		_loaded[full["id"]] = full
		if not full["id"] in _order:
			_order.append(full["id"])
		_write(_file(full["id"]), full)
		var entry := _light(full)
		entry["new"] = was.get(full["id"], {}).get("new", false)
		packages.append(entry)
		source(full["source"])["rules"] = 0  # Old entries that are now part of others are dropped, not called missing.
	packages.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return str(a["name"]).naturalnocasecmp_to(b["name"]) < 0)
	_text_changed()
	save_index()
	changed.emit()


## The path of the package a file or folder belongs to, following corrections. "?" if there is none.
func home_of(source_id: String, path: String) -> String:
	var places: Dictionary = edits_of(source_id)["places"]
	var paths: Dictionary = {}
	for p: Dictionary in packages:
		if p["source"] == source_id:
			paths[p["path"]] = true
	while true:
		if places.has(path) and paths.has(places[path]):
			return places[path]
		if paths.has(path):
			return path
		if path == "":
			return "?"
		path = path.get_base_dir()
	return "?"


func missing_packages() -> Array:
	return packages.filter(func(p: Dictionary) -> bool: return p.get("missing", false))


## Removes packages from the catalog only. Files on disk are never touched.
func remove_packages(ids: Array) -> void:
	for id: String in ids:
		DirAccess.remove_absolute(_file(id))
		_loaded.erase(id)
		_dirty.erase(id)
	packages = packages.filter(func(p: Dictionary) -> bool: return not p["id"] in ids)
	_text_changed()
	save_index()
	changed.emit()


## Removes the entries of deleted files from one package.
func remove_gone_cards(id: String) -> void:
	var full := package(id)
	_keep_cards(id, full, full["cards"].filter(func(c: Dictionary) -> bool: return not c.get("gone", false)))


func _keep_cards(id: String, full: Dictionary, cards: Array) -> void:
	full["cards"] = cards
	full["cover"] = mini(full["cover"], cards.size() - 1)
	_write(_file(id), full)
	var entry := light(id)
	var flags := [entry.get("new", false)]
	entry.merge(_light(full), true)
	entry["new"] = flags[0]
	_text_changed()
	save_index()
	changed.emit()


## The full package: { "id", "source", "path", "name", "cards", "info", "failed", "cover" }.
func package(id: String) -> Dictionary:
	if _loaded.has(id):
		return _loaded[id]
	var data: Variant = _read(_file(id))
	var full: Dictionary = data if data is Dictionary else {"id": id, "source": "", "path": "", "name": "", "cards": [], "info": {}, "failed": {}, "cover": -1}
	_loaded[id] = full
	_order.append(id)
	while _order.size() > KEEP_LOADED:
		var oldest: String = _order.pop_front()
		if _dirty.has(oldest):
			_order.append(oldest)
			flush()
			break
		_loaded.erase(oldest)
	return full


## The full package without keeping it in memory, for reading all of them in a row.
func peek(id: String) -> Dictionary:
	if _loaded.has(id):
		return _loaded[id]
	var data: Variant = _read(_file(id))
	return data if data is Dictionary else {"cards": []}


func _text_changed() -> void:
	text_stale = true
	revision += 1


func light(id: String) -> Dictionary:
	for p: Dictionary in packages:
		if p["id"] == id:
			return p
	return {}


## Remembers thumbnail details for an asset: size, frames, clips, notes.
func learn(id: String, card: Dictionary, info: Dictionary) -> void:
	var full := package(id)
	full["info"][key_of(card)] = info
	_dirty[id] = true
	if full["failed"].erase(key_of(card)):
		_count_failed(id, full)  # It opens after all.


func fail(id: String, card: Dictionary, reason: String) -> void:
	var full := package(id)
	full["failed"][key_of(card)] = reason
	_dirty[id] = true
	_count_failed(id, full)


func _count_failed(id: String, full: Dictionary) -> void:
	var entry := light(id)
	if not entry.is_empty() and entry["failed"] != full["failed"].size():
		entry["failed"] = full["failed"].size()
		changed.emit()


func override_for(full: Dictionary, card: Dictionary) -> Dictionary:
	return overrides.get(str(full["source"]) + "|" + key_of(card), {})


func set_override(full: Dictionary, card: Dictionary, value: Dictionary) -> void:
	overrides[str(full["source"]) + "|" + key_of(card)] = value
	_write(home.path_join("overrides.bin"), overrides)


## "error", "empty" (nothing this version can show) or "ok".
static func state_of(entry: Dictionary) -> String:
	if entry["failed"] > 0:
		return "error"
	return "ok" if entry["models"] + entry["images"] + entry["animations"] > 0 else "empty"


func thumb_path(full: Dictionary, card: Dictionary) -> String:
	var name := (str(full["source"]) + "|" + key_of(card)).md5_text()
	return home.path_join("thumbs").path_join(str(full["source"])).path_join(name.left(2)).path_join(name + ".webp")


func flush() -> void:
	for id: String in _dirty:
		if _loaded.has(id):
			_write(_file(id), _loaded[id])
	if not _dirty.is_empty():
		save_index()
	_dirty.clear()


func save_index() -> void:
	_write(home.path_join("index.bin"), {"version": VERSION, "sources": sources, "packages": packages, "text_stale": text_stale})


func _light(full: Dictionary) -> Dictionary:
	var names := PackedStringArray()
	var kinds := PackedByteArray()
	var count: Array[int] = [0, 0, 0, 0]
	var gone := 0
	for card: Dictionary in full["cards"]:
		gone += 1 if card.get("gone", false) else 0
		names.append(str(card["n"]).to_lower())
		kinds.append(card["k"])
		count[card["k"]] += 1
	return {
		"id": full["id"], "source": full["source"], "path": full["path"], "name": full["name"], "cover": full["cover"],
		"models": count[Formats.Kind.MODEL], "images": count[Formats.Kind.IMAGE],
		"animations": count[Formats.Kind.SEQUENCE], "unsupported": count[Formats.Kind.UNSUPPORTED],
		"failed": full["failed"].size(), "sig": full["sig"], "gone": gone, "missing": false, "names": names, "kinds": kinds,
	}


func _file(id: String) -> String:
	return home.path_join("packages").path_join(id + ".bin")


static func _read(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open_compressed(path, FileAccess.READ, FileAccess.COMPRESSION_ZSTD)
	return f.get_var() if f != null else null


## Writes to a temporary file first, so a crash never leaves a half-written catalog.
static func _write(path: String, value: Variant) -> void:
	var f := FileAccess.open_compressed(path + ".new", FileAccess.WRITE, FileAccess.COMPRESSION_ZSTD)
	if f == null:
		push_error("Could not save " + path)
		return
	f.store_var(value)
	f.close()
	DirAccess.rename_absolute(path + ".new", path)
