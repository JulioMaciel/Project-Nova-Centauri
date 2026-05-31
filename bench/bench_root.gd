extends Node2D

# Rendering benchmark harness. Generates faithful PolyPlus art, then renders the
# same tile layout four ways so the GPU cost of each can be read off the HUD /
# CSV:
#   MODE 1  baseline  — one Polygon2D per tile          (draw calls ≈ tiles)
#   MODE 2  native    — one MultiMesh per art type      (draw calls ≈ art types)
#   MODE 3  atlas     — one MultiMesh, baked atlas quad  (draw calls ≈ 1)
#   MODE 4  world     — layered terrain + shadows + wind-veg + moving creatures,
#                       for the two things single-layer can't show: combined
#                       OVERDRAW (toggle layers) and buffer CHURN (toggle motion)
#
# The layout (rotation, tint, art-type assignment) is precomputed once and
# reused across every mode + count so comparisons are apples-to-apples. See the
# approved plan at the repo root's sibling .claude/plans for the rationale.

const BenchArtGenRes := preload("res://bench/art_gen.gd")
const PolyArtToMeshRes := preload("res://bench/poly_art_to_mesh.gd")
const BenchAtlasBakerRes := preload("res://bench/atlas_baker.gd")
const BenchHudRes := preload("res://bench/hud.gd")
const BenchWorldRes := preload("res://bench/world_scene.gd")

enum { MODE_BASELINE = 1, MODE_NATIVE = 2, MODE_ATLAS = 3, MODE_WORLD = 4 }

const ART_TYPES := 24
const FRAME := 128.0                       # art frame size / tile world size
const PRESETS := [10000, 30000, 60000, 120000]
const MAX_PRESET := 120000
const BASELINE_CAP := 20000                # Polygon2D mode hard cap (it crawls)
const PAN_SPEED := 700.0                   # screen px/sec at zoom 1
const ZOOM_MIN := 0.005
const ZOOM_MAX := 8.0
const CREATURE_PRESETS := [0, 250, 500, 1000, 2000, 5000]  # world-mode mover count

var _arts: Array = []                      # Array[PolyPlusArt]
var _meshes: Array = []                    # Array[ArrayMesh], aligned to _arts
var _quad_mesh: ArrayMesh
var _atlas_material: ShaderMaterial
var _rects: Array = []                     # Array[Rect2], aligned to _arts

# Precomputed per-instance layout (sized MAX_PRESET; positions derived per build).
var _rot := PackedFloat32Array()
var _tint := PackedColorArray()
var _type := PackedInt32Array()

var _mode := MODE_NATIVE
var _count_idx := 1                        # PRESETS[1] = 30000
var _render_nodes := 0
var _baseline_capped := false
var _busy := true                          # blocks input during init / sweep

var _creature_idx := 3                     # CREATURE_PRESETS[3] = 1000
var _creature_count := 1000
var _world_node                            # BenchWorld (untyped), only in MODE_WORLD

var _renderer_label := ""                  # actual active renderer (CSV label)
var _msaa_label := "off"                   # active 2D MSAA (CSV label)

var _world: Node2D
var _camera: Camera2D
var _hud                                   # BenchHud (untyped to avoid class-cache coupling)
var _grid_center := Vector2.ZERO


func _ready() -> void:
	# Uncap the frame rate so fps reflects true GPU/CPU headroom instead of
	# pegging at the monitor refresh — otherwise light modes all read the same.
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	Engine.max_fps = 0
	# Optional 2D MSAA via `-- msaa2x|msaa4x|msaa8x` (Mobile/Forward+ only; a no-op
	# on Compatibility). Lets us measure the cost of the edge AA Mobile unlocks.
	var vp := get_viewport()
	var margs := OS.get_cmdline_user_args()
	if margs.has("msaa8x"): vp.msaa_2d = Viewport.MSAA_8X
	elif margs.has("msaa4x"): vp.msaa_2d = Viewport.MSAA_4X
	elif margs.has("msaa2x"): vp.msaa_2d = Viewport.MSAA_2X
	_renderer_label = RenderingServer.get_current_rendering_method()
	_msaa_label = _msaa_to_label(vp.msaa_2d)
	print("[bench] renderer=%s msaa=%s" % [_renderer_label, _msaa_label])
	_world = Node2D.new()
	add_child(_world)
	_camera = Camera2D.new()
	_camera.zoom = Vector2(0.05, 0.05)
	add_child(_camera)
	_camera.make_current()
	_hud = BenchHudRes.new()
	add_child(_hud)
	await _init_async()


