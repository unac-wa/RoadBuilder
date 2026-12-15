class_name PointHit
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ground_ray_result|deps=none|callers=road_geometry.gd,main.gd|risk=1
#@ai:tags=input,ray,hit,ground
# @AI:INVARIANT valid=false => point is meaningless; test is_hit() before reading point

# @AI:VAR hit flag + ground point pair; replaces null/Variant ray results
var valid := false
var point := Vector3.ZERO


# @AI:FN <=hit, miss, static line intersection
func _init(p_valid: bool = false, p_point: Vector3 = Vector3.ZERO) -> void:
	valid = p_valid
	point = p_point


# @AI:FN factory: ray missed the ground plane
static func miss() -> PointHit:
	return PointHit.new(false, Vector3.ZERO)


# @AI:FN factory: ray hit at p
static func hit(p: Vector3) -> PointHit:
	return PointHit.new(true, p)


# @AI:FN <=all callers ; single readability accessor
func is_hit() -> bool:
	return valid
