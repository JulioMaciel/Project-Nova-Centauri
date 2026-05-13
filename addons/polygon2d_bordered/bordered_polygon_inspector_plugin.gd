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
	var shortcuts_btn := Button.new()
	shortcuts_btn.text = "Show Shortcuts"
	if theme and theme.has_icon("Keyboard", "EditorIcons"):
		shortcuts_btn.icon = theme.get_icon("Keyboard", "EditorIcons")
	shortcuts_btn.pressed.connect(_on_show_shortcuts_pressed)
	add_custom_control(shortcuts_btn)

	var fallback: Polygon2D = object as Polygon2D
	_add_paint_section(theme, fallback, "colors", "Edge")
	_add_paint_section(theme, fallback, "corner_colors", "Corner")
	_add_paint_section(theme, fallback, "pointed_colors", "Pointed")


# Builds an inspector section with three controls for a per-element color
# array (edges / corners / pointed caps):
#   - "Fill Empty <label> Colors" button (neighbor-average fill)
#   - "<picker> Paint All <label>s" row
#   - "Only Empty / White <label>s" checkbox limiting the paint action
func _add_paint_section(theme: Theme, fallback: Polygon2D, prop_name: String, label: String) -> void:
	var fill_btn := Button.new()
	fill_btn.text = "Fill Empty %s Colors" % label
	if theme and theme.has_icon("Color", "EditorIcons"):
		fill_btn.icon = theme.get_icon("Color", "EditorIcons")
	fill_btn.tooltip_text = "For every %s whose color is missing or white, set it to the average of its two adjacent %s colors (from the pre-action snapshot)." % [label.to_lower(), label.to_lower()]
	fill_btn.pressed.connect(_on_fill_empty_pressed.bind(fallback, prop_name, label))
	add_custom_control(fill_btn)

	var paint_row := HBoxContainer.new()
	paint_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var paint_picker := ColorPickerButton.new()
	paint_picker.color = Color.WHITE
	paint_picker.custom_minimum_size = Vector2(48, 0)
	paint_row.add_child(paint_picker)
	var paint_btn := Button.new()
	paint_btn.text = "Paint All %ss" % label
	if theme and theme.has_icon("Color", "EditorIcons"):
		paint_btn.icon = theme.get_icon("Color", "EditorIcons")
	paint_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	paint_row.add_child(paint_btn)
	add_custom_control(paint_row)

	var only_empty_check := CheckBox.new()
	only_empty_check.text = "Only Empty / White %ss" % label
	only_empty_check.tooltip_text = "When checked, %ss with a custom color are left alone — only missing entries and exactly-white ones get painted." % label.to_lower()
	add_custom_control(only_empty_check)

	paint_btn.pressed.connect(func() -> void:
		_on_paint_all_pressed(fallback, prop_name, label, paint_picker.color, only_empty_check.button_pressed))


func _on_paint_all_pressed(fallback: Polygon2D, prop_name: String, label: String, paint_color: Color, only_empty: bool) -> void:
	var polys := _selected_bordered_polygons(fallback)
	if polys.is_empty():
		return
	if undo_redo == null:
		return
	undo_redo.create_action("Paint Polygon %s Colors" % label)
	for poly in polys:
		var n: int = poly.polygon.size()
		if n < 1:
			continue

		var old_colors: PackedColorArray = PackedColorArray()
		var old_v = poly.get(prop_name)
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
		undo_redo.add_do_property(poly, prop_name, new_colors)
		undo_redo.add_undo_property(poly, prop_name, PackedColorArray(old_colors))
	undo_redo.commit_action()


func _on_fill_empty_pressed(fallback: Polygon2D, prop_name: String, label: String) -> void:
	var polys := _selected_bordered_polygons(fallback)
	if polys.is_empty():
		return
	if undo_redo == null:
		return
	undo_redo.create_action("Fill Empty Polygon %s Colors" % label)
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


func _on_show_shortcuts_pressed() -> void:
	print("""
=== BorderedPolygon2D Shortcuts ===
  Left Click             — Toggle border on/off for edge / corner / pointed-cap under cursor
  Alt + Left Click       — Promote edge draw priority (edges only)
  Ctrl + Left Click      — Set color to average of the two neighboring element colors
  Middle Mouse Button    — Open color picker for edge / corner / pointed-cap under cursor
  Escape                 — Cancel color picking (while color picker is open)
  Shift + Scroll Up      — Increase border width +0.25 for element under cursor
  Shift + Scroll Down    — Decrease border width -0.25 for element under cursor
===================================
""")


func _selected_bordered_polygons(fallback: Polygon2D) -> Array[Polygon2D]:
	var polys: Array[Polygon2D] = []
	for n in EditorInterface.get_selection().get_selected_nodes():
		if n is Polygon2D and (n as Polygon2D).get_script() == BorderedPolygon2DScript and not polys.has(n):
			polys.append(n)
	if polys.is_empty() and fallback != null and fallback.get_script() == BorderedPolygon2DScript:
		polys.append(fallback)
	return polys
