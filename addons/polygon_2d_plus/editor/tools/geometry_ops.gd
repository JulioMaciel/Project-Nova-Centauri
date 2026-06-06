@tool
extends RefCounted

# Geometry operations for the toolbar action buttons.
# Each entry point returns true on success (action committed to undo_redo) and
# false when there was nothing to do.

const VertexPairing := preload("res://addons/polygon_2d_plus/editor/vertex_pairing.gd")


# ---- Default triangle helper (used by empty-state overlays) -------------

const _SQRT_3 := 1.7320508075688772
const DEFAULT_TRIANGLE_SIZE := 16.0


# Equilateral triangle inscribed in a circle of radius `size`, apex up,
# centred on `center`. Used by the canvas's "Create new Polygon2D" /
# "Initialize with triangle" actions, and any other helper that needs a
# sensible starter shape.
static func default_triangle_pts(center: Vector2, size: float = DEFAULT_TRIANGLE_SIZE) -> PackedVector2Array:
	return PackedVector2Array([
		center + Vector2(0.0, -size),
		center + Vector2(-size * _SQRT_3 * 0.5, size * 0.5),
		center + Vector2(size * _SQRT_3 * 0.5, size * 0.5),
	])


# ---- Face-mode Delete: drop selected entries, then clean orphans --------
# Blender-tagged faces drop their owning 3-vert entry; Polygon-tagged faces
# drop the whole polygon entry (selecting any of its triangulated faces
# counts as selecting the polygon). Orphan vertices left by either kind of
# drop are always compacted — the vertex-ownership invariant guarantees
# unreferenced verts belonged exclusively to the dropped entry.

static func remove_selected_faces(session) -> bool:
	if not session.has_target():
		return false
	if session.edit_mode != session.MODE_FACE:
		return false
	if session.selected_faces.is_empty():
		return false

	var polys_old: Array = session.current_polygons()
	var old_kind: PackedByteArray = session.layer_kind
	var entries_to_drop: Dictionary = {}
	for f in session.selected_faces:
		var entry_idx: int = session.layer_for_face(int(f))
		if entry_idx < 0 or entry_idx >= polys_old.size():
			continue
		entries_to_drop[entry_idx] = true
	if entries_to_drop.is_empty():
		return false

	var polys_new: Array = []
	var new_kind := PackedByteArray()
	var new_groups := PackedInt32Array()
	for i in polys_old.size():
		if entries_to_drop.has(i):
			continue
		polys_new.append(polys_old[i])
		new_kind.append(session.LAYER_KIND_BLENDER)
		new_groups.append(session.group_of_entry(i))

	var pts_old: PackedVector2Array = session.current_polygon()
	var colors_old: PackedColorArray = session.current_vertex_colors()
	var uvs_old: PackedVector2Array = session.current_uv()
	var compact_result := _compact_using_polys(pts_old, colors_old, uvs_old, polys_new)
	var pts_new: PackedVector2Array = compact_result.pts
	var colors_new: PackedColorArray = compact_result.colors
	var uvs_new: PackedVector2Array = compact_result.uvs
	polys_new = compact_result.polys

	# Active-layer remap. If the active polygon entry was dropped, fall back
	# to the Blender layer; otherwise shift the index past any preceding drops.
	var old_active: int = session.active_layer_index
	var new_active: int = old_active
	if old_active != session.ACTIVE_LAYER_BLENDER:
		if entries_to_drop.has(old_active):
			new_active = session.ACTIVE_LAYER_BLENDER
		else:
			var shift: int = 0
			for di in entries_to_drop.keys():
				if int(di) < old_active:
					shift += 1
			new_active = old_active - shift

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Remove Triangles"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, pts_new, pts_old)
	session.stage_vertex_colors_change(ur, colors_new, colors_old)
	if uvs_old.size() > 0:
		session.stage_uv_change(ur, uvs_new, uvs_old)
	session.stage_polygons_change(ur, polys_new, polys_old, new_kind, old_kind, false, new_groups)
	if new_active != old_active:
		ur.add_do_method(session, "_apply_layer_arrays_state", new_kind, new_active)
		ur.add_undo_method(session, "_apply_layer_arrays_state", old_kind, old_active)
	_stage_pair_remap(session, ur, compact_result.remap)
	ur.commit_action()
	session.clear_selection()
	session.notify_polygon_mutated(action_name)
	return true


