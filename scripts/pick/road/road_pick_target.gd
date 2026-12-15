class_name RoadPickTarget
extends PickTarget

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_pick_target|deps=pick_target.gd,pick_context.gd,road_pick_snapshot.gd,context/mesh_context.gd|callers=pick_registry.gd,eyedropper_tool.gd|risk=3
#@ai:tags=pick,road,probe,curve
# @AI:INVARIANT _hit_edge is rewritten by every probe: capture reads the latest hit only
# @AI:CONSTRAINT never writes graph or builder: this target is a read-only probe

const TYPE_ID := RoadPickSnapshot.TYPE_ID
# @AI:VAR extra reach beyond the asphalt half width, metres
const PICK_DIST := 1.5

# @AI:VAR last probe result; -1 = miss
var _hit_edge := -1

# @AI:VAR probe context cached for capture, the contract has no ctx argument
var _ctx: PickContext = null


# @AI:FN <=pick_registry.gd:probe ; filter key
func type_id() -> String:
	return TYPE_ID


# @AI:FN <=pick_filter.predicate, status text
func display_name() -> String:
	return "道路"


# @AI:FN <=pick_registry.gd:probe ; asphalt pick via the mesh builder curve cache
func probe(point: Vector3, ctx: PickContext) -> float:
	_hit_edge = -1
	_ctx = ctx
	if ctx == null or ctx.graph == null or ctx.builder == null:
		return -1.0
	var edge_id := ctx.builder.pick_edge_at(point, PICK_DIST, point.y)
	if edge_id == -1 or not ctx.graph.edges.has(edge_id):
		return -1.0
	_hit_edge = edge_id
	var curve: CurveSample = ctx.builder.get_edge_curve(edge_id)
	if curve == null:
		return PICK_DIST
	return _polyline_distance(point, curve.points)


# @AI:FN <=eyedropper_tool.probe_edge ; hover highlight id, -1 when the last probe missed
func hit_edge() -> int:
	return _hit_edge


# @AI:FN <=eyedropper_tool.gd:_capture ; deep copy of the last hit, null when invalid
func capture() -> PickSnapshot:
	if _ctx == null or not _ctx.graph.edges.has(_hit_edge):
		return null
	var edge: RoadEdge = _ctx.graph.edges[_hit_edge]
	return RoadPickSnapshot.from_edge(_hit_edge, edge, _ctx.graph.nodes[edge.a], _ctx.graph.nodes[edge.b])


# @AI:FN <=probe ; flat distance to the sampled centreline, INF for a degenerate curve
func _polyline_distance(point: Vector3, points: PackedVector3Array) -> float:
	var best := INF
	for i in range(points.size() - 1):
		best = minf(best, RoadGeometry.distance_to_segment(point, points[i], points[i + 1]))
	return best if best < INF else PICK_DIST
