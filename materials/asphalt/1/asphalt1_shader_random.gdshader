shader_type spatial;
render_mode blend_mix;

uniform sampler2D albedo_tex    : source_color, hint_default_white;
uniform sampler2D normal_tex    : hint_normal;
uniform sampler2D roughness_tex : hint_default_white;
uniform sampler2D ao_tex        : hint_default_white;

uniform float noise_strength = 0.03;  // 噪声扰动强度（UV 偏移量），0.0~0.1
uniform float darken         = 0.4;   // 颜色加深 [0.0~1.0]，乘法叠加，0=不变，1=全黑

// 哈希函数：为每个 tile 生成伪随机值
float hash(vec2 p) {
    return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453);
}

// 随机采样：噪声扰动 + 随机旋转/翻转，返回 (color, normal, roughness, ao)
void stochastic_sample(
    sampler2D albedo_map, sampler2D normal_map,
    sampler2D roughness_map, sampler2D ao_map,
    vec2 uv, out vec4 albedo, out vec3 normal, out float roughness, out float ao
) {
    vec2 tile_id = floor(uv);
    vec2 frac_uv = fract(uv);
    
    // === 噪声扰动：对每个 tile 的 UV 加微小偏移 ===
    // 使用 tile_id 生成确定性的噪声偏移，每个 tile 偏移不同
    float noise_u = (hash(tile_id + vec2(0.37, 0.0)) - 0.5) * noise_strength;
    float noise_v = (hash(tile_id + vec2(0.0, 0.73)) - 0.5) * noise_strength;
    // fract 环绕回卷，避免 clamp 导致的边缘纹理拉伸
    frac_uv = fract(frac_uv + vec2(noise_u, noise_v));
    
    // === 随机变换 ===
    float r = hash(tile_id);
    vec2 sample_uv = frac_uv;
    int mode = int(r * 4.0);
    
    if (mode == 0) {
        sample_uv.x = 1.0 - frac_uv.x;  // 翻转 X
    } else if (mode == 1) {
        sample_uv.y = 1.0 - frac_uv.y;  // 翻转 Y
    } else if (mode == 2) {
        sample_uv = vec2(frac_uv.y, 1.0 - frac_uv.x);  // 旋转 90°
    }
    // mode == 3: 保持不变
    
    // 采样所有贴图（使用相同的 sample_uv）
    albedo    = texture(albedo_map, sample_uv);
    roughness = texture(roughness_map, sample_uv).r;
    ao        = texture(ao_map, sample_uv).r;
    
    // 法线贴图：先采样，再根据变换修正方向
    vec3 n = texture(normal_map, sample_uv).rgb;
    n = n * 2.0 - 1.0;  // [0,1] → [-1,1]
    
    // 对法线做与贴图相同的变换
    if (mode == 0) {
        n.x = -n.x;  // 翻转 X
    } else if (mode == 1) {
        n.y = -n.y;  // 翻转 Y
    } else if (mode == 2) {
        n.xy = vec2(n.y, -n.x);  // 旋转 90°
    }
    
    normal = normalize(n);
}

void fragment() {
    vec4 albedo;
    vec3 normal;
    float roughness;
    float ao;
    
    stochastic_sample(albedo_tex, normal_tex, roughness_tex, ao_tex,
                      UV, albedo, normal, roughness, ao);
    
    // 颜色加深：乘法叠加，保留对比度和高光信息
    ALBEDO = albedo.rgb * (1.0 - darken);
    NORMAL_MAP = normal;
    ROUGHNESS = roughness;
    SPECULAR = 0.5;
    AO = ao;
}