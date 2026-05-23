@tool
extends Control

# Canvas with manual pan/zoom/grid/frame draw + selection/marquee/drag input.
# Mirrors the Control + Transform2D pattern used by Godot's Polygon2DEditor
# (editor/scene/2d/polygon_2d_editor_plugin.cpp:1440+).

const Marquee := preload("res://addons/polygon_2d_plus/editor/tools/marquee.gd")
const DragMove := preload("res://addons/polygon_2d_plus/editor/tools/drag_move.gd")
const NudgeTool := preload("res://addons/polygon_2d_plus/editor/tools/nudge.gd")
const PreviewTools := preload("res://addons/polygon_2d_plus/editor/tools/preview_tools.gd")
const PaintTools := preload("res://addons/polygon_2d_plus/editor/tools/paint_tools.gd")
const GeometryOps := preload("res://addons/polygon_2d_plus/editor/tools/geometry_ops.gd")
const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")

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

const PREVIEW_GHOST_FILL := Color(0.3, 0.7, 1.0, 0.25)
const PREVIEW_GHOST_OUTLINE := Color(0.3, 0.7, 1.0, 0.95)
const PREVIEW_GHOST_OUTLINE_WIDTH := 2.0
const PREVIEW_CUT_LINE_COLOR := Color(1.0, 0.6, 0.2, 0.95)
const PREVIEW_CUT_LINE_WIDTH := 2.5

const BG_COLOR := Color(0.16, 0.16, 0.18, 1.0)
const GRID_COLOR := Color(1.0, 1.0, 1.0, 0.06)
const GRID_MAJOR_COLOR := Color(1.0, 1.0, 1.0, 0.14)
const GRID_AXIS_COLOR := Color(1.0, 1.0, 1.0, 0.28)
const FRAME_COLOR := Color(1.0, 0.4, 0.7, 1.0)
const FRAME_WIDTH := 1.5
const MIRROR_AXIS_COLOR := Color(1.0, 0.4, 0.7, 0.55)
const MIRROR_AXIS_WIDTH := 1.0
const MMB_PAN_THRESHOLD := 3.0
const MAGNET_HIT_RADIUS_PX := 6.0
const MAGNET_RING_COLOR := Color(1.0, 0.85, 0.2, 0.95)
const MAGNET_RING_WIDTH := 2.0

# User-customizable element styles. Defaults live here as constants and
# are also written into Godot's EditorSettings (registered in plugin.gd)
# so the editor UI exposes a color picker / range editor for each one.
# Anything read through `_setting_*` falls back to the matching default
# constant if the setting hasn't been registered yet (e.g. during the
# very first frame after enabling the plugin).
const SETTING_PREFIX := "polygon_2d_plus/"

const KEY_EDGE_COLOR := SETTING_PREFIX + "edges/color"
const KEY_EDGE_WIDTH := SETTING_PREFIX + "edges/width"
const KEY_EDGE_HOVER_COLOR := SETTING_PREFIX + "edges/hover_color"
const KEY_EDGE_HOVER_WIDTH := SETTING_PREFIX + "edges/hover_width"
const KEY_EDGE_SELECT_COLOR := SETTING_PREFIX + "edges/select_color"
const KEY_EDGE_SELECT_WIDTH := SETTING_PREFIX + "edges/select_width"
const KEY_VERTEX_COLOR := SETTING_PREFIX + "vertices/color"
const KEY_VERTEX_HOVER_COLOR := SETTING_PREFIX + "vertices/hover_color"
const KEY_VERTEX_SELECT_COLOR := SETTING_PREFIX + "vertices/select_color"
const KEY_VERTEX_RADIUS := SETTING_PREFIX + "vertices/radius"
const KEY_FACE_HOVER_COLOR := SETTING_PREFIX + "faces/hover_color"
const KEY_FACE_SELECT_COLOR := SETTING_PREFIX + "faces/select_color"
const KEY_LAYER_OUTLINE_COLOR := SETTING_PREFIX + "layers/outline_color"
const KEY_LAYER_OUTLINE_WIDTH := SETTING_PREFIX + "layers/outline_width"

const EDGE_DEFAULT_COLOR := Color(0.0, 0.0, 0.0, 0.85)
const EDGE_DEFAULT_WIDTH := 1.0
const EDGE_HOVER_DEFAULT_COLOR := Color(1.0, 0.55, 0.15, 1.0)
const EDGE_HOVER_DEFAULT_WIDTH := 4.0
const EDGE_SELECT_DEFAULT_COLOR := Color(0.3, 0.7, 1.0, 1.0)
const EDGE_SELECT_DEFAULT_WIDTH := 5.0
const VERTEX_DEFAULT_COLOR := Color(0.7, 0.85, 1.0, 0.75)
const VERTEX_HOVER_DEFAULT_COLOR := Color(1.0, 0.55, 0.15, 1.0)
const VERTEX_SELECT_DEFAULT_COLOR := Color(0.3, 0.7, 1.0, 1.0)
const VERTEX_DEFAULT_RADIUS := 2.5
const FACE_HOVER_DEFAULT_COLOR := Color(1.0, 0.55, 0.15, 0.32)
const FACE_SELECT_DEFAULT_COLOR := Color(0.3, 0.7, 1.0, 0.45)
const LAYER_OUTLINE_DEFAULT_COLOR := Color(1.0, 0.4, 0.7, 1.0)
const LAYER_OUTLINE_DEFAULT_WIDTH := 1.5

const EDGE_NON_ACTIVE_ALPHA := 0.35

# Locked-vertex tint stays a fixed constant; locking is not user-themed.
const VERTEX_LOCKED_COLOR := Color(0.45, 0.45, 0.5, 0.95)
# Marquee selection rectangle uses the vertex-select default as its
# "selection" accent so the marquee reads as a selection affordance.
const MARQUEE_FILL_ALPHA := 0.15

const VERTEX_HIT_RADIUS_PX := 10.0
const EDGE_HIT_RADIUS_PX := 8.0
const ZOOM_MIN := 0.1
const ZOOM_MAX := 64.0
const ZOOM_STEP := 1.25

var _session: RefCounted = null

var _view_offset: Vector2 = Vector2.ZERO
var _view_zoom: float = 4.0
var _view_initialized: bool = false

var _mmb_pressed: bool = false
var _mmb_press_pos: Vector2 = Vector2.ZERO
var _mmb_panning: bool = false
var _pan_start_offset: Vector2 = Vector2.ZERO

# Space-to-pan: Space held → LMB-drag pans the view instead of selecting / marqueeing.
var _space_held: bool = false
var _space_panning: bool = false
var _space_pan_press_pos: Vector2 = Vector2.ZERO

var _live_picker_panel: PopupPanel = null
var _live_picker_target: PackedInt32Array = PackedInt32Array()
var _live_picker_snapshot: PackedColorArray = PackedColorArray()
var _ribbon_picker_panel: PopupPanel = null

# Magnet-snap transient state during drag
var _magnet_target: int = -1

# Hit-test cache: cursor position + most recent mode-specific hit. Skips a full
# vertex/edge/face scan when the cursor barely moved since the previous tick.
var _hit_cache_pos: Vector2 = Vector2(INF, INF)
var _hit_cache_result: int = -1

# Per-node view cache: NodePath → {offset: Vector2, zoom: float}. Memory-only;
# resets when the plugin reloads (intentional — view state is too volatile).
var _view_cache: Dictionary = {}

# Empty-state overlay (Control children, not draw_string)
const _EMPTY_ACTION_NONE := 0
const _EMPTY_ACTION_CREATE := 1
const _EMPTY_ACTION_INITIALIZE := 2
var _empty_overlay: PanelContainer = null
var _empty_label: Label = null
var _empty_button: Button = null
var _empty_action_mode: int = _EMPTY_ACTION_NONE

var _marquee: RefCounted = null
var _drag_move: RefCounted = null
var _alt_step_index: int = 0

# LMB-press transient state.
var _press_active: bool = false
var _pressed_index: int = -1
var _press_pos: Vector2 = Vector2.ZERO
var _press_shift: bool = false

# Poly-mode edge-insert ghost (Stage 5). Computed on hover when the toggle
# is on and the active layer is a Poly entry; an LMB on the ghost inserts a
# new vertex into the active Polygon layer's outline.
var _edge_insert_valid: bool = false
var _edge_insert_world: Vector2 = Vector2.ZERO
var _edge_insert_outline_idx: int = -1
const EDGE_INSERT_HIT_RADIUS_PX := 12.0

# Preview-tool transient state (cursor target + validity per current mode).
var _preview_cursor_world: Vector2 = Vector2.ZERO
var _preview_hit_edge: int = -1
var _preview_hit_face: int = -1
var _preview_cut_edge_k: int = 0
var _preview_valid: bool = false

