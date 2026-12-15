extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=collision_system_test|deps=collision_system.gd,follow_system.gd,lane_graph.gd,vehicle_store.gd|callers=none|risk=2
#@ai:tags=test,sim,collision,separation,overlap,jam,unstick,spill,ttc,emergency,safe.gap,turn.cap,gate
# @AI:FN run: godot --headless --path . --script res://tests/test_collision_system.gd
# @AI:INVARIANT prints collision system: ALL PASS and exits 0, or lists every failure and exits 1
# @AI:WHY a fake graph: RoadGraph logs through the Log autoload, which does not exist under --script

const DT := 0.05
const LONG_TICKS := 400

var _failures := 0
var _graph: FakeGraph = null
var _lanes: LaneGraph = null


# @AI:INVARIANT tangent points from the node into the edge body
class FakeEdge extends RefCounted:
	var a := 0
	var b := 0
	var lane_group := LaneGroup.new()
	var tangent_start := Vector3(0, 0, 1)
	var tangent_end := Vector3(0, 0, -1)
	var trim_a := 0.0
	var trim_b := 0.0
	var crosswalk_length_a := 3.5
	var crosswalk_length_b := 3.5
	var marking_form := 0

	func get_marking_form(_slot: int) -> int:
		return marking_form

	func get_tangent(node_id: int) -> Vector3:
		return tangent_start if node_id == a else tangent_end


class FakeGraph extends RefCounted:
	var edges: Dictionary[int, FakeEdge] = {}
	var adjacency: Dictionary[int, PackedInt32Array] = {}


