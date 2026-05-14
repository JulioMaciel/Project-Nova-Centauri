@tool
extends EditorPlugin

const InspectorPluginScript := preload("res://addons/polygon2d_plus/polygon2d_inspector_plugin.gd")
const VertexColorToolScript := preload("res://addons/polygon2d_plus/polygon2d_vertex_color_tool.gd")
const VertexNudgeToolScript := preload("res://addons/polygon2d_plus/polygon2d_vertex_nudge_tool.gd")
const GridStepToolScript := preload("res://addons/polygon2d_plus/polygon2d_grid_step_tool.gd")
const InspectorLockScript := preload("res://addons/polygon2d_plus/polygon2d_inspector_lock.gd")
const VertexSelectionScript := preload("res://addons/polygon2d_plus/polygon2d_vertex_selection.gd")
const BoxSelectToolScript := preload("res://addons/polygon2d_plus/polygon2d_box_select_tool.gd")

const HANDLE_RADIUS_PX := 7.0
const HANDLE_FILL := Color(1.0, 0.55, 0.0, 0.9)
const HANDLE_OUTLINE := Color(0.05, 0.05, 0.05, 1.0)
const UNSELECTED_RADIUS_PX := 4.0
const UNSELECTED_FILL := Color(1.0, 1.0, 1.0, 0.35)
const UNSELECTED_OUTLINE := Color(0.05, 0.05, 0.05, 0.9)
const MARQUEE_FILL := Color(0.3, 0.6, 1.0, 0.18)
const MARQUEE_BORDER := Color(0.3, 0.6, 1.0, 0.9)

var _inspector_plugin: EditorInspectorPlugin
var _vertex_color_tool: RefCounted
var _vertex_nudge_tool: RefCounted
var _grid_step_tool: RefCounted
var _inspector_lock: RefCounted
var _vertex_selection: RefCounted
var _box_select_tool: RefCounted


func _enter_tree() -> void:
	_inspector_plugin = InspectorPluginScript.new()
	_inspector_plugin.undo_redo = get_undo_redo()
	add_inspector_plugin(_inspector_plugin)

	_vertex_selection = VertexSelectionScript.new()
	_vertex_selection.setup()
	_vertex_selection.changed.connect(update_overlays)

	_vertex_color_tool = VertexColorToolScript.new()
	_vertex_color_tool.undo_redo = get_undo_redo()
	_vertex_color_tool.selection = _vertex_selection

	_grid_step_tool = GridStepToolScript.new()

	_vertex_nudge_tool = VertexNudgeToolScript.new()
	_vertex_nudge_tool.undo_redo = get_undo_redo()
	_vertex_nudge_tool.grid_step_tool = _grid_step_tool
	_vertex_nudge_tool.selection = _vertex_selection

	_box_select_tool = BoxSelectToolScript.new()
	_box_select_tool.selection = _vertex_selection
	_box_select_tool.overlay_owner = self
	_box_select_tool.undo_redo = get_undo_redo()

	_inspector_lock = InspectorLockScript.new()
	_inspector_lock.setup()

	set_process_input(true)


func _exit_tree() -> void:
	set_process_input(false)
	if _inspector_plugin:
		remove_inspector_plugin(_inspector_plugin)
		_inspector_plugin = null
	if _vertex_color_tool:
		_vertex_color_tool.cleanup()
		_vertex_color_tool = null
	if _vertex_nudge_tool:
		_vertex_nudge_tool.cleanup()
		_vertex_nudge_tool = null
	if _grid_step_tool:
		_grid_step_tool.cleanup()
		_grid_step_tool = null
	if _box_select_tool:
		_box_select_tool.cleanup()
		_box_select_tool = null
	if _inspector_lock:
		_inspector_lock.cleanup()
		_inspector_lock = null
	if _vertex_selection:
		_vertex_selection.cleanup()
		_vertex_selection = null


func _handles(object: Object) -> bool:
	return object is Polygon2D


func _forward_canvas_gui_input(event: InputEvent) -> bool:
	if _box_select_tool != null and _box_select_tool.handle_input(event):
		return true
	if _vertex_nudge_tool != null and _vertex_nudge_tool.handle_input(event):
		return true
	if _vertex_color_tool == null:
		return false
	return _vertex_color_tool.handle_input(event)


func _forward_canvas_draw_over_viewport(viewport_control: Control) -> void:
	if _vertex_selection == null or viewport_control == null:
		return
	var poly: Polygon2D = _vertex_selection.poly
	if poly == null or not is_instance_valid(poly):
		return
	var vp := EditorInterface.get_editor_viewport_2d()
	if vp == null:
		return

	var pts: PackedVector2Array = poly.polygon
	var to_screen: Transform2D = vp.global_canvas_transform * poly.get_global_transform()
	for i in pts.size():
		var p: Vector2 = to_screen * pts[i]
		if _vertex_selection.has_index(i):
			viewport_control.draw_circle(p, HANDLE_RADIUS_PX, HANDLE_FILL)
			viewport_control.draw_arc(p, HANDLE_RADIUS_PX, 0.0, TAU, 24, HANDLE_OUTLINE, 1.5)
		else:
			viewport_control.draw_circle(p, UNSELECTED_RADIUS_PX, UNSELECTED_FILL)
			viewport_control.draw_arc(p, UNSELECTED_RADIUS_PX, 0.0, TAU, 16, UNSELECTED_OUTLINE, 1.0)

	if _box_select_tool != null and _box_select_tool.is_dragging():
		var rect: Rect2 = _box_select_tool.get_marquee_rect()
		viewport_control.draw_rect(rect, MARQUEE_FILL, true)
		viewport_control.draw_rect(rect, MARQUEE_BORDER, false, 1.0)


func _input(event: InputEvent) -> void:
	if _grid_step_tool == null:
		return
	if not (event is InputEventKey):
		return
	if not _is_polygon2d_selected():
		return
	if _is_text_input_focused():
		return
	if _grid_step_tool.handle_input(event):
		get_viewport().set_input_as_handled()


func _is_polygon2d_selected() -> bool:
	for n in EditorInterface.get_selection().get_selected_nodes():
		if n is Polygon2D:
			return true
	return false


func _is_text_input_focused() -> bool:
	if not is_inside_tree():
		return false
	var focus_owner: Control = get_viewport().gui_get_focus_owner()
	if focus_owner == null:
		return false
	return focus_owner is LineEdit or focus_owner is TextEdit
