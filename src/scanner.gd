extends RefCounted
## Walks one source folder on a background thread and builds its packages.
## Read only: nothing here writes to the source.

## New and changed packages, sent every few seconds while the scan runs.
signal batch(packages: Array)
## Sent once at the end: { "complete", "lost", "seen", "same", "unsure", "rules" }. See _run().
signal finished(report: Dictionary)

## "sig" describes the files of a package. If it has not changed since last time, its cards are not rebuilt.
## Raise RULES when packages or cards are worked out differently, so existing catalogs are rebuilt.
const RULES := 5

const Formats := preload("res://src/formats.gd")
const Grouping := preload("res://src/grouping.gd")
const Loader := preload("res://src/asset_loader.gd")

## Folder names that describe contents, not a package.
const GENERIC: Array[String] = [
	"png", "jpg", "svg", "vector", "vectors", "psd", "ai", "eps", "fbx", "obj", "gltf", "glb", "dae", "models", "model",
	"mesh", "meshes", "textures", "texture", "materials", "material", "assets", "sprites", "sprite", "source", "sources",
	"samples", "sample", "previews", "preview", "unity", "animations", "animation", "skins", "characters", "objects", "tiles",
	"tileset", "backgrounds", "background", "props", "gui", "ui", "icons", "spritesheet", "sprite sheets", "sheets", "gif",
	"cdr", "demos", "parts", "other", "license", "fonts", "audio", "sounds", "unity package", "isometric", "limbs", "poses",
]

## A folder named only with these words and numbers also describes contents: "02-Walk", "PNG File", "set_01", "1-100".
const CONTENT_WORDS: Array[String] = [
	"png", "jpg", "svg", "psd", "ai", "eps", "fbx", "obj", "gltf", "glb", "dae", "gif", "vector", "file", "folder", "exported",
	"spine", "spine2d", "spriter", "sprite", "spritesheet", "sheet", "frame", "animation", "texture", "icon", "background", "bg", "set",
	"idle", "walk", "run", "jump", "attack", "hurt", "hit", "die", "dying", "dead", "death", "climb", "shoot", "slash", "slide", "throw",
	"black", "white", "gray", "grey", "red", "green", "blue", "yellow", "orange", "purple", "violet", "pink", "brown", "transparent",
]

static var _size: RegEx = RegEx.create_from_string("^[0-9]*([x\\x{d7}\\x{445}][0-9]*)?(px)?$")  # 128, 128x128px, 2x, or a lone x

var folders_read: int = 0
var packages_done: int = 0
var packages_total: int = 0
var problems: Array[String] = []
var stop: bool = false
var batch_ms: int = 2000

var _thread: Thread
var _root: String
var _known: Dictionary = {}     # package path -> signature from the last scan
var _marks: Dictionary = {}     # package path -> modified times of its zips
var _files: Dictionary = {}     # package path -> raw files
var _broken: Dictionary = {}    # package path -> [ [zip path, reason], ... ]
var _unsure: Array[String] = [] # folders and packages that could not be read this time
var _places: Dictionary = {}    # folder or zip -> the package the person put it in
var _settled: Dictionary = {}   # zip and folder state -> whether the zip is already unpacked, from the last scan
var _unpacked: Dictionary = {}  # the same for this scan
var _lost: bool = false         # the whole source went away, like an unplugged drive


func start(root: String, known: Dictionary = {}, settled: Dictionary = {}, places: Dictionary = {}) -> void:
	_root = root
	_places = places
	_settled = settled
	_known = known
	_thread = Thread.new()
	_thread.start(_run)


func wait() -> void:
	if _thread != null and _thread.is_started():
		_thread.wait_to_finish()


func _run() -> void:
	_walk("", "", true)
	_check_root()
	packages_total = _files.size()
	var ready: Array = []
	var same: Array[String] = []
	var sent := Time.get_ticks_msec()
	for path: String in _files:
		if stop or _lost:
			break
		var sig := _signature(path)
		# A package that could only be read in part keeps what the catalog already has.
		if _known.get(path, "") == sig or (_known.has(path) and path in _unsure):
			same.append(path)
			packages_done += 1
			continue
		var loader := Loader.new()
		var cards := Grouping.build(_files[path], _root, loader)
		var failed: Dictionary = {}
		for pair: Array in _broken.get(path, []):
			failed[pair[0] + "|"] = pair[1]
		# If the drive went away meanwhile, these cards were made from files that could not be read.
		_check_root()
		if _lost:
			break
		if loader.vanished:
			# The drive dropped out for a moment. Keep what the catalog has, and build this one next time.
			problems.append("Files vanished while reading: " + path)
			_unsure.append(path)
			if _known.has(path):
				same.append(path)
			packages_done += 1
			continue
		ready.append({"path": path, "sig": sig, "name": _title(path), "cards": cards, "info": {}, "failed": failed, "cover": _cover(cards, path)})
		packages_done += 1
		if Time.get_ticks_msec() - sent > batch_ms:
			batch.emit.call_deferred(ready)
			ready = []
			sent = Time.get_ticks_msec()
	if not ready.is_empty():
		batch.emit.call_deferred(ready)
	var seen: Dictionary = {}
	for path: String in _files:
		seen[path] = true
	_done.call_deferred({"complete": not stop and not _lost, "lost": _lost, "seen": seen, "same": same, "unsure": _unsure, "rules": RULES, "unpacked": _unpacked})


