class_name BuildConstraint
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=build_constraint_math|deps=none|callers=main_base.gd,hud_build_bar.gd|risk=1
#@ai:tags=build,constraint,align,angle,spacing
# @AI:INVARIANT settle never moves the anchor: only the free cursor point is rewritten
# @AI:INVARIANT fixed angle outranks the two axis locks: an explicit bearing wins

enum Kind {
	VERTICAL,
	HORIZONTAL,
	FIXED_ANGLE,
	FIXED_DISTANCE,
}

const COUNT := 4
const LABELS := ["垂直对齐", "水平对齐", "固定角度", "固定间距"]
const TIPS := [
	"目标点与起点保持同一 X,只能上下移动",
	"目标点与起点保持同一 Z,只能左右移动",
	"锁定从起点出射的方位角,拖多远都不改方向",
	"锁定与起点的直线距离,只改方向不改长度",
]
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
	enabled[kind] = 1 if on else 0


# @AI:FN <=hud build bar angle field
func set_angle(value: float) -> void:
	angle_deg = clampf(value, ANGLE_MIN, ANGLE_MAX)


# @AI:FN <=hud build bar distance field
func set_distance(value: float) -> void:
	distance = clampf(value, DISTANCE_MIN, DISTANCE_MAX)


# @AI:FN <=main_base.gd:_settle_build_point ; rewrite the free point around the anchor
# @AI:WHY order: angle first, then the axis locks, then the length lock reuses the direction
func settle(anchor: Vector3, point: Vector3) -> Vector3:
	var delta := point - anchor
	delta.y = 0.0
	if is_on(Kind.FIXED_ANGLE):
		var bearing := deg_to_rad(angle_deg)
		var length := delta.length()
		if length < EPS:
			length = distance
		delta = Vector3(sin(bearing), 0.0, cos(bearing)) * length
	elif is_on(Kind.VERTICAL):
		delta.x = 0.0
	elif is_on(Kind.HORIZONTAL):
		delta.z = 0.0
	if is_on(Kind.FIXED_DISTANCE):
		if delta.length() < EPS:
			delta = Vector3(0.0, 0.0, 1.0)
		delta = delta.normalized() * distance
	return Vector3(anchor.x + delta.x, 0.0, anchor.z + delta.z)


# @AI:FN <=selection_presenter.gd:_update_info ; short hint of every live constraint, "" when none
func hint() -> String:
	var parts := PackedStringArray()
	for kind in COUNT:
		if is_on(kind):
			parts.append(LABELS[kind])
	if parts.is_empty():
		return ""
	return "约束: " + ", ".join(parts)
