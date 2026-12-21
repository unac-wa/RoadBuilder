shader_type spatial;
render_mode cull_back, specular_disabled;

uniform sampler2D detail : source_color, filter_linear_mipmap, repeat_enable;
#include "canopy.gdshaderinc"

void vertex() {
	// Procedural crowns are green dominant, limbs are red dominant.
	leaf = step(COLOR.r, COLOR.g);
	COLOR.rgb = linear_tint(COLOR.rgb) * mix(1.0, 0.76, leaf);
	// One oblique projection retains texture on both the top and sides.
	UV = (VERTEX.xz + VERTEX.y * vec2(0.67, -0.72)) * 0.5;
}

void fragment() {
	ALBEDO = COLOR.rgb * texture(detail, UV).rgb;
	ROUGHNESS = 0.9;
}
