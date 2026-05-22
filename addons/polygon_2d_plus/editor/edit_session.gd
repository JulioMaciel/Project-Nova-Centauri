@tool
extends RefCounted

# Shared state for the PolyPlus editor: edited node, mode + selection sets,
# cached edge / face indices, snap and frame settings, undo_redo handle.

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
# Active layer changed (Tri↔Poly, or switched among Poly layers). Consumers
# refresh the mode-specific toolbar row and any layer-scoped affordances.
const HINT_ACTIVE_LAYER := &"active_layer"
# Poly-mode "insert vertex on edge hover" toggle changed. The canvas
# subscribes to refresh the ghost-vertex preview state.
const HINT_POLY_EDGE_INSERT := &"poly_edge_insert"

# Per-entry layer kind, parallel to `Polygon2D.polygons` once written out.
const LAYER_KIND_TRI := 0   # 3-vertex triangle belonging to the singleton Tri layer
const LAYER_KIND_POLY := 1  # N-vertex closed outline; one entry per Poly layer

# Active-layer index sentinel.
const ACTIVE_LAYER_TRI := -1   # the Tri layer is the active layer; values >= 0 index into `polygons` for a Poly layer

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2

const PREVIEW_NONE := 0
const PREVIEW_TRI := 1
const PREVIEW_TRI_E := 2
const PREVIEW_CUT := 3
const PREVIEW_PAINT := 4
const PREVIEW_PAINT_AVG := 5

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

var undo_redo: EditorUndoRedoManager = null
var shortcuts: RefCounted = null  # ShortcutRegistry, set by the plugin
var edited_node: Polygon2D = null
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
# Per-`polygons`-entry layer-kind tag (LAYER_KIND_TRI / LAYER_KIND_POLY).
# Resolves the 3-vertex ambiguity (a Poly layer that happens to be a triangle
# vs a real Tri-layer triangle). Persisted to `polygon2d_pp_layer_kind` meta.
var layer_kind: PackedByteArray = PackedByteArray()
# Active layer the editor is currently focused on.
#   ACTIVE_LAYER_TRI  → the Tri layer (the union of every Tri triangle).
#   >= 0              → index into `polygons` of the active Poly entry.
var active_layer_index: int = ACTIVE_LAYER_TRI
# Derived from `active_layer_index`. Kept around so existing consumers
# (canvas_view / main_screen / geometry_ops / preview_tools) that test
# `is_triangle_bag()` keep working until later stages move them to layer
# queries. `true` ⇔ active layer is the Tri layer.
var triangle_bag: bool = false
var vertex_magnet_enabled: bool = true
var recent_colors: Array[Color] = []  # most-recently-painted first, persisted to user://
# Poly-mode toggle: when on, the canvas previews a "ghost vertex" at the
# closest point on the active Poly layer's outline edges under the cursor,
# and an LMB click on the ghost inserts that vertex. Session-only state.
var poly_edge_insert_enabled: bool = false

# Locked vertices (per-node). Indices map to keys in this dict; values always
# true. Persisted to `polygon2d_pp_locked` metadata.
var locked_verts: Dictionary = {}

# Debounced selection-persistence bookkeeping. Each selection mutator bumps
# _save_pending_gen and schedules a SceneTreeTimer; only the timer for the
# latest gen actually writes the metadata, so a marquee drag only persists
# its final state.
var _save_pending_gen: int = 0

# Caches rebuilt on set_node / notify_polygon_mutated.
# Edges stored as flat pairs: edges[2*i], edges[2*i+1] are endpoints of edge i.
# Edges with index in [0, inner_edge_start) are outline; [inner_edge_start, end) are inner.
# Faces stored as flat triples: faces[3*i .. 3*i+2] are vertex indices of face i.
var edges: PackedInt32Array = PackedInt32Array()
var inner_edge_start: int = 0
var faces: PackedInt32Array = PackedInt32Array()
# Per-element provenance. `face_entry[f]` / `edge_entry[e]` is the
# `polygons` entry index that produced the face / edge. -1 if a shared edge
# can't be attributed to a single entry (defensive — vertex-ownership
# invariant should make sharing impossible). Stage 3 uses these for
# click-to-switch; Stage 4 will use them to gate per-layer ops.
var face_entry: PackedInt32Array = PackedInt32Array()
var edge_entry: PackedInt32Array = PackedInt32Array()


func _init(p_undo_redo: EditorUndoRedoManager) -> void:
	undo_redo = p_undo_redo
	_load_palette_from_disk()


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
	_save_palette_to_disk()
	state_changed.emit(HINT_RECENT_COLORS)


func _load_palette_from_disk() -> void:
	if not FileAccess.file_exists(RECENT_PALETTE_PATH):
		return
	var f := FileAccess.open(RECENT_PALETTE_PATH, FileAccess.READ)
	if f == null:
		return
	var text := f.get_as_text()
	f.close()
	var json := JSON.new()
	if json.parse(text) != OK:
		return
	var data: Variant = json.data
	if not (data is Dictionary):
		return
	var arr_in: Variant = (data as Dictionary).get("recent", [])
	if not (arr_in is Array):
		return
	recent_colors.clear()
	for item in arr_in as Array:
		if item is String:
			recent_colors.append(Color(item))


