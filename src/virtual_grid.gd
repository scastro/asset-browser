extends ScrollContainer
## A grid that only creates the cards on screen, so 200,000 assets scroll as smoothly as 20.

signal card_shown(card: Control, index: int)

var cell := Vector2(172, 212)
var gap := 12.0
var count := 0
var make_card: Callable

var _canvas: Control
var _live: Dictionary = {}   # index -> card
var _spare: Array[Control] = []
var _columns := 1


func _ready() -> void:
	horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_canvas = Control.new()
	_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas.mouse_filter = Control.MOUSE_FILTER_PASS
	add_child(_canvas)
	get_v_scroll_bar().value_changed.connect(func(_v: float) -> void: refresh())
	resized.connect(refresh)


func show_items(total: int, keep_scroll: bool = false) -> void:
	count = total
	for i: int in _live:
		_live[i].visible = false
		_spare.append(_live[i])
	_live.clear()
	if not keep_scroll:
		scroll_vertical = 0
	refresh()


func card_at(index: int) -> Control:
	return _live.get(index)


## Scrolls only as far as needed to show a card.
func reveal(index: int) -> void:
	var row := cell.y + gap
	var top := int(index / float(_columns)) * row
	if top < scroll_vertical or top + cell.y > scroll_vertical + size.y:
		scroll_vertical = int(top - maxf(0.0, size.y - cell.y) / 2.0)
	refresh()


func live() -> Dictionary:
	return _live


func refresh() -> void:
	if _canvas == null or size.x < 10.0:
		return
	var width := size.x - 14.0
	var columns := maxi(1, int((width + gap) / (cell.x + gap)))
	var stretched := (width - gap * (columns - 1)) / columns
	var row := cell.y + gap
	if columns != _columns:
		_columns = columns
	_canvas.custom_minimum_size.y = ceilf(count / float(columns)) * row
	var first := maxi(0, int(scroll_vertical / row) - 1) * columns
	var last := mini(count, (int((scroll_vertical + size.y) / row) + 2) * columns)
	for i: int in _live.keys():
		if i < first or i >= last:
			_live[i].visible = false
			_spare.append(_live[i])
			_live.erase(i)
	for i in range(first, last):
		var card: Control = _live.get(i)
		var fresh := card == null
		if fresh:
			if _spare.is_empty():
				card = make_card.call()
				_canvas.add_child(card)
			else:
				card = _spare.pop_back()
			card.visible = true
			_live[i] = card
		card.position = Vector2((i % columns) * (stretched + gap), int(i / float(columns)) * row)
		card.size = Vector2(stretched, cell.y)
		if fresh:
			card_shown.emit(card, i)
