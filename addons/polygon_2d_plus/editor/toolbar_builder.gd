@tool
extends RefCounted

# Constructs the two-row editor ribbon for PolyPlusMainScreen and exposes the
# created widgets as public fields. Signal connections are wired to `host`
# (the main_screen instance) by method name; main_screen reads widget refs
# back after calling build().
#
# Row 1 — always visible / always enabled: file ops, mode buttons, layer
#          switchers, paint colour, inner-edges toggle, mirror, test seamless,
#          snap, settings.
# Row 2 — Blender-layer tools. Always visible; widgets disabled when the
#          active layer isn't Blender (see _refresh_layer_row_enabled).
# Row 3 — Polygon-layer tools. Always visible; widgets disabled when no
#          Polygon layer is active.

const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2

const PREVIEW_NONE := 0
const PREVIEW_TRI := 1
const PREVIEW_TRI_E := 2
const PREVIEW_CUT := 3
const PREVIEW_PAINT := 4
const PREVIEW_PAINT_AVG := 5

const FRAME_SIZES: Array[int] = [64, 128, 256]
const DEFAULT_FRAME_SIZE := 128

# ---- Public output fields (read by main_screen after build()) -----------

var new_button: Button = null
var mode_buttons: Dictionary = {}
var mode_button_group: ButtonGroup = null
var inner_edges_button: Button = null
var hover_only_vertices_button: Button = null
var preview_buttons: Dictionary = {}
var ribbon_picker: ColorPickerButton = null
var action_buttons: Array[Button] = []
var row_tri_only: Array[Control] = []
var row_poly_only: Array[Control] = []
var action_extra_widgets: Array[Control] = []
var mirror_mode_button: Button = null
var test_seamless_button: Button = null
var blender_layer_button: Button = null
var new_polygon_button: Button = null
var edge_insert_button: Button = null
var settings_button: Button = null
var debug_button: Button = null
var magnet_button: Button = null
var absolute_snap_button: Button = null
var recent_colors_menu: MenuButton = null
var snap_spinbox: SpinBox = null
var frame_size_combo: OptionButton = null
var node_label: Label = null
var active_layer_label: Label = null

# ---- Internal build state -----------------------------------------------

var _toolbar: HBoxContainer = null
var _host: Object = null


# ---- Entry point --------------------------------------------------------

func build(row1: HBoxContainer, row2: HBoxContainer, row3: HBoxContainer, host: Object) -> void:
	_host = host
	_toolbar = row1
	_build_row1_shared()
	_toolbar = row2
	_build_row2_blender_only()
	_toolbar = row3
	_build_row3_polygon_only()


# ---- Row 1: shared (mode-agnostic) ----------------------------------------

