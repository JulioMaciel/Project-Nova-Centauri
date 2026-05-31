extends BenchMode

# MODE 1 — baseline: one Polygon2D per tile. The approach we're leaving; draw
# calls ≈ visible tiles. Hard-capped at BASELINE_CAP nodes because it crawls past
# that — the cap is what makes the draw-call cliff visible without freezing.

const BASELINE_CAP := 20000

var _capped := false


func build() -> void:
	for c in get_children():
		c.queue_free()
	var eff: int = mini(count, BASELINE_CAP)
	_capped = eff < count
	var cols := grid_cols(count)
	for i in eff:
		var art: Resource = arts[type_idx[i]]
		var p := Polygon2D.new()
		p.polygon = art.polygon
		p.polygons = art.render_polygons()
		p.vertex_colors = art.vertex_colors
		p.uv = art.uv
		p.position = pos_at(i, cols)
		p.rotation = rot[i]
		p.modulate = tint[i]
		add_child(p)
	render_nodes = eff


func mode_label() -> String:
	return "1 baseline (Polygon2D/tile)%s" % (" [CAP 20k]" if _capped else "")


func hud_context() -> Dictionary:
	var total: int = mini(count, BASELINE_CAP)
	return {
		"mode_name": mode_label(),
		"per_layer": total / maxi(1, render_nodes),
		"total": total,
		"art_types": meshes.size(),
		"layers": render_nodes,
	}
