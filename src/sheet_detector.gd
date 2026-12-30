extends RefCounted
## Finds the frame grid of a sprite sheet and splits it into clips.
##
## It looks for a grid whose lines cut through (almost) nothing, and whose neighbouring cells look alike.
## Tilesets and icon sheets fail one of those tests, so they stay still images.

const Pixels := preload("res://src/pixels.gd")
const S := 8
const MAX_PER_SIDE := 24


## Returns {} when the image is not an animation, else { "cols", "rows", "clips": [[cell, ...], ...] }.
static func detect(source: Image) -> Dictionary:
	if source.get_width() < 24 or source.get_height() < 8:
		return {}
	var img := Pixels.prepared(source)
	while img.get_width() * img.get_height() > 1400000:
		img.shrink_x2()
	var w := img.get_width()
	var h := img.get_height()
	var cut := _cuts(img)
	if cut.is_empty():
		return {}
	var found: Array = []
	for cols in range(1, MAX_PER_SIDE + 1):
		if not _divides(w, cols):
			continue
		for rows in range(1, MAX_PER_SIDE + 1):
			if cols * rows < 3 or not _divides(h, rows):
				continue
			var shape := (w / float(cols)) / (h / float(rows))
			if shape < 0.3 or shape > 3.4:
				continue
			var strip := rows == 1 and w == cols * h
			var cost := maxf(_worst(cut["x"], w, cols), _worst(cut["y"], h, rows))
			if cost > (0.35 if strip else 0.012):
				continue
			var grid := _grid(img, cols, rows)
			if grid.is_empty() or (strip and cost > 0.012 and grid["score"] < 0.75):
				continue
			found.append(grid)
	if found.is_empty():
		return {}
	var top := 0.0
	for g: Dictionary in found:
		top = maxf(top, g["score"])
	var best: Dictionary = {}
	for g: Dictionary in found:
		if g["score"] >= top * 0.85 and (best.is_empty() or g["cols"] * g["rows"] > best["cols"] * best["rows"]):
			best = g
	return {"cols": best["cols"], "rows": best["rows"], "clips": _clips(best)}


## Used when the person sets the grid by hand: keeps every non-empty cell, one clip per row.
static func manual(source: Image, cols: int, rows: int) -> Dictionary:
	var grid := _grid(Pixels.prepared(source), cols, rows, true)
	return {"cols": cols, "rows": rows, "clips": _clips(grid)}


static func _divides(size: int, parts: int) -> bool:
	var cell := size / float(parts)
	return cell >= 8.0 and (size % parts == 0 or cell >= 48.0)


## For every column and row: how much of the drawing continues across to the next one.
static func _cuts(img: Image) -> Dictionary:
	var w := img.get_width()
	var h := img.get_height()
	var data := img.get_data()
	var xs := PackedInt32Array()
	var ys := PackedInt32Array()
	xs.resize(w)
	ys.resize(h)
	var used := 0
	var above := PackedByteArray()
	above.resize(w)
	var rows_used := 0
	var cols_used := PackedByteArray()
	cols_used.resize(w)
	for y in h:
		var left := 0
		var any := 0
		var across := 0
		var at := y * w * 4 + 3
		for x in w:
			var on := 1 if data[at] > 24 else 0
			at += 4
			if on:
				used += 1
				any = 1
				cols_used[x] = 1
				if left:
					xs[x - 1] += 1
				if above[x]:
					across += 1
			above[x] = on
			left = on
		rows_used += any
		if y > 0:
			ys[y - 1] = across
	# A nearly solid picture has no frames to separate.
	if used == 0 or used > w * h * 0.92:
		return {}
	var fx := PackedFloat32Array()
	var fy := PackedFloat32Array()
	for v in xs:
		fx.append(v / float(maxi(rows_used, 1)))
	var cols_total := cols_used.count(1)
	for v in ys:
		fy.append(v / float(maxi(cols_total, 1)))
	return {"x": fx, "y": fy}


