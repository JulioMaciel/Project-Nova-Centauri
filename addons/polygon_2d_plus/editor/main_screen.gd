@tool
extends Control

const CanvasView := preload("res://addons/polygon_2d_plus/editor/canvas_view.gd")
const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")
const GeometryOps := preload("res://addons/polygon_2d_plus/editor/tools/geometry_ops.gd")
const ShortcutSettingsUI := preload("res://addons/polygon_2d_plus/editor/shortcuts/shortcut_settings_ui.gd")
const PolyPlusArtScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_art.gd")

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

var _session: RefCounted = null

var _toolbar_root: VBoxContainer = null     # the vertical stack holding the two rows
var _toolbar_row1: HBoxContainer = null     # shared row — always visible while a node is loaded
var _toolbar_row2: HBoxContainer = null     # mode-specific row — Blender or Polygon subset visible at a time
var _toolbar: HBoxContainer = null          # pointer to whichever row builder helpers attach to (rebound during _build_toolbar)
var _status_label: Label = null
var _canvas: Control = null
var _node_label: Label = null
var _active_layer_label: Label = null
var _frame_size_combo: OptionButton = null
var _snap_spinbox: SpinBox = null
var _suppress_snap_signal: bool = false

var _mode_buttons: Dictionary = {}  # mode (int) → Button
var _mode_button_group: ButtonGroup = null
var _inner_edges_button: Button = null
var _preview_buttons: Dictionary = {}  # preview_mode (int) → Button
var _ribbon_picker: ColorPickerButton = null
var _action_buttons: Array[Button] = []  # one-shot geometry ops (visible when a node is loaded)
# Row-2 visibility partitions. Each holds Buttons + non-button widgets (separators,
# spinboxes) so the entire mode-specific group can be hidden in one pass.
var _row_tri_only: Array[Control] = []
var _row_poly_only: Array[Control] = []
var _action_extra_widgets: Array[Control] = []  # row-1 widgets that only make sense with a loaded node
var _mirror_mode_button: Button = null
var _blender_layer_button: Button = null
var _new_polygon_button: Button = null
var _edge_insert_button: Button = null
var _settings_button: Button = null
var _shortcuts_window: Window = null
var _magnet_button: Button = null
var _absolute_snap_button: Button = null
var _recent_colors_menu: MenuButton = null
var _new_button: Button = null
var _save_button: Button = null
var _save_as_button: Button = null
var _save_as_dialog: EditorFileDialog = null


func _init() -> void:
	name = "PolyPlusMainScreen"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL


func _ready() -> void:
	var root := VBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(root)

	# Two-row ribbon. Row 1 is always visible; row 2 swaps its content based
	# on the active layer kind (Blender layer ↔ Polygon layer) via HINT_ACTIVE_LAYER.
	_toolbar_root = VBoxContainer.new()
	_toolbar_root.add_theme_constant_override("separation", 2)
	root.add_child(_toolbar_root)

	_toolbar_row1 = HBoxContainer.new()
	_toolbar_row1.add_theme_constant_override("separation", 4)
	_toolbar_root.add_child(_toolbar_row1)

	_toolbar_row2 = HBoxContainer.new()
	_toolbar_row2.add_theme_constant_override("separation", 4)
	_toolbar_root.add_child(_toolbar_row2)

	_build_toolbar()

	_canvas = CanvasView.new()
	_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(_canvas)

	var status_bar := HBoxContainer.new()
	status_bar.add_theme_constant_override("separation", 8)
	root.add_child(status_bar)

	_status_label = Label.new()
	_status_label.text = "No node loaded. Select a Polygon2D node."
	status_bar.add_child(_status_label)

	if _session != null:
		_canvas.bind(_session)
		_wire_session()


func _build_toolbar() -> void:
	# Row 1: shared buttons — always visible whenever a node is loaded.
	_toolbar = _toolbar_row1
	_build_toolbar_shared()
	# Row 2: mode-specific. Both Blender and Polygon subsets are built into the same
	# row; visibility flips on HINT_ACTIVE_LAYER via `_refresh_row2_visibility`.
	_toolbar = _toolbar_row2
	_build_toolbar_tri_only()
	_build_toolbar_poly_only()
	_refresh_row2_visibility()


# ---- Row 1: shared (mode-agnostic) ----