func _save_palette_to_disk() -> void:
	var f := FileAccess.open(RECENT_PALETTE_PATH, FileAccess.WRITE)
	if f == null:
		return
	var arr: Array = []
	for c in recent_colors:
		arr.append(c.to_html(true))
	f.store_string(JSON.stringify({"recent": arr}, "  "))
	f.close()


# ---- Mutators -----------------------------------------------------------

func set_node(node: Polygon2D) -> void:
	if edited_node == node:
		return
	edited_node = node
	selected_vertices.clear()
	selected_edges.clear()
	selected_faces.clear()
	hovered_vertex = -1
	hovered_edge = -1
	hovered_face = -1
	if preview_mode != PREVIEW_NONE:
		preview_mode = PREVIEW_NONE
		state_changed.emit(HINT_PREVIEW)
	_sync_mirror_from_node()
	_sync_triangle_bag_from_node()
	_sync_frame_size_from_node()
	_sync_locked_from_node()
	_rebuild_cache()
	_restore_selection_from_node()
	state_changed.emit(HINT_NODE)
	state_changed.emit(HINT_ACTIVE_LAYER)
	state_changed.emit(HINT_TRIANGLE_BAG)
	state_changed.emit(HINT_MIRROR)


func _sync_mirror_from_node() -> void:
	if edited_node == null:
		mirror_enabled = false
		mirror_axis_x = float(frame_size) * 0.5
		return
	if edited_node.has_meta("polygon2d_mirror_mode"):
		mirror_enabled = bool(edited_node.get_meta("polygon2d_mirror_mode"))
	else:
		mirror_enabled = false
	if edited_node.has_meta("polygon2d_mirror_axis_x"):
		mirror_axis_x = float(edited_node.get_meta("polygon2d_mirror_axis_x"))
	else:
		mirror_axis_x = float(frame_size) * 0.5


func _sync_triangle_bag_from_node() -> void:
	# Populates `layer_kind`, `active_layer_index`, and (derived) `triangle_bag`
	# from the node's metadata. Untagged nodes (no `polygon2d_pp_layer_kind`)
	# default to Tri-bag interpretation: every entry in `polygons` is treated
	# as a Tri triangle, and the active layer is the Tri layer. New project
	# default — no migration step for older flag schemes.
	layer_kind = PackedByteArray()
	active_layer_index = ACTIVE_LAYER_TRI
	if edited_node == null:
		triangle_bag = false
		return

	var polys: Array = edited_node.polygons
	var n_entries: int = polys.size()

	if edited_node.has_meta("polygon2d_pp_layer_kind"):
		# Explicit per-entry tag — trust verbatim, padding from any drift.
		var meta_kinds: Variant = edited_node.get_meta("polygon2d_pp_layer_kind")
		if meta_kinds is PackedByteArray:
			layer_kind = (meta_kinds as PackedByteArray).duplicate()
		while layer_kind.size() > n_entries:
			layer_kind.remove_at(layer_kind.size() - 1)
		while layer_kind.size() < n_entries:
			var i: int = layer_kind.size()
			var entry: Variant = polys[i]
			var is_tri: bool = entry is PackedInt32Array and (entry as PackedInt32Array).size() == 3
			layer_kind.append(LAYER_KIND_TRI if is_tri else LAYER_KIND_POLY)
	else:
		# Untagged data — every entry inferred by length. Three-vert entries
		# are Tri triangles, anything else is a Poly outline.
		for i in n_entries:
			var entry2: Variant = polys[i]
			var size: int = (entry2 as PackedInt32Array).size() if entry2 is PackedInt32Array else 0
			layer_kind.append(LAYER_KIND_TRI if size == 3 else LAYER_KIND_POLY)

	# Active-layer pick: explicit meta wins; otherwise default Tri.
	if edited_node.has_meta("polygon2d_pp_active_layer"):
		active_layer_index = int(edited_node.get_meta("polygon2d_pp_active_layer"))
		if active_layer_index >= n_entries:
			active_layer_index = ACTIVE_LAYER_TRI
		elif active_layer_index >= 0 and active_layer_index < layer_kind.size() and layer_kind[active_layer_index] != LAYER_KIND_POLY:
			active_layer_index = ACTIVE_LAYER_TRI
	else:
		active_layer_index = ACTIVE_LAYER_TRI

	_refresh_triangle_bag_from_active_layer()


func _refresh_triangle_bag_from_active_layer() -> void:
	# Backward-compat shim. Most consumers still call `is_triangle_bag()`;
	# until they migrate to layer queries, "the active layer is the Tri layer"
	# is treated as "Triangle Bag mode is on."
	triangle_bag = active_layer_index == ACTIVE_LAYER_TRI


func _sync_frame_size_from_node() -> void:
	if edited_node == null:
		return  # keep session-level value as the default for new nodes
	if not edited_node.has_meta("polygon2d_pp_frame_size"):
		return
	var saved: int = int(edited_node.get_meta("polygon2d_pp_frame_size"))
	if saved <= 0:
		return
	if saved != frame_size:
		_apply_frame_size(saved)


