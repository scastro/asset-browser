extends RefCounted
## Small image comparisons used to recognise animation frames.


## The image shrunk to side x side, with colour multiplied by alpha.
static func signature(img: Image, side: int) -> PackedFloat32Array:
	return cells(prepared(img), side, side)


static func prepared(img: Image) -> Image:
	var copy: Image = img.duplicate()
	if copy.is_compressed():
		copy.decompress()
	copy.clear_mipmaps()
	copy.convert(Image.FORMAT_RGBA8)
	copy.premultiply_alpha()
	return copy


## Averages the image down to w x h. Expects a prepared image.
static func cells(img: Image, w: int, h: int) -> PackedFloat32Array:
	var copy: Image = img.duplicate()
	# Halve first so every pixel counts, then finish with one resize.
	while copy.get_width() >= w * 4 and copy.get_height() >= h * 4 and copy.get_width() % 2 == 0 and copy.get_height() % 2 == 0:
		copy.shrink_x2()
	copy.resize(w, h, Image.INTERPOLATE_TRILINEAR)
	var out := PackedFloat32Array()
	var data := copy.get_data()
	out.resize(data.size())
	for i in data.size():
		out[i] = data[i] / 255.0
	return out


## 1.0 means identical, 0.0 means nothing in common.
static func similarity(a: PackedFloat32Array, b: PackedFloat32Array) -> float:
	var low := 0.0
	var high := 0.0
	for i in a.size():
		low += minf(a[i], b[i])
		high += maxf(a[i], b[i])
	return low / high if high > 0.0001 else 1.0
