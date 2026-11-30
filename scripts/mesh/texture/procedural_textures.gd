class_name ProceduralTextures
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=texture_material_cache|deps=godot.Image,FastNoiseLite,RandomNumberGenerator,asphalt.gdshader,marking.gdshader,gizmo.gdshader|callers=main.gd,road_mesh_builder.gd|risk=2
#@ai:tags=texture,material,asphalt,sidewalk,ground,marking,gizmo
# @AI:INVARIANT explicit static caches: second call returns the same instance
# @AI:INVARIANT albedo is grayscale-ish; markings and lane tints are lit paint shaders, no unshaded override
# @AI:INVARIANT cull disabled on all materials; SurfaceBuilder winding is already correct
# @AI:INVARIANT asphalt blends world-space procedural noise with UV-tiled Asphalt002 PBR maps

const SIZE := 256

# @AI:VAR texture generation: tiles, seeds and noise tuning, all deterministic
const SIDEWALK_TILE := 64
const SIDEWALK_SEAM_WIDTH := 1
const GROUND_CELL := 32
const SIDEWALK_SEED := 23
const GROUND_SEED := 5
const SIDEWALK_RNG_SEED := 9981
const GROUND_RNG_SEED := 777
const SIDEWALK_FREQUENCY := 0.08
const GROUND_FREQUENCY := 0.06
const SIDEWALK_BASE := 0.42
const SIDEWALK_CHECKER_GAIN := 0.022
const SIDEWALK_NOISE_GAIN := 0.035
const SIDEWALK_NOISE_JITTER := 0.012
const SIDEWALK_SEAM_SCALE := 0.72
const SIDEWALK_GREEN_TINT := 0.99
const SIDEWALK_BLUE_TINT := 0.985
const GROUND_BASE := 0.245
const GROUND_NOISE_GAIN := 0.03
const GROUND_NOISE_JITTER := 0.012
const GROUND_RED_TINT := 0.82
const GROUND_GREEN_TINT := 1.05
const GROUND_BLUE_TINT := 0.72
const GROUND_CELL_COLOR := Color(0.4, 0.47, 0.37)
const GROUND_CELL_BLEND := 0.35

# @AI:VAR asphalt is procedural in the shader, blended with Asphalt002 8K PBR textures
const ASPHALT_SHADER := preload("res://scripts/mesh/texture/asphalt.gdshader")
const MARKING_SHADER := preload("res://scripts/mesh/texture/marking.gdshader")
const GIZMO_SHADER := preload("res://scripts/mesh/texture/gizmo.gdshader")
const ASPHALT_ALBEDO := preload("res://materials/asphalt/1/Asphalt002_8K_Color_seamless.jpg")
const ASPHALT_NORMAL := preload("res://materials/asphalt/1/Asphalt002_8K_NormalGL_seamless.jpg")
const ASPHALT_ROUGH := preload("res://materials/asphalt/1/Asphalt002_8K_Roughness_seamless.jpg")
const ASPHALT_AO := preload("res://materials/asphalt/1/Asphalt002_8K_AO_seamless.png")

# @AI:VAR material tuning
const SIDEWALK_ROUGHNESS := 0.9
const GROUND_ROUGHNESS := 1.0

# @AI:VAR gizmo tuning: rim light gives the unlit markers a polished edge
const GIZMO_RIM_POWER := 2.6
const GIZMO_RIM_GAIN := 0.8
const GIZMO_RIM_WHITEN := 0.6
const PREVIEW_RIM_GAIN := 0.2
const PREVIEW_BORDER_WIDTH := 0.04
const PREVIEW_BORDER_GAIN := 0.95

# @AI:VAR gizmo hover: washed fill + hot rim so the pickable gizmo pops under the cursor
const GIZMO_HOVER_WHITEN := 0.45
const GIZMO_HOVER_RIM_GAIN := 1.45