# Last seen mouse position (used by paint preview to hit-test at commit time).
var _last_mouse_screen: Vector2 = Vector2.ZERO


func _init() -> void:
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_ALL
	_marquee = Marquee.new()
	_drag_move = DragMove.new()


func _ready() -> void:
	_build_empty_overlay()
	call_deferred("_recenter_view")
	call_deferred("_refresh_empty_overlay")
	# Repaint when the user edits any polygon_2d_plus/* color or width in EditorSettings.
	var es := EditorInterface.get_editor_settings()
	if es != null and not es.settings_changed.is_connected(_on_editor_settings_changed):
		es.settings_changed.connect(_on_editor_settings_changed)


func _on_editor_settings_changed() -> void:
	queue_redraw()


func _build_empty_overlay() -> void:
	_empty_overlay = PanelContainer.new()
	_empty_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_empty_overlay.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	# Centered in the parent (us) without stretching.
	_empty_overlay.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_empty_overlay.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	add_child(_empty_overlay)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	_empty_overlay.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 10)
	margin.add_child(vbox)

	_empty_label = Label.new()
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.85))
	vbox.add_child(_empty_label)

	_empty_button = Button.new()
	_empty_button.pressed.connect(_on_empty_action_pressed)
	vbox.add_child(_empty_button)


func _refresh_empty_overlay() -> void:
	if _empty_overlay == null:
		return
	if _session == null:
		_empty_overlay.visible = false
		return
	if not _session.has_target():
		_empty_overlay.visible = true
		_empty_label.text = "No PolyPlus art loaded."
		_empty_button.text = "Click a .tres in the FileSystem tab"
		_empty_action_mode = _EMPTY_ACTION_CREATE
	elif _session.vertex_count() == 0:
		_empty_overlay.visible = true
		_empty_label.text = "This Polygon2D has no vertices yet."
		_empty_button.text = "Initialize with default triangle"
		_empty_action_mode = _EMPTY_ACTION_INITIALIZE
	else:
		_empty_overlay.visible = false
		_empty_action_mode = _EMPTY_ACTION_NONE


func _on_empty_action_pressed() -> void:
	match _empty_action_mode:
		_EMPTY_ACTION_CREATE:
			_create_new_polygon2d()
		_EMPTY_ACTION_INITIALIZE:
			_initialize_default_triangle()


func _create_new_polygon2d() -> void:
	if _session == null:
		return
	var scene_root: Node = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		push_warning("[PolyPlus] No edited scene; cannot create a Polygon2D.")
		return
	var selection := EditorInterface.get_selection().get_selected_nodes()
	var parent: Node = selection[0] if not selection.is_empty() else scene_root
	var new_node := Polygon2D.new()
	new_node.name = "Polygon2D"
	var frame: float = float(_session.frame_size)
	new_node.polygon = GeometryOps.default_triangle_pts(Vector2(frame, frame) * 0.5)
	var ur: EditorUndoRedoManager = _session.undo_redo
	ur.create_action("PolyPlus: Create Polygon2D")
	ur.add_do_method(parent, "add_child", new_node)
	ur.add_do_method(new_node, "set_owner", scene_root)
	ur.add_do_reference(new_node)
	ur.add_undo_method(parent, "remove_child", new_node)
	ur.commit_action()
	# Auto-load happens through the plugin's selection_changed handler.
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(new_node)


func _initialize_default_triangle() -> void:
	if _session == null or not _session.has_target():
		return
	var frame: float = float(_session.frame_size)
	var new_pts: PackedVector2Array = GeometryOps.default_triangle_pts(Vector2(frame, frame) * 0.5)
	var old_pts: PackedVector2Array = _session.current_polygon()
	var old_polygons: Array = _session.current_polygons()
	var new_polys: Array = [PackedInt32Array([0, 1, 2])] if _session.triangle_bag else old_polygons
	var ur: EditorUndoRedoManager = _session.undo_redo
	ur.create_action("PolyPlus: Initialize Triangle")
	_session.stage_polygon_change(ur, new_pts, old_pts)
	if _session.triangle_bag:
		var new_kind: PackedByteArray = PackedByteArray([_session.LAYER_KIND_BLENDER])
		_session.stage_polygons_change(ur, new_polys, old_polygons, new_kind, _session.layer_kind)
	ur.commit_action()
	_session.notify_polygon_mutated()


func bind(session: RefCounted) -> void:
	if _session == session:
		return
	_unwire_session()
	_session = session
	_wire_session()
	_refresh_empty_overlay()
	queue_redraw()


func _wire_session() -> void:
	if _session == null:
		return
	if not _session.state_changed.is_connected(_on_session_state_changed):
		_session.state_changed.connect(_on_session_state_changed)


func _unwire_session() -> void:
	if _session == null:
		return
	if _session.state_changed.is_connected(_on_session_state_changed):
		_session.state_changed.disconnect(_on_session_state_changed)


# Single dispatch into the existing per-hint handlers + the redraw / overlay /
# hit-cache fan-out the old per-signal wiring did.
func _on_session_state_changed(hint: StringName) -> void:
	match hint:
		&"node":
			_on_node_changed()
		&"selection":
			queue_redraw()
		&"mode":
			_on_mode_changed(_session.edit_mode)
		&"snap":
			_on_snap_changed(_session.snap_step())
		&"frame_size":
			_on_frame_changed(_session.frame_size)
		&"inner_edges":
			_on_inner_edges_changed(_session.show_inner_edges)
		&"preview":
			_on_preview_changed(_session.preview_mode)
		&"locked":
			queue_redraw()
		&"polygon_mutated":
			queue_redraw()
			_refresh_empty_overlay()
			_invalidate_hit_cache()


func _on_node_changed() -> void:
	_press_active = false
	_pressed_index = -1
	_marquee.release()
	_drag_move.end()
	_invalidate_hit_cache()
	# Try to restore the previous view for this target; fall back to recenter.
	var key: String = _view_cache_key()
	if key != "" and _view_cache.has(key):
		var saved: Dictionary = _view_cache[key]
		_view_offset = saved.get("offset", Vector2.ZERO)
		_view_zoom = saved.get("zoom", _view_zoom)
		_view_initialized = true
	else:
		_view_initialized = false
		call_deferred("_recenter_view")
	_refresh_empty_overlay()
	queue_redraw()


# Stable identifier for view-state caching — the resource path of the
# PolyPlusArt currently being edited, falling back to its instance id
# for an as-yet-unsaved resource.
func _view_cache_key() -> String:
	if _session == null or _session.edited_resource == null:
		return ""
	var rp: String = _session.edited_resource.resource_path
	return rp if rp != "" else "(unsaved-resource:%d)" % _session.edited_resource.get_instance_id()


func _save_view_state() -> void:
	if _session == null or not _session.has_target():
		return
	var key: String = _view_cache_key()
	if key == "":
		return
	_view_cache[key] = {
		"offset": _view_offset, "zoom": _view_zoom,
	}


func _on_mode_changed(_mode: int) -> void:
	# Cancel any in-flight press/drag/marquee when switching modes.
	_press_active = false
	_pressed_index = -1
	_marquee.release()
	if _drag_move.active:
		# Bail out cleanly: restore original geometry, no undo.
		if _session != null and _session.has_target():
			_session.write_polygon_preview(_drag_move.original_pts.duplicate())
		_drag_move.end()
	_invalidate_hit_cache()
	queue_redraw()


func _on_snap_changed(_step: int) -> void:
	queue_redraw()


func _on_frame_changed(_size: int) -> void:
	queue_redraw()


func _on_inner_edges_changed(_enabled: bool) -> void:
	queue_redraw()


func _on_preview_changed(_mode: int) -> void:
	# Cancel any in-flight LMB / drag / marquee when preview mode changes.
	_press_active = false
	_pressed_index = -1
	_marquee.release()
	if _drag_move.active:
		if _session != null and _session.has_target():
			_session.write_polygon_preview(_drag_move.original_pts.duplicate())
		_drag_move.end()
	_preview_hit_edge = -1
	_preview_hit_face = -1
	_preview_valid = false
	queue_redraw()


# ---- Transform helpers --------------------------------------------------

func _world_to_screen(p: Vector2) -> Vector2:
	return (p - _view_offset) * _view_zoom


func _screen_to_world(p: Vector2) -> Vector2:
	return p / _view_zoom + _view_offset


func _recenter_view() -> void:
	var s := size
	if s.x <= 0 or s.y <= 0:
		return
	var frame: float = float(_session.frame_size) if _session != null else 128.0
	var center := Vector2(frame, frame) * 0.5
	_view_offset = center - (s / _view_zoom) * 0.5
	_view_initialized = true
	_save_view_state()
	queue_redraw()


