@tool
extends RefCounted

# Plugin-folder view config — canvas appearance knobs that should travel with
# the addon rather than living in per-user EditorSettings. Currently holds the
# Polygon-layer outline width. Stored as JSON at CONFIG_PATH; a default file is
# written on first read so it can be hand-edited in the addon folder. Mirrors
# the static read/write pattern in palette_storage.gd.

const CONFIG_PATH := "res://addons/polygon_2d_plus/view_config.json"
const DEFAULT_OUTLINE_WIDTH := 3.0

static var _cache: Dictionary = {}
static var _loaded := false


static func outline_width() -> float:
	_load()
	return float(_cache.get("outline_width", DEFAULT_OUTLINE_WIDTH))


# Force a re-read — call after the file is edited on disk.
static func reload() -> void:
	_loaded = false
	_load()


static func _load() -> void:
	if _loaded:
		return
	_loaded = true
	if not FileAccess.file_exists(CONFIG_PATH):
		_cache = {"outline_width": DEFAULT_OUTLINE_WIDTH}
		_write(_cache)
		return
	var f := FileAccess.open(CONFIG_PATH, FileAccess.READ)
	if f == null:
		_cache = {"outline_width": DEFAULT_OUTLINE_WIDTH}
		return
	var text := f.get_as_text()
	f.close()
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		_cache = {"outline_width": DEFAULT_OUTLINE_WIDTH}
		return
	_cache = json.data


static func _write(data: Dictionary) -> void:
	var f := FileAccess.open(CONFIG_PATH, FileAccess.WRITE)
	if f == null:
		return
	f.store_string(JSON.stringify(data, "  "))
	f.close()
