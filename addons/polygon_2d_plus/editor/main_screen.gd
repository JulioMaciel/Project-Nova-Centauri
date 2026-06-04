@tool
extends Control

const CanvasView := preload("res://addons/polygon_2d_plus/editor/canvas_view.gd")
const EditSession := preload("res://addons/polygon_2d_plus/editor/edit_session.gd")
const GeometryOps := preload("res://addons/polygon_2d_plus/editor/tools/geometry_ops.gd")
const PaintTools := preload("res://addons/polygon_2d_plus/editor/tools/paint_tools.gd")
const ShortcutSettingsUI := preload("res://addons/polygon_2d_plus/editor/shortcuts/shortcut_settings_ui.gd")
const PolyPlusArtScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_art.gd")
const PolyRegion := preload("res://addons/polygon_2d_plus/nodes/poly_plus_region.gd")
const ToolbarBuilder := preload("res://addons/polygon_2d_plus/editor/toolbar_builder.gd")
const FloatingPanels := preload("res://addons/polygon_2d_plus/editor/floating_panels.gd")
const ReferencePanel := preload("res://addons/polygon_2d_plus/editor/reference_panel.gd")

const MODE_VERTEX := 0
const MODE_EDGE := 1
const MODE_FACE := 2
const MODE_LAYER := 3

# Auto-switch targets used by `_ensure_context` so toolbar buttons stay
# always-enabled and just bring the session into the right context on click.
const REQ_MODE_ANY := -1
const REQ_LAYER_ANY := 0
const REQ_LAYER_BLENDER := 1
const REQ_LAYER_POLYGON := 2

const PREVIEW_NONE := 0
const PREVIEW_TRI := 1
const PREVIEW_TRI_E := 2
const PREVIEW_CUT := 3
const PREVIEW_PAINT := 4
const PREVIEW_PAINT_AVG := 5

const STATUS_BG := Color(0.12, 0.12, 0.15, 1.0)
const STATUS_TEXT := Color(0.62, 0.62, 0.66, 1.0)
const STATUS_ACTIVE := Color(1.0, 0.84, 0.2, 1.0)

var _session: RefCounted = null

var _top_utility_bar: HBoxContainer = null
var _canvas_stack: Control = null
var _canvas: Control = null
var _status_strip: HBoxContainer = null
var _status_left_label: Label = null
var _status_hint_label: Label = null
var _status_autosave_label: Label = null

var _toolbar_builder: RefCounted = null
var _floating_panels: RefCounted = null

var _node_label: Label = null
var _active_layer_label: Label = null
var _inner_edges_button: Button = null
var _preview_buttons: Dictionary = {}
var _ribbon_picker: ColorPickerButton = null
var _mirror_mode_button: Button = null
var _test_seamless_button: Button = null
var _edge_insert_button: Button = null
var _settings_button: Button = null
var _debug_button: Button = null
var _shortcuts_window: Window = null
var _magnet_button: Button = null
var _absolute_snap_button: Button = null
var _snap_menu: MenuButton = null
var _frame_menu: MenuButton = null
var _reference_panel: RefCounted = null

var _last_autosave_msec: int = 0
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
	root.add_theme_constant_override("separation", 0)
	add_child(root)

	_top_utility_bar = HBoxContainer.new()
	_top_utility_bar.add_theme_constant_override("separation", 8)
	_top_utility_bar.custom_minimum_size = Vector2(0, 32)
	root.add_child(_top_utility_bar)
	_build_toolbar()

	_canvas_stack = Control.new()
	_canvas_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_canvas_stack.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_canvas_stack.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_child(_canvas_stack)

	_canvas = CanvasView.new()
	_canvas.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_canvas.host_action_requested.connect(_on_canvas_host_action_requested)
	_canvas_stack.add_child(_canvas)

	_build_floating_panels()
	_build_reference_panel()
	_build_status_strip(root)

	var timer := Timer.new()
	timer.wait_time = 1.0
	timer.timeout.connect(_refresh_status_strip)
	add_child(timer)
	timer.start()

	if _session != null:
		_canvas.bind(_session)
		_floating_panels.bind(_session)
		_wire_session()


