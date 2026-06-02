@tool
extends RefCounted

# Minimizable floating panel in the bottom-right of the canvas area.
# Exposes all reference-image parameters: thumbnail preview, opacity slider,
# visible / adjust toggles, fit-to-frame, paste, and clear.
# Self-contained: wires directly to the session rather than routing callbacks
# through main_screen, since all its state lives on EditSession.reference.

const FloatingPanels := preload("res://addons/polygon_2d_plus/editor/floating_panels.gd")

# Visual constants matching the rest of the plugin UI.
const ACCENT_BLUE := Color(0.32, 0.58, 0.89)
const ACCENT_RED  := Color(0.89, 0.32, 0.32)
const TEXT_DIM    := Color(0.56, 0.56, 0.60)
const TEXT_BRIGHT := Color(0.80, 0.80, 0.82)

# Panel sits to the left of the right island.
# Right island: 276 px wide, 16 px right margin → 292 px from canvas edge.
# Add an 8 px gap so the reference panel doesn't touch the right island.
const PANEL_WIDTH  := 276.0
const PANEL_MARGIN := 48.0   # 292 (right island total) + 8 gap
const PANEL_BOTTOM := -20.0
const THUMBNAIL_H  := 80.0

var _panel: PanelContainer = null
var _content: VBoxContainer = null
var _minimize_btn: Button = null
var _thumbnail: TextureRect = null
var _no_ref_label: Label = null
var _opacity_slider: HSlider = null
var _visible_btn: Button = null
var _adjust_btn: Button = null
var _draw_front_btn: Button = null
var _fit_btn: Button = null
var _paste_btn: Button = null
var _clear_btn: Button = null
var _scale_w_spin: SpinBox = null
var _scale_h_spin: SpinBox = null

var _session: RefCounted = null
var _minimized: bool = false
var _slider_updating: bool = false   # re-entrancy guard for slider signal
var _spin_updating: bool = false     # re-entrancy guard for spinbox signals


# Build the panel and add it to canvas_stack. Call bind() separately when the
# session is ready, or pass it here if already available.
func build(canvas_stack: Control, session: RefCounted = null) -> void:
	_panel = FloatingPanels.make_floating_panel()
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP

	# Bottom-right anchor: grows upward.
	_panel.anchor_left   = 1.0
	_panel.anchor_right  = 1.0
	_panel.anchor_top    = 1.0
	_panel.anchor_bottom = 1.0
	_panel.offset_right  = -PANEL_MARGIN
	_panel.offset_left   = -(PANEL_MARGIN + PANEL_WIDTH)
	_panel.offset_bottom = PANEL_BOTTOM

	var root := VBoxContainer.new()
	root.add_theme_constant_override("separation", 4)
	_panel.add_child(root)

	_build_header(root)
	_build_content(root)

	canvas_stack.add_child(_panel)

	if session != null:
		bind(session)

	# Defer initial resize so the panel has laid out its children.
	call_deferred("_resize_to_content")


func bind(session: RefCounted) -> void:
	_session = session
	refresh()


func refresh() -> void:
	if _session == null:
		return
	var ref = _session.ref_image
	var has_image: bool = ref != null and ref.has_image()

	# Thumbnail.
	if _thumbnail != null:
		_thumbnail.texture = ref.texture if has_image else null
	if _no_ref_label != null:
		_no_ref_label.visible = not has_image

	# Opacity slider — suppress the value_changed signal while setting programmatically.
	if _opacity_slider != null:
		_slider_updating = true
		_opacity_slider.value = ref.opacity if has_image else 0.5
		_slider_updating = false

	# Size spinboxes.
	if _scale_w_spin != null:
		_spin_updating = true
		_scale_w_spin.value = ref.rect.size.x if has_image else 0.0
		_scale_w_spin.editable = has_image
		_spin_updating = false
	if _scale_h_spin != null:
		_spin_updating = true
		_scale_h_spin.value = ref.rect.size.y if has_image else 0.0
		_scale_h_spin.editable = has_image
		_spin_updating = false

	# Toggle buttons.
	if _visible_btn != null:
		_visible_btn.set_pressed_no_signal(has_image and ref.visible)
		_visible_btn.disabled = not has_image
	if _adjust_btn != null:
		_adjust_btn.set_pressed_no_signal(has_image and _session.reference_adjust_mode)
		_adjust_btn.disabled = not has_image
	if _draw_front_btn != null:
		_draw_front_btn.set_pressed_no_signal(has_image and ref.draw_in_front)
		_draw_front_btn.disabled = not has_image

	# Action buttons that need an image.
	for btn in [_fit_btn, _clear_btn]:
		if btn != null:
			btn.disabled = not has_image

	call_deferred("_resize_to_content")


