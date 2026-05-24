@tool
extends RefCounted

# Pure helpers for the per-vertex "locked" flag persisted on PolyPlusArt
# resources. Lock state lives in `session.locked_verts` (Dictionary keyed
# by vertex index) and on the resource as a sorted PackedInt32Array.
#
# `toggle_locks` builds the full undo action; the do/undo callbacks bind
# to the session's `_apply_locked_state(arr)` method (kept on EditSession
# because EditorUndoRedoManager needs an instance to call back into).


static func is_locked(session: RefCounted, i: int) -> bool:
	return session.locked_verts.has(i)


static func has_any_unlocked_in(session: RefCounted, indices: PackedInt32Array) -> bool:
	for i in indices:
		if not session.locked_verts.has(i):
			return true
	return false


# Filters out locked indices from a vertex set. Used by drag-move, nudge,
# and the delete handler so locked verts stay put.
static func filter_out_locked(session: RefCounted, indices: PackedInt32Array) -> PackedInt32Array:
	if session.locked_verts.is_empty():
		return indices
	var out := PackedInt32Array()
	for i in indices:
		if not session.locked_verts.has(i):
			out.push_back(i)
	return out


# Toggle the lock state of every index in `indices`. If any are unlocked,
# this locks them all; otherwise it unlocks them all. One undo step.
static func toggle_locks(session: RefCounted, indices: PackedInt32Array) -> void:
	if not session.has_target() or indices.is_empty():
		return
	var locking := has_any_unlocked_in(session, indices)
	var new_locked: Dictionary = session.locked_verts.duplicate()
	for i in indices:
		if locking:
			new_locked[i] = true
		else:
			new_locked.erase(i)
	var new_arr := PackedInt32Array()
	for k in new_locked.keys():
		new_arr.push_back(k)
	new_arr.sort()
	var prev_arr := PackedInt32Array()
	for k in session.locked_verts.keys():
		prev_arr.push_back(k)
	prev_arr.sort()
	var action_name := "PolyPlus: Lock Vertices" if locking else "PolyPlus: Unlock Vertices"
	var ur: EditorUndoRedoManager = session.undo_redo
	ur.create_action(action_name)
	ur.add_do_property(session.edited_resource, "locked_verts", new_arr)
	ur.add_undo_property(session.edited_resource, "locked_verts", prev_arr)
	ur.add_do_method(session.edited_resource, "emit_changed")
	ur.add_undo_method(session.edited_resource, "emit_changed")
	ur.add_do_method(session, "_apply_locked_state", new_arr)
	ur.add_undo_method(session, "_apply_locked_state", prev_arr)
	# Forward the action name to the debug recorder via session's pending
	# slot; commit_action fires emit_changed → notify_polygon_mutated(""),
	# which would otherwise mislabel the snapshot as "(redo)".
	session._pending_action_name = action_name
	ur.commit_action()
