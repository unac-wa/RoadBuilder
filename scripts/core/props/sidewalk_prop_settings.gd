class_name SidewalkPropSettings
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sidewalk_prop_settings|deps=prop_side_settings.gd|callers=road_edge.gd,sidewalk_prop_builder.gd,hud,main_ui.gd|risk=3
#@ai:tags=prop,sidewalk,tree,settings,spacing,lateral,save
# @AI:INVARIANT every float field stays inside its MIN/MAX pair and on the 0.25 grid after sanitize()
# @AI:INVARIANT left/right are always non-null PropSideSettings
# @AI:INVARIANT to_dict/from_dict share one frozen schema: a missing key falls back to the default
# @AI:CONSTRAINT sanitize() is the only writer of the 0.25 grid; setters stay raw
# @AI:SYNC road_edge.gd:prop_override ; per-edge override serialises this record under "props"

# @AI:VAR tree spacing along the sidewalk, metres: 6m is the shipped density
const SPACING_MIN := 2.0
const SPACING_MAX := 40.0
const SPACING_DEFAULT := 6.0

# @AI:VAR longitudinal clearance kept at both sidewalk ends, metres: the shipped layout runs to the seam
const MARGIN_MIN := 0.0
const MARGIN_MAX := 50.0
const MARGIN_DEFAULT := 0.0

# @AI:VAR lateral distance from the curb inward, metres: 0.75m keeps the trunk body inside the sidewalk band
const LATERAL_OFFSET_MIN := 0.0
const LATERAL_OFFSET_MAX := 10.0
const LATERAL_OFFSET_DEFAULT := 0.75

# @AI:VAR lateral jitter half-amplitude around the offset, metres: 0 keeps one straight tree line per side
const LATERAL_RANGE_MIN := 0.0
const LATERAL_RANGE_MAX := 5.0
const LATERAL_RANGE_DEFAULT := 0.0

# @AI:VAR quantisation step of every stored float
const SNAP_STEP := 0.25

# @AI:VAR global switch + longitudinal/lateral layout
var enabled := true
var spacing_m := SPACING_DEFAULT
var margin_start_m := MARGIN_DEFAULT
var margin_end_m := MARGIN_DEFAULT
var lateral_offset_m := LATERAL_OFFSET_DEFAULT
var lateral_range_m := LATERAL_RANGE_DEFAULT

# @AI:VAR per-side species: left is +lateral of a->b
var left := PropSideSettings.new()
var right := PropSideSettings.new()


# @AI:BLOCK tags=settings.sanitize,range.grid,deep.copy
# @AI:FN <=SidewalkPropSettings.from_dict, <=sidewalk_prop_builder.set_settings ; clamp + grid
func sanitize() -> void:
	spacing_m = _sanitize_value(spacing_m, SPACING_DEFAULT, SPACING_MIN, SPACING_MAX)
	margin_start_m = _sanitize_value(margin_start_m, MARGIN_DEFAULT, MARGIN_MIN, MARGIN_MAX)
	margin_end_m = _sanitize_value(margin_end_m, MARGIN_DEFAULT, MARGIN_MIN, MARGIN_MAX)
	lateral_offset_m = _sanitize_value(lateral_offset_m, LATERAL_OFFSET_DEFAULT, LATERAL_OFFSET_MIN, LATERAL_OFFSET_MAX)
	lateral_range_m = _sanitize_value(lateral_range_m, LATERAL_RANGE_DEFAULT, LATERAL_RANGE_MIN, LATERAL_RANGE_MAX)
	if left == null:
		left = PropSideSettings.new()
	if right == null:
		right = PropSideSettings.new()


# @AI:FN <=sanitize ; non-finite falls back, then clamp and snap to SNAP_STEP
func _sanitize_value(value: float, fallback: float, low: float, high: float) -> float:
	if not is_finite(value):
		return fallback
	return clampf(snappedf(value, SNAP_STEP), low, high)


# @AI:FN <=sidewalk_prop_builder.set_settings, <=HUD mirror ; deep copy, sides never shared
func copy() -> SidewalkPropSettings:
	var result := SidewalkPropSettings.new()
	result.enabled = enabled
	result.spacing_m = spacing_m
	result.margin_start_m = margin_start_m
	result.margin_end_m = margin_end_m
	result.lateral_offset_m = lateral_offset_m
	result.lateral_range_m = lateral_range_m
	result.left = left.copy()
	result.right = right.copy()
	return result


# @AI:BLOCK tags=settings.serialize,save.schema
# @AI:FN <=RoadEdge.to_dict ; frozen save schema, keep the keys stable
# @AI:SCHEMA sidewalk_props: enabled:bool ; spacing:float ; margin_start:float ; margin_end:float ; lateral_offset:float ; lateral_range:float ; left:Dictionary ; right:Dictionary
func to_dict() -> Dictionary:
	return {
		"enabled": enabled,
		"spacing": spacing_m,
		"margin_start": margin_start_m,
		"margin_end": margin_end_m,
		"lateral_offset": lateral_offset_m,
		"lateral_range": lateral_range_m,
		"left": left.to_dict(),
		"right": right.to_dict(),
	}


# @AI:FN <=RoadEdge.from_dict ; any missing or mistyped key falls back to the default
# @AI:BOUNDARY the returned record always passes is_active() checks without a null field
static func from_dict(data: Dictionary) -> SidewalkPropSettings:
	var result := SidewalkPropSettings.new()
	var raw_enabled: Variant = data.get("enabled", true)
	result.enabled = bool(raw_enabled) if raw_enabled is bool else true
	result.spacing_m = _read_float(data, "spacing", SPACING_DEFAULT)
	result.margin_start_m = _read_float(data, "margin_start", MARGIN_DEFAULT)
	result.margin_end_m = _read_float(data, "margin_end", MARGIN_DEFAULT)
	result.lateral_offset_m = _read_float(data, "lateral_offset", LATERAL_OFFSET_DEFAULT)
	result.lateral_range_m = _read_float(data, "lateral_range", LATERAL_RANGE_DEFAULT)
	var raw_left: Variant = data.get("left", null)
	var left_data: Dictionary = raw_left if raw_left is Dictionary else {}
	result.left = PropSideSettings.from_dict(left_data)
	var raw_right: Variant = data.get("right", null)
	var right_data: Dictionary = raw_right if raw_right is Dictionary else {}
	result.right = PropSideSettings.from_dict(right_data)
	result.sanitize()
	return result


# @AI:FN <=from_dict ; numeric only, non-finite rejected
static func _read_float(data: Dictionary, key: String, fallback: float) -> float:
	var raw: Variant = data.get(key, fallback)
	if not (raw is float or raw is int):
		return fallback
	var value := float(raw)
	return value if is_finite(value) else fallback


# @AI:FN <=sidewalk_prop_builder.rebuild ; false means no generator should run
func is_active() -> bool:
	if not enabled:
		return false
	return left.species != PropSideSettings.Species.NONE or right.species != PropSideSettings.Species.NONE
