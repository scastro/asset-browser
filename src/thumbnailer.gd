extends Node
## Makes and stores thumbnails. Animated assets get a strip of frames that the cards play.
##
## Image work runs on worker threads. Models are drawn here, one at a time.

signal ready_for(key: String)

const Formats := preload("res://src/formats.gd")
const Loader := preload("res://src/asset_loader.gd")
const Detector := preload("res://src/sheet_detector.gd")
const Studio := preload("res://src/studio.gd")
const Catalog := preload("res://src/catalog.gd")
const SIZE := 160
const MAX_FRAMES := 48
const MODEL_FRAMES := 10
const MAX_CLIPS := 6
const WORKERS := 3
const MEMORY := 600
const RETRY_MS := 4000   # A drive that dropped out is usually back within seconds.

var catalog: Catalog
var textures: Dictionary = {}   # thumb key -> Texture2D

var _images: Array = []
var _models: Array = []
var _busy: Dictionary = {}
var _waiting: Dictionary = {}   # thumb key -> when to try again
var _failures: Dictionary = {}  # thumb key -> failed tries since the app opened
var _running := 0
var _drawing := false
var _studio: Studio


func setup(owner_catalog: Catalog) -> void:
	catalog = owner_catalog
	_studio = Studio.new()
	_studio.size = Vector2i(SIZE, SIZE)
	_studio.transparent_bg = true
	_studio.render_target_update_mode = SubViewport.UPDATE_DISABLED
	add_child(_studio)
	_studio.build(true)


func key(full: Dictionary, card: Dictionary) -> String:
	return str(full["id"]) + "|" + Catalog.key_of(card)


## Forget work nobody is looking at any more.
func clear_queue() -> void:
	_images.clear()
	_models.clear()
	if textures.size() > MEMORY:
		textures.clear()


## Drops every picture held in memory, for when a folder is removed or scanned again.
func reset() -> void:
	clear_queue()
	textures.clear()
	_waiting.clear()
	_failures.clear()


## Returns the texture if it is ready, or queues it and returns null.
func request(full: Dictionary, card: Dictionary) -> Texture2D:
	var id := key(full, card)
	if textures.has(id):
		return textures[id]
	if card["k"] == Formats.Kind.UNSUPPORTED or _busy.has(id) or _waiting.has(id):
		return null
	var time := FileAccess.get_modified_time(catalog.root_of(full).path_join(card["p"]))
	var known: Dictionary = full["info"].get(Catalog.key_of(card), {})
	if known.has("n") and time > 0 and known.get("t", time) != time:
		forget(full, card)  # The file was edited since its thumbnail was made.
		known = {}
	elif card["k"] == Formats.Kind.MODEL and known.has("n") and time > 0 and known.get("look", 1) != Loader.LOOK:
		forget(full, card)  # This version of the app draws models better.
		known = {}
	# A failure from an earlier day gets another chance: the drive may just have dropped out then.
	if known.has("note") or (full["failed"].has(Catalog.key_of(card)) and _failures.get(id, 0) >= 2):
		return null
	var job := {"time": time, "key": id, "full": full, "card": card, "root": catalog.root_of(full), "path": catalog.thumb_path(full, card),
		"override": catalog.override_for(full, card), "info": full["info"].get(Catalog.key_of(card), {})}
	for waiting: Dictionary in _images + _models:
		if waiting["key"] == id:
			return null
	if card["k"] == Formats.Kind.MODEL and not (job["info"].has("n") and FileAccess.file_exists(job["path"])):
		_models.append(job)
	else:
		_images.append(job)
	return null


func forget(full: Dictionary, card: Dictionary) -> void:
	textures.erase(key(full, card))
	full["info"].erase(Catalog.key_of(card))
	full["failed"].erase(Catalog.key_of(card))
	if FileAccess.file_exists(catalog.thumb_path(full, card)):
		DirAccess.remove_absolute(catalog.thumb_path(full, card))


func _process(_delta: float) -> void:
	var now := Time.get_ticks_msec()
	for id: String in _waiting.keys():
		if now >= _waiting[id]:
			_waiting.erase(id)
			ready_for.emit(id)  # Cards still on screen ask again.
	while _running < WORKERS and not _images.is_empty():
		var job: Dictionary = _images.pop_front()
		_busy[job["key"]] = true
		_running += 1
		WorkerThreadPool.add_task(_image_job.bind(job))
	if not _drawing and not _models.is_empty():
		_draw_model(_models.pop_front())


