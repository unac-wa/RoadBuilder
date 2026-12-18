class_name ProceduralTextures
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=texture_material_cache|deps=godot.Image,FastNoiseLite,RandomNumberGenerator,asphalt.gdshader,marking.gdshader,arrow_sticker.gdshader,gizmo.gdshader|callers=main.gd,road_mesh_builder.gd|risk=2
#@ai:tags=texture,material,asphalt,sidewalk,ground,marking,arrow,sticker,gizmo
# @AI:INVARIANT explicit static caches: second call returns the same instance
# @AI:INVARIANT albedo is grayscale-ish; markings and lane tints are lit paint shaders, no unshaded override
# @AI:INVARIANT cull disabled on all materials; SurfaceBuilder winding is already correct
# @AI:INVARIANT asphalt blends world-space procedural noise with UV-tiled Asphalt002 PBR maps

# @AI:VAR asphalt is procedural in the shader, blended with Asphalt002 8K PBR textures
const ASPHALT_SHADER := preload("res://scripts/mesh/texture/asphalt.gdshader")
const MARKING_SHADER := preload("res://scripts/mesh/texture/marking.gdshader")
const ARROW_STICKER_SHADER := preload("res://scripts/mesh/texture/arrow_sticker.gdshader")
const SURFACE_SHADER := preload("res://scripts/mesh/texture/surface.gdshader")
const GIZMO_SHADER := preload("res://scripts/mesh/texture/gizmo.gdshader")
const ASPHALT_ALBEDO := preload("res://materials/asphalt/1/Asphalt002_8K_Color_seamless.jpg")
const ASPHALT_NORMAL := preload("res://materials/asphalt/1/Asphalt002_8K_NormalGL_seamless.jpg")
const ASPHALT_ROUGH := preload("res://materials/asphalt/1/Asphalt002_8K_Roughness_seamless.jpg")
const ASPHALT_AO := preload("res://materials/asphalt/1/Asphalt002_8K_AO_seamless.png")
# @AI:VAR ground: brown mud with leaves, 4K Poly Haven set
const GROUND_ALBEDO := preload("res://materials/ground/1/brown_mud_leaves_01_diff_4k.jpg")
const GROUND_NORMAL := preload("res://materials/ground/1/brown_mud_leaves_01_nor_gl_4k.jpg")
const GROUND_ROUGH := preload("res://materials/ground/1/brown_mud_leaves_01_rough_4k.jpg")
const GROUND_AO := preload("res://materials/ground/1/brown_mud_leaves_01_ao_4k.jpg")
# @AI:VAR ground second set: blended in by a low-frequency mask to break the single-texture period
const GROUND2_ALBEDO := preload("res://materials/ground/2/Ground037_4K-JPG_Color.jpg")
const GROUND2_NORMAL := preload("res://materials/ground/2/Ground037_4K-JPG_NormalGL.jpg")
const GROUND2_ROUGH := preload("res://materials/ground/2/Ground037_4K-JPG_Roughness.jpg")
const GROUND2_AO := preload("res://materials/ground/2/Ground037_4K-JPG_AmbientOcclusion.jpg")
# @AI:VAR sidewalk: paving stones, same channel layout (Color / NormalGL / Roughness / AO)
const PAVEMENT_ALBEDO := preload("res://materials/pavement/2/PavingStones109_4K-JPG_Color.jpg")
const PAVEMENT_NORMAL := preload("res://materials/pavement/2/PavingStones109_4K-JPG_NormalGL.jpg")
const PAVEMENT_ROUGH := preload("res://materials/pavement/2/PavingStones109_4K-JPG_Roughness.jpg")
const PAVEMENT_AO := preload("res://materials/pavement/2/PavingStones109_4K-JPG_AmbientOcclusion.jpg")

# @AI:VAR material tuning
const SIDEWALK_ROUGHNESS := 0.9
const GROUND_ROUGHNESS := 1.0
# @AI:VAR tile metres: sidewalk uv unit is 2m, ground uv unit is one plane span
const SIDEWALK_TILE_METRES := 2.4
const SIDEWALK_UV_METRES := 2.0
const GROUND_TILE_METRES := 14.0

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

# @AI:VAR arrow sticker decal: bright white paint, bevel + rim shadow from the alpha silhouette
const ARROW_STICKER_TINT := Color(0.678, 0.689, 0.656, 1.0)
const ARROW_STICKER_ROUGHNESS := 0.75
const ARROW_STICKER_ALPHA_CUT := 0.35

# @AI:VAR explicit caches: one slot per material family, no string keys
static var _asphalt_material: ShaderMaterial
static var _sidewalk_material: ShaderMaterial
static var _ground_material: ShaderMaterial
static var _median_green_material: StandardMaterial3D
static var _median_rail_material: StandardMaterial3D
static var _marking_materials: Dictionary[Color, ShaderMaterial] = {}
static var _tint_materials: Dictionary[Color, ShaderMaterial] = {}
static var _arrow_sticker_materials: Dictionary[int, ShaderMaterial] = {}
static var _gizmo_materials: Dictionary[Color, ShaderMaterial] = {}
static var _gizmo_hover_materials: Dictionary[Color, ShaderMaterial] = {}
static var _preview_material: ShaderMaterial


