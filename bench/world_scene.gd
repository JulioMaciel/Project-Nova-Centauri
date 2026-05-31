extends Node2D
class_name BenchWorld

# A realistic layered world for measuring the two things the single-layer sweep
# can't: combined OVERDRAW (terrain + shadows + veg + creatures stacked over the
# same pixels) and per-frame BUFFER CHURN (moving creatures re-uploading their
# MultiMesh buffer every frame).
#
# Every layer is native mesh in per-type MultiMeshes — the architecture from
# RENDERING_DESIGN.md. Draw order (terrain < shadows < veg < creatures) is set by
# the order roots are added as children. Layers toggle independently so cost is
# read differentially: turn a layer off, watch frame_ms drop = that layer's cost.
#
# Creatures are transform-only (translate / rotate / squash, no bones): their
# motion is just a per-instance Transform2D rewritten each frame in _process —
# which is exactly the buffer-churn cost under test.

const WindShader := preload("res://bench/wind.gdshader")
const N_VEG := 6        # distinct vegetation meshes (indices 0..5 of _meshes)
const N_CREATURE := 3   # distinct creature meshes (indices N_VEG..N_VEG+2)
const TINT := Color(0.95, 0.95, 0.95, 1.0)
const SHADOW := Color(0.0, 0.0, 0.0, 0.4)

# Sun shear basis (origin 0): skews local Y into X and flattens Y → angular
# shadow. Direction is cosmetic; the overdraw cost is the same either way.
const SHEAR := Transform2D(Vector2(1.0, 0.0), Vector2(0.55, 0.8), Vector2.ZERO)

var show_terrain := true
var show_veg := true
var show_shadows := true
var show_creatures := true
var creatures_move := true

var _meshes: Array = []
var _frame := 128.0
var _terrain_count := 0
var _veg_count := 0
var _creature_count := 0

var _extent := Vector2.ZERO
var _terrain_cols := 1
var _draw_nodes := 0
var _t := 0.0

# Static layout (seeded → reproducible).
var _veg_pos := PackedVector2Array()
var _veg_type := PackedInt32Array()
var _veg_phase := PackedFloat32Array()

# Creature dynamic state, length = _creature_count.
var _cr_pos := PackedVector2Array()
var _cr_head := PackedFloat32Array()
var _cr_speed := PackedFloat32Array()
var _cr_turn := PackedFloat32Array()
var _cr_phase := PackedFloat32Array()
var _cr_type := PackedInt32Array()    # 0..N_CREATURE-1
var _cr_slot := PackedInt32Array()    # index within its species MM
var _cr_mm: Array = []                # MultiMesh per species
var _cr_shadow_mm: Array = []         # shadow MultiMesh per species

var _wind_mat: ShaderMaterial


func setup(meshes: Array, frame: float, terrain_count: int, veg_count: int, creature_count: int) -> void:
	_meshes = meshes
	_frame = frame
	_terrain_count = terrain_count
	_veg_count = veg_count
	_creature_count = creature_count
	_wind_mat = ShaderMaterial.new()
	_wind_mat.shader = WindShader
	_wind_mat.set_shader_parameter("frame_size", frame)
	rebuild()


func center() -> Vector2:
	return _extent * 0.5


func draw_nodes() -> int:
	return _draw_nodes


# ---- Build -------------------------------------------------------------

func rebuild() -> void:
	for c in get_children():
		c.queue_free()
	_cr_mm.clear()
	_cr_shadow_mm.clear()
	_draw_nodes = 0
	_compute_layout()

	# Roots added in draw order: terrain < shadows < veg < creatures.
	if show_terrain:
		_populate_terrain(_add_root())
	var veg_shadow_root: Node2D = _add_root() if (show_shadows and show_veg) else null
	var creature_shadow_root: Node2D = _add_root() if (show_shadows and show_creatures) else null
	if show_veg:
		_populate_veg(_add_root())
		if veg_shadow_root != null:
			_populate_veg_shadows(veg_shadow_root)
	if show_creatures:
		_populate_creatures(_add_root(), creature_shadow_root)
		_update_creatures(0.0)


