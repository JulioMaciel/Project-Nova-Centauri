@tool
extends RefCounted

# Append-only JSONL recorder for the PolyPlus editor. While recording, the
# full PolyPlusArt state (polygon / vertex_colors / uv / blender_layer /
# blender_layer_groups / blender_layer_names / locked_verts / frame_size /
# mirror_*) is snapshotted on:
#   - start (one "(initial)" line)
#   - every committed user action (HINT_POLYGON_MUTATED), labeled with the
#     action_name passed to notify_polygon_mutated. Resource-level toggles
#     (mirror / lock set / frame size) thread their action name through
#     EditSession._pending_action_name so they get the real label rather
#     than the bridge's empty name.
#   - undo / redo replays come in via Resource.changed with empty
#     action_name; labeled "(undo)" / "(redo)" based on the UndoRedo
#     version delta.
#
# Hover / mode / snap / preview / paint-color / recent-colors events are not
# recorded — they don't change persisted art. Two non-mutating events ARE logged
# as lightweight "interaction" lines (no art payload): LMB presses (via
# EditSession.debug_log_interaction from canvas_view) and active-layer switches
# (HINT_ACTIVE_LAYER) — both are key context for selection bugs.
#
# Defensive shut-offs (stop() with a reason line written before close):
#   - art swap (EditSession.set_resource called while recording)
#   - art cleared (set_resource(null))
#   - file size cap (50 MB) reached
#   - plugin teardown
#
# File path: user://polygon_2d_plus_debug/<timestamp>_<art_name>.jsonl

const DEBUG_DIR := "res://addons/polygon_2d_plus/debug_logs"
const MAX_FILE_SIZE := 50 * 1024 * 1024  # 50 MB safety cap

signal recording_stopped(reason: String)

var _session: RefCounted = null
var _file: FileAccess = null
var _path: String = ""
var _recorded_art: Resource = null
var _last_version: int = 0
var _undo_redo_obj: UndoRedo = null
var _stopping: bool = false


func is_recording() -> bool:
	return _file != null


func get_path() -> String:
	return _path


# Open a fresh JSONL file for `session.edited_resource` and start recording.
# Returns false (with a push_warning) if no target is loaded or the file
# can't be opened — callers should reflect that in the toggle UI.
func start(session: RefCounted) -> bool:
	if is_recording():
		return true
	if session == null or not session.has_target():
		push_warning("[PolyPlus] Debug Mode: load a PolyPlusArt first.")
		return false
	_session = session
	_recorded_art = session.edited_resource
	if not DirAccess.dir_exists_absolute(DEBUG_DIR):
		var err: int = DirAccess.make_dir_recursive_absolute(DEBUG_DIR)
		if err != OK:
			push_error("[PolyPlus] Debug Mode failed to create %s (err=%d)" % [DEBUG_DIR, err])
			_session = null
			_recorded_art = null
			return false
	var ts := Time.get_datetime_string_from_system(false, true).replace(":", "-").replace(" ", "_")
	var art_name := _safe_art_name(_recorded_art)
	_path = "%s/%s_%s.jsonl" % [DEBUG_DIR, ts, art_name]
	_file = FileAccess.open(_path, FileAccess.WRITE)
	if _file == null:
		push_error("[PolyPlus] Debug Mode failed to open %s" % _path)
		_session = null
		_recorded_art = null
		return false
	_undo_redo_obj = _resolve_undo_redo(_recorded_art)
	_last_version = _undo_redo_obj.get_version() if _undo_redo_obj != null else 0
	_write_entry(_build_header(art_name))
	_write_snapshot("(initial)")
	if not _session.state_changed.is_connected(_on_state_changed):
		_session.state_changed.connect(_on_state_changed)
	print("[PolyPlus] Debug recording started → %s" % ProjectSettings.globalize_path(_path))
	return true


func stop(reason: String = "user_toggle") -> void:
	if _stopping or not is_recording():
		return
	_stopping = true
	if _session != null and _session.state_changed.is_connected(_on_state_changed):
		_session.state_changed.disconnect(_on_state_changed)
	_write_entry({"event": "stopped", "reason": reason})
	_file.flush()
	_file.close()
	_file = null
	var final_path := _path
	_session = null
	_recorded_art = null
	_undo_redo_obj = null
	_stopping = false
	print("[PolyPlus] Debug recording stopped (%s) → %s" % [
		reason, ProjectSettings.globalize_path(final_path)
	])
	recording_stopped.emit(reason)


# Called from EditSession.set_resource before the actual swap, so the
# recorded art is still the source of truth for the final snapshot/stop
# entry. New target null OR a different art both stop the recording.
func notify_resource_swap(new_art: Resource) -> void:
	if not is_recording():
		return
	if new_art == null:
		stop("resource_cleared")
	elif new_art != _recorded_art:
		stop("resource_swap")


