class_name SimWorld
extends Node

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_controller|deps=lane_graph.gd,route_planner.gd,vehicle_store.gd,pedestrian_store.gd,entity_bus.gd,signal_controller.gd,signal_plan.gd,follow_system.gd,change_system.gd,crossing_system.gd|callers=main.gd|risk=3
#@ai:tags=sim,world,controller,lane_graph,route,rebuild,dirty,accumulator,stats,orphan,signal,congestion,spawn,collision,separation,junction.gate
# @AI:IMPL owns the sim state and the rebuild loop: dirty graph -> lane table -> fixed-step systems
# @AI:INVARIANT the lane table is rebuilt only between two steps, never inside one
# @AI:INVARIANT a car whose lane vanished is released, never silently moved to another lane
# @AI:INVARIANT step order: dirty, signals, barriers, IDM, orphans, lane change, lane advance, spawn
# @AI:CONSTRAINT no rendering, no input: the view and the HUD only read this object

# @AI:VAR fixed step: the trajectory must not change with the frame rate
const SIM_STEP := 0.05

# @AI:VAR catch-up guard: a long stall drops time instead of replaying a burst
const MAX_STEPS_PER_FRAME := 8

# @AI:VAR lane end tolerance for spawn and clamp decisions
const LANE_EPS := 0.05

# @AI:VAR traffic inflow: one car every SPAWN_INTERVAL seconds from a dead end, up to the cap
# @AI:VAR spawn clearance: a lane entry must be this free before a new car may appear on it
const SPAWN_INTERVAL := 0.7
const DEFAULT_MAX_VEHICLES := 300
const SPAWN_S_MAX := 6.0
const SPAWN_CLEAR := 12.0
const SPAWN_TRIES := 8

# @AI:VAR free flow: the fleet aims this factor above the painted limit, so top speed rises without repainting roads
const TOP_SPEED_SCALE := 1.5

# @AI:VAR lane change cadence: ChangeSystem owns the policy, this only paces the sweep
const CHANGE_INTERVAL := 0.6

# @AI:VAR congestion sampling: one sample per second, capacity assumes this bumper spacing
const CONGESTION_INTERVAL := 1.0
const VEHICLE_SPACING := 7.5

# @AI:VAR default junction signal: two geometric phases, short enough for a city block
const SIGNAL_GREEN := 7.0
const SIGNAL_YELLOW := 2.0
const SIGNAL_ALL_RED := 0.5

# @AI:VAR a node needs at least this many arms to receive a default plan
const SIGNAL_MIN_ARMS := 3

# @AI:VAR duck typed road source: edges, degree(node), take_sim_dirty()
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
var routes := RoutePlanner.new()
var crossing := CrossingSystem.new()

# @AI:VAR wall clock accumulator and time scale
var _accumulator := 0.0
var _speed_scale := 1.0

# @AI:VAR true before the first build: the lane table does not exist yet
var _needs_build := true

# @AI:VAR inflow state: lanes whose entry node has degree 1, plus the spawn clock
var max_vehicles := DEFAULT_MAX_VEHICLES
var _spawn_lanes := PackedInt32Array()
var _spawn_through := PackedInt32Array()
var _sinks := PackedInt32Array()
var _spawn_timer := 0.0
var _spawn_seq := 0
var _change_timer := 0.0
var _congestion_timer := 0.0

# @AI:VAR signal switch: false releases every lane and removes the auto plans
var _signals_enabled := true
var _signal_nodes := PackedInt32Array()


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


# @AI:FN <=main HUD ; false removes every plan and releases the stop lines
func set_signals_enabled(value: bool) -> void:
	_signals_enabled = value
	crossing.enabled = value
	_rebuild_signals()


# @AI:FN <=main HUD ; current signal switch
func signals_enabled() -> bool:
	return _signals_enabled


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


# @AI:FN <=advance, tests ; one fixed step: rebuild if needed, then the systems in order
func step(dt: float) -> void:
	_consume_dirty()
	signals.tick(dt)
	if lanes == null:
		return
	crossing.tick(lanes, signals)
	FollowSystem.tick(vehicles, lanes, dt, FollowSystem.NOISE_STD, crossing)
	# @AI:WHY after IDM: overlap is corrected on the integrated result, never fed back into the model
	CollisionSystem.tick(vehicles, lanes)
	_retire_orphans()
	_change_timer += dt
	if _change_timer >= CHANGE_INTERVAL:
		_change_timer = 0.0
		ChangeSystem.tick(vehicles, lanes, routes, CHANGE_INTERVAL)
	_advance_lanes()
	_spawn_tick(dt)
	_congestion_timer += dt
	if _congestion_timer >= CONGESTION_INTERVAL:
		_congestion_timer = 0.0
		_sample_congestion()
	routes.decay(dt)


