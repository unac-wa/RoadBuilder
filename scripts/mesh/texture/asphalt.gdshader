// @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
//@ai:role=asphalt_shader|deps=docs|callers=procedural_textures.gd|risk=2
//@ai:tags=shader,asphalt,worley,fbm,crack,normal,noise

shader_type spatial;
render_mode cull_disabled, diffuse_burley;

// @AI:VAR aggregate: single chip scale plus domain warp -> fused, irregular mounds
uniform float aggregate_scale : hint_range(3.0, 180.0) = 75.0;
uniform float warp_scale : hint_range(0.1, 4.0) = 0.55;
uniform float warp_strength : hint_range(0.0, 1.0) = 0.3;

// @AI:VAR binder: micro FBM + fleck for the bitumen base
uniform float binder_scale : hint_range(1.0, 40.0) = 6.0;
uniform float fleck_scale : hint_range(6.0, 100.0) = 20.0;
uniform float macro_scale : hint_range(0.05, 3.0) = 0.75;

// @AI:VAR coarse: 50cm wear patches; only this band survives at far distance
uniform float coarse_scale : hint_range(0.2, 6.0) = 1.8;
uniform float coarse_strength : hint_range(0.0, 0.6) = 0.12;

// @AI:VAR cracks: F2-F1 Voronoi ridge, high-contrast FBM mask truncates the network
uniform float crack_scale : hint_range(0.3, 8.0) = 0.8;
uniform float crack_amount : hint_range(0.0, 1.0) = 0.18;
uniform float crack_width : hint_range(0.005, 0.2) = 0.025;

// @AI:VAR response: bump metres per height unit, satin roughness, mild specular
uniform float bump_strength : hint_range(0.0, 0.2) = 0.04;
uniform float roughness_base : hint_range(0.4, 1.0) = 0.9;
uniform float specular_amount : hint_range(0.0, 1.0) = 0.08;
uniform float stain_strength : hint_range(0.0, 0.6) = 0.18;
uniform float detail_fade_start : hint_range(0.0, 0.2) = 0.015;
uniform float detail_fade_end : hint_range(0.0, 0.4) = 0.06;

// @AI:VAR texture: Asphalt002 8K PBR, UV tiled, fades out at distance
uniform sampler2D albedo_tex : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D normal_tex : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D roughness_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D ao_tex : filter_linear_mipmap_anisotropic, repeat_enable;
uniform float tile_scale : hint_range(0.25, 4.0) = 1.0;
uniform float texture_blend : hint_range(0.0, 1.0) = 1.0;
uniform float normal_tex_strength : hint_range(0.0, 0.5) = 0.14;
uniform float albedo_gain : hint_range(0.2, 1.5) = 0.7;
uniform vec3 albedo_tint : source_color = vec3(1.0);
uniform float roughness_tex_weight : hint_range(0.0, 1.0) = 0.3;
uniform float tex_fade_start : hint_range(0.0, 0.3) = 0.04;
uniform float tex_fade_end : hint_range(0.0, 0.6) = 0.16;

// @AI:VAR lane paint: same surface as the asphalt below, only the pigment changes
uniform vec3 tint_color : source_color = vec3(1.0);
uniform float tint_amount : hint_range(0.0, 1.0) = 0.0;
uniform float tint_luma : hint_range(0.02, 0.4) = 0.16;
uniform float tint_saturation : hint_range(0.0, 1.0) = 0.6;
uniform float tint_roughness : hint_range(0.5, 1.0) = 0.8;
uniform float asphalt_scale : hint_range(0.3, 1.2) = 0.75;

varying vec3 world_pos;
varying vec3 world_normal;


// @AI:WHY sin-free hash: sin() loses precision at large world coordinates and bands
float hash21(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}


vec2 hash22(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.xx + p3.yz) * p3.zy);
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


// @AI:FN <=binder, macro, warp ; normalized to 0..1 so thresholds stay physical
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


// @AI:FN <=aggregate, crack ; x = F1, y = F2-F1 ridge for cell borders
vec2 worley(vec2 p) {
	vec2 cell = floor(p);
	vec2 local = fract(p);
	float f1 = 8.0;
	float f2 = 8.0;
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 offset = vec2(float(x), float(y));
			vec2 point = offset + hash22(cell + offset) - local;
			float dist = dot(point, point);
			if (dist < f1) {
				f2 = f1;
				f1 = dist;
			} else if (dist < f2) {
				f2 = dist;
			}
		}
	}
	return vec2(sqrt(f1), sqrt(f2) - sqrt(f1));
}


void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
}