func _build_toolbar_shared() -> void:
	# File group: New / Save / Save As. New creates an in-memory PolyPlusArt
	# (no `.tres` yet — Save As writes it out); Save overwrites an existing
	# `resource_path`; Save As prompts for one regardless.
	var theme_file := EditorInterface.get_editor_theme()
	_new_button = Button.new()
	_new_button.tooltip_text = "New PolyPlusArt: create a blank art resource and load it. Use Save As to write it to disk."
	if theme_file and theme_file.has_icon("New", "EditorIcons"):
		_new_button.icon = theme_file.get_icon("New", "EditorIcons")
	else:
		_new_button.text = "New"
	_new_button.pressed.connect(_on_new_pressed)
	_toolbar.add_child(_new_button)

	_save_button = Button.new()
	_save_button.tooltip_text = "Save: overwrite the current `.tres` on disk. Disabled until the resource has been Save-As'd at least once."
	if theme_file and theme_file.has_icon("Save", "EditorIcons"):
		_save_button.icon = theme_file.get_icon("Save", "EditorIcons")
	else:
		_save_button.text = "Save"
	_save_button.pressed.connect(_on_save_pressed)
	_toolbar.add_child(_save_button)
	_action_extra_widgets.append(_save_button)

	_save_as_button = Button.new()
	_save_as_button.tooltip_text = "Save As: write the current PolyPlusArt to a `.tres` file."
	if theme_file and theme_file.has_icon("SaveAs", "EditorIcons"):
		_save_as_button.icon = theme_file.get_icon("SaveAs", "EditorIcons")
	else:
		_save_as_button.text = "Save As"
	_save_as_button.pressed.connect(_on_save_as_pressed)
	_toolbar.add_child(_save_as_button)
	_action_extra_widgets.append(_save_as_button)

	_toolbar.add_child(VSeparator.new())

	_mode_button_group = ButtonGroup.new()

	_mode_buttons[MODE_VERTEX] = _add_mode_button(
		MODE_VERTEX, "EditorPosition", "V", "Vertex mode: select and edit individual vertices (1)"
	)
	_mode_buttons[MODE_EDGE] = _add_mode_button(
		MODE_EDGE, "CurveEdit", "E", "Edge mode: select and edit edges (2)"
	)
	_mode_buttons[MODE_FACE] = _add_mode_button(
		MODE_FACE, "Polygon2D", "F", "Face mode: select and edit triangles (3)"
	)
	_mode_buttons[MODE_VERTEX].button_pressed = true

	_toolbar.add_child(VSeparator.new())

	# Active-layer switchers: jump to the (singleton) Blender layer, or append
	# a brand new Polygon layer and switch the editor to it. Replaces the old
	# Triangle Bag toggle.
	_blender_layer_button = Button.new()
	_blender_layer_button.tooltip_text = "Blender layer: switch the editor to the singleton Blender layer (the union of every free-drawn triangle on this node)."
	var theme_tri := EditorInterface.get_editor_theme()
	if theme_tri and theme_tri.has_icon("Polygon2D", "EditorIcons"):
		_blender_layer_button.icon = theme_tri.get_icon("Polygon2D", "EditorIcons")
	else:
		_blender_layer_button.text = "Blender"
	_blender_layer_button.pressed.connect(_on_blender_layer_pressed)
	_toolbar.add_child(_blender_layer_button)
	_action_extra_widgets.append(_blender_layer_button)

	_new_polygon_button = Button.new()
	_new_polygon_button.tooltip_text = "New Polygon: append a new Polygon layer (auto-triangulated, starter triangle at frame center) and switch the editor to it."
	var theme_addp := EditorInterface.get_editor_theme()
	if theme_addp and theme_addp.has_icon("CurveEdit", "EditorIcons"):
		_new_polygon_button.icon = theme_addp.get_icon("CurveEdit", "EditorIcons")
	else:
		_new_polygon_button.text = "New Polygon"
	_new_polygon_button.pressed.connect(_on_new_polygon_pressed)
	_toolbar.add_child(_new_polygon_button)
	_action_extra_widgets.append(_new_polygon_button)

	_toolbar.add_child(VSeparator.new())

	# Paint group.
	_ribbon_picker = ColorPickerButton.new()
	_ribbon_picker.custom_minimum_size = Vector2(40, 0)
	_ribbon_picker.tooltip_text = "Ribbon paint color: used by the Paint and Paint Avg tools"
	_ribbon_picker.color = Color(1.0, 1.0, 1.0, 1.0)
	_ribbon_picker.color_changed.connect(_on_ribbon_color_changed)
	_toolbar.add_child(_ribbon_picker)

	_build_swatch_row()

	_preview_buttons[PREVIEW_PAINT] = _add_preview_button(
		PREVIEW_PAINT, "Paint", "Paint",
		"Paint Cursor: LMB paints the hovered vertex/edge/face (or current selection) with the ribbon color (P).")
	_preview_buttons[PREVIEW_PAINT_AVG] = _add_preview_button(
		PREVIEW_PAINT_AVG, "Blend", "Avg",
		"Paint Average: LMB paints the hovered element with the average color of its neighbours.")
	_preview_buttons[EditSession.PREVIEW_SUBDIVIDE] = _add_preview_button(
		EditSession.PREVIEW_SUBDIVIDE, "CurveEdit", "SubE",
		"Subdivide Cursor: LMB inserts a midpoint vertex on the hovered edge (auto-switches to edge mode).")

	_toolbar.add_child(VSeparator.new())

	# Mode-agnostic geometry ops.
	_add_action_button("Lock", "Lock", "Toggle Lock on the selected vertices (vertex mode). Locked vertices stay put during drag / nudge / delete.",
		_on_lock_toggle_pressed)
	_add_action_button("ToolConnect", "Merge", "Merge Vertices: collapse 2+ selected vertices into a single shared vertex (vertex mode)",
		_on_merge_pressed)
	_add_action_button("ToolConnect", "Edge", "Create Edge: split the active Polygon layer's outline along the chord between the 2 selected vertices, producing two outlines (vertex mode, Polygon layer, non-adjacent verts).",
		_on_create_edge_pressed)
	_add_action_button("CurveEdit", "Subdivide", "Subdivide: insert a midpoint vertex on each selected edge (edge mode). Triangle Bag nodes also split the affected triangles.",
		_on_subdivide_pressed)

	_mirror_mode_button = Button.new()
	_mirror_mode_button.toggle_mode = true
	_mirror_mode_button.tooltip_text = "Mirror Mode: persist mirror metadata on the node (axis defaults to half the frame size)"
	var theme_mm := EditorInterface.get_editor_theme()
	if theme_mm and theme_mm.has_icon("MirrorX", "EditorIcons"):
		_mirror_mode_button.icon = theme_mm.get_icon("MirrorX", "EditorIcons")
	else:
		_mirror_mode_button.text = "Mirror"
	_mirror_mode_button.toggled.connect(_on_mirror_mode_toggled)
	_toolbar.add_child(_mirror_mode_button)

	_toolbar.add_child(VSeparator.new())

	_node_label = Label.new()
	_node_label.text = "(none)"
	_toolbar.add_child(_node_label)

	_active_layer_label = Label.new()
	_active_layer_label.text = ""
	_active_layer_label.add_theme_color_override("font_color", Color(0.65, 0.85, 1.0, 1.0))
	_toolbar.add_child(_active_layer_label)

	_toolbar.add_child(VSeparator.new())

	var frame_label := Label.new()
	frame_label.text = "Frame:"
	_toolbar.add_child(frame_label)

	_frame_size_combo = OptionButton.new()
	for s in FRAME_SIZES:
		_frame_size_combo.add_item(str(s))
	_frame_size_combo.select(FRAME_SIZES.find(DEFAULT_FRAME_SIZE))
	_frame_size_combo.item_selected.connect(_on_frame_size_selected)
	_toolbar.add_child(_frame_size_combo)

	_toolbar.add_child(VSeparator.new())

	var snap_label := Label.new()
	snap_label.text = "Snap:"
	_toolbar.add_child(snap_label)

	_snap_spinbox = SpinBox.new()
	_snap_spinbox.min_value = 1
	_snap_spinbox.max_value = 256
	_snap_spinbox.step = 1
	_snap_spinbox.value = 1
	_snap_spinbox.custom_minimum_size = Vector2(56, 0)
	_snap_spinbox.tooltip_text = "Grid step in world units. Drives both snap and the visible grid. Home/End cycle through 1, 2, 4, 8, 16."
	_snap_spinbox.value_changed.connect(_on_snap_spinbox_changed)
	_toolbar.add_child(_snap_spinbox)

	_magnet_button = Button.new()
	_magnet_button.toggle_mode = true
	_magnet_button.tooltip_text = "Magnet: while dragging, snap the cursor to nearby existing vertices (overrides grid snap when within range)"
	var theme_mag := EditorInterface.get_editor_theme()
	if theme_mag and theme_mag.has_icon("Snap", "EditorIcons"):
		_magnet_button.icon = theme_mag.get_icon("Snap", "EditorIcons")
	else:
		_magnet_button.text = "Magnet"
	_magnet_button.toggled.connect(_on_magnet_toggled)
	_toolbar.add_child(_magnet_button)

	_absolute_snap_button = Button.new()
	_absolute_snap_button.toggle_mode = true
	_absolute_snap_button.tooltip_text = "Absolute Snap: drag/nudge force every moved vertex onto an absolute grid position (multiple of Snap). When off, only the cursor delta snaps to a multiple, so a vertex at (1,1) moved by 4 lands at (5,5); when on, it lands at (4,4)."
	var theme_as := EditorInterface.get_editor_theme()
	if theme_as and theme_as.has_icon("SnapGrid", "EditorIcons"):
		_absolute_snap_button.icon = theme_as.get_icon("SnapGrid", "EditorIcons")
	elif theme_as and theme_as.has_icon("Grid", "EditorIcons"):
		_absolute_snap_button.icon = theme_as.get_icon("Grid", "EditorIcons")
	else:
		_absolute_snap_button.text = "Abs"
	_absolute_snap_button.toggled.connect(_on_absolute_snap_toggled)
	_toolbar.add_child(_absolute_snap_button)

	_toolbar.add_child(VSeparator.new())

	_settings_button = Button.new()
	_settings_button.tooltip_text = "Edit keyboard shortcuts"
	var theme_set := EditorInterface.get_editor_theme()
	if theme_set and theme_set.has_icon("Tools", "EditorIcons"):
		_settings_button.icon = theme_set.get_icon("Tools", "EditorIcons")
	else:
		_settings_button.text = "Shortcuts"
	_settings_button.pressed.connect(_on_settings_pressed)
	_toolbar.add_child(_settings_button)


