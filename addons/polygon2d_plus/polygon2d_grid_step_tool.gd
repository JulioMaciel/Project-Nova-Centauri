@tool
extends RefCounted

const STEP_KEYS := {
	KEY_1: 1,
	KEY_2: 2,
	KEY_3: 4,
	KEY_4: 8,
	KEY_5: 16,
}

var current_step: int = 1


func handle_input(event: InputEvent) -> bool:
	if not (event is InputEventKey):
		return false
	var ke := event as InputEventKey
	if not ke.pressed or ke.echo:
		return false
	if ke.alt_pressed or ke.ctrl_pressed or ke.shift_pressed or ke.meta_pressed:
		return false
	if not STEP_KEYS.has(ke.keycode):
		return false
	var step: int = STEP_KEYS[ke.keycode]
	_set_grid_step(step)
	current_step = step
	return true


func cleanup() -> void:
	pass


static func _set_grid_step(step: int) -> void:
	var cie := _find_canvas_item_editor()
	if cie == null:
		push_warning("Polygon2D Plus: CanvasItemEditor not found; cannot set Grid Step.")
		return
	var snap_dialog: Window = _find_node_by_class(cie, "SnapDialog") as Window
	if snap_dialog == null:
		push_warning("Polygon2D Plus: SnapDialog not found.")
		return
	var snap_popup: PopupMenu = _find_snap_config_popup(cie)
	if snap_popup == null:
		push_warning("Polygon2D Plus: snap config PopupMenu not found.")
		return
	var configure_id: int = _find_configure_snap_id(snap_popup)
	if configure_id == -1:
		push_warning("Polygon2D Plus: 'Configure Snap' menu item not found.")
		return

	# Trigger SNAP_CONFIGURE so CanvasItemEditor::_popup_callback calls
	# SnapDialog::set_fields(), populating its SpinBoxes from the current state.
	# We hide the dialog immediately so the user does not see a flash.
	snap_dialog.about_to_popup.connect(snap_dialog.hide, CONNECT_ONE_SHOT)
	snap_popup.id_pressed.emit(configure_id)
	if snap_dialog.visible:
		snap_dialog.hide()

	var spinboxes: Array[SpinBox] = []
	_collect_spinboxes(snap_dialog, spinboxes)
	# Layout: [grid_offset_x, grid_offset_y, grid_step_x, grid_step_y, ...]
	if spinboxes.size() < 4:
		push_warning("Polygon2D Plus: SnapDialog spinbox layout unexpected (%d found)." % spinboxes.size())
		return
	spinboxes[2].value = float(step)
	spinboxes[3].value = float(step)

	# CanvasItemEditor::_snap_changed is connected to confirmed and reads
	# all six fields back from the (now synced + grid-step-overridden) SpinBoxes.
	snap_dialog.confirmed.emit()


static func _find_snap_config_popup(cie: Node) -> PopupMenu:
	var stack: Array[Node] = [cie]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		if node is PopupMenu and _find_configure_snap_id(node) != -1:
			return node
		for c in node.get_children(true):
			stack.append(c)
	return null


static func _find_configure_snap_id(popup: PopupMenu) -> int:
	for i in popup.item_count:
		if _item_matches_configure_snap(popup, i):
			return popup.get_item_id(i)
	return -1


static func _item_matches_configure_snap(popup: PopupMenu, i: int) -> bool:
	var text: String = popup.get_item_text(i)
	if text.findn("configure snap") != -1:
		return true
	var sc: Shortcut = popup.get_item_shortcut(i)
	if sc != null and sc.resource_name.findn("configure snap") != -1:
		return true
	return false


static func _collect_spinboxes(node: Node, out: Array[SpinBox]) -> void:
	for c in node.get_children(true):
		if c is SpinBox:
			out.append(c)
		else:
			_collect_spinboxes(c, out)


static func _find_canvas_item_editor() -> Node:
	return _find_node_by_class(EditorInterface.get_base_control(), "CanvasItemEditor")


static func _find_node_by_class(root: Node, class_str: String) -> Node:
	if root == null:
		return null
	if root.get_class() == class_str:
		return root
	for c in root.get_children(true):
		var found := _find_node_by_class(c, class_str)
		if found != null:
			return found
	return null
