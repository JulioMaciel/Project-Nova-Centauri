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
const CanvasPickers := preload("res://addons/polygon_2d_plus/editor/canvas_pickers.gd")
const CanvasEmptyOverlay := preload("res://addons/polygon_2d_plus/editor/canvas_empty_overlay.gd")
const CanvasViewState := preload("res://addons/polygon_2d_plus/editor/canvas_view_state.gd")
const CanvasHitTester := preload("res://addons/polygon_2d_plus/editor/canvas_hit_tester.gd")
const MirrorNormalize := preload("res://addons/polygon_2d_plus/editor/mirror_normalize.gd")

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2
const MODE_LAYER := 3

const PREVIEW_NONE := 0
const PREVIEW_TRI := 1
const PREVIEW_TRI_E := 2
const PREVIEW_CUT := 3
const PREVIEW_PAINT := 4
const PREVIEW_PAINT_AVG := 5
const PREVIEW_SUBDIVIDE := 6
const PREVIEW_TRI_POLY := 7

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
# Reference-image adjust-mode wheel scale step + selection outline.
const REFERENCE_SCALE_STEP := 1.1
const REFERENCE_ADJUST_OUTLINE := Color(0.3, 0.7, 1.0, 0.9)
const MAGNET_HIT_RADIUS_PX := 6.0
const MAGNET_RING_COLOR := Color(1.0, 0.85, 0.2, 0.95)
const MAGNET_RING_WIDTH := 2.0

# Ring border color marking a linked (paired) vertex in vertex mode.
const PAIR_RING_COLOR := Color(0.85, 0.55, 0.95, 0.85)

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

# Hover = dark gold (indicative of "under cursor"); selection = blue. These two
# roles own their colors: gold means hover, blue means already-selected.
const HOVER_GOLD := Color(0.80, 0.58, 0.10, 1.0)
const EDGE_DEFAULT_COLOR := Color(0.0, 0.0, 0.0, 0.85)
const EDGE_DEFAULT_WIDTH := 1.0
const EDGE_HOVER_DEFAULT_COLOR := HOVER_GOLD
const EDGE_HOVER_DEFAULT_WIDTH := 4.0
const EDGE_SELECT_DEFAULT_COLOR := Color(0.3, 0.7, 1.0, 1.0)
const EDGE_SELECT_DEFAULT_WIDTH := 5.0
const VERTEX_DEFAULT_COLOR := Color(1.0, 0.82, 0.2, 1.0)
const VERTEX_HOVER_DEFAULT_COLOR := HOVER_GOLD
const VERTEX_SELECT_DEFAULT_COLOR := Color(0.3, 0.7, 1.0, 1.0)
const VERTEX_DEFAULT_RADIUS := 5.0
const FACE_HOVER_DEFAULT_COLOR := Color(0.80, 0.58, 0.10, 0.32)
const FACE_SELECT_DEFAULT_COLOR := Color(0.3, 0.7, 1.0, 0.45)

const EDGE_NON_ACTIVE_ALPHA := 0.35
# Mirror Mode: right-half elements are read-only (auto-generated mirror of
# the left). Dim them so the user reads the editable side at a glance.
const MIRROR_READONLY_ALPHA := 0.4
# Editor-only wireframe colour for the "Show triangles" border debug overlay.
const BORDER_TRI_WIRE_COLOR := Color(0.15, 0.9, 1.0, 0.85)

# Locked-vertex tint stays a fixed constant; locking is not user-themed.
const VERTEX_LOCKED_COLOR := Color(0.45, 0.45, 0.5, 0.95)
# Marquee selection rectangle uses the vertex-select default as its
# "selection" accent so the marquee reads as a selection affordance.
const MARQUEE_FILL_ALPHA := 0.15

const ZOOM_STEP := 1.25

# Emitted when a keyboard shortcut resolves to an action that the canvas
# cannot fulfil on its own (file ops, opening dialogs, etc.). main_screen
# connects and routes the request to its toolbar-button handler so the
# shortcut and the button stay in sync.
signal host_action_requested(action: String)
signal cursor_world_changed(world: Vector2)
signal zoom_changed(zoom: float)

var _session: RefCounted = null
var _pickers: RefCounted = null  # CanvasPickers
var _view: CanvasViewState = null
var _hit_tester: CanvasHitTester = null
var _empty_overlay: CanvasEmptyOverlay = null

var _mmb_pressed: bool = false
var _mmb_press_pos: Vector2 = Vector2.ZERO
var _mmb_panning: bool = false
var _pan_start_offset: Vector2 = Vector2.ZERO

# Reference adjust-mode drag (move the reference image with LMB).
var _reference_dragging: bool = false
var _reference_drag_last_world: Vector2 = Vector2.ZERO

# Space-to-pan: Space held → LMB-drag pans the view instead of selecting / marqueeing.
var _space_held: bool = false
var _space_panning: bool = false
var _space_pan_press_pos: Vector2 = Vector2.ZERO


# Magnet-snap transient state during drag
var _magnet_target: int = -1

var _marquee: RefCounted = null
var _drag_move: RefCounted = null
# Mirror-Mode topology preview: stashed at drag-begin so on-axis-vert-drag
# previews can rewire polygon_layers references to the axis-twin during the
# drag, and so cancel paths can restore the pre-drag layer state. Empty
# array means "no rewire was written this drag".
var _drag_orig_polygons: Array = []
var _drag_polygons_rewired: bool = false
var _alt_step_index: int = 0

# LMB-press transient state.
var _press_active: bool = false
var _pressed_index: int = -1
# Layer mode: the canonical layer index resolved at press, or NO_LAYER_HOVER.
var _pressed_layer: int = EditSession.NO_LAYER_HOVER
var _press_pos: Vector2 = Vector2.ZERO
var _press_shift: bool = false
# One-shot flag: set when the active LMB gesture started by inserting a vertex
# on an edge (Insert-on-Edge toggle). Tells `_commit_drag_move` to fold the
# drag's position delta into the prior "Insert Vertex on Edge" undo action via
# MERGE_ALL, so a single Ctrl+Z reverses both insert and reposition.
var _drag_merge_into_insert: bool = false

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

# Vertex-mode visualisation toggle: when true, only hovered + selected vertex
# dots render; the rest stay hidden until the cursor approaches them. Hit
# testing is unaffected (the same 10px hover radius continues to drive picks).
var hover_only_vertices: bool = false


func set_hover_only_vertices(enabled: bool) -> void:
	if hover_only_vertices == enabled:
		return
	hover_only_vertices = enabled
	queue_redraw()


func _init() -> void:
	clip_contents = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	focus_mode = Control.FOCUS_ALL
	_marquee = Marquee.new()
	_drag_move = DragMove.new()
	_pickers = CanvasPickers.new()
	_pickers.redraw_needed.connect(queue_redraw)
	_view = CanvasViewState.new()
	_hit_tester = CanvasHitTester.new()
	_hit_tester.bind(null, _view)
	_empty_overlay = CanvasEmptyOverlay.new()


func _ready() -> void:
	_empty_overlay.build(self)
	call_deferred("_recenter_view")
	call_deferred("_refresh_empty_overlay")
	# Repaint when the user edits any polygon_2d_plus/* color or width in EditorSettings.
	var es := EditorInterface.get_editor_settings()
	if es != null and not es.settings_changed.is_connected(_on_editor_settings_changed):
		es.settings_changed.connect(_on_editor_settings_changed)
	# Custom per-tool mouse cursor: applied while the mouse is over the
	# canvas and a tool is armed; cleared when leaving the canvas or hiding.
	if not mouse_entered.is_connected(_on_canvas_mouse_entered):
		mouse_entered.connect(_on_canvas_mouse_entered)
	if not mouse_exited.is_connected(_on_canvas_mouse_exited):
		mouse_exited.connect(_on_canvas_mouse_exited)
	if not visibility_changed.is_connected(_on_canvas_visibility_changed):
		visibility_changed.connect(_on_canvas_visibility_changed)
	if not tree_exiting.is_connected(_clear_custom_cursor):
		tree_exiting.connect(_clear_custom_cursor)


func _on_editor_settings_changed() -> void:
	queue_redraw()


func _refresh_empty_overlay() -> void:
	_empty_overlay.refresh()


func bind(session: RefCounted) -> void:
	if _session == session:
		return
	_unwire_session()
	_session = session
	_pickers.bind_session(session)
	_empty_overlay.bind_session(session)
	_hit_tester.bind(session, _view)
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
		&"poly_edge_insert":
			_apply_custom_cursor()
			queue_redraw()
		&"locked":
			queue_redraw()
		&"paired":
			queue_redraw()
		&"polygon_mutated":
			queue_redraw()
			_refresh_empty_overlay()
			_hit_tester.invalidate()
		&"layer_visibility":
			queue_redraw()
		&"layer_borders":
			queue_redraw()
		&"test_seamless":
			queue_redraw()
		&"reference":
			queue_redraw()


