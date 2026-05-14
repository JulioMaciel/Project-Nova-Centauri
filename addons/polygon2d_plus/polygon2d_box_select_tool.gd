@tool
extends RefCounted

const HIT_RADIUS_SCREEN_PX := 10.0
const MARQUEE_START_THRESHOLD_PX := 3.0

var selection: RefCounted
var overlay_owner: Object
var undo_redo: EditorUndoRedoManager

var _press_pos: Vector2 = Vector2.ZERO
var _press_additive: bool = false
var _press_armed: bool = false
var _dragging: bool = false
var _drag_current: Vector2 = Vector2.ZERO

var _drag_all_active: bool = false
var _drag_all_press_screen: Vector2 = Vector2.ZERO
var _drag_all_current_screen: Vector2 = Vector2.ZERO
var _drag_all_original_pts: PackedVector2Array = PackedVector2Array()


func cleanup() -> void:
	selection = null
	overlay_owner = null
	_press_armed = false
	_dragging = false
	_drag_all_active = false
	_drag_all_original_pts = PackedVector2Array()


func is_dragging() -> bool:
	return _dragging


func get_marquee_rect() -> Rect2:
	var a := _press_pos
	var b := _drag_current
	var top_left := Vector2(min(a.x, b.x), min(a.y, b.y))
	var size := (a - b).abs()
	return Rect2(top_left, size)


func handle_input(event: InputEvent) -> bool:
	var poly: Polygon2D = selection.poly if selection != null else null
	if poly == null or not is_instance_valid(poly):
		return false

	if event is InputEventKey:
		var ke := event as InputEventKey
		if not ke.pressed or ke.echo:
			return false
		if ke.keycode == KEY_DELETE:
			return _delete_selected_vertices(poly)
		if ke.keycode == KEY_ESCAPE and not selection.is_empty():
			selection.clear()
			_request_redraw()
			return true
		if ke.ctrl_pressed and not ke.shift_pressed and not ke.alt_pressed and not ke.meta_pressed:
			if ke.keycode == KEY_A:
				return _select_all(poly)
			if ke.keycode == KEY_I:
				return _invert_selection(poly)
		return false

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return false
		if mb.ctrl_pressed or mb.meta_pressed:
			return false

		if mb.pressed:
			var idx := _hit_test_vertex(poly, mb.position)

			if mb.shift_pressed and not mb.alt_pressed and idx >= 0:
				selection.toggle(idx)
				_request_redraw()
				return true

			if idx >= 0 and not mb.shift_pressed and not mb.alt_pressed:
				if not selection.has_index(idx):
					selection.replace_with([idx])
				_begin_drag_all(poly, mb.position)
				return true

			if idx < 0 and not mb.ctrl_pressed and not mb.meta_pressed:
				_press_armed = true
				_press_pos = mb.position
				_press_additive = mb.shift_pressed
				_drag_current = mb.position
				return true

			return false

		# release
		if _drag_all_active:
			_commit_drag_all(poly)
			_drag_all_active = false
			_request_redraw()
			return true
		if _dragging:
			_drag_current = mb.position
			_commit_drag(poly)
			_dragging = false
			_press_armed = false
			_request_redraw()
			return true
		if _press_armed:
			_press_armed = false
			return true
		return false

	if event is InputEventMouseMotion:
		var mm := event as InputEventMouseMotion
		if _drag_all_active:
			_drag_all_current_screen = mm.position
			_apply_drag_all(poly)
			_request_redraw()
			return true
		if _press_armed:
			_drag_current = mm.position
			if not _dragging and _press_pos.distance_to(_drag_current) >= MARQUEE_START_THRESHOLD_PX:
				_dragging = true
				if not _press_additive:
					selection.clear()
			if _dragging:
				_request_redraw()
				return true

	return false


func _commit_drag(poly: Polygon2D) -> void:
	var rect := get_marquee_rect()
	var pts: PackedVector2Array = poly.polygon
	var vp := EditorInterface.get_editor_viewport_2d()
	if vp == null:
		return
	var to_screen: Transform2D = vp.global_canvas_transform * poly.get_global_transform()
	var hits: Array = []
	for i in pts.size():
		var p_screen: Vector2 = to_screen * pts[i]
		if rect.has_point(p_screen):
			hits.append(i)
	if _press_additive:
		selection.add_all(hits)
	else:
		selection.replace_with(hits)


