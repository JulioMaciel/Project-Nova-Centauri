@tool
extends Control

const CanvasView := preload("res://addons/polygon_2d_plus/editor/canvas_view.gd")
const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")
const GeometryOps := preload("res://addons/polygon_2d_plus/editor/tools/geometry_ops.gd")
const ShortcutSettingsUI := preload("res://addons/polygon_2d_plus/editor/shortcuts/shortcut_settings_ui.gd")
const PolyPlusArtScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_art.gd")
const ToolbarBuilder := preload("res://addons/polygon_2d_plus/editor/toolbar_builder.gd")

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

var _toolbar_root: VBoxContainer = null     # the vertical stack holding the three rows
var _toolbar_row1: HBoxContainer = null     # shared row — always visible while a node is loaded
var _toolbar_row2: HBoxContainer = null     # Blender-only row — always visible; widgets disabled when active layer is not Blender
var _toolbar_row3: HBoxContainer = null     # Polygon-only row — always visible; widgets disabled when active layer is not a Polygon layer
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
var _hover_only_vertices_button: Button = null
var _preview_buttons: Dictionary = {}  # preview_mode (int) → Button
var _ribbon_picker: ColorPickerButton = null
var _action_buttons: Array[Button] = []  # one-shot geometry ops (visible when a node is loaded)
# Row-2 visibility partitions. Each holds Buttons + non-button widgets (separators,
# spinboxes) so the entire mode-specific group can be hidden in one pass.
var _row_tri_only: Array[Control] = []
var _row_poly_only: Array[Control] = []
var _action_extra_widgets: Array[Control] = []  # row-1 widgets that only make sense with a loaded node
var _mirror_mode_button: Button = null
var _test_seamless_button: Button = null
var _blender_layer_button: Button = null
var _new_polygon_button: Button = null
var _edge_insert_button: Button = null
var _settings_button: Button = null
var _debug_button: Button = null
var _shortcuts_window: Window = null
var _magnet_button: Button = null
var _absolute_snap_button: Button = null
var _recent_colors_menu: MenuButton = null
var _new_button: Button = null

# Re-entrancy guard for the auto-save hook: ResourceSaver.save doesn't
# normally re-emit `changed`, but if some path ever did we don't want a
# save→changed→save loop.
var _autosave_in_progress: bool = false
const AUTOSAVE_DIR := "res://art/polyplus"
const AUTOSAVE_DEFAULT_BASENAME := "untitled_polyplus_art"


func _init() -> void:
	name = "PolyPlusMainScreen"
	size_flags_horizontal = Control.SIZE_EXPAND_FILL
	size_flags_vertical = Control.SIZE_EXPAND_FILL


func _ready() -> void:
	var root := VBoxContainer.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	add_child(root)

	# Three-row ribbon. All rows are always visible; the per-layer rows
	# (Blender, Polygon) get their interactive widgets disabled when the
	# active layer doesn't match — see _refresh_layer_row_enabled.
	_toolbar_root = VBoxContainer.new()
	_toolbar_root.add_theme_constant_override("separation", 2)
	root.add_child(_toolbar_root)

	_toolbar_row1 = HBoxContainer.new()
	_toolbar_row1.add_theme_constant_override("separation", 4)
	_toolbar_root.add_child(_toolbar_row1)

	_toolbar_row2 = HBoxContainer.new()
	_toolbar_row2.add_theme_constant_override("separation", 4)
	_toolbar_root.add_child(_toolbar_row2)

	_toolbar_row3 = HBoxContainer.new()
	_toolbar_row3.add_theme_constant_override("separation", 4)
	_toolbar_root.add_child(_toolbar_row3)

	_build_toolbar()

	_canvas = CanvasView.new()
	_canvas.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_canvas.host_action_requested.connect(_on_canvas_host_action_requested)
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
	var builder := ToolbarBuilder.new()
	builder.build(_toolbar_row1, _toolbar_row2, _toolbar_row3, self)
	_new_button = builder.new_button
	_mode_buttons = builder.mode_buttons
	_mode_button_group = builder.mode_button_group
	_inner_edges_button = builder.inner_edges_button
	_hover_only_vertices_button = builder.hover_only_vertices_button
	_preview_buttons = builder.preview_buttons
	_ribbon_picker = builder.ribbon_picker
	_action_buttons = builder.action_buttons
	_row_tri_only = builder.row_tri_only
	_row_poly_only = builder.row_poly_only
	_action_extra_widgets = builder.action_extra_widgets
	_mirror_mode_button = builder.mirror_mode_button
	_test_seamless_button = builder.test_seamless_button
	_blender_layer_button = builder.blender_layer_button
	_new_polygon_button = builder.new_polygon_button
	_edge_insert_button = builder.edge_insert_button
	_settings_button = builder.settings_button
	_debug_button = builder.debug_button
	_magnet_button = builder.magnet_button
	_absolute_snap_button = builder.absolute_snap_button
	_recent_colors_menu = builder.recent_colors_menu
	_snap_spinbox = builder.snap_spinbox
	_frame_size_combo = builder.frame_size_combo
	_node_label = builder.node_label
	_active_layer_label = builder.active_layer_label
	_refresh_layer_row_enabled()


