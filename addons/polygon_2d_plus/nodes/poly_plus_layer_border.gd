@tool
class_name PolyPlusLayerBorder extends Resource

# A per-layer EXTERNAL border (crisp, mitered outward stroke) for a `PolyPlusArt`
# layer. Binds to its layer by NAME (not index) so it survives layer reorder/delete.
#
# The width is in art/frame units (same space as `polygon` vertex coords). The
# border is baked into the render mesh as its own static-coloured part
# (PolyArtToMesh.build_render_plan) and previewed filled in the editor canvas;
# the geometry is produced by `poly_layer_border.gd`.

@export var layer_name: String = ""
@export var enabled: bool = true
# Border thickness in art units (frame_size box). Offsets the outline outward.
@export var width: float = 2.0
@export var color: Color = Color.BLACK
