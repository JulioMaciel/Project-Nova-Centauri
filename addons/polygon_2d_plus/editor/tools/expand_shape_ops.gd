@tool
extends RefCounted

# Insert a new vertex on a boundary edge of the active blender group, splitting
# the owning triangle into two. The caller is expected to chain a drag-move on
# the returned vertex index so the user can immediately reposition it to expand
# (or contract) the shape.
#
# Mirrors the insert-vertex-on-edge pattern from the removed poly_outline_ops.gd,
# adapted for blender triangle bag geometry.

const VertexPairing := preload("res://addons/polygon_2d_plus/editor/vertex_pairing.gd")


## Insert a new vertex at `world_pos` on the boundary edge `(vi_a, vi_b)`.
## The edge must be owned by exactly one non-mirror triangle in the active group.
## Returns the new vertex's global index in session.current_polygon(), or -1 on failure.
static func insert_on_boundary_edge(session: RefCounted,
		boundary_edge_vi_a: int, boundary_edge_vi_b: int,
		world_pos: Vector2) -> int:
	if not session.has_target():
		return -1
	var group: int = session.active_blender_group()
	var owner_idx: int = _find_owning_tri(session, boundary_edge_vi_a, boundary_edge_vi_b, group)
	if owner_idx < 0:
		return -1

	var polys: Array = session.current_polygons()
	var owner_tri: PackedInt32Array = polys[owner_idx]
	if owner_tri.size() != 3:
		return -1

	# Identify the third vertex (not vi_a or vi_b).
	var vi_c: int = -1
	for vi: int in owner_tri:
		if vi != boundary_edge_vi_a and vi != boundary_edge_vi_b:
			vi_c = vi
			break
	if vi_c < 0:
		return -1

	var old_polygon: PackedVector2Array = session.current_polygon()
	var old_polygons: Array = polys.duplicate(true)
	var old_colors: PackedColorArray = session.current_vertex_colors()
	var old_uv: PackedVector2Array = session.current_uv()
	var default_color: Color = session.current_default_color()

	# Append the new vertex.
	var new_polygon: PackedVector2Array = old_polygon.duplicate()
	var new_vi: int = new_polygon.size()
	new_polygon.push_back(world_pos)

	# Inherit color from the boundary edge's average (or default if missing).
	var new_colors: PackedColorArray = old_colors.duplicate()
	var ca: Color = old_colors[boundary_edge_vi_a] if boundary_edge_vi_a < old_colors.size() else default_color
	var cb: Color = old_colors[boundary_edge_vi_b] if boundary_edge_vi_b < old_colors.size() else default_color
	new_colors.push_back(ca.lerp(cb, 0.5))

	var new_uv: PackedVector2Array = old_uv.duplicate()
	if old_uv.size() > 0:
		var ua: Vector2 = old_uv[boundary_edge_vi_a] if boundary_edge_vi_a < old_uv.size() else Vector2.ZERO
		var ub: Vector2 = old_uv[boundary_edge_vi_b] if boundary_edge_vi_b < old_uv.size() else Vector2.ZERO
		new_uv.push_back((ua + ub) * 0.5)

	# Split the owning triangle: (vi_a, vi_b, vi_c) → (vi_a, new_vi, vi_c) + (new_vi, vi_b, vi_c).
	var pair_tris: Array[PackedInt32Array] = _split_triangle(
		boundary_edge_vi_a, boundary_edge_vi_b, vi_c, new_vi)

	# Build new polygons: replace the owner, keep everything else.
	var new_polygons: Array = old_polygons.duplicate()
	new_polygons[owner_idx] = pair_tris[0]
	new_polygons.append(pair_tris[1])

	# Build kind/group arrays matching new_polygons size.
	var new_kind: PackedByteArray = session.layer_kind.duplicate()
	new_kind.push_back(session.LAYER_KIND_BLENDER)
	var new_groups := PackedInt32Array()
	for i: int in old_polygons.size():
		new_groups.push_back(session.group_of_entry(i))
	new_groups.push_back(group)

	var ur: EditorUndoRedoManager = session.undo_redo
	const ACTION := "PolyPlus: Expand Shape"
	ur.create_action(ACTION)
	session.stage_polygon_change(ur, new_polygon, old_polygon)
	session.stage_vertex_colors_change(ur, new_colors, old_colors)
	if old_uv.size() > 0:
		session.stage_uv_change(ur, new_uv, old_uv)
	session.stage_polygons_change(ur, new_polygons, old_polygons, new_kind, session.layer_kind, false, new_groups)
	ur.commit_action()
	# Mirror-normalize follow-up (MERGE_ALL into the same undo step).
	session.notify_polygon_mutated(ACTION)

	# Re-locate new_vi by world position after possible normalize remap.
	var cur_polygon: PackedVector2Array = session.current_polygon()
	for vi: int in cur_polygon.size():
		if cur_polygon[vi].is_equal_approx(world_pos):
			return vi
	return new_vi


## Find the flat polygons entry index for the triangle in `group` that owns
## the boundary edge `(vi_a, vi_b)`. Returns -1 when not found.
static func _find_owning_tri(session: RefCounted, vi_a: int, vi_b: int, group: int) -> int:
	var polys: Array = session.current_polygons()
	for i: int in polys.size():
		if session.is_mirror_entry(i):
			continue
		if session.group_of_entry(i) != group:
			continue
		var entry: Variant = polys[i]
		if not (entry is PackedInt32Array) or (entry as PackedInt32Array).size() != 3:
			continue
		var t: PackedInt32Array = entry
		if t.has(vi_a) and t.has(vi_b):
			return i
	return -1


## Split triangle `(vi_a, vi_b, vi_c)` at `new_vi` inserted on edge `(vi_a, vi_b)`.
## Returns [tri_a, tri_b] preserving the original winding.
## Original winding (vi_a, vi_b, vi_c) → (vi_a, new_vi, vi_c) + (new_vi, vi_b, vi_c).
static func _split_triangle(vi_a: int, vi_b: int, vi_c: int,
		new_vi: int) -> Array[PackedInt32Array]:
	var a: PackedInt32Array = PackedInt32Array([vi_a, new_vi, vi_c])
	var b: PackedInt32Array = PackedInt32Array([new_vi, vi_b, vi_c])
	var out: Array[PackedInt32Array] = [a, b]
	return out
