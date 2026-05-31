shader_type canvas_item;

// Vegetation wind. A vertex shader sways the top of each plant while anchoring
// the base, so the *real* silhouette bends (which a flat atlas quad can't do).
// Per-instance phase comes from INSTANCE_CUSTOM.x so plants don't move in
// lockstep — read in vertex() (GLES3 exposes INSTANCE_CUSTOM there, not fragment).
//
// Cost note: this is the whole point of the wind measurement — the MultiMesh
// instance buffer is built ONCE and never re-uploaded; the GPU animates every
// plant each frame for ~free. No per-frame CPU churn.

uniform float frame_size = 128.0;
uniform float wind_strength = 6.0;
uniform float wind_speed = 2.0;

void vertex() {
	float phase = INSTANCE_CUSTOM.x;
	// Art local Y runs 0 (top) .. frame_size (base). Sway scales with height
	// above the base, squared so the very top moves most and the base is planted.
	float h = clamp((frame_size - VERTEX.y) / frame_size, 0.0, 1.0);
	VERTEX.x += sin(TIME * wind_speed + phase) * wind_strength * h * h;
}