# ---- Compact: drop orphan vertices (Triangle Bag only) -----------------

static func compact(session) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	var pts_old: PackedVector2Array = session.current_polygon()
	var colors_old: PackedColorArray = session.current_vertex_colors()
	var uvs_old: PackedVector2Array = session.current_uv()
	var polys_old: Array = session.current_polygons()
	var compact_result := _compact_using_polys(pts_old, colors_old, uvs_old, polys_old)
	if compact_result.pts.size() == pts_old.size():
		return false  # nothing orphan

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Compact Vertices"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, compact_result.pts, pts_old)
	session.stage_vertex_colors_change(ur, compact_result.colors, colors_old)
	if uvs_old.size() > 0:
		session.stage_uv_change(ur, compact_result.uvs, uvs_old)
	session.stage_polygons_change(ur, compact_result.polys, polys_old, session.layer_kind, session.layer_kind)
	_stage_pair_remap(session, ur, compact_result.remap)
	ur.commit_action()
	session.clear_selection()
	session.notify_polygon_mutated(action_name)
	return true


# Returns { pts, colors, uvs, polys } after dropping vertices not referenced by
# any triangle in `polys`, and remapping triangle indices accordingly.
static func _compact_using_polys(
	pts: PackedVector2Array, colors: PackedColorArray, uvs: PackedVector2Array, polys: Array
) -> Dictionary:
	var used: Dictionary = {}
	for p in polys:
		if p is PackedInt32Array:
			for v in p:
				used[v] = true

	var remap := PackedInt32Array()
	remap.resize(pts.size())
	var new_pts := PackedVector2Array()
	var new_colors := PackedColorArray()
	var new_uvs := PackedVector2Array()
	for i in pts.size():
		if used.has(i):
			remap[i] = new_pts.size()
			new_pts.push_back(pts[i])
			if i < colors.size():
				new_colors.push_back(colors[i])
			if i < uvs.size():
				new_uvs.push_back(uvs[i])
		else:
			remap[i] = -1

	var new_polys: Array = []
	for p in polys:
		if not (p is PackedInt32Array):
			continue
		var t := PackedInt32Array()
		var ok := true
		for v in p:
			if remap[v] < 0:
				ok = false
				break
			t.push_back(remap[v])
		if ok:
			new_polys.append(t)
	return {"pts": new_pts, "colors": new_colors, "uvs": new_uvs, "polys": new_polys, "remap": remap}


# Stage a vertex-pair remap through `table` onto the open undo action. No-op
# when the remapped array is unchanged (no pair touched a dropped vertex).
static func _stage_pair_remap(session, ur: EditorUndoRedoManager, table: PackedInt32Array) -> void:
	var old_pairs: PackedInt32Array = session.edited_resource.vertex_pairs
	var new_pairs: PackedInt32Array = VertexPairing.remap_with_table(old_pairs, table)
	if new_pairs == old_pairs:
		return
	ur.add_do_property(session.edited_resource, "vertex_pairs", new_pairs)
	ur.add_undo_property(session.edited_resource, "vertex_pairs", old_pairs)
	ur.add_do_method(session, "_apply_paired_state", new_pairs)
	ur.add_undo_method(session, "_apply_paired_state", old_pairs)