# ---- Row 2 (Blender subset) — visible when active layer is the Blender layer ----

func _build_toolbar_tri_only() -> void:
	_preview_buttons[PREVIEW_TRI] = _add_preview_button_tri(
		PREVIEW_TRI, "AutoTriangle", "Tri",
		"New Triangle: place an equilateral triangle at the cursor (T). Wheel resizes.")
	_preview_buttons[PREVIEW_TRI_E] = _add_preview_button_tri(
		PREVIEW_TRI_E, "EditorHandleAdd", "Stitch",
		"Stitch Triangle: drop a new vertex and stitch a triangle to the nearest edge (Y).")
	_preview_buttons[PREVIEW_CUT] = _add_preview_button_tri(
		PREVIEW_CUT, "ActionCut", "Cut",
		"Cut Triangle: split the hovered triangle from its apex through a point on the closest edge (X). Wheel slides the cut point.")

	_tag_tri_only(_add_separator_to_toolbar())

	_tag_tri_only(_add_action_button_tri("Clear", "Compact", "Compact Vertices: drop orphan vertices not referenced by any triangle (Blender layer only)",
		_on_compact_pressed))
	_tag_tri_only(_add_action_button_tri("ToolTriangle", "Tri Cut", "Triangle Cut: duplicate verts so each triangle becomes independent (Blender layer only)",
		_on_triangle_cut_pressed))
	_tag_tri_only(_add_action_button_tri("EditAddRemove", "Split", "Split Vertices: duplicate shared selected vertices so each referencing triangle gets its own copy (vertex mode, Blender layer)",
		_on_split_pressed))
	_tag_tri_only(_add_action_button_tri("OneWayTile", "Fill V", "Fill Triangle from 3 Verts: 3 selected vertices → new triangle face (vertex mode, Blender layer)",
		_on_fill_v_pressed))
	_tag_tri_only(_add_action_button_tri("Bucket", "Fill E", "Fill Triangle from Edges: 3 selected connected edges → new triangle face (edge mode, Blender layer)",
		_on_fill_e_pressed))
	_tag_tri_only(_add_action_button_tri("PackedScene", "Seamless", "Test Seamless: duplicate polygon in a 3×3 grid to preview tileability (Blender layer only). Undo to revert.",
		_on_test_seamless_pressed))


