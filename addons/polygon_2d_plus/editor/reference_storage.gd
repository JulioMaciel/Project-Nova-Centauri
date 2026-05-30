@tool
extends RefCounted

# Per-resource reference image persistence. The reference is a canvas-only
# tracing aid (see reference_image.gd) that should travel with the user across
# editor sessions but never touch the PolyPlusArt .tres. Stored as a single
# JSON map keyed by resource path:
#   { "<resource_path>": { png_path, rect:[x,y,w,h], opacity, visible }, ... }
# Mirrors the static read/write pattern in view_config_storage.gd /
# palette_storage.gd. Lives in user:// since it's per-user workflow state.

const STORE_PATH := "user://polygon_2d_plus_references.json"


static func load_for(key: String) -> Dictionary:
	if key == "":
		return {}
	var all := _read_all()
	var entry: Variant = all.get(key, {})
	return entry if entry is Dictionary else {}


static func save_for(key: String, data: Dictionary) -> void:
	if key == "":
		return
	var all := _read_all()
	all[key] = data
	_write_all(all)


static func clear_for(key: String) -> void:
	if key == "":
		return
	var all := _read_all()
	if all.has(key):
		all.erase(key)
		_write_all(all)


static func _read_all() -> Dictionary:
	if not FileAccess.file_exists(STORE_PATH):
		return {}
	var f := FileAccess.open(STORE_PATH, FileAccess.READ)
	if f == null:
		return {}
	var text := f.get_as_text()
	f.close()
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		return {}
	return json.data


static func _write_all(data: Dictionary) -> void:
	var f := FileAccess.open(STORE_PATH, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify(data, "  "))
	f.close()
