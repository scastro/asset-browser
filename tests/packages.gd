extends Node
## Checks renaming, merging and splitting packages: at once, after checks and re-scans, and after undoing.
## Run: Godot --headless --path . res://tests/packages.tscn

const Catalog := preload("res://src/catalog.gd")
const Collections := preload("res://src/collections.gd")
const Scanner := preload("res://src/scanner.gd")

var work := ProjectSettings.globalize_path("user://packages_test")
var library := work.path_join("library")
var failed := 0
var catalog: Catalog
var source: Dictionary


func check(what: String, got: Variant, want: Variant) -> void:
	var ok: bool = str(got) == str(want)
	failed += 0 if ok else 1
	print("%s  %s%s" % ["PASS" if ok else "FAIL", what, "" if ok else "  got %s, wanted %s" % [got, want]])


func picture(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(library.path_join(path).get_base_dir())
	Image.create_empty(16, 16, false, Image.FORMAT_RGBA8).save_png(library.path_join(path))


func wipe(path: String) -> void:
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		wipe(path.path_join(d))
	DirAccess.remove_absolute(path)


func scan() -> int:
	var scanner := Scanner.new()
	scanner.batch.connect(func(found: Array) -> void: catalog.store_batch(source["id"], found))
	scanner.start(source["path"], catalog.known(source["id"]), {}, catalog.edits_of(source["id"])["places"].duplicate())
	return catalog.finish_scan(source["id"], await scanner.finished)


func id_of(path: String) -> String:
	for p: Dictionary in catalog.packages:
		if p["path"] == path:
			return p["id"]
	return ""


## "path: assets" for every package, with what is wrong if anything is.
func all() -> Array:
	var list := catalog.packages.map(func(p: Dictionary) -> String:
		var names: Array = catalog.package(p["id"])["cards"].map(func(c: Dictionary) -> String: return c["n"])
		names.sort()
		return "%s: %s%s%s" % [p["path"], " ".join(names), " MISSING" if p.get("missing", false) else "", " GONE" if p["gone"] > 0 else ""])
	list.sort()
	return list


func _ready() -> void:
	if DirAccess.dir_exists_absolute(work):
		wipe(work)
	for path: String in ["Forest/tree.png", "Forest/bush.png", "Ships/boat.png", "Kit/Cars/car.png", "Kit/Cars/Wheels/wheel.png", "Kit/Planes/plane.png", "Kit/readme.png", "Coins/gold.png"]:
		picture(path)
	catalog = Catalog.new(work.path_join("data"))
	source = catalog.add_source(library)
	await scan()
	var plain := all()
	check("what the app makes of it", plain, ["Coins: gold", "Forest: bush tree", "Kit: car plane readme wheel", "Ships: boat"])
	var collections := Collections.new(catalog)
	var game := collections.create("Game")
	var ships := catalog.package(id_of("Ships"))
	var kit := catalog.package(id_of("Kit"))
	collections.toggle(game, Collections.item_of(ships, ships["cards"][0]))
	collections.toggle(game, Collections.item_of(ships))
	collections.toggle(game, Collections.item_of(kit, kit["cards"].filter(func(c: Dictionary) -> bool: return c["n"] == "wheel")[0]))
	var lost := func() -> int: return collections.resolve(game)["lost"].size()

	# Renaming
	catalog.rename_package(id_of("Forest"), "  Green things ")
	check("renamed", catalog.light(id_of("Forest"))["name"], "Green things")
	await scan()
	check("the name survives a check", catalog.light(id_of("Forest"))["name"], "Green things")
	catalog.clear_source(source["id"])
	await scan()
	check("and a re-scan", catalog.light(id_of("Forest"))["name"], "Green things")
	catalog.rename_package(id_of("Forest"), " ")
	check("an empty name gives the old one back", [catalog.light(id_of("Forest"))["name"], catalog.has_edits(id_of("Forest"))], ["Forest", false])

	# Merging
	var merged := ["Coins: gold", "Forest: boat bush tree", "Kit: car plane readme wheel"]
	catalog.merge_packages(id_of("Forest"), [id_of("Ships")])
	check("merged at once", all(), merged)
	check("collections follow into the merged package", lost.call(), 0)
	check("a check reports nothing missing", await scan(), 0)
	check("and keeps it merged", all(), merged)
	picture("Ships/raft.png")
	await scan()
	check("new files go to the merged package", all()[1], "Forest: boat bush raft tree")
	catalog.merge_packages(id_of("Coins"), [id_of("Forest")])
	await scan()
	check("a merged package can be merged again", all(), ["Coins: boat bush gold raft tree", "Kit: car plane readme wheel"])
	catalog.clear_source(source["id"])
	await scan()
	check("merges survive a re-scan", all().size(), 2)
	check("parts of a merged package can be split off", catalog.parts_of(id_of("Coins")), [["Forest", 2], ["Ships", 2]])
	catalog.split_package(id_of("Coins"), ["Ships"])
	check("and then they are on their own", all(), ["Coins: bush gold tree", "Kit: car plane readme wheel", "Ships: boat raft"])
	catalog.undo_edits(id_of("Coins"))
	catalog.undo_edits(id_of("Ships"))
	check("undoing reports nothing missing", await scan(), 0)
	check("undone, it is as before", all(), ["Coins: gold", "Forest: bush tree", "Kit: car plane readme wheel", "Ships: boat raft"])
	check("and nothing is called new", catalog.packages.filter(func(p: Dictionary) -> bool: return p.get("new", false)).size(), 0)

	# Splitting
	check("parts are listed with their assets", catalog.parts_of(id_of("Kit")), [["Kit/Cars", 2], ["Kit/Cars/Wheels", 1], ["Kit/Planes", 1]])
	catalog.split_package(id_of("Kit"), ["Kit/Cars", "Kit/Cars/Wheels"])
	var split := ["Coins: gold", "Forest: bush tree", "Kit/Cars/Wheels: wheel", "Kit/Cars: car", "Kit: plane readme", "Ships: boat raft"]
	check("split at once, also inside each other", all(), split)
	check("collections follow into the new package", lost.call(), 0)
	check("a check after splitting reports nothing missing", await scan(), 0)
	check("a check keeps the split", all(), split)
	catalog = Catalog.new(work.path_join("data"))
	source = catalog.sources[0]
	collections = Collections.new(catalog)
	catalog.clear_source(source["id"])
	await scan()
	check("splits survive a restart and a re-scan", all(), split)
	check("so do the collections", collections.resolve(game)["lost"].size(), 0)
	for path: String in ["Kit/Cars/Wheels", "Kit/Cars"]:
		catalog.undo_edits(id_of(path))
		await scan()
	check("undoing a split joins it again", all(), ["Coins: gold", "Forest: bush tree", "Kit: car plane readme wheel", "Ships: boat raft"])

	# Really deleted files are still noticed.
	catalog.merge_packages(id_of("Forest"), [id_of("Ships")])
	await scan()
	DirAccess.remove_absolute(library.path_join("Ships/boat.png"))
	await scan()
	check("a deleted file in a merged package is noticed", catalog.light(id_of("Forest"))["gone"], 1)
	check("corrections are counted", catalog.edit_count(source["id"]), 1)
	catalog.remove_source(source["id"])
	check("removing the folder forgets them", catalog.edits.size(), 0)
	wipe(work)
	print("ALL PASSED" if failed == 0 else "%d FAILED" % failed)
	get_tree().quit(failed)