# ---- Extract Triangles: detach each SELECTED triangle into its own verts --
# For every selected face, replace its 3 vertex references with fresh unique
# copies appended at the tail, so no two triangles — not even two adjacent
# selected ones — share a vertex. Useful for per-face color editing (each
# face's verts can be painted independently). Unselected triangles are left
# untouched, so their indices (and any vertex_pairs referencing them) stay
# valid; that's why this op needs no pair remap. Empty selection is a no-op.
static func triangle_cut(session) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	if session.edit_mode != session.MODE_FACE:
		return false
	var sel_faces: PackedInt32Array = session.selected_faces
	if sel_faces.is_empty():
		return false

	var pts_old: PackedVector2Array = session.current_polygon()
	var colors_old: PackedColorArray = session.current_vertex_colors()
	var uvs_old: PackedVector2Array = session.current_uv()
	var polys_old: Array = session.current_polygons()
	var default_color: Color = session.current_default_color()

	# Resolve the selected faces to polygon-entry indices.
	var sel_entry_set: Dictionary = {}
	for f in sel_faces:
		var entry_idx: int = session.layer_for_face(int(f))
		if entry_idx >= 0:
			sel_entry_set[entry_idx] = true
	if sel_entry_set.is_empty():
		return false

	# Reference-count every vertex across all triangle entries; a selected
	# triangle only needs detaching if one of its verts is shared (used > once).
	var ref_count: Dictionary = {}
	for i in polys_old.size():
		var pc: Variant = polys_old[i]
		if pc is PackedInt32Array and (pc as PackedInt32Array).size() == 3:
			for v in (pc as PackedInt32Array):
				ref_count[v] = int(ref_count.get(v, 0)) + 1
	var needs_work := false
	for i in sel_entry_set.keys():
		var ps: Variant = polys_old[int(i)]
		if ps is PackedInt32Array and (ps as PackedInt32Array).size() == 3:
			for v in (ps as PackedInt32Array):
				if int(ref_count.get(v, 0)) > 1:
					needs_work = true
					break
		if needs_work:
			break
	if not needs_work:
		return false  # selection is already fully independent

	# Keep all originals; each selected triangle gets brand-new appended copies.
	var new_pts: PackedVector2Array = pts_old.duplicate()
	var new_colors: PackedColorArray = colors_old.duplicate()
	var new_uvs: PackedVector2Array = uvs_old.duplicate()

	var new_polys: Array = []
	var new_groups := PackedInt32Array()
	for i in polys_old.size():
		var p: Variant = polys_old[i]
		if sel_entry_set.has(i) and (p is PackedInt32Array) and (p as PackedInt32Array).size() == 3:
			var nt := PackedInt32Array()
			for v in (p as PackedInt32Array):
				var src: int = v
				nt.push_back(new_pts.size())
				new_pts.push_back(pts_old[src] if src >= 0 and src < pts_old.size() else Vector2.ZERO)
				new_colors.push_back(colors_old[src] if src >= 0 and src < colors_old.size() else default_color)
				if uvs_old.size() > 0:
					new_uvs.push_back(uvs_old[src] if src >= 0 and src < uvs_old.size() else Vector2.ZERO)
			new_polys.append(nt)
		else:
			new_polys.append(p if not (p is PackedInt32Array) else (p as PackedInt32Array).duplicate())
		new_groups.append(session.group_of_entry(i))

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Extract Triangles"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, pts_old)
	session.stage_vertex_colors_change(ur, new_colors, colors_old)
	if uvs_old.size() > 0:
		session.stage_uv_change(ur, new_uvs, uvs_old)
	session.stage_polygons_change(ur, new_polys, polys_old, session.layer_kind, session.layer_kind, false, new_groups)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)
	return true


