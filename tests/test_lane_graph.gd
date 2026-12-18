extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=lane_graph_test|deps=lane_graph.gd,lane_group.gd,vehicle_store.gd,follow_system.gd|callers=none|risk=1
#@ai:tags=test,sim,lane,graph,encode,next.lane,stop.line,speed.limit,clamp,incremental,equivalence,grid,benchmark
# @AI:FN run: godot --headless --path . --script res://tests/test_lane_graph.gd
# @AI:INVARIANT prints ALL PASS and exits 0, or lists every failure and exits 1
# @AI:WHY a fake graph: RoadGraph logs through the Log autoload, which does not exist under --script

const EDGE_LENGTH := 100.0
const DT := 0.1

# @AI:VAR grid fixture: GRID x GRID nodes, SPAN metres apart, so the table has the size of the real map
const GRID := 12
const SPAN := 40.0
const TOLERANCE := 0.0001

var _failures := 0
var _graph: FakeGraph = null
var _grid: GridGraph = null
var _group: GroupGraph = null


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
	var designs: Dictionary[int, JunctionDesign] = {}

	func incident_edges(node_id: int) -> PackedInt32Array:
		return adjacency.get(node_id, PackedInt32Array())

	func get_junction_design(node_id: int) -> JunctionDesign:
		return designs.get(node_id)


# @AI:INNER junction fixture: one group with one arm per member, the rep is members[0]
# @AI:WHY a fake group: LaneGraph only needs the junction table, never the log autoload
class GroupGraph extends RefCounted:
	var nodes: Dictionary[int, Vector3] = {}
	var edges: Dictionary[int, FakeEdge] = {}
	var adjacency: Dictionary[int, PackedInt32Array] = {}
	var members: PackedInt32Array = PackedInt32Array()
	var node_group: Dictionary[int, int] = {}

	func incident_edges(node_id: int) -> PackedInt32Array:
		return adjacency.get(node_id, PackedInt32Array())

	func junction_of(nid: int) -> int:
		return 0 if node_group.has(nid) else -1

	func junction_rep(nid: int) -> int:
		return members[0] if node_group.has(nid) else nid

	func is_junction_member(nid: int) -> bool:
		return node_group.has(nid)

	func junction_center(_nid: int) -> Vector3:
		var sum := Vector3.ZERO
		for nid in members:
			sum += nodes.get(nid, Vector3.ZERO)
		return sum / float(maxi(members.size(), 1))

	func junction_incident_edges(nid: int) -> PackedInt32Array:
		var result := PackedInt32Array()
		if not node_group.has(nid):
			return incident_edges(nid)
		for member in members:
			for eid in incident_edges(member):
				if not result.has(eid):
					result.append(eid)
		result.sort()
		return result


# @AI:INNER grid fixture: GRID x GRID nodes joined by straight edges, 264 edges on the default size
# @AI:WHY a grid: it has four arm junctions, so ports, links and turn caps are exercised everywhere
class GridGraph extends RefCounted:
	var nodes: Dictionary[int, Vector3] = {}
	var edges: Dictionary[int, FakeEdge] = {}
	var adjacency: Dictionary[int, PackedInt32Array] = {}


func _initialize() -> void:
	_graph = _make_graph()
	_test_encode()
	_test_centers()
	_test_build()
	_test_group_ports()
	_test_speed_limit()
	_test_next_lane()
	_test_reversed_manual_target()
	_test_neighbors()
	_test_follow_clamp()
	_test_incremental()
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


func _test_reversed_manual_target() -> void:
	var design := JunctionDesign.new()
	design.add_guide_override(1, 2, 2, 3)
	_graph.designs[2] = design
	var curves := Callable(self, "_curve_for")
	var source := LaneGraph.encode(1, 2)
	var target := LaneGraph.encode(2, 3)
	var fallback := LaneGraph.encode(2, 2)
	var lanes := LaneGraph.build(_graph, curves)
	_assert(lanes.next_of(source) == target and lanes.manual_next_of(source), "manual: a departing target overrides the straight lane")

	_graph.edges[2].lane_group.lanes[3].forward = true
	var dirty := {"all": false, "edges": PackedInt32Array([2]), "nodes": PackedInt32Array()}
	_assert(LaneGraphBuild.apply_patch(lanes, _graph, curves, dirty), "manual: reversing the target patches the table in place")
	_assert(lanes.next_of(source) == fallback and not lanes.manual_next_of(source), "manual: patch ignores a target reversed toward the junction")
	var fresh := LaneGraph.build(_graph, curves)
	_assert(fresh.next_of(source) == fallback and not fresh.manual_next_of(source), "manual: full build ignores a target reversed toward the junction")

	_graph.edges[2].lane_group.lanes[3].forward = false
	_graph.designs.erase(2)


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


