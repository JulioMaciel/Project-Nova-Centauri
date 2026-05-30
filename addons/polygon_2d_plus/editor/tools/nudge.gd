@tool
extends RefCounted

# Stateless nudge / alt-nudge / vertex-delete helpers. Mirror
# polygon_2d_plus_editor_plugin.cpp `_try_nudge`, `_try_alt_nudge`,
# and the delete-selected handler.

const ALT_STEPS: Array[float] = [0.41, 0.59, 0.0]
const MirrorNormalize := preload("res://addons/polygon_2d_plus/editor/mirror_normalize.gd")
const DragMove := preload("res://addons/polygon_2d_plus/editor/tools/drag_move.gd")
const VertexPairing := preload("res://addons/polygon_2d_plus/editor/vertex_pairing.gd")


static func apply_nudge(session, direction: Vector2) -> bool:
	return _apply_delta(session, direction * float(session.snap_step()), "PolyPlus: Nudge Vertices")


static func apply_alt_nudge(session, direction: Vector2, alt_index: int) -> bool:
	var s: float = ALT_STEPS[alt_index % ALT_STEPS.size()]
	if is_zero_approx(s):
		# Consume the keystroke without modifying anything (matches C++ sentinel).
		return true
	return _apply_delta(session, direction * s, "PolyPlus: Alt-Nudge Vertices")


static func delete_selected_vertices(session) -> bool:
	if not session.has_target():
		return false
	if session.edit_mode != session.MODE_VERTEX:
		# Edge/face delete handled in Slice 3.
		return false
	if session.selected_vertices.is_empty():
		return false
	var pts: PackedVector2Array = session.current_polygon()
	var colors: PackedColorArray = session.current_vertex_colors()
	var uvs: PackedVector2Array = session.current_uv()

	var keep_mask: Array[bool] = []
	keep_mask.resize(pts.size())
	# Locked vertices are skipped from the delete set even if selected.
	var protected: Dictionary = session.locked_verts
	for i in pts.size():
		keep_mask[i] = (not session.selected_vertices.has(i)) or protected.has(i)

	var new_pts := PackedVector2Array()
	var new_colors := PackedColorArray()
	var new_uvs := PackedVector2Array()
	var remap: PackedInt32Array = PackedInt32Array()
	remap.resize(pts.size())
	for i in pts.size():
		if keep_mask[i]:
			remap[i] = new_pts.size()
			new_pts.push_back(pts[i])
			if i < colors.size():
				new_colors.push_back(colors[i])
			if i < uvs.size():
				new_uvs.push_back(uvs[i])
		else:
			remap[i] = -1

	# Remap or drop any triangle that referenced a deleted vertex.
	var old_polys: Array = session.current_polygons()
	var new_polys: Array = []
	var old_kind: PackedByteArray = session.layer_kind
	var new_kind := PackedByteArray()
	var new_groups := PackedInt32Array()
	for entry_idx in old_polys.size():
		var poly: Variant = old_polys[entry_idx]
		if not (poly is PackedInt32Array):
			continue
		var still_valid := true
		var remapped := PackedInt32Array()
		for v in poly:
			if remap[v] == -1:
				still_valid = false
				break
			remapped.push_back(remap[v])
		if still_valid:
			new_polys.append(remapped)
			new_kind.append(old_kind[entry_idx] if entry_idx < old_kind.size() else session.LAYER_KIND_BLENDER)
			new_groups.append(session.group_of_entry(entry_idx))

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Delete Vertices"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, pts)
	session.stage_vertex_colors_change(ur, new_colors, colors)
	if uvs.size() > 0:
		session.stage_uv_change(ur, new_uvs, uvs)
	session.stage_polygons_change(ur, new_polys, old_polys, new_kind, old_kind, false, new_groups)
	# Remap vertex pairs through the deletion table: pairs touching a removed
	# vertex (remap entry -1) are dropped; survivors get new indices.
	var old_pairs: PackedInt32Array = session.edited_resource.vertex_pairs
	var new_pairs: PackedInt32Array = VertexPairing.remap_with_table(old_pairs, remap)
	if new_pairs != old_pairs:
		ur.add_do_property(session.edited_resource, "vertex_pairs", new_pairs)
		ur.add_undo_property(session.edited_resource, "vertex_pairs", old_pairs)
		ur.add_do_method(session, "_apply_paired_state", new_pairs)
		ur.add_undo_method(session, "_apply_paired_state", old_pairs)
	ur.commit_action()

	session.clear_selection()
	session.notify_polygon_mutated(action_name)
	return true


static func _snap(p: Vector2, step: float, absolute: bool) -> Vector2:
	if not absolute or step <= 0.0:
		return p
	return Vector2(round(p.x / step) * step, round(p.y / step) * step)


static func _apply_delta(session, delta: Vector2, action_name: String) -> bool:
	if not session.has_target():
		return false
	var indices: PackedInt32Array = session.filter_out_locked(session.implied_vertex_set())
	if indices.is_empty():
		return false
	var pts: PackedVector2Array = session.current_polygon()
	var new_pts: PackedVector2Array = pts.duplicate()

	var sorted: Array = []
	for i in indices:
		sorted.append(i)
	sorted.sort()
	var counterparts: Dictionary = session.mirror_counterparts(indices)
	var processed: Dictionary = {}
	var mirror_on: bool = session.mirror_enabled
	var axis_x: float = session.mirror_axis_x
	# Cap the nudge so no moving vertex (or its mirror image) leaves the
	# frame. A zero-clamp here means the nudge would push past a wall, so
	# nothing changes and we report no-op below via the `new_pts == pts` guard.
	delta = DragMove.clamp_delta_to_frame(
			delta, indices, pts, counterparts, mirror_on, axis_x,
			float(session.frame_size))
	var mirror_delta := Vector2(-delta.x, delta.y)
	var step: float = float(session.snap_step())
	var absolute_snap: bool = session.absolute_snap_enabled
	for i in sorted:
		if processed.has(i):
			continue
		var placed: Vector2 = _snap(pts[i] + delta, step, absolute_snap)
		# Mirror Mode: pin axis verts, block axis crossing.
		if mirror_on:
			placed = MirrorNormalize.clamp_to_authoritative_side(pts[i], placed, axis_x)
		new_pts[i] = placed
		processed[i] = true
		var m: int = int(counterparts.get(i, -1))
		if m >= 0 and m != i and not processed.has(m):
			if mirror_on:
				new_pts[m] = Vector2(2.0 * axis_x - placed.x, placed.y)
			else:
				new_pts[m] = _snap(pts[m] + mirror_delta, step, absolute_snap)
			processed[m] = true

	if new_pts == pts:
		return false
	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, pts)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)
	return true
