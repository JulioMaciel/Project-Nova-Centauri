@tool
extends RefCounted

const VERTEX_PRIORITY_RADIUS_PX := 10.0
const BorderedPolygon2DScript := preload("res://addons/polygon2d_bordered/bordered_polygon_2d.gd")

var undo_redo

const TARGET_EDGE := "edge"
const TARGET_CORNER := "corner"
const TARGET_POINTED := "pointed"

var _panel: PanelContainer
var _picker: ColorPicker
var _active_node: Polygon2D
var _active_index: int = -1
var _active_target: String = ""
var _colors_snapshot: PackedColorArray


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

	if _is_picking():
		_finish_pick()
		if mb.button_index == MOUSE_BUTTON_MIDDLE:
			_try_begin_color_pick_at(mb.position)
			return true
		return false

	if mb.button_index == MOUSE_BUTTON_MIDDLE:
		return _try_begin_color_pick_at(mb.position)
	if mb.button_index == MOUSE_BUTTON_LEFT and mb.alt_pressed:
		return _try_promote_edge_at(mb.position)
	if mb.button_index == MOUSE_BUTTON_LEFT and mb.ctrl_pressed:
		return _try_average_color_at(mb.position)
	if mb.button_index == MOUSE_BUTTON_LEFT:
		return _try_toggle_border_at(mb.position)
	if mb.shift_pressed and mb.button_index == MOUSE_BUTTON_WHEEL_UP:
		return _try_adjust_width_at(mb.position, 0.25)
	if mb.shift_pressed and mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		return _try_adjust_width_at(mb.position, -0.25)
	return false


func cleanup() -> void:
	if _panel != null and is_instance_valid(_panel):
		_panel.queue_free()
	_panel = null
	_picker = null
	_active_node = null
	_active_index = -1
	_active_target = ""


func _is_picking() -> bool:
	return _active_node != null and _panel != null and _panel.visible


func _selected_node() -> Polygon2D:
	for n in EditorInterface.get_selection().get_selected_nodes():
		if n is Polygon2D and (n as Polygon2D).get_script() == BorderedPolygon2DScript:
			return n as Polygon2D
	return null


func _hit_test_edge(node: Polygon2D, screen_pos: Vector2, include_zero_width: bool = false) -> int:
	var pts: PackedVector2Array = node.polygon
	var n: int = pts.size()
	if n < 2:
		return -1
	var vp: Viewport = EditorInterface.get_editor_viewport_2d()
	if vp == null:
		return -1
	var to_screen: Transform2D = vp.global_canvas_transform * node.get_global_transform()

	for i in n:
		var p_screen: Vector2 = to_screen * pts[i]
		if p_screen.distance_to(screen_pos) < VERTEX_PRIORITY_RADIUS_PX:
			return -1

	var local_pos: Vector2 = to_screen.affine_inverse() * screen_pos

	var outward_sign: float = 1.0
	if _signed_area(pts) <= 0.0:
		outward_sign = -1.0
	if node.get("inside") == true:
		outward_sign = -outward_sign

	var default_width: float = float(node.get("default_width"))
	var widths: PackedFloat32Array = PackedFloat32Array()
	var widths_v = node.get("widths")
	if widths_v is PackedFloat32Array:
		widths = widths_v as PackedFloat32Array

	for i in n:
		var a: Vector2 = pts[i]
		var b: Vector2 = pts[(i + 1) % n]
		var edge: Vector2 = b - a
		if edge.length() < 0.0001:
			continue
		var dir: Vector2 = edge.normalized()
		var offset: Vector2 = Vector2(-dir.y, dir.x) * outward_sign
		var w: float = default_width
		if i < widths.size():
			w = widths[i]
		if w <= 0.0:
			if not include_zero_width:
				continue
			w = default_width
			if w <= 0.0:
				continue
		var quad: PackedVector2Array = PackedVector2Array([a, b, b + offset * w, a + offset * w])
		if Geometry2D.is_point_in_polygon(local_pos, quad):
			return i
	return -1


