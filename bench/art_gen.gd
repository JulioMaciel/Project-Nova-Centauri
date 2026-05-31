@tool
extends RefCounted
class_name BenchArtGen

# Procedurally generates faithful `PolyPlusArt` resources for the rendering
# benchmark. We have no authored PolyPlus art yet, so each generated piece
# mirrors exactly what the editor would produce: a `polygon` vertex bag, a
# parallel `vertex_colors` array (one distinct colour per vertex), a `uv`
# array, and a `blender_layer` of 3-vertex triangles.
#
# Only the vertex / triangle COUNTS matter for the perf test — the silhouette
# is irrelevant — so we Delaunay-triangulate a scatter of points inside the
# frame to land at ~50 triangles per piece (the figure the design assumes).

const PolyPlusArtScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_art.gd")

const DEFAULT_FRAME_SIZE := 128
# Delaunay of N scattered points yields ~2N-2-hull triangles; ~30 points lands
# near 50 triangles. Tweak POINTS_* to move the per-art triangle budget.
const POINTS_MIN := 28
const POINTS_MAX := 32


# Returns an `Array[PolyPlusArt]` of `type_count` distinct art pieces.
# Deterministic for a given `rng_seed` so benchmark runs are comparable.
static func generate(type_count: int, rng_seed: int = 1) -> Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = rng_seed
	var out: Array = []
	for t in type_count:
		# Spread base hues evenly so each art type reads as a different colour
		# family; per-vertex jitter (below) still exercises the colour gradient.
		var base_hue := float(t) / float(max(1, type_count))
		out.append(_make_art(rng, base_hue))
	return out


static func _make_art(rng: RandomNumberGenerator, base_hue: float) -> Resource:
	var art := PolyPlusArtScript.new()
	var frame := float(DEFAULT_FRAME_SIZE)
	art.frame_size = DEFAULT_FRAME_SIZE

	var n := rng.randi_range(POINTS_MIN, POINTS_MAX)
	var points := _scatter_points(rng, n, frame)

	var tris := Geometry2D.triangulate_delaunay(points)
	if tris.is_empty():
		# Degenerate scatter (collinear) — retry once with a fresh spread.
		points = _scatter_points(rng, n, frame)
		tris = Geometry2D.triangulate_delaunay(points)

	var colors := PackedColorArray()
	colors.resize(points.size())
	var uv := PackedVector2Array()
	uv.resize(points.size())
	for i in points.size():
		# Per-vertex hue/value jitter around the type's base hue so adjacent
		# vertices differ — this is what makes the 50-tri vertex-colour
		# interpolation non-trivial (the thing we're stress-testing).
		var h := fposmod(base_hue + rng.randf_range(-0.08, 0.08), 1.0)
		var s := rng.randf_range(0.55, 0.95)
		var v := rng.randf_range(0.55, 1.0)
		colors[i] = Color.from_hsv(h, s, v, 1.0)
		uv[i] = points[i] / frame

	var blender_layer: Array[PackedInt32Array] = []
	var ti := 0
	while ti + 2 < tris.size():
		blender_layer.append(PackedInt32Array([tris[ti], tris[ti + 1], tris[ti + 2]]))
		ti += 3

	var groups := PackedInt32Array()
	groups.resize(blender_layer.size())
	groups.fill(0)

	art.polygon = points
	art.vertex_colors = colors
	art.uv = uv
	art.blender_layer = blender_layer
	art.blender_layer_groups = groups
	art.blender_layer_names = ["Blender"]
	return art


# Scatter `n` points inside a centred circular inset of the frame. A circular
# spread (vs full-box) keeps a compact silhouette and a smaller convex hull, so
# Delaunay yields more interior triangles for the same point count.
static func _scatter_points(rng: RandomNumberGenerator, n: int, frame: float) -> PackedVector2Array:
	var center := Vector2(frame * 0.5, frame * 0.5)
	var radius := frame * 0.46
	var pts := PackedVector2Array()
	pts.resize(n)
	for i in n:
		var ang := rng.randf() * TAU
		# sqrt() for uniform area distribution rather than centre-clustering.
		var r := sqrt(rng.randf()) * radius
		pts[i] = center + Vector2(cos(ang), sin(ang)) * r
	return pts
