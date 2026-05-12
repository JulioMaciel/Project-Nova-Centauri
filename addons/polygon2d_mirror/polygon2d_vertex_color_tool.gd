@tool
extends RefCounted

const HIT_RADIUS_SCREEN_PX := 10.0

var undo_redo: EditorUndoRedoManager

var _panel: PanelContainer
var _picker: ColorPicker
var _active_poly: Polygon2D
var _active_index: int = -1
var _snapshot: PackedColorArray


func handle_input(event: InputEvent) -> bool:
	if event is InputEventKey:
		var ke := event as InputEventKey
		if ke.pressed and ke.keycode == KEY_ESCAPE and _is_picking():
			_finish_pick()
			return true
		return false
	if not (event is InputEventMouseButton):
		return false
	var mb := event as InputEventMouseButton
	if not mb.pressed:
		return false
	if mb.button_index == MOUSE_BUTTON_LEFT and mb.ctrl_pressed:
		return _try_average_at(mb.position)
	if _is_picking():
		_finish_pick()
		if mb.button_index == MOUSE_BUTTON_MIDDLE:
			# Consume middle clicks even when not hitting a vertex, so the
			# dismiss-click doesn't bleed into Godot's pan tool.
			_try_begin_pick_at(mb.position)
			return true
		return false
	if mb.button_index != MOUSE_BUTTON_MIDDLE:
		return false
	return _try_begin_pick_at(mb.position)


func cleanup() -> void:
	if _panel and is_instance_valid(_panel):
		_panel.queue_free()
	_panel = null
	_picker = null
	_active_poly = null
	_active_index = -1


func _is_picking() -> bool:
	return _active_poly != null and _panel != null and _panel.visible


func _try_average_at(canvas_pos: Vector2) -> bool:
	var poly := _selected_polygon()
	if poly == null or poly.polygon.is_empty():
		return false
	var idx := _hit_test_vertex(poly, canvas_pos)
	if idx < 0:
		return false
	_apply_neighbor_average(poly, idx)
	return true


func _apply_neighbor_average(poly: Polygon2D, idx: int) -> void:
	var n := poly.polygon.size()
	if n < 3:
		return
	var old_colors: PackedColorArray = poly.vertex_colors
	var working := _materialize_vertex_colors(poly, old_colors, n)
	var prev_c: Color = working[(idx - 1 + n) % n]
	var next_c: Color = working[(idx + 1) % n]
	var avg: Color = (prev_c + next_c) * 0.5

	var new_colors := PackedColorArray(working)
	new_colors[idx] = avg

	if undo_redo == null:
		poly.vertex_colors = new_colors
		return
	undo_redo.create_action("Average Polygon Vertex Color")
	undo_redo.add_do_property(poly, "vertex_colors", new_colors)
	undo_redo.add_undo_property(poly, "vertex_colors", PackedColorArray(old_colors))
	undo_redo.commit_action()


static func _materialize_vertex_colors(poly: Polygon2D, source: PackedColorArray, n: int) -> PackedColorArray:
	var out := PackedColorArray()
	out.resize(n)
	for i in n:
		if i < source.size():
			out[i] = source[i]
		else:
			out[i] = poly.color
	return out


func _try_begin_pick_at(canvas_pos: Vector2) -> bool:
	var poly := _selected_polygon()
	if poly == null or poly.polygon.is_empty():
		return false
	var idx := _hit_test_vertex(poly, canvas_pos)
	if idx < 0:
		return false
	_begin_pick(poly, idx)
	return true


func _selected_polygon() -> Polygon2D:
	for n in EditorInterface.get_selection().get_selected_nodes():
		if n is Polygon2D:
			return n
	return null


func _hit_test_vertex(poly: Polygon2D, screen_pos: Vector2) -> int:
	var pts: PackedVector2Array = poly.polygon
	var vp := EditorInterface.get_editor_viewport_2d()
	if vp == null:
		return -1
	var to_screen: Transform2D = vp.global_canvas_transform * poly.get_global_transform()
	var best := -1
	var best_dist := HIT_RADIUS_SCREEN_PX
	for i in pts.size():
		var p_screen: Vector2 = to_screen * pts[i]
		var d := p_screen.distance_to(screen_pos)
		if d < best_dist:
			best_dist = d
			best = i
	return best


func _begin_pick(poly: Polygon2D, idx: int) -> void:
	_active_poly = poly
	_active_index = idx
	_snapshot = PackedColorArray(poly.vertex_colors)

	var working: PackedColorArray = poly.vertex_colors
	if working.size() != poly.polygon.size():
		working = PackedColorArray()
		working.resize(poly.polygon.size())
		for i in working.size():
			working[i] = poly.color
		poly.vertex_colors = working

	_ensure_panel()
	_picker.color = poly.vertex_colors[idx]
	_position_panel_at_mouse()
	_panel.visible = true


func _ensure_panel() -> void:
	if _panel != null and is_instance_valid(_panel):
		return
	_panel = PanelContainer.new()
	_panel.visible = false
	_panel.top_level = true
	_picker = ColorPicker.new()
	_panel.add_child(_picker)
	_picker.color_changed.connect(_on_color_changed)
	EditorInterface.get_base_control().add_child(_panel)


func _position_panel_at_mouse() -> void:
	var base := EditorInterface.get_base_control()
	var screen_mouse := Vector2(DisplayServer.mouse_get_position())
	var window_pos := Vector2(base.get_window().position)
	var window_mouse := screen_mouse - window_pos
	var base_mouse := window_mouse - base.global_position
	_panel.size = Vector2.ZERO
	_panel.position = base_mouse


func _on_color_changed(c: Color) -> void:
	if _active_poly == null or _active_index < 0:
		return
	var arr: PackedColorArray = _active_poly.vertex_colors
	if _active_index >= arr.size():
		return
	arr[_active_index] = c
	_active_poly.vertex_colors = arr


func _finish_pick() -> void:
	if _active_poly == null:
		return
	var poly := _active_poly
	var final_arr := PackedColorArray(poly.vertex_colors)
	var snapshot := _snapshot
	_active_poly = null
	_active_index = -1
	_snapshot = PackedColorArray()
	if _panel and is_instance_valid(_panel):
		_panel.visible = false

	poly.vertex_colors = snapshot
	if undo_redo == null:
		poly.vertex_colors = final_arr
		return
	undo_redo.create_action("Set Polygon Vertex Color")
	undo_redo.add_do_property(poly, "vertex_colors", final_arr)
	undo_redo.add_undo_property(poly, "vertex_colors", snapshot)
	undo_redo.commit_action()