func _build_toolbar() -> void:
	_toolbar_builder = ToolbarBuilder.new()
	_toolbar_builder.build(_top_utility_bar, self)
	_node_label = _toolbar_builder.node_label
	_active_layer_label = _toolbar_builder.active_layer_label
	_inner_edges_button = _toolbar_builder.inner_edges_button
	_mirror_mode_button = _toolbar_builder.mirror_mode_button
	_test_seamless_button = _toolbar_builder.test_seamless_button
	_snap_menu = _toolbar_builder.snap_menu
	_absolute_snap_button = _toolbar_builder.absolute_snap_button
	_magnet_button = _toolbar_builder.magnet_button
	_frame_menu = _toolbar_builder.frame_menu
	_settings_button = _toolbar_builder.settings_button
	_debug_button = _toolbar_builder.debug_button


func _build_floating_panels() -> void:
	_floating_panels = FloatingPanels.new()
	_floating_panels.build(_canvas_stack, self)
	_preview_buttons = _floating_panels.preview_buttons
	_ribbon_picker = _floating_panels.ribbon_picker
	_edge_insert_button = _floating_panels.edge_insert_button


func _build_reference_panel() -> void:
	_reference_panel = ReferencePanel.new()
	_reference_panel.build(_canvas_stack)


func _build_status_strip(root: VBoxContainer) -> void:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(0, 28)
	var sb := StyleBoxFlat.new()
	sb.bg_color = STATUS_BG
	panel.add_theme_stylebox_override("panel", sb)
	root.add_child(panel)

	_status_strip = HBoxContainer.new()
	_status_strip.add_theme_constant_override("separation", 8)
	panel.add_child(_status_strip)

	_status_left_label = Label.new()
	_status_left_label.add_theme_color_override("font_color", STATUS_ACTIVE)
	_status_strip.add_child(_status_left_label)

	_status_hint_label = Label.new()
	_status_hint_label.add_theme_color_override("font_color", STATUS_TEXT)
	_status_hint_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_status_strip.add_child(_status_hint_label)

	_status_autosave_label = Label.new()
	_status_autosave_label.add_theme_color_override("font_color", STATUS_TEXT)
	_status_strip.add_child(_status_autosave_label)
	_refresh_status_strip()


func bind(session: RefCounted) -> void:
	_session = session
	if _canvas != null:
		_canvas.bind(_session)
	if _floating_panels != null:
		_floating_panels.bind(_session)
	_wire_session()


func _wire_session() -> void:
	if _session == null:
		return
	if not _session.state_changed.is_connected(_on_session_state_changed):
		_session.state_changed.connect(_on_session_state_changed)
	_on_target_changed()
	_on_snap_changed(_session.snap_step())
	_on_frame_size_changed(_session.frame_size)
	_on_mode_changed(_session.edit_mode)
	_on_inner_edges_changed(_session.show_inner_edges)
	_on_preview_changed(_session.preview_mode)
	_on_session_paint_color_changed(_session.paint_color)
	_on_session_mirror_changed(_session.mirror_enabled, _session.mirror_axis_x)
	_on_session_active_layer_changed()
	_on_session_vertex_magnet_changed(_session.vertex_magnet_enabled)
	_on_session_absolute_snap_changed(_session.absolute_snap_enabled)
	_on_session_edge_insert_changed(_session.poly_edge_insert_enabled)
	_on_session_test_seamless_changed(_session.test_seamless_enabled)
	_on_session_debug_recording_changed(_session.is_debug_recording())
	if _reference_panel != null:
		_reference_panel.bind(_session)
	_refresh_status_strip()


