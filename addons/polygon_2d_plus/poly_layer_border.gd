@tool
extends RefCounted
class_name PolyLayerBorder

# Tessellates a crisp, sharp EXTERNAL border (outward miter stroke) for a closed
# outline. Shared by the runtime mesh path (`PolyArtToMesh.build_render_plan`) and
# the editor's filled preview (`canvas_view.gd`) so both draw identical geometry.
#
# Per edge: the edge is offset outward by `width` into a quad → 2 triangles.
# Per convex corner: the two offset edges are joined at the miter apex (the point
# where their offset lines meet) → 2 triangles ("the point against the corner,
# linked to each connecting edge"). Only a near-fold-back (≈180°) corner past
# MITER_LIMIT bevels to a single triangle; every normal sharp corner keeps its
# point. Concave corners need no wedge (the edge quads already overlap there).
# Winding is detected per-loop so "outward" is always away from the interior.
# Border verts carry the flat border colour; they ride on ARRAY_COLOR like the
# art's own vertices.
#
# Polygon layers are already closed loops. Blender layers are triangle groups, so
# their silhouette is the set of boundary edges (used by exactly one triangle)
# stitched into ordered loops — `boundary_loops()`. Under Mirror Mode the baked
# right-half entries are processed too, so the border appears on both halves.

const _EPS := 0.0001
# Generous miter cap: 1/cos(half-angle). 24 ≈ keeps a point down to ~5° interior
# angles; only a near-degenerate fold-back bevels. Sharp art tips stay pointed.
const MITER_LIMIT := 24.0
# World-pixels: a vertex within this of the mirror axis counts as on-axis (matches
# MirrorNormalize.EPS).
const AXIS_EPS := 0.5


# Border geometry for ONE closed loop (indices into `polygon`).
# Returns { verts:PackedVector2Array, colors:PackedColorArray,
#           uvs:PackedVector2Array, indices:PackedInt32Array }.
# `mirror_axis` (finite → Mirror Mode on): the part of the stroke that overhangs
# the axis is CUT AWAY along a clean vertical line (proper half-plane clip), so a
# one-sided loop's border ends flush at the seam instead of poking across. The
# kept side keeps its exact mitered shape (no squash); a loop that legitimately
# spans the axis (self-mirror geometry) is left whole.
static func build_loop_border(polygon: PackedVector2Array, loop: PackedInt32Array,
		width: float, color: Color, mirror_axis: float = NAN) -> Dictionary:
	var out := _empty()
	if width <= 0.0 or loop.size() < 3:
		return out

	# Resolve loop to points, dropping degenerate (coincident) consecutive verts.
	var pts := PackedVector2Array()
	for idx in loop:
		if idx < 0 or idx >= polygon.size():
			continue
		var p: Vector2 = polygon[idx]
		if pts.is_empty() or pts[pts.size() - 1].distance_to(p) > _EPS:
			pts.push_back(p)
	if pts.size() >= 2 and pts[0].distance_to(pts[pts.size() - 1]) <= _EPS:
		pts.remove_at(pts.size() - 1)   # outline may repeat the first point
	var n := pts.size()
	if n < 3:
		return out

	# Outward sign: pick the base normal rotation, then test one offset midpoint
	# against the polygon. is_point_in_polygon is convention-proof (works under
	# Godot's Y-down canvas regardless of CW/CCW authoring).
	var wind_sign := 1.0
	var e0: Vector2 = (pts[1] - pts[0]).normalized()
	var base0 := Vector2(e0.y, -e0.x)
	var mid: Vector2 = (pts[0] + pts[1]) * 0.5 + base0 * maxf(width * 0.25, 0.01)
	if Geometry2D.is_point_in_polygon(mid, pts):
		wind_sign = -1.0

	# Precompute per-edge unit directions and outward normals.
	var dirs := PackedVector2Array()
	var norms := PackedVector2Array()
	dirs.resize(n)
	norms.resize(n)
	for i in n:
		var d: Vector2 = (pts[(i + 1) % n] - pts[i]).normalized()
		dirs[i] = d
		norms[i] = Vector2(d.y, -d.x) * wind_sign   # outward

	# Edge bands: each edge → quad (2 triangles).
	for i in n:
		var a: Vector2 = pts[i]
		var b: Vector2 = pts[(i + 1) % n]
		var nrm: Vector2 = norms[i]
		_push_tri(out, a, b, b + nrm * width, color)
		_push_tri(out, a, b + nrm * width, a + nrm * width, color)

	# Corner wedges at each vertex, between incoming edge (i-1) and outgoing edge i.
	for i in n:
		var prev: int = (i - 1 + n) % n
		var turn: float = dirs[prev].cross(dirs[i])
		if absf(turn) < _EPS:
			continue   # straight — offset edges already meet, no corner
		if wind_sign * turn <= 0.0:
			continue   # concave — edge quads already overlap, skip
		var p: Vector2 = pts[i]
		var n_prev: Vector2 = norms[prev]
		var n_next: Vector2 = norms[i]
		var b_prev: Vector2 = p + n_prev * width   # outer end of incoming edge
		var a_next: Vector2 = p + n_next * width    # outer start of outgoing edge
		var denom: float = 1.0 + n_prev.dot(n_next)
		# Miter length factor = 1/|cos(half-angle)| = 1/sqrt(denom/2).
		if denom <= _EPS or (1.0 / sqrt(maxf(denom * 0.5, _EPS))) > MITER_LIMIT:
			_push_tri(out, p, b_prev, a_next, color)   # near fold-back → bevel
		else:
			var m: Vector2 = p + (n_prev + n_next) / denom * width   # miter apex
			_push_tri(out, p, b_prev, m, color)
			_push_tri(out, p, m, a_next, color)

	if not is_nan(mirror_axis):
		out = _clip_one_sided(out, pts, mirror_axis)
	return out


