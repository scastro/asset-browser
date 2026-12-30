extends Control
## The main window: sources on the left, a grid in the middle, the viewer on the right.

const Ui := preload("res://src/ui_theme.gd")
const Formats := preload("res://src/formats.gd")
const Catalog := preload("res://src/catalog.gd")
const Scanner := preload("res://src/scanner.gd")
const Thumbs := preload("res://src/thumbnailer.gd")
const Grid := preload("res://src/virtual_grid.gd")
const Card := preload("res://src/asset_card.gd")
const Viewer := preload("res://src/viewer.gd")
const TextCatalog := preload("res://src/text_catalog.gd")
const Collections := preload("res://src/collections.gd")
const DuplicatesPage := preload("res://src/duplicates_page.gd")
const PickDialog := preload("res://src/pick_dialog.gd")

## The buttons above the assets, and the kind of card each one shows.
const KINDS := {"All": -1, "3D": 0, "Images": 1, "Animations": 2, "Not supported": 3}

enum Page { PACKAGES, ASSETS, PACKAGE, COLLECTION, DUPLICATES }

var home := "user://catalog"   # Where the catalog is kept. Tests use their own.
var catalog: Catalog
var collections: Collections
var thumbs: Thumbs
var page: int = Page.PACKAGES
var open_package := ""
var open_collection := ""
var filter := "All"

var _items := PackedInt32Array()   # Packages: index. Other pages: package index, card index pairs, with -1 for a whole package.
var _scan_queue: Array = []
var _scanner: Scanner
var _scanning := ""
var _scan_id := ""
var _discard := false  # The running scan is about data that was just cleared.
var _writer: TextCatalog
var _writing := 0  # The catalog revision being written.
var _found := {"added": 0, "updated": 0}
var _news: Array[String] = []
var _drawn_filters := ""
var _drawn_sources := ""
var _drawn_collections := ""
var _lost: Array = []            # Items of the open collection that the catalog does not have now.
var _return := {"page": Page.PACKAGES, "filter": "All", "search": ""}  # Where Back goes.
var _clock := 0.0
var _scroll_memory := 0

var _nav: Dictionary = {}
var _source_list: VBoxContainer
var _collection_list: VBoxContainer
var _collection_menu: MenuButton
var _hint: Label
var _duplicates: DuplicatesPage
var _deleted: Dictionary = {}    # Paths the app deleted, until the next check has seen that they are gone.
var _check: Button
var _rescan: Button
var _status: Label
var _search: LineEdit
var _back: Button
var _heading: Label
var _count: Label
var _filters: HFlowContainer
var _grid: Grid
var _viewer: Viewer
var _columns: HBoxContainer
var _popup: MarginContainer        # Holds the viewer while it is large, over the darkened app.
var _place: PanelContainer         # Keeps its space in the window meanwhile.
var _empty: VBoxContainer
var _notice: PanelContainer
var _notice_text: Label
var _dialog: FileDialog
var _menu: PopupMenu
var _menu_path := ""
var _menu_item: Dictionary = {}
var _add_menu: PopupMenu
var _name_dialog: ConfirmationDialog
var _name_field: LineEdit
var _named: Callable
var _name_fits: Callable
var _pick: PickDialog
var _menu_package := ""   # The package the open menu is about.
var _confirm: ConfirmationDialog
var _confirmed: Callable
var _search_timer: Timer
var _save_timer: Timer
var _changed_timer: Timer


func _ready() -> void:
	theme = Ui.build()
	var add: Array[String] = []
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("--data="):
			home = arg.trim_prefix("--data=")
		elif arg.begins_with("--add="):
			add.append(arg.trim_prefix("--add="))
	catalog = Catalog.new(home)
	collections = Collections.new(catalog)
	thumbs = Thumbs.new()
	add_child(thumbs)
	thumbs.setup(catalog)
	thumbs.ready_for.connect(_on_thumb)
	_build()
	catalog.changed.connect(_on_catalog_changed)
	collections.changed.connect(func() -> void: _refresh(true))
	_go(Page.PACKAGES)
	for path in add:
		catalog.add_source(path)
	check_for_changes()


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST or what == NOTIFICATION_PREDELETE:
		if _scanner != null:
			_scanner.stop = true
			_scanner.wait()
			_scanner = null
		if _duplicates != null:
			_duplicates.close()
		if catalog != null:
			catalog.closing = true
			catalog.flush()


func _process(delta: float) -> void:
	_clock += delta
	for card: Card in _grid.live().values():
		card.play(_clock)
	if page == Page.DUPLICATES:
		_duplicates.play(_clock)
	if _scanner != null:
		if _scanner.packages_total == 0:
			_status.text = "Checking %s: %d folders read" % [_scanning, _scanner.folders_read]
		else:
			_status.text = "Checking %s: %d of %d packages" % [_scanning, _scanner.packages_done, _scanner.packages_total]


# --- Layout ---------------------------------------------------------------------------------

