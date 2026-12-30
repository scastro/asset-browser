extends Button
## One tile in the grid. Plays its thumbnail when the asset is animated.

const Ui := preload("res://src/ui_theme.gd")
const Thumbs := preload("res://src/thumbnailer.gd")
const SIZE := 160

var picture_height := 160.0
var texture: Texture2D
var frames: Array = [0]
var fps := 1.0
var title := ""
var subtitle := ""
var badge := ""
var badge_color := Ui.TEXT
var message := ""
var message_color := Ui.QUIET
var dim := false
var starred := false
var selected := false:
	set(value):
		selected = value
		queue_redraw()

var _shown := -1


func _ready() -> void:
	flat = true
	clip_contents = true
	focus_mode = Control.FOCUS_ALL


func set_texture(value: Texture2D, info: Dictionary) -> void:
	texture = value
	frames = [0]
	fps = info.get("fps", 1.0)
	var order: Array = []
	for clip: Array in info.get("clips", []):
		if clip.is_empty():
			continue
		var loop: Array = Thumbs.play_order(clip)
		# Short clips repeat a few times before the next one starts.
		var times := maxi(1, ceili(1.5 * fps / loop.size())) if info["clips"].size() > 1 else 1
		for i in times:
			order.append_array(loop)
	if not order.is_empty():
		frames = order
	_shown = -1
	queue_redraw()


func is_animated() -> bool:
	return texture != null and frames.size() > 1


## Called by the app's one shared clock. Redraws only when the frame changes.
func play(time: float) -> void:
	if not is_animated():
		return
	var at: int = frames[int(time * fps) % frames.size()]
	if at != _shown:
		_shown = at
		queue_redraw()


func _draw() -> void:
	var area := Rect2(Vector2.ZERO, Vector2(size.x, picture_height))
	draw_style_box(Ui.box(Ui.RAISED if not is_hovered() else Ui.PRESSED, 6), area)
	if texture != null:
		var whole := texture.get_size()
		var tint := Color(1, 1, 1, 0.4) if dim else Color.WHITE
		if whole.y > SIZE or whole.x < SIZE:
			draw_texture_rect(texture, area, false, tint)
		else:
			var side := minf(area.size.x, area.size.y) - 8.0
			var at := area.get_center() - Vector2(side, side) / 2.0
			draw_texture_rect_region(texture, Rect2(at, Vector2(side, side)), Rect2(maxi(_shown, 0) * SIZE, 0, SIZE, SIZE), tint)
	var font := get_theme_default_font()
	if message != "":
		draw_multiline_string(font, Vector2(12, picture_height / 2.0), message, HORIZONTAL_ALIGNMENT_CENTER, size.x - 24, 14, 3, message_color)
	if badge != "":
		var w := font.get_string_size(badge, HORIZONTAL_ALIGNMENT_LEFT, -1, 12).x
		draw_style_box(Ui.box(Ui.GROUND, 4), Rect2(6, 6, w + 12, 20))
		draw_string(font, Vector2(12, 21), badge, HORIZONTAL_ALIGNMENT_LEFT, -1, 12, badge_color)
	if starred:
		_star(Vector2(size.x - 17, 17))
	if selected or has_focus():
		var ring := Ui.box(Color.TRANSPARENT, 6)
		ring.draw_center = false
		ring.border_color = Ui.AMBER
		ring.set_border_width_all(3 if selected else 2)
		draw_style_box(ring, area)
	_line(font, title, picture_height + 19.0, 14, Ui.TEXT)
	_line(font, subtitle, picture_height + 38.0, 13, Ui.QUIET)


## Marks a favorite.
func _star(at: Vector2) -> void:
	var points := PackedVector2Array()
	for i in 10:
		points.append(at + Vector2.UP.rotated(i * PI / 5.0) * (9.0 if i % 2 == 0 else 4.0))
	draw_circle(at, 13.0, Color(Ui.GROUND, 0.85))
	draw_colored_polygon(points, Ui.AMBER)


func _line(font: Font, value: String, y: float, points: int, color: Color) -> void:
	var line := TextLine.new()
	line.add_string(value, font, points)
	line.width = size.x
	line.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	line.draw(get_canvas_item(), Vector2(0, y - line.get_line_ascent()), color)