func set_mirror_enabled(enabled: bool) -> void:
	if edited_node == null:
		return
	if mirror_enabled == enabled:
		return
	var ur := undo_redo
	ur.create_action("PolyPlus: Toggle Mirror Mode")
	ur.add_do_method(edited_node, "set_meta", "polygon2d_mirror_mode", enabled)
	ur.add_undo_method(edited_node, "set_meta", "polygon2d_mirror_mode", mirror_enabled)
	ur.add_do_method(self, "_apply_mirror_state", enabled, mirror_axis_x)
	ur.add_undo_method(self, "_apply_mirror_state", mirror_enabled, mirror_axis_x)
	ur.commit_action()


func set_mirror_axis_x(axis_x: float) -> void:
	if edited_node == null:
		return
	if is_equal_approx(mirror_axis_x, axis_x):
		return
	var ur := undo_redo
	ur.create_action("PolyPlus: Set Mirror Axis X")
	ur.add_do_method(edited_node, "set_meta", "polygon2d_mirror_axis_x", axis_x)
	ur.add_undo_method(edited_node, "set_meta", "polygon2d_mirror_axis_x", mirror_axis_x)
	ur.add_do_method(self, "_apply_mirror_state", mirror_enabled, axis_x)
	ur.add_undo_method(self, "_apply_mirror_state", mirror_enabled, mirror_axis_x)
	ur.commit_action()


func _apply_mirror_state(enabled: bool, axis_x: float) -> void:
	# Called both via do and undo so the session state and button stay in sync.
	mirror_enabled = enabled
	mirror_axis_x = axis_x
	state_changed.emit(HINT_MIRROR)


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
	if is_triangle_preview and not is_triangle_bag():
		# Triangle placement / stitch / cut only apply to Triangle Bag nodes.
		mode = PREVIEW_NONE
	# Auto-switch to face mode for triangle previews (paint previews work in any mode).
	if is_triangle_preview and edit_mode != MODE_FACE:
		set_edit_mode(MODE_FACE)
	preview_mode = mode
	state_changed.emit(HINT_PREVIEW)
	state_changed.emit(HINT_SELECTION)


func is_triangle_bag() -> bool:
	return triangle_bag


# Pick a default active-layer index that matches what `enabled` used to mean
# under the per-node Triangle Bag toggle. Used to keep the legacy
# `set_triangle_bag` API working until Stage 2 replaces the UI.
func _default_active_for_bag_flag(enabled: bool) -> int:
	# Maps the legacy bag flag onto an active-layer index. The current
	# toolbar is going away in Stage 2, so this shim only has to keep the
	# old toggle behaving plausibly until then: bag-on → Tri, bag-off →
	# first Poly entry (or Tri if no Poly entry exists — effectively a no-op).
	if enabled:
		return ACTIVE_LAYER_TRI
	for i in layer_kind.size():
		if layer_kind[i] == LAYER_KIND_POLY:
			return i
	return ACTIVE_LAYER_TRI


func set_triangle_bag(enabled: bool) -> void:
	# Backward-compat entry point. Routes through `set_active_layer` so the
	# new layer model is always the source of truth; also writes the legacy
	# meta for one transition cycle (scenes saved by this build remain
	# readable by older builds until we drop the field outright).
	if edited_node == null:
		return
	if triangle_bag == enabled:
		return
	set_active_layer(_default_active_for_bag_flag(enabled))


# Canonical active-layer mutator. Wraps a single undo step that writes both
# the active-layer meta and the (legacy) Triangle Bag meta, and applies the
# state via `_apply_active_layer_state` on both branches so undo/redo keeps
# the toolbar and the session in sync.
func set_active_layer(new_index: int) -> void:
	if edited_node == null:
		return
	if active_layer_index == new_index:
		return
	var prev_index: int = active_layer_index
	var ur := undo_redo
	ur.create_action("PolyPlus: Switch Active Layer")
	ur.add_do_method(edited_node, "set_meta", "polygon2d_pp_active_layer", new_index)
	ur.add_undo_method(edited_node, "set_meta", "polygon2d_pp_active_layer", prev_index)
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
	_request_save_selection()


# ---- Layer creation -----------------------------------------------------

