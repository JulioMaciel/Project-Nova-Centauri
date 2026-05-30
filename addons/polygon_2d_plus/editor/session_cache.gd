@tool
extends RefCounted

# Geometry cache derived from the art resource. Rebuilt by EditSession on
# set_resource and notify_polygon_mutated. Holds the flat edge/face arrays
# that canvas_view and tool scripts query every frame.
#
# Edges are stored as flat pairs: edges[2*i], edges[2*i+1] are the endpoints
# of edge i. Faces as flat triples: faces[3*i .. 3*i+2] are vertex indices.

const LAYER_KIND_BLENDER := 0
const LAYER_KIND_POLYGON := 1

# World-pixels: matches MirrorNormalize.EPS. A vertex within this of the axis
# counts as on-axis when classifying right-half mirror entries.
const MIRROR_EPS := 0.5

var edges: PackedInt32Array = PackedInt32Array()
# edge_is_outline[e] is 1 iff edge e is on the boundary of at least one layer
# (a Blender triangle side or a Polygon-layer outline-loop segment); 0 iff it
# is only a triangulation diagonal. The "Show inner edges" toggle gates
# rendering/hit-test of bytes with value 0.
var edge_is_outline: PackedByteArray = PackedByteArray()
var faces: PackedInt32Array = PackedInt32Array()
# Per-element provenance: face_entry[f] / edge_entry[e] is the polygons-entry
# index that produced that face / edge. -1 signals an unattributable shared
# edge (defensive — the vertex-ownership invariant should make sharing
# impossible).
var face_entry: PackedInt32Array = PackedInt32Array()
var edge_entry: PackedInt32Array = PackedInt32Array()


func rebuild(pts: PackedVector2Array, polys: Array, layer_kind: PackedByteArray,
		axis_x: float = NAN) -> void:
	edges = PackedInt32Array()
	faces = PackedInt32Array()
	edge_entry = PackedInt32Array()
	face_entry = PackedInt32Array()
	edge_is_outline = PackedByteArray()
	var n: int = pts.size()
	if n < 2 or polys.is_empty():
		return

	# Mirror Mode: when an axis is supplied, a right-half Polygon entry reuses
	# its source (left) entry's triangulation reflected across the axis, so the
	# right side's diagonals mirror the left's instead of being re-triangulated
	# independently (ear-clipping isn't reflection-equivariant). Sources are
	# recorded as they're processed; build_mirrored_state emits each source
	# before its mirror, so the source is always available first.
	var mirror_on: bool = not is_nan(axis_x)
	var poly_sources: Array = []

	var seen: Dictionary = {}
	for entry_idx in polys.size():
		var entry: Variant = polys[entry_idx]
		if not (entry is PackedInt32Array):
			continue
		var arr := entry as PackedInt32Array
		var sz: int = arr.size()
		var kind: int = LAYER_KIND_BLENDER
		if entry_idx < layer_kind.size():
			kind = layer_kind[entry_idx]

		if kind == LAYER_KIND_BLENDER:
			if sz != 3:
				continue
			var a: int = arr[0]
			var b: int = arr[1]
			var c: int = arr[2]
			if not _in_range(a, n) or not _in_range(b, n) or not _in_range(c, n):
				continue
			faces.push_back(a); faces.push_back(b); faces.push_back(c)
			face_entry.push_back(entry_idx)
			# Each Blender triangle is its own shape; every side is an outline.
			_add_edge(seen, a, b, entry_idx, true)
			_add_edge(seen, b, c, entry_idx, true)
			_add_edge(seen, c, a, entry_idx, true)
		else:  # LAYER_KIND_POLYGON — N-vertex closed outline
			if sz < 3:
				continue
			var all_ok: bool = true
			for vi in arr:
				if not _in_range(vi, n):
					all_ok = false
					break
			if not all_ok:
				continue
			# Outline-loop edges (consecutive pairs, closing the loop).
			# Build a key-set first so the triangulation pass below can
			# distinguish outline edges from triangulation diagonals — even
			# if the triangulator walks them in a different order.
			var outline_keys: Dictionary = {}
			for i in sz:
				var oa: int = arr[i]
				var ob: int = arr[(i + 1) % sz]
				outline_keys[_edge_key(oa, ob)] = true
				_add_edge(seen, oa, ob, entry_idx, true)
			# Triangulate the outline into face entries (mirror-aware: a
			# right-half entry reuses its source's reflected triangulation).
			var sub_tri: PackedInt32Array = _triangulate_entry(pts, arr, axis_x, mirror_on, poly_sources)
			var k: int = 0
			while k + 2 < sub_tri.size():
				var ta: int = arr[sub_tri[k]]
				var tb: int = arr[sub_tri[k + 1]]
				var tc: int = arr[sub_tri[k + 2]]
				faces.push_back(ta); faces.push_back(tb); faces.push_back(tc)
				face_entry.push_back(entry_idx)
				# A triangulator-emitted edge is outline iff it coincides with
				# a loop segment; otherwise it's a diagonal (inner).
				_add_edge(seen, ta, tb, entry_idx, outline_keys.has(_edge_key(ta, tb)))
				_add_edge(seen, tb, tc, entry_idx, outline_keys.has(_edge_key(tb, tc)))
				_add_edge(seen, tc, ta, entry_idx, outline_keys.has(_edge_key(tc, ta)))
				k += 3


