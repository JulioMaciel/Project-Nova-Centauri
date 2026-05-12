@tool
extends EditorInspectorPlugin

const NUDGE_STEPS: Array[int] = [1, 2, 4, 8, 16, 32, 64, 128]

var undo_redo: EditorUndoRedoManager
var _nudge_step_index = 0


func _step_index() -> int:
	if typeof(_nudge_step_index) != TYPE_INT:
		_nudge_step_index = 0
	return clampi(_nudge_step_index, 0, NUDGE_STEPS.size() - 1)


func _can_handle(object: Object) -> bool:
	if object is Polygon2D:
		return true
	if object != null and object.get_class() == "MultiNodeEdit":
		for n in EditorInterface.get_selection().get_selected_nodes():
			if n is Polygon2D:
				return true
	return false


func _parse_begin(object: Object) -> void:
	var theme := EditorInterface.get_editor_theme()
	var fallback: Polygon2D = object as Polygon2D

	var mirror_btn := Button.new()
	mirror_btn.text = "Mirror Horizontal"
	if theme and theme.has_icon("MirrorX", "EditorIcons"):
		mirror_btn.icon = theme.get_icon("MirrorX", "EditorIcons")
	mirror_btn.pressed.connect(_on_mirror_pressed.bind(fallback))
	add_custom_control(mirror_btn)

	var rotate_btn := Button.new()
	rotate_btn.text = "Rotate Horizontal"
	if theme and theme.has_icon("MirrorX", "EditorIcons"):
		rotate_btn.icon = theme.get_icon("MirrorX", "EditorIcons")
	rotate_btn.pressed.connect(_on_rotate_horizontal_pressed.bind(fallback))
	add_custom_control(rotate_btn)

	var border_btn := Button.new()
	border_btn.text = "Add Border"
	if theme and theme.has_icon("Line2D", "EditorIcons"):
		border_btn.icon = theme.get_icon("Line2D", "EditorIcons")
	border_btn.pressed.connect(_on_add_border_pressed.bind(fallback))
	add_custom_control(border_btn)

	var seamless_btn := Button.new()
	seamless_btn.text = "Test Seamless"
	if theme and theme.has_icon("PackedScene", "EditorIcons"):
		seamless_btn.icon = theme.get_icon("PackedScene", "EditorIcons")
	seamless_btn.pressed.connect(_on_test_seamless_pressed.bind(fallback))
	add_custom_control(seamless_btn)

	var zero_pos_btn := Button.new()
	zero_pos_btn.text = "Zero Position"
	if theme and theme.has_icon("ToolMove", "EditorIcons"):
		zero_pos_btn.icon = theme.get_icon("ToolMove", "EditorIcons")
	zero_pos_btn.pressed.connect(_on_zero_position_pressed.bind(fallback))
	add_custom_control(zero_pos_btn)

	var fill_empty_btn := Button.new()
	fill_empty_btn.text = "Fill Empty Vertex Colors"
	if theme and theme.has_icon("Color", "EditorIcons"):
		fill_empty_btn.icon = theme.get_icon("Color", "EditorIcons")
	fill_empty_btn.tooltip_text = "For every vertex whose color is missing or white, set it to the average of its two adjacent vertices' colors (computed from the pre-action snapshot)."
	fill_empty_btn.pressed.connect(_on_fill_empty_colors_pressed.bind(fallback))
	add_custom_control(fill_empty_btn)

	var paint_row := HBoxContainer.new()
	paint_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var paint_picker := ColorPickerButton.new()
	paint_picker.color = Color.WHITE
	paint_picker.custom_minimum_size = Vector2(48, 0)
	paint_row.add_child(paint_picker)
	var paint_btn := Button.new()
	paint_btn.text = "Paint All Vertices"
	if theme and theme.has_icon("Color", "EditorIcons"):
		paint_btn.icon = theme.get_icon("Color", "EditorIcons")
	paint_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	paint_row.add_child(paint_btn)
	add_custom_control(paint_row)

	var only_empty_check := CheckBox.new()
	only_empty_check.text = "Only Empty / White Vertices"
	only_empty_check.tooltip_text = "When checked, vertices with a custom color are left alone — only missing entries and exactly-white ones get painted."
	add_custom_control(only_empty_check)

	paint_btn.pressed.connect(func() -> void:
		_on_paint_all_vertices_pressed(fallback, paint_picker.color, only_empty_check.button_pressed))

	add_custom_control(_build_nudge_pad(theme, fallback))


