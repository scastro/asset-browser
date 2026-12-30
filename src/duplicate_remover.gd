extends RefCounted
## Moves chosen copies to the Recycle Bin or Trash, on a background thread.
##
## This is the only part of the app that changes asset folders. Nothing is deleted unless another copy,
## which is not being deleted itself, was read again just before and is exactly the same.
##
## A choice is { "whole", "folder", "files": [paths], "others": [ { "folder", "files" } ] }: what to delete, and the other
## places of the same row.

signal checked(plan: Dictionary)
signal finished(report: Dictionary)

const Finder := preload("res://src/duplicate_finder.gd")
const PROBE := "abprobe"

static var trash: Callable = OS.move_to_trash   # Tests put a stand-in here.

var stop := false
var done := 0
var total := 0

var _thread: Thread
var _choices: Array = []


# --- Before asking --------------------------------------------------------------------------

## Finds out what deleting would do, for the question to the person. Sends "checked" with
## { "bin": every drive has a working bin, "too_big": does not fit in the bin, "size", "problem" }.
func check(choices: Array) -> void:
	_choices = choices
	_thread = Thread.new()
	_thread.start(func() -> void:
		var plan := _plan()
		_send.call_deferred(checked, plan))


func _send(to: Signal, value: Dictionary) -> void:
	wait()
	to.emit(value)


func wait() -> void:
	if _thread != null and _thread.is_started():
		_thread.wait_to_finish()


func _plan() -> Dictionary:
	var plan := {"bin": true, "too_big": false, "size": 0, "problem": ""}
	var drives: Dictionary = {}   # drive -> a folder on it that we are going to change anyway
	var sizes: Dictionary = {}
	for choice: Dictionary in _choices:
		var drive := drive_of(choice["folder"])
		drives[drive] = choice["folder"]
		var size := 0
		for path: String in (list(choice["folder"]).keys().map(func(f: String) -> String: return choice["folder"].path_join(f)) if choice["whole"] else choice["files"]):
			size += maxi(0, FileAccess.get_size(path))
		sizes[drive] = sizes.get(drive, 0) + size
		plan["size"] += size
	for drive: String in drives:
		match _try_bin(drive, drives[drive]):
			"none": plan["bin"] = false
			"locked": plan["problem"] = "The app is not allowed to change files in %s." % drives[drive]
		var room := _bin_room(drive)
		if room >= 0 and sizes[drive] > room:
			plan["too_big"] = true
	return plan


static func drive_of(path: String) -> String:
	return path.left(3).to_upper() if path.length() > 2 and path[1] == ":" else "/"


## Deletes a tiny file of our own and looks whether it arrived in the bin. Windows deletes for good, without a
## word, on drives that have none. Returns "works", "none" or "locked".
static func _try_bin(drive: String, folder: String) -> String:
	var path := folder.path_join("check_%d.%s" % [Time.get_ticks_usec(), PROBE])
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		return "locked"
	file.store_string("Made by Asset Browser to test the Recycle Bin. Safe to delete.")
	file.close()
	var before := _probes(drive).size()
	if OS.move_to_trash(path) != OK:
		DirAccess.remove_absolute(path)
		return "locked"
	if OS.get_name() != "Windows":
		return "works"
	var after := _probes(drive)
	var works := after.size() > before
	for probe in after:
		DirAccess.remove_absolute(probe)  # Only our own test files.
	return "works" if works else "none"


static func _probes(drive: String) -> Array[String]:
	var found: Array[String] = []
	if OS.get_name() != "Windows":
		return found
	var bin := DirAccess.open(drive + "$RECYCLE.BIN")
	if bin == null:
		return found
	bin.include_hidden = true
	for user in bin.get_directories():
		var dir := DirAccess.open(drive + "$RECYCLE.BIN/" + user)
		if dir != null:
			dir.include_hidden = true
			for f in dir.get_files():
				if f.get_extension() == PROBE:
					found.append(drive + "$RECYCLE.BIN/" + user + "/" + f)
	return found


## How many bytes the bin of a drive may hold, or -1 if that is not known.
static func _bin_room(drive: String) -> int:
	if OS.get_name() != "Windows":
		return -1
	var out: Array = []
	if OS.execute("mountvol", [drive.replace("/", "\\"), "/L"], out) != 0:
		return -1
	var id := str(out[0]).get_slice("{", 1).get_slice("}", 0)
	out = []
	if id == "" or OS.execute("reg", ["query", "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\BitBucket\\Volume\\{%s}" % id, "/v", "MaxCapacity"], out) != 0:
		return -1
	var value := str(out[0]).get_slice("REG_DWORD", 1).strip_edges().get_slice("\n", 0).strip_edges()
	return value.hex_to_int() * 1048576 if value.begins_with("0x") else -1


# --- Deleting -------------------------------------------------------------------------------

## Sends "finished" with { "deleted": [ { "from", "to", "whole" } ], "skipped": [ [path, reason] ], "size" }.
func delete(choices: Array) -> void:
	_choices = choices
	_thread = Thread.new()
	_thread.start(func() -> void:
		var report := _delete()
		_send.call_deferred(finished, report))


func _delete() -> Dictionary:
	var report := {"deleted": [], "skipped": [], "size": 0}
	total = _choices.size()
	# Every path that is going away. A copy in there does not count as one that stays.
	var going: Dictionary = {}
	for choice: Dictionary in _choices:
		for path: String in ([choice["folder"]] if choice["whole"] else choice["files"]):
			going[path.to_lower()] = true
	for choice: Dictionary in _choices:
		if stop:
			report["skipped"].append([choice["folder"], "Stopped before it was reached"])
			continue
		if choice["whole"]:
			_delete_folder(choice, going, report)
		else:
			for i in choice["files"].size():
				_delete_file(choice, i, going, report)
		done += 1
	return report


