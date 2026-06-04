@tool
extends RefCounted

# Shared state for the PolyPlus editor: the currently-open PolyPlusArt
# resource, mode + selection sets, cached edge / face indices, snap and
# frame settings, undo_redo handle.

const PaletteStorage := preload("res://addons/polygon_2d_plus/editor/palette_storage.gd")
const SessionCache := preload("res://addons/polygon_2d_plus/editor/session_cache.gd")
const SessionUndoOps := preload("res://addons/polygon_2d_plus/editor/session_undo_ops.gd")
const PolyOutlineOps := preload("res://addons/polygon_2d_plus/editor/tools/poly_outline_ops.gd")
const VertexLocking := preload("res://addons/polygon_2d_plus/editor/vertex_locking.gd")
const VertexPairing := preload("res://addons/polygon_2d_plus/editor/vertex_pairing.gd")
const MirrorNormalize := preload("res://addons/polygon_2d_plus/editor/mirror_normalize.gd")
const DebugRecorder := preload("res://addons/polygon_2d_plus/editor/debug_recorder.gd")
const GeometryOps := preload("res://addons/polygon_2d_plus/editor/tools/geometry_ops.gd")
const ReferenceImage := preload("res://addons/polygon_2d_plus/editor/reference_image.gd")
const ReferenceStorage := preload("res://addons/polygon_2d_plus/editor/reference_storage.gd")

# Single consolidated state signal. Consumers connect once and switch on the
# hint to dispatch. Payload-carrying data is read directly from session fields.
signal state_changed(hint: StringName)

const HINT_NODE := &"node"
const HINT_SELECTION := &"selection"
const HINT_MODE := &"mode"
const HINT_SNAP := &"snap"
const HINT_FRAME_SIZE := &"frame_size"
const HINT_INNER_EDGES := &"inner_edges"
const HINT_PREVIEW := &"preview"
const HINT_PAINT_COLOR := &"paint_color"
const HINT_MIRROR := &"mirror"
const HINT_TRIANGLE_BAG := &"triangle_bag"
const HINT_VERTEX_MAGNET := &"vertex_magnet"
const HINT_LOCKED := &"locked"
# Vertex-pair graph changed (pair added, removed, or remapped after a
# vertex deletion). Consumers refresh the dashed-pair overlay and the
# Pair/Unpair button label.
const HINT_PAIRED := &"paired"
const HINT_RECENT_COLORS := &"recent_colors"
const HINT_POLYGON_MUTATED := &"polygon_mutated"
# Active layer changed (Blender↔Polygon, or switched among Polygon layers). Consumers
# refresh the mode-specific toolbar row and any layer-scoped affordances.
const HINT_ACTIVE_LAYER := &"active_layer"
# A layer's editor-only show/hide flag was toggled. The canvas redraws to
# omit hidden layers and the LAYERS panel updates its eye buttons. Visibility
# is session state, never persisted and never undone.
const HINT_LAYER_VISIBILITY := &"layer_visibility"
# A per-layer external border (PolyPlusLayerBorder) was edited. The canvas
# redraws its filled border preview. (The border data itself lives on the art and
# is persisted; this hint is just the live-redraw nudge.)
const HINT_LAYER_BORDERS := &"layer_borders"
# Poly-mode "insert vertex on edge hover" toggle changed. The canvas
# subscribes to refresh the ghost-vertex preview state.
const HINT_POLY_EDGE_INSERT := &"poly_edge_insert"
const HINT_ABSOLUTE_SNAP := &"absolute_snap"
# Test Seamless toggle changed. The canvas redraws ghost copies of the
# polygon fill in the 8 surrounding tiles when this is on; the toolbar
# button reflects the new state.
const HINT_TEST_SEAMLESS := &"test_seamless"
# Debug recorder toggle changed (started / stopped, including auto-disable
# on resource swap). The toolbar button reflects the new pressed state.
const HINT_DEBUG_RECORDING := &"debug_recording"
# Reference image changed (pasted, opacity / visibility / placement, adjust
# toggle, or cleared). The canvas redraws the reference image and the floating
# Reference panel refreshes. Canvas-only state — persisted to a user:// sidecar
# keyed by resource path, never into the PolyPlusArt.
const HINT_REFERENCE := &"reference"

# Per-entry layer kind, parallel to `Polygon2D.polygons` once written out.
const LAYER_KIND_BLENDER := 0   # 3-vertex triangle belonging to the singleton Blender layer
const LAYER_KIND_POLYGON := 1  # N-vertex closed outline; one entry per Polygon layer

# Active-layer index encoding:
#   < 0  → a Blender layer, encoded as -(blender_group + 1). So -1 = Blender
#          layer 0 (numerically identical to the historical singleton
#          sentinel), -2 = Blender layer 1, etc.
#   >= 0 → a Polygon layer, the flat `polygons` entry index of that outline.
# `ACTIVE_LAYER_BLENDER` is kept as the alias for Blender layer 0 so legacy
# call sites ("jump to the Blender layer") still resolve to the first one.
const ACTIVE_LAYER_BLENDER := -1

# "No layer" sentinel for hovered_layer — far outside both the Blender-group
# (small negatives) and Polygon-entry (non-negative) ranges.
const NO_LAYER_HOVER := -2147483648

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2
# Layer mode: the selection unit is a whole layer. Reuses the vertex
# selection array (selected_vertices = union of the selected layers' verts)
# so the existing drag/paint/nudge pipeline moves a layer as one unit.
const MODE_LAYER := 3

const PREVIEW_NONE := 0
const PREVIEW_TRI := 1
const PREVIEW_TRI_E := 2
const PREVIEW_CUT := 3
const PREVIEW_PAINT := 4
const PREVIEW_PAINT_AVG := 5
const PREVIEW_SUBDIVIDE := 6
const PREVIEW_TRI_POLY := 7

const PREVIEW_TRI_DEFAULT_SIZE := 16.0
const PREVIEW_TRI_MIN_SIZE := 4.0
const PREVIEW_TRI_MAX_SIZE := 1024.0
const PREVIEW_TRI_SIZE_FACTOR := 1.125

const PREVIEW_CUT_T_MIN := 0.05
const PREVIEW_CUT_T_MAX := 0.95
const PREVIEW_CUT_T_STEP := 0.05

const SNAP_STEPS: Array[int] = [1, 2, 4, 8, 16]
const DEFAULT_FRAME_SIZE := 128

const RECENT_PALETTE_PATH := "user://polygon_2d_plus_palette.json"
const MAX_RECENT_COLORS := 6

const PolyPlusArtScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_art.gd")

var undo_redo: EditorUndoRedoManager = null
var shortcuts: RefCounted = null  # ShortcutRegistry, set by the plugin
# The PolyPlusArt resource currently open in the editor. Null = no target;
# every read goes through `current_*` accessors and every commit through
# the `stage_*` helpers below so callers don't reach into the resource
# directly.
var edited_resource: Resource = null
var edit_mode: int = MODE_VERTEX
# Selections are sorted, unique-by-construction PackedInt32Array. Membership is
# bsearch (O(log n)); insertions/removals shift the tail. See `_sel_*` helpers.
var selected_vertices: PackedInt32Array = PackedInt32Array()
var selected_edges: PackedInt32Array = PackedInt32Array()
var selected_faces: PackedInt32Array = PackedInt32Array()
# Layer mode only: the canonical layer indices (entry_to_layer_index encoding:
# < 0 Blender group, >= 0 Polygon entry) currently selected. `selected_vertices`
# mirrors the union of these layers' verts so the drag pipeline moves them.
var selected_layers: PackedInt32Array = PackedInt32Array()
var snap_value: int = 1
var frame_size: int = DEFAULT_FRAME_SIZE
var hovered_vertex: int = -1
var hovered_edge: int = -1
var hovered_face: int = -1
# Layer mode only: the canonical layer index under the cursor, or
# NO_LAYER_HOVER when none. Drives the whole-layer hover highlight.
var hovered_layer: int = NO_LAYER_HOVER
var show_inner_edges: bool = false

var preview_mode: int = PREVIEW_NONE
var preview_size: float = PREVIEW_TRI_DEFAULT_SIZE
var preview_cut_t: float = 0.5
var paint_color: Color = Color(1.0, 1.0, 1.0, 1.0)

var mirror_enabled: bool = false
var mirror_axis_x: float = 64.0
# Editor-side flat view of the resource's split tri/poly layers. Each
# entry corresponds 1:1 with `current_polygons()[i]` and carries the
# layer kind (LAYER_KIND_BLENDER / LAYER_KIND_POLYGON). Resolves the 3-vertex
# ambiguity (a Poly outline that happens to be a triangle vs a real Tri
# triangle). Rebuilt from the resource on `set_resource` and
# `notify_polygon_mutated`; `stage_polygons_change` splits this flat
# view back into the resource's `blender_layer` / `polygon_layers` on commit.
var layer_kind: PackedByteArray = PackedByteArray()
# Parallel to `layer_kind`: for a LAYER_KIND_BLENDER entry, the Blender-layer
# group (0..N-1) it belongs to; for a LAYER_KIND_POLYGON entry, -1. Always
# re-derived from `edited_resource.blender_layer_groups` whenever `layer_kind`
# is rebuilt, so the only writer that needs to be group-aware is
# `stage_polygons_change` (which writes the resource arrays).
var blender_group: PackedInt32Array = PackedInt32Array()
# Active layer the editor is currently focused on. See ACTIVE_LAYER_BLENDER
# for the encoding (< 0 → Blender layer; >= 0 → Polygon entry index).
var active_layer_index: int = ACTIVE_LAYER_BLENDER
# Editor-only per-layer visibility. Keys are canonical layer indices (the
# value `entry_to_layer_index` returns: < 0 per Blender group, >= 0 per
# Polygon flat index); presence means "hidden". Never persisted, never
# part of any undo step — purely a viewing aid.
var hidden_layers: Dictionary = {}
# Editor-only debug overlay: layers whose border TRIANGLE EDGES are drawn on the
# canvas (wireframe). Keyed by "kind|name" (same binding the border style uses).
# Session-only — never persisted; purely a viewing aid.
var show_border_tris: Dictionary = {}
# Derived from `active_layer_index`. Kept around so existing consumers
# (canvas_view / main_screen / geometry_ops / preview_tools) that test
# `is_triangle_bag()` keep working until later stages move them to layer
# queries. `true` ⇔ active layer is the Blender layer.
var triangle_bag: bool = false
var vertex_magnet_enabled: bool = true
# When on, drag / nudge snap the FINAL vertex position to a grid multiple
# rather than snapping the cursor delta. Lets a vertex at (1, 1) on
# snap=4 land at (4, 4) instead of (5, 5).
var absolute_snap_enabled: bool = true
# When on, the canvas draws ghost copies of the polygon fill in the 8
# tiles surrounding the current frame so the user can preview tileability
# live as they edit. Visualisation only — no resource mutation, no
# hit-testing on the ghosts. Session-only (resets on target switch).
var test_seamless_enabled: bool = false
var recent_colors: Array[Color] = []  # most-recently-painted first, persisted to user://
# Poly-mode toggle: when on, the canvas previews a "ghost vertex" at the
# closest point on the active Polygon layer's outline edges under the cursor,
# and an LMB click on the ghost inserts that vertex. Session-only state.
var poly_edge_insert_enabled: bool = false

# Set by notify_polygon_mutated before emitting HINT_POLYGON_MUTATED so the
# debug recorder can label the snapshot with the action_name the user just
# triggered. Empty string ⇔ the mutation came in via the
# Resource.changed → _on_edited_resource_changed bridge (an undo / redo
# replay, or a tool that staged but didn't pass a name).
var last_action_name: String = ""

# Hint set by resource-level setters (set_mirror_enabled, set_frame_size,
# toggle_locks, …) right before they call commit_action. Those setters
# commit through add_do_property + emit_changed, which routes back through
# the Resource.changed → notify_polygon_mutated("") bridge — so without
# this hint the debug recorder would label the snapshot "(redo)" instead
# of the real action name. notify_polygon_mutated reads + consumes it.
var _pending_action_name: String = ""

# Debug recorder (RefCounted). Lazy-created the first time the user toggles
# Debug Mode on. The session owns its lifecycle so set_resource can auto-stop
# recording before any art swap.
var debug_recorder: RefCounted = null

# Reference image (ReferenceImage, RefCounted) for the current target. Always
# non-null; holds no texture until the user pastes one. Reloaded per target
# from ReferenceStorage on set_resource. Named ref_image (not reference) to
# avoid shadowing RefCounted.reference() which GDScript resolves first.
var ref_image: RefCounted = null
# When on, LMB-drag moves the reference and the wheel scales it instead of the
# normal selection / zoom. Reset on every target switch. Session-only.
var reference_adjust_mode: bool = false

# Re-entrancy guard for the mirror-normalize follow-up. _normalize_mirror_now
# commits its own (MERGE_ALL-merged) action; that commit fires
# Resource.changed → _on_edited_resource_changed → notify_polygon_mutated.
# Without this flag we'd recurse into another normalize forever.
var _mirror_normalize_in_progress: bool = false