# ---- Row 2 (Polygon subset) — visible when active layer is a Polygon layer ----

func _build_toolbar_poly_only() -> void:
	# Inner Edges toggle is global (acts on every Polygon layer's
	# triangulation diagonals across the whole canvas), so it stays
	# visible regardless of which layer is active. We still build it in
	# row 2 to keep the visibility/refresh plumbing consistent with the
	# other row-2 buttons, but we deliberately do NOT tag it poly-only.
	_inner_edges_button = Button.new()
	_inner_edges_button.toggle_mode = true
	_inner_edges_button.tooltip_text = "Show layer edges: when on, every edge from every layer (Blender triangle sides + Polygon outlines + triangulation diagonals) is drawn in every mode. When off, only currently-selected / hovered edges remain visible — Alt+2"
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon("EditInternal", "EditorIcons"):
		_inner_edges_button.icon = theme.get_icon("EditInternal", "EditorIcons")
	else:
		_inner_edges_button.text = "Edges"
	_inner_edges_button.toggled.connect(_on_inner_edges_toggled)
	_toolbar.add_child(_inner_edges_button)

	# Insert-on-Edge toggle — Godot Polygon2D-style "ghost vertex at the
	# closest edge point under the cursor; LMB inserts". Lives on the Poly
	# row because it only operates on the active Polygon layer's outline.
	_edge_insert_button = Button.new()
	_edge_insert_button.toggle_mode = true
	_edge_insert_button.tooltip_text = "Insert on Edge: while on, hovering an edge of the active Polygon layer previews a new vertex at the closest point on the edge; LMB inserts. Right-click on a vertex removes it (active Polygon layer only)."
	var theme_ie := EditorInterface.get_editor_theme()
	if theme_ie and theme_ie.has_icon("EditorHandleAdd", "EditorIcons"):
		_edge_insert_button.icon = theme_ie.get_icon("EditorHandleAdd", "EditorIcons")
	else:
		_edge_insert_button.text = "Insert"
	_edge_insert_button.toggled.connect(_on_edge_insert_toggled)
	_toolbar.add_child(_edge_insert_button)
	_tag_poly_only(_edge_insert_button)



