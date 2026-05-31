class_name BenchMode
extends Node2D

# Shared base for every benchmark mode (modes 1-5). Each concrete mode lives in
# its own scene + script under res://bench/modes/ and overrides the small virtual
# interface below; everything they have in common — the shared art/layout assets,
# the grid maths, and the HUD/CSV plumbing — lives here so no mode duplicates it.
#
# The root harness (bench_root.gd) owns the selection model (which mode, how many
# instances) and the camera. It injects the shared assets once via inject(), sets
# `count` before each build(), then reads back `render_nodes` + `grid_center` and
# merges hud_context() into the HUD. Modes never touch the camera, the CSV, or
# each other.

const FRAME := 128.0                       # art frame size / tile world size

# ---- Shared assets (injected by the root after instancing) --------------
# All references, all built once by the root so every mode renders the *same*
# layout and the comparison stays apples-to-apples.
var arts: Array = []                       # Array[PolyPlusArt]
var meshes: Array = []                     # Array[ArrayMesh], aligned to arts
var quad_mesh: ArrayMesh                   # baked atlas quad (atlas mode)
var atlas_material: ShaderMaterial         # atlas quad material
var rects: Array = []                      # Array[Rect2] atlas cells, aligned to arts
var rot := PackedFloat32Array()            # per-instance rotation
var tint := PackedColorArray()             # per-instance tint
var type_idx := PackedInt32Array()         # per-instance art-type index
var char_plan: Dictionary = {}             # humanoid render plan (characters mode)

# ---- Per-build state the root reads back --------------------------------
var count := 0                             # instance count for this build (set by root)
var render_nodes := 0                      # draw-node count produced by build()
var grid_center := Vector2.ZERO            # centre of the built layout (camera target)


# Copy the shared asset references in from the root. Cheap — all by reference.
func inject(s: Dictionary) -> void:
	arts = s.get("arts", arts)
	meshes = s.get("meshes", meshes)
	quad_mesh = s.get("quad_mesh", quad_mesh)
	atlas_material = s.get("atlas_material", atlas_material)
	rects = s.get("rects", rects)
	rot = s.get("rot", rot)
	tint = s.get("tint", tint)
	type_idx = s.get("type_idx", type_idx)
	char_plan = s.get("char_plan", char_plan)


# ---- Shared grid helpers (set grid_center as a side effect) -------------

# Square-ish grid for `n` tiles at FRAME spacing; returns columns.
func grid_cols(n: int) -> int:
	var cols := int(ceil(sqrt(float(n))))
	var rows := int(ceil(float(n) / float(cols)))
	grid_center = Vector2(cols * FRAME * 0.5, rows * FRAME * 0.5)
	return cols


func pos_at(i: int, cols: int) -> Vector2:
	return Vector2(float(i % cols) * FRAME, float(i / cols) * FRAME)


# Square-ish grid centre for `n` items at an arbitrary world spacing.
func grid_cols_spaced(n: int, spacing: float) -> int:
	var cols := int(ceil(sqrt(float(max(1, n)))))
	var rows := int(ceil(float(n) / float(cols)))
	grid_center = Vector2(cols * spacing * 0.5, rows * spacing * 0.5)
	return cols


# ---- Virtual interface (overridden per mode) ----------------------------

# Build the mode's render nodes as children of self for the current `count`.
func build() -> void:
	pass

# World spacing between layout cells (FRAME for tile modes; overridden elsewhere).
func spacing() -> float:
	return FRAME

# Columns used by the root's fit-to-view (mirrors how build() lays the grid out).
func fit_cols(n: int) -> int:
	return grid_cols(n)

# HUD field name for this mode.
func mode_label() -> String:
	return "-"

# Mode-specific HUD fields; the root adds zoom / tile_px / renderer.
func hud_context() -> Dictionary:
	return {}

# Per-frame mode work (e.g. eye animation). BenchWorld animates itself.
func process_mode(_dt: float) -> void:
	pass

# Mode-specific key (returns true if consumed). The root keeps count/zoom/sweep.
func handle_key(_keycode: int) -> bool:
	return false


# ---- Shared formatting (used by modes + the root's HUD/print) -----------

static func onoff(b: bool) -> String:
	return "Y" if b else "-"


static func part_kinds(plan: Dictionary) -> String:
	var out := PackedStringArray()
	for p in plan.parts:
		out.append(String(p.kind))
	return ", ".join(out)