# Cut away the part of the border that overhangs the mirror axis, keeping the
# loop's own side. The side is decided from the source points (strictly-left →
# keep x ≤ axis; strictly-right → keep x ≥ axis; a loop spanning the axis is kept
# whole). Each border triangle is clipped against the vertical half-plane
# (Sutherland-Hodgman) and the kept polygon fan-triangulated — the retained part
# is exact (no distortion), the cut is a clean vertical edge on the axis.
static func _clip_one_sided(geo: Dictionary, pts: PackedVector2Array, axis: float) -> Dictionary:
	var has_left := false
	var has_right := false
	for p in pts:
		if p.x < axis - AXIS_EPS:
			has_left = true
		elif p.x > axis + AXIS_EPS:
			has_right = true
	if has_left == has_right:
		return geo   # spans the axis (or empty) → keep the whole border
	var keep_left := has_left
	var verts: PackedVector2Array = geo.verts
	var cols: PackedColorArray = geo.colors
	var out := _empty()
	var i := 0
	while i + 3 <= verts.size():
		var col: Color = cols[i] if i < cols.size() else Color.BLACK
		var poly := _clip_tri_halfplane(verts[i], verts[i + 1], verts[i + 2], axis, keep_left)
		var j := 1
		while j + 1 < poly.size():
			_push_tri(out, poly[0], poly[j], poly[j + 1], col)
			j += 1
		i += 3
	return out


# Clip a triangle to the vertical half-plane (x ≤ axis if keep_left else x ≥ axis).
# Returns the kept polygon's vertices in order (0..4 points); empty if fully cut.
static func _clip_tri_halfplane(a: Vector2, b: Vector2, c: Vector2, axis: float, keep_left: bool) -> Array:
	var poly := [a, b, c]
	var out: Array = []
	for k in 3:
		var cur: Vector2 = poly[k]
		var nxt: Vector2 = poly[(k + 1) % 3]
		var cur_in: bool = (cur.x <= axis) if keep_left else (cur.x >= axis)
		var nxt_in: bool = (nxt.x <= axis) if keep_left else (nxt.x >= axis)
		if cur_in:
			out.append(cur)
		if cur_in != nxt_in:
			var dx: float = nxt.x - cur.x
			var t: float = (axis - cur.x) / dx if absf(dx) > _EPS else 0.0
			out.append(Vector2(axis, cur.y + t * (nxt.y - cur.y)))
	return out


