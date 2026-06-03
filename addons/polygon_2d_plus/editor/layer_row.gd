@tool
extends PanelContainer

# A single row in the LAYERS panel. The whole row is the interactive surface:
# left-click selects, double-click requests rename, and (for reorderable
# Polygon rows) press-drag starts a layer-reorder drag while drop accepts one.
#
# The inner content (swatch / name label / eye+delete buttons) is laid out by a
# child HBox set to MOUSE_FILTER_IGNORE so pointer events fall through to this
# PanelContainer — except the eye / delete Buttons, which keep MOUSE_FILTER_STOP
# and handle their own clicks. This is why drag/drop works across the full row
# rather than only on a single button.

signal selected
signal rename_requested
signal reorder_dropped(from_flat_idx: int, after: bool)

const DRAG_THRESHOLD_PX := 8.0
const CLICK_SLOP_PX := 6.0

const PANEL_BG := Color(0.13, 0.13, 0.16, 0.92)
const ACCENT_CYAN := Color(0.25, 0.71, 1.0)
const TEXT_BRIGHT := Color(0.80, 0.80, 0.82)

var layer_index: int = 0
var reorderable: bool = false
var display_name: String = ""

var _press_pos: Vector2 = Vector2.INF
var _pressing := false
var _active := false


func setup(p_layer_index: int, p_reorderable: bool, p_display_name: String) -> void:
	layer_index = p_layer_index
	reorderable = p_reorderable
	display_name = p_display_name
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND if reorderable else Control.CURSOR_ARROW
	if reorderable:
		tooltip_text = "Left click to select - double-click to rename - drag to reorder"
	else:
		tooltip_text = "Left click to select - double-click to rename"
	_apply_style()


func set_active(active: bool) -> void:
	if _active == active:
		return
	_active = active
	_apply_style()


func _apply_style() -> void:
	if _active:
		var sb := StyleBoxFlat.new()
		sb.bg_color = Color(ACCENT_CYAN.r, ACCENT_CYAN.g, ACCENT_CYAN.b, 0.22)
		sb.border_color = ACCENT_CYAN
		sb.border_width_left = 1
		sb.border_width_right = 1
		sb.border_width_top = 1
		sb.border_width_bottom = 1
		sb.corner_radius_top_left = 4
		sb.corner_radius_top_right = 4
		sb.corner_radius_bottom_left = 4
		sb.corner_radius_bottom_right = 4
		add_theme_stylebox_override("panel", sb)
	else:
		var empty := StyleBoxEmpty.new()
		add_theme_stylebox_override("panel", empty)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.double_click:
			_pressing = false
			_press_pos = Vector2.INF
			rename_requested.emit()
			accept_event()
			return
		if event.pressed:
			_pressing = true
			_press_pos = event.position
		else:
			# A release without enough travel is a plain click → select.
			if _pressing and _press_pos != Vector2.INF \
					and event.position.distance_to(_press_pos) < CLICK_SLOP_PX:
				selected.emit()
			_pressing = false
			_press_pos = Vector2.INF
		accept_event()
		return
	if event is InputEventMouseMotion and _pressing and reorderable:
		if (event.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			_pressing = false
			_press_pos = Vector2.INF
			return
		if _press_pos == Vector2.INF:
			return
		if event.position.distance_to(_press_pos) < DRAG_THRESHOLD_PX:
			return
		var vp := get_viewport()
		if vp != null and vp.gui_is_dragging():
			return
		_pressing = false
		_press_pos = Vector2.INF
		print("[PolyPlus DnD] force_drag start from layer ", layer_index)
		force_drag(_drag_data(), _drag_preview())


func _get_drag_data(_at_position: Vector2) -> Variant:
	# Engine-native path (kept as a fallback to the manual force_drag above).
	if not reorderable:
		return null
	set_drag_preview(_drag_preview())
	return _drag_data()


func _can_drop_data(_at_position: Vector2, data: Variant) -> bool:
	if not (data is Dictionary):
		return false
	if String(data.get("type", "")) != "polyplus_layer":
		return false
	return int(data.get("from_flat_idx", -1)) != layer_index


func _drop_data(at_position: Vector2, data: Variant) -> void:
	if not (data is Dictionary):
		return
	if String(data.get("type", "")) != "polyplus_layer":
		return
	var from_idx: int = int(data.get("from_flat_idx", -1))
	if from_idx < 0 or from_idx == layer_index:
		return
	# Bottom half of the row → drop below this layer, else above.
	var after: bool = at_position.y > size.y * 0.5
	print("[PolyPlus DnD] drop: from ", from_idx, " onto ", layer_index, " after=", after)
	reorder_dropped.emit(from_idx, after)


func _drag_data() -> Dictionary:
	return { "type": "polyplus_layer", "from_flat_idx": layer_index }


func _drag_preview() -> Control:
	var preview := PanelContainer.new()
	var sb := StyleBoxFlat.new()
	sb.bg_color = PANEL_BG
	sb.border_color = ACCENT_CYAN
	sb.border_width_left = 1
	sb.border_width_right = 1
	sb.border_width_top = 1
	sb.border_width_bottom = 1
	sb.corner_radius_top_left = 3
	sb.corner_radius_top_right = 3
	sb.corner_radius_bottom_left = 3
	sb.corner_radius_bottom_right = 3
	sb.content_margin_left = 8
	sb.content_margin_right = 8
	sb.content_margin_top = 4
	sb.content_margin_bottom = 4
	preview.add_theme_stylebox_override("panel", sb)
	var lbl := Label.new()
	lbl.text = display_name
	lbl.add_theme_color_override("font_color", TEXT_BRIGHT)
	preview.add_child(lbl)
	return preview
