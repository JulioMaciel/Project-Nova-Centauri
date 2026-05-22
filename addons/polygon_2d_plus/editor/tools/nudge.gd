@tool
extends RefCounted

# Stateless nudge / alt-nudge / vertex-delete helpers. Mirror
# polygon_2d_plus_editor_plugin.cpp `_try_nudge`, `_try_alt_nudge`,
# and the delete-selected handler.

const ALT_STEPS: Array[float] = [0.41, 0.59, 0.0]


static func apply_nudge(session, direction: Vector2) -> bool:
	return _apply_delta(session, direction * float(session.snap_step()), "PolyPlus: Nudge Vertices")


static func apply_alt_nudge(session, direction: Vector2, alt_index: int) -> bool:
	var s: float = ALT_STEPS[alt_index % ALT_STEPS.size()]
	if is_zero_approx(s):
		# Consume the keystroke without modifying anything (matches C++ sentinel).
		return true
	return _apply_delta(session, direction * s, "PolyPlus: Alt-Nudge Vertices")


static func delete_selected_vertices(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null:
		return false
	if session.edit_mode != session.MODE_VERTEX:
		# Edge/face delete handled in Slice 3.
		return false
	if session.selected_vertices.is_empty():
		return false
	var pts: PackedVector2Array = node.polygon
	var colors: PackedColorArray = node.vertex_colors
	var uvs: PackedVector2Array = node.uv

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
	var old_polys: Array = node.polygons
	var new_polys: Array = []
	for poly in old_polys:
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

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Delete Vertices")
	ur.add_do_property(node, "polygon", new_pts)
	ur.add_do_property(node, "vertex_colors", new_colors)
	ur.add_do_property(node, "uv", new_uvs)
	ur.add_do_property(node, "polygons", new_polys)
	ur.add_undo_property(node, "polygon", pts)
	ur.add_undo_property(node, "vertex_colors", colors)
	ur.add_undo_property(node, "uv", uvs)
	ur.add_undo_property(node, "polygons", old_polys)
	ur.commit_action()

	session.clear_selection()
	session.notify_polygon_mutated()
	return true


static func _apply_delta(session, delta: Vector2, action_name: String) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null:
		return false
	var indices: PackedInt32Array = session.filter_out_locked(session.implied_vertex_set())
	if indices.is_empty():
		return false
	var pts: PackedVector2Array = node.polygon
	var new_pts: PackedVector2Array = pts.duplicate()

	var sorted: Array = []
	for i in indices:
		sorted.append(i)
	sorted.sort()
	var counterparts: Dictionary = session.mirror_counterparts(indices)
	var processed: Dictionary = {}
	var mirror_delta := Vector2(-delta.x, delta.y)
	for i in sorted:
		if processed.has(i):
			continue
		new_pts[i] = pts[i] + delta
		processed[i] = true
		var m: int = int(counterparts.get(i, -1))
		if m >= 0 and m != i and not processed.has(m):
			new_pts[m] = pts[m] + mirror_delta
			processed[m] = true

	if new_pts == pts:
		return false
	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action(action_name)
	ur.add_do_property(node, "polygon", new_pts)
	ur.add_undo_property(node, "polygon", pts)
	ur.commit_action()
	session.notify_polygon_mutated()
	return true
