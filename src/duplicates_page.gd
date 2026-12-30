extends VBoxContainer
## The Duplicates page: a row for each set of identical folders or files, with a tick box for every copy.

signal deleted(report: Dictionary)
signal picked(package_id: String, card: int)
signal idle   # A search or check has ended, so other work can go on.

const Ui := preload("res://src/ui_theme.gd")
const Catalog := preload("res://src/catalog.gd")
const Collections := preload("res://src/collections.gd")
const Thumbs := preload("res://src/thumbnailer.gd")
const Card := preload("res://src/asset_card.gd")
const Finder := preload("res://src/duplicate_finder.gd")
const Remover := preload("res://src/duplicate_remover.gd")
const STEP := 50
const PICTURE := 104.0
const GROUPS: Array[String] = ["Packages", "Folders", "Files"]
const ABOUT := {"Packages": "Whole packages you have more than once. These are the safest to delete.",
	"Folders": "The same folder inside different packages. Each package may need its own.",
	"Files": "Single files with the same contents. A model may need its own texture, so delete these with care."}
## Words in a path that hint at a spare copy.
const SPARE: Array[String] = ["copy", "copies", "backup", "old", "temp", "tmp", "download", "downloads", "archive", "classic", "legacy", "duplicate"]

var catalog: Catalog
var collections: Collections
var thumbs: Thumbs
var ask: Callable              # (text, button, action) of the app's own question box
var rows: Array = []
var kept: Dictionary = {}      # ids of rows the person wants to keep as they are
var searched := false
var blocked := false           # The app is checking folders, so a search has to wait.

var _ticks: Dictionary = {}    # folder or file path -> true
var _finder: Finder
var _remover: Remover
var _shown := STEP
var _group := ""               # One of GROUPS, or "" to pick the first that has rows.
var _sorted: Dictionary = {}   # row id -> its group
var _tabs: HFlowContainer
var _note := ""
var _step := ""        # The stage of the search being timed, and when it began.
var _step_began := 0
var _text: Label
var _find: Button
var _suggest: Button
var _list: VBoxContainer
var _scroll: ScrollContainer
var _foot: PanelContainer
var _foot_text: Label
var _delete: Button
var _cards: Dictionary = {}    # thumb key -> cards that wait for it
var _bin := "Trash" if OS.get_name() == "macOS" else "Recycle Bin"


func setup(owner_catalog: Catalog, owner_collections: Collections, owner_thumbs: Thumbs, question: Callable) -> void:
	catalog = owner_catalog
	collections = owner_collections
	thumbs = owner_thumbs
	ask = question
	thumbs.ready_for.connect(_on_thumb)
	add_theme_constant_override("separation", 14)
	size_flags_vertical = Control.SIZE_EXPAND_FILL
	var saved: Variant = Catalog._read(_file("duplicates.bin"))
	if saved is Dictionary:
		rows = saved["rows"]
		kept = saved["kept"]
		searched = saved["searched"]
	_text = Label.new()
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text.add_theme_color_override("font_color", Ui.QUIET)
	add_child(_text)
	var bar := HFlowContainer.new()
	bar.add_theme_constant_override("h_separation", 8)
	bar.add_theme_constant_override("v_separation", 8)
	add_child(bar)
	_find = _button("Find duplicates", _on_find)
	bar.add_child(_find)
	_suggest = _button("Suggest which to delete", suggest)
	_suggest.tooltip_text = "Ticks spare copies of whole packages. Nothing is deleted until you say so."
	bar.add_child(_suggest)
	_tabs = HFlowContainer.new()
	_tabs.add_theme_constant_override("h_separation", 6)
	add_child(_tabs)
	_scroll = ScrollContainer.new()
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	add_child(_scroll)
	_list = VBoxContainer.new()
	_list.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_list.add_theme_constant_override("separation", 10)
	_scroll.add_child(_list)
	_foot = PanelContainer.new()
	_foot.add_theme_stylebox_override("panel", Ui.box(Ui.RAISED, 6, Vector2(14, 10), Ui.LINE))
	add_child(_foot)
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 8)
	_foot.add_child(line)
	_foot_text = Label.new()
	_foot_text.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_foot_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	line.add_child(_foot_text)
	line.add_child(_button("Untick all", func() -> void:
		_ticks.clear()
		show_rows()))
	_delete = _button("Move to %s" % _bin, _on_delete)
	Ui.choose(_delete, true)
	line.add_child(_delete)


func _file(title: String) -> String:
	return catalog.home.path_join(title)


