class_name GraphicsQuality
extends Node

enum Preset { LOW, MEDIUM, HIGH }

const STORAGE_PATH := "user://graphics_quality.cfg"
const SECTION := "graphics"
const OVERRIDES_SECTION := "overrides"
const GROUND_UV_SCALE := 900.0 / 14.0
const SIDEWALK_UV_SCALE := 2.0 / 2.4

const PRESET_NAMES: Array[String] = ["low", "medium", "high"]
const PRESETS: Array[Dictionary] = [
	{
		&"shadows_enabled": true,
		&"shadow_blur": 0.0,
		&"shadow_distance_m": 700.0,
		&"ssao_enabled": false,
		&"ssao_intensity": 0.0,
		&"ssao_radius": 0.9,
		&"ssil_enabled": false,
		&"ssil_intensity": 0.0,
		&"ssil_radius": 2.5,
		&"ambient_energy": 0.34,
		&"sun_energy": 1.55,
		&"camera_far_m": 1600.0,
		&"road_view_distance_m": 700.0,
		&"prop_view_distance_m": 700.0,
	},
	{
		&"shadows_enabled": true,
		&"shadow_blur": 0.7,
		&"shadow_distance_m": 1300.0,
		&"ssao_enabled": true,
		&"ssao_intensity": 1.05,
		&"ssao_radius": 0.9,
		&"ssil_enabled": false,
		&"ssil_intensity": 0.0,
		&"ssil_radius": 2.5,
		&"ambient_energy": 0.34,
		&"sun_energy": 1.55,
		&"camera_far_m": 2400.0,
		&"road_view_distance_m": 1100.0,
		&"prop_view_distance_m": 1000.0,
	},
	{
		&"shadows_enabled": true,
		&"shadow_blur": 1.2,
		&"shadow_distance_m": 2200.0,
		&"ssao_enabled": true,
		&"ssao_intensity": 1.3,
		&"ssao_radius": 0.9,
		&"ssil_enabled": true,
		&"ssil_intensity": 0.3,
		&"ssil_radius": 2.5,
		&"ambient_energy": 0.34,
		&"sun_energy": 1.55,
		&"camera_far_m": 3100.0,
		&"road_view_distance_m": 1500.0,
		&"prop_view_distance_m": 1500.0,
	},
]

const MATERIAL_DEFAULTS: Dictionary[StringName, Variant] = {
	&"asphalt_albedo_gain": 0.7,
	&"asphalt_base_brightness": 0.15,
	&"asphalt_albedo_tint": Color.WHITE,
	&"asphalt_roughness": 0.92,
	&"asphalt_normal_strength": 0.14,
	&"asphalt_texture_scale": 1.0,
	&"asphalt_aggregate_scale": 75.0,
	&"asphalt_crack_amount": 0.18,
	&"asphalt_crack_width": 0.025,
	&"asphalt_weathering_strength": 0.18,
	&"ground_albedo_gain": 0.66,
	&"ground_albedo_tint": Color(0.92, 0.93, 0.9),
	&"ground_roughness": 1.0,
	&"ground_normal_strength": 0.82,
	&"ground_texture_scale": 1.0,
	&"sidewalk_albedo_gain": 0.78,
	&"sidewalk_albedo_tint": Color(0.97, 0.98, 1.0),
	&"sidewalk_roughness": 0.9,
	&"sidewalk_normal_strength": 0.68,
	&"sidewalk_texture_scale": 1.0,
}

const RANGES: Dictionary[StringName, Vector2] = {
	&"shadow_blur": Vector2(0.0, 4.0),
	&"shadow_distance_m": Vector2(64.0, 3000.0),
	&"ssao_intensity": Vector2(0.0, 4.0),
	&"ssao_radius": Vector2(0.1, 4.0),
	&"ssil_intensity": Vector2(0.0, 4.0),
	&"ssil_radius": Vector2(0.1, 8.0),
	&"ambient_energy": Vector2(0.0, 2.0),
	&"sun_energy": Vector2(0.0, 3.0),
	&"camera_far_m": Vector2(500.0, 5000.0),
	&"road_view_distance_m": Vector2(128.0, 3000.0),
	&"prop_view_distance_m": Vector2(128.0, 3000.0),
	&"asphalt_albedo_gain": Vector2(0.2, 1.5),
	&"asphalt_base_brightness": Vector2(0.3, 1.2),
	&"asphalt_roughness": Vector2(0.4, 1.0),
	&"asphalt_normal_strength": Vector2(0.0, 0.5),
	&"asphalt_texture_scale": Vector2(0.25, 4.0),
	&"asphalt_aggregate_scale": Vector2(3.0, 180.0),
	&"asphalt_crack_amount": Vector2(0.0, 1.0),
	&"asphalt_crack_width": Vector2(0.005, 0.2),
	&"asphalt_weathering_strength": Vector2(0.0, 0.6),
	&"ground_albedo_gain": Vector2(0.2, 1.6),
	&"ground_roughness": Vector2(0.3, 1.0),
	&"ground_normal_strength": Vector2(0.0, 1.5),
	&"ground_texture_scale": Vector2(0.25, 4.0),
	&"sidewalk_albedo_gain": Vector2(0.2, 1.6),
	&"sidewalk_roughness": Vector2(0.3, 1.0),
	&"sidewalk_normal_strength": Vector2(0.0, 1.5),
	&"sidewalk_texture_scale": Vector2(0.25, 4.0),
}

