extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=route_planner_test|deps=route_planner.gd,lane_graph.gd,lane_group.gd|callers=none|risk=1
#@ai:tags=test,sim,route,planner,dijkstra,congestion,turn.cost,cache,heap
# @AI:FN run: godot --headless --path . --script res://tests/test_route_planner.gd
# @AI:INVARIANT prints route planner: ALL PASS and exits 0, or lists every failure and exits 1
# @AI:WHY a fake graph: RoadGraph logs through the Log autoload, which does not exist under --script
# @AI:INVARIANT forward lanes run b->a, so an a->b lane is the reverse slot 2 of a default group

const START_SLOT := 2
const EDGE_LENGTH := 100.0

var _failures := 0
var _graph: FakeGraph = null


# @AI:INVARIANT tangent_start points away from a into the edge, tangent_end away from b
class FakeEdge extends RefCounted:
	var a := 0
	var b := 0
	var length := 100.0
	var lane_group := LaneGroup.new()
	var tangent_start := Vector3(0, 0, 1)
	var tangent_end := Vector3(0, 0, -1)
	var crosswalk_length_a := 3.5
	var crosswalk_length_b := 3.5
	var marking_form := 0

	func get_marking_form(slot: int) -> int:
		return marking_form

	func get_tangent(node_id: int) -> Vector3:
		return tangent_start if node_id == a else tangent_end


class FakeGraph extends RefCounted:
	var edges: Dictionary[int, FakeEdge] = {}


