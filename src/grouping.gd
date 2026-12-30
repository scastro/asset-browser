extends RefCounted
## Turns the raw files of one package into cards: one per model, image or animation.
##
## A raw file is { "p": path inside the source, "z": path inside a zip or "", "e": extension }.
## A card adds "n" name, "k" kind, "f" formats, and "fr" frames for numbered sequences.

const Formats := preload("res://src/formats.gd")
const Loader := preload("res://src/asset_loader.gd")
const Pixels := preload("res://src/pixels.gd")

## Words that name a movement. A numbered set called one of these is an animation.
const ACTION := "(^|[^a-z])(walk|run|idle|jump|attack|die|dying|death|dead|hurt|climb|shoot|slash|swim|fly|flying|explosion|explode|anim|animation|frame|keyframe|sequence|effect|loop|cast|spawn|muzzle|spin|hit|fall|slide|roll|throw|reload|crouch|kneel|defend|melee|punch|kick|stab|shot|move|pickup|powerup|walking|running|idling|jumping|attacking|climbing|shooting|slashing|swimming|falling|sliding|rolling|throwing|crouching|blocking|moving|fire|firing|spinning|pulsing)s?([^a-z]|$)"
## Words for things that come in numbered sets without moving. These need to look like frames as well.
const STILL := "icon|(^|[^a-z])(button|tile|tileset|texture|card|avatar|item|background|pattern|sample|preview)s?([^a-z]|$)"

static var _action: RegEx
static var _still: RegEx
static var _joins: Array[RegEx]
static var _numbered: RegEx


## "loader" can be handed in to learn afterwards whether files vanished while they were being read.
static func build(files: Array, root: String, loader: Loader = null) -> Array:
	if _action == null:
		_joins = [RegEx.create_from_string("([a-z])([A-Z])"), RegEx.create_from_string("([A-Za-z])([0-9])"), RegEx.create_from_string("([A-Z]{2,})([A-Z][a-z])"), RegEx.create_from_string("([A-Z]{3,})([a-z])")]
		_still = RegEx.create_from_string(STILL)
		_action = RegEx.create_from_string(ACTION)
		_numbered = RegEx.create_from_string("^(.*?)[ _.-]*\\(?(\\d{1,5})\\)?$")
	if loader == null:
		loader = Loader.new()
	var cards: Array = []
	var models: Dictionary = {}
	var folders: Dictionary = {}
	for file: Dictionary in files:
		var ext: String = file["e"]
		var stem := stem_of(file)
		if file.get("u", false):
			cards.append(_card(file, _unity_name(file, root), Formats.Kind.IMAGE if ext in Formats.IMAGES else Formats.Kind.UNSUPPORTED))
		elif ext in Formats.IMAGES:
			var key := folder_of(file) + "|" + ext
			if not folders.has(key):
				folders[key] = []
			folders[key].append(file)
		elif ext in Formats.MODELS or ext == "dae":
			# The same model saved as FBX, OBJ and glTF is one card.
			stem = stem.trim_suffix(".gltf")
			if not models.has(stem):
				models[stem] = []
			models[stem].append(file)
		else:
			cards.append(_card(file, stem, Formats.Kind.UNSUPPORTED))
	for stem: String in models:
		cards.append_array(_model_cards(models[stem], stem))
	for key: String in folders:
		cards.append_array(_image_cards(folders[key], root, loader))
	cards.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		var rank: Array[int] = [0, 2, 1, 3]
		if a["k"] != b["k"]:
			return rank[a["k"]] < rank[b["k"]]
		return str(a["n"]).naturalnocasecmp_to(b["n"]) < 0)
	return cards


static func path_of(file: Dictionary) -> String:
	return file["z"] if file["z"] != "" else file["p"]


static func folder_of(file: Dictionary) -> String:
	return (str(file["p"]) + "/" if file["z"] != "" else "") + path_of(file).get_base_dir()


static func stem_of(file: Dictionary) -> String:
	return path_of(file).get_file().get_basename()


static func _card(file: Dictionary, title: String, kind: int) -> Dictionary:
	return {"n": title, "k": kind, "p": file["p"], "z": file["z"], "e": file["e"], "f": [file["e"]]}