# ---- Row 2 helpers ----

func _add_separator_to_toolbar() -> VSeparator:
	var sep := VSeparator.new()
	_toolbar.add_child(sep)
	return sep


func _tag_tri_only(c: Control) -> Control:
	_row_tri_only.append(c)
	return c


func _tag_poly_only(c: Control) -> Control:
	_row_poly_only.append(c)
	return c


func _add_action_button_tri(icon_name: String, fallback_text: String, tooltip: String, handler: Callable) -> Button:
	# Per-Tri-layer action — built into row 2, also tracked in _action_buttons
	# so the "no node loaded" pass hides it together with the rest.
	var btn := _add_action_button(icon_name, fallback_text, tooltip, handler)
	return btn


func _add_preview_button_tri(preview_mode: int, icon_name: String, fallback_text: String, tooltip: String) -> Button:
	# Triangle-placement preview — only meaningful when active layer is Tri.
	var btn := _add_preview_button(preview_mode, icon_name, fallback_text, tooltip)
	_tag_tri_only(btn)
	return btn


func _refresh_row2_visibility() -> void:
	var on_tri: bool = true
	if _session != null:
		on_tri = _session.active_layer_index == EditSession.ACTIVE_LAYER_BLENDER
	for c in _row_tri_only:
		c.visible = on_tri
	for c in _row_poly_only:
		c.visible = not on_tri


func _add_mode_button(mode: int, icon_name: String, fallback_text: String, tooltip: String) -> Button:
	var btn := Button.new()
	btn.toggle_mode = true
	btn.button_group = _mode_button_group
	btn.tooltip_text = tooltip
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	else:
		btn.text = fallback_text
	btn.pressed.connect(_on_mode_button_pressed.bind(mode))
	_toolbar.add_child(btn)
	return btn


func _build_swatch_row() -> void:
	# Single MenuButton — the dropdown lists the recent paint colours as
	# items with colour-square icons. Click an item to set it as the
	# current ribbon colour.
	_recent_colors_menu = MenuButton.new()
	_recent_colors_menu.tooltip_text = "Recent paint colours (most recent first). Click to reuse one."
	var theme_rc := EditorInterface.get_editor_theme()
	if theme_rc and theme_rc.has_icon("ColorPick", "EditorIcons"):
		_recent_colors_menu.icon = theme_rc.get_icon("ColorPick", "EditorIcons")
	else:
		_recent_colors_menu.text = "Recent"
	_recent_colors_menu.get_popup().id_pressed.connect(_on_swatch_pressed)
	_toolbar.add_child(_recent_colors_menu)


func _refresh_swatches() -> void:
	if _session == null or _recent_colors_menu == null:
		return
	var popup: PopupMenu = _recent_colors_menu.get_popup()
	popup.clear()
	var colors: Array = _session.recent_colors
	for i in colors.size():
		var c: Color = colors[i]
		var img := Image.create(16, 16, false, Image.FORMAT_RGBA8)
		img.fill(c)
		popup.add_icon_item(ImageTexture.create_from_image(img), c.to_html(false), i)
	# Disable the menu entirely when there's nothing to show, so the user
	# isn't presented with an empty popup.
	_recent_colors_menu.disabled = colors.is_empty()


func _on_swatch_pressed(id: int) -> void:
	if _session == null:
		return
	var colors: Array = _session.recent_colors
	if id >= 0 and id < colors.size():
		_session.set_paint_color(colors[id])


func _add_action_button(icon_name: String, fallback_text: String, tooltip: String,
		handler: Callable) -> Button:
	# Per-row action button. Row-specific visibility is handled by the
	# `_row_tri_only` / `_row_poly_only` partitions; the `_action_buttons`
	# list only tracks the global "no node loaded" hide pass.
	var btn := Button.new()
	btn.tooltip_text = tooltip
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	else:
		btn.text = fallback_text
	btn.pressed.connect(handler)
	_toolbar.add_child(btn)
	_action_buttons.append(btn)
	return btn


