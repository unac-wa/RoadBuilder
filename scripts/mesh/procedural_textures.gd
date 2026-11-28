class_name ProceduralTextures
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=texture_material_cache|deps=godot.Image,FastNoiseLite,RandomNumberGenerator,asphalt.gdshader|callers=main.gd,road_mesh_builder.gd|risk=2
#@ai:tags=texture,material,asphalt,sidewalk,ground,marking
# @AI:INVARIANT explicit static caches: second call returns the same instance
# @AI:INVARIANT albedo is grayscale-ish; markings/tints rely on unshaded override
# @AI:INVARIANT cull disabled on all materials; SurfaceBuilder winding is already correct
# @AI:INVARIANT asphalt albedo/normal/roughness derive from one wrapped lattice field: seamless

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
const SIDEWALK_BASE := 0.5
const SIDEWALK_CHECKER_GAIN := 0.022
const SIDEWALK_NOISE_GAIN := 0.035
const SIDEWALK_NOISE_JITTER := 0.012
const SIDEWALK_SEAM_SCALE := 0.72
const SIDEWALK_GREEN_TINT := 0.995
const SIDEWALK_BLUE_TINT := 0.965
const GROUND_BASE := 0.245
const GROUND_NOISE_GAIN := 0.03
const GROUND_NOISE_JITTER := 0.012
const GROUND_RED_TINT := 0.82
const GROUND_GREEN_TINT := 1.05
const GROUND_BLUE_TINT := 0.72
const GROUND_CELL_COLOR := Color(0.4, 0.47, 0.37)
const GROUND_CELL_BLEND := 0.35

# @AI:VAR asphalt albedo: wrapped-lattice octaves; indices wrap so tiles match exactly
const ASPHALT_SEED := 11
const ASPHALT_RNG_SEED := 4242
const ASPHALT_CELL_MACRO := 8
const ASPHALT_CELL_MID := 24
const ASPHALT_CELL_FINE := 64
const ASPHALT_WEIGHT_MACRO := 0.35
const ASPHALT_WEIGHT_MID := 0.35
const ASPHALT_WEIGHT_FINE := 0.3
const ASPHALT_BASE := 0.215
const ASPHALT_MOTTLE := 0.075
const ASPHALT_GRAIN_JITTER := 0.015
const ASPHALT_STONE_LEVEL := 0.7
const ASPHALT_STONE_CHANCE := 0.3
const ASPHALT_STONE_GAIN := 0.055
const ASPHALT_BLUE_TINT := 1.03

# @AI:VAR asphalt surface: height-derived normal map + low-freq roughness variation
const ASPHALT_NORMAL_STRENGTH := 2.4
const ASPHALT_ROUGH_BASE := 0.945
const ASPHALT_ROUGH_GAIN := 0.03

# @AI:VAR asphalt shader: world-space two-layer sampling; repetition is authored there
const ASPHALT_SHADER := preload("res://scripts/mesh/asphalt.gdshader")

# @AI:VAR material tuning
const SIDEWALK_ROUGHNESS := 0.9
const GROUND_ROUGHNESS := 1.0
const TINT_RENDER_PRIORITY := 1

# @AI:VAR median strips: green belt, steel rail, concrete block
const MEDIAN_GREEN_COLOR := Color(0.22, 0.44, 0.18)
const MEDIAN_BLOCK_COLOR := Color(0.62, 0.62, 0.6)
const MEDIAN_RAIL_COLOR := Color(0.68, 0.7, 0.72)
const MEDIAN_GREEN_ROUGHNESS := 1.0
const MEDIAN_BLOCK_ROUGHNESS := 0.9
const MEDIAN_RAIL_ROUGHNESS := 0.45
const MEDIAN_RAIL_METALLIC := 0.55