func _init_async() -> void:
	print("[bench] generating %d art pieces..." % ART_TYPES)
	_arts = BenchArtGenRes.generate(ART_TYPES)
	for art in _arts:
		_meshes.append(PolyArtToMeshRes.to_array_mesh(art))
	_precompute_layout()

	print("[bench] baking atlas...")
	var baked: Dictionary = await BenchAtlasBakerRes.bake(self, _meshes, FRAME, 128)
	_quad_mesh = baked.quad_mesh
	_atlas_material = baked.material
	_rects = baked.rects
	print("[bench] ready. 1/2/3 modes, [ ] count, wheel/+- zoom, F sweep.")

	_busy = false
	# Command-line auto-runs for batch: `-- sweep` (modes 1-3), `-- worldsweep`.
	var args := OS.get_cmdline_user_args()
	if args.has("sweep"):
		_run_sweep()
	elif args.has("worldsweep"):
		_mode = MODE_WORLD
		_rebuild(true)
		_run_world_sweep()
	else:
		_rebuild(true)


# ---- Layout -------------------------------------------------------------

func _precompute_layout() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	_rot.resize(MAX_PRESET)
	_tint.resize(MAX_PRESET)
	_type.resize(MAX_PRESET)
	for i in MAX_PRESET:
		_rot[i] = rng.randf_range(-0.18, 0.18)
		# Tint stays near-white so the authored vertex colours dominate.
		_tint[i] = Color(rng.randf_range(0.82, 1.0), rng.randf_range(0.82, 1.0),
			rng.randf_range(0.82, 1.0), 1.0)
		_type[i] = i % ART_TYPES


# Square-ish grid for `count` tiles; returns columns and sets `_grid_center`.
func _grid_cols(count: int) -> int:
	var cols := int(ceil(sqrt(float(count))))
	var rows := int(ceil(float(count) / float(cols)))
	_grid_center = Vector2(cols * FRAME * 0.5, rows * FRAME * 0.5)
	return cols


func _pos_at(i: int, cols: int) -> Vector2:
	return Vector2(float(i % cols) * FRAME, float(i / cols) * FRAME)


# ---- Build per mode -----------------------------------------------------

func _rebuild(refit: bool) -> void:
	for c in _world.get_children():
		c.queue_free()
	_world_node = null
	_baseline_capped = false
	var count: int = PRESETS[_count_idx]
	match _mode:
		MODE_BASELINE: _build_baseline(count)
		MODE_NATIVE: _build_native(count)
		MODE_ATLAS: _build_atlas(count)
		MODE_WORLD: _build_world(count)
	_camera.position = _grid_center
	if refit:
		_fit_zoom(count)


func _build_world(count: int) -> void:
	_grid_cols(count)  # sets _grid_center to the terrain grid centre
	var w = BenchWorldRes.new()
	_world.add_child(w)
	_world_node = w
	# veg at 1:1 terrain density so any visible patch overlaps → real overdraw.
	w.setup(_meshes, FRAME, count, count, _creature_count)
	_render_nodes = w.draw_nodes()


func _build_baseline(count: int) -> void:
	var eff: int = mini(count, BASELINE_CAP)
	_baseline_capped = eff < count
	var cols := _grid_cols(count)
	for i in eff:
		var art: Resource = _arts[_type[i]]
		var p := Polygon2D.new()
		p.polygon = art.polygon
		p.polygons = art.render_polygons()
		p.vertex_colors = art.vertex_colors
		p.uv = art.uv
		p.position = _pos_at(i, cols)
		p.rotation = _rot[i]
		p.modulate = _tint[i]
		_world.add_child(p)
	_render_nodes = eff


func _build_native(count: int) -> void:
	var cols := _grid_cols(count)
	var per_type := PackedInt32Array()
	per_type.resize(ART_TYPES)
	for i in count:
		per_type[_type[i]] += 1

	var mmis: Array = []
	var nodes := 0
	for t in ART_TYPES:
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_2D
		mm.use_colors = true
		mm.mesh = _meshes[t]
		mm.instance_count = per_type[t]
		var mmi := MultiMeshInstance2D.new()
		mmi.multimesh = mm
		_world.add_child(mmi)
		mmis.append(mmi)
		if per_type[t] > 0:
			nodes += 1

	var cursors := PackedInt32Array()
	cursors.resize(ART_TYPES)
	for i in count:
		var t := _type[i]
		var mm: MultiMesh = mmis[t].multimesh
		var k := cursors[t]
		mm.set_instance_transform_2d(k, Transform2D(_rot[i], _pos_at(i, cols)))
		mm.set_instance_color(k, _tint[i])
		cursors[t] = k + 1
	_render_nodes = nodes


