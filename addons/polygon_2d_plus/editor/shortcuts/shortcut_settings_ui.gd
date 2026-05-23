@tool
extends Window

# Floating window for rebinding shortcuts. One row per action: label, current
# binding, Rebind button, Reset button. Plus a Reset-All button at the bottom.

const Defaults := preload("res://addons/polygon_2d_plus/editor/shortcuts/defaults.gd")

var registry: RefCounted = null
var _capturing_action: String = ""
var _rows: Dictionary = {}  # action_id → {label_binding: Label, rebind_btn: Button}
var _root: VBoxContainer = null


func _init() -> void:
	title = "PolyPlus — Shortcuts"
	size = Vector2i(560, 520)
	min_size = Vector2i(420, 360)
	wrap_controls = true
	close_requested.connect(_on_close_requested)
	# Lose focus → user clicked outside → close. Skip while a capture is
	# pending, since the focus loss might just be the user pressing the
	# rebind key combo with focus briefly elsewhere.
	focus_exited.connect(_on_focus_exited)


func _ready() -> void:
	_build_ui()


func bind_registry(reg: RefCounted) -> void:
	if registry == reg:
		return
	if registry != null and registry.bindings_changed.is_connected(_refresh_all_rows):
		registry.bindings_changed.disconnect(_refresh_all_rows)
	registry = reg
	if registry != null and not registry.bindings_changed.is_connected(_refresh_all_rows):
		registry.bindings_changed.connect(_refresh_all_rows)
	_refresh_all_rows()


func _build_ui() -> void:
	var margin := MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 8)
	margin.add_theme_constant_override("margin_right", 8)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 8)
	margin.anchor_right = 1.0
	margin.anchor_bottom = 1.0
	add_child(margin)

	var outer := VBoxContainer.new()
	outer.add_theme_constant_override("separation", 6)
	margin.add_child(outer)

	var header := Label.new()
	header.text = "Click a binding's Rebind button, then press the desired key combo. Esc cancels capture."
	header.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	outer.add_child(header)

	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	outer.add_child(scroll)

	_root = VBoxContainer.new()
	_root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root.add_theme_constant_override("separation", 4)
	scroll.add_child(_root)

	for category in Defaults.CATEGORY_ORDER:
		var cat_header := Label.new()
		cat_header.text = category
		cat_header.add_theme_color_override("font_color", Color(1, 1, 1, 0.55))
		_root.add_child(cat_header)
		_root.add_child(HSeparator.new())
		for action_id in Defaults.DEFAULTS.keys():
			var d: Dictionary = Defaults.DEFAULTS[action_id]
			if String(d.get("category", "")) != category:
				continue
			_add_row(action_id, String(d.get("label", action_id)))

	var footer := HBoxContainer.new()
	footer.add_theme_constant_override("separation", 8)
	outer.add_child(footer)

	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	footer.add_child(spacer)

	var reset_all := Button.new()
	reset_all.text = "Reset all to defaults"
	reset_all.pressed.connect(_on_reset_all_pressed)
	footer.add_child(reset_all)

	var close := Button.new()
	close.text = "Close"
	close.pressed.connect(hide)
	footer.add_child(close)


func _add_row(action_id: String, label_text: String) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_root.add_child(row)

	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(200, 0)
	row.add_child(label)

	var binding_label := Label.new()
	binding_label.text = "(unset)"
	binding_label.custom_minimum_size = Vector2(140, 0)
	binding_label.add_theme_color_override("font_color", Color(0.7, 0.85, 1.0, 1.0))
	row.add_child(binding_label)

	var rebind_btn := Button.new()
	rebind_btn.text = "Rebind"
	rebind_btn.pressed.connect(_on_rebind_pressed.bind(action_id))
	row.add_child(rebind_btn)

	var reset_btn := Button.new()
	reset_btn.text = "Reset"
	reset_btn.pressed.connect(_on_reset_pressed.bind(action_id))
	row.add_child(reset_btn)

	_rows[action_id] = {"binding_label": binding_label, "rebind_btn": rebind_btn}


func _refresh_all_rows() -> void:
	if registry == null:
		return
	for action_id in _rows.keys():
		_refresh_row(action_id)


func _refresh_row(action_id: String) -> void:
	if not _rows.has(action_id) or registry == null:
		return
	var row: Dictionary = _rows[action_id]
	var binding_label: Label = row.binding_label
	var rebind_btn: Button = row.rebind_btn
	if _capturing_action == action_id:
		binding_label.text = "Press a key combo… (Esc to cancel)"
		rebind_btn.text = "Capturing…"
		rebind_btn.disabled = true
	else:
		binding_label.text = registry.describe(action_id)
		rebind_btn.text = "Rebind"
		rebind_btn.disabled = false


func _on_rebind_pressed(action_id: String) -> void:
	_capturing_action = action_id
	_refresh_row(action_id)


func _on_reset_pressed(action_id: String) -> void:
	if registry != null:
		registry.reset_binding(action_id)


func _on_reset_all_pressed() -> void:
	if registry != null:
		registry.reset_all()


func _on_close_requested() -> void:
	_capturing_action = ""
	hide()


func _on_focus_exited() -> void:
	if _capturing_action != "":
		return
	_on_close_requested()


func _input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key_event: InputEventKey = event as InputEventKey
	if not key_event.pressed or key_event.echo:
		return
	# Esc semantics:
	#   - while capturing → cancel the capture (don't close the window)
	#   - otherwise       → close the window
	if key_event.keycode == KEY_ESCAPE:
		if _capturing_action != "":
			var action := _capturing_action
			_capturing_action = ""
			_refresh_row(action)
		else:
			_on_close_requested()
		get_viewport().set_input_as_handled()
		return
	if _capturing_action == "":
		return
	# Ignore pure modifier presses; wait for the actual key.
	if _is_modifier_key(key_event.keycode):
		return
	var mods: Array = []
	if key_event.ctrl_pressed:
		mods.append("ctrl")
	if key_event.alt_pressed:
		mods.append("alt")
	if key_event.shift_pressed:
		mods.append("shift")
	registry.set_binding(_capturing_action, key_event.keycode, mods)
	var action := _capturing_action
	_capturing_action = ""
	_refresh_row(action)
	get_viewport().set_input_as_handled()


static func _is_modifier_key(key: int) -> bool:
	return key == KEY_CTRL or key == KEY_ALT or key == KEY_SHIFT or key == KEY_META \
		or key == KEY_CAPSLOCK
