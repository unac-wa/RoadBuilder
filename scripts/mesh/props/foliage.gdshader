shader_type spatial;
render_mode cull_disabled, specular_disabled;

uniform sampler2D shoots : source_color, filter_linear_mipmap, repeat_disable;
#include "canopy.gdshaderinc"

void vertex() {
	// Blender atlas: card V ends at .977, bark starts above .99.
	leaf = 1.0 - step(0.985, UV.y);
	COLOR.rgb = linear_tint(COLOR.rgb) * mix(1.0, 1.35, leaf);
	// Bias the card normals toward the outside of the crown, independent of view.
	vec3 outward = normalize(vec3(VERTEX.x, 0.65, VERTEX.z));
	vec3 up_normal = NORMAL.y < 0.0 ? -NORMAL : NORMAL;
	NORMAL = mix(NORMAL, normalize(outward * 0.55 + up_normal), leaf);
}

void fragment() {
	vec4 texel = texture(shoots, UV);
	ALBEDO = texel.rgb * COLOR.rgb;
	ALPHA = texel.a;
	ALPHA_SCISSOR_THRESHOLD = 0.38;
	ROUGHNESS = 0.93;
}
