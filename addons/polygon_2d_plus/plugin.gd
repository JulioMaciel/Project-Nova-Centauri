@tool
extends EditorPlugin

const PLUGIN_NAME := "PolyPlus"
const LOG_PREFIX := "[PolyPlus]"
const MainScreen := preload("res://addons/polygon_2d_plus/editor/main_screen.gd")
const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")
const PolyPlusArtScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_art.gd")
const PolyPlusInstanceScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_instance.gd")
const ShortcutRegistry := preload("res://addons/polygon_2d_plus/editor/shortcuts/shortcut_registry.gd")

var _main_screen: Control = null
var _session: RefCounted = null


func _enter_tree() -> void:
	print("%s plugin enabled" % LOG_PREFIX)
	_session = EditSession.new(get_undo_redo())
	_session.shortcuts = ShortcutRegistry.new()

	_main_screen = MainScreen.new()
	_main_screen.name = PLUGIN_NAME
	_main_screen.hide()
	EditorInterface.get_editor_main_screen().add_child(_main_screen)
	_main_screen.bind(_session)

	var sel := EditorInterface.get_selection()
	if sel and not sel.selection_changed.is_connected(_on_editor_selection_changed):
		sel.selection_changed.connect(_on_editor_selection_changed)


func _exit_tree() -> void:
	var sel := EditorInterface.get_selection()
	if sel and sel.selection_changed.is_connected(_on_editor_selection_changed):
		sel.selection_changed.disconnect(_on_editor_selection_changed)

	if _main_screen != null:
		_main_screen.queue_free()
		_main_screen = null
	_session = null


func _has_main_screen() -> bool:
	return true


func _get_plugin_name() -> String:
	return PLUGIN_NAME


func _get_plugin_icon() -> Texture2D:
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon("Polygon2D", "EditorIcons"):
		return theme.get_icon("Polygon2D", "EditorIcons")
	return null


func _make_visible(visible: bool) -> void:
	if _main_screen != null:
		_main_screen.visible = visible


# Two entry points feed `set_resource`:
#   1. FileSystem-tab click on a `PolyPlusArt` .tres → Godot routes the
#      Resource selection to `_handles` / `_edit`.
#   2. Scene-tree click on a `PolyPlusInstance` → we follow the node's
#      `art` ref into the editor.
func _handles(object: Object) -> bool:
	if object == null:
		return false
	if object is Resource and (object as Resource).get_script() == PolyPlusArtScript:
		return true
	if object is Polygon2D and (object as Polygon2D).get_script() == PolyPlusInstanceScript:
		return true
	return false


func _edit(object: Object) -> void:
	if _session == null or object == null:
		return
	var art := _resolve_art(object)
	if art == null:
		return
	EditorInterface.set_main_screen_editor(PLUGIN_NAME)
	_session.set_resource(art)


func _on_editor_selection_changed() -> void:
	if _session == null:
		return
	var sel := EditorInterface.get_selection()
	if sel == null:
		return
	for node in sel.get_selected_nodes():
		var art := _resolve_art(node)
		if art != null:
			_session.set_resource(art)
			return


# Returns the PolyPlusArt to load for the given object — the object itself
# if it's a PolyPlusArt resource, the `art` ref if it's a PolyPlusInstance,
# null otherwise.
func _resolve_art(object: Object) -> Resource:
	if object is Resource and (object as Resource).get_script() == PolyPlusArtScript:
		return object as Resource
	if object is Polygon2D and (object as Polygon2D).get_script() == PolyPlusInstanceScript:
		var art = (object as Polygon2D).get("art")
		if art != null and art is Resource and (art as Resource).get_script() == PolyPlusArtScript:
			return art as Resource
	return null
