@tool
extends RefCounted

const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2

const PREVIEW_TRI := 1
const PREVIEW_TRI_E := 2
const PREVIEW_CUT := 3
const PREVIEW_PAINT := 4
const PREVIEW_PAINT_AVG := 5

const PANEL_BG := Color(0.13, 0.13, 0.16, 0.92)
const PANEL_BORDER := Color(0.0, 0.0, 0.0, 1.0)
const PANEL_RADIUS := 5

const ACCENT_BLUE := Color(0.32, 0.58, 0.89)
const ACCENT_CYAN := Color(0.25, 0.71, 1.0)
const TEXT_BRIGHT := Color(0.80, 0.80, 0.82)
const TEXT_DIM := Color(0.56, 0.56, 0.60)
const TEXT_MUTE := Color(0.42, 0.42, 0.46)

var left_island: PanelContainer = null
var right_island: PanelContainer = null
var bottom_left_island: PanelContainer = null
var bottom_right_island: PanelContainer = null

var mode_buttons: Dictionary = {}
var mode_button_group: ButtonGroup = null
var preview_buttons: Dictionary = {}
var action_buttons: Array[Button] = []
var edge_insert_button: Button = null
var ribbon_picker: ColorPickerButton = null

var selection_inspector: Control = null
var selection_count_label: Label = null
var selection_metrics: GridContainer = null
var layers_list: VBoxContainer = null
var swatch_row: GridContainer = null
var cursor_hud_label: Label = null

var _host: Object = null
var _session: RefCounted = null
var _tools_box: VBoxContainer = null
var _layer_button_group: ButtonGroup = null
var _layer_buttons: Dictionary = {}
var _recent_swatch_buttons: Array[Button] = []
var _last_cursor_world: Vector2 = Vector2.ZERO
var _last_zoom: float = 1.0


static func make_floating_panel() -> PanelContainer:
	var p := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = PANEL_BG
	sb.border_color = PANEL_BORDER
	sb.border_width_left = 1
	sb.border_width_right = 1
	sb.border_width_top = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = PANEL_RADIUS
	sb.corner_radius_top_right = PANEL_RADIUS
	sb.corner_radius_bottom_left = PANEL_RADIUS
	sb.corner_radius_bottom_right = PANEL_RADIUS
	sb.shadow_color = Color(0.0, 0.0, 0.0, 0.4)
	sb.shadow_size = 8
	sb.content_margin_left = 6
	sb.content_margin_right = 6
	sb.content_margin_top = 6
	sb.content_margin_bottom = 6
	p.add_theme_stylebox_override("panel", sb)
	return p


func build(canvas_stack: Control, host: Object) -> void:
	_host = host
	_build_left_island(canvas_stack)
	_build_right_island(canvas_stack)
	_build_paint_dock(canvas_stack)
	_build_cursor_hud(canvas_stack)


func bind(session: RefCounted) -> void:
	_session = session
	refresh_all()


func refresh_all() -> void:
	refresh_mode()
	refresh_tools()
	refresh_layers()
	refresh_selection()
	refresh_paint()
	refresh_cursor_hud()


func refresh_mode() -> void:
	if _session == null:
		return
	if mode_buttons.has(_session.edit_mode):
		(mode_buttons[_session.edit_mode] as Button).set_pressed_no_signal(true)