func _build_atlas(count: int) -> void:
	var cols := _grid_cols(count)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_2D
	mm.use_colors = true
	mm.use_custom_data = true
	mm.mesh = _quad_mesh
	mm.instance_count = count
	for i in count:
		var r: Rect2 = _rects[_type[i]]
		mm.set_instance_transform_2d(i, Transform2D(_rot[i], _pos_at(i, cols)))
		mm.set_instance_color(i, _tint[i])
		mm.set_instance_custom_data(i, Color(r.position.x, r.position.y, r.size.x, r.size.y))
	var mmi := MultiMeshInstance2D.new()
	mmi.multimesh = mm
	mmi.material = _atlas_material
	_world.add_child(mmi)
	_render_nodes = 1


# ---- Camera / input -----------------------------------------------------

func _fit_zoom(count: int) -> void:
	var cols := _grid_cols(count)
	var rows := int(ceil(float(count) / float(cols)))
	var block := Vector2(cols * FRAME, rows * FRAME)
	var vp := get_viewport().get_visible_rect().size
	var z: float = minf(vp.x / block.x, vp.y / block.y) * 0.92
	_set_zoom(z)


func _set_zoom(z: float) -> void:
	var cz: float = clampf(z, ZOOM_MIN, ZOOM_MAX)
	_camera.zoom = Vector2(cz, cz)


func _unhandled_input(e: InputEvent) -> void:
	if _busy:
		return
	if e is InputEventMouseButton and e.pressed:
		if e.button_index == MOUSE_BUTTON_WHEEL_UP:
			_set_zoom(_camera.zoom.x * 1.1)
		elif e.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_set_zoom(_camera.zoom.x * 0.9)
	elif e is InputEventKey and e.pressed and not e.echo:
		match e.keycode:
			KEY_1: _switch_mode(MODE_BASELINE)
			KEY_2: _switch_mode(MODE_NATIVE)
			KEY_3: _switch_mode(MODE_ATLAS)
			KEY_4: _switch_mode(MODE_WORLD)
			KEY_BRACKETLEFT: _step_count(-1)
			KEY_BRACKETRIGHT: _step_count(1)
			KEY_EQUAL, KEY_KP_ADD: _set_zoom(_camera.zoom.x * 1.1)
			KEY_MINUS, KEY_KP_SUBTRACT: _set_zoom(_camera.zoom.x * 0.9)
			KEY_F: _run_sweep()
			# World-mode only: layer toggles, motion toggle, creature count, sweep.
			KEY_T: _toggle_layer("terrain")
			KEY_G: _toggle_layer("veg")
			KEY_H: _toggle_layer("shadows")
			KEY_C: _toggle_layer("creatures")
			KEY_M: _toggle_motion()
			KEY_COMMA: _step_creatures(-1)
			KEY_PERIOD: _step_creatures(1)
			KEY_V: if _mode == MODE_WORLD: _run_world_sweep()


func _switch_mode(m: int) -> void:
	if m == _mode:
		return
	_mode = m
	_rebuild(m == MODE_WORLD)   # refit entering world; keep zoom otherwise


func _step_count(dir: int) -> void:
	_count_idx = clampi(_count_idx + dir, 0, PRESETS.size() - 1)
	_rebuild(true)    # refit on count change


func _toggle_layer(which: String) -> void:
	if _mode != MODE_WORLD or _world_node == null:
		return
	var cur: bool = {
		"terrain": _world_node.show_terrain, "veg": _world_node.show_veg,
		"shadows": _world_node.show_shadows, "creatures": _world_node.show_creatures,
	}[which]
	_world_node.set_layer(which, not cur)
	_render_nodes = _world_node.draw_nodes()


func _toggle_motion() -> void:
	if _mode != MODE_WORLD or _world_node == null:
		return
	_world_node.creatures_move = not _world_node.creatures_move


func _step_creatures(dir: int) -> void:
	if _mode != MODE_WORLD:
		return
	_creature_idx = clampi(_creature_idx + dir, 0, CREATURE_PRESETS.size() - 1)
	_creature_count = CREATURE_PRESETS[_creature_idx]
	_rebuild(false)


func _process(_dt: float) -> void:
	if _busy:
		_push_hud()
		return
	var move := Vector2.ZERO
	if Input.is_key_pressed(KEY_LEFT): move.x -= 1.0
	if Input.is_key_pressed(KEY_RIGHT): move.x += 1.0
	if Input.is_key_pressed(KEY_UP): move.y -= 1.0
	if Input.is_key_pressed(KEY_DOWN): move.y += 1.0
	if move != Vector2.ZERO:
		_camera.position += move * (PAN_SPEED * _dt) / _camera.zoom.x
	_push_hud()