func _on_state_changed(hint: StringName) -> void:
	if _file == null:
		return
	# Mirror Mode commits a MERGE_ALL follow-up action from inside the user's
	# notify_polygon_mutated, which re-enters notify via Resource.changed
	# with empty action_name. That re-entry would record a phantom "(redo)"
	# snapshot for what is really just the symmetry-sync of the same step.
	# Skip those — the user-facing snapshot was already written above.
	if _session != null and _session._mirror_normalize_in_progress:
		return
	# Resource-level setters (set_mirror_enabled / set_mirror_axis_x /
	# set_frame_size / toggle_locks) commit via add_do_property +
	# emit_changed, which loops back through notify_polygon_mutated and
	# fires HINT_POLYGON_MUTATED with the pending action_name. So we only
	# need to listen here — HINT_MIRROR / HINT_LOCKED / HINT_FRAME_SIZE
	# would just duplicate the snapshot.
	if hint == &"polygon_mutated":
		_record_mutation()
	elif hint == &"active_layer":
		# Active-layer switches don't mutate the art (no snapshot), but they're
		# essential context for selection bugs — log them as interactions.
		log_interaction("active_layer", {
			"active_layer_index": _session.active_layer_index,
			"edit_mode": _session.edit_mode,
		})


# Append a lightweight, non-snapshot interaction line (LMB press, layer switch,
# etc.). Unlike snapshots these don't carry the full art — just the fields the
# caller passes plus an "interaction" event tag.
func log_interaction(kind: String, data: Dictionary) -> void:
	if _file == null:
		return
	var entry: Dictionary = {"event": "interaction", "kind": kind}
	entry.merge(data)
	_write_entry(entry)


func _record_mutation() -> void:
	var label: String = ""
	if _session != null:
		label = String(_session.last_action_name)
	if label == "":
		# Empty name = undo/redo replay routed through Resource.changed →
		# _on_edited_resource_changed → notify_polygon_mutated(""). Use the
		# UndoRedo version delta to label direction.
		if _undo_redo_obj != null:
			var ver := _undo_redo_obj.get_version()
			if ver < _last_version:
				label = "(undo)"
			elif ver > _last_version:
				label = "(redo)"
			else:
				label = "(replay)"
			_last_version = ver
		else:
			label = "(replay)"
	else:
		if _undo_redo_obj != null:
			_last_version = _undo_redo_obj.get_version()
	_write_snapshot(label)


func _write_snapshot(action_label: String) -> void:
	if _recorded_art == null:
		return
	_write_entry({
		"event": "snapshot",
		"action": action_label,
		"art": _serialize_art(_recorded_art),
		"session": _serialize_session_context(),
	})


# Minimal session-side context that helps bug reproduction without bloat:
# what the user was looking at when the action committed.
func _serialize_session_context() -> Dictionary:
	if _session == null:
		return {}
	return {
		"edit_mode": _session.edit_mode,
		"active_layer_index": _session.active_layer_index,
		"selected_vertices": Array(_session.selected_vertices),
		"selected_edges": Array(_session.selected_edges),
		"selected_faces": Array(_session.selected_faces),
	}