# Append a fresh Poly layer to the node and activate it. The new layer
# starts as a small equilateral starter triangle at the frame's centre so
# the user has something visible to drag/edit; without that the layer
# would be a zero-vertex shape with no canvas affordance to populate it.
# One undo step covers the polygon expansion, the polygons append, the
# layer_kind append, and the active-layer switch.
func add_poly_layer() -> void:
	if edited_node == null:
		return
	var old_polygon: PackedVector2Array = edited_node.polygon
	var old_polygons: Array = edited_node.polygons.duplicate(true)
	var old_kind: PackedByteArray = layer_kind.duplicate()
	var old_active: int = active_layer_index

	# Three starter vertices: small equilateral triangle around the frame
	# centre. Sized to roughly 1/6 of the frame so it's visible without
	# overlapping existing content too aggressively.
	var center := Vector2(float(frame_size) * 0.5, float(frame_size) * 0.5)
	var r: float = max(8.0, float(frame_size) * 0.16667)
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
	new_kind.append(LAYER_KIND_POLY)
	var new_active: int = new_polygons.size() - 1

	var ur := undo_redo
	ur.create_action("PolyPlus: Add Poly Layer")
	ur.add_do_property(edited_node, "polygon", new_polygon)
	ur.add_undo_property(edited_node, "polygon", old_polygon)
	ur.add_do_property(edited_node, "polygons", new_polygons)
	ur.add_undo_property(edited_node, "polygons", old_polygons)
	ur.add_do_method(edited_node, "set_meta", "polygon2d_pp_layer_kind", new_kind)
	ur.add_undo_method(edited_node, "set_meta", "polygon2d_pp_layer_kind", old_kind)
	ur.add_do_method(edited_node, "set_meta", "polygon2d_pp_active_layer", new_active)
	ur.add_undo_method(edited_node, "set_meta", "polygon2d_pp_active_layer", old_active)
	ur.add_do_method(self, "_apply_layer_arrays_state", new_kind, new_active)
	ur.add_undo_method(self, "_apply_layer_arrays_state", old_kind, old_active)
	ur.commit_action()


# Called from do/undo of add_poly_layer (and future layer mutators) so the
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
	_request_save_selection()


# ---- Layer queries -------------------------------------------------------

# Which `polygons` entry owns this face index. Returns -1 if the face index
# is out of range (which shouldn't happen after a successful hit-test).
func layer_for_face(face_idx: int) -> int:
	if face_idx < 0 or face_idx >= face_entry.size():
		return -1
	return face_entry[face_idx]


# Which `polygons` entry owns this edge index. Returns the first owning
# entry encountered during cache build (edges shared between layers — which
# the vertex-ownership invariant shouldn't allow — resolve to whichever was
# added first).
func layer_for_edge(edge_idx: int) -> int:
	if edge_idx < 0 or edge_idx >= edge_entry.size():
		return -1
	return edge_entry[edge_idx]


# All layers that reference this vertex. Under the vertex-ownership
# invariant this is always at most one entry (the one Poly outline /
# all-Tri-triangles set that owns it), but we return an Array so callers
# can defensively handle invariant violations.
func layers_for_vertex(v: int) -> Array[int]:
	var out: Array[int] = []
	if edited_node == null:
		return out
	var seen: Dictionary = {}
	var polys: Array = edited_node.polygons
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
# 3-vertex entries tagged as TRI collapse to ACTIVE_LAYER_TRI; Poly entries
# return their own polys index.
func entry_to_layer_index(entry_idx: int) -> int:
	if entry_idx < 0 or entry_idx >= layer_kind.size():
		return ACTIVE_LAYER_TRI
	if layer_kind[entry_idx] == LAYER_KIND_TRI:
		return ACTIVE_LAYER_TRI
	return entry_idx


# Returns the vertex indices that belong to the active layer:
#   active == TRI → union of every vertex referenced by any Tri-tagged entry.
#   active >=  0  → vertices referenced by that specific Poly entry.
# Used by drag-move / paint / nudge to gate edits to the active layer only,
# so the user can't accidentally mutate a non-active layer's geometry.
# When `edited_node` is null we return every vertex as a safe pass-through
# (callers that fall back to `current_layer_verts` will be no-ops anyway).
func current_layer_verts() -> PackedInt32Array:
	var out := PackedInt32Array()
	if edited_node == null:
		return out
	var polys: Array = edited_node.polygons
	var seen: Dictionary = {}
	if active_layer_index == ACTIVE_LAYER_TRI:
		for entry_idx in polys.size():
			if entry_idx >= layer_kind.size():
				continue
			if layer_kind[entry_idx] != LAYER_KIND_TRI:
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
	if edited_node == null:
		return false
	var polys: Array = edited_node.polygons
	if active_layer_index == ACTIVE_LAYER_TRI:
		for entry_idx in polys.size():
			if entry_idx >= layer_kind.size():
				continue
			if layer_kind[entry_idx] != LAYER_KIND_TRI:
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
	# Inner edges going off may invalidate selections of those edges; drop them.
	if not enabled and edit_mode == MODE_EDGE:
		var dropped := false
		var to_keep := PackedInt32Array()
		for e in selected_edges:
			if e < inner_edge_start:
				to_keep.push_back(e)
			else:
				dropped = true
		if dropped:
			selected_edges = to_keep  # already sorted (iterated in ascending order)
			_request_save_selection()
	state_changed.emit(HINT_SELECTION)


func set_frame_size(size: int) -> void:
	var clamped: int = max(1, size)
	if frame_size == clamped:
		return
	if edited_node == null:
		# No node loaded — just update session state so the next "Create new Polygon2D" uses it.
		_apply_frame_size(clamped)
		return
	var prev: int = frame_size
	var ur := undo_redo
	ur.create_action("PolyPlus: Set Frame Size")
	ur.add_do_method(edited_node, "set_meta", "polygon2d_pp_frame_size", clamped)
	ur.add_undo_method(edited_node, "set_meta", "polygon2d_pp_frame_size", prev)
	ur.add_do_method(self, "_apply_frame_size", clamped)
	ur.add_undo_method(self, "_apply_frame_size", prev)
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


