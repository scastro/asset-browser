extends RefCounted
## Which file types the app knows, and what it can do with them.

const MODELS: Array[String] = ["glb", "gltf", "fbx", "obj"]
const IMAGES: Array[String] = ["png", "jpg", "jpeg", "webp", "svg", "tga", "bmp"]
const ARCHIVES: Array[String] = ["rar", "7z", "unitypackage"]
## Listed in the catalog as "not supported" so nothing disappears silently.
const NOT_YET: Array[String] = ["dae", "gif", "psd", "blend", "max", "ai", "eps", "rar", "7z", "unitypackage"]

enum Kind { MODEL, IMAGE, SEQUENCE, UNSUPPORTED }


static func is_known(ext: String) -> bool:
	return ext in MODELS or ext in IMAGES or ext in NOT_YET


static func reason(ext: String) -> String:
	if ext in ARCHIVES:
		return "%s archives are not supported yet, so the contents are not listed" % ext.to_upper()
	return "%s files are not supported yet" % ext.to_upper()
