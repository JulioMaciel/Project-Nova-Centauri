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


# ---- Render plan: split an art's regions into per-role MultiMesh parts -------
#
# Turns a `PolyPlusArt`'s regions into the runtime construct the character
# assembler needs (Phase 4), using each region's ROLE BEHAVIOUR
# (`art.find_role(region.role_name).behavior`):
#   - Tint behaviour  → one flat-tint part per role (instance.color = sampled rule)
#   - Eye behaviours (sclera/iris/pupil/eyelid) → ONE masked eye part (option-A
#       shader), per-vertex mask baked into UV.x (free — the eye mesh is untextured)
#   - unroled layers → one static part (baked colours)
#
# An art with no roled regions yields a single static part == `to_array_mesh()`, so
# the plan is a strict superset of the old converter. Per-layer external borders
# (if any) prepend one extra static-coloured "border" part that draws behind the
# fills. Returns:
#   { "frame_size": float, "parts": Array[ {
#         "kind": "static"|"tint"|"eye"|"border", "role_name": String, "name": String,
#         "mesh": ArrayMesh, "rule": PolyPlusColorRule|null,
#         "iris_rule": PolyPlusColorRule|null,  # eye part only — palette
#         "iris_param": String                  # eye part only — per-pawn iris key
#   } ] }
static func build_render_plan(art: Resource) -> Dictionary:
	var plan := { "frame_size": float(art.frame_size if art != null else 128.0), "parts": [] }
	if art == null or (art.polygon as PackedVector2Array).is_empty():
		return plan
	var polygon: PackedVector2Array = art.polygon
	var colors := _padded_colors(art.vertex_colors, polygon.size())
	var uvs := _padded_uv(art.uv, polygon, float(art.frame_size))

	# Pre-bucket eye and tint triangles, recording which layer each tint belongs to
	# so we can emit tint parts in per-layer Z order below.
	var eye_tris: Array = []
	var eye_mask: PackedInt32Array = PackedInt32Array()
	var iris_rule: PolyPlusColorRule = null
	var iris_param := ""
	# tint entry: { role_name, rule, tris, layer_kind:int, layer_name:String }
	var tint_parts: Array = []
	for region in art.regions:
		if region == null or region.role_name == "":
			continue
		var role = art.find_role(region.role_name)
		if role == null:
			continue
		var tris := _region_triangles(art, region)
		if tris.is_empty():
			continue
		if role.is_eye_behavior():
			var mid := PolyPlusRoleDef.eye_mask_id(role.behavior)
			for t in tris:
				eye_tris.append(t)
				eye_mask.append(mid)
			if role.behavior == PolyPlusRoleDef.Behavior.EYE_IRIS:
				iris_rule = role.rule
				iris_param = region.role_name
		elif role.is_tint_behavior():
			tint_parts.append({ "role_name": region.role_name, "rule": role.rule, "tris": tris,
				"layer_kind": int(region.layer_kind), "layer_name": String(region.layer_name) })

	var static_claimed := {}
	for p in tint_parts:
		for t in p.tris:
			static_claimed[_tri_key(t)] = true
	for t in eye_tris:
		static_claimed[_tri_key(t)] = true

	# Emit parts per layer in render order (Blender groups first, then Polygon layers).
	# Each layer contributes: [static fill] [tint fills] [border] — so borders sit
	# above their own layer's fill and above all layers behind, but below layers in front.

	# --- Blender groups ---
	var blender_entries: Array = art.blender_layer
	var groups: PackedInt32Array = art.blender_layer_groups
	var blender_names: Array = art.blender_layer_names
	var group_count: int = max(1, blender_names.size())
	for g in groups:
		if g >= group_count:
			group_count = g + 1
	for g in group_count:
		var g_name: String = String(blender_names[g]) if g < blender_names.size() and String(blender_names[g]) != "" \
				else ("Blender" if g == 0 else "Blender %d" % (g + 1))
		var layer_static: Array = []
		for i in blender_entries.size():
			var grp: int = groups[i] if i < groups.size() else 0
			if grp != g:
				continue
			var tri: PackedInt32Array = blender_entries[i]
			if tri.size() < 3:
				continue
			var t := PackedInt32Array([tri[0], tri[1], tri[2]])
			if not static_claimed.has(_tri_key(t)):
				layer_static.append(t)
		if not layer_static.is_empty():
			plan.parts.append({ "kind": "static", "role_name": "", "name": "static_b%d" % g,
				"mesh": _submesh(polygon, colors, uvs, layer_static, null), "rule": null })
		for tp in tint_parts:
			if tp.layer_kind == PolyPlusRegion.LAYER_KIND_BLENDER and tp.layer_name == g_name:
				plan.parts.append({ "kind": "tint", "role_name": tp.role_name, "name": tp.role_name,
					"mesh": _submesh(polygon, colors, uvs, tp.tris, null), "rule": tp.rule })
		var bm := _border_mesh_for_layer(art, PolyPlusRegion.LAYER_KIND_BLENDER, g_name)
		if bm != null:
			plan.parts.append({ "kind": "border", "role_name": "", "name": "border_b%d" % g,
				"mesh": bm, "rule": null })

	# --- Polygon layers ---
	var poly_entries: Array = art.polygon_layers
	var poly_names: Array = art.polygon_layer_names
	var mirror_on: bool = bool(art.mirror_enabled)
	var mirror_axis: float = float(art.mirror_axis_x)
	var auth_pos := 0
	var li := 0
	while li < poly_entries.size():
		var loop: PackedInt32Array = poly_entries[li]
		var p_name: String = String(poly_names[auth_pos]) if auth_pos < poly_names.size() and String(poly_names[auth_pos]) != "" \
				else "Polygon #%d" % auth_pos
		auth_pos += 1
		# Gather triangles for this auth entry + any immediately following mirror entries.
		var layer_tris: Array = _triangulate_outline(loop, polygon)
		li += 1
		while li < poly_entries.size() and mirror_on \
				and PolyLayerBorder._is_mirror_outline(polygon, poly_entries[li], mirror_axis):
			for t in _triangulate_outline(poly_entries[li], polygon):
				layer_tris.append(t)
			li += 1
		var layer_static: Array = []
		for t in layer_tris:
			if not static_claimed.has(_tri_key(t)):
				layer_static.append(t)
		if not layer_static.is_empty():
			plan.parts.append({ "kind": "static", "role_name": "", "name": "static_p%d" % (auth_pos - 1),
				"mesh": _submesh(polygon, colors, uvs, layer_static, null), "rule": null })
		for tp in tint_parts:
			if tp.layer_kind == PolyPlusRegion.LAYER_KIND_POLYGON and tp.layer_name == p_name:
				plan.parts.append({ "kind": "tint", "role_name": tp.role_name, "name": tp.role_name,
					"mesh": _submesh(polygon, colors, uvs, tp.tris, null), "rule": tp.rule })
		var bm := _border_mesh_for_layer(art, PolyPlusRegion.LAYER_KIND_POLYGON, p_name)
		if bm != null:
			plan.parts.append({ "kind": "border", "role_name": "", "name": "border_p%d" % (auth_pos - 1),
				"mesh": bm, "rule": null })

	# Eye at the end — typically one specific layer but safe to draw last since
	# the eye shader relies on its own mask, not Z fighting with other fills.
	if not eye_tris.is_empty():
		plan.parts.append({ "kind": "eye", "role_name": "", "name": "eye",
			"mesh": _submesh(polygon, colors, uvs, eye_tris, eye_mask),
			"rule": null, "iris_rule": iris_rule, "iris_param": iris_param })
	return plan


