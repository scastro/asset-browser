extends Node
## Checks that favorites and collections survive re-scans, moved packages and restarts.
## Run: Godot --headless --path . res://tests/collections.tscn

const Catalog := preload("res://src/catalog.gd")
const Collections := preload("res://src/collections.gd")
const Scanner := preload("res://src/scanner.gd")

var work := ProjectSettings.globalize_path("user://collections_test")
var failed := 0


func check(what: String, got: Variant, want: Variant) -> void:
	var ok: bool = str(got) == str(want)
	failed += 0 if ok else 1
	print("%s  %s%s" % ["PASS" if ok else "FAIL", what, "" if ok else "  got %s, wanted %s" % [got, want]])


func picture(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(work.path_join(path).get_base_dir())
	Image.create_empty(16, 16, false, Image.FORMAT_RGBA8).save_png(work.path_join(path))


func wipe(path: String) -> void:
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		wipe(path.path_join(d))
	DirAccess.remove_absolute(path)


func scan(catalog: Catalog, source: Dictionary) -> void:
	var scanner := Scanner.new()
	scanner.batch.connect(func(found: Array) -> void: catalog.store_batch(source["id"], found))
	scanner.start(source["path"], catalog.known(source["id"]))
	catalog.finish_scan(source["id"], await scanner.finished)


func item(catalog: Catalog, package: String, asset: String = "") -> Dictionary:
	for p: Dictionary in catalog.packages:
		if p["path"] == package:
			var full := catalog.package(p["id"])
			for card: Dictionary in full["cards"]:
				if card["n"] == asset:
					return Collections.item_of(full, card)
			return Collections.item_of(full)
	return {}


## The names of what a collection shows, and how many items it cannot find.
func shown(catalog: Catalog, collections: Collections, id: String) -> Array:
	var places := collections.resolve(id)
	var names := []
	for pair: Array in places["found"]:
		var entry: Dictionary = catalog.packages[pair[0]]
		names.append(entry["name"] if pair[1] < 0 else catalog.package(entry["id"])["cards"][pair[1]]["n"])
	return [names, places["lost"].size()]


func _ready() -> void:
	if DirAccess.dir_exists_absolute(work):
		wipe(work)
	for path: String in ["library/Forest/tree.png", "library/Forest/bush.png", "library/Ships/boat.png", "library/Ships/raft.png", "other/Coins/gold.png"]:
		picture(path)
	var catalog := Catalog.new(work.path_join("data"))
	var source := catalog.add_source(work.path_join("library"))
	var other := catalog.add_source(work.path_join("other"))
	await scan(catalog, source)
	await scan(catalog, other)
	var collections := Collections.new(catalog)
	var fav := Collections.FAVORITES
	check("favorites are always there", collections.list.map(func(c: Dictionary) -> String: return c["name"]), ["Favorites"])

	var tree := item(catalog, "Forest", "tree")
	collections.toggle(fav, tree)
	collections.toggle(fav, item(catalog, "Coins", "gold"))
	check("favorites are shown in catalog order", shown(catalog, collections, fav), [["gold", "tree"], 0])
	collections.toggle(fav, tree)
	check("a second time takes it out", [collections.has(fav, tree), shown(catalog, collections, fav)], [false, [["gold"], 0]])

	var game := collections.create("  Dungeon crawler ")
	check("names are trimmed", collections.one(game)["name"], "Dungeon crawler")
	check("a taken or empty name is refused", [collections.is_free("dungeon CRAWLER"), collections.is_free("  "), collections.is_free("Dungeon crawler", game), collections.is_free("Racing")], [false, false, true, true])
	for thing: Dictionary in [tree, item(catalog, "Ships", "boat"), item(catalog, "Ships"), item(catalog, "Coins", "gold")]:
		collections.toggle(game, thing)
	check("assets and whole packages go together", shown(catalog, collections, game), [["gold", "tree", "Ships", "boat"], 0])

	collections = Collections.new(catalog)
	check("collections survive a restart", shown(catalog, collections, game), [["gold", "tree", "Ships", "boat"], 0])
	catalog.clear_source(source["id"])
	check("during a re-scan items wait", shown(catalog, collections, game), [["gold"], 3])
	await scan(catalog, source)
	check("after a re-scan they are back", shown(catalog, collections, game), [["gold", "tree", "Ships", "boat"], 0])

	# The app may later put a file in another package. Here "Forest" becomes part of the whole library.
	var full := catalog.package(tree["package"]).duplicate(true)
	catalog.remove_packages([tree["package"]])
	full["path"] = ""
	full["name"] = "library"
	catalog.store_batch(source["id"], [full])
	check("an item follows its file to another package", shown(catalog, collections, game), [["gold", "tree", "Ships", "boat"], 0])

	DirAccess.remove_absolute(work.path_join("library/Ships/raft.png"))
	await scan(catalog, source)
	check("a changed package keeps its items", shown(catalog, collections, game)[0].has("boat"), true)

	var text := FileAccess.get_file_as_string(catalog.home.path_join("collections.tsv"))
	check("other tools can read collections", "\t".join(["Dungeon crawler", "asset", "gold", work.path_join("other/Coins/gold.png"), ""]) in text, true)
	collections.rename(game, "Crawler")
	check("renamed", collections.one(game)["name"], "Crawler")
	check("items from a folder are counted", collections.count_from(other["id"]), 2)
	collections.drop_source(other["id"])
	catalog.remove_source(other["id"])
	check("removing a folder takes its items out", [collections.count_from(other["id"]), shown(catalog, collections, fav)], [0, [[], 0]])
	collections.remove(fav)
	collections.remove(game)
	check("collections can be deleted, favorites cannot", collections.list.map(func(c: Dictionary) -> String: return c["id"]), [fav])

	var path := catalog.home.path_join("collections.bin")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string("not a collection file")
	file.close()
	collections = Collections.new(catalog)
	check("a damaged file is set aside, not lost", [collections.list.size(), FileAccess.file_exists(path + ".broken")], [1, true])
	wipe(work)
	print("ALL PASSED" if failed == 0 else "%d FAILED" % failed)
	get_tree().quit(failed)
