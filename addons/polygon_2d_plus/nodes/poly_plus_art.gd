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
# Parallel to `blender_layer`: the Blender-layer index (0..N-1) each triangle
# belongs to. The singleton Blender layer was split into N independent named
# layers; this tags which one owns each triangle. A missing / short entry is
# treated as group 0 by the editor (legacy resources had one Blender layer).
@export var blender_layer_groups: PackedInt32Array = PackedInt32Array()
# One display name per Blender layer (index = Blender-layer group). Defaults
# to ["Blender"] for a single-layer / legacy resource.
@export var blender_layer_names: Array[String] = []
# Each entry is an N-vertex `PackedInt32Array` (a closed-loop Polygon outline).
@export var polygon_layers: Array[PackedInt32Array] = []
# Parallel to `polygon_layers`: one display name per Polygon layer.
@export var polygon_layer_names: Array[String] = []

# Runtime-colour ROLES for the character-colour system, defined per-art (a plant
# defines "leaf"/"stem"; a humanoid "skin"/"hair"/eye roles). Each role = name +
# behaviour + colour rule; see `poly_plus_role_def.gd`. The Region inspector only
# offers this art's roles, so "Eye" never appears on a plant. Empty for art that
# isn't a recolourable character part.
@export var roles: Array[PolyPlusRoleDef] = []
# Each binds a named layer to one of `roles` (by name). Bound to layers by NAME so
# they survive reorder/delete. See `poly_plus_region.gd`.
@export var regions: Array[PolyPlusRegion] = []

# Per-layer EXTERNAL borders (crisp mitered outward stroke; width + colour per
# layer). Bound to layers by NAME like `regions` so they survive reorder/delete.
# Polygon and Blender layers. See `poly_plus_layer_border.gd`.
@export var layer_borders: Array[PolyPlusLayerBorder] = []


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
# Vertex pairs. Flat layout: [a0, b0, a1, b1, ...] with a < b per pair,
# and the whole array sorted by (a, then b) so equality checks are cheap.
# Each pair means "these two vertices move together". Connected-component
# closure is computed at drag time so chains (A↔B↔C) propagate correctly.
# Distinct from "linked" geometry (Blender's `L` shortcut — that's a
# transient selection helper based on shared topology, not persisted).
@export var vertex_pairs: PackedInt32Array = PackedInt32Array()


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


# ---- Roles (per-art runtime-colour role definitions).

func find_role(role_name: String) -> PolyPlusRoleDef:
	for r in roles:
		if r != null and r.name == role_name:
			return r
	return null


func role_names() -> PackedStringArray:
	var out := PackedStringArray()
	for r in roles:
		if r != null:
			out.append(r.name)
	return out


# Add a role with a unique name (auto-suffixed on collision). The editor calls
# this from its "+ Add role" menu; behaviour is chosen there.
func add_role(base_name: String, behavior: int) -> PolyPlusRoleDef:
	var r := PolyPlusRoleDef.new()
	r.name = _unique_role_name(base_name)
	r.behavior = behavior
	if PolyPlusRoleDef.is_tint(behavior) or behavior == PolyPlusRoleDef.Behavior.EYE_IRIS:
		r.rule = PolyPlusColorRule.new()
	roles.append(r)
	return r


func remove_role(role_name: String) -> void:
	var kept: Array[PolyPlusRoleDef] = []
	for r in roles:
		if r != null and r.name != role_name:
			kept.append(r)
	roles = kept
	# Detach any region that pointed at the removed role.
	for reg in regions:
		if reg != null and reg.role_name == role_name:
			reg.role_name = ""


func rename_role(old_name: String, new_name: String) -> void:
	var role := find_role(old_name)
	if role == null or old_name == new_name:
		return
	role.name = _unique_role_name(new_name)
	for reg in regions:
		if reg != null and reg.role_name == old_name:
			reg.role_name = role.name