func _check_root() -> void:
	if not DirAccess.dir_exists_absolute(_root):
		_lost = true


func _signature(path: String) -> String:
	var lines := PackedStringArray()
	for file: Dictionary in _files[path]:
		lines.append(str(file["p"]) + "|" + str(file["z"]))
	lines.sort()
	return ("%d\n" % RULES + "\n".join(lines) + str(_marks.get(path, ""))).md5_text()


func _done(report: Dictionary) -> void:
	wait()
	finished.emit(report)


func _title(path: String) -> String:
	return path.get_file().trim_suffix(".zip") if path != "" else _root.get_file()


func _walk(rel: String, package: String, choosing: bool) -> void:
	if stop or _lost:
		return
	var dir := DirAccess.open(_root.path_join(rel))
	if dir == null:
		_check_root()
		problems.append("Could not open folder: " + rel)
		_unsure.append(rel)
		if package != "":
			_unsure.append(package)
		return
	folders_read += 1
	var files := dir.get_files()
	var subs: Array[String] = []
	for d in dir.get_directories():
		if not d.begins_with(".") and d != "__MACOSX" and d != "node_modules":
			subs.append(d)
	# An unpacked Unity package has one folder per asset, with its real name in a file called "pathname".
	var unity := files.has("pathname") and (files.has("asset") or files.has("asset.meta"))
	if unity:
		pass  # One asset, never a package.
	elif rel != "" and _places.has(rel):
		package = _places[rel]
		choosing = false
	elif rel != "" and _has_marker(files):
		package = rel
		choosing = false
	elif choosing and rel != "" and not _is_shelf(files, subs, rel.get_file().to_lower().trim_suffix("s")):
		package = rel
		choosing = false
	# Loose files belong to the package around them. Those beside all packages can be put in one by hand.
	var here: String = package if package != "" else _places.get(rel, rel)
	var zips: Array[String] = []
	for f in files:
		var ext := f.get_extension().to_lower()
		if f.begins_with("."):
			continue
		if ext == "zip":
			if not _is_unpacked(rel.path_join(f), subs):
				zips.append(rel.path_join(f))
		elif Formats.is_known(ext):
			var file := {"p": rel.path_join(f), "z": "", "e": ext}
			if unity:
				file["u"] = true
			_add(here, file)
	for z in zips:
		# A few zips beside a package belong to it. A folder full of zips is a set of packages.
		_read_zip(z, _places.get(z, z if zips.size() > 3 or rel == "" else here))
	for d in subs:
		_walk(rel.path_join(d), package, choosing)


static func _has_marker(files: PackedStringArray) -> bool:
	for f in files:
		var name := f.to_lower()
		if name.get_extension() in ["html", "htm", "gif"]:
			continue
		var stem := name.get_basename()
		if stem.begins_with("license") or stem.begins_with("overview") or stem.begins_with("imagepreview"):
			return true
		if stem in ["preview", "preview1", "preview-1", "preview-part-1"]:
			return true
	return false


## A shelf is a folder that only holds other packages, like "Bundles" or "_GUI".
static func _is_shelf(files: PackedStringArray, subs: Array[String], own: String) -> bool:
	for f in files:
		# Any real file, even a readme, means this folder is a package of its own.
		if not f.get_extension().to_lower() in ["ini", "url", "html", "htm", "db", "ds_store"]:
			return false
	var named := 0
	for d in subs:
		# "Medals/Medals128" is one package in several sizes, not several packages.
		if not _is_contents(d) and not own in d.to_lower():
			named += 1
	return subs.size() == named and named == 1 or named >= 2 and named * 2 > subs.size()


## True when a folder name says what is inside a package, instead of naming one.
static func _is_contents(folder: String) -> bool:
	var text := folder.to_lower()
	if text in GENERIC or text.is_valid_int():
		return true
	if text.length() == 32 and text.is_valid_hex_number():
		return true  # Unity's code names.
	for mark in ["_", "-", ".", "(", ")"]:
		text = text.replace(mark, " ")
	for word in text.split(" ", false):
		if _size.search(word) == null and not word in CONTENT_WORDS and not word.trim_suffix("s") in CONTENT_WORDS:
			return false
	return true