# ---- Merge Vertices: collapse selected verts into a single shared vertex --
# Average position becomes the new shared position. Triangle references are
# rewritten; any triangle that collapses to a degenerate (2 or 3 identical
# vertex indices) is dropped.
static func merge_selected_verts(session) -> bool:
	if not session.has_target():
		return false
	if session.edit_mode != session.MODE_VERTEX:
		return false
	var sel: PackedInt32Array = session.selected_vertices
	if sel.size() < 2:
		return false

	var pts_old: PackedVector2Array = session.current_polygon()
	var n: int = pts_old.size()
	var colors_old: PackedColorArray = session.current_vertex_colors()
	var uvs_old: PackedVector2Array = session.current_uv()
	var polys_old: Array = session.current_polygons()

	# Compute average position of selected vertices.
	var sum_x := 0.0
	var sum_y := 0.0
	for v in sel:
		var idx: int = v
		sum_x += pts_old[idx].x
		sum_y += pts_old[idx].y
	var inv: float = 1.0 / float(sel.size())
	var avg := Vector2(sum_x * inv, sum_y * inv)

	# Pick the lowest selected index as the "keeper"; the rest get dropped.
	# `sel` is a sorted PackedInt32Array already, so the first element is the lowest.
	var keep_idx: int = sel[0]

	var dropped: Dictionary = {}
	for i in range(1, sel.size()):
		dropped[sel[i]] = true

	var remap := PackedInt32Array()
	remap.resize(n)
	var new_pts := PackedVector2Array()
	var new_colors := PackedColorArray()
	var new_uvs := PackedVector2Array()
	for i in n:
		if dropped.has(i):
			remap[i] = -1
		else:
			remap[i] = new_pts.size()
			new_pts.push_back(avg if i == keep_idx else pts_old[i])
			if i < colors_old.size():
				new_colors.push_back(colors_old[i])
			if i < uvs_old.size():
				new_uvs.push_back(uvs_old[i])
	# Dropped indices alias to the keeper's new position.
	var keeper_new: int = remap[keep_idx]
	for d in dropped.keys():
		remap[d] = keeper_new

	var new_polys: Array = []
	var new_kind := PackedByteArray()
	var new_groups := PackedInt32Array()
	for entry_idx in polys_old.size():
		var p: Variant = polys_old[entry_idx]
		if not (p is PackedInt32Array):
			continue
		if (p as PackedInt32Array).size() != 3:
			continue  # skip non-triangle entries
		var nt := PackedInt32Array([remap[p[0]], remap[p[1]], remap[p[2]]])
		if nt[0] == nt[1] or nt[1] == nt[2] or nt[0] == nt[2]:
			continue  # degenerate, drop
		new_polys.append(nt)
		new_kind.append(session.LAYER_KIND_BLENDER)
		new_groups.append(session.group_of_entry(entry_idx))

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Merge Vertices"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, pts_old)
	session.stage_vertex_colors_change(ur, new_colors, colors_old)
	if uvs_old.size() > 0:
		session.stage_uv_change(ur, new_uvs, uvs_old)
	session.stage_polygons_change(ur, new_polys, polys_old, new_kind, session.layer_kind, false, new_groups)
	ur.commit_action()
	session.clear_selection()
	session.notify_polygon_mutated(action_name)
	return true


# ---- Weld Vertices: collapse coincident selected verts into shared verts ---
# Unlike merge_selected_verts (which averages ALL selected verts into one
# position), weld groups the selection by position and fuses only those that
# already sit on top of each other. Triangle face shapes are preserved exactly
# — the only change is that the duplicated, separately-stored vertices become a
# single shared index. The kept vertex keeps its original position; any triangle
# that collapses to a degenerate (two welded corners) is dropped.
static func weld_selected_verts(session) -> bool:
	if not session.has_target():
		return false
	if session.edit_mode != session.MODE_VERTEX:
		return false
	var sel: PackedInt32Array = session.selected_vertices
	if sel.size() < 2:
		return false

	var pts_old: PackedVector2Array = session.current_polygon()
	var n: int = pts_old.size()
	var colors_old: PackedColorArray = session.current_vertex_colors()
	var uvs_old: PackedVector2Array = session.current_uv()
	var polys_old: Array = session.current_polygons()

	# Bucket selected vertices by quantized position so floating-point jitter
	# doesn't keep visually-coincident verts apart. The first index seen for a
	# bucket becomes the keeper; later ones weld onto it.
	const WELD_EPSILON := 0.001
	var buckets: Dictionary = {}
	var weld_to := PackedInt32Array()
	weld_to.resize(n)
	for i in n:
		weld_to[i] = i
	for v in sel:
		var idx: int = v
		if idx < 0 or idx >= n:
			continue
		var p: Vector2 = pts_old[idx]
		var key: String = "%d_%d" % [roundi(p.x / WELD_EPSILON), roundi(p.y / WELD_EPSILON)]
		if buckets.has(key):
			weld_to[idx] = int(buckets[key])
		else:
			buckets[key] = idx

	var dropped: Dictionary = {}
	for i in n:
		if weld_to[i] != i:
			dropped[i] = true
	if dropped.is_empty():
		return false  # no two selected verts shared a position

	# Compact: keepers retain their original position; dropped indices alias to
	# their keeper's new index.
	var remap := PackedInt32Array()
	remap.resize(n)
	var new_pts := PackedVector2Array()
	var new_colors := PackedColorArray()
	var new_uvs := PackedVector2Array()
	for i in n:
		if dropped.has(i):
			remap[i] = -1
		else:
			remap[i] = new_pts.size()
			new_pts.push_back(pts_old[i])
			if i < colors_old.size():
				new_colors.push_back(colors_old[i])
			if i < uvs_old.size():
				new_uvs.push_back(uvs_old[i])
	for i in n:
		if dropped.has(i):
			remap[i] = remap[weld_to[i]]

	var new_polys: Array = []
	var new_kind := PackedByteArray()
	var new_groups := PackedInt32Array()
	for entry_idx in polys_old.size():
		var p: Variant = polys_old[entry_idx]
		if not (p is PackedInt32Array):
			continue
		if (p as PackedInt32Array).size() != 3:
			continue  # skip non-triangle entries
		var nt := PackedInt32Array([remap[p[0]], remap[p[1]], remap[p[2]]])
		if nt[0] == nt[1] or nt[1] == nt[2] or nt[0] == nt[2]:
			continue  # degenerate, drop
		new_polys.append(nt)
		new_kind.append(session.LAYER_KIND_BLENDER)
		new_groups.append(session.group_of_entry(entry_idx))

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Weld Vertices"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, pts_old)
	session.stage_vertex_colors_change(ur, new_colors, colors_old)
	if uvs_old.size() > 0:
		session.stage_uv_change(ur, new_uvs, uvs_old)
	session.stage_polygons_change(ur, new_polys, polys_old, new_kind, session.layer_kind, false, new_groups)
	_stage_pair_remap(session, ur, remap)
	ur.commit_action()
	session.clear_selection()
	session.notify_polygon_mutated(action_name)
	return true


