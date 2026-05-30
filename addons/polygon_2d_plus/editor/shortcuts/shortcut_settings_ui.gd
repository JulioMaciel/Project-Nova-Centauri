@tool
extends Window

# Floating window for rebinding shortcuts, built as a native editor Tree:
# foldable category branches, an Action / Shortcut column pair, and per-row
# Reset / Unbind buttons. Click a Shortcut cell to capture a new combo.
# Rebinding onto a combo another action owns auto-steals it (clearing the old
# owner) and shows a dismissable inline notice.

const Defaults := preload("res://addons/polygon_2d_plus/editor/shortcuts/defaults.gd")

const BTN_RESET := 0
const BTN_UNBIND := 1

const LISTENING_TEXT := "Listening… (Esc)"

var registry: RefCounted = null
var _capturing_action: String = ""
var _items: Dictionary = {}  # action_id → TreeItem
var _tree: Tree = null
var _notice: PanelContainer = null
var _notice_label: Label = null
var _reset_icon: Texture2D = null
var _unbind_icon: Texture2D = null


func _init() -> void:
	title = "PolyPlus — Shortcuts"
	size = Vector2i(560, 560)
	min_size = Vector2i(440, 380)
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
	if registry != null and registry.bindings_changed.is_connected(_refresh_all_items):
		registry.bindings_changed.disconnect(_refresh_all_items)
	registry = reg
	if registry != null and not registry.bindings_changed.is_connected(_refresh_all_items):
		registry.bindings_changed.connect(_refresh_all_items)
	_refresh_all_items()


func _build_ui() -> void:
	# Adopt the editor theme so the Tree, buttons, and dialogs render natively.
	var theme := EditorInterface.get_editor_theme()
	if theme != null:
		self.theme = theme
		if theme.has_icon("Reload", "EditorIcons"):
			_reset_icon = theme.get_icon("Reload", "EditorIcons")
		if theme.has_icon("Remove", "EditorIcons"):
			_unbind_icon = theme.get_icon("Remove", "EditorIcons")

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

	var hint := Label.new()
	hint.text = "Click a shortcut to rebind it, then press a key combo. Esc cancels."
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	outer.add_child(hint)

	_build_notice(outer)

	_tree = Tree.new()
	_tree.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_tree.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_tree.hide_root = true
	_tree.select_mode = Tree.SELECT_SINGLE
	_tree.columns = 2
	_tree.set_column_titles_visible(true)
	_tree.set_column_title(0, "Action")
	_tree.set_column_title(1, "Shortcut")
	_tree.set_column_expand(0, true)
	_tree.set_column_expand(1, false)
	_tree.set_column_custom_minimum_width(1, 240)
	_tree.item_selected.connect(_on_item_selected)
	_tree.button_clicked.connect(_on_button_clicked)
	outer.add_child(_tree)

	_populate_tree()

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

	_refresh_all_items()


func _build_notice(parent: Control) -> void:
	_notice = PanelContainer.new()
	_notice.visible = false
	parent.add_child(_notice)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	_notice.add_child(row)

	_notice_label = Label.new()
	_notice_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_notice_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	row.add_child(_notice_label)

	var dismiss := Button.new()
	dismiss.text = "✕"
	dismiss.flat = true
	dismiss.tooltip_text = "Dismiss"
	dismiss.pressed.connect(_hide_conflict_notice)
	row.add_child(dismiss)


func _populate_tree() -> void:
	_items.clear()
	_tree.clear()
	var root := _tree.create_item()
	for category in Defaults.CATEGORY_ORDER:
		var cat_item := _tree.create_item(root)
		cat_item.set_text(0, category)
		cat_item.set_selectable(0, false)
		cat_item.set_selectable(1, false)
		for action_id in Defaults.DEFAULTS.keys():
			var d: Dictionary = Defaults.DEFAULTS[action_id]
			if String(d.get("category", "")) != category:
				continue
			_add_action_item(cat_item, action_id, String(d.get("label", action_id)))


func _add_action_item(parent: TreeItem, action_id: String, label_text: String) -> void:
	var item := _tree.create_item(parent)
	item.set_metadata(0, action_id)
	item.set_text(0, label_text)
	item.set_selectable(0, false)
	# Column 1 is the click-to-rebind target, styled as a button.
	item.set_selectable(1, true)
	item.set_custom_as_button(1, true)
	if _unbind_icon != null:
		item.add_button(1, _unbind_icon, BTN_UNBIND, false, "Clear shortcut")
	if _reset_icon != null:
		item.add_button(1, _reset_icon, BTN_RESET, false, "Reset to default")
	_items[action_id] = item


func _refresh_all_items() -> void:
	if registry == null:
		return
	for action_id in _items.keys():
		_refresh_item(action_id)


func _refresh_item(action_id: String) -> void:
	if not _items.has(action_id) or registry == null:
		return
	var item: TreeItem = _items[action_id]
	if _capturing_action == action_id:
		item.set_text(1, LISTENING_TEXT)
	else:
		item.set_text(1, registry.describe(action_id))


func _begin_capture(action_id: String) -> void:
	_capturing_action = action_id
	_refresh_item(action_id)


func _end_capture() -> void:
	var action := _capturing_action
	_capturing_action = ""
	if action != "":
		_refresh_item(action)
	if _tree != null:
		# Deselect so a follow-up click on the same cell re-fires item_selected.
		_tree.deselect_all()


func _on_item_selected() -> void:
	var item := _tree.get_selected()
	if item == null:
		return
	if _tree.get_selected_column() != 1:
		return
	var meta: Variant = item.get_metadata(0)
	if not (meta is String) or String(meta) == "":
		return
	_begin_capture(String(meta))


func _on_button_clicked(item: TreeItem, _column: int, id: int, _mouse_button_index: int) -> void:
	if registry == null:
		return
	var meta: Variant = item.get_metadata(0)
	if not (meta is String) or String(meta) == "":
		return
	var action_id := String(meta)
	if id == BTN_RESET:
		registry.reset_binding(action_id)
	elif id == BTN_UNBIND:
		registry.unbind(action_id)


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


func _show_conflict_notice(loser_action_id: String) -> void:
	if _notice == null:
		return
	_notice_label.text = "\"%s\" lost its shortcut (now unset)." % _action_label(loser_action_id)
	_notice.visible = true


func _hide_conflict_notice() -> void:
	if _notice != null:
		_notice.visible = false


func _action_label(action_id: String) -> String:
	var d: Dictionary = Defaults.DEFAULTS.get(action_id, {})
	return String(d.get("label", action_id))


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
			_end_capture()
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
	var action := _capturing_action
	# Resolve conflicts before clearing capture state.
	var loser: String = registry.find_conflict(action, key_event.keycode, mods)
	_capturing_action = ""
	if loser != "":
		registry.unbind(loser)
		registry.set_binding(action, key_event.keycode, mods)
		_show_conflict_notice(loser)
	else:
		_hide_conflict_notice()
		registry.set_binding(action, key_event.keycode, mods)
	# set_binding emits bindings_changed → _refresh_all_items repaints the rows.
	if _tree != null:
		_tree.deselect_all()
	get_viewport().set_input_as_handled()


static func _is_modifier_key(key: int) -> bool:
	return key == KEY_CTRL or key == KEY_ALT or key == KEY_SHIFT or key == KEY_META \
		or key == KEY_CAPSLOCK