func _on_node_changed() -> void:
	_press_active = false
	_pressed_index = -1
	_drag_merge_into_insert = false
	_reference_dragging = false
	_marquee.release()
	_drag_move.end()
	_hit_tester.invalidate()
	# Try to restore the previous view for this target; fall back to fitting the frame.
	if not _view.restore(_view_cache_key()):
		_view.initialized = false
		call_deferred("_zoom_to_frame")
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
	_view.save(_view_cache_key())


func _on_mode_changed(_mode: int) -> void:
	# Cancel any in-flight press/drag/marquee when switching modes.
	_press_active = false
	_pressed_index = -1
	_pressed_layer = EditSession.NO_LAYER_HOVER
	_drag_merge_into_insert = false
	_marquee.release()
	if _drag_move.active:
		# Bail out cleanly: restore original geometry, no undo.
		if _session != null and _session.has_target():
			_session.write_polygon_preview(_drag_move.original_pts.duplicate())
		_revert_drag_polygons_preview()
		_drag_move.end()
	_hit_tester.invalidate()
	queue_redraw()


func _on_snap_changed(_step: int) -> void:
	queue_redraw()


func _on_frame_changed(_size: int) -> void:
	queue_redraw()


func _on_inner_edges_changed(_enabled: bool) -> void:
	queue_redraw()


func _on_preview_changed(mode: int) -> void:
	# Cancel any in-flight LMB / drag / marquee when preview mode changes.
	_press_active = false
	_pressed_index = -1
	_drag_merge_into_insert = false
	_marquee.release()
	if _drag_move.active:
		if _session != null and _session.has_target():
			_session.write_polygon_preview(_drag_move.original_pts.duplicate())
		_revert_drag_polygons_preview()
		_drag_move.end()
	_preview_hit_edge = -1
	_preview_hit_face = -1
	_preview_valid = false
	# Swap the canvas cursor to a tool-specific texture while a click-driven
	# preview tool is armed, so the user has visual feedback that LMB will
	# commit a tool action instead of selecting. Falls back to a built-in
	# shape if the EditorIcon for the tool isn't available.
	mouse_default_cursor_shape = _cursor_shape_for_preview(mode)
	_apply_custom_cursor()
	queue_redraw()


# Per-preview-tool EditorIcon names used as custom mouse cursors while the
# tool is armed. Mirrors the toolbar icons in floating_panels.gd so the
# cursor visually matches the button the user toggled.
const _CURSOR_ICON_FOR_PREVIEW := {
	PREVIEW_TRI: "AutoTriangle",
	PREVIEW_TRI_POLY: "Polygon2D",
	PREVIEW_TRI_E: "EditorHandleAdd",
	PREVIEW_CUT: "ActionCut",
	PREVIEW_PAINT: "Paint",
	PREVIEW_PAINT_AVG: "Blend",
	PREVIEW_SUBDIVIDE: "CurveEdit",
}
const _CURSOR_ICON_FOR_EDGE_INSERT := "EditorHandleAdd"

var _custom_cursor_active: bool = false
var _mouse_over_canvas: bool = false
var _cursor_texture_cache: Dictionary = {}


func _on_canvas_mouse_entered() -> void:
	_mouse_over_canvas = true
	_apply_custom_cursor()


func _on_canvas_mouse_exited() -> void:
	_mouse_over_canvas = false
	_clear_custom_cursor()


func _on_canvas_visibility_changed() -> void:
	if not is_visible_in_tree():
		_clear_custom_cursor()


# Reads the current armed-tool state (preview tool or Poly-mode Insert Vert
# toggle) and binds the matching EditorIcon as the platform mouse cursor.
# No-op while the cursor isn't over the canvas — the canvas owns the cursor
# only when the user is interacting with it.
func _apply_custom_cursor() -> void:
	if not _mouse_over_canvas:
		return
	var tex: Texture2D = _current_cursor_texture()
	if tex == null:
		_clear_custom_cursor()
		return
	var hotspot := Vector2(tex.get_width() * 0.5, tex.get_height() * 0.5)
	Input.set_custom_mouse_cursor(tex, Input.CURSOR_ARROW, hotspot)
	_custom_cursor_active = true


func _clear_custom_cursor() -> void:
	if not _custom_cursor_active:
		return
	Input.set_custom_mouse_cursor(null, Input.CURSOR_ARROW)
	_custom_cursor_active = false


func _current_cursor_texture() -> Texture2D:
	if _session == null:
		return null
	if _session.preview_mode != PREVIEW_NONE:
		var icon: String = _CURSOR_ICON_FOR_PREVIEW.get(_session.preview_mode, "")
		if icon != "":
			return _editor_icon_texture(icon)
	if _session.poly_edge_insert_enabled:
		return _editor_icon_texture(_CURSOR_ICON_FOR_EDGE_INSERT)
	return null


func _editor_icon_texture(icon_name: String) -> Texture2D:
	if _cursor_texture_cache.has(icon_name):
		return _cursor_texture_cache[icon_name]
	var theme := EditorInterface.get_editor_theme()
	if theme == null or not theme.has_icon(icon_name, "EditorIcons"):
		return null
	var tex: Texture2D = theme.get_icon(icon_name, "EditorIcons")
	_cursor_texture_cache[icon_name] = tex
	return tex


# Fallback Control cursor shape used when the EditorIcon for a tool isn't
# resolvable (e.g. editor theme not yet available). The custom-texture path
# takes priority via `_apply_custom_cursor`.
#   - Placement / insertion (Tri, Stitch, Subdivide) → CROSS (precise target).
#   - Cut → VSPLIT (split-the-element affordance).
#   - Paint / Paint Avg → POINTING_HAND (click-to-apply affordance).
# PREVIEW_NONE falls back to the platform arrow.
static func _cursor_shape_for_preview(mode: int) -> int:
	match mode:
		PREVIEW_TRI, PREVIEW_TRI_POLY, PREVIEW_TRI_E, PREVIEW_SUBDIVIDE:
			return Control.CURSOR_CROSS
		PREVIEW_CUT:
			return Control.CURSOR_VSPLIT
		PREVIEW_PAINT, PREVIEW_PAINT_AVG:
			return Control.CURSOR_POINTING_HAND
		_:
			return Control.CURSOR_ARROW


# ---- Transform helpers --------------------------------------------------

func _recenter_view() -> void:
	var frame: float = float(_session.frame_size) if _session != null else 128.0
	_view.recenter(size, frame)
	_save_view_state()
	zoom_changed.emit(_view.zoom)
	queue_redraw()


func _zoom_to_frame() -> void:
	var frame: float = float(_session.frame_size) if _session != null else 128.0
	_view.zoom_to_frame(size, frame)
	_save_view_state()
	zoom_changed.emit(_view.zoom)
	queue_redraw()


func _zoom_to_fit() -> void:
	if _session == null or not _session.has_target():
		_recenter_view()
		return
	var pts: PackedVector2Array = _session.current_polygon()
	if not _view.zoom_to_fit(size, pts):
		_recenter_view()
		return
	_save_view_state()
	zoom_changed.emit(_view.zoom)
	queue_redraw()


# ---- Drawing ------------------------------------------------------------

func _draw() -> void:
	var s := size
	draw_rect(Rect2(Vector2.ZERO, s), BG_COLOR, true)

	var _ref_in_front: bool = _session != null \
		and _session.ref_image != null \
		and _session.ref_image.draw_in_front
	if not _ref_in_front:
		_draw_reference()

	_draw_grid()
	_draw_axes()
	_draw_frame()
	if _session != null and _session.has_target():
		if _session.test_seamless_enabled:
			_draw_seamless_ghosts()
		_draw_layered_fills_and_borders()
		_draw_face_highlights()
		_draw_layer_mode_highlights()
		_draw_edges()
		_draw_vertices()
		_draw_preview()
		_draw_edge_insert_ghost()
	_draw_magnet_ring()
	_draw_marquee()

	if _ref_in_front:
		_draw_reference()