func _hit_test_corner(node: Polygon2D, screen_pos: Vector2, include_zero_width: bool = false) -> int:
	if node.get("link") != true:
		return -1
	var pts: PackedVector2Array = node.polygon
	var n: int = pts.size()
	if n < 3:
		return -1
	var vp: Viewport = EditorInterface.get_editor_viewport_2d()
	if vp == null:
		return -1
	var to_screen: Transform2D = vp.global_canvas_transform * node.get_global_transform()

	for i in n:
		var p_screen: Vector2 = to_screen * pts[i]
		if p_screen.distance_to(screen_pos) < VERTEX_PRIORITY_RADIUS_PX:
			return -1

	var local_pos: Vector2 = to_screen.affine_inverse() * screen_pos

	var outward_sign: float = 1.0
	if _signed_area(pts) <= 0.0:
		outward_sign = -1.0
	if node.get("inside") == true:
		outward_sign = -outward_sign

	var default_width: float = float(node.get("default_width"))
	var corner_widths: PackedFloat32Array = PackedFloat32Array()
	var cw_v = node.get("corner_widths")
	if cw_v is PackedFloat32Array:
		corner_widths = cw_v as PackedFloat32Array
	var widths: PackedFloat32Array = PackedFloat32Array()
	var widths_v = node.get("widths")
	if widths_v is PackedFloat32Array:
		widths = widths_v as PackedFloat32Array

	for i in n:
		var prev_v: Vector2 = pts[(i - 1 + n) % n]
		var v: Vector2 = pts[i]
		var next_v: Vector2 = pts[(i + 1) % n]
		var prev_edge: Vector2 = v - prev_v
		var next_edge: Vector2 = next_v - v
		if prev_edge.length() < 0.0001 or next_edge.length() < 0.0001:
			continue

		# Match _draw's convexity filter — skip corners where adjacent edge
		# quads overlap (no wedge gap, no triangle was drawn).
		var dir_prev_for_turn: Vector2 = prev_edge.normalized()
		var dir_next_for_turn: Vector2 = next_edge.normalized()
		var turn: float = dir_prev_for_turn.cross(dir_next_for_turn)
		if turn * outward_sign >= 0.0:
			continue

		var corner_emphasis: float = default_width
		if i < corner_widths.size():
			corner_emphasis = corner_widths[i]
		if corner_emphasis <= 0.0:
			if not include_zero_width:
				continue
			corner_emphasis = default_width
			if corner_emphasis <= 0.0:
				continue

		# Pull each side from its own adjacent edge (matching _draw geometry).
		var prev_edge_idx: int = (i - 1 + n) % n
		var prev_side_w: float = default_width
		if prev_edge_idx < widths.size():
			prev_side_w = widths[prev_edge_idx]
		if prev_side_w <= 0.0:
			prev_side_w = default_width
		var next_side_w: float = default_width
		if i < widths.size():
			next_side_w = widths[i]
		if next_side_w <= 0.0:
			next_side_w = default_width

		var dir_prev: Vector2 = prev_edge.normalized()
		var dir_next: Vector2 = next_edge.normalized()
		var offset_prev: Vector2 = Vector2(-dir_prev.y, dir_prev.x) * outward_sign
		var offset_next: Vector2 = Vector2(-dir_next.y, dir_next.x) * outward_sign
		var p_prev: Vector2 = v + offset_prev * prev_side_w
		var p_next: Vector2 = v + offset_next * next_side_w

		var link_tri: PackedVector2Array = PackedVector2Array([v, p_prev, p_next])
		if Geometry2D.is_point_in_polygon(local_pos, link_tri):
			return i
	return -1