func _on_session_state_changed(hint: StringName) -> void:
	if _session == null:
		return
	match hint:
		&"node":
			_on_target_changed()
		&"snap":
			_on_snap_changed(_session.snap_step())
		&"frame_size":
			_on_frame_size_changed(_session.frame_size)
			_refresh_status_strip()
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
		&"layer_visibility":
			_refresh_floating_panels()
		&"vertex_magnet":
			_on_session_vertex_magnet_changed(_session.vertex_magnet_enabled)
		&"absolute_snap":
			_on_session_absolute_snap_changed(_session.absolute_snap_enabled)
		&"recent_colors":
			_refresh_floating_panels()
		&"poly_edge_insert":
			_on_session_edge_insert_changed(_session.poly_edge_insert_enabled)
		&"test_seamless":
			_on_session_test_seamless_changed(_session.test_seamless_enabled)
		&"debug_recording":
			_on_session_debug_recording_changed(_session.is_debug_recording())
		&"reference":
			if _reference_panel != null:
				_reference_panel.refresh()
		&"selection", &"locked", &"paired":
			_refresh_floating_panels()
			_refresh_status_strip()
		&"polygon_mutated":
			_on_polygon_mutated()


func _on_polygon_mutated() -> void:
	_on_target_changed()
	_refresh_floating_panels()
	_autosave_current()


func _refresh_floating_panels() -> void:
	if _floating_panels != null:
		_floating_panels.refresh_all()


func _on_target_changed() -> void:
	var has_target: bool = _session != null and _session.has_target()
	if _node_label != null:
		_node_label.text = _target_display_name() if has_target else "(none)"
	if _mirror_mode_button != null:
		_mirror_mode_button.visible = has_target
	if _test_seamless_button != null:
		_test_seamless_button.visible = has_target
	if _inner_edges_button != null:
		_inner_edges_button.visible = has_target and _session.supports_inner_edges()
	if _debug_button != null:
		_debug_button.visible = has_target
	_on_session_active_layer_changed()
	_refresh_floating_panels()
	if _reference_panel != null:
		_reference_panel.refresh()
	_refresh_status_strip()


func _target_display_name() -> String:
	if _session == null or _session.edited_resource == null:
		return "(none)"
	var rp: String = _session.edited_resource.resource_path
	return rp.get_file() if rp != "" else "(unsaved PolyPlusArt)"


func _on_session_active_layer_changed() -> void:
	_refresh_active_layer_label()
	_refresh_floating_panels()
	_refresh_status_strip()


func _refresh_active_layer_label() -> void:
	if _active_layer_label == null or _session == null:
		return
	if not _session.has_target():
		_active_layer_label.text = ""
		return
	if _session.active_layer_index < 0:
		_active_layer_label.text = _session.blender_layer_name(_session.active_blender_group())
	else:
		_active_layer_label.text = _session.polygon_layer_name(_session.active_layer_index)


func _on_snap_changed(step: int) -> void:
	if _snap_menu != null:
		_snap_menu.text = "Snap %d" % step
	_refresh_status_strip()


func _on_snap_menu_id_pressed(id: int) -> void:
	if _session != null:
		_session.set_snap_value(id)


func _on_mode_changed(_mode: int) -> void:
	_refresh_floating_panels()
	_refresh_status_strip()


func _on_inner_edges_changed(enabled: bool) -> void:
	if _inner_edges_button != null and _inner_edges_button.button_pressed != enabled:
		_inner_edges_button.set_pressed_no_signal(enabled)


func _on_preview_changed(_mode: int) -> void:
	_refresh_floating_panels()


func _on_frame_menu_id_pressed(id: int) -> void:
	if _session != null:
		_session.set_frame_size(id)


func _on_frame_size_changed(size: int) -> void:
	if _frame_menu != null:
		_frame_menu.text = "Frame %d" % size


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
	_refresh_floating_panels()


func _on_session_mirror_changed(enabled: bool, _axis_x: float) -> void:
	if _mirror_mode_button != null:
		_mirror_mode_button.set_pressed_no_signal(enabled)


func _on_lock_toggle_pressed() -> void:
	if not _ensure_context(MODE_VERTEX, REQ_LAYER_ANY):
		return
	var indices: PackedInt32Array = _session.selected_vertices.duplicate()
	if indices.is_empty():
		return
	_session.toggle_locks(indices)


