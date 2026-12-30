extends ConfirmationDialog
## Asks the person to choose one or more things from a long list, with a search field.

const Ui := preload("res://src/ui_theme.gd")

var _text: Label
var _field: LineEdit
var _list: ItemList
var _entries: Array = []       # [text, value]
var _chosen: Dictionary = {}   # value -> true, also for entries the search hides
var _action: Callable


func _ready() -> void:
	var rows := VBoxContainer.new()
	rows.add_theme_constant_override("separation", 10)
	add_child(rows)
	_text = Label.new()
	_text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_text.custom_minimum_size.x = 620
	rows.add_child(_text)
	_field = LineEdit.new()
	_field.placeholder_text = "Search"
	_field.clear_button_enabled = true
	_field.text_changed.connect(func(_t: String) -> void: _fill())
	rows.add_child(_field)
	_list = ItemList.new()
	_list.select_mode = ItemList.SELECT_TOGGLE
	_list.custom_minimum_size = Vector2(620, 360)
	_list.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_list.multi_selected.connect(func(index: int, on: bool) -> void:
		if on:
			_chosen[_list.get_item_metadata(index)] = true
		else:
			_chosen.erase(_list.get_item_metadata(index))
		_update())
	rows.add_child(_list)
	confirmed.connect(func() -> void:
		if not _chosen.is_empty():
			_action.call(_chosen.keys()))


func ask(heading: String, text: String, button: String, entries: Array, action: Callable) -> void:
	title = heading
	_text.text = text
	ok_button_text = button
	_entries = entries
	_action = action
	_chosen.clear()
	_field.text = ""
	_field.visible = entries.size() > 10
	_fill()
	reset_size()
	popup_centered()
	if _field.visible:
		_field.grab_focus()
	else:
		_list.grab_focus()


func _fill() -> void:
	_list.clear()
	var wanted := _field.text.strip_edges().to_lower()
	for entry: Array in _entries:
		if wanted == "" or wanted in str(entry[0]).to_lower() or _chosen.has(entry[1]):
			var at := _list.add_item(entry[0])
			_list.set_item_metadata(at, entry[1])
			_list.set_item_tooltip(at, entry[0])
			if _chosen.has(entry[1]):
				_list.select(at, false)
	_update()


func _update() -> void:
	get_ok_button().disabled = _chosen.is_empty()
