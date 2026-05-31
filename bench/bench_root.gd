extends Node2D

# Rendering benchmark harness. Generates faithful PolyPlus art once, then hands a
# shared, precomputed layout to one of five mode scenes so the GPU cost of each can
# be read off the HUD / CSV:
#   MODE 1  baseline   — one Polygon2D per tile          (draw calls ≈ tiles)
#   MODE 2  native     — one MultiMesh per art type      (draw calls ≈ art types)
#   MODE 3  atlas      — one MultiMesh, baked atlas quad  (draw calls ≈ 1)
#   MODE 4  world      — layered terrain + shadows + wind-veg + moving creatures
#   MODE 5  characters — recolourable pawns + animated eyes
#
# Each mode lives in its own scene + script under res://bench/modes/ (all extending
# BenchMode); this file is the harness that owns everything they share: the assets,
# the camera, the HUD, the selection model (which mode + how many instances), input
# routing, and the automated sweeps. The layout (rotation, tint, art-type) is
# precomputed once and reused across every mode + count so comparisons are
# apples-to-apples. See the approved plan at the repo root's sibling .claude/plans.

const BenchArtGenRes := preload("res://bench/art_gen.gd")
const PolyArtToMeshRes := preload("res://bench/poly_art_to_mesh.gd")
const BenchAtlasBakerRes := preload("res://bench/atlas_baker.gd")
const BenchHudRes := preload("res://bench/hud.gd")
const HumanoidGenRes := preload("res://bench/humanoid_gen.gd")

enum { MODE_BASELINE = 1, MODE_NATIVE = 2, MODE_ATLAS = 3, MODE_WORLD = 4, MODE_CHARACTERS = 5 }

const MODE_SCENES := {
	MODE_BASELINE: preload("res://bench/modes/mode_baseline.tscn"),
	MODE_NATIVE: preload("res://bench/modes/mode_native.tscn"),
	MODE_ATLAS: preload("res://bench/modes/mode_atlas.tscn"),
	MODE_WORLD: preload("res://bench/modes/mode_world.tscn"),
	MODE_CHARACTERS: preload("res://bench/modes/mode_characters.tscn"),
}

const ART_TYPES := 24
const FRAME := BenchMode.FRAME             # art frame size / tile world size
const PRESETS := [10000, 30000, 60000, 120000]
const MAX_PRESET := 120000
const PAN_SPEED := 700.0                   # screen px/sec at zoom 1
const ZOOM_MIN := 0.005
const ZOOM_MAX := 8.0
const CREATURE_PRESETS := [0, 250, 500, 1000, 2000, 5000]  # world-mode mover count
const CHAR_PRESETS := [100, 500, 1000, 2000, 5000]         # characters-mode pawn count

# ---- Shared assets (built once, injected into every mode) ----------------
var _arts: Array = []                      # Array[PolyPlusArt]
var _meshes: Array = []                    # Array[ArrayMesh], aligned to _arts
var _quad_mesh: ArrayMesh
var _atlas_material: ShaderMaterial
var _rects: Array = []                     # Array[Rect2], aligned to _arts

# Precomputed per-instance layout (sized MAX_PRESET; positions derived per build).
var _rot := PackedFloat32Array()
var _tint := PackedColorArray()
var _type := PackedInt32Array()

var _char_art: Resource                    # the humanoid PolyPlusArt (one species)
var _char_plan: Dictionary = {}            # its render plan (built once)

# ---- Selection model (owned here so it persists across mode switches) ----
var _mode_id := MODE_NATIVE
var _mode                                  # current BenchMode node (untyped)
var _count_idx := 1                        # PRESETS[1] = 30000 (modes 1-4)
var _char_idx := 1                         # CHAR_PRESETS[1] = 500 (mode 5)
var _creature_idx := 3                     # CREATURE_PRESETS[3] = 1000 (mode 4)
var _busy := true                          # blocks input during init / sweep

var _renderer_label := ""                  # actual active renderer (CSV label)
var _msaa_label := "off"                   # active 2D MSAA (CSV label)

