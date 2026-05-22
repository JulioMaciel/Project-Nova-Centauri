@tool
extends EditorInspectorPlugin

signal open_requested(node: Polygon2D)


func _can_handle(object: Object) -> bool:
	# Every Polygon2D (and subclasses, including the legacy PolyPlusGD /
	# Triangles2DGD and the C++ build's PolyPlus / Triangles2D) gets the
	# entry button. The plugin's "Triangle Bag" mode is now a per-node
	# metadata flag, not a type distinction.
	return object is Polygon2D


func _parse_begin(object: Object) -> void:
	if not (object is Polygon2D):
		return

	var box := VBoxContainer.new()

	var btn := Button.new()
	btn.text = "Open in PolyPlus editor"
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon("Edit", "EditorIcons"):
		btn.icon = theme.get_icon("Edit", "EditorIcons")
	btn.pressed.connect(_emit_open.bind(object))

	box.add_child(btn)
	add_custom_control(box)


func _emit_open(node: Polygon2D) -> void:
	open_requested.emit(node)