func refresh_tools() -> void:
	if _session == null:
		for b in action_buttons:
			b.disabled = true
		for k in preview_buttons.keys():
			(preview_buttons[k] as Button).disabled = true
		return
	var has_target: bool = _session.has_target()
	var on_blender: bool = _session.active_layer_index == EditSession.ACTIVE_LAYER_BLENDER
	var mode: int = _session.edit_mode
	_set_preview_button(PREVIEW_TRI, has_target and mode == MODE_FACE and on_blender, _session.preview_mode == PREVIEW_TRI)
	_set_preview_button(PREVIEW_TRI_E, has_target and mode == MODE_FACE and on_blender, _session.preview_mode == PREVIEW_TRI_E)
	_set_preview_button(PREVIEW_CUT, has_target and mode == MODE_FACE and on_blender, _session.preview_mode == PREVIEW_CUT)
	_set_preview_button(PREVIEW_PAINT, has_target, _session.preview_mode == PREVIEW_PAINT)
	_set_preview_button(PREVIEW_PAINT_AVG, has_target, _session.preview_mode == PREVIEW_PAINT_AVG)
	_set_preview_button(EditSession.PREVIEW_SUBDIVIDE, has_target and mode == MODE_EDGE, _session.preview_mode == EditSession.PREVIEW_SUBDIVIDE)

	for b in action_buttons:
		var tool: String = String(b.get_meta("tool", ""))
		var enabled := has_target
		match tool:
			"lock", "merge":
				enabled = has_target and mode == MODE_VERTEX
			"split", "fill_v":
				enabled = has_target and mode == MODE_VERTEX and on_blender
			"fill_e":
				enabled = has_target and mode == MODE_EDGE and on_blender
			"create_edge":
				enabled = has_target and mode == MODE_VERTEX and not on_blender
			"insert":
				enabled = has_target and not on_blender
			"compact", "triangle_cut":
				enabled = has_target and on_blender
		b.disabled = not enabled
	if edge_insert_button != null:
		edge_insert_button.set_pressed_no_signal(_session.poly_edge_insert_enabled)


func refresh_layers() -> void:
	if layers_list == null:
		return
	for child in layers_list.get_children():
		child.queue_free()
	_layer_buttons.clear()
	if _session == null or not _session.has_target():
		layers_list.add_child(_muted_label("No art loaded"))
		return
	var blender_count := 0
	var blender_verts := {}
	for i in _session.current_polygons().size():
		if i < _session.layer_kind.size() and _session.layer_kind[i] == EditSession.LAYER_KIND_BLENDER:
			blender_count += 1
			var blender_entry: PackedInt32Array = _session.current_polygons()[i] as PackedInt32Array
			for vi in blender_entry:
				blender_verts[vi] = true
	layers_list.add_child(_make_layer_row(EditSession.ACTIVE_LAYER_BLENDER, "Blender", "%d tris - %d verts" % [blender_count, blender_verts.size()]))
	for i in _session.current_polygons().size():
		if i >= _session.layer_kind.size() or _session.layer_kind[i] != EditSession.LAYER_KIND_POLYGON:
			continue
		var entry: PackedInt32Array = _session.current_polygons()[i] as PackedInt32Array
		layers_list.add_child(_make_layer_row(i, "Polygon #%d" % i, "%d verts" % entry.size()))


func refresh_selection() -> void:
	if selection_inspector == null:
		return
	if _session == null or not _session.has_selection():
		selection_inspector.visible = false
		return
	selection_inspector.visible = true
	var count: int = _session.current_selection().size()
	var noun := "vertices"
	match _session.edit_mode:
		MODE_EDGE:
			noun = "edges"
		MODE_FACE:
			noun = "faces"
	selection_count_label.text = "%d %s" % [count, noun]
	_clear_children(selection_metrics)
	_add_metric("length", _selection_length_text())
	_add_metric("avg color", _selection_avg_color_text())
	_add_metric("locked", _selection_locked_text())


func refresh_paint() -> void:
	if _session == null:
		return
	if ribbon_picker != null and ribbon_picker.color != _session.paint_color:
		ribbon_picker.color = _session.paint_color
	for b in _recent_swatch_buttons:
		b.visible = false
	for i in min(_session.recent_colors.size(), _recent_swatch_buttons.size()):
		var btn := _recent_swatch_buttons[i]
		btn.visible = true
		var c: Color = _session.recent_colors[i]
		btn.icon = _color_icon(c, 20)
		btn.tooltip_text = c.to_html(false)


func refresh_cursor_hud() -> void:
	if cursor_hud_label == null:
		return
	var frame := 128
	if _session != null:
		frame = _session.frame_size
	cursor_hud_label.text = "cursor %d, %d - zoom %.1fx - frame %d" % [
		roundi(_last_cursor_world.x), roundi(_last_cursor_world.y), _last_zoom, frame
	]


func set_cursor_world(world: Vector2) -> void:
	_last_cursor_world = world
	refresh_cursor_hud()


func set_zoom(zoom: float) -> void:
	_last_zoom = zoom
	refresh_cursor_hud()


