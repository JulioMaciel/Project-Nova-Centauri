@tool
extends RefCounted

# Marquee box-select state machine. Mirrors polygon_2d_plus_editor_plugin.cpp
# `_box_select_commit` and the marquee branches in _handle_mouse_*.
# 100% containment rule, additive when Shift is held.

const THRESHOLD := 3.0

enum State { IDLE, ARMED, DRAGGING }

var state: int = State.IDLE
var press_pos: Vector2 = Vector2.ZERO
var current_pos: Vector2 = Vector2.ZERO
var additive: bool = false
var base_selection: PackedInt32Array = PackedInt32Array()


func arm(pos: Vector2, p_additive: bool, base: PackedInt32Array) -> void:
	state = State.ARMED
	press_pos = pos
	current_pos = pos
	additive = p_additive
	base_selection = base.duplicate()


func update(pos: Vector2) -> bool:
	# Returns true if the marquee is now in DRAGGING state.
	if state == State.IDLE:
		return false
	current_pos = pos
	if state == State.ARMED and press_pos.distance_to(pos) >= THRESHOLD:
		state = State.DRAGGING
	return state == State.DRAGGING


func rect() -> Rect2:
	var a := press_pos
	var b := current_pos
	return Rect2(Vector2(min(a.x, b.x), min(a.y, b.y)), (a - b).abs())


func release() -> void:
	state = State.IDLE
	base_selection = PackedInt32Array()


func cancel() -> PackedInt32Array:
	# Returns the snapshot to restore.
	var snap := base_selection
	state = State.IDLE
	base_selection = PackedInt32Array()
	return snap


func is_dragging() -> bool:
	return state == State.DRAGGING


func is_armed_or_dragging() -> bool:
	return state != State.IDLE