## Runs on a worker thread. Only touches the job and local objects.
func _image_job(job: Dictionary) -> void:
	var card: Dictionary = job["card"]
	var info: Dictionary = job["info"]
	if info.has("n") and FileAccess.file_exists(job["path"]):
		var cached := Image.load_from_file(job["path"])
		if cached != null and not cached.is_empty():
			_image_done.call_deferred(job, cached, info, "")
			return
	var loader := Loader.new()
	var frames: Array[Image] = []
	var made := {"t": job["time"]}
	if card["k"] == Formats.Kind.SEQUENCE:
		var names: Array = card["fr"]
		var step := maxi(1, ceili(names.size() / float(MAX_FRAMES)))
		for i in range(0, names.size(), step):
			var img := loader.image(frame_file(card, names[i]), job["root"])
			if img != null:
				made["w"] = img.get_width()
				made["h"] = img.get_height()
				frames.append(img)
		made["clips"] = [range(frames.size())]
		made["fps"] = 12.0 / step
		made["total"] = names.size()
	else:
		var img := loader.image(card, job["root"])
		if img != null:
			made["w"] = img.get_width()
			made["h"] = img.get_height()
			var sheet := sheet_of(img, card, job["override"])
			if sheet.is_empty():
				frames.append(img)
				made["clips"] = [[0]]
				made["fps"] = 1.0
			else:
				made["sheet"] = sheet
				made["fps"] = float(job["override"].get("fps", default_fps(sheet)))
				var clips: Array = []
				for clip: Array in sheet["clips"].slice(0, MAX_CLIPS):
					if frames.size() + clip.size() > MAX_FRAMES and not clips.is_empty():
						break
					var ids: Array = []
					for cell: int in clip.slice(0, MAX_FRAMES):
						ids.append(frames.size())
						frames.append(img.get_region(cell_rect(sheet, img.get_size(), cell)))
					clips.append(ids)
				made["clips"] = clips
	if frames.is_empty():
		_image_done.call_deferred(job, null, {}, loader.last_error if loader.last_error != "" else "The image could not be read")
		return
	var strip := make_strip(frames)
	made["n"] = frames.size()
	_save(strip, job["path"])
	_image_done.call_deferred(job, strip, made, "")


static func frame_file(card: Dictionary, file: String) -> Dictionary:
	return {"p": file if card["z"] == "" else card["p"], "z": "" if card["z"] == "" else file, "e": card["e"]}


static func sheet_of(img: Image, card: Dictionary, override: Dictionary) -> Dictionary:
	if override.get("still", false):
		return {}
	if override.has("cols"):
		return Detector.manual(img, override["cols"], override["rows"])
	var title := str(card["n"]).to_lower()
	if card["e"] in ["jpg", "jpeg"] or "preview" in title or "overview" in title or "tileset" in title:
		return {}
	return Detector.detect(img)


static func default_fps(sheet: Dictionary) -> float:
	return 6.0 if sheet["clips"].size() > 0 and sheet["clips"][0].size() <= 4 else 12.0


static func cell_rect(sheet: Dictionary, size: Vector2i, cell: int) -> Rect2i:
	var cols: int = sheet["cols"]
	var rows: int = sheet["rows"]
	var c := cell % cols
	var r := cell / cols
	var from := Vector2i(roundi(size.x * c / float(cols)), roundi(size.y * r / float(rows)))
	var to := Vector2i(roundi(size.x * (c + 1) / float(cols)), roundi(size.y * (r + 1) / float(rows)))
	return Rect2i(from, to - from)


## The order in which a card plays its frames. Three-frame walks go there and back.
static func play_order(clip: Array) -> Array:
	return [clip[0], clip[1], clip[2], clip[1]] if clip.size() == 3 else clip