func _build_left_island(canvas_stack: Control) -> void:
	left_island = make_floating_panel()
	left_island.anchor_left = 0.0
	left_island.anchor_top = 0.0
	left_island.offset_left = 16.0
	left_island.offset_top = 16.0
	left_island.offset_right = 92.0
	left_island.offset_bottom = 548.0
	canvas_stack.add_child(left_island)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 10)
	left_island.add_child(box)

	var mode_box := VBoxContainer.new()
	mode_box.add_theme_constant_override("separation", 4)
	box.add_child(mode_box)
	mode_button_group = ButtonGroup.new()
	mode_buttons[MODE_VERTEX] = _add_mode_button(mode_box, MODE_VERTEX, "EditorPosition", "Vertex", "Vertex mode")
	mode_buttons[MODE_EDGE] = _add_mode_button(mode_box, MODE_EDGE, "CurveEdit", "Edge", "Edge mode")
	mode_buttons[MODE_FACE] = _add_mode_button(mode_box, MODE_FACE, "Polygon2D", "Face", "Face mode")

	_tools_box = VBoxContainer.new()
	_tools_box.add_theme_constant_override("separation", 6)
	box.add_child(_tools_box)
	_add_preview_tool(PREVIEW_TRI, "AutoTriangle", "Tri", "New triangle (T)")
	_add_preview_tool(PREVIEW_TRI_E, "EditorHandleAdd", "Stitch", "Stitch triangle (Y)")
	_add_preview_tool(PREVIEW_CUT, "ActionCut", "Cut", "Cut triangle (X)")
	_tools_box.add_child(HSeparator.new())
	_add_preview_tool(PREVIEW_PAINT, "Paint", "Paint", "Paint (P)")
	_add_preview_tool(PREVIEW_PAINT_AVG, "Blend", "Avg", "Paint average")
	_add_preview_tool(EditSession.PREVIEW_SUBDIVIDE, "CurveEdit", "Sub", "Subdivide (S)")
	_tools_box.add_child(HSeparator.new())
	_add_action_tool("lock", "Lock", "Lock", "Toggle lock", Callable(_host, "_on_lock_toggle_pressed"))
	_add_action_tool("merge", "ToolConnect", "Merge", "Merge vertices", Callable(_host, "_on_merge_pressed"))
	_add_action_tool("split", "EditAddRemove", "Split", "Split vertices", Callable(_host, "_on_split_pressed"))
	_add_action_tool("fill_v", "OneWayTile", "Fill V", "Fill triangle from vertices", Callable(_host, "_on_fill_v_pressed"))
	_add_action_tool("fill_e", "Bucket", "Fill E", "Fill triangle from edges", Callable(_host, "_on_fill_e_pressed"))
	_add_action_tool("create_edge", "ToolConnect", "Edge", "New edge", Callable(_host, "_on_create_edge_pressed"))
	edge_insert_button = _add_action_tool("insert", "EditorHandleAdd", "Insert", "Insert on edge", Callable(_host, "_on_edge_insert_toggled"), true)
	_add_action_tool("compact", "Clear", "Compact", "Compact vertices", Callable(_host, "_on_compact_pressed"))
	_add_action_tool("triangle_cut", "ToolTriangle", "Tri Cut", "Triangle cut", Callable(_host, "_on_triangle_cut_pressed"))


