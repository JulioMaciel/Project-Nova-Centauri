@tool
class_name PolyPlusRoleDef extends Resource

# A user-defined RUNTIME ROLE for a recolourable character part, stored inline on
# its `PolyPlusArt` (roles are per-art — a plant art defines "leaf"/"stem"; a
# humanoid defines "skin"/"hair"/eye roles — so "Eye" never pollutes a plant).
#
# A role is `name` + `behavior` + `rule`. The **behavior** is the only part the
# runtime understands — it's a fixed, code-backed vocabulary (each value maps to a
# renderer path), so a role can be *named* anything but must *behave* as one of
# these. Adding a new TINT role is pure data; the EYE_* family is the one built-in
# animated behaviour (the masked eye shader). The `rule` is the colour constraint,
# shared by every region tagged with this role (one skin gradient, not one per
# layer).

enum Behavior {
	TINT,        # flat per-pawn tint part — instance.color = rule.sample(param)
	EYE_SCLERA,  # eye part — eye white (baked, gaze-anchored)
	EYE_IRIS,    # eye part — recoloured per pawn by rule (palette), moves with gaze
	EYE_PUPIL,   # eye part — dark, moves with gaze
	EYE_EYELID,  # eye part — skin-coloured, closes with blink
}

@export var name: String = ""
@export var behavior: Behavior = Behavior.TINT
@export var rule: PolyPlusColorRule = null


# Behaviours offered in the editor's "add role" menu (Behavior is the closed,
# code-backed set; only these can be authored). STATIC is the absence of a role,
# not a value here.
static func addable_behaviors() -> Array:
	return [Behavior.TINT, Behavior.EYE_SCLERA, Behavior.EYE_IRIS,
		Behavior.EYE_PUPIL, Behavior.EYE_EYELID]


static func is_eye(b: int) -> bool:
	return b == Behavior.EYE_SCLERA or b == Behavior.EYE_IRIS \
		or b == Behavior.EYE_PUPIL or b == Behavior.EYE_EYELID


static func is_tint(b: int) -> bool:
	return b == Behavior.TINT


# Per-vertex mask id baked into UV.x of the eye sub-mesh, read by eye.gdshader.
#   0 sclera (static)  1 iris (recolour + gaze)  2 pupil (gaze)  3 eyelid (blink)
static func eye_mask_id(b: int) -> int:
	match b:
		Behavior.EYE_SCLERA: return 0
		Behavior.EYE_IRIS: return 1
		Behavior.EYE_PUPIL: return 2
		Behavior.EYE_EYELID: return 3
	return 0


static func behavior_name(b: int) -> String:
	match b:
		Behavior.TINT: return "Tint"
		Behavior.EYE_SCLERA: return "Eye · Sclera"
		Behavior.EYE_IRIS: return "Eye · Iris"
		Behavior.EYE_PUPIL: return "Eye · Pupil"
		Behavior.EYE_EYELID: return "Eye · Eyelid"
	return "Tint"


func is_eye_behavior() -> bool:
	return is_eye(behavior)


func is_tint_behavior() -> bool:
	return is_tint(behavior)


# True if this role exposes an editable colour rule (Tint picks any colour;
# the iris recolours per pawn). Sclera/pupil/eyelid keep baked vertex colour.
func has_editable_rule() -> bool:
	return behavior == Behavior.TINT or behavior == Behavior.EYE_IRIS