# Toggles the `disabled` flag on the Blender-only / Polygon-only widgets
# so the row stays visible but greys out when the active layer doesn't
# match. Non-button widgets (separators) are silently skipped.
func _refresh_layer_row_enabled() -> void:
	var on_blender: bool = true
	if _session != null:
		on_blender = _session.active_layer_index == EditSession.ACTIVE_LAYER_BLENDER
	for c in _row_tri_only:
		if c is BaseButton:
			(c as BaseButton).disabled = not on_blender
	for c in _row_poly_only:
		if c is BaseButton:
			(c as BaseButton).disabled = on_blender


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
	_on_session_test_seamless_changed(_session.test_seamless_enabled)
	_on_session_debug_recording_changed(_session.is_debug_recording())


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
		&"test_seamless":
			_on_session_test_seamless_changed(_session.test_seamless_enabled)
		&"debug_recording":
			_on_session_debug_recording_changed(_session.is_debug_recording())
		&"polygon_mutated":
			_on_polygon_mutated()


func _on_polygon_mutated() -> void:
	_on_target_changed()
	_autosave_current()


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
	# All preview buttons live in always-visible rows; gate them on has_target.
	# Triangle-placement preview buttons additionally get disabled by
	# `_refresh_layer_row_enabled` when the active layer isn't Blender.
	for k in _preview_buttons.keys():
		var btn: Button = _preview_buttons[k]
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
	_on_session_active_layer_changed()


func _target_display_name() -> String:
	if _session == null or _session.edited_resource == null:
		return "(none)"
	var rp: String = _session.edited_resource.resource_path
	return rp.get_file() if rp != "" else "(unsaved PolyPlusArt)"


func _on_session_active_layer_changed() -> void:
	# Refresh per-layer row enabled state + the active-layer label whenever
	# the layer changes or the node changes. Composes with the global
	# "no node loaded" hide pass that `_on_node_changed` ran first.
	_refresh_layer_row_enabled()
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


func _on_hover_only_vertices_toggled(pressed: bool) -> void:
	if _canvas != null:
		_canvas.set_hover_only_vertices(pressed)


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


func _on_test_seamless_toggled(pressed: bool) -> void:
	if _session != null:
		_session.set_test_seamless_enabled(pressed)


func _on_session_test_seamless_changed(enabled: bool) -> void:
	if _test_seamless_button != null:
		_test_seamless_button.set_pressed_no_signal(enabled)


func _on_subdivide_pressed() -> void:
	if _session != null:
		GeometryOps.subdivide_selected_edges(_session)


func _on_create_edge_pressed() -> void:
	if _session != null:
		GeometryOps.create_edge_chord_split(_session)


func _on_new_pressed() -> void:
	if _session == null:
		return
	var path: String = _pick_new_autosave_path()
	var art: Resource = PolyPlusArtScript.new()
	var err: int = ResourceSaver.save(art, path)
	if err != OK:
		push_error("[PolyPlus] new-file save failed for %s: %s" % [path, err])
		return
	# Re-load through the resource cache so future edits target the same
	# in-memory resource the FileSystem dock will surface on click.
	var saved: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if saved == null:
		push_error("[PolyPlus] new-file reload failed for %s" % path)
		return
	_session.set_resource(saved)
	# Make the editor surface the new file: rescan so FS picks it up, then
	# navigate the FileSystem dock to highlight it.
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		fs.scan()
	var dock := EditorInterface.get_file_system_dock()
	if dock != null:
		dock.navigate_to_path(path)


# Builds res://art/polyplus/untitled_polyplus_art[_N].tres, creating the
# directory if needed and bumping the suffix until a free filename is found.
func _pick_new_autosave_path() -> String:
	if not DirAccess.dir_exists_absolute(AUTOSAVE_DIR):
		DirAccess.make_dir_recursive_absolute(AUTOSAVE_DIR)
	var base := "%s/%s" % [AUTOSAVE_DIR, AUTOSAVE_DEFAULT_BASENAME]
	var candidate := "%s.tres" % base
	var i := 2
	while FileAccess.file_exists(candidate):
		candidate = "%s_%d.tres" % [base, i]
		i += 1
	return candidate


func _autosave_current() -> void:
	if _autosave_in_progress:
		return
	if _session == null or not _session.has_target():
		return
	var art: Resource = _session.edited_resource
	if art.resource_path == "":
		return
	_autosave_in_progress = true
	var err: int = ResourceSaver.save(art, art.resource_path)
	_autosave_in_progress = false
	if err != OK:
		push_error("[PolyPlus] auto-save failed for %s: %s" % [art.resource_path, err])
		return
	# Tell the editor the file on disk is now current. Without this Godot's
	# EditorUndoRedoManager keeps the resource flagged as "modified" (because
	# our undo commits incremented its history version) and the close-time
	# "Save modified resources?" dialog appears even though disk is in sync.
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		fs.update_file(art.resource_path)


func _on_canvas_host_action_requested(action: String) -> void:
	match action:
		"file_new":
			_on_new_pressed()
		"open_shortcuts":
			_on_settings_pressed()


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


func _on_debug_toggled(pressed: bool) -> void:
	if _session == null:
		return
	var actual: bool = _session.set_debug_recording_enabled(pressed)
	# start() can refuse (no target, file open failure). Re-sync the button
	# to the recorder's real state instead of trusting the toggle event.
	if actual != pressed and _debug_button != null:
		_debug_button.set_pressed_no_signal(actual)


func _on_session_debug_recording_changed(enabled: bool) -> void:
	if _debug_button != null and _debug_button.button_pressed != enabled:
		_debug_button.set_pressed_no_signal(enabled)


static func _scene_relative_path(node: Node) -> String:
	var owner_node := node.owner
	if owner_node == null:
		return node.name
	if owner_node == node:
		return owner_node.name
	return "%s/%s" % [owner_node.name, owner_node.get_path_to(node)]