func _build_nudge_pad(theme: Theme, object) -> Control:
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL

	var label := Label.new()
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	box.add_child(label)

	var slider := HSlider.new()
	slider.min_value = 0
	slider.max_value = NUDGE_STEPS.size() - 1
	slider.step = 1
	slider.value = float(_step_index())
	slider.tick_count = NUDGE_STEPS.size()
	slider.ticks_on_borders = true
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(slider)

	var buttons: Array[Button] = []
	var grid := GridContainer.new()
	grid.columns = 3
	grid.size_flags_horizontal = Control.SIZE_SHRINK_CENTER

	grid.add_child(_make_spacer())
	var up_btn := _make_nudge_button(theme, "ArrowUp", "Up", Vector2(0, -1), object)
	grid.add_child(up_btn)
	buttons.append(up_btn)
	grid.add_child(_make_spacer())

	var left_btn := _make_nudge_button(theme, "ArrowLeft", "Left", Vector2(-1, 0), object)
	grid.add_child(left_btn)
	buttons.append(left_btn)
	grid.add_child(_make_spacer())
	var right_btn := _make_nudge_button(theme, "ArrowRight", "Right", Vector2(1, 0), object)
	grid.add_child(right_btn)
	buttons.append(right_btn)

	grid.add_child(_make_spacer())
	var down_btn := _make_nudge_button(theme, "ArrowDown", "Down", Vector2(0, 1), object)
	grid.add_child(down_btn)
	buttons.append(down_btn)
	grid.add_child(_make_spacer())

	box.add_child(grid)

	_refresh_nudge_ui(label, buttons)
	slider.value_changed.connect(_on_nudge_step_changed.bind(label, buttons))
	return box


func _on_nudge_step_changed(value: float, label: Label, buttons: Array[Button]) -> void:
	_nudge_step_index = clampi(int(value), 0, NUDGE_STEPS.size() - 1)
	_refresh_nudge_ui(label, buttons)


func _refresh_nudge_ui(label: Label, buttons: Array[Button]) -> void:
	var px: int = NUDGE_STEPS[_step_index()]
	label.text = "Nudge Vertices (%dpx)" % px
	const DIRS: Array[String] = ["up", "left", "right", "down"]
	for i in buttons.size():
		buttons[i].tooltip_text = "Move all vertices %dpx %s" % [px, DIRS[i]]


func _make_spacer() -> Control:
	var c := Control.new()
	c.custom_minimum_size = Vector2(28, 28)
	return c


func _make_nudge_button(theme: Theme, icon_name: String, fallback_text: String, direction: Vector2, object) -> Button:
	var b := Button.new()
	b.custom_minimum_size = Vector2(28, 28)
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		b.icon = theme.get_icon(icon_name, "EditorIcons")
		b.expand_icon = true
	else:
		b.text = fallback_text
	b.pressed.connect(_on_nudge_pressed.bind(direction, object))
	return b


func _selected_polygons(fallback: Polygon2D) -> Array[Polygon2D]:
	var polys: Array[Polygon2D] = []
	for n in EditorInterface.get_selection().get_selected_nodes():
		if n is Polygon2D and not polys.has(n):
			polys.append(n)
	if polys.is_empty() and fallback != null:
		polys.append(fallback)
	return polys


func _on_mirror_pressed(fallback: Polygon2D) -> void:
	var polys := _selected_polygons(fallback)
	if polys.is_empty():
		return
	undo_redo.create_action("Mirror Polygon Horizontal")
	for poly in polys:
		if poly.internal_vertex_count > 0:
			push_warning("Mirror Horizontal: '%s' has internal vertices; skipped." % poly.name)
			continue
		var old_pts: PackedVector2Array = poly.polygon
		var new_pts := _mirror_polygon(old_pts)
		if new_pts.is_empty():
			continue
		undo_redo.add_do_property(poly, "polygon", new_pts)
		undo_redo.add_undo_property(poly, "polygon", old_pts)
	undo_redo.commit_action()