func _build_row1_shared() -> void:
	var theme := EditorInterface.get_editor_theme()

	new_button = Button.new()
	new_button.flat = true
	new_button.tooltip_text = "New PolyPlusArt: auto-create a blank `.tres` under res://art/polyplus/ and load it. The file is auto-saved on every edit."
	if theme and theme.has_icon("New", "EditorIcons"):
		new_button.icon = theme.get_icon("New", "EditorIcons")
	else:
		new_button.text = "New"
	new_button.pressed.connect(Callable(_host, "_on_new_pressed"))
	_toolbar.add_child(new_button)

	_toolbar.add_child(VSeparator.new())

	mode_button_group = ButtonGroup.new()

	mode_buttons[MODE_VERTEX] = _add_mode_button(
		MODE_VERTEX, "EditorPosition", "V", "Vertex mode: select and edit individual vertices (1)"
	)
	mode_buttons[MODE_EDGE] = _add_mode_button(
		MODE_EDGE, "CurveEdit", "E", "Edge mode: select and edit edges (2)"
	)
	mode_buttons[MODE_FACE] = _add_mode_button(
		MODE_FACE, "Polygon2D", "F", "Face mode: select and edit triangles (3)"
	)
	mode_buttons[MODE_VERTEX].button_pressed = true

	hover_only_vertices_button = Button.new()
	hover_only_vertices_button.flat = true
	hover_only_vertices_button.toggle_mode = true
	hover_only_vertices_button.tooltip_text = "Hover-only vertices: when on, vertex dots are hidden until the cursor hovers near one (selected dots stay visible). When off, every vertex dot renders in vertex mode."
	if theme and theme.has_icon("GuiVisibilityHidden", "EditorIcons"):
		hover_only_vertices_button.icon = theme.get_icon("GuiVisibilityHidden", "EditorIcons")
	else:
		hover_only_vertices_button.text = "Hover"
	hover_only_vertices_button.toggled.connect(Callable(_host, "_on_hover_only_vertices_toggled"))
	_toolbar.add_child(hover_only_vertices_button)

	_toolbar.add_child(VSeparator.new())

	blender_layer_button = Button.new()
	blender_layer_button.flat = true
	blender_layer_button.tooltip_text = "Blender layer: switch the editor to the singleton Blender layer (the union of every free-drawn triangle on this node)."
	if theme and theme.has_icon("Polygon2D", "EditorIcons"):
		blender_layer_button.icon = theme.get_icon("Polygon2D", "EditorIcons")
	else:
		blender_layer_button.text = "Blender"
	blender_layer_button.pressed.connect(Callable(_host, "_on_blender_layer_pressed"))
	_toolbar.add_child(blender_layer_button)
	action_extra_widgets.append(blender_layer_button)

	new_polygon_button = Button.new()
	new_polygon_button.flat = true
	new_polygon_button.tooltip_text = "New Polygon: append a new Polygon layer (auto-triangulated, starter triangle at frame center) and switch the editor to it."
	if theme and theme.has_icon("CurveEdit", "EditorIcons"):
		new_polygon_button.icon = theme.get_icon("CurveEdit", "EditorIcons")
	else:
		new_polygon_button.text = "New Polygon"
	new_polygon_button.pressed.connect(Callable(_host, "_on_new_polygon_pressed"))
	_toolbar.add_child(new_polygon_button)
	action_extra_widgets.append(new_polygon_button)

	_toolbar.add_child(VSeparator.new())

	ribbon_picker = ColorPickerButton.new()
	ribbon_picker.custom_minimum_size = Vector2(40, 0)
	ribbon_picker.tooltip_text = "Ribbon paint color: used by the Paint and Paint Avg tools"
	ribbon_picker.color = Color(1.0, 1.0, 1.0, 1.0)
	ribbon_picker.color_changed.connect(Callable(_host, "_on_ribbon_color_changed"))
	_toolbar.add_child(ribbon_picker)

	recent_colors_menu = MenuButton.new()
	recent_colors_menu.tooltip_text = "Recent paint colours (most recent first). Click to reuse one."
	if theme and theme.has_icon("ColorPick", "EditorIcons"):
		recent_colors_menu.icon = theme.get_icon("ColorPick", "EditorIcons")
	else:
		recent_colors_menu.text = "Recent"
	recent_colors_menu.get_popup().id_pressed.connect(Callable(_host, "_on_swatch_pressed"))
	_toolbar.add_child(recent_colors_menu)

	preview_buttons[PREVIEW_PAINT] = _add_preview_button(
		PREVIEW_PAINT, "Paint", "Paint",
		"Paint Cursor: LMB paints the hovered vertex/edge/face (or current selection) with the ribbon color (P).")
	preview_buttons[PREVIEW_PAINT_AVG] = _add_preview_button(
		PREVIEW_PAINT_AVG, "Blend", "Avg",
		"Paint Average: LMB paints the hovered element with the average color of its neighbours.")
	preview_buttons[EditSession.PREVIEW_SUBDIVIDE] = _add_preview_button(
		EditSession.PREVIEW_SUBDIVIDE, "CurveEdit", "SubE",
		"Subdivide Cursor: LMB inserts a midpoint vertex on the hovered edge (auto-switches to edge mode).")

	_toolbar.add_child(VSeparator.new())

	_add_action_button("Lock", "Lock", "Toggle Lock on the selected vertices (vertex mode). Locked vertices stay put during drag / nudge / delete.",
		Callable(_host, "_on_lock_toggle_pressed"))
	_add_action_button("ToolConnect", "Merge", "Merge Vertices: collapse 2+ selected vertices into a single shared vertex (vertex mode)",
		Callable(_host, "_on_merge_pressed"))
	_add_action_button("ToolConnect", "Edge", "Create Edge: split the active Polygon layer's outline along the chord between the 2 selected vertices, producing two outlines (vertex mode, Polygon layer, non-adjacent verts).",
		Callable(_host, "_on_create_edge_pressed"))
	_add_action_button("CurveEdit", "Subdivide", "Subdivide: insert a midpoint vertex on each selected edge (edge mode). Triangle Bag nodes also split the affected triangles.",
		Callable(_host, "_on_subdivide_pressed"))

	mirror_mode_button = Button.new()
	mirror_mode_button.flat = true
	mirror_mode_button.toggle_mode = true
	mirror_mode_button.tooltip_text = "Mirror Mode: persist mirror metadata on the node (axis defaults to half the frame size)"
	if theme and theme.has_icon("MirrorX", "EditorIcons"):
		mirror_mode_button.icon = theme.get_icon("MirrorX", "EditorIcons")
	else:
		mirror_mode_button.text = "Mirror"
	mirror_mode_button.toggled.connect(Callable(_host, "_on_mirror_mode_toggled"))
	_toolbar.add_child(mirror_mode_button)

	# Inner-edges toggle is a global visualisation control (acts on every layer's
	# triangulation diagonals across the whole canvas), so it lives on the shared
	# row regardless of which layer is active.
	inner_edges_button = Button.new()
	inner_edges_button.flat = true
	inner_edges_button.toggle_mode = true
	inner_edges_button.tooltip_text = "Show layer edges: when on, every edge from every layer (Blender triangle sides + Polygon outlines + triangulation diagonals) is drawn in every mode. When off, only currently-selected / hovered edges remain visible — Alt+2"
	if theme and theme.has_icon("EditInternal", "EditorIcons"):
		inner_edges_button.icon = theme.get_icon("EditInternal", "EditorIcons")
	else:
		inner_edges_button.text = "Edges"
	inner_edges_button.toggled.connect(Callable(_host, "_on_inner_edges_toggled"))
	_toolbar.add_child(inner_edges_button)

	# Test Seamless is a render-only toggle (the canvas draws ghost copies of
	# the polygon fill in the 8 surrounding tiles while it's on), so it lives
	# on the shared row beside the other global visualisation controls.
	test_seamless_button = Button.new()
	test_seamless_button.flat = true
	test_seamless_button.toggle_mode = true
	test_seamless_button.tooltip_text = "Test Seamless: while on, render ghost copies of the composited art in the 8 surrounding tiles to preview tileability. Updates live as you edit; no data mutation."
	if theme and theme.has_icon("PackedScene", "EditorIcons"):
		test_seamless_button.icon = theme.get_icon("PackedScene", "EditorIcons")
	else:
		test_seamless_button.text = "Seamless"
	test_seamless_button.toggled.connect(Callable(_host, "_on_test_seamless_toggled"))
	_toolbar.add_child(test_seamless_button)
	action_extra_widgets.append(test_seamless_button)

	_toolbar.add_child(VSeparator.new())

	node_label = Label.new()
	node_label.text = "(none)"
	_toolbar.add_child(node_label)

	active_layer_label = Label.new()
	active_layer_label.text = ""
	active_layer_label.add_theme_color_override("font_color", Color(0.65, 0.85, 1.0, 1.0))
	_toolbar.add_child(active_layer_label)

	_toolbar.add_child(VSeparator.new())

	var frame_label := Label.new()
	frame_label.text = "Frame:"
	_toolbar.add_child(frame_label)

	frame_size_combo = OptionButton.new()
	for s in FRAME_SIZES:
		frame_size_combo.add_item(str(s))
	frame_size_combo.select(FRAME_SIZES.find(DEFAULT_FRAME_SIZE))
	frame_size_combo.item_selected.connect(Callable(_host, "_on_frame_size_selected"))
	_toolbar.add_child(frame_size_combo)

	_toolbar.add_child(VSeparator.new())

	var snap_label := Label.new()
	snap_label.text = "Snap:"
	_toolbar.add_child(snap_label)

	snap_spinbox = SpinBox.new()
	snap_spinbox.min_value = 1
	snap_spinbox.max_value = 256
	snap_spinbox.step = 1
	snap_spinbox.value = 1
	snap_spinbox.custom_minimum_size = Vector2(56, 0)
	snap_spinbox.tooltip_text = "Grid step in world units. Drives both snap and the visible grid. Home/End cycle through 1, 2, 4, 8, 16."
	snap_spinbox.value_changed.connect(Callable(_host, "_on_snap_spinbox_changed"))
	_toolbar.add_child(snap_spinbox)

	magnet_button = Button.new()
	magnet_button.flat = true
	magnet_button.toggle_mode = true
	magnet_button.tooltip_text = "Magnet: while dragging, snap the cursor to nearby existing vertices (overrides grid snap when within range)"
	if theme and theme.has_icon("Snap", "EditorIcons"):
		magnet_button.icon = theme.get_icon("Snap", "EditorIcons")
	else:
		magnet_button.text = "Magnet"
	magnet_button.toggled.connect(Callable(_host, "_on_magnet_toggled"))
	_toolbar.add_child(magnet_button)

	absolute_snap_button = Button.new()
	absolute_snap_button.flat = true
	absolute_snap_button.toggle_mode = true
	absolute_snap_button.tooltip_text = "Absolute Snap: drag/nudge force every moved vertex onto an absolute grid position (multiple of Snap). When off, only the cursor delta snaps to a multiple, so a vertex at (1,1) moved by 4 lands at (5,5); when on, it lands at (4,4)."
	if theme and theme.has_icon("SnapGrid", "EditorIcons"):
		absolute_snap_button.icon = theme.get_icon("SnapGrid", "EditorIcons")
	elif theme and theme.has_icon("Grid", "EditorIcons"):
		absolute_snap_button.icon = theme.get_icon("Grid", "EditorIcons")
	else:
		absolute_snap_button.text = "Abs"
	absolute_snap_button.toggled.connect(Callable(_host, "_on_absolute_snap_toggled"))
	_toolbar.add_child(absolute_snap_button)

	_toolbar.add_child(VSeparator.new())

	settings_button = Button.new()
	settings_button.flat = true
	settings_button.tooltip_text = "Edit keyboard shortcuts"
	if theme and theme.has_icon("Tools", "EditorIcons"):
		settings_button.icon = theme.get_icon("Tools", "EditorIcons")
	else:
		settings_button.text = "Shortcuts"
	settings_button.pressed.connect(Callable(_host, "_on_settings_pressed"))
	_toolbar.add_child(settings_button)

	debug_button = Button.new()
	debug_button.flat = true
	debug_button.toggle_mode = true
	debug_button.tooltip_text = "Debug Mode: while on, append a JSONL snapshot of the PolyPlusArt to user://polygon_2d_plus_debug/ after every committed action (including undo/redo). Use to reproduce a bug, then hand the file to the AI agent. Auto-disables on art swap."
	if theme and theme.has_icon("Debug", "EditorIcons"):
		debug_button.icon = theme.get_icon("Debug", "EditorIcons")
	else:
		debug_button.text = "Debug"
	debug_button.toggled.connect(Callable(_host, "_on_debug_toggled"))
	_toolbar.add_child(debug_button)
	action_extra_widgets.append(debug_button)