func _delete_folder(choice: Dictionary, going: Dictionary, report: Dictionary) -> void:
	var folder: String = choice["folder"]
	var files := list(folder)
	var reason := "No identical copy would be left"
	for other: Dictionary in choice["others"]:
		var keep: String = other["folder"]
		if _is_going(keep, going) or overlaps(folder, keep):
			continue
		reason = _why_different(folder, files, keep)
		if reason == "" and _is_same_place(folder, keep):
			reason = "Both paths lead to the same folder"
		if reason == "":
			# Something inside the copy that stays may be ticked in another row.
			if files.keys().any(func(f: String) -> bool: return _is_going(keep.path_join(f), going)):
				reason = "Part of the other copy is being deleted too"
				continue
			_trash(folder, keep, true, files.values().reduce(func(a: int, b: int) -> int: return a + b, 0), report)
			return
	report["skipped"].append([folder, reason])


func _delete_file(choice: Dictionary, at: int, going: Dictionary, report: Dictionary) -> void:
	var path: String = choice["files"][at]
	var reason := "No identical copy would be left"
	for other: Dictionary in choice["others"]:
		var keep: String = other["files"][at]
		if keep.to_lower() == path.to_lower() or _is_going(keep, going):
			continue
		reason = _why_file_differs(path, keep)
		if reason == "" and path.get_base_dir().to_lower() != keep.get_base_dir().to_lower() and _is_same_place(path.get_base_dir(), keep.get_base_dir()):
			reason = "Both paths lead to the same file"
		if reason == "":
			_trash(path, keep, false, FileAccess.get_size(path), report)
			return
	report["skipped"].append([path, reason])


func _trash(path: String, keep: String, whole: bool, size: int, report: Dictionary) -> void:
	var err: int = trash.call(path)
	if (DirAccess.dir_exists_absolute(path) if whole else FileAccess.file_exists(path)):
		report["skipped"].append([path, "The system refused to delete it. It may be open in another program" if err != OK else "It is still there after deleting"])
		return
	report["deleted"].append({"from": path, "to": keep, "whole": whole})
	report["size"] += size
	# If the copy that stays is suddenly gone, both were the same thing after all. Stop before doing more harm.
	if not (DirAccess.dir_exists_absolute(keep) if whole else FileAccess.file_exists(keep)):
		stop = true
		report["skipped"].append([keep, "This copy disappeared together with the deleted one. Restore it from the Recycle Bin or Trash"])


static func _is_going(path: String, going: Dictionary) -> bool:
	path = path.to_lower()
	while path != "" and path != path.get_base_dir():
		if going.has(path):
			return true
		path = path.get_base_dir()
	return false


static func overlaps(a: String, b: String) -> bool:
	a = a.to_lower() + "/"
	b = b.to_lower() + "/"
	return a.begins_with(b) or b.begins_with(a)


## Every file in a folder, as path inside it -> size. A link or unreadable part counts as size -1.
static func list(folder: String, inside: String = "") -> Dictionary:
	var found: Dictionary = {}
	var dir := DirAccess.open(folder.path_join(inside))
	if dir == null:
		return {inside + "/": -1}
	dir.include_hidden = true
	for f in dir.get_files():
		if not f.to_lower() in Finder.JUNK and f.get_extension() != PROBE:
			var path := folder.path_join(inside).path_join(f)
			found[inside.path_join(f)] = -1 if dir.is_link(path) else FileAccess.get_size(path)
	for d in dir.get_directories():
		if dir.is_link(folder.path_join(inside).path_join(d)):
			found[inside.path_join(d) + "/"] = -1
		else:
			found.merge(list(folder, inside.path_join(d)))
	return found


## Empty when both folders hold exactly the same right now, else what is wrong.
func _why_different(folder: String, files: Dictionary, keep: String) -> String:
	var kept := list(keep)
	if files.is_empty() or -1 in files.values() or -1 in kept.values():
		return "Something in it is a link or cannot be read"
	if files != kept:
		return "The two copies are no longer the same"
	for f: String in files:
		if stop:
			return "Stopped before it was reached"
		var reason := _why_file_differs(folder.path_join(f), keep.path_join(f))
		if reason != "":
			return reason
	return ""


func _why_file_differs(path: String, keep: String) -> String:
	if not FileAccess.file_exists(path):
		return "It is not there any more"
	if not FileAccess.file_exists(keep):
		return "The other copy is not there any more"
	if FileAccess.get_size(path) != FileAccess.get_size(keep):
		return "The two copies are no longer the same"
	if FileAccess.get_size(path) == 0:
		return ""
	var a := Finder.fingerprint(path, -1, self)
	var b := Finder.fingerprint(keep, -1, self)
	if a == "" or b == "":
		return "One of the copies could not be read"
	return "" if a == b else "The two copies are no longer the same"


## Two paths can lead to one folder, through a drive letter or a link higher up. A file put in one shows up in the other.
static func _is_same_place(folder: String, keep: String) -> bool:
	var title := "check_%d.%s" % [Time.get_ticks_usec(), PROBE]
	var file := FileAccess.open(folder.path_join(title), FileAccess.WRITE)
	if file == null:
		return true  # Cannot tell, so do not risk it.
	file.close()
	var same := FileAccess.file_exists(keep.path_join(title))
	DirAccess.remove_absolute(folder.path_join(title))
	return same