# Ordered boundary loops of a Blender triangle group. `triangles` is an Array of
# 3-vertex PackedInt32Array. Returns Array[PackedInt32Array] of vertex-index loops
# (the silhouette edges — used by exactly one triangle — stitched into cycles).
static func boundary_loops(triangles: Array) -> Array:
	var counts := {}     # "lo_hi" -> use count
	var pair := {}       # "lo_hi" -> Vector2i(lo, hi)
	for t in triangles:
		var tri: PackedInt32Array = t
		if tri.size() != 3:
			continue
		for e in 3:
			var lo: int = mini(tri[e], tri[(e + 1) % 3])
			var hi: int = maxi(tri[e], tri[(e + 1) % 3])
			var key := "%d_%d" % [lo, hi]
			counts[key] = int(counts.get(key, 0)) + 1
			pair[key] = Vector2i(lo, hi)
	var segs := PackedInt32Array()
	for key in counts:
		if int(counts[key]) == 1:
			var p: Vector2i = pair[key]
			segs.push_back(p.x)
			segs.push_back(p.y)
	return stitch_segments(segs)


# Stitch undirected edges (flat [a0,b0,a1,b1,…]) into ordered closed loops.
static func stitch_segments(segments: PackedInt32Array) -> Array:
	var adj := {}        # vertex -> Array of [neighbor, edge_id]
	var edges := []      # Array of Vector2i(a, b)
	var i := 0
	while i + 1 < segments.size():
		var a: int = segments[i]
		var b: int = segments[i + 1]
		i += 2
		var eid: int = edges.size()
		edges.append(Vector2i(a, b))
		if not adj.has(a):
			adj[a] = []
		if not adj.has(b):
			adj[b] = []
		adj[a].append([b, eid])
		adj[b].append([a, eid])
	var used := {}
	var loops := []
	for start in edges.size():
		if used.has(start):
			continue
		var e: Vector2i = edges[start]
		used[start] = true
		var loop := PackedInt32Array([e.x, e.y])
		var cur: int = e.y
		while true:
			var nxt := -1
			for nb in adj.get(cur, []):
				if not used.has(nb[1]):
					nxt = nb[0]
					used[nb[1]] = true
					break
			if nxt < 0 or nxt == loop[0]:
				break
			loop.push_back(nxt)
			cur = nxt
		if loop.size() >= 3:
			loops.append(loop)
	return loops


# Concatenate the borders of every enabled layer style on `art` into one geometry
# set (fresh verts; ARRAY_COLOR carries the per-layer border colour). Handles
# Polygon and Blender layers, and Mirror Mode (the baked right-half entries are
# bordered from their own outlines; Blender groups span both halves at once).
# Border geometry for a single named layer. Used by PolyArtToMesh to interleave
# each layer's border with its fill in Z order instead of one combined mesh.
static func build_single_layer_border(art: Resource, layer_kind: int, layer_name: String) -> Dictionary:
	var out := _empty()
	if art == null:
		return out
	var style = art.find_layer_border(layer_kind, layer_name)
	if style == null or not style.enabled or style.width <= 0.0:
		return out
	var polygon: PackedVector2Array = art.polygon
	if polygon.is_empty():
		return out
	var mirror_on: bool = bool(art.mirror_enabled)
	var axis: float = float(art.mirror_axis_x)
	var clip: float = axis if mirror_on else NAN
	if layer_kind == PolyPlusRegion.LAYER_KIND_POLYGON:
		var names: Array = art.polygon_layer_names
		var auth_pos := 0
		var found_auth := false
		for entry in art.polygon_layers:
			var loop: PackedInt32Array = entry
			var is_mirror: bool = mirror_on and _is_mirror_outline(polygon, loop, axis)
			if not is_mirror:
				var nm: String = String(names[auth_pos]) if auth_pos < names.size() and String(names[auth_pos]) != "" else "Polygon #%d" % auth_pos
				auth_pos += 1
				found_auth = (nm == layer_name)
			if found_auth:
				_append(out, build_loop_border(polygon, loop, style.width, style.color, clip))
	else:  # BLENDER
		var g: int = (art.blender_layer_names as Array).find(layer_name)
		if g < 0:
			return out
		var groups: PackedInt32Array = art.blender_layer_groups
		var tris := []
		for idx in (art.blender_layer as Array).size():
			var grp: int = groups[idx] if idx < groups.size() else 0
			if grp != g:
				continue
			var tri: PackedInt32Array = art.blender_layer[idx]
			if tri.size() >= 3:
				tris.append(tri)
		for loop in boundary_loops(tris):
			_append(out, build_loop_border(polygon, loop, style.width, style.color, clip))
	return out