func _push_hud() -> void:
	if _hud == null:
		return
	if _mode == MODE_WORLD and _world_node != null:
		var st: Dictionary = _world_node.stats()
		var total: int = int(st.terrain) + int(st.veg) + int(st.creatures)
		_hud.update_context({
			"mode_name": _mode_name(),
			"per_layer": total / maxi(1, _render_nodes),
			"total": total,
			"art_types": ART_TYPES,
			"layers": _render_nodes,
			"zoom": _camera.zoom.x,
			"tile_px": FRAME * _camera.zoom.x,
			"renderer": "%s  msaa:%s" % [_renderer_label, _msaa_label],
			"note": "T:%s G:%s H:%s creat:%d mov:%s" % [
				_onoff(int(st.terrain) > 0), _onoff(int(st.veg) > 0),
				_onoff(st.shadows), int(st.creatures), _onoff(st.moving)],
		})
		return
	var count: int = PRESETS[_count_idx]
	var total: int = mini(count, BASELINE_CAP) if _mode == MODE_BASELINE else count
	var mname := _mode_name()
	if _busy and _arts.is_empty():
		mname = "baking..."
	_hud.update_context({
		"mode_name": mname,
		"per_layer": (total / maxi(1, _render_nodes)),
		"total": total,
		"art_types": ART_TYPES,
		"layers": _render_nodes,
		"zoom": _camera.zoom.x,
		"tile_px": FRAME * _camera.zoom.x,
		"renderer": "%s  msaa:%s" % [_renderer_label, _msaa_label],
	})


func _onoff(b: bool) -> String:
	return "Y" if b else "-"


func _msaa_to_label(m: int) -> String:
	match m:
		Viewport.MSAA_2X: return "2x"
		Viewport.MSAA_4X: return "4x"
		Viewport.MSAA_8X: return "8x"
	return "off"


func _mode_name() -> String:
	match _mode:
		MODE_BASELINE:
			return "1 baseline (Polygon2D/tile)%s" % (" [CAP 20k]" if _baseline_capped else "")
		MODE_NATIVE:
			return "2 native MultiMesh/type"
		MODE_ATLAS:
			return "3 atlas MultiMesh (1 node)"
		MODE_WORLD:
			return "4 world (layered + moving)"
	return "-"


# ---- Automated sweep ----------------------------------------------------

func _run_sweep() -> void:
	if _busy:
		return
	_busy = true
	print("[bench] sweep started...")
	var dir := "user://nc_bench"
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir + "/results.csv"
	var existed := FileAccess.file_exists(path)
	var f := FileAccess.open(path, FileAccess.READ_WRITE if existed else FileAccess.WRITE)
	if existed:
		f.seek_end()
	else:
		f.store_line("timestamp,renderer,msaa,mode,count,zoom_label,zoom,tile_px,fps,frame_ms,draw_calls,primitives,video_mem_mb,texture_mem_mb,render_nodes")
	var ts := Time.get_datetime_string_from_system()

	var zooms := [["near", 0.5], ["far", 3.0 / FRAME]]
	for mode in [MODE_BASELINE, MODE_NATIVE, MODE_ATLAS]:
		_mode = mode
		for ci in PRESETS.size():
			_count_idx = ci
			_rebuild(false)
			var count: int = PRESETS[ci]
			for zl in zooms:
				_set_zoom(zl[1])
				var s: Dictionary = await _settle_and_sample(45, 60)
				var tile_px := FRAME * float(zl[1])
				f.store_line("%s,%s,%s,%d,%d,%s,%.4f,%.2f,%d,%.3f,%d,%d,%.2f,%.2f,%d" % [
					ts, _renderer_label, _msaa_label, mode, count, zl[0], float(zl[1]), tile_px,
					s.fps, s.frame_ms, s.draw_calls, s.primitives,
					s.video_mem / 1048576.0, s.texture_mem / 1048576.0, _render_nodes])
				f.flush()  # survive an early quit mid-sweep
	f.close()
	print("[bench] sweep done -> ", ProjectSettings.globalize_path(path))
	_busy = false
	# Chain the world sweep so `F` / `-- sweep` covers all four modes in one go.
	# The modes loop left _count_idx at the last preset; pin world terrain to 30k.
	_count_idx = 1
	await _run_world_sweep()


# ---- World sweep: overdraw + creature buffer churn ----------------------

