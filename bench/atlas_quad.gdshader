shader_type canvas_item;

// Atlas-quad shader for the baked-atlas MultiMesh tier. Every instance draws
// the same unit quad; INSTANCE_CUSTOM selects which baked art cell it shows:
//   .xy = atlas uv offset of this art's cell
//   .zw = atlas uv size  of this art's cell
//
// Under the GL Compatibility (GLES3) renderer INSTANCE_CUSTOM is only exposed
// in vertex(), not fragment() — so we read it there and forward it via a
// varying. COLOR carries the per-instance tint (MultiMesh use_colors) times the
// quad's (white) vertex colour.
//
// filter_linear_mipmap is the whole point of this tier: at far zoom the atlas
// minifies through its mip chain (anti-aliased) instead of shimmering like
// sub-pixel native triangles do.

uniform sampler2D atlas : filter_linear_mipmap, source_color;

varying vec4 cell;  // xy = atlas offset, zw = atlas size

void vertex() {
	cell = INSTANCE_CUSTOM;
}

void fragment() {
	vec2 atlas_uv = cell.xy + UV * cell.zw;
	COLOR = texture(atlas, atlas_uv) * COLOR;
}
