@tool
extends RefCounted

const LOG_PREFIX := "[IDE/Rename]"
const SCANNED_EXTENSIONS := ["gd", "tscn", "tres", "md", "txt"]
const SKIP_DIRS := ["addons/ide", ".godot", ".git"]


static func rename(old_name: String, new_name: String, source_path: String) -> void:
	if old_name.is_empty() or new_name.is_empty() or old_name == new_name:
		return

	var word_re := RegEx.create_from_string("\\b" + _escape_regex(old_name) + "\\b")
	if word_re == null:
		push_error("%s failed to compile regex for '%s'" % [LOG_PREFIX, old_name])
		return

	var files: Array[String] = []
	_collect_files("res://", files)

	var changed: Array[String] = []
	for path in files:
		if _rewrite_file(path, word_re, new_name):
			changed.append(path)

	var renamed_source := ""
	if not source_path.is_empty() and FileAccess.file_exists(source_path):
		renamed_source = _maybe_rename_source_file(source_path, old_name, new_name)

	var fs := EditorInterface.get_resource_filesystem()
	if fs:
		for p in changed:
			fs.update_file(p)
		if not renamed_source.is_empty():
			fs.update_file(renamed_source)
		fs.scan()

	var script_editor := EditorInterface.get_script_editor()
	if script_editor:
		script_editor.call_deferred("reload_scripts")

	print("%s renamed '%s' -> '%s' across %d file(s)%s" % [
		LOG_PREFIX, old_name, new_name, changed.size(),
		"" if renamed_source.is_empty() else " (source file -> %s)" % renamed_source,
	])


static func _collect_files(root: String, out: Array[String]) -> void:
	var da := DirAccess.open(root)
	if da == null:
		return
	da.list_dir_begin()
	var entry := da.get_next()
	while entry != "":
		if entry == "." or entry == "..":
			entry = da.get_next()
			continue
		var full := root if root.ends_with("/") else root + "/"
		full = full + entry
		if da.current_is_dir():
			if not _is_skipped_dir(full):
				_collect_files(full, out)
		else:
			var ext := entry.get_extension().to_lower()
			if SCANNED_EXTENSIONS.has(ext):
				out.append(full)
		entry = da.get_next()
	da.list_dir_end()


static func _is_skipped_dir(path: String) -> bool:
	var rel := path.trim_prefix("res://")
	for skip in SKIP_DIRS:
		if rel == skip or rel.begins_with(skip + "/"):
			return true
	return false


static func _rewrite_file(path: String, word_re: RegEx, new_name: String) -> bool:
	var content := FileAccess.get_file_as_string(path)
	if content.is_empty() and not FileAccess.file_exists(path):
		return false
	var updated := word_re.sub(content, new_name, true)
	if updated == content:
		return false
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("%s could not open %s for writing (err %d)" % [LOG_PREFIX, path, FileAccess.get_open_error()])
		return false
	f.store_string(updated)
	f.close()
	return true


static func _maybe_rename_source_file(source_path: String, old_name: String, new_name: String) -> String:
	if source_path.get_extension().to_lower() != "gd":
		return ""
	var stem := source_path.get_file().get_basename()
	if stem != old_name:
		return ""
	var content := FileAccess.get_file_as_string(source_path)
	var class_re := RegEx.create_from_string("(?m)^\\s*class_name\\s+" + _escape_regex(new_name) + "\\b")
	if class_re == null or class_re.search(content) == null:
		return ""
	var new_path := source_path.get_base_dir() + "/" + new_name + ".gd"
	if FileAccess.file_exists(new_path):
		push_warning("%s cannot rename %s -> %s: destination exists" % [LOG_PREFIX, source_path, new_path])
		return ""
	var err := DirAccess.rename_absolute(source_path, new_path)
	if err != OK:
		push_error("%s rename %s -> %s failed (err %d)" % [LOG_PREFIX, source_path, new_path, err])
		return ""
	# Also rename the .uid sidecar if present (Godot 4.4+).
	var uid_old := source_path + ".uid"
	if FileAccess.file_exists(uid_old):
		DirAccess.rename_absolute(uid_old, new_path + ".uid")
	return new_path


static func _escape_regex(s: String) -> String:
	var specials := "\\.^$|()[]{}*+?"
	var out := ""
	for i in s.length():
		var c := s[i]
		if specials.contains(c):
			out += "\\" + c
		else:
			out += c
	return out
