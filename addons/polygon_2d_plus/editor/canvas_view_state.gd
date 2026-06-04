@tool
extends RefCounted

# Pan/zoom + transform math for the canvas Control. Holds the current view
# offset/zoom plus a per-target (resource-path keyed) in-memory cache so
# the editor restores the previous view when the user switches between
# PolyPlusArt resources. Pure math + state — has no awareness of drawing,
# input, or session contents.

const ZOOM_MIN := 0.1
const ZOOM_MAX := 64.0

var offset: Vector2 = Vector2.ZERO
var zoom: float = 4.0
var initialized: bool = false

# resource-path (or "(unsaved-resource:<iid>)") → {offset, zoom}.
# Memory-only — resets when the plugin reloads (view state is too volatile
# to be worth persisting to EditorSettings).
var _cache: Dictionary = {}


func world_to_screen(p: Vector2) -> Vector2:
	return (p - offset) * zoom


func screen_to_world(p: Vector2) -> Vector2:
	return p / zoom + offset


func recenter(canvas_size: Vector2, frame_size: float) -> void:
	if canvas_size.x <= 0 or canvas_size.y <= 0:
		return
	var center := Vector2(frame_size, frame_size) * 0.5
	offset = center - (canvas_size / zoom) * 0.5
	initialized = true


func zoom_to_fit(canvas_size: Vector2, pts: PackedVector2Array) -> bool:
	# Returns true if a fit was applied; false if the caller should fall back
	# to recenter() (degenerate bbox / fewer than 2 points / zero-size canvas).
	if pts.size() < 2 or canvas_size.x <= 0 or canvas_size.y <= 0:
		return false
	var bbox := Rect2(pts[0], Vector2.ZERO)
	for p in pts:
		bbox = bbox.expand(p)
	if bbox.size.x <= 0.0 or bbox.size.y <= 0.0:
		return false
	var margin: float = 0.85  # leave ~15% padding around the bbox
	var zoom_x: float = (canvas_size.x / bbox.size.x) * margin
	var zoom_y: float = (canvas_size.y / bbox.size.y) * margin
	zoom = clamp(min(zoom_x, zoom_y), ZOOM_MIN, ZOOM_MAX)
	var center := bbox.position + bbox.size * 0.5
	offset = center - (canvas_size / zoom) * 0.5
	initialized = true
	return true


func zoom_to_frame(canvas_size: Vector2, frame_size: float) -> void:
	if canvas_size.x <= 0.0 or canvas_size.y <= 0.0 or frame_size <= 0.0:
		return
	var margin: float = 0.85
	zoom = clamp(min(canvas_size.x, canvas_size.y) / frame_size * margin, ZOOM_MIN, ZOOM_MAX)
	var center := Vector2(frame_size, frame_size) * 0.5
	offset = center - (canvas_size / zoom) * 0.5
	initialized = true


func zoom_at(screen_pos: Vector2, factor: float) -> void:
	var world_before := screen_to_world(screen_pos)
	zoom = clamp(zoom * factor, ZOOM_MIN, ZOOM_MAX)
	var world_after := screen_to_world(screen_pos)
	offset += world_before - world_after


# Replaces the pan-during-drag pattern (caller captures `offset` at press
# time, then calls pan_from on motion). Both arguments are screen-space.
func pan_from(start_offset: Vector2, delta_screen: Vector2) -> void:
	offset = start_offset - delta_screen / zoom


# Cache I/O. `key` is opaque to this object — the canvas computes one
# from the session's edited resource.

func save(key: String) -> void:
	if key == "":
		return
	_cache[key] = {"offset": offset, "zoom": zoom}


func restore(key: String) -> bool:
	if key == "" or not _cache.has(key):
		return false
	var saved: Dictionary = _cache[key]
	offset = saved.get("offset", Vector2.ZERO)
	zoom = saved.get("zoom", zoom)
	initialized = true
	return true