func _zoom_to_fit() -> void:
	if _session == null or not _session.has_target():
		_recenter_view()
		return
	var pts: PackedVector2Array = _session.current_polygon()
	if pts.size() < 2:
		_recenter_view()
		return
	var bbox := Rect2(pts[0], Vector2.ZERO)
	for p in pts:
		bbox = bbox.expand(p)
	if bbox.size.x <= 0.0 or bbox.size.y <= 0.0:
		_recenter_view()
		return
	var s := size
	if s.x <= 0 or s.y <= 0:
		return
	var margin: float = 0.85  # leave ~15% padding around the bbox
	var zoom_x: float = (s.x / bbox.size.x) * margin
	var zoom_y: float = (s.y / bbox.size.y) * margin
	_view_zoom = clamp(min(zoom_x, zoom_y), ZOOM_MIN, ZOOM_MAX)
	var center := bbox.position + bbox.size * 0.5
	_view_offset = center - (s / _view_zoom) * 0.5
	_view_initialized = true
	_save_view_state()
	queue_redraw()


# ---- Drawing ------------------------------------------------------------

func _draw() -> void:
	var s := size
	draw_rect(Rect2(Vector2.ZERO, s), BG_COLOR, true)

	_draw_grid()
	_draw_axes()
	_draw_frame()
	if _session != null and _session.has_target():
		_draw_polygon_fill()
		_draw_polygon_layer_outlines()
		_draw_face_highlights()
		_draw_edges()
		_draw_vertices()
		_draw_preview()
		_draw_edge_insert_ghost()
	_draw_magnet_ring()
	_draw_marquee()


func _draw_grid() -> void:
	const MIN_PX_BETWEEN_LINES := 6.0
	const MAJOR_MULTIPLE := 8
	# Base step = the snap value; auto-bump (×2) until lines are visibly spaced.
	var snap: int = max(1, _session.snap_step() if _session != null else 1)
	var step: int = snap
	while float(step) * _view_zoom < MIN_PX_BETWEEN_LINES:
		step *= 2
	# Major lines drawn at a fixed multiple of the visible step.
	var major_step: int = step * MAJOR_MULTIPLE

	var s := size
	var top_left_world := _screen_to_world(Vector2.ZERO)
	var bottom_right_world := _screen_to_world(s)

	var x0: int = int(floor(top_left_world.x / step)) * step
	var x1: int = int(ceil(bottom_right_world.x / step)) * step
	var y0: int = int(floor(top_left_world.y / step)) * step
	var y1: int = int(ceil(bottom_right_world.y / step)) * step

	var x := x0
	while x <= x1:
		var col: Color = GRID_MAJOR_COLOR if x % major_step == 0 else GRID_COLOR
		var screen_x: float = _world_to_screen(Vector2(x, 0)).x
		draw_line(Vector2(screen_x, 0), Vector2(screen_x, s.y), col, 1.0)
		x += step

	var y := y0
	while y <= y1:
		var col2: Color = GRID_MAJOR_COLOR if y % major_step == 0 else GRID_COLOR
		var screen_y: float = _world_to_screen(Vector2(0, y)).y
		draw_line(Vector2(0, screen_y), Vector2(s.x, screen_y), col2, 1.0)
		y += step


func _draw_axes() -> void:
	var s := size
	var origin := _world_to_screen(Vector2.ZERO)
	if origin.y >= 0 and origin.y <= s.y:
		draw_line(Vector2(0, origin.y), Vector2(s.x, origin.y), GRID_AXIS_COLOR, 1.0)
	if origin.x >= 0 and origin.x <= s.x:
		draw_line(Vector2(origin.x, 0), Vector2(origin.x, s.y), GRID_AXIS_COLOR, 1.0)


func _draw_frame() -> void:
	var frame: float = float(_session.frame_size) if _session != null else 128.0
	var tl := _world_to_screen(Vector2.ZERO)
	var br := _world_to_screen(Vector2(frame, frame))
	draw_rect(Rect2(tl, br - tl), FRAME_COLOR, false, FRAME_WIDTH)
	# Mirror axis indicator: vertical line at mirror_axis_x when mirror mode is on.
	if _session != null and _session.mirror_enabled:
		var axis_x: float = float(_session.mirror_axis_x)
		var screen_x: float = _world_to_screen(Vector2(axis_x, 0)).x
		var s := size
		if screen_x >= 0 and screen_x <= s.x:
			draw_line(Vector2(screen_x, 0), Vector2(screen_x, s.y),
				MIRROR_AXIS_COLOR, MIRROR_AXIS_WIDTH)


func _draw_polygon_fill() -> void:
	# Render the polygon fill the same way Godot's Polygon2D itself would —
	# triangulated, with per-vertex colors.
	var pts: PackedVector2Array = _session.current_polygon()
	if pts.size() < 3:
		return
	var colors := _build_vertex_colors(pts.size())
	var face_count: int = _session.face_count()
	for f in face_count:
		var fi: Vector3i = _session.face_indices(f)
		if fi.x < 0 or fi.y < 0 or fi.z < 0:
			continue
		var tri := PackedVector2Array([
			_world_to_screen(pts[fi.x]),
			_world_to_screen(pts[fi.y]),
			_world_to_screen(pts[fi.z]),
		])
		var tri_colors := PackedColorArray([colors[fi.x], colors[fi.y], colors[fi.z]])
		draw_polygon(tri, tri_colors)


# Per-Polygon-layer outline ring. Walks every LAYER_KIND_POLYGON entry and
# strokes its closed outline as a single polyline, independent of edit mode
# and of the "Show edges" toggle (which gates the per-edge render). Color
# and width come from EditorSettings polygon_2d_plus/layers/outline_*.
# Non-active Polygon layers render dimmed (alpha × EDGE_NON_ACTIVE_ALPHA),
# matching the dimming applied to edges and vertices.
func _draw_polygon_layer_outlines() -> void:
	var pts: PackedVector2Array = _session.current_polygon()
	if pts.is_empty():
		return
	var polys: Array = _session.current_polygons()
	var kinds: PackedByteArray = _session.layer_kind
	var active: int = _session.active_layer_index
	var base_color: Color = _setting_color(KEY_LAYER_OUTLINE_COLOR, LAYER_OUTLINE_DEFAULT_COLOR)
	var width: float = _setting_float(KEY_LAYER_OUTLINE_WIDTH, LAYER_OUTLINE_DEFAULT_WIDTH)
	var dim_color := Color(base_color.r, base_color.g, base_color.b, base_color.a * EDGE_NON_ACTIVE_ALPHA)
	for i in polys.size():
		if i >= kinds.size() or kinds[i] != _session.LAYER_KIND_POLYGON:
			continue
		var outline: PackedInt32Array = polys[i]
		var sz: int = outline.size()
		if sz < 3:
			continue
		var loop := PackedVector2Array()
		loop.resize(sz + 1)
		for k in sz:
			var vi: int = outline[k]
			if vi < 0 or vi >= pts.size():
				loop = PackedVector2Array()
				break
			loop[k] = _world_to_screen(pts[vi])
		if loop.is_empty():
			continue
		loop[sz] = loop[0]
		draw_polyline(loop, base_color if i == active else dim_color, width)


func _setting_color(key: String, fallback: Color) -> Color:
	var es := EditorInterface.get_editor_settings()
	if es != null and es.has_setting(key):
		return es.get_setting(key)
	return fallback


func _setting_float(key: String, fallback: float) -> float:
	var es := EditorInterface.get_editor_settings()
	if es != null and es.has_setting(key):
		return float(es.get_setting(key))
	return fallback


func _draw_face_highlights() -> void:
	if _session.edit_mode != MODE_FACE:
		return
	var pts: PackedVector2Array = _session.current_polygon()
	var face_count: int = _session.face_count()
	# Selection is intrinsically active-layer only (per-mode selections clear
	# on layer switch). Hover previews any face under the cursor regardless
	# of layer — clicking it switches the active layer and then selects it,
	# so previewing the target across layers is the correct affordance.
	for f in face_count:
		var fi: Vector3i = _session.face_indices(f)
		var is_sel: bool = _session.selected_faces.has(f)
		var is_hov: bool = _session.hovered_face == f
		if not is_sel and not is_hov:
			continue
		var tri := PackedVector2Array([
			_world_to_screen(pts[fi.x]),
			_world_to_screen(pts[fi.y]),
			_world_to_screen(pts[fi.z]),
		])
		var col := _setting_color(KEY_FACE_SELECT_COLOR, FACE_SELECT_DEFAULT_COLOR) if is_sel else _setting_color(KEY_FACE_HOVER_COLOR, FACE_HOVER_DEFAULT_COLOR)
		var fill_colors := PackedColorArray([col, col, col])
		draw_polygon(tri, fill_colors)