func _draw_grid() -> void:
	const MIN_PX_BETWEEN_LINES := 6.0
	const MAJOR_MULTIPLE := 8
	# Base step = the snap value; auto-bump (×2) until lines are visibly spaced.
	var snap: int = max(1, _session.snap_step() if _session != null else 1)
	var step: int = snap
	while float(step) * _view.zoom < MIN_PX_BETWEEN_LINES:
		step *= 2
	# Major lines drawn at a fixed multiple of the visible step.
	var major_step: int = step * MAJOR_MULTIPLE

	var s := size
	var top_left_world := _view.screen_to_world(Vector2.ZERO)
	var bottom_right_world := _view.screen_to_world(s)

	var x0: int = int(floor(top_left_world.x / step)) * step
	var x1: int = int(ceil(bottom_right_world.x / step)) * step
	var y0: int = int(floor(top_left_world.y / step)) * step
	var y1: int = int(ceil(bottom_right_world.y / step)) * step

	var x := x0
	while x <= x1:
		var col: Color = GRID_MAJOR_COLOR if x % major_step == 0 else GRID_COLOR
		var screen_x: float = _view.world_to_screen(Vector2(x, 0)).x
		draw_line(Vector2(screen_x, 0), Vector2(screen_x, s.y), col, 1.0)
		x += step

	var y := y0
	while y <= y1:
		var col2: Color = GRID_MAJOR_COLOR if y % major_step == 0 else GRID_COLOR
		var screen_y: float = _view.world_to_screen(Vector2(0, y)).y
		draw_line(Vector2(0, screen_y), Vector2(s.x, screen_y), col2, 1.0)
		y += step


func _draw_axes() -> void:
	var s := size
	var origin := _view.world_to_screen(Vector2.ZERO)
	if origin.y >= 0 and origin.y <= s.y:
		draw_line(Vector2(0, origin.y), Vector2(s.x, origin.y), GRID_AXIS_COLOR, 1.0)
	if origin.x >= 0 and origin.x <= s.x:
		draw_line(Vector2(origin.x, 0), Vector2(origin.x, s.y), GRID_AXIS_COLOR, 1.0)


func _draw_reference() -> void:
	if _session == null:
		return
	var ref = _session.ref_image
	if ref == null or not ref.visible or ref.texture == null:
		return
	var tl := _view.world_to_screen(ref.rect.position)
	var br := _view.world_to_screen(ref.rect.end)
	var screen_rect := Rect2(tl, br - tl)
	draw_texture_rect(ref.texture, screen_rect, false, Color(1.0, 1.0, 1.0, clampf(ref.opacity, 0.0, 1.0)))
	if _session.reference_adjust_mode:
		draw_rect(screen_rect, REFERENCE_ADJUST_OUTLINE, false, 1.5)


func _draw_frame() -> void:
	var frame: float = float(_session.frame_size) if _session != null else 128.0
	var tl := _view.world_to_screen(Vector2.ZERO)
	var br := _view.world_to_screen(Vector2(frame, frame))
	draw_rect(Rect2(tl, br - tl), FRAME_COLOR, false, FRAME_WIDTH)
	# Mirror axis indicator: vertical line at mirror_axis_x when mirror mode is on.
	if _session != null and _session.mirror_enabled:
		var axis_x: float = float(_session.mirror_axis_x)
		var screen_x: float = _view.world_to_screen(Vector2(axis_x, 0)).x
		var s := size
		if screen_x >= 0 and screen_x <= s.x:
			draw_line(Vector2(screen_x, 0), Vector2(screen_x, s.y),
				MIRROR_AXIS_COLOR, MIRROR_AXIS_WIDTH)


# Per-layer interleaved draw. Fills are drawn in pure FACE-INDEX order — the same
# order the face cache (hence the runtime) stacks them, so the stacking is always
# correct. The only addition over a plain fill pass is that when consecutive faces
# cross from one layer to the next, the layer we just finished gets its border
# drawn right then — after its own fill, before the next layer's fill. That buries
# a back layer's border under the front layer instead of letting it bleed over.
func _draw_layered_fills_and_borders() -> void:
	var pts: PackedVector2Array = _session.current_polygon()
	if pts.size() < 3:
		return
	var art: Resource = _session.edited_resource
	var colors: PackedColorArray = _build_vertex_colors(pts.size())
	var face_count: int = _session.face_count()
	var active: int = _session.active_layer_index
	var clip: float = _session.mirror_axis_x if _session.mirror_enabled else NAN

	# Map each flat entry → the "layer unit" that owns its border (Blender entries
	# share one border per group; a Polygon mirror entry shares its auth entry's).
	# `unit_key` is a stable string so a run of one layer's faces compares equal;
	# `unit_auth` carries what the border draw needs (group g, or auth entry idx).
	var unit_key: Dictionary[int, String] = {}      # entry idx → unit key
	var unit_auth: Dictionary[int, int] = {}        # entry idx → group (blender) / auth entry (poly)
	var unit_blender: Dictionary[int, bool] = {}    # entry idx → is blender
	var kinds: PackedByteArray = _session.layer_kind
	var last_poly_auth: int = -1
	for i in kinds.size():
		if kinds[i] == EditSession.LAYER_KIND_BLENDER:
			var g: int = _session.group_of_entry(i)
			unit_key[i] = "b%d" % g
			unit_auth[i] = g
			unit_blender[i] = true
		else:
			if not _session.is_mirror_entry(i):
				last_poly_auth = i
			unit_key[i] = "p%d" % last_poly_auth
			unit_auth[i] = last_poly_auth
			unit_blender[i] = false

	# Collect visible faces per unit key, then draw in panel-top-to-bottom order
	# (top of panel = first drawn = behind; bottom = last drawn = in front).
	# Grouping by unit before drawing is necessary because Blender triangle-bag
	# entries for different groups may be interleaved in the flat resource array,
	# so iterating by flat face index cannot guarantee group-level draw order.
	# Use Array (reference type) so append() mutates in-place inside the Dictionary.
	var unit_faces: Dictionary = {}  # String → Array
	for f in face_count:
		var entry: int = _session.layer_for_face(f)
		if entry < 0 or _session.is_entry_hidden(entry):
			continue
		var key: String = unit_key.get(entry, "")
		if not unit_faces.has(key):
			unit_faces[key] = []
		unit_faces[key].append(f)

	# Draw order: Blender groups in ascending g (g=0 = top of panel = behind),
	# then Polygon entries in ascending entry index (matching the panel list order).
	var draw_order: Array[String] = []
	for g in _session.blender_layer_count():
		var key: String = "b%d" % g
		if unit_faces.has(key):
			draw_order.append(key)
	for i in kinds.size():
		if kinds[i] != EditSession.LAYER_KIND_POLYGON or _session.is_mirror_entry(i):
			continue
		var key: String = unit_key.get(i, "")
		if unit_faces.has(key) and not draw_order.has(key):
			draw_order.append(key)

	for key in draw_order:
		var faces_arr: Array = unit_faces.get(key, [])
		for f in faces_arr:
			var fi: Vector3i = _session.face_indices(int(f))
			if fi.x >= 0 and fi.y >= 0 and fi.z >= 0:
				draw_polygon(PackedVector2Array([
					_view.world_to_screen(pts[fi.x]),
					_view.world_to_screen(pts[fi.y]),
					_view.world_to_screen(pts[fi.z]),
				]), PackedColorArray([colors[fi.x], colors[fi.y], colors[fi.z]]))
		if faces_arr.is_empty():
			continue
		var sample_entry: int = _session.layer_for_face(int(faces_arr[0]))
		_flush_unit_border(unit_blender.get(sample_entry, false), unit_auth.get(sample_entry, -1), art, pts, active, clip)


func _flush_unit_border(is_blender: bool, auth: int, art: Resource,
		pts: PackedVector2Array, active: int, clip: float) -> void:
	if art == null:
		return
	if is_blender:
		_draw_blender_group_border(auth, art, pts, active, clip)
	else:
		_draw_polygon_entry_border(auth, art, pts, active, clip)


# Seamless-ghost fill: all layers at once with a world offset (no borders).
func _draw_polygon_fill_at(world_offset: Vector2) -> void:
	var pts: PackedVector2Array = _session.current_polygon()
	if pts.size() < 3:
		return
	var colors: PackedColorArray = _build_vertex_colors(pts.size())
	var face_count: int = _session.face_count()
	for f in face_count:
		var fi: Vector3i = _session.face_indices(f)
		if fi.x < 0 or fi.y < 0 or fi.z < 0:
			continue
		if _session.is_entry_hidden(_session.layer_for_face(f)):
			continue
		draw_polygon(PackedVector2Array([
			_view.world_to_screen(pts[fi.x] + world_offset),
			_view.world_to_screen(pts[fi.y] + world_offset),
			_view.world_to_screen(pts[fi.z] + world_offset),
		]), PackedColorArray([colors[fi.x], colors[fi.y], colors[fi.z]]))