static func make_strip(frames: Array[Image]) -> Image:
	var strip := Image.create_empty(SIZE * frames.size(), SIZE, false, Image.FORMAT_RGBA8)
	for i in frames.size():
		var img: Image = frames[i]
		if img.is_compressed():
			img.decompress()
		img.convert(Image.FORMAT_RGBA8)
		var factor := minf(SIZE / float(img.get_width()), SIZE / float(img.get_height()))
		var small := factor > 1.0
		if small:
			factor = maxf(1.0, floorf(factor))  # Pixel art stays sharp at whole steps.
		var to := Vector2i(maxi(1, int(img.get_width() * factor)), maxi(1, int(img.get_height() * factor)))
		if to != img.get_size():
			img.resize(to.x, to.y, Image.INTERPOLATE_NEAREST if small else Image.INTERPOLATE_LANCZOS)
		strip.blit_rect(img, Rect2i(Vector2i.ZERO, to), Vector2i(i * SIZE, 0) + (Vector2i(SIZE, SIZE) - to) / 2)
	return strip


static func _save(strip: Image, path: String) -> void:
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	strip.save_webp(path, true, 0.88)


func _image_done(job: Dictionary, strip: Image, info: Dictionary, error: String) -> void:
	_running -= 1
	_finish(job, strip, info, error)


func _finish(job: Dictionary, strip: Image, info: Dictionary, error: String) -> void:
	_busy.erase(job["key"])
	if catalog.light(job["full"]["id"]).is_empty():
		# Its folder was removed or cleared while this was being made.
		if FileAccess.file_exists(job["path"]):
			DirAccess.remove_absolute(job["path"])
		return
	if error == Loader.ANIMATION_ONLY:
		catalog.learn(job["full"]["id"], job["card"], {"note": error})
	elif error != "":
		# An unplugged drive is not a broken file, so a file must be there and fail twice to count as broken.
		var there := FileAccess.file_exists(str(job["root"]).path_join(job["card"]["p"]))
		_failures[job["key"]] = _failures.get(job["key"], 0) + (1 if there else 0)
		if not there or _failures[job["key"]] < 2:
			_waiting[job["key"]] = Time.get_ticks_msec() + RETRY_MS
			return
		catalog.fail(job["full"]["id"], job["card"], error)
	else:
		textures[job["key"]] = ImageTexture.create_from_image(strip)
		if not job["info"].has("n"):
			catalog.learn(job["full"]["id"], job["card"], info)
	ready_for.emit(job["key"])


func _draw_model(job: Dictionary) -> void:
	_drawing = true
	_busy[job["key"]] = true
	var loader := Loader.new()
	var card: Dictionary = job["card"]
	var node := loader.model(card, job["root"], job["full"]["cards"])
	if node == null:
		_finish(job, null, {}, loader.last_error)
		_drawing = false
		return
	_studio.add_child(node)
	var people := Loader.stacked(node)
	if not people.is_empty():
		Loader.show_only(people[0], people)
	var info := {"t": job["time"], "look": Loader.LOOK, "meshes": Loader.meshes(node).size()}
	for tag in ["texture", "guessed_texture", "shown_on"]:
		if node.has_meta(tag):
			info[tag] = node.get_meta(tag)
	var clips := Loader.clips(node)
	info["clip_names"] = clips.map(func(c: Array) -> String: return nice_name(c[1]))
	var frames: Array[Image] = []
	var pick := _best_clip(clips)
	if pick.is_empty():
		_studio.frame_model(node)
		frames.append(await _studio.shoot())
		info["fps"] = 1.0
	else:
		var player: AnimationPlayer = pick[0]
		var length := player.get_animation(pick[1]).length
		player.play(pick[1])
		var room := AABB()
		for i in 4:
			player.seek(length * i / 4.0, true)
			var now := Studio.bounds(node)
			room = now if i == 0 else room.merge(now)
		_studio.frame_box(room)
		for i in MODEL_FRAMES:
			player.seek(length * i / float(MODEL_FRAMES), true)
			frames.append(await _studio.shoot())
		info["fps"] = MODEL_FRAMES / length
	node.queue_free()
	info["n"] = frames.size()
	info["clips"] = [range(frames.size())]
	var strip := make_strip(frames)
	_save(strip, job["path"])
	_finish(job, strip, info, "")
	_drawing = false


static func nice_name(clip: String) -> String:
	return clip.get_slice("|", clip.get_slice_count("|") - 1).capitalize()


static func _best_clip(clips: Array) -> Array:
	for word: String in ["walk", "run", "idle", "attack"]:
		for clip: Array in clips:
			if word in str(clip[1]).to_lower():
				return clip
	return clips[0] if not clips.is_empty() else []
