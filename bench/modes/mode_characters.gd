extends BenchMode

# MODE 5 — characters: RimWorld-style recolourable pawns. The humanoid PolyPlusArt
# is split by build_render_plan into per-role MultiMesh parts (skin/hair tint + one
# masked eye part) — see CharacterAssembler. Per-pawn skin/hair/iris are sampled
# from authored colour rules; eyes animate (gaze/blink) live each frame. `count` is
# the pawn count; pawns sit on a wider grid than tiles (CHAR_SPACING).

const CharacterAssemblerRes := preload("res://bench/character_assembler.gd")
const CHAR_SPACING := 96.0                 # px between pawns in the grid

var assembler                              # CharacterAssembler instance


func build() -> void:
	for c in get_children():
		c.queue_free()
	assembler = null
	var cols := grid_cols_spaced(count, CHAR_SPACING)
	var positions := PackedVector2Array()
	positions.resize(count)
	var params: Array = []
	params.resize(count)
	var rng := RandomNumberGenerator.new()
	rng.seed = 7777
	for i in count:
		positions[i] = Vector2(float(i % cols) * CHAR_SPACING, float(i / cols) * CHAR_SPACING)
		# Per-pawn appearance params, each a 0..1 coord into that role's rule.
		params[i] = {
			"skin": rng.randf(),
			"hair": rng.randf(),
			"iris": rng.randf(),
		}
	var node = CharacterAssemblerRes.new()
	add_child(node)
	assembler = node
	node.build(char_plan, positions, params)
	render_nodes = node.draw_nodes()


func spacing() -> float:
	return CHAR_SPACING


func fit_cols(n: int) -> int:
	return grid_cols_spaced(n, CHAR_SPACING)


func process_mode(dt: float) -> void:
	if assembler != null:
		assembler.update_eyes(dt)   # per-frame gaze/blink churn (the eye-part cost)


func mode_label() -> String:
	return "5 characters (recolour + eyes)"


func hud_context() -> Dictionary:
	return {
		"mode_name": mode_label(),
		"per_layer": count,
		"total": count,
		"art_types": char_plan.parts.size() if not char_plan.is_empty() else 0,
		"layers": render_nodes,
		"note": "parts:%s  eyes:%s" % [
			part_kinds(char_plan),
			onoff(assembler != null and assembler.has_eyes())],
	}
