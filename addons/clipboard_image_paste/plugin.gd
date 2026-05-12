@tool
extends EditorPlugin

const SAVE_DIR := "res://art/clipboard"
const LOG_PREFIX := "[ClipboardImagePaste]"

var _pending_path := ""


func _enter_tree() -> void:
	print("%s plugin enabled" % LOG_PREFIX)
	var fs := EditorInterface.get_resource_filesystem()
	if fs and not fs.resources_reimported.is_connected(_on_resources_reimported):
		fs.resources_reimported.connect(_on_resources_reimported)


func _exit_tree() -> void:
	var fs := EditorInterface.get_resource_filesystem()
	if fs and fs.resources_reimported.is_connected(_on_resources_reimported):
		fs.resources_reimported.disconnect(_on_resources_reimported)


func _shortcut_input(event: InputEvent) -> void:
	_try_handle_paste(event, "_shortcut_input")


func _unhandled_key_input(event: InputEvent) -> void:
	_try_handle_paste(event, "_unhandled_key_input")


func _try_handle_paste(event: InputEvent, source: String) -> void:
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if not key.pressed or key.echo:
		return
	if key.keycode != KEY_V or not key.ctrl_pressed:
		return

	var active := _active_screen_name()
	print("%s Ctrl+V seen via %s (active screen: '%s')" % [LOG_PREFIX, source, active])

	if active != "2D" and active != "3D":
		print("%s skipping: not in 2D/3D screen" % LOG_PREFIX)
		return


	var has_image := DisplayServer.clipboard_has_image()
	print("%s clipboard_has_image=%s" % [LOG_PREFIX, str(has_image)])
	if not has_image:
		return

	var img: Image = DisplayServer.clipboard_get_image()
	if img == null or img.is_empty():
		push_warning("%s clipboard image was empty." % LOG_PREFIX)
		return

	get_viewport().set_input_as_handled()
	print("%s pasting %dx%d image" % [LOG_PREFIX, img.get_width(), img.get_height()])
	_paste_image(img)


func _active_screen_name() -> String:
	var main_screen := EditorInterface.get_editor_main_screen()
	if main_screen == null:
		return ""
	for child in main_screen.get_children():
		if child is Control and (child as Control).visible:
			var cls := child.get_class()
			if cls == "CanvasItemEditor":
				return "2D"
			if cls == "Node3DEditor":
				return "3D"
			return cls
	return ""


func _paste_image(img: Image) -> void:
	if not DirAccess.dir_exists_absolute(SAVE_DIR):
		var dir_err := DirAccess.make_dir_recursive_absolute(SAVE_DIR)
		if dir_err != OK:
			push_error("%s could not create %s (%d)." % [LOG_PREFIX, SAVE_DIR, dir_err])
			return

	var save_path := _unique_save_path()
	var save_err := img.save_png(save_path)
	if save_err != OK:
		push_error("%s save_png failed (%d) for %s." % [LOG_PREFIX, save_err, save_path])
		return

	print("%s saved %s" % [LOG_PREFIX, save_path])
	_pending_path = save_path
	var fs := EditorInterface.get_resource_filesystem()
	fs.update_file(save_path)
	fs.scan()


func _unique_save_path() -> String:
	var d := Time.get_datetime_dict_from_system()
	var base := "clipboard_%04d%02d%02d_%02d%02d%02d" % [d.year, d.month, d.day, d.hour, d.minute, d.second]
	var path := "%s/%s.png" % [SAVE_DIR, base]
	var idx := 1
	while FileAccess.file_exists(path):
		path = "%s/%s_%d.png" % [SAVE_DIR, base, idx]
		idx += 1
	return path


func _on_resources_reimported(resources: PackedStringArray) -> void:
	if _pending_path.is_empty():
		return
	if not resources.has(_pending_path):
		return
	var path := _pending_path
	_pending_path = ""
	print("%s reimport finished for %s; inserting node" % [LOG_PREFIX, path])
	_insert_node_for_texture(path)


func _insert_node_for_texture(path: String) -> void:
	var tex: Texture2D = load(path) as Texture2D
	if tex == null:
		push_error("%s failed to load %s as Texture2D." % [LOG_PREFIX, path])
		return

	var scene_root: Node = EditorInterface.get_edited_scene_root()
	if scene_root == null:
		push_warning("%s no edited scene; image saved at %s but not inserted." % [LOG_PREFIX, path])
		return

	var selection := EditorInterface.get_selection().get_selected_nodes()
	var parent: Node = scene_root
	if not selection.is_empty() and selection[0] is Node:
		parent = selection[0]

	var new_node: Node = _build_node_for(tex, parent, scene_root)
	new_node.name = path.get_file().get_basename()

	var ur := get_undo_redo()
	ur.create_action("Paste Clipboard Image")
	ur.add_do_method(parent, "add_child", new_node)
	ur.add_do_method(new_node, "set_owner", scene_root)
	ur.add_do_reference(new_node)
	ur.add_undo_method(parent, "remove_child", new_node)
	ur.commit_action()

	EditorInterface.get_selection().clear()
	EditorInterface.get_selection().add_node(new_node)
	EditorInterface.edit_node(new_node)
	print("%s inserted %s under %s" % [LOG_PREFIX, new_node.get_class(), parent.name])


static func _build_node_for(tex: Texture2D, parent: Node, scene_root: Node) -> Node:
	if parent is Control or scene_root is Control:
		var tr := TextureRect.new()
		tr.texture = tex
		return tr
	if parent is Node3D or scene_root is Node3D:
		var s3 := Sprite3D.new()
		s3.texture = tex
		return s3
	var s2 := Sprite2D.new()
	s2.texture = tex
	return s2
