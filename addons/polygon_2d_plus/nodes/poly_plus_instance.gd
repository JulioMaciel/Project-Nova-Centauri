@tool
class_name PolyPlusInstance extends Polygon2D

# Runtime renderer for a `PolyPlusArt` resource. Instances stand-in for
# the art in a scene tree: each holds a single `art` ref, copies the
# resource's arrays into the underlying `Polygon2D` properties on ready
# and on every `Resource.changed` emit, and contributes only the things
# that legitimately belong to an instance (transform, modulate, z_index)
# — which `Polygon2D` already exposes.

const PolyPlusArtScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_art.gd")


@export var art: Resource = null:
	set(value):
		# Reject anything that isn't a PolyPlusArt — `art: PolyPlusArt`
		# would be ideal but the type isn't always loaded when the
		# setter runs from a .tscn parse, so we type-check at runtime.
		if value != null and not (value is PolyPlusArtScript):
			push_warning("PolyPlusInstance.art expects a PolyPlusArt resource; got %s" % value.get_class())
			return
		if art != null and art.changed.is_connected(_resync):
			art.changed.disconnect(_resync)
		art = value
		if art != null and not art.changed.is_connected(_resync):
			art.changed.connect(_resync)
		_resync()


func _ready() -> void:
	# Reconnect after scene load: the setter may have run before we were
	# in the tree, depending on the .tscn parse order.
	if art != null and not art.changed.is_connected(_resync):
		art.changed.connect(_resync)
	_resync()


func _exit_tree() -> void:
	if art != null and art.changed.is_connected(_resync):
		art.changed.disconnect(_resync)


func _resync() -> void:
	# Copies the resource's authoritative arrays into the underlying
	# Polygon2D properties. Cheap (PackedArray refcount copy); only
	# fires on `Resource.changed`, not per-frame.
	if art == null:
		polygon = PackedVector2Array()
		polygons = []
		vertex_colors = PackedColorArray()
		uv = PackedVector2Array()
		return
	polygon = art.polygon
	polygons = art.render_polygons()
	vertex_colors = art.vertex_colors
	uv = art.uv