# @AI:FN <=sidewalk_material, ground_material ; shared surface shader, only the map set differs
static func _bind_surface_maps(mat: ShaderMaterial, albedo: Texture2D, normal: Texture2D, rough: Texture2D, ao: Texture2D, tile_uv_scale: float) -> void:
	mat.shader = SURFACE_SHADER
	mat.set_shader_parameter(&"albedo_tex", albedo)
	mat.set_shader_parameter(&"normal_tex", normal)
	mat.set_shader_parameter(&"roughness_tex", rough)
	mat.set_shader_parameter(&"ao_tex", ao)
	mat.set_shader_parameter(&"tile_uv_scale", tile_uv_scale)


# @AI:FN =>road_mesh_builder.setup ; pavement slabs, sidewalk uv unit is 2m
static func sidewalk_material() -> ShaderMaterial:
	if _sidewalk_material != null:
		return _sidewalk_material
	var mat := ShaderMaterial.new()
	_bind_surface_maps(mat, PAVEMENT_ALBEDO, PAVEMENT_NORMAL, PAVEMENT_ROUGH, PAVEMENT_AO, SIDEWALK_UV_METRES / SIDEWALK_TILE_METRES)
	mat.set_shader_parameter(&"albedo_gain", 0.78)
	mat.set_shader_parameter(&"albedo_tint", Color(0.97, 0.98, 1.0))
	mat.set_shader_parameter(&"roughness_base", SIDEWALK_ROUGHNESS)
	mat.set_shader_parameter(&"normal_strength", 0.68)
	mat.set_shader_parameter(&"macro_strength", 0.2)
	_sidewalk_material = mat
	return _sidewalk_material


# @AI:FN =>main_base.gd:_setup_ground ; caller overrides tile_uv_scale for the ground plane span
static func ground_material() -> ShaderMaterial:
	if _ground_material != null:
		return _ground_material
	var mat := ShaderMaterial.new()
	_bind_surface_maps(mat, GROUND_ALBEDO, GROUND_NORMAL, GROUND_ROUGH, GROUND_AO, 1.0)
	mat.set_shader_parameter(&"albedo_gain", 0.66)
	mat.set_shader_parameter(&"albedo_tint", Color(0.92, 0.93, 0.9))
	mat.set_shader_parameter(&"roughness_base", GROUND_ROUGHNESS)
	mat.set_shader_parameter(&"normal_strength", 0.82)
	mat.set_shader_parameter(&"macro_strength", 0.24)
	mat.set_shader_parameter(&"macro2_strength", 0.1)
	# @AI:WHY ground only: pavement joints must stay crisp, dirt tiles are what the eye catches
	mat.set_shader_parameter(&"mirror_tiling", 1.0)
	mat.set_shader_parameter(&"albedo_tex2", GROUND2_ALBEDO)
	mat.set_shader_parameter(&"normal_tex2", GROUND2_NORMAL)
	mat.set_shader_parameter(&"roughness_tex2", GROUND2_ROUGH)
	mat.set_shader_parameter(&"ao_tex2", GROUND2_AO)
	mat.set_shader_parameter(&"blend_scale", 0.02)
	mat.set_shader_parameter(&"blend_strength", 0.42)
	mat.set_shader_parameter(&"uv_scale2", 0.35)
	mat.set_shader_parameter(&"albedo_gain2", 0.58)
	_ground_material = mat
	return _ground_material


# @AI:BLOCK tags=material.cache,filter
# @AI:FN <=asphalt_material, lane_tint_material ; same 8K PBR map set on both asphalt shaders
static func _bind_asphalt_maps(mat: ShaderMaterial) -> void:
	mat.shader = ASPHALT_SHADER
	mat.set_shader_parameter(&"albedo_tex", ASPHALT_ALBEDO)
	mat.set_shader_parameter(&"normal_tex", ASPHALT_NORMAL)
	mat.set_shader_parameter(&"roughness_tex", ASPHALT_ROUGH)
	mat.set_shader_parameter(&"ao_tex", ASPHALT_AO)


# @AI:FN =>road_mesh_builder.setup ; all noise lives in the shader, no texture upload
static func asphalt_material() -> ShaderMaterial:
	if _asphalt_material != null:
		return _asphalt_material
	var mat := ShaderMaterial.new()
	_bind_asphalt_maps(mat)
	_asphalt_material = mat
	return _asphalt_material


# @AI:FN =>road_mesh_builder.setup (white/yellow) ; lit paint shader keeps relief and sheen
# @AI:VAR cache key is the color itself: no string encoding
static func marking_material(color: Color) -> ShaderMaterial:
	if _marking_materials.has(color):
		return _marking_materials[color]
	var mat := ShaderMaterial.new()
	mat.shader = MARKING_SHADER
	mat.set_shader_parameter(&"albedo_color", color)
	_marking_materials[color] = mat
	return mat


