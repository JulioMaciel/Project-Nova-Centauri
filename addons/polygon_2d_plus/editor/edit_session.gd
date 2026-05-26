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
const MirrorNormalize := preload("res://addons/polygon_2d_plus/editor/mirror_normalize.gd")
const DebugRecorder := preload("res://addons/polygon_2d_plus/editor/debug_recorder.gd")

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
const HINT_RECENT_COLORS := &"recent_colors"
const HINT_POLYGON_MUTATED := &"polygon_mutated"
# Active layer changed (Blender↔Polygon, or switched among Polygon layers). Consumers
# refresh the mode-specific toolbar row and any layer-scoped affordances.
const HINT_ACTIVE_LAYER := &"active_layer"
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

# Per-entry layer kind, parallel to `Polygon2D.polygons` once written out.
const LAYER_KIND_BLENDER := 0   # 3-vertex triangle belonging to the singleton Blender layer
const LAYER_KIND_POLYGON := 1  # N-vertex closed outline; one entry per Polygon layer

# Active-layer index sentinel.
const ACTIVE_LAYER_BLENDER := -1   # the Blender layer is the active layer; values >= 0 index into `polygons` for a Polygon layer

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2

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
var snap_value: int = 1
var frame_size: int = DEFAULT_FRAME_SIZE
var hovered_vertex: int = -1
var hovered_edge: int = -1
var hovered_face: int = -1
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
# Active layer the editor is currently focused on.
#   ACTIVE_LAYER_BLENDER  → the Blender layer (the union of every free-drawn triangle).
#   >= 0              → index into `polygons` of the active Poly entry.
var active_layer_index: int = ACTIVE_LAYER_BLENDER
# Derived from `active_layer_index`. Kept around so existing consumers
# (canvas_view / main_screen / geometry_ops / preview_tools) that test
# `is_triangle_bag()` keep working until later stages move them to layer
# queries. `true` ⇔ active layer is the Blender layer.
var triangle_bag: bool = false
var vertex_magnet_enabled: bool = true
# When on, drag / nudge snap the FINAL vertex position to a grid multiple
# rather than snapping the cursor delta. Lets a vertex at (1, 1) on
# snap=4 land at (4, 4) instead of (5, 5).
var absolute_snap_enabled: bool = false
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

# Geometry cache rebuilt on set_resource / notify_polygon_mutated.
# All cache state lives in _cache (SessionCache); queries delegate to it.
var _cache: RefCounted  # SessionCache


func _init(p_undo_redo: EditorUndoRedoManager) -> void:
	undo_redo = p_undo_redo
	_cache = SessionCache.new()
	recent_colors = PaletteStorage.load_from_disk(RECENT_PALETTE_PATH)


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
	layer_kind = _derive_layer_kind_from_resource()
	_refresh_triangle_bag_from_active_layer()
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
	mirror_axis_x = float(edited_resource.mirror_axis_x)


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
		skip_undo: bool = false) -> void:
	SessionUndoOps.stage_polygons_change(edited_resource, ur, new_polygons, old_polygons, new_kind, old_kind, skip_undo)


func _refresh_triangle_bag_from_active_layer() -> void:
	# Backward-compat shim. Most consumers still call `is_triangle_bag()`;
	# until they migrate to layer queries, "the active layer is the Blender layer"
	# is treated as "Triangle Bag mode is on."
	triangle_bag = active_layer_index == ACTIVE_LAYER_BLENDER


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
		current_default_color())
	var new_polygon: PackedVector2Array = result.polygon
	var new_colors: PackedColorArray = result.vertex_colors
	var new_uv: PackedVector2Array = result.uv
	var new_polygons: Array = result.polygons
	var new_kind: PackedByteArray = result.layer_kind
	stage_polygon_change(ur, new_polygon, cur_polygon, skip_undo)
	if new_colors != cur_colors:
		stage_vertex_colors_change(ur, new_colors, cur_colors, skip_undo)
	if cur_uv.size() > 0 and new_uv != cur_uv:
		stage_uv_change(ur, new_uv, cur_uv, skip_undo)
	stage_polygons_change(ur, new_polygons, cur_polygons, new_kind, cur_kind, skip_undo)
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
	if active_layer_index == ACTIVE_LAYER_BLENDER:
		return ACTIVE_LAYER_BLENDER
	if active_layer_index < 0 or active_layer_index >= entry_remap.size():
		return ACTIVE_LAYER_BLENDER
	var ni: int = entry_remap[active_layer_index]
	if ni < 0 or ni >= new_polygons.size():
		return ACTIVE_LAYER_BLENDER
	# If the remapped entry happens to be a Blender-tagged triangle, the
	# editor's active-layer model collapses it to ACTIVE_LAYER_BLENDER.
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
	if mode != MODE_VERTEX and mode != MODE_EDGE and mode != MODE_FACE:
		return
	edit_mode = mode
	hovered_vertex = -1
	hovered_edge = -1
	hovered_face = -1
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
	var is_triangle_preview := mode == PREVIEW_TRI or mode == PREVIEW_TRI_E or mode == PREVIEW_CUT
	# Triangle placement / stitch / cut only apply to the Blender layer —
	# auto-switch instead of cancelling so the toolbar button always works.
	if is_triangle_preview and has_target() and not is_triangle_bag():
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
	# state (triangle_bag shim, cache, selections) stay in lockstep. The
	# selection sets are reset rather than just filtered — indices that
	# remained in range but referenced elements of the previous layer would
	# otherwise read as "selected" against the new layer's element set.
	active_layer_index = new_index
	_refresh_triangle_bag_from_active_layer()
	_rebuild_cache()
	selected_vertices = PackedInt32Array()
	selected_edges = PackedInt32Array()
	selected_faces = PackedInt32Array()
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
func add_polygon_layer(center_override: Vector2 = Vector2.INF,
		radius_override: float = -1.0) -> void:
	if not has_target():
		return
	var old_polygon: PackedVector2Array = current_polygon()
	var old_polygons: Array = current_polygons().duplicate(true)
	var old_kind: PackedByteArray = layer_kind.duplicate()
	var old_active: int = active_layer_index

	var center: Vector2 = center_override
	if center_override.x == INF:
		center = Vector2(float(frame_size) * 0.5, float(frame_size) * 0.5)
	var r: float = radius_override
	if r < 0.0:
		r = max(8.0, float(frame_size) * 0.16667)
	var v0 := center + Vector2(0.0, -r)
	var v1 := center + Vector2(r * 0.866, r * 0.5)
	var v2 := center + Vector2(-r * 0.866, r * 0.5)

	var new_polygon: PackedVector2Array = old_polygon.duplicate()
	var base: int = new_polygon.size()
	new_polygon.push_back(v0)
	new_polygon.push_back(v1)
	new_polygon.push_back(v2)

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
	stage_polygons_change(ur, new_polygons, old_polygons, new_kind, old_kind)
	ur.add_do_method(self, "_apply_layer_arrays_state", new_kind, new_active)
	ur.add_undo_method(self, "_apply_layer_arrays_state", old_kind, old_active)
	ur.commit_action()
	# Mirror-normalize follow-up: when Mirror Mode is on, fold a mirrored
	# counterpart entry into the same undo step via MERGE_ALL.
	if mirror_enabled:
		notify_polygon_mutated(action_name)