# ---- Private: header (title + minimize toggle) -----

func _build_header(root: VBoxContainer) -> void:
	var hdr := HBoxContainer.new()
	hdr.custom_minimum_size.y = 22.0
	root.add_child(hdr)

	var title := Label.new()
	title.text = "Reference"
	title.add_theme_color_override("font_color", TEXT_BRIGHT)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	hdr.add_child(title)

	_minimize_btn = Button.new()
	_minimize_btn.flat = true
	_minimize_btn.text = "▾"
	_minimize_btn.tooltip_text = "Minimize / expand"
	_minimize_btn.custom_minimum_size = Vector2(22, 22)
	_minimize_btn.pressed.connect(_on_minimize_pressed)
	hdr.add_child(_minimize_btn)


# ---- Private: content (everything below the header) -----

func _build_content(root: VBoxContainer) -> void:
	_content = VBoxContainer.new()
	_content.add_theme_constant_override("separation", 6)
	root.add_child(_content)

	_build_thumbnail(_content)
	_content.add_child(HSeparator.new())
	_build_opacity_row(_content)
	_build_size_row(_content)
	_build_toggle_row(_content)
	_build_fit_row(_content)
	_content.add_child(HSeparator.new())
	_build_action_row(_content)


func _build_thumbnail(parent: VBoxContainer) -> void:
	var wrapper := Control.new()
	wrapper.custom_minimum_size = Vector2(0, THUMBNAIL_H)
	wrapper.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(wrapper)

	_thumbnail = TextureRect.new()
	_thumbnail.expand_mode = TextureRect.EXPAND_FIT_WIDTH_PROPORTIONAL
	_thumbnail.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	_thumbnail.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_thumbnail.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_thumbnail.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	wrapper.add_child(_thumbnail)

	_no_ref_label = Label.new()
	_no_ref_label.text = "No reference"
	_no_ref_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_no_ref_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_no_ref_label.add_theme_color_override("font_color", TEXT_DIM)
	_no_ref_label.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_no_ref_label.visible = true
	wrapper.add_child(_no_ref_label)