func _build() -> void:
	var columns := HBoxContainer.new()
	columns.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	columns.add_theme_constant_override("separation", 0)
	add_child(columns)
	_columns = columns
	columns.add_child(_build_nav())
	var middle := MarginContainer.new()
	middle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for side in ["left", "right", "top"]:
		middle.add_theme_constant_override("margin_" + side, 20)
	columns.add_child(middle)
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 14)
	middle.add_child(rows)
	_build_header(rows)
	_grid = Grid.new()
	_grid.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_grid.make_card = _make_card
	_grid.card_shown.connect(_fill_card)
	rows.add_child(_grid)
	_hint = Label.new()
	_hint.text = "Nothing here yet. Right-click any asset or package to add it."
	_hint.add_theme_color_override("font_color", Ui.QUIET)
	rows.add_child(_hint)
	rows.move_child(_hint, _grid.get_index())
	_duplicates = DuplicatesPage.new()
	rows.add_child(_duplicates)
	_duplicates.setup(catalog, collections, thumbs, _ask)
	_duplicates.deleted.connect(_on_duplicates_deleted)
	_duplicates.idle.connect(_next_scan)
	_duplicates.picked.connect(func(id: String, card: int) -> void:
		var full := catalog.package(id)
		_viewer.show_asset(full, full["cards"][card]))
	_build_empty(rows)
	_viewer = Viewer.new()
	columns.add_child(_viewer)
	_viewer.setup(catalog, collections)
	_viewer.changed_asset.connect(func(id: String, card: Dictionary) -> void:
		thumbs.forget(catalog.package(id), card)
		_grid.show_items(_grid.count, true))
	_viewer.large_changed.connect(_on_large)
	_viewer.step.connect(_step)
	_build_popup()

	_dialog = FileDialog.new()
	_dialog.access = FileDialog.ACCESS_FILESYSTEM
	_dialog.file_mode = FileDialog.FILE_MODE_OPEN_DIR
	_dialog.use_native_dialog = true
	_dialog.dir_selected.connect(add_folder)
	add_child(_dialog)
	get_window().files_dropped.connect(func(paths: PackedStringArray) -> void:
		for path in paths:
			if DirAccess.dir_exists_absolute(path):
				add_folder(path))
	_menu = PopupMenu.new()
	_menu.add_item("Show in folder", 0)
	_menu.add_item("Copy path", 1)
	_menu.add_separator()
	_menu.add_item("Add to favorites", 2)
	_add_menu = PopupMenu.new()
	_add_menu.hide_on_checkable_item_selection = false
	_add_menu.index_pressed.connect(_on_add_menu)
	_menu.add_submenu_node_item("Collections", _add_menu, 3)
	_menu.add_item("Remove from this collection", 4)
	_menu.id_pressed.connect(_on_menu)
	add_child(_menu)
	_build_name_dialog()
	_confirm = ConfirmationDialog.new()
	_confirm.title = "Are you sure?"
	_confirm.confirmed.connect(func() -> void: _confirmed.call())
	add_child(_confirm)
	_search_timer = _timer(0.25, _refresh)
	_changed_timer = _timer(0.1, _on_catalog_changed)
	_save_timer = _timer(3.0, func() -> void: catalog.flush())


func _timer(seconds: float, action: Callable) -> Timer:
	var t := Timer.new()
	t.one_shot = true
	t.wait_time = seconds
	t.timeout.connect(action)
	add_child(t)
	return t


func _build_nav() -> Control:
	var panel := PanelContainer.new()
	panel.custom_minimum_size.x = 232
	var outer := VBoxContainer.new()
	panel.add_child(outer)
	# Many collections or folders scroll, so the status line below stays in view.
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	outer.add_child(scroll)
	var rows := VBoxContainer.new()
	rows.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	rows.add_theme_constant_override("separation", 6)
	scroll.add_child(rows)
	var name_label := Label.new()
	name_label.text = "Asset browser"
	name_label.add_theme_font_size_override("font_size", 18)
	rows.add_child(name_label)
	rows.add_child(_gap(10))
	for pair: Array in [["Packages", Page.PACKAGES], ["All assets", Page.ASSETS], ["Duplicates", Page.DUPLICATES]]:
		var b := _button(pair[0], _go.bind(pair[1]))
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		rows.add_child(b)
		_nav[pair[1]] = b
	rows.add_child(_gap(14))
	rows.add_child(_nav_heading("Collections"))
	_collection_list = VBoxContainer.new()
	_collection_list.add_theme_constant_override("separation", 2)
	rows.add_child(_collection_list)
	rows.add_child(_button("New collection", func() -> void: _ask_name("", func(title: String) -> void:
		show_collection(collections.create(title)))))
	rows.add_child(_gap(14))
	rows.add_child(_nav_heading("Sources"))
	_source_list = VBoxContainer.new()
	rows.add_child(_source_list)
	rows.add_child(_button("Add folder", _pick_folder))
	_check = _button("Check for changes", check_for_changes)
	rows.add_child(_check)
	_rescan = _button("Re-scan everything", _ask_rescan_all)
	_rescan.tooltip_text = "Clear what the app saved and read every connected folder again"
	rows.add_child(_rescan)
	_status = Label.new()
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_status.add_theme_color_override("font_color", Ui.QUIET)
	_status.add_theme_font_size_override("font_size", 13)
	outer.add_child(_status)
	return panel


func _nav_heading(text: String) -> Label:
	var heading := Label.new()
	heading.text = text
	heading.add_theme_color_override("font_color", Ui.QUIET)
	return heading


func _build_name_dialog() -> void:
	_name_dialog = ConfirmationDialog.new()
	_name_field = LineEdit.new()
	_name_field.placeholder_text = "Name, for example the game it is for"
	_name_field.max_length = 60
	_name_field.custom_minimum_size.x = 380
	_name_field.text_changed.connect(func(title: String) -> void:
		_name_dialog.get_ok_button().disabled = not _name_fits.call(title))
	_name_dialog.add_child(_name_field)
	_name_dialog.register_text_enter(_name_field)
	_name_dialog.confirmed.connect(func() -> void:
		if _name_fits.call(_name_field.text):
			_named.call(_name_field.text))
	add_child(_name_dialog)
	_pick = PickDialog.new()
	add_child(_pick)


## Asks for the name of a new collection, or a new name for the one given.
func _ask_name(id: String, action: Callable) -> void:
	_name_field.placeholder_text = "Name, for example the game it is for"
	_ask_text("New collection" if id == "" else "Rename collection", "Create" if id == "" else "Rename", collections.one(id).get("name", ""),
		func(title: String) -> bool: return collections.is_free(title, id), action)


func _ask_text(heading: String, button: String, text: String, fits: Callable, action: Callable) -> void:
	_named = action
	_name_fits = fits
	_name_dialog.title = heading
	_name_dialog.ok_button_text = button
	_name_field.text = text
	_name_dialog.get_ok_button().disabled = not fits.call(text)
	_name_dialog.popup_centered()
	_name_field.grab_focus()
	_name_field.select_all()