# ArrayMesh for one specific layer's border, or null if none / disabled.
static func _border_mesh_for_layer(art: Resource, layer_kind: int, layer_name: String) -> ArrayMesh:
	var geo := PolyLayerBorder.build_single_layer_border(art, layer_kind, layer_name)
	var verts: PackedVector2Array = geo.verts
	if verts.is_empty():
		return null
	var mesh := ArrayMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = geo.colors
	arrays[Mesh.ARRAY_TEX_UV] = geo.uvs
	arrays[Mesh.ARRAY_INDEX] = geo.indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh


# Triangles (global vertex triples) owned by a region's target layer.
static func _region_triangles(art: Resource, region) -> Array:
	var out: Array = []
	if region.layer_kind == PolyPlusRegion.LAYER_KIND_BLENDER:
		var g: int = (art.blender_layer_names as Array).find(region.layer_name)
		if g < 0:
			return out
		var groups: PackedInt32Array = art.blender_layer_groups
		var bl: Array = art.blender_layer
		for i in bl.size():
			var grp: int = groups[i] if i < groups.size() else 0
			if grp != g:
				continue
			var tri: PackedInt32Array = bl[i]
			if tri.size() >= 3:
				out.append(PackedInt32Array([tri[0], tri[1], tri[2]]))
	else:
		var li: int = (art.polygon_layer_names as Array).find(region.layer_name)
		if li < 0 or li >= (art.polygon_layers as Array).size():
			return out
		out = _triangulate_outline(art.polygon_layers[li], art.polygon)
	return out