func _build_right_island(canvas_stack: Control) -> void:
	right_island = make_floating_panel()
	right_island.anchor_left = 1.0
	right_island.anchor_right = 1.0
	right_island.offset_left = -292.0
	right_island.offset_right = -16.0
	right_island.offset_top = 16.0
	right_island.offset_bottom = 380.0
	canvas_stack.add_child(right_island)

	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", 12)
	right_island.add_child(box)

	var header := HBoxContainer.new()
	box.add_child(header)
	header.add_child(_heading("LAYERS"))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(spacer)
	var add_btn := Button.new()
	add_btn.text = "+"
	add_btn.tooltip_text = "New polygon layer"
	add_btn.custom_minimum_size = Vector2(28, 24)
	add_btn.pressed.connect(Callable(_host, "_on_new_polygon_pressed"))
	header.add_child(add_btn)

	layers_list = VBoxContainer.new()
	layers_list.add_theme_constant_override("separation", 4)
	box.add_child(layers_list)
	_layer_button_group = ButtonGroup.new()

	selection_inspector = VBoxContainer.new()
	selection_inspector.add_theme_constant_override("separation", 8)
	box.add_child(selection_inspector)
	selection_inspector.add_child(_heading("SELECTION"))
	selection_count_label = Label.new()
	selection_count_label.add_theme_color_override("font_color", ACCENT_CYAN)
	selection_inspector.add_child(selection_count_label)

	var actions := GridContainer.new()
	actions.columns = 2
	actions.add_theme_constant_override("h_separation", 6)
	actions.add_theme_constant_override("v_separation", 6)
	selection_inspector.add_child(actions)
	actions.add_child(_mini_action("Subdivide  S", Callable(_host, "_on_subdivide_pressed")))
	actions.add_child(_mini_action("New edge", Callable(_host, "_on_create_edge_pressed")))
	actions.add_child(_mini_action("Paint  P", Callable(_host, "_on_preview_button_toggled").bind(true, PREVIEW_PAINT)))

	selection_metrics = GridContainer.new()
	selection_metrics.columns = 2
	selection_metrics.add_theme_constant_override("h_separation", 20)
	selection_inspector.add_child(selection_metrics)


func _build_paint_dock(canvas_stack: Control) -> void:
	bottom_left_island = make_floating_panel()
	bottom_left_island.anchor_top = 1.0
	bottom_left_island.anchor_bottom = 1.0
	bottom_left_island.offset_left = 16.0
	bottom_left_island.offset_right = 360.0
	bottom_left_island.offset_top = -80.0
	bottom_left_island.offset_bottom = -20.0
	canvas_stack.add_child(bottom_left_island)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	bottom_left_island.add_child(row)
	row.add_child(_heading("PAINT"))

	ribbon_picker = ColorPickerButton.new()
	ribbon_picker.custom_minimum_size = Vector2(36, 32)
	ribbon_picker.color_changed.connect(Callable(_host, "_on_ribbon_color_changed"))
	row.add_child(ribbon_picker)
	row.add_child(VSeparator.new())

	swatch_row = GridContainer.new()
	swatch_row.columns = 6
	swatch_row.add_theme_constant_override("h_separation", 6)
	row.add_child(swatch_row)
	for i in 6:
		var btn := Button.new()
		btn.custom_minimum_size = Vector2(28, 28)
		btn.pressed.connect(Callable(_host, "_on_swatch_pressed").bind(i))
		swatch_row.add_child(btn)
		_recent_swatch_buttons.append(btn)


func _build_cursor_hud(canvas_stack: Control) -> void:
	bottom_right_island = make_floating_panel()
	bottom_right_island.anchor_left = 1.0
	bottom_right_island.anchor_right = 1.0
	bottom_right_island.anchor_top = 1.0
	bottom_right_island.anchor_bottom = 1.0
	bottom_right_island.offset_left = -332.0
	bottom_right_island.offset_right = -16.0
	bottom_right_island.offset_top = -58.0
	bottom_right_island.offset_bottom = -20.0
	canvas_stack.add_child(bottom_right_island)

	cursor_hud_label = Label.new()
	cursor_hud_label.add_theme_color_override("font_color", TEXT_DIM)
	bottom_right_island.add_child(cursor_hud_label)


func _add_mode_button(parent: VBoxContainer, mode: int, icon_name: String, label: String, tooltip: String) -> Button:
	var btn := Button.new()
	btn.text = label
	btn.tooltip_text = tooltip
	btn.toggle_mode = true
	btn.button_group = mode_button_group
	btn.custom_minimum_size = Vector2(64, 46)
	btn.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	btn.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP
	btn.expand_icon = false
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	btn.pressed.connect(Callable(_host, "_on_mode_button_pressed").bind(mode))
	parent.add_child(btn)
	return btn


func _add_preview_tool(preview_mode: int, icon_name: String, text: String, tooltip: String) -> Button:
	var btn := _tool_button(icon_name, text, tooltip)
	btn.toggle_mode = true
	btn.toggled.connect(Callable(_host, "_on_preview_button_toggled").bind(preview_mode))
	_tools_box.add_child(btn)
	preview_buttons[preview_mode] = btn
	return btn