func _unique_role_name(base: String) -> String:
	var nm := base if base != "" else "role"
	if find_role(nm) == null:
		return nm
	var i := 2
	while find_role("%s_%d" % [nm, i]) != null:
		i += 1
	return "%s_%d" % [nm, i]


# ---- Regions (bind a named layer to one of `roles`).

# The region targeting (kind, layer_name), or null if the layer has none yet.
func find_region(layer_kind: int, layer_name: String) -> PolyPlusRegion:
	for r in regions:
		if r != null and r.layer_kind == layer_kind and r.layer_name == layer_name:
			return r
	return null


# Find-or-create the (unroled) region for a layer so the editor can assign a role.
func ensure_region(layer_kind: int, layer_name: String) -> PolyPlusRegion:
	var existing := find_region(layer_kind, layer_name)
	if existing != null:
		return existing
	var r := PolyPlusRegion.new()
	r.layer_kind = layer_kind
	r.layer_name = layer_name
	regions.append(r)
	return r


# Assign (or clear, with "") the active layer's role.
func set_region_role(layer_kind: int, layer_name: String, role_name: String) -> void:
	ensure_region(layer_kind, layer_name).role_name = role_name


# Keep region bindings valid when a layer is renamed (the editor calls this from
# its rename hook so a tagged layer doesn't orphan its role).
func rename_region_layer(layer_kind: int, old_name: String, new_name: String) -> void:
	for r in regions:
		if r != null and r.layer_kind == layer_kind and r.layer_name == old_name:
			r.layer_name = new_name


# Drop any region whose target layer no longer exists. Called after layer
# deletion to keep the array clean (orphans are harmless but accumulate).
func prune_orphan_regions() -> void:
	var kept: Array[PolyPlusRegion] = []
	for r in regions:
		if r == null:
			continue
		if r.layer_kind == PolyPlusRegion.LAYER_KIND_BLENDER:
			if r.layer_name in blender_layer_names:
				kept.append(r)
		elif r.layer_name in polygon_layer_names:
			kept.append(r)
	regions = kept


# ---- Layer borders (per-layer external stroke; bound to a layer by name).

# The border style for (kind, layer_name), or null if the layer has none.
func find_layer_border(layer_kind: int, layer_name: String) -> PolyPlusLayerBorder:
	for b in layer_borders:
		if b != null and b.layer_kind == layer_kind and b.layer_name == layer_name:
			return b
	return null


# Find-or-create the border style for a layer so the editor can edit it.
func ensure_layer_border(layer_kind: int, layer_name: String) -> PolyPlusLayerBorder:
	var existing := find_layer_border(layer_kind, layer_name)
	if existing != null:
		return existing
	var b := PolyPlusLayerBorder.new()
	b.layer_kind = layer_kind
	b.layer_name = layer_name
	layer_borders.append(b)
	return b


# Set the active layer's border properties (creates the style if needed).
func set_layer_border(layer_kind: int, layer_name: String, enabled: bool, width: float, color: Color) -> void:
	var b := ensure_layer_border(layer_kind, layer_name)
	b.enabled = enabled
	b.width = width
	b.color = color


# Keep border bindings valid when a layer is renamed (editor calls this from its
# rename hook, alongside `rename_region_layer`).
func rename_layer_border_layer(layer_kind: int, old_name: String, new_name: String) -> void:
	for b in layer_borders:
		if b != null and b.layer_kind == layer_kind and b.layer_name == old_name:
			b.layer_name = new_name


# Drop any border whose target layer no longer exists (called after layer delete,
# alongside `prune_orphan_regions`).
func prune_orphan_layer_borders() -> void:
	var kept: Array[PolyPlusLayerBorder] = []
	for b in layer_borders:
		if b == null:
			continue
		if b.layer_kind == PolyPlusRegion.LAYER_KIND_BLENDER:
			if b.layer_name in blender_layer_names:
				kept.append(b)
		elif b.layer_name in polygon_layer_names:
			kept.append(b)
	layer_borders = kept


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