# Ghost preview of the composited art replicated into the 8 tiles surrounding
# the central frame, so the user can judge tileability live without mutating
# the resource. Read-only: no hit-testing, no editor decorations — just the
# fill at full opacity. The central tile stays visually primary because it's
# the only one with the pink frame, axis line, vertex dots, and edges drawn
# over the fill.
func _draw_seamless_ghosts() -> void:
	var frame: float = float(_session.frame_size)
	if frame <= 0.0:
		return
	for dy in [-1, 0, 1]:
		for dx in [-1, 0, 1]:
			if dx == 0 and dy == 0:
				continue
			_draw_polygon_fill_at(Vector2(float(dx) * frame, float(dy) * frame))


# Border preview for a single Blender group. Called after that group's fill
# so its border sits above the group but below any layers in front of it.
func _draw_blender_group_border(g: int, art: Resource, pts: PackedVector2Array,
		active: int, clip: float) -> void:
	if art == null or (art.layer_borders as Array).is_empty():
		return
	var owner: int = EditSession.blender_active_index(g)
	if _session.is_layer_hidden(owner):
		return
	var nm: String = _session.blender_layer_name(g)
	var style: PolyPlusLayerBorder = art.find_layer_border(PolyPlusRegion.LAYER_KIND_BLENDER, nm)
	if style == null or not style.enabled or style.width <= 0.0:
		return
	var show_tris: bool = _session.is_border_tris_shown(PolyPlusRegion.LAYER_KIND_BLENDER, nm)
	var segs: PackedInt32Array = _session.blender_group_boundary_segments(g)
	if segs.is_empty():
		return
	for loop: PackedInt32Array in PolyLayerBorder.stitch_segments(segs):
		_fill_border(PolyLayerBorder.build_loop_border(pts, loop, style.width, style.color, clip),
			style.color, false, show_tris)


# Border preview for a single Polygon auth entry (+ its mirror, if present).
# Called after that entry's fill.
func _draw_polygon_entry_border(auth_idx: int, art: Resource, pts: PackedVector2Array,
		active: int, clip: float) -> void:
	if art == null or (art.layer_borders as Array).is_empty():
		return
	var polys: Array = _session.current_polygons()
	var kinds: PackedByteArray = _session.layer_kind
	var nm: String = _session.polygon_layer_name(auth_idx)
	var style: PolyPlusLayerBorder = art.find_layer_border(PolyPlusRegion.LAYER_KIND_POLYGON, nm)
	if style == null or not style.enabled or style.width <= 0.0:
		return
	var show_tris: bool = _session.is_border_tris_shown(PolyPlusRegion.LAYER_KIND_POLYGON, nm)
	# Auth entry + immediately following mirror entry (if any).
	var end: int = auth_idx + 1
	while end < polys.size() and end < kinds.size() \
			and kinds[end] == EditSession.LAYER_KIND_POLYGON \
			and _session.is_mirror_entry(end):
		end += 1
	for i: int in range(auth_idx, end):
		if _session.is_entry_hidden(i):
			continue
		_fill_border(PolyLayerBorder.build_loop_border(pts, polys[i], style.width, style.color, clip),
			style.color, false, show_tris)


# Draw a border geometry dict (verts/indices) filled, world→screen, dimmed when
# its layer isn't the active one (matching the editor's non-active fade). When
# `show_tris` is set, also stroke each triangle's edges (editor-only debug
# wireframe — never rendered).
func _fill_border(geo: Dictionary, color: Color, dim: bool, show_tris: bool = false) -> void:
	var verts: PackedVector2Array = geo.verts
	var indices: PackedInt32Array = geo.indices
	if indices.is_empty():
		return
	var col: Color = color
	if dim:
		col = Color(col.r, col.g, col.b, col.a * EDGE_NON_ACTIVE_ALPHA)
	var flat := PackedColorArray([col, col, col])
	var k: int = 0
	while k + 2 < indices.size():
		var a: Vector2 = _view.world_to_screen(verts[indices[k]])
		var b: Vector2 = _view.world_to_screen(verts[indices[k + 1]])
		var c: Vector2 = _view.world_to_screen(verts[indices[k + 2]])
		draw_polygon(PackedVector2Array([a, b, c]), flat)
		if show_tris:
			draw_line(a, b, BORDER_TRI_WIRE_COLOR, 1.0)
			draw_line(b, c, BORDER_TRI_WIRE_COLOR, 1.0)
			draw_line(c, a, BORDER_TRI_WIRE_COLOR, 1.0)
		k += 3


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
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	for f in face_count:
		var fi: Vector3i = _session.face_indices(f)
		var is_sel: bool = _session.selected_faces.has(f)
		var is_hov: bool = _session.hovered_face == f
		if not is_sel and not is_hov:
			continue
		if _session.is_entry_hidden(_session.layer_for_face(f)):
			continue
		# Mirror Mode: faces entirely on the right half are read-only — no
		# overlay since the user can't select / hover them there.
		if mirror_on \
				and MirrorNormalize.side_of(pts[fi.x].x, axis_x) > 0 \
				and MirrorNormalize.side_of(pts[fi.y].x, axis_x) > 0 \
				and MirrorNormalize.side_of(pts[fi.z].x, axis_x) > 0:
			continue
		var tri := PackedVector2Array([
			_view.world_to_screen(pts[fi.x]),
			_view.world_to_screen(pts[fi.y]),
			_view.world_to_screen(pts[fi.z]),
		])
		var col := _setting_color(KEY_FACE_SELECT_COLOR, FACE_SELECT_DEFAULT_COLOR) if is_sel else _setting_color(KEY_FACE_HOVER_COLOR, FACE_HOVER_DEFAULT_COLOR)
		var fill_colors := PackedColorArray([col, col, col])
		draw_polygon(tri, fill_colors)