# ---- Poly-layer outline mutators ----------------------------------------

# Insert a new vertex on the active Poly layer's outline at world position
# `world_pos`. The new vertex is spliced between `outline_idx_a` and
# `outline_idx_b` in the layer's outline list (which are the *outline*
# positions, not the global vertex indices). One undo step.
# Returns true on success, false otherwise (no active Poly layer, or the
# outline positions are out of range).
func insert_vertex_on_poly_edge(world_pos: Vector2, outline_idx_a: int) -> bool:
	if edited_node == null:
		return false
	if active_layer_index < 0:
		return false
	if active_layer_index >= layer_kind.size():
		return false
	if layer_kind[active_layer_index] != LAYER_KIND_POLY:
		return false
	var polys: Array = edited_node.polygons
	if active_layer_index >= polys.size():
		return false
	var entry: Variant = polys[active_layer_index]
	if not (entry is PackedInt32Array):
		return false
	var outline: PackedInt32Array = entry
	var sz: int = outline.size()
	if sz < 3 or outline_idx_a < 0 or outline_idx_a >= sz:
		return false

	var old_polygon: PackedVector2Array = edited_node.polygon
	var old_polygons: Array = polys.duplicate(true)
	var old_colors: PackedColorArray = edited_node.vertex_colors
	var old_uv: PackedVector2Array = edited_node.uv

	# Append the new vertex to `polygon` and inherit the default node color.
	var new_polygon: PackedVector2Array = old_polygon.duplicate()
	var new_vertex_idx: int = new_polygon.size()
	new_polygon.push_back(world_pos)

	# Mirror the addition into vertex_colors / uv so they remain aligned.
	var new_colors: PackedColorArray = old_colors.duplicate()
	while new_colors.size() < old_polygon.size():
		new_colors.push_back(edited_node.color)
	new_colors.push_back(edited_node.color)

	var new_uv: PackedVector2Array = old_uv.duplicate()
	if old_uv.size() > 0:
		while new_uv.size() < old_polygon.size():
			new_uv.push_back(Vector2.ZERO)
		new_uv.push_back(world_pos)

	# Splice the new outline position. Insert AFTER `outline_idx_a` so the
	# new vertex sits between idx_a and (idx_a+1) % sz.
	var new_outline: PackedInt32Array = outline.duplicate()
	new_outline.insert(outline_idx_a + 1, new_vertex_idx)
	var new_polygons: Array = old_polygons
	new_polygons[active_layer_index] = new_outline

	var ur := undo_redo
	ur.create_action("PolyPlus: Insert Vertex on Edge")
	ur.add_do_property(edited_node, "polygon", new_polygon)
	ur.add_undo_property(edited_node, "polygon", old_polygon)
	ur.add_do_property(edited_node, "polygons", new_polygons)
	ur.add_undo_property(edited_node, "polygons", old_polygons)
	if new_colors != old_colors:
		ur.add_do_property(edited_node, "vertex_colors", new_colors)
		ur.add_undo_property(edited_node, "vertex_colors", old_colors)
	if new_uv != old_uv:
		ur.add_do_property(edited_node, "uv", new_uv)
		ur.add_undo_property(edited_node, "uv", old_uv)
	ur.add_do_method(self, "notify_polygon_mutated")
	ur.add_undo_method(self, "notify_polygon_mutated")
	ur.commit_action()
	return true