func _build_header(rows: VBoxContainer) -> void:
	_search = LineEdit.new()
	_search.placeholder_text = "Search"
	_search.clear_button_enabled = true
	_search.text_changed.connect(func(_t: String) -> void: _search_timer.start())
	rows.add_child(_search)
	_notice = PanelContainer.new()
	_notice.add_theme_stylebox_override("panel", Ui.box(Color("4a3816"), 6, Vector2(14, 8)))
	var line := HBoxContainer.new()
	_notice.add_child(line)
	_notice_text = Label.new()
	_notice_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_notice_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	line.add_child(_notice_text)
	line.add_child(_button("Show", func() -> void:
		filter = "Missing"
		_go(Page.PACKAGES, true)))
	line.add_child(_button("Remove from catalog", _ask_remove_missing))
	rows.add_child(_notice)
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 12)
	rows.add_child(bar)
	_back = _button("Back", _go_back)
	bar.add_child(_back)
	_heading = Label.new()
	_heading.add_theme_font_size_override("font_size", 22)
	_heading.clip_text = true
	_heading.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.add_child(_heading)
	_count = Label.new()
	_count.add_theme_color_override("font_color", Ui.QUIET)
	bar.add_child(_count)
	_collection_menu = MenuButton.new()
	_collection_menu.text = "Options"
	_collection_menu.flat = false
	_collection_menu.focus_mode = Control.FOCUS_ALL
	_collection_menu.custom_minimum_size.y = 38
	_collection_menu.about_to_popup.connect(_fill_collection_menu)
	_collection_menu.get_popup().id_pressed.connect(_on_collection_menu)
	bar.add_child(_collection_menu)
	_filters = HFlowContainer.new()
	_filters.add_theme_constant_override("h_separation", 6)
	_filters.add_theme_constant_override("v_separation", 6)
	rows.add_child(_filters)


func _build_empty(rows: VBoxContainer) -> void:
	_empty = VBoxContainer.new()
	_empty.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_empty.alignment = BoxContainer.ALIGNMENT_CENTER
	_empty.add_theme_constant_override("separation", 14)
	rows.add_child(_empty)
	var title := Label.new()
	title.text = "Add your asset folders"
	title.add_theme_font_size_override("font_size", 28)
	title.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.add_child(title)
	var text := Label.new()
	text.text = "Choose the folders where you keep models, sprites and textures, or drop them here.\nThe app brings them together in one catalog and never changes your files."
	text.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	text.add_theme_color_override("font_color", Ui.QUIET)
	_empty.add_child(text)
	var b := _button("Choose folder", _pick_folder)
	b.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	Ui.choose(b, true)
	_empty.add_child(b)


func _button(text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = 38
	b.pressed.connect(action)
	return b


func _gap(height: float) -> Control:
	var c := Control.new()
	c.custom_minimum_size.y = height
	return c


# --- Sources and updates --------------------------------------------------------------------

func _pick_folder() -> void:
	_dialog.popup_centered_ratio(0.7)


func add_folder(path: String) -> void:
	var source := catalog.add_source(path)
	_queue_scan(source["id"])
	_refresh()


## Runs when the app opens. Only new or changed packages are rebuilt.
func check_for_changes() -> void:
	_news.clear()
	for s: Dictionary in catalog.sources:
		_queue_scan(s["id"])
	_refresh()


func _queue_scan(id: String) -> void:
	if not id in _scan_queue:
		_scan_queue.append(id)
	_next_scan()


func _next_scan() -> void:
	if _scanner != null:
		return
	if _duplicates != null and _duplicates.is_busy():
		_status.text = "Checking for changes waits for the duplicates search"
		return
	while not _scan_queue.is_empty():
		var id: String = _scan_queue.pop_front()
		if catalog.source(id).is_empty() or not catalog.is_online(id):
			continue
		_scanning = catalog.source(id)["name"]
		_scan_id = id
		_found = {"added": 0, "updated": 0}
		_scanner = Scanner.new()
		_scanner.batch.connect(_on_batch.bind(id))
		_scanner.finished.connect(_on_scanned.bind(id))
		_scanner.start(catalog.source(id)["path"], catalog.known(id), catalog.source(id).get("unpacked", {}).duplicate(), catalog.edits_of(id)["places"].duplicate())
		_show_blocked()
		return
	_deleted.clear()
	_show_blocked()
	_write_text()
	if _news.is_empty():
		_status.text = "Up to date" if not catalog.sources.is_empty() else ""
	else:
		_status.text = "\n".join(_news)


## Searching for duplicates and checking folders both read the whole drive, so they take turns.
func _show_blocked() -> void:
	_duplicates.blocked = _scanner != null
	_duplicates.refresh()


## Collections and corrections follow to the copy that stays. A check then updates the packages.
func _on_duplicates_deleted(report: Dictionary) -> void:
	_viewer.clear()
	var touched: Dictionary = {}
	for item: Dictionary in report["deleted"]:
		var from := catalog.place_of(item["from"])
		var to := catalog.place_of(item["to"])
		if from.is_empty() or to.is_empty():
			continue
		collections.move(from, to)
		catalog.move_corrections(from, to)
		_deleted[str(item["from"]).to_lower()] = true
		touched[from["source"]] = true
	_news.clear()
	for id: String in touched:
		_queue_scan(id)


## Packages show up while the scan is still running.
func _on_batch(packages: Array, id: String) -> void:
	if _discard or catalog.source(id).is_empty():
		return
	var tally := catalog.store_batch(id, packages)
	for word: String in tally:
		_found[word] += tally[word]


func _on_scanned(report: Dictionary, id: String) -> void:
	_scanner = null
	var discard := _discard
	_discard = false
	if not discard and not catalog.source(id).is_empty():
		_found["missing"] = catalog.finish_scan(id, report)
		if not _deleted.is_empty():
			# What the app deleted itself is no news.
			var before := catalog.missing_packages().size()
			catalog.forget_deleted(_deleted)
			_found["missing"] = maxi(0, _found["missing"] - (before - catalog.missing_packages().size()))
		for word: String in ["added", "updated", "missing"]:
			if _found[word] > 0:
				_news.append("%s: %d %s" % [catalog.source(id)["name"], _found[word], word])
		if report["lost"]:
			_news.append("%s: the drive was disconnected during the check. Connect it and check again." % catalog.source(id)["name"])
	_next_scan()


## Refreshes the plain text copy once nothing is being scanned. If something changes meanwhile, it starts over.
func _write_text() -> void:
	if _scanner != null or not catalog.text_stale:
		return
	if _writer != null:
		_writer.stop = _writing != catalog.revision
		return
	_writer = TextCatalog.new()
	_writing = catalog.revision
	var saved := await _writer.write(catalog, get_tree())
	_writer = null
	if _writing != catalog.revision:
		_write_text()
	elif saved:
		catalog.text_stale = false
		catalog.save_index()


## Redraws without losing the scroll position. Waits while the mouse is down, so a click is never lost.
func _on_catalog_changed() -> void:
	if Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT):
		_changed_timer.start()
	else:
		_refresh(true)
		_write_text()