# Layer mode: tint the fill of every face whose owning layer is selected (or
# hovered) so a whole-layer pick reads clearly. Faces resolve to a canonical
# layer index via layer_for_face → entry_to_layer_index, matching the
# selection model. Hidden layers are skipped (they aren't drawn anyway).
func _draw_layer_mode_highlights() -> void:
	if _session.edit_mode != MODE_LAYER:
		return
	var pts: PackedVector2Array = _session.current_polygon()
	if pts.size() < 3:
		return
	var sel_col: Color = _setting_color(KEY_FACE_SELECT_COLOR, FACE_SELECT_DEFAULT_COLOR)
	var hov_col: Color = _setting_color(KEY_FACE_HOVER_COLOR, FACE_HOVER_DEFAULT_COLOR)
	var hovered: int = _session.hovered_layer
	for f in _session.face_count():
		var owner: int = _session.entry_to_layer_index(_session.layer_for_face(f))
		if _session.is_layer_hidden(owner):
			continue
		var is_sel: bool = _session.is_layer_selected(owner)
		var is_hov: bool = owner == hovered
		if not is_sel and not is_hov:
			continue
		var fi: Vector3i = _session.face_indices(f)
		if fi.x < 0 or fi.y < 0 or fi.z < 0:
			continue
		var tri := PackedVector2Array([
			_view.world_to_screen(pts[fi.x]),
			_view.world_to_screen(pts[fi.y]),
			_view.world_to_screen(pts[fi.z]),
		])
		var col: Color = sel_col if is_sel else hov_col
		draw_polygon(tri, PackedColorArray([col, col, col]))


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

	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	for e in edge_count:
		var ep: Vector2i = _session.edge_endpoints(e)
		var owner_layer: int = _session.entry_to_layer_index(_session.layer_for_edge(e))
		if _session.is_layer_hidden(owner_layer):
			continue
		var a := _view.world_to_screen(pts[ep.x])
		var b := _view.world_to_screen(pts[ep.y])
		var on_active: bool = owner_layer == active_layer
		# Mirror Mode: edge with both endpoints on the right half is a
		# read-only mirror; downgrade selection/hover overlays for it.
		var is_right_edge: bool = mirror_on \
				and MirrorNormalize.side_of(pts[ep.x].x, axis_x) > 0 \
				and MirrorNormalize.side_of(pts[ep.y].x, axis_x) > 0
		# Selection / hover overlays always render (so a grabbed edge stays
		# visible even when the global show toggle is off). Hover previews
		# any edge under the cursor — clicking a non-active edge switches
		# the active layer and then selects it, so the preview must be
		# visible across layers.
		if sel_edges.has(e) and not is_right_edge:
			draw_line(a, b, select_color, select_width)
		elif hov_edge == e and not is_right_edge:
			draw_line(a, b, hover_color, hover_width)
		elif show_edges:
			var col := base_color if on_active else Color(base_color.r, base_color.g, base_color.b, base_color.a * EDGE_NON_ACTIVE_ALPHA)
			if is_right_edge:
				col = Color(col.r, col.g, col.b, col.a * MIRROR_READONLY_ALPHA)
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
	# When any layer is hidden, only draw vertices referenced by a visible
	# layer; an empty dict means "nothing hidden" (skip the per-vertex filter).
	var visible_verts: Dictionary = _session.visible_vertex_set()
	var base_color: Color = _setting_color(KEY_VERTEX_COLOR, VERTEX_DEFAULT_COLOR)
	var hover_color: Color = _setting_color(KEY_VERTEX_HOVER_COLOR, VERTEX_HOVER_DEFAULT_COLOR)
	var select_color: Color = _setting_color(KEY_VERTEX_SELECT_COLOR, VERTEX_SELECT_DEFAULT_COLOR)
	var base_radius: float = _setting_float(KEY_VERTEX_RADIUS, VERTEX_DEFAULT_RADIUS)
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	# Linked (paired) vertices get a ring border; non-linked verts are bare dots.
	var paired := {}
	if _session.edited_resource != null:
		for vp in _session.edited_resource.vertex_pairs:
			paired[vp] = true
	for i in pts.size():
		var is_sel: bool = selected.has(i)
		var is_hov: bool = hovered == i
		# Skip vertices that belong only to hidden layers.
		if not visible_verts.is_empty() and not visible_verts.has(i):
			continue
		# Mirror Mode: the right half is a read-only reflection of the left, so
		# its vertices can never be selected or dragged — never draw handles
		# there (this also drops the right-half copies of any hidden layer).
		if mirror_on and MirrorNormalize.side_of(pts[i].x, axis_x) > 0:
			continue
		# Hover-only mode keeps the dots out of the way until the cursor is
		# near; selected dots stay visible so the user can see their pick.
		if hover_only_vertices and not is_sel and not is_hov:
			continue
		var p := _view.world_to_screen(pts[i])
		var is_locked: bool = _session.is_vertex_locked(i)
		# Vertex on a non-active layer renders dimmer; selection / hover
		# highlights only apply to active-layer verts (the user can't
		# select / drag a non-active vertex without first switching layer).
		var pos_in: int = active_verts.bsearch(i)
		var on_active: bool = pos_in < active_verts.size() and active_verts[pos_in] == i
		var color: Color
		if is_locked:
			color = VERTEX_LOCKED_COLOR
		elif is_sel:
			# Selected verts highlight (blue) on any layer — cross-layer selection.
			color = select_color
		else:
			color = base_color
		# Dim only non-selected verts on a non-active layer; a selected vert stays
		# at full strength so the cross-layer selection reads clearly.
		if not on_active and not is_sel:
			color = Color(color.r, color.g, color.b, color.a * 0.35)
		var radius := base_radius + (2.0 if is_sel else 0.0)
		# Hover ring renders on any layer's vertex — clicking previews into
		# a layer-switch + select, so the preview affordance is cross-layer.
		if is_hov:
			draw_circle(p, radius + 3.0, hover_color, false)
		draw_circle(p, radius, color)
		# Ring border marks a linked (paired) vertex.
		if paired.has(i):
			var ring_col: Color = PAIR_RING_COLOR
			if not on_active:
				ring_col = Color(ring_col.r, ring_col.g, ring_col.b, ring_col.a * 0.35)
			draw_circle(p, radius + 2.0, ring_col, false, 2.0, true)
		if is_locked:
			# Tiny black inset to read clearly as "locked" even against a light fill.
			draw_circle(p, max(1.0, radius - 1.5), Color(0, 0, 0, 0.85))


func _draw_preview() -> void:
	if _session == null or _session.preview_mode == PREVIEW_NONE:
		return
	if not _preview_valid:
		return
	match _session.preview_mode:
		PREVIEW_TRI, PREVIEW_TRI_POLY:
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
				var a := _view.world_to_screen(line[0])
				var b := _view.world_to_screen(line[1])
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
			var mid_screen: Vector2 = _view.world_to_screen(mid_world)
			draw_circle(mid_screen, 5.5, Color(0, 0, 0, 0.85), false)
			draw_circle(mid_screen, 5.0, PREVIEW_GHOST_OUTLINE)


func _draw_ghost_triangle(world_pts: PackedVector2Array) -> void:
	var screen_pts := PackedVector2Array()
	screen_pts.resize(3)
	for i in 3:
		screen_pts[i] = _view.world_to_screen(world_pts[i])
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
	var p: Vector2 = _view.world_to_screen(pts[_magnet_target])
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


# ---- Marquee selection --------------------------------------------------

func _marquee_hits() -> PackedInt32Array:
	# Returns the indices (sorted ascending) of elements fully inside the marquee
	# in the active mode.
	var hits := PackedInt32Array()
	if _session == null or not _session.has_target():
		return hits
	var rect: Rect2 = _marquee.rect()
	var pts: PackedVector2Array = _session.current_polygon()
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	match _session.edit_mode:
		MODE_VERTEX:
			for i in pts.size():
				# Mirror Mode: right-half verts aren't selectable.
				if mirror_on and MirrorNormalize.side_of(pts[i].x, axis_x) > 0:
					continue
				if rect.has_point(_view.world_to_screen(pts[i])):
					hits.push_back(i)
		MODE_EDGE:
			var ec: int = _session.edge_count()
			for e in ec:
				var ep: Vector2i = _session.edge_endpoints(e)
				if mirror_on and MirrorNormalize.side_of(pts[ep.x].x, axis_x) > 0 \
						and MirrorNormalize.side_of(pts[ep.y].x, axis_x) > 0:
					continue
				if rect.has_point(_view.world_to_screen(pts[ep.x])) and rect.has_point(_view.world_to_screen(pts[ep.y])):
					hits.push_back(e)
		MODE_FACE:
			var fc: int = _session.face_count()
			for f in fc:
				var fi: Vector3i = _session.face_indices(f)
				if mirror_on and MirrorNormalize.side_of(pts[fi.x].x, axis_x) > 0 \
						and MirrorNormalize.side_of(pts[fi.y].x, axis_x) > 0 \
						and MirrorNormalize.side_of(pts[fi.z].x, axis_x) > 0:
					continue
				if (rect.has_point(_view.world_to_screen(pts[fi.x]))
					and rect.has_point(_view.world_to_screen(pts[fi.y]))
					and rect.has_point(_view.world_to_screen(pts[fi.z]))):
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
	_drag_orig_polygons = _session.current_polygons().duplicate(true)
	_drag_polygons_rewired = false


# Layer mode drag-start: ensure the pressed layer is part of the selection
# (plain → replace, Shift → add) before moving the whole selection's vertices.
func _begin_layer_drag_from_press() -> void:
	if _session == null or not _session.has_target():
		return
	if not _session.is_layer_selected(_pressed_layer):
		_session.select_layer(_pressed_layer, _press_shift)
	_drag_move.begin(_session.current_polygon(), _press_pos)
	_drag_orig_polygons = _session.current_polygons().duplicate(true)
	_drag_polygons_rewired = false


func _apply_drag_move(screen_pos: Vector2) -> void:
	if not _drag_move.active or not _session.has_target():
		return
	_drag_move.update(screen_pos)
	var delta_screen: Vector2 = _drag_move.current_screen - _drag_move.press_screen
	var delta_world: Vector2 = delta_screen / _view.zoom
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
	# The whole cross-layer selection moves together — no active-layer gate.
	# (Locked verts are still filtered out; Mirror counterparts handled below.)
	var indices: PackedInt32Array = _session.filter_out_locked(_session.implied_vertex_set())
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
		var threshold_world: float = MAGNET_HIT_RADIUS_PX / _view.zoom
		var cursor_world: Vector2 = _view.screen_to_world(_drag_move.current_screen)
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
			var press_world: Vector2 = _view.screen_to_world(_drag_move.press_screen)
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
	var mirror_on: bool = _session.mirror_enabled
	var axis_x: float = _session.mirror_axis_x
	# Keep every moving vertex (and its mirror image, if any) inside the
	# frame. Done last so it overrides snap / magnet / shift-axis.
	delta_world = DragMove.clamp_delta_to_frame(
			delta_world, indices, _drag_move.original_pts,
			counterparts, mirror_on, axis_x, float(_session.frame_size))
	var mirror_delta := Vector2(-delta_world.x, delta_world.y)
	for i in sorted:
		if processed.has(i):
			continue
		var placed: Vector2 = _snap_to_grid_if_absolute(_drag_move.original_pts[i] + delta_world, step, absolute_snap)
		# Mirror Mode: pin on-axis verts to the axis; block left↔right crossing.
		if mirror_on:
			placed = MirrorNormalize.clamp_to_authoritative_side(
					_drag_move.original_pts[i], placed, axis_x)
		new_pts[i] = placed
		processed[i] = true
		var m: int = int(counterparts.get(i, -1))
		if m >= 0 and m != i and not processed.has(m):
			# When mirror is on, force the counterpart to be the exact reflection
			# of `placed` so any clamping on the primary propagates and the
			# invariant holds tick-by-tick (no waiting for normalize).
			if mirror_on:
				new_pts[m] = Vector2(2.0 * axis_x - placed.x, placed.y)
			else:
				new_pts[m] = _snap_to_grid_if_absolute(_drag_move.original_pts[m] + mirror_delta, step, absolute_snap)
			processed[m] = true

	_session.write_polygon_preview(new_pts)
	# Mirror Mode: when an on-axis vert is dragged off the axis, the right-half
	# polygon_layer entries that referenced it would visually rip toward the
	# new (left-side) position. Rewire those entries to point at the axis-twin
	# (its mirror counterpart) for the duration of the drag. Commit-time
	# normalize rebuilds the right half from scratch, so this stays preview-only.
	if mirror_on:
		_apply_mirror_topology_preview(new_pts, counterparts, axis_x)
	queue_redraw()


