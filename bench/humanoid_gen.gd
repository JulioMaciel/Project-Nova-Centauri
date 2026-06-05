@tool
extends RefCounted
class_name HumanoidGen

# Generates a faithful recolourable-character `PolyPlusArt` for the characters
# bench (mode 5) and as a worked example of the region/role authoring model: a
# face built from named Polygon layers, each tagged with a runtime role + colour
# rule exactly as the PolyPlus editor would let an artist do by hand.
#
#   skin (head)  → SKIN   gradient  (melanin ramp)
#   hair (cap)   → HAIR   palette
#   eye_white_*  → SCLERA fixed white      ┐
#   iris_*       → IRIS   palette           │ all fold into the ONE masked
#   pupil_*      → PUPIL  fixed dark        │ eye MultiMesh part
#   eyelid_*     → EYELID fixed skin       ┘
#
# Two eyes share one gaze (the eye part is a single mesh holding both), which is
# why both irises/pupils move together — the realistic case.

const PolyPlusArtScript := preload("res://addons/polygon_2d_plus/nodes/poly_plus_art.gd")
const PolyRegion := preload("res://addons/polygon_2d_plus/nodes/poly_plus_region.gd")
const PolyRole := preload("res://addons/polygon_2d_plus/nodes/poly_plus_role_def.gd")
const PolyRule := preload("res://addons/polygon_2d_plus/nodes/poly_plus_color_rule.gd")

const FRAME := 128

const SKIN_NEUTRAL := Color.WHITE          # tinted by instance.color at runtime
const HAIR_NEUTRAL := Color.WHITE
const SCLERA_COLOR := Color(0.96, 0.96, 0.94)
const PUPIL_COLOR := Color(0.05, 0.05, 0.07)
const EYELID_COLOR := Color(0.83, 0.66, 0.55)


# Accumulator so layers can be appended one at a time into the shared vertex bag.
class _Build:
	var polygon := PackedVector2Array()
	var colors := PackedColorArray()
	var uv := PackedVector2Array()
	var layers: Array[PackedInt32Array] = []
	var names: Array[String] = []

	func add(layer_name: String, pts: PackedVector2Array, color: Color) -> void:
		var loop := PackedInt32Array()
		for p in pts:
			loop.append(polygon.size())
			polygon.append(p)
			colors.append(color)
			uv.append(Vector2.ZERO)
		layers.append(loop)
		names.append(layer_name)


static func generate() -> Resource:
	var b := _Build.new()
	# Face stack (added back-to-front; the converter splits them into parts so
	# final draw order is static < tint < eye regardless of this order).
	b.add("skin", _ellipse(64, 60, 32, 40, 28), SKIN_NEUTRAL)
	b.add("hair", _ellipse(64, 30, 34, 24, 28), HAIR_NEUTRAL)
	b.add("eye_white_L", _ellipse(50, 58, 9, 6.5, 18), SCLERA_COLOR)
	b.add("eye_white_R", _ellipse(78, 58, 9, 6.5, 18), SCLERA_COLOR)
	b.add("iris_L", _ellipse(50, 58, 4.2, 4.2, 16), Color.WHITE)
	b.add("iris_R", _ellipse(78, 58, 4.2, 4.2, 16), Color.WHITE)
	b.add("pupil_L", _ellipse(50, 58, 2.2, 2.2, 12), PUPIL_COLOR)
	b.add("pupil_R", _ellipse(78, 58, 2.2, 2.2, 12), PUPIL_COLOR)
	# Eyelids authored ~14px above the eye; the shader slides them down by blink.
	b.add("eyelid_L", _ellipse(50, 44, 9.5, 7, 16), EYELID_COLOR)
	b.add("eyelid_R", _ellipse(78, 44, 9.5, 7, 16), EYELID_COLOR)

	var art: Resource = PolyPlusArtScript.new()
	art.frame_size = FRAME
	art.polygon = b.polygon
	art.vertex_colors = b.colors
	art.uv = b.uv
	# Triangulate each outline into blender triangles, one group per named layer.
	var tris: Array[PackedInt32Array] = []
	var groups := PackedInt32Array()
	for g in b.layers.size():
		var outline: PackedInt32Array = b.layers[g]
		var local_pts := PackedVector2Array()
		for vi: int in outline:
			local_pts.push_back(b.polygon[vi])
		var local_tris: PackedInt32Array = Geometry2D.triangulate_polygon(local_pts)
		var k := 0
		while k + 2 < local_tris.size():
			tris.append(PackedInt32Array([outline[local_tris[k]], outline[local_tris[k + 1]], outline[local_tris[k + 2]]]))
			groups.append(g)
			k += 3
	art.blender_layer = tris
	art.blender_layer_groups = groups
	art.blender_layer_names = b.names

	# Define this art's roles (inline, per-art): two Tint roles + the eye family.
	# A plant art would simply define different roles and no eye roles at all.
	art.add_role("skin", PolyRole.Behavior.TINT).rule = _skin_rule()
	art.add_role("hair", PolyRole.Behavior.TINT).rule = _hair_rule()
	art.add_role("sclera", PolyRole.Behavior.EYE_SCLERA)
	art.add_role("iris", PolyRole.Behavior.EYE_IRIS).rule = _iris_rule()
	art.add_role("pupil", PolyRole.Behavior.EYE_PUPIL)
	art.add_role("eyelid", PolyRole.Behavior.EYE_EYELID)

	# Tag layers → roles.
	art.set_region_role("skin", "skin")
	art.set_region_role("hair", "hair")
	art.set_region_role("eye_white_L", "sclera")
	art.set_region_role("eye_white_R", "sclera")
	art.set_region_role("iris_L", "iris")
	art.set_region_role("iris_R", "iris")
	art.set_region_role("pupil_L", "pupil")
	art.set_region_role("pupil_R", "pupil")
	art.set_region_role("eyelid_L", "eyelid")
	art.set_region_role("eyelid_R", "eyelid")
	return art


static func _ellipse(cx: float, cy: float, rx: float, ry: float, n: int) -> PackedVector2Array:
	var pts := PackedVector2Array()
	pts.resize(n)
	for i in n:
		var a := TAU * float(i) / float(n)
		pts[i] = Vector2(cx + cos(a) * rx, cy + sin(a) * ry)
	return pts


# ---- Authored colour rules (the "range limits") -------------------------

static func _skin_rule():
	var rule = PolyRule.new()
	rule.kind = PolyRule.Kind.GRADIENT
	var g := Gradient.new()
	g.set_color(0, Color(0.96, 0.80, 0.68))   # melanin 0 — pale
	g.set_color(1, Color(0.36, 0.22, 0.14))   # melanin 1 — dark
	rule.gradient = g
	return rule


static func _hair_rule():
	var rule = PolyRule.new()
	rule.kind = PolyRule.Kind.PALETTE
	rule.palette = PackedColorArray([
		Color(0.09, 0.07, 0.06), Color(0.35, 0.22, 0.10),
		Color(0.62, 0.45, 0.20), Color(0.78, 0.74, 0.70), Color(0.70, 0.20, 0.12)])
	return rule


static func _iris_rule():
	var rule = PolyRule.new()
	rule.kind = PolyRule.Kind.PALETTE
	rule.palette = PackedColorArray([
		Color(0.30, 0.20, 0.10), Color(0.20, 0.45, 0.65),
		Color(0.25, 0.55, 0.30), Color(0.45, 0.40, 0.35), Color(0.15, 0.15, 0.18)])
	return rule
