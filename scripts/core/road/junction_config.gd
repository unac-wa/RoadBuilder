class_name JunctionConfig
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_config|deps=logger.gd|callers=road_state.gd,road_graph.gd,ramp_probe.gd,input_build.gd,mesh/road/ramp/ramp_paint.gd|risk=2
#@ai:tags=junction.config,threshold,clamp,cfg,tuning,external.params,corner.clip,ramp,gore
# @AI:INVARIANT every numeric value is clamped into RANGES on write
# @AI:INVARIANT a missing config file keeps the defaults and writes nothing to disk
# @AI:HAZARD set_value clamps NaN down to the lower bound: never trust a HUD field

# @AI:VAR external override file: one [junction] section, one key per field
const STORAGE_PATH := "user://junction_config.cfg"
const SECTION := "junction"

# @AI:VAR numeric bounds: single source of truth for every clamp
const RANGES: Dictionary[StringName, Vector2] = {
	&"weld_radius": Vector2(0.5, 10.0),
	&"capture_margin": Vector2(0.0, 10.0),
	&"min_arm_angle_deg": Vector2(5.0, 90.0),
	&"min_arm_gap": Vector2(0.0, 10.0),
	&"short_stub_length": Vector2(2.0, 50.0),
	&"max_trim_ratio": Vector2(0.1, 0.8),
	&"corner_radius": Vector2(0.0, 20.0),
	&"large_angle_deg": Vector2(90.0, 179.0),
	&"nose_extension_ratio": Vector2(0.0, 2.0),
	&"min_hull_area": Vector2(0.0, 100.0),
	&"corner_reach_ratio": Vector2(0.2, 1.0),
	&"corner_min_bulge": Vector2(0.0, 2.0),
	&"setback_clearance": Vector2(0.0, 2.0),
	&"ramp_max_angle_deg": Vector2(5.0, 60.0),
	&"ramp_mouth_tol": Vector2(0.1, 3.0),
	&"ramp_band_inside_tol": Vector2(0.0, 1.0),
	&"ramp_near_center_ratio": Vector2(0.1, 0.9),
	&"ramp_band_margin": Vector2(0.0, 2.0),
	&"ramp_tangent_dot_min": Vector2(-1.0, 1.0),
	&"ramp_gore_min_width": Vector2(0.0, 3.0),
	&"ramp_gore_line_width": Vector2(0.1, 1.0),
	&"ramp_gore_line_pitch": Vector2(0.5, 4.0),
}

# @AI:VAR boolean keys: 1.0 = on, 0.0 = off when reached through set_value/get_value
const BOOL_KEYS: Array[StringName] = [&"migration_enabled", &"debug_log", &"setback_enabled"]

# @AI:VAR junction tuning: read by the capture rules, the hull builder and the migration switch
static var weld_radius := 2.0
static var capture_margin := 1.0
static var min_arm_angle_deg := 15.0
static var min_arm_gap := 1.0
static var short_stub_length := 12.0
static var max_trim_ratio := 0.45
static var corner_radius := 3.0
static var large_angle_deg := 120.0
static var nose_extension_ratio := 0.5
static var min_hull_area := 0.5
static var corner_reach_ratio := 0.85
static var corner_min_bulge := 0.35
static var setback_clearance := 0.25
static var ramp_max_angle_deg := 35.0
static var ramp_mouth_tol := 1.0
static var ramp_band_inside_tol := 0.8
static var ramp_near_center_ratio := 0.5
static var ramp_band_margin := 0.5
static var ramp_tangent_dot_min := 0.5
static var ramp_gore_min_width := 0.5
static var ramp_gore_line_width := 0.45
static var ramp_gore_line_pitch := 1.45
static var migration_enabled := true
static var debug_log := true
static var setback_enabled := true


