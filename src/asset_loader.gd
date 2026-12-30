extends RefCounted
## Opens images and models straight from disk or from inside a zip, without importing them.

const FbxTextures := preload("res://src/fbx_textures.gd")
## Raise this when models are drawn differently, so their thumbnails are made again.
const LOOK := 2
const GENERIC_NAMES: Array[String] = ["texture", "textures", "tex", "color", "colour", "colors", "palette", "atlas", "diffuse", "albedo", "map", "new", "material", "image", "base"]
const ANIMATION_ONLY := "Only animation clips, no model to show"

## Damaged files are expected and shown in the app, so Godot's own messages about them are muted.
## Thumbnails load on several threads, so count who is asking before turning them back on.
static var _muted := 0
static var _lock := Mutex.new()

static var _package_wants: Dictionary = {}   # package -> the texture most of its models ask for

var last_error: String = ""

var vanished := false     # A file that was listed a moment ago is not there, like on a drive that dropped out.

var _zip: ZIPReader       # The last zip used stays open, because opening a big one is slow.
var _zip_path := ""


static func _mute(on: bool) -> void:
	_lock.lock()
	_muted += 1 if on else -1
	Engine.print_error_messages = _muted == 0
	_lock.unlock()


func bytes(file: Dictionary, root: String) -> PackedByteArray:
	var path := root.path_join(file["p"])
	if not FileAccess.file_exists(path):
		vanished = true
		return PackedByteArray()
	if file["z"] == "":
		return FileAccess.get_file_as_bytes(path)
	if _zip == null or _zip_path != path:
		_zip = ZIPReader.new()
		_zip_path = path
		if _zip.open(path) != OK:
			_zip = null
			return PackedByteArray()
	return _zip.read_file(file["z"]) if _zip.file_exists(file["z"]) else PackedByteArray()


func image(file: Dictionary, root: String) -> Image:
	return image_from(bytes(file, root), file["e"])


func image_from(data: PackedByteArray, ext: String) -> Image:
	last_error = ""
	if data.is_empty():
		last_error = "The file is empty or could not be read"
		return null
	var img := Image.new()
	var err: Error = ERR_FILE_UNRECOGNIZED
	_mute(true)
	# Trust the contents over the extension: some packs name JPG files ".png".
	if data.size() > 12 and data[0] == 0x89 and data[1] == 0x50:
		err = img.load_png_from_buffer(data)
	elif data.size() > 12 and data[0] == 0xFF and data[1] == 0xD8:
		err = img.load_jpg_from_buffer(data)
	elif data.size() > 12 and data.slice(8, 12).get_string_from_ascii() == "WEBP":
		err = img.load_webp_from_buffer(data)
	elif data.size() > 12 and data[0] == 0x42 and data[1] == 0x4D:
		err = img.load_bmp_from_buffer(data)
	elif ext == "svg":
		err = img.load_svg_from_buffer(data)
	elif ext == "tga":
		err = img.load_tga_from_buffer(data)
	_mute(false)
	if err != OK or img.is_empty():
		last_error = "The image is damaged or not really a %s file" % ext.to_upper()
		return null
	return img


## Returns a Node3D, or null with last_error set. The caller owns the node.
func model(card: Dictionary, root: String, siblings: Array) -> Node3D:
	last_error = ""
	var scene := _scene(card, root)
	if scene == null:
		if last_error == "":
			last_error = "The model is damaged or uses a version Godot cannot read"
		return null
	var holder := Node3D.new()
	holder.add_child(scene)
	if meshes(holder).is_empty():
		var borrowed := _on_a_character(holder, card, root, siblings)
		if borrowed != null:
			holder.free()
			return borrowed
		last_error = ANIMATION_ONLY if not clips(holder).is_empty() else "The file has no visible geometry"
		holder.free()
		return null
	_fill_textures(holder, card, root, siblings)
	if clips(holder).is_empty():
		_borrow_clips(holder, card, root, siblings)
	return holder


static func meshes(node: Node) -> Array[Node]:
	return node.find_children("*", "MeshInstance3D", true, false)


