@tool
extends RefCounted

# Static helpers + commit logic for the three preview tools (T / Y / X).
# Mirrors polygon_2d_plus_editor_plugin.cpp `_preview_tri_*`, `_preview_tri_e_*`,
# and `_preview_cut_*` families.
#
# State lives in EditSession (preview_mode, preview_size, preview_cut_t).
# Per-frame transient state (cursor world position, currently-targeted edge/face)
# lives in canvas_view.gd — those drive the ghost draw.
#
# All three commit operations require a Triangle Bag node (vertex-bag mode):
# they append vertices to `polygon`, triangle indices to `polygons`, and
# matching defaults to `vertex_colors` / `uv`.

const SQRT_3 := 1.7320508075688772
const STITCH_MAX_DIST_WORLD := 200.0


# ---- T : new equilateral triangle ---------------------------------------

static func tri_vertices(center: Vector2, size: float) -> PackedVector2Array:
	# Equilateral triangle inscribed in circle of radius `size`, apex up.
	return PackedVector2Array([
		center + Vector2(0.0, -size),
		center + Vector2(-size * SQRT_3 * 0.5, size * 0.5),
		center + Vector2(size * SQRT_3 * 0.5, size * 0.5),
	])


static func commit_new_triangle(session, world_center: Vector2, size: float) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	var pts: PackedVector2Array = session.current_polygon()
	var colors: PackedColorArray = session.current_vertex_colors()
	var uvs: PackedVector2Array = session.current_uv()
	var old_polys: Array = session.current_polygons()
	var polys: Array = old_polys.duplicate()
	var n := pts.size()
	var tri := tri_vertices(world_center, size)

	var new_pts := pts.duplicate()
	for v in tri:
		new_pts.push_back(v)
	var new_colors := _extend_colors(colors, new_pts.size())
	var new_uvs := _extend_uvs(uvs, new_pts.size())
	polys.append(PackedInt32Array([n, n + 1, n + 2]))

	_commit_triangle_mutation(session, "PolyPlus: New Triangle",
		pts, new_pts, colors, new_colors, uvs, new_uvs, old_polys, polys)
	return true


# ---- Tri Poly : new Polygon layer pre-seeded as a triangle --------------

static func commit_new_poly_triangle(session, world_center: Vector2, size: float) -> bool:
	if not session.has_target():
		return false
	session.add_polygon_layer(world_center, size)
	return true


# ---- Y : stitch new vertex into existing edge ---------------------------

static func find_nearest_edge_world(session, world_pos: Vector2, max_world_dist: float) -> int:
	if not session.has_target():
		return -1
	var pts: PackedVector2Array = session.current_polygon()
	var ec: int = session.edge_count()
	var best := -1
	var best_dist := max_world_dist
	for e in ec:
		var ep: Vector2i = session.edge_endpoints(e)
		var d := _point_to_segment_distance(world_pos, pts[ep.x], pts[ep.y])
		if d < best_dist:
			best_dist = d
			best = e
	return best


static func stitch_ghost(session, edge_idx: int, new_vert_pos: Vector2) -> PackedVector2Array:
	# Returns the three ghost vertices: edge_a, edge_b, new_vert.
	if edge_idx < 0 or edge_idx >= session.edge_count():
		return PackedVector2Array()
	if not session.has_target():
		return PackedVector2Array()
	var ep: Vector2i = session.edge_endpoints(edge_idx)
	var pts: PackedVector2Array = session.current_polygon()
	return PackedVector2Array([pts[ep.x], pts[ep.y], new_vert_pos])


static func commit_stitch(session, edge_idx: int, world_pos: Vector2) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	if edge_idx < 0 or edge_idx >= session.edge_count():
		return false
	var ep: Vector2i = session.edge_endpoints(edge_idx)
	var pts: PackedVector2Array = session.current_polygon()
	var colors: PackedColorArray = session.current_vertex_colors()
	var uvs: PackedVector2Array = session.current_uv()
	var old_polys: Array = session.current_polygons()
	var polys: Array = old_polys.duplicate()
	var n := pts.size()

	var new_pts := pts.duplicate()
	new_pts.push_back(world_pos)
	var new_colors := _extend_colors(colors, new_pts.size())
	var new_uvs := _extend_uvs(uvs, new_pts.size())
	polys.append(PackedInt32Array([ep.x, ep.y, n]))

	_commit_triangle_mutation(session, "PolyPlus: Stitch Triangle",
		pts, new_pts, colors, new_colors, uvs, new_uvs, old_polys, polys)
	return true


# ---- X : cut triangle from apex through edge interpolation --------------