func _on_rotate_horizontal_pressed(fallback: Polygon2D) -> void:
	var polys := _selected_polygons(fallback)
	if polys.is_empty():
		return
	undo_redo.create_action("Rotate Polygon Horizontal")
	for poly in polys:
		var old_pts: PackedVector2Array = poly.polygon
		if old_pts.size() < 2:
			push_warning("Rotate Horizontal: '%s' needs at least 2 points; skipped." % poly.name)
			continue
		var min_x: float = old_pts[0].x
		var max_x: float = old_pts[0].x
		for p in old_pts:
			if p.x < min_x:
				min_x = p.x
			if p.x > max_x:
				max_x = p.x
		var center_x := (min_x + max_x) * 0.5
		var new_pts := PackedVector2Array()
		new_pts.resize(old_pts.size())
		var n := old_pts.size()
		for i in n:
			var p := old_pts[n - 1 - i]
			new_pts[i] = Vector2(2.0 * center_x - p.x, p.y)
		undo_redo.add_do_property(poly, "polygon", new_pts)
		undo_redo.add_undo_property(poly, "polygon", old_pts)
	undo_redo.commit_action()


func _on_add_border_pressed(fallback: Polygon2D) -> void:
	var polys := _selected_polygons(fallback)
	if polys.is_empty():
		return
	undo_redo.create_action("Add Polygon Border")
	for poly in polys:
		if poly.polygon.size() < 2:
			push_warning("Add Border: '%s' needs at least 2 points; skipped." % poly.name)
			continue
		var owner_node: Node = poly.owner if poly.owner else poly
		var existing: Array[Line2D] = []
		for child in poly.get_children():
			if child is Line2D and child.name == "border":
				existing.append(child)

		var line := Line2D.new()
		line.name = "border"
		line.points = poly.polygon
		line.closed = true
		line.width = 1.0
		line.default_color = Color.BLACK

		for old_line in existing:
			var old_owner: Node = old_line.owner
			undo_redo.add_do_method(poly, "remove_child", old_line)
			undo_redo.add_undo_method(poly, "add_child", old_line)
			undo_redo.add_undo_method(old_line, "set_owner", old_owner)
			undo_redo.add_undo_reference(old_line)
		undo_redo.add_do_method(poly, "add_child", line)
		undo_redo.add_do_method(line, "set_owner", owner_node)
		undo_redo.add_do_reference(line)
		undo_redo.add_undo_method(poly, "remove_child", line)
	undo_redo.commit_action()