## Some files hold several whole characters standing in the same spot. Returns those meshes, or nothing
## for a normal model, whose parts differ in size or place.
static func stacked(node: Node) -> Array[Node]:
	var none: Array[Node] = []
	var all := meshes(node)
	if all.size() < 3:
		return none
	var first := AABB()
	for i in all.size():
		var mesh_node := all[i] as MeshInstance3D
		if mesh_node.mesh == null or mesh_node.skin == null:
			return none
		var box := mesh_node.transform * mesh_node.get_aabb()
		if i == 0:
			first = box
		var tall := maxf(first.size.y, 0.0001)
		if first.get_center().distance_to(box.get_center()) > tall * 0.1:
			return none
		for axis in [0, 1]:
			if minf(first.size[axis], box.size[axis]) < maxf(first.size[axis], box.size[axis]) * 0.8:
				return none
	return all


static func show_only(chosen: Node, all: Array[Node]) -> void:
	for mesh_node: MeshInstance3D in all:
		mesh_node.visible = mesh_node == chosen


## Every playable clip as [AnimationPlayer, clip name]. Skips poses and clips where nothing moves.
static func clips(node: Node) -> Array:
	var found: Array = []
	for player: AnimationPlayer in node.find_children("*", "AnimationPlayer", true, false):
		for clip in player.get_animation_list():
			if clip != "RESET" and _moves(player.get_animation(clip)):
				found.append([player, clip])
	return found


## Exporters add an empty "Take 001" to props, so check that something really changes.
static func _moves(clip: Animation) -> bool:
	if clip.length <= 0.1:
		return false
	for track in clip.get_track_count():
		var keys := clip.track_get_key_count(track)
		if keys < 2:
			continue
		var first: Variant = clip.track_get_key_value(track, 0)
		for k in range(1, keys, maxi(1, keys / 8)):
			var value: Variant = clip.track_get_key_value(track, k)
			if value is Vector3 or value is Quaternion:
				if not value.is_equal_approx(first):
					return true
			elif value != first:
				return true
	return false


func _scene(card: Dictionary, root: String) -> Node:
	if card["e"] == "obj":
		return _obj(card, root)
	var fbx: bool = card["e"] == "fbx"
	var doc: GLTFDocument = FBXDocument.new() if fbx else GLTFDocument.new()
	var state: GLTFState = FBXState.new() if fbx else GLTFState.new()
	_mute(true)
	var err: Error
	if card["z"] == "":
		err = doc.append_from_file(root.path_join(card["p"]), state)
	else:
		err = doc.append_from_buffer(bytes(card, root), "", state)
	var scene: Node = doc.generate_scene(state) if err == OK else null
	_mute(false)
	return scene


## A model with a skeleton but no clips can use clips saved in separate files of its package.
func _borrow_clips(holder: Node3D, card: Dictionary, root: String, siblings: Array) -> void:
	var skeletons := holder.find_children("*", "Skeleton3D", true, false)
	if skeletons.is_empty():
		return
	var tried := 0
	for other: Dictionary in siblings:
		if other["k"] != 0 or other["n"] == card["n"] or other["e"] == "obj":
			continue
		if not "anim" in (str(other["p"]) + str(other["z"])).get_base_dir().to_lower().get_file():
			continue
		tried += 1
		if tried > 12:
			return
		var source := _scene(other, root)
		if source == null:
			continue
		_copy_clips(source, holder, skeletons[0], other["n"])
		source.free()


## A file with only clips is shown on a character from the same package, if the bones match.
func _on_a_character(clip_holder: Node3D, card: Dictionary, root: String, siblings: Array) -> Node3D:
	if clips(clip_holder).is_empty():
		return null
	var tried := 0
	for other: Dictionary in siblings:
		if other["k"] != 0 or other["n"] == card["n"] or other["e"] == "obj":
			continue
		if "anim" in (str(other["p"]) + str(other["z"])).get_base_dir().get_file().to_lower():
			continue
		tried += 1
		if tried > 4:
			break
		var scene := _scene(other, root)
		if scene == null:
			continue
		var holder := Node3D.new()
		holder.add_child(scene)
		var skeletons := holder.find_children("*", "Skeleton3D", true, false)
		if not skeletons.is_empty() and not meshes(holder).is_empty() and _copy_clips(clip_holder, holder, skeletons[0], card["n"]):
			_fill_textures(holder, other, root, siblings)
			holder.set_meta("shown_on", other["n"])
			return holder
		holder.free()
	return null


