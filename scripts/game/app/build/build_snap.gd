class_name BuildSnap
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_build_snap|deps=ground_probe.gd,build_constraint.gd,road_graph.gd|callers=main_base.gd:_settle_build_point,main_base.gd:_chain_origin|risk=2
#@ai:tags=input.snap,constraint,angle,chain,anchor
# @AI:INVARIANT every helper is stateless: graph, constraint and thresholds are passed in


# @AI:FN <=main_base.gd:_chain_origin ; chain anchor node, else the pending split point
static func chain_origin(graph: RoadGraph, anchor: int, pending_edge: int, pending_point: Vector3) -> Vector3:
	if anchor != -1 and graph.nodes.has(anchor):
		return graph.nodes[anchor]
	if pending_edge != -1:
		return pending_point
	return Vector3.INF


# @AI:FN <=main_base.gd:_settle_build_point ; align / angle / spacing locks around the anchor
# @AI:WHY target is pre-resolved: the preview already snapped, a second node scan buys nothing
# @AI:WHY node snap wins: an existing node is an explicit target, a constraint must not move it
# @AI:WHY locked passed in: the caller owns the shift-key query, this solver stays pure
static func settle(point: Vector3, target: int, constraint: BuildConstraint, origin: Vector3, lock_origin: Vector3, step_deg: float, min_length: float, locked: bool) -> Vector3:
	var snapped := GroundProbe.snap_point(point)
	if target != -1 or constraint.hint().is_empty():
		return snapped
	if not origin.is_finite():
		return snapped
	if locked and lock_origin.is_finite():
		snapped = GroundProbe.snap_point(GroundProbe.angle_snap(lock_origin, snapped, step_deg, min_length))
	return constraint.settle(origin, snapped)
