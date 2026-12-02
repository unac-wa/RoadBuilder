extends SceneTree

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=change_system_test|deps=change_system.gd,follow_system.gd,lane_graph.gd,vehicle_store.gd|callers=none|risk=2
#@ai:tags=test,sim,change,lane,mobil,keep.right,cooldown,strategic,cross,boundary,gap,dead.end
# @AI:FN run: godot --headless --path . --script res://tests/test_change_system.gd
# @AI:INVARIANT prints change system: ALL PASS and exits 0, or lists every failure and exits 1
# @AI:WHY a fake graph: RoadGraph logs through the Log autoload, which does not exist under --script

const EDGE_LENGTH := 100.0
const DT := 0.1
const PRIME_DT := 0.05

var _failures := 0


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

	func get_marking_form(_slot: int) -> int:
		return marking_form

	func get_tangent(node_id: int) -> Vector3:
		return tangent_start if node_id == a else tangent_end


class FakeGraph extends RefCounted:
	var edges: Dictionary[int, FakeEdge] = {}
	var adjacency: Dictionary[int, PackedInt32Array] = {}


# @AI:FN engine entry ; runs every case, then quits with the verdict
func _initialize() -> void:
	_test_free_change_right()
	_test_cooldown_blocks()
	_test_solid_boundary()
	_test_rear_blocks()
	_test_strategic_dead_end()
	_test_cooldown_decay()
	print("change system: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; slow leader ahead, right lane empty: the car takes the right lane
func _test_free_change_right() -> void:
	var lanes := _make_lanes()
	var store := _blocked_store()
	_prime(store, lanes)

	ChangeSystem.tick(store, lanes, null, DT)

	_assert(store.lane[0] == LaneGraph.encode(1, 0), "free change: moved to right_lane, got slot %d" % LaneGraph.slot_of_id(store.lane[0]))
	_assert(is_equal_approx(store.change_cool[0], ChangeSystem.COOLDOWN), "free change: cooldown set, got %.3f" % store.change_cool[0])
	_assert(is_equal_approx(store.s[0], 50.0), "free change: s is untouched, got %.3f" % store.s[0])
	_assert(is_equal_approx(store.speed[0], 10.0), "free change: speed is untouched, got %.3f" % store.speed[0])


# @AI:FN <=_initialize ; the cooldown from an earlier change holds the car in its lane
func _test_cooldown_blocks() -> void:
	var lanes := _make_lanes()
	var store := _blocked_store()
	store.lane[0] = LaneGraph.encode(1, 0)
	store.change_cool[0] = ChangeSystem.COOLDOWN
	_prime(store, lanes)

	ChangeSystem.tick(store, lanes, null, DT)

	_assert(store.lane[0] == LaneGraph.encode(1, 0), "cooldown: lane kept while cooling")
	_assert(store.change_cool[0] < ChangeSystem.COOLDOWN, "cooldown: value decayed, got %.3f" % store.change_cool[0])


# @AI:FN <=_initialize ; a solid right boundary kills the only candidate
func _test_solid_boundary() -> void:
	var lanes := _make_lanes()
	lanes.cross_right[LaneGraph.encode(1, 1)] = 0
	var store := _blocked_store()
	_prime(store, lanes)

	ChangeSystem.tick(store, lanes, null, DT)

	_assert(store.lane[0] == LaneGraph.encode(1, 1), "solid line: lane kept")
	_assert(store.change_cool[0] == 0.0, "solid line: no cooldown written")


# @AI:FN <=_initialize ; a tight or fast follower in the target lane vetoes the change
func _test_rear_blocks() -> void:
	var lanes := _make_lanes()
	var tight := _blocked_store()
	var close := tight.alloc()
	tight.lane[close] = LaneGraph.encode(1, 0)
	tight.s[close] = 45.0
	tight.speed[close] = 10.0
	tight.desired_speed[close] = 20.0
	_prime(tight, lanes)

	ChangeSystem.tick(tight, lanes, null, DT)

	_assert(tight.lane[0] == LaneGraph.encode(1, 1), "gap guard: a follower under MIN_GAP blocks the change")

	var fast := _blocked_store()
	var rush := fast.alloc()
	fast.lane[rush] = LaneGraph.encode(1, 0)
	fast.s[rush] = 30.0
	fast.speed[rush] = 20.0
	fast.desired_speed[rush] = 20.0
	_prime(fast, lanes)

	ChangeSystem.tick(fast, lanes, null, DT)

	_assert(fast.lane[0] == LaneGraph.encode(1, 1), "safety guard: a follower forced past B_SAFE blocks the change")


# @AI:FN <=_initialize ; dead end lane, right lane carries onward: change only near the lane end
func _test_strategic_dead_end() -> void:
	var lanes := _make_lanes()
	lanes.next_lane[LaneGraph.encode(1, 1)] = -1
	var near := _solo_store(EDGE_LENGTH - 5.0)
	_prime(near, lanes)

	ChangeSystem.tick(near, lanes, null, DT)

	_assert(near.lane[0] == LaneGraph.encode(1, 0), "strategic: took the lane with a downstream")
	_assert(is_equal_approx(near.change_cool[0], ChangeSystem.COOLDOWN), "strategic: cooldown set")

	var far := _solo_store(10.0)
	_prime(far, lanes)

	ChangeSystem.tick(far, lanes, null, DT)

	_assert(far.lane[0] == LaneGraph.encode(1, 1), "strategic: far from the lane end nothing happens")


# @AI:FN <=_initialize ; dt accumulates until the cooldown reaches zero and never goes below it
func _test_cooldown_decay() -> void:
	var lanes := _make_lanes()
	lanes.cross_right[LaneGraph.encode(1, 1)] = 0
	var store := _solo_store(50.0)
	store.change_cool[0] = ChangeSystem.COOLDOWN
	_prime(store, lanes)

	for _step in 3:
		ChangeSystem.tick(store, lanes, null, 1.0)

	_assert(store.change_cool[0] == 0.0, "cooldown: decayed to zero, got %.3f" % store.change_cool[0])


# @AI:FN <=tests ; two edges, two forward lanes each, downstream wired by hand
# @AI:WHY manual next_lane: a forward lane travels b->a and leaves at the a node, so build leaves it a dead end
func _make_lanes() -> LaneGraph:
	var graph := FakeGraph.new()
	for edge_id in [1, 2]:
		var edge := FakeEdge.new()
		edge.a = edge_id
		edge.b = edge_id + 1
		edge.lane_group = _group()
		graph.edges[edge_id] = edge
		graph.adjacency[edge_id] = PackedInt32Array([edge_id])
	var lanes := LaneGraph.build(graph, Callable(self, "_curve_for"))
	lanes.next_lane[LaneGraph.encode(1, 0)] = LaneGraph.encode(2, 0)
	lanes.next_lane[LaneGraph.encode(1, 1)] = LaneGraph.encode(2, 1)
	return lanes


# @AI:FN <=_make_lanes ; two motor lanes in one travel direction, slot 1 sits left of slot 0
func _group() -> LaneGroup:
	var group := LaneGroup.new()
	var lanes: Array[Lane] = [Lane.new(3.5, Lane.Kind.MOTOR, true), Lane.new(3.5, Lane.Kind.MOTOR, true)]
	group.replace_lanes(lanes)
	return group


# @AI:FN <=_make_lanes ; straight test curve, the real builder is not needed here
func _curve_for(edge_id: int) -> CurveSample:
	var curve := CurveSample.new()
	curve.a = edge_id
	curve.b = edge_id + 1
	curve.total = EDGE_LENGTH
	return curve


# @AI:FN <=_test_free_change_right ; car 0 in slot 1 behind a stopped leader, nothing in slot 0
func _blocked_store() -> VehicleStore:
	var store := VehicleStore.new()
	var id := store.alloc()
	var slow := store.alloc()
	store.lane[id] = LaneGraph.encode(1, 1)
	store.s[id] = 50.0
	store.speed[id] = 10.0
	store.desired_speed[id] = 20.0
	store.lane[slow] = LaneGraph.encode(1, 1)
	store.s[slow] = 60.0
	store.speed[slow] = 0.0
	store.desired_speed[slow] = 0.0
	return store


# @AI:FN <=_test_strategic_dead_end ; one lone car in slot 1
func _solo_store(station: float) -> VehicleStore:
	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = LaneGraph.encode(1, 1)
	store.s[id] = station
	store.speed[id] = 10.0
	store.desired_speed[id] = 20.0
	return store


# @AI:FN <=tests ; build the FollowSystem lane index, then restore the state that tick advanced
# @AI:WHY neighbors() only reads the internal index, so one throwaway tick per arrangement is enough
func _prime(store: VehicleStore, lanes: LaneGraph) -> void:
	var stations := store.s.duplicate()
	var speeds := store.speed.duplicate()
	FollowSystem.tick(store, lanes, PRIME_DT, 0.0)
	store.s = stations
	store.speed = speeds


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, label: String) -> void:
	if condition:
		print("PASS %s" % label)
		return
	_failures += 1
	print("FAIL: %s" % label)