# @AI:FN <=main startup, settings apply ; absent file keeps the defaults, nothing is written
static func load_from_disk() -> void:
	var config := ConfigFile.new()
	if config.load(STORAGE_PATH) != OK or not config.has_section(SECTION):
		Log.info("junction config defaults path=%s" % STORAGE_PATH, "junction", "load_from_disk")
		return
	apply_dict(_section_dict(config))
	Log.info("junction config loaded path=%s keys=%d" % [STORAGE_PATH, to_dict().size()], "junction", "load_from_disk")


# @AI:FN <=settings apply button ; one [junction] section, one key per field
static func save_to_disk() -> void:
	var data := to_dict()
	var config := ConfigFile.new()
	for key in data:
		config.set_value(SECTION, key, data[key])
	var err := config.save(STORAGE_PATH)
	if err != OK:
		Log.warn("junction config save failed err=%d path=%s" % [err, STORAGE_PATH], "junction", "save_to_disk")
		return
	Log.info("junction config saved path=%s keys=%d" % [STORAGE_PATH, data.size()], "junction", "save_to_disk")


# @AI:FN <=save_to_disk, tests ; every field in one flat dictionary
static func to_dict() -> Dictionary[StringName, Variant]:
	return {
		&"weld_radius": weld_radius,
		&"capture_margin": capture_margin,
		&"min_arm_angle_deg": min_arm_angle_deg,
		&"min_arm_gap": min_arm_gap,
		&"short_stub_length": short_stub_length,
		&"max_trim_ratio": max_trim_ratio,
		&"corner_radius": corner_radius,
		&"large_angle_deg": large_angle_deg,
		&"nose_extension_ratio": nose_extension_ratio,
		&"min_hull_area": min_hull_area,
		&"corner_reach_ratio": corner_reach_ratio,
		&"corner_min_bulge": corner_min_bulge,
		&"setback_clearance": setback_clearance,
		&"ramp_max_angle_deg": ramp_max_angle_deg,
		&"ramp_mouth_tol": ramp_mouth_tol,
		&"ramp_band_inside_tol": ramp_band_inside_tol,
		&"ramp_near_center_ratio": ramp_near_center_ratio,
		&"ramp_band_margin": ramp_band_margin,
		&"ramp_tangent_dot_min": ramp_tangent_dot_min,
		&"ramp_gore_min_width": ramp_gore_min_width,
		&"ramp_gore_line_width": ramp_gore_line_width,
		&"ramp_gore_line_pitch": ramp_gore_line_pitch,
		&"migration_enabled": migration_enabled,
		&"debug_log": debug_log,
		&"setback_enabled": setback_enabled,
	}


# @AI:FN <=load_from_disk, tests ; missing keys keep the current value, unknown keys ignored
static func apply_dict(data: Dictionary) -> void:
	for key in data:
		var name := String(key)
		if not RANGES.has(name) and not BOOL_KEYS.has(name):
			continue
		var value: Variant = data[key]
		if not (value is float or value is int or value is bool):
			continue
		set_value(name, float(value))


