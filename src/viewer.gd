extends PanelContainer
## The panel on the right: a live view of one asset, its details, and what you can do with it.
## The large view is the same panel as a popup, with the picture or model on the left.

signal changed_asset(package_id: String, card: Dictionary)
signal large_changed(on: bool)
signal step(by: int)   # Previous or next asset, from the large view.

const Ui := preload("res://src/ui_theme.gd")
const Formats := preload("res://src/formats.gd")
const Loader := preload("res://src/asset_loader.gd")
const Studio := preload("res://src/studio.gd")
const Thumbs := preload("res://src/thumbnailer.gd")
const Catalog := preload("res://src/catalog.gd")
const Player := preload("res://src/frame_player.gd")
const Collections := preload("res://src/collections.gd")

var catalog: Catalog
var collections: Collections
var full: Dictionary
var card: Dictionary

var _stage_box: SubViewportContainer
var _stage: Studio
var _model: Node3D
var _player: Player
var _clips: HFlowContainer
var _people: HFlowContainer  # One button per character when a file holds several.
var _sheet_tools: VBoxContainer
var _cols: SpinBox
var _rows: SpinBox
var _fps: HSlider
var _title: Label
var _details: Label
var _problem: Label
var _forget: Button
var _favorite: Button
var _file_row: HFlowContainer
var _sheet: Dictionary = {}
var _texture: Texture2D
var _ticket := 0
var _filling := false
var _large := false
var _scroll: ScrollContainer
var _side: VBoxContainer     # Everything in the panel.
var _space: VBoxContainer   # Holds the live view while it is large.
var _steps: Array[Button] = []
var _how: Label
var _close: Button
var _closed_at := -1000
var _enlarge: Button


func setup(owner_catalog: Catalog, owner_collections: Collections) -> void:
	catalog = owner_catalog
	collections = owner_collections
	collections.changed.connect(_show_favorite)
	custom_minimum_size.x = 420
	var columns := HBoxContainer.new()
	columns.add_theme_constant_override("separation", 16)
	add_child(columns)
	_build_space(columns)
	var right := VBoxContainer.new()
	right.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right.add_theme_constant_override("separation", 12)
	columns.add_child(right)
	_close = _button("Close", set_large.bind(false))
	_close.visible = false
	_close.size_flags_horizontal = Control.SIZE_SHRINK_END
	_close.tooltip_text = "Escape does this too"
	right.add_child(_close)
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.custom_minimum_size.x = 388
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	right.add_child(_scroll)
	var rows := VBoxContainer.new()
	_side = rows
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rows.add_theme_constant_override("separation", 12)
	_scroll.add_child(rows)

	_stage_box = SubViewportContainer.new()
	_stage_box.stretch = true
	_stage_box.custom_minimum_size.y = 380
	_stage_box.gui_input.connect(_on_stage_input)
	_stage_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	rows.add_child(_stage_box)
	_stage = Studio.new()
	_stage_box.add_child(_stage)
	_stage.build(false)
	_player = Player.new()
	_player.custom_minimum_size.y = 380
	_player.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_player.clip_contents = true
	_player.gui_input.connect(_on_player_input)
	rows.add_child(_player)

	_people = _button_row(rows)
	_clips = _button_row(rows)
	_build_sheet_tools(rows)

	_title = Label.new()
	_title.add_theme_font_size_override("font_size", 20)
	_title.autowrap_mode = TextServer.AUTOWRAP_ARBITRARY
	rows.add_child(_title)
	_problem = Label.new()
	_problem.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	rows.add_child(_problem)
	_details = Label.new()
	_details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_details.add_theme_color_override("font_color", Ui.QUIET)
	rows.add_child(_details)
	_file_row = HFlowContainer.new()
	_file_row.add_theme_constant_override("h_separation", 8)
	_file_row.add_theme_constant_override("v_separation", 8)
	rows.add_child(_file_row)
	_favorite = _button("Add to favorites", func() -> void: collections.toggle(Collections.FAVORITES, Collections.item_of(full, card)))
	_enlarge = _button("Large view", set_large.bind(true))
	_file_row.add_child(_enlarge)
	_file_row.add_child(_favorite)
	_file_row.add_child(_button("Show in folder", func() -> void: OS.shell_show_in_file_manager(_disk_path())))
	_file_row.add_child(_button("Copy path", func() -> void: DisplayServer.clipboard_set(_disk_path())))
	_forget = _button("Remove missing files from catalog", func() -> void:
		catalog.remove_gone_cards(full["id"])
		set_large(false)
		clear())
	_file_row.add_child(_forget)
	_explain()
	clear()