const BOOL_SETTINGS: Array[StringName] = [
	&"shadows_enabled",
	&"ssao_enabled",
	&"ssil_enabled",
]
const COLOR_SETTINGS: Array[StringName] = [
	&"asphalt_albedo_tint",
	&"ground_albedo_tint",
	&"sidewalk_albedo_tint",
]

@onready var _world_environment: WorldEnvironment = get_node("../WorldEnvironment")
@onready var _sun: DirectionalLight3D = get_node("../Sun")
@onready var _camera: Camera3D = get_node("../CameraRig/Camera3D")
@onready var _road_builder: RoadMeshBuilder = get_node("%RoadMeshBuilder")
@onready var _prop_builder: SidewalkPropBuilder = get_node("%SidewalkPropBuilder")

var _preset := Preset.HIGH
var _overrides: Dictionary[StringName, Variant] = {}


func _ready() -> void:
	_load_settings()
	call_deferred("_apply_settings")


func set_quality_preset(preset: int) -> void:
	if preset < Preset.LOW or preset > Preset.HIGH:
		return
	_preset = preset
	_overrides.clear()
	_apply_settings()
	_save_settings()


func get_quality_preset() -> int:
	return _preset


func get_quality_preset_name() -> String:
	return PRESET_NAMES[_preset]


func get_overrides() -> Dictionary[StringName, Variant]:
	return _overrides.duplicate()


func get_setting(key: StringName) -> Variant:
	if _overrides.has(key):
		return _overrides[key]
	if PRESETS[_preset].has(key):
		return PRESETS[_preset][key]
	return MATERIAL_DEFAULTS.get(key)


func set_override(key: StringName, value: Variant) -> bool:
	if not PRESETS[_preset].has(key) and not MATERIAL_DEFAULTS.has(key):
		return false
	var normalized: Variant
	if BOOL_SETTINGS.has(key):
		if typeof(value) != TYPE_BOOL:
			return false
		normalized = value
	elif COLOR_SETTINGS.has(key):
		if typeof(value) != TYPE_COLOR:
			return false
		var color: Color = value
		normalized = _clamp_color(color)
	else:
		if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
			return false
		if not RANGES.has(key):
			return false
		normalized = clampf(float(value), RANGES[key].x, RANGES[key].y)
	_overrides[key] = normalized
	_apply_settings()
	_save_settings()
	return true


func clear_overrides() -> void:
	_overrides.clear()
	_apply_settings()
	_save_settings()


func clear_override(key: StringName) -> bool:
	if not _overrides.has(key):
		return false
	_overrides.erase(key)
	_apply_settings()
	_save_settings()
	return true


func _apply_settings() -> void:
	var environment := _world_environment.environment
	_sun.shadow_enabled = bool(get_setting(&"shadows_enabled"))
	_sun.shadow_blur = float(get_setting(&"shadow_blur"))
	_sun.light_energy = float(get_setting(&"sun_energy"))
	_camera.far = float(get_setting(&"camera_far_m"))
	(_world_environment.get_parent() as Node).call("set_graphics_shadow_distance_limit", float(get_setting(&"shadow_distance_m")))
	_road_builder.set_view_distance(float(get_setting(&"road_view_distance_m")))
	_prop_builder.set_view_distance(float(get_setting(&"prop_view_distance_m")))
	environment.ssao_enabled = bool(get_setting(&"ssao_enabled"))
	environment.ssao_intensity = float(get_setting(&"ssao_intensity"))
	environment.ssao_radius = float(get_setting(&"ssao_radius"))
	environment.ssil_enabled = bool(get_setting(&"ssil_enabled"))
	environment.ssil_intensity = float(get_setting(&"ssil_intensity"))
	environment.ssil_radius = float(get_setting(&"ssil_radius"))
	environment.ambient_light_energy = float(get_setting(&"ambient_energy"))
	_apply_material_settings()


