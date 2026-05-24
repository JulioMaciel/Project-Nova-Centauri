@tool
extends PopupPanel

signal confirmed(new_name: String)
signal cancelled

const IDENT_PATTERN := "^[A-Za-z_][A-Za-z0-9_]*$"

var _line_edit: LineEdit
var _ident_re: RegEx
var _invalid_style: StyleBoxFlat
var _confirmed_this_session: bool = false


func _init() -> void:
	_ident_re = RegEx.create_from_string(IDENT_PATTERN)
	exclusive = false
	# PopupPanel auto-hides on focus loss by default; keep it that way so clicking
	# outside cancels naturally.
	_line_edit = LineEdit.new()
	_line_edit.custom_minimum_size = Vector2(220, 0)
	_line_edit.caret_blink = true
	add_child(_line_edit)
	_invalid_style = StyleBoxFlat.new()
	_invalid_style.bg_color = Color(0.35, 0.1, 0.1)
	_invalid_style.border_color = Color(0.9, 0.3, 0.3)
	_invalid_style.set_border_width_all(1)
	_invalid_style.set_corner_radius_all(2)
	_invalid_style.set_content_margin_all(4)
	_line_edit.text_submitted.connect(_on_submitted)
	_line_edit.text_changed.connect(_on_text_changed)
	_line_edit.gui_input.connect(_on_line_edit_input)
	popup_hide.connect(_on_popup_hide)


func open_for(initial_text: String, screen_pos: Vector2i) -> void:
	_line_edit.text = initial_text
	_confirmed_this_session = false
	_clear_invalid_style()
	popup(Rect2i(screen_pos, Vector2i(240, 32)))
	_line_edit.grab_focus()
	_line_edit.select_all()
	_line_edit.caret_column = initial_text.length()


func _on_submitted(text: String) -> void:
	if _ident_re != null and _ident_re.search(text) == null:
		_mark_invalid()
		return
	_confirmed_this_session = true
	hide()
	confirmed.emit(text)


func _on_text_changed(_text: String) -> void:
	_clear_invalid_style()


func _on_line_edit_input(event: InputEvent) -> void:
	if event is InputEventKey:
		var k := event as InputEventKey
		if k.pressed and not k.echo and k.keycode == KEY_ESCAPE:
			_line_edit.accept_event()
			hide()


func _on_popup_hide() -> void:
	if not _confirmed_this_session:
		cancelled.emit()


func _mark_invalid() -> void:
	_line_edit.add_theme_stylebox_override("normal", _invalid_style)
	_line_edit.add_theme_stylebox_override("focus", _invalid_style)


func _clear_invalid_style() -> void:
	_line_edit.remove_theme_stylebox_override("normal")
	_line_edit.remove_theme_stylebox_override("focus")
