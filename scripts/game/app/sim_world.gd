class_name SimWorld
extends Node

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_controller|deps=lane_graph.gd,vehicle_store.gd,pedestrian_store.gd,entity_bus.gd,signal_controller.gd,follow_system.gd|callers=main.gd|risk=3
#@ai:tags=sim,world,controller,lane_graph,rebuild,dirty,curve,accumulator,stats,orphan
# @AI:IMPL owns the sim state and the rebuild loop: dirty graph -> lane table -> fixed-step systems
# @AI:INVARIANT the lane table is rebuilt only between two steps, never inside one
# @AI:INVARIANT a car whose lane vanished is released, never silently moved to another lane
# @AI:CONSTRAINT no rendering, no input: the view and the HUD only read this object

# @AI:VAR fixed step: the trajectory must not change with the frame rate
const SIM_STEP := 0.05
# @AI:VAR catch-up guard: a long stall drops time instead of replaying a burst
const MAX_STEPS_PER_FRAME := 8

# @AI:VAR lane end tolerance for spawn and clamp decisions
const LANE_EPS := 0.05

# @AI:VAR traffic inflow: one car every SPAWN_INTERVAL seconds from a dead end, up to the cap
const SPAWN_INTERVAL := 0.7
const DEFAULT_MAX_VEHICLES := 300
const SPAWN_S_MAX := 6.0

# @AI:VAR lane change: attempted near the junction only, onto a crossable neighbour with an onward link
const CHANGE_LOOKAHEAD := 45.0
const CHANGE_SAFE_GAP := 10.0
const CHANGE_INTERVAL := 0.8

# @AI:VAR duck typed road source: edges, incident_edges(node), take_sim_dirty()
# @AI:WHY no RoadGraph type: it logs through the Log autoload, which is absent under --script
var graph = null

# @AI:VAR curve provider, normally Callable(RoadMeshBuilder, "get_edge_curve")
var curves: Callable = Callable()

# @AI:VAR sim data
var lanes: LaneGraph = null
var vehicles := VehicleStore.new()
var pedestrians := PedestrianStore.new()
var bus := EntityBus.new()
var signals := SignalController.new()

# @AI:VAR wall clock accumulator and time scale
var _accumulator := 0.0
var _speed_scale := 1.0

# @AI:VAR true before the first build: the lane table does not exist yet
var _needs_build := true

# @AI:VAR inflow state: lanes whose entry node has degree 1, plus the spawn clock
var max_vehicles := DEFAULT_MAX_VEHICLES
var _spawn_lanes := PackedInt32Array()
var _spawn_timer := 0.0
var _spawn_seq := 0
var _spawn_through := PackedInt32Array()
var _change_timer := 0.0


# @AI:FN <=main._ready ; store the road source, the first build waits for the first step
func setup(p_graph, p_curves: Callable) -> void:
	graph = p_graph
	curves = p_curves
	_needs_build = true


# @AI:FN <=main HUD ; 0 freezes the clock, values above 1 only change the accumulator
func set_speed_scale(value: float) -> void:
	_speed_scale = maxf(value, 0.0)


# @AI:FN <=main HUD ; 1.0 is real time
func speed_scale() -> float:
	return _speed_scale


# @AI:FN <=tests, main ; false until the first successful build
func has_lanes() -> bool:
	return lanes != null and lanes.total_lanes > 0


# @AI:FN <=main._process ; accumulate wall time, then run whole fixed steps
func advance(delta: float) -> void:
	if delta <= 0.0 or _speed_scale <= 0.0:
		return
	_accumulator += delta * _speed_scale
	var steps := 0
	while _accumulator >= SIM_STEP and steps < MAX_STEPS_PER_FRAME:
		_accumulator -= SIM_STEP
		step(SIM_STEP)
		steps += 1
	if steps >= MAX_STEPS_PER_FRAME:
		_accumulator = 0.0


# @AI:FN <=advance, tests ; one fixed step: rebuild if needed, then signal, then car following
func step(dt: float) -> void:
	_consume_dirty()
	signals.tick(dt)
	if lanes == null:
		return
	FollowSystem.tick(vehicles, lanes, dt)
	_retire_orphans()
	_change_timer += dt
	if _change_timer >= CHANGE_INTERVAL:
		_change_timer = 0.0
		_try_lane_changes()
	_advance_lanes()
	_spawn_tick(dt)


# @AI:FN <=_consume_dirty ; full rebuild, incremental per edge is a later optimisation
# @AI:WHY full rebuild: the lane table is stateless and a 2000 edge graph is a few milliseconds
func rebuild() -> void:
	if graph == null or not curves.is_valid():
		return
	lanes = LaneGraph.build(graph, curves)
	_needs_build = false
	_rebuild_spawn_lanes()


# @AI:FN <=step ; consume the sim side of the graph dirty set, never the mesh side
func _consume_dirty() -> void:
	if _needs_build:
		rebuild()
		return
	if graph == null or not graph.has_method("take_sim_dirty"):
		return
	var dirty: Dictionary = graph.take_sim_dirty()
	var edges: PackedInt32Array = dirty.get("edges", PackedInt32Array())
	if dirty.get("all", false) or not edges.is_empty():
		rebuild()


# @AI:FN <=step ; a released edge leaves its cars without a lane, those cars leave the sim
func _retire_orphans() -> void:
	var rows := vehicles.lane.size()
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0 or lanes.is_valid(lane):
			continue
		vehicles.release(id)
		bus.push(EntityBus.Kind.VEHICLE_DESPAWN, {"id": id})


