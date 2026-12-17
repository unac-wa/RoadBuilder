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
# @AI:WHY locked passed in: the caller owns the shift-key query, this solver stays pure
static func settle(point: Vector3, constraint: BuildConstraint, origin: Vector3, baseline: Vector3, step_deg: float, min_length: float, locked: bool, entered_bearing: float, entered_distance: float, tangent: bool) -> Vector3:
	var snapped := GroundProbe.snap_point(point)
	if not origin.is_finite():
		return snapped
	if locked and constraint.direction(entered_bearing, tangent) == BuildConstraint.Direction.FREE:
		snapped = GroundProbe.angle_snap(origin, snapped, step_deg, min_length)
	return constraint.settle(origin, snapped, baseline, entered_bearing, entered_distance, tangent)
