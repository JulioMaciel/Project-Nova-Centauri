@tool
extends RefCounted
class_name BenchAtlasBaker

# Bakes each art `ArrayMesh` into one mipmapped texture atlas and builds the
# quad mesh + ShaderMaterial the baked-atlas MultiMesh tier draws with. Each
# art is rendered once into a SubViewport (transparent), then blitted into the
# atlas with a transparent gutter so mip downsampling near a cell edge blends
# toward transparency, not into the neighbouring cell.
#
# Returns a Dictionary:
#   atlas     : ImageTexture (mipmapped)
#   quad_mesh : ArrayMesh   (0..frame_size box, UV 0..1 — same footprint as native art)
#   material  : ShaderMaterial (atlas_quad.gdshader, atlas bound)
#   rects     : Array[Rect2] — per-art normalized (offset, size) into the atlas

const ShaderRes := preload("res://bench/atlas_quad.gdshader")
const PAD := 4  # transparent gutter (px) around each cell to limit mip bleed


# `host` is any node already in the tree; a temporary SubViewport is parented to
# it for the duration of the bake and freed afterwards. Coroutine — `await` it.
static func bake(host: Node, meshes: Array, frame_size: float, cell_px: int = 128) -> Dictionary:
	var count := meshes.size()
	var cols := int(ceil(sqrt(float(count))))
	var rows := int(ceil(float(count) / float(cols)))
	var stride := cell_px + PAD
	var atlas_w := cols * stride + PAD
	var atlas_h := rows * stride + PAD

	var atlas_img := Image.create(atlas_w, atlas_h, false, Image.FORMAT_RGBA8)
	atlas_img.fill(Color(0, 0, 0, 0))

	# One reusable SubViewport; swap the mesh and re-render per art.
	var sub := SubViewport.new()
	sub.size = Vector2i(cell_px, cell_px)
	sub.transparent_bg = true
	sub.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	sub.render_target_clear_mode = SubViewport.CLEAR_MODE_ALWAYS
	var mi := MeshInstance2D.new()
	# Map the art's 0..frame_size space onto the cell.
	mi.scale = Vector2.ONE * (float(cell_px) / frame_size)
	sub.add_child(mi)
	host.add_child(sub)

	var rects: Array[Rect2] = []
	rects.resize(count)
	for i in count:
		mi.mesh = meshes[i]
		# Two frames: one to submit the new mesh, one to ensure it's drawn.
		await RenderingServer.frame_post_draw
		await RenderingServer.frame_post_draw
		var cell_img := sub.get_texture().get_image()
		var c := i % cols
		var r := i / cols
		var ox := PAD + c * stride
		var oy := PAD + r * stride
		atlas_img.blit_rect(cell_img, Rect2i(0, 0, cell_px, cell_px), Vector2i(ox, oy))
		rects[i] = Rect2(
			float(ox) / float(atlas_w), float(oy) / float(atlas_h),
			float(cell_px) / float(atlas_w), float(cell_px) / float(atlas_h))

	sub.queue_free()

	atlas_img.generate_mipmaps()
	var atlas_tex := ImageTexture.create_from_image(atlas_img)

	var mat := ShaderMaterial.new()
	mat.shader = ShaderRes
	mat.set_shader_parameter("atlas", atlas_tex)

	return {
		"atlas": atlas_tex,
		"quad_mesh": _make_quad(frame_size),
		"material": mat,
		"rects": rects,
	}


# Unit quad spanning 0..frame_size (matches native art footprint), UV 0..1.
static func _make_quad(frame: float) -> ArrayMesh:
	var verts := PackedVector2Array([
		Vector2(0, 0), Vector2(frame, 0), Vector2(frame, frame), Vector2(0, frame)])
	var uvs := PackedVector2Array([
		Vector2(0, 0), Vector2(1, 0), Vector2(1, 1), Vector2(0, 1)])
	var colors := PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE, Color.WHITE])
	var indices := PackedInt32Array([0, 1, 2, 0, 2, 3])
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
