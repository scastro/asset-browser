extends RefCounted
## Reads which texture files an FBX asks for. Godot drops the names when it cannot find the files,
## but they are the best clue to the right picture when it sits elsewhere or has another format.

const COLOR_SLOTS: Array[String] = ["diffuse", "basecolor", "base_color", "albedo"]

var _data: PackedByteArray
var _wide := false   # Version 7.5 and later use 64-bit positions.


## Returns material name -> texture file name, without folders. The key "" holds every name found.
func read(data: PackedByteArray) -> Dictionary:
	_data = data
	if data.size() < 64:
		return {"": []}
	if data.slice(0, 18).get_string_from_ascii() != "Kaydara FBX Binary":
		return {"": _from_text()}
	_wide = data.decode_u32(23) >= 7500
	var materials: Dictionary = {}   # id -> name
	var textures: Dictionary = {}    # id -> file name
	var links: Array = []            # [texture id, material id, slot]
	for top: Dictionary in _children(27, data.size()):
		if top["name"] == "Objects":
			for node: Dictionary in _children(top["inside"], top["end"]):
				if node["name"] == "Material":
					var values := _values(node, 2)
					if values.size() == 2:
						materials[values[0]] = str(values[1])
				elif node["name"] == "Texture":
					var values := _values(node, 1)
					var file := _file_of(node)
					if not values.is_empty() and file != "":
						textures[values[0]] = file
		elif top["name"] == "Connections":
			for node: Dictionary in _children(top["inside"], top["end"]):
				var values := _values(node, 4)
				if values.size() >= 3:
					links.append([values[1], values[2], str(values[3]).to_lower() if values.size() > 3 else ""])
	var result: Dictionary = {}
	var all: Array = []
	for file: String in textures.values():
		if not file in all:
			all.append(file)
	for link: Array in links:
		if textures.has(link[0]) and materials.has(link[1]) and COLOR_SLOTS.any(func(s: String) -> bool: return s in link[2]):
			if not result.has(materials[link[1]]):
				result[materials[link[1]]] = textures[link[0]]
	result[""] = all
	return result


func _file_of(texture: Dictionary) -> String:
	var found := ""
	for node: Dictionary in _children(texture["inside"], texture["end"]):
		if node["name"] in ["RelativeFilename", "FileName"]:
			var values := _values(node, 1)
			if not values.is_empty() and str(values[0]) != "":
				found = _bare(str(values[0]))
	return found


static func _bare(path: String) -> String:
	return path.replace("\\", "/").get_file()


## The nodes between two positions: { "name", "count" of values, "values" position, "inside" position, "end" }.
func _children(from: int, to: int) -> Array:
	var found: Array = []
	var head := 25 if _wide else 13
	var at := from
	while at + head <= to and at + head <= _data.size():
		var end := _data.decode_u64(at) if _wide else _data.decode_u32(at)
		if end <= at or end > _data.size():
			break  # An empty record closes the list.
		var count := _data.decode_u64(at + 8) if _wide else _data.decode_u32(at + 4)
		var length := _data.decode_u64(at + 16) if _wide else _data.decode_u32(at + 8)
		var name_length := _data[at + head - 1]
		var values := at + head + name_length
		found.append({"name": _data.slice(at + head, values).get_string_from_ascii(), "count": count, "values": values, "inside": values + length, "end": end})
		at = end
	return found


## The first few values of a node. Only plain numbers and text are needed, so it stops at anything else.
func _values(node: Dictionary, most: int) -> Array:
	var found: Array = []
	var at: int = node["values"]
	while found.size() < mini(most, node["count"]) and at + 5 <= node["inside"]:
		var type := char(_data[at])
		at += 1
		match type:
			"L":
				found.append(_data.decode_s64(at))
				at += 8
			"I":
				found.append(_data.decode_s32(at))
				at += 4
			"S":
				var length := _data.decode_u32(at)
				# Object names end with a zero byte and their class: "Skin", 0, 1, "Material".
				var text := _data.slice(at + 4, at + 4 + length)
				var stop := text.find(0)
				found.append((text.slice(0, stop) if stop >= 0 else text).get_string_from_utf8())
				at += 4 + length
			_:
				break
	return found


## Older FBX files are plain text.
func _from_text() -> Array:
	var found: Array = []
	var pattern := RegEx.create_from_string("RelativeFilename:\\s*\"([^\"]+)\"")
	for hit in pattern.search_all(_data.get_string_from_utf8()):
		var file := _bare(hit.get_string(1))
		if not file in found:
			found.append(file)
	return found
