extends Node
## Checks scans that go wrong or stop half way, and how folders and models become packages and cards.
## Run: Godot --headless --path . res://tests/scanning.tscn

const Catalog := preload("res://src/catalog.gd")
const Scanner := preload("res://src/scanner.gd")
const Grouping := preload("res://src/grouping.gd")
const TextCatalog := preload("res://src/text_catalog.gd")
const Loader := preload("res://src/asset_loader.gd")
const FbxTextures := preload("res://src/fbx_textures.gd")

var work := ProjectSettings.globalize_path("user://scanning_test")
var library := work.path_join("library")
var failed := 0


## Takes a folder away at an exact moment: before folder number "at_folder", or before package number "at_package".
class Unplugged extends Scanner:
	var take := ""
	var at_folder := -1
	var at_package := -1
	var _walked := 0
	var _signed := 0

	func _walk(rel: String, package: String, choosing: bool) -> void:
		_walked += 1
		if _walked == at_folder:
			DirAccess.rename_absolute(take, take + "_away")
		super(rel, package, choosing)

	func _signature(path: String) -> String:
		_signed += 1
		if _signed == at_package:
			DirAccess.rename_absolute(take, take + "_away")
		return super(path)


## Hides one folder just while its package is built, like a drive that drops out for a second.
class Blink extends Scanner:
	var folder := ""

	func _signature(path: String) -> String:
		if path == folder.get_file():
			DirAccess.rename_absolute(folder, folder + "_away")
		elif DirAccess.dir_exists_absolute(folder + "_away"):
			DirAccess.rename_absolute(folder + "_away", folder)
		return super(path)


func check(what: String, got: Variant, want: Variant) -> void:
	var ok: bool = str(got) == str(want)
	failed += 0 if ok else 1
	print("%s  %s%s" % ["PASS" if ok else "FAIL", what, "" if ok else "  got %s, wanted %s" % [got, want]])


func put(path: String, text: String = "x") -> void:
	var full := library.path_join(path)
	DirAccess.make_dir_recursive_absolute(full.get_base_dir())
	var f := FileAccess.open(full, FileAccess.WRITE)
	f.store_string(text)
	f.close()