func _hit_test_pointed(node: Polygon2D, screen_pos: Vector2, include_zero_width: bool = false) -> int:
	if node.get("link") != true:
		return -1
	if node.get("link_pointed") != true:
		return -1
	var pts: PackedVector2Array = node.polygon
	var n: int = pts.size()
	if n < 3:
		return -1
	var vp: Viewport = EditorInterface.get_editor_viewport_2d()
	if vp == null:
		return -1
	var to_screen: Transform2D = vp.global_canvas_transform * node.get_global_transform()

	for i in n:
		var p_screen: Vector2 = to_screen * pts[i]
		if p_screen.distance_to(screen_pos) < VERTEX_PRIORITY_RADIUS_PX:
			return -1

	var local_pos: Vector2 = to_screen.affine_inverse() * screen_pos

	var outward_sign: float = 1.0
	if _signed_area(pts) <= 0.0:
		outward_sign = -1.0
	if node.get("inside") == true:
		outward_sign = -outward_sign

	var default_width: float = float(node.get("default_width"))
	var corner_widths: PackedFloat32Array = PackedFloat32Array()
	var cw_v = node.get("corner_widths")
	if cw_v is PackedFloat32Array:
		corner_widths = cw_v as PackedFloat32Array
	var pointed_widths: PackedFloat32Array = PackedFloat32Array()
	var pw_v = node.get("pointed_widths")
	if pw_v is PackedFloat32Array:
		pointed_widths = pw_v as PackedFloat32Array
	var widths: PackedFloat32Array = PackedFloat32Array()
	var widths_v = node.get("widths")
	if widths_v is PackedFloat32Array:
		widths = widths_v as PackedFloat32Array

	for i in n:
		var prev_v: Vector2 = pts[(i - 1 + n) % n]
		var v: Vector2 = pts[i]
		var next_v: Vector2 = pts[(i + 1) % n]
		var prev_edge: Vector2 = v - prev_v
		var next_edge: Vector2 = next_v - v
		if prev_edge.length() < 0.0001 or next_edge.length() < 0.0001:
			continue

		var dir_prev_for_turn: Vector2 = prev_edge.normalized()
		var dir_next_for_turn: Vector2 = next_edge.normalized()
		var turn: float = dir_prev_for_turn.cross(dir_next_for_turn)
		if turn * outward_sign >= 0.0:
			continue

		# Corner must be enabled for the pointed cap to exist.
		var corner_emphasis: float = default_width
		if i < corner_widths.size():
			corner_emphasis = corner_widths[i]
		if corner_emphasis <= 0.0:
			continue

		# Pointed-cap tip distance: pointed_widths[i] overrides, else falls
		# back to corner_emphasis.
		var pointed_h: float = corner_emphasis
		if i < pointed_widths.size():
			pointed_h = pointed_widths[i]
		if pointed_h <= 0.0:
			if not include_zero_width:
				continue
			pointed_h = corner_emphasis
			if pointed_h <= 0.0:
				continue

		var prev_edge_idx: int = (i - 1 + n) % n
		var prev_side_w: float = default_width
		if prev_edge_idx < widths.size():
			prev_side_w = widths[prev_edge_idx]
		if prev_side_w <= 0.0:
			prev_side_w = default_width
		var next_side_w: float = default_width
		if i < widths.size():
			next_side_w = widths[i]
		if next_side_w <= 0.0:
			next_side_w = default_width

		var dir_prev: Vector2 = prev_edge.normalized()
		var dir_next: Vector2 = next_edge.normalized()
		var offset_prev: Vector2 = Vector2(-dir_prev.y, dir_prev.x) * outward_sign
		var offset_next: Vector2 = Vector2(-dir_next.y, dir_next.x) * outward_sign
		var p_prev: Vector2 = v + offset_prev * prev_side_w
		var p_next: Vector2 = v + offset_next * next_side_w

		var bisector: Vector2 = offset_prev + offset_next
		if bisector.length() < 0.0001:
			continue
		var tip: Vector2 = v + bisector.normalized() * pointed_h
		var pointed_tri: PackedVector2Array = PackedVector2Array([p_prev, p_next, tip])
		if Geometry2D.is_point_in_polygon(local_pos, pointed_tri):
			return i
	return -1


