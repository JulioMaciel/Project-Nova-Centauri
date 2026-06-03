@tool
extends RefCounted

const SNAP_STEPS: Array[int] = [1, 2, 4, 8, 16]
const FRAME_SIZES: Array[int] = [32, 64, 128, 256]

const ACCENT_BLUE := Color(0.32, 0.58, 0.89)
const ACCENT_PINK := Color(1.0, 0.37, 0.63)
const TEXT_DIM := Color(0.56, 0.56, 0.60)

var new_button: Button = null
var node_label: Label = null
var active_layer_label: Label = null
var mirror_mode_button: Button = null
var test_seamless_button: Button = null
var inner_edges_button: Button = null
var snap_menu: MenuButton = null
var absolute_snap_button: Button = null
var magnet_button: Button = null
var frame_menu: MenuButton = null
var settings_button: Button = null
var debug_button: Button = null

var _toolbar: HBoxContainer = null
var _host: Object = null


func build(top_bar: HBoxContainer, host: Object) -> void:
	_host = host
	_toolbar = top_bar
	_build_top_utility_bar()


func _build_top_utility_bar() -> void:
	_toolbar.custom_minimum_size = Vector2(0, 32)
	_toolbar.add_theme_constant_override("separation", 8)

	new_button = _make_icon_button("New", "New Art", "Create a new PolyPlusArt resource under res://art/polyplus/")
	new_button.pressed.connect(Callable(_host, "_on_new_pressed"))
	_toolbar.add_child(new_button)

	_toolbar.add_child(VSeparator.new())

	node_label = Label.new()
	node_label.text = "(none)"
	node_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_toolbar.add_child(node_label)

	var sep := Label.new()
	sep.text = ">"
	sep.add_theme_color_override("font_color", TEXT_DIM)
	sep.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_toolbar.add_child(sep)

	active_layer_label = Label.new()
	active_layer_label.text = ""
	active_layer_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	active_layer_label.add_theme_stylebox_override("normal", _pill_style(ACCENT_BLUE, 0.22))
	active_layer_label.add_theme_color_override("font_color", ACCENT_BLUE)
	_toolbar.add_child(active_layer_label)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_toolbar.add_child(spacer)

	mirror_mode_button = _make_chip_button("Mirror Mode", "Mirror the left half onto the right; left side is the editable source, right side regenerates automatically", ACCENT_PINK)
	mirror_mode_button.toggle_mode = true
	mirror_mode_button.toggled.connect(Callable(_host, "_on_mirror_mode_toggled"))
	_toolbar.add_child(mirror_mode_button)

	test_seamless_button = _make_chip_button("Seamless Test", "Tile the art repeatedly on the canvas to verify edges line up for seamless use", TEXT_DIM)
	test_seamless_button.toggle_mode = true
	test_seamless_button.toggled.connect(Callable(_host, "_on_test_seamless_toggled"))
	_toolbar.add_child(test_seamless_button)

	snap_menu = MenuButton.new()
	snap_menu.text = "Snap 1"
	snap_menu.tooltip_text = "Grid snap step, in pixels"
	snap_menu.flat = false
	for i in SNAP_STEPS.size():
		snap_menu.get_popup().add_item("Snap %d" % SNAP_STEPS[i], SNAP_STEPS[i])
	snap_menu.get_popup().id_pressed.connect(Callable(_host, "_on_snap_menu_id_pressed"))
	_toolbar.add_child(snap_menu)

	absolute_snap_button = _make_chip_button("Abs", "Snap final vertex position to the nearest grid multiple (off = snap movement delta instead)", TEXT_DIM, 56)
	absolute_snap_button.toggle_mode = true
	absolute_snap_button.toggled.connect(Callable(_host, "_on_absolute_snap_toggled"))
	_toolbar.add_child(absolute_snap_button)

	magnet_button = _make_chip_button("Magnet", "Snap dragged vertices onto nearby vertices outside the selection", TEXT_DIM, 72)
	magnet_button.toggle_mode = true
	magnet_button.toggled.connect(Callable(_host, "_on_magnet_toggled"))
	_toolbar.add_child(magnet_button)

	frame_menu = MenuButton.new()
	frame_menu.text = "Frame 128"
	frame_menu.tooltip_text = "Canvas frame size, in pixels"
	frame_menu.flat = false
	for i in FRAME_SIZES.size():
		frame_menu.get_popup().add_item("Frame %d" % FRAME_SIZES[i], FRAME_SIZES[i])
	frame_menu.get_popup().id_pressed.connect(Callable(_host, "_on_frame_menu_id_pressed"))
	_toolbar.add_child(frame_menu)

	inner_edges_button = _make_chip_button("Edges", "Show every vertex-to-vertex edge line of all layers on the canvas (Alt+2)", ACCENT_BLUE)
	inner_edges_button.toggle_mode = true
	inner_edges_button.toggled.connect(Callable(_host, "_on_inner_edges_toggled"))
	_toolbar.add_child(inner_edges_button)

	_toolbar.add_child(VSeparator.new())

	debug_button = _make_chip_button("Record Debug Log", "Debug Mode: append a JSONL snapshot of the PolyPlusArt to res://addons/polygon_2d_plus/debug_logs/ after every committed action (including undo/redo). Use to reproduce a bug, then hand the file to the AI agent. Auto-disables on art swap.", ACCENT_PINK)
	debug_button.toggle_mode = true
	debug_button.toggled.connect(Callable(_host, "_on_debug_toggled"))
	_toolbar.add_child(debug_button)

	settings_button = _make_icon_button("Tools", "Shortcuts", "Edit keyboard shortcuts")
	settings_button.pressed.connect(Callable(_host, "_on_settings_pressed"))
	_toolbar.add_child(settings_button)


func _make_icon_button(icon_name: String, label: String, tooltip: String) -> Button:
	var btn := Button.new()
	btn.flat = true
	btn.tooltip_text = tooltip
	btn.custom_minimum_size = Vector2(30, 28)
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	else:
		btn.text = label
	return btn


func _make_chip_button(text: String, tooltip: String, accent: Color, min_width: int = 124) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.tooltip_text = tooltip
	btn.custom_minimum_size = Vector2(min_width, 28)
	btn.add_theme_color_override("font_color", accent)
	# Accent-tinted pressed state so an active toggle reads clearly.
	btn.add_theme_color_override("font_pressed_color", Color(0.92, 0.92, 0.94))
	btn.add_theme_color_override("font_hover_pressed_color", Color(0.92, 0.92, 0.94))
	btn.add_theme_stylebox_override("pressed", _chip_pressed_style(accent))
	btn.add_theme_stylebox_override("hover_pressed", _chip_pressed_style(accent))
	return btn


func _chip_pressed_style(accent: Color) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(accent.r, accent.g, accent.b, 0.35)
	sb.border_color = accent
	sb.border_width_left = 1
	sb.border_width_right = 1
	sb.border_width_top = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 2
	sb.content_margin_bottom = 2
	return sb


func _pill_style(accent: Color, alpha: float) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = Color(accent.r, accent.g, accent.b, alpha)
	sb.border_color = Color(accent.r, accent.g, accent.b, 0.45)
	sb.border_width_left = 1
	sb.border_width_right = 1
	sb.border_width_top = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 4
	sb.corner_radius_top_right = 4
	sb.corner_radius_bottom_left = 4
	sb.corner_radius_bottom_right = 4
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 2
	sb.content_margin_bottom = 2
	return sb