func _draw_edges() -> void:
	# Global "Show edges" toggle (the button still named "Show inner edges"
	# for historical reasons, but it now gates every layer edge regardless
	# of layer kind or outline/inner). Toggle on → every edge from every
	# layer renders with the user's edge color + width. Toggle off → only
	# selection / hover overlays render (edge mode only), so the user can
	# still see what they've grabbed without canvas clutter.
	var pts: PackedVector2Array = _session.current_polygon()
	var edge_count: int = _session.edge_count()
	if pts.is_empty() or edge_count == 0:
		return
	var show_edges: bool = _session.show_inner_edges
	var active_layer: int = _session.active_layer_index
	var edge_mode_active: bool = _session.edit_mode == MODE_EDGE
	var sel_edges: PackedInt32Array = _session.selected_edges if edge_mode_active else PackedInt32Array()
	var hov_edge: int = _session.hovered_edge if edge_mode_active else -1
	var base_color: Color = _setting_color(KEY_EDGE_COLOR, EDGE_DEFAULT_COLOR)
	var base_width: float = _setting_float(KEY_EDGE_WIDTH, EDGE_DEFAULT_WIDTH)
	var hover_color: Color = _setting_color(KEY_EDGE_HOVER_COLOR, EDGE_HOVER_DEFAULT_COLOR)
	var hover_width: float = _setting_float(KEY_EDGE_HOVER_WIDTH, EDGE_HOVER_DEFAULT_WIDTH)
	var select_color: Color = _setting_color(KEY_EDGE_SELECT_COLOR, EDGE_SELECT_DEFAULT_COLOR)
	var select_width: float = _setting_float(KEY_EDGE_SELECT_WIDTH, EDGE_SELECT_DEFAULT_WIDTH)

	for e in edge_count:
		var ep: Vector2i = _session.edge_endpoints(e)
		var a := _world_to_screen(pts[ep.x])
		var b := _world_to_screen(pts[ep.y])
		var owner_layer: int = _session.entry_to_layer_index(_session.layer_for_edge(e))
		var on_active: bool = owner_layer == active_layer
		# Selection / hover overlays always render (so a grabbed edge stays
		# visible even when the global show toggle is off). Hover previews
		# any edge under the cursor — clicking a non-active edge switches
		# the active layer and then selects it, so the preview must be
		# visible across layers.
		if sel_edges.has(e) and on_active:
			draw_line(a, b, select_color, select_width)
		elif hov_edge == e:
			draw_line(a, b, hover_color, hover_width)
		elif show_edges:
			var col := base_color if on_active else Color(base_color.r, base_color.g, base_color.b, base_color.a * EDGE_NON_ACTIVE_ALPHA)
			draw_line(a, b, col, base_width)


func _draw_vertices() -> void:
	# Vertex dots are only an affordance for vertex mode; hide them in edge / face modes
	# to keep the canvas uncluttered.
	if _session.edit_mode != MODE_VERTEX:
		return
	var pts: PackedVector2Array = _session.current_polygon()
	var selected: PackedInt32Array = _session.selected_vertices
	var hovered: int = _session.hovered_vertex
	# Precompute active-layer membership once. `current_layer_verts()` is
	# sorted, so bsearch is O(log n) per check — cheaper than calling
	# `is_vertex_in_active_layer` per vertex (which scans the polys array).
	var active_verts: PackedInt32Array = _session.current_layer_verts()
	var base_color: Color = _setting_color(KEY_VERTEX_COLOR, VERTEX_DEFAULT_COLOR)
	var hover_color: Color = _setting_color(KEY_VERTEX_HOVER_COLOR, VERTEX_HOVER_DEFAULT_COLOR)
	var select_color: Color = _setting_color(KEY_VERTEX_SELECT_COLOR, VERTEX_SELECT_DEFAULT_COLOR)
	var base_radius: float = _setting_float(KEY_VERTEX_RADIUS, VERTEX_DEFAULT_RADIUS)
	for i in pts.size():
		var p := _world_to_screen(pts[i])
		var is_sel: bool = selected.has(i)
		var is_hov: bool = hovered == i
		var is_locked: bool = _session.is_vertex_locked(i)
		# Vertex on a non-active layer renders dimmer; selection / hover
		# highlights only apply to active-layer verts (the user can't
		# select / drag a non-active vertex without first switching layer).
		var pos_in: int = active_verts.bsearch(i)
		var on_active: bool = pos_in < active_verts.size() and active_verts[pos_in] == i
		var color: Color
		if is_locked:
			color = VERTEX_LOCKED_COLOR
		elif is_sel and on_active:
			color = select_color
		else:
			color = base_color
		if not on_active:
			color = Color(color.r, color.g, color.b, color.a * 0.35)
		var radius := base_radius + (2.0 if (is_sel and on_active) else 0.0)
		# Hover ring renders on any layer's vertex — clicking previews into
		# a layer-switch + select, so the preview affordance is cross-layer.
		if is_hov:
			draw_circle(p, radius + 3.0, hover_color, false)
		draw_circle(p, radius, color)
		if is_locked:
			# Tiny black inset to read clearly as "locked" even against a light fill.
			draw_circle(p, max(1.0, radius - 1.5), Color(0, 0, 0, 0.85))


func _draw_preview() -> void:
	if _session == null or _session.preview_mode == PREVIEW_NONE:
		return
	if not _preview_valid:
		return
	match _session.preview_mode:
		PREVIEW_TRI:
			var tri_world: PackedVector2Array = PreviewTools.tri_vertices(
				_preview_cursor_world, _session.preview_size)
			_draw_ghost_triangle(tri_world)
		PREVIEW_TRI_E:
			var ghost: PackedVector2Array = PreviewTools.stitch_ghost(
				_session, _preview_hit_edge, _preview_cursor_world)
			if ghost.size() == 3:
				_draw_ghost_triangle(ghost)
		PREVIEW_CUT:
			var line: PackedVector2Array = PreviewTools.cut_ghost_line(
				_session, _preview_hit_face, _preview_cut_edge_k, _session.preview_cut_t)
			if line.size() == 2:
				var a := _world_to_screen(line[0])
				var b := _world_to_screen(line[1])
				draw_line(a, b, PREVIEW_CUT_LINE_COLOR, PREVIEW_CUT_LINE_WIDTH)
				draw_circle(b, 4.0, PREVIEW_CUT_LINE_COLOR)
		PREVIEW_SUBDIVIDE:
			if _preview_hit_edge < 0 or _preview_hit_edge >= _session.edge_count():
				return
			var ep: Vector2i = _session.edge_endpoints(_preview_hit_edge)
			var pts: PackedVector2Array = _session.current_polygon()
			if ep.x < 0 or ep.y < 0 or ep.x >= pts.size() or ep.y >= pts.size():
				return
			var mid_world: Vector2 = (pts[ep.x] + pts[ep.y]) * 0.5
			var mid_screen: Vector2 = _world_to_screen(mid_world)
			draw_circle(mid_screen, 5.5, Color(0, 0, 0, 0.85), false)
			draw_circle(mid_screen, 5.0, PREVIEW_GHOST_OUTLINE)


func _draw_ghost_triangle(world_pts: PackedVector2Array) -> void:
	var screen_pts := PackedVector2Array()
	screen_pts.resize(3)
	for i in 3:
		screen_pts[i] = _world_to_screen(world_pts[i])
	var fill_colors := PackedColorArray([PREVIEW_GHOST_FILL, PREVIEW_GHOST_FILL, PREVIEW_GHOST_FILL])
	draw_polygon(screen_pts, fill_colors)
	for i in 3:
		draw_line(screen_pts[i], screen_pts[(i + 1) % 3], PREVIEW_GHOST_OUTLINE, PREVIEW_GHOST_OUTLINE_WIDTH)


func _draw_magnet_ring() -> void:
	if not _drag_move.active or _magnet_target < 0:
		return
	if _session == null or not _session.has_target():
		return
	var pts: PackedVector2Array = _session.current_polygon()
	if _magnet_target >= pts.size():
		return
	var p: Vector2 = _world_to_screen(pts[_magnet_target])
	draw_arc(p, MAGNET_HIT_RADIUS_PX, 0, TAU, 32, MAGNET_RING_COLOR, MAGNET_RING_WIDTH, true)