func _try_begin_color_pick_at(canvas_pos: Vector2) -> bool:
	var node: Polygon2D = _selected_node()
	if node == null:
		return false
	if node.polygon.is_empty():
		return false
	var pointed_idx: int = _hit_test_pointed(node, canvas_pos)
	if pointed_idx >= 0:
		_begin_color_pick(node, pointed_idx, TARGET_POINTED)
		return true
	var corner_idx: int = _hit_test_corner(node, canvas_pos)
	if corner_idx >= 0:
		_begin_color_pick(node, corner_idx, TARGET_CORNER)
		return true
	var edge_idx: int = _hit_test_edge(node, canvas_pos)
	if edge_idx < 0:
		return false
	_begin_color_pick(node, edge_idx, TARGET_EDGE)
	return true


func _try_toggle_border_at(canvas_pos: Vector2) -> bool:
	var node: Polygon2D = _selected_node()
	if node == null:
		return false
	if node.polygon.is_empty():
		return false

	var pointed_idx: int = _hit_test_pointed(node, canvas_pos, true)
	if pointed_idx >= 0:
		return _toggle_width_array(node, "pointed_widths", pointed_idx, "Pointed")
	var corner_idx: int = _hit_test_corner(node, canvas_pos, true)
	if corner_idx >= 0:
		return _toggle_width_array(node, "corner_widths", corner_idx, "Corner")
	var edge_idx: int = _hit_test_edge(node, canvas_pos, true)
	if edge_idx < 0:
		return false
	return _toggle_width_array(node, "widths", edge_idx, "Edge")


func _try_promote_edge_at(canvas_pos: Vector2) -> bool:
	var node: Polygon2D = _selected_node()
	if node == null:
		return false
	if node.polygon.is_empty():
		return false
	# Alt+Click targets edges only — corners don't have draw priority.
	var edge_idx: int = _hit_test_edge(node, canvas_pos)
	if edge_idx < 0:
		return false

	var n: int = node.polygon.size()
	var old_priorities: PackedInt32Array = PackedInt32Array()
	var pv = node.get("priorities")
	if pv is PackedInt32Array:
		old_priorities = pv as PackedInt32Array

	var max_pri: int = 0
	for p in old_priorities:
		if p > max_pri:
			max_pri = p

	var current_pri: int = 0
	if edge_idx < old_priorities.size():
		current_pri = old_priorities[edge_idx]
	if current_pri >= max_pri and current_pri > 0:
		return true

	var new_priorities: PackedInt32Array = PackedInt32Array()
	new_priorities.resize(n)
	for i in n:
		var pp: int = 0
		if i < old_priorities.size():
			pp = old_priorities[i]
		new_priorities[i] = pp
	new_priorities[edge_idx] = max_pri + 1

	if undo_redo == null:
		node.set("priorities", new_priorities)
		return true
	undo_redo.create_action("Promote Polygon Edge Border")
	undo_redo.add_do_property(node, "priorities", new_priorities)
	undo_redo.add_undo_property(node, "priorities", PackedInt32Array(old_priorities))
	undo_redo.commit_action()
	return true


func _try_average_color_at(canvas_pos: Vector2) -> bool:
	var node: Polygon2D = _selected_node()
	if node == null:
		return false
	if node.polygon.is_empty():
		return false

	var pointed_idx: int = _hit_test_pointed(node, canvas_pos)
	if pointed_idx >= 0:
		return _apply_neighbor_average(node, "pointed_colors", pointed_idx, "Pointed")
	var corner_idx: int = _hit_test_corner(node, canvas_pos)
	if corner_idx >= 0:
		return _apply_neighbor_average(node, "corner_colors", corner_idx, "Corner")
	var edge_idx: int = _hit_test_edge(node, canvas_pos)
	if edge_idx < 0:
		return false
	return _apply_neighbor_average(node, "colors", edge_idx, "Edge")


