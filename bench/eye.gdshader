shader_type canvas_item;

// Animated character eyes for the masked single-part eye MultiMesh (option A in
// RENDERING_DESIGN.md / CHARACTER_COLOR_DESIGN.md). ONE shared mesh per species
// holds sclera + iris + pupil + eyelid; a per-vertex mask in UV.x says which
// sub-region each vertex is, and per-instance INSTANCE_CUSTOM drives gaze / blink
// / iris colour — so every pawn looks a different direction and blinks
// independently while sharing a SINGLE draw call. The mask rides in UV.x because
// the eye mesh is untextured, so UV is otherwise free — no second vertex channel
// (UV2 / CUSTOM0) whose canvas-pipeline support is uncertain.
//
//   UV.x mask:        0 sclera   1 iris   2 pupil   3 eyelid
//   INSTANCE_CUSTOM:  (gaze.x, gaze.y, blink 0..1, iris_palette_coord 0..1)
//
// INSTANCE_CUSTOM is read in vertex() and forwarded via varyings — GLES3
// (Compatibility) exposes it only there; on Mobile it works either way. Same
// pattern as atlas_quad.gdshader.

uniform sampler2D iris_palette : filter_nearest;
uniform float gaze_px = 6.0;          // max pupil/iris travel, in art pixels
uniform float eyelid_travel_px = 14.0; // eyelid slides down by blink * this (~eye height)

varying float v_mask;
varying float v_iris_coord;

void vertex() {
	v_mask = UV.x;
	vec4 d = INSTANCE_CUSTOM;
	v_iris_coord = d.w;
	// Iris (1) and pupil (2) shift together with gaze — the eyeball "looks".
	if (v_mask > 0.5 && v_mask < 2.5) {
		VERTEX += d.xy * gaze_px;
	}
	// Eyelid (3): authored just above the eye; slides down to cover as blink → 1.
	if (v_mask > 2.5) {
		VERTEX.y += d.z * eyelid_travel_px;
	}
}

void fragment() {
	// Iris is recoloured per-pawn from the palette; sclera / pupil / eyelid keep
	// their baked vertex colour (white / dark / skin). instance.color is left
	// white for the eye part so it doesn't tint these.
	if (v_mask > 0.5 && v_mask < 1.5) {
		COLOR.rgb = texture(iris_palette, vec2(v_iris_coord, 0.5)).rgb;
	}
}