func _on_test_seamless_pressed(fallback: Polygon2D) -> void:
	var polys := _selected_polygons(fallback)
	if polys.is_empty():
		return
	var scene_root: Node = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		push_warning("Test Seamless: no edited scene.")
		return

	var dir := "res://art"
	if not DirAccess.dir_exists_absolute(dir):
		DirAccess.make_dir_recursive_absolute(dir)

	undo_redo.create_action("Test Seamless")
	for poly in polys:
		var parent: Node = poly.get_parent()
		if parent == null:
			push_warning("Test Seamless: '%s' has no parent; skipped." % poly.name)
			continue
		if poly == scene_root:
			push_warning("Test Seamless: '%s' is the scene root; skipped." % poly.name)
			continue
		var pts: PackedVector2Array = poly.polygon
		if pts.size() < 3:
			push_warning("Test Seamless: '%s' needs at least 3 points; skipped." % poly.name)
			continue
		var min_v: Vector2 = pts[0]
		var max_v: Vector2 = pts[0]
		for p in pts:
			min_v.x = min(min_v.x, p.x)
			min_v.y = min(min_v.y, p.y)
			max_v.x = max(max_v.x, p.x)
			max_v.y = max(max_v.y, p.y)
		var w: float = max_v.x - min_v.x
		var h: float = max_v.y - min_v.y

		var poly_name := String(poly.name)
		var parent_name := String(parent.name)
		var seamless_name := "%s_seamless" % poly_name
		if parent.has_node(NodePath(seamless_name)):
			push_warning("Test Seamless: '%s' already exists as a sibling of '%s'; skipped." % [seamless_name, poly_name])
			continue

		var save_path := "%s/%s_%s.tscn" % [dir, parent_name, poly_name]

		var dup: Node2D = poly.duplicate() as Node2D
		dup.position = Vector2.ZERO
		dup.rotation = 0.0
		dup.scale = Vector2.ONE
		_set_owner_recursive(dup, dup)
		var packed := PackedScene.new()
		var pack_err := packed.pack(dup)
		dup.queue_free()
		if pack_err != OK:
			push_warning("Test Seamless: pack failed for '%s' (%d)." % [poly_name, pack_err])
			continue
		var save_err := ResourceSaver.save(packed, save_path)
		if save_err != OK:
			push_warning("Test Seamless: save failed for '%s' (%d)." % [poly_name, save_err])
			continue

		var loaded := load(save_path) as PackedScene
		if loaded == null:
			push_warning("Test Seamless: failed to reload saved scene for '%s'." % poly_name)
			continue

		var seamless := Node2D.new()
		seamless.name = seamless_name
		seamless.position = poly.position
		var offsets: Array[Vector2] = [
			Vector2(-w, 0), Vector2(w, 0),
			Vector2(0, -h), Vector2(0, h),
			Vector2(-w, -h), Vector2(w, -h),
			Vector2(-w, h), Vector2(w, h),
		]
		var instances: Array[Node] = []
		for offset in offsets:
			var inst: Node = loaded.instantiate()
			if inst is Node2D:
				(inst as Node2D).position = offset
			seamless.add_child(inst)
			instances.append(inst)

		undo_redo.add_do_method(parent, "add_child", seamless)
		undo_redo.add_do_method(seamless, "set_owner", scene_root)
		for inst in instances:
			undo_redo.add_do_method(inst, "set_owner", scene_root)
		undo_redo.add_do_reference(seamless)
		undo_redo.add_undo_method(parent, "remove_child", seamless)
	undo_redo.commit_action()


static func _set_owner_recursive(node: Node, target_owner: Node) -> void:
	for child in node.get_children():
		child.owner = target_owner
		if child.scene_file_path.is_empty():
			_set_owner_recursive(child, target_owner)


func _on_paint_all_vertices_pressed(fallback: Polygon2D, paint_color: Color, only_empty: bool) -> void:
	var polys := _selected_polygons(fallback)
	if polys.is_empty():
		return
	undo_redo.create_action("Paint Polygon Vertex Colors")
	for poly in polys:
		var n: int = poly.polygon.size()
		if n < 1:
			continue
		var old_colors: PackedColorArray = poly.vertex_colors
		var default_color: Color = poly.color
		var new_colors := PackedColorArray()
		new_colors.resize(n)
		for i in n:
			var is_missing: bool = i >= old_colors.size()
			var current: Color = default_color if is_missing else old_colors[i]
			if only_empty:
				var is_white: bool = current == Color.WHITE
				if not (is_missing or is_white):
					new_colors[i] = current
					continue
			new_colors[i] = paint_color
		if old_colors == new_colors:
			continue
		undo_redo.add_do_property(poly, "vertex_colors", new_colors)
		undo_redo.add_undo_property(poly, "vertex_colors", PackedColorArray(old_colors))
	undo_redo.commit_action()


func _on_fill_empty_colors_pressed(fallback: Polygon2D) -> void:
	var polys := _selected_polygons(fallback)
	if polys.is_empty():
		return
	undo_redo.create_action("Fill Empty Polygon Vertex Colors")
	for poly in polys:
		var n: int = poly.polygon.size()
		if n < 3:
			continue
		var old_colors: PackedColorArray = poly.vertex_colors
		var default_color: Color = poly.color
		var snapshot := PackedColorArray()
		snapshot.resize(n)
		for i in n:
			if i < old_colors.size():
				snapshot[i] = old_colors[i]
			else:
				snapshot[i] = default_color
		var new_colors := PackedColorArray(snapshot)
		var changed := false
		for i in n:
			var is_missing: bool = i >= old_colors.size()
			var is_white: bool = snapshot[i] == Color.WHITE
			if not (is_missing or is_white):
				continue
			var prev_c: Color = snapshot[(i - 1 + n) % n]
			var next_c: Color = snapshot[(i + 1) % n]
			var avg: Color = (prev_c + next_c) * 0.5
			new_colors[i] = avg
			changed = true
		if not changed:
			continue
		undo_redo.add_do_property(poly, "vertex_colors", new_colors)
		undo_redo.add_undo_property(poly, "vertex_colors", PackedColorArray(old_colors))
	undo_redo.commit_action()