# @AI:VAR explicit caches: one slot per texture/material family, no string keys
static var _asphalt_texture: Texture2D
static var _asphalt_normal: Texture2D
static var _asphalt_roughness: Texture2D
static var _asphalt_height: PackedFloat32Array
static var _sidewalk_texture: Texture2D
static var _ground_texture: Texture2D
static var _asphalt_material: ShaderMaterial
static var _sidewalk_material: StandardMaterial3D
static var _ground_material: StandardMaterial3D
static var _median_green_material: StandardMaterial3D
static var _median_rail_material: StandardMaterial3D
static var _median_block_material: StandardMaterial3D
static var _marking_materials: Dictionary[Color, StandardMaterial3D] = {}


# @AI:BLOCK tags=texture.gen,noise
# @AI:WHY wrapped lattice noise: non-periodic noise leaves a visible 4m tile seam
static func _build_lattice(cells: int, seed_value: int) -> PackedFloat32Array:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	var data := PackedFloat32Array()
	data.resize(cells * cells)
	for index in data.size():
		data[index] = rng.randf()
	return data


# @AI:FN <=asphalt_texture ; index wrap is what makes the tile seam-free
# @AI:INVARIANT px in [0,SIZE) is the only input range; lattice coords wrap via cell modulo
static func _sample_lattice(data: PackedFloat32Array, cells: int, px: int, py: int) -> float:
	var fx := float(px) * float(cells) / float(SIZE)
	var fy := float(py) * float(cells) / float(SIZE)
	var x0 := int(floor(fx))
	var y0 := int(floor(fy))
	var tx := fx - float(x0)
	var ty := fy - float(y0)
	var sx := tx * tx * (3.0 - 2.0 * tx)
	var sy := ty * ty * (3.0 - 2.0 * ty)
	var xa := x0 % cells
	var xb := (x0 + 1) % cells
	var row_a := (y0 % cells) * cells
	var row_b := ((y0 + 1) % cells) * cells
	var top := lerpf(data[row_a + xa], data[row_a + xb], sx)
	var bottom := lerpf(data[row_b + xa], data[row_b + xb], sx)
	return lerpf(top, bottom, sy)


# @AI:FN <=asphalt_normal_texture ; wrapped neighbour lookup keeps the normal map seamless
static func _height_at(px: int, py: int) -> float:
	return _asphalt_height[posmod(py, SIZE) * SIZE + posmod(px, SIZE)]


# @AI:FN =>road_mesh_builder.setup via asphalt_material ; seeded noise, stable across runs
static func asphalt_texture() -> Texture2D:
	if _asphalt_texture != null:
		return _asphalt_texture
	var macro := _build_lattice(ASPHALT_CELL_MACRO, ASPHALT_SEED)
	var mid := _build_lattice(ASPHALT_CELL_MID, ASPHALT_SEED + 1)
	var fine := _build_lattice(ASPHALT_CELL_FINE, ASPHALT_SEED + 2)
	var rng := RandomNumberGenerator.new()
	rng.seed = ASPHALT_RNG_SEED
	var img := Image.create(SIZE, SIZE, false, Image.FORMAT_RGB8)
	_asphalt_height.resize(SIZE * SIZE)
	# @AI:WHY three octaves + height reuse: albedo and normal share one field
	for y in SIZE:
		for x in SIZE:
			var m := _sample_lattice(macro, ASPHALT_CELL_MACRO, x, y)
			var f := _sample_lattice(fine, ASPHALT_CELL_FINE, x, y)
			var h := m * ASPHALT_WEIGHT_MACRO
			h += _sample_lattice(mid, ASPHALT_CELL_MID, x, y) * ASPHALT_WEIGHT_MID
			h += f * ASPHALT_WEIGHT_FINE
			_asphalt_height[y * SIZE + x] = h
			var value := ASPHALT_BASE + (h - 0.5) * ASPHALT_MOTTLE
			value += rng.randf_range(-ASPHALT_GRAIN_JITTER, ASPHALT_GRAIN_JITTER)
			# @AI:WHY clustered stone: bright only where aggregate already peaks, no isolated dots
			if f > ASPHALT_STONE_LEVEL and rng.randf() < ASPHALT_STONE_CHANCE:
				value += ASPHALT_STONE_GAIN
			img.set_pixel(x, y, Color(value, value, value * ASPHALT_BLUE_TINT))
	# @AI:WHY mipmaps required: road quads are viewed at grazing angles
	img.generate_mipmaps()
	_asphalt_texture = ImageTexture.create_from_image(img)
	return _asphalt_texture