func _ask_remove_missing() -> void:
	var gone := catalog.missing_packages()
	_ask("Remove %d missing packages from the catalog?\nThis only clears their entries. No files are deleted." % gone.size(), "Remove", func() -> void:
		catalog.remove_packages(gone.map(func(p: Dictionary) -> String: return p["id"])))


func _ask_remove_source(id: String) -> void:
	var text := "Remove \"%s\" from the app?\nThe folder and its files stay on your disk." % catalog.source(id)["name"]
	var count := catalog.corrections_of(id).size()
	if count > 0:
		text += "\nSprite sheets you corrected by hand there: %d. Those corrections are removed too." % count
	count = catalog.edit_count(id)
	if count > 0:
		text += "\nPackages you renamed, merged or split there: %d corrections. They are removed too." % count
	count = collections.count_from(id)
	if count > 0:
		text += "\nItems from it in your favorites and collections: %d. They are taken out too." % count
	_ask(text, "Remove", func() -> void:
		_forget(id)
		collections.drop_source(id)
		catalog.remove_source(id)
		_news.clear()
		_go(Page.PACKAGES)
		_next_scan())  # Goes on with other folders, or updates the status line.


func _ask_rescan(id: String) -> void:
	_ask("Re-scan \"%s\" from scratch?\nThe app clears the packages and thumbnails it saved and reads the folder again.\nA large folder can take several minutes. Your collections and everything you corrected are kept." % catalog.source(id)["name"], "Re-scan", func() -> void:
		_start_over([id]))


func _ask_rescan_all() -> void:
	var online := catalog.sources.map(func(s: Dictionary) -> String: return s["id"]).filter(catalog.is_online)
	var text := "Re-scan everything from scratch?\nThe app clears the packages and thumbnails it saved and reads your folders again.\nLarge folders can take several minutes. Your folder list, collections and corrections are kept."
	if online.size() < catalog.sources.size():
		text += "\nFolders on a drive that is not connected are left as they are."
	_ask(text, "Re-scan", func() -> void: _start_over(online))


func _start_over(ids: Array) -> void:
	_news.clear()
	for id: String in ids:
		# The drive may have been unplugged while the question was open. Then keep what is saved.
		if catalog.is_online(id):
			_forget(id)
			catalog.clear_source(id)
			_queue_scan(id)
	_go(Page.PACKAGES)


## Stops everything that still works with the saved data of a folder.
func _forget(id: String) -> void:
	_viewer.clear()
	thumbs.reset()
	if _scanner != null and _scan_id == id:
		_scanner.stop = true
		_discard = true

func _ask(text: String, yes: String, action: Callable) -> void:
	_confirm.dialog_text = text
	_confirm.ok_button_text = yes
	_confirmed = action
	_confirm.popup_centered()
	_confirm.get_cancel_button().grab_focus()  # So a stray Enter never clears anything.


# --- Pages ----------------------------------------------------------------------------------

func _go(to: int, keep_filter: bool = false) -> void:
	_viewer.clear()
	page = to
	if not keep_filter:
		filter = "All"
	thumbs.clear_queue()
	_refresh()


## Returns from a package to the page it was opened from, just as it was.
func _go_back() -> void:
	filter = _return["filter"]
	_search.text = _return["search"]
	_go(_return["page"], true)
	await get_tree().process_frame
	_grid.scroll_vertical = _scroll_memory


func show_collection(id: String) -> void:
	open_collection = id
	_go(Page.COLLECTION)


func open(id: String) -> void:
	_scroll_memory = _grid.scroll_vertical
	if page != Page.PACKAGE:
		_return = {"page": page, "filter": filter, "search": _search.text}
	_viewer.clear()
	open_package = id
	page = Page.PACKAGE
	filter = "All"
	_search.text = ""
	thumbs.clear_queue()
	_refresh()


func _filter_names() -> Array[String]:
	if page == Page.PACKAGES:
		return ["All", "3D", "2D", "Animated", "New", "With errors", "Nothing to show", "Missing"]
	return ["All", "3D", "Images", "Animations", "Not supported"]