# ---- Split Vertices: per selected vertex, give each referencing triangle
# its own copy. The first triangle keeps the original index; subsequent ones
# get a fresh duplicate.
static func split_selected_verts(session) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	if session.edit_mode != session.MODE_VERTEX:
		return false
	var sel: PackedInt32Array = session.selected_vertices
	if sel.is_empty():
		return false

	var pts_old: PackedVector2Array = session.current_polygon()
	var colors_old: PackedColorArray = session.current_vertex_colors()
	var uvs_old: PackedVector2Array = session.current_uv()
	var polys_old: Array = session.current_polygons()

	var new_pts: PackedVector2Array = pts_old.duplicate()
	var new_colors: PackedColorArray = colors_old.duplicate()
	var new_uvs: PackedVector2Array = uvs_old.duplicate()
	var first_use: Dictionary = {}  # vert_idx → already kept once
	var new_polys: Array = []

	for p in polys_old:
		if not (p is PackedInt32Array) or p.size() != 3:
			if p is PackedInt32Array:
				new_polys.append(p.duplicate())
			continue
		var nt := PackedInt32Array()
		for v in p:
			if sel.has(v) and first_use.has(v):
				var new_idx := new_pts.size()
				new_pts.push_back(pts_old[v])
				if v < colors_old.size():
					new_colors.push_back(colors_old[v])
				if uvs_old.size() > 0:
					new_uvs.push_back(uvs_old[v] if v < uvs_old.size() else Vector2.ZERO)
				nt.push_back(new_idx)
			else:
				if sel.has(v):
					first_use[v] = true
				nt.push_back(v)
		new_polys.append(nt)

	if new_pts.size() == pts_old.size():
		return false  # nothing was actually shared

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Split Vertices"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, pts_old)
	session.stage_vertex_colors_change(ur, new_colors, colors_old)
	if uvs_old.size() > 0:
		session.stage_uv_change(ur, new_uvs, uvs_old)
	session.stage_polygons_change(ur, new_polys, polys_old, session.layer_kind, session.layer_kind)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)
	return true


