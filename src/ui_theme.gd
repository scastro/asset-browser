extends RefCounted
## Colours and control styles for the whole app.

const GROUND := Color("1a1c1f")
const PANEL := Color("222529")
const RAISED := Color("2c3035")
const PRESSED := Color("383d43")
const LINE := Color("4a5057")
const TEXT := Color("e9ebee")
const QUIET := Color("a9afb7")
const AMBER := Color("ffb84d")
const RED := Color("ff9d8a")
const GREEN := Color("8fd0a5")


static func box(fill: Color, radius: int = 6, pad: Vector2 = Vector2(14, 8), line: Color = Color.TRANSPARENT) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = fill
	s.set_corner_radius_all(radius)
	s.content_margin_left = pad.x
	s.content_margin_right = pad.x
	s.content_margin_top = pad.y
	s.content_margin_bottom = pad.y
	if line.a > 0.0:
		s.border_color = line
		s.set_border_width_all(1)
	return s


static func build() -> Theme:
	var t := Theme.new()
	t.default_font_size = 15
	for kind in ["Button", "OptionButton"]:
		t.set_stylebox("normal", kind, box(RAISED))
		t.set_stylebox("hover", kind, box(PRESSED))
		t.set_stylebox("pressed", kind, box(PRESSED))
		t.set_stylebox("disabled", kind, box(PANEL))
		t.set_stylebox("focus", kind, _ring())
		t.set_color("font_color", kind, TEXT)
		t.set_color("font_disabled_color", kind, Color("7d848c"))
	t.set_color("checkbox_checked_color", "CheckBox", AMBER)
	t.set_icon("unchecked", "CheckBox", _empty_box(QUIET))
	t.set_icon("unchecked_disabled", "CheckBox", _empty_box(LINE))
	t.set_stylebox("normal", "LineEdit", box(PANEL, 6, Vector2(14, 8), LINE))
	t.set_stylebox("focus", "LineEdit", _ring())
	t.set_color("font_placeholder_color", "LineEdit", QUIET)
	t.set_color("font_color", "Label", TEXT)
	t.set_stylebox("panel", "PanelContainer", box(PANEL, 0, Vector2(16, 16)))
	t.set_stylebox("panel", "AcceptDialog", box(PANEL, 6, Vector2(20, 16)))
	var frame := box(PANEL, 6, Vector2(8, 8), LINE)
	frame.expand_margin_top = 32
	frame.set_expand_margin(SIDE_LEFT, 4)
	frame.set_expand_margin(SIDE_RIGHT, 4)
	frame.set_expand_margin(SIDE_BOTTOM, 4)
	for state in ["embedded_border", "embedded_unfocused_border"]:
		t.set_stylebox(state, "Window", frame)
	t.set_color("title_color", "Window", TEXT)
	t.set_stylebox("panel", "ItemList", box(GROUND, 6, Vector2(6, 6), LINE))
	for state in ["selected", "selected_focus", "hovered_selected", "hovered_selected_focus"]:
		t.set_stylebox(state, "ItemList", box(AMBER, 4, Vector2(6, 2)))
	t.set_stylebox("hovered", "ItemList", box(PRESSED, 4, Vector2(6, 2)))
	t.set_color("font_color", "ItemList", TEXT)
	t.set_color("font_selected_color", "ItemList", GROUND)
	t.set_color("font_hovered_selected_color", "ItemList", GROUND)
	t.set_color("guide_color", "ItemList", Color.TRANSPARENT)
	t.set_constant("v_separation", "ItemList", 8)
	t.set_stylebox("panel", "PopupMenu", box(RAISED, 6, Vector2(6, 6), LINE))
	t.set_stylebox("hover", "PopupMenu", box(PRESSED, 4))
	t.set_color("font_color", "PopupMenu", TEXT)
	t.set_color("font_disabled_color", "PopupMenu", Color("7d848c"))
	t.set_constant("v_separation", "PopupMenu", 12)
	t.set_constant("item_start_padding", "PopupMenu", 8)
	t.set_constant("item_end_padding", "PopupMenu", 16)
	t.set_stylebox("panel", "TooltipPanel", box(Color("0f1012"), 4, Vector2(10, 6), LINE))
	return t


## The engine's own empty tick box is too dark to see on this background.
static func _empty_box(line: Color) -> ImageTexture:
	var img := Image.create_empty(16, 16, false, Image.FORMAT_RGBA8)
	img.fill_rect(Rect2i(1, 1, 14, 14), line)
	img.fill_rect(Rect2i(2, 2, 12, 12), GROUND)
	return ImageTexture.create_from_image(img)


static func _ring() -> StyleBoxFlat:
	var s := box(Color.TRANSPARENT)
	s.draw_center = false
	s.border_color = AMBER
	s.set_border_width_all(2)
	return s


## Marks a button as the chosen one in a row or list.
static func choose(b: Button, on: bool, quiet: bool = false) -> void:
	if not on:
		for state in ["normal", "hover", "pressed"]:
			b.remove_theme_stylebox_override(state)
		if quiet:
			b.add_theme_stylebox_override("normal", box(Color.TRANSPARENT))
		b.remove_theme_color_override("font_color")
		b.remove_theme_color_override("font_hover_color")
		return
	var fill := PRESSED if quiet else AMBER
	for state in ["normal", "hover", "pressed"]:
		b.add_theme_stylebox_override(state, box(fill))
	b.add_theme_color_override("font_color", TEXT if quiet else GROUND)
	b.add_theme_color_override("font_hover_color", TEXT if quiet else GROUND)
