extends BenchMode

# MODE 3 — atlas MultiMesh. Every art is baked once into a mipmapped atlas; a
# single MultiMeshInstance2D draws all tiles as quads, picking its atlas cell via
# INSTANCE_CUSTOM (see atlas_quad.gdshader). Draw calls ≈ 1 — the far-zoom /
# extreme-scale tier.

func build() -> void:
	for c in get_children():
		c.queue_free()
	var cols := grid_cols(count)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_2D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = quad_mesh
	mm.instance_count = count
	for i in count:
		var r: Rect2 = rects[type_idx[i]]
		mm.set_instance_transform_2d(i, Transform2D(rot[i], pos_at(i, cols)))
		mm.set_instance_color(i, tint[i])
		mm.set_instance_custom_data(i, Color(r.position.x, r.position.y, r.size.x, r.size.y))
	var mmi := MultiMeshInstance2D.new()
	mmi.multimesh = mm
	mmi.material = atlas_material
	add_child(mmi)
	render_nodes = 1


func mode_label() -> String:
	return "3 atlas MultiMesh (1 node)"


func hud_context() -> Dictionary:
	return {
		"mode_name": mode_label(),
		"per_layer": count / maxi(1, render_nodes),
		"total": count,
		"art_types": meshes.size(),
		"layers": render_nodes,
	}