func _copy_clips(from: Node, to: Node3D, skeleton: Skeleton3D, title: String) -> bool:
	var library := AnimationLibrary.new()
	var player: AnimationPlayer = to.get_node_or_null("BorrowedClips")
	if player != null:
		library = player.get_animation_library("")
	var target := str(to.get_path_to(skeleton))
	for pair: Array in clips(from):
		var clip: Animation = pair[0].get_animation(pair[1]).duplicate(true)
		var matched := 0
		for t in range(clip.get_track_count() - 1, -1, -1):
			var bone := clip.track_get_path(t).get_concatenated_subnames()
			if bone != "" and skeleton.find_bone(bone) >= 0:
				clip.track_set_path(t, NodePath(target + ":" + bone))
				matched += 1
			else:
				clip.remove_track(t)
		if matched >= 3:
			library.add_animation(_free_name(library, title), clip)
	if library.get_animation_list().is_empty():
		return false
	if player == null:
		player = AnimationPlayer.new()
		player.name = "BorrowedClips"
		to.add_child(player)
		player.root_node = NodePath("..")
		player.add_animation_library("", library)
	return true


func _free_name(library: AnimationLibrary, title: String) -> String:
	var clean := title.validate_node_name().replace("/", " ").replace(",", " ").replace("[", " ")
	var result := clean
	var n := 2
	while library.has_animation(result):
		result = "%s %d" % [clean, n]
		n += 1
	return result


## Finds pictures for the parts of a model that came without one. First choice is the file the model asks for,
## then the one with the closest name, then what the other models of the package use.
func _fill_textures(holder: Node3D, card: Dictionary, root: String, siblings: Array) -> void:
	var empty: Array = []   # [mesh, surface, material name]
	var bare: Array[MeshInstance3D] = []
	for node in meshes(holder):
		var mesh_node := node as MeshInstance3D
		if mesh_node.mesh == null:
			continue
		var plain := true
		for i in mesh_node.mesh.get_surface_count():
			var mat := mesh_node.get_active_material(i) as BaseMaterial3D
			if mat == null:
				empty.append([mesh_node, i, ""])
				continue
			if mat.albedo_texture == null:
				empty.append([mesh_node, i, mat.resource_name])
			# Vertex colours are ignored here: many packs store wind or mask data in them.
			var c := mat.albedo_color
			var grey := absf(c.r - c.g) < 0.02 and absf(c.g - c.b) < 0.02
			if mat.albedo_texture != null or not grey:
				plain = false
		if plain:
			bare.append(mesh_node)
	var images: Array = siblings.filter(func(c: Dictionary) -> bool: return c["k"] == 1)
	if empty.is_empty() or images.is_empty():
		return
	var kept := last_error
	var wants := wanted_textures(card, root)
	var picks: Dictionary = {}
	if not stacked(holder).is_empty():
		var likely: Array[Dictionary] = []
		likely.assign(images.filter(func(c: Dictionary) -> bool: return not _not_a_color_map(str(c["n"]).to_lower()) and not _in_picture_folder(c)))
		picks = _texture_per_mesh(bare, likely)
	var spare: Dictionary = {}
	var spare_ready := false
	var made: Dictionary = {}   # image key -> material
	var used: Dictionary = {}   # image name -> true when it is only a guess
	for part: Array in empty:
		# A file that names one texture and no material means it for everything.
		var want := ""
		if part[2] != "" and wants.has(part[2]):
			want = wants[part[2]]
		elif wants.size() == 1 and wants[""].size() == 1:
			want = wants[""][0]
		var pick := _same_name(want, card, images)
		var guess := pick.is_empty()
		if guess and part[0] in bare:
			pick = picks.get(part[0], {})
		if pick.is_empty():
			pick = _close_name(want, images)
		if pick.is_empty() and part[0] in bare and not card["e"] in ["glb", "gltf"]:
			pick = _same_words(want.get_basename(), images)
			if pick.is_empty():
				pick = _same_words(part[2], images)
		if pick.is_empty() and part[0] in bare:
			# Better another texture this model names than one it never heard of.
			for file: String in wants[""]:
				if pick.is_empty() and not _not_a_color_map(file.to_lower()):
					pick = _same_name(file, card, images)
		if pick.is_empty() and part[0] in bare and not card["e"] in ["glb", "gltf"]:
			if not spare_ready:
				spare = _spare_texture(card, root, siblings, images, wants[""].is_empty())
				spare_ready = true
			pick = spare
		if pick.is_empty():
			continue
		var id := str(pick["p"]) + "|" + str(pick["z"])
		if not made.has(id):
			var img := image(pick, root)
			if img == null:
				continue
			img.generate_mipmaps()
			var material := StandardMaterial3D.new()
			material.albedo_texture = ImageTexture.create_from_image(img)
			made[id] = material
		part[0].set_surface_override_material(part[1], made[id])
		used[pick["n"]] = guess
	last_error = kept
	if not used.is_empty():
		var tag := "guessed_texture" if true in used.values() else "texture"
		holder.set_meta(tag, ", ".join(used.keys()) if used.size() < 4 else "%d textures, matched by name" % used.size())