func _build_header(art_name: String) -> Dictionary:
	return {
		"event": "header",
		"format": "polygon_2d_plus_debug_log/v1",
		"timestamp": Time.get_datetime_string_from_system(true),
		"art_path": _recorded_art.resource_path,
		"art_name": art_name,
		"produced_by": "addons/polygon_2d_plus (Godot editor addon) — debug_recorder.gd",
		"purpose": "Captures every committed user action in the PolyPlus editor as a full PolyPlusArt snapshot, so an AI agent can reproduce a bug the user observed without further explanation.",
		"how_to_read": "JSONL — one JSON object per line. The user toggled Debug Mode on, performed a sequence of actions ending with the bug symptom, then toggled off. Walk the snapshots in order; each one is the FULL art state AFTER the action ran. Diff consecutive 'art' fields to see what each action changed. The bug-causing transition is almost always in the last 1-3 snapshots. The action_name on each snapshot maps directly to a notify_polygon_mutated call in the addon's source — grep for it to find the code path.",
		"action_labels": {
			"(initial)": "Starting state before the user did anything in this recording.",
			"(undo)": "EditorUndoRedoManager undo — version went down vs previous snapshot.",
			"(redo)": "EditorUndoRedoManager redo — version went up vs previous snapshot.",
			"(replay)": "Resource.changed re-entry without a version change. Usually a same-state re-emit.",
			"PolyPlus: <name>": "Real user action; the string is the action_name from create_action / notify_polygon_mutated. Examples: 'PolyPlus: Drag Move', 'PolyPlus: Paint', 'PolyPlus: Toggle Mirror Mode'.",
		},
		"art_schema": {
			"polygon": "Array of [x, y] — the vertex bag. Index into this array via the layer entries below.",
			"vertex_colors": "Array of [r, g, b, a] — one per vertex, parallel to polygon.",
			"uv": "Array of [u, v] — one per vertex, parallel to polygon.",
			"blender_layer": "Array of [vi, vj, vk] — each entry is one 3-vertex triangle.",
			"blender_layer_groups": "Array of ints parallel to blender_layer — the named-layer group index each triangle belongs to.",
			"blender_layer_names": "Array of strings — display name for each group (index into blender_layer_groups).",
			"locked_verts": "Array of vertex indices pinned by the user (immune to drag/nudge/delete).",
			"frame_size": "Authoring frame edge length in pixels (square).",
			"mirror_enabled": "If true, the right half of the frame is an auto-mirror of the left.",
			"mirror_axis_x": "X coordinate of the mirror axis (in frame-local px).",
			"vertex_pairs": "Flat [a0, b0, a1, b1, ...] move-together vertex pairs (indices into polygon, each a < b). Ops that rewrite vertex indices must remap these; a stale entry pointing past the polygon bounds is the signature of a missed remap.",
		},
		"session_schema": {
			"edit_mode": "0 = vertex, 1 = edge, 2 = face — the editor's current selection mode.",
			"active_layer_index": "0-based index of the active named layer group (blender_layer_groups). -2147483648 = NO_LAYER_HOVER sentinel.",
			"selected_vertices/edges/faces": "Indices in the active mode's element list. Selection set the user had at commit time.",
		},
		"events": {
			"header": "This object — exactly one, first line.",
			"snapshot": "A captured state. Fields: action (string), art (dict matching art_schema), session (dict matching session_schema).",
			"interaction": "A non-mutating user interaction that leaves no art snapshot (clicks, layer switches). Fields: kind + kind-specific data. kind='lmb_press': edit_mode, active_layer_index, screen [x,y], world [x,y], hit_any_layer (hit index ignoring layers, -1 if none), hit_any_owner_layer (which layer owned that hit), hit_active_only (hit index restricted to the active layer; this is what actually gets selected, -1 if none), active_layer_verts (the active layer's vertex indices), outcome ('select' or 'marquee_or_clear'). kind='active_layer': active_layer_index, edit_mode. To debug a 'click selected nothing' report: find the lmb_press; if hit_active_only is -1 but hit_any_layer >= 0, the cursor was over hit_any_owner_layer, not the active layer.",
			"stopped": "Last line of a clean recording. Fields: reason — one of 'user_toggle', 'resource_swap', 'resource_cleared', 'size_cap'.",
		},
	}


func _serialize_art(art: Resource) -> Dictionary:
	return {
		"polygon": _v2_pairs(art.polygon),
		"vertex_colors": _color_quads(art.vertex_colors),
		"uv": _v2_pairs(art.uv),
		"blender_layer": _packed_int_arrays(art.blender_layer),
		"blender_layer_groups": Array(art.blender_layer_groups),
		"blender_layer_names": Array(art.blender_layer_names),
		"locked_verts": Array(art.locked_verts),
		"frame_size": int(art.frame_size),
		"mirror_enabled": art.mirror_enabled,
		"mirror_axis_x": _sf(art.mirror_axis_x),
		"vertex_pairs": Array(art.vertex_pairs),
	}


static func _v2_pairs(arr: PackedVector2Array) -> Array:
	var out: Array = []
	out.resize(arr.size())
	for i in arr.size():
		var v := arr[i]
		out[i] = [_sf(v.x), _sf(v.y)]
	return out


static func _color_quads(arr: PackedColorArray) -> Array:
	var out: Array = []
	out.resize(arr.size())
	for i in arr.size():
		var c := arr[i]
		out[i] = [_sf(c.r), _sf(c.g), _sf(c.b), _sf(c.a)]
	return out


# Replace NaN/Inf with 0.0 so JSON.stringify never encounters non-finite floats.
static func _sf(v: float) -> float:
	return v if is_finite(v) else 0.0


static func _packed_int_arrays(arr: Array) -> Array:
	var out: Array = []
	out.resize(arr.size())
	for i in arr.size():
		out[i] = Array(arr[i])
	return out


func _write_entry(d: Dictionary) -> void:
	if _file == null:
		return
	_file.store_line(JSON.stringify(d))
	if _file.get_length() > MAX_FILE_SIZE:
		stop("size_cap")
		return
	_file.flush()


static func _safe_art_name(art: Resource) -> String:
	var rp: String = art.resource_path if art != null else ""
	if rp == "":
		return "unsaved"
	var base := rp.get_file().get_basename()
	var safe := ""
	for c in base:
		if (c >= "a" and c <= "z") or (c >= "A" and c <= "Z") or (c >= "0" and c <= "9") or c == "_" or c == "-":
			safe += c
		else:
			safe += "_"
	return safe if safe != "" else "unsaved"


func _resolve_undo_redo(art: Resource) -> UndoRedo:
	if _session == null or _session.undo_redo == null or art == null:
		return null
	var hid: int = _session.undo_redo.get_object_history_id(art)
	return _session.undo_redo.get_history_undo_redo(hid)
