@tool
class_name PolyPlusColorRule extends Resource

# The runtime-colour CONSTRAINT for one region ("the range limits"). Authored in
# the PolyPlus editor, consumed at character spawn: each pawn supplies a 0..1
# parameter `t` (e.g. melanin) and `sample(t)` resolves it to a concrete Color
# inside the authored range. This is how RimWorld-style skin tone works — the
# gradient/palette is the *space* of allowed colours, each pawn picks one point.
#
# A FIXED rule is the trivial case (the region is never recoloured at runtime —
# the authored vertex colours stand). The other kinds map `t` into a constrained
# colour space so character generation can never produce an out-of-range tone.

enum Kind {
	FIXED,      # always `fixed_color` (no runtime variation)
	GRADIENT,   # sample `gradient` at t      — skin melanin ramp
	PALETTE,    # pick `palette[round(t*(n-1))]` — discrete hair / iris choices
	HSV_RANGE,  # lerp the HSV box by t        — apparel dye within bounds
}

@export var kind: Kind = Kind.FIXED
@export var fixed_color: Color = Color.WHITE
@export var gradient: Gradient = null
@export var palette: PackedColorArray = PackedColorArray()
# HSV box corners (h, s, v each 0..1). `t` lerps min→max.
@export var hsv_min: Vector3 = Vector3(0.0, 0.0, 0.0)
@export var hsv_max: Vector3 = Vector3(1.0, 1.0, 1.0)


# Resolve a 0..1 parameter to a concrete colour inside the authored range.
# Deterministic in `t` so a given pawn seed always yields the same tone.
func sample(t: float) -> Color:
	var x := clampf(t, 0.0, 1.0)
	match kind:
		Kind.GRADIENT:
			if gradient != null:
				return gradient.sample(x)
			return fixed_color
		Kind.PALETTE:
			if palette.is_empty():
				return fixed_color
			var i := int(round(x * float(palette.size() - 1)))
			return palette[clampi(i, 0, palette.size() - 1)]
		Kind.HSV_RANGE:
			var h := lerpf(hsv_min.x, hsv_max.x, x)
			var s := lerpf(hsv_min.y, hsv_max.y, x)
			var v := lerpf(hsv_min.z, hsv_max.z, x)
			return Color.from_hsv(h, s, v, 1.0)
	return fixed_color


# Number of discrete choices, used to map a per-pawn index to a 0..1 palette
# coordinate for the eye shader's iris lookup. >=1 always.
func choice_count() -> int:
	if kind == Kind.PALETTE:
		return maxi(1, palette.size())
	return 1


# A small palette texture (n×1 RGBA8) for the eye shader's iris recolour. For a
# non-palette rule it bakes a single sampled column so the shader still works.
func to_palette_texture() -> Texture2D:
	var n := choice_count()
	var img := Image.create(maxi(1, n), 1, false, Image.FORMAT_RGBA8)
	if kind == Kind.PALETTE and not palette.is_empty():
		for i in palette.size():
			img.set_pixel(i, 0, palette[i])
	else:
		img.set_pixel(0, 0, sample(0.5))
	return ImageTexture.create_from_image(img)