# Every renderable triangle in the art (Blender tris + triangulated outlines).
static func _all_triangles(art: Resource, polygon: PackedVector2Array) -> Array:
	var out: Array = []
	for tri in art.blender_layer:
		if tri.size() >= 3:
			out.append(PackedInt32Array([tri[0], tri[1], tri[2]]))
	for outline in art.polygon_layers:
		for t in _triangulate_outline(outline, polygon):
			out.append(t)
	return out


static func _triangulate_outline(outline: PackedInt32Array, polygon: PackedVector2Array) -> Array:
	var out: Array = []
	if outline.size() < 3:
		return out
	var local := PackedVector2Array()
	local.resize(outline.size())
	for i in outline.size():
		local[i] = polygon[outline[i]]
	var local_tris := Geometry2D.triangulate_polygon(local)
	var k := 0
	while k + 2 < local_tris.size():
		out.append(PackedInt32Array([
			outline[local_tris[k]], outline[local_tris[k + 1]], outline[local_tris[k + 2]]]))
		k += 3
	return out


static func _tri_key(t: PackedInt32Array) -> String:
	return "%d_%d_%d" % [t[0], t[1], t[2]]


# Build a compact sub-ArrayMesh from a triangle list, remapping the referenced
# vertices to a dense 0..n range. If `mask` is given (parallel to `tris`), each
# vertex's UV.x carries its triangle's mask id for the eye shader (UV is free on
# the untextured eye mesh — no second channel needed).
static func _submesh(polygon: PackedVector2Array, colors: PackedColorArray,
		uvs: PackedVector2Array, tris: Array, mask: Variant) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	if tris.is_empty():
		return mesh
	var remap := {}                 # old vertex index → new
	var verts := PackedVector2Array()
	var vcol := PackedColorArray()
	var vuv := PackedVector2Array()
	var indices := PackedInt32Array()
	for ti in tris.size():
		var tri: PackedInt32Array = tris[ti]
		var mid: float = float(mask[ti]) if mask != null else 0.0
		for c in 3:
			var old: int = tri[c]
			var nv: int
			if remap.has(old):
				nv = remap[old]
			else:
				nv = verts.size()
				remap[old] = nv
				verts.append(polygon[old])
				vcol.append(colors[old] if old < colors.size() else DEFAULT_COLOR)
				if mask != null:
					vuv.append(Vector2(mid, 0.0))   # UV.x = eye mask id
				else:
					vuv.append(uvs[old] if old < uvs.size() else Vector2.ZERO)
			indices.append(nv)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = vcol
	arrays[Mesh.ARRAY_TEX_UV] = vuv
	arrays[Mesh.ARRAY_INDEX] = indices
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