void fragment() {
	vec2 w = world_pos.xz;

	// @AI:WHY pixel footprint: band-limit detail or far roads shimmer with procedural noise
	float footprint = max(length(dFdx(world_pos)), length(dFdy(world_pos)));
	float k_fine = 1.0 - smoothstep(detail_fade_start, detail_fade_end, footprint);
	float k_mid = 1.0 - smoothstep(detail_fade_start * 3.0, detail_fade_end * 3.0, footprint);

	float macro = fbm(w * macro_scale, 3);
	float binder = mix(0.5, fbm(w * binder_scale, 3), k_mid);
	float fleck = mix(0.5, fbm(w * fleck_scale + 5.1, 2), k_fine);
	// @AI:WHY coarse band: keeps far roads structured instead of collapsing to flat blobs
	float k_coarse = 1.0 - smoothstep(detail_fade_end * 2.0, detail_fade_end * 6.0, footprint);
	float coarse = mix(0.5, fbm(w * coarse_scale + 13.7, 2), k_coarse);

	float mask = 0.0;
	float crack = 0.0;
	if (k_fine > 0.001) {
		// @AI:WHY domain warp: pushes aggregate outlines away from circular
		vec2 warp = vec2(fbm(w * warp_scale + 3.7, 2), fbm(w * warp_scale + 8.3, 2)) - 0.5;
		vec2 warped = w + warp * warp_strength;
		// @AI:WHY wide band + binder modulation: chips fuse into each other, no lone specks
		float chip = 1.0 - smoothstep(0.1, 0.62, worley(warped * aggregate_scale).x);
		chip = smoothstep(0.0, 1.0, chip + (binder - 0.5) * 0.4);
		mask = chip * k_fine;

		float ridge = 1.0 - smoothstep(0.0, crack_width, worley(warped * crack_scale).y);
		float cmask = smoothstep(0.55, 0.75, fbm(w * 1.6 + 21.3, 2));
		crack = ridge * cmask * crack_amount * k_fine;
	}

	// @AI:WHY no chip height: aggregate only tints albedo, so the surface stays bump-free
	float h = binder * 0.1 + fleck * 0.02 + (coarse - 0.5) * 0.06;
	h -= crack * 0.05;

	// @AI:WHY surface gradient bump mapping: analytic normal from one height field, no texture
	vec3 geom = normalize(world_normal);
	vec3 dpdx = dFdx(world_pos);
	vec3 dpdy = dFdy(world_pos);
	vec3 r1 = cross(dpdy, geom);
	vec3 r2 = cross(geom, dpdx);
	float det = dot(dpdx, r1);
	vec3 surf_grad = sign(det) * (dFdx(h) * r1 + dFdy(h) * r2);
	vec3 n_world = normalize(abs(det) * geom - bump_strength * surf_grad);

	vec3 binder_col = mix(vec3(0.1, 0.101, 0.106), vec3(0.185, 0.183, 0.178), binder);
	vec3 stone_col = mix(vec3(0.15, 0.148, 0.143), vec3(0.195, 0.19, 0.182), fleck);
	vec3 albedo = mix(binder_col, stone_col, mask * 0.6);
	albedo *= 1.0 + (macro - 0.5) * stain_strength;
	albedo *= 1.0 + (coarse - 0.5) * coarse_strength;
	albedo *= 1.0 - crack * 0.35;

	// @AI:WHY texture layer: 8K PBR adds micro detail; procedural keeps macro stains and cracks
	// @AI:WHY distance fade: 8K tiling shimmers far away, so blend back to the procedural average
	vec2 tuv = UV * tile_scale;
	vec4 tex_alb = texture(albedo_tex, tuv);
	// @AI:WHY rebuild Z: normal maps import as RGTC (RG only), the sampled B channel is 0
	vec2 tex_nxy = texture(normal_tex, tuv).rg * 2.0 - 1.0;
	vec3 tex_n = vec3(tex_nxy, sqrt(max(0.0, 1.0 - dot(tex_nxy, tex_nxy))));
	float tex_rough = texture(roughness_tex, tuv).r;
	float tex_ao = texture(ao_tex, tuv).r;
	float k_tex = 1.0 - smoothstep(tex_fade_start, tex_fade_end, footprint);
	float tex_w = texture_blend * k_tex;

	vec3 tinted = mix(albedo, tex_alb.rgb * albedo_gain, tex_w) * albedo_tint;
	AO = mix(1.0, tex_ao, tex_w);
	// @AI:WHY paint keeps the luminance variation of the asphalt: cracks and aggregate still read through
	float lum = dot(tinted, vec3(0.2126, 0.7152, 0.0722));
	vec3 paint = clamp(tint_color * (lum / tint_luma), vec3(0.0), vec3(1.0));
	// @AI:WHY worn road paint is desaturated: pure pigment reads as a sticker on asphalt
	paint = mix(vec3(dot(paint, vec3(0.2126, 0.7152, 0.0722))), paint, tint_saturation);
	// @AI:WHY asphalt_scale only, paint keeps its own calibrated tint levels
	ALBEDO = mix(tinted, paint, tint_amount) * mix(asphalt_scale, 1.0, tint_amount);

	// @AI:WHY manual TBN: road mesh has no TANGENT, NORMAL_MAP would rebuild a mismatched basis
	vec2 duvx = dFdx(tuv);
	vec2 duvy = dFdy(tuv);
	vec3 t_world = normalize(dFdx(world_pos) * duvy.y - dFdy(world_pos) * duvx.y);
	vec3 b_world = normalize(dFdy(world_pos) * duvx.x - dFdx(world_pos) * duvy.x);
	vec3 tn_world = normalize(t_world * tex_n.x + b_world * tex_n.y + geom * tex_n.z);
	n_world = normalize(mix(n_world, tn_world, tex_w * normal_tex_strength));
	NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);

	// @AI:WHY roughness varies only at large scale: per-chip gloss reads as white dots
	float rough = roughness_base;
	rough += (binder - 0.5) * 0.03 + (coarse - 0.5) * 0.04 + crack * 0.06;
	rough = clamp(mix(rough, tex_rough, tex_w * roughness_tex_weight), 0.78, 1.0);
	ROUGHNESS = mix(rough, tint_roughness, tint_amount * 0.6);
	SPECULAR = specular_amount;
}