func _build_opacity_row(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	parent.add_child(row)

	var lbl := Label.new()
	lbl.text = "Opacity"
	lbl.add_theme_color_override("font_color", TEXT_DIM)
	lbl.custom_minimum_size.x = 52.0
	row.add_child(lbl)

	_opacity_slider = HSlider.new()
	_opacity_slider.min_value = 0.0
	_opacity_slider.max_value = 1.0
	_opacity_slider.step = 0.01
	_opacity_slider.value = 0.5
	_opacity_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_opacity_slider.value_changed.connect(_on_opacity_changed)
	row.add_child(_opacity_slider)


func _build_size_row(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 6)
	parent.add_child(row)

	var lbl := Label.new()
	lbl.text = "Size"
	lbl.add_theme_color_override("font_color", TEXT_DIM)
	lbl.custom_minimum_size.x = 52.0
	row.add_child(lbl)

	var w_lbl := Label.new()
	w_lbl.text = "W"
	w_lbl.add_theme_color_override("font_color", TEXT_DIM)
	row.add_child(w_lbl)

	_scale_w_spin = SpinBox.new()
	_scale_w_spin.min_value = 1.0
	_scale_w_spin.max_value = 9999.0
	_scale_w_spin.step = 1.0
	_scale_w_spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scale_w_spin.value_changed.connect(_on_scale_w_changed)
	row.add_child(_scale_w_spin)

	var h_lbl := Label.new()
	h_lbl.text = "H"
	h_lbl.add_theme_color_override("font_color", TEXT_DIM)
	row.add_child(h_lbl)

	_scale_h_spin = SpinBox.new()
	_scale_h_spin.min_value = 1.0
	_scale_h_spin.max_value = 9999.0
	_scale_h_spin.step = 1.0
	_scale_h_spin.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scale_h_spin.value_changed.connect(_on_scale_h_changed)
	row.add_child(_scale_h_spin)


func _build_toggle_row(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	parent.add_child(row)

	_visible_btn = _make_chip_button("Visible", "Show or hide the reference image on the canvas", ACCENT_BLUE)
	_visible_btn.toggle_mode = true
	_visible_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_visible_btn.toggled.connect(_on_visible_toggled)
	row.add_child(_visible_btn)

	_adjust_btn = _make_chip_button("Adjust", "LMB-drag to move, wheel to scale the reference image", ACCENT_BLUE)
	_adjust_btn.toggle_mode = true
	_adjust_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_adjust_btn.toggled.connect(_on_adjust_toggled)
	row.add_child(_adjust_btn)

	_draw_front_btn = _make_chip_button("In front", "Draw the reference image on top of polygon layers instead of behind them", ACCENT_BLUE)
	_draw_front_btn.toggle_mode = true
	_draw_front_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_draw_front_btn.toggled.connect(_on_draw_front_toggled)
	row.add_child(_draw_front_btn)


func _build_fit_row(parent: VBoxContainer) -> void:
	_fit_btn = Button.new()
	_fit_btn.text = "Fit to Frame"
	_fit_btn.tooltip_text = "Resize and center the reference image to fill the art frame, preserving aspect ratio"
	_fit_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fit_btn.pressed.connect(_on_fit_pressed)
	parent.add_child(_fit_btn)


func _build_action_row(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 4)
	parent.add_child(row)

	_paste_btn = Button.new()
	_paste_btn.text = "Paste  Ctrl+V"
	_paste_btn.tooltip_text = "Paste the clipboard image as the reference"
	_paste_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_paste_btn.pressed.connect(_on_paste_pressed)
	row.add_child(_paste_btn)

	_clear_btn = _make_chip_button("Clear", "Remove the reference image", ACCENT_RED)
	_clear_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_clear_btn.pressed.connect(_on_clear_pressed)
	row.add_child(_clear_btn)


# ---- Signal handlers -----

func _on_minimize_pressed() -> void:
	_minimized = not _minimized
	_minimize_btn.text = "▸" if _minimized else "▾"
	if _content != null:
		_content.visible = not _minimized
	call_deferred("_resize_to_content")


func _on_opacity_changed(value: float) -> void:
	if _slider_updating or _session == null:
		return
	_session.set_reference_opacity(value)


func _on_visible_toggled(pressed: bool) -> void:
	if _session == null:
		return
	var ref = _session.ref_image
	if ref == null or not ref.has_image():
		return
	if ref.visible != pressed:
		_session.toggle_reference_visible()


func _on_adjust_toggled(pressed: bool) -> void:
	if _session == null:
		return
	_session.set_reference_adjust(pressed)


func _on_draw_front_toggled(pressed: bool) -> void:
	if _session == null:
		return
	_session.set_reference_draw_in_front(pressed)


func _on_scale_w_changed(value: float) -> void:
	if _spin_updating or _session == null:
		return
	var ref = _session.ref_image
	if ref == null or not ref.has_image():
		return
	_session.set_reference_size(Vector2(value, ref.rect.size.y))


func _on_scale_h_changed(value: float) -> void:
	if _spin_updating or _session == null:
		return
	var ref = _session.ref_image
	if ref == null or not ref.has_image():
		return
	_session.set_reference_size(Vector2(ref.rect.size.x, value))


func _on_fit_pressed() -> void:
	if _session != null:
		_session.fit_reference_to_frame()


func _on_paste_pressed() -> void:
	if _session != null:
		_session.paste_reference()


func _on_clear_pressed() -> void:
	if _session != null:
		_session.clear_reference()


# ---- Layout helpers -----

# Called deferred so the panel has updated its minimum size after child
# visibility changes. Sets offset_top so the panel grows upward from the
# fixed bottom edge.
func _resize_to_content() -> void:
	if _panel == null:
		return
	var h: float = _panel.get_combined_minimum_size().y
	_panel.offset_top = PANEL_BOTTOM - h


func _make_chip_button(text: String, tooltip: String, accent: Color) -> Button:
	var btn := Button.new()
	btn.text = text
	btn.tooltip_text = tooltip
	btn.add_theme_color_override("font_color", accent)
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