# Remove `vertex_idx` from the active Poly layer's outline. Drops the vertex
# from `polygon` only if no other entry references it (vertex-ownership
# invariant should always hold, but we check defensively). Refuses if the
# active Poly layer would shrink below 3 vertices. One undo step.
func remove_vertex_from_poly_layer(vertex_idx: int) -> bool:
	if edited_node == null:
		return false
	if active_layer_index < 0:
		return false
	if active_layer_index >= layer_kind.size():
		return false
	if layer_kind[active_layer_index] != LAYER_KIND_POLY:
		return false
	var polys: Array = edited_node.polygons
	if active_layer_index >= polys.size():
		return false
	var entry: Variant = polys[active_layer_index]
	if not (entry is PackedInt32Array):
		return false
	var outline: PackedInt32Array = entry
	var pos: int = outline.find(vertex_idx)
	if pos < 0:
		return false
	if outline.size() <= 3:
		return false  # would degenerate the Poly layer

	var old_polygon: PackedVector2Array = edited_node.polygon
	var old_polygons: Array = polys.duplicate(true)
	var old_colors: PackedColorArray = edited_node.vertex_colors
	var old_uv: PackedVector2Array = edited_node.uv

	# Build the trimmed outline (vertex removed).
	var new_outline: PackedInt32Array = outline.duplicate()
	new_outline.remove_at(pos)
	var new_polygons: Array = old_polygons
	new_polygons[active_layer_index] = new_outline

	# Decide whether `vertex_idx` is now an orphan (no other entry references
	# it). If so, drop it from `polygon` / `vertex_colors` / `uv` and
	# re-index every entry that references later vertex slots.
	var still_referenced: bool = false
	for i in new_polygons.size():
		var e: Variant = new_polygons[i]
		if e is PackedInt32Array and (e as PackedInt32Array).has(vertex_idx):
			still_referenced = true
			break

	var new_polygon: PackedVector2Array = old_polygon
	var new_colors: PackedColorArray = old_colors
	var new_uv: PackedVector2Array = old_uv
	if not still_referenced:
		new_polygon = old_polygon.duplicate()
		new_polygon.remove_at(vertex_idx)
		new_colors = old_colors.duplicate()
		if vertex_idx < new_colors.size():
			new_colors.remove_at(vertex_idx)
		new_uv = old_uv.duplicate()
		if vertex_idx < new_uv.size():
			new_uv.remove_at(vertex_idx)
		for i in new_polygons.size():
			var e2: Variant = new_polygons[i]
			if not (e2 is PackedInt32Array):
				continue
			var remapped := PackedInt32Array()
			for vi in e2 as PackedInt32Array:
				remapped.push_back(vi - 1 if vi > vertex_idx else vi)
			new_polygons[i] = remapped

	var ur := undo_redo
	ur.create_action("PolyPlus: Remove Vertex")
	ur.add_do_property(edited_node, "polygons", new_polygons)
	ur.add_undo_property(edited_node, "polygons", old_polygons)
	if new_polygon != old_polygon:
		ur.add_do_property(edited_node, "polygon", new_polygon)
		ur.add_undo_property(edited_node, "polygon", old_polygon)
		ur.add_do_property(edited_node, "vertex_colors", new_colors)
		ur.add_undo_property(edited_node, "vertex_colors", old_colors)
		if new_uv != old_uv:
			ur.add_do_property(edited_node, "uv", new_uv)
			ur.add_undo_property(edited_node, "uv", old_uv)
	ur.add_do_method(self, "notify_polygon_mutated")
	ur.add_undo_method(self, "notify_polygon_mutated")
	ur.commit_action()
	return true


# ---- Vertex locking -----------------------------------------------------

func _sync_locked_from_node() -> void:
	locked_verts = {}
	if edited_node == null:
		return
	if not edited_node.has_meta("polygon2d_pp_locked"):
		return
	var arr: Variant = edited_node.get_meta("polygon2d_pp_locked")
	if arr is PackedInt32Array:
		for i in arr as PackedInt32Array:
			locked_verts[i] = true


func is_vertex_locked(i: int) -> bool:
	return locked_verts.has(i)


func has_any_unlocked_in(indices: PackedInt32Array) -> bool:
	for i in indices:
		if not locked_verts.has(i):
			return true
	return false


# Toggle the lock state of every index in `indices`. If any are unlocked,
# this locks them all; otherwise it unlocks them all. One undo step.
func toggle_locks(indices: PackedInt32Array) -> void:
	if edited_node == null or indices.is_empty():
		return
	var locking := has_any_unlocked_in(indices)
	var new_locked: Dictionary = locked_verts.duplicate()
	for i in indices:
		if locking:
			new_locked[i] = true
		else:
			new_locked.erase(i)
	var new_arr := PackedInt32Array()
	for k in new_locked.keys():
		new_arr.push_back(k)
	new_arr.sort()
	var prev_arr := PackedInt32Array()
	for k in locked_verts.keys():
		prev_arr.push_back(k)
	prev_arr.sort()
	var action_name := "PolyPlus: Lock Vertices" if locking else "PolyPlus: Unlock Vertices"
	var ur := undo_redo
	ur.create_action(action_name)
	ur.add_do_method(edited_node, "set_meta", "polygon2d_pp_locked", new_arr)
	ur.add_undo_method(edited_node, "set_meta", "polygon2d_pp_locked", prev_arr)
	ur.add_do_method(self, "_apply_locked_state", new_arr)
	ur.add_undo_method(self, "_apply_locked_state", prev_arr)
	ur.commit_action()


func _apply_locked_state(arr: PackedInt32Array) -> void:
	locked_verts = {}
	for i in arr:
		locked_verts[i] = true
	state_changed.emit(HINT_LOCKED)


# Filters out locked indices from a vertex set. Used by drag-move, nudge,
# and the delete handler so locked verts stay put.
func filter_out_locked(indices: PackedInt32Array) -> PackedInt32Array:
	if locked_verts.is_empty():
		return indices
	var out := PackedInt32Array()
	for i in indices:
		if not locked_verts.has(i):
			out.push_back(i)
	return out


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
	_request_save_selection()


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
	_request_save_selection()


# ---- Selection persistence ---------------------------------------------

