@tool
extends RefCounted

# Pure static helpers that translate "I want to change <field> of a PolyPlusArt
# resource" into the UndoRedo add_do_/add_undo_ calls that the
# editor needs. Splits the resource-schema mechanics (which fields exist,
# how blender_layer vs polygon_layers split out, when to emit_changed) out
# of EditSession so the session is purely about live state + dispatch.
#
# `write_*_preview` functions skip undo entirely — used by drag/preview
# loops where the commit at release goes through the normal stage_*
# pipeline. All staging helpers add a paired emit_changed do/undo so
# subscribing PolyPlusInstance nodes re-render in lockstep.
#
# `skip_undo=true` is for follow-up commits merged into a prior action via
# UndoRedo.MERGE_ALL (see EditSession._normalize_mirror_now). Godot iterates
# a merged action's undo_ops in FORWARD order, so a follow-up that also
# adds undo_ops would overwrite the original action's restore with the
# follow-up's intermediate state. Skipping undo_ops here keeps the
# original action's undo authoritative.

const LAYER_KIND_BLENDER := 0


static func write_polygon_preview(art: Resource, new_pts: PackedVector2Array) -> void:
	if art == null:
		return
	art.polygon = new_pts
	art.emit_changed()


static func write_polygons_preview(art: Resource, polygons: Array, layer_kind: PackedByteArray) -> void:
	if art == null:
		return
	var new_tri: Array[PackedInt32Array] = []
	var new_poly: Array[PackedInt32Array] = []
	for i in polygons.size():
		var entry: Variant = polygons[i]
		if not (entry is PackedInt32Array):
			continue
		var k: int = LAYER_KIND_BLENDER if i >= layer_kind.size() else layer_kind[i]
		if k == LAYER_KIND_BLENDER:
			new_tri.append(entry)
		else:
			new_poly.append(entry)
	art.blender_layer = new_tri
	art.polygon_layers = new_poly
	art.emit_changed()


static func write_vertex_colors_preview(art: Resource, new_colors: PackedColorArray) -> void:
	if art == null:
		return
	art.vertex_colors = new_colors
	art.emit_changed()


static func stage_polygon_change(art: Resource, ur: EditorUndoRedoManager,
		new_pts: PackedVector2Array, old_pts: PackedVector2Array,
		skip_undo: bool = false) -> void:
	if art == null:
		return
	ur.add_do_property(art, "polygon", new_pts)
	ur.add_do_method(art, "emit_changed")
	if skip_undo:
		return
	ur.add_undo_property(art, "polygon", old_pts)
	ur.add_undo_method(art, "emit_changed")


static func stage_vertex_colors_change(art: Resource, ur: EditorUndoRedoManager,
		new_colors: PackedColorArray, old_colors: PackedColorArray,
		skip_undo: bool = false) -> void:
	if art == null:
		return
	ur.add_do_property(art, "vertex_colors", new_colors)
	ur.add_do_method(art, "emit_changed")
	if skip_undo:
		return
	ur.add_undo_property(art, "vertex_colors", old_colors)
	ur.add_undo_method(art, "emit_changed")


static func stage_uv_change(art: Resource, ur: EditorUndoRedoManager,
		new_uv: PackedVector2Array, old_uv: PackedVector2Array,
		skip_undo: bool = false) -> void:
	if art == null:
		return
	ur.add_do_property(art, "uv", new_uv)
	ur.add_do_method(art, "emit_changed")
	if skip_undo:
		return
	ur.add_undo_property(art, "uv", old_uv)
	ur.add_undo_method(art, "emit_changed")


# Splits the flat editor view (`new_polygons` + `new_kind`) into the
# resource's `blender_layer` (entries tagged BLENDER) and `polygon_layers`
# (entries tagged POLYGON) arrays and stages the writes.
#
# Typed locals are required: UndoRedo.add_do_property() calls
# Object.set() under the hood, and Godot 4 refuses to assign an untyped
# Array to an Array[PackedInt32Array] property — silently, so the
# blender_layer / polygon_layers writes vanish and the canvas has no
# faces to render.
static func stage_polygons_change(art: Resource, ur: EditorUndoRedoManager,
		new_polygons: Array, _old_polygons: Array,
		new_kind: PackedByteArray, _old_kind: PackedByteArray,
		skip_undo: bool = false,
		new_groups: PackedInt32Array = PackedInt32Array()) -> void:
	if art == null:
		return
	var new_tri: Array[PackedInt32Array] = []
	var new_poly: Array[PackedInt32Array] = []
	# Parallel to new_tri: the Blender-layer group of each kept triangle, read
	# from `new_groups` (which is parallel to new_polygons). Missing → group 0.
	var new_tri_groups := PackedInt32Array()
	for i in new_polygons.size():
		var entry: Variant = new_polygons[i]
		if not (entry is PackedInt32Array):
			continue
		var k: int = LAYER_KIND_BLENDER if i >= new_kind.size() else new_kind[i]
		if k == LAYER_KIND_BLENDER:
			new_tri.append(entry)
			new_tri_groups.append(new_groups[i] if i < new_groups.size() else 0)
		else:
			new_poly.append(entry)
	ur.add_do_property(art, "blender_layer", new_tri)
	ur.add_do_property(art, "blender_layer_groups", new_tri_groups)
	ur.add_do_property(art, "polygon_layers", new_poly)
	ur.add_do_method(art, "emit_changed")
	if skip_undo:
		return
	var old_tri: Array[PackedInt32Array] = art.blender_layer.duplicate(true)
	var old_tri_groups: PackedInt32Array = art.blender_layer_groups.duplicate()
	var old_poly: Array[PackedInt32Array] = art.polygon_layers.duplicate(true)
	ur.add_undo_property(art, "blender_layer", old_tri)
	ur.add_undo_property(art, "blender_layer_groups", old_tri_groups)
	ur.add_undo_property(art, "polygon_layers", old_poly)
	ur.add_undo_method(art, "emit_changed")
