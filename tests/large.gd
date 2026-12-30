extends Node
## Times the main screens with a made-up catalog of 240,000 assets.

const Catalog := preload("res://src/catalog.gd")


func _ready() -> void:
	var folder := "user://large_test_%d" % Time.get_ticks_usec()
	var catalog := Catalog.new(folder)
	var source := catalog.add_source(ProjectSettings.globalize_path("res://src"))
	var result: Array = []
	for p in 900:
		var cards: Array = []
		for c in 267:
			cards.append({"n": "asset %d chest %d" % [p, c], "k": [0, 1, 3][c % 3], "p": "Pack %d/file_%d.png" % [p, c], "z": "", "e": "png", "f": ["png"]})
		result.append({"path": "Pack %d" % p, "name": "Pack %d" % p, "sig": "x", "cards": cards, "info": {}, "failed": {}, "cover": 0})
	var t := Time.get_ticks_msec()
	catalog.store_batch(source["id"], result)
	print("save everything: %d ms" % (Time.get_ticks_msec() - t))
	t = Time.get_ticks_msec()
	catalog = Catalog.new(folder)
	print("open the app's catalog: %d ms" % (Time.get_ticks_msec() - t))
	var app: Control = load("res://main.tscn").instantiate()
	add_child(app)
	app._scan_queue.clear()
	app.catalog.sources = catalog.sources
	app.catalog.packages = catalog.packages
	app.catalog.home = folder
	t = Time.get_ticks_msec()
	app._go(app.Page.ASSETS)
	print("show all assets: %d ms, %s" % [Time.get_ticks_msec() - t, app._count.text])
	app._search.text = "chest 26"
	t = Time.get_ticks_msec()
	app._refresh()
	print("search: %d ms, %s" % [Time.get_ticks_msec() - t, app._count.text])
	app._search.text = ""
	app._refresh()
	await get_tree().process_frame
	t = Time.get_ticks_msec()
	app._grid.scroll_vertical = 4000000
	await get_tree().process_frame
	print("jump deep into the list: %d ms, %d cards alive" % [Time.get_ticks_msec() - t, app._grid.live().size()])
	get_tree().quit()