func _apply_material_settings() -> void:
	var asphalt := ProceduralTextures.asphalt_material()
	asphalt.set_shader_parameter(&"albedo_gain", get_setting(&"asphalt_albedo_gain"))
	asphalt.set_shader_parameter(&"asphalt_scale", get_setting(&"asphalt_base_brightness"))
	asphalt.set_shader_parameter(&"albedo_tint", get_setting(&"asphalt_albedo_tint"))
	asphalt.set_shader_parameter(&"roughness_base", get_setting(&"asphalt_roughness"))
	asphalt.set_shader_parameter(&"normal_tex_strength", get_setting(&"asphalt_normal_strength"))
	asphalt.set_shader_parameter(&"tile_scale", get_setting(&"asphalt_texture_scale"))
	asphalt.set_shader_parameter(&"aggregate_scale", get_setting(&"asphalt_aggregate_scale"))
	asphalt.set_shader_parameter(&"crack_amount", get_setting(&"asphalt_crack_amount"))
	asphalt.set_shader_parameter(&"crack_width", get_setting(&"asphalt_crack_width"))
	asphalt.set_shader_parameter(&"stain_strength", get_setting(&"asphalt_weathering_strength"))

	var ground := ProceduralTextures.ground_material()
	ground.set_shader_parameter(&"albedo_gain", get_setting(&"ground_albedo_gain"))
	ground.set_shader_parameter(&"albedo_tint", get_setting(&"ground_albedo_tint"))
	ground.set_shader_parameter(&"roughness_base", get_setting(&"ground_roughness"))
	ground.set_shader_parameter(&"normal_strength", get_setting(&"ground_normal_strength"))
	ground.set_shader_parameter(&"tile_uv_scale", GROUND_UV_SCALE * float(get_setting(&"ground_texture_scale")))

	var sidewalk := ProceduralTextures.sidewalk_material()
	sidewalk.set_shader_parameter(&"albedo_gain", get_setting(&"sidewalk_albedo_gain"))
	sidewalk.set_shader_parameter(&"albedo_tint", get_setting(&"sidewalk_albedo_tint"))
	sidewalk.set_shader_parameter(&"roughness_base", get_setting(&"sidewalk_roughness"))
	sidewalk.set_shader_parameter(&"normal_strength", get_setting(&"sidewalk_normal_strength"))
	sidewalk.set_shader_parameter(&"tile_uv_scale", SIDEWALK_UV_SCALE * float(get_setting(&"sidewalk_texture_scale")))


func _load_settings() -> void:
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) != OK:
		return
	var preset_name := String(config.get_value(SECTION, "preset", "high"))
	var preset_index := PRESET_NAMES.find(preset_name)
	if preset_index >= Preset.LOW:
		_preset = preset_index
	if config.has_section(OVERRIDES_SECTION):
		for key: String in config.get_section_keys(OVERRIDES_SECTION):
			var setting := StringName(key)
			var value: Variant = config.get_value(OVERRIDES_SECTION, key)
			if not PRESETS[_preset].has(setting) and not MATERIAL_DEFAULTS.has(setting):
				continue
			var normalized = _normalize_setting(setting, value)
			if normalized != null:
				_overrides[setting] = normalized


func _normalize_setting(key: StringName, value: Variant) -> Variant:
	if BOOL_SETTINGS.has(key):
		return value if typeof(value) == TYPE_BOOL else null
	if COLOR_SETTINGS.has(key):
		if typeof(value) != TYPE_COLOR:
			return null
		var color: Color = value
		return _clamp_color(color)
	if typeof(value) != TYPE_INT and typeof(value) != TYPE_FLOAT:
		return null
	if not RANGES.has(key):
		return null
	return clampf(float(value), RANGES[key].x, RANGES[key].y)


func _clamp_color(value: Color) -> Color:
	return Color(
		clampf(value.r, 0.0, 1.5),
		clampf(value.g, 0.0, 1.5),
		clampf(value.b, 0.0, 1.5),
		1.0
	)


func _color_vector(value: Color) -> Vector3:
	return Vector3(value.r, value.g, value.b)


func _save_settings() -> void:
	var config := ConfigFile.new()
	config.set_value(SECTION, "preset", get_quality_preset_name())
	for key: StringName in _overrides:
		config.set_value(OVERRIDES_SECTION, String(key), _overrides[key])
	var error := config.save(STORAGE_PATH)
	if error != OK:
		push_warning("Graphics quality settings could not be saved: %s" % STORAGE_PATH)
