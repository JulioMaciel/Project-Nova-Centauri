@tool
extends RefCounted

# Drag-move state. Mirrors polygon_2d_plus_editor_plugin.cpp
# `_begin_drag_move` / `_apply_drag_move` / `_commit_drag_move`.

const THRESHOLD := 3.0

var active: bool = false
var press_screen: Vector2 = Vector2.ZERO
var current_screen: Vector2 = Vector2.ZERO
var original_pts: PackedVector2Array = PackedVector2Array()


func begin(pts: PackedVector2Array, screen_pos: Vector2) -> void:
	active = true
	press_screen = screen_pos
	current_screen = screen_pos
	original_pts = pts.duplicate()


func update(screen_pos: Vector2) -> void:
	current_screen = screen_pos


func end() -> void:
	active = false
	original_pts = PackedVector2Array()


func has_moved() -> bool:
	return press_screen.distance_to(current_screen) >= THRESHOLD