func _button(text: String, action: Callable) -> Button:
	var b := Button.new()
	b.text = text
	b.custom_minimum_size.y = 38
	b.pressed.connect(action)
	return b


func is_busy() -> bool:
	return _finder != null or _remover != null


## Called when the app closes. A delete finishes the item it is at, so nothing is left half done.
func close() -> void:
	for work: RefCounted in [_finder, _remover]:
		if work != null:
			work.stop = true
			work.wait()


func _save() -> void:
	Catalog._write(_file("duplicates.bin"), {"rows": rows, "kept": kept, "searched": searched})


# --- Searching ------------------------------------------------------------------------------

func _on_find() -> void:
	if _finder != null:
		_finder.stop = true
		return
	var roots: Array[String] = []
	for s: Dictionary in catalog.sources:
		if catalog.is_online(s["id"]):
			roots.append(s["path"])
	_note = ""
	_finder = Finder.new()
	_finder.finished.connect(_on_found)
	_step = ""
	_finder.start(roots, _file("fingerprints.bin"))
	refresh()


func _on_found(report: Dictionary) -> void:
	_finder = null
	if report["complete"]:
		rows = report["rows"]
		searched = true
		_ticks.clear()
		_shown = STEP
		_group = ""
		_sorted.clear()
		_save()
	else:
		_note = "Stopped. What was compared so far is remembered, so the next search is quicker."
	show_rows()
	idle.emit()


func _process(_delta: float) -> void:
	if not is_visible_in_tree():
		return
	if _finder != null:
		if _finder.stage != _step:
			_step = _finder.stage
			_step_began = Time.get_ticks_msec()
		_text.text = "%s: %s%s.%s\nYou can keep browsing, but the drive will be slower. Stopping loses nothing: the next search goes on from there." % [
			_finder.stage, _thousands(_finder.done), " of " + _thousands(_finder.total) if _finder.total > 0 else " files",
			time_left((Time.get_ticks_msec() - _step_began) / 1000.0, _finder.done, _finder.total)]
	elif _remover != null and _remover.total > 0:
		_foot_text.text = "Comparing once more and deleting: %d of %d" % [_remover.done, _remover.total]


## A rough guess for the step that is running, once there is enough to go by.
static func time_left(seconds: float, count: int, all: int) -> String:
	if seconds < 15.0 or count <= 0 or all <= count:
		return ""
	var left := seconds / count * (all - count)
	if left < 60.0:
		return " Less than a minute left in this step."
	if left < 5400.0:
		return " About %d minute%s left in this step." % [roundi(left / 60.0), "" if roundi(left / 60.0) == 1 else "s"]
	return " About %.1f hours left in this step." % (left / 3600.0)


# --- Rows -----------------------------------------------------------------------------------

## The rows to show: not kept on purpose, and with at least two copies that are still there.
func open_rows() -> Array:
	return rows.filter(func(r: Dictionary) -> bool: return not kept.has(r["id"]) and r["places"].size() > 1)


## Whole packages, folders that are only a part of one, or single files.
func group_of(row: Dictionary) -> String:
	if not row["whole"]:
		return "Files"
	if not _sorted.has(row["id"]):
		var packages: Array = row["places"].filter(func(p: Dictionary) -> bool: return catalog.holds_package(p["folder"]))
		_sorted[row["id"]] = "Packages" if packages.size() > 1 else "Folders"
	return _sorted[row["id"]]


func _fill_tabs(open: Array) -> void:
	for b in _tabs.get_children():
		_tabs.remove_child(b)
		b.queue_free()
	var count := {"Packages": 0, "Folders": 0, "Files": 0}
	for row: Dictionary in open:
		count[group_of(row)] += 1
	if _group == "" or count[_group] == 0:
		_group = "Packages"
		for title in GROUPS:
			if count[title] > 0:
				_group = title
				break
	for title in GROUPS:
		var b := _button("%s %s" % [title, _thousands(count[title])], func() -> void:
			_group = title
			_shown = STEP
			_scroll.scroll_vertical = 0
			show_rows())
		b.disabled = count[title] == 0
		Ui.choose(b, title == _group and not open.is_empty())
		_tabs.add_child(b)
	_tabs.visible = not open.is_empty()


func show_rows() -> void:
	_cards.clear()
	for c in _list.get_children():
		_list.remove_child(c)
		c.queue_free()
	var open := open_rows()
	_fill_tabs(open)
	open = open.filter(func(r: Dictionary) -> bool: return group_of(r) == _group)
	for i in mini(_shown, open.size()):
		_list.add_child(_row(open[i]))
	if open.size() > _shown:
		_list.add_child(_button("Show more, %s left" % _thousands(open.size() - _shown), func() -> void:
			_shown += STEP
			show_rows()))
	refresh()