func _on_pair_vertices_pressed() -> void:
	if not _ensure_context(MODE_VERTEX, REQ_LAYER_ANY):
		return
	var sel: PackedInt32Array = _session.selected_vertices
	if sel.size() < 2:
		return
	_session.toggle_pair(sel)


func _on_fill_v_pressed() -> void:
	if not _ensure_context(MODE_VERTEX, REQ_LAYER_BLENDER):
		return
	GeometryOps.fill_triangle_from_verts(_session)


func _on_fill_e_pressed() -> void:
	if not _ensure_context(MODE_EDGE, REQ_LAYER_BLENDER):
		return
	GeometryOps.fill_triangle_from_edges(_session)


func _on_merge_pressed() -> void:
	if not _ensure_context(MODE_VERTEX, REQ_LAYER_ANY):
		return
	GeometryOps.merge_selected_verts(_session)


func _on_split_pressed() -> void:
	if not _ensure_context(MODE_VERTEX, REQ_LAYER_BLENDER):
		return
	GeometryOps.split_selected_verts(_session)


func _on_triangle_cut_pressed() -> void:
	if not _ensure_context(REQ_MODE_ANY, REQ_LAYER_BLENDER):
		return
	GeometryOps.triangle_cut(_session)


func _on_detach_faces_pressed() -> void:
	if not _ensure_context(MODE_FACE, REQ_LAYER_BLENDER):
		return
	GeometryOps.detach_selected_faces(_session)


func _on_test_seamless_toggled(pressed: bool) -> void:
	if _session != null:
		_session.set_test_seamless_enabled(pressed)


func _on_session_test_seamless_changed(enabled: bool) -> void:
	if _test_seamless_button != null:
		_test_seamless_button.set_pressed_no_signal(enabled)


func _on_subdivide_pressed() -> void:
	if not _ensure_context(MODE_EDGE, REQ_LAYER_ANY):
		return
	GeometryOps.subdivide_selected_edges(_session)


func _on_create_edge_pressed() -> void:
	if not _ensure_context(MODE_VERTEX, REQ_LAYER_POLYGON):
		return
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
	var saved: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_REPLACE)
	if saved == null:
		push_error("[PolyPlus] new-file reload failed for %s" % path)
		return
	_mark_resource_saved(saved)
	_session.set_resource(saved)
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		fs.scan()
	var dock := EditorInterface.get_file_system_dock()
	if dock != null:
		dock.navigate_to_path(path)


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
	var fs := EditorInterface.get_resource_filesystem()
	if fs != null:
		fs.update_file(art.resource_path)
	_mark_resource_saved(art)
	_last_autosave_msec = Time.get_ticks_msec()
	_refresh_status_strip()


func flush_autosave_for_shutdown() -> void:
	_autosave_current()
	if _session != null and _session.has_target():
		_mark_resource_saved(_session.edited_resource)


func _mark_resource_saved(art: Resource) -> void:
	# No-op since the plugin moved off EditorUndoRedoManager (see plugin.gd):
	# the editor no longer tracks our resource as "edited", so there's nothing
	# to clear. Kept as a hook in case Godot ever exposes set_object_edited.
	if art == null:
		return
	if EditorInterface.has_method("set_object_edited"):
		EditorInterface.call("set_object_edited", art, false)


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
	if _session == null:
		return
	# Insert-on-edge is Polygon-layer-only: turning it ON from the Blender
	# layer auto-switches to a Polygon layer; turning OFF never switches.
	if pressed and not _ensure_context(REQ_MODE_ANY, REQ_LAYER_POLYGON):
		return
	_session.set_poly_edge_insert_enabled(pressed)