func _begin_drag_all(poly: Polygon2D, screen_pos: Vector2) -> void:
	_drag_all_active = true
	_drag_all_press_screen = screen_pos
	_drag_all_current_screen = screen_pos
	_drag_all_original_pts = PackedVector2Array(poly.polygon)


func _apply_drag_all(poly: Polygon2D) -> void:
	var vp := EditorInterface.get_editor_viewport_2d()
	if vp == null:
		return
	var to_screen: Transform2D = vp.global_canvas_transform * poly.get_global_transform()
	var to_local: Transform2D = to_screen.affine_inverse()
	var delta_local: Vector2 = (to_local * _drag_all_current_screen) - (to_local * _drag_all_press_screen)
	var new_pts := PackedVector2Array(_drag_all_original_pts)
	for raw in selection.indices.keys():
		var idx: int = int(raw)
		if idx >= 0 and idx < new_pts.size():
			new_pts[idx] = _drag_all_original_pts[idx] + delta_local
	poly.polygon = new_pts


func _commit_drag_all(poly: Polygon2D) -> void:
	var final_pts := PackedVector2Array(poly.polygon)
	var original := _drag_all_original_pts
	_drag_all_original_pts = PackedVector2Array()
	if final_pts == original:
		return
	if undo_redo == null:
		return
	poly.polygon = original
	undo_redo.create_action("Move Polygon Vertices")
	undo_redo.add_do_property(poly, "polygon", final_pts)
	undo_redo.add_undo_property(poly, "polygon", original)
	undo_redo.commit_action()


func _select_all(poly: Polygon2D) -> bool:
	var pts: PackedVector2Array = poly.polygon
	if pts.is_empty():
		return false
	var all: Array = []
	for i in pts.size():
		all.append(i)
	selection.replace_with(all)
	_request_redraw()
	return true


func _invert_selection(poly: Polygon2D) -> bool:
	var pts: PackedVector2Array = poly.polygon
	if pts.is_empty():
		return false
	var inverted: Array = []
	for i in pts.size():
		if not selection.has_index(i):
			inverted.append(i)
	selection.replace_with(inverted)
	_request_redraw()
	return true


func _delete_selected_vertices(poly: Polygon2D) -> bool:
	if selection == null or selection.is_empty():
		return false
	var pts: PackedVector2Array = poly.polygon
	var colors: PackedColorArray = poly.vertex_colors
	var uvs: PackedVector2Array = poly.uv
	var pre_delete_indices: Array = selection.sorted_indices()
	var to_remove: Array = pre_delete_indices.duplicate()
	to_remove.reverse()

	var new_pts := PackedVector2Array(pts)
	var new_colors := PackedColorArray(colors)
	var new_uvs := PackedVector2Array(uvs)
	for idx in to_remove:
		if idx >= 0 and idx < new_pts.size():
			new_pts.remove_at(idx)
		if idx >= 0 and idx < new_colors.size():
			new_colors.remove_at(idx)
		if idx >= 0 and idx < new_uvs.size():
			new_uvs.remove_at(idx)

	if new_pts.size() < 3:
		return true

	if undo_redo == null:
		poly.polygon = new_pts
		poly.vertex_colors = new_colors
		poly.uv = new_uvs
		selection.clear()
		_request_redraw()
		return true
	undo_redo.create_action("Delete Polygon Vertices")
	undo_redo.add_do_property(poly, "polygon", new_pts)
	undo_redo.add_do_property(poly, "vertex_colors", new_colors)
	undo_redo.add_do_property(poly, "uv", new_uvs)
	undo_redo.add_do_method(selection, "restore_indices", [])
	undo_redo.add_undo_property(poly, "polygon", pts)
	undo_redo.add_undo_property(poly, "vertex_colors", colors)
	undo_redo.add_undo_property(poly, "uv", uvs)
	undo_redo.add_undo_method(selection, "restore_indices", pre_delete_indices)
	undo_redo.commit_action()
	_request_redraw()
	return true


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


func _request_redraw() -> void:
	if overlay_owner != null and overlay_owner.has_method("update_overlays"):
		overlay_owner.update_overlays()