func _refresh(keep_scroll: bool = false) -> void:
	if _grid == null:
		return
	if page == Page.COLLECTION and collections.one(open_collection).is_empty():
		page = Page.PACKAGES
	var place: int = _return["page"] if page == Page.PACKAGE else page
	for id: int in _nav:
		Ui.choose(_nav[id], id == place, true)
	_fill_collections(open_collection if place == Page.COLLECTION else "")
	_fill_filters()
	_fill_sources()
	var gone := catalog.missing_packages().size()
	_notice.visible = gone > 0
	_notice_text.text = "%d packages are no longer in their folder." % gone
	var nothing := catalog.sources.is_empty()
	var copies := page == Page.DUPLICATES and not nothing
	_empty.visible = nothing
	_grid.visible = not nothing and not copies
	_filters.visible = _grid.visible
	_search.visible = _grid.visible
	if copies and not _duplicates.visible:
		_duplicates.show_rows()
	_duplicates.visible = copies
	_heading.visible = not nothing
	_back.visible = page == Page.PACKAGE
	_viewer.visible = not nothing
	_collect()
	_heading.text = ["Packages", "All assets", str(catalog.light(open_package).get("name", "")), str(collections.one(open_collection).get("name", "")), "Duplicates"][page]
	var total := _items.size() if page == Page.PACKAGES else _items.size() / 2
	_count.text = "" if nothing or copies else "%s shown" % _thousands(total)
	if page == Page.COLLECTION and not _lost.is_empty():
		_count.text += ", %d not in the catalog now" % _lost.size()
	_hint.visible = not nothing and page == Page.COLLECTION and collections.one(open_collection)["items"].is_empty()
	_collection_menu.visible = not nothing and (page == Page.PACKAGE or (page == Page.COLLECTION and (open_collection != Collections.FAVORITES or not _lost.is_empty())))
	_grid.cell = Vector2(230, 176) if page == Page.PACKAGES else Vector2(160, 204)
	_grid.show_items(total, keep_scroll)


func _fill_collections(chosen: String) -> void:
	var now := str([chosen, collections.list.map(func(c: Dictionary) -> Array: return [c["id"], c["name"], c["items"].size()])])
	if now == _drawn_collections:
		return
	_drawn_collections = now
	for b in _collection_list.get_children():
		_collection_list.remove_child(b)
		b.queue_free()
	for c: Dictionary in collections.list:
		var b := _button(c["name"], show_collection.bind(c["id"]))
		b.alignment = HORIZONTAL_ALIGNMENT_LEFT
		b.clip_text = true
		b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		b.tooltip_text = c["name"]
		Ui.choose(b, c["id"] == chosen, true)
		var line := HBoxContainer.new()
		b.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		line.add_child(b)
		var count := Label.new()
		count.text = _thousands(c["items"].size())
		count.add_theme_color_override("font_color", Ui.QUIET)
		line.add_child(count)
		_collection_list.add_child(line)


func _fill_collection_menu() -> void:
	var menu := _collection_menu.get_popup()
	menu.clear()
	if page == Page.PACKAGE:
		_menu_package = open_package
		_add_package_items(menu)
		return
	if open_collection != Collections.FAVORITES:
		menu.add_item("Rename", 0)
		menu.add_item("Delete collection", 1)
	if not _lost.is_empty():
		menu.add_item("Take out the %d not in the catalog" % _lost.size(), 2)
		menu.set_item_disabled(menu.get_item_index(2), _scanner != null)  # A scan may still find them.


## What can be corrected about a package.
func _add_package_items(menu: PopupMenu) -> void:
	menu.add_item("Rename package", 10)
	menu.add_item("Merge other packages into it", 11)
	menu.set_item_disabled(-1, catalog.light(_menu_package)["path"] == "")
	menu.add_item("Split into packages", 12)
	menu.set_item_disabled(-1, catalog.parts_of(_menu_package).is_empty())
	if catalog.has_edits(_menu_package):
		menu.add_item("Undo my corrections", 13)


func _on_package_menu(item: int) -> void:
	var id := _menu_package
	var entry := catalog.light(id)
	var source: String = entry["source"]
	match item:
		10:
			_name_field.placeholder_text = catalog.plain_name(entry)
			_ask_text("Rename package", "Rename", entry["name"], func(title: String) -> bool: return title.strip_edges() != "",
				func(title: String) -> void: catalog.rename_package(id, title))
		11:
			var others := catalog.packages.filter(func(p: Dictionary) -> bool: return p["source"] == source and p["id"] != id and not p.get("missing", false))
			var near := str(entry["path"]).get_base_dir()
			others.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
				var a_near := str(a["path"]).get_base_dir() == near
				if a_near != (str(b["path"]).get_base_dir() == near):
					return a_near
				return str(a["path"]).naturalnocasecmp_to(b["path"]) < 0)
			_pick.ask("Merge packages", "Choose what belongs in \"%s\". Packages from the same folder come first. Nothing moves on your disk." % entry["name"], "Merge",
				others.map(func(p: Dictionary) -> Array: return ["%s   (%s)" % [str(p["path"]).replace("/", " / ") if p["path"] != "" else p["name"], _summary(p)], p["id"]]),
				func(ids: Array) -> void: _corrected(source, catalog.merge_packages.bind(id, ids)))
		12:
			var inside: String = entry["path"]
			_pick.ask("Split package", "Choose which folders of \"%s\" are packages of their own. The rest stays together. Nothing moves on your disk." % entry["name"], "Split",
				catalog.parts_of(id).map(func(p: Array) -> Array: return ["%s   (%s asset%s)" % [str(p[0]).trim_prefix(inside + "/").replace("/", " / "), _thousands(p[1]), "" if p[1] == 1 else "s"], p[0]]),
				func(parts: Array) -> void: _corrected(source, catalog.split_package.bind(id, parts)))
		13:
			_ask("Undo your corrections to \"%s\"?\nThe app divides the folder its own way again. That needs a check of the folder%s." % [entry["name"], "" if catalog.is_online(source) else ", so it happens once the drive is connected"], "Undo", func() -> void:
				_corrected(source, catalog.undo_edits.bind(id)))


## Makes a change to packages, then lets a check build their cards from the files.
func _corrected(source: String, change: Callable) -> void:
	_viewer.clear()
	if _scanner != null and _scan_id == source:
		_scanner.stop = true   # It still divides the folder the old way.
		_discard = true
	change.call()
	if page == Page.PACKAGE and catalog.light(open_package).is_empty():
		_go_back()
	_news.clear()
	_queue_scan(source)


