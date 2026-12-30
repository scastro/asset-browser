extends RefCounted
## Finds files and whole folders with exactly the same contents, on a background thread. Only reads.
##
## Files of the same size are compared by a fingerprint of their first part, and if that matches too, by a
## fingerprint of everything. Fingerprints are kept, so a second search only reads what is new or changed.

signal finished(report: Dictionary)

const Catalog := preload("res://src/catalog.gd")
const Formats := preload("res://src/formats.gd")
const HEAD := 65536
const SAVE_MS := 30000
## Files the system leaves behind. They do not make two folders different.
const JUNK: Array[String] = ["thumbs.db", "desktop.ini", ".ds_store"]

var stop := false
var stage := ""
var done := 0
var total := 0

var _thread: Thread
var _roots: Array[String] = []
var _cache_path := ""
var _cache: Dictionary = {}     # path -> [size, modified, fingerprint of the first part, fingerprint of everything or ""]
var _seen: Dictionary = {}      # The cache for the files that exist now.
var _saved := 0
var _tree: Dictionary = {}      # folder -> { "files": [names], "folders": [names], "odd": true when something was skipped }
var _size: Dictionary = {}      # path -> size
var _print: Dictionary = {}     # path -> fingerprint of everything, only for files that have a twin
var _folder_print: Dictionary = {}
var _folder_size: Dictionary = {}
var _folder_count: Dictionary = {}


func start(roots: Array[String], cache_path: String) -> void:
	_roots = apart(roots)
	_cache_path = cache_path
	_thread = Thread.new()
	_thread.start(_run)


func wait() -> void:
	if _thread != null and _thread.is_started():
		_thread.wait_to_finish()


## Leaves out folders that lie inside another one, or every file in them would look like its own copy.
static func apart(roots: Array[String]) -> Array[String]:
	var kept: Array[String] = []
	for root in roots:
		var inside := false
		for other in roots:
			if other.to_lower() != root.to_lower() and (root.to_lower() + "/").begins_with(other.to_lower().trim_suffix("/") + "/"):
				inside = true
		if not inside and not kept.any(func(k: String) -> bool: return k.to_lower() == root.to_lower()):
			kept.append(root)
	return kept


func _run() -> void:
	var saved: Variant = Catalog._read(_cache_path)
	if saved is Dictionary:
		_cache = saved
	_saved = Time.get_ticks_msec()
	stage = "Listing files"
	for root in _roots:
		_list(root)
	stage = "Comparing files"
	_compare()
	var rows: Array = []
	if not stop:
		stage = "Comparing folders"
		rows = _rows()
	_save_cache(not stop)
	_done.call_deferred({"complete": not stop, "rows": rows})


func _done(report: Dictionary) -> void:
	wait()
	finished.emit(report)


func _list(folder: String) -> void:
	var dir := DirAccess.open(folder)
	if dir == null or stop:
		return
	dir.include_hidden = true
	var here := {"files": [], "folders": [], "odd": false}
	_tree[folder] = here
	for f in dir.get_files():
		if f.to_lower() in JUNK:
			continue
		var path := folder.path_join(f)
		var size := FileAccess.get_size(path)
		if dir.is_link(path) or size < 0:
			here["odd"] = true
			continue
		here["files"].append(f)
		_size[path] = size
		done += 1
	for d in dir.get_directories():
		# A link leads to files that are listed somewhere else already.
		if dir.is_link(folder.path_join(d)):
			here["odd"] = true
			continue
		here["folders"].append(d)
		_list(folder.path_join(d))


func _compare() -> void:
	var by_size: Dictionary = {}
	for path: String in _size:
		if _size[path] > 0:
			if not by_size.has(_size[path]):
				by_size[_size[path]] = []
			by_size[_size[path]].append(path)
	var first: Array = []
	for size: int in by_size:
		if by_size[size].size() > 1:
			first.append_array(by_size[size])
	first.sort()  # Folder by folder, which is much quicker on a spinning drive.
	done = 0
	total = first.size()
	var by_head: Dictionary = {}
	for path: String in first:
		if stop:
			return
		var known := _known(path)
		if known[2] == "":
			known[2] = fingerprint(path, HEAD)
			if known[2] != "" and _size[path] <= HEAD:
				known[3] = known[2]
		if known[2] != "":
			var key := "%d|%s" % [_size[path], known[2]]
			if not by_head.has(key):
				by_head[key] = []
			by_head[key].append(path)
		done += 1
		_save_sometimes()
	var second: Array = []
	for key: String in by_head:
		if by_head[key].size() > 1:
			second.append_array(by_head[key])
	second.sort()
	stage = "Comparing full contents"
	done = 0
	total = second.size()
	for path: String in second:
		if stop:
			return
		var known := _known(path)
		if known[3] == "":
			known[3] = fingerprint(path, -1, self)
		if known[3] != "":
			_print[path] = "%d|%s" % [_size[path], known[3]]
		done += 1
		_save_sometimes()


## What is known about a file from an earlier search, if it has not changed since.
func _known(path: String) -> Array:
	if _seen.has(path):
		return _seen[path]
	var modified := FileAccess.get_modified_time(path)
	var entry: Array = _cache.get(path, [])
	if entry.is_empty() or entry[0] != _size[path] or entry[1] != modified:
		entry = [_size[path], modified, "", ""]
	_seen[path] = entry
	return entry