## Which texture file each material asks for. The key "" lists every file named.
func wanted_textures(card: Dictionary, root: String) -> Dictionary:
	var result: Dictionary = {"": []}
	match card["e"]:
		"fbx":
			return FbxTextures.new().read(bytes(card, root))
		"obj":
			var current := ""
			for p in _mtl_lines(card, root):
				if p[0] == "newmtl":
					current = " ".join(p.slice(1))
				elif p[0].to_lower() == "map_kd":
					result[current] = " ".join(p.slice(1)).replace("\\", "/").get_file()
		"gltf":
			var data: Variant = JSON.parse_string(bytes(card, root).get_string_from_utf8())
			if data is Dictionary:
				for mat: Dictionary in data.get("materials", []):
					var at: int = mat.get("pbrMetallicRoughness", {}).get("baseColorTexture", {}).get("index", -1)
					if at >= 0 and at < data.get("textures", []).size():
						var from: int = data["textures"][at].get("source", -1)
						if from >= 0 and from < data.get("images", []).size():
							result[mat.get("name", "")] = str(data["images"][from].get("uri", "")).uri_decode().get_file()
	for key: String in result:
		if key != "" and not result[key] in result[""]:
			result[""].append(result[key])
	return result


## The image with exactly the name asked for, whatever its format. The nearest folder wins.
static func _same_name(want: String, card: Dictionary, images: Array) -> Dictionary:
	var best: Dictionary = {}
	if want == "":
		return best
	var stem := want.get_basename().to_lower()
	var top := -1
	var here := (str(card["p"]) + "/" + str(card["z"])).split("/")
	for other: Dictionary in images:
		if str(other["n"]).to_lower() != stem:
			continue
		var there := (str(other["p"]) + "/" + str(other["z"])).split("/")
		var near := 0
		while near < mini(here.size(), there.size()) and here[near] == there[near]:
			near += 1
		if near > top:
			top = near
			best = other
	return best


## The image with nearly the name asked for: "City_Texture" for "SimpleCity_Texture".
static func _close_name(want: String, images: Array) -> Dictionary:
	var stem := want.get_basename().to_lower()
	var says_something := false
	for word in _name_words(stem):
		if not word in GENERIC_NAMES and not word.is_valid_int():
			says_something = true
	var best: Dictionary = {}
	if _not_a_color_map(stem):
		return best
	if not says_something:
		# "Color.jpg" says little, but it is surely "Color 2.png" if there is one.
		for other: Dictionary in images:
			if str(other["n"]).to_lower().trim_prefix(stem).strip_edges().is_valid_int() and str(other["n"]).to_lower().begins_with(stem):
				return other
		return best
	var numbers := _numbers(stem)
	var top := 0.6
	for other: Dictionary in images:
		var title := str(other["n"]).to_lower()
		if _not_a_color_map(title):
			continue
		var score := stem.similarity(title)
		if not numbers.is_empty():
			var same_start := _name_words(stem).slice(0, 1) == _name_words(title).slice(0, 1)
			score += (0.25 if same_start else 0.15) if numbers == _numbers(title) else -0.1
		if score > top:
			top = score
			best = other
	return best