# @AI:FN =>road_mesh_builder._setup_arrow_stickers ; paint shader, same relief language as markings
# @AI:VAR cache key is the texture instance: one sticker sheet, one material
static func arrow_sticker_material(texture: Texture2D) -> ShaderMaterial:
	var key := texture.get_instance_id()
	if _arrow_sticker_materials.has(key):
		return _arrow_sticker_materials[key]
	var mat := ShaderMaterial.new()
	mat.shader = ARROW_STICKER_SHADER
	mat.set_shader_parameter(&"albedo_texture", texture)
	mat.set_shader_parameter(&"albedo_color", ARROW_STICKER_TINT)
	mat.set_shader_parameter(&"alpha_cut", ARROW_STICKER_ALPHA_CUT)
	mat.set_shader_parameter(&"edge_aspect", float(texture.get_width()) / float(maxi(texture.get_height(), 1)))
	mat.set_shader_parameter(&"roughness_paint", ARROW_STICKER_ROUGHNESS)
	_arrow_sticker_materials[key] = mat
	return mat


# @AI:FN =>road_mesh_builder.gd:setup (selection + hover highlight layers)
# @AI:WHY NOT cached: callers mutate uv/alpha per instance
static func marker_material(color: Color) -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_BACK
	return mat


# @AI:FN =>marker_factory.gd:_make_ring, _make_core, _make_pin, _make_link ; rim-lit gizmo body, cached per colour
static func gizmo_material(color: Color) -> ShaderMaterial:
	if _gizmo_materials.has(color):
		return _gizmo_materials[color]
	var mat := ShaderMaterial.new()
	mat.shader = GIZMO_SHADER
	mat.set_shader_parameter(&"base_color", color)
	mat.set_shader_parameter(&"rim_color", color.lerp(Color.WHITE, GIZMO_RIM_WHITEN))
	mat.set_shader_parameter(&"rim_power", GIZMO_RIM_POWER)
	mat.set_shader_parameter(&"rim_gain", GIZMO_RIM_GAIN)
	_gizmo_materials[color] = mat
	return _gizmo_materials[color]


# @AI:FN =>marker_factory.gd:_set_hover_gizmo ; same body, white-hot rim for the hovered gizmo
static func gizmo_hover_material(color: Color) -> ShaderMaterial:
	if _gizmo_hover_materials.has(color):
		return _gizmo_hover_materials[color]
	var mat := ShaderMaterial.new()
	mat.shader = GIZMO_SHADER
	mat.set_shader_parameter(&"base_color", color.lerp(Color.WHITE, GIZMO_HOVER_WHITEN))
	mat.set_shader_parameter(&"rim_color", Color.WHITE)
	mat.set_shader_parameter(&"rim_power", GIZMO_RIM_POWER)
	mat.set_shader_parameter(&"rim_gain", GIZMO_HOVER_RIM_GAIN)
	_gizmo_hover_materials[color] = mat
	return _gizmo_hover_materials[color]


# @AI:FN =>marker_factory.gd:_setup_markers ; preview gizmo only, same shader, uv border marks both curbs
static func gizmo_border_material(color: Color) -> ShaderMaterial:
	if _preview_material != null:
		return _preview_material
	var mat := ShaderMaterial.new()
	mat.shader = GIZMO_SHADER
	mat.set_shader_parameter(&"base_color", color)
	mat.set_shader_parameter(&"rim_color", color.lerp(Color.WHITE, GIZMO_RIM_WHITEN))
	mat.set_shader_parameter(&"rim_gain", PREVIEW_RIM_GAIN)
	mat.set_shader_parameter(&"border_width", PREVIEW_BORDER_WIDTH)
	mat.set_shader_parameter(&"border_gain", PREVIEW_BORDER_GAIN)
	_preview_material = mat
	return _preview_material


# @AI:FN =>road_mesh_builder.setup (bus/bike) ; same asphalt shader, pigment swapped
# @AI:WHY tint_amount=1: the layer is opaque paint, matching the asphalt surface underneath
static func lane_tint_material(color: Color) -> ShaderMaterial:
	if _tint_materials.has(color):
		return _tint_materials[color]
	var mat := ShaderMaterial.new()
	_bind_asphalt_maps(mat)
	mat.set_shader_parameter(&"tint_color", Vector3(color.r, color.g, color.b))
	mat.set_shader_parameter(&"tint_amount", 1.0)
	_tint_materials[color] = mat
	return mat


# @AI:FN =>road_mesh_builder.setup (median green) ; solid grey belt, no texture
static func median_green_material() -> StandardMaterial3D:
	if _median_green_material != null:
		return _median_green_material
	var mat := StandardMaterial3D.new()
	mat.albedo_color = MEDIAN_GREEN_COLOR
	mat.roughness = MEDIAN_GREEN_ROUGHNESS
	mat.cull_mode = BaseMaterial3D.CULL_BACK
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
	mat.cull_mode = BaseMaterial3D.CULL_BACK
	_median_rail_material = mat
	return _median_rail_material
