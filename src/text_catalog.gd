extends RefCounted
## Writes the catalog as plain text, so other tools can search it without opening the app or the asset folders.
##
## Two tab-separated files in the app's data folder: one line per package, and one line per asset.

const Catalog := preload("res://src/catalog.gd")
const PACKAGES := "packages.tsv"
const ASSETS := "assets.tsv"
const TYPES: Array[String] = ["model", "image", "animation", "unsupported"]
const SLICE_MS := 6

var stop := false


## Works in small slices between frames so the app stays smooth. Returns false if it was stopped or could not save.
func write(catalog: Catalog, tree: SceneTree) -> bool:
	var packages := FileAccess.open(catalog.home.path_join(PACKAGES + ".new"), FileAccess.WRITE)
	var assets := FileAccess.open(catalog.home.path_join(ASSETS + ".new"), FileAccess.WRITE)
	if packages == null or assets == null:
		return false
	_line(packages, ["name", "models", "images", "animations", "unsupported", "status", "source", "location"])
	_line(assets, ["name", "type", "formats", "package", "status", "file", "inside_zip"])
	var began := Time.get_ticks_msec()
	for entry: Dictionary in catalog.packages.duplicate():
		var root := catalog.root_of(entry)
		var lost: bool = entry.get("missing", false)
		_line(packages, [entry["name"], entry["models"], entry["images"], entry["animations"], entry["unsupported"],
			"missing" if lost else "ok", catalog.source(entry["source"]).get("name", ""), root.path_join(entry["path"]).trim_suffix("/")])
		for card: Dictionary in catalog.peek(entry["id"])["cards"]:
			_line(assets, [card["n"], TYPES[card["k"]], ",".join(card["f"]), entry["name"],
				"missing" if lost or card.get("gone", false) else "ok", root.path_join(card["p"]), card["z"]])
		if Time.get_ticks_msec() - began > SLICE_MS:
			await tree.process_frame
			if stop:
				return false
			began = Time.get_ticks_msec()
	packages.close()
	assets.close()
	var saved := true
	for file: String in [PACKAGES, ASSETS]:
		var path := catalog.home.path_join(file)
		saved = DirAccess.rename_absolute(path + ".new", path) == OK and saved
	return saved


static func _line(file: FileAccess, values: Array) -> void:
	var parts := PackedStringArray()
	for value: Variant in values:
		parts.append(str(value).replace("\t", " ").replace("\n", " ").replace("\r", " "))
	file.store_line("\t".join(parts))