# ---- Fill from Edges (3 connected selected edges → 1 new triangle) -------
# Selected edges must form a closed triangle: 3 unique vertices, each appearing
# in exactly 2 of the 3 edges.
static func fill_triangle_from_edges(session) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	if session.edit_mode != session.MODE_EDGE:
		return false
	var sel: PackedInt32Array = session.selected_edges
	if sel.size() != 3:
		return false

	var counts: Dictionary = {}
	for e in sel:
		var ep: Vector2i = session.edge_endpoints(e)
		counts[ep.x] = int(counts.get(ep.x, 0)) + 1
		counts[ep.y] = int(counts.get(ep.y, 0)) + 1
	if counts.size() != 3:
		return false
	for c in counts.values():
		if int(c) != 2:
			return false

	var verts: Array = counts.keys()
	var polys_old: Array = session.current_polygons()
	var polys_new: Array = polys_old.duplicate()
	polys_new.append(PackedInt32Array([verts[0], verts[1], verts[2]]))
	var new_kind: PackedByteArray = session.layer_kind.duplicate()
	new_kind.append(session.LAYER_KIND_BLENDER)

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Fill Triangle from Edges"
	ur.create_action(action_name)
	session.stage_polygons_change(ur, polys_new, polys_old, new_kind, session.layer_kind)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)
	return true


# ---- Fill from Vertices (3 selected verts → 1 new triangle, Triangle Bag) -

static func fill_triangle_from_verts(session) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	if session.edit_mode != session.MODE_VERTEX:
		return false
	if session.selected_vertices.size() != 3:
		return false
	var verts: PackedInt32Array = session.selected_vertices
	var polys_old: Array = session.current_polygons()
	var polys_new: Array = polys_old.duplicate()
	polys_new.append(PackedInt32Array([verts[0], verts[1], verts[2]]))
	var new_kind: PackedByteArray = session.layer_kind.duplicate()
	new_kind.append(session.LAYER_KIND_BLENDER)

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Fill Triangle from 3 Verts"
	ur.create_action(action_name)
	session.stage_polygons_change(ur, polys_new, polys_old, new_kind, session.layer_kind)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)
	return true


# ---- Bevel selected corners (outline mode only) -------------------------
# For each selected vertex with two outline neighbours, replace the vertex
# ---- Edge Subdivide (edge mode) -----------------------------------------
# Insert a midpoint vertex on each selected edge. For Triangle Bag nodes
# the affected triangles are re-emitted (each subdivided edge contributes
# one new vertex to the triangle's 0..3 split patterns). For outline-mode
# polygons only outline edges are valid — inner triangulation edges are
# skipped.
static func subdivide_selected_edges(session) -> bool:
	if not session.has_target():
		return false
	if session.edit_mode != session.MODE_EDGE:
		return false
	var sel: PackedInt32Array = session.selected_edges
	if sel.is_empty():
		return false
	return _subdivide_edge_set(session, sel)


# Cursor-mode counterpart: subdivide exactly one edge (the one under the
# cursor) without touching the user's edge selection.
static func subdivide_one_edge(session, edge_idx: int) -> bool:
	if not session.has_target():
		return false
	if edge_idx < 0 or edge_idx >= session.edge_count():
		return false
	return _subdivide_edge_set(session, PackedInt32Array([edge_idx]))


static func _subdivide_edge_set(session, sel: PackedInt32Array) -> bool:
	var pts_old: PackedVector2Array = session.current_polygon()
	var colors_old: PackedColorArray = session.current_vertex_colors()
	var uvs_old: PackedVector2Array = session.current_uv()
	var polys_old: Array = session.current_polygons()
	var default_color: Color = session.current_default_color()

	return _subdivide_triangle_bag(session, pts_old, colors_old, uvs_old, polys_old, default_color, sel)