func _apply_mirror_topology_preview(new_pts: PackedVector2Array,
		counterparts: Dictionary, axis_x: float) -> void:
	var eps: float = 0.5  # matches MirrorNormalize.EPS
	var splits: Dictionary = {}  # dragged-off-axis idx -> counterpart idx
	for key in counterparts.keys():
		var i: int = int(key)
		if i < 0 or i >= _drag_move.original_pts.size():
			continue
		var orig: Vector2 = _drag_move.original_pts[i]
		if absf(orig.x - axis_x) > eps:
			continue  # didn't start on axis
		if i >= new_pts.size():
			continue
		if absf(new_pts[i].x - axis_x) <= eps:
			continue  # still on axis
		var m: int = int(counterparts[key])
		if m < 0 or m == i:
			continue
		splits[i] = m
	if splits.is_empty():
		if _drag_polygons_rewired:
			# Vertex went off-axis earlier this drag, now back on — restore.
			_session.write_polygons_preview(_drag_orig_polygons, _session.layer_kind)
			_drag_polygons_rewired = false
		return
	var rewired: Array = []
	var changed: bool = false
	for entry in _drag_orig_polygons:
		if not (entry is PackedInt32Array):
			rewired.append(entry)
			continue
		var pe: PackedInt32Array = entry
		# Swap split-vert references only if the entry has some OTHER vert
		# currently on the right side — i.e. the entry is the right-half
		# mirror, not the authoritative left-half. Spanning self-mirror
		# polygons (verts on both sides) get swapped too; that distorts
		# them during drag but matches what normalize will do at commit.
		var has_right_other: bool = false
		for vi in pe:
			if splits.has(vi):
				continue
			if vi >= 0 and vi < new_pts.size() and new_pts[vi].x > axis_x + eps:
				has_right_other = true
				break
		if not has_right_other:
			rewired.append(pe)
			continue
		var new_entry := PackedInt32Array()
		for vi in pe:
			if splits.has(vi):
				new_entry.append(int(splits[vi]))
			else:
				new_entry.append(vi)
		rewired.append(new_entry)
		changed = true
	if changed:
		_session.write_polygons_preview(rewired, _session.layer_kind)
		_drag_polygons_rewired = true
	elif _drag_polygons_rewired:
		_session.write_polygons_preview(_drag_orig_polygons, _session.layer_kind)
		_drag_polygons_rewired = false


# Restores the layer topology to its at-drag-start state. Cancel paths call
# this so the resource doesn't keep the mid-drag preview rewire. Commit
# paths skip it: normalize rebuilds layers from scratch anyway.
func _revert_drag_polygons_preview() -> void:
	if _drag_polygons_rewired and _session != null and _session.has_target():
		_session.write_polygons_preview(_drag_orig_polygons, _session.layer_kind)
	_drag_polygons_rewired = false
	_drag_orig_polygons = []


static func _snap_to_grid_if_absolute(p: Vector2, step: float, absolute: bool) -> Vector2:
	if not absolute or step <= 0.0:
		return p
	return Vector2(round(p.x / step) * step, round(p.y / step) * step)


func _commit_drag_move() -> void:
	if not _drag_move.active:
		_drag_merge_into_insert = false
		return
	var current_pts: PackedVector2Array = _session.current_polygon()
	if current_pts != _drag_move.original_pts:
		var ur: EditorUndoRedoManager = _session.undo_redo
		var action_name := _drag_action_name()
		if _drag_merge_into_insert:
			# Fold the position delta into the prior Insert-on-Edge action so
			# Ctrl+Z reverses the whole click-drag gesture in one step.
			action_name = "PolyPlus: Insert Vertex on Edge"
			ur.create_action(action_name, UndoRedo.MERGE_ALL)
		else:
			ur.create_action(action_name)
		_session.stage_polygon_change(ur, current_pts, _drag_move.original_pts)
		ur.commit_action()
		_session.notify_polygon_mutated(action_name)
	# Normalize rebuilds polygon_layers from scratch on commit, so the
	# mid-drag rewire stash can just be discarded — no restore needed.
	_drag_orig_polygons = []
	_drag_polygons_rewired = false
	_drag_move.end()
	_drag_merge_into_insert = false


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


# Esc cancels an active tool/state even when the canvas doesn't hold keyboard
# focus — e.g. right after arming a preview tool from the toolbar, where focus
# is still on the button. _gui_input only sees keys while focused, so route the
# cancel shortcut through unhandled input too. Only Esc is handled here (other
# shortcuts still require canvas focus), and only when there's actually
# something to cancel, so an idle Esc still propagates to the editor.
func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if not key.pressed or key.echo:
		return
	if _session == null or not _session.has_target() or _session.shortcuts == null:
		return
	# Only act while the PolyPlus tab is actually showing — these shortcuts are
	# scoped to the editor, not global (the canvas keeps a target across tabs).
	if not is_visible_in_tree():
		return
	var action: String = _session.shortcuts.match_event(key)
	# Paste the clipboard image as a reference. Routed here (in addition
	# to _dispatch_action) so Ctrl+V works even when a toolbar button holds focus.
	if action == "paste_reference":
		_session.paste_reference()
		get_viewport().set_input_as_handled()
		return
	if action != "cancel":
		return
	if _handle_escape():
		get_viewport().set_input_as_handled()


func _handle_mouse_button(event: InputEventMouseButton) -> void:
	# Reference adjust mode takes over LMB (drag-move) and wheel (scale) so the
	# reference image can be aligned. MMB still pans (falls through).
	if _session != null and _session.reference_adjust_mode and _session.ref_image.has_image():
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				grab_focus()
				_reference_dragging = true
				_reference_drag_last_world = _view.screen_to_world(event.position)
			else:
				if _reference_dragging:
					_session.save_reference()
				_reference_dragging = false
			accept_event()
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			_session.scale_reference(REFERENCE_SCALE_STEP, _view.screen_to_world(event.position))
			accept_event()
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			_session.scale_reference(1.0 / REFERENCE_SCALE_STEP, _view.screen_to_world(event.position))
			accept_event()
			return

	# In preview mode, intercept LMB (commit) and wheel (adjust). MMB still pans.
	if _session != null and _session.preview_mode != PREVIEW_NONE:
		if event.button_index == MOUSE_BUTTON_LEFT and event.pressed:
			grab_focus()
			_update_preview(event.position)
			_commit_preview()
			accept_event()
			return
		if event.button_index == MOUSE_BUTTON_WHEEL_UP and event.pressed:
			if _session.preview_mode == PREVIEW_TRI or _session.preview_mode == PREVIEW_TRI_POLY:
				_session.adjust_preview_size(true)
				accept_event()
				return
			if _session.preview_mode == PREVIEW_CUT:
				_session.adjust_preview_cut_t(true)
				accept_event()
				return
		if event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
			if _session.preview_mode == PREVIEW_TRI or _session.preview_mode == PREVIEW_TRI_POLY:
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
			_pan_start_offset = _view.offset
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
		_view.zoom_at(event.position, ZOOM_STEP)
		_save_view_state()
		zoom_changed.emit(_view.zoom)
		queue_redraw()
		accept_event()
		return
	if event.button_index == MOUSE_BUTTON_WHEEL_DOWN and event.pressed:
		_view.zoom_at(event.position, 1.0 / ZOOM_STEP)
		_save_view_state()
		zoom_changed.emit(_view.zoom)
		queue_redraw()
		accept_event()
		return

	if event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			grab_focus()
			# Edge-insert mode commits a new vertex when the ghost is valid
			# under the cursor, then primes the drag-move pipeline so the
			# same gesture can reposition the new vertex without releasing.
			if _edge_insert_valid and _session != null:
				var new_idx: int = _session.insert_vertex_on_poly_edge(
						_edge_insert_world, _edge_insert_outline_idx)
				_edge_insert_valid = false
				if new_idx >= 0:
					# Force MODE_VERTEX so the drag pipeline's
					# implied_vertex_set() resolves the new vertex correctly.
					# (In MODE_EDGE / MODE_FACE the selection arrays are
					# indexed as edges / faces, so a raw vertex index there
					# would be meaningless.) Matches Godot's native
					# Polygon2D editor, which only has vertex editing.
					# Done before the drag state setup because set_edit_mode
					# fires HINT_MODE → _on_mode_changed which clears
					# press / drag state.
					if _session.edit_mode != MODE_VERTEX:
						_session.set_edit_mode(MODE_VERTEX)
					_session.select_only(new_idx)
					_press_active = true
					_press_pos = event.position
					_press_shift = event.shift_pressed
					_pressed_index = new_idx
					_drag_merge_into_insert = true
					_drag_move.begin(_session.current_polygon(), event.position)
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
		_pan_start_offset = _view.offset
		return
	if _session == null or not _session.has_target():
		return
	_press_active = true
	_press_pos = pos
	_press_shift = shift
	# Layer mode: resolve a whole layer under the cursor; selection / drag are
	# layer-granular (see _on_lmb_release and the drag-start in motion).
	if _session.edit_mode == MODE_LAYER:
		_pressed_index = -1
		_pressed_layer = _layer_under_cursor(pos)
		queue_redraw()
		return
	_pressed_index = _hit_tester.hit_test_for_mode(pos)
	# Click-to-switch: if the hit element belongs to a non-active layer, switch
	# the active layer first for tool context. The switch no longer clears the
	# selection, so Shift accumulates across layers — the release path then adds
	# (Shift) or replaces (plain) via toggle_in_selection.
	if _pressed_index >= 0:
		var target_layer: int = _layer_index_for_hit(_pressed_index)
		if target_layer != _session.active_layer_index:
			_session.set_active_layer(target_layer)
	if _pressed_index < 0:
		_marquee.arm(pos, shift, _session.current_selection())
	queue_redraw()


