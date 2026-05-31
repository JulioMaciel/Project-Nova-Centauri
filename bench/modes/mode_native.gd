extends BenchMode

# MODE 2 — native MultiMesh per art type. One MultiMeshInstance2D per art type,
# native ~50-tri vertex-coloured mesh, per-instance transform + tint. The
# recommended approach: draw calls ≈ art types regardless of instance count.

func build() -> void:
	for c in get_children():
		c.queue_free()
	var n_types := meshes.size()
	var cols := grid_cols(count)
	var per_type := PackedInt32Array()
	per_type.resize(n_types)
	for i in count:
		per_type[type_idx[i]] += 1

	var mmis: Array = []
	var nodes := 0
	for t in n_types:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_2D
		mm.use_colors = true
		mm.mesh = meshes[t]
		mm.instance_count = per_type[t]
		var mmi := MultiMeshInstance2D.new()
		mmi.multimesh = mm
		add_child(mmi)
		mmis.append(mmi)
		if per_type[t] > 0:
			nodes += 1

	var cursors := PackedInt32Array()
	cursors.resize(n_types)
	for i in count:
		var t := type_idx[i]
		var mm: MultiMesh = mmis[t].multimesh
		var k := cursors[t]
		mm.set_instance_transform_2d(k, Transform2D(rot[i], pos_at(i, cols)))
		mm.set_instance_color(k, tint[i])
		cursors[t] = k + 1
	render_nodes = nodes


func mode_label() -> String:
	return "2 native MultiMesh/type"


func hud_context() -> Dictionary:
	return {
		"mode_name": mode_label(),
		"per_layer": count / maxi(1, render_nodes),
		"total": count,
		"art_types": meshes.size(),
		"layers": render_nodes,
	}