static func _subdivide_triangle_bag(session, pts_old, colors_old, uvs_old, polys_old, default_color, sel) -> bool:
	var new_pts: PackedVector2Array = pts_old.duplicate()
	var new_colors: PackedColorArray = colors_old.duplicate()
	var new_uvs: PackedVector2Array = uvs_old.duplicate()
	var have_uvs: bool = uvs_old.size() > 0

	# Build edge_key (sorted "a_b") → midpoint vertex index.
	var edge_to_mid: Dictionary = {}
	for e in sel:
		if e < 0 or e >= session.edge_count():
			continue
		var ep: Vector2i = session.edge_endpoints(e)
		var a: int = ep.x
		var b: int = ep.y
		var key: String = "%d_%d" % [min(a, b), max(a, b)]
		if edge_to_mid.has(key):
			continue
		new_pts.push_back((pts_old[a] + pts_old[b]) * 0.5)
		var ca: Color = colors_old[a] if a < colors_old.size() else default_color
		var cb: Color = colors_old[b] if b < colors_old.size() else default_color
		new_colors.push_back(ca.lerp(cb, 0.5))
		if have_uvs:
			var ua: Vector2 = uvs_old[a] if a < uvs_old.size() else Vector2.ZERO
			var ub: Vector2 = uvs_old[b] if b < uvs_old.size() else Vector2.ZERO
			new_uvs.push_back((ua + ub) * 0.5)
		edge_to_mid[key] = new_pts.size() - 1

	if edge_to_mid.is_empty():
		return false

	# Re-emit triangles, splitting per the subdivided-edge mask. `new_groups`
	# tracks the Blender group of each emitted entry (every split fragment
	# inherits its source triangle's group).
	var new_polys: Array = []
	var new_groups := PackedInt32Array()
	for entry_idx in polys_old.size():
		var poly: Variant = polys_old[entry_idx]
		var src_group: int = session.group_of_entry(entry_idx)
		var emit_start: int = new_polys.size()
		if not (poly is PackedInt32Array) or (poly as PackedInt32Array).size() != 3:
			if poly is PackedInt32Array:
				new_polys.append((poly as PackedInt32Array).duplicate())
			for _j in range(emit_start, new_polys.size()):
				new_groups.append(src_group)
			continue
		var v0: int = poly[0]
		var v1: int = poly[1]
		var v2: int = poly[2]
		var k01: String = "%d_%d" % [min(v0, v1), max(v0, v1)]
		var k12: String = "%d_%d" % [min(v1, v2), max(v1, v2)]
		var k20: String = "%d_%d" % [min(v2, v0), max(v2, v0)]
		var m01: int = int(edge_to_mid.get(k01, -1))
		var m12: int = int(edge_to_mid.get(k12, -1))
		var m20: int = int(edge_to_mid.get(k20, -1))
		var mask: int = 0
		if m01 >= 0: mask |= 1
		if m12 >= 0: mask |= 2
		if m20 >= 0: mask |= 4
		match mask:
			0:
				new_polys.append(PackedInt32Array([v0, v1, v2]))
			1:
				new_polys.append(PackedInt32Array([v0, m01, v2]))
				new_polys.append(PackedInt32Array([m01, v1, v2]))
			2:
				new_polys.append(PackedInt32Array([v0, v1, m12]))
				new_polys.append(PackedInt32Array([v0, m12, v2]))
			4:
				new_polys.append(PackedInt32Array([v0, v1, m20]))
				new_polys.append(PackedInt32Array([v1, v2, m20]))
			3:  # 01 + 12
				new_polys.append(PackedInt32Array([v0, m01, v2]))
				new_polys.append(PackedInt32Array([m01, v1, m12]))
				new_polys.append(PackedInt32Array([m01, m12, v2]))
			6:  # 12 + 20
				new_polys.append(PackedInt32Array([v0, v1, m12]))
				new_polys.append(PackedInt32Array([v0, m12, m20]))
				new_polys.append(PackedInt32Array([m12, v2, m20]))
			5:  # 01 + 20
				new_polys.append(PackedInt32Array([v0, m01, m20]))
				new_polys.append(PackedInt32Array([m01, v1, v2]))
				new_polys.append(PackedInt32Array([m01, v2, m20]))
			7:  # 01 + 12 + 20 → standard 4-subdivision
				new_polys.append(PackedInt32Array([m01, m12, m20]))
				new_polys.append(PackedInt32Array([v0, m01, m20]))
				new_polys.append(PackedInt32Array([m01, v1, m12]))
				new_polys.append(PackedInt32Array([m20, m12, v2]))
		for _j in range(emit_start, new_polys.size()):
			new_groups.append(src_group)

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Subdivide Edges"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, pts_old)
	session.stage_vertex_colors_change(ur, new_colors, colors_old)
	if have_uvs:
		session.stage_uv_change(ur, new_uvs, uvs_old)
	var new_kind: PackedByteArray = PackedByteArray()
	new_kind.resize(new_polys.size())
	new_kind.fill(session.LAYER_KIND_BLENDER)
	session.stage_polygons_change(ur, new_polys, polys_old, new_kind, session.layer_kind, false, new_groups)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)
	return true