func _add_preview_button(preview_mode: int, icon_name: String, fallback_text: String, tooltip: String) -> Button:
	var btn := Button.new()
	btn.toggle_mode = true
	btn.tooltip_text = tooltip
	var theme := EditorInterface.get_editor_theme()
	if theme and theme.has_icon(icon_name, "EditorIcons"):
		btn.icon = theme.get_icon(icon_name, "EditorIcons")
	else:
		btn.text = fallback_text
	btn.toggled.connect(_on_preview_button_toggled.bind(preview_mode))
	_toolbar.add_child(btn)
	return btn


func bind(session: RefCounted) -> void:
	_session = session
	if _canvas != null:
		_canvas.bind(_session)
		_wire_session()


func _wire_session() -> void:
	if _session == null:
		return
	if not _session.state_changed.is_connected(_on_session_state_changed):
		_session.state_changed.connect(_on_session_state_changed)
	# Initial sync of every UI surface from current session state.
	_on_target_changed()
	_on_snap_changed(_session.snap_step())
	_refresh_frame_size_combo(_session.frame_size)
	_on_mode_changed(_session.edit_mode)
	_on_inner_edges_changed(_session.show_inner_edges)
	_on_preview_changed(_session.preview_mode)
	_on_session_paint_color_changed(_session.paint_color)
	_on_session_mirror_changed(_session.mirror_enabled, _session.mirror_axis_x)
	_on_session_active_layer_changed()
	_on_session_vertex_magnet_changed(_session.vertex_magnet_enabled)
	_refresh_swatches()
	_on_session_edge_insert_changed(_session.poly_edge_insert_enabled)


func _on_session_state_changed(hint: StringName) -> void:
	if _session == null:
		return
	match hint:
		&"node":
			_on_target_changed()
		&"snap":
			_on_snap_changed(_session.snap_step())
		&"frame_size":
			_refresh_frame_size_combo(_session.frame_size)
		&"mode":
			_on_mode_changed(_session.edit_mode)
		&"inner_edges":
			_on_inner_edges_changed(_session.show_inner_edges)
		&"preview":
			_on_preview_changed(_session.preview_mode)
		&"paint_color":
			_on_session_paint_color_changed(_session.paint_color)
		&"mirror":
			_on_session_mirror_changed(_session.mirror_enabled, _session.mirror_axis_x)
		&"active_layer", &"triangle_bag":
			_on_session_active_layer_changed()
		&"vertex_magnet":
			_on_session_vertex_magnet_changed(_session.vertex_magnet_enabled)
		&"absolute_snap":
			_on_session_absolute_snap_changed(_session.absolute_snap_enabled)
		&"recent_colors":
			_refresh_swatches()
		&"poly_edge_insert":
			_on_session_edge_insert_changed(_session.poly_edge_insert_enabled)
		&"polygon_mutated":
			_on_polygon_mutated()


func _on_polygon_mutated() -> void:
	_on_target_changed()


# Target-agnostic refresh — called from set_resource / set_node hints,
# polygon mutation hints, and the initial wire. Replaces the legacy
# _on_node_changed(node) signal handler.
func _on_target_changed() -> void:
	var has_target: bool = _session != null and _session.has_target()
	if not has_target:
		_node_label.text = "(none)"
		_status_label.text = "No PolyPlus art loaded. Click a .tres in the FileSystem tab."
	else:
		var label: String = _target_display_name()
		_node_label.text = label
		_status_label.text = "Editing %s — %d verts, %d edges, %d faces" % [
			label, _session.vertex_count(), _session.edge_count(), _session.face_count()
		]
	# Inner-edges button only relevant for targets where outline/inner distinction exists.
	if _inner_edges_button != null and _session != null:
		_inner_edges_button.visible = has_target and _session.supports_inner_edges()
	# Paint previews always work; their host row is row 1, so just gate on
	# has_target. Triangle-placement previews are tagged into _row_tri_only
	# and handled separately by `_refresh_row2_visibility`.
	for k in _preview_buttons.keys():
		var btn: Button = _preview_buttons[k]
		var is_triangle_btn: bool = k == PREVIEW_TRI or k == PREVIEW_TRI_E or k == PREVIEW_CUT
		if not is_triangle_btn:
			btn.visible = has_target
	if _ribbon_picker != null:
		_ribbon_picker.visible = has_target
	# Row 1 action buttons always visible while a target is loaded; row 2 ones
	# are gated by the active-layer subset (refresh below).
	for ab in _action_buttons:
		ab.visible = has_target
	for w in _action_extra_widgets:
		w.visible = has_target
	if _mirror_mode_button != null:
		_mirror_mode_button.visible = has_target
	# Save is greyed-out until the resource has a `resource_path` — until
	# then the only meaningful write is Save As.
	if _save_button != null:
		var has_path: bool = has_target and _session.edited_resource.resource_path != ""
		_save_button.disabled = not has_path
	_on_session_active_layer_changed()