## Updates the texts and buttons around the rows.
func refresh() -> void:
	var open := open_rows()
	var busy := is_busy()
	_find.text = "Stop" if _finder != null else ("Search again" if searched else "Find duplicates")
	_find.disabled = _remover != null or (blocked and _finder == null)
	_find.tooltip_text = "Wait until the app has finished checking your folders" if _find.disabled and blocked else ""
	_suggest.visible = open.any(func(r: Dictionary) -> bool: return group_of(r) == "Packages")
	_suggest.disabled = busy
	if _finder == null:
		if not searched:
			_text.text = "Finds files and folders with exactly the same contents, whatever their names.\nThe first search opens nearly every file. That takes minutes for a small folder, and can take an hour or more for a large one on an external drive. It only starts when you press the button, you can stop it at any time, and later searches are much quicker."
		elif open.is_empty():
			_text.text = "No duplicates."
		else:
			var spare := 0
			for r: Dictionary in open:
				spare += r["size"] * (r["places"].size() - 1)
			_text.text = "%s sets of copies, %s more than needed. Tick the copies you want to delete.\n%s" % [_thousands(open.size()), String.humanize_size(spare), ABOUT.get(_group, "")]
	_text.add_theme_color_override("font_color", Ui.AMBER if _finder == null and not searched else Ui.QUIET)
	if _note != "":
		_text.text = _note + ("" if _finder != null else "\n" + _text.text)
	_foot.visible = not _ticks.is_empty() or _remover != null
	_delete.disabled = busy or blocked
	_delete.tooltip_text = "Wait until the app has finished checking your folders" if blocked else ""
	if _remover == null:
		_foot_text.text = _tally(_choices())
	for box: CheckBox in find_children("*", "CheckBox", true, false):
		box.disabled = busy


func _row(row: Dictionary) -> Control:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override("panel", Ui.box(Ui.PANEL, 6, Vector2(12, 12)))
	var line := HBoxContainer.new()
	line.add_theme_constant_override("separation", 14)
	panel.add_child(line)
	line.add_child(_picture(row))
	var words := VBoxContainer.new()
	words.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	words.add_theme_constant_override("separation", 4)
	line.add_child(words)
	var first: Dictionary = row["places"][0]
	var title := Label.new()
	title.text = str(first["folder"]).get_file() if row["whole"] else (str(first["files"][0]).get_file() if row["count"] == 1 else "%s identical files" % _thousands(row["count"]))
	title.add_theme_font_size_override("font_size", 17)
	title.clip_text = true
	words.add_child(title)
	var what := Label.new()
	what.text = "%s, %s in each of %d places" % ["Whole folder, %s asset%s" % [_thousands(row["count"]), "" if row["count"] == 1 else "s"] if row["whole"] else ("Single file" if row["count"] == 1 else "Files in otherwise different folders"), String.humanize_size(row["size"]), row["places"].size()]
	var shared := _shared(row)
	if shared != "":
		what.text += ", all in " + nice_path(shared)
	what.tooltip_text = what.text
	what.mouse_filter = Control.MOUSE_FILTER_PASS
	what.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	what.add_theme_color_override("font_color", Ui.QUIET)
	what.add_theme_font_size_override("font_size", 13)
	words.add_child(what)
	for place: Dictionary in row["places"]:
		var copy := HBoxContainer.new()
		var box := CheckBox.new()
		var path := _path_of(place, row)
		box.text = nice_path(path) if shared == "" else path.trim_prefix(shared + "/").replace("/", " / ")
		box.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		box.tooltip_text = path
		box.clip_text = true
		box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		box.button_pressed = _is_ticked(row, place)
		box.toggled.connect(_on_tick.bind(box, row, place))
		copy.add_child(box)
		var reveal := _button("Show", func() -> void: OS.shell_show_in_file_manager(path.replace("/", "\\") if OS.get_name() == "Windows" else path))
		reveal.add_theme_font_size_override("font_size", 12)
		copy.add_child(reveal)
		words.add_child(copy)
	var keep := _button("Keep all", func() -> void:
		for place: Dictionary in row["places"]:
			_set_tick(row, place, false)
		kept[row["id"]] = true
		_save()
		show_rows())
	keep.tooltip_text = "Leaves these copies as they are and hides them from this list"
	keep.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	line.add_child(keep)
	return panel