# @AI:FN <=apply_dict, HUD tuning fields ; numeric keys clamp into RANGES, bool keys use >= 0.5
static func set_value(key: String, value: float) -> void:
	match key:
		&"weld_radius":
			weld_radius = _clamped(key, value)
		&"capture_margin":
			capture_margin = _clamped(key, value)
		&"min_arm_angle_deg":
			min_arm_angle_deg = _clamped(key, value)
		&"min_arm_gap":
			min_arm_gap = _clamped(key, value)
		&"short_stub_length":
			short_stub_length = _clamped(key, value)
		&"max_trim_ratio":
			max_trim_ratio = _clamped(key, value)
		&"corner_radius":
			corner_radius = _clamped(key, value)
		&"large_angle_deg":
			large_angle_deg = _clamped(key, value)
		&"nose_extension_ratio":
			nose_extension_ratio = _clamped(key, value)
		&"min_hull_area":
			min_hull_area = _clamped(key, value)
		&"corner_reach_ratio":
			corner_reach_ratio = _clamped(key, value)
		&"corner_min_bulge":
			corner_min_bulge = _clamped(key, value)
		&"setback_clearance":
			setback_clearance = _clamped(key, value)
		&"ramp_max_angle_deg":
			ramp_max_angle_deg = _clamped(key, value)
		&"ramp_mouth_tol":
			ramp_mouth_tol = _clamped(key, value)
		&"ramp_band_inside_tol":
			ramp_band_inside_tol = _clamped(key, value)
		&"ramp_near_center_ratio":
			ramp_near_center_ratio = _clamped(key, value)
		&"ramp_band_margin":
			ramp_band_margin = _clamped(key, value)
		&"ramp_tangent_dot_min":
			ramp_tangent_dot_min = _clamped(key, value)
		&"ramp_gore_min_width":
			ramp_gore_min_width = _clamped(key, value)
		&"ramp_gore_line_width":
			ramp_gore_line_width = _clamped(key, value)
		&"ramp_gore_line_pitch":
			ramp_gore_line_pitch = _clamped(key, value)
		&"migration_enabled":
			migration_enabled = value >= 0.5
		&"debug_log":
			debug_log = value >= 0.5
		&"setback_enabled":
			setback_enabled = value >= 0.5
		_:
			Log.warn("junction config unknown key=%s" % key, "junction", "set_value")


# @AI:FN <=HUD tuning fields, tests ; bool keys report 1.0/0.0, unknown keys report 0.0
static func get_value(key: String) -> float:
	match key:
		&"weld_radius":
			return weld_radius
		&"capture_margin":
			return capture_margin
		&"min_arm_angle_deg":
			return min_arm_angle_deg
		&"min_arm_gap":
			return min_arm_gap
		&"short_stub_length":
			return short_stub_length
		&"max_trim_ratio":
			return max_trim_ratio
		&"corner_radius":
			return corner_radius
		&"large_angle_deg":
			return large_angle_deg
		&"nose_extension_ratio":
			return nose_extension_ratio
		&"min_hull_area":
			return min_hull_area
		&"corner_reach_ratio":
			return corner_reach_ratio
		&"corner_min_bulge":
			return corner_min_bulge
		&"setback_clearance":
			return setback_clearance
		&"ramp_max_angle_deg":
			return ramp_max_angle_deg
		&"ramp_mouth_tol":
			return ramp_mouth_tol
		&"ramp_band_inside_tol":
			return ramp_band_inside_tol
		&"ramp_near_center_ratio":
			return ramp_near_center_ratio
		&"ramp_band_margin":
			return ramp_band_margin
		&"ramp_tangent_dot_min":
			return ramp_tangent_dot_min
		&"ramp_gore_min_width":
			return ramp_gore_min_width
		&"ramp_gore_line_width":
			return ramp_gore_line_width
		&"ramp_gore_line_pitch":
			return ramp_gore_line_pitch
		&"migration_enabled":
			return 1.0 if migration_enabled else 0.0
		&"debug_log":
			return 1.0 if debug_log else 0.0
		&"setback_enabled":
			return 1.0 if setback_enabled else 0.0
	Log.warn("junction config unknown key=%s" % key, "junction", "get_value")
	return 0.0


# @AI:FN <=junction debug rows ; true while debug_log stays on
static func is_debug_on() -> bool:
	return debug_log


# @AI:FN <=load_from_disk ; [junction] entries only, empty when the section is absent
static func _section_dict(config: ConfigFile) -> Dictionary:
	var result := {}
	for key in config.get_section_keys(SECTION):
		result[key] = config.get_value(SECTION, key)
	return result


# @AI:FN <=set_value ; NaN and infinities fall back to the lower bound
static func _clamped(key: String, value: float) -> float:
	var bounds: Vector2 = RANGES[key]
	if not is_finite(value):
		return bounds.x
	return clampf(value, bounds.x, bounds.y)
