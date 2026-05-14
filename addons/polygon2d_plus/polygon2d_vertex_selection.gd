@tool
extends RefCounted

signal changed

var poly: Polygon2D = null
var indices: Dictionary = {}

var _connected: bool = false


func setup() -> void:
	var sel := EditorInterface.get_selection()
	if not sel.selection_changed.is_connected(_on_editor_selection_changed):
		sel.selection_changed.connect(_on_editor_selection_changed)
	_connected = true
	_on_editor_selection_changed()


func cleanup() -> void:
	if _connected:
		var sel := EditorInterface.get_selection()
		if sel.selection_changed.is_connected(_on_editor_selection_changed):
			sel.selection_changed.disconnect(_on_editor_selection_changed)
	_connected = false
	poly = null
	indices.clear()


func is_empty() -> bool:
	return indices.is_empty()


func count() -> int:
	return indices.size()


func has_index(idx: int) -> bool:
	return indices.has(idx)


func sorted_indices() -> Array:
	var arr: Array = indices.keys()
	arr.sort()
	return arr


func clear() -> void:
	if indices.is_empty():
		return
	indices.clear()
	changed.emit()


func toggle(idx: int) -> void:
	if indices.has(idx):
		indices.erase(idx)
	else:
		indices[idx] = true
	changed.emit()


func replace_with(new_indices: Array) -> void:
	indices.clear()
	for i in new_indices:
		indices[i] = true
	changed.emit()


func restore_indices(arr: Array) -> void:
	indices.clear()
	for i in arr:
		indices[int(i)] = true
	changed.emit()


func add_all(new_indices: Array) -> void:
	var added := false
	for i in new_indices:
		if not indices.has(i):
			indices[i] = true
			added = true
	if added:
		changed.emit()


func set_poly(p: Polygon2D) -> void:
	if poly == p:
		return
	poly = p
	indices.clear()
	changed.emit()


func _on_editor_selection_changed() -> void:
	var new_poly: Polygon2D = null
	for n in EditorInterface.get_selection().get_selected_nodes():
		if n is Polygon2D:
			new_poly = n
			break
	set_poly(new_poly)