# @AI:FN <=_test_group_ports ; three members on the origin, node 14 joins later, four outer ends
func _make_group_graph() -> GroupGraph:
	var graph := GroupGraph.new()
	for i in 3:
		var nid := 11 + i
		graph.members.append(nid)
		graph.node_group[nid] = 0
		graph.nodes[nid] = Vector3.ZERO
	graph.nodes[14] = Vector3.ZERO
	var outer := {21: Vector3(60.0, 0.0, 0.0), 22: Vector3(0.0, 0.0, 60.0), 23: Vector3(-60.0, 0.0, 0.0), 24: Vector3(0.0, 0.0, -60.0)}
	for i in 4:
		var edge_id := 1 + i
		var near := 11 + i
		var far := 21 + i
		var edge := FakeEdge.new()
		edge.a = near
		edge.b = far
		edge.lane_group = LaneGroup.make_default()
		graph.edges[edge_id] = edge
		graph.nodes[far] = outer[far]
		graph.adjacency[near] = PackedInt32Array([edge_id])
		graph.adjacency[far] = PackedInt32Array([edge_id])
	return graph


# @AI:FN <=_test_group_ports ; straight arm curve, p0/p3 follow the live node positions
func _group_curve_for(edge_id: int) -> CurveSample:
	var edge: FakeEdge = _group.edges[edge_id]
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.p0 = _group.nodes[edge.a]
	curve.p3 = _group.nodes[edge.b]
	var dir := (curve.p3 - curve.p0).normalized()
	curve.start_dir = dir
	curve.end_dir = dir
	curve.total = EDGE_LENGTH
	return curve


# @AI:BLOCK tags=port.key,junction.rep,port.bucket,member.move
# @AI:FN <=_initialize ; four arms of one group share the rep port bucket
func _test_group_ports() -> void:
	_group = _make_group_graph()
	var curves := Callable(self, "_group_curve_for")
	var lanes := LaneGraph.build(_group, curves)
	_assert(lanes.edge_nodes[1] == Vector2i(11, 21), "group: the member end maps to the rep key")
	_assert(lanes.edge_nodes[4] == Vector2i(14, 24), "group: a plain endpoint stays its own key")
	_assert(lanes.arm_count(11) == 3, "group: three members share one port bucket, got %d" % lanes.arm_count(11))
	_assert(lanes.node_position(11) == Vector3.ZERO, "group: the port position is the member centroid")
	var enter := LaneGraph.encode(1, 0)
	_assert(lanes.exit_node[enter] == 11, "group: the entering lane exits at the rep key")
	_assert(lanes.arm_index[enter] >= 0 and lanes.arm_index[enter] < 3, "group: the arm index lands in the bucket")
	_assert(lanes.stop_line_of(enter) >= 0.0, "group: a three arm bucket carries a stop line")
	_assert(lanes.next_of(enter) == LaneGraph.encode(3, 2), "group: the straight opposite arm wins the turn")

	var before := lanes.version
	_group.nodes[12] = Vector3(3.0, 0.0, 0.0)
	var dirty := {"all": false, "edges": PackedInt32Array([2]), "nodes": PackedInt32Array([12])}
	var patched := LaneGraph.build(_group, curves, dirty, lanes)
	_assert(patched == lanes, "group: a member move patches the table in place")
	_assert(patched.version > before, "group: the member move bumps the version")
	_assert(is_equal_approx(patched.node_position(11).x, 1.0), "group: the centroid follows the member, got %.2f" % patched.node_position(11).x)
	_assert(patched.arm_count(11) == 3, "group: the moved member keeps three arms")

	_group.node_group[14] = 0
	_group.members.append(14)
	var join := {"all": false, "edges": PackedInt32Array([4]), "nodes": PackedInt32Array([14])}
	var joined := LaneGraph.build(_group, curves, join, patched)
	_assert(joined.edge_nodes[4] == Vector2i(11, 24), "group join: the arm mounts on the rep key")
	_assert(joined.arm_count(11) == 4, "group join: four arms in one bucket, got %d" % joined.arm_count(11))
	_assert(joined.arm_count(14) == 0, "group join: the old bucket loses the arm")
	_assert(is_equal_approx(joined.node_position(11).x, 0.75), "group join: the centroid includes the new member")