## The folder of a copy, or the file itself when the row is about a single file.
static func _path_of(place: Dictionary, row: Dictionary) -> String:
	return place["folder"] if row["whole"] or row["count"] > 1 else place["files"][0]


## The folder all copies of a row lie in, so their boxes only show what differs. Empty if that is no help.
func _shared(row: Dictionary) -> String:
	var paths: Array = row["places"].map(_path_of.bind(row))
	var shared: String = str(paths[0]).get_base_dir()
	while not paths.all(func(p: String) -> bool: return p.begins_with(shared + "/")):
		if shared == shared.get_base_dir():
			return ""
		shared = shared.get_base_dir()
	return "" if catalog.place_of(shared).is_empty() else shared


## Starts with the name of the source folder, as in the sidebar.
func nice_path(path: String) -> String:
	var at := catalog.place_of(path)
	return path if at.is_empty() else (str(catalog.source(at["source"])["name"]) + "/" + str(at["p"])).trim_suffix("/").replace("/", " / ")


func _picture(row: Dictionary) -> Control:
	var card := Card.new()
	card.custom_minimum_size = Vector2(PICTURE, PICTURE)
	card.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	card.picture_height = PICTURE
	var place: Dictionary = row["places"][0]
	var found := catalog.card_at(place["folder"] if row["whole"] else place["files"][0], row["whole"])
	if found.is_empty():
		card.disabled = true
		return card
	var full := catalog.package(found[0])
	var asset: Dictionary = full["cards"][found[1]]
	var key := thumbs.key(full, asset)
	card.pressed.connect(func() -> void: picked.emit(found[0], found[1]))
	card.set_meta("asset", asset)
	card.set_meta("package", found[0])
	if not _cards.has(key):
		_cards[key] = []
	_cards[key].append(card)
	_fill(card)
	return card


func _fill(card: Card) -> void:
	var full := catalog.package(card.get_meta("package"))
	var asset: Dictionary = card.get_meta("asset")
	var texture := thumbs.request(full, asset)
	if texture != null:
		card.set_texture(texture, full["info"].get(Catalog.key_of(asset), {}))


func _on_thumb(key: String) -> void:
	if is_visible_in_tree():
		for card: Card in _cards.get(key, []):
			_fill(card)


## Animated pictures play here as well.
func play(clock: float) -> void:
	for list: Array in _cards.values():
		for card: Card in list:
			card.play(clock)


static func _thousands(n: int) -> String:
	var s := str(n)
	var out := ""
	while s.length() > 3:
		out = "," + s.right(3) + out
		s = s.left(-3)
	return s + out


# --- Ticks ----------------------------------------------------------------------------------

func _marks(row: Dictionary, place: Dictionary) -> Array:
	return [place["folder"]] if row["whole"] else place["files"]


func _is_ticked(row: Dictionary, place: Dictionary) -> bool:
	return _marks(row, place).all(func(p: String) -> bool: return _ticks.has(p))


func _set_tick(row: Dictionary, place: Dictionary, on: bool) -> void:
	for path: String in _marks(row, place):
		if on:
			_ticks[path] = true
		else:
			_ticks.erase(path)


func _on_tick(on: bool, box: CheckBox, row: Dictionary, place: Dictionary) -> void:
	_note = ""
	var rest: Array = row["places"].filter(func(p: Dictionary) -> bool: return p != place and not _is_ticked(row, p))
	if on and rest.is_empty():
		box.set_pressed_no_signal(false)
		_note = "One copy always stays. Untick another one first."
	else:
		_set_tick(row, place, on)
	refresh()


## Ticks spare copies of whole packages, and keeps the copy that looks like the main one.
## A folder inside a package is never suggested, because the package would be incomplete without it.
func suggest() -> void:
	_note = ""
	_ticks.clear()
	for row: Dictionary in open_rows():
		if not row["whole"]:
			continue
		var stays: Array = row["places"].filter(func(p: Dictionary) -> bool: return not _under_tick(p["folder"]))
		if stays.is_empty():
			continue
		stays.sort_custom(func(a: Dictionary, b: Dictionary) -> bool: return worth(a["folder"]) > worth(b["folder"]))
		for i in range(1, stays.size()):
			if catalog.holds_package(stays[i]["folder"]):
				_ticks[stays[i]["folder"]] = true
	if _ticks.is_empty():
		_note = "No whole package has a spare copy. The rest is for you to judge."
	else:
		_group = "Packages"
	show_rows()