## The picture in an unpacked Unity package is always "preview". The asset's own name is beside it.
static func _unity_name(file: Dictionary, root: String) -> String:
	var note := FileAccess.get_file_as_string(root.path_join(str(file["p"]).get_base_dir()).path_join("pathname"))
	var title := note.get_slice("\n", 0).strip_edges().get_file().get_basename()
	return title if title != "" else stem_of(file)


## Usually one card. But two FBX files with the same name are two models, so each gets its own card,
## together with the other formats saved closest to it.
static func _model_cards(files: Array, stem: String) -> Array:
	var by_format: Dictionary = {}
	for file: Dictionary in files:
		if not by_format.has(file["e"]):
			by_format[file["e"]] = []
		by_format[file["e"]].append(file)
	var most: Array = []
	for ext: String in by_format:
		if by_format[ext].size() > most.size():
			most = by_format[ext]
	if most.size() <= 1:
		return [_model_card(files, stem)]
	var groups: Array = most.map(func(f: Dictionary) -> Array: return [f])
	for ext: String in by_format:
		if by_format[ext] == most:
			continue
		for file: Dictionary in by_format[ext]:
			var best: Array = []
			var best_shared := -1
			for group: Array in groups:
				if group.any(func(f: Dictionary) -> bool: return f["e"] == ext):
					continue
				var shared := _shared(_parts(file), _parts(group[0]))
				if shared > best_shared:
					best_shared = shared
					best = group
			best.append(file)
	var labels := _labels(groups.map(func(g: Array) -> PackedStringArray: return _parts(g[0])))
	var cards: Array = []
	for i in groups.size():
		cards.append(_model_card(groups[i], stem if labels[i] == "" else "%s (%s)" % [stem, labels[i]]))
	return cards


static func _parts(file: Dictionary) -> PackedStringArray:
	return folder_of(file).split("/", false)


static func _shared(a: PackedStringArray, b: PackedStringArray) -> int:
	var n := 0
	while n < mini(a.size(), b.size()) and a[n] == b[n]:
		n += 1
	return n


## What tells these folders apart: the first part that differs, or the whole rest if that is not enough.
static func _labels(folders: Array) -> Array[String]:
	var start := 999
	for folder: PackedStringArray in folders:
		start = mini(start, _shared(folder, folders[0]))
	var short: Array[String] = []
	var long: Array[String] = []
	for folder: PackedStringArray in folders:
		short.append(folder[start] if folder.size() > start else "")
		long.append("/".join(folder.slice(start)))
	for label in short:
		if short.count(label) > 1:
			return long
	return short


static func _model_card(files: Array, stem: String) -> Dictionary:
	files.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _model_rank(a["e"]) < _model_rank(b["e"]))
	var kind: int = Formats.Kind.MODEL if files[0]["e"] in Formats.MODELS else Formats.Kind.UNSUPPORTED
	var card := _card(files[0], stem, kind)
	for file: Dictionary in files:
		if not file["e"] in card["f"]:
			card["f"].append(file["e"])
	return card


static func _model_rank(ext: String) -> int:
	var i := Formats.MODELS.find(ext)
	return i if i >= 0 else 99


## Numbered files that show the same thing moving become one sequence card.
static func _image_cards(files: Array, root: String, loader: Loader) -> Array:
	var cards: Array = []
	var runs: Dictionary = {}
	for file: Dictionary in files:
		var found := _numbered.search(stem_of(file))
		if found == null:
			cards.append(_card(file, stem_of(file), Formats.Kind.IMAGE))
			continue
		var prefix := found.get_string(1)
		if not runs.has(prefix):
			runs[prefix] = []
		runs[prefix].append([found.get_string(2).to_int(), file])
	var sets: Array = []
	var moving := 0
	for prefix: String in runs:
		var run: Array = runs[prefix]
		run.sort_custom(func(a: Array, b: Array) -> bool: return a[0] < b[0])
		for part: Array in _consecutive(run):
			var named := part.size() > 1 and _names_action(part[0], prefix)
			moving += 1 if named else 0
			sets.append([prefix, part, named])
	# Where most sets are named "walk" or "jump", the others are likely animations too, like "duck".
	var bigger := sets.filter(func(s: Array) -> bool: return s[1].size() > 2).size()
	var among_animations := moving >= 2 and moving * 2 >= bigger
	for item: Array in sets:
		var part: Array = item[1]
		if _is_animation(part, item[0], item[2], among_animations, root, loader):
			var first: Dictionary = part[0]
			var title: String = item[0] if item[0] != "" else folder_of(first).get_file()
			var card := _card(first, title, Formats.Kind.SEQUENCE)
			card["fr"] = part.map(func(f: Dictionary) -> String: return path_of(f))
			cards.append(card)
		else:
			for file: Dictionary in part:
				cards.append(_card(file, stem_of(file), Formats.Kind.IMAGE))
	return cards