## The picture with the same words in its name: "Eagle_Texture" for "eagle", "NatureCityPack" for "NatureMaterial".
static func _same_words(material: String, images: Array) -> Dictionary:
	var best: Dictionary = {}
	var asked := Array(_name_words(material)).filter(func(w: String) -> bool:
		return not w in GENERIC_NAMES and not w in ["mat", "shd", "shader", "main", "default", "lambert", "phong", "blinn", "standard", "initial", "shading", "group"] and not w.is_valid_int())
	if asked.is_empty():
		return best
	var numbers := _numbers(material)
	var top := 0.0
	for other: Dictionary in images:
		var title := str(other["n"]).to_lower()
		if _not_a_color_map(title) or _in_picture_folder(other):
			continue
		if title == material.to_lower():
			return other
		var words := _name_words(other["n"])
		var hits := asked.filter(func(w: String) -> bool: return w in words).size()
		var score := hits + (0.5 if _numbers(title).slice(0, numbers.size()) == numbers else 0.0)
		if hits > 0 and hits * 2 >= asked.size() and score > top:
			top = score
			best = other
	return best


static func _numbers(title: String) -> Array:
	return Array(title.capitalize().split(" ", false)).filter(func(w: String) -> bool: return w.is_valid_int()).map(func(w: String) -> int: return w.to_int())


## When the model itself gives no answer: what other models of the package ask for, or the likeliest name.
func _spare_texture(card: Dictionary, root: String, siblings: Array, images: Array, ask_others: bool) -> Dictionary:
	if ask_others:
		var others: Array = siblings.filter(func(c: Dictionary) -> bool: return c["k"] == 0 and c["e"] == "fbx")
		var folder := (str(card["p"]) + "/" + str(card["z"])).get_base_dir()
		var close := others.filter(func(c: Dictionary) -> bool: return (str(c["p"]) + "/" + str(c["z"])).get_base_dir() == folder)
		if close.size() > 3:
			others = close
		if not others.is_empty():
			var id := root + "|" + str(others[0]["p"]) + "|" + str(others[0]["z"])
			if not _package_wants.has(id):
				var count: Dictionary = {}
				for i in mini(4, others.size()):
					for file: String in wanted_textures(others[i * others.size() / mini(4, others.size())], root)[""]:
						count[file] = count.get(file, 0) + 1
				var most := ""
				for file: String in count:
					if count[file] > count.get(most, 1):
						most = file
				_package_wants[id] = most
			var pick := _same_name(_package_wants[id], card, images)
			if pick.is_empty():
				pick = _close_name(_package_wants[id], images)
			if not pick.is_empty():
				return pick
	var usable := images.filter(func(c: Dictionary) -> bool: return not _not_a_color_map(str(c["n"]).to_lower()) and not _in_picture_folder(c))
	var named := usable.filter(func(c: Dictionary) -> bool: return "texture" in str(c["n"]).to_lower())
	for list: Array in [usable, named]:
		if list.size() == 1 and str(list[0]["n"]).to_lower() != str(card["n"]).to_lower():
			return list[0]
	var best: Dictionary = {}
	var best_score := 0.5
	for other: Dictionary in images:
		var score := _texture_score(card, other)
		if ask_others and str(other["n"]).to_lower() == str(card["n"]).to_lower() and score < 1.4:
			continue  # A picture of this model, not a texture: it asks for none, and this is no texture folder.
		if score > best_score:
			best_score = score
			best = other
	return best