var _world: Node2D                         # container the active mode is parented to
var _camera: Camera2D
var _hud                                   # BenchHud (untyped to avoid class-cache coupling)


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

	# Characters: one humanoid art (a "species"), split into per-role parts once.
	_char_art = HumanoidGenRes.generate()
	_char_plan = PolyArtToMeshRes.build_render_plan(_char_art)
	print("[bench] character plan: %d parts (%s)" % [
		_char_plan.parts.size(), BenchMode.part_kinds(_char_plan)])
	print("[bench] ready. 1-5 modes, [ ] count, wheel/+- zoom, F sweep.")

	_busy = false
	# Command-line auto-runs for batch: `-- sweep` (modes 1-3), `-- worldsweep`.
	var args := OS.get_cmdline_user_args()
	if args.has("sweep"):
		_run_sweep()
	elif args.has("worldsweep"):
		_activate_mode(MODE_WORLD, true)
		_run_world_sweep()
	else:
		_activate_mode(_mode_id, true)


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


func _shared() -> Dictionary:
	return {
		"arts": _arts, "meshes": _meshes, "quad_mesh": _quad_mesh,
		"atlas_material": _atlas_material, "rects": _rects,
		"rot": _rot, "tint": _tint, "type_idx": _type, "char_plan": _char_plan,
	}


# ---- Mode lifecycle -----------------------------------------------------

# Swap in a fresh instance of mode `id`, inject the shared assets, build, and
# (optionally) fit the camera. Freeing + reinstancing mirrors the old per-mode
# rebuild and resets world layer toggles to their defaults, as before.
func _activate_mode(id: int, refit: bool) -> void:
	if _mode != null:
		_mode.queue_free()
		_mode = null
	_mode_id = id
	var inst = MODE_SCENES[id].instantiate()
	inst.inject(_shared())
	_world.add_child(inst)
	_mode = inst
	_build_current(refit)


# Push the current selection's count onto the active mode and rebuild it.
func _build_current(refit: bool) -> void:
	if _mode == null:
		return
	match _mode_id:
		MODE_CHARACTERS:
			_mode.count = CHAR_PRESETS[_char_idx]
		MODE_WORLD:
			_mode.count = PRESETS[_count_idx]
			_mode.creature_count = CREATURE_PRESETS[_creature_idx]
		_:
			_mode.count = PRESETS[_count_idx]
	_mode.build()
	_camera.position = _mode.grid_center
	if refit:
		_fit_zoom()


# ---- Camera / input -----------------------------------------------------

func _fit_zoom() -> void:
	var count: int = _mode.count
	var spacing: float = _mode.spacing()
	var cols: int = _mode.fit_cols(count)
	var rows := int(ceil(float(count) / float(cols)))
	var block := Vector2(cols * spacing, rows * spacing)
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
			KEY_5: _switch_mode(MODE_CHARACTERS)
			KEY_BRACKETLEFT: _step_count(-1)
			KEY_BRACKETRIGHT: _step_count(1)
			KEY_EQUAL, KEY_KP_ADD: _set_zoom(_camera.zoom.x * 1.1)
			KEY_MINUS, KEY_KP_SUBTRACT: _set_zoom(_camera.zoom.x * 0.9)
			KEY_F: _run_sweep()
			# World-mode count + sweep (creature count persists across rebuilds).
			KEY_COMMA: _step_creatures(-1)
			KEY_PERIOD: _step_creatures(1)
			KEY_V: if _mode_id == MODE_WORLD: _run_world_sweep()
			# Anything else (e.g. world layer toggles T/G/H/C/M) goes to the mode.
			_:
				if _mode != null:
					_mode.handle_key(e.keycode)


func _switch_mode(m: int) -> void:
	if m == _mode_id:
		return
	# Refit entering world / characters (their grids are at a different scale);
	# keep zoom otherwise so 1↔2↔3 stay comparable.
	_activate_mode(m, m == MODE_WORLD or m == MODE_CHARACTERS)