# @AI:BLOCK tags=spawn,despawn,dead.end,continuation ; inflow at degree 1 nodes, outflow at the far dead end
# @AI:BLOCK tags=lane.change,occupancy,gap ; a car without an onward link shifts to a crossable neighbour
# @AI:FN <=step ; runs every CHANGE_INTERVAL, only near the lane end
func _try_lane_changes() -> void:
	if lanes == null:
		return
	var occupancy := _lane_occupancy()
	var rows := vehicles.lane.size()
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0 or lanes.next_of(lane) >= 0:
			continue
		var total := lanes.lane_length(lane)
		if vehicles.s[id] < total - CHANGE_LOOKAHEAD:
			continue
		var target := lanes.change_target(lane)
		if target < 0 or not _gap_free(occupancy, target, vehicles.s[id]):
			continue
		vehicles.lane[id] = target


# @AI:FN <=_try_lane_changes ; lane -> car stations, rebuilt once per change tick
func _lane_occupancy() -> Dictionary:
	var result := {}
	var rows := vehicles.lane.size()
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0:
			continue
		var arr: PackedFloat32Array = result.get(lane, PackedFloat32Array())
		arr.append(vehicles.s[id])
		result[lane] = arr
	return result


# @AI:FN <=_try_lane_changes ; refuse a target that already holds a car around the same station
func _gap_free(occupancy: Dictionary, lane: int, s: float) -> bool:
	var arr: PackedFloat32Array = occupancy.get(lane, PackedFloat32Array())
	for other in arr:
		if absf(other - s) < CHANGE_SAFE_GAP:
			return false
	return true


# @AI:FN <=step ; a car past the lane end continues to the next lane, or leaves at a dead end
func _advance_lanes() -> void:
	var rows := vehicles.lane.size()
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0:
			continue
		var total := lanes.lane_length(lane)
		if vehicles.s[id] < total - LANE_EPS:
			continue
		var next := lanes.next_of(lane)
		if next < 0:
			vehicles.release(id)
			bus.push(EntityBus.Kind.VEHICLE_DESPAWN, {"id": id})
			continue
		vehicles.s[id] = maxf(vehicles.s[id] - total, 0.0)
		vehicles.lane[id] = next


# @AI:FN <=step ; paced inflow, capped so a long session cannot flood the store
func _spawn_tick(dt: float) -> void:
	if _spawn_lanes.is_empty() or vehicles.count() >= max_vehicles:
		return
	_spawn_timer += dt
	while _spawn_timer >= SPAWN_INTERVAL and vehicles.count() < max_vehicles:
		_spawn_timer -= SPAWN_INTERVAL
		spawn_one()


# @AI:FN <=_spawn_tick, HUD manual spawn ; one car at the start of a dead end lane, id or -1
func spawn_one() -> int:
	if _spawn_lanes.is_empty():
		return -1
	_spawn_seq += 1
	var seed := _spawn_seq * 7919 + 13
	var pool: PackedInt32Array = _spawn_through if not _spawn_through.is_empty() else _spawn_lanes
	var pick := mini(int(_unit(seed, 0) * float(pool.size())), pool.size() - 1)
	var lane_id := pool[pick]
	var id := vehicles.alloc()
	if id < 0:
		return -1
	vehicles.lane[id] = lane_id
	vehicles.s[id] = _unit(seed, 1) * SPAWN_S_MAX
	vehicles.speed[id] = lanes.speed_limit[lane_id] * 0.8
	vehicles.desired_speed[id] = lanes.speed_limit[lane_id]
	FollowSystem.sample_driver(vehicles, id, seed)
	bus.push(EntityBus.Kind.VEHICLE_SPAWN, {"id": id, "lane": lane_id})
	return id


# @AI:FN <=rebuild ; entry lanes of degree 1 nodes are the only sources of traffic
func _rebuild_spawn_lanes() -> void:
	_spawn_lanes = PackedInt32Array()
	_spawn_through = PackedInt32Array()
	if lanes == null:
		return
	for lane_id in lanes.total_lanes:
		if not lanes.is_valid(lane_id):
			continue
		var node := lanes.entry_node[lane_id]
		if node < 0 or _degree(node) != 1:
			continue
		_spawn_lanes.append(lane_id)
		# @AI:WHY split the pool: a car spawned on a lane with no onward link would vanish immediately
		if lanes.next_of(lane_id) >= 0:
			_spawn_through.append(lane_id)


# @AI:FN <=_rebuild_spawn_lanes ; road degree, 0 when the source cannot answer
func _degree(node: int) -> int:
	if graph != null and graph.has_method("degree"):
		return int(graph.degree(node))
	return 0


# @AI:FN <=spawn_one ; uniform [0,1) from an integer hash, no global RNG so replays match
static func _unit(a: int, b: int) -> float:
	var h := (a * 374761393 + b * 668265263 + 1442695041) & 0xFFFFFFFF
	h = (h ^ (h >> 13)) & 0xFFFFFFFF
	h = (h * 1274126177) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return float((h >> 8) & 0xFFFF) / 65536.0


# @AI:FN <=main HUD, tests ; cheap read-only snapshot, safe to poll every 0.5 s
func stats() -> Dictionary:
	var count := vehicles.count()
	var speed_sum := 0.0
	var stopped := 0
	var rows := vehicles.lane.size()
	for id in rows:
		if vehicles.lane[id] < 0:
			continue
		var speed := vehicles.speed[id]
		speed_sum += speed
		if speed < 0.1:
			stopped += 1
	var mean := speed_sum / float(count) if count > 0 else 0.0
	return {
		"count": count,
		"mean_speed_kmh": mean * 3.6,
		"stopped": stopped,
		"mean_delay": 1.0 - mean / LaneGraph.DEFAULT_SPEED if count > 0 else 0.0,
	}