func _add_root() -> Node2D:
	var n := Node2D.new()
	add_child(n)
	return n


func _compute_layout() -> void:
	_terrain_cols = int(ceil(sqrt(float(max(1, _terrain_count)))))
	var rows := int(ceil(float(_terrain_count) / float(_terrain_cols)))
	_extent = Vector2(_terrain_cols * _frame, max(1, rows) * _frame)

	var rng := RandomNumberGenerator.new()
	rng.seed = 9090
	# Vegetation: scattered across the whole terrain extent at terrain-comparable
	# density so any visible patch overlaps terrain → real overdraw.
	_veg_pos.resize(_veg_count)
	_veg_type.resize(_veg_count)
	_veg_phase.resize(_veg_count)
	for i in _veg_count:
		_veg_pos[i] = Vector2(rng.randf() * _extent.x, rng.randf() * _extent.y)
		_veg_type[i] = i % N_VEG
		_veg_phase[i] = rng.randf() * TAU
	# Creatures: scattered; each wanders with a drifting heading.
	_cr_pos.resize(_creature_count)
	_cr_head.resize(_creature_count)
	_cr_speed.resize(_creature_count)
	_cr_turn.resize(_creature_count)
	_cr_phase.resize(_creature_count)
	_cr_type.resize(_creature_count)
	_cr_slot.resize(_creature_count)
	for i in _creature_count:
		_cr_pos[i] = Vector2(rng.randf() * _extent.x, rng.randf() * _extent.y)
		_cr_head[i] = rng.randf() * TAU
		_cr_speed[i] = rng.randf_range(20.0, 80.0)
		_cr_turn[i] = rng.randf_range(-1.0, 1.0)
		_cr_phase[i] = rng.randf() * TAU
		_cr_type[i] = i % N_CREATURE


func _make_mm(mesh: Mesh, count: int, custom: bool) -> MultiMesh:
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_2D
	mm.use_colors = true
	mm.use_custom_data = custom
	mm.mesh = mesh
	mm.instance_count = count
	return mm


func _add_mmi(root: Node2D, mm: MultiMesh, mat: Material) -> MultiMeshInstance2D:
	var mmi := MultiMeshInstance2D.new()
	mmi.multimesh = mm
	if mat != null:
		mmi.material = mat
	root.add_child(mmi)
	_draw_nodes += 1
	return mmi


func _populate_terrain(root: Node2D) -> void:
	var n_types := _meshes.size()
	var per := PackedInt32Array()
	per.resize(n_types)
	for i in _terrain_count:
		per[i % n_types] += 1
	var mms: Array = []
	for t in n_types:
		mms.append(_make_mm(_meshes[t], per[t], false))
		_add_mmi(root, mms[t], null)
	var cur := PackedInt32Array()
	cur.resize(n_types)
	for i in _terrain_count:
		var t := i % n_types
		var k := cur[t]
		mms[t].set_instance_transform_2d(k, Transform2D(0.0,
			Vector2(float(i % _terrain_cols) * _frame, float(i / _terrain_cols) * _frame)))
		mms[t].set_instance_color(k, TINT)
		cur[t] = k + 1


func _populate_veg(root: Node2D) -> void:
	var per := _count_per_type(_veg_type, N_VEG)
	var mms: Array = []
	for t in N_VEG:
		var mm := _make_mm(_meshes[t], per[t], true)  # custom data = wind phase
		mms.append(mm)
		_add_mmi(root, mm, _wind_mat)
	var cur := PackedInt32Array()
	cur.resize(N_VEG)
	for i in _veg_count:
		var t := _veg_type[i]
		var k := cur[t]
		mms[t].set_instance_transform_2d(k, Transform2D(0.0, _veg_pos[i]))
		mms[t].set_instance_color(k, TINT)
		mms[t].set_instance_custom_data(k, Color(_veg_phase[i], 0, 0, 0))
		cur[t] = k + 1