# @AI:VAR median strips: grey belt, steel rail
const MEDIAN_GREEN_COLOR := Color(0.62, 0.62, 0.6)
const MEDIAN_RAIL_COLOR := Color(0.68, 0.7, 0.72)
const MEDIAN_GREEN_ROUGHNESS := 0.9
const MEDIAN_RAIL_ROUGHNESS := 0.45
const MEDIAN_RAIL_METALLIC := 0.55

# @AI:VAR arrow sticker decal: tinted like white paint, alpha cut keeps it depth-stable
const ARROW_STICKER_TINT := Color(0.78, 0.79, 0.76)
const ARROW_STICKER_ROUGHNESS := 0.9
const ARROW_STICKER_ALPHA_CUT := 0.35

# @AI:VAR explicit caches: one slot per texture/material family, no string keys
static var _sidewalk_texture: Texture2D
static var _ground_texture: Texture2D
static var _asphalt_material: ShaderMaterial
static var _sidewalk_material: StandardMaterial3D
static var _ground_material: StandardMaterial3D
static var _median_green_material: StandardMaterial3D
static var _median_rail_material: StandardMaterial3D
static var _marking_materials: Dictionary[Color, ShaderMaterial] = {}
static var _tint_materials: Dictionary[Color, ShaderMaterial] = {}
static var _gizmo_materials: Dictionary[Color, ShaderMaterial] = {}
static var _gizmo_hover_materials: Dictionary[Color, ShaderMaterial] = {}
static var _preview_material: ShaderMaterial


# @AI:FN =>road_mesh_builder.setup via sidewalk_material ; tile grid + seam darkening
static func sidewalk_texture() -> Texture2D:
	if _sidewalk_texture != null:
		return _sidewalk_texture
	var img := Image.create(SIZE, SIZE, false, Image.FORMAT_RGB8)
	var noise := FastNoiseLite.new()
	noise.seed = SIDEWALK_SEED
	noise.noise_type = FastNoiseLite.TYPE_VALUE
	noise.frequency = SIDEWALK_FREQUENCY
	var rng := RandomNumberGenerator.new()
	rng.seed = SIDEWALK_RNG_SEED
	# @AI:WHY checker offset + 1px dark seam reads as paving slabs at any uv_scale
	for y in SIZE:
		for x in SIZE:
			var tx := int(floor(float(x) / float(SIDEWALK_TILE)))
			var ty := int(floor(float(y) / float(SIDEWALK_TILE)))
			var base := SIDEWALK_BASE
			if (tx + ty) % 2 == 0:
				base += SIDEWALK_CHECKER_GAIN
			var value := base + noise.get_noise_2d(float(x), float(y)) * SIDEWALK_NOISE_GAIN
			value += rng.randf_range(-SIDEWALK_NOISE_JITTER, SIDEWALK_NOISE_JITTER)
			if x % SIDEWALK_TILE <= SIDEWALK_SEAM_WIDTH or y % SIDEWALK_TILE <= SIDEWALK_SEAM_WIDTH:
				value *= SIDEWALK_SEAM_SCALE
			img.set_pixel(x, y, Color(value, value * SIDEWALK_GREEN_TINT, value * SIDEWALK_BLUE_TINT))
	img.generate_mipmaps()
	_sidewalk_texture = ImageTexture.create_from_image(img)
	return _sidewalk_texture


