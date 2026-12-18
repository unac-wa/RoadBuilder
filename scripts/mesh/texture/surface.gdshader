// @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
//@ai:role=surface_shader|deps=docs|callers=procedural_textures.gd|risk=2
//@ai:tags=shader,ground,pavement,pbr,anti.tiling,normal

shader_type spatial;
render_mode cull_disabled, diffuse_burley;

// @AI:VAR texture set: ground mud and pavement both feed the same four slots
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D roughness_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D ao_tex : filter_linear_mipmap_anisotropic, repeat_enable;

// @AI:VAR second material set: blended in by a low-frequency mask, leaves the first set untouched at 0
uniform sampler2D albedo_tex2 : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex2 : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D roughness_tex2 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D ao_tex2 : filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec3 albedo_tint2 : source_color = vec3(1.0);
// @AI:VAR second set placement: uv_scale2 < 1 stretches its tiles, gain2 keeps it darker than the base
uniform float uv_scale2 : hint_range(0.1, 2.0) = 1.0;
uniform float albedo_gain2 : hint_range(0.2, 1.6) = 1.0;
uniform float blend_scale : hint_range(0.002, 0.2) = 0.02;
uniform float blend_strength : hint_range(0.0, 1.0) = 0.0;

// @AI:VAR tiling: uv multiplier, one texture tile per (uv_scale / tile_uv_scale) metres
uniform float tile_uv_scale : hint_range(0.05, 4096.0) = 1.0;
uniform vec3 albedo_tint : source_color = vec3(1.0);
uniform float albedo_gain : hint_range(0.2, 1.6) = 1.0;

// @AI:VAR anti tiling: low-frequency world patches modulate brightness, no second angled layer
uniform float pick_scale : hint_range(0.005, 0.5) = 0.05;
uniform float macro_scale : hint_range(0.005, 0.2) = 0.03;
uniform float macro_strength : hint_range(0.0, 0.6) = 0.24;
// @AI:VAR second octave: ~5m patches, breaks the larger repeat without touching texture detail
uniform float macro2_strength : hint_range(0.0, 0.5) = 0.18;
// @AI:VAR micro detail: same map at a much finer scale, modulates brightness only
uniform float detail_uv_scale : hint_range(1.0, 12.0) = 3.7;
uniform float detail_gain : hint_range(0.0, 0.8) = 0.3;
// @AI:VAR mirror tiling: alternate tiles flip u/v, so identical repeats never line up
uniform float mirror_tiling : hint_range(0.0, 1.0) = 0.0;

// @AI:VAR response: normal strength, roughness blend, faint specular for damp stone
uniform float normal_strength : hint_range(0.0, 1.5) = 0.85;
uniform float roughness_base : hint_range(0.3, 1.0) = 0.9;
uniform float roughness_tex_weight : hint_range(0.0, 1.0) = 0.6;
uniform float specular_amount : hint_range(0.0, 1.0) = 0.3;
uniform float detail_fade_start : hint_range(0.0, 0.3) = 0.02;
uniform float detail_fade_end : hint_range(0.0, 0.6) = 0.1;

varying vec3 world_pos;
varying vec3 world_normal;


// @AI:WHY sin-free hash: stable at kilometre-scale world coordinates
float hash21(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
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


// @AI:FN <=macro, pick ; normalized 0..1, low octave count keeps it cheap on full-screen ground
float fbm(vec2 p, int octaves) {
	float sum = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 6; i++) {
		if (i >= octaves) {
			break;
		}
		sum += amp * value_noise(p);
		p = p * 2.04 + vec2(7.31, 3.17);
		amp *= 0.5;
	}
	return sum / (1.0 - pow(0.5, float(octaves)));
}


void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
}


