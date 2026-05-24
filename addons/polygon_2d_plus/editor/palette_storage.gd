@tool
extends RefCounted

# Persistence helpers for the recent-colour palette. Reads and writes a JSON
# file at the given path. Stateless — callers own the Array[Color] and pass
# it in on every save.


static func load_from_disk(path: String) -> Array[Color]:
	var result: Array[Color] = []
	if not FileAccess.file_exists(path):
		return result
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return result
	var text := f.get_as_text()
	f.close()
	var json := JSON.new()
	if json.parse(text) != OK:
		return result
	var data: Variant = json.data
	if not (data is Dictionary):
		return result
	var arr_in: Variant = (data as Dictionary).get("recent", [])
	if not (arr_in is Array):
		return result
	for item in arr_in as Array:
		if item is String:
			result.append(Color(item))
	return result


static func save_to_disk(path: String, colors: Array[Color]) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return
	var arr: Array = []
	for c in colors:
		arr.append(c.to_html(true))
	f.store_string(JSON.stringify({"recent": arr}, "  "))
	f.close()