func _add_action_tool(tool: String, icon_name: String, text: String, tooltip: String, handler: Callable, toggle := false) -> Button:
	var btn := _tool_button(icon_name, text, tooltip)
	btn.set_meta("tool", tool)
	btn.toggle_mode = toggle
	if toggle:
		btn.toggled.connect(handler)
	else:
		btn.pressed.connect(handler)
	_tools_box.add_child(btn)
	action_buttons.append(btn)
	return btn


func _tool_button(icon_name: String, text: String, tooltip: String) -> Button:
	var btn := Button.new()
	btn.tooltip_text = tooltip
	btn.text = text
	btn.custom_minimum_size = Vector2(64, 32)
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	return btn


func _set_preview_button(preview_mode: int, enabled: bool, pressed: bool) -> void:
	if not preview_buttons.has(preview_mode):
		return
	var btn: Button = preview_buttons[preview_mode]
	btn.disabled = not enabled
	btn.set_pressed_no_signal(pressed)


func _make_layer_row(layer_index: int, title: String, detail: String) -> Control:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	var btn := Button.new()
	btn.toggle_mode = true
	btn.button_group = _layer_button_group
	btn.text = "%s\n%s" % [title, detail]
	btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn.custom_minimum_size = Vector2(208, 46)
	btn.pressed.connect(Callable(_host, "_on_layer_button_pressed").bind(layer_index))
	btn.set_pressed_no_signal(_session != null and _session.active_layer_index == layer_index)
	_layer_buttons[layer_index] = btn
	row.add_child(btn)
	var eye := Button.new()
	eye.text = "o"
	eye.tooltip_text = "Layer visibility placeholder"
	eye.disabled = true
	eye.custom_minimum_size = Vector2(28, 28)
	row.add_child(eye)
	return row


func _mini_action(text: String, handler: Callable) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.custom_minimum_size = Vector2(98, 28)
	btn.pressed.connect(handler)
	return btn


func _heading(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", TEXT_DIM)
	return l


func _muted_label(text: String) -> Label:
	var l := Label.new()
	l.text = text
	l.add_theme_color_override("font_color", TEXT_MUTE)
	return l


func _clear_children(parent: Node) -> void:
	for child in parent.get_children():
		child.queue_free()


func _add_metric(label: String, value: String) -> void:
	var k := Label.new()
	k.text = label
	k.add_theme_color_override("font_color", TEXT_MUTE)
	selection_metrics.add_child(k)
	var v := Label.new()
	v.text = value
	v.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	v.add_theme_color_override("font_color", TEXT_BRIGHT)
	selection_metrics.add_child(v)


func _selection_length_text() -> String:
	if _session == null or _session.edit_mode != MODE_EDGE:
		return "--"
	var pts: PackedVector2Array = _session.current_polygon()
	var total := 0.0
	for e in _session.selected_edges:
		if e < 0 or e >= _session.edge_count():
			continue
		var ep: Vector2i = _session.edge_endpoints(e)
		if ep.x >= 0 and ep.x < pts.size() and ep.y >= 0 and ep.y < pts.size():
			total += pts[ep.x].distance_to(pts[ep.y])
	return "%.1f px" % total


func _selection_avg_color_text() -> String:
	if _session == null:
		return "--"
	var verts: PackedInt32Array = _session.implied_vertex_set()
	if verts.is_empty():
		return "--"
	var colors: PackedColorArray = _session.current_vertex_colors()
	var sum := Color(0, 0, 0, 0)
	for v in verts:
		var c: Color = _session.current_default_color()
		if v >= 0 and v < colors.size():
			c = colors[v]
		sum += c
	var inv := 1.0 / float(verts.size())
	var avg := Color(sum.r * inv, sum.g * inv, sum.b * inv, sum.a * inv)
	return "#" + avg.to_html(false)


func _selection_locked_text() -> String:
	if _session == null or _session.edit_mode != MODE_VERTEX:
		return "--"
	var locked := 0
	for v in _session.selected_vertices:
		if _session.is_vertex_locked(v):
			locked += 1
	return "%d/%d" % [locked, _session.selected_vertices.size()]


func _color_icon(c: Color, size: int) -> Texture2D:
	var img := Image.create(size, size, false, Image.FORMAT_RGBA8)
	img.fill(c)
	return ImageTexture.create_from_image(img)
