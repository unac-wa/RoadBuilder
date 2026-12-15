class_name PickRegistry
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=pick_registry|deps=pick_target.gd,pick_filter.gd,pick_context.gd,road_pick_target.gd|callers=eyedropper_tool.gd|risk=2
#@ai:tags=pick,registry,target,probe
# @AI:INVARIANT one target per type_id: a second register of the same id is ignored
# @AI:INVARIANT the closest eligible hit wins, ties keep the earlier registration

# @AI:VAR registered targets, probed in registration order
var targets: Array[PickTarget] = []

# @AI:VAR shared eligibility gate applied before the distance comparison
var filter := PickFilter.new()


# @AI:FN <=eyedropper_tool.setup, game wiring ; one instance per object type
func register_target(target: PickTarget) -> void:
	if target == null or find_target(target.type_id()) != null:
		return
	targets.append(target)


# @AI:FN <=game wiring ; drop a type, silent when absent
func unregister_target(target_type: String) -> void:
	for i in range(targets.size() - 1, -1, -1):
		if targets[i].type_id() == target_type:
			targets.remove_at(i)


# @AI:FN <=register_target, probe ; registered instance of a type, null when absent
func find_target(target_type: String) -> PickTarget:
	for target in targets:
		if target.type_id() == target_type:
			return target
	return null


# @AI:FN <=eyedropper_tool:probe_at ; closest target passing the filter, null on miss
func probe(point: Vector3, ctx: PickContext) -> PickTarget:
	var best: PickTarget = null
	var best_distance := INF
	for target in targets:
		var distance := target.probe(point, ctx)
		if not filter.accepts(target, distance):
			continue
		if distance < best_distance:
			best_distance = distance
			best = target
	return best


# @AI:FN <=game wiring ; road only registry, the current stage default
static func road_defaults() -> PickRegistry:
	var result := PickRegistry.new()
	result.filter = PickFilter.only(RoadPickTarget.TYPE_ID, RoadPickTarget.PICK_DIST)
	result.register_target(RoadPickTarget.new())
	return result