func _target_display_name() -> String:
	if _session == null or _session.edited_resource == null:
		return "(none)"
	var rp: String = _session.edited_resource.resource_path
	return rp.get_file() if rp != "" else "(unsaved PolyPlusArt)"


func _on_session_active_layer_changed() -> void:
	# Refresh row 2 visibility + the active-layer label whenever the layer
	# changes or the node changes. Layer-aware visibility composes with the
	# global "no node loaded" hide pass that `_on_node_changed` ran first.
	_refresh_row2_visibility()
	_refresh_active_layer_label()


func _refresh_active_layer_label() -> void:
	if _active_layer_label == null or _session == null:
		return
	if not _session.has_target():
		_active_layer_label.text = ""
		return
	if _session.active_layer_index == EditSession.ACTIVE_LAYER_BLENDER:
		_active_layer_label.text = "Blender"
	else:
		_active_layer_label.text = "Polygon #%d" % _session.active_layer_index


func _refresh_frame_size_combo(size: int) -> void:
	if _frame_size_combo == null:
		return
	var idx: int = FRAME_SIZES.find(size)
	if idx >= 0 and _frame_size_combo.selected != idx:
		_frame_size_combo.select(idx)


func _on_snap_changed(step: int) -> void:
	if _snap_spinbox != null and int(_snap_spinbox.value) != step:
		_suppress_snap_signal = true
		_snap_spinbox.value = step
		_suppress_snap_signal = false


func _on_snap_spinbox_changed(value: float) -> void:
	if _suppress_snap_signal:
		return
	if _session != null:
		_session.set_snap_value(int(value))


func _on_mode_changed(mode: int) -> void:
	if _mode_buttons.has(mode):
		var btn: Button = _mode_buttons[mode]
		if not btn.button_pressed:
			btn.button_pressed = true


func _on_inner_edges_changed(enabled: bool) -> void:
	if _inner_edges_button != null and _inner_edges_button.button_pressed != enabled:
		_inner_edges_button.set_pressed_no_signal(enabled)


func _on_preview_changed(mode: int) -> void:
	for key in _preview_buttons.keys():
		var btn: Button = _preview_buttons[key]
		btn.set_pressed_no_signal(key == mode)


func _on_frame_size_selected(idx: int) -> void:
	if _session != null:
		_session.set_frame_size(FRAME_SIZES[idx])


func _on_mode_button_pressed(mode: int) -> void:
	if _session != null:
		_session.set_edit_mode(mode)


func _on_inner_edges_toggled(pressed: bool) -> void:
	if _session != null:
		_session.set_show_inner_edges(pressed)


func _on_preview_button_toggled(pressed: bool, preview_mode: int) -> void:
	if _session == null:
		return
	if pressed:
		_session.set_preview_mode(preview_mode)
	elif _session.preview_mode == preview_mode:
		_session.set_preview_mode(PREVIEW_NONE)


func _on_ribbon_color_changed(c: Color) -> void:
	if _session != null:
		_session.set_paint_color(c)


func _on_session_paint_color_changed(c: Color) -> void:
	if _ribbon_picker != null and _ribbon_picker.color != c:
		_ribbon_picker.color = c


func _on_session_mirror_changed(enabled: bool, _axis_x: float) -> void:
	if _mirror_mode_button != null:
		_mirror_mode_button.set_pressed_no_signal(enabled)


func _on_lock_toggle_pressed() -> void:
	if _session == null or not _session.has_target():
		return
	if _session.edit_mode != MODE_VERTEX:
		return
	var indices: PackedInt32Array = _session.selected_vertices.duplicate()
	if indices.is_empty():
		return
	_session.toggle_locks(indices)


func _on_compact_pressed() -> void:
	if _session != null:
		GeometryOps.compact(_session)


func _on_fill_v_pressed() -> void:
	if _session != null:
		GeometryOps.fill_triangle_from_verts(_session)


func _on_fill_e_pressed() -> void:
	if _session != null:
		GeometryOps.fill_triangle_from_edges(_session)


func _on_merge_pressed() -> void:
	if _session != null:
		GeometryOps.merge_selected_verts(_session)


func _on_split_pressed() -> void:
	if _session != null:
		GeometryOps.split_selected_verts(_session)