func _on_collection_menu(item: int) -> void:
	if item >= 10:
		_on_package_menu(item)
		return
	var id := open_collection
	var title: String = collections.one(id)["name"]
	match item:
		0:
			_ask_name(id, func(new_title: String) -> void: collections.rename(id, new_title))
		1:
			_ask("Delete the collection \"%s\"?\nThe %d items in it stay in the app and on your disk." % [title, collections.one(id)["items"].size()], "Delete", func() -> void:
				collections.remove(id)
				_go(Page.PACKAGES))
		2:
			var gone := _lost.duplicate()
			_ask("Take %d items out of \"%s\"?\nTheir files are not in the catalog at the moment. If a folder is only being re-scanned, wait for it to finish." % [gone.size(), title], "Take out", func() -> void:
				collections.remove_items(id, gone))


func _fill_filters() -> void:
	var now := "%s|%s" % [_filter_names(), filter]
	if now == _drawn_filters:
		return
	_drawn_filters = now
	for b in _filters.get_children():
		_filters.remove_child(b)
		b.queue_free()
	for label in _filter_names():
		var b := _button(label, func() -> void:
			filter = label
			_refresh())
		Ui.choose(b, label == filter)
		_filters.add_child(b)


func _source_menu(id: String, online: bool) -> MenuButton:
	var b := MenuButton.new()
	b.text = "Options"
	b.flat = false
	b.focus_mode = Control.FOCUS_ALL
	b.custom_minimum_size.y = 38
	b.add_theme_font_size_override("font_size", 12)
	var menu := b.get_popup()
	menu.add_item("Show in folder", 0)
	menu.add_item("Check for changes", 1)
	menu.add_item("Re-scan from scratch", 2)
	menu.add_separator()
	menu.add_item("Remove from the app", 3)
	for i in 3:
		menu.set_item_disabled(i, not online)  # All of these need the drive.
	menu.id_pressed.connect(_on_source_menu.bind(id))
	return b


func _on_source_menu(item: int, id: String) -> void:
	match item:
		0:
			OS.shell_show_in_file_manager(catalog.disk_path({"source": id}, ""))
		1:
			_news.clear()
			_queue_scan(id)
		2:
			_ask_rescan(id)
		3:
			_ask_remove_source(id)

func _fill_sources() -> void:
	var now := str(catalog.sources.map(func(s: Dictionary) -> Array: return [s["id"], s["name"], catalog.is_online(s["id"])]))
	if now == _drawn_sources:
		return
	_drawn_sources = now
	_check.visible = not catalog.sources.is_empty()
	_rescan.visible = _check.visible
	_rescan.disabled = not catalog.sources.any(func(s: Dictionary) -> bool: return catalog.is_online(s["id"]))
	for c in _source_list.get_children():
		_source_list.remove_child(c)
		c.queue_free()
	for s: Dictionary in catalog.sources:
		var line := HBoxContainer.new()
		var text := VBoxContainer.new()
		text.add_theme_constant_override("separation", 0)
		text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var title := Label.new()
		title.text = s["name"]
		title.clip_text = true
		title.tooltip_text = s["path"]
		title.mouse_filter = Control.MOUSE_FILTER_PASS
		text.add_child(title)
		var state := Label.new()
		var online := catalog.is_online(s["id"])
		state.text = "Connected" if online else "Drive not connected"
		state.add_theme_font_size_override("font_size", 13)
		state.add_theme_color_override("font_color", Ui.GREEN if online else Ui.AMBER)
		text.add_child(state)
		line.add_child(text)
		line.add_child(_source_menu(s["id"], online))
		_source_list.add_child(line)


## Works out which packages or assets match the search and filter.
func _collect() -> void:
	_items.clear()
	if page == Page.DUPLICATES:
		return
	var wanted := _search.text.strip_edges().to_lower()
	if page == Page.PACKAGES:
		for i in catalog.packages.size():
			var p: Dictionary = catalog.packages[i]
			if _package_matches(p) and (wanted == "" or wanted in str(p["path"]).to_lower() or wanted in str(p["name"]).to_lower()):
				_items.append(i)
		return
	if page == Page.COLLECTION:
		_collect_collection(wanted)
		return
	var kind: int = KINDS.get(filter, -1)
	for i in catalog.packages.size():
		var p: Dictionary = catalog.packages[i]
		if page == Page.PACKAGE and p["id"] != open_package:
			continue
		var names: PackedStringArray = p["names"]
		var kinds: PackedByteArray = p["kinds"]
		var whole := page == Page.ASSETS and wanted != "" and wanted in str(p["name"]).to_lower()
		for c in names.size():
			if (kind == -1 or kinds[c] == kind) and (wanted == "" or whole or wanted in names[c]):
				_items.append(i)
				_items.append(c)


func _collect_collection(wanted: String) -> void:
	var places := collections.resolve(open_collection)
	_lost = places["lost"]
	var kind: int = KINDS.get(filter, -1)
	for pair: Array in places["found"]:
		var p: Dictionary = catalog.packages[pair[0]]
		var named: bool = wanted == "" or wanted in str(p["name"]).to_lower()
		var fits: bool
		if pair[1] < 0:
			fits = kind == -1 or p[["models", "images", "animations", "unsupported"][kind]] > 0
		else:
			fits = kind == -1 or p["kinds"][pair[1]] == kind
			named = named or wanted in p["names"][pair[1]]
		if fits and named:
			_items.append(pair[0])
			_items.append(pair[1])


func _package_matches(p: Dictionary) -> bool:
	match filter:
		"3D": return p["models"] > 0
		"2D": return p["images"] + p["animations"] > 0 and p["models"] == 0
		"Animated": return p["animations"] > 0
		"New": return p.get("new", false)
		"With errors": return Catalog.state_of(p) == "error"
		"Nothing to show": return Catalog.state_of(p) == "empty"
		"Missing": return p.get("missing", false) or p.get("gone", 0) > 0
	return true


static func _thousands(n: int) -> String:
	var s := str(n)
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(-3)
	return s + out


# --- Cards ----------------------------------------------------------------------------------