# @AI:FN <=asphalt_material ; height field -> tangent-space normal, tangent w from SurfaceBuilder
static func asphalt_normal_texture() -> Texture2D:
	if _asphalt_normal != null:
		return _asphalt_normal
	asphalt_texture()
	var img := Image.create(SIZE, SIZE, false, Image.FORMAT_RGB8)
	for y in SIZE:
		for x in SIZE:
			var dx := _height_at(x + 1, y) - _height_at(x - 1, y)
			var dy := _height_at(x, y + 1) - _height_at(x, y - 1)
			var normal := Vector3(-dx * ASPHALT_NORMAL_STRENGTH, -dy * ASPHALT_NORMAL_STRENGTH, 1.0).normalized()
			img.set_pixel(x, y, Color(normal.x * 0.5 + 0.5, normal.y * 0.5 + 0.5, normal.z * 0.5 + 0.5))
	img.generate_mipmaps()
	_asphalt_normal = ImageTexture.create_from_image(img)
	return _asphalt_normal


# @AI:FN <=asphalt_material ; green channel drives roughness; low-freq only, no grain shimmer
static func asphalt_roughness_texture() -> Texture2D:
	if _asphalt_roughness != null:
		return _asphalt_roughness
	var rough_lattice := _build_lattice(ASPHALT_CELL_MACRO, ASPHALT_SEED + 3)
	var img := Image.create(SIZE, SIZE, false, Image.FORMAT_RGB8)
	for y in SIZE:
		for x in SIZE:
			var rough := ASPHALT_ROUGH_BASE
			rough += (_sample_lattice(rough_lattice, ASPHALT_CELL_MACRO, x, y) - 0.5) * ASPHALT_ROUGH_GAIN
			img.set_pixel(x, y, Color(rough, rough, rough))
	img.generate_mipmaps()
	_asphalt_roughness = ImageTexture.create_from_image(img)
	return _asphalt_roughness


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
# @AI:FN =>road_mesh_builder.setup ; uv-independent: shader samples by world XZ
static func asphalt_material() -> ShaderMaterial:
	if _asphalt_material != null:
		return _asphalt_material
	var mat := ShaderMaterial.new()
	mat.shader = ASPHALT_SHADER
	mat.set_shader_parameter("albedo_tex", asphalt_texture())
	mat.set_shader_parameter("normal_tex", asphalt_normal_texture())
	mat.set_shader_parameter("roughness_tex", asphalt_roughness_texture())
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


# @AI:FN =>road_mesh_builder.setup (white/yellow) ; unshaded so shadows never dim paint
# @AI:VAR cache key is the color itself: no string encoding
static func marking_material(color: Color) -> StandardMaterial3D:
	if _marking_materials.has(color):
		return _marking_materials[color]
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_marking_materials[color] = mat
	return mat


# @AI:FN =>main_base.gd:_setup_markers ; =>road_mesh_builder.setup (selection ribbon)
# @AI:WHY NOT cached: callers mutate uv/alpha per instance
static func marker_material(color: Color) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	return mat


# @AI:FN =>road_mesh_builder.setup (bus/bike) ; flat overlay tint above asphalt
static func lane_tint_material(color: Color) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	# @AI:WHY transparent overlay above asphalt; no depth write
	mat.depth_draw_mode = BaseMaterial3D.DEPTH_DRAW_DISABLED
	mat.render_priority = TINT_RENDER_PRIORITY
	return mat


# @AI:FN =>road_mesh_builder.setup (median green) ; solid green belt, no texture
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


# @AI:FN =>road_mesh_builder.setup (median block) ; concrete barrier finish
static func median_block_material() -> StandardMaterial3D:
	if _median_block_material != null:
		return _median_block_material
	var mat := StandardMaterial3D.new()
	mat.albedo_color = MEDIAN_BLOCK_COLOR
	mat.roughness = MEDIAN_BLOCK_ROUGHNESS
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	_median_block_material = mat
	return _median_block_material