# ---- Row 2 (Blender subset) — always visible; disabled when active layer is not Blender ----

func _build_row2_blender_only() -> void:
	preview_buttons[PREVIEW_TRI] = _add_preview_button_tri(
		PREVIEW_TRI, "AutoTriangle", "Tri",
		"New Triangle: place an equilateral triangle at the cursor (T). Wheel resizes.")
	preview_buttons[PREVIEW_TRI_E] = _add_preview_button_tri(
		PREVIEW_TRI_E, "EditorHandleAdd", "Stitch",
		"Stitch Triangle: drop a new vertex and stitch a triangle to the nearest edge (Y).")
	preview_buttons[PREVIEW_CUT] = _add_preview_button_tri(
		PREVIEW_CUT, "ActionCut", "Cut",
		"Cut Triangle: split the hovered triangle from its apex through a point on the closest edge (X). Wheel slides the cut point.")

	_tag_tri_only(_add_separator_to_toolbar())

	_tag_tri_only(_add_action_button_tri("Clear", "Compact", "Compact Vertices: drop orphan vertices not referenced by any triangle (Blender layer only)",
		Callable(_host, "_on_compact_pressed")))
	_tag_tri_only(_add_action_button_tri("ToolTriangle", "Tri Cut", "Triangle Cut: duplicate verts so each triangle becomes independent (Blender layer only)",
		Callable(_host, "_on_triangle_cut_pressed")))
	_tag_tri_only(_add_action_button_tri("EditAddRemove", "Split", "Split Vertices: duplicate shared selected vertices so each referencing triangle gets its own copy (vertex mode, Blender layer)",
		Callable(_host, "_on_split_pressed")))
	_tag_tri_only(_add_action_button_tri("OneWayTile", "Fill V", "Fill Triangle from 3 Verts: 3 selected vertices → new triangle face (vertex mode, Blender layer)",
		Callable(_host, "_on_fill_v_pressed")))
	_tag_tri_only(_add_action_button_tri("Bucket", "Fill E", "Fill Triangle from Edges: 3 selected connected edges → new triangle face (edge mode, Blender layer)",
		Callable(_host, "_on_fill_e_pressed")))