# @AI:BLOCK tags=incremental,equivalence,benchmark ; a patched table must equal a from scratch table
# @AI:FN <=_initialize ; edit a few edges, patch them in, then compare against a full rebuild
func _test_incremental() -> void:
	_grid = _make_grid()
	var curves := Callable(self, "_grid_curve_for")
	var started := Time.get_ticks_usec()
	var full := LaneGraph.build(_grid, curves)
	var full_us := Time.get_ticks_usec() - started
	var before := full.version
	# @AI:VAR edits: a solid boundary, a longer crosswalk, a speed limit, and a moved node (four arms rotate)
	var edited := 200
	var moved := 13
	_grid.edges[edited].marking_form = 2
	_grid.edges[edited].crosswalk_length_a = 6.0
	_grid.edges[edited].lane_group.set_speed_limit(0, 60)
	_grid.nodes[moved] = _grid.nodes[moved] + Vector3(3.0, 0.0, -4.0)
	var dirty_edges := PackedInt32Array([edited])
	for edge_id in _grid.adjacency[moved]:
		if edge_id != edited:
			dirty_edges.append(edge_id)
	var dirty := {"all": false, "edges": dirty_edges, "nodes": PackedInt32Array()}

	started = Time.get_ticks_usec()
	var patched := LaneGraph.build(_grid, curves, dirty, full)
	var step_us := Time.get_ticks_usec() - started
	_assert(patched == full, "incremental: the previous table must be patched in place")
	_assert(patched.version > before, "incremental: the version must move past the full build")
	_assert(not patched.dirty_edges.is_empty(), "incremental: dirty_edges must report the patch")

	started = Time.get_ticks_usec()
	var fresh := LaneGraph.build(_grid, curves)
	var fresh_us := Time.get_ticks_usec() - started
	full_us = mini(full_us, fresh_us)
	_compare_tables(patched, fresh)
	print("incremental: edges=%d dirty=%d lanes=%d step=%.2f ms full=%.2f ms" % [
		_grid.edges.size(), dirty_edges.size(), fresh.live_lanes.size(),
		float(step_us) / 1000.0, float(full_us) / 1000.0])
	_assert(step_us * 5 < full_us, "incremental: %.2f ms must stay under a fifth of %.2f ms" % [
		float(step_us) / 1000.0, float(full_us) / 1000.0])

	# @AI:VAR benchmark: a single edge and ten edges on the very same table, best of three runs
	var prev := fresh
	var one_edges := PackedInt32Array([20])
	var ten_edges := PackedInt32Array([20, 21, 22, 23, 24, 25, 26, 27, 28, 29])
	var one_us := 1 << 30
	var ten_us := 1 << 30
	for i in 3:
		var mark := Time.get_ticks_usec()
		prev = LaneGraph.build(_grid, curves, {"all": false, "edges": one_edges, "nodes": PackedInt32Array()}, prev)
		one_us = mini(one_us, Time.get_ticks_usec() - mark)
		mark = Time.get_ticks_usec()
		prev = LaneGraph.build(_grid, curves, {"all": false, "edges": ten_edges, "nodes": PackedInt32Array()}, prev)
		ten_us = mini(ten_us, Time.get_ticks_usec() - mark)
	print("incremental timing: one=%.2f ms ten=%.2f ms full=%.2f ms" % [
		float(one_us) / 1000.0, float(ten_us) / 1000.0, float(full_us) / 1000.0])


# @AI:FN <=_test_incremental ; GRID x GRID lattice, node = i * GRID + j, edges numbered from 1
func _make_grid() -> GridGraph:
	var graph := GridGraph.new()
	for j in GRID:
		for i in GRID:
			graph.nodes[i * GRID + j] = Vector3(float(i) * SPAN, 0.0, float(j) * SPAN)
	var next_edge := 1
	for j in GRID:
		for i in GRID:
			var node := i * GRID + j
			if i + 1 < GRID:
				_join(graph, next_edge, node, (i + 1) * GRID + j)
				next_edge += 1
			if j + 1 < GRID:
				_join(graph, next_edge, node, i * GRID + (j + 1))
				next_edge += 1
	return graph


