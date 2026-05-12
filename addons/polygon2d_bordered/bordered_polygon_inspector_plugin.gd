@tool
extends EditorInspectorPlugin

const BorderedPolygon2DScript := preload("res://addons/polygon2d_bordered/bordered_polygon_2d.gd")

var undo_redo


func _can_handle(object: Object) -> bool:
	if object is Polygon2D and (object as Polygon2D).get_script() == BorderedPolygon2DScript:
		return true
	if object != null and object.get_class() == "MultiNodeEdit":
		for n in EditorInterface.get_selection().get_selected_nodes():
			if n is Polygon2D and (n as Polygon2D).get_script() == BorderedPolygon2DScript:
				return true
	return false


func _parse_begin(object: Object) -> void:
	var theme := EditorInterface.get_editor_theme()
	var fallback: Polygon2D = object as Polygon2D

	var fill_edges_btn := Button.new()
	fill_edges_btn.text = "Fill Empty Edge Colors"
	if theme and theme.has_icon("Color", "EditorIcons"):
		fill_edges_btn.icon = theme.get_icon("Color", "EditorIcons")
	fill_edges_btn.tooltip_text = "For every edge whose color is missing or white, set it to the average of its two adjacent edges' colors (computed from the pre-action snapshot)."
	fill_edges_btn.pressed.connect(_on_fill_empty_pressed.bind(fallback, "colors", "Edge"))
	add_custom_control(fill_edges_btn)

	var paint_row := HBoxContainer.new()
	paint_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var paint_picker := ColorPickerButton.new()
	paint_picker.color = Color.WHITE
	paint_picker.custom_minimum_size = Vector2(48, 0)
	paint_row.add_child(paint_picker)
	var paint_btn := Button.new()
	paint_btn.text = "Paint All Edges"
	if theme and theme.has_icon("Color", "EditorIcons"):
		paint_btn.icon = theme.get_icon("Color", "EditorIcons")
	paint_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	paint_row.add_child(paint_btn)
	add_custom_control(paint_row)

	var only_empty_check := CheckBox.new()
	only_empty_check.text = "Only Empty / White Edges"
	only_empty_check.tooltip_text = "When checked, edges with a custom color are left alone — only missing entries and exactly-white ones get painted."
	add_custom_control(only_empty_check)

	paint_btn.pressed.connect(func() -> void:
		_on_paint_all_edges_pressed(fallback, paint_picker.color, only_empty_check.button_pressed))


func _on_paint_all_edges_pressed(fallback: Polygon2D, paint_color: Color, only_empty: bool) -> void:
	var polys := _selected_bordered_polygons(fallback)
	if polys.is_empty():
		return
	if undo_redo == null:
		return
	undo_redo.create_action("Paint Polygon Edge Colors")
	for poly in polys:
		var n: int = poly.polygon.size()
		if n < 1:
			continue

		var old_colors: PackedColorArray = PackedColorArray()
		var old_v = poly.get("colors")
		if old_v is PackedColorArray:
			old_colors = old_v as PackedColorArray

		var default_color: Color = Color.WHITE
		var default_v = poly.get("default_color")
		if default_v is Color:
			default_color = default_v as Color

		var new_colors: PackedColorArray = PackedColorArray()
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
		undo_redo.add_do_property(poly, "colors", new_colors)
		undo_redo.add_undo_property(poly, "colors", PackedColorArray(old_colors))
	undo_redo.commit_action()


func _on_fill_empty_pressed(fallback: Polygon2D, prop_name: String, label: String) -> void:
	var polys := _selected_bordered_polygons(fallback)
	if polys.is_empty():
		return
	if undo_redo == null:
		return
	undo_redo.create_action("Fill Empty Polygon " + label + " Colors")
	for poly in polys:
		var n: int = poly.polygon.size()
		if n < 3:
			continue

		var old_colors: PackedColorArray = PackedColorArray()
		var old_v = poly.get(prop_name)
		if old_v is PackedColorArray:
			old_colors = old_v as PackedColorArray

		var default_color: Color = Color.WHITE
		var default_v = poly.get("default_color")
		if default_v is Color:
			default_color = default_v as Color

		var snapshot: PackedColorArray = PackedColorArray()
		snapshot.resize(n)
		for i in n:
			if i < old_colors.size():
				snapshot[i] = old_colors[i]
			else:
				snapshot[i] = default_color

		var new_colors: PackedColorArray = PackedColorArray(snapshot)
		var changed: bool = false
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
		undo_redo.add_do_property(poly, prop_name, new_colors)
		undo_redo.add_undo_property(poly, prop_name, PackedColorArray(old_colors))
	undo_redo.commit_action()


func _selected_bordered_polygons(fallback: Polygon2D) -> Array[Polygon2D]:
	var polys: Array[Polygon2D] = []
	for n in EditorInterface.get_selection().get_selected_nodes():
		if n is Polygon2D and (n as Polygon2D).get_script() == BorderedPolygon2DScript and not polys.has(n):
			polys.append(n)
	if polys.is_empty() and fallback != null and fallback.get_script() == BorderedPolygon2DScript:
		polys.append(fallback)
	return polys