# @AI:FN =>main_base.gd:_setup_world via ground_material ; green-gray grass, cell grid
static func ground_texture() -> Texture2D:
	if _ground_texture != null:
		return _ground_texture
	var img := Image.create(SIZE, SIZE, false, Image.FORMAT_RGB8)
	var noise := FastNoiseLite.new()
	noise.seed = GROUND_SEED
	noise.noise_type = FastNoiseLite.TYPE_SIMPLEX
	noise.frequency = GROUND_FREQUENCY
	var rng := RandomNumberGenerator.new()
	rng.seed = GROUND_RNG_SEED
	for y in SIZE:
		for x in SIZE:
			var n := noise.get_noise_2d(float(x), float(y)) * GROUND_NOISE_GAIN
			var value := GROUND_BASE + n + rng.randf_range(-GROUND_NOISE_JITTER, GROUND_NOISE_JITTER)
			var color := Color(value * GROUND_RED_TINT, value * GROUND_GREEN_TINT, value * GROUND_BLUE_TINT)
			if x % GROUND_CELL == 0 or y % GROUND_CELL == 0:
				color = color.lerp(GROUND_CELL_COLOR, GROUND_CELL_BLEND)
			img.set_pixel(x, y, color)
	img.generate_mipmaps()
	_ground_texture = ImageTexture.create_from_image(img)
	return _ground_texture


# @AI:BLOCK tags=material.cache,filter
# @AI:FN <=asphalt_material, lane_tint_material ; same 8K PBR map set on both asphalt shaders
static func _bind_asphalt_maps(mat: ShaderMaterial) -> void:
	mat.shader = ASPHALT_SHADER
	mat.set_shader_parameter("albedo_tex", ASPHALT_ALBEDO)
	mat.set_shader_parameter("normal_tex", ASPHALT_NORMAL)
	mat.set_shader_parameter("roughness_tex", ASPHALT_ROUGH)
	mat.set_shader_parameter("ao_tex", ASPHALT_AO)


# @AI:FN =>road_mesh_builder.setup ; all noise lives in the shader, no texture upload
static func asphalt_material() -> ShaderMaterial:
	if _asphalt_material != null:
		return _asphalt_material
	var mat := ShaderMaterial.new()
	_bind_asphalt_maps(mat)
	_asphalt_material = mat
	return _asphalt_material


# @AI:FN =>road_mesh_builder.setup ; shares sidewalk_texture, slightly smoother than asphalt
static func sidewalk_material() -> StandardMaterial3D:
	if _sidewalk_material != null:
		return _sidewalk_material
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = sidewalk_texture()
	mat.roughness = SIDEWALK_ROUGHNESS
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	_sidewalk_material = mat
	return _sidewalk_material


# @AI:FN =>main_base.gd:_setup_world ; caller overrides uv1_scale for ground tiling
static func ground_material() -> StandardMaterial3D:
	if _ground_material != null:
		return _ground_material
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = ground_texture()
	mat.roughness = GROUND_ROUGHNESS
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	mat.uv1_scale = Vector3.ONE
	_ground_material = mat
	return _ground_material


# @AI:FN =>road_mesh_builder.setup (white/yellow) ; lit paint shader keeps relief and sheen
# @AI:VAR cache key is the color itself: no string encoding
static func marking_material(color: Color) -> ShaderMaterial:
	if _marking_materials.has(color):
		return _marking_materials[color]
	var mat := ShaderMaterial.new()
	mat.shader = MARKING_SHADER
	mat.set_shader_parameter("albedo_color", color)
	_marking_materials[color] = mat
	return mat


# @AI:FN =>road_mesh_builder._setup_arrow_stickers ; textured decal, alpha scissor avoids sorting
static func arrow_sticker_material(texture: Texture2D) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_texture = texture
	mat.albedo_color = ARROW_STICKER_TINT
	mat.roughness = ARROW_STICKER_ROUGHNESS
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
	mat.alpha_scissor_threshold = ARROW_STICKER_ALPHA_CUT
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS_ANISOTROPIC
	return mat


# @AI:FN =>road_mesh_builder.gd:setup (selection + hover highlight layers)
# @AI:WHY NOT cached: callers mutate uv/alpha per instance
static func marker_material(color: Color) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return mat