func _make_card() -> Control:
	var card := Card.new()
	card.pressed.connect(func() -> void: _on_card(card))
	card.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
			_open_menu(card, card.get_screen_position() + event.position)
			card.accept_event()
		elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and event.double_click:
			# The first click selected it. Without that, it belongs to a page that was just left.
			if card.selected:
				card.accept_event()
				_viewer.enlarge()
		elif event.is_action_pressed("ui_menu"):
			_open_menu(card, card.get_screen_position() + card.size / 2.0)
			card.accept_event())
	return card


func _fill_card(card: Card, index: int) -> void:
	card.texture = null
	card.frames = [0]
	card.message = ""
	card.badge = ""
	card.dim = false
	card.selected = false
	card.picture_height = _grid.cell.y - 44.0
	if page == Page.PACKAGES:
		_fill_package(card, catalog.packages[_items[index]])
	else:
		var entry: Dictionary = catalog.packages[_items[index * 2]]
		if _items[index * 2 + 1] < 0:
			_fill_package(card, entry)
			if card.badge == "":
				card.badge = "Package"
				card.badge_color = Ui.TEXT
		else:
			_fill_asset(card, catalog.package(entry["id"]), _items[index * 2 + 1])
	card.starred = collections.has(Collections.FAVORITES, _item_on(card))
	card.queue_redraw()


func _fill_package(card: Card, entry: Dictionary) -> void:
	card.set_meta("package", entry["id"])
	card.set_meta("asset", -1)
	card.title = entry["name"]
	card.subtitle = _summary(entry)
	card.tooltip_text = entry["path"]
	if entry.get("missing", false):
		card.badge = "Missing"
		card.badge_color = Ui.AMBER
		card.dim = true
	elif Catalog.state_of(entry) == "error":
		card.badge = "%d failed" % entry["failed"]
		card.badge_color = Ui.RED
	elif entry.get("new", false):
		card.badge = "New"
		card.badge_color = Ui.GREEN
	card.set_meta("key", "")
	var full := catalog.package(entry["id"])
	var cover := _cover_of(entry, full)
	card.set_meta("cover", cover)
	if cover < 0:
		card.message = "Could not open" if entry["failed"] > 0 else "Nothing to show yet"
		card.message_color = Ui.RED if entry["failed"] > 0 else Ui.QUIET
		return
	_give_thumb(card, full, full["cards"][cover])


## The package's own preview, or the first asset that opens if that one is broken.
func _cover_of(entry: Dictionary, full: Dictionary) -> int:
	var at: int = entry["cover"]
	if at < 0 or at >= full["cards"].size() or not full["failed"].has(Catalog.key_of(full["cards"][at])):
		return at if at < full["cards"].size() else -1
	for i in full["cards"].size():
		var asset: Dictionary = full["cards"][i]
		if asset["k"] != Formats.Kind.UNSUPPORTED and not full["failed"].has(Catalog.key_of(asset)):
			return i
	return -1


func _summary(p: Dictionary) -> String:
	var parts: Array[String] = []
	for pair: Array in [["models", "model"], ["animations", "animation"], ["images", "image"], ["unsupported", "unsupported"]]:
		var n: int = p[pair[0]]
		if n > 0:
			parts.append("%s %s%s" % [_thousands(n), pair[1], "s" if n != 1 and pair[1] != "unsupported" else ""])
	return ", ".join(parts)


func _fill_asset(card: Card, full: Dictionary, at: int) -> void:
	var asset: Dictionary = full["cards"][at]
	card.set_meta("package", full["id"])
	card.set_meta("asset", at)
	card.title = asset["n"]
	card.subtitle = full["name"] if page != Page.PACKAGE else ", ".join(asset["f"]).to_upper()
	card.tooltip_text = "%s\n%s" % [asset["n"], asset["p"]]
	card.selected = _viewer.card == asset and _viewer.full.get("id", "") == full["id"]
	card.set_meta("key", thumbs.key(full, asset))
	_give_thumb(card, full, asset)


func _give_thumb(card: Card, full: Dictionary, asset: Dictionary) -> void:
	var id := Catalog.key_of(asset)
	card.set_meta("key", thumbs.key(full, asset))
	var texture := thumbs.request(full, asset)
	var info: Dictionary = full["info"].get(id, {})
	var failure := str(full["failed"].get(id, ""))
	card.message = ""
	if texture != null:
		card.set_texture(texture, info)
	elif failure != "":
		card.message = "Could not open"
		card.message_color = Ui.RED
	elif asset["k"] == Formats.Kind.UNSUPPORTED:
		card.message = "%s not supported" % str(asset["e"]).to_upper()
		card.message_color = Ui.QUIET
	elif info.has("note"):
		card.message = "Animation only"
		card.message_color = Ui.QUIET
	if card.get_meta("asset") < 0:
		return
	card.dim = asset.get("gone", false)
	if card.dim:
		card.badge = "Missing"
		card.badge_color = Ui.AMBER
	elif card.is_animated():
		card.badge = "Animated"
		card.badge_color = Ui.TEXT
	else:
		card.badge = ""


func _on_thumb(key: String) -> void:
	_save_timer.start()
	var cards := _grid.live()
	for i: int in cards:
		var card: Card = cards[i]
		if card.get_meta("key", "") == key:
			var full := catalog.package(card.get_meta("package"))
			var at: int = card.get_meta("cover", -1) if card.get_meta("asset") < 0 else card.get_meta("asset")
			if at >= 0 and at < full["cards"].size():
				_give_thumb(card, full, full["cards"][at])
				card.queue_redraw()


## What a card stands for, as a collection keeps it.
func _item_on(card: Card) -> Dictionary:
	var full := catalog.package(card.get_meta("package"))
	return Collections.item_of(full) if card.get_meta("asset") < 0 else Collections.item_of(full, full["cards"][card.get_meta("asset")])


