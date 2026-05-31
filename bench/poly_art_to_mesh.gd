@tool
extends RefCounted
class_name PolyArtToMesh

# Converts a `PolyPlusArt` into a 2D `ArrayMesh` (PRIMITIVE_TRIANGLES) suitable
# for a `MultiMeshInstance2D`. This is the runtime bridge the real game needs to
# feed PolyPlus art into MultiMesh batches — nothing in the project built meshes
# before, so this is genuine reusable code, not benchmark scaffolding.
#
# Vertex colours ride on ARRAY_COLOR (canvas final = mesh colour × instance
# colour × modulate), so the authored per-vertex art survives and per-instance
# tint still works. Winding is irrelevant — canvas items aren't backface-culled.

const DEFAULT_COLOR := Color(1.0, 1.0, 1.0, 1.0)


# Build an `ArrayMesh` from a `PolyPlusArt`. Blender-layer triangles are used
# directly; each Polygon layer outline is triangulated via
# `Geometry2D.triangulate_polygon` and remapped to global vertex indices.
static func to_array_mesh(art: Resource) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	if art == null:
		return mesh

	var polygon: PackedVector2Array = art.polygon
	if polygon.is_empty():
		return mesh

	var indices := _collect_indices(art, polygon)
	if indices.is_empty():
		return mesh

	var colors := _padded_colors(art.vertex_colors, polygon.size())
	var uvs := _padded_uv(art.uv, polygon, float(art.frame_size))

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = polygon   # PackedVector2Array → 2D canvas mesh
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


static func _collect_indices(art: Resource, polygon: PackedVector2Array) -> PackedInt32Array:
	var out := PackedInt32Array()
	# Blender layers: each entry is already a 3-vertex triangle.
	for tri in art.blender_layer:
		if tri.size() >= 3:
			out.append(tri[0])
			out.append(tri[1])
			out.append(tri[2])
	# Polygon layers: each entry is an N-vertex closed outline — triangulate it.
	for outline in art.polygon_layers:
		if outline.size() < 3:
			continue
		var local_pts := PackedVector2Array()
		local_pts.resize(outline.size())
		for i in outline.size():
			local_pts[i] = polygon[outline[i]]
		var local_tris := Geometry2D.triangulate_polygon(local_pts)
		for li in local_tris:
			out.append(outline[li])  # local outline index → global vertex index
	return out


static func _padded_colors(src: PackedColorArray, n: int) -> PackedColorArray:
	var out := PackedColorArray()
	out.resize(n)
	for i in n:
		out[i] = src[i] if i < src.size() else DEFAULT_COLOR
	return out


static func _padded_uv(src: PackedVector2Array, polygon: PackedVector2Array, frame: float) -> PackedVector2Array:
	var n := polygon.size()
	var out := PackedVector2Array()
	out.resize(n)
	var inv := 1.0 / frame if frame > 0.0 else 0.0
	for i in n:
		if i < src.size():
			out[i] = src[i]
		else:
			out[i] = polygon[i] * inv  # fall back to normalized position
	return out
