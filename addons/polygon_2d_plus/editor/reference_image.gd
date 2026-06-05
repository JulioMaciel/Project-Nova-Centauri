@tool
extends RefCounted

# Reference image for the PolyPlus canvas — a tracing aid drawn behind the
# polygon, in world space, aligned to the frame. Canvas-only: never written
# into the PolyPlusArt resource.
#
# Saved to user://polygon_2d_plus_references/<artname>_reference.png so
# Godot's importer never sees the file (no X icon, no .import sidecar).
# One file per art resource; pasting again overwrites it.

const REFERENCE_DIR := "user://polygon_2d_plus_references"
const DEFAULT_OPACITY := 0.5
const MIN_SIZE := 1.0

var texture: Texture2D = null
var rect: Rect2 = Rect2()          # world-space placement
var opacity: float = DEFAULT_OPACITY
var visible: bool = true
var draw_in_front: bool = false
var png_path: String = ""


func has_image() -> bool:
	return texture != null


# Pull the clipboard image, save it as a PNG named after the art resource, build
# a texture, and place it fit to the frame. `art_name` is the art file's
# basename (no extension, no path); empty string means the resource isn't saved
# yet. Returns false when there is no usable clipboard image or the save fails.
func paste_from_clipboard(frame_size: int, art_name: String) -> bool:
	if not DisplayServer.clipboard_has_image():
		return false
	var img: Image = DisplayServer.clipboard_get_image()
	if img == null or img.is_empty():
		push_warning("[PolyPlus] clipboard image was empty.")
		return false
	var path := _save_png(img, art_name)
	if path == "":
		return false
	png_path = path
	texture = ImageTexture.create_from_image(img)
	opacity = DEFAULT_OPACITY
	visible = true
	fit_to_frame(frame_size)
	return true


# Place the reference centered in the frame box, preserving aspect (letterbox).
func fit_to_frame(frame_size: int) -> void:
	if texture == null:
		return
	var ts := texture.get_size()
	if ts.x <= 0.0 or ts.y <= 0.0:
		return
	var f := float(frame_size)
	var s: float = min(f / ts.x, f / ts.y)
	var w := ts.x * s
	var h := ts.y * s
	rect = Rect2((f - w) * 0.5, (f - h) * 0.5, w, h)


func set_size(new_size: Vector2) -> void:
	if new_size.x < MIN_SIZE or new_size.y < MIN_SIZE:
		return
	var center := rect.get_center()
	rect.size = new_size
	rect.position = center - rect.size * 0.5


func move(world_delta: Vector2) -> void:
	rect.position += world_delta


# Scale about a world-space pivot (the cursor), keeping that point fixed.
func scale(factor: float, pivot: Vector2) -> void:
	var new_size := rect.size * factor
	if new_size.x < MIN_SIZE or new_size.y < MIN_SIZE:
		return
	rect.position = pivot + (rect.position - pivot) * factor
	rect.size = new_size


func clear() -> void:
	texture = null
	png_path = ""
	rect = Rect2()


func to_dict() -> Dictionary:
	return {
		"png_path": png_path,
		"rect": [_sf(rect.position.x), _sf(rect.position.y), _sf(rect.size.x), _sf(rect.size.y)],
		"opacity": _sf(opacity),
		"visible": visible,
		"draw_in_front": draw_in_front,
	}


static func _sf(v: float) -> float:
	return v if is_finite(v) else 0.0


func apply_dict(d: Dictionary) -> void:
	png_path = String(d.get("png_path", ""))
	var r: Array = d.get("rect", [])
	if r.size() == 4:
		rect = Rect2(float(r[0]), float(r[1]), float(r[2]), float(r[3]))
	opacity = float(d.get("opacity", DEFAULT_OPACITY))
	visible = bool(d.get("visible", true))
	draw_in_front = bool(d.get("draw_in_front", false))
	_reload_texture()


func _reload_texture() -> void:
	texture = null
	if png_path == "" or not FileAccess.file_exists(png_path):
		return
	var img := Image.new()
	if img.load(png_path) != OK or img.is_empty():
		return
	texture = ImageTexture.create_from_image(img)


func _reference_path(art_name: String) -> String:
	var safe: String = art_name if art_name != "" else "unsaved"
	return "%s/%s_reference.png" % [REFERENCE_DIR, safe]


func _save_png(img: Image, art_name: String) -> String:
	if not DirAccess.dir_exists_absolute(REFERENCE_DIR):
		var dir_err := DirAccess.make_dir_recursive_absolute(REFERENCE_DIR)
		if dir_err != OK:
			push_error("[PolyPlus] could not create %s (%d)." % [REFERENCE_DIR, dir_err])
			return ""
	var path := _reference_path(art_name)
	var save_err := img.save_png(path)
	if save_err != OK:
		push_error("[PolyPlus] save_png failed (%d) for %s." % [save_err, path])
		return ""
	return path
