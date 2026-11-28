// @AI:SPEC res://docs/AI_COMMENT_SPEC.md
//@ai:role=asphalt_shader|deps=procedural_textures.gd|callers=procedural_textures.gd|risk=2
//@ai:tags=shader,asphalt,tiling,noise,normal

shader_type spatial;
render_mode cull_disabled, diffuse_burley;

// @AI:VAR albedo/normal/roughness maps: generated once by ProceduralTextures
uniform sampler2D albedo_tex : filter_linear_mipmap_anisotropic;
uniform sampler2D normal_tex : filter_linear_mipmap_anisotropic;
uniform sampler2D roughness_tex : filter_linear_mipmap;

// @AI:VAR uv: primary 4m tile, secondary non-harmonic period rotated to break the grid
uniform float tile_scale = 0.25;
uniform float tile_scale_b = 0.107;
uniform float tile_angle_b = 0.9;
uniform vec2 tile_offset_b = vec2(31.7, 12.3);

// @AI:VAR world-space macro: low frequency only lives here, so it never repeats
uniform float macro_scale = 0.055;
uniform float macro_strength = 0.16;
uniform float pick_scale = 0.07;
uniform float pick_softness = 0.12;

// @AI:VAR surface response: strong bump + high roughness = dry matte asphalt
uniform float normal_strength_a = 2.0;
uniform float normal_strength_b = 1.3;
uniform float roughness_bias = 0.02;
uniform float specular_amount = 0.18;

varying vec3 world_pos;


float hash21(vec2 p) {
	p = fract(p * vec2(127.1, 311.7));
	p += dot(p, p + 34.23);
	return fract(p.x * p.y);
}


float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}


vec2 rotate2(vec2 p, float angle) {
	float c = cos(angle);
	float s = sin(angle);
	return vec2(p.x * c - p.y * s, p.x * s + p.y * c);
}


void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}


void fragment() {
	vec2 w = world_pos.xz;
	vec2 uv_a = w * tile_scale;
	vec2 uv_b = rotate2(w * tile_scale_b + tile_offset_b, tile_angle_b);

	// @AI:WHY stochastic pick: switching layers at world scale removes visible repeats
	float pick = value_noise(w * pick_scale);
	float sel = smoothstep(0.5 - pick_softness, 0.5 + pick_softness, pick);

	vec3 albedo_a = texture(albedo_tex, uv_a).rgb;
	vec3 albedo_b = texture(albedo_tex, uv_b).rgb * 1.04;
	vec3 albedo = mix(albedo_a, albedo_b, sel);

	// @AI:WHY two non-repeating macro octaves: breaks flatness without any tiling
	float macro = value_noise(w * macro_scale) * 0.65 + value_noise(w * macro_scale * 4.7 + 19.0) * 0.35;
	albedo *= 1.0 - macro_strength * (macro - 0.5);
	ALBEDO = albedo;

	// @AI:WHY normal xy rotated back by -angle_b: layer b uv frame is rotated
	vec2 normal_a = texture(normal_tex, uv_a).xy * 2.0 - 1.0;
	vec2 normal_b = texture(normal_tex, uv_b).xy * 2.0 - 1.0;
	vec2 tilt = normal_a * normal_strength_a + rotate2(normal_b, -tile_angle_b) * normal_strength_b;
	NORMAL_MAP = normalize(vec3(tilt, 1.0));
	NORMAL_MAP_DEPTH = 1.0;

	float rough = texture(roughness_tex, uv_a).g;
	ROUGHNESS = clamp(rough + roughness_bias + (sel - 0.5) * 0.02, 0.0, 1.0);
	SPECULAR = specular_amount;
}