func _restore_selection_from_node() -> void:
	if edited_node == null:
		return
	if edited_node.has_meta("polygon2d_pp_sel_v"):
		var arr_v: Variant = edited_node.get_meta("polygon2d_pp_sel_v")
		if arr_v is PackedInt32Array:
			selected_vertices = _filter_selection(arr_v, vertex_count())
			selected_vertices.sort()
	if edited_node.has_meta("polygon2d_pp_sel_e"):
		var arr_e: Variant = edited_node.get_meta("polygon2d_pp_sel_e")
		if arr_e is PackedInt32Array:
			selected_edges = _filter_selection(arr_e, edge_count())
			selected_edges.sort()
	if edited_node.has_meta("polygon2d_pp_sel_f"):
		var arr_f: Variant = edited_node.get_meta("polygon2d_pp_sel_f")
		if arr_f is PackedInt32Array:
			selected_faces = _filter_selection(arr_f, face_count())
			selected_faces.sort()


func _request_save_selection() -> void:
	if edited_node == null:
		return
	_save_pending_gen += 1
	var captured_gen: int = _save_pending_gen
	var tree := Engine.get_main_loop() as SceneTree
	if tree == null:
		return
	var timer: SceneTreeTimer = tree.create_timer(0.3)
	timer.timeout.connect(_try_save_selection.bind(captured_gen), CONNECT_ONE_SHOT)


func _try_save_selection(gen: int) -> void:
	# Only the most-recently-scheduled timer actually saves; older ones bail.
	if gen != _save_pending_gen:
		return
	if edited_node == null:
		return
	# Selection fields are already sorted PackedInt32Array, so store them as-is.
	edited_node.set_meta("polygon2d_pp_sel_v", selected_vertices)
	edited_node.set_meta("polygon2d_pp_sel_e", selected_edges)
	edited_node.set_meta("polygon2d_pp_sel_f", selected_faces)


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
func mirror_counterparts(indices: PackedInt32Array, tolerance: float = 1.0) -> Dictionary:
	var out: Dictionary = {}
	if not mirror_enabled or edited_node == null:
		return out
	var pts: PackedVector2Array = edited_node.polygon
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


func notify_polygon_mutated() -> void:
	# Realign layer_kind to whatever the new polygons array looks like:
	# preserve tags for entries that survived in place, length-infer for
	# any new tail entries. Ops that need precise per-index layer_kind
	# (e.g. Remove Tri removing from the middle) must rewrite layer_kind
	# inside their own undo step before calling notify_polygon_mutated.
	_sync_layer_kind_to_polygons()
	_rebuild_cache()
	# Drop any selection that references now-invalid indices.
	selected_vertices = _filter_selection(selected_vertices, vertex_count())
	selected_edges = _filter_selection(selected_edges, edge_count())
	selected_faces = _filter_selection(selected_faces, face_count())
	state_changed.emit(HINT_POLYGON_MUTATED)
	_request_save_selection()


# Realigns the session's `layer_kind` array to `edited_node.polygons.size()`.
# Entries up to the smaller of the two sizes keep their tag; any new tail
# entries are tagged by length (3-vert → Tri, else → Poly). The meta on the
# node is also rewritten so the next `set_node` reads the same tags.
func _sync_layer_kind_to_polygons() -> void:
	if edited_node == null:
		return
	var polys: Array = edited_node.polygons
	var new_kind := PackedByteArray()
	for i in polys.size():
		if i < layer_kind.size():
			new_kind.append(layer_kind[i])
		else:
			var entry: Variant = polys[i]
			var sz: int = (entry as PackedInt32Array).size() if entry is PackedInt32Array else 0
			new_kind.append(LAYER_KIND_TRI if sz == 3 else LAYER_KIND_POLY)
	if new_kind != layer_kind:
		layer_kind = new_kind
		edited_node.set_meta("polygon2d_pp_layer_kind", layer_kind)


# ---- Cache --------------------------------------------------------------

