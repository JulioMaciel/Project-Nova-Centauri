@tool
extends RefCounted

# Geometry operations for the toolbar action buttons.
# Each entry point returns true on success (action committed to undo_redo) and
# false when there was nothing to do.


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


# ---- Face-mode Delete: drop selected triangles, then clean orphans ------

static func remove_selected_faces(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null:
		return false
	if session.edit_mode != session.MODE_FACE:
		return false
	if session.selected_faces.is_empty():
		return false

	# Translate cache face-indices back to polygons-entry indices via the
	# face_entry provenance map (Stage 3). Restrict to Tri-tagged entries —
	# Remove Tri shouldn't drop Poly outlines (those have a dedicated path).
	var polys_old: Array = node.polygons
	var old_kind: PackedByteArray = session.layer_kind
	var entries_to_drop: Dictionary = {}
	for f in session.selected_faces:
		var entry_idx: int = session.layer_for_face(int(f))
		if entry_idx < 0 or entry_idx >= polys_old.size():
			continue
		if entry_idx < old_kind.size() and old_kind[entry_idx] != session.LAYER_KIND_TRI:
			continue
		entries_to_drop[entry_idx] = true
	if entries_to_drop.is_empty():
		return false

	# Build the new polygons + layer_kind arrays by skipping dropped indices.
	var polys_new: Array = []
	var new_kind := PackedByteArray()
	for i in polys_old.size():
		if entries_to_drop.has(i):
			continue
		polys_new.append(polys_old[i])
		if i < old_kind.size():
			new_kind.append(old_kind[i])
		else:
			# Defensive: length-infer if the kind meta drifted.
			var entry: Variant = polys_old[i]
			var sz: int = (entry as PackedInt32Array).size() if entry is PackedInt32Array else 0
			new_kind.append(session.LAYER_KIND_TRI if sz == 3 else session.LAYER_KIND_POLY)

	# Tri-only path: drop orphan vertices left behind by the removed
	# triangles (matches the old behaviour for Triangle Bag nodes).
	var pts_old: PackedVector2Array = node.polygon
	var colors_old: PackedColorArray = node.vertex_colors
	var uvs_old: PackedVector2Array = node.uv
	var pts_new: PackedVector2Array = pts_old
	var colors_new: PackedColorArray = colors_old
	var uvs_new: PackedVector2Array = uvs_old

	if session.is_triangle_bag():
		var compact_result := _compact_using_polys(pts_old, colors_old, uvs_old, polys_new)
		pts_new = compact_result.pts
		colors_new = compact_result.colors
		uvs_new = compact_result.uvs
		polys_new = compact_result.polys

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Remove Triangles")
	ur.add_do_property(node, "polygon", pts_new)
	ur.add_do_property(node, "vertex_colors", colors_new)
	ur.add_do_property(node, "polygons", polys_new)
	if uvs_old.size() > 0:
		ur.add_do_property(node, "uv", uvs_new)
	ur.add_undo_property(node, "polygon", pts_old)
	ur.add_undo_property(node, "vertex_colors", colors_old)
	ur.add_undo_property(node, "polygons", polys_old)
	if uvs_old.size() > 0:
		ur.add_undo_property(node, "uv", uvs_old)
	# layer_kind is part of the same undo step so undo/redo doesn't leave
	# `polygons` and the kind meta drifting apart.
	ur.add_do_method(node, "set_meta", "polygon2d_pp_layer_kind", new_kind)
	ur.add_undo_method(node, "set_meta", "polygon2d_pp_layer_kind", old_kind)
	ur.commit_action()
	session.clear_selection()
	session.notify_polygon_mutated()
	return true


# ---- Compact: drop orphan vertices (Triangle Bag only) -----------------

static func compact(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null or not session.is_triangle_bag():
		return false
	var pts_old: PackedVector2Array = node.polygon
	var polys_old: Array = node.polygons
	var compact_result := _compact_using_polys(pts_old, node.vertex_colors, node.uv, polys_old)
	if compact_result.pts.size() == pts_old.size():
		return false  # nothing orphan

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Compact Vertices")
	ur.add_do_property(node, "polygon", compact_result.pts)
	ur.add_do_property(node, "vertex_colors", compact_result.colors)
	ur.add_do_property(node, "polygons", compact_result.polys)
	if node.uv.size() > 0:
		ur.add_do_property(node, "uv", compact_result.uvs)
	ur.add_undo_property(node, "polygon", pts_old)
	ur.add_undo_property(node, "vertex_colors", node.vertex_colors)
	ur.add_undo_property(node, "polygons", polys_old)
	if node.uv.size() > 0:
		ur.add_undo_property(node, "uv", node.uv)
	ur.commit_action()
	session.clear_selection()
	session.notify_polygon_mutated()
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
	return {"pts": new_pts, "colors": new_colors, "uvs": new_uvs, "polys": new_polys}


# ---- Triangle Cut: each triangle gets its own vertex copies --------------
# Rebuilds polygon + polygons so no two triangles share a vertex. Useful for
# per-face color editing (each face's verts can be painted independently).
static func triangle_cut(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null or not session.is_triangle_bag():
		return false
	var pts_old: PackedVector2Array = node.polygon
	var colors_old: PackedColorArray = node.vertex_colors
	var uvs_old: PackedVector2Array = node.uv
	var polys_old: Array = node.polygons
	var default_color: Color = node.color

	var new_pts := PackedVector2Array()
	var new_colors := PackedColorArray()
	var new_uvs := PackedVector2Array()
	var new_polys: Array = []

	for p in polys_old:
		if not (p is PackedInt32Array) or p.size() != 3:
			continue
		var t := PackedInt32Array()
		for v in p:
			if v < 0 or v >= pts_old.size():
				continue
			t.push_back(new_pts.size())
			new_pts.push_back(pts_old[v])
			if v < colors_old.size():
				new_colors.push_back(colors_old[v])
			else:
				new_colors.push_back(default_color)
			if uvs_old.size() > 0:
				new_uvs.push_back(uvs_old[v] if v < uvs_old.size() else Vector2.ZERO)
		if t.size() == 3:
			new_polys.append(t)

	if new_pts.size() == pts_old.size() and new_polys.size() == polys_old.size():
		# No sharing existed — nothing to do.
		return false

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Triangle Cut")
	ur.add_do_property(node, "polygon", new_pts)
	ur.add_do_property(node, "vertex_colors", new_colors)
	ur.add_do_property(node, "polygons", new_polys)
	if uvs_old.size() > 0:
		ur.add_do_property(node, "uv", new_uvs)
	ur.add_undo_property(node, "polygon", pts_old)
	ur.add_undo_property(node, "vertex_colors", colors_old)
	ur.add_undo_property(node, "polygons", polys_old)
	if uvs_old.size() > 0:
		ur.add_undo_property(node, "uv", uvs_old)
	ur.commit_action()
	session.clear_selection()
	session.notify_polygon_mutated()
	return true


# ---- Merge Vertices: collapse selected verts into a single shared vertex --
# Average position becomes the new shared position. Triangle references are
# rewritten; any triangle that collapses to a degenerate (2 or 3 identical
# vertex indices) is dropped.
static func merge_selected_verts(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null:
		return false
	if session.edit_mode != session.MODE_VERTEX:
		return false
	var sel: PackedInt32Array = session.selected_vertices
	if sel.size() < 2:
		return false

	var pts_old: PackedVector2Array = node.polygon
	var n: int = pts_old.size()
	var colors_old: PackedColorArray = node.vertex_colors
	var uvs_old: PackedVector2Array = node.uv
	var polys_old: Array = node.polygons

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
	for p in polys_old:
		if not (p is PackedInt32Array):
			continue
		if p.size() != 3:
			new_polys.append(p.duplicate())
			continue
		var nt := PackedInt32Array([remap[p[0]], remap[p[1]], remap[p[2]]])
		if nt[0] == nt[1] or nt[1] == nt[2] or nt[0] == nt[2]:
			continue  # degenerate, drop
		new_polys.append(nt)

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Merge Vertices")
	ur.add_do_property(node, "polygon", new_pts)
	ur.add_do_property(node, "vertex_colors", new_colors)
	ur.add_do_property(node, "polygons", new_polys)
	if uvs_old.size() > 0:
		ur.add_do_property(node, "uv", new_uvs)
	ur.add_undo_property(node, "polygon", pts_old)
	ur.add_undo_property(node, "vertex_colors", colors_old)
	ur.add_undo_property(node, "polygons", polys_old)
	if uvs_old.size() > 0:
		ur.add_undo_property(node, "uv", uvs_old)
	ur.commit_action()
	session.clear_selection()
	session.notify_polygon_mutated()
	return true


# ---- Split Vertices: per selected vertex, give each referencing triangle
# its own copy. The first triangle keeps the original index; subsequent ones
# get a fresh duplicate.
static func split_selected_verts(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null or not session.is_triangle_bag():
		return false
	if session.edit_mode != session.MODE_VERTEX:
		return false
	var sel: PackedInt32Array = session.selected_vertices
	if sel.is_empty():
		return false

	var pts_old: PackedVector2Array = node.polygon
	var colors_old: PackedColorArray = node.vertex_colors
	var uvs_old: PackedVector2Array = node.uv
	var polys_old: Array = node.polygons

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
	ur.create_action("PolyPlus: Split Vertices")
	ur.add_do_property(node, "polygon", new_pts)
	ur.add_do_property(node, "vertex_colors", new_colors)
	ur.add_do_property(node, "polygons", new_polys)
	if uvs_old.size() > 0:
		ur.add_do_property(node, "uv", new_uvs)
	ur.add_undo_property(node, "polygon", pts_old)
	ur.add_undo_property(node, "vertex_colors", colors_old)
	ur.add_undo_property(node, "polygons", polys_old)
	if uvs_old.size() > 0:
		ur.add_undo_property(node, "uv", uvs_old)
	ur.commit_action()
	session.notify_polygon_mutated()
	return true


# ---- Fill from Edges (3 connected selected edges → 1 new triangle) -------
# Selected edges must form a closed triangle: 3 unique vertices, each appearing
# in exactly 2 of the 3 edges.
static func fill_triangle_from_edges(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null or not session.is_triangle_bag():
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
	var polys_old: Array = node.polygons
	var polys_new: Array = polys_old.duplicate()
	polys_new.append(PackedInt32Array([verts[0], verts[1], verts[2]]))

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Fill Triangle from Edges")
	ur.add_do_property(node, "polygons", polys_new)
	ur.add_undo_property(node, "polygons", polys_old)
	ur.commit_action()
	session.notify_polygon_mutated()
	return true


# ---- Fill from Vertices (3 selected verts → 1 new triangle, Triangle Bag) -

static func fill_triangle_from_verts(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null or not session.is_triangle_bag():
		return false
	if session.edit_mode != session.MODE_VERTEX:
		return false
	if session.selected_vertices.size() != 3:
		return false
	var verts: PackedInt32Array = session.selected_vertices
	var polys_old: Array = node.polygons
	var polys_new: Array = polys_old.duplicate()
	polys_new.append(PackedInt32Array([verts[0], verts[1], verts[2]]))

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Fill Triangle from 3 Verts")
	ur.add_do_property(node, "polygons", polys_new)
	ur.add_undo_property(node, "polygons", polys_old)
	ur.commit_action()
	session.notify_polygon_mutated()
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
	var node: Polygon2D = session.edited_node
	if node == null:
		return false
	if session.edit_mode != session.MODE_EDGE:
		return false
	var sel: PackedInt32Array = session.selected_edges
	if sel.is_empty():
		return false

	var pts_old: PackedVector2Array = node.polygon
	var colors_old: PackedColorArray = node.vertex_colors
	var uvs_old: PackedVector2Array = node.uv
	var polys_old: Array = node.polygons
	var default_color: Color = node.color

	if session.is_triangle_bag():
		return _subdivide_triangle_bag(session, node, pts_old, colors_old, uvs_old, polys_old, default_color, sel)
	return _subdivide_outline(session, node, pts_old, colors_old, uvs_old, default_color, sel)


static func _subdivide_triangle_bag(session, node, pts_old, colors_old, uvs_old, polys_old, default_color, sel) -> bool:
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

	# Re-emit triangles, splitting per the subdivided-edge mask.
	var new_polys: Array = []
	for poly in polys_old:
		if not (poly is PackedInt32Array) or poly.size() != 3:
			if poly is PackedInt32Array:
				new_polys.append(poly.duplicate())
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

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Subdivide Edges")
	ur.add_do_property(node, "polygon", new_pts)
	ur.add_do_property(node, "vertex_colors", new_colors)
	ur.add_do_property(node, "polygons", new_polys)
	if have_uvs:
		ur.add_do_property(node, "uv", new_uvs)
	ur.add_undo_property(node, "polygon", pts_old)
	ur.add_undo_property(node, "vertex_colors", colors_old)
	ur.add_undo_property(node, "polygons", polys_old)
	if have_uvs:
		ur.add_undo_property(node, "uv", uvs_old)
	ur.commit_action()
	session.notify_polygon_mutated()
	return true


static func _subdivide_outline(session, node, pts_old, colors_old, uvs_old, default_color, sel) -> bool:
	# Outline mode: insert midpoints into the polygon array between consecutive
	# verts. Inner triangulation edges in the selection are skipped.
	var n: int = pts_old.size()
	if n < 2:
		return false
	var to_insert: Array = []  # each: {"after": int, "midpoint": Vector2, "src_a": int, "src_b": int}
	for e in sel:
		if e < 0 or e >= session.edge_count():
			continue
		if not session.is_outline_edge(e):
			continue
		var ep: Vector2i = session.edge_endpoints(e)
		var a: int = ep.x
		var b: int = ep.y
		var src_a: int
		var src_b: int
		if (a + 1) % n == b:
			src_a = a
			src_b = b
		elif (b + 1) % n == a:
			src_a = b
			src_b = a
		else:
			continue
		to_insert.append({"after": src_a, "midpoint": (pts_old[src_a] + pts_old[src_b]) * 0.5, "src_a": src_a, "src_b": src_b})
	if to_insert.is_empty():
		return false
	# Insert in descending order so earlier insertions don't shift later ones.
	to_insert.sort_custom(func(x, y): return int(x.after) > int(y.after))

	var new_pts: PackedVector2Array = pts_old.duplicate()
	var new_colors: PackedColorArray = colors_old.duplicate()
	var new_uvs: PackedVector2Array = uvs_old.duplicate()
	var have_uvs: bool = uvs_old.size() > 0
	var has_explicit_colors: bool = colors_old.size() == n

	for ins in to_insert:
		var idx: int = int(ins.after) + 1
		new_pts.insert(idx, ins.midpoint)
		if has_explicit_colors:
			var src_a: int = int(ins.src_a)
			var src_b: int = int(ins.src_b)
			var ca: Color = colors_old[src_a] if src_a < colors_old.size() else default_color
			var cb: Color = colors_old[src_b] if src_b < colors_old.size() else default_color
			new_colors.insert(idx, ca.lerp(cb, 0.5))
		if have_uvs:
			var src_au: int = int(ins.src_a)
			var src_bu: int = int(ins.src_b)
			var ua: Vector2 = uvs_old[src_au] if src_au < uvs_old.size() else Vector2.ZERO
			var ub: Vector2 = uvs_old[src_bu] if src_bu < uvs_old.size() else Vector2.ZERO
			new_uvs.insert(idx, (ua + ub) * 0.5)

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Subdivide Edges")
	ur.add_do_property(node, "polygon", new_pts)
	ur.add_undo_property(node, "polygon", pts_old)
	if has_explicit_colors:
		ur.add_do_property(node, "vertex_colors", new_colors)
		ur.add_undo_property(node, "vertex_colors", colors_old)
	if have_uvs:
		ur.add_do_property(node, "uv", new_uvs)
		ur.add_undo_property(node, "uv", uvs_old)
	ur.commit_action()
	session.notify_polygon_mutated()
	return true


# ---- Test Seamless: duplicate polygon in a 3×3 grid to preview tiling ----
static func test_seamless(session) -> bool:
	var node: Polygon2D = session.edited_node
	if node == null or not session.is_triangle_bag():
		return false
	var pts_old: PackedVector2Array = node.polygon
	if pts_old.is_empty():
		return false
	var polys_old: Array = node.polygons
	var colors_old: PackedColorArray = node.vertex_colors
	var uvs_old: PackedVector2Array = node.uv
	var default_color: Color = node.color
	var frame: float = float(session.frame_size)

	var new_pts: PackedVector2Array = pts_old.duplicate()
	var new_colors: PackedColorArray = colors_old.duplicate()
	var new_uvs: PackedVector2Array = uvs_old.duplicate()
	var new_polys: Array = polys_old.duplicate()

	# Ensure colors and uvs sized to match new vertex count after each batch.
	for dy in [-1, 0, 1]:
		for dx in [-1, 0, 1]:
			if dx == 0 and dy == 0:
				continue
			var offset := Vector2(float(dx) * frame, float(dy) * frame)
			var base_idx: int = new_pts.size()
			for i in pts_old.size():
				new_pts.push_back(pts_old[i] + offset)
				if i < colors_old.size():
					new_colors.push_back(colors_old[i])
				else:
					new_colors.push_back(default_color)
				if uvs_old.size() > 0:
					new_uvs.push_back(uvs_old[i] if i < uvs_old.size() else Vector2.ZERO)
			for bp in polys_old:
				if bp is PackedInt32Array and bp.size() == 3:
					new_polys.append(PackedInt32Array([
						bp[0] + base_idx, bp[1] + base_idx, bp[2] + base_idx
					]))

	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Test Seamless")
	ur.add_do_property(node, "polygon", new_pts)
	ur.add_do_property(node, "vertex_colors", new_colors)
	ur.add_do_property(node, "polygons", new_polys)
	if uvs_old.size() > 0:
		ur.add_do_property(node, "uv", new_uvs)
	ur.add_undo_property(node, "polygon", pts_old)
	ur.add_undo_property(node, "vertex_colors", colors_old)
	ur.add_undo_property(node, "polygons", polys_old)
	if uvs_old.size() > 0:
		ur.add_undo_property(node, "uv", uvs_old)
	ur.commit_action()
	session.notify_polygon_mutated()
	return true


# ---- Mirror Mode metadata persistence -----------------------------------

static func read_mirror_mode(node: Polygon2D) -> bool:
	if node == null:
		return false
	if not node.has_meta("polygon2d_mirror_mode"):
		return false
	return bool(node.get_meta("polygon2d_mirror_mode"))


static func read_mirror_axis_x(node: Polygon2D, default_value: float) -> float:
	if node == null:
		return default_value
	if not node.has_meta("polygon2d_mirror_axis_x"):
		return default_value
	return float(node.get_meta("polygon2d_mirror_axis_x"))


static func write_mirror_mode(session, enabled: bool) -> void:
	var node: Polygon2D = session.edited_node
	if node == null:
		return
	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Toggle Mirror Mode")
	ur.add_do_method(node, "set_meta", "polygon2d_mirror_mode", enabled)
	ur.add_undo_method(node, "set_meta", "polygon2d_mirror_mode", not enabled)
	ur.commit_action()


static func write_mirror_axis_x(session, axis_x: float) -> void:
	var node: Polygon2D = session.edited_node
	if node == null:
		return
	var prev := read_mirror_axis_x(node, axis_x)
	if is_equal_approx(prev, axis_x):
		return
	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action("PolyPlus: Set Mirror Axis X")
	ur.add_do_method(node, "set_meta", "polygon2d_mirror_axis_x", axis_x)
	ur.add_undo_method(node, "set_meta", "polygon2d_mirror_axis_x", prev)
	ur.commit_action()