# Locked vertices. Indices map to keys in this dict; values always true.
# Synced from `edited_resource.locked_verts` on `set_resource`; mutations
# go through `toggle_locks` which writes both the session dict and the
# resource property in one undo step.
var locked_verts: Dictionary = {}

# Vertex-pair adjacency. Maps vertex_idx → PackedInt32Array of partner
# indices (undirected, so every pair appears twice — once under each side).
# Synced from `edited_resource.vertex_pairs` on `set_resource` and
# rebuilt by `_apply_paired_state` on every undo/redo step.
var pair_adjacency: Dictionary = {}

# Geometry cache rebuilt on set_resource / notify_polygon_mutated.
# All cache state lives in _cache (SessionCache); queries delegate to it.
var _cache: RefCounted  # SessionCache


func _init(p_undo_redo: EditorUndoRedoManager) -> void:
	undo_redo = p_undo_redo
	_cache = SessionCache.new()
	recent_colors = PaletteStorage.load_from_disk(RECENT_PALETTE_PATH)
	ref_image = ReferenceImage.new()


# ---- Debug recorder -----------------------------------------------------

func is_debug_recording() -> bool:
	return debug_recorder != null and debug_recorder.is_recording()


func set_debug_recording_enabled(enabled: bool) -> bool:
	if enabled == is_debug_recording():
		return enabled
	if enabled:
		if debug_recorder == null:
			debug_recorder = DebugRecorder.new()
		var ok: bool = debug_recorder.start(self)
		state_changed.emit(HINT_DEBUG_RECORDING)
		return ok
	if debug_recorder != null:
		debug_recorder.stop("user_toggle")
	state_changed.emit(HINT_DEBUG_RECORDING)
	return false


# ---- Recent-colour palette ---------------------------------------------

func record_paint_color_used(c: Color) -> void:
	# Move `c` to the front of the recent list (dedup) and trim. Called from
	# paint_tools after a successful paint commit so the recent row only shows
	# colours that actually ended up on a vertex.
	var idx: int = recent_colors.find(c)
	if idx >= 0:
		recent_colors.remove_at(idx)
	recent_colors.insert(0, c)
	while recent_colors.size() > MAX_RECENT_COLORS:
		recent_colors.pop_back()
	PaletteStorage.save_to_disk(RECENT_PALETTE_PATH, recent_colors)
	state_changed.emit(HINT_RECENT_COLORS)


# ---- Mutators -----------------------------------------------------------

# Open a `PolyPlusArt` resource for editing. Picks up the art piece's
# settings into session state, hooks `Resource.changed` so external
# mutations (e.g. another instance of the editor, a tool script) refresh
# the cache, and emits the target-changed hint cascade so subscribers
# rebuild their views.
func set_resource(art: Resource) -> void:
	if art != null and not (art is PolyPlusArtScript):
		push_warning("EditSession.set_resource expects a PolyPlusArt; got %s" % art.get_class())
		return
	if edited_resource == art and art != null:
		return
	# Defensive: any art swap (including clear to null) terminates an
	# in-progress debug recording, so the .jsonl file captures exactly one
	# art piece per run. The recorder writes a final {stopped, reason} line
	# before closing.
	if debug_recorder != null and debug_recorder.is_recording():
		debug_recorder.notify_resource_swap(art)
		state_changed.emit(HINT_DEBUG_RECORDING)
	if edited_resource != null and edited_resource.changed.is_connected(_on_edited_resource_changed):
		edited_resource.changed.disconnect(_on_edited_resource_changed)
	edited_resource = art
	_reset_session_state_for_target_switch()
	_sync_mirror_from_resource()
	_sync_frame_size_from_resource()
	_sync_locked_from_resource()
	_sync_paired_from_resource()
	# Materialize legacy / hand-authored resources BEFORE wiring the
	# `changed` signal: the materialization fires `emit_changed` so any
	# PolyPlusInstance in the scene re-syncs, but we don't want that emit
	# to bounce back into our own `_on_edited_resource_changed` with a
	# half-initialized session.
	_materialize_implicit_layer()
	if edited_resource != null:
		edited_resource.changed.connect(_on_edited_resource_changed)
	# Active layer defaults to Tri on open; it's editor workflow state, not
	# persisted on the art.
	active_layer_index = ACTIVE_LAYER_BLENDER
	hidden_layers.clear()
	show_border_tris.clear()
	layer_kind = _derive_layer_kind_from_resource()
	blender_group = _derive_blender_group_from_resource()
	_refresh_triangle_bag_from_active_layer()
	_load_reference_for_target()
	_rebuild_cache()
	_emit_target_changed_hints()


# Matches Polygon2D's runtime fallback: when `polygons` is empty the
# engine renders `polygon` itself as one shape. Our editor cache reads
# only the split blender_layer / polygon_layers, so a resource with vertices
# but no layer entries (legacy or manually-authored .tres) would show
# disconnected dots. Promote that polygon to a single Polygon layer on
# load so the editor has a concrete entry to operate on. The user can
# Save afterwards to persist the explicit layer.
func _materialize_implicit_layer() -> void:
	if edited_resource == null:
		return
	if not (edited_resource.blender_layer as Array).is_empty():
		return
	if not (edited_resource.polygon_layers as Array).is_empty():
		return
	var n: int = edited_resource.polygon.size()
	if n < 3:
		return
	var entry := PackedInt32Array()
	for i in n:
		entry.push_back(i)
	var layers: Array[PackedInt32Array] = [entry]
	edited_resource.polygon_layers = layers
	edited_resource.emit_changed()


func _reset_session_state_for_target_switch() -> void:
	selected_vertices.clear()
	selected_edges.clear()
	selected_faces.clear()
	hovered_vertex = -1
	hovered_edge = -1
	hovered_face = -1
	if preview_mode != PREVIEW_NONE:
		preview_mode = PREVIEW_NONE
		state_changed.emit(HINT_PREVIEW)
	if test_seamless_enabled:
		test_seamless_enabled = false
		state_changed.emit(HINT_TEST_SEAMLESS)


func _emit_target_changed_hints() -> void:
	state_changed.emit(HINT_NODE)
	state_changed.emit(HINT_ACTIVE_LAYER)
	state_changed.emit(HINT_TRIANGLE_BAG)
	state_changed.emit(HINT_MIRROR)
	state_changed.emit(HINT_REFERENCE)


# ---- Reference image ----------------------------------------------------

# Stable persistence key for the open target — its resource path. Empty for an
# unsaved resource, in which case the reference still works for the session but
# isn't written to disk.
func reference_key() -> String:
	if edited_resource == null:
		return ""
	return edited_resource.resource_path


func _load_reference_for_target() -> void:
	reference_adjust_mode = false
	ref_image = ReferenceImage.new()
	var key := reference_key()
	if key == "":
		return
	var d := ReferenceStorage.load_for(key)
	if not d.is_empty():
		ref_image.apply_dict(d)


# Persist the current reference for the open target (or clear its entry when it
# carries no image). No-op for unsaved resources.
func save_reference() -> void:
	var key := reference_key()
	if key == "" or ref_image == null:
		return
	if ref_image.has_image():
		ReferenceStorage.save_for(key, ref_image.to_dict())
	else:
		ReferenceStorage.clear_for(key)


func paste_reference() -> bool:
	if ref_image == null:
		ref_image = ReferenceImage.new()
	var art_name: String = reference_key().get_file().get_basename()
	if not ref_image.paste_from_clipboard(frame_size, art_name):
		return false
	reference_adjust_mode = false
	save_reference()
	state_changed.emit(HINT_REFERENCE)
	return true


func set_reference_opacity(value: float) -> void:
	if ref_image == null or not ref_image.has_image():
		return
	ref_image.opacity = clampf(value, 0.0, 1.0)
	save_reference()
	state_changed.emit(HINT_REFERENCE)


func toggle_reference_visible() -> void:
	if ref_image == null or not ref_image.has_image():
		return
	ref_image.visible = not ref_image.visible
	save_reference()
	state_changed.emit(HINT_REFERENCE)


func fit_reference_to_frame() -> void:
	if ref_image == null or not ref_image.has_image():
		return
	ref_image.fit_to_frame(frame_size)
	save_reference()
	state_changed.emit(HINT_REFERENCE)


func clear_reference() -> void:
	if ref_image == null:
		return
	ref_image.clear()
	reference_adjust_mode = false
	save_reference()
	state_changed.emit(HINT_REFERENCE)


func set_reference_adjust(enabled: bool) -> void:
	var want: bool = enabled and ref_image != null and ref_image.has_image()
	if reference_adjust_mode == want:
		return
	reference_adjust_mode = want
	state_changed.emit(HINT_REFERENCE)


# Move the reference by a world-space delta. `persist` is false during a live
# drag (the canvas saves once on release) to avoid a JSON write every frame.
func move_reference(world_delta: Vector2, persist: bool = true) -> void:
	if ref_image == null or not ref_image.has_image():
		return
	ref_image.move(world_delta)
	if persist:
		save_reference()
	state_changed.emit(HINT_REFERENCE)


func scale_reference(factor: float, world_pivot: Vector2) -> void:
	if ref_image == null or not ref_image.has_image():
		return
	ref_image.scale(factor, world_pivot)
	save_reference()
	state_changed.emit(HINT_REFERENCE)


func set_reference_size(new_size: Vector2) -> void:
	if ref_image == null or not ref_image.has_image():
		return
	ref_image.set_size(new_size)
	save_reference()
	state_changed.emit(HINT_REFERENCE)


func set_reference_draw_in_front(value: bool) -> void:
	if ref_image == null or not ref_image.has_image():
		return
	if ref_image.draw_in_front == value:
		return
	ref_image.draw_in_front = value
	save_reference()
	state_changed.emit(HINT_REFERENCE)


# `Resource.changed` is emitted by mutator helpers after every commit so
# subscribing PolyPlusInstance nodes can re-render. The editor itself
# also needs to react — rebuild the cache and refresh dependent UI.
func _on_edited_resource_changed() -> void:
	notify_polygon_mutated()


func _sync_mirror_from_resource() -> void:
	if edited_resource == null:
		mirror_enabled = false
		mirror_axis_x = float(frame_size) * 0.5
		return
	mirror_enabled = bool(edited_resource.mirror_enabled)
	var res_frame: float = float(edited_resource.frame_size)
	var stored_axis: float = float(edited_resource.mirror_axis_x)
	# A stored axis outside (0, frame_size) is a stale default (e.g. 64 on a
	# 32-px frame). Silently correct it to center so mirror doesn't fire outside
	# the canvas, and write it back so the resource stays consistent on next save.
	if stored_axis <= 0.0 or stored_axis >= res_frame:
		mirror_axis_x = res_frame * 0.5
		edited_resource.mirror_axis_x = mirror_axis_x
	else:
		mirror_axis_x = stored_axis


func _sync_frame_size_from_resource() -> void:
	if edited_resource == null:
		return
	var sz: int = int(edited_resource.frame_size)
	if sz > 0 and sz != frame_size:
		_apply_frame_size(sz)


func _sync_locked_from_resource() -> void:
	locked_verts = {}
	if edited_resource == null:
		return
	for i in (edited_resource.locked_verts as PackedInt32Array):
		locked_verts[i] = true


func _sync_paired_from_resource() -> void:
	pair_adjacency = {}
	if edited_resource == null:
		return
	var pairs: PackedInt32Array = edited_resource.vertex_pairs
	_rebuild_pair_adjacency(pairs)


# Build a flat layer_kind array from the resource's split tri/poly arrays
# so the existing cache builder (`_rebuild_cache`) and provenance helpers
# (`layer_for_face`, etc.) keep working unchanged in resource mode.
func _derive_layer_kind_from_resource() -> PackedByteArray:
	var out := PackedByteArray()
	if edited_resource == null:
		return out
	for _t in edited_resource.blender_layer:
		out.append(LAYER_KIND_BLENDER)
	for _p in edited_resource.polygon_layers:
		out.append(LAYER_KIND_POLYGON)
	return out


# Build the `blender_group` cache parallel to the flat `layer_kind`: each
# Blender entry carries its group (from the resource's blender_layer_groups,
# defaulting to 0 when missing/short — legacy single-layer resources); each
# Polygon entry carries -1.
func _derive_blender_group_from_resource() -> PackedInt32Array:
	var out := PackedInt32Array()
	if edited_resource == null:
		return out
	var groups: PackedInt32Array = edited_resource.blender_layer_groups
	var count: int = (edited_resource.blender_layer as Array).size()
	for i in count:
		out.append(groups[i] if i < groups.size() else 0)
	for _p in edited_resource.polygon_layers:
		out.append(-1)
	return out


# ---- Read accessors ------------------------------------------------------
# Every read on art data routes through these so callers don't need to
# know the internal `blender_layer` / `polygon_layers` split. Null target → empty
# arrays / a sensible default colour.

func current_polygon() -> PackedVector2Array:
	if edited_resource != null:
		return edited_resource.polygon
	return PackedVector2Array()


func current_polygons() -> Array:
	# Flat `polygons`-style view — concatenation of the resource's
	# blender_layer and polygon_layers in that order, matching `layer_kind`.
	if edited_resource != null:
		return edited_resource.render_polygons()
	return []


