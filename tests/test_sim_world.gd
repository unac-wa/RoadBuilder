extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_world_test|deps=sim_world.gd,lane_graph.gd,lane_group.gd,vehicle_store.gd|callers=none|risk=1
#@ai:tags=test,sim,world,lane_graph,rebuild,dirty,orphan,stats
# @AI:FN run: godot --headless --path . --script res://tests/test_sim_world.gd
# @AI:INVARIANT prints ALL PASS and exits 0, or lists every failure and exits 1

const DT := 0.1

var _failures := 0
var _graph: FakeGraph = null
var _lengths: Dictionary[int, float] = {}
var _sim: SimWorld = null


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
	var dirty_edges := PackedInt32Array()
	var dirty_all := true

	func incident_edges(node_id: int) -> PackedInt32Array:
		return adjacency.get(node_id, PackedInt32Array())

	func degree(node_id: int) -> int:
		return adjacency.get(node_id, PackedInt32Array()).size()

	func take_sim_dirty() -> Dictionary:
		var result := {"all": dirty_all, "edges": dirty_edges, "nodes": PackedInt32Array()}
		dirty_all = false
		dirty_edges = PackedInt32Array()
		return result


func _initialize() -> void:
	_graph = _make_graph()
	_sim = SimWorld.new()
	_sim.setup(_graph, Callable(self, "_curve_for"))

	_sim.advance(DT)
	_assert(_sim.has_lanes(), "setup: the first advance builds the lane table")
	_assert(is_equal_approx(_sim.lanes.lane_length(LaneGraph.encode(1, 0)), 100.0), "setup: lane length comes from curve_of")

	_test_vehicle_step()
	_test_spawn()
	_test_travel()
	_test_queued_connection(false)
	_test_queued_connection(true)
	_test_lane_change()
	_test_rebuild()
	_test_orphan_retire()
	_test_stats()
	print("sim world: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; two straight edges, same layout as the lane graph test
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
	_lengths[1] = 100.0
	_lengths[2] = 100.0
	return graph


# @AI:FN <=_initialize ; a car on a valid lane keeps moving through the fixed step
func _test_vehicle_step() -> void:
	var id := _sim.vehicles.alloc()
	var lane_id := LaneGraph.encode(1, 0)
	_sim.vehicles.lane[id] = lane_id
	_sim.vehicles.s[id] = 10.0
	_sim.vehicles.speed[id] = 5.0
	_sim.vehicles.desired_speed[id] = 10.0

	_sim.advance(DT)
	_assert(_sim.vehicles.s[id] > 10.0, "step: the car moves forward, got %.2f" % _sim.vehicles.s[id])
	_assert(_sim.vehicles.count() == 1, "step: nobody is released while the lane is valid")


# @AI:FN <=_initialize ; inflow starts only on lanes whose entry node has degree 1
func _test_spawn() -> void:
	var before := _sim.vehicles.count()
	var id := _sim.spawn_one()
	_assert(id >= 0, "spawn: spawn_one returns an id")
	_assert(_sim.vehicles.count() == before + 1, "spawn: the store grows by one")
	var lane := _sim.vehicles.lane[id]
	_assert(lane >= 0, "spawn: the car sits on a lane")
	var node := _sim.lanes.entry_node[lane]
	_assert(node == 1 or node == 3, "spawn: the entry node is a dead end, got %d" % node)


# @AI:FN <=_initialize ; a car rolls onto the next lane, and leaves the sim at the far dead end
func _test_travel() -> void:
	var id := _sim.vehicles.alloc()
	_sim.vehicles.lane[id] = LaneGraph.encode(1, 2)
	_sim.vehicles.s[id] = 99.99
	_sim.vehicles.speed[id] = 10.0
	_sim.vehicles.desired_speed[id] = 10.0
	_sim.step(0.05)
	# @AI:WHY edge only: the entry pick may draw any qualifying lane of the next edge
	_assert(_sim.lanes.edge_id_of[_sim.vehicles.lane[id]] == 2, "travel: the car continues on the next edge")
	_assert(_sim.vehicles.s[id] < 1.0, "travel: the station wraps onto the new lane, got %.3f" % _sim.vehicles.s[id])

	_sim.vehicles.s[id] = 99.99
	_sim.step(0.05)
	_assert(_sim.vehicles.lane[id] < 0, "travel: the car leaves at the dead end")


func _test_queued_connection(junction: bool) -> void:
	var graph := _make_graph()
	var positions := {1: Vector3.ZERO, 2: Vector3(0, 0, 100), 3: Vector3(0, 0, 200)}
	if junction:
		var branch := FakeEdge.new()
		branch.a = 2
		branch.b = 4
		branch.lane_group = LaneGroup.make_default()
		branch.tangent_start = Vector3.RIGHT
		branch.tangent_end = Vector3.LEFT
		graph.edges[3] = branch
		graph.adjacency[2].append(3)
		graph.adjacency[4] = PackedInt32Array([3])
		positions[4] = Vector3(100, 0, 100)
	var sim := SimWorld.new()
	sim.max_vehicles = 0
	sim.setup(graph, func(edge_id: int) -> CurveSample:
		var edge: FakeEdge = graph.edges[edge_id]
		var curve := CurveSample.new()
		curve.a = edge.a
		curve.b = edge.b
		curve.points = PackedVector3Array([positions[edge.a], positions[edge.b]])
		curve.total = 100.0
		curve.cum = PackedFloat32Array([0.0, curve.total])
		curve.trim_a = 6.0 if edge.a == 2 else 0.0
		curve.trim_b = 6.0 if edge.b == 2 else 0.0
		return curve
	)
	sim.set_signals_enabled(false)
	sim.step(DT)
	var lane := LaneGraph.encode(1, 2)
	var next := sim.lanes.next_of(lane)
	var run := sim.lanes.run_of(lane)
	var total := sim.lanes.lane_length(lane)
	_assert(next == LaneGraph.encode(2, 2) and total - run > 10.0, "queue setup: both faces bound a usable connection")
	var vehicles := sim.vehicles
	var lead := vehicles.alloc()
	vehicles.lane[lead] = next
	var follower := vehicles.alloc()
	vehicles.lane[follower] = lane
	vehicles.s[follower] = run - 10.0
	vehicles.desired_speed[follower] = 10.0
	var closest_gap := INF
	for _tick in 240:
		# Hold the downstream queue at the entry until the follower settles.
		vehicles.s[lead] = 1.0
		vehicles.speed[lead] = 0.0
		sim.step(0.05)
		closest_gap = minf(closest_gap, total - vehicles.s[follower] + vehicles.s[lead] - FollowSystem.VEHICLE_LENGTH)
	_assert(vehicles.lane[follower] == lane and closest_gap >= CollisionSystem.MIN_BUMPER_GAP, "queue: the follower keeps clearance from the downstream car")
	if junction:
		_assert(vehicles.s[follower] < run, "junction: the follower stays before the entrance, s=%.2f face=%.2f" % [vehicles.s[follower], run])
	else:
		_assert(vehicles.s[follower] > run and vehicles.speed[follower] < 0.2, "transition: the follower stops inside, s=%.2f face=%.2f speed=%.2f" % [vehicles.s[follower], run, vehicles.speed[follower]])
	vehicles.release(lead)
	for _tick in 120:
		sim.step(0.05)
		if vehicles.lane[follower] >= 0 and sim.lanes.edge_id_of[vehicles.lane[follower]] == 2:
			break
	var final_lane := vehicles.lane[follower]
	_assert(final_lane >= 0 and sim.lanes.edge_id_of[final_lane] == 2, "queue: the follower continues after the exit clears")
	sim.free()


# @AI:FN <=_initialize ; a car facing a dead lane shifts sideways, but only over a dashed boundary
func _test_lane_change() -> void:
	var rows := _sim.vehicles.lane.size()
	for old in rows:
		_sim.vehicles.release(old)
	var from := LaneGraph.encode(1, 1)
	var to := LaneGraph.encode(1, 0)
	_sim.lanes.next_lane[from] = -1
	_sim.lanes.next_lane[to] = LaneGraph.encode(2, 2)

	var id := _sim.vehicles.alloc()
	_sim.vehicles.lane[id] = from
	_sim.vehicles.s[id] = 80.0
	_sim.vehicles.speed[id] = 8.0
	_sim.vehicles.desired_speed[id] = 13.9
	_sim.vehicles.change_cool[id] = 0.0
	_refresh_index(id, from, 80.0)
	ChangeSystem.tick(_sim.vehicles, _sim.lanes, null, 0.05)
	_assert(_sim.vehicles.lane[id] == to, "change: the car moves to the lane with a downstream")

	_sim.vehicles.lane[id] = from
	_sim.vehicles.change_cool[id] = 0.0
	_sim.lanes.cross_right[from] = 0
	_refresh_index(id, from, 80.0)
	ChangeSystem.tick(_sim.vehicles, _sim.lanes, null, 0.05)
	_assert(_sim.vehicles.lane[id] == from, "change: a solid boundary keeps the car in place")

	_sim.lanes.cross_right[from] = 1
	_sim.vehicles.change_cool[id] = 0.0
	_refresh_index(id, from, 20.0)
	ChangeSystem.tick(_sim.vehicles, _sim.lanes, null, 0.05)
	_assert(_sim.vehicles.lane[id] == from, "change: no change far from the junction")


# @AI:FN <=_test_lane_change ; rebuild the follow index, then restore the probe station
func _refresh_index(id: int, lane: int, station: float) -> void:
	FollowSystem.tick(_sim.vehicles, _sim.lanes, 0.05, 0.0)
	_sim.vehicles.lane[id] = lane
	_sim.vehicles.s[id] = station
	_sim.vehicles.speed[id] = 8.0


# @AI:FN <=_initialize ; a marked edge rebuilds the table with the new geometry
func _test_rebuild() -> void:
	_lengths[1] = 80.0
	_graph.dirty_edges.append(1)
	_sim.advance(DT)
	_assert(is_equal_approx(_sim.lanes.lane_length(LaneGraph.encode(1, 0)), 80.0), "rebuild: the dirty edge reaches the table")

	_sim.advance(DT)
	_assert(is_equal_approx(_sim.lanes.lane_length(LaneGraph.encode(1, 0)), 80.0), "rebuild: a quiet frame keeps the table")


# @AI:FN <=_initialize ; removing an edge releases its cars and emits a despawn
func _test_orphan_retire() -> void:
	var rows := _sim.vehicles.lane.size()
	for old in rows:
		_sim.vehicles.release(old)
	var doomed := _sim.vehicles.alloc()
	_sim.vehicles.lane[doomed] = LaneGraph.encode(1, 0)
	_sim.vehicles.s[doomed] = 10.0

	_graph.edges.erase(1)
	_graph.dirty_edges.append(1)
	_sim.advance(DT)

	_assert(_sim.vehicles.count() == 0, "orphan: the car on the removed edge is released, got %d" % _sim.vehicles.count())
	var despawned := false
	for record in _sim.bus.drain():
		if record["kind"] == EntityBus.Kind.VEHICLE_DESPAWN:
			despawned = true
	_assert(despawned, "orphan: a VEHICLE_DESPAWN record reaches the bus")


# @AI:FN <=_initialize ; stats read only live rows
func _test_stats() -> void:
	var rows := _sim.vehicles.lane.size()
	for old in rows:
		_sim.vehicles.release(old)
	var id := _sim.vehicles.alloc()
	_sim.vehicles.lane[id] = LaneGraph.encode(2, 0)
	_sim.vehicles.s[id] = 5.0
	_sim.vehicles.speed[id] = 13.9
	_sim.vehicles.desired_speed[id] = 13.9

	var stats := _sim.stats()
	_assert(int(stats["count"]) == 1, "stats: one live car, got %d" % int(stats["count"]))
	_assert(int(stats["stopped"]) == 0, "stats: a moving car is not stopped")
	_assert(is_equal_approx(float(stats["mean_speed_kmh"]), 13.9 * 3.6), "stats: speed is reported in km/h")


# @AI:FN <=_graph ; curve length per edge, so a rebuild can change it
func _curve_for(edge_id: int) -> CurveSample:
	var edge: FakeEdge = _graph.edges[edge_id]
	if edge == null:
		return null
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.total = float(_lengths.get(edge_id, 100.0))
	return curve


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, message: String) -> void:
	if condition:
		return
	_failures += 1
	printerr("FAIL sim world: %s" % message)