## One file can hold several characters, each with a texture of its own: "Character_Boxer" and "People_Boxer_Black".
## Returns mesh -> texture, or nothing when the names do not tell the meshes apart.
static func _texture_per_mesh(bare: Array[MeshInstance3D], textures: Array[Dictionary]) -> Dictionary:
	if bare.size() < 2 or textures.size() < 2:
		return {}
	var words: Array = textures.map(func(t: Dictionary) -> PackedStringArray: return _name_words(t["n"]))
	var uses: Dictionary = {}   # word -> how many textures have it
	for list: PackedStringArray in words:
		for word in list:
			uses[word] = uses.get(word, 0) + 1
	var titles: Array = bare.map(func(m: MeshInstance3D) -> PackedStringArray: return _name_words(m.name))
	var picks: Dictionary = {}
	var free: Array = range(textures.size())
	var unmatched: Array[MeshInstance3D] = []
	for mesh_node in bare:
		var title := str(mesh_node.name)
		var material := mesh_node.get_active_material(0)
		if material != null:
			title += " " + material.resource_name
		var asked := _name_words(title)
		var top := 0.0
		var tied: Array = []
		for i in textures.size():
			var hits := 0
			var matched := 0.0
			var total := 0.0
			for word: String in words[i]:
				# A word that most textures or all parts share, like the name of the pack, says nothing.
				if uses[word] * 2 > textures.size() or titles.all(func(l: PackedStringArray) -> bool: return _has_word(l, word)):
					continue
				# Skin colours are variants of the same character.
				if word in ["white", "black", "brown", "green"] and not word in asked:
					continue
				total += 1.0 / uses[word]
				if _has_word(asked, word):
					hits += 1
					matched += 1.0 / uses[word]
			# Words left over count against it, so "King" prefers "King" to "Goblin_King".
			var score := matched / total + 0.1 * hits if hits > 0 else 0.0
			var mine := _numbers(mesh_node.name)
			var theirs := _numbers(textures[i]["n"])
			if hits > 0 and mine == theirs:
				score += 0.05
			elif hits > 0 and not mine.is_empty() and not theirs.is_empty() and mine[-1] != theirs[-1]:
				score = maxf(0.01, score - 0.5)  # "Knight_03" is not "Knight_02", unless nothing else fits.
			if score > top + 0.0001:
				top = score
				tied = [i]
			elif score > 0.0 and absf(score - top) <= 0.0001:
				tied.append(i)
		if tied.is_empty():
			unmatched.append(mesh_node)
			continue
		picks[mesh_node] = textures[tied[0]]
		free = free.filter(func(i: int) -> bool: return not i in tied)
	if picks.size() * 2 < bare.size():
		return {}
	if unmatched.size() == 1 and not free.is_empty():
		picks[unmatched[0]] = textures[free[0]]  # The only one left gets what nobody else asked for.
	return picks


static func _name_words(title: String) -> PackedStringArray:
	var result := PackedStringArray()
	for word in title.capitalize().to_lower().split(" ", false):
		if word.length() > 2 and not word in result:
			result.append(word)
	return result


## Allows for a small spelling difference, like "hippster" and "hipster".
static func _has_word(list: PackedStringArray, word: String) -> bool:
	for other in list:
		if other == word or (word.length() > 4 and other.similarity(word) > 0.8):
			return true
	return false


## Packs often keep a picture of every model, named after it.
static func _in_picture_folder(image_card: Dictionary) -> bool:
	var path: String = image_card["p"] if image_card["z"] == "" else image_card["z"]
	for word in _name_words(path.get_base_dir().get_file()):
		if word.trim_suffix("s") in ["preview", "isometric", "side", "sample", "icon", "thumbnail"]:
			return true
	return false


static func _not_a_color_map(title: String) -> bool:
	for word in ["normal", "emissi", "emmisi", "rough", "metal", "gloss", "specular", "height", "opacity", "decal", "preview", "sample", "overview", "icon", "logo", "mask", "_ao", "billboard"]:
		if word in title:
			return true
	return title.ends_with("uv")


static func _texture_score(card: Dictionary, other: Dictionary) -> float:
	var title := str(other["n"]).to_lower()
	var folder := (str(other["p"]) + "/" + str(other["z"])).get_base_dir().get_file().to_lower()
	if other["z"] == "":
		folder = str(other["p"]).get_base_dir().get_file().to_lower()
	var score := str(card["n"]).to_lower().similarity(title)
	if "texture" in title or "texture" in folder or "skin" in folder or "albedo" in title or "material" in folder:
		score += 0.5
	if title.ends_with("_01_a") or title.ends_with("_01") or title.ends_with("_a"):
		score += 0.2
	if _not_a_color_map(title):
		score -= 1.0
	if _in_picture_folder(other):
		score -= 1.0
	var wanted := str(card["n"]).to_lower()
	if title.begins_with(wanted + "_") or wanted.begins_with(title + "_"):
		score += 0.3
	if "skin" in title:
		score += 0.5
	for word in _name_words(card["n"]):
		if word in _name_words(folder):
			score += 0.3  # "Skins/Basic" for "basicCharacter".
	if other["e"] == "svg":
		score -= 0.1
	return score