# @AI:FN <=_make_grid ; one straight edge, default lane group, adjacency on both ends
func _join(graph: GridGraph, edge_id: int, a: int, b: int) -> void:
	var edge := FakeEdge.new()
	edge.a = a
	edge.b = b
	edge.lane_group = LaneGroup.make_default()
	graph.edges[edge_id] = edge
	for end in [a, b]:
		var list: PackedInt32Array = graph.adjacency.get(end, PackedInt32Array())
		list.append(edge_id)
		graph.adjacency[end] = list


# @AI:FN <=_test_incremental ; straight curve between the two node positions, length follows the move
func _grid_curve_for(edge_id: int) -> CurveSample:
	var edge: FakeEdge = _grid.edges.get(edge_id, null)
	if edge == null:
		return null
	var pa: Vector3 = _grid.nodes[edge.a]
	var pb: Vector3 = _grid.nodes[edge.b]
	var span := pa.distance_to(pb)
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.total = span
	curve.p0 = pa
	curve.p3 = pb
	curve.points = PackedVector3Array([pa, pb])
	curve.cum = PackedFloat32Array([0.0, span])
	curve.start_dir = (pb - pa).normalized()
	curve.end_dir = curve.start_dir
	return curve


# @AI:FN <=_test_incremental ; every column of every row, floats within TOLERANCE
func _compare_tables(patched: LaneGraph, fresh: LaneGraph) -> void:
	_assert(patched.total_lanes == fresh.total_lanes, "incremental: total_lanes %d vs %d" % [patched.total_lanes, fresh.total_lanes])
	_assert(patched.live_lanes == fresh.live_lanes, "incremental: the live_lanes order differs")
	var mask := 0
	var first := -1
	for lane in fresh.live_lanes:
		var diff := _lane_diff(patched, fresh, lane)
		if diff == 0:
			continue
		mask |= diff
		if first < 0:
			first = lane
	_assert(mask == 0, "incremental: column mask 0x%x differs, first lane %d" % [mask, first])
	var unused := 0
	for lane in fresh.total_lanes:
		if patched.is_valid(lane) != fresh.is_valid(lane):
			unused += 1
	_assert(unused == 0, "incremental: %d rows disagree on validity" % unused)
	var arms := 0
	for node: int in fresh.ports:
		if patched.ports.get(node, PackedInt32Array()) != fresh.ports[node]:
			arms += 1
	_assert(arms == 0, "incremental: %d nodes disagree on the arm order" % arms)


# @AI:FN <=_compare_tables ; one bit per column, so a single pass reports which columns diverged
func _lane_diff(patched: LaneGraph, fresh: LaneGraph, lane: int) -> int:
	var diff := 0
	if patched.next_lane[lane] != fresh.next_lane[lane]:
		diff |= 1
	if not _near(patched.next_gap[lane], fresh.next_gap[lane]):
		diff |= 2
	if not _near(patched.length[lane], fresh.length[lane]):
		diff |= 4
	if not _near(patched.trim_entry[lane], fresh.trim_entry[lane]):
		diff |= 8
	if not _near(patched.stop_line[lane], fresh.stop_line[lane]):
		diff |= 16
	if not _near(patched.solid_s[lane], fresh.solid_s[lane]):
		diff |= 32
	if not _near(patched.turn_cap[lane], fresh.turn_cap[lane]):
		diff |= 64
	if patched.turn_side[lane] != fresh.turn_side[lane]:
		diff |= 128
	if patched.left_lane[lane] != fresh.left_lane[lane]:
		diff |= 256
	if patched.right_lane[lane] != fresh.right_lane[lane]:
		diff |= 512
	if patched.cross_left[lane] != fresh.cross_left[lane]:
		diff |= 1024
	if patched.cross_right[lane] != fresh.cross_right[lane]:
		diff |= 2048
	if patched.arm_index[lane] != fresh.arm_index[lane]:
		diff |= 4096
	if not _near(patched.center[lane], fresh.center[lane]):
		diff |= 8192
	if not _near(patched.speed_limit[lane], fresh.speed_limit[lane]):
		diff |= 16384
	if patched.forward[lane] != fresh.forward[lane]:
		diff |= 32768
	return diff


# @AI:FN <=_lane_diff ; float comparison with the project tolerance
func _near(a: float, b: float) -> bool:
	return absf(a - b) <= TOLERANCE


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, message: String) -> void:
	if condition:
		return
	_failures += 1
	printerr("FAIL lane graph: %s" % message)