func _build_space(columns: HBoxContainer) -> void:
	_space = VBoxContainer.new()
	_space.visible = false
	_space.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_space.add_theme_constant_override("separation", 12)
	columns.add_child(_space)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 8)
	_space.add_child(bar)
	_steps = [_button("Previous", func() -> void: step.emit(-1)), _button("Next", func() -> void: step.emit(1))]
	for b in _steps:
		bar.add_child(b)
	bar.add_child(_button("Reset view", reset_view))
	_how = Label.new()
	_how.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_how.clip_text = true
	_how.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_how.add_theme_color_override("font_color", Ui.QUIET)
	bar.add_child(_how)


func is_large() -> bool:
	return _large


## For a double click. The second click on Close can land on something behind it, which must not open it again.
func enlarge() -> void:
	if Time.get_ticks_msec() - _closed_at > 600:
		set_large(true)


## Moves the live view between the side panel and the popup. It keeps playing as it was.
func set_large(on: bool) -> void:
	if on == _large or (on and card.is_empty()):
		return
	_large = on
	if not on:
		_closed_at = Time.get_ticks_msec()
	var home: VBoxContainer = _space if on else _side
	for part: Control in [_stage_box, _player]:
		part.get_parent().remove_child(part)
		home.add_child(part)
	if not on:
		_side.move_child(_stage_box, 0)
		_side.move_child(_player, 1)
		reset_view()
	_space.visible = on
	_close.visible = on
	_enlarge.visible = not on
	_close.get_parent().size_flags_horizontal = Control.SIZE_FILL if on else Control.SIZE_EXPAND_FILL
	if on:
		add_theme_stylebox_override("panel", Ui.box(Ui.PANEL, 8, Vector2(16, 16), Ui.LINE))
	else:
		remove_theme_stylebox_override("panel")
	_explain()
	large_changed.emit(on)


func can_step(on: bool) -> void:
	for b in _steps:
		b.visible = on


func reset_view() -> void:
	_player.reset_view()
	if _model != null:
		_stage.frame_model(_model)


func _explain() -> void:
	_how.text = "Drag to turn, right-drag to move, scroll to zoom" if _model != null else "Drag to move, scroll to zoom"
	_stage_box.tooltip_text = "" if _large else "Drag to turn, right-drag to move, scroll to zoom. Double-click for the large view."
	_player.tooltip_text = "" if _large else "Double-click for the large view"


func _build_sheet_tools(rows: VBoxContainer) -> void:
	_sheet_tools = VBoxContainer.new()
	rows.add_child(_sheet_tools)
	var speed := HBoxContainer.new()
	_sheet_tools.add_child(speed)
	var speed_label := Label.new()
	speed_label.text = "Speed"
	speed.add_child(speed_label)
	_fps = HSlider.new()
	_fps.min_value = 1
	_fps.max_value = 30
	_fps.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fps.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_fps.value_changed.connect(func(v: float) -> void: _player.fps = v)
	speed.add_child(_fps)
	var grid := HFlowContainer.new()
	grid.name = "Grid"
	grid.add_theme_constant_override("h_separation", 8)
	_sheet_tools.add_child(grid)
	for pair: Array in [["Columns", 1], ["Rows", 2]]:
		var label := Label.new()
		label.text = pair[0]
		grid.add_child(label)
		var box := SpinBox.new()
		box.min_value = 1
		box.max_value = 64
		grid.add_child(box)
		if pair[1] == 1:
			_cols = box
		else:
			_rows = box
	grid.add_child(_button("Use this grid", _use_grid))
	grid.add_child(_button("Not an animation", func() -> void: _save_override({"still": true})))
	grid.add_child(_button("Detect again", func() -> void: _save_override({})))


func _button_row(rows: VBoxContainer) -> HFlowContainer:
	var row := HFlowContainer.new()
	row.add_theme_constant_override("h_separation", 6)
	row.add_theme_constant_override("v_separation", 6)
	rows.add_child(row)
	return row


