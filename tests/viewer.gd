extends Node
## Clicks, drags and scrolls through the viewer, in the panel and in the large view.
## Run: Godot --headless --path . res://tests/viewer.tscn

var app: Control
var work := ProjectSettings.globalize_path("user://viewer_test")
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


func write(path: String, text: String) -> void:
	DirAccess.make_dir_recursive_absolute(work.path_join(path).get_base_dir())
	var file := FileAccess.open(work.path_join(path), FileAccess.WRITE)
	file.store_string(text)


func frames(n: int = 3) -> void:
	for i in n:
		await get_tree().process_frame


func mouse(at: Vector2, button: MouseButton, down: bool, twice: bool = false) -> void:
	var e := InputEventMouseButton.new()
	e.position = at
	e.global_position = at
	e.button_index = button
	e.pressed = down
	e.double_click = twice
	get_viewport().push_input(e, true)


func double_click(at: Vector2) -> void:
	for twice: bool in [false, true]:
		mouse(at, MOUSE_BUTTON_LEFT, true, twice)
		mouse(at, MOUSE_BUTTON_LEFT, false)
		await frames()


func drag(from: Vector2, by: Vector2, button: MouseButton) -> void:
	mouse(from, button, true)
	var e := InputEventMouseMotion.new()
	e.position = from + by
	e.global_position = from + by
	e.relative = by
	e.button_mask = (1 << (button - 1)) as MouseButtonMask
	get_viewport().push_input(e, true)
	mouse(from + by, button, false)
	await frames()


func press(key: Key) -> void:
	for down: bool in [true, false]:
		var e := InputEventKey.new()
		e.keycode = key
		e.pressed = down
		get_viewport().push_input(e, true)
	await frames()


func middle_of(c: Control) -> Vector2:
	return c.get_global_rect().get_center()


## The card on screen with this title.
func card(title: String) -> Control:
	for c: Control in app._grid.live().values():
		if c.title == title:
			return c
	return null


