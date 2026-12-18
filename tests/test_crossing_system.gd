extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=crossing_system_test|deps=lane_graph.gd,signal_controller.gd,signal_plan.gd,crossing_system.gd|callers=none|risk=1
#@ai:tags=test,sim,crossing,stop.line,signal,barrier,red.light,yellow.light,arm,incremental,refresh,patch
# @AI:FN run: godot --headless --path . --script res://tests/test_crossing_system.gd
# @AI:INVARIANT prints ALL PASS and exits 0, or lists every failure and exits 1
# @AI:WHY a fake graph: RoadGraph logs through the Log autoload, which does not exist under --script

const EDGE_LENGTH := 100.0
const SIGNAL_NODE := 2
const FREE_NODE := 3
const GREEN_SPAN := 10.0
const YELLOW_SPAN := 2.0
const ALL_RED_SPAN := 1.0
const YELLOW_WAIT := 10.5
const RED_WAIT := 2.0

var _failures := 0
var _graph: FakeGraph = null

var _lanes: LaneGraph = null
var _signals: SignalController = null
var _cross: CrossingSystem = null

var _lane := -1
var _free_lane := -1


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
	_lanes = LaneGraph.build(_graph, Callable(self, "_curve_for"))
	_pick_lanes()
	_signals = SignalController.new()
	_cross = CrossingSystem.new()
	_test_setup()
	_test_no_plan()
	_test_phases()
	_test_right_on_red()
	_test_disabled()
	_test_patch_keeps_barrier()
	_test_wait_phase()
	_test_bounds()
	print("crossing system: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; a T junction at node 2, so its ends carry a painted stop line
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
	third.tangent_start = Vector3(1, 0, 0)
	third.tangent_end = Vector3(-1, 0, 0)
	third.lane_group = LaneGroup.make_default()
	graph.edges[1] = first
	graph.edges[2] = second
	graph.edges[3] = third
	# @AI:WHY a detached fourth edge: the incremental guard needs one dirty edge to be a quarter of the set
	var fourth := FakeEdge.new()
	fourth.a = 5
	fourth.b = 6
	fourth.lane_group = LaneGroup.make_default()
	graph.edges[4] = fourth
	graph.adjacency[1] = PackedInt32Array([1])
	graph.adjacency[2] = PackedInt32Array([1, 2, 3])
	graph.adjacency[3] = PackedInt32Array([2])
	graph.adjacency[4] = PackedInt32Array([3])
	graph.adjacency[5] = PackedInt32Array([4])
	graph.adjacency[6] = PackedInt32Array([4])
	return graph


# @AI:FN <=_initialize ; one lane leaving at the signal node, one leaving at the planless node
func _pick_lanes() -> void:
	for slot in 4:
		var lane_id := LaneGraph.encode(2, slot)
		if not _lanes.is_valid(lane_id):
			continue
		if _lane < 0 and _lanes.exit_node[lane_id] == SIGNAL_NODE:
			_lane = lane_id
		elif _free_lane < 0 and _lanes.exit_node[lane_id] == FREE_NODE:
			_free_lane = lane_id


# @AI:FN <=_initialize ; both columns follow the lane table and every lane starts released
func _test_setup() -> void:
	_cross.setup(_lanes)
	_assert(_cross.stop_s.size() == _lanes.total_lanes, "setup: one row per lane id, got %d" % _cross.stop_s.size())
	_assert(_cross.hard.size() == _lanes.total_lanes, "setup: the hard column matches")
	_assert(_lane >= 0, "setup: the test lane exists")
	_assert(_lanes.exit_node[_lane] == SIGNAL_NODE, "setup: the test lane exits at the signal node")
	_assert(_lanes.arm_of(_lane) >= 0, "setup: the test lane knows its arm")
	_assert(_lanes.stop_line_of(_lane) > 0.0, "setup: the test lane has a stop line")
	_assert(_cross.barrier_for(_lane) == CrossingSystem.NO_BARRIER, "setup: nothing blocked before the first tick")


# @AI:FN <=_initialize ; no plan on the exit node means no light, so no barrier
func _test_no_plan() -> void:
	_cross.tick(_lanes, _signals)
	_assert(_cross.barrier_for(_lane) == CrossingSystem.NO_BARRIER, "no plan: the lane stays released")
	_assert(not _cross.is_hard(_lane), "no plan: never a hard stop")


# @AI:FN <=_initialize ; green releases, yellow is a soft stop, all-red is a hard stop
func _test_phases() -> void:
	var plan := SignalPlan.new()
	plan.node_id = SIGNAL_NODE
	plan.phases.append({
		"green": GREEN_SPAN,
		"yellow": YELLOW_SPAN,
		"all_red": ALL_RED_SPAN,
		"arms": PackedInt32Array([_lanes.arm_of(_lane)]),
	})
	_signals.set_plan(plan)

	_cross.tick(_lanes, _signals)
	_assert(_cross.barrier_for(_lane) == CrossingSystem.NO_BARRIER, "green: the lane is released, got %.2f" % _cross.barrier_for(_lane))

	_signals.tick(YELLOW_WAIT)
	_cross.tick(_lanes, _signals)
	var line := _lanes.stop_line_of(_lane)
	_assert(is_equal_approx(_cross.barrier_for(_lane), line), "yellow: the barrier sits on the stop line")
	_assert(not _cross.is_hard(_lane), "yellow: soft stop")

	_signals.tick(RED_WAIT)
	_cross.tick(_lanes, _signals)
	_assert(is_equal_approx(_cross.barrier_for(_lane), line), "red: the barrier sits on the stop line")
	_assert(_cross.is_hard(_lane), "red: hard stop")
	_assert(_cross.barrier_for(_free_lane) == CrossingSystem.NO_BARRIER, "red: a lane at a planless node stays free")


# @AI:FN <=_initialize ; a right turning arm clears the red light, the straight arm still stops
func _test_right_on_red() -> void:
	var right := -1
	for lane_id in _lanes.total_lanes:
		if not _lanes.is_valid(lane_id):
			continue
		if _lanes.exit_node[lane_id] == SIGNAL_NODE and _lanes.turn_side_of(lane_id) < 0:
			right = lane_id
			break
	_assert(right >= 0, "right on red: the fixture carries a right turning lane")
	if right < 0:
		return
	_assert(_cross.barrier_for(right) == CrossingSystem.NO_BARRIER, "right on red: the lane clears the red light")
	_assert(_cross.is_hard(_lane), "right on red: the straight lane still holds a hard stop")


# @AI:FN <=_initialize ; the master switch releases every lane and the next tick rebuilds it
func _test_disabled() -> void:
	_cross.enabled = false
	_cross.tick(_lanes, _signals)
	_assert(_cross.barrier_for(_lane) == CrossingSystem.NO_BARRIER, "disabled: every lane is released")
	_cross.enabled = true
	_cross.tick(_lanes, _signals)
	_assert(_cross.is_hard(_lane), "enabled: the red barrier comes back on the same clock")


# @AI:BLOCK tags=incremental,refresh,patch ; a patched table must not keep the old barrier
# @AI:FN <=_initialize ; green, then a longer crosswalk patched in, then red on the new stop line
func _test_patch_keeps_barrier() -> void:
	var signals := SignalController.new()
	var plan := SignalPlan.new()
	plan.node_id = SIGNAL_NODE
	plan.phases.append({
		"green": GREEN_SPAN,
		"yellow": YELLOW_SPAN,
		"all_red": ALL_RED_SPAN,
		"arms": PackedInt32Array([_lanes.arm_of(_lane)]),
	})
	signals.set_plan(plan)
	_cross.enabled = true
	_cross.setup(_lanes)
	_cross.tick(_lanes, signals)
	_assert(_cross.barrier_for(_lane) == CrossingSystem.NO_BARRIER, "patch: green releases the lane")

	# @AI:WHY a longer crosswalk: the painted line retreats, so the barrier has to move with it
	var edge_id := LaneGraph.edge_of(_lane)
	var before := _lanes.stop_line_of(_lane)
	_graph.edges[edge_id].crosswalk_length_a = 8.0
	_graph.edges[edge_id].crosswalk_length_b = 8.0
	var dirty := {"all": false, "edges": PackedInt32Array([edge_id]), "nodes": PackedInt32Array()}
	_lanes = LaneGraph.build(_graph, Callable(self, "_curve_for"), dirty, _lanes)
	_assert(not _lanes.dirty_edges.is_empty(), "patch: the rebuild must stay incremental")
	_assert(_lanes.stop_line_of(_lane) < before - 1.0, "patch: the longer crosswalk pulls the line back")
	_cross.refresh(_lanes)
	_cross.tick(_lanes, signals)

	signals.tick(YELLOW_WAIT)
	_cross.tick(_lanes, signals)
	signals.tick(RED_WAIT)
	_cross.tick(_lanes, signals)
	var line := _lanes.stop_line_of(_lane)
	_assert(is_equal_approx(_cross.barrier_for(_lane), line), "patch: the red barrier sits on the new line, %.2f vs %.2f" % [_cross.barrier_for(_lane), line])
	_assert(_cross.is_hard(_lane), "patch: the patched lane still holds a hard stop")
	_assert(_cross.barrier_for(_free_lane) == CrossingSystem.NO_BARRIER, "patch: a lane at a planless node stays free")


# @AI:FN <=_initialize ; a staged lane holds two lines through clearance
func _test_wait_phase() -> void:
	var signals := SignalController.new()
	var plan := SignalPlan.new()
	plan.node_id = SIGNAL_NODE
	plan.add_phase()
	plan.add_phase()
	var key := SignalPlan.lane_key(_lanes.edge_id_of[_lane], _lanes.slot_of[_lane])
	plan.set_lane_mode(0, key, SignalPlan.Mode.ENTER_WAIT)
	_assert(not plan.validation_error().is_empty(), "entry needs a release phase")
	plan.set_lane_mode(1, key, SignalPlan.Mode.GO)
	signals.set_plan(SignalPlan.from_dict(SIGNAL_NODE, plan.to_dict()))
	var path := LaneGraph.JunctionPath.Wait.new()
	path.stop = 4.0
	path.total = 20.0
	var old_length := _lanes.length[_lane]
	var old_gap := _lanes.next_gap[_lane]
	_lanes.length[_lane] = _lanes.run_of(_lane) + path.total
	_lanes.next_gap[_lane] = path.total
	_lanes.wait_paths[_lane] = path
	_cross.setup(_lanes)
	_cross.tick(_lanes, signals)
	var inner := _lanes.wait_stop_of(_lane)
	var approach := _lanes.stop_line_of(_lane)
	var half_length := FollowSystem.VEHICLE_LENGTH * 0.5
	_assert(is_equal_approx(_cross.barrier_for(_lane), inner), "entry stops at the inner line")
	var store := VehicleStore.new()
	var first := _wait_vehicle(store, approach - 8.0)
	for _i in 150:
		FollowSystem.tick(store, _lanes, 0.1, 0.0, _cross)
	var nose := store.s[first] + half_length
	var run := _lanes.run_of(_lane)
	_assert(nose > run and nose <= inner + 0.01,
		"entry: eligible vehicle stops inside the waiting area, nose %.2f, inner %.2f" % [nose, inner])
	_assert(nose - FollowSystem.VEHICLE_LENGTH < run - LaneGraph.STOP_PAD,
		"short waiting area: the vehicle can stop with its rear over the crosswalk")

	var follower := _wait_vehicle(store, approach - 8.0)
	for _i in 150:
		FollowSystem.tick(store, _lanes, 0.1, 0.0, _cross)
	var follower_nose := store.s[follower] + half_length
	_assert(follower_nose > approach + 0.01,
		"entry: the queue can extend past the approach line, nose %.2f, approach %.2f" % [follower_nose, approach])
	_assert(store.s[first] - store.s[follower] >= FollowSystem.VEHICLE_LENGTH,
		"entry: the follower keeps clear of the car ahead")

	signals.tick(SignalPlan.DEFAULT_GREEN)
	_cross.tick(_lanes, signals)
	_assert(is_equal_approx(_cross.barrier_for(_lane), approach) and _cross.is_hard(_lane), "entry closes before clearance")
	_assert(is_equal_approx(_cross.inner_stop_s[_lane], inner), "waiting traffic still holds")
	var newcomer := _wait_vehicle(store, approach - 8.0)
	for _i in 100:
		FollowSystem.tick(store, _lanes, 0.1, 0.0, _cross)
	_assert(store.s[first] + half_length <= inner + 0.01, "clearance: the waiting vehicle holds")
	_assert(store.s[newcomer] + half_length <= approach + 0.01, "clearance: the approaching vehicle holds")

	signals.tick(SignalPlan.DEFAULT_YELLOW + SignalPlan.DEFAULT_ALL_RED)
	_cross.tick(_lanes, signals)
	_assert(_cross.barrier_for(_lane) < 0.0 and _cross.inner_stop_s[_lane] < 0.0, "release opens both lines")
	FollowSystem.tick(store, _lanes, 0.1, 0.0, _cross)
	signals.tick(SignalPlan.DEFAULT_GREEN + SignalPlan.DEFAULT_YELLOW)
	_cross.tick(_lanes, signals)
	for _i in 100:
		FollowSystem.tick(store, _lanes, 0.1, 0.0, _cross)
	_assert(is_equal_approx(store.s[first], _lanes.lane_length(_lane)),
		"red: a vehicle committed during full release clears the junction")
	_lanes.wait_paths.erase(_lane)
	_lanes.length[_lane] = old_length
	_lanes.next_gap[_lane] = old_gap


func _wait_vehicle(store: VehicleStore, station: float) -> int:
	var id := store.alloc()
	store.lane[id] = _lane
	store.s[id] = station
	store.desired_speed[id] = 12.0
	return id


# @AI:FN <=_initialize ; unknown ids and an uninitialised system never block a car
func _test_bounds() -> void:
	var fresh := CrossingSystem.new()
	_assert(fresh.barrier_for(5) == CrossingSystem.NO_BARRIER, "bounds: an uninitialised system is free")
	_assert(not fresh.is_hard(5), "bounds: an uninitialised system is soft")
	_assert(_cross.barrier_for(-1) == CrossingSystem.NO_BARRIER, "bounds: a negative id is free")
	_assert(_cross.barrier_for(_lanes.total_lanes) == CrossingSystem.NO_BARRIER, "bounds: an id past the table is free")
	_assert(not _cross.is_hard(-1), "bounds: a negative id is soft")
	_assert(not _cross.is_hard(_lanes.total_lanes), "bounds: an id past the table is soft")
	_cross.clear()
	_assert(_cross.barrier_for(_lane) == CrossingSystem.NO_BARRIER, "clear: every lane is released")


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
	printerr("FAIL crossing system: %s" % message)