func _ensure_context(required_mode: int, required_layer: int) -> bool:
	# Bring the session into the (mode, active-layer) context an op needs
	# before the op runs. Toolbar buttons no longer disable themselves
	# based on mode/layer — they call here so clicking always either
	# performs the op or switches into the context where it can.
	if _session == null or not _session.has_target():
		return false
	if required_layer == REQ_LAYER_BLENDER:
		# Any Blender layer (active < 0) satisfies a Blender-layer op — operate
		# on the current one; only jump to Blender layer 0 from a Polygon layer.
		if _session.active_layer_index >= 0:
			_session.set_active_layer(EditSession.ACTIVE_LAYER_BLENDER)
	elif required_layer == REQ_LAYER_POLYGON:
		if _session.active_layer_index < 0:
			var target := _find_first_polygon_layer()
			if target < 0:
				# No Polygon layer exists yet — add_polygon_layer activates the new one.
				_session.add_polygon_layer()
			else:
				_session.set_active_layer(target)
	if required_mode != REQ_MODE_ANY and _session.edit_mode != required_mode:
		_session.set_edit_mode(required_mode)
	return true


func _find_first_polygon_layer() -> int:
	var polys: Array = _session.current_polygons()
	var kinds: PackedByteArray = _session.layer_kind
	for i in polys.size():
		if i >= kinds.size():
			break
		if kinds[i] != EditSession.LAYER_KIND_POLYGON:
			continue
		if _session.is_mirror_entry(i):
			continue
		return i
	return -1


func _on_session_edge_insert_changed(enabled: bool) -> void:
	if _edge_insert_button != null and _edge_insert_button.button_pressed != enabled:
		_edge_insert_button.set_pressed_no_signal(enabled)


func _on_blender_layer_pressed() -> void:
	if _session == null or not _session.has_target():
		return
	_session.set_active_layer(EditSession.ACTIVE_LAYER_BLENDER)


func _on_layer_button_pressed(layer_index: int) -> void:
	if _session == null or not _session.has_target():
		return
	_session.set_active_layer(layer_index)


func _on_new_polygon_pressed() -> void:
	if _session == null or not _session.has_target():
		return
	_session.add_polygon_layer()


func _on_new_blender_layer_pressed() -> void:
	if _session == null or not _session.has_target():
		return
	_session.add_blender_layer()


func _on_layer_visibility_toggled(layer_index: int) -> void:
	if _session == null or not _session.has_target():
		return
	_session.toggle_layer_visible(layer_index)


func _on_layer_rename_submitted(layer_index: int, new_name: String) -> void:
	if _session == null or not _session.has_target():
		return
	# Capture the old layer name + kind before the rename so a region tagged on
	# this layer follows it (regions bind to layers by name).
	var art: Resource = _session.edited_resource
	var kind := PolyRegion.LAYER_KIND_BLENDER
	var old_name := ""
	if layer_index < 0:
		old_name = _session.blender_layer_name(-layer_index - 1)
	else:
		kind = PolyRegion.LAYER_KIND_POLYGON
		old_name = _session.polygon_layer_name(layer_index)
	_session.rename_layer(layer_index, new_name)
	if art != null and old_name != new_name:
		art.rename_region_layer(kind, old_name, new_name)
		art.rename_layer_border_layer(kind, old_name, new_name)
		_autosave_current()


func _on_layer_delete_pressed(layer_index: int) -> void:
	if _session == null or not _session.has_target():
		return
	if layer_index < 0:
		_session.remove_blender_layer(-layer_index - 1)
	else:
		GeometryOps.remove_polygon_layer(_session, layer_index)
	# Drop any region / border whose target layer just disappeared.
	var art: Resource = _session.edited_resource
	if art != null:
		art.prune_orphan_regions()
		art.prune_orphan_layer_borders()
		_autosave_current()


func _on_layer_reorder_requested(from_flat_idx: int, to_flat_idx: int, after: bool = false) -> void:
	if _session == null or not _session.has_target():
		return
	_session.reorder_polygon_layer(from_flat_idx, to_flat_idx, after)


func _on_blender_layer_reorder_requested(from_group: int, to_group: int) -> void:
	if _session == null or not _session.has_target():
		return
	_session.reorder_blender_layer(from_group, to_group)
	_autosave_current()