# Resolves which active-layer-index (ACTIVE_LAYER_BLENDER / >=0 Polygon entry index)
# owns the element returned by the hit tester. Defaults to whichever layer
# is currently active so a no-op switch is the safe fallback when the cache
# provenance can't be resolved.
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


# Layer mode: resolve the canonical layer index under the cursor. Tries a face
# hit first (covers Blender triangles and triangulated Polygon fills), then
# falls back to an edge / vertex hit. Returns NO_LAYER_HOVER when nothing (or
# only a hidden layer) is under the cursor.
func _layer_under_cursor(pos: Vector2) -> int:
	if _session == null or not _session.has_target():
		return EditSession.NO_LAYER_HOVER
	var entry_idx: int = -1
	var f: int = _hit_tester.hit_test_face(pos)
	if f >= 0:
		entry_idx = _session.layer_for_face(f)
	if entry_idx < 0:
		var e: int = _hit_tester.hit_test_edge(pos)
		if e >= 0:
			entry_idx = _session.layer_for_edge(e)
	if entry_idx < 0:
		var v: int = _hit_tester.hit_test_vertex(pos)
		if v >= 0:
			var owners: Array = _session.layers_for_vertex(v)
			if not owners.is_empty():
				entry_idx = int(owners[0])
	if entry_idx < 0:
		return EditSession.NO_LAYER_HOVER
	if _session.is_entry_hidden(entry_idx):
		return EditSession.NO_LAYER_HOVER
	return _session.entry_to_layer_index(entry_idx)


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
	var threshold_world: float = EDGE_INSERT_HIT_RADIUS_PX / _view.zoom
	var best_d_sq: float = threshold_world * threshold_world
	var best_pt: Vector2 = Vector2.ZERO
	var best_outline_idx: int = -1
	var cursor_world: Vector2 = _view.screen_to_world(screen_pos)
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
	var p: Vector2 = _view.world_to_screen(_edge_insert_world)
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
	var hit_v: int = _hit_tester.hit_test_vertex(screen_pos)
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
		_pressed_layer = EditSession.NO_LAYER_HOVER
		queue_redraw()
		return
	# Layer mode: a click (no drag) selects the layer under the cursor, or
	# clears the selection when clicking empty space.
	if _session.edit_mode == MODE_LAYER:
		if _press_pos.distance_to(pos) < DragMove.THRESHOLD:
			if _pressed_layer != EditSession.NO_LAYER_HOVER:
				_session.select_layer(_pressed_layer, _press_shift)
			elif not _press_shift:
				_session.clear_selection()
		_pressed_layer = EditSession.NO_LAYER_HOVER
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
	_last_mouse_screen = event.position
	cursor_world_changed.emit(_view.screen_to_world(event.position))
	if _reference_dragging:
		if _session == null or not _session.ref_image.has_image():
			_reference_dragging = false
			return
		var w := _view.screen_to_world(event.position)
		_session.move_reference(w - _reference_drag_last_world, false)
		_reference_drag_last_world = w
		return
	if _space_panning:
		_view.pan_from(_pan_start_offset, event.position - _space_pan_press_pos)
		queue_redraw()
		return
	if _mmb_pressed:
		if not _mmb_panning and _mmb_press_pos.distance_to(event.position) >= MMB_PAN_THRESHOLD:
			_mmb_panning = true
		if _mmb_panning:
			_view.pan_from(_pan_start_offset, event.position - _mmb_press_pos)
			queue_redraw()
			return

	if _session != null and _session.preview_mode != PREVIEW_NONE:
		_update_preview(event.position)
		queue_redraw()
		return

	if _drag_move.active:
		_apply_drag_move(event.position)
		return

	if _press_active and _session.edit_mode == MODE_LAYER and _pressed_layer != EditSession.NO_LAYER_HOVER:
		if _press_pos.distance_to(event.position) >= DragMove.THRESHOLD:
			_begin_layer_drag_from_press()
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
			_session.set_hovered_vertex(_filter_hidden_vertex(_hit_tester.hit_test_vertex(pos)))
			_session.set_hovered_edge(-1)
			_session.set_hovered_face(-1)
		MODE_EDGE:
			_session.set_hovered_edge(_filter_hidden_edge(_hit_tester.hit_test_edge(pos)))
			_session.set_hovered_vertex(-1)
			_session.set_hovered_face(-1)
		MODE_FACE:
			_session.set_hovered_face(_filter_hidden_face(_hit_tester.hit_test_face(pos)))
			_session.set_hovered_vertex(-1)
			_session.set_hovered_edge(-1)
		MODE_LAYER:
			_session.set_hovered_layer(_layer_under_cursor(pos))
			_session.set_hovered_vertex(-1)
			_session.set_hovered_edge(-1)
			_session.set_hovered_face(-1)


# Hover hit-tests resolve against every layer; drop the result when it lands
# on a hidden layer so hidden geometry is non-interactive (no hover, and thus
# no click-select / drag, which both key off the hovered index).
func _filter_hidden_vertex(v: int) -> int:
	if v < 0 or _session.hidden_layers.is_empty():
		return v
	for entry_idx in _session.layers_for_vertex(v):
		if not _session.is_entry_hidden(entry_idx):
			return v
	return -1


func _filter_hidden_edge(e: int) -> int:
	if e < 0 or _session.hidden_layers.is_empty():
		return e
	return -1 if _session.is_entry_hidden(_session.layer_for_edge(e)) else e