# @AI:FN engine entry ; runs every case, then quits with the verdict
func _initialize() -> void:
	_graph = _make_graph()
	_lanes = LaneGraph.build(_graph, Callable(self, "_curve_for"))
	_test_separation()
	_test_jam_unstick()
	_test_spill_stops_entry()
	_test_graded_braking()
	_test_turn_cap()
	_test_turn_release()
	print("collision system: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; node 2 is a right angle, node 3 continues straight
func _make_graph() -> FakeGraph:
	var graph := FakeGraph.new()
	graph.edges[1] = _edge(1, 2, Vector3(0, 0, -1), Vector3(0, 0, 1))
	graph.edges[2] = _edge(2, 3, Vector3(1, 0, 0), Vector3(-1, 0, 0))
	graph.edges[3] = _edge(3, 4, Vector3(1, 0, 0), Vector3(-1, 0, 0))
	return graph


# @AI:FN <=_make_graph ; one edge with both junction trims, so the faces sit apart
func _edge(a: int, b: int, start: Vector3, end: Vector3) -> FakeEdge:
	var edge := FakeEdge.new()
	edge.a = a
	edge.b = b
	edge.lane_group = LaneGroup.make_default()
	edge.tangent_start = start
	edge.tangent_end = end
	edge.trim_a = 5.0
	edge.trim_b = 5.0
	return edge


# @AI:FN <=_initialize ; two cars on one point are pushed apart, the follower loses its speed
# @AI:INVARIANT slot 2 travels a->b, slot 0 travels b->a
func _test_separation() -> void:
	var store := VehicleStore.new()
	var lead := store.alloc()
	var rear := store.alloc()
	store.lane[lead] = LaneGraph.encode(2, 2)
	store.s[lead] = 51.0
	store.speed[lead] = 0.0
	store.lane[rear] = LaneGraph.encode(2, 2)
	store.s[rear] = 50.0
	store.speed[rear] = 6.0
	_prime(store)

	var fixed := CollisionSystem.tick(store, _lanes)
	var gap := store.s[lead] - store.s[rear] - FollowSystem.VEHICLE_LENGTH

	_assert(fixed == 1, "separation: one car corrected, got %d" % fixed)
	_assert(gap >= CollisionSystem.MIN_BUMPER_GAP - 0.001, "separation: bumper gap restored to %.2f" % gap)
	_assert(store.speed[rear] <= store.speed[lead] + 0.001, "separation: follower speed capped, v=%.2f" % store.speed[rear])


# @AI:FN <=_initialize ; a stopped pair opens its debounce only when a lateral escape exists
func _test_jam_unstick() -> void:
	var lane := LaneGraph.encode(1, 2)
	var store := VehicleStore.new()
	var lead := store.alloc()
	var rear := store.alloc()
	store.lane[lead] = lane
	store.s[lead] = 60.0
	store.lane[rear] = lane
	store.s[rear] = 60.0 - FollowSystem.VEHICLE_LENGTH - 2.0
	store.change_cool[rear] = ChangeSystem.COOLDOWN
	_prime(store)

	CollisionSystem.tick(store, _lanes)
	_assert(store.change_cool[rear] == 0.0, "jam: the debounce is released, got %.2f" % store.change_cool[rear])

	_lanes.cross_left[lane] = 0
	var blocked := VehicleStore.new()
	var head := blocked.alloc()
	var tail := blocked.alloc()
	blocked.lane[head] = lane
	blocked.s[head] = 60.0
	blocked.lane[tail] = lane
	blocked.s[tail] = 60.0 - FollowSystem.VEHICLE_LENGTH - 2.0
	blocked.change_cool[tail] = ChangeSystem.COOLDOWN
	_prime(blocked)

	CollisionSystem.tick(blocked, _lanes)
	_assert(blocked.change_cool[tail] > 0.0, "jam: no escape lane keeps the debounce")
	_lanes.cross_left[lane] = 1


# @AI:FN <=_initialize ; a backed up exit stops newcomers before the junction face
func _test_spill_stops_entry() -> void:
	var lane := LaneGraph.encode(1, 2)
	var next := LaneGraph.encode(2, 2)
	var store := VehicleStore.new()
	var front := store.alloc()
	var car := store.alloc()
	store.lane[front] = next
	store.s[front] = 1.0
	store.speed[front] = 0.0
	store.lane[car] = lane
	store.s[car] = 60.0
	store.speed[car] = 14.0
	store.desired_speed[car] = 14.0

	for _tick in LONG_TICKS:
		FollowSystem.tick(store, _lanes, DT, 0.0)
		# @AI:WHY pin the front car: an IDM row always creeps at the 1 m/s floor, a jam must not
		store.s[front] = 1.0
		store.speed[front] = 0.0

	var run := _lanes.run_of(lane)
	_assert(store.lane[car] == lane, "spill: the car stays on its own lane")
	_assert(store.speed[car] < 0.5, "spill: the car comes to rest, v=%.2f" % store.speed[car])
	_assert(store.s[car] < run, "spill: the nose never enters the junction, s=%.2f run=%.2f" % [store.s[car], run])


# @AI:FN <=_initialize ; the adaptive safe gap and the three braking levels
func _test_graded_braking() -> void:
	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = 0
	store.speed[id] = 12.0
	store.desired_speed[id] = 20.0

	var far := FollowSystem.accel_gap(store, id, 25.0, 5.0)
	var near := FollowSystem.accel_gap(store, id, 10.0, 5.0)
	var touch := FollowSystem.accel_gap(store, id, 0.5, 5.0)

	_assert(near <= -FollowSystem.BRAKE_HARD + 0.001, "graded: a short ttc reaches the hard level, a=%.2f" % near)
	_assert(far > near, "graded: a wide gap is braked less, far=%.2f near=%.2f" % [far, near])
	_assert(touch <= -FollowSystem.BRAKE_MAX + 0.001, "graded: contact gap is emergency, a=%.2f" % touch)

	var slow := FollowSystem.safe_gap(store, id, 4.0)
	var fast := FollowSystem.safe_gap(store, id, 16.0)
	_assert(fast > slow * 1.5, "safe gap: grows with speed, slow=%.2f fast=%.2f" % [slow, fast])


# @AI:FN <=_initialize ; a right angle link caps the speed, a straight link does not
func _test_turn_cap() -> void:
	var cap := _lanes.turn_cap_of(LaneGraph.encode(1, 2))
	_assert(cap > 1.0 and cap < 8.0, "turn cap: the right angle carries a ceiling, %.2f" % cap)
	_assert(_lanes.turn_cap_of(LaneGraph.encode(2, 2)) == 0.0, "turn cap: a straight link carries none")


# @AI:FN <=_initialize ; the ceiling is released inside the arc, so the car speeds up before the turn ends
func _test_turn_release() -> void:
	var turn := LaneGraph.encode(1, 2)
	var cap := _lanes.turn_cap_of(turn)
	var run := _lanes.run_of(turn)
	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = turn
	store.s[id] = run - 20.0
	store.speed[id] = 0.0
	store.desired_speed[id] = 20.0

	var entered := -1.0
	for _tick in LONG_TICKS:
		FollowSystem.tick(store, _lanes, DT, 0.0)
		if entered < 0.0 and store.s[id] >= run:
			entered = store.speed[id]

	_assert(entered > 0.0 and entered <= cap + 0.8, "turn release: the entry speed is capped, v=%.2f cap=%.2f" % [entered, cap])
	_assert(store.speed[id] > entered + 0.5, "turn release: the car speeds up inside the arc, %.2f -> %.2f" % [entered, store.speed[id]])


# @AI:FN <=tests ; build the follow index, then restore the probe state
func _prime(store: VehicleStore) -> void:
	var stations := store.s.duplicate()
	var speeds := store.speed.duplicate()
	FollowSystem.tick(store, _lanes, 0.01, 0.0)
	store.s = stations
	store.speed = speeds


# @AI:FN <=_initialize ; straight test curves with real endpoints, so the faces have a distance
func _curve_for(edge_id: int) -> CurveSample:
	var edge: FakeEdge = _graph.edges[edge_id]
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.p0 = _node_pos(edge.a)
	curve.p3 = _node_pos(edge.b)
	curve.total = curve.p0.distance_to(curve.p3)
	curve.points = PackedVector3Array([curve.p0, curve.p3])
	curve.cum = PackedFloat32Array([0.0, curve.total])
	curve.trim_a = edge.trim_a
	curve.trim_b = edge.trim_b
	return curve


# @AI:FN <=_curve_for ; fixture node layout: two legs of a right angle then a straight tail
func _node_pos(node: int) -> Vector3:
	match node:
		1:
			return Vector3(0, 0, 100)
		2:
			return Vector3.ZERO
		3:
			return Vector3(100, 0, 0)
		_:
			return Vector3(200, 0, 0)


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, label: String) -> void:
	if condition:
		print("PASS %s" % label)
		return
	_failures += 1
	print("FAIL: %s" % label)