# @AI:FN <=_consume_dirty ; full rebuild, incremental per edge is a later optimisation
# @AI:WHY full rebuild: the lane table is stateless and a 2000 edge graph is a few milliseconds
func rebuild() -> void:
	if graph == null or not curves.is_valid():
		return
	lanes = LaneGraph.build(graph, curves)
	_needs_build = false
	crossing.setup(lanes)
	_rebuild_signals()
	_rebuild_spawn_lanes()
	_rebuild_sinks()
	# @AI:WHY drop routes on rebuild: an edge may be gone, replanning at the next lane end is cheap
	routes.clear()
	_clear_routes()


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


# @AI:FN <=rebuild ; one default plan per junction, timing normalised to the city constants
func _rebuild_signals() -> void:
	for node in _signal_nodes:
		signals.remove_plan(node)
	_signal_nodes = PackedInt32Array()
	if not _signals_enabled or lanes == null:
		return
	for node in lanes.ports:
		if lanes.arm_count(node) < SIGNAL_MIN_ARMS:
			continue
		var angles := PackedFloat32Array()
		for angle in lanes.arm_angles(node):
			angles.append(rad_to_deg(angle))
		var plan := SignalPlan.make_default(node, angles)
		for phase in plan.phases:
			phase["green"] = SIGNAL_GREEN
			phase["yellow"] = SIGNAL_YELLOW
			phase["all_red"] = SIGNAL_ALL_RED
		signals.set_plan(plan)
		_signal_nodes.append(node)


# @AI:FN <=rebuild ; a lane with no continuation is a destination for the route planner
func _rebuild_sinks() -> void:
	_sinks = PackedInt32Array()
	if lanes == null:
		return
	var seen := {}
	for lane_id in lanes.total_lanes:
		if not lanes.is_valid(lane_id) or lanes.next_of(lane_id) >= 0:
			continue
		var edge_id: int = lanes.edge_id_of[lane_id]
		if seen.has(edge_id):
			continue
		seen[edge_id] = true
		_sinks.append(edge_id)


# @AI:FN <=rebuild ; a rebuilt table invalidates every cached route id
func _clear_routes() -> void:
	var rows := vehicles.lane.size()
	for id in rows:
		vehicles.route[id] = -1
		vehicles.route_pos[id] = -1


# @AI:FN <=step ; a released edge leaves its cars without a lane, those cars leave the sim
func _retire_orphans() -> void:
	var rows := vehicles.lane.size()
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0 or lanes.is_valid(lane):
			continue
		vehicles.release(id)
		bus.push(EntityBus.Kind.VEHICLE_DESPAWN, {"id": id})


# @AI:BLOCK tags=route,continuation,dead.end ; route aware lane end handling
# @AI:FN <=step ; a car past the lane end continues on the route, or leaves at a dead end
func _advance_lanes() -> void:
	var rows := vehicles.lane.size()
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0:
			continue
		var total := lanes.lane_length(lane)
		if vehicles.s[id] < total - LANE_EPS:
			continue
		var next := _next_lane(id, lane)
		if next < 0:
			vehicles.release(id)
			bus.push(EntityBus.Kind.VEHICLE_DESPAWN, {"id": id})
			continue
		# @AI:WHY hold instead of dumping: a transfer onto an occupied entry stacks two cars on one point
		var front := FollowSystem.front_on(vehicles, next)
		if front >= 0 and vehicles.s[front] < FollowSystem.VEHICLE_LENGTH + CollisionSystem.MIN_BUMPER_GAP:
			vehicles.s[id] = maxf(total - LANE_EPS, 0.0)
			vehicles.speed[id] = 0.0
			continue
		vehicles.s[id] = maxf(vehicles.s[id] - total, 0.0)
		vehicles.lane[id] = next


