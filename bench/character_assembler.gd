extends Node2D
class_name CharacterAssembler

# Runtime assembly of RimWorld-style recolourable characters from a PolyPlusArt
# render plan (see PolyArtToMesh.build_render_plan). Each plan PART becomes one
# MultiMeshInstance2D shared across all pawns:
#   - static part : baked vertex colours (instance.color = white)
#   - tint part   : instance.color = rule.sample(per-pawn param)  ← skin / hair
#   - eye part    : masked eye.gdshader; instance.custom_data = (gaze, blink, iris)
#
# This is the per-part-MultiMesh architecture from §8.1: one shared mesh per
# part, per-pawn variation expressed only through the three instance levers
# (transform / color / custom_data). Skin tone is "free" — a flat sampled colour;
# the eye is the one part that needs a shader, because it carries both per-pawn
# multi-region colour (white sclera / coloured iris / dark pupil) and animation.

const EyeShader := preload("res://bench/eye.gdshader")

# Per-pawn eye animation tunables.
const BLINK_MIN := 2.0
const BLINK_MAX := 6.0
const BLINK_DUR := 0.12
const GAZE_REPICK_MIN := 0.6
const GAZE_REPICK_MAX := 2.5
const GAZE_LERP := 6.0

var _count := 0
var _draw_nodes := 0
var _eye_mm: MultiMesh = null          # null when the art has no eye part
var _iris_param := ""                   # which per-pawn param feeds the iris index

# Per-pawn eye state (length _count; empty when no eye part).
var _gaze := PackedVector2Array()
var _gaze_target := PackedVector2Array()
var _gaze_timer := PackedFloat32Array()
var _blink_timer := PackedFloat32Array()
var _iris_coord := PackedFloat32Array()
var _rng := RandomNumberGenerator.new()


func draw_nodes() -> int:
	return _draw_nodes


func has_eyes() -> bool:
	return _eye_mm != null


# Build all parts for `positions.size()` pawns. `params[i]` is a Dictionary with
# 0..1 keys per tint role ("skin","hair","apparel") and an "iris" palette coord.
func build(plan: Dictionary, positions: PackedVector2Array, params: Array) -> void:
	for c in get_children():
		c.queue_free()
	_eye_mm = null
	_draw_nodes = 0
	_count = positions.size()
	_rng.seed = 4242

	for part in plan.parts:
		var mesh: ArrayMesh = part.mesh
		if mesh == null or mesh.get_surface_count() == 0:
			continue
		var is_eye: bool = part.kind == "eye"
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_2D
		mm.use_colors = true
		mm.use_custom_data = is_eye
		mm.mesh = mesh
		mm.instance_count = _count
		var mmi := MultiMeshInstance2D.new()
		mmi.multimesh = mm
		if is_eye:
			mmi.material = _make_eye_material(part)
			_eye_mm = mm
			_iris_param = String(part.get("iris_param", ""))
		add_child(mmi)
		_draw_nodes += 1

		# A tint role's per-pawn parameter key is just the role's name.
		var param_key := String(part.role_name) if part.kind == "tint" else ""
		for i in _count:
			mm.set_instance_transform_2d(i, Transform2D(0.0, positions[i]))
			if part.kind == "tint" and part.rule != null:
				var t: float = float(params[i].get(param_key, 0.5))
				mm.set_instance_color(i, part.rule.sample(t))
			else:
				mm.set_instance_color(i, Color.WHITE)  # static + eye: no part-wide tint

	if _eye_mm != null:
		_init_eye_state(params)
		_write_eye_custom_data()


func _make_eye_material(part: Dictionary) -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	mat.shader = EyeShader
	var iris_rule = part.get("iris_rule", null)
	if iris_rule != null:
		mat.set_shader_parameter("iris_palette", iris_rule.to_palette_texture())
	return mat


func _init_eye_state(params: Array) -> void:
	_gaze.resize(_count)
	_gaze_target.resize(_count)
	_gaze_timer.resize(_count)
	_blink_timer.resize(_count)
	_iris_coord.resize(_count)
	for i in _count:
		_gaze[i] = Vector2.ZERO
		_gaze_target[i] = _rand_gaze()
		_gaze_timer[i] = _rng.randf_range(GAZE_REPICK_MIN, GAZE_REPICK_MAX)
		_blink_timer[i] = _rng.randf_range(BLINK_MIN, BLINK_MAX)
		_iris_coord[i] = float(params[i].get(_iris_param, 0.0)) if _iris_param != "" else 0.0


func _rand_gaze() -> Vector2:
	# A point in the unit disc — pupil offset direction/magnitude (×gaze_px in the
	# shader). Clamped to the disc so the pupil can't leave the sclera.
	var a := _rng.randf() * TAU
	var r := sqrt(_rng.randf())
	return Vector2(cos(a), sin(a)) * r


# Per-frame eye animation: drift gaze, fire blinks, re-upload ONLY the eye part's
# custom-data buffer. This is the eye layer's churn cost (the thing to measure) —
# the static/tint parts never re-upload.
func update_eyes(delta: float) -> void:
	if _eye_mm == null or _count == 0:
		return
	for i in _count:
		_gaze_timer[i] -= delta
		if _gaze_timer[i] <= 0.0:
			_gaze_target[i] = _rand_gaze()
			_gaze_timer[i] = _rng.randf_range(GAZE_REPICK_MIN, GAZE_REPICK_MAX)
		_gaze[i] = _gaze[i].lerp(_gaze_target[i], clampf(GAZE_LERP * delta, 0.0, 1.0))
		_blink_timer[i] -= delta
		if _blink_timer[i] <= -BLINK_DUR:
			_blink_timer[i] = _rng.randf_range(BLINK_MIN, BLINK_MAX)
	_write_eye_custom_data()


func _write_eye_custom_data() -> void:
	for i in _count:
		# blink value: a 0..1 pulse while _blink_timer is in (−BLINK_DUR, 0].
		var blink := 0.0
		if _blink_timer[i] <= 0.0:
			blink = 1.0 - absf(_blink_timer[i] + BLINK_DUR * 0.5) / (BLINK_DUR * 0.5)
			blink = clampf(blink, 0.0, 1.0)
		var g := _gaze[i]
		_eye_mm.set_instance_custom_data(i, Color(g.x, g.y, blink, _iris_coord[i]))
