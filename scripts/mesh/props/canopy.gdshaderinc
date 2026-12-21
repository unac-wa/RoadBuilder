varying float leaf;

vec3 linear_tint(vec3 c) {
	if (!OUTPUT_IS_SRGB) {
		return c * (c * (c * 0.305306 + 0.682171) + 0.012523);
	}
	return c;
}

void light() {
	float cosine = dot(NORMAL, LIGHT);
	float diffuse = max(cosine, 0.0) * ATTENUATION;
	if (LIGHT_IS_DIRECTIONAL) {
		// The opaque shadow proxy blocks more sun than the sparse leaf cards.
		// Approximate transmitted light only on leaves and only under sunlight.
		float wrapped = 0.48 + 0.52 * cosine;
		diffuse = mix(diffuse, max(wrapped, 0.18) * mix(0.46, 1.0, ATTENUATION), leaf);
	}
	DIFFUSE_LIGHT += LIGHT_COLOR * (diffuse / PI);
}
