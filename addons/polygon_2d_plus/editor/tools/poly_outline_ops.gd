@tool
extends RefCounted

# Stateless operations that mutate the active Polygon layer's outline:
# inserting a vertex on an outline segment, removing one. Both wrap the
# session in a single undo step and notify polygon_mutated on commit.
# Matches the static helper pattern used by geometry_ops / paint_tools.

const LAYER_KIND_POLYGON := 1
const VertexPairing := preload("res://addons/polygon_2d_plus/editor/vertex_pairing.gd")


# Insert a new vertex on the active Polygon layer's outline at world position
# `world_pos`. The new vertex is spliced between `outline_idx_a` and the
# next position in the outline list (outline positions, not global vertex
# indices). One undo step. Returns the new vertex's index in `polygon` on
# success, or -1 on failure (no active Polygon layer, or the outline
# position is out of range). Callers that want to chain into a drag-move
# use the returned index as the dragged vertex.
static func insert_vertex_on_poly_edge(session: RefCounted, world_pos: Vector2,
		outline_idx_a: int) -> int:
	if not session.has_target():
		return -1
	if session.active_layer_index < 0:
		return -1
	if session.active_layer_index >= session.layer_kind.size():
		return -1
	if session.layer_kind[session.active_layer_index] != LAYER_KIND_POLYGON:
		return -1
	var polys: Array = session.current_polygons()
	if session.active_layer_index >= polys.size():
		return -1
	var entry: Variant = polys[session.active_layer_index]
	if not (entry is PackedInt32Array):
		return -1
	var outline: PackedInt32Array = entry
	var sz: int = outline.size()
	if sz < 3 or outline_idx_a < 0 or outline_idx_a >= sz:
		return -1

	var old_polygon: PackedVector2Array = session.current_polygon()
	var old_polygons: Array = polys.duplicate(true)
	var old_colors: PackedColorArray = session.current_vertex_colors()
	var old_uv: PackedVector2Array = session.current_uv()
	var default_color: Color = session.current_default_color()

	var new_polygon: PackedVector2Array = old_polygon.duplicate()
	var new_vertex_idx: int = new_polygon.size()
	new_polygon.push_back(world_pos)

	var new_colors: PackedColorArray = old_colors.duplicate()
	while new_colors.size() < old_polygon.size():
		new_colors.push_back(default_color)
	new_colors.push_back(default_color)

	var new_uv: PackedVector2Array = old_uv.duplicate()
	if old_uv.size() > 0:
		while new_uv.size() < old_polygon.size():
			new_uv.push_back(Vector2.ZERO)
		new_uv.push_back(world_pos)

	var new_outline: PackedInt32Array = outline.duplicate()
	new_outline.insert(outline_idx_a + 1, new_vertex_idx)
	var new_polygons: Array = old_polygons.duplicate()
	new_polygons[session.active_layer_index] = new_outline

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Insert Vertex on Edge"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_polygon, old_polygon)
	session.stage_polygons_change(ur, new_polygons, old_polygons, session.layer_kind, session.layer_kind)
	if new_colors != old_colors:
		session.stage_vertex_colors_change(ur, new_colors, old_colors)
	if new_uv != old_uv:
		session.stage_uv_change(ur, new_uv, old_uv)
	ur.add_do_method(session, "notify_polygon_mutated")
	ur.add_undo_method(session, "notify_polygon_mutated")
	ur.commit_action()
	# Explicit follow-up with the action name so MERGE_ALL can fold a
	# mirror-normalize delta into the same undo entry when Mirror Mode is on.
	session.notify_polygon_mutated(action_name)
	# Mirror Mode's normalize reshuffles the vertex bag, so `new_vertex_idx`
	# (captured pre-normalize) may no longer point at the inserted vertex.
	# Re-locate it by world position on the active layer's outline so the
	# caller's chained drag-move picks the right vertex.
	var cur_polygon: PackedVector2Array = session.current_polygon()
	var cur_polys: Array = session.current_polygons()
	if session.active_layer_index >= 0 and session.active_layer_index < cur_polys.size():
		var cur_entry: Variant = cur_polys[session.active_layer_index]
		if cur_entry is PackedInt32Array:
			for vi in cur_entry as PackedInt32Array:
				if vi >= 0 and vi < cur_polygon.size() and cur_polygon[vi].is_equal_approx(world_pos):
					return vi
	return new_vertex_idx