# Returns the triangulation of a Polygon entry as local indices into `arr`
# (triples). For a right-half mirror entry it reflects the matching source
# entry's triangulation; otherwise it triangulates independently and records
# itself as a potential source. Falls back to independent triangulation if no
# source match is found (transient asymmetric state).
func _triangulate_entry(pts: PackedVector2Array, arr: PackedInt32Array,
		axis_x: float, mirror_on: bool, sources: Array) -> PackedInt32Array:
	var is_right_mirror: bool = mirror_on and _is_right_mirror_entry(pts, arr, axis_x)
	if is_right_mirror:
		var mapped: PackedInt32Array = _mirror_tris_from_sources(pts, arr, axis_x, sources)
		if not mapped.is_empty():
			return mapped
		# No source matched — fall through to an independent triangulation, but
		# don't record this entry as a source (its verts are on the right half).
	var sub_pts := PackedVector2Array()
	for vi in arr:
		sub_pts.push_back(pts[vi])
	var sub_tri: PackedInt32Array = Geometry2D.triangulate_polygon(sub_pts)
	if mirror_on and not is_right_mirror:
		sources.append({
			"count": arr.size(),
			"tris": sub_tri,
			"poskeys": _build_poskeys(pts, arr),
		})
	return sub_tri


# A right-half mirror entry has every vertex on the right or axis, with at
# least one strictly on the right. (Entries that include a left vertex are
# authoritative sources, not mirrors.)
func _is_right_mirror_entry(pts: PackedVector2Array, arr: PackedInt32Array, axis_x: float) -> bool:
	var any_right := false
	for vi in arr:
		var s: int = _side(pts[vi].x, axis_x)
		if s < 0:
			return false
		if s > 0:
			any_right = true
	return any_right


# Maps a recorded source entry's triangulation onto `arr` by matching each of
# `arr`'s vertices to the source vertex whose position is its reflection across
# the axis. Returns local-into-`arr` triples, or empty if no full match.
func _mirror_tris_from_sources(pts: PackedVector2Array, arr: PackedInt32Array,
		axis_x: float, sources: Array) -> PackedInt32Array:
	var sz: int = arr.size()
	for src in sources:
		if int(src["count"]) != sz:
			continue
		var poskeys: Dictionary = src["poskeys"]
		# inv[source-local i] = this-entry-local j
		var inv: Dictionary = {}
		var ok := true
		for j in sz:
			var p: Vector2 = pts[arr[j]]
			var key: String = _pos_key(Vector2(2.0 * axis_x - p.x, p.y))
			if not poskeys.has(key):
				ok = false
				break
			inv[int(poskeys[key])] = j
		if not ok:
			continue
		var src_tris: PackedInt32Array = src["tris"]
		var out := PackedInt32Array()
		var good := true
		var k := 0
		while k + 2 < src_tris.size():
			if not (inv.has(src_tris[k]) and inv.has(src_tris[k + 1]) and inv.has(src_tris[k + 2])):
				good = false
				break
			out.push_back(inv[src_tris[k]])
			out.push_back(inv[src_tris[k + 1]])
			out.push_back(inv[src_tris[k + 2]])
			k += 3
		if good and not out.is_empty():
			return out
	return PackedInt32Array()


func _build_poskeys(pts: PackedVector2Array, arr: PackedInt32Array) -> Dictionary:
	var d: Dictionary = {}
	for li in arr.size():
		d[_pos_key(pts[arr[li]])] = li
	return d


func _add_edge(seen: Dictionary, a: int, b: int, entry_idx: int, is_outline: bool) -> void:
	# Deduplicate by canonical edge key. On a repeat, an existing inner edge
	# is upgraded to outline if the new request flags it outline (e.g. a
	# Polygon-layer loop edge that also appears as a diagonal in another
	# layer's triangulation: outline wins).
	var key := _edge_key(a, b)
	if seen.has(key):
		if is_outline:
			var idx: int = seen[key]
			if idx >= 0 and idx < edge_is_outline.size():
				edge_is_outline[idx] = 1
		return
	var new_idx: int = edges.size() / 2
	seen[key] = new_idx
	edges.push_back(a)
	edges.push_back(b)
	edge_entry.push_back(entry_idx)
	edge_is_outline.push_back(1 if is_outline else 0)


# ---- Queries ----------------------------------------------------------------

func edge_count() -> int:
	return edges.size() / 2


func face_count() -> int:
	return faces.size() / 3


func edge_endpoints(e: int) -> Vector2i:
	if e < 0 or e >= edge_count():
		return Vector2i(-1, -1)
	return Vector2i(edges[2 * e], edges[2 * e + 1])


func face_indices(f: int) -> Vector3i:
	if f < 0 or f >= face_count():
		return Vector3i(-1, -1, -1)
	return Vector3i(faces[3 * f], faces[3 * f + 1], faces[3 * f + 2])


func is_outline_edge(e: int) -> bool:
	if e < 0 or e >= edge_is_outline.size():
		return false
	return edge_is_outline[e] != 0


# ---- Static helpers ---------------------------------------------------------

static func _edge_key(a: int, b: int) -> String:
	if a <= b:
		return "%d_%d" % [a, b]
	return "%d_%d" % [b, a]


static func _in_range(i: int, n: int) -> bool:
	return i >= 0 and i < n


# Quantized position key (0.01 px) for matching a vertex to its mirror
# counterpart. Mirror positions are set to exactly 2*axis - x by the normalize
# pass, so reflected source positions land on the same key.
static func _pos_key(p: Vector2) -> String:
	return "%d_%d" % [roundi(p.x * 100.0), roundi(p.y * 100.0)]


# -1 = left, 0 = on-axis (within MIRROR_EPS), 1 = right.
static func _side(x: float, axis_x: float) -> int:
	var dx: float = x - axis_x
	if dx > MIRROR_EPS:
		return 1
	if dx < -MIRROR_EPS:
		return -1
	return 0
