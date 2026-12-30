extends Node
## Checks that the catalog follows the folder: new packs, changed packs, deleted packs and an unplugged drive.
## Run: Godot --headless --path . res://tests/updates.tscn -- --data=<empty folder>

const Catalog := preload("res://src/catalog.gd")
const Scanner := preload("res://src/scanner.gd")

var work := ProjectSettings.globalize_path("user://update_test")
var failed := 0


func check(what: String, got: Variant, want: Variant) -> void:
	var ok: bool = str(got) == str(want)
	failed += 0 if ok else 1
	print("%s  %s%s" % ["PASS" if ok else "FAIL", what, "" if ok else "  got %s, wanted %s" % [got, want]])


func picture(path: String, shade: float) -> void:
	DirAccess.make_dir_recursive_absolute(work.path_join("library").path_join(path).get_base_dir())
	var img := Image.create_empty(16, 16, false, Image.FORMAT_RGBA8)
	img.fill(Color(shade, 0.5, 0.2))
	img.save_png(work.path_join("library").path_join(path))


func scan(catalog: Catalog, source: Dictionary) -> Dictionary:
	var tally := {"added": 0, "updated": 0, "missing": 0}
	var scanner := Scanner.new()
	scanner.batch.connect(func(found: Array) -> void: tally.merge(catalog.store_batch(source["id"], found), true))
	scanner.start(source["path"], catalog.known(source["id"]))
	var report: Dictionary = await scanner.finished
	tally["missing"] = catalog.finish_scan(source["id"], report)
	return tally


func wipe(path: String) -> void:
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		wipe(path.path_join(d))
	DirAccess.remove_absolute(path)


func _ready() -> void:
	if DirAccess.dir_exists_absolute(work):
		wipe(work)
	picture("Pack A/tree.png", 0.1)
	picture("Pack A/rock.png", 0.2)
	picture("Pack B/ship.png", 0.3)
	var catalog := Catalog.new(work.path_join("data"))
	var source := catalog.add_source(work.path_join("library"))
	check("first scan", await scan(catalog, source), {"added": 2, "updated": 0, "missing": 0})
	check("nothing changed", await scan(catalog, source), {"added": 0, "updated": 0, "missing": 0})

	picture("Pack C/coin.png", 0.4)
	picture("Pack A/bush.png", 0.5)
	DirAccess.remove_absolute(work.path_join("library/Pack A/rock.png"))
	wipe(work.path_join("library/Pack B"))
	check("one of each", await scan(catalog, source), {"added": 1, "updated": 1, "missing": 1})
	var a: Dictionary = catalog.packages.filter(func(p: Dictionary) -> bool: return p["path"] == "Pack A")[0]
	check("deleted file is kept as missing", a["gone"], 1)
	check("new file is there", "bush" in a["names"], true)
	check("new pack is flagged", catalog.packages.filter(func(p: Dictionary) -> bool: return p.get("new", false)).size(), 1)
	check("missing pack is still listed", catalog.packages.size(), 3)

	catalog.remove_gone_cards(a["id"])
	check("deleted file removed on request", catalog.light(a["id"])["gone"], 0)
	catalog.remove_packages(catalog.missing_packages().map(func(p: Dictionary) -> String: return p["id"]))
	check("missing pack removed on request", catalog.packages.size(), 2)

	DirAccess.rename_absolute(work.path_join("library"), work.path_join("unplugged"))
	check("unplugged drive is offline", catalog.is_online(source["id"]), false)
	check("unplugged drive loses nothing", await scan(catalog, source), {"added": 0, "updated": 0, "missing": 0})
	check("packages are still listed", catalog.packages.size(), 2)
	DirAccess.rename_absolute(work.path_join("unplugged"), work.path_join("library"))

	picture("Pack B/ship.png", 0.3)
	check("a pack that comes back is new again", await scan(catalog, source), {"added": 1, "updated": 0, "missing": 0})
	var reopened := Catalog.new(work.path_join("data"))
	check("catalog survives a restart", reopened.packages.size(), 3)
	wipe(work)
	print("ALL PASSED" if failed == 0 else "%d FAILED" % failed)
	get_tree().quit(failed)
