extends Node
## Checks that only real copies are found, and that one copy of everything always stays.
## Uses its own files, and a stand-in for the Recycle Bin.
## Run: Godot --headless --path . res://tests/duplicates.tscn

const Catalog := preload("res://src/catalog.gd")
const Collections := preload("res://src/collections.gd")
const Scanner := preload("res://src/scanner.gd")
const Finder := preload("res://src/duplicate_finder.gd")
const Remover := preload("res://src/duplicate_remover.gd")
const Page := preload("res://src/duplicates_page.gd")

var work := ProjectSettings.globalize_path("user://duplicates_test")
var library := work.path_join("library")
var bin := work.path_join("bin")
var failed := 0
var _trashed := 0


func check(what: String, got: Variant, want: Variant) -> void:
	var ok: bool = str(got) == str(want)
	failed += 0 if ok else 1
	print("%s  %s%s" % ["PASS" if ok else "FAIL", what, "" if ok else "  got %s, wanted %s" % [got, want]])


func put(path: String, text: String) -> void:
	var full := library.path_join(path)
	DirAccess.make_dir_recursive_absolute(full.get_base_dir())
	var f := FileAccess.open(full, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func pack(folder: String) -> void:
	put(folder + "/tree.png", "a picture of a tree")
	put(folder + "/sub/rock.obj", "v 0 0 0 and more")
	put(folder + "/readme.txt", "thanks")
	put(folder + "/empty.txt", "")


## Never follows links, so it cannot empty the folder a link leads to.
func wipe(path: String) -> void:
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.include_hidden = true
	for f in dir.get_files():
		DirAccess.remove_absolute(path.path_join(f))
	for d in dir.get_directories():
		if not dir.is_link(path.path_join(d)):
			wipe(path.path_join(d))
	DirAccess.remove_absolute(path)


func search(roots: Array[String]) -> Array:
	var finder := Finder.new()
	finder.start(roots, work.path_join("fingerprints.bin"))
	return (await finder.finished)["rows"]


func remove(choices: Array) -> Dictionary:
	var remover := Remover.new()
	remover.delete(choices)
	return await remover.finished


func short(path: String) -> String:
	return path.trim_prefix(library + "/")


func places(row: Dictionary) -> Array:
	return row["places"].map(func(p: Dictionary) -> String: return short(p["folder"]) if row["whole"] else "+".join(p["files"].map(short)))


## The tick of one place of a row, as the page hands it over.
func tick(row: Dictionary, at: int) -> Dictionary:
	var place: Dictionary = row["places"][at]
	return {"whole": row["whole"], "folder": place["folder"], "files": place["files"], "size": row["size"],
		"others": row["places"].filter(func(p: Dictionary) -> bool: return p != place)}


func there(path: String) -> bool:
	return DirAccess.dir_exists_absolute(library.path_join(path)) or FileAccess.file_exists(library.path_join(path))


func _to_bin(path: String) -> int:
	_trashed += 1
	return DirAccess.rename_absolute(path, bin.path_join("%d_%s" % [_trashed, path.get_file()]))


func _ready() -> void:
	wipe(work)
	DirAccess.make_dir_recursive_absolute(bin)
	print("    the real bin of this drive: ", Remover._try_bin(Remover.drive_of(work), work))
	Remover.trash = _to_bin
	await _finding()
	await _deleting()
	await _following()
	wipe(work)
	print("ALL PASSED" if failed == 0 else "%d FAILED" % failed)
	get_tree().quit(failed)


func _finding() -> void:
	pack("A/Forest")
	pack("B/Forest copy")
	pack("C/Forest")
	put("C/Forest/extra.png", "only here")          # Not a full copy.
	put("D/tree again.png", "a picture of a tree")  # A single file with another name.
	put("D/other.png", "A picture of a tree")       # Same size, other contents.
	var rows := await search([library])
	check("whole folders come first", [rows[0]["whole"], places(rows[0])], [true, ["A/Forest", "B/Forest copy"]])
	check("a folder with one more file is no copy", rows.filter(func(r: Dictionary) -> bool: return r["whole"]).size(), 1 + 1)
	check("its equal part is found", places(rows[1]), ["A/Forest/sub", "B/Forest copy/sub", "C/Forest/sub"])
	var single: Array = rows.filter(func(r: Dictionary) -> bool: return not r["whole"])
	check("single files are found by contents", [single.size(), places(single[0])], [1, ["A/Forest/tree.png", "B/Forest copy/tree.png", "C/Forest/tree.png", "D/tree again.png"]])
	check("same size is not enough", str(rows).contains("other.png"), false)
	check("a source inside another is not read twice", Finder.apart([library, library.path_join("A"), library.to_upper()]).size(), 1)
	check("time left", [Page.time_left(5, 10, 100), Page.time_left(600, 45000, 221000), Page.time_left(60, 100, 60100), Page.time_left(60, 99, 100)],
		["", " About 39 minutes left in this step.", " About 10.0 hours left in this step.", " Less than a minute left in this step."])
	var big := "x".repeat(Finder.HEAD) + "end one"
	put("E/one.png", big)
	put("F/two.png", big.replace("one", "two"))
	rows = await search([library])
	check("files that only start the same differ", str(rows).contains("two.png"), false)
	if OS.get_name() == "Windows":
		OS.execute("cmd", ["/c", "mklink", "/J", library.path_join("Link").replace("/", "\\"), library.path_join("A").replace("/", "\\")])
		check("the link was made", there("Link/Forest/tree.png"), true)
		rows = await search([library])
		check("a link to a folder is not a copy", str(rows).contains("/Link"), false)


func _deleting() -> void:
	var rows := await search([library])
	var row: Dictionary = rows[0]
	var report := await remove([tick(row, 0), tick(row, 1)])
	check("never all copies, even when all are chosen", [report["deleted"].size(), there("A/Forest"), there("B/Forest copy")], [0, true, true])

	put("B/Forest copy/tree.png", "a picture of a TREE")
	report = await remove([tick(row, 1)])
	check("a copy that changed since is left alone", [report["deleted"].size(), there("B/Forest copy"), report["skipped"][0][1]], [0, true, "The two copies are no longer the same"])
	put("B/Forest copy/tree.png", "a picture of a tree")
	put("B/Forest copy/new.png", "just added")
	report = await remove([tick(row, 1)])
	check("a copy with a new file is left alone", [report["deleted"].size(), there("B/Forest copy/new.png")], [0, true])
	DirAccess.remove_absolute(library.path_join("B/Forest copy/new.png"))

	if OS.get_name() == "Windows":
		var trap := tick(row, 0)
		trap["others"] = [{"folder": library.path_join("Link/Forest"), "files": []}]
		report = await remove([trap])
		check("two ways to one folder are not two copies", [report["deleted"].size(), there("A/Forest/tree.png")], [0, true])
		check("one folder is recognised through another path", [Remover._is_same_place(library.path_join("A/Forest"), library.path_join("Link/Forest")), Remover._is_same_place(library.path_join("A/Forest"), library.path_join("B/Forest copy"))], [true, false])
		trap = {"whole": false, "folder": library.path_join("A/Forest"), "files": [library.path_join("A/Forest/tree.png")], "size": 1,
			"others": [{"folder": library.path_join("Link/Forest"), "files": [library.path_join("Link/Forest/tree.png")]}]}
		report = await remove([trap])
		check("two ways to one file are not two copies", [report["deleted"].size(), there("A/Forest/tree.png")], [0, true])

	# One row keeps a folder while another row deletes a file inside it.
	var single: Dictionary = rows.filter(func(r: Dictionary) -> bool: return not r["whole"])[0]
	report = await remove([tick(row, 1), tick(single, 0)])
	check("a kept folder is not hollowed out by another row", [there("A/Forest/tree.png"), there("B/Forest copy")], [false, true])
	put("A/Forest/tree.png", "a picture of a tree")

	report = await remove([tick(row, 1)])
	check("a real copy goes", [report["deleted"].size(), there("B/Forest copy"), there("A/Forest/sub/rock.obj")], [1, false, true])
	check("and it is in the bin, complete", DirAccess.get_files_at(bin.path_join("%d_Forest copy" % _trashed)).size(), 3)
	check("no test files are left in the kept folder", Array(DirAccess.get_files_at(library.path_join("A/Forest"))), ["empty.txt", "readme.txt", "tree.png"])

	rows = await search([library])
	single = rows.filter(func(r: Dictionary) -> bool: return not r["whole"])[0]
	report = await remove([tick(single, 1), tick(single, 2)])
	check("of single files one stays", [report["deleted"].size(), there("A/Forest/tree.png"), there("C/Forest/tree.png"), there("D/tree again.png")], [2, true, false, false])
	check("nothing left to report", (await search([library])).filter(func(r: Dictionary) -> bool: return not r["whole"]).size(), 0)


## Collections, corrections and the catalog after a delete.
func _following() -> void:
	for folder: String in ["Main/Ships", "Spare/Ships"]:
		DirAccess.make_dir_recursive_absolute(library.path_join(folder))
		var img := Image.create_empty(16, 16, false, Image.FORMAT_RGBA8)
		img.fill(Color.RED)
		img.save_png(library.path_join(folder + "/boat.png"))
	var catalog := Catalog.new(work.path_join("data"))
	var source := catalog.add_source(library)
	await scan(catalog, source)
	var collections := Collections.new(catalog)
	var spare: Dictionary = {}
	for p: Dictionary in catalog.packages:
		if p["path"] == "Spare/Ships":
			spare = catalog.package(p["id"])
	check("the copy is a package of its own", spare.is_empty(), false)
	collections.toggle(Collections.FAVORITES, Collections.item_of(spare, spare["cards"][0]))
	collections.toggle(Collections.FAVORITES, Collections.item_of(spare))
	catalog.set_override(spare, spare["cards"][0], {"cols": 2, "rows": 1})
	check("a folder with favorites counts them", collections.count_in(source["id"], "Spare/Ships"), 2)
	check("a file is found in the catalog", catalog.card_at(library.path_join("Spare/Ships/boat.png"), false), [spare["id"], 0])

	_to_bin(library.path_join("Spare/Ships"))
	var from := catalog.place_of(library.path_join("Spare/Ships"))
	var to := catalog.place_of(library.path_join("Main/Ships"))
	collections.move(from, to)
	catalog.move_corrections(from, to)
	await scan(catalog, source)
	check("before tidying it is missing", catalog.missing_packages().size(), 1)
	catalog.forget_deleted({library.path_join("Spare/Ships").to_lower(): true})
	check("what the app deleted is not reported as missing", catalog.missing_packages().size(), 0)
	var found := collections.resolve(Collections.FAVORITES)
	check("favorites follow to the copy that stays", [found["found"].size(), found["lost"].size()], [2, 0])
	check("corrections follow too", catalog.overrides.keys(), ["%s|Main/Ships/boat.png|" % source["id"]])


func scan(catalog: Catalog, source: Dictionary) -> void:
	var scanner := Scanner.new()
	scanner.batch.connect(func(found: Array) -> void: catalog.store_batch(source["id"], found))
	scanner.start(source["path"], catalog.known(source["id"]))
	catalog.finish_scan(source["id"], await scanner.finished)