static func build_art_border(art: Resource) -> Dictionary:
	var out := _empty()
	if art == null:
		return out
	var polygon: PackedVector2Array = art.polygon
	if polygon.is_empty():
		return out
	var mirror_on: bool = bool(art.mirror_enabled)
	var axis: float = float(art.mirror_axis_x)
	var clip: float = axis if mirror_on else NAN

	# --- Polygon layers: one border per entry (authoritative + baked mirror).
	# A mirror entry immediately follows its authoritative source, so we carry the
	# last authoritative style forward to it.
	var names: Array = art.polygon_layer_names
	var auth_pos := 0
	var last_style: PolyPlusLayerBorder = null
	for entry in art.polygon_layers:
		var loop: PackedInt32Array = entry
		var style: PolyPlusLayerBorder
		if mirror_on and _is_mirror_outline(polygon, loop, axis):
			style = last_style
		else:
			var nm: String = String(names[auth_pos]) if auth_pos < names.size() and String(names[auth_pos]) != "" else "Polygon #%d" % auth_pos
			auth_pos += 1
			style = art.find_layer_border(PolyPlusRegion.LAYER_KIND_POLYGON, nm)
			last_style = style
		if style != null and style.enabled and style.width > 0.0:
			_append(out, build_loop_border(polygon, loop, style.width, style.color, clip))

	# --- Blender layers: silhouette of ALL the group's triangles (both halves).
	var groups: PackedInt32Array = art.blender_layer_groups
	for style in art.layer_borders:
		if style == null or not style.enabled or style.width <= 0.0:
			continue
		if style.layer_kind != PolyPlusRegion.LAYER_KIND_BLENDER:
			continue
		var g: int = (art.blender_layer_names as Array).find(style.layer_name)
		if g < 0:
			continue
		var tris := []
		for idx in (art.blender_layer as Array).size():
			var grp: int = groups[idx] if idx < groups.size() else 0
			if grp != g:
				continue
			var tri: PackedInt32Array = art.blender_layer[idx]
			if tri.size() >= 3:
				tris.append(tri)
		for loop in boundary_loops(tris):
			_append(out, build_loop_border(polygon, loop, style.width, style.color, clip))
	return out


# True iff every vertex of the loop is on the axis or strictly to its right (with
# at least one strictly right) — i.e. a read-only baked mirror copy. Mirrors
# EditSession.is_mirror_entry without needing a live session.
static func _is_mirror_outline(polygon: PackedVector2Array, loop: PackedInt32Array, axis: float) -> bool:
	var any_right := false
	for vi in loop:
		if vi < 0 or vi >= polygon.size():
			continue
		var dx: float = polygon[vi].x - axis
		if dx < -AXIS_EPS:
			return false
		if dx > AXIS_EPS:
			any_right = true
	return any_right


static func _empty() -> Dictionary:
	return { "verts": PackedVector2Array(), "colors": PackedColorArray(),
		"uvs": PackedVector2Array(), "indices": PackedInt32Array() }


static func _push_tri(out: Dictionary, a: Vector2, b: Vector2, c: Vector2, color: Color) -> void:
	var base: int = (out.verts as PackedVector2Array).size()
	out.verts.push_back(a)
	out.verts.push_back(b)
	out.verts.push_back(c)
	out.colors.push_back(color)
	out.colors.push_back(color)
	out.colors.push_back(color)
	out.uvs.push_back(Vector2.ZERO)
	out.uvs.push_back(Vector2.ZERO)
	out.uvs.push_back(Vector2.ZERO)
	out.indices.push_back(base)
	out.indices.push_back(base + 1)
	out.indices.push_back(base + 2)


static func _append(dst: Dictionary, src: Dictionary) -> void:
	var base: int = (dst.verts as PackedVector2Array).size()
	dst.verts.append_array(src.verts)
	dst.colors.append_array(src.colors)
	dst.uvs.append_array(src.uvs)
	for i in (src.indices as PackedInt32Array):
		dst.indices.push_back(base + i)