## Small OBJ reader. Godot's own one only runs as part of the editor's import step.
func _obj(card: Dictionary, root: String) -> Node3D:
	var text := bytes(card, root).get_string_from_utf8()
	var colours := _mtl(card, root)
	var verts := PackedVector3Array()
	var uvs := PackedVector2Array()
	var normals := PackedVector3Array()
	var tools: Dictionary = {}
	var current := ""
	for raw in text.split("\n", false):
		var p := raw.strip_edges().replace("\t", " ").split(" ", false)
		if p.size() < 2:
			continue
		match p[0]:
			"v":
				if p.size() >= 4:
					verts.append(Vector3(p[1].to_float(), p[2].to_float(), p[3].to_float()))
			"vt":
				if p.size() >= 3:
					uvs.append(Vector2(p[1].to_float(), 1.0 - p[2].to_float()))
			"vn":
				if p.size() >= 4:
					normals.append(Vector3(p[1].to_float(), p[2].to_float(), p[3].to_float()))
			"usemtl":
				current = " ".join(p.slice(1))
			"f":
				if not tools.has(current):
					var fresh := SurfaceTool.new()
					fresh.begin(Mesh.PRIMITIVE_TRIANGLES)
					tools[current] = fresh
				for i in range(2, p.size() - 1):
					for corner: String in [p[1], p[i + 1], p[i]]:
						_corner(tools[current], corner, verts, uvs, normals)
	if verts.is_empty() or tools.is_empty():
		last_error = "The OBJ file has no geometry"
		return null
	var mesh := ArrayMesh.new()
	for key: String in tools:
		var st: SurfaceTool = tools[key]
		if normals.is_empty():
			st.generate_normals()
		var material := StandardMaterial3D.new()
		material.resource_name = key
		material.albedo_color = colours.get(key, Color.WHITE)
		st.set_material(material)
		st.commit(mesh)
	var node := MeshInstance3D.new()
	node.mesh = mesh
	return node


func _corner(st: SurfaceTool, corner: String, verts: PackedVector3Array, uvs: PackedVector2Array, normals: PackedVector3Array) -> void:
	var ids := corner.split("/")
	var v := _index(ids[0], verts.size())
	if v < 0:
		return
	var t := _index(ids[1], uvs.size()) if ids.size() > 1 else -1
	var n := _index(ids[2], normals.size()) if ids.size() > 2 else -1
	st.set_uv(uvs[t] if t >= 0 else Vector2.ZERO)
	if not normals.is_empty():
		st.set_normal(normals[n] if n >= 0 else Vector3.UP)
	st.add_vertex(verts[v])


static func _index(value: String, size: int) -> int:
	if value == "":
		return -1
	var i := value.to_int()
	i = i - 1 if i > 0 else size + i
	return i if i >= 0 and i < size else -1


func _mtl(card: Dictionary, root: String) -> Dictionary:
	var result: Dictionary = {}
	var current := ""
	for p in _mtl_lines(card, root):
		if p[0] == "newmtl":
			current = " ".join(p.slice(1))
		elif p.size() >= 4 and p[0] == "Kd":
			result[current] = Color(p[1].to_float(), p[2].to_float(), p[3].to_float()).linear_to_srgb()
	return result


## The material file saved beside an OBJ, split into words. Empty if there is none.
func _mtl_lines(card: Dictionary, root: String) -> Array[PackedStringArray]:
	var lines: Array[PackedStringArray] = []
	var file := {"p": card["p"], "z": card["z"], "e": "mtl"}
	if card["z"] == "":
		file["p"] = str(card["p"]).get_basename() + ".mtl"
		if not FileAccess.file_exists(root.path_join(file["p"])):
			return lines
	else:
		file["z"] = str(card["z"]).get_basename() + ".mtl"
	for raw in bytes(file, root).get_string_from_utf8().split("\n", false):
		var words := raw.strip_edges().split(" ", false)
		if words.size() >= 2:
			lines.append(words)
	return lines
