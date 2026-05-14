@tool
extends RefCounted

var _locked: Polygon2D = null
var _restoring: bool = false
var _selection: EditorSelection


func setup() -> void:
	_selection = EditorInterface.get_selection()
	_selection.selection_changed.connect(_on_selection_changed)


func cleanup() -> void:
	if _selection != null and _selection.selection_changed.is_connected(_on_selection_changed):
		_selection.selection_changed.disconnect(_on_selection_changed)
	_selection = null
	_locked = null


func _on_selection_changed() -> void:
	if _restoring:
		return
	if _selection == null:
		return
	var nodes := _selection.get_selected_nodes()

	for n in nodes:
		if n is Polygon2D:
			_locked = n
			return

	if _locked == null or not is_instance_valid(_locked):
		_locked = null
		return

	if nodes.is_empty():
		_restore_locked()
		return

	# Release the lock only when the new selection came from the SceneTree dock.
	if _selection_origin_is_scene_tree():
		_locked = null
	else:
		_restore_locked()


func _restore_locked() -> void:
	_restoring = true
	_selection.clear()
	_selection.add_node(_locked)
	EditorInterface.inspect_object(_locked)
	_restoring = false


func _selection_origin_is_scene_tree() -> bool:
	var base := EditorInterface.get_base_control()
	if base == null:
		return false
	var vp := base.get_viewport()
	if vp == null:
		return false
	var focused: Control = vp.gui_get_focus_owner()
	var n: Node = focused
	while n != null:
		if n.get_class() == "SceneTreeDock":
			return true
		n = n.get_parent()
	return false
