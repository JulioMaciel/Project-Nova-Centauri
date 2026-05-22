@tool
extends EditorPlugin

const PLUGIN_NAME := "PolyPlus"
const LOG_PREFIX := "[PolyPlus]"
const MainScreen := preload("res://addons/polygon_2d_plus/editor/main_screen.gd")
const InspectorPlugin := preload("res://addons/polygon_2d_plus/editor/inspector_plugin.gd")
const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")
const ShortcutRegistry := preload("res://addons/polygon_2d_plus/editor/shortcuts/shortcut_registry.gd")

var _main_screen: Control = null
var _inspector: EditorInspectorPlugin = null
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

	_inspector = InspectorPlugin.new()
	_inspector.open_requested.connect(_on_inspector_open_requested)
	add_inspector_plugin(_inspector)

	var sel := EditorInterface.get_selection()
	if sel and not sel.selection_changed.is_connected(_on_editor_selection_changed):
		sel.selection_changed.connect(_on_editor_selection_changed)


func _exit_tree() -> void:
	var sel := EditorInterface.get_selection()
	if sel and sel.selection_changed.is_connected(_on_editor_selection_changed):
		sel.selection_changed.disconnect(_on_editor_selection_changed)

	if _inspector != null:
		remove_inspector_plugin(_inspector)
		_inspector = null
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


func _on_inspector_open_requested(node: Polygon2D) -> void:
	EditorInterface.set_main_screen_editor(PLUGIN_NAME)
	if _session != null:
		_session.set_node(node)


func _on_editor_selection_changed() -> void:
	if _session == null:
		return
	var sel := EditorInterface.get_selection()
	if sel == null:
		return
	for node in sel.get_selected_nodes():
		if node is Polygon2D:
			_session.set_node(node)
			return
