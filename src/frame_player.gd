extends Control
## Shows a still picture, a playing sheet, or a playing sequence of files.

const Ui := preload("res://src/ui_theme.gd")
const Thumbs := preload("res://src/thumbnailer.gd")

var textures: Array[Texture2D] = []
var regions: Array = []      # Rect2i per cell when playing a sheet
var order: Array = [0]
var fps := 12.0
var playing := true
var at := 0.0
var closer := 1.0            # 1 fits the picture in the space there is.
var shift := Vector2.ZERO    # How far the picture was dragged from the middle.


func reset_view() -> void:
	closer = 1.0
	shift = Vector2.ZERO
	queue_redraw()


func pan(by: Vector2) -> void:
	shift += by
	queue_redraw()


## Zooms while keeping what is under the pointer in place.
func zoom(factor: float, pointer: Vector2) -> void:
	var before := closer
	closer = clampf(closer * factor, 0.2, 64.0)
	shift += (pointer - size / 2.0 - shift) * (1.0 - closer / before)
	queue_redraw()


func show_still(texture: Texture2D) -> void:
	textures = [texture]
	regions = []
	order = [0]
	reset_view()


func show_frames(frames: Array[Texture2D], speed: float) -> void:
	textures = frames
	regions = []
	order = range(frames.size())
	fps = speed
	at = 0.0
	reset_view()


func show_clip(texture: Texture2D, sheet: Dictionary, cells: Array, speed: float) -> void:
	textures = [texture]
	regions = cells.map(func(c: int) -> Rect2i: return Thumbs.cell_rect(sheet, Vector2i(texture.get_size()), c))
	order = Thumbs.play_order(range(cells.size()))
	fps = speed
	at = 0.0
	reset_view()


func clear() -> void:
	textures = []
	reset_view()


func _process(delta: float) -> void:
	if playing and order.size() > 1 and not textures.is_empty():
		at += delta * fps
		queue_redraw()


func _draw() -> void:
	draw_style_box(Ui.box(Ui.RAISED, 6), Rect2(Vector2.ZERO, size))
	if textures.is_empty() or textures[0] == null:
		return
	var i: int = order[int(at) % order.size()]
	var texture: Texture2D = textures[0] if not regions.is_empty() else textures[mini(i, textures.size() - 1)]
	var from := Rect2(regions[i]) if not regions.is_empty() else Rect2(Vector2.ZERO, texture.get_size())
	var factor := minf((size.x - 24) / from.size.x, (size.y - 24) / from.size.y)
	var sharp := factor > 1.5
	if sharp:
		factor = floorf(factor)
	factor *= closer
	sharp = factor > 1.5
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST if sharp else CanvasItem.TEXTURE_FILTER_LINEAR
	var to := from.size * factor
	draw_texture_rect_region(texture, Rect2((size - to) / 2.0 + shift, to), from)