# Remove `vertex_idx` from the active Polygon layer's outline. Drops the
# vertex from `polygon` only if no other entry references it (vertex-ownership
# invariant should always hold, but we check defensively). Refuses if the
# active Polygon layer would shrink below 3 vertices. One undo step.
static func remove_vertex_from_poly_layer(session: RefCounted, vertex_idx: int) -> bool:
	if not session.has_target():
		return false
	if session.active_layer_index < 0:
		return false
	if session.active_layer_index >= session.layer_kind.size():
		return false
	if session.layer_kind[session.active_layer_index] != LAYER_KIND_POLYGON:
		return false
	var polys: Array = session.current_polygons()
	if session.active_layer_index >= polys.size():
		return false
	var entry: Variant = polys[session.active_layer_index]
	if not (entry is PackedInt32Array):
		return false
	var outline: PackedInt32Array = entry
	var pos: int = outline.find(vertex_idx)
	if pos < 0:
		return false
	if outline.size() <= 3:
		return false  # would degenerate the Polygon layer

	var old_polygon: PackedVector2Array = session.current_polygon()
	var old_polygons: Array = polys.duplicate(true)
	var old_colors: PackedColorArray = session.current_vertex_colors()
	var old_uv: PackedVector2Array = session.current_uv()

	var new_outline: PackedInt32Array = outline.duplicate()
	new_outline.remove_at(pos)
	var new_polygons: Array = old_polygons.duplicate()
	new_polygons[session.active_layer_index] = new_outline

	var still_referenced: bool = false
	for i in new_polygons.size():
		var e: Variant = new_polygons[i]
		if e is PackedInt32Array and (e as PackedInt32Array).has(vertex_idx):
			still_referenced = true
			break

	var new_polygon: PackedVector2Array = old_polygon
	var new_colors: PackedColorArray = old_colors
	var new_uv: PackedVector2Array = old_uv
	if not still_referenced:
		new_polygon = old_polygon.duplicate()
		new_polygon.remove_at(vertex_idx)
		new_colors = old_colors.duplicate()
		if vertex_idx < new_colors.size():
			new_colors.remove_at(vertex_idx)
		new_uv = old_uv.duplicate()
		if vertex_idx < new_uv.size():
			new_uv.remove_at(vertex_idx)
		for i in new_polygons.size():
			var e2: Variant = new_polygons[i]
			if not (e2 is PackedInt32Array):
				continue
			var remapped := PackedInt32Array()
			for vi in e2 as PackedInt32Array:
				remapped.push_back(vi - 1 if vi > vertex_idx else vi)
			new_polygons[i] = remapped

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Remove Vertex"
	ur.create_action(action_name)
	session.stage_polygons_change(ur, new_polygons, old_polygons, session.layer_kind, session.layer_kind)
	if new_polygon != old_polygon:
		session.stage_polygon_change(ur, new_polygon, old_polygon)
		session.stage_vertex_colors_change(ur, new_colors, old_colors)
		if new_uv != old_uv:
			session.stage_uv_change(ur, new_uv, old_uv)
		# Remap vertex pairs to the new vertex indexing: drop pairs that
		# reference the removed vertex, decrement higher indices by 1.
		var old_pairs: PackedInt32Array = session.edited_resource.vertex_pairs
		var new_pairs: PackedInt32Array = VertexPairing.remap_after_vertex_removal(old_pairs, vertex_idx)
		if new_pairs != old_pairs:
			ur.add_do_property(session.edited_resource, "vertex_pairs", new_pairs)
			ur.add_undo_property(session.edited_resource, "vertex_pairs", old_pairs)
			ur.add_do_method(session, "_apply_paired_state", new_pairs)
			ur.add_undo_method(session, "_apply_paired_state", old_pairs)
	ur.add_do_method(session, "notify_polygon_mutated")
	ur.add_undo_method(session, "notify_polygon_mutated")
	ur.commit_action()
	# Explicit follow-up with the action name so MERGE_ALL can fold a
	# mirror-normalize delta into the same undo entry when Mirror Mode is on.
	session.notify_polygon_mutated(action_name)
	return true
