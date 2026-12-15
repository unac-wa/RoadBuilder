extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_view_test|deps=sim_view.gd,sim_world.gd,lane_graph.gd,curve_sample.gd|callers=none|risk=1
#@ai:tags=test,sim,view,heading,lane.change,turn,hop,stop.line
# @AI:FN run: godot --headless --path . --script res://tests/test_sim_view.gd
# @AI:INVARIANT prints ALL PASS and exits 0, or lists every failure and exits 1

const LENGTH := 100.0
const TRIM_A := 12.0
const TRIM_B := 10.0
const BAND := 3.5
const REACH := 0.8 + BAND + 0.7 + 0.35

var _failures := 0
var _graph: FakeGraph = null
var _sim: SimWorld = null
var _view: SimView = null


class FakeEdge extends RefCounted:
	var a := 0
	var b := 0
	var lane_group := LaneGroup.new()
	var crosswalk_length_a := 3.5
	var crosswalk_length_b := 3.5
	var marking_form := 0

	func get_marking_form(slot: int) -> int:
		return marking_form

	func get_tangent(node_id: int) -> Vector3:
		return Vector3(0, 0, 1)


class FakeDesign extends RefCounted:
	var guide_overrides: Array[Vector4i] = []


class FakeGraph extends RefCounted:
	var edges: Dictionary[int, FakeEdge] = {}
	var adjacency: Dictionary[int, PackedInt32Array] = {}
	var designs: Dictionary[int, FakeDesign] = {}

	func incident_edges(node_id: int) -> PackedInt32Array:
		return adjacency.get(node_id, PackedInt32Array())

	func degree(node_id: int) -> int:
		return adjacency.get(node_id, PackedInt32Array()).size()

	func get_junction_design(node_id: int):
		return designs.get(node_id, null)

	func take_sim_dirty() -> Dictionary:
		return {"all": false, "edges": PackedInt32Array(), "nodes": PackedInt32Array()}


