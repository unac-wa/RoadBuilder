class_name SignalConflict
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=signal_conflict_rules|deps=none|callers=signal_plan.gd,junction_arm_row.gd|risk=3
#@ai:tags=signal,conflict,phase,arm,angle
# @AI:INVARIANT stateless: every function is static, no fields, headless safe
# @AI:CONSTRAINT core layer: takes arm angles only, never a mesh type

# @AI:VAR straight tolerance and its opposite counterpart, degrees
const STRAIGHT_LIMIT_DEG := 30.0
const OPPOSITE_LIMIT_DEG := 150.0



# @AI:FN =>path, conflict ; conflicting arm pairs inside one phase, empty = legal
static func phase_conflicts(arm_angles: PackedFloat32Array, arms: PackedInt32Array) -> Array[Vector2i]:
	var pairs: Array[Vector2i] = []
	for i in arms.size():
		for j in range(i + 1, arms.size()):
			if conflict(arm_angles, arms[i], arms[j]):
				pairs.append(Vector2i(arms[i], arms[j]))
	return pairs


# @AI:FN =>phase_conflicts ; pair rule from the T-P2-3 table, symmetric on arm swap
static func conflict(arm_angles: PackedFloat32Array, a: int, b: int) -> bool:
	if a == b or a < 0 or b < 0:
		return false
	if a >= arm_angles.size() or b >= arm_angles.size():
		return false
	var span := absf(_wrap(arm_angles[b] - arm_angles[a]))
	if span <= STRAIGHT_LIMIT_DEG:
		return true
	if span >= OPPOSITE_LIMIT_DEG:
		return false
	var through_a := _has_opposite(arm_angles, a)
	var through_b := _has_opposite(arm_angles, b)
	if through_a and through_b:
		return true
	if through_a:
		return _turn_deg(arm_angles, b, a) > STRAIGHT_LIMIT_DEG
	if through_b:
		return _turn_deg(arm_angles, a, b) > STRAIGHT_LIMIT_DEG
	return false


# @AI:FN <=conflict ; degrees folded into the range -180 .. 180
static func _wrap(deg: float) -> float:
	return wrapf(deg, -180.0, 180.0)


# @AI:FN <=conflict ; arm has a nearly opposite partner, i.e. it is a through leg
static func _has_opposite(arm_angles: PackedFloat32Array, index: int) -> bool:
	for other in arm_angles.size():
		if other == index:
			continue
		if absf(_wrap(arm_angles[other] - arm_angles[index])) >= OPPOSITE_LIMIT_DEG:
			return true
	return false


# @AI:FN <=conflict ; signed crossing angle of traffic entering by from_arm and leaving by to_arm
static func _turn_deg(arm_angles: PackedFloat32Array, from_arm: int, to_arm: int) -> float:
	return _wrap(arm_angles[to_arm] - arm_angles[from_arm] - 180.0)