static func _consecutive(run: Array) -> Array:
	var parts: Array = []
	var current: Array = []
	var last := -10
	for item: Array in run:
		if item[0] != last + 1 and not current.is_empty():
			parts.append(current)
			current = []
		current.append(item[1])
		last = item[0]
	if not current.is_empty():
		parts.append(current)
	return parts


## "GoldCoinSequence" -> "gold coin sequence", so "trunk" never matches "run". Capitals can end a word or
## start the next one, so "PNGSequence" and "wolfWALKright" are both split both ways.
static func _words(text: String) -> String:
	text = _joins[1].sub(_joins[0].sub(text, "$1 $2", true), "$1 $2", true)
	text = _joins[2].sub(text, "$1 $2", true) + " / " + _joins[3].sub(text, "$1 $2", true)
	return text.replace("_", " ").replace("-", " ").to_lower()


## The set or its own folder is called after a movement, or it sits somewhere in a folder of frames.
static func _names_action(first: Dictionary, prefix: String) -> bool:
	var folders := _parts(first)
	var own := folders[-1] if not folders.is_empty() else ""
	if "dice" in _words(own):
		return false  # Here "die" is a cube.
	return _action.search(_words(prefix)) != null or _action.search(_words(own)) != null or "frames" in _words(" ".join(folders.slice(-3)))

## Icons, tiles and buttons are numbered too, and often look alike because they share a frame.
## So looking alike is never enough: the names or the numbering must say that this is an animation.
static func _is_animation(part: Array, prefix: String, named: bool, among_animations: bool, root: String, loader: Loader) -> bool:
	if part.size() < (2 if named else 3):
		return false
	var folders := "/".join(_parts(part[0]).slice(-3))
	var still := _still.search(_words(prefix) + " / " + _words(folders)) != null
	if named:
		if still and not "anim" in _words(prefix):
			return part.size() >= 4 and _likeness(part, root, loader) >= 0.7
		return _likeness(part.slice(0, 2), root, loader) >= 0.0
	# Only export tools number files 00000, so that counts even for a button.
	if still and not stem_of(part[0]).ends_with("00000"):
		return false
	var enough := _numbered_like_frames(part[0], prefix)
	if enough == 0.0 and among_animations and part.size() >= 4:
		enough = 0.7
	return enough > 0.0 and _likeness(part, root, loader) >= enough


## How alike the pictures must be to count as frames, judging by the way they are numbered. 0 means no sign of frames.
## Exported frames count from 000 and repeat the name of a folder, like "KO/Boxing_KO_000".
## Files with nothing but a number are frames if they count from 0, or if a folder above says "animation".
static func _numbered_like_frames(first: Dictionary, prefix: String) -> float:
	var stem := stem_of(first).trim_suffix(")")
	var folders := _parts(first)
	if stem.ends_with("00000"):
		return 0.5
	if prefix == "" and (stem == "0" or "animation" in _words(" ".join(folders.slice(-4)))):
		return 0.5
	for folder in folders.slice(-2):
		var own := _plain(folder)
		var letters := own.lstrip("0123456789")
		if stem.ends_with("000") and own != "" and (letters if letters != "" else own) in _plain(stem):
			return 0.5
		if stem.ends_with("00") and own != "" and own == _plain(prefix):
			return 0.9
	return 0.0

static func _plain(text: String) -> String:
	return text.to_lower().replace("_", "").replace("-", "").replace(" ", "")


## How much each of the first frames looks like the next: 0 to 1, or -1 if they differ in size or cannot be read.
static func _likeness(part: Array, root: String, loader: Loader) -> float:
	var size := Vector2i.ZERO
	var before: PackedFloat32Array = []
	var close: Array[float] = []
	for i in mini(part.size(), 4):
		var img := loader.image(part[i], root)
		if img == null or (i > 0 and img.get_size() != size):
			return -1.0
		size = img.get_size()
		var sig := Pixels.signature(img, 16)
		if i > 0:
			close.append(Pixels.similarity(before, sig))
		before = sig
	close.sort()
	return close[close.size() / 2]