func _rebuild_cache() -> void:
	edges = PackedInt32Array()
	faces = PackedInt32Array()
	edge_entry = PackedInt32Array()
	face_entry = PackedInt32Array()
	inner_edge_start = 0
	if edited_node == null:
		return
	var pts: PackedVector2Array = edited_node.polygon
	var n: int = pts.size()
	if n < 2:
		return

	var polys: Array = edited_node.polygons
	if polys.is_empty():
		return  # nothing to render until at least one layer entry exists

	# Walk every entry in `polygons` and contribute its edges + faces. The
	# entry's `layer_kind` decides treatment: Tri entries are 3-vert
	# triangles; Poly entries are N-vert closed outlines that get
	# triangulated for face mode. Provenance is recorded alongside.
	var seen: Dictionary = {}
	for entry_idx in polys.size():
		var entry: Variant = polys[entry_idx]
		if not (entry is PackedInt32Array):
			continue
		var arr := entry as PackedInt32Array
		var sz: int = arr.size()
		var kind: int = LAYER_KIND_TRI
		if entry_idx < layer_kind.size():
			kind = layer_kind[entry_idx]

		if kind == LAYER_KIND_TRI:
			if sz != 3:
				continue
			var a: int = arr[0]
			var b: int = arr[1]
			var c: int = arr[2]
			if not _in_range(a, n) or not _in_range(b, n) or not _in_range(c, n):
				continue
			faces.push_back(a); faces.push_back(b); faces.push_back(c)
			face_entry.push_back(entry_idx)
			_add_edge_unique_with_entry(seen, a, b, entry_idx)
			_add_edge_unique_with_entry(seen, b, c, entry_idx)
			_add_edge_unique_with_entry(seen, c, a, entry_idx)
		else:  # LAYER_KIND_POLY — N-vertex closed outline
			if sz < 3:
				continue
			var all_ok: bool = true
			for vi in arr:
				if not _in_range(vi, n):
					all_ok = false
					break
			if not all_ok:
				continue
			# Outline edges (consecutive pairs, closing the loop).
			for i in sz:
				_add_edge_unique_with_entry(seen, arr[i], arr[(i + 1) % sz], entry_idx)
			# Triangulate the outline into face entries. `triangulate_polygon`
			# returns indices into the sub-point array we pass; remap back to
			# the global polygon's indices via `arr`.
			var sub_pts: PackedVector2Array = PackedVector2Array()
			for vi in arr:
				sub_pts.push_back(pts[vi])
			var sub_tri: PackedInt32Array = Geometry2D.triangulate_polygon(sub_pts)
			var k: int = 0
			while k + 2 < sub_tri.size():
				var ta: int = arr[sub_tri[k]]
				var tb: int = arr[sub_tri[k + 1]]
				var tc: int = arr[sub_tri[k + 2]]
				faces.push_back(ta); faces.push_back(tb); faces.push_back(tc)
				face_entry.push_back(entry_idx)
				_add_edge_unique_with_entry(seen, ta, tb, entry_idx)
				_add_edge_unique_with_entry(seen, tb, tc, entry_idx)
				_add_edge_unique_with_entry(seen, tc, ta, entry_idx)
				k += 3

	# inner_edge_start has no clean global meaning under the multi-layer
	# model (each Poly layer has its own outline/inner split). Stage 4 will
	# wire the Inner Edges toggle to operate on the active layer only; for
	# now keep it at 0 so the existing toggle is effectively neutralised.
	inner_edge_start = 0


func _add_edge_unique_with_entry(seen: Dictionary, a: int, b: int, entry_idx: int) -> void:
	# Wraps `_add_edge_unique` but also records the owning polygons-entry
	# index in `edge_entry` (parallel to the new pair appended to `edges`).
	var key := _edge_key(a, b)
	if seen.has(key):
		return
	seen[key] = true
	edges.push_back(a)
	edges.push_back(b)
	edge_entry.push_back(entry_idx)


func _add_edge_unique(seen: Dictionary, a: int, b: int) -> void:
	var key := _edge_key(a, b)
	if seen.has(key):
		return
	seen[key] = true
	edges.push_back(a)
	edges.push_back(b)


static func _edge_key(a: int, b: int) -> String:
	if a <= b:
		return "%d_%d" % [a, b]
	return "%d_%d" % [b, a]


static func _in_range(i: int, n: int) -> bool:
	return i >= 0 and i < n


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
	if edited_node == null:
		return 0
	return edited_node.polygon.size()


func edge_count() -> int:
	return edges.size() / 2


func face_count() -> int:
	return faces.size() / 3


func edge_endpoints(e: int) -> Vector2i:
	if e < 0 or e >= edge_count():
		return Vector2i(-1, -1)
	return Vector2i(edges[2 * e], edges[2 * e + 1])


func face_indices(f: int) -> Vector3i:
	if f < 0 or f >= face_count():
		return Vector3i(-1, -1, -1)
	return Vector3i(faces[3 * f], faces[3 * f + 1], faces[3 * f + 2])


func is_outline_edge(e: int) -> bool:
	return e >= 0 and e < inner_edge_start


func supports_inner_edges() -> bool:
	# Triangle Bag nodes have no outline/inner distinction; the toggle only matters
	# for outline-based polygons where inner = triangulation diagonals.
	if edited_node == null:
		return false
	return not triangle_bag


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
	_request_save_selection()


func select_all() -> void:
	var sel := current_selection()
	sel.clear()
	var count := current_mode_size()
	for i in count:
		sel.push_back(i)  # 0..count-1 is naturally sorted
	state_changed.emit(HINT_SELECTION)
	_request_save_selection()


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
	_request_save_selection()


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
	_request_save_selection()


func select_only(index: int) -> void:
	if index < 0:
		return
	var sel := current_selection()
	sel.clear()
	sel.push_back(index)
	state_changed.emit(HINT_SELECTION)
	_request_save_selection()


func add_to_selection(index: int) -> void:
	if index < 0:
		return
	var sel := current_selection()
	if _sel_has(sel, index):
		return
	_sel_insert(sel, index)
	state_changed.emit(HINT_SELECTION)
	_request_save_selection()


func set_selection_from(arr_in: PackedInt32Array) -> void:
	var sel := current_selection()
	sel.clear()
	if arr_in.is_empty():
		state_changed.emit(HINT_SELECTION)
		_request_save_selection()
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
	_request_save_selection()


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