# @AI:FN =>marker_factory.gd:_make_ring, _make_core, _make_pin, _make_link ; rim-lit gizmo body, cached per colour
static func gizmo_material(color: Color) -> ShaderMaterial:
	if _gizmo_materials.has(color):
		return _gizmo_materials[color]
	var mat := ShaderMaterial.new()
	mat.shader = GIZMO_SHADER
	mat.set_shader_parameter("base_color", color)
	mat.set_shader_parameter("rim_color", color.lerp(Color.WHITE, GIZMO_RIM_WHITEN))
	mat.set_shader_parameter("rim_power", GIZMO_RIM_POWER)
	mat.set_shader_parameter("rim_gain", GIZMO_RIM_GAIN)
	_gizmo_materials[color] = mat
	return _gizmo_materials[color]


# @AI:FN =>marker_factory.gd:_set_hover_gizmo ; same body, white-hot rim for the hovered gizmo
static func gizmo_hover_material(color: Color) -> ShaderMaterial:
	if _gizmo_hover_materials.has(color):
		return _gizmo_hover_materials[color]
	var mat := ShaderMaterial.new()
	mat.shader = GIZMO_SHADER
	mat.set_shader_parameter("base_color", color.lerp(Color.WHITE, GIZMO_HOVER_WHITEN))
	mat.set_shader_parameter("rim_color", Color.WHITE)
	mat.set_shader_parameter("rim_power", GIZMO_RIM_POWER)
	mat.set_shader_parameter("rim_gain", GIZMO_HOVER_RIM_GAIN)
	_gizmo_hover_materials[color] = mat
	return _gizmo_hover_materials[color]


# @AI:FN =>marker_factory.gd:_setup_markers ; preview gizmo only, same shader, uv border marks both curbs
static func gizmo_border_material(color: Color) -> ShaderMaterial:
	if _preview_material != null:
		return _preview_material
	var mat := ShaderMaterial.new()
	mat.shader = GIZMO_SHADER
	mat.set_shader_parameter("base_color", color)
	mat.set_shader_parameter("rim_color", color.lerp(Color.WHITE, GIZMO_RIM_WHITEN))
	mat.set_shader_parameter("rim_gain", PREVIEW_RIM_GAIN)
	mat.set_shader_parameter("border_width", PREVIEW_BORDER_WIDTH)
	mat.set_shader_parameter("border_gain", PREVIEW_BORDER_GAIN)
	_preview_material = mat
	return _preview_material


# @AI:FN =>road_mesh_builder.setup (bus/bike) ; same asphalt shader, pigment swapped
# @AI:WHY tint_amount=1: the layer is opaque paint, matching the asphalt surface underneath
static func lane_tint_material(color: Color) -> ShaderMaterial:
	if _tint_materials.has(color):
		return _tint_materials[color]
	var mat := ShaderMaterial.new()
	_bind_asphalt_maps(mat)
	mat.set_shader_parameter("tint_color", Vector3(color.r, color.g, color.b))
	mat.set_shader_parameter("tint_amount", 1.0)
	_tint_materials[color] = mat
	return mat


# @AI:FN =>road_mesh_builder.setup (median green) ; solid grey belt, no texture
static func median_green_material() -> StandardMaterial3D:
	if _median_green_material != null:
		return _median_green_material
	var mat := StandardMaterial3D.new()
	mat.albedo_color = MEDIAN_GREEN_COLOR
	mat.roughness = MEDIAN_GREEN_ROUGHNESS
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_median_green_material = mat
	return _median_green_material


# @AI:FN =>road_mesh_builder.setup (median rail) ; metallic guardrail finish
static func median_rail_material() -> StandardMaterial3D:
	if _median_rail_material != null:
		return _median_rail_material
	var mat := StandardMaterial3D.new()
	mat.albedo_color = MEDIAN_RAIL_COLOR
	mat.metallic = MEDIAN_RAIL_METALLIC
	mat.roughness = MEDIAN_RAIL_ROUGHNESS
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_median_rail_material = mat
	return _median_rail_material