static func _worst(cut: PackedFloat32Array, size: int, parts: int) -> float:
	var worst := 0.0
	for i in range(1, parts):
		worst = maxf(worst, cut[roundi(size * i / float(parts)) - 1])
	return worst


static func _grid(img: Image, cols: int, rows: int, keep_all: bool = false) -> Dictionary:
	var small := Pixels.cells(img, cols * S, rows * S)
	var cells: Array[PackedFloat32Array] = []
	var full: Array[bool] = []
	var count := 0
	for r in rows:
		for c in cols:
			var cell := PackedFloat32Array()
			for y in S:
				var from := ((r * S + y) * cols * S + c * S) * 4
				cell.append_array(small.slice(from, from + S * 4))
			var ink := 0.0
			for i in range(3, cell.size(), 4):
				ink += cell[i]
			cells.append(cell)
			full.append(ink > 0.04)
			count += 1 if ink > 0.04 else 0
	var grid := {"cols": cols, "rows": rows, "cells": cells, "full": full, "score": 0.0}
	if keep_all:
		return grid
	if count < 3 or count < cols * rows * 0.5:
		return {}
	var near: Array[float] = []
	for r in rows:
		for c in range(1, cols):
			var i := r * cols + c
			if full[i] and not full[i - 1] and not (r == 0 and c <= 2):
				return {}  # A gap in the middle of a row is not how frames are laid out.
			if full[i] and full[i - 1]:
				near.append(Pixels.similarity(cells[i - 1], cells[i]))
	if near.is_empty():
		for r in range(1, rows):
			if full[r * cols] and full[(r - 1) * cols]:
				near.append(Pixels.similarity(cells[(r - 1) * cols], cells[r * cols]))
	if near.is_empty():
		return {}
	near.sort()
	grid["score"] = near[near.size() / 2]
	return grid if grid["score"] >= 0.5 else {}


static func _clips(grid: Dictionary) -> Array:
	var cols: int = grid["cols"]
	var rows: int = grid["rows"]
	var cells: Array[PackedFloat32Array] = grid["cells"]
	var full: Array[bool] = grid["full"]
	var group := _group_size(cols, rows, cells, full)
	var clips: Array = []
	for r in rows:
		for start in range(0, cols, group):
			var part: Array[int] = []
			for c in range(start, mini(start + group, cols)):
				if full[r * cols + c]:
					part.append(r * cols + c)
			if part.is_empty():
				continue
			if group == cols and not clips.is_empty():
				# Does this row carry on from the last one, or did the last one loop?
				var last: Array = clips[-1]
				var row_start: int = last[maxi(0, last.size() - cols)]
				var on := Pixels.similarity(cells[last[-1]], cells[part[0]])
				var loop := Pixels.similarity(cells[last[-1]], cells[row_start])
				if last.size() < 2 or on >= loop - 0.02:
					last.append_array(part)
					continue
			clips.append(part)
	return clips


## Character sheets often put several characters side by side, each with 3 or 4 frames.
static func _group_size(cols: int, rows: int, cells: Array[PackedFloat32Array], full: Array[bool]) -> int:
	var best := cols
	var best_gap := 0.07
	for size in range(2, cols / 2 + 1):
		if cols % size != 0 or (rows == 1 and cols / size < 3):
			continue
		var inside: Array[float] = []
		var between: Array[float] = []
		for r in rows:
			for c in range(1, cols):
				var i := r * cols + c
				if full[i] and full[i - 1]:
					var s := Pixels.similarity(cells[i - 1], cells[i])
					if c % size == 0:
						between.append(s)
					else:
						inside.append(s)
		if inside.is_empty() or between.is_empty():
			continue
		inside.sort()
		between.sort()
		var gap: float = inside[inside.size() / 2] - between[between.size() / 2]
		if gap > best_gap:
			best_gap = gap
			best = size
	return best
