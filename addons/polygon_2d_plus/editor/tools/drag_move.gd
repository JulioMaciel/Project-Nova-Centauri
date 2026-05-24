@tool
extends RefCounted

# Drag-move state. Mirrors polygon_2d_plus_editor_plugin.cpp
# `_begin_drag_move` / `_apply_drag_move` / `_commit_drag_move`.

const THRESHOLD := 3.0

var active: bool = false
var press_screen: Vector2 = Vector2.ZERO
var current_screen: Vector2 = Vector2.ZERO
var original_pts: PackedVector2Array = PackedVector2Array()


func begin(pts: PackedVector2Array, screen_pos: Vector2) -> void:
	active = true
	press_screen = screen_pos
	current_screen = screen_pos
	original_pts = pts.duplicate()


func update(screen_pos: Vector2) -> void:
	current_screen = screen_pos


func end() -> void:
	active = false
	original_pts = PackedVector2Array()


func has_moved() -> bool:
	return press_screen.distance_to(current_screen) >= THRESHOLD


# Caps `delta` so that every moving vertex (and, when mirror is on, its
# mirrored counterpart) stays inside the [0, frame] x [0, frame] square.
# The clamp is uniform across the group — the whole drag stops at the
# boundary instead of distorting the shape when only one vertex would
# escape. `counterparts` is expected to be empty when mirror is off
# (matches EditSession.mirror_counterparts), so the mirror branch is a
# no-op in that case.
static func clamp_delta_to_frame(
		delta: Vector2,
		indices: PackedInt32Array,
		original_pts: PackedVector2Array,
		counterparts: Dictionary,
		mirror_on: bool,
		axis_x: float,
		frame: float) -> Vector2:
	var min_dx: float = -INF
	var max_dx: float = INF
	var min_dy: float = -INF
	var max_dy: float = INF
	var n: int = original_pts.size()
	for i in indices:
		if i < 0 or i >= n:
			continue
		var p: Vector2 = original_pts[i]
		if -p.x > min_dx: min_dx = -p.x
		if frame - p.x < max_dx: max_dx = frame - p.x
		if -p.y > min_dy: min_dy = -p.y
		if frame - p.y < max_dy: max_dy = frame - p.y
		if mirror_on:
			var m: int = int(counterparts.get(i, -1))
			if m >= 0 and m != i:
				# Mirror writes counterpart = (2*axis - (p.x + dx), p.y + dy),
				# so dx is constrained against the reflected primary, not orig[m].
				var lo_x: float = 2.0 * axis_x - p.x - frame
				var hi_x: float = 2.0 * axis_x - p.x
				if lo_x > min_dx: min_dx = lo_x
				if hi_x < max_dx: max_dx = hi_x
				# dy constraint matches the primary (mirror flips x only).
	if min_dx > max_dx or min_dy > max_dy:
		# No legal delta (group already straddles the bounds). Pin in place.
		return Vector2.ZERO
	return Vector2(clamp(delta.x, min_dx, max_dx), clamp(delta.y, min_dy, max_dy))
