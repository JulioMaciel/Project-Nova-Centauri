@tool
extends EditorPlugin

const NodeScript := preload("res://addons/polygon2d_bordered/bordered_polygon_2d.gd")
const EdgeToolScript := preload("res://addons/polygon2d_bordered/border_edge_tool.gd")
const InspectorPluginScript := preload("res://addons/polygon2d_bordered/bordered_polygon_inspector_plugin.gd")

var _edge_tool: RefCounted
var _inspector_plugin: EditorInspectorPlugin


func _enter_tree() -> void:
	add_custom_type("BorderedPolygon2D", "Polygon2D", NodeScript, null)
	_edge_tool = EdgeToolScript.new()
	_edge_tool.undo_redo = get_undo_redo()
	_inspector_plugin = InspectorPluginScript.new()
	_inspector_plugin.undo_redo = get_undo_redo()
	add_inspector_plugin(_inspector_plugin)


func _exit_tree() -> void:
	remove_custom_type("BorderedPolygon2D")
	if _edge_tool:
		_edge_tool.cleanup()
		_edge_tool = null
	if _inspector_plugin:
		remove_inspector_plugin(_inspector_plugin)
		_inspector_plugin = null


func _handles(object: Object) -> bool:
	return object is Polygon2D and (object as Polygon2D).get_script() == NodeScript


func _forward_canvas_gui_input(event: InputEvent) -> bool:
	if _edge_tool == null:
		return false
	return _edge_tool.handle_input(event)
