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


func hit_test_vertex(screen_pos: Vector2) -> int:
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	var best := -1
	var best_dist := VERTEX_HIT_RADIUS_PX
	for i in pts.size():
		# Mirror Mode: only the left half + on-axis verts are clickable.
		if mirror_on and MirrorNormalize.side_of(pts[i].x, axis_x) > 0:
			continue
		var v_screen := _view.world_to_screen(pts[i])
		var d := screen_pos.distance_to(v_screen)
		if d < best_dist:
			best_dist = d
			best = i
	return best


func hit_test_edge(screen_pos: Vector2) -> int:
	# Hit-testing is independent of the global show-edges toggle: edge mode
	# users are actively reaching for edges, so they remain clickable even
	# when the visual lines are hidden.
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	var best := -1
	var best_dist := EDGE_HIT_RADIUS_PX
	var ec: int = _session.edge_count()
	for e in ec:
		var ep: Vector2i = _session.edge_endpoints(e)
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


func hit_test_face(screen_pos: Vector2) -> int:
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	var fc: int = _session.face_count()
	for f in fc:
		var fi: Vector3i = _session.face_indices(f)
		# Mirror Mode: skip faces whose three corners are all on the right.
		if mirror_on and _is_pure_right_triangle(pts[fi.x], pts[fi.y], pts[fi.z], axis_x):
			continue
		var a := _view.world_to_screen(pts[fi.x])
		var b := _view.world_to_screen(pts[fi.y])
		var c := _view.world_to_screen(pts[fi.z])
		if Geometry2D.is_point_in_polygon(screen_pos, PackedVector2Array([a, b, c])):
			return f
	return -1


static func _is_pure_right_segment(a: Vector2, b: Vector2, axis_x: float) -> bool:
	return MirrorNormalize.side_of(a.x, axis_x) > 0 and MirrorNormalize.side_of(b.x, axis_x) > 0


static func _is_pure_right_triangle(a: Vector2, b: Vector2, c: Vector2, axis_x: float) -> bool:
	return MirrorNormalize.side_of(a.x, axis_x) > 0 \
			and MirrorNormalize.side_of(b.x, axis_x) > 0 \
			and MirrorNormalize.side_of(c.x, axis_x) > 0


func hit_test_for_mode(screen_pos: Vector2) -> int:
	if screen_pos.distance_squared_to(_cache_pos) < 1.0:
		return _cache_result
	_cache_pos = screen_pos
	match _session.edit_mode:
		MODE_EDGE:
			_cache_result = hit_test_edge(screen_pos)
		MODE_FACE:
			_cache_result = hit_test_face(screen_pos)
		_:
			_cache_result = hit_test_vertex(screen_pos)
	return _cache_result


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
