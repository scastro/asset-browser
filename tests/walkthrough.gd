extends Node
## Opens a folder of your own in the real app and saves pictures of the main screens to tests/out.
## Run: Godot --path . res://tests/walkthrough.tscn -- --data=<empty folder> --add=<asset folder>

const Catalog := preload("res://src/catalog.gd")
const KINDS: Array[String] = ["model", "image", "animation"]

var app: Control
var out := "res://tests/out"


func shot(title: String) -> void:
	app.queue_redraw()  # The app only draws when something changes, so ask for a frame.
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("%s/%s.png" % [out, title])


func wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


## Waits until the scan and all thumbnails in view are done.
func settle() -> void:
	for i in 600:
		await wait(0.1)
		if app._scanner == null and app.thumbs._images.is_empty() and app.thumbs._models.is_empty() and app.thumbs._busy.is_empty():
			return


## Shows the first asset of a kind, in the panel and in the large view.
func look(kind: int) -> void:
	for p: Dictionary in app.catalog.packages:
		var at: int = p["kinds"].find(kind)
		if at < 0:
			continue
		app.open(p["id"])
		await settle()
		var full: Dictionary = app.catalog.package(p["id"])
		app._viewer.show_asset(full, full["cards"][at])
		await wait(1.0)
		await shot(KINDS[kind])
		app._viewer.set_large(true)
		await wait(0.3)
		await shot(KINDS[kind] + "_large")
		app._viewer.set_large(false)
		return


func _ready() -> void:
	if not Array(OS.get_cmdline_user_args()).any(func(arg: String) -> bool: return arg.begins_with("--data=")):
		print("Add -- --data=<empty folder> --add=<asset folder>, so your own catalog is left alone.")
		get_tree().quit(1)
		return
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(out))
	app = load("res://main.tscn").instantiate()
	add_child(app)
	await wait(0.5)
	await settle()
	for p: Dictionary in app.catalog.packages:
		print("- ", p["path"], " | ", app._summary(p), " | ", Catalog.state_of(p))
	await shot("packages")
	for kind in KINDS.size():
		await look(kind)
	app._go(app.Page.ASSETS)
	await settle()
	await shot("all_assets")
	get_tree().quit()
