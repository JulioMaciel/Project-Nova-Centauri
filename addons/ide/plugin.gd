@tool
extends EditorPlugin

const RenameFeature := preload("res://addons/ide/features/rename/rename_feature.gd")

var _rename: RenameFeature


func _enter_tree() -> void:
	_rename = RenameFeature.new()
	_rename.setup(self)


func _exit_tree() -> void:
	if _rename:
		_rename.teardown()
		_rename = null


func _shortcut_input(event: InputEvent) -> void:
	if _rename:
		_rename.handle_shortcut(event)