func _apply_neighbor_average(node: Polygon2D, prop_name: String, idx: int, label: String) -> bool:
	var n: int = node.polygon.size()
	if n < 3:
		return false

	var old_colors: PackedColorArray = PackedColorArray()
	var old_v = node.get(prop_name)
	if old_v is PackedColorArray:
		old_colors = old_v as PackedColorArray

	var default_color: Color = Color.WHITE
	var default_v = node.get("default_color")
	if default_v is Color:
		default_color = default_v as Color

	var working: PackedColorArray = PackedColorArray()
	working.resize(n)
	for i in n:
		if i < old_colors.size():
			working[i] = old_colors[i]
		else:
			working[i] = default_color

	var prev_c: Color = working[(idx - 1 + n) % n]
	var next_c: Color = working[(idx + 1) % n]
	var avg: Color = (prev_c + next_c) * 0.5

	var new_colors: PackedColorArray = PackedColorArray(working)
	new_colors[idx] = avg

	if undo_redo == null:
		node.set(prop_name, new_colors)
		return true
	undo_redo.create_action("Average Polygon " + label + " Color")
	undo_redo.add_do_property(node, prop_name, new_colors)
	undo_redo.add_undo_property(node, prop_name, PackedColorArray(old_colors))
	undo_redo.commit_action()
	return true


func _try_adjust_width_at(canvas_pos: Vector2, delta: float) -> bool:
	var node: Polygon2D = _selected_node()
	if node == null:
		return false
	if node.polygon.is_empty():
		return false

	var pointed_idx: int = _hit_test_pointed(node, canvas_pos, true)
	if pointed_idx >= 0:
		return _adjust_width_array(node, "pointed_widths", pointed_idx, delta, "Pointed")
	var corner_idx: int = _hit_test_corner(node, canvas_pos, true)
	if corner_idx >= 0:
		return _adjust_width_array(node, "corner_widths", corner_idx, delta, "Corner")
	var edge_idx: int = _hit_test_edge(node, canvas_pos, true)
	if edge_idx < 0:
		return false
	return _adjust_width_array(node, "widths", edge_idx, delta, "Edge")


func _adjust_width_array(node: Polygon2D, prop_name: String, idx: int, delta: float, label: String) -> bool:
	var n: int = node.polygon.size()
	var default_width: float = float(node.get("default_width"))
	var old_widths: PackedFloat32Array = PackedFloat32Array()
	var old_v = node.get(prop_name)
	if old_v is PackedFloat32Array:
		old_widths = old_v as PackedFloat32Array

	var current_w: float = default_width
	if idx < old_widths.size():
		current_w = old_widths[idx]
	var target_w: float = maxf(0.0, current_w + delta)
	if absf(target_w - current_w) < 0.0001:
		return true

	var new_widths: PackedFloat32Array = PackedFloat32Array()
	new_widths.resize(n)
	for i in n:
		var w: float = default_width
		if i < old_widths.size():
			w = old_widths[i]
		new_widths[i] = w
	new_widths[idx] = target_w

	if undo_redo == null:
		node.set(prop_name, new_widths)
		return true

	# Scope the action name per-index so wheel flicks on a single edge/corner
	# merge into one undo step, but moving to a different edge starts a new
	# entry.
	var action_name: String = "Adjust Polygon %s Border Width [%d]" % [label, idx]
	undo_redo.create_action(action_name, UndoRedo.MERGE_ENDS)
	undo_redo.add_do_property(node, prop_name, new_widths)
	undo_redo.add_undo_property(node, prop_name, PackedFloat32Array(old_widths))
	undo_redo.commit_action()
	return true


func _toggle_width_array(node: Polygon2D, prop_name: String, idx: int, label: String) -> bool:
	var n: int = node.polygon.size()
	var default_width: float = float(node.get("default_width"))
	var old_widths: PackedFloat32Array = PackedFloat32Array()
	var old_v = node.get(prop_name)
	if old_v is PackedFloat32Array:
		old_widths = old_v as PackedFloat32Array

	var current_w: float = default_width
	if idx < old_widths.size():
		current_w = old_widths[idx]
	var target_w: float = 0.0
	if current_w <= 0.0:
		target_w = default_width

	var new_widths: PackedFloat32Array = PackedFloat32Array()
	new_widths.resize(n)
	for i in n:
		var w: float = default_width
		if i < old_widths.size():
			w = old_widths[i]
		new_widths[i] = w
	new_widths[idx] = target_w

	var action_name: String = "Restore Polygon " + label + " Border"
	if target_w <= 0.0:
		action_name = "Remove Polygon " + label + " Border"

	if undo_redo == null:
		node.set(prop_name, new_widths)
		return true
	undo_redo.create_action(action_name)
	undo_redo.add_do_property(node, prop_name, new_widths)
	undo_redo.add_undo_property(node, prop_name, PackedFloat32Array(old_widths))
	undo_redo.commit_action()
	return true


