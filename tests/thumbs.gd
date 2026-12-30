extends Node
## Checks that a file which cannot be read for a moment is tried again, and only a broken one is reported.
## Run: Godot --headless --path . res://tests/thumbs.tscn

const Catalog := preload("res://src/catalog.gd")
const Scanner := preload("res://src/scanner.gd")
const Thumbs := preload("res://src/thumbnailer.gd")

var work := ProjectSettings.globalize_path("user://thumbs_test")
var failed := 0


func check(what: String, got: Variant, want: Variant) -> void:
	var ok: bool = str(got) == str(want)
	failed += 0 if ok else 1
	print("%s  %s%s" % ["PASS" if ok else "FAIL", what, "" if ok else "  got %s, wanted %s" % [got, want]])


func wipe(path: String) -> void:
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		wipe(path.path_join(d))
	DirAccess.remove_absolute(path)


func _ready() -> void:
	if DirAccess.dir_exists_absolute(work):
		wipe(work)
	var folder := work.path_join("library/Pack")
	DirAccess.make_dir_recursive_absolute(folder)
	Image.create_empty(16, 16, false, Image.FORMAT_RGBA8).save_png(folder.path_join("good.png"))
	var file := FileAccess.open(folder.path_join("bad.png"), FileAccess.WRITE)
	file.store_string("this is not a picture")
	file.close()
	var catalog := Catalog.new(work.path_join("data"))
	var source := catalog.add_source(work.path_join("library"))
	var scanner := Scanner.new()
	scanner.batch.connect(func(found: Array) -> void: catalog.store_batch(source["id"], found))
	scanner.start(source["path"])
	catalog.finish_scan(source["id"], await scanner.finished)
	var full := catalog.package(catalog.packages[0]["id"])
	var bad: Dictionary = full["cards"][0]
	var good: Dictionary = full["cards"][1]
	# An earlier version wrote this down when the drive dropped out.
	catalog.fail(full["id"], good, "The file is empty or could not be read")

	var thumbs := Thumbs.new()
	add_child(thumbs)
	thumbs.setup(catalog)
	thumbs.ready_for.connect(func(key: String) -> void:
		for card: Dictionary in [good, bad]:
			if key == thumbs.key(full, card):
				thumbs.request(full, card))
	DirAccess.rename_absolute(folder.path_join("good.png"), folder.path_join("good.away"))
	thumbs.request(full, good)
	thumbs.request(full, bad)
	await get_tree().create_timer(1.0).timeout
	check("nothing is reported after one failed try", catalog.packages[0]["failed"], 1)
	DirAccess.rename_absolute(folder.path_join("good.away"), folder.path_join("good.png"))
	await get_tree().create_timer(6.0).timeout
	check("the file opens once the drive is back", thumbs.textures.has(thumbs.key(full, good)), true)
	check("only the broken file is reported", full["failed"].keys(), [Catalog.key_of(bad)])
	check("the package counts one failure", catalog.packages[0]["failed"], 1)
	wipe(work)
	print("ALL PASSED" if failed == 0 else "%d FAILED" % failed)
	get_tree().quit(failed)
