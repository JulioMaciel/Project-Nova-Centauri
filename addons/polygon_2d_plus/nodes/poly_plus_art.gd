@tool
class_name PolyPlusArt extends Resource

# A single PolyPlus art piece, persisted as a `.tres` file in `res://`.
# Authoritative store for the art's geometry, colours, layer model, and
# the per-art settings (frame, mirror, locks). Instances in the scene
# tree are `PolyPlusInstance` nodes that hold an `art` reference and copy
# these arrays onto the underlying `Polygon2D` for rendering.
#
# Serialized fields are intentionally minimal. Editor workflow state
# (selection, hover, active layer, snap, ribbon paint colour, edge-insert
# toggle, …) stays on `EditSession`, not here.

# ---- Art data.

@export var polygon: PackedVector2Array = PackedVector2Array()
@export var vertex_colors: PackedColorArray = PackedColorArray()
@export var uv: PackedVector2Array = PackedVector2Array()
# Each entry is a 3-vertex `PackedInt32Array` (a Blender-layer triangle).
@export var blender_layer: Array[PackedInt32Array] = []
# Each entry is an N-vertex `PackedInt32Array` (a closed-loop Polygon outline).
@export var polygon_layers: Array[PackedInt32Array] = []


# Backward-compat shim: pre-rename `.tres` files serialized these arrays as
# `tri_layer` / `poly_layers`. Route those names to the new fields on load.
func _set(p: StringName, v) -> bool:
	if p == &"tri_layer":
		blender_layer = v
		return true
	if p == &"poly_layers":
		polygon_layers = v
		return true
	return false

# ---- Per-art settings.

@export var frame_size: int = 128
@export var mirror_enabled: bool = false
@export var mirror_axis_x: float = 64.0
@export var locked_verts: PackedInt32Array = PackedInt32Array()


# Flat view of the layers in the order the engine renders them — Blender
# triangles first, then each Polygon layer as an N-gon entry. Called by
# `PolyPlusInstance` to feed `Polygon2D.polygons`. The renderer
# triangulates each entry independently, so a 3-vertex entry is its own
# triangle and an N>3 entry is N-gon-triangulated; the Blender/Polygon
# distinction is editor-side only and doesn't matter to the engine.
func render_polygons() -> Array:
	var out: Array = []
	for tri in blender_layer:
		out.append(tri)
	for poly in polygon_layers:
		out.append(poly)
	return out


# True iff `vertex_idx` is referenced by any layer's entry. Used by the
# editor's "drop orphan" pass (Compact) and by remove-vertex to decide
# whether a vertex slot in `polygon` is now safe to delete.
func is_vertex_referenced(vertex_idx: int) -> bool:
	for tri in blender_layer:
		if tri.has(vertex_idx):
			return true
	for poly in polygon_layers:
		if poly.has(vertex_idx):
			return true
	return false
