extends BenchMode

# MODE 4 — world: the realistic layered scene (static terrain + sheared shadows +
# wind-shader vegetation + moving creatures), all native MultiMeshes via BenchWorld.
# Toggle layers (T/G/H/C) to read OVERDRAW; toggle motion (M) to read BUFFER CHURN.
# `count` is the terrain count (veg matches it 1:1); `creature_count` is set by the
# root from its creature-count selection before each build.

const BenchWorldRes := preload("res://bench/world_scene.gd")

var creature_count := 1000
var world                                  # BenchWorld instance (null until built)


func build() -> void:
	for c in get_children():
		c.queue_free()
	world = null
	grid_cols(count)  # sets grid_center to the terrain grid centre
	var w = BenchWorldRes.new()
	add_child(w)
	world = w
	# veg at 1:1 terrain density so any visible patch overlaps → real overdraw.
	w.setup(meshes, FRAME, count, count, creature_count)
	render_nodes = w.draw_nodes()


func mode_label() -> String:
	return "4 world (layered + moving)"


func hud_context() -> Dictionary:
	if world == null:
		return {"mode_name": mode_label()}
	var st: Dictionary = world.stats()
	var total: int = int(st.terrain) + int(st.veg) + int(st.creatures)
	return {
		"mode_name": mode_label(),
		"per_layer": total / maxi(1, render_nodes),
		"total": total,
		"art_types": meshes.size(),
		"layers": render_nodes,
		"note": "T:%s G:%s H:%s creat:%d mov:%s" % [
			onoff(int(st.terrain) > 0), onoff(int(st.veg) > 0),
			onoff(st.shadows), int(st.creatures), onoff(st.moving)],
	}


# Layer + motion toggles act in place on the live BenchWorld.
func handle_key(keycode: int) -> bool:
	match keycode:
		KEY_T: _toggle_layer("terrain"); return true
		KEY_G: _toggle_layer("veg"); return true
		KEY_H: _toggle_layer("shadows"); return true
		KEY_C: _toggle_layer("creatures"); return true
		KEY_M: _toggle_motion(); return true
	return false


func _toggle_layer(which: String) -> void:
	if world == null:
		return
	var cur: bool = {
		"terrain": world.show_terrain, "veg": world.show_veg,
		"shadows": world.show_shadows, "creatures": world.show_creatures,
	}[which]
	world.set_layer(which, not cur)
	render_nodes = world.draw_nodes()


func _toggle_motion() -> void:
	if world == null:
		return
	world.creatures_move = not world.creatures_move


# ---- Sweep hooks (driven by the root's world sweep) ---------------------

# Reconfigure layers + counts for one sweep sample.
func configure(terrain: int, veg: int, creatures: int,
		t: bool, g: bool, h: bool, c: bool, moving: bool) -> void:
	if world == null:
		return
	world.show_terrain = t
	world.show_veg = g
	world.show_shadows = h
	world.show_creatures = c
	world.setup(meshes, FRAME, terrain, veg, creatures)
	world.creatures_move = moving
	render_nodes = world.draw_nodes()


func center() -> Vector2:
	return world.center() if world != null else grid_center