## How much a copy looks like the one to keep: not called "backup", not buried deep. Favorites only break a tie,
## because they move along to the copy that stays.
func worth(folder: String) -> float:
	var score := -float(folder.count("/")) - folder.length() * 0.001
	for part in folder.to_lower().split("/"):
		for word in part.replace("_", " ").replace("-", " ").replace("(", " ").replace(")", " ").split(" ", false):
			if word in SPARE:
				score -= 10.0
	var at := catalog.place_of(folder)
	if not at.is_empty():
		score += 0.5 * minf(1.0, collections.count_in(at["source"], at["p"]))
	return score


func _under_tick(path: String) -> bool:
	while path != "" and path != path.get_base_dir():
		if _ticks.has(path):
			return true
		path = path.get_base_dir()
	return false


func _choices() -> Array:
	var found: Array = []
	for row: Dictionary in open_rows():
		for place: Dictionary in row["places"]:
			if _is_ticked(row, place):
				found.append({"whole": row["whole"], "folder": place["folder"], "files": place["files"], "size": row["size"],
					"others": row["places"].filter(func(p: Dictionary) -> bool: return p != place)})
	return found


func _tally(choices: Array) -> String:
	var folders := 0
	var files := 0
	var bytes := 0
	for c: Dictionary in choices:
		folders += 1 if c["whole"] else 0
		files += 0 if c["whole"] else c["files"].size()
		bytes += c["size"]
	var parts: Array[String] = []
	if folders > 0:
		parts.append("%s folder%s" % [_thousands(folders), "" if folders == 1 else "s"])
	if files > 0:
		parts.append("%s file%s" % [_thousands(files), "" if files == 1 else "s"])
	return "%s ticked, %s" % [" and ".join(parts), String.humanize_size(bytes)]


# --- Deleting -------------------------------------------------------------------------------

func _on_delete() -> void:
	var choices := _choices()
	if choices.is_empty() or is_busy() or blocked:
		return
	_note = ""
	_remover = Remover.new()
	_remover.checked.connect(_on_checked.bind(choices))
	_remover.check(choices)
	refresh()
	_foot_text.text = "Checking the %s" % _bin


func _on_checked(plan: Dictionary, choices: Array) -> void:
	_remover = null
	if plan["problem"] != "":
		_note = plan["problem"]
	elif plan["bin"] and plan["too_big"]:
		_note = "These copies do not fit in the %s, so they would be deleted for good. Tick fewer at a time." % _bin
	else:
		var what := _tally(choices).replace(" ticked, ", " (") + ")"
		if plan["bin"]:
			ask.call("Move %s to the %s?\nYou can restore them from there. One copy of everything stays.\nEvery copy is compared once more first. Anything that changed is left alone." % [what, _bin], "Move to %s" % _bin, _start_delete.bind(choices))
		else:
			ask.call("Delete %s for good?\nThis drive has no working %s, so this CANNOT be undone.\nOne copy of everything stays, and every copy is compared once more first." % [what, _bin], "Delete for good", _start_delete.bind(choices))
	refresh()
	idle.emit()


func _start_delete(choices: Array) -> void:
	if is_busy() or blocked:
		_note = "The app started checking your folders. Try again when it is done."
		refresh()
		return
	_remover = Remover.new()
	_remover.finished.connect(_on_deleted)
	_remover.delete(choices)
	refresh()


func _on_deleted(report: Dictionary) -> void:
	_remover = null
	_ticks.clear()
	var gone: Dictionary = {}
	for item: Dictionary in report["deleted"]:
		gone[item["from"]] = true
	for row: Dictionary in rows:
		row["places"] = row["places"].filter(func(p: Dictionary) -> bool:
			if _under(p["folder"], gone):
				return false
			return row["whole"] or not p["files"].any(func(f: String) -> bool: return gone.has(f)))
	rows = rows.filter(func(r: Dictionary) -> bool: return r["places"].size() > 1)
	_save()
	_note = "Deleted %s, %s freed once the %s is emptied." % ["1 copy" if gone.size() == 1 else _thousands(gone.size()) + " copies", String.humanize_size(report["size"]), _bin]
	if not report["skipped"].is_empty():
		_note += "\nLeft alone: %d. %s" % [report["skipped"].size(), "\n".join(report["skipped"].slice(0, 4).map(func(s: Array) -> String: return "%s: %s." % [nice_path(s[0]), s[1]]))]
	deleted.emit(report)
	show_rows()


static func _under(path: String, gone: Dictionary) -> bool:
	while path != "" and path != path.get_base_dir():
		if gone.has(path):
			return true
		path = path.get_base_dir()
	return false
