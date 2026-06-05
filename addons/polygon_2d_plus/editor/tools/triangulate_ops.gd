@tool
extends RefCounted

# Re-triangulate the boundary loop of an active blender layer group using
# Geometry2D.triangulate_polygon(). Replaces all triangles of the group with
# the new triangulation. Requires all vertices in the group to share the same
# vertex color (otherwise the interior vertices that get discarded would carry
# color information that cannot be preserved in a boundary-only triangulation).


## Re-triangulate the boundary loop of `group` in the session.
## Returns "" on success, or a human-readable error string on failure.
static func triangulate_layer(session: RefCounted, group: int) -> String:
	if not session.has_target():
		return "No art loaded."
	var polys: Array = session.current_polygons()
	var tris: Array[PackedInt32Array] = _collect_group_tris(session, group)
	if tris.is_empty():
		return "Active layer has no triangles."

	var all_verts: PackedInt32Array = _all_vertices(tris)
	var color_err: String = _check_uniform_color(session, all_verts)
	if color_err != "":
		return color_err

	var loops: Array[PackedInt32Array] = _extract_boundary_loops(tris)
	if loops.is_empty():
		return "Could not extract boundary loop (degenerate geometry)."

	var pts: PackedVector2Array = session.current_polygon()
	var new_tris: Array[PackedInt32Array] = []
	for loop: PackedInt32Array in loops:
		var batch: Array[PackedInt32Array] = _triangulate_loop(pts, loop)
		for t: PackedInt32Array in batch:
			new_tris.append(t)
	if new_tris.is_empty():
		return "Triangulation failed (degenerate loop)."

	var old_polys: Array = polys.duplicate(true)
	var old_kind: PackedByteArray = session.layer_kind.duplicate()

	# Build new flat polys: keep all non-group entries, append new tris.
	var new_polys: Array = []
	var new_kind := PackedByteArray()
	var new_groups := PackedInt32Array()

	# Collect the set of flat indices belonging to this group (for skipping).
	var group_entries: Dictionary = {}
	for i in polys.size():
		if session.group_of_entry(i) == group and not session.is_mirror_entry(i):
			group_entries[i] = true
		elif session.is_mirror_entry(i):
			# Also skip mirror copies of this group's entries (they'll be regenerated
			# by notify_polygon_mutated's mirror normalize).
			var mirror_group: int = -1
			if i < session.blender_group.size():
				mirror_group = session.blender_group[i]
			if mirror_group == group:
				group_entries[i] = true

	for i in polys.size():
		if group_entries.has(i):
			continue
		new_polys.append(polys[i])
		new_kind.append(session.LAYER_KIND_BLENDER)
		new_groups.append(session.group_of_entry(i))

	for t: PackedInt32Array in new_tris:
		new_polys.append(t)
		new_kind.append(session.LAYER_KIND_BLENDER)
		new_groups.append(group)

	var ur: EditorUndoRedoManager = session.undo_redo
	const ACTION := "PolyPlus: Triangulate Layer"
	ur.create_action(ACTION)
	session.stage_polygons_change(ur, new_polys, old_polys, new_kind, old_kind, false, new_groups)
	ur.commit_action()
	session.notify_polygon_mutated(ACTION)
	return ""


# Collect all non-mirror triangle entries for the given group.
static func _collect_group_tris(session: RefCounted, group: int) -> Array[PackedInt32Array]:
	var out: Array[PackedInt32Array] = []
	var polys: Array = session.current_polygons()
	for i in polys.size():
		if session.is_mirror_entry(i):
			continue
		if session.group_of_entry(i) != group:
			continue
		var entry: Variant = polys[i]
		if entry is PackedInt32Array and (entry as PackedInt32Array).size() == 3:
			out.append(entry)
	return out


# Gather all unique vertex indices referenced by the triangle list.
static func _all_vertices(tris: Array[PackedInt32Array]) -> PackedInt32Array:
	var seen: Dictionary = {}
	for t: PackedInt32Array in tris:
		for vi: int in t:
			seen[vi] = true
	var out := PackedInt32Array()
	for v in seen.keys():
		out.push_back(v)
	return out


