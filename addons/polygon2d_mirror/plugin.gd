@tool
extends EditorPlugin

const InspectorPluginScript := preload("res://addons/polygon2d_mirror/polygon2d_inspector_plugin.gd")
const VertexColorToolScript := preload("res://addons/polygon2d_mirror/polygon2d_vertex_color_tool.gd")

var _inspector_plugin: EditorInspectorPlugin
var _vertex_color_tool: RefCounted


func _enter_tree() -> void:
	_inspector_plugin = InspectorPluginScript.new()
	_inspector_plugin.undo_redo = get_undo_redo()
	add_inspector_plugin(_inspector_plugin)

	_vertex_color_tool = VertexColorToolScript.new()
	_vertex_color_tool.undo_redo = get_undo_redo()


func _exit_tree() -> void:
	if _inspector_plugin:
		remove_inspector_plugin(_inspector_plugin)
		_inspector_plugin = null
	if _vertex_color_tool:
		_vertex_color_tool.cleanup()
		_vertex_color_tool = null


func _handles(object: Object) -> bool:
	return object is Polygon2D


func _forward_canvas_gui_input(event: InputEvent) -> bool:
	if _vertex_color_tool == null:
		return false
	return _vertex_color_tool.handle_input(event)
