extends RefCounted
## Favorites and the person's own collections of assets and packages.
##
## Kept in a file of their own, because the app cannot work them out again. A re-scan never touches them.
## An item remembers its file, not its place in the catalog, so it finds its way back after a re-scan.

signal changed

const Catalog := preload("res://src/catalog.gd")
const FAVORITES := "favorites"
const WHOLE := "*"   # Stands in for the asset when an item is a whole package.
const TEXT := "collections.tsv"

var catalog: Catalog
var list: Array = []    # { "id", "name", "items": key -> { "source", "package", "p", "z", "n" } }. Favorites come first.

var _places: Dictionary = {}   # package id -> { "stamp", "at": asset key -> card index }


func _init(owner_catalog: Catalog) -> void:
	catalog = owner_catalog
	var path := _path()
	var saved: Variant = Catalog._read(path)
	if saved is Array:
		list = saved
	elif FileAccess.file_exists(path):
		# Unreadable, but it was made by hand: keep it for a rescue instead of writing over it.
		DirAccess.rename_absolute(path, path + ".broken")
	if one(FAVORITES).is_empty():
		list.push_front({"id": FAVORITES, "name": "Favorites", "items": {}})


## What is stored for an asset, or for a whole package when there is no asset.
static func item_of(full: Dictionary, card: Dictionary = {}) -> Dictionary:
	var whole := card.is_empty()
	return {"source": full["source"], "package": full["id"], "p": full["path"] if whole else card["p"],
		"z": WHOLE if whole else card["z"], "n": full["name"] if whole else card["n"]}


static func key_of(item: Dictionary) -> String:
	return "%s|%s|%s" % [item["source"], item["p"], item["z"]]


func one(id: String) -> Dictionary:
	for c: Dictionary in list:
		if c["id"] == id:
			return c
	return {}


func has(id: String, item: Dictionary) -> bool:
	return one(id).get("items", {}).has(key_of(item))


func toggle(id: String, item: Dictionary) -> void:
	var items: Dictionary = one(id)["items"]
	if not items.erase(key_of(item)):
		items[key_of(item)] = item
	_save()


## False for an empty name or one that is taken. "except" is the collection being renamed.
func is_free(title: String, except: String = "") -> bool:
	title = title.strip_edges().to_lower()
	return title != "" and not list.any(func(c: Dictionary) -> bool: return c["id"] != except and str(c["name"]).to_lower() == title)


func create(title: String) -> String:
	var stamp := int(Time.get_unix_time_from_system() * 1000)
	while not one("%x" % stamp).is_empty():
		stamp += 1
	list.append({"id": "%x" % stamp, "name": title.strip_edges(), "items": {}})
	_save()
	return "%x" % stamp


func rename(id: String, title: String) -> void:
	one(id)["name"] = title.strip_edges()
	_save()


func remove(id: String) -> void:
	if id != FAVORITES:
		list = list.filter(func(c: Dictionary) -> bool: return c["id"] != id)
		_save()


func remove_items(id: String, keys: Array) -> void:
	for key: String in keys:
		one(id)["items"].erase(key)
	_save()


## How many items come from a folder. One that is in two collections counts twice.
func count_from(source: String) -> int:
	var n := 0
	for c: Dictionary in list:
		for item: Dictionary in c["items"].values():
			n += 1 if item["source"] == source else 0
	return n


## How many items lie in a folder, or are that folder.
func count_in(source: String, path: String) -> int:
	var n := 0
	for c: Dictionary in list:
		for item: Dictionary in c["items"].values():
			n += 1 if item["source"] == source and (item["p"] == path or str(item["p"]).begins_with(path + "/")) else 0
	return n


## Lets items follow when a copy is deleted: they point to the copy that stays. Both are { "source", "p" }.
func move(from: Dictionary, to: Dictionary) -> void:
	if count_in(from["source"], from["p"]) == 0:
		return
	for c: Dictionary in list:
		var items: Dictionary = {}
		for key: String in c["items"]:
			var item: Dictionary = c["items"][key]
			if item["source"] == from["source"] and (item["p"] == from["p"] or str(item["p"]).begins_with(str(from["p"]) + "/")):
				item = item.merged({"source": to["source"], "p": str(to["p"]) + str(item["p"]).trim_prefix(from["p"]), "package": ""}, true)
			items[key_of(item)] = item
		c["items"] = items
	_save()


func drop_source(source: String) -> void:
	if count_from(source) == 0:
		return
	for c: Dictionary in list:
		for key: String in c["items"].keys():
			if c["items"][key]["source"] == source:
				c["items"].erase(key)
	_save()


## Where the items of a collection are in the catalog now: "found" holds [package index, card index] pairs,
## with -1 for a whole package. "lost" holds the keys of items the catalog does not have at the moment.
func resolve(id: String) -> Dictionary:
	var index: Dictionary = {}
	for i in catalog.packages.size():
		index[catalog.packages[i]["id"]] = i
	var found: Array = []
	var lost: Array = []
	var items: Dictionary = one(id).get("items", {})
	for key: String in items:
		var item: Dictionary = items[key]
		var at := _card_in(item, item["package"], index)
		if at < -1:
			# The app may have divided the folder differently since. Look for the package that holds the file now.
			var home := _package_with(item)
			at = _card_in(item, home, index)
			if at >= -1:
				item["package"] = home
		if at < -1:
			lost.append(key)
		else:
			found.append([index[item["package"]], at])
	found.sort()
	return {"found": found, "lost": lost}


## The card index of an item in a package, -1 for the package itself, or -2 if it is not there.
func _card_in(item: Dictionary, package: String, index: Dictionary) -> int:
	if not index.has(package):
		return -2
	var entry: Dictionary = catalog.packages[index[package]]
	if item["z"] == WHOLE:
		# A package that was merged into another one leads there.
		return -1 if entry["path"] == item["p"] or catalog.home_of(item["source"], item["p"]) == entry["path"] else -2
	var stamp := "%s|%d" % [entry["sig"], entry["names"].size()]
	if _places.get(package, {}).get("stamp", "") != stamp:
		var at: Dictionary = {}
		var cards: Array = catalog.peek(package)["cards"]
		for i in cards.size():
			at[Catalog.key_of(cards[i])] = i
		_places[package] = {"stamp": stamp, "at": at}
	return _places[package]["at"].get(Catalog.key_of(item), -2)


func _package_with(item: Dictionary) -> String:
	var home := catalog.home_of(item["source"], item["p"])
	return "" if home == "?" else (str(item["source"]) + "/" + home).md5_text()

func _path() -> String:
	return catalog.home.path_join("collections.bin")


func _save() -> void:
	Catalog._write(_path(), list)
	write_text()
	changed.emit()


## The plain text copy for other tools, like packages.tsv and assets.tsv.
func write_text() -> void:
	var file := FileAccess.open(catalog.home.path_join(TEXT), FileAccess.WRITE)
	if file == null:
		return
	file.store_line("\t".join(["collection", "type", "name", "file", "inside_zip"]))
	for c: Dictionary in list:
		for item: Dictionary in c["items"].values():
			var whole: bool = item["z"] == WHOLE
			var values := [c["name"], "package" if whole else "asset", item["n"], catalog.root_of(item).path_join(item["p"]).trim_suffix("/"), "" if whole else item["z"]]
			file.store_line("\t".join(values.map(func(v: String) -> String: return v.replace("\t", " ").replace("\n", " "))))
