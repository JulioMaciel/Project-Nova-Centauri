@tool
extends RefCounted

# Geometry cache derived from the art resource. Rebuilt by EditSession on
# set_resource and notify_polygon_mutated. Holds the flat edge/face arrays
# that canvas_view and tool scripts query every frame.
#
# Edges are stored as flat pairs: edges[2*i], edges[2*i+1] are the endpoints
# of edge i. Faces as flat triples: faces[3*i .. 3*i+2] are vertex indices.

const MIRROR_EPS := 0.5

var edges: PackedInt32Array = PackedInt32Array()
# edge_is_outline[e] is 1 for all edges (every Blender triangle side is a boundary edge).
# The "Show inner edges" toggle is kept for compatibility but has no effect now.
var edge_is_outline: PackedByteArray = PackedByteArray()
var faces: PackedInt32Array = PackedInt32Array()
# Per-element provenance: face_entry[f] / edge_entry[e] is the polygons-entry
# index that produced that face / edge.
var face_entry: PackedInt32Array = PackedInt32Array()
var edge_entry: PackedInt32Array = PackedInt32Array()


func rebuild(pts: PackedVector2Array, polys: Array, _layer_kind: PackedByteArray,
		_axis_x: float = NAN) -> void:
	edges = PackedInt32Array()
	faces = PackedInt32Array()
	edge_entry = PackedInt32Array()
	face_entry = PackedInt32Array()
	edge_is_outline = PackedByteArray()
	var n: int = pts.size()
	if n < 2 or polys.is_empty():
		return

	var seen: Dictionary = {}
	for entry_idx in polys.size():
		var entry: Variant = polys[entry_idx]
		if not (entry is PackedInt32Array):
			continue
		var arr := entry as PackedInt32Array
		if arr.size() != 3:
			continue
		var a: int = arr[0]
		var b: int = arr[1]
		var c: int = arr[2]
		if not _in_range(a, n) or not _in_range(b, n) or not _in_range(c, n):
			continue
		faces.push_back(a); faces.push_back(b); faces.push_back(c)
		face_entry.push_back(entry_idx)
		# Every Blender triangle side is an outline edge.
		_add_edge(seen, a, b, entry_idx)
		_add_edge(seen, b, c, entry_idx)
		_add_edge(seen, c, a, entry_idx)


func _add_edge(seen: Dictionary, a: int, b: int, entry_idx: int) -> void:
	var key := _edge_key(a, b)
	if seen.has(key):
		return
	seen[key] = edges.size() / 2
	edges.push_back(a)
	edges.push_back(b)
	edge_entry.push_back(entry_idx)
	edge_is_outline.push_back(1)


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