# ---- Row 3 (Polygon subset) — always visible; disabled when active layer is not Polygon ----

func _build_row3_polygon_only() -> void:
	var theme := EditorInterface.get_editor_theme()
	edge_insert_button = Button.new()
	edge_insert_button.flat = true
	edge_insert_button.toggle_mode = true
	edge_insert_button.tooltip_text = "Insert on Edge: while on, hovering an edge of the active Polygon layer previews a new vertex at the closest point on the edge; LMB inserts. Right-click on a vertex removes it (active Polygon layer only)."
	if theme and theme.has_icon("EditorHandleAdd", "EditorIcons"):
		edge_insert_button.icon = theme.get_icon("EditorHandleAdd", "EditorIcons")
	else:
		edge_insert_button.text = "Insert"
	edge_insert_button.toggled.connect(Callable(_host, "_on_edge_insert_toggled"))
	_toolbar.add_child(edge_insert_button)
	_tag_poly_only(edge_insert_button)


# ---- Factory helpers ----------------------------------------------------

func _add_separator_to_toolbar() -> VSeparator:
	var sep := VSeparator.new()
	_toolbar.add_child(sep)
	return sep


func _tag_tri_only(c: Control) -> Control:
	row_tri_only.append(c)
	return c


func _tag_poly_only(c: Control) -> Control:
	row_poly_only.append(c)
	return c


