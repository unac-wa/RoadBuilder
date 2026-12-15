// @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
//@ai:role=marking_shader|deps=docs|callers=procedural_textures.gd|risk=2
//@ai:tags=shader,marking,paint,relief,wear,normal

// @AI:INVARIANT geometry stays a flat quad: relief comes from the analytic normal, no extra vertices
shader_type spatial;
render_mode cull_disabled, diffuse_burley;

// @AI:VAR paint film: fine grain, broad wear, thin-film relief
uniform vec4 albedo_color : source_color = vec4(0.93, 0.94, 0.9, 1.0);
uniform float grain_scale : hint_range(20.0, 200.0) = 26.0;
uniform float wear_scale : hint_range(0.5, 10.0) = 1.6;
uniform float wear_amount : hint_range(0.0, 1.0) = 0.55;
uniform float relief : hint_range(0.0, 0.03) = 0.009;
uniform float roughness_paint : hint_range(0.1, 1.0) = 0.42;
uniform float roughness_worn : hint_range(0.1, 1.0) = 0.9;
uniform float specular_amount : hint_range(0.0, 1.0) = 0.28;
uniform float dirt : hint_range(0.0, 1.0) = 0.45;

// @AI:VAR rounded paint edge: film thickness reads through the bevel normal and a darker border
uniform float bevel_width : hint_range(0.001, 0.05) = 0.01;
uniform float bevel_tilt : hint_range(0.0, 2.0) = 1.4;
uniform float shadow_width : hint_range(0.0, 0.08) = 0.04;
uniform float shadow_strength : hint_range(0.0, 0.9) = 0.36;

varying vec3 world_pos;
varying vec3 world_normal;

// @AI:WHY sin-free hash: sin() loses precision at large world coordinates and bands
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


// @AI:FN <=grain, wear ; normalized 0..1 fbm
float fbm(vec2 p, int octaves) {
	float sum = 0.0;
	float amp = 0.5;
	for (int i = 0; i < 4; i++) {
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

	// @AI:WHY pixel footprint: band-limit the grain or far paint shimmers
	float footprint = max(length(dFdx(world_pos)), length(dFdy(world_pos)));
	float k_fine = 1.0 - smoothstep(0.006, 0.06, footprint);

	float grain = mix(0.5, fbm(w * grain_scale, 2), k_fine);
	float wear = fbm(w * wear_scale + 11.3, 3);
	float worn = smoothstep(0.45, 0.85, wear) * wear_amount;
	// @AI:WHY paint is a thin film: grain mounds plus settled dirt give the top face relief
	float h = (grain * 0.6 + wear * 0.4) * relief;

	// @AI:WHY surface gradient bump: analytic normal from one height field, no normal map upload
	vec3 geom = normalize(world_normal);
	vec3 dpdx = dFdx(world_pos);
	vec3 dpdy = dFdy(world_pos);
	vec3 r1 = cross(dpdy, geom);
	vec3 r2 = cross(geom, dpdx);
	float det = dot(dpdx, r1);
	vec3 grad = sign(det) * (dFdx(h) * r1 + dFdy(h) * r2);
	vec3 n_world = normalize(abs(det) * geom - grad);

	// @AI:WHY worn paint turns grey and gritty instead of vanishing
	vec3 paint = albedo_color.rgb * (0.9 + 0.18 * grain);
	paint = mix(paint, paint * vec3(0.52, 0.55, 0.58), worn * dirt);

	// @AI:WHY band-local uv: x spans 0..1 across the strip, so the shader can round both long edges
	// @AI:INVARIANT UV.x is across, UV.y is metres along; world gradient of x recovers the band width
	float du_dx = dFdx(UV.x);
	float du_dy = dFdy(UV.x);
	float area = dpdx.x * dpdy.z - dpdx.z * dpdy.x;
	float gx = 0.0;
	float gz = 0.0;
	if (abs(area) > 1e-9) {
		gx = (du_dx * dpdy.z - du_dy * dpdx.z) / area;
		gz = (du_dy * dpdx.x - du_dx * dpdy.x) / area;
	}
	float grad_len = length(vec2(gx, gz));
	float band_width = 1.0 / max(grad_len, 1e-6);
	float edge_dist = min(UV.x, 1.0 - UV.x) * band_width;
	float bevel = 1.0 - smoothstep(0.0, bevel_width, edge_dist);
	// @AI:WHY far fade: a pixel-wide bevel would alias into a bright rim
	float bevel_fade = 1.0 - smoothstep(0.01, 0.08, footprint);
	bevel *= bevel_fade;
	vec2 outward = normalize(vec2(gx, gz) + vec2(1e-6, 0.0));
	if (UV.x < 0.5) {
		outward = -outward;
	}
	// @AI:WHY rounded paint edge: the normal leans sideways near the border, lighting reads thickness
	n_world = normalize(n_world + vec3(outward.x, 0.0, outward.y) * bevel * bevel_tilt);
	// @AI:WHY self shadow: the raised lip shades the paint just inside the border
	float rim = 1.0 - smoothstep(0.0, shadow_width, edge_dist);
	paint *= 1.0 - shadow_strength * rim * rim * bevel_fade;

	ALBEDO = paint;
	NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
	ROUGHNESS = mix(mix(roughness_paint, roughness_worn, worn), 0.95, (1.0 - k_fine) * 0.5);
	SPECULAR = specular_amount;
}
