@tool
extends RefCounted

# Paint helpers for the PREVIEW_PAINT / PREVIEW_PAINT_AVG tools and the
# instant-paint MMB family. Mirrors polygon_2d_plus_editor_plugin.cpp
# `_try_paint_at`, `_try_paint_avg_at`, `_resolve_paint_target`.


# Resolve which vertex indices a paint click should affect. Paint always
# operates on the element directly under the cursor, regardless of the
# current selection or the active layer — clicking a polygon-layer face
# paints that face's three verts whether or not the polygon layer is
# active, and whether or not a different element is selected.
static func resolve_paint_target(session, hit_index: int) -> PackedInt32Array:
	return implied_vertex_set_for_hit(session, hit_index)


static func implied_vertex_set_for_hit(session, hit_index: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	if hit_index < 0:
		return out
	var n: int = session.vertex_count()
	match session.edit_mode:
		session.MODE_VERTEX:
			if hit_index < n:
				out.push_back(hit_index)
		session.MODE_EDGE:
			if hit_index < session.edge_count():
				var ep: Vector2i = session.edge_endpoints(hit_index)
				if ep.x >= 0 and ep.x < n:
					out.push_back(ep.x)
				if ep.y >= 0 and ep.y < n and ep.y != ep.x:
					out.push_back(ep.y)
		session.MODE_FACE:
			if hit_index < session.face_count():
				var fi: Vector3i = session.face_indices(hit_index)
				for v in [fi.x, fi.y, fi.z]:
					if v >= 0 and v < n and not _array_has_int(out, v):
						out.push_back(v)
	return out


## Paint all currently-selected handles with `color`. Called when the paint
## toggle is activated while handles are already selected.
static func paint_selection(session, color: Color) -> bool:
	var selection: PackedInt32Array = session.current_selection()
	if selection.is_empty():
		return false
	var n: int = session.vertex_count()
	var vertex_indices := PackedInt32Array()
	match session.edit_mode:
		session.MODE_VERTEX:
			vertex_indices = selection.duplicate()
		session.MODE_EDGE:
			for edge_idx: int in selection:
				if edge_idx < session.edge_count():
					var ep: Vector2i = session.edge_endpoints(edge_idx)
					if ep.x >= 0 and ep.x < n and not _array_has_int(vertex_indices, ep.x):
						vertex_indices.push_back(ep.x)
					if ep.y >= 0 and ep.y < n and ep.y != ep.x and not _array_has_int(vertex_indices, ep.y):
						vertex_indices.push_back(ep.y)
		session.MODE_FACE:
			for face_idx: int in selection:
				if face_idx < session.face_count():
					var fi: Vector3i = session.face_indices(face_idx)
					for v: int in [fi.x, fi.y, fi.z]:
						if v >= 0 and v < n and not _array_has_int(vertex_indices, v):
							vertex_indices.push_back(v)
	return paint_vertices(session, vertex_indices, color)


static func paint_vertices(session, indices: PackedInt32Array, color: Color) -> bool:
	if not session.has_target() or indices.is_empty():
		return false
	var n: int = session.current_polygon().size()
	var old_colors: PackedColorArray = session.current_vertex_colors()
	var default_color: Color = session.current_default_color()

	var new_colors := PackedColorArray()
	new_colors.resize(n)
	var changed := false
	var target_lookup: Dictionary = {}
	for i in indices:
		target_lookup[i] = true

	for i in n:
		var current: Color = old_colors[i] if i < old_colors.size() else default_color
		if target_lookup.has(i):
			new_colors[i] = color
			if new_colors[i] != current:
				changed = true
		else:
			new_colors[i] = current
	if not changed:
		return false

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Paint Vertex Colors"
	ur.create_action(action_name)
	session.stage_vertex_colors_change(ur, new_colors, old_colors)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)
	session.record_paint_color_used(color)
	return true


# Paint the hit element with the average color of its 'neighbors':
# - Vertex mode: paint the hit vertex with the average of vertices sharing an edge with it.
# - Edge mode:   paint both endpoints with the average of those two endpoints' colors.
# - Face mode:   paint all three triangle vertices with the average of those three colors.
static func paint_avg_at_hit(session, hit_index: int) -> bool:
	if not session.has_target() or hit_index < 0:
		return false
	var n: int = session.current_polygon().size()
	var old_colors: PackedColorArray = session.current_vertex_colors()
	var default_color: Color = session.current_default_color()

	var target := PackedInt32Array()
	var neighbors := PackedInt32Array()
	match session.edit_mode:
		session.MODE_VERTEX:
			if hit_index >= n:
				return false
			target.push_back(hit_index)
			neighbors = _vertex_edge_neighbors(session, hit_index)
		session.MODE_EDGE:
			if hit_index >= session.edge_count():
				return false
			var ep: Vector2i = session.edge_endpoints(hit_index)
			target.push_back(ep.x)
			target.push_back(ep.y)
			neighbors = target.duplicate()
		session.MODE_FACE:
			if hit_index >= session.face_count():
				return false
			var fi: Vector3i = session.face_indices(hit_index)
			target.push_back(fi.x)
			target.push_back(fi.y)
			target.push_back(fi.z)
			neighbors = target.duplicate()

	if neighbors.is_empty():
		return false

	var r := 0.0
	var g := 0.0
	var b := 0.0
	var a := 0.0
	for i in neighbors:
		var c: Color = old_colors[i] if i < old_colors.size() else default_color
		r += c.r
		g += c.g
		b += c.b
		a += c.a
	var inv: float = 1.0 / float(neighbors.size())
	var avg := Color(r * inv, g * inv, b * inv, a * inv)
	return paint_vertices(session, target, avg)


static func paint_avg_layer(session, layer_index: int) -> bool:
	var verts: PackedInt32Array = session.layer_verts(layer_index)
	if verts.is_empty():
		return false
	var old_colors: PackedColorArray = session.current_vertex_colors()
	var default_color: Color = session.current_default_color()
	var r := 0.0
	var g := 0.0
	var b := 0.0
	var a := 0.0
	for i in verts:
		var c: Color = old_colors[i] if i < old_colors.size() else default_color
		r += c.r
		g += c.g
		b += c.b
		a += c.a
	var inv: float = 1.0 / float(verts.size())
	var avg := Color(r * inv, g * inv, b * inv, a * inv)
	return paint_vertices(session, verts, avg)


static func _vertex_edge_neighbors(session, v: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	var seen: Dictionary = {}
	var ec: int = session.edge_count()
	for e in ec:
		var ep: Vector2i = session.edge_endpoints(e)
		var other := -1
		if ep.x == v:
			other = ep.y
		elif ep.y == v:
			other = ep.x
		if other >= 0 and not seen.has(other):
			seen[other] = true
			out.push_back(other)
	return out


static func _array_has_int(arr: PackedInt32Array, v: int) -> bool:
	for x in arr:
		if x == v:
			return true
	return false
