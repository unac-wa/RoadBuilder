class_name PickFilter
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=pick_filter|deps=pick_target.gd|callers=pick_registry.gd|risk=1
#@ai:tags=pick,filter,type,gating
# @AI:INVARIANT an empty type_ids accepts every target
# @AI:INVARIANT accepts rejects a negative distance as a miss

# @AI:VAR allowed target ids, empty = accept all
var type_ids: PackedStringArray = PackedStringArray()

# @AI:VAR reject a probe farther than this many metres
var max_distance := 3.0

# @AI:VAR extra target level gate: callable(target) -> bool, invalid = pass
var predicate := Callable()


# @AI:FN <=pick_registry.gd:probe ; one place decides whether a hit is eligible
func accepts(target: PickTarget, distance: float) -> bool:
	if target == null or distance < 0.0 or distance > max_distance:
		return false
	if not type_ids.is_empty() and not type_ids.has(target.type_id()):
		return false
	if predicate.is_valid():
		return bool(predicate.call(target))
	return true


# @AI:FN <=pick_registry.road_defaults, tool presets ; independent copy per tool
func copy() -> PickFilter:
	var result := PickFilter.new()
	result.type_ids = type_ids.duplicate()
	result.max_distance = max_distance
	result.predicate = predicate
	return result


# @AI:FN <=game wiring ; single type preset with its own reach
static func only(target_type: String, distance := 3.0) -> PickFilter:
	var result := PickFilter.new()
	result.type_ids.append(target_type)
	result.max_distance = distance
	return result