void fragment() {
	vec2 w = world_pos.xz;

	// @AI:WHY pixel footprint: drop micro detail and normal relief far away or ground shimmers
	float footprint = max(length(dFdx(world_pos)), length(dFdy(world_pos)));
	float k_fine = 1.0 - smoothstep(detail_fade_start, detail_fade_end, footprint);

	vec2 uv_raw = UV * tile_uv_scale;
	vec2 uv1 = uv_raw;
	// @AI:WHY phase shift: the second set must not share tile boundaries with the first, or the grid shows
	vec2 raw2 = uv_raw * uv_scale2 + vec2(0.37, 0.61);
	vec2 uv2 = raw2;
	vec2 flip = vec2(0.0);
	vec2 flip2 = vec2(0.0);
	if (mirror_tiling > 0.5) {
		vec2 cell = floor(uv_raw);
		vec2 f = fract(uv_raw);
		flip = step(vec2(0.5), vec2(hash21(cell + 0.31), hash21(cell + 5.7)));
		uv1 = cell + mix(f, vec2(1.0) - f, flip);
		// @AI:WHY separate seeds: both ground sets must randomise independently before they blend
		vec2 cell2 = floor(raw2);
		vec2 f2 = fract(raw2);
		flip2 = step(vec2(0.5), vec2(hash21(cell2 + 11.3), hash21(cell2 + 23.9)));
		uv2 = cell2 + mix(f2, vec2(1.0) - f2, flip2);
	}

	float macro = fbm(w * macro_scale, 3);
	float pick = smoothstep(0.25, 0.75, fbm(w * pick_scale + 7.3, 2));
	float k_micro = k_fine * pick;

	vec3 alb = texture(albedo_tex, uv1).rgb;
	// @AI:WHY brightness-only micro detail: a second albedo blend reads as a ghost layer at another angle
	float micro = dot(texture(albedo_tex, uv1 * detail_uv_scale + vec2(0.31, 0.67)).rgb, vec3(0.299, 0.587, 0.114));
	alb *= 1.0 + (micro - 0.35) * detail_gain * k_micro;
	float macro_gain = 1.0 + (macro - 0.5) * macro_strength;
	alb *= albedo_tint * albedo_gain * macro_gain;
	alb *= 1.0 + (fbm(w * macro_scale * 4.6 + 17.0, 2) - 0.5) * macro2_strength;
	float ao = mix(1.0, texture(ao_tex, uv1).r, 0.85);

	vec2 n1 = texture(normal_tex, uv1).rg * 2.0 - 1.0;
	// @AI:FN <=fragment ; mirror flips invert the matching normal component, per set before any blend
	n1 *= mix(vec2(1.0), vec2(-1.0), flip);
	float rough = texture(roughness_tex, uv1).r;

	// @AI:WHY soft mask: two ground sets cross-fade over metres, so neither tiling period stays readable
	float blend = blend_strength * smoothstep(0.2, 0.8, fbm(w * blend_scale + 3.7, 3));
	if (blend > 0.001) {
		vec3 alb2 = texture(albedo_tex2, uv2).rgb * albedo_tint2 * albedo_tint * albedo_gain * albedo_gain2 * macro_gain;
		float ao2 = mix(1.0, texture(ao_tex2, uv2).r, 0.85);
		alb = mix(alb, alb2, blend);
		ao = mix(ao, ao2, blend);
		// @AI:WHY no normalize: a flat normal sample is (0,0) and normalize would return NaN
		vec2 n2 = texture(normal_tex2, uv2).rg * 2.0 - 1.0;
		n2 *= mix(vec2(1.0), vec2(-1.0), flip2);
		n1 = mix(n1, n2, blend);
		rough = mix(rough, texture(roughness_tex2, uv2).r, blend);
	}
	vec3 n_tex = vec3(n1, sqrt(max(0.0, 1.0 - dot(n1, n1))));

	// @AI:WHY manual TBN: ground and sidewalk meshes carry no TANGENT attribute
	// @AI:WHY derivatives from uv_raw: the mirror only flips sign inside a tile, so the basis stays stable
	vec2 duvx = dFdx(uv_raw);
	vec2 duvy = dFdy(uv_raw);
	vec3 t_world = normalize(dFdx(world_pos) * duvy.y - dFdy(world_pos) * duvx.y);
	vec3 b_world = normalize(dFdy(world_pos) * duvx.x - dFdx(world_pos) * duvy.x);
	vec3 geom = normalize(world_normal);
	vec3 n_world = normalize(t_world * n_tex.x + b_world * n_tex.y + geom * n_tex.z);
	NORMAL = normalize((VIEW_MATRIX * vec4(mix(geom, n_world, normal_strength), 0.0)).xyz);

	ALBEDO = alb;
	AO = ao;
	ROUGHNESS = clamp(mix(roughness_base, rough, roughness_tex_weight), 0.35, 1.0);
	SPECULAR = specular_amount;
}