func current_vertex_colors() -> PackedColorArray:
	if edited_resource != null:
		return edited_resource.vertex_colors
	return PackedColorArray()


func current_uv() -> PackedVector2Array:
	if edited_resource != null:
		return edited_resource.uv
	return PackedVector2Array()


func current_default_color() -> Color:
	# No per-art default fill on PolyPlusArt — opaque white is the
	# authoring default for any vertex that doesn't carry a colour yet.
	return Color(1.0, 1.0, 1.0, 1.0)


func has_target() -> bool:
	return edited_resource != null


# ---- Write helpers -------------------------------------------------------
# Thin wrappers that forward to SessionUndoOps so callers can keep the
# session-as-API pattern (`session.stage_polygon_change(...)`) without the
# session having to know how the resource schema splits across fields.

func write_polygon_preview(new_pts: PackedVector2Array) -> void:
	SessionUndoOps.write_polygon_preview(edited_resource, new_pts)


func write_polygons_preview(polygons: Array, kinds: PackedByteArray) -> void:
	SessionUndoOps.write_polygons_preview(edited_resource, polygons, kinds)


func write_vertex_colors_preview(new_colors: PackedColorArray) -> void:
	SessionUndoOps.write_vertex_colors_preview(edited_resource, new_colors)


func stage_polygon_change(ur: EditorUndoRedoManager, new_pts: PackedVector2Array, old_pts: PackedVector2Array,
		skip_undo: bool = false) -> void:
	SessionUndoOps.stage_polygon_change(edited_resource, ur, new_pts, old_pts, skip_undo)


func stage_vertex_colors_change(ur: EditorUndoRedoManager, new_colors: PackedColorArray, old_colors: PackedColorArray,
		skip_undo: bool = false) -> void:
	SessionUndoOps.stage_vertex_colors_change(edited_resource, ur, new_colors, old_colors, skip_undo)


func stage_uv_change(ur: EditorUndoRedoManager, new_uv: PackedVector2Array, old_uv: PackedVector2Array,
		skip_undo: bool = false) -> void:
	SessionUndoOps.stage_uv_change(edited_resource, ur, new_uv, old_uv, skip_undo)


func stage_polygons_change(ur: EditorUndoRedoManager,
		new_polygons: Array, old_polygons: Array,
		new_kind: PackedByteArray, old_kind: PackedByteArray,
		skip_undo: bool = false,
		new_groups: PackedInt32Array = PackedInt32Array()) -> void:
	# `new_groups` is parallel to `new_polygons` and gives each Blender entry's
	# group (Polygon entries use -1). Callers that append / reorder / drop
	# Blender entries mid-array MUST pass it explicitly; everyone else can omit
	# it and let the positional carry below reproduce the current groups (safe
	# for in-place edits, polygon-only ops, and tail appends — see
	# `_carry_blender_groups`).
	if new_groups.size() != new_polygons.size():
		new_groups = _carry_blender_groups(new_polygons, new_kind)
	SessionUndoOps.stage_polygons_change(edited_resource, ur, new_polygons, old_polygons, new_kind, old_kind, skip_undo, new_groups)


# Reproduce a group array parallel to `new_polygons` from the session's
# current `blender_group`, by position. A Blender entry keeps the group at the
# same flat index (correct for in-place / polygon-only / append-at-tail ops);
# a Blender entry with no carried value (e.g. a freshly appended triangle)
# falls back to the active Blender group. Polygon entries get -1.
func _carry_blender_groups(new_polygons: Array, new_kind: PackedByteArray) -> PackedInt32Array:
	var out := PackedInt32Array()
	out.resize(new_polygons.size())
	var fallback: int = active_blender_group()
	for i in new_polygons.size():
		var k: int = LAYER_KIND_BLENDER if i >= new_kind.size() else new_kind[i]
		if k != LAYER_KIND_BLENDER:
			out[i] = -1
		elif i < layer_kind.size() and i < blender_group.size() and layer_kind[i] == LAYER_KIND_BLENDER:
			out[i] = blender_group[i]
		else:
			out[i] = fallback
	return out


# Build a group array parallel to `polys` by reading each entry's group from
# the session's current `blender_group` at index `i` (Polygon → -1). Used by
# ops that rebuild `new_polys` 1:1 or by-source from the current entries (e.g.
# delete / merge / subdivide) — each emitted entry passes its source index.
func group_of_entry(entry_idx: int) -> int:
	if entry_idx >= 0 and entry_idx < layer_kind.size() and layer_kind[entry_idx] == LAYER_KIND_BLENDER:
		return blender_group[entry_idx] if entry_idx < blender_group.size() else 0
	return -1


func _refresh_triangle_bag_from_active_layer() -> void:
	# Backward-compat shim. Most consumers still call `is_triangle_bag()`;
	# until they migrate to layer queries, "the active layer is a Blender layer"
	# (any of the N) is treated as "Triangle Bag mode is on."
	triangle_bag = active_layer_index < 0


# ---- Active-layer encoding helpers --------------------------------------

# True when the active layer is one of the N Blender layers (any group).
func active_is_blender() -> bool:
	return active_layer_index < 0


# The active Blender-layer group (0..N-1). Only meaningful when
# active_is_blender(); returns 0 otherwise.
func active_blender_group() -> int:
	return -active_layer_index - 1 if active_layer_index < 0 else 0


# The active_layer_index value that selects Blender layer `group`.
static func blender_active_index(group: int) -> int:
	return -group - 1


# Number of Blender layers (>= 1; legacy resources report 1).
func blender_layer_count() -> int:
	if edited_resource == null:
		return 1
	var names: Array = edited_resource.blender_layer_names
	var n: int = names.size()
	# A resource may carry triangles tagged with a higher group than the
	# names array covers (defensive); honour the max referenced group too.
	for g in blender_group:
		if g >= n:
			n = g + 1
	return max(1, n)


# Display name for a Blender layer group, with a sensible default.
func blender_layer_name(group: int) -> String:
	if edited_resource != null:
		var names: Array = edited_resource.blender_layer_names
		if group >= 0 and group < names.size() and String(names[group]) != "":
			return String(names[group])
	return "Blender" if group == 0 else "Blender %d" % (group + 1)


# Display name for a Polygon layer at flat entry index `entry_idx`.
func polygon_layer_name(entry_idx: int) -> String:
	if edited_resource != null:
		var pos: int = _polygon_position_of_entry(entry_idx)
		var names: Array = edited_resource.polygon_layer_names
		if pos >= 0 and pos < names.size() and String(names[pos]) != "":
			return String(names[pos])
		if pos >= 0:
			return "Polygon #%d" % pos
	return "Polygon #%d" % entry_idx


# The position of a Polygon entry within the polygon-only ordering (0 = first
# Polygon layer), counting authoritative (non-mirror) entries only. -1 if the
# entry isn't a Polygon entry.
func _polygon_position_of_entry(entry_idx: int) -> int:
	if entry_idx < 0 or entry_idx >= layer_kind.size():
		return -1
	if layer_kind[entry_idx] != LAYER_KIND_POLYGON:
		return -1
	var pos: int = 0
	for i in entry_idx:
		if i < layer_kind.size() and layer_kind[i] == LAYER_KIND_POLYGON and not is_mirror_entry(i):
			pos += 1
	return pos


# ---- Per-layer visibility (editor-only) ---------------------------------

func is_layer_hidden(layer_index: int) -> bool:
	return hidden_layers.has(layer_index)


# Editor-only: whether a layer's border triangle edges are drawn (debug wireframe).
# Keyed by (kind, name) — the same binding the border style uses.
func is_border_tris_shown(kind: int, name: String) -> bool:
	return show_border_tris.has("%d|%s" % [kind, name])


func set_border_tris_shown(kind: int, name: String, on: bool) -> void:
	var key := "%d|%s" % [kind, name]
	if on:
		show_border_tris[key] = true
	elif show_border_tris.has(key):
		show_border_tris.erase(key)
	state_changed.emit(HINT_LAYER_BORDERS)


# True when the flat `polygons` entry `entry_idx` belongs to a hidden layer.
func is_entry_hidden(entry_idx: int) -> bool:
	if hidden_layers.is_empty():
		return false
	return hidden_layers.has(entry_to_layer_index(entry_idx))


# Set (Dictionary keyed by vertex index) of vertices referenced by at least
# one visible layer. A vertex shared by a visible and a hidden layer stays
# visible. Empty hidden set → null sentinel meaning "all visible" (callers
# skip the per-vertex filter for speed).
func visible_vertex_set() -> Dictionary:
	var out: Dictionary = {}
	if hidden_layers.is_empty():
		return out
	var polys: Array = current_polygons()
	for i in polys.size():
		if is_entry_hidden(i):
			continue
		var entry: Variant = polys[i]
		if entry is PackedInt32Array:
			for vi in entry as PackedInt32Array:
				out[vi] = true
	return out


# Flip a layer's editor visibility. `layer_index` is a canonical layer index
# (< 0 Blender group / >= 0 Polygon entry). Switches the active layer away
# from a layer being hidden so editing never targets an invisible layer.
func toggle_layer_visible(layer_index: int) -> void:
	if hidden_layers.has(layer_index):
		hidden_layers.erase(layer_index)
	else:
		hidden_layers[layer_index] = true
		if active_layer_index == layer_index:
			_switch_active_to_first_visible(layer_index)
	state_changed.emit(HINT_LAYER_VISIBILITY)