func _filter_hidden_face(f: int) -> int:
	if f < 0 or _session.hidden_layers.is_empty():
		return f
	return -1 if _session.is_entry_hidden(_session.layer_for_face(f)) else f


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
		"mode_layer":
			_session.set_edit_mode(MODE_LAYER)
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
			if not _session.has_selection() and _session.active_layer_index >= 0:
				GeometryOps.remove_polygon_layer(_session, _session.active_layer_index)
			else:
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
		"preview_paint_avg":
			_session.set_preview_mode(PREVIEW_NONE if _session.preview_mode == PREVIEW_PAINT_AVG else PREVIEW_PAINT_AVG)
		"preview_subdivide":
			_session.set_preview_mode(PREVIEW_NONE if _session.preview_mode == PREVIEW_SUBDIVIDE else PREVIEW_SUBDIVIDE)
		"toggle_mirror":
			_session.set_mirror_enabled(not _session.mirror_enabled)
		"toggle_test_seamless":
			_session.set_test_seamless_enabled(not _session.test_seamless_enabled)
		"toggle_magnet":
			_session.set_vertex_magnet(not _session.vertex_magnet_enabled)
		"toggle_absolute_snap":
			_session.set_absolute_snap_enabled(not _session.absolute_snap_enabled)
		"toggle_edge_insert":
			_session.set_poly_edge_insert_enabled(not _session.poly_edge_insert_enabled)
		"paste_reference":
			_session.paste_reference()
		"goto_blender_layer":
			_session.set_active_layer(EditSession.ACTIVE_LAYER_BLENDER)
		"new_polygon_layer":
			_session.add_polygon_layer()
		"lock_toggle":
			if _session.edit_mode == MODE_VERTEX:
				var locked: PackedInt32Array = _session.selected_vertices.duplicate()
				if not locked.is_empty():
					_session.toggle_locks(locked)
		"merge_verts":
			GeometryOps.merge_selected_verts(_session)
		"create_edge":
			GeometryOps.create_edge_chord_split(_session)
		"subdivide_edges":
			GeometryOps.subdivide_selected_edges(_session)
		"compact_verts":
			GeometryOps.compact(_session)
		"triangle_cut":
			GeometryOps.triangle_cut(_session)
		"split_verts":
			GeometryOps.split_selected_verts(_session)
		"fill_tri_verts":
			GeometryOps.fill_triangle_from_verts(_session)
		"fill_tri_edges":
			GeometryOps.fill_triangle_from_edges(_session)
		"pair_verts":
			if _session.edit_mode == MODE_VERTEX:
				var sel: PackedInt32Array = _session.selected_vertices.duplicate()
				if sel.size() >= 2:
					_session.toggle_pair(sel)
		"detach_faces":
			GeometryOps.detach_selected_faces(_session)
		"preview_tri_poly":
			_session.set_preview_mode(PREVIEW_NONE if _session.preview_mode == PREVIEW_TRI_POLY else PREVIEW_TRI_POLY)
		"file_new", "open_shortcuts":
			host_action_requested.emit(action)
		_:
			return false
	return true


func _update_preview(screen_pos: Vector2) -> void:
	if _session == null or _session.preview_mode == PREVIEW_NONE:
		return
	var world := _view.screen_to_world(screen_pos)
	_preview_cursor_world = _snap_world(world)
	match _session.preview_mode:
		PREVIEW_TRI, PREVIEW_TRI_POLY:
			_preview_valid = _session.has_target()
		PREVIEW_TRI_E:
			# Stitch only ever expands the shape — when the cursor sits inside a
			# Blender triangle of the active layer show no preview at all; the tool
			# is for adding triangles to the silhouette, never inside it.
			# Only the active layer's faces suppress the preview; other layers are ignored.
			var inside_face := _filter_hidden_face(_hit_tester.hit_test_face(screen_pos))
			if inside_face >= 0 and _session.face_is_blender(inside_face) \
					and _session.entry_to_layer_index(_session.layer_for_face(inside_face)) == _session.active_layer_index:
				_preview_hit_edge = -1
				_preview_valid = false
			else:
				_preview_hit_edge = PreviewTools.find_nearest_edge_world(
					_session, world, PreviewTools.STITCH_MAX_DIST_WORLD)
				_preview_valid = _preview_hit_edge >= 0
				# Pin the new vertex to the outside of the targeted edge so it
				# never folds a triangle inward. Clamping the shared cursor here
				# covers both the ghost and the commit.
				if _preview_valid:
					_preview_cursor_world = PreviewTools.clamp_outside_edge(
						_session, _preview_hit_edge, _preview_cursor_world)
		PREVIEW_CUT:
			# Slice only cuts Blender-layer triangles. hit_test_face spans every
			# layer, so reject a hit that lands on a Polygon-layer triangle: the
			# button stays armed, but hovering one shows no ghost and commits
			# nothing (_preview_valid stays false, so _commit_preview bails).
			var f := _filter_hidden_face(_hit_tester.hit_test_face(screen_pos))
			if f >= 0 and _session.face_is_blender(f):
				_preview_hit_face = f
				var info: Dictionary = PreviewTools.cut_target_world(_session, f, world)
				_preview_cut_edge_k = int(info.get("edge_k", 0))
				_session.preview_cut_t = float(info.get("t", 0.5))
				_preview_valid = true
			else:
				_preview_hit_face = -1
				_preview_valid = false
		PREVIEW_PAINT, PREVIEW_PAINT_AVG:
			# Paint previews piggy-back on the regular hover highlight; no ghost.
			# Mirror right-half is read-only — suppress hover and disarm the commit.
			if _session.mirror_enabled \
					and MirrorNormalize.side_of(
							_view.screen_to_world(screen_pos).x,
							_session.mirror_axis_x) > 0:
				_session.set_hovered_vertex(-1)
				_session.set_hovered_edge(-1)
				_session.set_hovered_face(-1)
				_session.set_hovered_layer(EditSession.NO_LAYER_HOVER)
				_preview_valid = false
			else:
				_update_hover(screen_pos)
				_preview_valid = true
		PREVIEW_SUBDIVIDE:
			# Subdivide ghost lives on the edge midpoint of whichever edge the
			# cursor is closest to. `_preview_hit_edge` carries the index so
			# `_commit_preview` can invoke the op without re-hit-testing.
			_preview_hit_edge = _filter_hidden_edge(_hit_tester.hit_test_edge(screen_pos))
			_preview_valid = _preview_hit_edge >= 0


func _mmb_instant_paint(screen_pos: Vector2) -> void:
	if _session == null or not _session.has_target():
		return
	if _session.mirror_enabled \
			and MirrorNormalize.side_of(
					_view.screen_to_world(screen_pos).x,
					_session.mirror_axis_x) > 0:
		return
	if _session.edit_mode == MODE_LAYER:
		var lyr: int = _layer_under_cursor(screen_pos)
		if lyr == EditSession.NO_LAYER_HOVER:
			return
		var verts: PackedInt32Array = _session.layer_verts(lyr)
		if not verts.is_empty():
			PaintTools.paint_vertices(_session, verts, _session.paint_color)
		return
	var hit: int = _hit_tester.hit_test_for_mode(screen_pos)
	var target: PackedInt32Array = PaintTools.resolve_paint_target(_session, hit)
	if target.is_empty():
		return
	PaintTools.paint_vertices(_session, target, _session.paint_color)


# ---- Pickers ------------------------------------------------------------

func _open_live_picker(screen_pos: Vector2) -> void:
	_pickers.open_live_picker(_hit_tester.hit_test_for_mode(screen_pos))


func _open_ribbon_picker(_screen_pos: Vector2) -> void:
	_pickers.open_ribbon_picker()


func _commit_preview() -> void:
	if _session == null or _session.preview_mode == PREVIEW_NONE:
		return
	if not _preview_valid:
		return
	match _session.preview_mode:
		PREVIEW_TRI:
			PreviewTools.commit_new_triangle(
				_session, _preview_cursor_world, _session.preview_size)
		PREVIEW_TRI_POLY:
			PreviewTools.commit_new_poly_triangle(
				_session, _preview_cursor_world, _session.preview_size)
		PREVIEW_TRI_E:
			PreviewTools.commit_stitch(
				_session, _preview_hit_edge, _preview_cursor_world)
		PREVIEW_CUT:
			PreviewTools.commit_cut(
				_session, _preview_hit_face, _preview_cut_edge_k, _session.preview_cut_t)
		PREVIEW_PAINT:
			if _session.edit_mode == MODE_LAYER:
				var lyr: int = _session.hovered_layer
				if lyr != EditSession.NO_LAYER_HOVER:
					var verts: PackedInt32Array = _session.layer_verts(lyr)
					if not verts.is_empty():
						PaintTools.paint_vertices(_session, verts, _session.paint_color)
			else:
				var hit_p: int = _hit_tester.hit_test_for_mode(_last_mouse_screen)
				var target: PackedInt32Array = PaintTools.resolve_paint_target(_session, hit_p)
				if not target.is_empty():
					PaintTools.paint_vertices(_session, target, _session.paint_color)
		PREVIEW_PAINT_AVG:
			if _session.edit_mode == MODE_LAYER:
				var lyr: int = _session.hovered_layer
				if lyr != EditSession.NO_LAYER_HOVER:
					PaintTools.paint_avg_layer(_session, lyr)
			else:
				var hit_a: int = _hit_tester.hit_test_for_mode(_last_mouse_screen)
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
		_revert_drag_polygons_preview()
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
		if not _view.initialized:
			_recenter_view()
		queue_redraw()
	elif what == NOTIFICATION_VISIBILITY_CHANGED and is_visible_in_tree():
		if not _view.initialized:
			_recenter_view()
		grab_focus()