## Right click on a package or an asset.
func _open_menu(card: Card, at: Vector2) -> void:
	var full := catalog.package(card.get_meta("package"))
	var inside: String = full["path"]
	if card.get_meta("asset") >= 0:
		inside = full["cards"][card.get_meta("asset")]["p"]
	_menu_path = catalog.disk_path(full, inside)
	# Nothing to show while the drive is away or after the file was deleted. The path can still be copied.
	_menu.set_item_disabled(0, not (FileAccess.file_exists(_menu_path) or DirAccess.dir_exists_absolute(_menu_path)))
	_menu_item = _item_on(card)
	_menu.set_item_text(_menu.get_item_index(2), "Remove from favorites" if collections.has(Collections.FAVORITES, _menu_item) else "Add to favorites")
	var own := page == Page.COLLECTION and open_collection != Collections.FAVORITES
	if own != (_menu.get_item_index(4) >= 0):
		if own:
			_menu.add_item("Remove from this collection", 4)
		else:
			_menu.remove_item(_menu.get_item_index(4))
	for id in [10, 11, 12, 13, 14]:
		if _menu.get_item_index(id) >= 0:
			_menu.remove_item(_menu.get_item_index(id))
	if card.get_meta("asset") < 0:
		_menu_package = full["id"]
		_menu.add_separator("", 14)
		_add_package_items(_menu)
	_fill_add_menu()
	_menu.reset_size()
	_menu.popup(Rect2i(Vector2i(at), Vector2i.ZERO))


func _on_menu(id: int) -> void:
	match id:
		0:
			OS.shell_show_in_file_manager(_menu_path)
		1:
			DisplayServer.clipboard_set(_menu_path)
		2:
			collections.toggle(Collections.FAVORITES, _menu_item)
		4:
			collections.toggle(open_collection, _menu_item)
		10, 11, 12, 13:
			_on_package_menu(id)


## The own collections, ticked when the item is in them. It stays open, so several can be chosen at once.
func _fill_add_menu() -> void:
	_add_menu.clear()
	for c: Dictionary in collections.list:
		if c["id"] != Collections.FAVORITES:
			_add_menu.add_check_item(c["name"])
			_add_menu.set_item_metadata(-1, c["id"])
			_add_menu.set_item_checked(-1, collections.has(c["id"], _menu_item))
	if _add_menu.item_count > 0:
		_add_menu.add_separator()
	_add_menu.add_item("New collection")
	_add_menu.set_item_metadata(-1, "")
	_add_menu.reset_size()


func _on_add_menu(index: int) -> void:
	var item := _menu_item
	var id: String = _add_menu.get_item_metadata(index)
	if id == "":
		_ask_name("", func(title: String) -> void: collections.toggle(collections.create(title), item))
		return
	collections.toggle(id, item)
	_add_menu.set_item_checked(index, collections.has(id, item))


func _on_card(card: Card) -> void:
	if card.get_meta("asset") < 0:
		open(card.get_meta("package"))
		return
	var full := catalog.package(card.get_meta("package"))
	_viewer.show_asset(full, full["cards"][card.get_meta("asset")])
	for other: Card in _grid.live().values():
		other.selected = other == card


# --- Large view -----------------------------------------------------------------------------

func _build_popup() -> void:
	_place = PanelContainer.new()
	_place.visible = false
	_columns.add_child(_place)
	_popup = MarginContainer.new()
	_popup.visible = false
	_popup.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_popup.mouse_filter = Control.MOUSE_FILTER_STOP
	for side in ["left", "right", "top", "bottom"]:
		_popup.add_theme_constant_override("margin_" + side, 36)
	_popup.draw.connect(func() -> void: _popup.draw_rect(Rect2(Vector2.ZERO, _popup.size), Color(0, 0, 0, 0.6)))
	_popup.gui_input.connect(func(event: InputEvent) -> void:
		if event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
			_viewer.set_large(false))
	add_child(_popup)


func _on_large(on: bool) -> void:
	_place.custom_minimum_size.x = _viewer.custom_minimum_size.x
	_place.visible = on
	_popup.visible = on
	_viewer.get_parent().remove_child(_viewer)
	var home_now: Container = _columns
	if on:
		home_now = _popup
	home_now.add_child(_viewer)
	# The keyboard stays in the popup.
	_columns.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED if on else Control.FOCUS_BEHAVIOR_INHERITED
	get_viewport().gui_release_focus()
	_viewer.can_step(page != Page.DUPLICATES)
	_mark_shown()


## Marks the asset in the viewer in the grid, and scrolls to it if needed.
func _mark_shown() -> void:
	var at := _shown_at()
	if at >= 0:
		_grid.reveal(at)
		for i: int in _grid.live():
			_grid.live()[i].selected = i == at


## Where the asset in the viewer is in the grid, or -1.
func _shown_at() -> int:
	if page == Page.PACKAGES or page == Page.DUPLICATES or _viewer.card.is_empty():
		return -1
	var id: String = _viewer.full["id"]
	var card: int = catalog.package(id).get("cards", []).find(_viewer.card)
	for i in range(0, _items.size(), 2):
		if _items[i + 1] == card and catalog.packages[_items[i]]["id"] == id:
			return i >> 1
	return -1


## Shows the asset before or after this one, in the order of the grid.
func _step(by: int) -> void:
	var at := _shown_at()
	if at < 0:
		return
	at += by
	while at >= 0 and at * 2 < _items.size():
		var card := _items[at * 2 + 1]
		var entry: Dictionary = catalog.packages[_items[at * 2]]
		if card >= 0 and entry["kinds"][card] != Formats.Kind.UNSUPPORTED:
			var full := catalog.package(entry["id"])
			_viewer.show_asset(full, full["cards"][card])
			_mark_shown()
			return
		at += by


func _input(event: InputEvent) -> void:
	if not _viewer.is_large() or not event is InputEventKey or not event.pressed or event.echo:
		return
	var focus := get_viewport().gui_get_focus_owner()
	if event.keycode == KEY_ESCAPE:
		_viewer.set_large(false)
	elif focus is LineEdit or focus is Slider:
		return   # The arrows belong to that field.
	elif event.keycode == KEY_LEFT and page != Page.DUPLICATES:
		_step(-1)
	elif event.keycode == KEY_RIGHT and page != Page.DUPLICATES:
		_step(1)
	else:
		return
	get_viewport().set_input_as_handled()