func _step_count(dir: int) -> void:
	if _mode_id == MODE_CHARACTERS:
		_char_idx = clampi(_char_idx + dir, 0, CHAR_PRESETS.size() - 1)
	else:
		_count_idx = clampi(_count_idx + dir, 0, PRESETS.size() - 1)
	_build_current(true)    # refit on count change


func _step_creatures(dir: int) -> void:
	if _mode_id != MODE_WORLD:
		return
	_creature_idx = clampi(_creature_idx + dir, 0, CREATURE_PRESETS.size() - 1)
	_build_current(false)


func _process(_dt: float) -> void:
	if _busy:
		_push_hud()
		return
	if _mode != null:
		_mode.process_mode(_dt)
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
	var ctx: Dictionary = _mode.hud_context() if _mode != null else {"mode_name": "baking..."}
	# Camera + renderer fields are the harness's to report; the mode owns the rest.
	ctx["zoom"] = _camera.zoom.x
	ctx["tile_px"] = FRAME * _camera.zoom.x
	ctx["renderer"] = "%s  msaa:%s" % [_renderer_label, _msaa_label]
	_hud.update_context(ctx)


func _msaa_to_label(m: int) -> String:
	match m:
		Viewport.MSAA_2X: return "2x"
		Viewport.MSAA_4X: return "4x"
		Viewport.MSAA_8X: return "8x"
	return "off"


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
	for mode_id in [MODE_BASELINE, MODE_NATIVE, MODE_ATLAS]:
		_activate_mode(mode_id, false)
		for ci in PRESETS.size():
			_count_idx = ci
			_build_current(false)
			var count: int = PRESETS[ci]
			for zl in zooms:
				_set_zoom(zl[1])
				var s: Dictionary = await _settle_and_sample(45, 60)
				var tile_px := FRAME * float(zl[1])
				f.store_line("%s,%s,%s,%d,%d,%s,%.4f,%.2f,%d,%.3f,%d,%d,%.2f,%.2f,%d" % [
					ts, _renderer_label, _msaa_label, mode_id, count, zl[0], float(zl[1]), tile_px,
					s.fps, s.frame_ms, s.draw_calls, s.primitives,
					s.video_mem / 1048576.0, s.texture_mem / 1048576.0, _mode.render_nodes])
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
	if _mode_id != MODE_WORLD or _mode == null:
		_activate_mode(MODE_WORLD, true)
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
	_camera.position = _mode.center()
	_set_zoom(zoom)
	var tile_px := FRAME * zoom

	# Phase A — buffer churn: all layers on, vary mover count × motion. The
	# (moving − static) frame_ms delta at each count is the per-frame upload cost.
	for cc in [0, 500, 1000, 2000, 5000]:
		for moving in [false, true]:
			_mode.configure(terrain, terrain, cc, true, true, true, true, moving)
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
		_mode.configure(terrain, terrain, 1000, combo[1], combo[2], combo[3], creatures_on, true)
		var s2: Dictionary = await _settle_and_sample(45, 60)
		_write_world_row(f, ts, "overdraw", terrain, terrain,
			(1000 if creatures_on else 0), true, combo[0], zoom, tile_px, s2)

	f.close()
	print("[bench] world sweep done -> ", ProjectSettings.globalize_path(path))
	_busy = false
	_build_current(true)


func _write_world_row(f: FileAccess, ts: String, phase: String, terrain: int, veg: int,
		creatures: int, moving: bool, layers: String, zoom: float, tile_px: float, s: Dictionary) -> void:
	f.store_line("%s,%s,%s,%s,%d,%d,%d,%s,%s,%.4f,%.2f,%d,%.3f,%d,%d,%d" % [
		ts, _renderer_label, _msaa_label, phase, terrain, veg, creatures, ("yes" if moving else "no"), layers,
		zoom, tile_px, s.fps, s.frame_ms, s.draw_calls, s.primitives, _mode.render_nodes])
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