func _run_world_sweep() -> void:
	if _busy:
		return
	if _world_node == null:
		_mode = MODE_WORLD
		_rebuild(true)
	_busy = true
	print("[bench] world sweep started...")
	var dir := "user://nc_bench"
	DirAccess.make_dir_recursive_absolute(dir)
	var path := dir + "/world_results.csv"
	var existed := FileAccess.file_exists(path)
	var f := FileAccess.open(path, FileAccess.READ_WRITE if existed else FileAccess.WRITE)
	if existed:
		f.seek_end()
	else:
		f.store_line("timestamp,renderer,msaa,phase,terrain_count,veg_count,creature_count,moving,layers,zoom,tile_px,fps,frame_ms,draw_calls,primitives,draw_nodes")
	var ts := Time.get_datetime_string_from_system()
	var terrain: int = PRESETS[_count_idx]
	# Mid zoom (~24 px/tile): a populated patch fills the screen so stacked layers
	# actually overlap → real overdraw (far zoom would go sub-pixel).
	var zoom := 24.0 / FRAME
	_camera.position = _world_node.center()
	_set_zoom(zoom)
	var tile_px := FRAME * zoom

	# Phase A — buffer churn: all layers on, vary mover count × motion. The
	# (moving − static) frame_ms delta at each count is the per-frame upload cost.
	for cc in [0, 500, 1000, 2000, 5000]:
		for moving in [false, true]:
			_config_world(terrain, terrain, cc, true, true, true, true, moving)
			var s: Dictionary = await _settle_and_sample(45, 60)
			_write_world_row(f, ts, "churn", terrain, terrain, cc, moving, "T+G+H+C", zoom, tile_px, s)

	# Phase B — overdraw: add layers one at a time, fixed movers. Consecutive
	# frame_ms deltas = each layer's added cost (mostly overdraw).
	var combos := [
		["T", true, false, false, false],
		["T+G", true, true, false, false],
		["T+G+H", true, true, true, false],
		["T+G+H+C", true, true, true, true],
	]
	for combo in combos:
		var creatures_on: bool = combo[4]
		_config_world(terrain, terrain, 1000, combo[1], combo[2], combo[3], creatures_on, true)
		var s2: Dictionary = await _settle_and_sample(45, 60)
		_write_world_row(f, ts, "overdraw", terrain, terrain,
			(1000 if creatures_on else 0), true, combo[0], zoom, tile_px, s2)

	f.close()
	print("[bench] world sweep done -> ", ProjectSettings.globalize_path(path))
	_busy = false
	_rebuild(true)


func _config_world(terrain: int, veg: int, creatures: int,
		t: bool, g: bool, h: bool, c: bool, moving: bool) -> void:
	_world_node.show_terrain = t
	_world_node.show_veg = g
	_world_node.show_shadows = h
	_world_node.show_creatures = c
	_world_node.setup(_meshes, FRAME, terrain, veg, creatures)
	_world_node.creatures_move = moving
	_render_nodes = _world_node.draw_nodes()


func _write_world_row(f: FileAccess, ts: String, phase: String, terrain: int, veg: int,
		creatures: int, moving: bool, layers: String, zoom: float, tile_px: float, s: Dictionary) -> void:
	f.store_line("%s,%s,%s,%s,%d,%d,%d,%s,%s,%.4f,%.2f,%d,%.3f,%d,%d,%d" % [
		ts, _renderer_label, _msaa_label, phase, terrain, veg, creatures, ("yes" if moving else "no"), layers,
		zoom, tile_px, s.fps, s.frame_ms, s.draw_calls, s.primitives, _render_nodes])
	f.flush()


# Wait for the build to settle, then time `avg` frames by wall clock. We do NOT
# use Performance.TIME_FPS here: it's a ~1s smoothed average, so a short sample
# right after a rebuild stall reads garbage (e.g. "1 fps" or quantized steps).
# Wall-clock timing is accurate with vsync off. Draw-call/primitive/mem counters
# are exact per-frame, so a single read at the end is representative.
func _settle_and_sample(wait: int, avg: int) -> Dictionary:
	for _n in wait:
		await get_tree().process_frame
	var t0 := Time.get_ticks_usec()
	for _n in avg:
		await get_tree().process_frame
	var elapsed_s: float = float(Time.get_ticks_usec() - t0) / 1_000_000.0
	var m := BenchHudRes.read_metrics()
	return {
		"fps": int(round(float(avg) / maxf(0.0001, elapsed_s))),
		"frame_ms": elapsed_s / float(avg) * 1000.0,
		"draw_calls": m.draw_calls,
		"primitives": m.primitives,
		"video_mem": m.video_mem,
		"texture_mem": m.texture_mem,
	}
