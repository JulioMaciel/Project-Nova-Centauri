@tool
class_name PolyPlusRegion extends Resource

# Binds a named layer of a `PolyPlusArt` to one of that art's runtime ROLES (by
# name). The role (see `poly_plus_role_def.gd`) carries the behaviour + colour
# rule; the region just says "this layer plays that role". Empty `role_name`
# means the layer has no role (renders as baked static colour).
#
# Targets its layer by NAME (not index) so it survives layer reorder/delete: a
# region whose layer is gone resolves to no triangles and is skipped.
# `layer_kind` disambiguates the two layer namespaces (a Blender group vs. a
# Polygon layer can share a name).

const LAYER_KIND_BLENDER := 0
const LAYER_KIND_POLYGON := 1

@export var layer_kind: int = LAYER_KIND_BLENDER
@export var layer_name: String = ""
@export var role_name: String = ""