# Check that all vertices share the same vertex color.
static func _check_uniform_color(session: RefCounted, verts: PackedInt32Array) -> String:
	if verts.is_empty():
		return ""
	var colors: PackedColorArray = session.current_vertex_colors()
	var ref_color: Color = colors[verts[0]] if verts[0] < colors.size() else Color.WHITE
	for vi: int in verts:
		var c: Color = colors[vi] if vi < colors.size() else Color.WHITE
		if c != ref_color:
			return "All vertices must share the same color to triangulate.\nUse Paint to unify colors first."
	return ""


# Extract ordered boundary loops from the triangle set.
# Returns one loop per connected boundary island (most shapes have exactly one).
# Each loop is an ordered PackedInt32Array of global vertex indices.
static func _extract_boundary_loops(tris: Array[PackedInt32Array]) -> Array[PackedInt32Array]:
	# Count each undirected edge across all triangles.
	var edge_count: Dictionary = {}
	var edge_verts: Dictionary = {}
	for t: PackedInt32Array in tris:
		for k: int in 3:
			var a: int = t[k]
			var b: int = t[(k + 1) % 3]
			var lo: int = mini(a, b)
			var hi: int = maxi(a, b)
			const K_FMT := "%d_%d"
			var key: String = K_FMT % [lo, hi]
			edge_count[key] = int(edge_count.get(key, 0)) + 1
			edge_verts[key] = Vector2i(lo, hi)

	# Boundary edges appear exactly once.
	var adj: Dictionary = {}
	for key: String in edge_count:
		if int(edge_count[key]) != 1:
			continue
		var p: Vector2i = edge_verts[key]
		var a: int = p.x
		var b: int = p.y
		var pa: PackedInt32Array = adj.get(a, PackedInt32Array())
		pa.push_back(b)
		adj[a] = pa
		var pb: PackedInt32Array = adj.get(b, PackedInt32Array())
		pb.push_back(a)
		adj[b] = pb

	if adj.is_empty():
		return []

	# Chain-walk boundary adjacency into ordered loops.
	var loops: Array[PackedInt32Array] = []
	var visited: Dictionary = {}
	for start_v: int in adj.keys():
		if visited.has(start_v):
			continue
		var loop := PackedInt32Array()
		var cur: int = start_v
		var prev: int = -1
		while true:
			if visited.has(cur):
				break
			visited[cur] = true
			loop.push_back(cur)
			var nbrs: PackedInt32Array = adj.get(cur, PackedInt32Array())
			var next: int = -1
			for nb: int in nbrs:
				if nb != prev and not visited.has(nb):
					next = nb
					break
			if next < 0:
				break
			prev = cur
			cur = next
		if loop.size() >= 3:
			loops.append(loop)
	return loops


# Triangulate one ordered boundary loop using Geometry2D.
# Returns a list of global-index triangles.
static func _triangulate_loop(pts: PackedVector2Array, loop: PackedInt32Array) -> Array[PackedInt32Array]:
	var out: Array[PackedInt32Array] = []
	var sub_pts := PackedVector2Array()
	for vi: int in loop:
		if vi >= 0 and vi < pts.size():
			sub_pts.push_back(pts[vi])
	if sub_pts.size() < 3:
		return out
	var local_tris: PackedInt32Array = Geometry2D.triangulate_polygon(sub_pts)
	var k: int = 0
	while k + 2 < local_tris.size():
		var li_a: int = local_tris[k]
		var li_b: int = local_tris[k + 1]
		var li_c: int = local_tris[k + 2]
		if li_a >= 0 and li_a < loop.size() \
				and li_b >= 0 and li_b < loop.size() \
				and li_c >= 0 and li_c < loop.size():
			out.append(PackedInt32Array([loop[li_a], loop[li_b], loop[li_c]]))
		k += 3
	return out