func _initialize() -> void:
	_graph = _make_graph()
	_sim = SimWorld.new()
	_sim.setup(_graph, Callable(self, "_curve_for"))
	_sim.rebuild()
	_view = SimView.new()
	_view.sim = _sim

	_test_stop_line()
	_test_heading()
	_test_lane_change_blend()
	_test_turn_hop()
	_test_turn_heading()
	_test_travel_basis()
	print("sim view: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; a T junction at node 2: straight through plus a 90 degree arm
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
	var third := FakeEdge.new()
	third.a = 2
	third.b = 4
	third.lane_group = LaneGroup.make_default()
	graph.edges[1] = first
	graph.edges[2] = second
	graph.edges[3] = third
	graph.adjacency[1] = PackedInt32Array([1])
	graph.adjacency[2] = PackedInt32Array([1, 2, 3])
	graph.adjacency[3] = PackedInt32Array([2])
	graph.adjacency[4] = PackedInt32Array([3])

	# @AI:WHY a guide pair: it forces the 90 degree turn, otherwise the straightest lane wins
	var design := FakeDesign.new()
	design.guide_overrides.append(Vector4i(1, 2, 3, 2))
	graph.designs[2] = design
	return graph


# @AI:FN <=_curve_for ; straight polyline, enough for point_at_station and the tangent
func _curve_for(edge_id: int) -> CurveSample:
	var edge: FakeEdge = _graph.edges[edge_id]
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.total = LENGTH
	curve.trim_a = TRIM_A
	curve.trim_b = TRIM_B
	curve.p0 = _node_point(edge.a)
	curve.p3 = _node_point(edge.b)
	curve.start_dir = (curve.p3 - curve.p0).normalized()
	curve.end_dir = curve.start_dir
	curve.points = PackedVector3Array([curve.p0, curve.p3])
	curve.cum = PackedFloat32Array([0.0, LENGTH])
	return curve


# @AI:FN <=_curve_for ; node layout: 1 at origin, 2 up +Z, 3 further +Z, 4 to +X
func _node_point(node: int) -> Vector3:
	if node == 1:
		return Vector3.ZERO
	if node == 2:
		return Vector3(0, 0, LENGTH)
	if node == 3:
		return Vector3(0, 0, LENGTH * 2.0)
	return Vector3(LENGTH, 0, LENGTH)


# @AI:FN <=_initialize ; the painted band sits trim + reach behind the junction face
func _test_stop_line() -> void:
	var lane := LaneGraph.encode(1, 2)
	_assert(_sim.lanes.forward[lane] == 0, "stop line: slot 2 travels a to b")
	var run := LENGTH - TRIM_A - TRIM_B
	var expected := run - REACH
	_assert(is_equal_approx(_sim.lanes.run_of(lane), run), "stop line: the drivable run is face to face, got %.2f" % _sim.lanes.run_of(lane))
	_assert(is_equal_approx(_sim.lanes.stop_line_of(lane), expected), "stop line: %.2f vs %.2f" % [_sim.lanes.stop_line_of(lane), expected])
	_assert(_sim.lanes.stop_line_of(LaneGraph.encode(2, 2)) < 0.0, "stop line: a dead end carries none")


# @AI:FN <=_initialize ; the nose axis is the travel tangent for both lane directions
func _test_heading() -> void:
	_view._views.clear()
	var lane := LaneGraph.encode(1, 2)
	var id := _alloc_car(lane, 50.0)
	var xf := _view._transform_for(id, lane, 50.0, 0.05)
	_assert(xf.basis.x.normalized().dot(Vector3(0, 0, 1)) > 0.99, "heading: a to b lanes face +Z")

	var back := LaneGraph.encode(1, 0)
	_sim.vehicles.lane[id] = back
	var turned := _view._transform_for(id, back, 50.0, 0.05)
	_assert(turned.basis.x.normalized().dot(Vector3(0, 0, -1)) > 0.99, "heading: b to a lanes face -Z")


# @AI:FN <=_initialize ; a lane change eases the lateral offset instead of snapping
func _test_lane_change_blend() -> void:
	_view._views.clear()
	var outer := LaneGraph.encode(1, 3)
	var inner := LaneGraph.encode(1, 2)
	var id := _alloc_car(outer, 50.0)
	var start := _view._transform_for(id, outer, 50.0, 0.05)
	var lat_start := -start.origin.x
	_sim.vehicles.lane[id] = inner
	var mid := _view._transform_for(id, inner, 50.0, 0.16)
	var lat_mid := -mid.origin.x
	_assert(lat_mid < lat_start - 0.001, "lane change: the car leaves the outer lane")
	_assert(lat_mid > 1.75 + 0.001, "lane change: it does not reach the inner lane in one frame")
	var done := mid
	var bounded := true
	var leaned := false
	for i in 20:
		done = _view._transform_for(id, inner, 50.0, 0.1)
		var nose := done.basis.x.normalized()
		var align := nose.dot(Vector3(0, 0, 1))
		if align < 0.999:
			leaned = true
		if align < 0.95:
			bounded = false
	_assert(absf(-done.origin.x - 1.75) < 0.01, "lane change: the blend settles on the inner centre, got %.2f" % (-done.origin.x))
	_assert(bounded, "lane change: the yaw stays inside the small steer range")
	_assert(leaned, "lane change: the nose leans toward the target lane")
	_assert(done.basis.x.normalized().dot(Vector3(0, 0, 1)) > 0.999, "lane change: the nose straightens on arrival")


# @AI:FN <=_initialize ; the junction interior is a guide style Bezier driven by s, not by a timer
func _test_turn_hop() -> void:
	_view._views.clear()
	var from_lane := LaneGraph.encode(1, 2)
	var run: float = _sim.lanes.run_of(from_lane)
	var gap: float = _sim.lanes.gap_of(from_lane)
	_assert(gap > 1.0, "turn: the junction gap is charged to the incoming lane, got %.2f" % gap)
	_assert(is_equal_approx(_sim.lanes.lane_length(from_lane), run + gap), "turn: length = run + gap")
	var id := _alloc_car(from_lane, run + gap * 0.5)
	var mid := _view._transform_for(id, from_lane, run + gap * 0.5, 0.05)
	var last := _view._transform_for(id, from_lane, run + gap * 0.999, 0.05)
	_assert(mid.origin.distance_to(last.origin) > 0.1, "turn: the arc is still bending mid way")
	_assert(absf(last.origin.z - (LENGTH + 1.75)) < 0.2, "turn: the arc lands on the new lane centre, got %.2f" % last.origin.z)
	_assert(absf(last.origin.x - TRIM_A) < 0.2, "turn: the arc lands on the new entry face, got %.2f" % last.origin.x)
	_assert(last.basis.x.normalized().dot(Vector3(1, 0, 0)) > 0.99, "turn: the nose ends along +X")


# @AI:FN <=_initialize ; the yaw must stay monotone through the arc, no spin, no sideways nose
func _test_turn_heading() -> void:
	_view._views.clear()
	var from_lane := LaneGraph.encode(1, 2)
	var run: float = _sim.lanes.run_of(from_lane)
	var gap: float = _sim.lanes.gap_of(from_lane)
	var id := _alloc_car(from_lane, run - 0.5)
	var previous := _view._transform_for(id, from_lane, run - 0.5, 0.05)
	_assert(previous.basis.x.normalized().dot(Vector3(0, 0, 1)) > 0.99, "turn heading: the approach faces +Z")

	# @AI:VAR path length against the straight chord: a looping curve spends far more metres
	var path := 0.0
	var worst_dot := 1.0
	var sideways := false
	for i in 21:
		var u := float(i) / 20.0
		var now := _view._transform_for(id, from_lane, run + gap * u, 0.05)
		var nose := now.basis.x.normalized()
		worst_dot = minf(worst_dot, nose.dot(previous.basis.x.normalized()))
		path += now.origin.distance_to(previous.origin)
		var move := now.origin - previous.origin
		if move.length() > 0.05 and nose.dot(move.normalized()) < 0.5:
			sideways = true
		previous = now

	_assert(worst_dot > 0.8, "turn heading: no frame flips the nose, worst dot=%.2f" % worst_dot)
	_assert(not sideways, "turn heading: the nose follows the motion through the turn")
	_assert(previous.basis.x.normalized().dot(Vector3(1, 0, 0)) > 0.99, "turn heading: it ends along +X")
	_assert(path < 60.0, "turn heading: no loop around the junction, path=%.1f m" % path)


# @AI:FN <=_initialize ; a diagonal heading must not shear the box, which would lay it sideways
func _test_travel_basis() -> void:
	var heading := Vector3(0.6, 0.0, 0.8).normalized()
	var size := Vector3(5.0, 1.6, 2.0)
	var basis := SimView._travel_basis(heading, size)
	_assert(basis.x.normalized().dot(heading) > 0.999, "basis: the length axis follows the heading")
	_assert(is_equal_approx(basis.x.length(), size.x), "basis: the length axis keeps its own scale, got %.2f" % basis.x.length())
	_assert(is_equal_approx(basis.z.length(), size.z), "basis: the width axis keeps its own scale, got %.2f" % basis.z.length())
	_assert(absf(basis.x.normalized().dot(basis.z.normalized())) < 0.001, "basis: the axes stay orthogonal")


# @AI:FN <=tests ; one live car on a lane, every previous row released
func _alloc_car(lane: int, station: float) -> int:
	var rows := _sim.vehicles.lane.size()
	for old in rows:
		_sim.vehicles.release(old)
	var id := _sim.vehicles.alloc()
	_sim.vehicles.lane[id] = lane
	_sim.vehicles.s[id] = station
	_sim.vehicles.speed[id] = 8.0
	_sim.vehicles.desired_speed[id] = 13.9
	return id


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, message: String) -> void:
	if condition:
		return
	_failures += 1
	printerr("FAIL sim view: %s" % message)