func _ready() -> void:
	if DirAccess.dir_exists_absolute(work):
		wipe(work)
	write("library/Props/a_crate.obj", "v 0 0 0\nv 1 0 0\nv 0 1 0\nv 0 0 1\nf 1 2 3\nf 1 2 4\nf 1 3 4\nf 2 3 4\n")
	write("library/Props/b_old.gif", "not supported")
	for title: String in ["c_apple", "d_pear"]:
		var img := Image.create_empty(16, 16, false, Image.FORMAT_RGBA8)
		img.fill(Color.RED)
		img.save_png(work.path_join("library/Props/%s.png" % title))
	get_window().size = Vector2i(1440, 900)
	app = load("res://main.tscn").instantiate()
	app.home = work.path_join("data")
	add_child(app)
	app.add_folder(work.path_join("library"))
	for i in 200:
		await get_tree().create_timer(0.05).timeout
		if app._scanner == null and app.catalog.packages.size() > 0:
			break
	await frames()
	var viewer: Control = app._viewer

	await double_click(middle_of(card("Props")))
	check("a double click on a package only opens it", [app.page == app.Page.PACKAGE, viewer.is_large()], [true, false])

	var place := middle_of(card("a_crate"))
	var wide: float = app._grid.size.x
	mouse(place, MOUSE_BUTTON_LEFT, true)
	mouse(place, MOUSE_BUTTON_LEFT, false)
	await frames()
	check("one click shows it in the panel", [viewer.card["n"], viewer.is_large()], ["a_crate", false])
	mouse(place, MOUSE_BUTTON_LEFT, true, true)
	mouse(place, MOUSE_BUTTON_LEFT, false)
	await frames()
	var stage: Control = viewer._stage_box
	check("the second click opens the large view over the app", [viewer.is_large(), app._grid.is_visible_in_tree(), app._grid.size.x], [true, true, wide])
	check("the model gets most of the window", stage.size.x > get_window().size.x * 0.6 and stage.size.y > get_window().size.y * 0.8, true)

	var view: SubViewport = viewer._stage
	var orbit: Vector2 = view.orbit
	var centre: Vector3 = view.centre
	var at := middle_of(stage)
	await drag(at, Vector2(80, 30), MOUSE_BUTTON_LEFT)
	check("dragging turns the model", [view.orbit != orbit, view.centre == centre], [true, true])
	orbit = view.orbit
	var before: Vector2 = view.camera.unproject_position(centre)
	await drag(at, Vector2(80, 30), MOUSE_BUTTON_RIGHT)
	var moved: Vector2 = view.camera.unproject_position(centre) - before
	check("right-dragging moves it along with the pointer", [view.orbit == orbit, moved.distance_to(Vector2(80, 30)) < 3.0], [true, true])
	var distance: float = view.distance
	mouse(at, MOUSE_BUTTON_WHEEL_UP, true)
	check("scrolling goes closer", view.distance < distance, true)
	for i in 100:
		mouse(at, MOUSE_BUTTON_WHEEL_UP, true)
	check("but never through it, and the rest stays drawn", [view.distance > 0.0, view.camera.far > view.home], [true, true])
	viewer.reset_view()
	check("the view can be reset", [is_equal_approx(view.distance, view.home), view.centre.is_equal_approx(centre)], [true, true])

	await press(KEY_LEFT)
	check("there is nothing before the first", viewer.card["n"], "a_crate")
	await press(KEY_RIGHT)
	await get_tree().create_timer(0.3).timeout
	check("the right arrow goes on, past files that cannot be shown", [viewer.card["n"], viewer.is_large()], ["c_apple", true])
	var player: Control = viewer._player
	at = player.size / 2.0 + Vector2(50, 20)
	var spot: Vector2 = (at - player.size / 2.0 - player.shift) / player.closer
	mouse(player.global_position + at, MOUSE_BUTTON_WHEEL_UP, true)
	var after: Vector2 = (at - player.size / 2.0 - player.shift) / player.closer
	check("a picture zooms around the pointer", [player.closer > 1.0, spot.distance_to(after) < 0.01], [true, true])
	var shift: Vector2 = player.shift
	await drag(middle_of(player), Vector2(40, 10), MOUSE_BUTTON_LEFT)
	check("a picture can be dragged", (player.shift - shift).is_equal_approx(Vector2(40, 10)), true)
	viewer._cols.get_line_edit().grab_focus()
	await press(KEY_RIGHT)
	check("arrows in a number field stay there", viewer.card["n"], "c_apple")
	viewer._cols.get_line_edit().release_focus()
	await press(KEY_RIGHT)
	check("and the next one", viewer.card["n"], "d_pear")

	check("the grid behind follows along", card("d_pear").selected, true)
	mouse(place, MOUSE_BUTTON_LEFT, true)
	mouse(place, MOUSE_BUTTON_LEFT, false)
	check("clicks do not reach the app behind it", viewer.card["n"], "d_pear")
	await press(KEY_ESCAPE)
	check("Escape goes back", [viewer.is_large(), app._grid.is_visible_in_tree(), player.closer], [false, true, 1.0])
	check("with the last one marked in the grid", [card("d_pear").selected, card("a_crate").selected], [true, false])
	check("the panel is as wide as before", viewer.size.x, 420.0)
	await get_tree().create_timer(0.8).timeout   # Right after closing, a double click is ignored.
	await double_click(middle_of(player))
	check("a double click on the preview opens it too", viewer.is_large(), true)
	await double_click(middle_of(viewer._close))
	check("its own Close button closes it", viewer.is_large(), false)
	viewer.set_large(true)
	await frames()
	mouse(Vector2(10, 300), MOUSE_BUTTON_LEFT, true)
	mouse(Vector2(10, 300), MOUSE_BUTTON_LEFT, false)
	await frames()
	check("so does a click beside it, and nothing else happens", [viewer.is_large(), app.page == app.Page.PACKAGE, viewer.card["n"]], [false, true, "d_pear"])
	check("the panel is back in its place", [viewer.get_global_rect().end.x, viewer.size.x], [app.size.x, 420.0])

	app.queue_free()
	await frames()
	wipe(work)
	print("ALL PASSED" if failed == 0 else "%d FAILED" % failed)
	get_tree().quit(failed)