func _color_property_for_target(target: String) -> String:
	if target == TARGET_POINTED:
		return "pointed_colors"
	if target == TARGET_CORNER:
		return "corner_colors"
	return "colors"


func _begin_color_pick(node: Polygon2D, idx: int, target: String) -> void:
	_active_node = node
	_active_index = idx
	_active_target = target

	var prop_name: String = _color_property_for_target(target)

	var snapshot: PackedColorArray = PackedColorArray()
	var snapshot_v = node.get(prop_name)
	if snapshot_v is PackedColorArray:
		snapshot = snapshot_v as PackedColorArray
	_colors_snapshot = PackedColorArray(snapshot)

	var default_color: Color = Color.WHITE
	var default_v = node.get("default_color")
	if default_v is Color:
		default_color = default_v as Color

	var n: int = node.polygon.size()
	var working: PackedColorArray = PackedColorArray()
	working.resize(n)
	for i in n:
		var c: Color = default_color
		if i < snapshot.size():
			c = snapshot[i]
		working[i] = c
	node.set(prop_name, working)

	_ensure_panel()
	_picker.color = working[idx]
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
	var base: Control = EditorInterface.get_base_control()
	var screen_mouse: Vector2 = Vector2(DisplayServer.mouse_get_position())
	var window_pos: Vector2 = Vector2(base.get_window().position)
	var window_mouse: Vector2 = screen_mouse - window_pos
	var base_mouse: Vector2 = window_mouse - base.global_position
	_panel.size = Vector2.ZERO
	_panel.position = base_mouse


func _on_color_changed(c: Color) -> void:
	if _active_node == null or _active_index < 0:
		return
	var prop_name: String = _color_property_for_target(_active_target)
	var arr: PackedColorArray = PackedColorArray()
	var arr_v = _active_node.get(prop_name)
	if arr_v is PackedColorArray:
		arr = arr_v as PackedColorArray
	if _active_index >= arr.size():
		return
	arr[_active_index] = c
	_active_node.set(prop_name, arr)


func _finish_pick() -> void:
	if _active_node == null:
		return
	var node: Polygon2D = _active_node
	var prop_name: String = _color_property_for_target(_active_target)
	var final_arr: PackedColorArray = PackedColorArray()
	var final_v = node.get(prop_name)
	if final_v is PackedColorArray:
		final_arr = final_v as PackedColorArray
	final_arr = PackedColorArray(final_arr)
	var snapshot: PackedColorArray = _colors_snapshot
	var label: String = "Edge"
	if _active_target == TARGET_POINTED:
		label = "Pointed"
	elif _active_target == TARGET_CORNER:
		label = "Corner"
	_active_node = null
	_active_index = -1
	_active_target = ""
	_colors_snapshot = PackedColorArray()
	if _panel != null and is_instance_valid(_panel):
		_panel.visible = false

	node.set(prop_name, snapshot)
	if undo_redo == null:
		node.set(prop_name, final_arr)
		return
	undo_redo.create_action("Set Polygon " + label + " Border Color")
	undo_redo.add_do_property(node, prop_name, final_arr)
	undo_redo.add_undo_property(node, prop_name, snapshot)
	undo_redo.commit_action()


func _signed_area(pts: PackedVector2Array) -> float:
	var s: float = 0.0
	var n: int = pts.size()
	for i in n:
		var p1: Vector2 = pts[i]
		var p2: Vector2 = pts[(i + 1) % n]
		s += (p2.x - p1.x) * (p2.y + p1.y)
	return s