# ---- Detach Selected Faces: duplicate only vertices shared with unselected triangles --
# Vertices shared exclusively among the selected faces are left intact (not duplicated).
# Operates in Face mode on the Blender (triangle bag) layer only.
static func detach_selected_faces(session) -> bool:
	if not session.has_target() or not session.is_triangle_bag():
		return false
	if session.edit_mode != session.MODE_FACE:
		return false
	var sel_faces: PackedInt32Array = session.selected_faces
	if sel_faces.is_empty():
		return false

	var pts_old: PackedVector2Array = session.current_polygon()
	var colors_old: PackedColorArray = session.current_vertex_colors()
	var uvs_old: PackedVector2Array = session.current_uv()
	var polys_old: Array = session.current_polygons()
	var default_color: Color = session.current_default_color()

	# Pass 1: collect polygon entry indices and all vertices used by the selection.
	var sel_entry_set: Dictionary = {}
	for f in sel_faces:
		var entry_idx: int = session.layer_for_face(int(f))
		if entry_idx >= 0:
			sel_entry_set[entry_idx] = true
	var sel_verts: Dictionary = {}
	for entry_idx in sel_entry_set.keys():
		var p: Variant = polys_old[int(entry_idx)]
		if not (p is PackedInt32Array) or (p as PackedInt32Array).size() != 3:
			continue
		for v in (p as PackedInt32Array):
			sel_verts[v] = true

	# Pass 2: find which of those vertices are also referenced by non-selected entries.
	var need_dup: Dictionary = {}
	for i in polys_old.size():
		if sel_entry_set.has(i):
			continue
		var p: Variant = polys_old[i]
		if not (p is PackedInt32Array) or (p as PackedInt32Array).size() != 3:
			continue
		for v in (p as PackedInt32Array):
			if sel_verts.has(v):
				need_dup[v] = true

	if need_dup.is_empty():
		return false  # selection is already fully detached

	# Build duplicate vertices and the old→new index map for selected faces.
	var new_pts: PackedVector2Array = pts_old.duplicate()
	var new_colors: PackedColorArray = colors_old.duplicate()
	var new_uvs: PackedVector2Array = uvs_old.duplicate()
	var dup_map: Dictionary = {}
	for v in need_dup.keys():
		var idx: int = v
		dup_map[idx] = new_pts.size()
		new_pts.push_back(pts_old[idx])
		new_colors.push_back(colors_old[idx] if idx < colors_old.size() else default_color)
		if uvs_old.size() > 0:
			new_uvs.push_back(uvs_old[idx] if idx < uvs_old.size() else Vector2.ZERO)

	# Rebuild polygon entries: remap boundary vertices only in selected entries.
	var new_polys: Array = []
	var new_groups := PackedInt32Array()
	for i in polys_old.size():
		var p: Variant = polys_old[i]
		if sel_entry_set.has(i) and (p is PackedInt32Array) and (p as PackedInt32Array).size() == 3:
			var nt := PackedInt32Array()
			for v in (p as PackedInt32Array):
				nt.push_back(dup_map.get(v, v))
			new_polys.append(nt)
		else:
			new_polys.append(p if not (p is PackedInt32Array) else (p as PackedInt32Array).duplicate())
		new_groups.append(session.group_of_entry(i))

	var ur: EditorUndoRedoManager = session.undo_redo
	var action_name := "PolyPlus: Rip Faces"
	ur.create_action(action_name)
	session.stage_polygon_change(ur, new_pts, pts_old)
	session.stage_vertex_colors_change(ur, new_colors, colors_old)
	if uvs_old.size() > 0:
		session.stage_uv_change(ur, new_uvs, uvs_old)
	session.stage_polygons_change(ur, new_polys, polys_old, session.layer_kind, session.layer_kind, false, new_groups)
	ur.commit_action()
	session.notify_polygon_mutated(action_name)
	return true