func _populate_veg_shadows(root: Node2D) -> void:
	var per := _count_per_type(_veg_type, N_VEG)
	var mms: Array = []
	for t in N_VEG:
		mms.append(_make_mm(_meshes[t], per[t], false))
		_add_mmi(root, mms[t], null)
	var cur := PackedInt32Array()
	cur.resize(N_VEG)
	for i in _veg_count:
		var t := _veg_type[i]
		var k := cur[t]
		mms[t].set_instance_transform_2d(k, Transform2D(SHEAR.x, SHEAR.y, _veg_pos[i]))
		mms[t].set_instance_color(k, SHADOW)
		cur[t] = k + 1


func _populate_creatures(root: Node2D, shadow_root: Node2D) -> void:
	var per := _count_per_type(_cr_type, N_CREATURE)
	for t in N_CREATURE:
		var mesh: Mesh = _meshes[(N_VEG + t) % _meshes.size()]
		var mm := _make_mm(mesh, per[t], false)
		_cr_mm.append(mm)
		_add_mmi(root, mm, null)
		if shadow_root != null:
			var sm := _make_mm(mesh, per[t], false)
			_cr_shadow_mm.append(sm)
			_add_mmi(shadow_root, sm, null)
	# Assign each creature a slot within its species MM, and set the colours once
	# (only transforms churn per frame).
	var cur := PackedInt32Array()
	cur.resize(N_CREATURE)
	for i in _creature_count:
		var t := _cr_type[i]
		var k := cur[t]
		_cr_slot[i] = k
		_cr_mm[t].set_instance_color(k, TINT)
		if not _cr_shadow_mm.is_empty():
			_cr_shadow_mm[t].set_instance_color(k, SHADOW)
		cur[t] = k + 1


func _count_per_type(types: PackedInt32Array, n: int) -> PackedInt32Array:
	var per := PackedInt32Array()
	per.resize(n)
	for v in types:
		per[v] += 1
	return per


# ---- Per-frame creature motion (the buffer-churn cost under test) -------

func _process(delta: float) -> void:
	if _creature_count == 0 or not show_creatures or not creatures_move:
		return
	_t += delta
	_update_creatures(delta)


func _update_creatures(delta: float) -> void:
	if _cr_mm.is_empty():
		return
	var has_shadow := not _cr_shadow_mm.is_empty()
	for i in _creature_count:
		var pos := _cr_pos[i]
		if delta > 0.0:
			_cr_head[i] += _cr_turn[i] * delta
			var dir := Vector2(cos(_cr_head[i]), sin(_cr_head[i]))
			pos += dir * (_cr_speed[i] * delta)
			pos.x = wrapf(pos.x, 0.0, _extent.x)
			pos.y = wrapf(pos.y, 0.0, _extent.y)
			_cr_pos[i] = pos
		# Transform = face heading + squash-bob (non-uniform Y scale). This is the
		# whole "animation"; rewriting it each frame dirties the instance buffer.
		var rot := _cr_head[i]
		var sy := 1.0 + 0.12 * sin(_t * 6.0 + _cr_phase[i])
		var bx := Vector2(cos(rot), sin(rot))
		var by := Vector2(-sin(rot), cos(rot)) * sy
		var t := _cr_type[i]
		var k := _cr_slot[i]
		_cr_mm[t].set_instance_transform_2d(k, Transform2D(bx, by, pos))
		if has_shadow:
			# Shadow ignores the squash so it stays grounded while the body bobs.
			_cr_shadow_mm[t].set_instance_transform_2d(k, Transform2D(SHEAR.x, SHEAR.y, pos))


# ---- Toggles -----------------------------------------------------------

func set_layer(which: String, on: bool) -> void:
	match which:
		"terrain": show_terrain = on
		"veg": show_veg = on
		"shadows": show_shadows = on
		"creatures": show_creatures = on
	rebuild()


func stats() -> Dictionary:
	return {
		"draw_nodes": _draw_nodes,
		"terrain": _terrain_count if show_terrain else 0,
		"veg": _veg_count if show_veg else 0,
		"creatures": _creature_count if show_creatures else 0,
		"moving": creatures_move and show_creatures,
		"shadows": show_shadows,
	}
