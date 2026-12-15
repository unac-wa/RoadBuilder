class_name PickTarget
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=pick_target_contract|deps=pick_context.gd,pick_snapshot.gd|callers=pick_registry.gd,road_pick_target.gd|risk=2
#@ai:tags=pick,target,contract,extend
# @AI:INVARIANT probe returns a flat hit distance >= 0, -1 means miss
# @AI:INVARIANT capture only reads: it must never mutate the probed object
# @AI:CONSTRAINT new object types subclass this and register, the tool stays untouched


# @AI:FN =>pick_registry.gd:probe ; stable id consumed by PickFilter.type_ids
func type_id() -> String:
	return "unknown"


# @AI:FN =>pick_filter.gd:accepts ; Chinese label for the status pill
func display_name() -> String:
	return "未知物体"


# @AI:FN <=pick_registry.gd:probe ; ctx carries graph+builder, see PickContext
func probe(_point: Vector3, _ctx: PickContext) -> float:
	return -1.0


# @AI:FN <=eyedropper_tool.gd:_capture ; owned deep copy of the last probed hit
func capture() -> PickSnapshot:
	return null
