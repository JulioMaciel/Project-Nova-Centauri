@tool
extends RefCounted

# Registry of action_id → keyboard binding, persisted as JSON under user://.
# Canvas dispatch calls match_event(event) to resolve to an action_id.

const Defaults := preload("res://addons/polygon_2d_plus/editor/shortcuts/defaults.gd")
const SAVE_PATH := "user://polygon_2d_plus_shortcuts.json"

signal bindings_changed

# bindings: action_id (String) → { "key": int, "mods": Array[String] }
var bindings: Dictionary = {}


func _init() -> void:
	_seed_from_defaults()
	_load_from_disk()


func _seed_from_defaults() -> void:
	bindings = {}
	for action_id in Defaults.DEFAULTS.keys():
		var d: Dictionary = Defaults.DEFAULTS[action_id]
		var mods_arr: Array = d.get("mods", []) as Array
		bindings[action_id] = {
			"key": int(d.get("key", KEY_NONE)),
			"mods": mods_arr.duplicate(),
		}


func _load_from_disk() -> void:
	if not FileAccess.file_exists(SAVE_PATH):
		return
	var f := FileAccess.open(SAVE_PATH, FileAccess.READ)
	if f == null:
		return
	var text := f.get_as_text()
	f.close()
	var json := JSON.new()
	if json.parse(text) != OK:
		return
	var data: Variant = json.data
	if not (data is Dictionary):
		return
	for action_id in (data as Dictionary).keys():
		if not bindings.has(action_id):
			continue  # unknown action_id (e.g. removed in newer plugin version)
		var v: Variant = data[action_id]
		if not (v is Dictionary):
			continue
		var entry: Dictionary = v as Dictionary
		var mods_in: Variant = entry.get("mods", [])
		var mods_arr: Array = mods_in if mods_in is Array else []
		bindings[action_id] = {
			"key": int(entry.get("key", KEY_NONE)),
			"mods": mods_arr.duplicate(),
		}


func _save_to_disk() -> void:
	var f := FileAccess.open(SAVE_PATH, FileAccess.WRITE)
	if f == null:
		push_warning("[PolyPlus] Could not write %s" % SAVE_PATH)
		return
	f.store_string(JSON.stringify(bindings, "  "))
	f.close()


func set_binding(action_id: String, key: int, mods: Array) -> void:
	if not bindings.has(action_id):
		return
	bindings[action_id] = {"key": key, "mods": mods.duplicate()}
	_save_to_disk()
	bindings_changed.emit()


func reset_binding(action_id: String) -> void:
	if not Defaults.DEFAULTS.has(action_id):
		return
	var d: Dictionary = Defaults.DEFAULTS[action_id]
	set_binding(action_id, int(d.key), d.mods as Array)


func reset_all() -> void:
	_seed_from_defaults()
	_save_to_disk()
	bindings_changed.emit()


# Clear a binding (KEY_NONE = unbound). describe() renders this as "(unset)".
func unbind(action_id: String) -> void:
	set_binding(action_id, KEY_NONE, [])


# Returns the OTHER action_id already bound to the given combo, or "" if none.
# Uses the same exact-match rule as match_event() so "same combo" means the
# same thing to dispatch and to the rebind UI.
func find_conflict(action_id: String, key: int, mods: Array) -> String:
	if key == KEY_NONE:
		return ""
	var want_ctrl: bool = mods.has("ctrl")
	var want_alt: bool = mods.has("alt")
	var want_shift: bool = mods.has("shift")
	for other_id in bindings.keys():
		if other_id == action_id:
			continue
		var b: Dictionary = bindings[other_id]
		if int(b.key) != key or int(b.key) == KEY_NONE:
			continue
		var other_mods: Array = b.mods
		if other_mods.has("ctrl") == want_ctrl \
				and other_mods.has("alt") == want_alt \
				and other_mods.has("shift") == want_shift:
			return other_id
	return ""


# Returns the action_id matching the InputEventKey, or "" if no match.
func match_event(event: InputEventKey) -> String:
	var key: int = event.keycode
	var ctrl: bool = event.ctrl_pressed
	var alt: bool = event.alt_pressed
	var shift: bool = event.shift_pressed
	for action_id in bindings.keys():
		var b: Dictionary = bindings[action_id]
		if int(b.key) != key or int(b.key) == KEY_NONE:
			continue
		var mods: Array = b.mods
		var want_ctrl: bool = mods.has("ctrl")
		var want_alt: bool = mods.has("alt")
		var want_shift: bool = mods.has("shift")
		if want_ctrl == ctrl and want_alt == alt and want_shift == shift:
			return action_id
	return ""


func describe(action_id: String) -> String:
	if not bindings.has(action_id):
		return "(unset)"
	var b: Dictionary = bindings[action_id]
	var key: int = int(b.key)
	if key == KEY_NONE:
		return "(unset)"
	var parts: Array = []
	var mods: Array = b.mods
	if mods.has("ctrl"):
		parts.append("Ctrl")
	if mods.has("alt"):
		parts.append("Alt")
	if mods.has("shift"):
		parts.append("Shift")
	parts.append(OS.get_keycode_string(key))
	return "+".join(parts)