func _draw_marquee() -> void:
	if not _marquee.is_dragging():
		return
	var r: Rect2 = _marquee.rect()
	# Tint the marquee with the current mode's select color so the
	# overlay matches the elements it will select.
	var accent: Color
	match _session.edit_mode if _session != null else MODE_VERTEX:
		MODE_EDGE:
			accent = _setting_color(KEY_EDGE_SELECT_COLOR, EDGE_SELECT_DEFAULT_COLOR)
		MODE_FACE:
			accent = _setting_color(KEY_FACE_SELECT_COLOR, FACE_SELECT_DEFAULT_COLOR)
		_:
			accent = _setting_color(KEY_VERTEX_SELECT_COLOR, VERTEX_SELECT_DEFAULT_COLOR)
	var fill := accent
	fill.a = MARQUEE_FILL_ALPHA
	draw_rect(r, fill, true)
	draw_rect(r, accent, false, 1.0)


func _build_vertex_colors(n: int) -> PackedColorArray:
	var colors := PackedColorArray()
	colors.resize(n)
	var vc: PackedColorArray = _session.current_vertex_colors()
	var default_color: Color = _session.current_default_color()
	for i in n:
		colors[i] = vc[i] if i < vc.size() else default_color
	return colors


# ---- Hit testing --------------------------------------------------------

func _hit_test_vertex(screen_pos: Vector2) -> int:
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var best := -1
	var best_dist := VERTEX_HIT_RADIUS_PX
	for i in pts.size():
		var v_screen := _world_to_screen(pts[i])
		var d := screen_pos.distance_to(v_screen)
		if d < best_dist:
			best_dist = d
			best = i
	return best


func _hit_test_edge(screen_pos: Vector2) -> int:
	# Hit-testing is independent of the global show-edges toggle: edge mode
	# users are actively reaching for edges, so they remain clickable even
	# when the visual lines are hidden.
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var best := -1
	var best_dist := EDGE_HIT_RADIUS_PX
	var ec: int = _session.edge_count()
	for e in ec:
		var ep: Vector2i = _session.edge_endpoints(e)
		var a := _world_to_screen(pts[ep.x])
		var b := _world_to_screen(pts[ep.y])
		var d := _point_to_segment_distance(screen_pos, a, b)
		if d < best_dist:
			best_dist = d
			best = e
	return best


func _hit_test_face(screen_pos: Vector2) -> int:
	if _session == null or not _session.has_target():
		return -1
	var pts: PackedVector2Array = _session.current_polygon()
	var fc: int = _session.face_count()
	for f in fc:
		var fi: Vector3i = _session.face_indices(f)
		var a := _world_to_screen(pts[fi.x])
		var b := _world_to_screen(pts[fi.y])
		var c := _world_to_screen(pts[fi.z])
		if Geometry2D.is_point_in_polygon(screen_pos, PackedVector2Array([a, b, c])):
			return f
	return -1


func _hit_test_for_mode(screen_pos: Vector2) -> int:
	# Tiny cache to skip a full scan when the cursor barely moved. Invalidated
	# whenever mode / node / polygon changes (see _invalidate_hit_cache callers).
	if screen_pos.distance_squared_to(_hit_cache_pos) < 1.0:
		return _hit_cache_result
	_hit_cache_pos = screen_pos
	match _session.edit_mode:
		MODE_EDGE:
			_hit_cache_result = _hit_test_edge(screen_pos)
		MODE_FACE:
			_hit_cache_result = _hit_test_face(screen_pos)
		_:
			_hit_cache_result = _hit_test_vertex(screen_pos)
	return _hit_cache_result


func _invalidate_hit_cache() -> void:
	_hit_cache_pos = Vector2(INF, INF)
	_hit_cache_result = -1


