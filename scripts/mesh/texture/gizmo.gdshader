// @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
//@ai:role=gizmo_shader|deps=docs|callers=procedural_textures.gd|risk=2
//@ai:tags=shader,gizmo,marker,rim,preview

// @AI:INVARIANT unshaded: a gizmo must read the same in shadow, highlight and dusk light
shader_type spatial;
render_mode unshaded, cull_disabled, shadows_disabled, depth_draw_never;

// @AI:VAR fill + fresnel rim: the rim term is the whole polished read on an unlit body
uniform vec4 base_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform vec4 rim_color : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float rim_power : hint_range(0.5, 8.0) = 2.6;
uniform float rim_gain : hint_range(0.0, 2.0) = 0.75;

// @AI:VAR width-axis border: 0 disables; the build preview uses it for the two road edges
uniform float border_width : hint_range(0.0, 0.3) = 0.0;
uniform float border_gain : hint_range(0.0, 1.0) = 0.95;

// Local YZ corrections at the two ends of a unit preview plane. Other gizmos keep zero.
instance uniform vec4 preview_join = vec4(0.0);

void vertex() {
	VERTEX.yz += VERTEX.x * mix(preview_join.xy, preview_join.zw, step(0.0, VERTEX.z));
}

void fragment() {
	float fresnel = pow(1.0 - abs(dot(normalize(NORMAL), normalize(VIEW))), rim_power) * rim_gain;
	vec3 body = mix(base_color.rgb, rim_color.rgb, clamp(fresnel, 0.0, 1.0));
	// @AI:WHY UV.x only: preview ends are seams with the next road piece, its long edges are the curbs
	float border = 0.0;
	if (border_width > 0.0) {
		float edge = min(UV.x, 1.0 - UV.x);
		border = 1.0 - smoothstep(border_width * 0.3, border_width, edge);
		body = mix(body, rim_color.rgb, border * border_gain);
	}
	ALBEDO = body;
	ALPHA = mix(base_color.a, 1.0, border * border_gain);
}