# Returns {face: int, edge_k: int (0..2), t: float, dist: float}, or {} if invalid.
# face is the triangle under cursor; edge_k is which of its three edges is closest;
# t is the projection parameter (clamped [0.05, 0.95]) of cursor onto that edge.
static func cut_target_world(session, face_idx: int, world_pos: Vector2) -> Dictionary:
	if not session.has_target() or face_idx < 0 or face_idx >= session.face_count():
		return {}
	var fi: Vector3i = session.face_indices(face_idx)
	var pts: PackedVector2Array = session.current_polygon()
	var verts := [pts[fi.x], pts[fi.y], pts[fi.z]]
	var best_edge := 0
	var best_t := 0.5
	var best_dist := INF
	for k in 3:
		var a: Vector2 = verts[k]
		var b: Vector2 = verts[(k + 1) % 3]
		var seg := b - a
		var len_sq := seg.length_squared()
		if len_sq <= 0.0001:
			continue
		var t: float = clamp((world_pos - a).dot(seg) / len_sq, 0.05, 0.95)
		var proj := a + seg * t
		var d: float = world_pos.distance_to(proj)
		if d < best_dist:
			best_dist = d
			best_edge = k
			best_t = t
	return {"face": face_idx, "edge_k": best_edge, "t": best_t, "dist": best_dist}


# Returns the cut line as two world-space points (apex, cut_point), or empty.
static func cut_ghost_line(session, face_idx: int, edge_k: int, t: float) -> PackedVector2Array:
	if not session.has_target() or face_idx < 0 or face_idx >= session.face_count():
		return PackedVector2Array()
	var fi: Vector3i = session.face_indices(face_idx)
	var pts: PackedVector2Array = session.current_polygon()
	var v_a: int = _vec3i_index(fi, edge_k)
	var v_b: int = _vec3i_index(fi, (edge_k + 1) % 3)
	var v_apex: int = _vec3i_index(fi, (edge_k + 2) % 3)
	var cut_pos: Vector2 = pts[v_a].lerp(pts[v_b], t)
	return PackedVector2Array([pts[v_apex], cut_pos])


static func commit_cut(session, face_idx: int, edge_k: int, t: float) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	if face_idx < 0 or face_idx >= session.face_count():
		return false
	var polys_old: Array = session.current_polygons()
	if face_idx >= polys_old.size():
		return false
	var orig_poly = polys_old[face_idx]
	if not (orig_poly is PackedInt32Array) or orig_poly.size() != 3:
		return false

	var v_a: int = orig_poly[edge_k]
	var v_b: int = orig_poly[(edge_k + 1) % 3]
	var v_apex: int = orig_poly[(edge_k + 2) % 3]
	var pts: PackedVector2Array = session.current_polygon()
	var colors: PackedColorArray = session.current_vertex_colors()
	var uvs: PackedVector2Array = session.current_uv()
	var cut_pos: Vector2 = pts[v_a].lerp(pts[v_b], t)
	var n := pts.size()

	var new_pts := pts.duplicate()
	new_pts.push_back(cut_pos)
	var new_colors := _extend_colors(colors, new_pts.size())
	var new_uvs := _extend_uvs(uvs, new_pts.size())

	var new_polys: Array = polys_old.duplicate()
	# Replace original triangle with two halves split by (apex → cut_pos).
	new_polys[face_idx] = PackedInt32Array([v_a, n, v_apex])
	new_polys.append(PackedInt32Array([n, v_b, v_apex]))

	_commit_triangle_mutation(session, "PolyPlus: Cut Triangle",
		pts, new_pts, colors, new_colors, uvs, new_uvs, polys_old, new_polys)
	return true


# ---- Helpers ------------------------------------------------------------

static func _commit_triangle_mutation(
	session, action_name: String,
	old_pts: PackedVector2Array, new_pts: PackedVector2Array,
	old_colors: PackedColorArray, new_colors: PackedColorArray,
	old_uvs: PackedVector2Array, new_uvs: PackedVector2Array,
	old_polys: Array, new_polys: Array
) -> void:
	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, old_pts)
	session.stage_vertex_colors_change(ur, new_colors, old_colors)
	if old_uvs.size() > 0:
		session.stage_uv_change(ur, new_uvs, old_uvs)
	# Preview tools always append Tri triangles; extend layer_kind to match.
	var new_kind: PackedByteArray = session.layer_kind.duplicate()
	while new_kind.size() < new_polys.size():
		new_kind.append(session.LAYER_KIND_BLENDER)
	session.stage_polygons_change(ur, new_polys, old_polys, new_kind, session.layer_kind)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)


static func _extend_colors(colors: PackedColorArray, target_size: int) -> PackedColorArray:
	var out := colors.duplicate()
	while out.size() < target_size:
		out.push_back(Color(1.0, 1.0, 1.0, 1.0))
	return out


static func _extend_uvs(uvs: PackedVector2Array, target_size: int) -> PackedVector2Array:
	var out := uvs.duplicate()
	if uvs.size() == 0:
		return out  # leave empty; Polygon2D treats empty as "no UVs"
	while out.size() < target_size:
		out.push_back(Vector2.ZERO)
	return out


static func _point_to_segment_distance(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var len_sq := ab.length_squared()
	if len_sq <= 0.0001:
		return p.distance_to(a)
	var t: float = clamp((p - a).dot(ab) / len_sq, 0.0, 1.0)
	return p.distance_to(a + ab * t)


static func _vec3i_index(v: Vector3i, k: int) -> int:
	match k:
		0: return v.x
		1: return v.y
		2: return v.z
	return v.x