# @AI:FN <=_advance_lanes ; the lane topology owns the exit, the route only covers a lane with no link
# @AI:WHY locked exit: once the car is on the lane its turn is fixed, so no direction change mid junction
func _next_lane(id: int, lane: int) -> int:
	var locked := lanes.next_of(lane)
	if locked >= 0:
		# @AI:WHY guide wins over everything: a user drawn pair owns this turn, the planned route must not override it
		if lanes.manual_next_of(lane):
			vehicles.route[id] = -1
			vehicles.route_pos[id] = -1
		return locked
	var route := _ensure_route(id, lane)
	if route >= 0:
		var edges := routes.edges(route)
		var pos := vehicles.route_pos[id]
		if pos >= 0 and pos + 1 < edges.size():
			var entry := lanes.entry_lane(lanes.exit_node[lane], edges[pos + 1], lanes.slot_of[lane])
			# @AI:WHY node check: a route edge that does not touch this junction must not teleport the car
			if entry >= 0 and lanes.entry_node[entry] == lanes.exit_node[lane]:
				vehicles.route_pos[id] = pos + 1
				return entry
		vehicles.route[id] = -1
		vehicles.route_pos[id] = -1
	return -1


# @AI:FN <=_next_lane, spawn_one ; plan a route once, reuse the cached id afterwards
# @AI:WHY lazy replan: a route only matters at a junction, so the search is paid when it is needed
func _ensure_route(id: int, lane: int) -> int:
	var route := vehicles.route[id]
	if route >= 0 and routes.is_valid(route):
		return route
	if _sinks.is_empty():
		return -1
	var from_edge: int = lanes.edge_id_of[lane]
	var seed := id * 2654435761 + _spawn_seq
	var pick := mini(int(_unit(seed, 5) * float(_sinks.size())), _sinks.size() - 1)
	if _sinks[pick] == from_edge:
		pick = (pick + 1) % _sinks.size()
	if _sinks[pick] == from_edge:
		return -1
	var planned := routes.plan(lanes, lane, _sinks[pick])
	if planned < 0:
		return -1
	vehicles.route[id] = planned
	vehicles.route_pos[id] = 0
	return planned


# @AI:BLOCK tags=spawn,despawn,dead.end ; inflow at degree 1 nodes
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
	var lane_id := -1
	for attempt in SPAWN_TRIES:
		var candidate := pool[(pick + attempt) % pool.size()]
		if _entry_clear(candidate):
			lane_id = candidate
			break
	if lane_id < 0:
		return -1
	var id := vehicles.alloc()
	if id < 0:
		return -1
	vehicles.lane[id] = lane_id
	vehicles.s[id] = _unit(seed, 1) * SPAWN_S_MAX
	vehicles.speed[id] = lanes.speed_limit[lane_id] * 0.8
	# @AI:WHY scaled limit: the desired speed is the free flow target, the painted limit stays the road data
	vehicles.desired_speed[id] = lanes.speed_limit[lane_id] * TOP_SPEED_SCALE
	FollowSystem.sample_driver(vehicles, id, seed)
	_ensure_route(id, lane_id)
	bus.push(EntityBus.Kind.VEHICLE_SPAWN, {"id": id, "lane": lane_id})
	return id


# @AI:FN <=spawn_one ; true when no car sits inside the entry zone of that lane
# @AI:WHY check the front car: the lane index is ascending, so the smallest s is the entry blocker
func _entry_clear(lane_id: int) -> bool:
	var front := FollowSystem.front_on(vehicles, lane_id)
	if front < 0:
		return true
	return vehicles.s[front] >= SPAWN_CLEAR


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


# @AI:BLOCK tags=congestion,ema,sample ; one density sample per edge, folded into the planner
# @AI:FN <=step ; cars per edge over the road capacity, sampled once per second
func _sample_congestion() -> void:
	var counts := {}
	var rows := vehicles.lane.size()
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0:
			continue
		var edge_id: int = lanes.edge_id_of[lane]
		counts[edge_id] = int(counts.get(edge_id, 0)) + 1
	for edge_id in counts:
		var capacity := maxf(1.0, lanes.edge_length(edge_id) / VEHICLE_SPACING)
		routes.observe(edge_id, float(counts[edge_id]) / capacity)


# @AI:FN <=spawn_one, _ensure_route ; uniform [0,1) from an integer hash, no global RNG so replays match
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
	var delay_sum := 0.0
	var stopped := 0
	var rows := vehicles.lane.size()
	for id in rows:
		if vehicles.lane[id] < 0:
			continue
		var speed := vehicles.speed[id]
		var desired := maxf(vehicles.desired_speed[id], 1.0)
		speed_sum += speed
		delay_sum += maxf(0.0, 1.0 - speed / desired)
		if speed < 0.1:
			stopped += 1
	var mean := speed_sum / float(count) if count > 0 else 0.0
	return {
		"count": count,
		"mean_speed_kmh": mean * 3.6,
		"stopped": stopped,
		"mean_delay": delay_sum / float(count) if count > 0 else 0.0,
		"signals": _signal_nodes.size(),
	}
