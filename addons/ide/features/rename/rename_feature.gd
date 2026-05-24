@tool
extends RefCounted

const RenameEngine := preload("res://addons/ide/features/rename/rename_engine.gd")
const RenamePopup := preload("res://addons/ide/features/rename/rename_popup.gd")
const IDENT_RE_SRC := "[A-Za-z_][A-Za-z0-9_]*"

var _plugin: EditorPlugin
var _popup: PopupPanel
var _ident_re: RegEx
var _pending_old_name: String = ""
var _pending_source_path: String = ""


func setup(plugin: EditorPlugin) -> void:
	_plugin = plugin
	_ident_re = RegEx.create_from_string(IDENT_RE_SRC)
	_popup = RenamePopup.new()
	_popup.confirmed.connect(_on_popup_confirmed)
	_popup.cancelled.connect(_on_popup_cancelled)
	EditorInterface.get_base_control().add_child(_popup)


func teardown() -> void:
	if _popup:
		if _popup.confirmed.is_connected(_on_popup_confirmed):
			_popup.confirmed.disconnect(_on_popup_confirmed)
		if _popup.cancelled.is_connected(_on_popup_cancelled):
			_popup.cancelled.disconnect(_on_popup_cancelled)
		_popup.queue_free()
		_popup = null
	_plugin = null


func handle_shortcut(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if not key.pressed or key.echo:
		return
	if key.keycode != KEY_F2:
		return
	if key.ctrl_pressed or key.shift_pressed or key.alt_pressed or key.meta_pressed:
		return

	var code_edit := _find_focused_code_edit()
	if code_edit == null:
		return

	var word := _word_at_caret(code_edit)
	if word.is_empty():
		return

	var script: Script = EditorInterface.get_script_editor().get_current_script()
	if script == null:
		return

	_plugin.get_viewport().set_input_as_handled()
	_pending_old_name = word["text"]
	_pending_source_path = script.resource_path
	var caret_local: Vector2 = code_edit.get_caret_draw_pos()
	var screen_pos := Vector2i(code_edit.get_screen_position() + caret_local + Vector2(0, code_edit.get_line_height()))
	_popup.open_for(_pending_old_name, screen_pos)


func _on_popup_confirmed(new_name: String) -> void:
	var old_name := _pending_old_name
	var source_path := _pending_source_path
	_pending_old_name = ""
	_pending_source_path = ""
	if old_name.is_empty() or new_name.is_empty() or new_name == old_name:
		return
	RenameEngine.rename(old_name, new_name, source_path)


func _on_popup_cancelled() -> void:
	_pending_old_name = ""
	_pending_source_path = ""


func _find_focused_code_edit() -> CodeEdit:
	var script_editor := EditorInterface.get_script_editor()
	if script_editor == null:
		return null
	var current := script_editor.get_current_editor()
	if current == null:
		return null
	var ce := _find_code_edit_recursive(current)
	if ce != null and ce.has_focus():
		return ce
	return null


func _find_code_edit_recursive(node: Node) -> CodeEdit:
	if node is CodeEdit:
		return node
	for child in node.get_children():
		var found := _find_code_edit_recursive(child)
		if found:
			return found
	return null


func _word_at_caret(code: CodeEdit) -> Dictionary:
	var line_idx := code.get_caret_line()
	var col := code.get_caret_column()
	var line := code.get_line(line_idx)
	if line.is_empty():
		return {}
	for m in _ident_re.search_all(line):
		var start := m.get_start()
		var end := m.get_end()
		if col >= start and col <= end:
			# Reject pure numeric "identifiers" — regex already requires [A-Za-z_] first char.
			return {"text": m.get_string(), "line": line_idx, "start": start, "end": end}
	return {}