## True when the folder with the same name beside a zip holds every asset in it, with the same name and size.
## Showing both would list each asset twice. If anything is absent or different, the zip is kept.
func _is_unpacked(rel: String, beside: Array[String]) -> bool:
	var title := rel.get_file().get_basename().to_lower()
	for folder in beside:
		if folder.to_lower() != title:
			continue
		# Comparing sizes opens every file, which is slow on a cold drive, so the answer is kept.
		var names := PackedStringArray()
		_list_assets(_root.path_join(rel.get_base_dir()).path_join(folder), names)
		names.sort()
		var state := "%s|%d|%s" % [rel, FileAccess.get_modified_time(_root.path_join(rel)), "\n".join(names).md5_text()]
		if not _settled.has(state):
			var wanted := _zip_sizes(_root.path_join(rel))
			var any := not wanted.is_empty()
			if any:
				_tick_off(_root.path_join(rel.get_base_dir()).path_join(folder), wanted)
			_settled[state] = any and wanted.is_empty()
		_unpacked[state] = _settled[state]
		return _settled[state]
	return false


func _list_assets(folder: String, names: PackedStringArray) -> void:
	var dir := DirAccess.open(folder)
	if dir == null or stop:
		return
	for f in dir.get_files():
		if _is_asset(f):
			names.append(f)
	for d in dir.get_directories():
		_list_assets(folder.path_join(d), names)


## Removes from "wanted" every asset found in a folder. Stops as soon as nothing is left.
func _tick_off(folder: String, wanted: Dictionary) -> void:
	var dir := DirAccess.open(folder)
	if dir == null or stop:
		return
	for f in dir.get_files():
		if _is_asset(f):
			var file := FileAccess.open(folder.path_join(f), FileAccess.READ)
			if file != null:
				wanted.erase("%s|%d" % [f, file.get_length()])
	for d in dir.get_directories():
		if wanted.is_empty():
			return
		_tick_off(folder.path_join(d), wanted)


## "name|size" of every asset in a zip, from the list at its end. ZIPReader does not tell sizes.
## Empty if the zip is damaged or unusual.
static func _zip_sizes(path: String) -> Dictionary:
	var found: Dictionary = {}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null or file.get_length() < 22:
		return found
	var tail_size := mini(file.get_length(), 66000)
	file.seek(file.get_length() - tail_size)
	var tail := file.get_buffer(tail_size)
	var at := tail_size - 22
	while at >= 0 and tail.decode_u32(at) != 0x06054b50:
		at -= 1
	if at < 0:
		return found
	var count := tail.decode_u16(at + 10)
	var size := tail.decode_u32(at + 12)
	var from := tail.decode_u32(at + 16)
	if count == 0xffff or from + size > file.get_length():
		return found
	file.seek(from)
	var list := file.get_buffer(size)
	at = 0
	for i in count:
		if at + 46 > list.size() or list.decode_u32(at) != 0x02014b50:
			return {}
		var name_size := list.decode_u16(at + 28)
		var title := list.slice(at + 46, at + 46 + name_size).get_string_from_utf8()
		if _is_asset(title):
			found["%s|%d" % [title.get_file(), list.decode_u32(at + 24)]] = true
		at += 46 + name_size + list.decode_u16(at + 30) + list.decode_u16(at + 32)
	return found

static func _is_asset(path: String) -> bool:
	return not path.ends_with("/") and not "__MACOSX" in path and not path.get_file().begins_with(".") and Formats.is_known(path.get_extension().to_lower())


func _read_zip(rel: String, package: String) -> void:
	_marks[package] = str(_marks.get(package, "")) + "%s:%d;" % [rel, FileAccess.get_modified_time(_root.path_join(rel))]
	var zip := ZIPReader.new()
	if zip.open(_root.path_join(rel)) != OK:
		problems.append("Could not open zip: " + rel)
		_add(package, {"p": rel, "z": "", "e": "zip"})
		if not _broken.has(package):
			_broken[package] = []
		_broken[package].append([rel, "The zip is damaged or uses a compression Godot cannot read"])
		return
	for inner in zip.get_files():
		if _is_asset(inner):
			_add(package, {"p": rel, "z": inner, "e": inner.get_extension().to_lower()})
	zip.close()


func _add(package: String, file: Dictionary) -> void:
	if not _files.has(package):
		_files[package] = []
	_files[package].append(file)


## The picture that represents a package: its own preview if it has one.
static func _cover(cards: Array, path: String) -> int:
	var best := -1
	var best_score := 0
	for i in cards.size():
		var card: Dictionary = cards[i]
		if card["k"] == Formats.Kind.UNSUPPORTED:
			continue
		var score := 1
		if card["k"] == Formats.Kind.IMAGE and card["z"] == "":
			var stem := str(card["n"]).to_lower()
			var near := str(card["p"]).get_base_dir() == path
			for word: String in ["preview", "overview", "sample", "contents", "icon", "cover"]:
				if word in stem:
					score = 10 if near else 5
					if word in ["preview", "overview"]:
						score += 2
					break
		if score > best_score:
			best_score = score
			best = i
	return best
