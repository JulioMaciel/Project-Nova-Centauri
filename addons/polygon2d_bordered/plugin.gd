@tool
extends EditorPlugin

const NodeScript := preload("res://addons/polygon2d_bordered/bordered_polygon_2d.gd")
const BorderToolScript := preload("res://addons/polygon2d_bordered/border_tool.gd")
const InspectorPluginScript := preload("res://addons/polygon2d_bordered/bordered_polygon_inspector_plugin.gd")

var _border_tool: RefCounted
var _inspector_plugin: EditorInspectorPlugin


func _enter_tree() -> void:
	add_custom_type("BorderedPolygon2D", "Polygon2D", NodeScript, null)
	_border_tool = BorderToolScript.new()
	_border_tool.undo_redo = get_undo_redo()
	_inspector_plugin = InspectorPluginScript.new()
	_inspector_plugin.undo_redo = get_undo_redo()
	add_inspector_plugin(_inspector_plugin)


func _exit_tree() -> void:
	remove_custom_type("BorderedPolygon2D")
	if _border_tool:
		_border_tool.cleanup()
		_border_tool = null
	if _inspector_plugin:
		remove_inspector_plugin(_inspector_plugin)
		_inspector_plugin = null


func _handles(object: Object) -> bool:
	return object is Polygon2D and (object as Polygon2D).get_script() == NodeScript


func _forward_canvas_gui_input(event: InputEvent) -> bool:
	if _border_tool == null:
		return false
	return _border_tool.handle_input(event)