static func _point_to_segment_distance(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var ab_len_sq := ab.length_squared()
	if ab_len_sq <= 0.0001:
		return p.distance_to(a)
	var t: float = clamp((p - a).dot(ab) / ab_len_sq, 0.0, 1.0)
	return p.distance_to(a + ab * t)


# ---- Marquee selection --------------------------------------------------

func _marquee_hits() -> PackedInt32Array:
	# Returns the indices (sorted ascending) of elements fully inside the marquee
	# in the active mode.
	var hits := PackedInt32Array()
	if _session == null or not _session.has_target():
		return hits
	var rect: Rect2 = _marquee.rect()
	var pts: PackedVector2Array = _session.current_polygon()
	match _session.edit_mode:
		MODE_VERTEX:
			for i in pts.size():
				if rect.has_point(_world_to_screen(pts[i])):
					hits.push_back(i)
		MODE_EDGE:
			var ec: int = _session.edge_count()
			for e in ec:
				var ep: Vector2i = _session.edge_endpoints(e)
				if rect.has_point(_world_to_screen(pts[ep.x])) and rect.has_point(_world_to_screen(pts[ep.y])):
					hits.push_back(e)
		MODE_FACE:
			var fc: int = _session.face_count()
			for f in fc:
				var fi: Vector3i = _session.face_indices(f)
				if (rect.has_point(_world_to_screen(pts[fi.x]))
					and rect.has_point(_world_to_screen(pts[fi.y]))
					and rect.has_point(_world_to_screen(pts[fi.z]))):
					hits.push_back(f)
	return hits


func _apply_marquee_selection() -> void:
	var hits: PackedInt32Array = _marquee_hits()
	# Union the marquee base + new hits. set_selection_from dedups + sorts.
	var combined := PackedInt32Array()
	if _marquee.additive:
		for k in _marquee.base_selection:
			combined.push_back(k)
	for k in hits:
		combined.push_back(k)
	_session.set_selection_from(combined)


# ---- Drag-move pipeline -------------------------------------------------

func _begin_drag_from_press() -> void:
	if _session == null or not _session.has_target() or _pressed_index < 0:
		return
	# If the pressed item isn't in the current selection, replace selection
	# with just it (or add to it with Shift). Then drag the implied vertex set.
	var sel: PackedInt32Array = _session.current_selection()
	if not sel.has(_pressed_index):
		if _press_shift:
			_session.add_to_selection(_pressed_index)
		else:
			_session.select_only(_pressed_index)
	_drag_move.begin(_session.current_polygon(), _press_pos)


func _apply_drag_move(screen_pos: Vector2) -> void:
	if not _drag_move.active or not _session.has_target():
		return
	_drag_move.update(screen_pos)
	var delta_screen: Vector2 = _drag_move.current_screen - _drag_move.press_screen
	var delta_world: Vector2 = delta_screen / _view_zoom
	var step: float = float(_session.snap_step())
	var absolute_snap: bool = _session.absolute_snap_enabled
	# Absolute mode snaps the FINAL position per-vertex below, so leave the
	# delta raw here; legacy mode snaps the delta to a multiple of step.
	if step > 0.0 and not absolute_snap:
		delta_world.x = round(delta_world.x / step) * step
		delta_world.y = round(delta_world.y / step) * step
	# Shift constrains the delta direction to the nearest 45° / cardinal angle.
	if Input.is_key_pressed(KEY_SHIFT):
		var len_sq: float = delta_world.length_squared()
		if len_sq > 0.0:
			var len_w: float = sqrt(len_sq)
			var angle: float = atan2(delta_world.y, delta_world.x)
			var step_rad: float = PI / 4.0
			var snapped: float = round(angle / step_rad) * step_rad
			delta_world = Vector2(cos(snapped), sin(snapped)) * len_w
	var indices: PackedInt32Array = _session.filter_out_locked(_session.implied_vertex_set())
	# Gate to the active layer so a drag never mutates a non-active layer's
	# verts (the implied set could contain stale indices left over from a
	# pre-switch selection, or from selection items that happen to live on
	# another layer). Empty result here aborts the drag silently.
	indices = _filter_to_active_layer(indices)
	if indices.is_empty():
		return
	var new_pts: PackedVector2Array = _drag_move.original_pts.duplicate()

	# Magnet snap: if the cursor is within MAGNET_HIT_RADIUS_PX of an existing
	# vertex outside the implied set, override delta_world so the cursor lands
	# exactly on that vertex. The override outranks grid snap.
	_magnet_target = -1
	if _session.vertex_magnet_enabled:
		var ignore: Dictionary = {}
		for i in indices:
			ignore[i] = true
		var threshold_world: float = MAGNET_HIT_RADIUS_PX / _view_zoom
		var cursor_world: Vector2 = _screen_to_world(_drag_move.current_screen)
		var best: int = -1
		var best_dist: float = threshold_world
		var pts_now: PackedVector2Array = _drag_move.original_pts
		for j in pts_now.size():
			if ignore.has(j):
				continue
			var d: float = pts_now[j].distance_to(cursor_world)
			if d < best_dist:
				best_dist = d
				best = j
		if best >= 0:
			var press_world: Vector2 = _screen_to_world(_drag_move.press_screen)
			delta_world = pts_now[best] - press_world
			_magnet_target = best

	# Sort for deterministic mirror processing (lower index acts as primary).
	var sorted: Array = []
	for i in indices:
		sorted.append(i)
	sorted.sort()
	# Snapshot lookup: counterparts are paired to the at-drag-start positions,
	# not the live preview that this tick is about to overwrite.
	var counterparts: Dictionary = _session.mirror_counterparts(indices, 1.0, _drag_move.original_pts)
	var processed: Dictionary = {}
	var mirror_delta := Vector2(-delta_world.x, delta_world.y)
	for i in sorted:
		if processed.has(i):
			continue
		new_pts[i] = _snap_to_grid_if_absolute(_drag_move.original_pts[i] + delta_world, step, absolute_snap)
		processed[i] = true
		var m: int = int(counterparts.get(i, -1))
		if m >= 0 and m != i and not processed.has(m):
			new_pts[m] = _snap_to_grid_if_absolute(_drag_move.original_pts[m] + mirror_delta, step, absolute_snap)
			processed[m] = true

	_session.write_polygon_preview(new_pts)
	queue_redraw()


static func _snap_to_grid_if_absolute(p: Vector2, step: float, absolute: bool) -> Vector2:
	if not absolute or step <= 0.0:
		return p
	return Vector2(round(p.x / step) * step, round(p.y / step) * step)


func _commit_drag_move() -> void:
	if not _drag_move.active:
		return
	var current_pts: PackedVector2Array = _session.current_polygon()
	if current_pts != _drag_move.original_pts:
		var ur: EditorUndoRedoManager = _session.undo_redo
		var action_name := _drag_action_name()
		ur.create_action(action_name)
		_session.stage_polygon_change(ur, current_pts, _drag_move.original_pts)
		ur.commit_action()
		_session.notify_polygon_mutated()
	_drag_move.end()


func _drag_action_name() -> String:
	match _session.edit_mode:
		MODE_EDGE:
			return "PolyPlus: Move Edges"
		MODE_FACE:
			return "PolyPlus: Move Faces"
		_:
			return "PolyPlus: Move Vertices"


# ---- Input --------------------------------------------------------------

func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouse:
		_last_mouse_screen = (event as InputEventMouse).position
	if event is InputEventMouseButton:
		_handle_mouse_button(event)
	elif event is InputEventMouseMotion:
		_handle_mouse_motion(event)
	elif event is InputEventKey:
		# Track Space as a held modifier for the Space-pan affordance.
		if (event as InputEventKey).keycode == KEY_SPACE and not (event as InputEventKey).echo:
			_space_held = event.pressed
			if not event.pressed and _space_panning:
				_space_panning = false
				_save_view_state()
			accept_event()
			return
		if _handle_key(event):
			accept_event()


func _handle_mouse_button(event: InputEventMouseButton) -> void:
	# In preview mode, intercept LMB (commit) and wheel (adjust). MMB still pans.
	if _session != null and _session.preview_mode != PREVIEW_NONE:
		if event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			grab_focus()
			_update_preview(event.position)
			_commit_preview()
			accept_event()
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			if _session.preview_mode == PREVIEW_TRI:
				_session.adjust_preview_size(true)
				accept_event()
				return
			if _session.preview_mode == PREVIEW_CUT:
				_session.adjust_preview_cut_t(true)
				accept_event()
				return
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			if _session.preview_mode == PREVIEW_TRI:
				_session.adjust_preview_size(false)
				accept_event()
				return
			if _session.preview_mode == PREVIEW_CUT:
				_session.adjust_preview_cut_t(false)
				accept_event()
				return
		# MMB pan + other events fall through.

	if event.button_index == MOUSE_BUTTON_MIDDLE:
		if event.pressed:
			# Modifier+MMB opens a colour picker; plain MMB starts pan/paint tracking.
			if event.ctrl_pressed:
				_open_live_picker(event.position)
				accept_event()
				return
			if event.alt_pressed:
				_open_ribbon_picker(event.position)
				accept_event()
				return
			_mmb_pressed = true
			_mmb_press_pos = event.position
			_mmb_panning = false
			_pan_start_offset = _view_offset
		else:
			# Click without exceeding pan threshold → instant paint with ribbon color.
			if _mmb_pressed and not _mmb_panning:
				_mmb_instant_paint(event.position)
			elif _mmb_panning:
				_save_view_state()
			_mmb_pressed = false
			_mmb_panning = false
		accept_event()
		return

	if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
		_zoom_at(event.position, ZOOM_STEP)
		accept_event()
		return
	if event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
		_zoom_at(event.position, 1.0 / ZOOM_STEP)
		accept_event()
		return

	if event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			grab_focus()
			# Edge-insert mode commits a new vertex when the ghost is valid
			# under the cursor — short-circuits the normal selection flow.
			if _edge_insert_valid and _session != null:
				_session.insert_vertex_on_poly_edge(_edge_insert_world, _edge_insert_outline_idx)
				_edge_insert_valid = false
				queue_redraw()
				accept_event()
				return
			_on_lmb_press(event.position, event.shift_pressed)
		else:
			_on_lmb_release(event.position)
		accept_event()
		return

	if event.button_index == MOUSE_BUTTON_RIGHT and event.pressed:
		# Poly-mode RMB on a hovered vertex deletes it. Press on a vertex of
		# another layer first switches to that layer (does not delete).
		grab_focus()
		if _try_rmb_delete_vertex(event.position):
			accept_event()
			return


func _on_lmb_press(pos: Vector2, shift: bool) -> void:
	# Space-held LMB → pan (Photoshop / Aseprite idiom).
	if _space_held:
		_space_panning = true
		_space_pan_press_pos = pos
		_pan_start_offset = _view_offset
		return
	if _session == null or not _session.has_target():
		return
	_press_active = true
	_press_pos = pos
	_press_shift = shift
	_pressed_index = _hit_test_for_mode(pos)
	# Click-to-switch: if the hit element belongs to a non-active layer,
	# switch the active layer first. Selection clears as a side-effect of
	# the switch, so the press flow then proceeds as a fresh select-only
	# on the just-clicked element (no Shift accumulation across layers).
	if _pressed_index >= 0:
		var target_layer: int = _layer_index_for_hit(_pressed_index)
		if target_layer != _session.active_layer_index:
			_press_shift = false
			_session.set_active_layer(target_layer)
	if _pressed_index < 0:
		_marquee.arm(pos, shift, _session.current_selection())
	queue_redraw()


# Resolves which active-layer-index (ACTIVE_LAYER_BLENDER / >=0 Polygon entry index)
# owns the element returned by `_hit_test_for_mode`. Defaults to whichever
# layer is currently active so a no-op switch is the safe fallback when the
# cache provenance can't be resolved.
func _layer_index_for_hit(hit_idx: int) -> int:
	if _session == null:
		return EditSession.ACTIVE_LAYER_BLENDER
	var entry_idx: int = -1
	match _session.edit_mode:
		MODE_VERTEX:
			var owners: Array = _session.layers_for_vertex(hit_idx)
			if not owners.is_empty():
				entry_idx = int(owners[0])
		MODE_EDGE:
			entry_idx = _session.layer_for_edge(hit_idx)
		MODE_FACE:
			entry_idx = _session.layer_for_face(hit_idx)
	if entry_idx < 0:
		return _session.active_layer_index
	return _session.entry_to_layer_index(entry_idx)


# Keeps only the indices whose vertex belongs to the active layer. Used by
# drag-move (and Stage 4c/d) to gate mutations to the layer the user is
# currently focused on. The empty `_session` early-return mirrors the
# defensive guard pattern used elsewhere in this file.
func _filter_to_active_layer(indices: PackedInt32Array) -> PackedInt32Array:
	if _session == null:
		return indices
	var out := PackedInt32Array()
	for v in indices:
		if _session.is_vertex_in_active_layer(v):
			out.push_back(v)
	return out


# Stage 5: edge-insert + RMB-delete helpers.

# Computes the ghost-vertex position on the closest edge of the active Poly
# layer to `screen_pos`, within EDGE_INSERT_HIT_RADIUS_PX. Stores the
# resulting world point and outline-position in `_edge_insert_*` fields.
# No-op (and clears the ghost) when the toggle is off, the active layer
# isn't a Polygon layer, or no edge is in range.
func _update_edge_insert_ghost(screen_pos: Vector2) -> void:
	_edge_insert_valid = false
	if _session == null or not _session.has_target():
		return
	if not _session.poly_edge_insert_enabled:
		return
	var active: int = _session.active_layer_index
	if active < 0:
		return
	var polys: Array = _session.current_polygons()
	if active >= polys.size():
		return
	var entry: Variant = polys[active]
	if not (entry is PackedInt32Array):
		return
	var outline: PackedInt32Array = entry
	var sz: int = outline.size()
	if sz < 3:
		return
	var pts: PackedVector2Array = _session.current_polygon()
	var threshold_world: float = EDGE_INSERT_HIT_RADIUS_PX / _view_zoom
	var best_d_sq: float = threshold_world * threshold_world
	var best_pt: Vector2 = Vector2.ZERO
	var best_outline_idx: int = -1
	var cursor_world: Vector2 = _screen_to_world(screen_pos)
	for i in sz:
		var a: Vector2 = pts[outline[i]]
		var b: Vector2 = pts[outline[(i + 1) % sz]]
		var ab: Vector2 = b - a
		var len_sq: float = ab.length_squared()
		if len_sq <= 0.0001:
			continue
		var t: float = clamp((cursor_world - a).dot(ab) / len_sq, 0.0, 1.0)
		var p: Vector2 = a + ab * t
		var d_sq: float = p.distance_squared_to(cursor_world)
		if d_sq < best_d_sq:
			best_d_sq = d_sq
			best_pt = p
			best_outline_idx = i
	if best_outline_idx < 0:
		return
	# Snap the inserted point to the canvas grid.
	var step: float = float(_session.snap_step())
	if step > 0.0:
		best_pt.x = round(best_pt.x / step) * step
		best_pt.y = round(best_pt.y / step) * step
	_edge_insert_valid = true
	_edge_insert_world = best_pt
	_edge_insert_outline_idx = best_outline_idx


# Paints the ghost as a small cyan circle at the edge insertion point.
func _draw_edge_insert_ghost() -> void:
	if not _edge_insert_valid:
		return
	var p: Vector2 = _world_to_screen(_edge_insert_world)
	const GHOST_RADIUS := 4.5
	const GHOST_COLOR := Color(0.35, 0.85, 1.0, 0.95)
	draw_circle(p, GHOST_RADIUS + 1.5, Color(0, 0, 0, 0.85), false)
	draw_circle(p, GHOST_RADIUS, GHOST_COLOR)


# RMB on a hovered vertex of the active Polygon layer removes that vertex.
# Returns true if the press was consumed (so the dispatch shouldn't fall
# through to other RMB behaviors).
func _try_rmb_delete_vertex(screen_pos: Vector2) -> bool:
	if _session == null or not _session.has_target():
		return false
	if _session.active_layer_index < 0:
		return false  # Blender layer — RMB delete is Polygon-only by design
	var hit_v: int = _hit_test_vertex(screen_pos)
	if hit_v < 0:
		return false
	if not _session.is_vertex_in_active_layer(hit_v):
		# Vertex belongs to a different layer; switch to that layer first
		# (matches click-to-switch semantics) and consume the press so the
		# user doesn't also delete by accident.
		var owners: Array = _session.layers_for_vertex(hit_v)
		if owners.is_empty():
			return true
		var target_layer: int = _session.entry_to_layer_index(int(owners[0]))
		if target_layer != _session.active_layer_index:
			_session.set_active_layer(target_layer)
		return true
	_session.remove_vertex_from_poly_layer(hit_v)
	return true


func _on_lmb_release(pos: Vector2) -> void:
	if _space_panning:
		_space_panning = false
		_save_view_state()
		return
	if not _press_active:
		return
	_press_active = false
	if _drag_move.active:
		_commit_drag_move()
		_pressed_index = -1
		queue_redraw()
		return
	if _marquee.is_armed_or_dragging():
		if _marquee.is_dragging():
			_apply_marquee_selection()
		else:
			# Click on empty space without drag — clear selection unless additive.
			if not _marquee.additive:
				_session.clear_selection()
		_marquee.release()
		queue_redraw()
		return
	if _pressed_index >= 0 and _press_pos.distance_to(pos) < DragMove.THRESHOLD:
		_session.toggle_in_selection(_pressed_index, _press_shift)
	_pressed_index = -1


func _handle_mouse_motion(event: InputEventMouseMotion) -> void:
	if _space_panning:
		var delta := event.position - _space_pan_press_pos
		_view_offset = _pan_start_offset - delta / _view_zoom
		queue_redraw()
		return
	if _mmb_pressed:
		if not _mmb_panning and _mmb_press_pos.distance_to(event.position) >= MMB_PAN_THRESHOLD:
			_mmb_panning = true
		if _mmb_panning:
			var delta_screen := event.position - _mmb_press_pos
			_view_offset = _pan_start_offset - delta_screen / _view_zoom
			queue_redraw()
			return

	if _session != null and _session.preview_mode != PREVIEW_NONE:
		_update_preview(event.position)
		queue_redraw()
		return

	if _drag_move.active:
		_apply_drag_move(event.position)
		return

	if _press_active and _pressed_index >= 0:
		if _press_pos.distance_to(event.position) >= DragMove.THRESHOLD:
			_begin_drag_from_press()
			_apply_drag_move(event.position)
		return

	if _marquee.is_armed_or_dragging():
		if _marquee.update(event.position):
			_apply_marquee_selection()
		queue_redraw()
		return

	# Plain hover — update mode-appropriate hover state.
	_update_hover(event.position)
	# Refresh the edge-insert ghost (no-op when the toggle is off or no
	# Polygon layer is active). Queue a redraw whenever validity flips so the
	# ghost circle appears / disappears smoothly under the cursor.
	var was_valid: bool = _edge_insert_valid
	_update_edge_insert_ghost(event.position)
	if _edge_insert_valid or was_valid:
		queue_redraw()


func _update_hover(pos: Vector2) -> void:
	if _session == null:
		return
	match _session.edit_mode:
		MODE_VERTEX:
			_session.set_hovered_vertex(_hit_test_vertex(pos))
			_session.set_hovered_edge(-1)
			_session.set_hovered_face(-1)
		MODE_EDGE:
			_session.set_hovered_edge(_hit_test_edge(pos))
			_session.set_hovered_vertex(-1)
			_session.set_hovered_face(-1)
		MODE_FACE:
			_session.set_hovered_face(_hit_test_face(pos))
			_session.set_hovered_vertex(-1)
			_session.set_hovered_edge(-1)


func _zoom_at(screen_pos: Vector2, factor: float) -> void:
	var world_before := _screen_to_world(screen_pos)
	_view_zoom = clamp(_view_zoom * factor, ZOOM_MIN, ZOOM_MAX)
	var world_after := _screen_to_world(screen_pos)
	_view_offset += world_before - world_after
	_save_view_state()
	queue_redraw()


func _handle_key(event: InputEventKey) -> bool:
	if not event.pressed or event.echo:
		return false
	if _session == null or not _session.has_target():
		return false
	if _session.shortcuts == null:
		return false
	var action: String = _session.shortcuts.match_event(event)
	if action == "":
		return false
	return _dispatch_action(action)


func _dispatch_action(action: String) -> bool:
	match action:
		"mode_vertex":
			_session.set_edit_mode(MODE_VERTEX)
		"mode_edge":
			_session.set_edit_mode(MODE_EDGE)
		"mode_face":
			_session.set_edit_mode(MODE_FACE)
		"toggle_inner_edges":
			if _session.supports_inner_edges():
				_session.set_show_inner_edges(not _session.show_inner_edges)
		"select_all":
			_session.select_all()
		"invert_selection":
			_session.invert_selection()
		"select_linked":
			_session.select_linked_from_hover()
		"select_linked_expand":
			_session.expand_to_linked()
		"delete_selected":
			match _session.edit_mode:
				MODE_FACE:
					GeometryOps.remove_selected_faces(_session)
				_:
					NudgeTool.delete_selected_vertices(_session)
		"cancel":
			return _handle_escape()
		"nudge_up":
			NudgeTool.apply_nudge(_session, Vector2(0, -1))
		"nudge_down":
			NudgeTool.apply_nudge(_session, Vector2(0, 1))
		"nudge_left":
			NudgeTool.apply_nudge(_session, Vector2(-1, 0))
		"nudge_right":
			NudgeTool.apply_nudge(_session, Vector2(1, 0))
		"alt_nudge_up":
			if NudgeTool.apply_alt_nudge(_session, Vector2(0, -1), _alt_step_index):
				_alt_step_index = (_alt_step_index + 1) % 3
		"alt_nudge_down":
			if NudgeTool.apply_alt_nudge(_session, Vector2(0, 1), _alt_step_index):
				_alt_step_index = (_alt_step_index + 1) % 3
		"alt_nudge_left":
			if NudgeTool.apply_alt_nudge(_session, Vector2(-1, 0), _alt_step_index):
				_alt_step_index = (_alt_step_index + 1) % 3
		"alt_nudge_right":
			if NudgeTool.apply_alt_nudge(_session, Vector2(1, 0), _alt_step_index):
				_alt_step_index = (_alt_step_index + 1) % 3
		"snap_next":
			_session.cycle_snap(true)
		"snap_prev":
			_session.cycle_snap(false)
		"recenter_view":
			_recenter_view()
		"zoom_to_fit":
			_zoom_to_fit()
		"preview_tri":
			_session.set_preview_mode(PREVIEW_NONE if _session.preview_mode == PREVIEW_TRI else PREVIEW_TRI)
		"preview_tri_e":
			_session.set_preview_mode(PREVIEW_NONE if _session.preview_mode == PREVIEW_TRI_E else PREVIEW_TRI_E)
		"preview_cut":
			_session.set_preview_mode(PREVIEW_NONE if _session.preview_mode == PREVIEW_CUT else PREVIEW_CUT)
		"preview_paint":
			_session.set_preview_mode(PREVIEW_NONE if _session.preview_mode == PREVIEW_PAINT else PREVIEW_PAINT)
		_:
			return false
	return true


func _update_preview(screen_pos: Vector2) -> void:
	if _session == null or _session.preview_mode == PREVIEW_NONE:
		return
	var world := _screen_to_world(screen_pos)
	_preview_cursor_world = _snap_world(world)
	match _session.preview_mode:
		PREVIEW_TRI:
			_preview_valid = _session.has_target()
		PREVIEW_TRI_E:
			_preview_hit_edge = PreviewTools.find_nearest_edge_world(
				_session, world, PreviewTools.STITCH_MAX_DIST_WORLD)
			_preview_valid = _preview_hit_edge >= 0
		PREVIEW_CUT:
			var f := _hit_test_face(screen_pos)
			_preview_hit_face = f
			if f >= 0:
				var info: Dictionary = PreviewTools.cut_target_world(_session, f, world)
				_preview_cut_edge_k = int(info.get("edge_k", 0))
				_session.preview_cut_t = float(info.get("t", 0.5))
				_preview_valid = true
			else:
				_preview_valid = false
		PREVIEW_PAINT, PREVIEW_PAINT_AVG:
			# Paint previews piggy-back on the regular hover highlight; no ghost.
			_update_hover(screen_pos)
			_preview_valid = true
		PREVIEW_SUBDIVIDE:
			# Subdivide ghost lives on the edge midpoint of whichever edge the
			# cursor is closest to. `_preview_hit_edge` carries the index so
			# `_commit_preview` can invoke the op without re-hit-testing.
			_preview_hit_edge = _hit_test_edge(screen_pos)
			_preview_valid = _preview_hit_edge >= 0


func _mmb_instant_paint(screen_pos: Vector2) -> void:
	if _session == null or not _session.has_target():
		return
	var hit: int = _hit_test_for_mode(screen_pos)
	var target: PackedInt32Array = PaintTools.resolve_paint_target(_session, hit)
	if target.is_empty():
		return
	PaintTools.paint_vertices(_session, target, _session.paint_color)


# ---- Pickers ------------------------------------------------------------

func _open_live_picker(screen_pos: Vector2) -> void:
	if _session == null or not _session.has_target():
		return
	if _live_picker_panel != null:
		return  # already open
	var hit: int = _hit_test_for_mode(screen_pos)
	var target: PackedInt32Array = PaintTools.resolve_paint_target(_session, hit)
	if target.is_empty():
		return
	var n: int = _session.current_polygon().size()
	# Materialise vertex_colors so live writes can index any vertex.
	var working: PackedColorArray = _session.current_vertex_colors().duplicate()
	if working.size() < n:
		var default_color: Color = _session.current_default_color()
		var extended := PackedColorArray()
		extended.resize(n)
		for i in n:
			extended[i] = working[i] if i < working.size() else default_color
		working = extended
		_session.write_vertex_colors_preview(working)
	_live_picker_target = target
	_live_picker_snapshot = working.duplicate()

	_live_picker_panel = PopupPanel.new()
	var picker := ColorPicker.new()
	picker.color = working[target[0]] if target[0] < working.size() else _session.current_default_color()
	picker.color_changed.connect(_live_picker_paint)
	_live_picker_panel.add_child(picker)
	EditorInterface.get_base_control().add_child(_live_picker_panel)
	_live_picker_panel.popup_hide.connect(_close_live_picker)
	_live_picker_panel.popup(Rect2i(DisplayServer.mouse_get_position(), Vector2i(280, 380)))


func _live_picker_paint(c: Color) -> void:
	if _session == null or not _session.has_target():
		return
	var colors: PackedColorArray = _session.current_vertex_colors().duplicate()
	for i in _live_picker_target:
		if i >= 0 and i < colors.size():
			colors[i] = c
	_session.write_vertex_colors_preview(colors)
	queue_redraw()


func _close_live_picker() -> void:
	if _live_picker_panel == null:
		return
	if _session != null and _session.has_target():
		var current: PackedColorArray = _session.current_vertex_colors()
		if current != _live_picker_snapshot:
			var ur: EditorUndoRedoManager = _session.undo_redo
			ur.create_action("PolyPlus: Paint Vertex Colors (Picker)")
			_session.stage_vertex_colors_change(ur, current, _live_picker_snapshot)
			ur.commit_action()
			_session.notify_polygon_mutated()
	_live_picker_panel.queue_free()
	_live_picker_panel = null
	_live_picker_target = PackedInt32Array()
	_live_picker_snapshot = PackedColorArray()


func _open_ribbon_picker(_screen_pos: Vector2) -> void:
	if _session == null:
		return
	if _ribbon_picker_panel != null:
		return
	_ribbon_picker_panel = PopupPanel.new()
	var picker := ColorPicker.new()
	picker.color = _session.paint_color
	picker.color_changed.connect(_session.set_paint_color)
	_ribbon_picker_panel.add_child(picker)
	EditorInterface.get_base_control().add_child(_ribbon_picker_panel)
	_ribbon_picker_panel.popup_hide.connect(_close_ribbon_picker)
	_ribbon_picker_panel.popup(Rect2i(DisplayServer.mouse_get_position(), Vector2i(280, 380)))


func _close_ribbon_picker() -> void:
	if _ribbon_picker_panel == null:
		return
	_ribbon_picker_panel.queue_free()
	_ribbon_picker_panel = null


func _commit_preview() -> void:
	if _session == null or _session.preview_mode == PREVIEW_NONE:
		return
	if not _preview_valid:
		return
	match _session.preview_mode:
		PREVIEW_TRI:
			PreviewTools.commit_new_triangle(
				_session, _preview_cursor_world, _session.preview_size)
		PREVIEW_TRI_E:
			PreviewTools.commit_stitch(
				_session, _preview_hit_edge, _preview_cursor_world)
		PREVIEW_CUT:
			PreviewTools.commit_cut(
				_session, _preview_hit_face, _preview_cut_edge_k, _session.preview_cut_t)
		PREVIEW_PAINT:
			var hit_p: int = _hit_test_for_mode(_last_mouse_screen)
			var target: PackedInt32Array = PaintTools.resolve_paint_target(_session, hit_p)
			if not target.is_empty():
				PaintTools.paint_vertices(_session, target, _session.paint_color)
		PREVIEW_PAINT_AVG:
			var hit_a: int = _hit_test_for_mode(_last_mouse_screen)
			PaintTools.paint_avg_at_hit(_session, hit_a)
		PREVIEW_SUBDIVIDE:
			GeometryOps.subdivide_one_edge(_session, _preview_hit_edge)
	# After commit, edge/face indices are stale — invalidate so we recompute on next motion.
	_preview_hit_edge = -1
	_preview_hit_face = -1
	_preview_valid = false


func _snap_world(p: Vector2) -> Vector2:
	if _session == null:
		return p
	var step: float = float(_session.snap_step())
	if step <= 0.0:
		return p
	return Vector2(round(p.x / step) * step, round(p.y / step) * step)


func _handle_escape() -> bool:
	if _session != null and _session.preview_mode != PREVIEW_NONE:
		_session.set_preview_mode(PREVIEW_NONE)
		return true
	if _drag_move.active and _session.has_target():
		_session.write_polygon_preview(_drag_move.original_pts.duplicate())
		_drag_move.end()
		queue_redraw()
		return true
	if _marquee.is_armed_or_dragging():
		var snap: PackedInt32Array = _marquee.cancel()
		_session.set_selection_from(snap)
		queue_redraw()
		return true
	if _session.has_selection():
		_session.clear_selection()
		return true
	return false


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		if not _view_initialized:
			_recenter_view()
		queue_redraw()
	elif what == NOTIFICATION_VISIBILITY_CHANGED and is_visible_in_tree():
		if not _view_initialized:
			_recenter_view()
		grab_focus()
