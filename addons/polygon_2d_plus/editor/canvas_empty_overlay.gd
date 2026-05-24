@tool
extends RefCounted

# "No node loaded / empty polygon" placeholder shown on top of the canvas.
# Owns its PanelContainer + Label + Button, parented to the canvas Control;
# call refresh() whenever session state changes so the message and the
# button action stay in sync. The button performs one of two actions in
# the editor: creating a fresh Polygon2D, or initializing the current
# target with a default triangle.

const GeometryOps := preload("res://addons/polygon_2d_plus/editor/tools/geometry_ops.gd")

const _ACTION_NONE := 0
const _ACTION_CREATE := 1
const _ACTION_INITIALIZE := 2

var _session: RefCounted = null
var _overlay: PanelContainer = null
var _label: Label = null
var _button: Button = null
var _action_mode: int = _ACTION_NONE


func build(parent: Control) -> void:
	_overlay = PanelContainer.new()
	_overlay.mouse_filter = Control.MOUSE_FILTER_STOP
	_overlay.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_overlay.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	_overlay.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	parent.add_child(_overlay)

	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 16)
	margin.add_theme_constant_override("margin_right", 16)
	margin.add_theme_constant_override("margin_top", 12)
	margin.add_theme_constant_override("margin_bottom", 12)
	_overlay.add_child(margin)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 10)
	margin.add_child(vbox)

	_label = Label.new()
	_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_label.add_theme_color_override("font_color", Color(1, 1, 1, 0.85))
	vbox.add_child(_label)

	_button = Button.new()
	_button.pressed.connect(_on_action_pressed)
	vbox.add_child(_button)


func bind_session(session: RefCounted) -> void:
	_session = session


func refresh() -> void:
	if _overlay == null:
		return
	if _session == null:
		_overlay.visible = false
		return
	if not _session.has_target():
		_overlay.visible = true
		_label.text = "No PolyPlus art loaded."
		_button.text = "Click a .tres in the FileSystem tab"
		_action_mode = _ACTION_CREATE
	elif _session.vertex_count() == 0:
		_overlay.visible = true
		_label.text = "This Polygon2D has no vertices yet."
		_button.text = "Initialize with default triangle"
		_action_mode = _ACTION_INITIALIZE
	else:
		_overlay.visible = false
		_action_mode = _ACTION_NONE


func _on_action_pressed() -> void:
	match _action_mode:
		_ACTION_CREATE:
			_create_new_polygon2d()
		_ACTION_INITIALIZE:
			_initialize_default_triangle()


func _create_new_polygon2d() -> void:
	if _session == null:
		return
	var scene_root: Node = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		push_warning("[PolyPlus] No edited scene; cannot create a Polygon2D.")
		return
	var selection := EditorInterface.get_selection().get_selected_nodes()
	var parent: Node = selection[0] if not selection.is_empty() else scene_root
	var new_node := Polygon2D.new()
	new_node.name = "Polygon2D"
	var frame: float = float(_session.frame_size)
	new_node.polygon = GeometryOps.default_triangle_pts(Vector2(frame, frame) * 0.5)
	var ur: EditorUndoRedoManager = _session.undo_redo
	ur.create_action("PolyPlus: Create Polygon2D")
	ur.add_do_method(parent, "add_child", new_node)
	ur.add_do_method(new_node, "set_owner", scene_root)
	ur.add_do_reference(new_node)
	ur.add_undo_method(parent, "remove_child", new_node)
	ur.commit_action()
	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(new_node)


func _initialize_default_triangle() -> void:
	if _session == null or not _session.has_target():
		return
	var frame: float = float(_session.frame_size)
	var new_pts: PackedVector2Array = GeometryOps.default_triangle_pts(Vector2(frame, frame) * 0.5)
	var old_pts: PackedVector2Array = _session.current_polygon()
	var old_polygons: Array = _session.current_polygons()
	var new_polys: Array = [PackedInt32Array([0, 1, 2])] if _session.triangle_bag else old_polygons
	var ur: EditorUndoRedoManager = _session.undo_redo
	var action_name := "PolyPlus: Initialize Triangle"
	ur.create_action(action_name)
	_session.stage_polygon_change(ur, new_pts, old_pts)
	if _session.triangle_bag:
		var new_kind: PackedByteArray = PackedByteArray([_session.LAYER_KIND_BLENDER])
		_session.stage_polygons_change(ur, new_polys, old_polygons, new_kind, _session.layer_kind)
	ur.commit_action()
	_session.notify_polygon_mutated(action_name)
