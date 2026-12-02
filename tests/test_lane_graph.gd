extends SceneTree

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=lane_graph_test|deps=lane_graph.gd,lane_group.gd,vehicle_store.gd,follow_system.gd|callers=none|risk=1
#@ai:tags=test,sim,lane,graph,encode,next.lane,stop.line,speed.limit,clamp
# @AI:FN run: godot --headless --path . --script res://tests/test_lane_graph.gd
# @AI:INVARIANT prints ALL PASS and exits 0, or lists every failure and exits 1
# @AI:WHY a fake graph: RoadGraph logs through the Log autoload, which does not exist under --script

const EDGE_LENGTH := 100.0
const DT := 0.1

var _failures := 0
var _graph: FakeGraph = null


# @AI:INVARIANT tangent is the direction away from the node, into the edge
class FakeEdge extends RefCounted:
	var a := 0
	var b := 0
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
	var adjacency: Dictionary[int, PackedInt32Array] = {}

	func incident_edges(node_id: int) -> PackedInt32Array:
		return adjacency.get(node_id, PackedInt32Array())


func _initialize() -> void:
	_graph = _make_graph()
	_test_encode()
	_test_centers()
	_test_build()
	_test_speed_limit()
	_test_next_lane()
	_test_neighbors()
	_test_follow_clamp()
	print("lane graph: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; two straight edges sharing node 2
func _make_graph() -> FakeGraph:
	var graph := FakeGraph.new()
	var first := FakeEdge.new()
	first.a = 1
	first.b = 2
	first.lane_group = LaneGroup.make_default()
	var second := FakeEdge.new()
	second.a = 2
	second.b = 3
	second.lane_group = LaneGroup.make_default()
	graph.edges[1] = first
	graph.edges[2] = second
	graph.adjacency[1] = PackedInt32Array([1])
	graph.adjacency[2] = PackedInt32Array([1, 2])
	graph.adjacency[3] = PackedInt32Array([2])
	return graph


# @AI:FN <=_initialize ; id packing must round trip for edge and slot
func _test_encode() -> void:
	var lane_id := LaneGraph.encode(7, 3)
	_assert(LaneGraph.edge_of(lane_id) == 7, "encode: edge round trip")
	_assert(LaneGraph.slot_of_id(lane_id) == 3, "encode: slot round trip")
	_assert(LaneGraph.encode(0, 0) == 0, "encode: zero is the first lane")


# @AI:FN <=_initialize ; center walk matches the paint layer: monotonic, spaced by lane width
func _test_centers() -> void:
	var group := LaneGroup.make_default()
	var centers := LaneGraph.lane_centers(group)
	_assert(centers.size() == 4, "centers: one entry per lane, got %d" % centers.size())
	_assert(is_equal_approx(centers[0], -7.0 + 1.75), "centers: first slot starts at the left boundary, got %.2f" % centers[0])
	for i in range(1, centers.size()):
		_assert(is_equal_approx(centers[i] - centers[i - 1], Lane.DEFAULT_WIDTH), "centers: slot %d spacing" % i)


# @AI:FN <=_initialize ; two straight edges compile into eight travel lanes
func _test_build() -> void:
	var lanes := LaneGraph.build(_graph, Callable(self, "_curve_for"))
	var first := LaneGraph.encode(1, 0)
	_assert(lanes.is_valid(first), "build: first lane is valid")
	_assert(is_equal_approx(lanes.lane_length(first), EDGE_LENGTH), "build: lane length follows the curve, got %.2f" % lanes.lane_length(first))
	_assert(lanes.lane_at(1, 0) >= 0, "build: lane_at finds a drivable slot")
	_assert(lanes.lane_at(1, 9) < 0, "build: lane_at rejects a slot past the group")
	_assert(is_equal_approx(lanes.width[first], Lane.DEFAULT_WIDTH), "build: lane width comes from the group")

	var forward_count := 0
	for slot in 4:
		var lane_id := LaneGraph.encode(1, slot)
		if lanes.is_valid(lane_id) and lanes.forward[lane_id] == 1:
			forward_count += 1
	_assert(forward_count == 2, "build: two forward lanes per default edge, got %d" % forward_count)
	_assert(lanes.is_valid(LaneGraph.encode(2, 0)), "build: the second edge compiles too")


# @AI:FN <=_initialize ; km/h in the group, m/s in the table
func _test_speed_limit() -> void:
	var lanes := LaneGraph.build(_graph, Callable(self, "_curve_for"))
	var first := LaneGraph.encode(1, 0)
	_assert(is_equal_approx(lanes.speed_limit[first], LaneGraph.DEFAULT_SPEED), "speed: unset falls back to the default")

	_graph.edges[1].lane_group.set_speed_limit(0, 60)
	lanes = LaneGraph.build(_graph, Callable(self, "_curve_for"))
	_assert(is_equal_approx(lanes.speed_limit[first], 60.0 / 3.6), "speed: 60 km/h becomes 16.67 m/s, got %.3f" % lanes.speed_limit[first])


# @AI:FN <=_initialize ; straight continuation links to the same slot of the next edge
# @AI:INVARIANT forward lanes run b->a, so an a->b lane is the reverse slot
func _test_next_lane() -> void:
	var lanes := LaneGraph.build(_graph, Callable(self, "_curve_for"))
	var slot := 2
	var lane_id := LaneGraph.encode(1, slot)
	_assert(lanes.exit_node[lane_id] == 2, "next: the reverse lane leaves at the b end")
	_assert(lanes.next_of(lane_id) == LaneGraph.encode(2, slot), "next: straight lane continues on slot %d" % slot)
	_assert(lanes.next_of(LaneGraph.encode(2, slot)) == -1, "next: the last edge is a dead end")
	# @AI:WHY no band: the paint layer only draws a stop line when the end has three or more arms
	_assert(lanes.stop_line_of(lane_id) < 0.0, "stop line: a degree 2 node carries none")


# @AI:FN <=_initialize ; side neighbours stay inside one direction, the boundary style gates them
# @AI:INVARIANT the smaller slot is the rightmost lane of its direction
func _test_neighbors() -> void:
	var lanes := LaneGraph.build(_graph, Callable(self, "_curve_for"))
	var lower := LaneGraph.encode(1, 0)
	var upper := LaneGraph.encode(1, 1)
	_assert(lanes.right_lane[upper] == lower, "neighbor: the larger slot sees the smaller one on its right")
	_assert(lanes.left_lane[lower] == upper, "neighbor: the smaller slot sees the larger one on its left")
	_assert(lanes.left_lane[upper] < 0, "neighbor: no crossing into the opposite direction")
	_assert(lanes.cross_right[upper] == 1, "neighbor: the boundary before a slot is its right boundary")
	_assert(lanes.cross_left[lower] == 1, "neighbor: AUTO boundary is crossable")

	# @AI:WHY the reverse pair: only a->b lanes reach the next edge in this fixture
	var inner := LaneGraph.encode(1, 2)
	var outer := LaneGraph.encode(1, 3)
	_assert(lanes.change_target(inner) == outer, "neighbor: a crossable neighbour with an onward link wins")

	_graph.edges[1].marking_form = 2
	lanes = LaneGraph.build(_graph, Callable(self, "_curve_for"))
	_assert(lanes.cross_left[inner] == 0, "neighbor: a solid boundary blocks the change")
	_assert(lanes.change_target(inner) < 0, "neighbor: solid line yields no target")
	_graph.edges[1].marking_form = 0


# @AI:FN <=_initialize ; FollowSystem accepts the graph and clamps s to the lane end
func _test_follow_clamp() -> void:
	var lanes := LaneGraph.build(_graph, Callable(self, "_curve_for"))
	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = LaneGraph.encode(1, 1)
	store.s[id] = EDGE_LENGTH - 2.0
	store.speed[id] = 20.0
	store.desired_speed[id] = 25.0

	for _tick in 20:
		FollowSystem.tick(store, lanes, DT, 0.0)

	_assert(store.s[id] >= 0.0, "clamp: s never goes negative, got %.3f" % store.s[id])
	_assert(store.s[id] <= EDGE_LENGTH, "clamp: s stays inside the lane, got %.3f" % store.s[id])


# @AI:FN <=_graph ; straight test curve, the real builder is not needed here
func _curve_for(edge_id: int) -> CurveSample:
	var edge: FakeEdge = _graph.edges[edge_id]
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.total = EDGE_LENGTH
	return curve


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, message: String) -> void:
	if condition:
		return
	_failures += 1
	printerr("FAIL lane graph: %s" % message)