func _on_triangle_cut_pressed() -> void:
	if _session != null:
		GeometryOps.triangle_cut(_session)


func _on_test_seamless_pressed() -> void:
	if _session != null:
		GeometryOps.test_seamless(_session)


func _on_subdivide_pressed() -> void:
	if _session != null:
		GeometryOps.subdivide_selected_edges(_session)


func _on_create_edge_pressed() -> void:
	if _session != null:
		GeometryOps.create_edge_chord_split(_session)


func _on_new_pressed() -> void:
	if _session == null:
		return
	var art: Resource = PolyPlusArtScript.new()
	_session.set_resource(art)


func _on_save_pressed() -> void:
	if _session == null or not _session.has_target():
		return
	var art: Resource = _session.edited_resource
	if art.resource_path == "":
		_on_save_as_pressed()
		return
	var err: int = ResourceSaver.save(art, art.resource_path)
	if err != OK:
		push_error("[PolyPlus] save failed for %s: %s" % [art.resource_path, err])


func _on_save_as_pressed() -> void:
	if _session == null or not _session.has_target():
		return
	if _save_as_dialog == null:
		_save_as_dialog = EditorFileDialog.new()
		_save_as_dialog.file_mode = EditorFileDialog.FILE_MODE_SAVE_FILE
		_save_as_dialog.access = EditorFileDialog.ACCESS_RESOURCES
		_save_as_dialog.add_filter("*.tres", "PolyPlusArt resource")
		_save_as_dialog.file_selected.connect(_on_save_as_path_picked)
		EditorInterface.get_base_control().add_child(_save_as_dialog)
	var art: Resource = _session.edited_resource
	if art.resource_path != "":
		_save_as_dialog.current_path = art.resource_path
	else:
		_save_as_dialog.current_file = "untitled.tres"
	_save_as_dialog.popup_centered_ratio(0.6)


func _on_save_as_path_picked(path: String) -> void:
	if _session == null or not _session.has_target():
		return
	var art: Resource = _session.edited_resource
	var err: int = ResourceSaver.save(art, path)
	if err != OK:
		push_error("[PolyPlus] save failed for %s: %s" % [path, err])
		return
	# Re-load so resource_path is populated and any future Save targets disk.
	var saved: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if saved != null:
		_session.set_resource(saved)


func _on_settings_pressed() -> void:
	if _session == null or _session.shortcuts == null:
		return
	if _shortcuts_window == null:
		_shortcuts_window = ShortcutSettingsUI.new()
		EditorInterface.get_base_control().add_child(_shortcuts_window)
		_shortcuts_window.bind_registry(_session.shortcuts)
	_shortcuts_window.popup_centered()


func _on_mirror_mode_toggled(pressed: bool) -> void:
	if _session == null or not _session.has_target():
		return
	_session.set_mirror_enabled(pressed)


func _on_edge_insert_toggled(pressed: bool) -> void:
	if _session != null:
		_session.set_poly_edge_insert_enabled(pressed)


func _on_session_edge_insert_changed(enabled: bool) -> void:
	if _edge_insert_button != null and _edge_insert_button.button_pressed != enabled:
		_edge_insert_button.set_pressed_no_signal(enabled)


func _on_blender_layer_pressed() -> void:
	# Jump the editor to the (always-present) Blender layer.
	if _session == null or not _session.has_target():
		return
	_session.set_active_layer(EditSession.ACTIVE_LAYER_BLENDER)


func _on_new_polygon_pressed() -> void:
	# Append a fresh Polygon layer (starter equilateral triangle at frame
	# centre) and switch the editor to it. Single undo step.
	if _session == null or not _session.has_target():
		return
	_session.add_polygon_layer()


func _on_magnet_toggled(pressed: bool) -> void:
	if _session != null:
		_session.set_vertex_magnet(pressed)


func _on_session_vertex_magnet_changed(enabled: bool) -> void:
	if _magnet_button != null and _magnet_button.button_pressed != enabled:
		_magnet_button.set_pressed_no_signal(enabled)


func _on_absolute_snap_toggled(pressed: bool) -> void:
	if _session != null:
		_session.set_absolute_snap_enabled(pressed)


func _on_session_absolute_snap_changed(enabled: bool) -> void:
	if _absolute_snap_button != null and _absolute_snap_button.button_pressed != enabled:
		_absolute_snap_button.set_pressed_no_signal(enabled)


static func _scene_relative_path(node: Node) -> String:
	var owner_node := node.owner
	if owner_node == null:
		return node.name
	if owner_node == node:
		return owner_node.name
	return "%s/%s" % [owner_node.name, owner_node.get_path_to(node)]
