class_name BuildConstraint
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=build_constraint_math|deps=none|callers=main_base.gd,hud_build_bar.gd|risk=1
#@ai:tags=build,constraint,align,angle,spacing
# @AI:INVARIANT settle never moves the anchor: only the free cursor point is rewritten
# @AI:INVARIANT fixed angle outranks the two axis locks: an explicit bearing wins

enum Kind {
	COLLINEAR,
	PERPENDICULAR,
	FIXED_ANGLE,
	FIXED_DISTANCE,
}

enum Direction { FREE, COLLINEAR, PERPENDICULAR, FIXED, ENTERED, TANGENT }

const COUNT := 4
const LABELS := ["共线对齐", "垂直对齐", "固定角度", "固定间距"]
const DIRECTION_LABELS := ["", LABELS[Kind.COLLINEAR], LABELS[Kind.PERPENDICULAR], LABELS[Kind.FIXED_ANGLE], "数字方位", "延续切线"]
const ANGLE_MIN := 0.0
const ANGLE_MAX := 360.0
const ANGLE_STEP := 1.0
const DISTANCE_MIN := 5.0
const DISTANCE_MAX := 2000.0
const DISTANCE_STEP := 5.0
const DEFAULT_ANGLE := 30.0
const DEFAULT_DISTANCE := 60.0
const EPS := 0.001

# @AI:VAR enabled[kind] is 1 when that constraint is live; typed keys mirror Kind
var enabled: PackedByteArray = PackedByteArray([0, 0, 0, 0])
var angle_deg := DEFAULT_ANGLE
var distance := DEFAULT_DISTANCE


# @AI:BLOCK tags=constraint.state
# @AI:FN <=main_base.gd:_settle_build_point, hud_build_bar refresh
func is_on(kind: int) -> bool:
	if kind < 0 or kind >= COUNT:
		return false
	return enabled[kind] == 1


# @AI:FN <=hud build bar toggle ; same value is a no-op so the UI never rebuilds twice
func set_on(kind: int, on: bool) -> void:
	if kind < 0 or kind >= COUNT or is_on(kind) == on:
		return
	if on and kind == Kind.COLLINEAR:
		enabled[Kind.PERPENDICULAR] = 0
	elif on and kind == Kind.PERPENDICULAR:
		enabled[Kind.COLLINEAR] = 0
	enabled[kind] = 1 if on else 0


# @AI:FN <=hud build bar angle field
func set_angle(value: float) -> void:
	angle_deg = clampf(value, ANGLE_MIN, ANGLE_MAX)


# @AI:FN <=hud build bar distance field
func set_distance(value: float) -> void:
	distance = clampf(value, DISTANCE_MIN, DISTANCE_MAX)


func direction(entered_bearing := NAN, tangent := false) -> Direction:
	if not is_nan(entered_bearing):
		return Direction.ENTERED
	if tangent:
		return Direction.TANGENT
	if is_on(Kind.FIXED_ANGLE):
		return Direction.FIXED
	if is_on(Kind.COLLINEAR):
		return Direction.COLLINEAR
	if is_on(Kind.PERPENDICULAR):
		return Direction.PERPENDICULAR
	return Direction.FREE


# @AI:FN <=build_snap.gd ; resolve bearing and spacing independently around the anchor
func settle(anchor: Vector3, point: Vector3, baseline := Vector3.BACK, entered_bearing := NAN, entered_distance := NAN, tangent := false) -> Vector3:
	var delta := point - anchor
	delta.y = 0.0
	var length := delta.length()
	var axis := delta / length if length >= EPS else Vector3.BACK
	var mode := direction(entered_bearing, tangent)
	match mode:
		Direction.FIXED, Direction.ENTERED:
			var bearing := deg_to_rad(angle_deg if mode == Direction.FIXED else entered_bearing)
			axis = Vector3(sin(bearing), 0.0, cos(bearing))
		Direction.COLLINEAR, Direction.PERPENDICULAR:
			axis = baseline if mode == Direction.COLLINEAR else Vector3.UP.cross(baseline)
			length = delta.dot(axis)
		Direction.TANGENT:
			axis = baseline
	var spacing := entered_distance
	if is_nan(spacing) and is_on(Kind.FIXED_DISTANCE):
		spacing = distance
	if not is_nan(spacing):
		length = -spacing if length < 0.0 else spacing
	return Vector3(anchor.x, 0.0, anchor.z) + axis * length


# @AI:FN <=selection_presenter.gd:_update_info ; short hint of active toolbar constraints
func hint() -> String:
	var parts := PackedStringArray()
	var mode := direction()
	if mode != Direction.FREE:
		parts.append(DIRECTION_LABELS[mode])
	if is_on(Kind.FIXED_DISTANCE):
		parts.append(LABELS[Kind.FIXED_DISTANCE])
	if parts.is_empty():
		return ""
	return "约束: " + ", ".join(parts)
