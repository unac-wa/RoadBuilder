// @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
//@ai:role=arrow_sticker_shader|deps=marking.gdshader|callers=procedural_textures.gd|risk=2
//@ai:tags=shader,arrow,sticker,relief,bevel,shadow,paint

// @AI:INVARIANT one flat textured quad: relief comes from the analytic normal of the alpha silhouette
shader_type spatial;
render_mode cull_disabled, diffuse_burley, depth_draw_opaque;

// @AI:VAR paint film: white glyph texture tinted down to asphalt marking level
uniform sampler2D albedo_texture : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 albedo_color : source_color = vec4(0.62, 0.63, 0.6, 1.0);
uniform float alpha_cut : hint_range(0.0, 0.9) = 0.35;
uniform float border_radius : hint_range(0.001, 0.03) = 0.008;
// @AI:VAR texture width/height: keeps the blur ring round in metres instead of UV space
uniform float edge_aspect : hint_range(0.05, 1.0) = 0.16;
uniform float edge_gain : hint_range(0.5, 6.0) = 1.6;
uniform float relief : hint_range(0.0, 0.03) = 0.008;
uniform float shadow_strength : hint_range(0.0, 1.0) = 0.55;
uniform float grain_scale : hint_range(20.0, 200.0) = 26.0;
uniform float grain_amount : hint_range(0.0, 0.4) = 0.14;
uniform float roughness_paint : hint_range(0.1, 1.0) = 0.75;
uniform float specular_amount : hint_range(0.0, 1.0) = 0.18;

varying vec3 world_pos;
varying vec3 world_normal;

// @AI:WHY sin-free hash: sin() loses precision at large world coordinates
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


void vertex() {
	world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
}


// @AI:FN <=fragment ; blurred alpha: sharp minus blur peaks at the silhouette with a soft ramp
// @AI:WHY NOT mipmaps: import settings may disable them, so the ring blur is explicit
float blur_alpha(vec2 uv, float radius) {
	float sum = 0.0;
	for (int i = 0; i < 8; i++) {
		float ang = float(i) * 0.7853982;
		vec2 dir = vec2(cos(ang) / edge_aspect, sin(ang));
		sum += texture(albedo_texture, uv + dir * radius).a;
	}
	return sum * 0.125;
}


void fragment() {
	vec2 w = world_pos.xz;
	vec4 tex = texture(albedo_texture, UV);

	// @AI:WHY pixel footprint: a millimetre bevel would alias into a bright rim at distance
	float footprint = max(length(dFdx(world_pos)), length(dFdy(world_pos)));
	float edge = clamp((tex.a - blur_alpha(UV, border_radius)) * edge_gain, 0.0, 1.0);
	edge *= 1.0 - smoothstep(0.02, 0.12, footprint);

	// @AI:WHY paint film: flat interior, raised lip at the silhouette, analytic normal from one height
	float h = (1.0 - edge) * relief;
	vec3 geom = normalize(world_normal);
	vec3 dpdx = dFdx(world_pos);
	vec3 dpdy = dFdy(world_pos);
	vec3 r1 = cross(dpdy, geom);
	vec3 r2 = cross(geom, dpdx);
	float det = dot(dpdx, r1);
	vec3 grad = sign(det) * (dFdx(h) * r1 + dFdy(h) * r2);
	vec3 n_world = normalize(abs(det) * geom - grad);

	float grain = value_noise(w * grain_scale);
	vec3 paint = albedo_color.rgb * tex.rgb * (1.0 + grain_amount * (grain - 0.5));
	// @AI:WHY self shadow: the raised lip shades the paint just inside the silhouette
	paint *= 1.0 - shadow_strength * edge * edge;

	ALBEDO = paint;
	// @AI:WHY ALPHA before scissor: the cutout test reads the fragment alpha, not the texture
	ALPHA = tex.a;
	ALPHA_SCISSOR_THRESHOLD = alpha_cut;
	NORMAL = normalize((VIEW_MATRIX * vec4(n_world, 0.0)).xyz);
	ROUGHNESS = roughness_paint;
	SPECULAR = specular_amount;
}