## Fingerprint of the first "most" bytes, or of everything. Empty if it cannot be read or was stopped.
static func fingerprint(path: String, most: int = -1, owner: RefCounted = null) -> String:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return ""
	var left := file.get_length() if most < 0 else mini(most, file.get_length())
	var digest := HashingContext.new()
	digest.start(HashingContext.HASH_SHA256)
	while left > 0:
		if owner != null and owner.stop:
			return ""
		var part := file.get_buffer(mini(left, 1048576))
		if part.is_empty():
			return ""  # The drive went away half way.
		digest.update(part)
		left -= part.size()
	return digest.finish().hex_encode()


func _save_sometimes() -> void:
	if Time.get_ticks_msec() - _saved > SAVE_MS:
		_save_cache(false)
		_saved = Time.get_ticks_msec()


func _save_cache(all_seen: bool) -> void:
	var keep := _seen
	if not all_seen:
		keep = _cache.duplicate()
		keep.merge(_seen, true)
	Catalog._write(_cache_path, keep)


# --- From equal files to rows ---------------------------------------------------------------

## A row is { "id", "whole", "size", "count", "places": [ { "folder", "files": [paths] } ] }.
## "size" and "count" are for one place, so deleting one place frees that much.
func _rows() -> Array:
	for root in _roots:
		_measure(root)
	var rows: Array = []
	var covered: Dictionary = {}   # folders that a row of whole folders already speaks for
	var same: Dictionary = {}
	for folder: String in _folder_print:
		if _folder_print[folder] != "" and not folder in _roots and _folder_count[folder] > 0:
			if not same.has(_folder_print[folder]):
				same[_folder_print[folder]] = []
			same[_folder_print[folder]].append(folder)
	var groups: Array = same.values().filter(func(g: Array) -> bool: return g.size() > 1)
	groups.sort_custom(func(a: Array, b: Array) -> bool: return _folder_size[a[0]] > _folder_size[b[0]] or (_folder_size[a[0]] == _folder_size[b[0]] and a[0].length() < b[0].length()))
	for group: Array in groups:
		if group.all(func(f: String) -> bool: return _is_covered(f, covered)):
			continue
		group.sort()
		group = _not_nested(group)
		if group.size() < 2:
			continue
		for folder: String in group:
			covered[folder] = true
		rows.append({"id": "folder|" + _folder_print[group[0]], "whole": true, "size": _folder_size[group[0]], "count": _folder_count[group[0]],
			"places": group.map(func(f: String) -> Dictionary: return {"folder": f, "files": []})})
	rows.append_array(_file_rows(covered))
	rows.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["whole"] != b["whole"]:
			return a["whole"]
		return a["size"] * (a["places"].size() - 1) > b["size"] * (b["places"].size() - 1))
	return rows


## Works out what a folder holds. Its fingerprint is empty when anything in it is unique, was skipped or is a link.
func _measure(folder: String) -> void:
	var here: Dictionary = _tree.get(folder, {"files": [], "folders": [], "odd": true})
	var parts := PackedStringArray()
	var whole: bool = not here["odd"]
	var size := 0
	var count := 0
	for f: String in here["files"]:
		var path := folder.path_join(f)
		size += _size[path]
		count += 1 if _is_asset(f) else 0
		if _size[path] == 0:
			parts.append("f|%s|empty" % f)
		elif _print.has(path):
			parts.append("f|%s|%s" % [f, _print[path]])
		else:
			whole = false
	for d: String in here["folders"]:
		var path := folder.path_join(d)
		_measure(path)
		size += _folder_size[path]
		count += _folder_count[path]
		if _folder_print[path] == "":
			whole = false
		parts.append("d|%s|%s" % [d, _folder_print[path]])
	parts.sort()
	_folder_size[folder] = size
	_folder_count[folder] = count
	_folder_print[folder] = "\n".join(parts).sha256_text() if whole and not parts.is_empty() else ""


static func _is_covered(path: String, covered: Dictionary) -> bool:
	while path != "" and path != path.get_base_dir():
		if covered.has(path):
			return true
		path = path.get_base_dir()
	return false


## A folder cannot be a copy of something inside it.
static func _not_nested(folders: Array) -> Array:
	return folders.filter(func(f: String) -> bool:
		return not folders.any(func(o: String) -> bool: return o != f and f.begins_with(o + "/")))


## Equal files outside equal folders. Those shared by the same folders are put in one row.
func _file_rows(covered: Dictionary) -> Array:
	var same: Dictionary = {}
	for path: String in _print:
		if _is_asset(path):
			if not same.has(_print[path]):
				same[_print[path]] = []
			same[_print[path]].append(path)
	var rows: Dictionary = {}
	for mark: String in same:
		var paths: Array = same[mark]
		if paths.size() < 2 or paths.all(func(p: String) -> bool: return _is_covered(p.get_base_dir(), covered)):
			continue
		paths.sort()
		var folders: Array = paths.map(func(p: String) -> String: return p.get_base_dir())
		var spread := true
		for i in range(1, folders.size()):
			if folders[i] == folders[i - 1]:
				spread = false  # Two copies side by side need a tick box each.
		var key: String = "files|" + ("|".join(folders) if spread else mark)
		if not rows.has(key):
			rows[key] = {"id": key.sha256_text(), "whole": false, "size": 0, "count": 0, "places": []}
			for i in paths.size():
				rows[key]["places"].append({"folder": folders[i], "files": []})
		rows[key]["size"] += _size[paths[0]]
		rows[key]["count"] += 1
		for i in paths.size():
			rows[key]["places"][i]["files"].append(paths[i])
	return rows.values()


static func _is_asset(path: String) -> bool:
	var ext := path.get_extension().to_lower()
	return Formats.is_known(ext) or ext == "zip"
