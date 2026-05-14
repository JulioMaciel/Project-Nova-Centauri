@tool
extends RefCounted

const HIT_RADIUS_SCREEN_PX := 10.0
const ALLOWED_OFFSETS: Array[float] = [0.0, 0.41, 0.59]
const SNAP_EPS := 1.0e-4

var undo_redo: EditorUndoRedoManager
var grid_step_tool: RefCounted
var selection: RefCounted

var _active_poly: Polygon2D
var _active_index: int = -1


func handle_input(event: InputEvent) -> bool:
	if event is InputEventKey:
		var ke := event as InputEventKey
		if not ke.pressed or ke.echo:
			return false
		if ke.alt_pressed or ke.ctrl_pressed or ke.meta_pressed:
			return false
		var dir := _wasd_direction(ke.keycode)
		if dir == Vector2.ZERO:
			return false
		return _try_move(dir, ke.shift_pressed)

	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if not mb.pressed:
			return false
		if mb.button_index != MOUSE_BUTTON_LEFT:
			return false
		if mb.alt_pressed or mb.ctrl_pressed or mb.shift_pressed or mb.meta_pressed:
			return false
		_observe_left_click(mb.position)
		return false

	return false


func cleanup() -> void:
	_active_poly = null
	_active_index = -1


func _observe_left_click(canvas_pos: Vector2) -> void:
	var poly := _selected_polygon()
	if poly == null or poly.polygon.is_empty():
		_active_poly = null
		_active_index = -1
		return
	var idx := _hit_test_vertex(poly, canvas_pos)
	if idx < 0:
		_active_poly = null
		_active_index = -1
		return
	_active_poly = poly
	_active_index = idx


func _try_move(direction: Vector2, snap: bool) -> bool:
	var poly: Polygon2D = null
	var sel_indices: Array = []
	if selection != null and selection.poly != null and is_instance_valid(selection.poly) and not selection.is_empty():
		poly = selection.poly
		sel_indices = selection.sorted_indices()
	elif _active_poly != null and is_instance_valid(_active_poly) and _active_index >= 0:
		poly = _active_poly
		sel_indices = [_active_index]
	else:
		return false

	var selected_nodes: Array[Node] = EditorInterface.get_selection().get_selected_nodes()
	if not selected_nodes.has(poly):
		return false

	var pts: PackedVector2Array = poly.polygon
	while not sel_indices.is_empty() and int(sel_indices[0]) >= pts.size():
		sel_indices.pop_front()
	if sel_indices.is_empty():
		return false

	var anchor_idx: int = int(sel_indices[0])
	var v0: Vector2 = pts[anchor_idx]
	var new_v0 := v0
	if snap:
		if direction.x != 0.0:
			new_v0.x = _snap_step(v0.x, int(sign(direction.x)))
		if direction.y != 0.0:
			new_v0.y = _snap_step(v0.y, int(sign(direction.y)))
	else:
		new_v0 += direction * float(_grid_step())

	var delta: Vector2 = new_v0 - v0
	if delta == Vector2.ZERO:
		return true

	var new_pts := PackedVector2Array(pts)
	for i in sel_indices:
		var idx: int = int(i)
		if idx >= 0 and idx < pts.size():
			new_pts[idx] = pts[idx] + delta

	var multi: bool = sel_indices.size() > 1
	var action_name: String
	if snap:
		action_name = "Snap-Nudge Polygon Vertices" if multi else "Snap-Nudge Polygon Vertex"
	else:
		action_name = "Move Polygon Vertices by Grid Step" if multi else "Move Polygon Vertex by Grid Step"
	if undo_redo == null:
		poly.polygon = new_pts
		return true
	undo_redo.create_action(action_name)
	undo_redo.add_do_property(poly, "polygon", new_pts)
	undo_redo.add_undo_property(poly, "polygon", pts)
	undo_redo.commit_action()
	return true


func _grid_step() -> int:
	if grid_step_tool == null:
		return 1
	var step: int = grid_step_tool.current_step
	return step if step > 0 else 1


static func _wasd_direction(keycode: int) -> Vector2:
	match keycode:
		KEY_W:
			return Vector2(0, -1)
		KEY_A:
			return Vector2(-1, 0)
		KEY_S:
			return Vector2(0, 1)
		KEY_D:
			return Vector2(1, 0)
	return Vector2.ZERO


static func _snap_step(x: float, direction: int) -> float:
	var n: int = int(floor(x))
	var candidates: Array[float] = []
	for k in [-1, 0, 1]:
		for off in ALLOWED_OFFSETS:
			candidates.append(float(n + k) + off)
	candidates.sort()
	if direction > 0:
		for c in candidates:
			if c > x + SNAP_EPS:
				return c
	else:
		for i in range(candidates.size() - 1, -1, -1):
			var c: float = candidates[i]
			if c < x - SNAP_EPS:
				return c
	return x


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