func _on_zero_position_pressed(fallback: Polygon2D) -> void:
	var polys: Array[Polygon2D] = _selected_polygons(fallback)
	if polys.is_empty():
		return
	undo_redo.create_action("Zero Polygon Position")
	for poly in polys:
		var old_pos: Vector2 = poly.position
		if old_pos == Vector2.ZERO:
			continue
		var old_pts: PackedVector2Array = poly.polygon
		var basis_xform: Transform2D = Transform2D(poly.rotation, poly.scale, poly.skew, Vector2.ZERO)
		var offset: Vector2 = basis_xform.affine_inverse() * old_pos
		var new_pts: PackedVector2Array = PackedVector2Array(old_pts)
		for i in old_pts.size():
			new_pts[i] = old_pts[i] + offset
		undo_redo.add_do_property(poly, "polygon", new_pts)
		undo_redo.add_do_property(poly, "position", Vector2.ZERO)
		undo_redo.add_undo_property(poly, "polygon", old_pts)
		undo_redo.add_undo_property(poly, "position", old_pos)
	undo_redo.commit_action()


func _on_nudge_pressed(direction: Vector2, poly: Polygon2D) -> void:
	var roots: Array[Node] = []
	var selected: Array[Node] = EditorInterface.get_selection().get_selected_nodes()
	for n in selected:
		if n is Polygon2D and not roots.has(n):
			roots.append(n)
	if roots.is_empty() and poly != null:
		roots.append(poly)
	if roots.is_empty():
		return

	var polys: Array[Polygon2D] = []
	var lines: Array[Line2D] = []
	for r in roots:
		_collect_nudge_targets(r, polys, lines)
	if polys.is_empty() and lines.is_empty():
		return

	var offset: Vector2 = direction * float(NUDGE_STEPS[_step_index()])
	undo_redo.create_action("Nudge Polygon Vertices")
	for p in polys:
		var old_poly: PackedVector2Array = p.polygon
		if old_poly.is_empty():
			continue
		var new_poly := PackedVector2Array(old_poly)
		for i in new_poly.size():
			new_poly[i] = old_poly[i] + offset
		undo_redo.add_do_property(p, "polygon", new_poly)
		undo_redo.add_undo_property(p, "polygon", old_poly)
	for line in lines:
		var old_line_pts: PackedVector2Array = line.points
		var new_line_pts := PackedVector2Array(old_line_pts)
		for i in new_line_pts.size():
			new_line_pts[i] = old_line_pts[i] + offset
		undo_redo.add_do_property(line, "points", new_line_pts)
		undo_redo.add_undo_property(line, "points", old_line_pts)
	undo_redo.commit_action()


static func _collect_nudge_targets(node: Node, polys: Array[Polygon2D], lines: Array[Line2D]) -> void:
	if node is Polygon2D:
		polys.append(node)
	elif node is Line2D:
		lines.append(node)
	for child in node.get_children():
		_collect_nudge_targets(child, polys, lines)


static func _mirror_polygon(pts: PackedVector2Array) -> PackedVector2Array:
	if pts.size() < 3:
		push_warning("Mirror Horizontal: polygon needs at least 3 points.")
		return PackedVector2Array()
	var max_x: float = pts[0].x
	for p in pts:
		if p.x > max_x:
			max_x = p.x
	var kept: Array[Vector2] = []
	var marker_count := 0
	for p in pts:
		if is_equal_approx(p.x, max_x):
			marker_count += 1
		else:
			kept.append(p)
	if marker_count != 2 or kept.is_empty():
		push_warning("Mirror Horizontal: expected exactly 2 max-x center markers, got %d." % marker_count)
		return PackedVector2Array()
	var out := PackedVector2Array()
	for p in kept:
		out.append(p)
	for i in range(kept.size() - 1, -1, -1):
		var p := kept[i]
		out.append(Vector2(2.0 * max_x - p.x, p.y))
	return out
