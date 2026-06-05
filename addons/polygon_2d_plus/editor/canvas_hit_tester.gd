@tool
extends RefCounted

# Screen-space hit testing against the session's polygon, in the active edit
# mode. Pure read — never mutates the session. Holds a 1-frame cache keyed
# on cursor position so a per-frame `hit_test_for_mode()` call is free as
# long as the cursor barely moved; callers must invalidate() on mode / node
# / polygon changes so the cached hit can't outlive its provenance.

const CanvasViewState := preload("res://addons/polygon_2d_plus/editor/canvas_view_state.gd")
const MirrorNormalize := preload("res://addons/polygon_2d_plus/editor/mirror_normalize.gd")

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2
const MODE_LAYER := 3

const VERTEX_HIT_RADIUS_PX := 10.0
const EDGE_HIT_RADIUS_PX := 8.0

var _session: RefCounted = null
var _view: CanvasViewState = null

var _cache_pos: Vector2 = Vector2(INF, INF)
var _cache_result: int = -1


func bind(session: RefCounted, view: CanvasViewState) -> void:
	_session = session
	_view = view
	invalidate()


# `active_only` restricts the search to elements of the active layer. Selection
# and hover pass true so a pick never lands on another layer's element that
# merely happens to sit under the cursor (e.g. the body face beneath the eye).
func hit_test_vertex(screen_pos: Vector2, active_only: bool = false) -> int:
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	var active: PackedInt32Array = _session.current_layer_verts() if active_only else PackedInt32Array()
	var best := -1
	var best_dist := VERTEX_HIT_RADIUS_PX
	for i in pts.size():
		if active_only and not _sorted_has(active, i):
			continue
		# Mirror Mode: only the left half + on-axis verts are clickable.
		if mirror_on and MirrorNormalize.side_of(pts[i].x, axis_x) > 0:
			continue
		var v_screen := _view.world_to_screen(pts[i])
		var d := screen_pos.distance_to(v_screen)
		if d < best_dist:
			best_dist = d
			best = i
	return best


func hit_test_edge(screen_pos: Vector2, active_only: bool = false) -> int:
	# Hit-testing is independent of the global show-edges toggle: edge mode
	# users are actively reaching for edges, so they remain clickable even
	# when the visual lines are hidden.
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	var active: PackedInt32Array = _session.current_layer_verts() if active_only else PackedInt32Array()
	var best := -1
	var best_dist := EDGE_HIT_RADIUS_PX
	var ec: int = _session.edge_count()
	for e in ec:
		var ep: Vector2i = _session.edge_endpoints(e)
		# Active-layer pick: both endpoints must belong to the active layer.
		if active_only and not (_sorted_has(active, ep.x) and _sorted_has(active, ep.y)):
			continue
		# Mirror Mode: skip edges whose both endpoints sit on the right half.
		if mirror_on and _is_pure_right_segment(pts[ep.x], pts[ep.y], axis_x):
			continue
		var a := _view.world_to_screen(pts[ep.x])
		var b := _view.world_to_screen(pts[ep.y])
		var d := _point_to_segment_distance(screen_pos, a, b)
		if d < best_dist:
			best_dist = d
			best = e
	return best


func hit_test_face(screen_pos: Vector2, active_only: bool = false) -> int:
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	var active: PackedInt32Array = _session.current_layer_verts() if active_only else PackedInt32Array()
	var fc: int = _session.face_count()
	for f in fc:
		var fi: Vector3i = _session.face_indices(f)
		# Active-layer pick: all three corners must belong to the active layer,
		# so a non-active face stacked above an active one is skipped instead of
		# stealing the hit.
		if active_only and not (_sorted_has(active, fi.x) and _sorted_has(active, fi.y) and _sorted_has(active, fi.z)):
			continue
		# Mirror Mode: skip faces whose three corners are all on the right.
		if mirror_on and _is_pure_right_triangle(pts[fi.x], pts[fi.y], pts[fi.z], axis_x):
			continue
		var a := _view.world_to_screen(pts[fi.x])
		var b := _view.world_to_screen(pts[fi.y])
		var c := _view.world_to_screen(pts[fi.z])
		if Geometry2D.is_point_in_polygon(screen_pos, PackedVector2Array([a, b, c])):
			return f
	return -1


# Membership test for a sorted PackedInt32Array (current_layer_verts is sorted).
static func _sorted_has(sorted: PackedInt32Array, v: int) -> bool:
	if v < 0:
		return false
	var p: int = sorted.bsearch(v)
	return p < sorted.size() and sorted[p] == v


static func _is_pure_right_segment(a: Vector2, b: Vector2, axis_x: float) -> bool:
	return MirrorNormalize.side_of(a.x, axis_x) > 0 and MirrorNormalize.side_of(b.x, axis_x) > 0


static func _is_pure_right_triangle(a: Vector2, b: Vector2, c: Vector2, axis_x: float) -> bool:
	return MirrorNormalize.side_of(a.x, axis_x) > 0 \
			and MirrorNormalize.side_of(b.x, axis_x) > 0 \
			and MirrorNormalize.side_of(c.x, axis_x) > 0


func hit_test_for_mode(screen_pos: Vector2, active_only: bool = false) -> int:
	# The 1-frame cache only serves the unrestricted (any-layer) query so an
	# active-only pick can't poison it (or read a stale any-layer result).
	if not active_only and screen_pos.distance_squared_to(_cache_pos) < 1.0:
		return _cache_result
	var result: int
	match _session.edit_mode:
		MODE_EDGE:
			result = hit_test_edge(screen_pos, active_only)
		MODE_FACE:
			result = hit_test_face(screen_pos, active_only)
		_:
			result = hit_test_vertex(screen_pos, active_only)
	if not active_only:
		_cache_pos = screen_pos
		_cache_result = result
	return result


func invalidate() -> void:
	_cache_pos = Vector2(INF, INF)
	_cache_result = -1


static func _point_to_segment_distance(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var ab_len_sq := ab.length_squared()
	if ab_len_sq <= 0.0001:
		return p.distance_to(a)
	var t: float = clamp((p - a).dot(ab) / ab_len_sq, 0.0, 1.0)
	return p.distance_to(a + ab * t)