func _add_mode_button(mode: int, icon_name: String, fallback_text: String, tooltip: String) -> Button:
	var btn := Button.new()
	btn.flat = true
	btn.toggle_mode = true
	btn.button_group = mode_button_group
	btn.tooltip_text = tooltip
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	else:
		btn.text = fallback_text
	btn.pressed.connect(Callable(_host, "_on_mode_button_pressed").bind(mode))
	_toolbar.add_child(btn)
	return btn


func _add_action_button(icon_name: String, fallback_text: String, tooltip: String,
		handler: Callable) -> Button:
	var btn := Button.new()
	btn.flat = true
	btn.tooltip_text = tooltip
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	else:
		btn.text = fallback_text
	btn.pressed.connect(handler)
	_toolbar.add_child(btn)
	action_buttons.append(btn)
	return btn


func _add_action_button_tri(icon_name: String, fallback_text: String, tooltip: String,
		handler: Callable) -> Button:
	return _add_action_button(icon_name, fallback_text, tooltip, handler)


func _add_preview_button(preview_mode: int, icon_name: String, fallback_text: String,
		tooltip: String) -> Button:
	var btn := Button.new()
	btn.flat = true
	btn.toggle_mode = true
	btn.tooltip_text = tooltip
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	else:
		btn.text = fallback_text
	btn.toggled.connect(Callable(_host, "_on_preview_button_toggled").bind(preview_mode))
	_toolbar.add_child(btn)
	return btn


func _add_preview_button_tri(preview_mode: int, icon_name: String, fallback_text: String,
		tooltip: String) -> Button:
	var btn := _add_preview_button(preview_mode, icon_name, fallback_text, tooltip)
	_tag_tri_only(btn)
	return btn
