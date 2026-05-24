@tool
extends RefCounted

# Manages the two floating color-picker popups on the canvas:
#   - Live picker (Ctrl+MMB): opens a ColorPicker targeting the hovered
#     element; commits the color change to undo history on close.
#   - Ribbon picker (Alt+MMB): opens a ColorPicker bound to the session's
#     ribbon paint color.
#
# The canvas_view is responsible for hit-testing and passes the resolved
# hit index into open_live_picker. All popup lifecycle is handled here.

const PaintTools := preload("res://addons/polygon_2d_plus/editor/tools/paint_tools.gd")

signal redraw_needed

var _session: RefCounted

var _live_picker_panel: PopupPanel = null
var _live_picker_target: PackedInt32Array = PackedInt32Array()
var _live_picker_snapshot: PackedColorArray = PackedColorArray()
var _ribbon_picker_panel: PopupPanel = null


func bind_session(session: RefCounted) -> void:
	_session = session


# ---- Live picker (Ctrl+MMB) ---------------------------------------------

func open_live_picker(hit: int) -> void:
	if _session == null or not _session.has_target():
		return
	if _live_picker_panel != null:
		return  # already open
	var target: PackedInt32Array = PaintTools.resolve_paint_target(_session, hit)
	if target.is_empty():
		return
	var n: int = _session.current_polygon().size()
	# Materialise vertex_colors so live writes can index any vertex.
	var working: PackedColorArray = _session.current_vertex_colors().duplicate()
	if working.size() < n:
		var default_color: Color = _session.current_default_color()
		var extended := PackedColorArray()
		extended.resize(n)
		for i in n:
			extended[i] = working[i] if i < working.size() else default_color
		working = extended
		_session.write_vertex_colors_preview(working)
	_live_picker_target = target
	_live_picker_snapshot = working.duplicate()

	_live_picker_panel = PopupPanel.new()
	var picker := ColorPicker.new()
	picker.color = working[target[0]] if target[0] < working.size() else _session.current_default_color()
	picker.color_changed.connect(_on_live_picker_color_changed)
	_live_picker_panel.add_child(picker)
	EditorInterface.get_base_control().add_child(_live_picker_panel)
	_live_picker_panel.popup_hide.connect(close_live_picker)
	_live_picker_panel.popup(Rect2i(DisplayServer.mouse_get_position(), Vector2i(280, 380)))


func _on_live_picker_color_changed(c: Color) -> void:
	if _session == null or not _session.has_target():
		return
	var colors: PackedColorArray = _session.current_vertex_colors().duplicate()
	for i in _live_picker_target:
		if i >= 0 and i < colors.size():
			colors[i] = c
	_session.write_vertex_colors_preview(colors)
	redraw_needed.emit()


func close_live_picker() -> void:
	if _live_picker_panel == null:
		return
	if _session != null and _session.has_target():
		var current: PackedColorArray = _session.current_vertex_colors()
		if current != _live_picker_snapshot:
			var ur: EditorUndoRedoManager = _session.undo_redo
			var action_name := "PolyPlus: Paint Vertex Colors (Picker)"
			ur.create_action(action_name)
			_session.stage_vertex_colors_change(ur, current, _live_picker_snapshot)
			ur.commit_action()
			_session.notify_polygon_mutated(action_name)
	_live_picker_panel.queue_free()
	_live_picker_panel = null
	_live_picker_target = PackedInt32Array()
	_live_picker_snapshot = PackedColorArray()


# ---- Ribbon picker (Alt+MMB) --------------------------------------------

func open_ribbon_picker() -> void:
	if _session == null:
		return
	if _ribbon_picker_panel != null:
		return
	_ribbon_picker_panel = PopupPanel.new()
	var picker := ColorPicker.new()
	picker.color = _session.paint_color
	picker.color_changed.connect(_session.set_paint_color)
	_ribbon_picker_panel.add_child(picker)
	EditorInterface.get_base_control().add_child(_ribbon_picker_panel)
	_ribbon_picker_panel.popup_hide.connect(close_ribbon_picker)
	_ribbon_picker_panel.popup(Rect2i(DisplayServer.mouse_get_position(), Vector2i(280, 380)))


func close_ribbon_picker() -> void:
	if _ribbon_picker_panel == null:
		return
	_ribbon_picker_panel.queue_free()
	_ribbon_picker_panel = null