func picture(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(library.path_join(path).get_base_dir())
	Image.create_empty(16, 16, false, Image.FORMAT_RGBA8).save_png(library.path_join(path))


func wipe(path: String) -> void:
	for f in DirAccess.get_files_at(path):
		DirAccess.remove_absolute(path.path_join(f))
	for d in DirAccess.get_directories_at(path):
		wipe(path.path_join(d))
	DirAccess.remove_absolute(path)


func scan(catalog: Catalog, source: Dictionary, scanner: Scanner) -> Dictionary:
	scanner.batch.connect(func(found: Array) -> void: catalog.store_batch(source["id"], found))
	scanner.start(source["path"], catalog.known(source["id"]), catalog.source(source["id"]).get("unpacked", {}).duplicate())
	var report: Dictionary = await scanner.finished
	report["missing"] = catalog.finish_scan(source["id"], report)
	return report


func fresh(title: String) -> Array:
	var catalog := Catalog.new(work.path_join(title))
	return [catalog, catalog.add_source(library)]


func paths(catalog: Catalog) -> Array:
	var all := catalog.packages.map(func(p: Dictionary) -> String: return p["path"])
	all.sort()
	return all


func _ready() -> void:
	if DirAccess.dir_exists_absolute(work):
		wipe(work)
	await _interrupted()
	wipe(work)
	await _packages()
	wipe(work)
	await _zips()
	_models()
	wipe(work)
	_animations()
	wipe(work)
	await _folders()
	wipe(work)
	_characters()
	_textures()
	print("ALL PASSED" if failed == 0 else "%d FAILED" % failed)
	get_tree().quit(failed)


func _interrupted() -> void:
	for i in 8:
		picture("Pack %d/tree.png" % i)
	var made := fresh("data")
	var catalog: Catalog = made[0]
	var source: Dictionary = made[1]
	await scan(catalog, source, Scanner.new())
	check("all packs found", catalog.packages.size(), 8)

	var cut := Unplugged.new()
	cut.take = library
	cut.at_folder = 4
	var report := await scan(catalog, source, cut)
	check("unplugged while reading folders: noticed", report["lost"], true)
	check("unplugged while reading folders: nothing missing", catalog.missing_packages().size(), 0)
	DirAccess.rename_absolute(library + "_away", library)

	for i in 8:
		picture("Pack %d/rock.png" % i)
	cut = Unplugged.new()
	cut.take = library
	cut.at_package = 4
	cut.batch_ms = -1
	report = await scan(catalog, source, cut)
	check("unplugged while building: noticed", report["lost"], true)
	check("unplugged while building: nothing missing", catalog.missing_packages().size(), 0)
	check("unplugged while building: earlier packs were saved", catalog.packages.filter(func(p: Dictionary) -> bool: return p["images"] == 2).size(), 3)
	DirAccess.rename_absolute(library + "_away", library)

	cut = Unplugged.new()
	cut.take = library.path_join("Pack 2")
	cut.at_folder = 4  # The root is 1, so this is Pack 2, just before it is opened.
	report = await scan(catalog, source, cut)
	check("one unreadable folder: the rest is finished", report["complete"], true)
	check("one unreadable folder: not missing", catalog.missing_packages().size(), 0)
	await scan(catalog, source, Scanner.new())
	check("a folder that is really gone is missing", catalog.missing_packages().size(), 1)

	# The drive drops out for a moment and is back before the scan ends.
	for i in 3:
		picture("Pack 4/walk_%d.png" % i)
	var blink := Blink.new()
	blink.folder = library.path_join("Pack 4")
	report = await scan(catalog, source, blink)
	check("a drive that blinks: old entry is kept", catalog.packages.filter(func(p: Dictionary) -> bool: return p["path"] == "Pack 4")[0]["images"], 2)
	check("a drive that blinks: nothing missing", report["missing"], 0)
	await scan(catalog, source, Scanner.new())
	check("a drive that blinks: next check picks it up", catalog.packages.filter(func(p: Dictionary) -> bool: return p["path"] == "Pack 4")[0]["animations"], 1)

	# A newer version of the app may divide the same folders differently.
	DirAccess.rename_absolute(library.path_join("Pack 1"), library.path_join("Pack 1_gone"))
	source["rules"] = 0
	catalog.store_batch(source["id"], [{"path": "Pack 3/", "sig": "", "name": "Old part", "cards": [], "info": {}, "failed": {}, "cover": -1}])
	catalog.packages.filter(func(p: Dictionary) -> bool: return p["path"] == "Pack 3/")[0]["missing"] = true  # An earlier version said so.
	report = await scan(catalog, source, Scanner.new())
	check("a merged folder is dropped, a deleted one is missing", [report["missing"], paths(catalog).has("Pack 3/"), paths(catalog).has("Pack 1")], [1, false, true])
	DirAccess.rename_absolute(library.path_join("Pack 1_gone"), library.path_join("Pack 1"))

	# Closing the app during the first scan keeps what was found.
	DirAccess.rename_absolute(library.path_join("Pack 2_away"), library.path_join("Pack 2"))
	made = fresh("half")
	catalog = made[0]
	source = made[1]
	cut = Unplugged.new()
	cut.take = library
	cut.at_package = 4
	cut.batch_ms = -1
	await scan(catalog, source, cut)
	DirAccess.rename_absolute(library + "_away", library)
	catalog = Catalog.new(work.path_join("half"))
	source = catalog.sources[0]
	check("half a first scan survives a restart", catalog.packages.size(), 3)
	report = await scan(catalog, source, Scanner.new())
	check("the next scan skips what is done", report["same"].size(), 3)
	check("the next scan finds the rest", catalog.packages.size(), 8)
	check("a resumed first scan flags nothing as new", catalog.packages.filter(func(p: Dictionary) -> bool: return p.get("new", false)).size(), 0)


func _packages() -> void:
	for i in 4:
		var code := ("asset %d" % i).md5_text()
		picture("Bundle/City/%s/preview.png" % code)
		put("Bundle/City/%s/asset.meta" % code)
		put("Bundle/City/%s/asset" % code)
		put("Bundle/City/%s/pathname" % code, "Assets/City/Walls/Wall_%d.prefab\n00" % i)
	for action: String in ["01-Idle", "02-Walk", "03-Die"]:
		picture("Bundle/Zombies/PNG File/Zombie 01/%s/a.png" % action)
		picture("Bundle/Zombies/PNG File/Zombie 02/%s/a.png" % action)
	picture("Bundle/Icons 700/1-100/a.png")
	picture("Bundle/Icons 700/101-200/a.png")
	picture("Bundle/Forest/tree.png")
	picture("Bundle/Skill Set/32x32px/a.png")
	picture("Bundle/Skill Set/128x128px/a.png")
	picture("Bundle/Badges/icon (80 \u0425 80)/a.png")
	picture("Bundle/Badges/icon (150 \u0425 150)/a.png")
	var made := fresh("data")
	var catalog: Catalog = made[0]
	await scan(catalog, made[1], Scanner.new())
	check("contents folders are not packages", paths(catalog), ["Bundle/Badges", "Bundle/City", "Bundle/Forest", "Bundle/Icons 700", "Bundle/Skill Set", "Bundle/Zombies"])
	var city: Dictionary = catalog.packages.filter(func(p: Dictionary) -> bool: return p["path"] == "Bundle/City")[0]
	check("Unity assets get their real names", city["names"], ["wall_0", "wall_1", "wall_2", "wall_3"])

	check("text copy is saved", await TextCatalog.new().write(catalog, get_tree()), true)
	var lines := FileAccess.get_file_as_string(catalog.home.path_join("packages.tsv")).strip_edges().split("\n")
	check("one line per package", lines.size(), 7)
	check("a package line", "\t".join(["City", 0, 4, 0, 0, "ok", "library", library.path_join("Bundle/City")].map(func(v: Variant) -> String: return str(v))) in lines, true)
	lines = FileAccess.get_file_as_string(catalog.home.path_join("assets.tsv")).trim_suffix("\n").split("\n")
	check("one line per asset", lines.size(), 1 + 4 + 1 + 2 + 6 + 2 + 2)
	check("an asset line", "\t".join(["tree", "image", "png", "Forest", "ok", library.path_join("Bundle/Forest/tree.png"), ""]) in lines, true)


func archive(path: String, names: Array) -> void:
	DirAccess.make_dir_recursive_absolute(library.path_join(path).get_base_dir())
	var zip := ZIPPacker.new()
	zip.open(library.path_join(path))
	for title: String in names:
		zip.start_file(title)
		zip.write_file("x".to_utf8_buffer())
		zip.close_file()
	zip.close()


func _zips() -> void:
	for title: String in ["Done", "Partly", "Empty", "Alone", "Newer"]:
		archive("Bundle/%s.zip" % title, ["art/a.png", "art/b.png", "readme.txt"])
	for path: String in ["Done/art/a.png", "Done/art/b.png", "Partly/art/a.png", "Newer/art/a.png"]:
		put("Bundle/" + path)
	put("Bundle/Newer/art/b.png", "edited since")
	DirAccess.make_dir_recursive_absolute(library.path_join("Bundle/Empty"))
	var made := fresh("data")
	var catalog: Catalog = made[0]
	await scan(catalog, made[1], Scanner.new())
	var zipped: Dictionary = {}
	for p: Dictionary in catalog.packages:
		for card: Dictionary in catalog.package(p["id"])["cards"]:
			if card["z"] != "":
				zipped[str(card["p"]).get_file()] = true
	var names := zipped.keys()
	names.sort()
	check("only a fully unpacked zip is skipped", names, ["Alone.zip", "Empty.zip", "Newer.zip", "Partly.zip"])
	var before: Dictionary = made[1]["unpacked"].duplicate()
	await scan(catalog, made[1], Scanner.new())
	check("the answer is remembered", made[1]["unpacked"], before)
	DirAccess.remove_absolute(library.path_join("Bundle/Done/art/b.png"))
	await scan(catalog, made[1], Scanner.new())
	check("a zip returns when its unpacked copy loses a file", catalog.packages.any(func(p: Dictionary) -> bool:
		return catalog.package(p["id"])["cards"].any(func(c: Dictionary) -> bool: return str(c["p"]).ends_with("Done.zip") and not c.get("gone", false))), true)


func _folders() -> void:
	picture("Pack A/tree.png")
	picture("Pack B/ship.png")
	var made := fresh("data")
	var catalog: Catalog = made[0]
	var first: Dictionary = made[1]
	var other_path := work.path_join("other")
	DirAccess.make_dir_recursive_absolute(other_path.path_join("Pack C"))
	Image.create_empty(16, 16, false, Image.FORMAT_RGBA8).save_png(other_path.path_join("Pack C/coin.png"))
	await get_tree().create_timer(0.05).timeout  # Folder ids come from the clock.
	var other := catalog.add_source(other_path)
	await scan(catalog, first, Scanner.new())
	await scan(catalog, other, Scanner.new())
	for p: Dictionary in catalog.packages:
		var full := catalog.package(p["id"])
		var thumb := catalog.thumb_path(full, full["cards"][0])
		DirAccess.make_dir_recursive_absolute(thumb.get_base_dir())
		Image.create_empty(4, 4, false, Image.FORMAT_RGBA8).save_webp(thumb)
		catalog.set_override(full, full["cards"][0], {"cols": 2, "rows": 1})

	catalog.clear_source(first["id"])
	check("a re-scan clears only that folder", paths(catalog), ["Pack C"])
	check("a re-scan keeps corrections", catalog.corrections_of(first["id"]).size(), 2)
	check("a re-scan keeps the folder", catalog.sources.size(), 2)
	await scan(catalog, first, Scanner.new())
	check("a re-scan finds everything again", paths(catalog), ["Pack A", "Pack B", "Pack C"])
	check("nothing is flagged as new after a re-scan", catalog.packages.filter(func(p: Dictionary) -> bool: return p.get("new", false)).size(), 0)

	catalog.remove_source(first["id"])
	check("removing a folder takes its packages", paths(catalog), ["Pack C"])
	check("removing a folder takes its corrections only", [catalog.corrections_of(first["id"]).size(), catalog.corrections_of(other["id"]).size()], [0, 1])
	check("removing a folder leaves its files alone", FileAccess.file_exists(library.path_join("Pack A/tree.png")), true)
	for i in 100:
		if DirAccess.get_directories_at(catalog.home.path_join("thumbs")).size() == 1:
			break
		await get_tree().create_timer(0.05).timeout
	check("its thumbnails are deleted, others stay", Array(DirAccess.get_directories_at(catalog.home.path_join("thumbs"))), [other["id"]])
	check("no package files are left behind", DirAccess.get_files_at(catalog.home.path_join("packages")).size(), 1)
	var reopened := Catalog.new(catalog.home)
	check("still removed after a restart", [reopened.sources.size(), reopened.packages.size(), reopened.overrides.size()], [1, 1, 1])


func cards(files: Array) -> Array:
	var raw := files.map(func(p: String) -> Dictionary: return {"p": p, "z": "", "e": p.get_extension()})
	var made := Grouping.build(raw, library).map(func(c: Dictionary) -> String: return "%s: %s" % [c["n"], "+".join(c["f"])])
	made.sort()
	return made


func _models() -> void:
	check("formats of one model are one card", cards(["P/fbx/chest.fbx", "P/obj/chest.obj", "P/gltf/chest.gltf.glb"]), ["chest: glb+fbx+obj"])
	check("same name in two folders is two models", cards(["P/bodies/1/model.obj", "P/bodies/2/model.obj"]), ["model (1): obj", "model (2): obj"])
	check("each model keeps its own formats", cards(["P/a/tree.fbx", "P/a/tree.obj", "P/b/tree.fbx", "P/b/tree.obj"]), ["tree (a): fbx+obj", "tree (b): fbx+obj"])
	check("no model file is dropped", cards(["P/x/a/tree.fbx", "P/x/b/tree.fbx", "P/y/tree.fbx"]), ["tree (x/a): fbx", "tree (x/b): fbx", "tree (y): fbx"])


## Saves numbered pictures that all look alike, and returns how many cards of each kind they become.
func numbered(names: Array) -> String:
	for path: String in names:
		DirAccess.make_dir_recursive_absolute(library.path_join(path).get_base_dir())
		var img := Image.create_empty(32, 32, false, Image.FORMAT_RGBA8)
		img.fill(Color(0.3, 0.5, 0.7))
		img.save_png(library.path_join(path))
	var kinds := {1: 0, 2: 0}
	for card: Dictionary in Grouping.build(names.map(func(p: String) -> Dictionary: return {"p": p, "z": "", "e": "png"}), library):
		kinds[card["k"]] += 1
	return "%d images, %d animations" % [kinds[1], kinds[2]]


func count(pattern: String, from: int, to: int) -> Array:
	return range(from, to + 1).map(func(i: int) -> String: return pattern % i)


func _animations() -> void:
	var still := "8 images, 0 animations"
	var moving := "0 images, 1 animations"
	check("numbered icons are images", numbered(count("Icon set 700/1-100/%03d.png", 1, 8)), still)
	check("icons in one word", numbered(count("armoriconpack/gloves/gloves_%d.png", 1, 8)), still)
	check("tiles that count from 0", numbered(count("Pixel/Tiles/tile_%04d.png", 0, 7)), still)
	check("buttons", numbered(count("Pack/Buttons/Button (%d).png", 1, 8)), still)
	check("variants of a thing", numbered(count("Fish/PNG/fish_%02d.png", 1, 8)), still)
	check("dice are not dying", numbered(count("Board/Dice/dieRed%d.png", 1, 8)), still)
	check("backgrounds", numbered(count("Pixel/Background/background_%04d.png", 0, 7)), still)
	check("a named movement", numbered(count("Hero/PNG/hero_walk_%d.png", 1, 8)), moving)
	check("a movement inside a word", numbered(count("Wolf/art/wolfWALKright (%d).png", 1, 8)), moving)
	check("a sequence after capitals", numbered(count("Coins/128/GoldCoinPNGSequence%04d.png", 1, 8)), moving)
	check("a folder named after the movement", numbered(count("Archer/Hit/%d.png", 0, 7)), moving)
	check("exported frames", numbered(count("Mage/Ward/Mage-Ward__%03d.png", 0, 7)), moving)
	check("long export numbers", numbered(count("Slots/doors/open_door_%05d.png", 0, 7)), moving)
	check("an exported button", numbered(count("Slots/buttons/buy_button/buy_button_%05d.png", 0, 7)), moving)
	check("bare numbers in an animation pack", numbered(count("Sprite sheet animation/Sprite/bird 8/%d.png", 1, 8)), moving)
	check("an animated button", numbered(count("Slots/buttons/spin_button_animation_%d.png", 1, 8)), moving)
	check("one odd set among animations", numbered(count("Hero/seq/walk (%d).png", 1, 4) + count("Hero/seq/run (%d).png", 1, 4) + count("Hero/seq/duck (%d).png", 1, 4)), "0 images, 3 animations")


func _characters() -> void:
	var holder := Node3D.new()
	var people: Array[MeshInstance3D] = []
	for title: String in ["C_Boxer", "C_Reporter", "C_HippsterMan"]:
		var person := MeshInstance3D.new()
		person.name = title
		person.mesh = BoxMesh.new()
		person.skin = Skin.new()
		holder.add_child(person)
		people.append(person)
	check("characters in one spot are found", Loader.stacked(holder).size(), 3)
	var textures: Array[Dictionary] = []
	for title: String in ["Pack_Boxer_Black", "Pack_Boxer_White", "Pack_HipsterGuy_Black", "Pack_HipsterGuy_White", "Pack_PressGuy_Black", "Pack_PressGuy_White"]:
		textures.append({"n": title})
	var picks := Loader._texture_per_mesh(people, textures)
	check("each character gets its own texture", people.map(func(p: MeshInstance3D) -> String: return picks[p]["n"]), ["Pack_Boxer_Black", "Pack_PressGuy_Black", "Pack_HipsterGuy_Black"])
	people[0].name = "C_King"
	people[1].name = "C_GoblinKing"
	people[2].name = "C_Knight_Heavy_02"
	textures.clear()
	for title: String in ["Goblin_King", "King", "Knight_Dark", "Knight_Heavy", "Knight_Heavy_02", "Princess"]:
		textures.append({"n": title})
	picks = Loader._texture_per_mesh(people, textures)
	check("the closest whole name wins", people.map(func(p: MeshInstance3D) -> String: return picks[p]["n"]), ["King", "Goblin_King", "Knight_Heavy_02"])
	people[1].position.x = 5.0
	check("parts in different places are one model", Loader.stacked(holder).size(), 0)
	holder.free()


## One record of a binary FBX file. Whole numbers and text are the only values the reader needs.
func fbx_node(title: String, values: Array, children: Array, at: int) -> PackedByteArray:
	var body := PackedByteArray()
	for value: Variant in values:
		var part := PackedByteArray()
		if value is int:
			part.resize(9)
			part[0] = "L".unicode_at(0)
			part.encode_s64(1, value)
		else:
			var text: PackedByteArray = value.to_utf8_buffer()
			part.resize(5)
			part[0] = "S".unicode_at(0)
			part.encode_u32(1, text.size())
			part.append_array(text)
		body.append_array(part)
	var head := PackedByteArray()
	head.resize(13)
	head.encode_u32(4, values.size())
	head.encode_u32(8, body.size())
	head[12] = title.length()
	head.append_array(title.to_ascii_buffer())
	head.append_array(body)
	for child: Array in children:
		head.append_array(fbx_node(child[0], child[1], child[2], at + head.size()))
	if not children.is_empty():
		var close := PackedByteArray()
		close.resize(13)
		head.append_array(close)
	head.encode_u32(0, at + head.size())
	return head


func fbx_file() -> PackedByteArray:
	var data := "Kaydara FBX Binary  ".to_ascii_buffer()
	data.resize(27)
	data.encode_u32(23, 7400)
	data.append_array(fbx_node("Objects", [], [
		["Material", [1, "Walls"], []], ["Material", [2, "Roof"], []],
		["Texture", [11, "a"], [["RelativeFilename", ["C:\\art\\Walls_Albedo.psd"], []]]],
		["Texture", [12, "b"], [["RelativeFilename", ["Roof_Normal.png"], []]]],
		["Texture", [13, "c"], [["RelativeFilename", ["Roof_Albedo.png"], []]]]], data.size()))
	data.append_array(fbx_node("Connections", [], [
		["C", ["OP", 11, 1, "DiffuseColor"], []], ["C", ["OP", 12, 2, "NormalMap"], []], ["C", ["OP", 13, 2, "DiffuseColor"], []]], data.size()))
	data.resize(data.size() + 13)
	return data


func _textures() -> void:
	var read := FbxTextures.new().read(fbx_file())
	check("an FBX tells which texture each material wants", [read.get("Walls"), read.get("Roof"), read[""].size()], ["Walls_Albedo.psd", "Roof_Albedo.png", 3])
	check("a damaged FBX is harmless", FbxTextures.new().read(fbx_file().slice(0, 150))[""] is Array, true)
	var pics := func(files: Array) -> Array:
		return files.map(func(p: String) -> Dictionary: return {"n": p.get_file().get_basename(), "p": p, "z": "", "e": p.get_extension(), "k": 1})
	var name_of := func(found: Dictionary) -> String: return found.get("p", "")
	var card := {"n": "gate", "p": "Pack/Dark/gate.fbx", "z": "", "e": "fbx", "k": 0}
	check("the texture asked for, in another format", name_of.call(Loader._same_name("Medieval_Texture.psd", card, pics.call(["Pack/Undead_01.png", "Pack/Medieval_Texture.png"]))), "Pack/Medieval_Texture.png")
	check("the nearest folder wins", name_of.call(Loader._same_name("t.png", card, pics.call(["Pack/Light/t.png", "Pack/Dark/t.png"]))), "Pack/Dark/t.png")
	check("nearly the same name", name_of.call(Loader._close_name("City_Texture.psd", pics.call(["Billboards.png", "SimpleCity_Texture.png"]))), "SimpleCity_Texture.png")
	check("the number counts", name_of.call(Loader._close_name("human_building_2.png", pics.call(["Human_Village_1_Albedo.png", "Human_Village_2_Albedo.png", "Human_Village_2_Gloss.png"]))), "Human_Village_2_Albedo.png")
	check("a file name that says nothing matches nothing", name_of.call(Loader._close_name("texture.png", pics.call(["Dino_texture.png"]))), "")
	check("the words of a material", name_of.call(Loader._same_words("NatureMaterial", pics.call(["AsphaltCityPack.jpg", "NatureCityPack.jpg"]))), "NatureCityPack.jpg")
	check("a preview is not a texture", Loader._texture_score(card, pics.call(["Pack/Previews/gate.png"])[0]) < 0.5, true)