func _initialize() -> void:
	_test_plan_edges()
	_test_cache()
	_test_unreachable()
	_test_congestion()
	_test_clear()
	_test_straight_preferred()
	print("route planner: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; the line a->b->c->d plus a 90 degree branch at b and one isolated edge
func _make_line_graph() -> FakeGraph:
	var graph := FakeGraph.new()
	_add_edge(graph, 1, 1, 2, EDGE_LENGTH, Vector3(0, 0, 1), Vector3(0, 0, -1))
	_add_edge(graph, 2, 2, 3, EDGE_LENGTH, Vector3(0, 0, 1), Vector3(0, 0, -1))
	_add_edge(graph, 3, 3, 4, EDGE_LENGTH, Vector3(0, 0, 1), Vector3(0, 0, -1))
	_add_edge(graph, 4, 2, 5, EDGE_LENGTH, Vector3(1, 0, 0), Vector3(-1, 0, 0))
	_add_edge(graph, 9, 7, 8, EDGE_LENGTH, Vector3(0, 0, 1), Vector3(0, 0, -1))
	return graph


# @AI:FN <=_initialize ; two paths of equal metres: one straight, one through a 90 degree corner
func _make_diamond_graph() -> FakeGraph:
	var graph := FakeGraph.new()
	_add_edge(graph, 1, 1, 2, EDGE_LENGTH, Vector3(0, 0, 1), Vector3(0, 0, -1))
	_add_edge(graph, 2, 2, 3, EDGE_LENGTH, Vector3(0, 0, 1), Vector3(0, 0, -1))
	_add_edge(graph, 3, 3, 4, EDGE_LENGTH, Vector3(0, 0, 1), Vector3(0, 0, -1))
	_add_edge(graph, 4, 2, 5, 40.0, Vector3(1, 0, 0), Vector3(-1, 0, 0))
	_add_edge(graph, 5, 5, 3, 60.0, Vector3(0, 0, 1), Vector3(0, 0, -1))
	return graph


# @AI:FN <=_make_line_graph, _make_diamond_graph ; one fake edge row
func _add_edge(graph: FakeGraph, edge_id: int, a: int, b: int, length: float, start_dir: Vector3, end_dir: Vector3) -> void:
	var edge := FakeEdge.new()
	edge.a = a
	edge.b = b
	edge.length = length
	edge.lane_group = LaneGroup.make_default()
	edge.tangent_start = start_dir
	edge.tangent_end = end_dir
	graph.edges[edge_id] = edge


# @AI:FN <=tests ; compile a fake graph, _curve_for reads the same provider
func _compile(graph: FakeGraph) -> LaneGraph:
	_graph = graph
	return LaneGraph.build(graph, Callable(self, "_curve_for"))


# @AI:FN <=_initialize ; the start edge is element 0 of the route, the target edge is the last one
func _test_plan_edges() -> void:
	var lanes := _compile(_make_line_graph())
	var planner := RoutePlanner.new()
	var from_lane := LaneGraph.encode(1, START_SLOT)
	_assert(lanes.exit_node[from_lane] == 2, "plan: the a to b lane leaves at node 2")
	var route_id := planner.plan(lanes, from_lane, 3)
	_assert(route_id != RoutePlanner.NO_ROUTE, "plan: edge 3 is reachable")
	var route := planner.edges(route_id)
	_assert(route == PackedInt32Array([1, 2, 3]), "plan: route is [1, 2, 3], got %s" % str(route))
	_assert(route[0] == 1, "plan: the start edge is included first")
	_assert(route[route.size() - 1] == 3, "plan: the target edge is included last")
	_assert(planner.plan(lanes, -1, 3) == RoutePlanner.NO_ROUTE, "plan: a bad lane id yields no route")
	_assert(planner.edges(RoutePlanner.NO_ROUTE).is_empty(), "plan: NO_ROUTE has no edges")


# @AI:FN <=_initialize ; a repeated request must hit the cache, not search again
func _test_cache() -> void:
	var lanes := _compile(_make_line_graph())
	var planner := RoutePlanner.new()
	var from_lane := LaneGraph.encode(1, START_SLOT)
	var first := planner.plan(lanes, from_lane, 3)
	var second := planner.plan(lanes, from_lane, 3)
	_assert(first >= 0, "cache: the first plan solves")
	_assert(first == second, "cache: the repeat returns the same route id, got %d and %d" % [first, second])
	_assert(planner.edges(first) == planner.edges(second), "cache: both ids carry the same edges")


# @AI:FN <=_initialize ; an edge of a disconnected component has no route
func _test_unreachable() -> void:
	var lanes := _compile(_make_line_graph())
	var planner := RoutePlanner.new()
	var from_lane := LaneGraph.encode(1, START_SLOT)
	_assert(planner.plan(lanes, from_lane, 9) == RoutePlanner.NO_ROUTE, "reach: the isolated edge yields NO_ROUTE")
	_assert(planner.plan(lanes, from_lane, 4) >= 0, "reach: the 90 degree branch is still reachable")


# @AI:FN <=_initialize ; observe raises the congestion EMA, decay lowers it and drops dead keys
func _test_congestion() -> void:
	var planner := RoutePlanner.new()
	_assert(is_zero_approx(planner.congestion(2)), "congestion: an unseen edge is free flowing")
	planner.observe(2, 5.0)
	var raised := planner.congestion(2)
	_assert(is_equal_approx(raised, RoutePlanner.CONGESTION_GAIN), "congestion: the sample is clamped to 1, got %.3f" % raised)
	planner.decay(60.0)
	var lowered := planner.congestion(2)
	_assert(lowered < raised, "congestion: decay lowers the value, %.4f -> %.4f" % [raised, lowered])
	planner.decay(600.0)
	_assert(is_zero_approx(planner.congestion(2)), "congestion: a long decay drops the entry, got %.6f" % planner.congestion(2))


# @AI:FN <=_initialize ; clear invalidates every route id but keeps the congestion table
func _test_clear() -> void:
	var lanes := _compile(_make_line_graph())
	var planner := RoutePlanner.new()
	var from_lane := LaneGraph.encode(1, START_SLOT)
	var route_id := planner.plan(lanes, from_lane, 3)
	_assert(planner.is_valid(route_id), "clear: a solved route is valid")
	_assert(not planner.is_valid(RoutePlanner.NO_ROUTE), "clear: NO_ROUTE is never valid")
	planner.observe(1, 0.5)
	planner.clear()
	_assert(not planner.is_valid(route_id), "clear: the old id stops being valid")
	_assert(planner.edges(route_id).is_empty(), "clear: the old id yields no edges")
	_assert(planner.congestion(1) > 0.0, "clear: the congestion table survives")
	_assert(planner.is_valid(planner.plan(lanes, from_lane, 3)), "clear: a new plan reinstates a route")


# @AI:FN <=_initialize ; equal metres, so only the turn penalty can pick the straight path
func _test_straight_preferred() -> void:
	var lanes := _compile(_make_diamond_graph())
	var planner := RoutePlanner.new()
	var from_lane := LaneGraph.encode(1, START_SLOT)
	var branch := lanes.next_states(LaneGraph.state_for(1, 2))
	_assert(branch.size() == 2, "straight: node 2 offers a straight link and a 90 degree link, got %d" % branch.size())
	var route := planner.edges(planner.plan(lanes, from_lane, 3))
	_assert(route == PackedInt32Array([1, 2, 3]), "straight: the cheaper straight path wins, got %s" % str(route))


# @AI:FN <=_graph ; straight test curve, the real builder is not needed here
func _curve_for(edge_id: int) -> CurveSample:
	var edge: FakeEdge = _graph.edges[edge_id]
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.total = edge.length
	return curve


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, message: String) -> void:
	if condition:
		return
	_failures += 1
	printerr("FAIL route planner: %s" % message)