# Reorder a Polygon layer entry in the flat polygons array. Drops `from_flat_idx`
# above `to_flat_idx` (target shifts down to accommodate). Both indices must
# point to LAYER_KIND_POLYGON entries; Blender entries always render first and
# aren't reorderable from the panel.
func reorder_polygon_layer(from_flat_idx: int, to_flat_idx: int) -> void:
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
	var insert_at: int = to_flat_idx - 1 if from_flat_idx < to_flat_idx else to_flat_idx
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
func _apply_layer_arrays_state(new_kind: PackedByteArray, new_active: int) -> void:
	layer_kind = new_kind.duplicate()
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
		return ACTIVE_LAYER_BLENDER
	return entry_idx


# Returns the vertex indices that belong to the active layer:
#   active == TRI → union of every vertex referenced by any Tri-tagged entry.
#   active >=  0  → vertices referenced by that specific Poly entry.
# Used by drag-move / paint / nudge to gate edits to the active layer only,
# so the user can't accidentally mutate a non-active layer's geometry.
func current_layer_verts() -> PackedInt32Array:
	var out := PackedInt32Array()
	if not has_target():
		return out
	var polys: Array = current_polygons()
	var seen: Dictionary = {}
	if active_layer_index == ACTIVE_LAYER_BLENDER:
		for entry_idx in polys.size():
			if entry_idx >= layer_kind.size():
				continue
			if layer_kind[entry_idx] != LAYER_KIND_BLENDER:
				continue
			var entry: Variant = polys[entry_idx]
			if not (entry is PackedInt32Array):
				continue
			for vi in entry as PackedInt32Array:
				if not seen.has(vi):
					seen[vi] = true
					out.push_back(vi)
	elif active_layer_index >= 0 and active_layer_index < polys.size():
		var entry2: Variant = polys[active_layer_index]
		if entry2 is PackedInt32Array:
			for vi in entry2 as PackedInt32Array:
				if not seen.has(vi):
					seen[vi] = true
					out.push_back(vi)
	out.sort()
	return out


# Convenience predicate. Stage 4 gates drag / paint / nudge through this so
# operations silently skip vertices that belong to other layers.
func is_vertex_in_active_layer(v: int) -> bool:
	if not has_target():
		return false
	var polys: Array = current_polygons()
	if active_layer_index == ACTIVE_LAYER_BLENDER:
		for entry_idx in polys.size():
			if entry_idx >= layer_kind.size():
				continue
			if layer_kind[entry_idx] != LAYER_KIND_BLENDER:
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
		_apply_frame_size(clamped)
		return
	var prev: int = frame_size
	var ur := undo_redo
	ur.create_action("PolyPlus: Set Frame Size")
	ur.add_do_property(edited_resource, "frame_size", clamped)
	ur.add_undo_property(edited_resource, "frame_size", prev)
	ur.add_do_method(edited_resource, "emit_changed")
	ur.add_undo_method(edited_resource, "emit_changed")
	ur.add_do_method(self, "_apply_frame_size", clamped)
	ur.add_undo_method(self, "_apply_frame_size", prev)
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


# ---- Cache --------------------------------------------------------------

func _rebuild_cache() -> void:
	if not has_target():
		_cache.rebuild(PackedVector2Array(), [], PackedByteArray())
		return
	_cache.rebuild(current_polygon(), current_polygons(), layer_kind)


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
		MODE_VERTEX:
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
	return out