func _button(text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.pressed.connect(action)
	return b


func clear() -> void:
	_ticket += 1
	full = {}
	card = {}
	_drop_model()
	_stage_box.visible = false
	_player.visible = true
	_player.clear()
	_sheet_tools.visible = false
	_file_row.visible = false
	_empty_clips()
	_problem.text = ""
	_title.text = "Select an asset"
	_details.text = "Its live view and details appear here."


func show_asset(package: Dictionary, asset: Dictionary) -> void:
	clear()
	full = package
	card = asset
	_ticket += 1
	var info: Dictionary = full["info"].get(Catalog.key_of(card), {})
	_title.text = card["n"]
	_file_row.visible = true
	_forget.visible = card.get("gone", false)
	_show_favorite()
	_write_details(info)
	var failure := str(full["failed"].get(Catalog.key_of(card), ""))
	var online := catalog.is_online(full["source"])
	_say("", Ui.QUIET)
	if card.get("gone", false):
		_say("This file is no longer on the disk. The catalog kept its details.", Ui.AMBER)
		return
	if not online:
		_say("The drive with this file is not connected. Plug it in to open the original.", Ui.AMBER)
		return
	if card["k"] == Formats.Kind.UNSUPPORTED:
		_say(failure if failure != "" else Formats.reason(card["e"]), Ui.RED if failure != "" else Ui.QUIET)
		return
	if card["k"] == Formats.Kind.MODEL:
		_show_model()
	else:
		WorkerThreadPool.add_task(_read_pictures.bind(card, catalog.root_of(full), catalog.override_for(full, card), _ticket))


func _show_favorite() -> void:
	if not card.is_empty():
		_favorite.text = "Remove from favorites" if collections.has(Collections.FAVORITES, Collections.item_of(full, card)) else "Add to favorites"


func _write_details(info: Dictionary) -> void:
	var lines: Array[String] = []
	var kinds: Array[String] = ["3D model", "Image", "Animation from numbered files", "Not supported"]
	var kind := kinds[card["k"]]
	if info.has("sheet"):
		kind = "Sprite sheet, %d x %d frames" % [info["sheet"]["cols"], info["sheet"]["rows"]]
	lines.append(kind)
	if card.has("fr"):
		lines.append("%d frames" % card["fr"].size())
	if info.has("w"):
		lines.append("%d x %d px" % [info["w"], info["h"]])
	lines.append("Format: " + ", ".join(card["f"]).to_upper())
	if info.has("texture"):
		lines.append("Texture: " + str(info["texture"]))
	if info.has("guessed_texture"):
		lines.append("Texture guessed: " + str(info["guessed_texture"]))
	if info.has("shown_on"):
		lines.append("Clip shown on: " + str(info["shown_on"]))
	lines.append("Package: " + str(full["name"]))
	lines.append("Source: " + str(catalog.source(full["source"]).get("name", "")))
	lines.append(card["p"] + ("" if card["z"] == "" else "  >  " + card["z"]))
	_details.text = "\n".join(lines)


func _say(text: String, color: Color) -> void:
	_problem.text = text
	_problem.visible = text != ""
	_problem.add_theme_color_override("font_color", color)


func _disk_path() -> String:
	return catalog.disk_path(full, card["p"])


func _show_model() -> void:
	var loader := Loader.new()
	var node := loader.model(card, catalog.root_of(full), full["cards"])
	if node == null:
		if loader.last_error == Loader.ANIMATION_ONLY:
			_say(loader.last_error, Ui.QUIET)
		else:
			_say("Could not open: " + loader.last_error, Ui.RED)
		return
	_player.visible = false
	_stage_box.visible = true
	_model = node
	_stage.add_child(node)
	_explain()
	var people := Loader.stacked(node)
	for person in people:
		_add_choice(_people, str(person.name).trim_prefix(_shared_start(people)).capitalize(), func() -> void:
			Loader.show_only(person, people)
			_stage.frame_model(node))
	var clips := Loader.clips(node)
	for pair: Array in clips:
		_add_clip(Thumbs.nice_name(pair[1]), func() -> void: _play_model(pair))
	var pick: Array = Thumbs._best_clip(clips)
	if not pick.is_empty():
		_press_clip(clips.find(pick))
		pick[0].seek(pick[0].get_animation(pick[1]).length * 0.25, true)
	if people.is_empty():
		_stage.frame_model(node)
	else:
		(_people.get_child(0) as Button).pressed.emit()


## "SP2_Character_" for names that all start with it, so the buttons show only what differs.
static func _shared_start(nodes: Array[Node]) -> String:
	var start := str(nodes[0].name)
	for node in nodes:
		while not str(node.name).begins_with(start):
			start = start.left(-1)
	return start.left(start.rfind("_") + 1)


func _play_model(pair: Array) -> void:
	for other: AnimationPlayer in _model.find_children("*", "AnimationPlayer", true, false):
		other.stop()
	pair[0].get_animation(pair[1]).loop_mode = Animation.LOOP_LINEAR
	pair[0].play(pair[1])


## Worker thread: reads and measures the pictures, then hands them back.
func _read_pictures(asset: Dictionary, root: String, override: Dictionary, ticket: int) -> void:
	var loader := Loader.new()
	var images: Array[Image] = []
	var sheet: Dictionary = {}
	if asset["k"] == Formats.Kind.SEQUENCE:
		for file: String in asset["fr"].slice(0, 240):
			var img := loader.image(Thumbs.frame_file(asset, file), root)
			if img != null:
				images.append(img)
	else:
		var img := loader.image(asset, root)
		if img != null:
			images.append(img)
			sheet = Thumbs.sheet_of(img, asset, override)
	_pictures_ready.call_deferred(images, sheet, override, loader.last_error, ticket)


func _pictures_ready(images: Array[Image], sheet: Dictionary, override: Dictionary, error: String, ticket: int) -> void:
	if ticket != _ticket:
		return
	if images.is_empty():
		_say("Could not open: " + error, Ui.RED)
		return
	_filling = true
	if card["k"] == Formats.Kind.SEQUENCE:
		var frames: Array[Texture2D] = []
		for img in images:
			frames.append(ImageTexture.create_from_image(img))
		_fps.value = 12
		_player.show_frames(frames, 12.0)
		_sheet_tools.visible = true
		_sheet_tools.get_node("Grid").visible = false
		return
	_texture = ImageTexture.create_from_image(images[0])
	_sheet = sheet
	_sheet_tools.visible = true
	_sheet_tools.get_node("Grid").visible = true
	_cols.value = sheet.get("cols", 1)
	_rows.value = sheet.get("rows", 1)
	_add_clip("Whole image", func() -> void: _player.show_still(_texture))
	if sheet.is_empty():
		_press_clip(0)
		return
	_fps.value = override.get("fps", Thumbs.default_fps(sheet))
	var list: Array = sheet["clips"]
	if list.size() > 1:
		_add_clip("All", func() -> void:
			var cells: Array = []
			for clip: Array in list:
				cells.append_array(clip)
			_player.show_clip(_texture, _sheet, cells, _fps.value))
	for i in mini(list.size(), 40):
		_add_clip("Clip %d" % (i + 1) if list.size() > 1 else "Animation", func() -> void: _player.show_clip(_texture, _sheet, list[i], _fps.value))
	_press_clip(1)


func _add_clip(text: String, action: Callable) -> void:
	_add_choice(_clips, text, action)


func _add_choice(row: HFlowContainer, text: String, action: Callable) -> void:
	var b := _button(text, action)
	b.pressed.connect(func() -> void:
		for other: Button in row.get_children():
			Ui.choose(other, other == b))
	row.add_child(b)


func _press_clip(i: int) -> void:
	if i >= 0 and i < _clips.get_child_count():
		(_clips.get_child(i) as Button).pressed.emit()


func _empty_clips() -> void:
	for row: HFlowContainer in [_clips, _people]:
		for b in row.get_children():
			row.remove_child(b)
			b.queue_free()


func _drop_model() -> void:
	if _model != null:
		_model.queue_free()
		_stage.remove_child(_model)
		_model = null
		_explain()


func _use_grid() -> void:
	_save_override({"cols": int(_cols.value), "rows": int(_rows.value), "fps": _fps.value})


func _save_override(value: Dictionary) -> void:
	var package := full
	var asset := card
	catalog.set_override(package, asset, value)
	changed_asset.emit(package["id"], asset)
	show_asset(package, asset)


func _on_stage_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and event.button_mask & MOUSE_BUTTON_MASK_LEFT and not event.shift_pressed:
		_stage.turn(event.relative)
	elif event is InputEventMouseMotion and event.button_mask != 0:
		_stage.pan(event.relative, _stage_box.size.y)
	elif _zoom_of(event) != 1.0:
		_stage.zoom(_zoom_of(event))
	elif _is_double(event):
		enlarge()
	else:
		return
	_stage_box.accept_event()


func _on_player_input(event: InputEvent) -> void:
	if _is_double(event):
		enlarge()
	elif not _large:
		return   # In the side panel the wheel scrolls the panel.
	elif event is InputEventMouseMotion and event.button_mask != 0:
		_player.pan(event.relative)
	elif _zoom_of(event) != 1.0:
		_player.zoom(_zoom_of(event), event.position)
	else:
		return
	_player.accept_event()


static func _is_double(event: InputEvent) -> bool:
	return event is InputEventMouseButton and event.double_click and event.button_index == MOUSE_BUTTON_LEFT


## How much closer the wheel, or two fingers on a trackpad, asks to go. 1 is no change.
static func _zoom_of(event: InputEvent) -> float:
	if event is InputEventMagnifyGesture:
		return event.factor
	if event is InputEventPanGesture:
		return exp(-event.delta.y * 0.1)
	if event is InputEventMouseButton and event.pressed:
		if event.button_index == MOUSE_BUTTON_WHEEL_UP:
			return 1.15
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			return 1.0 / 1.15
	return 1.0
