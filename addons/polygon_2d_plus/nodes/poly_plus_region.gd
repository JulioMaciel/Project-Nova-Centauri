@tool
class_name PolyPlusRegion extends Resource

# Binds a named layer of a `PolyPlusArt` to one of that art's runtime ROLES (by
# name). The role (see `poly_plus_role_def.gd`) carries the behaviour + colour
# rule; the region just says "this layer plays that role". Empty `role_name`
# means the layer has no role (renders as baked static colour).
#
# Targets its layer by NAME (not index) so it survives layer reorder/delete.

@export var layer_name: String = ""
@export var role_name: String = ""