# Flat [a0,b0,a1,b1,…] of the perimeter (boundary) edges of a Blender layer
# group: every undirected edge of the group's triangles that is used by exactly
# one triangle. Detached triangles (post-Extract) emit all three edges since
# nothing cancels them. Used to stroke a Blender layer's "border".
func blender_group_boundary_segments(group: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	if not has_target():
		return out
	var polys: Array = current_polygons()
	var counts: Dictionary = {}      # "lo_hi" -> use count
	var pair_of: Dictionary = {}     # "lo_hi" -> Vector2i(lo, hi)
	for i in polys.size():
		if i >= layer_kind.size() or layer_kind[i] != LAYER_KIND_BLENDER:
			continue
		if i < blender_group.size() and blender_group[i] != group:
			continue
		var tri: Variant = polys[i]
		if not (tri is PackedInt32Array) or (tri as PackedInt32Array).size() != 3:
			continue
		var t: PackedInt32Array = tri
		for e in 3:
			var a: int = t[e]
			var b: int = t[(e + 1) % 3]
			var lo: int = mini(a, b)
			var hi: int = maxi(a, b)
			var key: String = "%d_%d" % [lo, hi]
			counts[key] = int(counts.get(key, 0)) + 1
			pair_of[key] = Vector2i(lo, hi)
	for key in counts:
		if int(counts[key]) == 1:
			var p: Vector2i = pair_of[key]
			out.push_back(p.x)
			out.push_back(p.y)
	return out


# Pick a still-visible layer to make active after `hidden_index` was hidden.
# Prefers Blender layer 0, then any other visible Blender / Polygon layer.
func _switch_active_to_first_visible(hidden_index: int) -> void:
	var candidates: Array[int] = []
	for g in blender_layer_count():
		candidates.append(blender_active_index(g))
	for i in layer_kind.size():
		if layer_kind[i] == LAYER_KIND_POLYGON and not is_mirror_entry(i):
			candidates.append(i)
	for c in candidates:
		if c != hidden_index and not hidden_layers.has(c):
			active_layer_index = c
			_refresh_triangle_bag_from_active_layer()
			_rebuild_cache()
			state_changed.emit(HINT_ACTIVE_LAYER)
			state_changed.emit(HINT_TRIANGLE_BAG)
			return


func set_mirror_enabled(enabled: bool) -> void:
	if edited_resource == null:
		return
	if mirror_enabled == enabled:
		return
	var ur := undo_redo
	ur.create_action("PolyPlus: Toggle Mirror Mode")
	ur.add_do_property(edited_resource, "mirror_enabled", enabled)
	ur.add_undo_property(edited_resource, "mirror_enabled", mirror_enabled)
	# When turning mirror ON, drop the right half and regenerate from the
	# left half so the resource state starts symmetric. When turning OFF,
	# geometry stays as-is (the formerly-read-only right half becomes
	# editable again).
	if enabled:
		_stage_mirror_normalize_into(ur, mirror_axis_x)
	ur.add_do_method(edited_resource, "emit_changed")
	ur.add_undo_method(edited_resource, "emit_changed")
	ur.add_do_method(self, "_apply_mirror_state", enabled, mirror_axis_x)
	ur.add_undo_method(self, "_apply_mirror_state", mirror_enabled, mirror_axis_x)
	_pending_action_name = "PolyPlus: Toggle Mirror Mode"
	ur.commit_action()


func set_mirror_axis_x(axis_x: float) -> void:
	if edited_resource == null:
		return
	if is_equal_approx(mirror_axis_x, axis_x):
		return
	var ur := undo_redo
	ur.create_action("PolyPlus: Set Mirror Axis X")
	ur.add_do_property(edited_resource, "mirror_axis_x", axis_x)
	ur.add_undo_property(edited_resource, "mirror_axis_x", mirror_axis_x)
	# Moving the axis breaks the existing left/right pairing; re-normalize
	# against the new axis so the right half is exact again.
	if mirror_enabled:
		_stage_mirror_normalize_into(ur, axis_x)
	ur.add_do_method(edited_resource, "emit_changed")
	ur.add_undo_method(edited_resource, "emit_changed")
	ur.add_do_method(self, "_apply_mirror_state", mirror_enabled, axis_x)
	ur.add_undo_method(self, "_apply_mirror_state", mirror_enabled, mirror_axis_x)
	_pending_action_name = "PolyPlus: Set Mirror Axis X"
	ur.commit_action()


# Stages the normalize delta (current state → mirrored state about `axis_x`)
# into an in-progress undo action. Caller is responsible for the surrounding
# create_action / commit_action. No-op when the state is already normalized.
#
# `skip_undo=true` is for the MERGE_ALL follow-up case in _normalize_mirror_now,
# where the user's just-committed action already has undo_ops that restore
# the same properties to the pre-op state. The merged action's undo_ops
# execute in FORWARD order (Godot UndoRedo semantics — not reverse), so
# adding our undo_ops after the user's would restore to the intermediate
# post-user-pre-normalize state, clobbering the user's correct restore.
# Skipping our undo_ops here leaves the user's undo authoritative.
func _stage_mirror_normalize_into(ur: EditorUndoRedoManager, axis_x: float,
		skip_undo: bool = false) -> void:
	if edited_resource == null:
		return
	var cur_polygon: PackedVector2Array = current_polygon()
	var cur_polygons: Array = current_polygons().duplicate(true)
	var cur_kind: PackedByteArray = layer_kind.duplicate()
	var cur_colors: PackedColorArray = current_vertex_colors()
	var cur_uv: PackedVector2Array = current_uv()
	if MirrorNormalize.is_already_normalized(
			cur_polygon, cur_polygons, cur_kind, cur_colors, cur_uv, axis_x,
			current_default_color()):
		return
	var result: Dictionary = MirrorNormalize.build_mirrored_state(
		cur_polygon, cur_colors, cur_uv, cur_polygons, cur_kind, axis_x,
		current_default_color(), blender_group.duplicate())
	var new_polygon: PackedVector2Array = result.polygon
	var new_colors: PackedColorArray = result.vertex_colors
	var new_uv: PackedVector2Array = result.uv
	var new_polygons: Array = result.polygons
	var new_kind: PackedByteArray = result.layer_kind
	var new_groups: PackedInt32Array = result.blender_group
	stage_polygon_change(ur, new_polygon, cur_polygon, skip_undo)
	if new_colors != cur_colors:
		stage_vertex_colors_change(ur, new_colors, cur_colors, skip_undo)
	if cur_uv.size() > 0 and new_uv != cur_uv:
		stage_uv_change(ur, new_uv, cur_uv, skip_undo)
	stage_polygons_change(ur, new_polygons, cur_polygons, new_kind, cur_kind, skip_undo, new_groups)
	# Also remap session-side state (selection, locked_verts, active layer)
	# through the same do/undo pair so undo restores everything in lockstep.
	var vertex_remap: PackedInt32Array = result.vertex_remap
	var entry_remap: PackedInt32Array = result.entry_remap
	var new_locked: PackedInt32Array = _remap_locked_verts(vertex_remap)
	var cur_locked: PackedInt32Array = edited_resource.locked_verts.duplicate()
	if new_locked != cur_locked:
		ur.add_do_property(edited_resource, "locked_verts", new_locked)
		if not skip_undo:
			ur.add_undo_property(edited_resource, "locked_verts", cur_locked)
	var new_active: int = _remap_active_layer(entry_remap, new_polygons, new_kind)
	ur.add_do_method(self, "_apply_mirror_normalize_session_state",
			new_kind, new_active, new_locked)
	if not skip_undo:
		ur.add_undo_method(self, "_apply_mirror_normalize_session_state",
				cur_kind, active_layer_index, cur_locked)


func _apply_mirror_normalize_session_state(new_kind: PackedByteArray,
		new_active: int, new_locked: PackedInt32Array) -> void:
	layer_kind = new_kind.duplicate()
	blender_group = _derive_blender_group_from_resource()
	active_layer_index = new_active
	locked_verts = {}
	for i in new_locked:
		locked_verts[i] = true
	_refresh_triangle_bag_from_active_layer()
	_rebuild_cache()
	selected_vertices = PackedInt32Array()
	selected_edges = PackedInt32Array()
	selected_faces = PackedInt32Array()
	state_changed.emit(HINT_ACTIVE_LAYER)
	state_changed.emit(HINT_TRIANGLE_BAG)
	state_changed.emit(HINT_LOCKED)
	state_changed.emit(HINT_POLYGON_MUTATED)
	state_changed.emit(HINT_SELECTION)


func _remap_locked_verts(vertex_remap: PackedInt32Array) -> PackedInt32Array:
	var out := PackedInt32Array()
	for old_idx in locked_verts.keys():
		if old_idx >= 0 and old_idx < vertex_remap.size():
			var ni: int = vertex_remap[old_idx]
			if ni >= 0:
				out.append(ni)
	out.sort()
	return out


# Find the new active-layer index after normalize remapped entries. Falls back
# to ACTIVE_LAYER_BLENDER if the previously-active Polygon entry was dropped
# (e.g. it lived entirely on the right half before mirror toggled on).
func _remap_active_layer(entry_remap: PackedInt32Array, new_polygons: Array,
		new_kind: PackedByteArray) -> int:
	# Blender layers survive normalize as the same group (mirror copies carry
	# their source group), so the active Blender-layer index is unchanged.
	if active_layer_index < 0:
		return active_layer_index
	if active_layer_index >= entry_remap.size():
		return ACTIVE_LAYER_BLENDER
	var ni: int = entry_remap[active_layer_index]
	if ni < 0 or ni >= new_polygons.size():
		return ACTIVE_LAYER_BLENDER
	# If the remapped entry happens to be a Blender-tagged triangle, collapse
	# to that triangle's Blender layer.
	if ni < new_kind.size() and new_kind[ni] == LAYER_KIND_BLENDER:
		return ACTIVE_LAYER_BLENDER
	return ni


func _apply_mirror_state(enabled: bool, axis_x: float) -> void:
	# Called both via do and undo so the session state and button stay in sync.
	mirror_enabled = enabled
	mirror_axis_x = axis_x
	state_changed.emit(HINT_MIRROR)


# Run the mirror normalize as a follow-on commit that merges into the
# caller's just-committed action (UndoRedo.MERGE_ALL with the same action
# name). Same-name + within-window + merge-mode collapses the two commits
# into one undo entry. So:
#   • DO / REDO: caller's writes run, then normalize's writes run (forward
#     iteration of do_ops) — final state is symmetric.
#   • UNDO: only the caller's undo_ops restore properties (we pass
#     skip_undo=true so normalize doesn't contribute any). Godot iterates
#     a merged action's undo_ops in FORWARD order, so any undo_ops we
#     added would run AFTER the caller's and restore to the intermediate
#     post-caller-pre-normalize state — exactly the wrong half-asymmetric
#     snapshot the user saw before mirror fixed things. The caller's
#     undo_ops already cover the same properties (polygon, vertex_colors,
#     uv, blender_layer, polygon_layers), so the pre-op state is restored
#     correctly without our help.
# Fast-paths to a no-op when the just-committed state is already symmetric
# (drag, nudge, paint with mirror_counterparts → the common case).
func _normalize_mirror_now(action_name: String) -> void:
	if _mirror_normalize_in_progress:
		return
	if not mirror_enabled or edited_resource == null:
		return
	var pol: PackedVector2Array = current_polygon()
	var polys: Array = current_polygons()
	var kind: PackedByteArray = layer_kind
	var colors: PackedColorArray = current_vertex_colors()
	var uvs: PackedVector2Array = current_uv()
	if MirrorNormalize.is_already_normalized(
			pol, polys, kind, colors, uvs, mirror_axis_x, current_default_color()):
		return
	_mirror_normalize_in_progress = true
	var ur := undo_redo
	ur.create_action(action_name, UndoRedo.MERGE_ALL)
	_stage_mirror_normalize_into(ur, mirror_axis_x, true)
	ur.commit_action()
	_mirror_normalize_in_progress = false


func set_edit_mode(mode: int) -> void:
	if edit_mode == mode:
		return
	if mode != MODE_VERTEX and mode != MODE_EDGE and mode != MODE_FACE and mode != MODE_LAYER:
		return
	var was_layer: bool = edit_mode == MODE_LAYER
	edit_mode = mode
	hovered_vertex = -1
	hovered_edge = -1
	hovered_face = -1
	hovered_layer = NO_LAYER_HOVER
	# Layer mode uses the vertex selection array for its union; clear stale
	# cross-mode state at the boundary so the two don't bleed together.
	if mode == MODE_LAYER:
		selected_vertices = PackedInt32Array()
		selected_layers = PackedInt32Array()
		if has_target():
			select_layer(active_layer_index, false)
	elif was_layer:
		selected_layers = PackedInt32Array()
		selected_vertices = PackedInt32Array()
	# Triangle-placement previews drop when leaving face mode; paint previews survive.
	var is_triangle_preview := preview_mode == PREVIEW_TRI or preview_mode == PREVIEW_TRI_E or preview_mode == PREVIEW_CUT
	if mode != MODE_FACE and is_triangle_preview:
		preview_mode = PREVIEW_NONE
		state_changed.emit(HINT_PREVIEW)
	state_changed.emit(HINT_MODE)
	state_changed.emit(HINT_SELECTION)


func set_preview_mode(mode: int) -> void:
	if preview_mode == mode:
		return
	# Stitch operates on existing Tri edges; on a Polygon layer the only
	# visible edges are the outline, and stitching against them would be
	# nonsense. Refuse the activation entirely instead of auto-switching.
	if mode == PREVIEW_TRI_E and has_target() and not is_triangle_bag():
		return
	var is_triangle_preview := mode == PREVIEW_TRI or mode == PREVIEW_TRI_E or mode == PREVIEW_CUT
	# Triangle placement creates a fresh triangle on the Blender layer —
	# auto-switch so the toolbar button always works. Slice stays armed but
	# simply produces no ghost / no commit while a Polygon layer is active
	# (see canvas_view.gd `_update_preview`), so it must NOT auto-switch.
	if mode == PREVIEW_TRI and has_target() and not is_triangle_bag():
		set_active_layer(ACTIVE_LAYER_BLENDER)
	# Auto-switch to face mode for triangle previews (paint previews work in any mode).
	if is_triangle_preview and edit_mode != MODE_FACE:
		set_edit_mode(MODE_FACE)
	# Subdivide is per-edge — only meaningful in EDGE mode.
	if mode == PREVIEW_SUBDIVIDE and edit_mode != MODE_EDGE:
		set_edit_mode(MODE_EDGE)
	preview_mode = mode
	state_changed.emit(HINT_PREVIEW)
	state_changed.emit(HINT_SELECTION)


func is_triangle_bag() -> bool:
	return triangle_bag


# Canonical active-layer mutator. Active layer is editor workflow state,
# so the undo step only re-runs `_apply_active_layer_state` (which
# updates session state + emits hints) — nothing is persisted on the art.
func set_active_layer(new_index: int) -> void:
	if not has_target():
		return
	if active_layer_index == new_index:
		return
	var prev_index: int = active_layer_index
	var ur := undo_redo
	ur.create_action("PolyPlus: Switch Active Layer")
	ur.add_do_method(self, "_apply_active_layer_state", new_index)
	ur.add_undo_method(self, "_apply_active_layer_state", prev_index)
	ur.commit_action()


func _apply_active_layer_state(new_index: int) -> void:
	# Called on both do and undo so the layer model and the dependent derived
	# state (triangle_bag shim, cache) stay in lockstep.
	active_layer_index = new_index
	_refresh_triangle_bag_from_active_layer()
	_rebuild_cache()
	# Selection is NOT cleared on a layer switch: the edge/face cache is global
	# (built over every layer with provenance), so indices stay valid across
	# layers. This enables cross-layer multi-selection — see canvas_view click
	# flow and floating_panels mixed-kind tool gating.
	if preview_mode == PREVIEW_TRI_E and not is_triangle_bag():
		preview_mode = PREVIEW_NONE
		state_changed.emit(HINT_PREVIEW)
	state_changed.emit(HINT_ACTIVE_LAYER)
	# Keep emitting the legacy hint so existing main_screen / canvas_view
	# subscribers re-evaluate Triangle-Bag-gated UI without changes.
	state_changed.emit(HINT_TRIANGLE_BAG)
	state_changed.emit(HINT_SELECTION)


# ---- Layer creation -----------------------------------------------------

# Append a fresh Polygon layer to the node and activate it. The new layer
# starts as a small equilateral starter triangle at the frame's centre so
# the user has something visible to drag/edit; without that the layer
# would be a zero-vertex shape with no canvas affordance to populate it.
# One undo step covers the polygon expansion, the polygons append, the
# layer_kind append, and the active-layer switch.
# Returns [center: Vector2, radius: float] for the initial triangle of a new layer.
# Fits inside the active layer's bounding box at ~50 % scale so the new triangle
# lands centred and visibly inside the current shape. In mirror mode only
# left-side vertices (x ≤ mirror_axis_x) are considered, and the radius is
# capped so the rightmost vertex stays left of the axis. Falls back to the
# frame-size defaults when the active layer is empty.
func _fit_center_radius_for_new_layer() -> Array:
	var verts: PackedInt32Array = current_layer_verts()
	if not verts.is_empty():
		var pts: PackedVector2Array = current_polygon()
		var min_x: float = INF
		var max_x: float = -INF
		var min_y: float = INF
		var max_y: float = -INF
		var count: int = 0
		for vi in verts:
			var p: Vector2 = pts[int(vi)]
			if mirror_enabled and p.x > mirror_axis_x:
				continue
			if p.x < min_x:
				min_x = p.x
			if p.x > max_x:
				max_x = p.x
			if p.y < min_y:
				min_y = p.y
			if p.y > max_y:
				max_y = p.y
			count += 1
		if count > 0:
			var center := Vector2((min_x + max_x) * 0.5, (min_y + max_y) * 0.5)
			var half_w: float = (max_x - min_x) * 0.5
			var half_h: float = (max_y - min_y) * 0.5
			# Circumradius that fits the equilateral triangle in the AABB at 50 % scale.
			# Triangle width = r*sqrt(3), height = 1.5*r, so caps: r ≤ half_w/0.866, r ≤ half_h.
			var r: float = minf(half_w / 0.866, half_h) * 0.5
			if mirror_enabled:
				# Keep rightmost vertex (center_x + r*sin60) left of the axis.
				# Apply BEFORE the floor so the floor never overrides this cap.
				r = minf(r, (mirror_axis_x - center.x) / 0.866 * 0.9)
			r = maxf(r, 1.0)
			return [center, r]
	# Fallback: frame-based defaults.
	var fb_center: Vector2
	if mirror_enabled:
		fb_center = Vector2(mirror_axis_x * 0.5, float(frame_size) * 0.5)
	else:
		fb_center = Vector2(float(frame_size) * 0.5, float(frame_size) * 0.5)
	var fb_r: float = maxf(8.0, float(frame_size) * 0.16667)
	if mirror_enabled:
		fb_r = minf(fb_r, mirror_axis_x * 0.5 / 0.866)
	return [fb_center, fb_r]


# Average color of the active layer's vertices, used to seed the initial
# vertex colors of a freshly created layer so it renders opaque.
# Falls back to current_default_color() when the layer has no colored vertices.
func _average_active_layer_color() -> Color:
	var verts: PackedInt32Array = current_layer_verts()
	var colors: PackedColorArray = current_vertex_colors()
	var sr := 0.0; var sg := 0.0; var sb := 0.0; var sa := 0.0
	var cnt: int = 0
	for vi in verts:
		var idx: int = int(vi)
		if idx < colors.size():
			var c: Color = colors[idx]
			sr += c.r; sg += c.g; sb += c.b; sa += c.a
			cnt += 1
	if cnt > 0:
		return Color(sr / cnt, sg / cnt, sb / cnt, sa / cnt)
	return current_default_color()


func add_polygon_layer(center_override: Vector2 = Vector2.INF,
		radius_override: float = -1.0) -> void:
	if not has_target():
		return
	var old_polygon: PackedVector2Array = current_polygon()
	var old_polygons: Array = current_polygons().duplicate(true)
	var old_kind: PackedByteArray = layer_kind.duplicate()
	var old_active: int = active_layer_index

	var fit: Array = _fit_center_radius_for_new_layer()
	var center: Vector2 = center_override if center_override.x != INF else fit[0] as Vector2
	var r: float = radius_override if radius_override >= 0.0 else fit[1] as float
	var v0 := center + Vector2(0.0, -r)
	var v1 := center + Vector2(r * 0.866, r * 0.5)
	var v2 := center + Vector2(-r * 0.866, r * 0.5)

	var new_polygon: PackedVector2Array = old_polygon.duplicate()
	var base: int = new_polygon.size()
	new_polygon.push_back(v0)
	new_polygon.push_back(v1)
	new_polygon.push_back(v2)

	var seed_color: Color = _average_active_layer_color()
	var old_colors: PackedColorArray = current_vertex_colors()
	var new_colors: PackedColorArray = old_colors.duplicate()
	new_colors.push_back(seed_color)
	new_colors.push_back(seed_color)
	new_colors.push_back(seed_color)

	var entry := PackedInt32Array()
	entry.push_back(base)
	entry.push_back(base + 1)
	entry.push_back(base + 2)
	var new_polygons: Array = old_polygons.duplicate(true)
	new_polygons.append(entry)

	var new_kind: PackedByteArray = old_kind.duplicate()
	new_kind.append(LAYER_KIND_POLYGON)
	var new_active: int = new_polygons.size() - 1

	var ur := undo_redo
	var action_name := "PolyPlus: Add Poly Layer"
	ur.create_action(action_name)
	stage_polygon_change(ur, new_polygon, old_polygon)
	stage_vertex_colors_change(ur, new_colors, old_colors)
	stage_polygons_change(ur, new_polygons, old_polygons, new_kind, old_kind)
	ur.add_do_method(self, "_apply_layer_arrays_state", new_kind, new_active)
	ur.add_undo_method(self, "_apply_layer_arrays_state", old_kind, old_active)
	ur.commit_action()
	# Mirror-normalize follow-up: when Mirror Mode is on, fold a mirrored
	# counterpart entry into the same undo step via MERGE_ALL.
	if mirror_enabled:
		notify_polygon_mutated(action_name)


# Append a fresh Blender layer (a new named group) seeded with a starter
# equilateral triangle, and activate it. New triangles drawn via the Add /
# Stitch / Slice tools then land in this group while it's active. One undo
# step covers the polygon expansion, the polygons append, the group tag, the
# name append, and the active-layer switch.
func add_blender_layer(center_override: Vector2 = Vector2.INF,
		radius_override: float = -1.0) -> void:
	if not has_target():
		return
	var old_polygon: PackedVector2Array = current_polygon()
	var old_polygons: Array = current_polygons().duplicate(true)
	var old_kind: PackedByteArray = layer_kind.duplicate()
	var old_active: int = active_layer_index

	var new_group: int = blender_layer_count()
	var old_names: Array[String] = []
	for nm in edited_resource.blender_layer_names:
		old_names.append(String(nm))
	var new_names: Array[String] = old_names.duplicate()
	while new_names.size() < new_group:
		new_names.append(blender_layer_name(new_names.size()))
	new_names.append("Blender %d" % (new_group + 1))

	var fit: Array = _fit_center_radius_for_new_layer()
	var center: Vector2 = center_override if center_override.x != INF else fit[0] as Vector2
	var r: float = radius_override if radius_override >= 0.0 else fit[1] as float
	var v0 := center + Vector2(0.0, -r)
	var v1 := center + Vector2(r * 0.866, r * 0.5)
	var v2 := center + Vector2(-r * 0.866, r * 0.5)

	var new_polygon: PackedVector2Array = old_polygon.duplicate()
	var base: int = new_polygon.size()
	new_polygon.push_back(v0)
	new_polygon.push_back(v1)
	new_polygon.push_back(v2)

	var seed_color: Color = _average_active_layer_color()
	var old_colors: PackedColorArray = current_vertex_colors()
	var new_colors: PackedColorArray = old_colors.duplicate()
	new_colors.push_back(seed_color)
	new_colors.push_back(seed_color)
	new_colors.push_back(seed_color)

	var entry := PackedInt32Array([base, base + 1, base + 2])
	var new_polygons: Array = old_polygons.duplicate(true)
	new_polygons.append(entry)
	var new_kind: PackedByteArray = old_kind.duplicate()
	new_kind.append(LAYER_KIND_BLENDER)
	# Groups parallel to new_polygons: carry existing, tag the new triangle.
	var new_groups := PackedInt32Array()
	for i in old_polygons.size():
		new_groups.append(group_of_entry(i))
	new_groups.append(new_group)
	var new_active: int = blender_active_index(new_group)

	var ur := undo_redo
	var action_name := "PolyPlus: Add Blender Layer"
	ur.create_action(action_name)
	ur.add_do_property(edited_resource, "blender_layer_names", new_names)
	ur.add_undo_property(edited_resource, "blender_layer_names", old_names)
	stage_polygon_change(ur, new_polygon, old_polygon)
	stage_vertex_colors_change(ur, new_colors, old_colors)
	stage_polygons_change(ur, new_polygons, old_polygons, new_kind, old_kind, false, new_groups)
	ur.add_do_method(self, "_apply_layer_arrays_state", new_kind, new_active)
	ur.add_undo_method(self, "_apply_layer_arrays_state", old_kind, old_active)
	ur.commit_action()
	if mirror_enabled:
		notify_polygon_mutated(action_name)


# Remove a whole Blender layer (group): drop its triangles, drop its name,
# renumber higher groups down by one, and compact orphan vertices. Refuses to
# remove the last Blender layer (a node must keep at least one). On success
# switches the active layer to Blender layer 0.
func remove_blender_layer(group: int) -> bool:
	if not has_target():
		return false
	if blender_layer_count() <= 1:
		return false
	if group < 0 or group >= blender_layer_count():
		return false

	var pts_old: PackedVector2Array = current_polygon()
	var colors_old: PackedColorArray = current_vertex_colors()
	var uvs_old: PackedVector2Array = current_uv()
	var polys_old: Array = current_polygons()
	var old_kind: PackedByteArray = layer_kind.duplicate()
	var old_active: int = active_layer_index

	# Build new flat polys / kind / groups dropping the target group's tris.
	var polys_new: Array = []
	var new_kind := PackedByteArray()
	var new_groups := PackedInt32Array()
	for i in polys_old.size():
		var is_blender: bool = i < old_kind.size() and old_kind[i] == LAYER_KIND_BLENDER
		var g: int = group_of_entry(i)
		if is_blender and g == group:
			continue  # drop
		polys_new.append(polys_old[i])
		new_kind.append(LAYER_KIND_BLENDER if is_blender else LAYER_KIND_POLYGON)
		# Renumber groups above the removed one down by one.
		new_groups.append((g - 1 if g > group else g) if is_blender else -1)

	# Names: drop the removed group's name, keep the rest.
	var old_names: Array[String] = []
	for nm in edited_resource.blender_layer_names:
		old_names.append(String(nm))
	var new_names: Array[String] = []
	for i in max(old_names.size(), blender_layer_count()):
		if i == group:
			continue
		new_names.append(old_names[i] if i < old_names.size() else blender_layer_name(i))

	var compact_result := GeometryOps._compact_using_polys(pts_old, colors_old, uvs_old, polys_new)
	var pts_new: PackedVector2Array = compact_result.pts
	var colors_new: PackedColorArray = compact_result.colors
	var uvs_new: PackedVector2Array = compact_result.uvs
	polys_new = compact_result.polys

	var ur := undo_redo
	var action_name := "PolyPlus: Remove Blender Layer"
	ur.create_action(action_name)
	ur.add_do_property(edited_resource, "blender_layer_names", new_names)
	ur.add_undo_property(edited_resource, "blender_layer_names", old_names)
	stage_polygon_change(ur, pts_new, pts_old)
	stage_vertex_colors_change(ur, colors_new, colors_old)
	if uvs_old.size() > 0:
		stage_uv_change(ur, uvs_new, uvs_old)
	stage_polygons_change(ur, polys_new, polys_old, new_kind, old_kind, false, new_groups)
	ur.add_do_method(self, "_apply_layer_arrays_state", new_kind, ACTIVE_LAYER_BLENDER)
	ur.add_undo_method(self, "_apply_layer_arrays_state", old_kind, old_active)
	GeometryOps._stage_pair_remap(self, ur, compact_result.remap)
	ur.commit_action()
	clear_selection()
	notify_polygon_mutated(action_name)
	return true


# Rename a layer. `layer_index` is a canonical layer index: < 0 → Blender
# group (via -idx-1), >= 0 → Polygon flat entry. Persists the name on the
# resource in one undo step.
func rename_layer(layer_index: int, new_name: String) -> void:
	if not has_target():
		return
	new_name = new_name.strip_edges()
	if new_name == "":
		return
	var ur := undo_redo
	if layer_index < 0:
		var group: int = -layer_index - 1
		var old_names: Array[String] = []
		for nm in edited_resource.blender_layer_names:
			old_names.append(String(nm))
		var new_names: Array[String] = old_names.duplicate()
		while new_names.size() <= group:
			new_names.append(blender_layer_name(new_names.size()))
		if new_names[group] == new_name:
			return
		new_names[group] = new_name
		ur.create_action("PolyPlus: Rename Layer")
		ur.add_do_property(edited_resource, "blender_layer_names", new_names)
		ur.add_undo_property(edited_resource, "blender_layer_names", old_names)
		ur.add_do_method(edited_resource, "emit_changed")
		ur.add_undo_method(edited_resource, "emit_changed")
		ur.commit_action()
	else:
		var pos: int = _polygon_position_of_entry(layer_index)
		if pos < 0:
			return
		var old_pnames: Array[String] = []
		for nm in edited_resource.polygon_layer_names:
			old_pnames.append(String(nm))
		var new_pnames: Array[String] = old_pnames.duplicate()
		while new_pnames.size() <= pos:
			new_pnames.append("Polygon #%d" % new_pnames.size())
		if new_pnames[pos] == new_name:
			return
		new_pnames[pos] = new_name
		ur.create_action("PolyPlus: Rename Layer")
		ur.add_do_property(edited_resource, "polygon_layer_names", new_pnames)
		ur.add_undo_property(edited_resource, "polygon_layer_names", old_pnames)
		ur.add_do_method(edited_resource, "emit_changed")
		ur.add_undo_method(edited_resource, "emit_changed")
		ur.commit_action()


# Swap two Blender layer groups (up/down reorder from the panel). The flat
# polygon/kind arrays stay in place; only the group tags and display names swap.
func reorder_blender_layer(from_group: int, to_group: int) -> void:
	if not has_target():
		return
	var n: int = blender_layer_count()
	if from_group == to_group or from_group < 0 or from_group >= n or to_group < 0 or to_group >= n:
		return
	# Swap group indices on every blender entry in the flat groups array.
	var blender_count: int = (edited_resource.blender_layer as Array).size()
	var old_groups: PackedInt32Array = edited_resource.blender_layer_groups.duplicate()
	old_groups.resize(blender_count)  # fill any legacy short array with 0 (group 0)
	var new_groups: PackedInt32Array = old_groups.duplicate()
	for i in new_groups.size():
		if new_groups[i] == from_group:
			new_groups[i] = to_group
		elif new_groups[i] == to_group:
			new_groups[i] = from_group
	# Swap names.
	var old_names: Array[String] = []
	for nm in edited_resource.blender_layer_names:
		old_names.append(String(nm))
	var new_names: Array[String] = old_names.duplicate()
	while new_names.size() <= maxi(from_group, to_group):
		new_names.append(blender_layer_name(new_names.size()))
	var tmp: String = new_names[from_group]
	new_names[from_group] = new_names[to_group]
	new_names[to_group] = tmp
	# Remap active layer if it was on one of the two groups.
	var old_active: int = active_layer_index
	var new_active: int = old_active
	if old_active == blender_active_index(from_group):
		new_active = blender_active_index(to_group)
	elif old_active == blender_active_index(to_group):
		new_active = blender_active_index(from_group)
	var ur := undo_redo
	ur.create_action("PolyPlus: Reorder Blender Layer")
	ur.add_do_property(edited_resource, "blender_layer_names", new_names)
	ur.add_undo_property(edited_resource, "blender_layer_names", old_names)
	ur.add_do_property(edited_resource, "blender_layer_groups", new_groups)
	ur.add_undo_property(edited_resource, "blender_layer_groups", old_groups)
	ur.add_do_method(self, "_apply_layer_arrays_state", layer_kind.duplicate(), new_active)
	ur.add_undo_method(self, "_apply_layer_arrays_state", layer_kind.duplicate(), old_active)
	ur.commit_action()


# Reorder a Polygon layer entry in the flat polygons array. Drops `from_flat_idx`
# before `to_flat_idx` (or after it when `after` is true — the panel sets this
# from which half of the target row the cursor was over). Both indices must
# point to LAYER_KIND_POLYGON entries.
func reorder_polygon_layer(from_flat_idx: int, to_flat_idx: int, after: bool = false) -> void:
	if not has_target():
		return
	if from_flat_idx == to_flat_idx:
		return
	if from_flat_idx < 0 or to_flat_idx < 0:
		return
	if from_flat_idx >= layer_kind.size() or to_flat_idx >= layer_kind.size():
		return
	if layer_kind[from_flat_idx] != LAYER_KIND_POLYGON:
		return
	if layer_kind[to_flat_idx] != LAYER_KIND_POLYGON:
		return
	# Target's index once `from` is removed (it shifts left by one if it sat
	# after the moved entry). Dropping on the bottom half of the row (`after`)
	# lands the layer just past the target instead of just before it — without
	# this a single-step downward move onto the immediate neighbour resolves
	# back to the source slot and silently does nothing.
	var ref_after_removal: int = to_flat_idx - 1 if from_flat_idx < to_flat_idx else to_flat_idx
	var insert_at: int = ref_after_removal + (1 if after else 0)
	if insert_at == from_flat_idx:
		return
	var old_polygons: Array = current_polygons().duplicate(true)
	var old_kind: PackedByteArray = layer_kind.duplicate()
	var old_active: int = active_layer_index
	var new_polygons: Array = old_polygons.duplicate(true)
	var entry: Variant = new_polygons[from_flat_idx]
	new_polygons.remove_at(from_flat_idx)
	new_polygons.insert(insert_at, entry)
	var new_kind: PackedByteArray = old_kind.duplicate()
	new_kind.remove_at(from_flat_idx)
	new_kind.insert(insert_at, LAYER_KIND_POLYGON)
	var new_active: int = old_active
	if old_active == from_flat_idx:
		new_active = insert_at
	elif old_active > ACTIVE_LAYER_BLENDER:
		var a: int = old_active
		if a > from_flat_idx:
			a -= 1
		if a >= insert_at:
			a += 1
		new_active = a
	var ur := undo_redo
	var action_name := "PolyPlus: Reorder Polygon Layer"
	ur.create_action(action_name)
	# Move the layer name alongside the entry so names track their layers.
	var from_pos: int = _polygon_position_of_entry(from_flat_idx)
	var to_pos: int = _polygon_position_of_entry(to_flat_idx)
	if from_pos >= 0 and to_pos >= 0:
		var old_pnames: Array[String] = []
		for nm in edited_resource.polygon_layer_names:
			old_pnames.append(String(nm))
		if from_pos < old_pnames.size():
			var new_pnames: Array[String] = old_pnames.duplicate()
			var moved: String = new_pnames[from_pos]
			new_pnames.remove_at(from_pos)
			# Mirror the entry-side before/after math in polygon-position space.
			var name_ref: int = (to_pos - 1) if from_pos < to_pos else to_pos
			var name_at: int = clampi(name_ref + (1 if after else 0), 0, new_pnames.size())
			new_pnames.insert(name_at, moved)
			ur.add_do_property(edited_resource, "polygon_layer_names", new_pnames)
			ur.add_undo_property(edited_resource, "polygon_layer_names", old_pnames)
	stage_polygons_change(ur, new_polygons, old_polygons, new_kind, old_kind)
	ur.add_do_method(self, "_apply_layer_arrays_state", new_kind, new_active)
	ur.add_undo_method(self, "_apply_layer_arrays_state", old_kind, old_active)
	ur.commit_action()
	# With Mirror Mode on the moved LEFT entry leaves its mirror copy
	# stranded at the old position; fold a normalize pass into the same
	# undo step so right-side phantoms are reconciled in one action.
	if mirror_enabled:
		notify_polygon_mutated(action_name)


# Distinct outline color per Polygon layer slot. Hue walks the golden-ratio
# offset so adjacent layers stay visually separated; saturation/value are
# fixed so the color always reads against the dark canvas + dark panel.
# `poly_position` is the index within the Polygon layer list (0 = first
# polygon layer after the Blender entries).
static func layer_outline_color(poly_position: int) -> Color:
	var hue: float = fmod(0.06 + float(max(0, poly_position)) * 0.6180339887, 1.0)
	return Color.from_hsv(hue, 0.75, 1.0, 1.0)


# True when Mirror Mode is on and `entry_idx` is the auto-generated
# read-only mirror copy of an authoritative LEFT entry (i.e. every vertex
# is on the axis or strictly to the right of it, with at least one strictly
# right). Authoritative entries (LEFT-only or self-mirror spanning both
# halves) return false. The panel uses this to hide phantom right-side
# layers; the canvas uses it to make a LEFT entry and its mirror share a
# single color slot.
func is_mirror_entry(entry_idx: int) -> bool:
	if not mirror_enabled or not has_target():
		return false
	var polys: Array = current_polygons()
	if entry_idx < 0 or entry_idx >= polys.size():
		return false
	var entry: Variant = polys[entry_idx]
	if not (entry is PackedInt32Array):
		return false
	var pts: PackedVector2Array = current_polygon()
	var any_right := false
	for vi in entry as PackedInt32Array:
		if vi < 0 or vi >= pts.size():
			continue
		var s: int = MirrorNormalize.side_of(pts[vi].x, mirror_axis_x)
		if s < 0:
			return false
		if s > 0:
			any_right = true
	return any_right


# Called from do/undo of add_polygon_layer (and future layer mutators) so the
# session keeps its layer_kind cache and active-layer pointer in lockstep
# with what's persisted on the node.
func _apply_layer_arrays_state(_new_kind: PackedByteArray, new_active: int) -> void:
	# `stage_polygons_change` and the blender_layer / polygon_layers property
	# writes run earlier in the same do/undo step (Godot executes an action's
	# ops in the order they were added, and this method is always added last),
	# so the resource is authoritative here. Re-derive both the kind shadow and
	# the group cache from it — this stays correct no matter what flat order a
	# caller built its `new_kind` in (e.g. a triangle appended at the tail of a
	# polys array that already had Polygon entries renders Blender-first).
	layer_kind = _derive_layer_kind_from_resource()
	blender_group = _derive_blender_group_from_resource()
	active_layer_index = new_active
	_refresh_triangle_bag_from_active_layer()
	_rebuild_cache()
	selected_vertices = _filter_selection(selected_vertices, vertex_count())
	selected_edges = _filter_selection(selected_edges, edge_count())
	selected_faces = _filter_selection(selected_faces, face_count())
	state_changed.emit(HINT_ACTIVE_LAYER)
	state_changed.emit(HINT_TRIANGLE_BAG)
	state_changed.emit(HINT_POLYGON_MUTATED)
	state_changed.emit(HINT_SELECTION)


# ---- Layer queries -------------------------------------------------------

# Which `polygons` entry owns this face index. Returns -1 if the face index
# is out of range (which shouldn't happen after a successful hit-test).
func layer_for_face(face_idx: int) -> int:
	if face_idx < 0 or face_idx >= _cache.face_entry.size():
		return -1
	return _cache.face_entry[face_idx]


# True when face `face_idx` belongs to a Blender-layer entry. The face cache
# spans every layer (Blender triangles + triangulated Polygon outlines), so
# callers that are Blender-only — e.g. the Slice tool — must filter with this.
func face_is_blender(face_idx: int) -> bool:
	var entry: int = layer_for_face(face_idx)
	return entry >= 0 and entry < layer_kind.size() and layer_kind[entry] == LAYER_KIND_BLENDER


# Which `polygons` entry owns this edge index. Returns the first owning
# entry encountered during cache build (edges shared between layers — which
# the vertex-ownership invariant shouldn't allow — resolve to whichever was
# added first).
func layer_for_edge(edge_idx: int) -> int:
	if edge_idx < 0 or edge_idx >= _cache.edge_entry.size():
		return -1
	return _cache.edge_entry[edge_idx]


# All layers that reference this vertex. Under the vertex-ownership
# invariant this is always at most one entry (the one Poly outline /
# all-Tri-triangles set that owns it), but we return an Array so callers
# can defensively handle invariant violations.
func layers_for_vertex(v: int) -> Array[int]:
	var out: Array[int] = []
	if not has_target():
		return out
	var seen: Dictionary = {}
	var polys: Array = current_polygons()
	for entry_idx in polys.size():
		var entry: Variant = polys[entry_idx]
		if not (entry is PackedInt32Array):
			continue
		for vi in entry as PackedInt32Array:
			if vi == v and not seen.has(entry_idx):
				seen[entry_idx] = true
				out.append(entry_idx)
				break
	return out


# Maps a `polygons` entry index to the layer index the canvas uses for the
# active-layer switch — i.e. the same value to pass to `set_active_layer`.
# 3-vertex entries tagged as BLENDER collapse to ACTIVE_LAYER_BLENDER; Polygon entries
# return their own polys index.
func entry_to_layer_index(entry_idx: int) -> int:
	if entry_idx < 0 or entry_idx >= layer_kind.size():
		return ACTIVE_LAYER_BLENDER
	if layer_kind[entry_idx] == LAYER_KIND_BLENDER:
		var g: int = blender_group[entry_idx] if entry_idx < blender_group.size() else 0
		return blender_active_index(g)
	return entry_idx


# Which layer kinds the current-mode selection touches, as a Vector2i
# (has_blender, has_polygon) of 0/1. The toolbar uses this to disable layer-
# exclusive ops when the selection mixes Blender + Polygon kinds (cross-layer
# multi-selection). Owning entry is resolved per element type, then mapped
# through layer_kind.
func selection_layer_kinds() -> Vector2i:
	var has_b := false
	var has_p := false
	if not has_target():
		return Vector2i(0, 0)
	var entries: Array[int] = []
	match edit_mode:
		MODE_EDGE:
			for e in selected_edges:
				entries.append(layer_for_edge(e))
		MODE_FACE:
			for f in selected_faces:
				entries.append(layer_for_face(f))
		_:
			for v in selected_vertices:
				for o in layers_for_vertex(v):
					entries.append(o)
	for entry in entries:
		if entry < 0 or entry >= layer_kind.size():
			continue
		if layer_kind[entry] == LAYER_KIND_BLENDER:
			has_b = true
		else:
			has_p = true
		if has_b and has_p:
			break
	return Vector2i(1 if has_b else 0, 1 if has_p else 0)


# Vertex indices belonging to the active layer (drag/paint/nudge gate it
# through here so edits stay on the active layer).
func current_layer_verts() -> PackedInt32Array:
	return layer_verts(active_layer_index)


# Vertex indices belonging to any canonical layer index:
#   < 0  → a Blender layer (group -idx-1): union of that group's triangles.
#   >= 0 → a Polygon entry: that outline's vertices.
# Mirror copies (is_mirror_entry) are excluded so a layer selection in Mirror
# Mode doesn't grab read-only right-half verts.
func layer_verts(layer_index: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	if not has_target():
		return out
	var polys: Array = current_polygons()
	var seen: Dictionary = {}
	if layer_index < 0:
		var group: int = -layer_index - 1
		for entry_idx in polys.size():
			if entry_idx >= layer_kind.size():
				continue
			if layer_kind[entry_idx] != LAYER_KIND_BLENDER:
				continue
			if entry_idx < blender_group.size() and blender_group[entry_idx] != group:
				continue
			if is_mirror_entry(entry_idx):
				continue
			var entry: Variant = polys[entry_idx]
			if not (entry is PackedInt32Array):
				continue
			for vi in entry as PackedInt32Array:
				if not seen.has(vi):
					seen[vi] = true
					out.push_back(vi)
	elif layer_index < polys.size():
		var entry2: Variant = polys[layer_index]
		if entry2 is PackedInt32Array:
			for vi in entry2 as PackedInt32Array:
				if not seen.has(vi):
					seen[vi] = true
					out.push_back(vi)
	out.sort()
	return out


# ---- Layer-mode selection ----------------------------------------------

# Select a whole layer in Layer mode. `additive` (Shift) toggles the layer in
# the multi-layer selection; a plain click replaces it. Always makes the
# clicked layer active. `selected_vertices` is rebuilt as the union of every
# selected layer's verts so the existing drag-move pipeline moves them.
func select_layer(layer_index: int, additive: bool) -> void:
	if not has_target():
		return
	if additive:
		var pos: int = selected_layers.find(layer_index)
		if pos >= 0:
			selected_layers.remove_at(pos)
		else:
			selected_layers.push_back(layer_index)
	else:
		selected_layers = PackedInt32Array([layer_index])
	active_layer_index = layer_index
	_refresh_triangle_bag_from_active_layer()
	_rebuild_selected_vertices_from_layers()
	state_changed.emit(HINT_ACTIVE_LAYER)
	state_changed.emit(HINT_TRIANGLE_BAG)
	state_changed.emit(HINT_SELECTION)


func _rebuild_selected_vertices_from_layers() -> void:
	var union := PackedInt32Array()
	var seen: Dictionary = {}
	for li in selected_layers:
		for v in layer_verts(li):
			if not seen.has(v):
				seen[v] = true
				union.push_back(v)
	union.sort()
	selected_vertices = union


func is_layer_selected(layer_index: int) -> bool:
	return selected_layers.has(layer_index)


func set_hovered_layer(layer_index: int) -> void:
	if hovered_layer == layer_index:
		return
	hovered_layer = layer_index
	state_changed.emit(HINT_SELECTION)


# Convenience predicate. Stage 4 gates drag / paint / nudge through this so
# operations silently skip vertices that belong to other layers.
func is_vertex_in_active_layer(v: int) -> bool:
	if not has_target():
		return false
	var polys: Array = current_polygons()
	if active_is_blender():
		var group: int = active_blender_group()
		for entry_idx in polys.size():
			if entry_idx >= layer_kind.size():
				continue
			if layer_kind[entry_idx] != LAYER_KIND_BLENDER:
				continue
			if entry_idx < blender_group.size() and blender_group[entry_idx] != group:
				continue
			var entry: Variant = polys[entry_idx]
			if entry is PackedInt32Array and (entry as PackedInt32Array).has(v):
				return true
		return false
	elif active_layer_index >= 0 and active_layer_index < polys.size():
		var entry2: Variant = polys[active_layer_index]
		return entry2 is PackedInt32Array and (entry2 as PackedInt32Array).has(v)
	return false


func adjust_preview_size(forward: bool) -> void:
	var f := PREVIEW_TRI_SIZE_FACTOR if forward else 1.0 / PREVIEW_TRI_SIZE_FACTOR
	preview_size = clamp(preview_size * f, PREVIEW_TRI_MIN_SIZE, PREVIEW_TRI_MAX_SIZE)
	state_changed.emit(HINT_SELECTION)


func adjust_preview_cut_t(forward: bool) -> void:
	var d := PREVIEW_CUT_T_STEP if forward else -PREVIEW_CUT_T_STEP
	preview_cut_t = clamp(preview_cut_t + d, PREVIEW_CUT_T_MIN, PREVIEW_CUT_T_MAX)
	state_changed.emit(HINT_SELECTION)


func set_paint_color(c: Color) -> void:
	if paint_color == c:
		return
	paint_color = c
	state_changed.emit(HINT_PAINT_COLOR)


func set_show_inner_edges(enabled: bool) -> void:
	if show_inner_edges == enabled:
		return
	show_inner_edges = enabled
	state_changed.emit(HINT_INNER_EDGES)


func set_frame_size(size: int) -> void:
	var clamped: int = max(1, size)
	if frame_size == clamped:
		return
	if edited_resource == null:
		# No target loaded — just update session state so the next "Create new" uses it.
		mirror_axis_x = float(clamped) * 0.5
		_apply_frame_size(clamped)
		return
	var prev: int = frame_size
	var new_axis_x: float = mirror_axis_x * (float(clamped) / float(prev))
	var ur := undo_redo
	ur.create_action("PolyPlus: Set Frame Size")
	ur.add_do_property(edited_resource, "frame_size", clamped)
	ur.add_undo_property(edited_resource, "frame_size", prev)
	ur.add_do_property(edited_resource, "mirror_axis_x", new_axis_x)
	ur.add_undo_property(edited_resource, "mirror_axis_x", mirror_axis_x)
	if mirror_enabled:
		_stage_mirror_normalize_into(ur, new_axis_x)
	ur.add_do_method(edited_resource, "emit_changed")
	ur.add_undo_method(edited_resource, "emit_changed")
	ur.add_do_method(self, "_apply_frame_size", clamped)
	ur.add_undo_method(self, "_apply_frame_size", prev)
	ur.add_do_method(self, "_apply_mirror_state", mirror_enabled, new_axis_x)
	ur.add_undo_method(self, "_apply_mirror_state", mirror_enabled, mirror_axis_x)
	_pending_action_name = "PolyPlus: Set Frame Size"
	ur.commit_action()


func _apply_frame_size(size: int) -> void:
	frame_size = size
	state_changed.emit(HINT_FRAME_SIZE)


func set_vertex_magnet(enabled: bool) -> void:
	if vertex_magnet_enabled == enabled:
		return
	vertex_magnet_enabled = enabled
	state_changed.emit(HINT_VERTEX_MAGNET)


func set_poly_edge_insert_enabled(enabled: bool) -> void:
	if poly_edge_insert_enabled == enabled:
		return
	poly_edge_insert_enabled = enabled
	state_changed.emit(HINT_POLY_EDGE_INSERT)


func set_absolute_snap_enabled(enabled: bool) -> void:
	if absolute_snap_enabled == enabled:
		return
	absolute_snap_enabled = enabled
	state_changed.emit(HINT_ABSOLUTE_SNAP)


func set_test_seamless_enabled(enabled: bool) -> void:
	if test_seamless_enabled == enabled:
		return
	test_seamless_enabled = enabled
	state_changed.emit(HINT_TEST_SEAMLESS)


# ---- Poly-layer outline mutators ----------------------------------------

func insert_vertex_on_poly_edge(world_pos: Vector2, outline_idx_a: int) -> int:
	return PolyOutlineOps.insert_vertex_on_poly_edge(self, world_pos, outline_idx_a)


func remove_vertex_from_poly_layer(vertex_idx: int) -> bool:
	return PolyOutlineOps.remove_vertex_from_poly_layer(self, vertex_idx)


# ---- Vertex locking -----------------------------------------------------
# Thin wrappers around VertexLocking. `_apply_locked_state` stays on the
# session because EditorUndoRedoManager.add_do_method binds to an instance
# (the session is the natural callback target).

func is_vertex_locked(i: int) -> bool:
	return VertexLocking.is_locked(self, i)


func has_any_unlocked_in(indices: PackedInt32Array) -> bool:
	return VertexLocking.has_any_unlocked_in(self, indices)


func toggle_locks(indices: PackedInt32Array) -> void:
	VertexLocking.toggle_locks(self, indices)


func filter_out_locked(indices: PackedInt32Array) -> PackedInt32Array:
	return VertexLocking.filter_out_locked(self, indices)


func _apply_locked_state(arr: PackedInt32Array) -> void:
	locked_verts = {}
	for i in arr:
		locked_verts[i] = true
	state_changed.emit(HINT_LOCKED)


# ---- Vertex pairing -----------------------------------------------------
# Thin wrappers around VertexPairing, mirroring the locking pattern above.

func are_paired(a: int, b: int) -> bool:
	return VertexPairing.are_paired(self, a, b)


func is_set_internally_paired(indices: PackedInt32Array) -> bool:
	return VertexPairing.is_set_internally_paired(self, indices)


func paired_component(seed: PackedInt32Array) -> PackedInt32Array:
	return VertexPairing.component_of(self, seed)


func toggle_pair(indices: PackedInt32Array) -> void:
	VertexPairing.toggle_pair(self, indices)


# Rebuild `pair_adjacency` from a flat [a, b, a, b, ...] array. Silent —
# does NOT emit state_changed; used by `_sync_paired_from_resource` during
# `set_resource` (HINT_NODE follows and refreshes the UI anyway).
func _rebuild_pair_adjacency(arr: PackedInt32Array) -> void:
	pair_adjacency = {}
	var i := 0
	while i + 1 < arr.size():
		var a: int = arr[i]
		var b: int = arr[i + 1]
		i += 2
		var pa: PackedInt32Array = pair_adjacency.get(a, PackedInt32Array())
		if not pa.has(b):
			pa.push_back(b)
			pair_adjacency[a] = pa
		var pb: PackedInt32Array = pair_adjacency.get(b, PackedInt32Array())
		if not pb.has(a):
			pb.push_back(a)
			pair_adjacency[b] = pb


# UndoRedo callback target: rebuild adjacency and notify consumers. Bound
# from `VertexPairing.toggle_pair` and from vertex-removal remap paths.
func _apply_paired_state(arr: PackedInt32Array) -> void:
	_rebuild_pair_adjacency(arr)
	state_changed.emit(HINT_PAIRED)


# ---- Linked / Connected selection ---------------------------------------

# Given a seed set in the current mode, returns the set of indices in the
# current mode that belong to the same triangle-connected island. BFS over
# the face graph using shared vertices as edges.
func _linked_indices_in_mode(seed_indices: PackedInt32Array) -> PackedInt32Array:
	var seed_verts := PackedInt32Array()
	var seen_v: Dictionary = {}
	var n: int = vertex_count()
	match edit_mode:
		MODE_VERTEX:
			for v in seed_indices:
				if v >= 0 and v < n and not seen_v.has(v):
					seen_v[v] = true
					seed_verts.push_back(v)
		MODE_EDGE:
			for e in seed_indices:
				if e < 0 or e >= edge_count():
					continue
				var ep: Vector2i = edge_endpoints(e)
				for v in [ep.x, ep.y]:
					if v >= 0 and v < n and not seen_v.has(v):
						seen_v[v] = true
						seed_verts.push_back(v)
		MODE_FACE:
			for f in seed_indices:
				if f < 0 or f >= face_count():
					continue
				var fi: Vector3i = face_indices(f)
				for v in [fi.x, fi.y, fi.z]:
					if v >= 0 and v < n and not seen_v.has(v):
						seen_v[v] = true
						seed_verts.push_back(v)

	# Build vertex → faces adjacency once.
	var fc: int = face_count()
	var vert_to_faces: Dictionary = {}
	for f in fc:
		var fi2: Vector3i = face_indices(f)
		for v in [fi2.x, fi2.y, fi2.z]:
			if not vert_to_faces.has(v):
				vert_to_faces[v] = PackedInt32Array()
			(vert_to_faces[v] as PackedInt32Array).push_back(f)

	# BFS reachable vertices via shared triangles.
	var reachable_v: Dictionary = {}
	var queue: Array = []
	for v in seed_verts:
		if not reachable_v.has(v):
			reachable_v[v] = true
			queue.append(v)
	while not queue.is_empty():
		var v: int = queue.pop_back()
		if not vert_to_faces.has(v):
			continue
		for f in vert_to_faces[v] as PackedInt32Array:
			var fi3: Vector3i = face_indices(f)
			for v2 in [fi3.x, fi3.y, fi3.z]:
				if not reachable_v.has(v2):
					reachable_v[v2] = true
					queue.append(v2)

	# Map the reachable vertex set back to the active mode's element type.
	var out := PackedInt32Array()
	match edit_mode:
		MODE_VERTEX:
			for v in reachable_v.keys():
				out.push_back(v)
		MODE_EDGE:
			for e in edge_count():
				var ep2: Vector2i = edge_endpoints(e)
				if reachable_v.has(ep2.x) and reachable_v.has(ep2.y):
					out.push_back(e)
		MODE_FACE:
			for f in fc:
				var fi4: Vector3i = face_indices(f)
				if reachable_v.has(fi4.x) and reachable_v.has(fi4.y) and reachable_v.has(fi4.z):
					out.push_back(f)
	return out


# Action: replace the current selection with the linked island that contains
# the hovered element (no-op if nothing is hovered in the active mode).
func select_linked_from_hover() -> void:
	var seed_idx: int = -1
	match edit_mode:
		MODE_VERTEX:
			seed_idx = hovered_vertex
		MODE_EDGE:
			seed_idx = hovered_edge
		MODE_FACE:
			seed_idx = hovered_face
	if seed_idx < 0:
		return
	var linked: PackedInt32Array = _linked_indices_in_mode(PackedInt32Array([seed_idx]))
	if linked.is_empty():
		return
	linked.sort()
	var sel := current_selection()
	sel.clear()
	for i in linked:
		sel.push_back(i)
	state_changed.emit(HINT_SELECTION)


# Action: expand the current selection to every element linked to it.
func expand_to_linked() -> void:
	var sel := current_selection()
	if sel.is_empty():
		return
	var linked: PackedInt32Array = _linked_indices_in_mode(sel.duplicate())
	linked.sort()
	sel.clear()
	for i in linked:
		sel.push_back(i)
	state_changed.emit(HINT_SELECTION)


func snap_step() -> int:
	return snap_value


func set_snap_value(v: int) -> void:
	var clamped: int = max(1, v)
	if snap_value == clamped:
		return
	snap_value = clamped
	state_changed.emit(HINT_SNAP)


func cycle_snap(forward: bool) -> void:
	var n := SNAP_STEPS.size()
	# Find the closest preset to current value, then advance.
	var idx := 0
	var found := false
	for i in n:
		if SNAP_STEPS[i] == snap_value:
			idx = i
			found = true
			break
	if not found:
		for i in n:
			if SNAP_STEPS[i] >= snap_value:
				idx = i
				break
			idx = n - 1
	idx = (idx + (1 if forward else -1) + n) % n
	set_snap_value(SNAP_STEPS[idx])


# For each input vertex index, finds its mirror counterpart (the existing
# vertex closest to the mirrored position, within tolerance). Returns a
# dictionary {orig_idx: mirror_idx_or_-1}. Empty if mirror is disabled.
# `reference_pts` lets callers pass a stable snapshot (e.g. the drag's
# `original_pts`) so the lookup doesn't chase the live preview positions
# that every drag tick is in the middle of overwriting. Defaults to the
# current polygon for stateless callers (nudge, alt-nudge).
func mirror_counterparts(indices: PackedInt32Array, tolerance: float = 1.0,
		reference_pts: PackedVector2Array = PackedVector2Array()) -> Dictionary:
	var out: Dictionary = {}
	if not mirror_enabled or not has_target():
		return out
	var pts: PackedVector2Array = reference_pts if reference_pts.size() > 0 else current_polygon()
	var n: int = pts.size()
	for i in indices:
		var idx: int = i
		if idx < 0 or idx >= n:
			continue
		var p: Vector2 = pts[idx]
		var target := Vector2(2.0 * mirror_axis_x - p.x, p.y)
		var best := -1
		var best_dist := tolerance
		for j in n:
			if j == idx:
				continue
			var d: float = pts[j].distance_to(target)
			if d < best_dist:
				best_dist = d
				best = j
		out[idx] = best
	return out


func notify_polygon_mutated(action_name: String = "") -> void:
	# Re-derive layer_kind from the resource's blender_layer / polygon_layers
	# split — that split is the source of truth and already encodes each
	# entry's kind, so the session's flat shadow can always be rebuilt
	# losslessly from it.
	_sync_layer_kind_to_polygons()
	_rebuild_cache()
	# Drop any selection that references now-invalid indices.
	selected_vertices = _filter_selection(selected_vertices, vertex_count())
	selected_edges = _filter_selection(selected_edges, edge_count())
	selected_faces = _filter_selection(selected_faces, face_count())
	# Stash the action_name for the debug recorder to read off in its
	# state_changed handler. Cleared back to "" after emit so a future
	# undo / redo replay (which doesn't pass a name) isn't mislabeled.
	# Resource-level setters (mirror / frame / locks) commit via
	# add_do_property + emit_changed and arrive here with action_name=""
	# — those route their name through _pending_action_name instead.
	if action_name != "":
		last_action_name = action_name
	else:
		last_action_name = _pending_action_name
	state_changed.emit(HINT_POLYGON_MUTATED)
	last_action_name = ""
	_pending_action_name = ""
	# Mirror Mode: the right half must be an exact mirror of the left.
	# Most edits preserve symmetry already (drag / nudge clamp + propagate
	# to the counterpart tick-by-tick) so the check fast-paths to a no-op
	# via is_already_normalized. When normalize HAS work to do, it stages
	# its delta into an UndoRedo.MERGE_ALL action with the same name as the
	# caller's action, so the user's commit + mirror sync collapse to a
	# single undo step. `action_name` is empty for notify paths that
	# shouldn't trigger normalize (the emit_changed → _on_edited_resource_changed
	# bridge during undo / redo, and the add_do_method / add_undo_method
	# entries inside another in-flight action).
	if action_name != "" and mirror_enabled and not _mirror_normalize_in_progress:
		_normalize_mirror_now(action_name)


# Realigns the session's `layer_kind` array to the current flat polygons
# view by re-deriving from the resource's blender_layer / polygon_layers
# split (the source of truth). Preserving stale tags by index would be
# wrong whenever a commit reorders entries across the kind boundary —
# e.g. an op that appended a new Blender triangle to the tail of a
# new_polys that already contained Polygon entries; the splitter pulls
# the new triangle ahead of the Polygon entries in render_polygons(),
# shifting every Polygon entry's index by one.
func _sync_layer_kind_to_polygons() -> void:
	if not has_target():
		return
	var new_kind: PackedByteArray = _derive_layer_kind_from_resource()
	if new_kind != layer_kind:
		layer_kind = new_kind
	# Keep the Blender-group cache aligned to the same source of truth.
	blender_group = _derive_blender_group_from_resource()


# ---- Cache --------------------------------------------------------------

func _rebuild_cache() -> void:
	if not has_target():
		_cache.rebuild(PackedVector2Array(), [], PackedByteArray())
		return
	# Pass the mirror axis (NAN when Mirror Mode is off) so the cache can mirror
	# the left half's triangulation onto the right instead of re-triangulating.
	var axis: float = mirror_axis_x if mirror_enabled else NAN
	_cache.rebuild(current_polygon(), current_polygons(), layer_kind, axis)


static func _filter_selection(sel: PackedInt32Array, count: int) -> PackedInt32Array:
	var out := PackedInt32Array()
	for i in sel:
		if i >= 0 and i < count:
			out.push_back(i)
	return out


# In-place insert preserving sort order, no duplicates. PackedInt32Array
# is pass-by-reference in Godot 4 so this mutates the caller's array.
static func _sel_insert(sel: PackedInt32Array, idx: int) -> void:
	var pos := sel.bsearch(idx)
	if pos < sel.size() and sel[pos] == idx:
		return
	sel.insert(pos, idx)


static func _sel_remove(sel: PackedInt32Array, idx: int) -> void:
	var pos := sel.bsearch(idx)
	if pos < sel.size() and sel[pos] == idx:
		sel.remove_at(pos)


static func _sel_has(sel: PackedInt32Array, idx: int) -> bool:
	var pos := sel.bsearch(idx)
	return pos < sel.size() and sel[pos] == idx


# ---- Queries ------------------------------------------------------------

func vertex_count() -> int:
	return current_polygon().size()


func edge_count() -> int:
	return _cache.edge_count()


func face_count() -> int:
	return _cache.face_count()


func edge_endpoints(e: int) -> Vector2i:
	return _cache.edge_endpoints(e)


func face_indices(f: int) -> Vector3i:
	return _cache.face_indices(f)


func is_outline_edge(e: int) -> bool:
	return _cache.is_outline_edge(e)


func supports_inner_edges() -> bool:
	# Global "Show edges" toggle: covers every layer edge regardless of
	# kind (Blender triangle side or Polygon-layer segment, outline or
	# diagonal). Available whenever the cache has any edges at all.
	return has_target() and _cache.edges.size() > 0


func current_selection() -> PackedInt32Array:
	match edit_mode:
		MODE_EDGE:
			return selected_edges
		MODE_FACE:
			return selected_faces
		_:
			return selected_vertices


func current_mode_size() -> int:
	match edit_mode:
		MODE_EDGE:
			return edge_count()
		MODE_FACE:
			return face_count()
		_:
			return vertex_count()


func has_selection() -> bool:
	return not current_selection().is_empty()


# ---- Selection ----------------------------------------------------------

func clear_selection() -> void:
	var sel := current_selection()
	if edit_mode == MODE_LAYER:
		# Layer mode: the selection unit is the layer set; clear it too.
		if sel.is_empty() and selected_layers.is_empty():
			return
		sel.clear()
		selected_layers = PackedInt32Array()
		state_changed.emit(HINT_SELECTION)
		return
	if sel.is_empty():
		return
	sel.clear()
	state_changed.emit(HINT_SELECTION)


func select_all() -> void:
	var sel := current_selection()
	sel.clear()
	var count := current_mode_size()
	for i in count:
		sel.push_back(i)  # 0..count-1 is naturally sorted
	state_changed.emit(HINT_SELECTION)


func invert_selection() -> void:
	var count := current_mode_size()
	var sel := current_selection()
	var inv := PackedInt32Array()
	for i in count:
		if not _sel_has(sel, i):
			inv.push_back(i)
	sel.clear()
	for v in inv:
		sel.push_back(v)  # inv was built in ascending order
	state_changed.emit(HINT_SELECTION)


func toggle_in_selection(index: int, additive: bool) -> void:
	if index < 0:
		return
	var sel := current_selection()
	if additive:
		if _sel_has(sel, index):
			_sel_remove(sel, index)
		else:
			_sel_insert(sel, index)
	else:
		sel.clear()
		sel.push_back(index)
	state_changed.emit(HINT_SELECTION)


func select_only(index: int) -> void:
	if index < 0:
		return
	var sel := current_selection()
	sel.clear()
	sel.push_back(index)
	state_changed.emit(HINT_SELECTION)


func add_to_selection(index: int) -> void:
	if index < 0:
		return
	var sel := current_selection()
	if _sel_has(sel, index):
		return
	_sel_insert(sel, index)
	state_changed.emit(HINT_SELECTION)


func set_selection_from(arr_in: PackedInt32Array) -> void:
	var sel := current_selection()
	sel.clear()
	if arr_in.is_empty():
		state_changed.emit(HINT_SELECTION)
		return
	# Dedup + sort the input before writing.
	var sorted_in: PackedInt32Array = arr_in.duplicate()
	sorted_in.sort()
	var last: int = sorted_in[0] - 1
	for v in sorted_in:
		if v != last:
			sel.push_back(v)
			last = v
	state_changed.emit(HINT_SELECTION)


# ---- Hover --------------------------------------------------------------

func set_hovered_vertex(i: int) -> void:
	if hovered_vertex == i:
		return
	hovered_vertex = i
	state_changed.emit(HINT_SELECTION)


func set_hovered_edge(i: int) -> void:
	if hovered_edge == i:
		return
	hovered_edge = i
	state_changed.emit(HINT_SELECTION)


func set_hovered_face(i: int) -> void:
	if hovered_face == i:
		return
	hovered_face = i
	state_changed.emit(HINT_SELECTION)


# ---- Implied vertex set -------------------------------------------------

func implied_vertex_set() -> PackedInt32Array:
	var n := vertex_count()
	var out := PackedInt32Array()
	var seen: Dictionary = {}
	match edit_mode:
		MODE_VERTEX, MODE_LAYER:
			for v in selected_vertices:
				var i: int = v
				if i >= 0 and i < n and not seen.has(i):
					seen[i] = true
					out.push_back(i)
		MODE_EDGE:
			for e in selected_edges:
				var idx: int = e
				if idx < 0 or idx >= edge_count():
					continue
				var ep := edge_endpoints(idx)
				for v in [ep.x, ep.y]:
					if v >= 0 and v < n and not seen.has(v):
						seen[v] = true
						out.push_back(v)
		MODE_FACE:
			for f in selected_faces:
				var idx: int = f
				if idx < 0 or idx >= face_count():
					continue
				var fi := face_indices(idx)
				for v in [fi.x, fi.y, fi.z]:
					if v >= 0 and v < n and not seen.has(v):
						seen[v] = true
						out.push_back(v)
	# Expand by pair-component closure so drag/nudge move whole pair chains
	# together. No-op when no pairs exist (early return inside component_of).
	if not pair_adjacency.is_empty():
		var expanded := VertexPairing.component_of(self, out)
		for v in expanded:
			if v >= 0 and v < n and not seen.has(v):
				seen[v] = true
				out.push_back(v)
	return out