# Called by the region inspector after it mutates the active layer's role/rule.
# Region data is runtime-colour metadata (no canvas geometry), so we just persist
# the .tres; `refresh` rebuilds the inspector when the change alters which fields
# show (role / rule-kind / palette size), but not on every live colour drag.
func _on_region_edited(refresh: bool) -> void:
	if _session == null or not _session.has_target():
		return
	_autosave_current()
	if refresh:
		_refresh_floating_panels()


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
	if actual != pressed and _debug_button != null:
		_debug_button.set_pressed_no_signal(actual)


func _on_session_debug_recording_changed(enabled: bool) -> void:
	if _debug_button != null and _debug_button.button_pressed != enabled:
		_debug_button.set_pressed_no_signal(enabled)


func _on_swatch_pressed(id: int) -> void:
	if _session == null:
		return
	var colors: Array = _session.recent_colors
	if id >= 0 and id < colors.size():
		_session.set_paint_color(colors[id])


func _on_swatch_gui_input(event: InputEvent, id: int) -> void:
	if not (event is InputEventMouseButton):
		return
	var mb: InputEventMouseButton = event as InputEventMouseButton
	if mb.button_index != MOUSE_BUTTON_RIGHT or not mb.pressed:
		return
	if _session == null:
		return
	var colors: Array = _session.recent_colors
	if id < 0 or id >= colors.size():
		return
	PaintTools.paint_vertices(_session, _session.current_layer_verts(), colors[id])


func _on_ribbon_gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var mb: InputEventMouseButton = event as InputEventMouseButton
	if mb.button_index != MOUSE_BUTTON_RIGHT or not mb.pressed:
		return
	if _session == null:
		return
	PaintTools.paint_vertices(_session, _session.current_layer_verts(), _session.paint_color)


func _refresh_status_strip() -> void:
	if _status_left_label == null:
		return
	if _session == null or not _session.has_target():
		_status_left_label.text = "No art loaded"
		_status_hint_label.text = "Click a .tres in the FileSystem tab."
		_status_autosave_label.text = ""
		return
	var label := _target_display_name()
	_status_left_label.text = "Editing  %s  -  %dv - %de - %df" % [
		label, _session.vertex_count(), _session.edge_count(), _session.face_count()
	]
	_status_hint_label.text = "-  " + _status_hint_for_mode()
	_status_autosave_label.text = _autosave_text()


func _status_hint_for_mode() -> String:
	if _session == null or not _session.has_target():
		return "No PolyPlus art loaded. Click a .tres in the FileSystem tab."
	var sel: int = _session.current_selection().size()
	match _session.edit_mode:
		MODE_VERTEX:
			if sel > 0:
				return "%d vertex selected - drag to move - L lock - M merge - arrow keys nudge" % sel
			return "Click vertex to select - Shift+click adds - drag empty for marquee - A select all"
		MODE_EDGE:
			if sel > 0:
				return "%d edge selected - drag to move - S subdivide" % sel
			return "Click edge to select - Shift+click adds - hover edge for preview"
		MODE_FACE:
			if sel > 0:
				return "%d face selected - drag to move - paint to recolor - X cut" % sel
			return "Click face to select - T new triangle - Y stitch - X cut - P paint"
	return ""


func _autosave_text() -> String:
	if _last_autosave_msec <= 0:
		return ""
	var elapsed := max(0, int((Time.get_ticks_msec() - _last_autosave_msec) / 1000))
	if elapsed < 2:
		return "Auto-saved just now"
	if elapsed < 60:
		return "Auto-saved %ds ago" % elapsed
	var mins := int(elapsed / 60)
	return "Auto-saved %dm ago" % mins


static func _scene_relative_path(node: Node) -> String:
	var owner_node := node.owner
	if owner_node == null:
		return node.name
	if owner_node == node:
		return owner_node.name
	return "%s/%s" % [owner_node.name, owner_node.get_path_to(node)]
