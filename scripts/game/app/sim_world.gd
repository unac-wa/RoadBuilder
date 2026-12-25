class_name SimWorld
extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_controller|deps=lane_graph.gd,route_planner.gd,vehicle_store.gd,pedestrian_store.gd,entity_bus.gd,signal_controller.gd,signal_plan.gd,follow_system.gd,change_system.gd,crossing_system.gd|callers=main.gd|risk=3
#@ai:tags=sim,world,controller,lane_graph,route,rebuild,dirty,accumulator,stats,orphan,signal,congestion,spawn,collision,separation,junction.gate,entry,queue.balance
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
# @AI:WHY 0.25: the old 0.7 s made the road look deserted, the entry guard already prevents stacking
const SPAWN_INTERVAL := 0.25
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

# @AI:VAR entry pick: cars inside the last metres of a lane count as the queue that lane holds
# @AI:VAR entry pick: slots a car may move off its geometric continuation, one keeps the junction hop sane
# @AI:WHY weight: 1 / (1 + load) makes an empty lane twice as likely as a lane holding one car
const QUEUE_RANGE := 60.0
const ENTRY_STEP := 1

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

# Lightweight, read-only graph sources have no JunctionDesign storage.
var _signal_timing_overrides: Dictionary[int, PackedVector3Array] = {}

# @AI:VAR rebuild budget: a full lane table costs tens of ms, so one frame pays for at most one rebuild
# @AI:WHY eight steps: a catch-up burst would otherwise rebuild eight times in the same frame
var _rebuild_used := false
var _rebuild_pending := false
# @AI:VAR dirty set of the deferred rebuild, so a skipped frame still patches instead of rebuilding all
var _pending_dirty := {}
var _in_advance := false


# @AI:FN scene node of main.tscn ; self-wires to %RoadGraph + the builder curve cache
func _ready() -> void:
	if get_owner() == null:
		return
	var source := get_node_or_null("%RoadGraph") as RoadGraph
	var mesh := get_node_or_null("%RoadMeshBuilder") as RoadMeshBuilder
	if source == null or mesh == null:
		return
	setup(source, Callable(mesh, "get_edge_curve"))


# @AI:FN <=_ready ; store the road source, the first build waits for the first step
func setup(p_graph, p_curves: Callable) -> void:
	var old := curves.get_object() as RoadMeshBuilder if curves.is_valid() else null
	if old != null and old.mesh_rebuilt.is_connected(_sync_lane_faces):
		old.mesh_rebuilt.disconnect(_sync_lane_faces)
	graph = p_graph
	curves = p_curves
	_needs_build = true
	var builder := curves.get_object() as RoadMeshBuilder if curves.is_valid() else null
	if builder != null:
		builder.mesh_rebuilt.connect(_sync_lane_faces)


# 车道表可能早于异步网格发布。端面未变时，也要换掉旧补片上的轨迹。
func _sync_lane_faces() -> void:
	if lanes == null:
		return
	var builder := curves.get_object() as RoadMeshBuilder
	for eid in builder.last_job_edges():
		if not graph.edges.has(eid):
			continue
		var curve := builder.get_edge_curve(eid)
		if curve != null and not lanes.matches_curve(eid, curve):
			graph.mark_sim_edge(eid)
		var ends: Vector2i = lanes.edge_nodes.get(eid, Vector2i(-1, -1))
		for key: int in [ends.x, ends.y]:
			if lanes.ramps.has(key):
				var plan := builder.get_ramp_plan(key)
				if plan != null and plan.get_instance_id() != lanes.ramps[key].plan_id:
					graph.mark_sim_node(key)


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
	crossing.tick(lanes, signals)


# @AI:FN <=main HUD ; current signal switch
func are_signals_enabled() -> bool:
	return _signals_enabled


# @AI:FN <=HUD signal panel ; one (green, yellow, all_red) row per phase, empty when unbound
func signal_phase_timings(node_id: int) -> PackedVector3Array:
	var rows := PackedVector3Array()
	var plan := signals.plan_for(node_id)
	if plan == null:
		return rows
	for phase in plan.phases:
		rows.append(Vector3(
			float(phase.get("green", SignalPlan.DEFAULT_GREEN)),
			float(phase.get("yellow", SignalPlan.DEFAULT_YELLOW)),
			float(phase.get("all_red", SignalPlan.DEFAULT_ALL_RED))))
	return rows


# @AI:FN <=HUD signal panel edit ; writes the plan and the override row, true when applied
# @AI:WHY override copy: the next rebuild rebuilds the plan from constants, the row restores this edit
func set_signal_phase_timing(node_id: int, phase_index: int, green: float, yellow: float, red: float) -> bool:
	var plan := signals.plan_for(node_id)
	if plan == null:
		return false
	if phase_index < 0 or phase_index >= plan.phases.size():
		return false
	var new_green := SignalPlan.clamp_timing(green)
	var new_yellow := SignalPlan.clamp_timing(yellow)
	var new_red := SignalPlan.clamp_timing(red)
	plan = plan.duplicate_plan()
	var phase: Dictionary = plan.phases[phase_index]
	phase["green"] = new_green
	phase["yellow"] = new_yellow
	phase["all_red"] = new_red
	if not plan.validation_error().is_empty():
		return false
	if graph != null and graph.has_method("get_or_create_junction_design"):
		return save_signal_plan(node_id, plan)
	var rows: PackedVector3Array = _signal_timing_overrides.get(node_id, PackedVector3Array())
	if rows.size() < plan.phases.size():
		for i in range(rows.size(), plan.phases.size()):
			var row: Dictionary = plan.phases[i]
			rows.append(Vector3(
				float(row.get("green", SignalPlan.DEFAULT_GREEN)),
				float(row.get("yellow", SignalPlan.DEFAULT_YELLOW)),
				float(row.get("all_red", SignalPlan.DEFAULT_ALL_RED))))
	rows[phase_index] = Vector3(new_green, new_yellow, new_red)
	_signal_timing_overrides[node_id] = rows
	signals.set_plan(plan)
	return true


func save_signal_plan(node: int, plan: SignalPlan) -> bool:
	if plan == null or not signals.has_plan(node) or plan.node_id != node or not _graph_has_node(node):
		return false
	if not plan.validation_error().is_empty() or not graph.has_method("get_or_create_junction_design"):
		return false
	# Timing edits change neither the mesh nor the lane table. Keep active routes
	# and the shared clock intact while publishing the updated barriers.
	var design := graph.get_or_create_junction_design(node) as JunctionDesign
	if design == null:
		return false
	design.signal_plan = plan.duplicate_plan()
	signals.set_plan(plan.duplicate_plan())
	crossing.tick(lanes, signals)
	return true


# Shared by the physical lamps and the selected-lane monitor.
func signal_state_for(node: int, edge_id: int, slot: int) -> int:
	if lanes == null or not signals.has_plan(node):
		return SignalController.STATE_NONE
	var arm := lanes._arm_of(node, edge_id)
	if arm < 0:
		return SignalController.STATE_NONE
	var has_wait := false
	if slot >= 0:
		var lane_id := lanes.lane_at(edge_id, slot)
		if lane_id < 0 or lanes.exit_node[lane_id] != node:
			return SignalController.STATE_NONE
		has_wait = lanes.wait_stop_of(lane_id) >= 0.0
	return signals.lane_state(node, arm, SignalPlan.lane_key(edge_id, slot), has_wait)


# @AI:FN <=HUD signal panel ; per junction lamp snapshot, ordered like _signal_nodes
# @AI:SCHEMA rows[]: index:int ; phase_count:int ; state:int ; remaining:float ; cycle:float ; node:int ; online:bool
func signal_statuses() -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	for node in _signal_nodes:
		var row: Dictionary = signals.status_for(node)
		row["node"] = node
		row["online"] = _signals_enabled and _graph_has_node(node)
		rows.append(row)
	return rows


# @AI:FN <=tests, main ; false until the first successful build
func has_lanes() -> bool:
	return lanes != null and lanes.total_lanes > 0


# @AI:FN <=main._process ; accumulate wall time, then run whole fixed steps
func advance(delta: float) -> void:
	if _speed_scale <= 0.0:
		refresh_paused_network()
		return
	if delta <= 0.0:
		return
	_accumulator += delta * _speed_scale
	var steps := 0
	_in_advance = true
	_rebuild_used = false
	while _accumulator >= SIM_STEP and steps < MAX_STEPS_PER_FRAME:
		_accumulator -= SIM_STEP
		step(SIM_STEP)
		steps += 1
	if steps >= MAX_STEPS_PER_FRAME:
		_accumulator = 0.0
	_in_advance = false


# Pausing the clock must not freeze the editor's lane and signal configuration.
func refresh_paused_network() -> void:
	_rebuild_used = false
	_consume_dirty()


# @AI:FN <=advance, tests ; one fixed step: rebuild if needed, then the systems in order
func step(dt: float) -> void:
	# @AI:WHY a direct step owns its own frame: only advance shares one rebuild budget across its burst
	if not _in_advance:
		_rebuild_used = false
	_consume_dirty()
	signals.tick(dt)
	if lanes == null:
		return
	crossing.tick(lanes, signals)
	if not lanes.ramps.is_empty():
		_select_ramp_exits()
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


# @AI:FN <=_consume_dirty ; patch the lane table for the dirty set, full pass when the set is too big
# @AI:WHY pass the previous table: LaneGraph patches it in place, so the view keeps its lane caches
# 匝道车道方向的局部改动也会改变可到达的入口和出口。
func rebuild(dirty: Dictionary = {}) -> void:
	if graph == null or not curves.is_valid():
		return
	lanes = LaneGraph.build(graph, curves, dirty, lanes)
	_needs_build = false
	var full := lanes.dirty_edges.is_empty()
	crossing.refresh(lanes)
	_rebuild_signals(full)
	crossing.tick(lanes, signals)
	if full or not lanes.ramps.is_empty():
		_rebuild_spawn_lanes()
		_rebuild_sinks()
	else:
		_refresh_spawn_lanes()
		_refresh_sinks()
	# @AI:WHY drop routes on rebuild: an edge may be gone, replanning at the next lane end is cheap
	routes.clear()
	_clear_routes()


# @AI:FN <=step ; consume the sim side of the graph dirty set, never the mesh side
# @AI:WHY deferred: a drag marks dirty every frame, the burst then rebuilds once and keeps the rest for later
# @AI:WHY structural: an add or delete carries stale ids in edges and nodes, so it must always reach rebuild
func _consume_dirty() -> void:
	if _needs_build:
		if not _take_rebuild():
			return
		rebuild()
		return
	if _rebuild_pending:
		if not _take_rebuild():
			return
		_rebuild_pending = false
		var deferred := _pending_dirty
		_pending_dirty = {}
		rebuild(deferred)
		return
	if graph == null or not graph.has_method("take_sim_dirty"):
		return
	var dirty: Dictionary = graph.take_sim_dirty()
	var edges: PackedInt32Array = dirty.get("edges", PackedInt32Array())
	var nodes: PackedInt32Array = dirty.get("nodes", PackedInt32Array())
	if not dirty.get("all", false) and not bool(dirty.get("structural", false)) and edges.is_empty() and nodes.is_empty():
		return
	if not _take_rebuild():
		_pending_dirty = dirty
		_rebuild_pending = true
		return
	rebuild(dirty)


# @AI:FN <=_consume_dirty ; false when this frame already paid for a lane table rebuild
func _take_rebuild() -> bool:
	if _rebuild_used:
		return false
	_rebuild_used = true
	return true


# @AI:FN <=rebuild, set_signals_enabled ; restore custom plans before falling back to defaults
# @AI:WHY incremental: a port key whose arms, ramp or switch did not move keeps its plan, only touched keys pay
# @AI:INVARIANT _signal_nodes holds exactly the keys signals has a plan for, signal_statuses reads it
func _rebuild_signals(full := true) -> void:
	if full or not _signals_enabled or lanes == null:
		for node in _signal_nodes:
			signals.remove_plan(node)
		_signal_nodes = PackedInt32Array()
		_drop_stale_signal_overrides()
		if not _signals_enabled or lanes == null:
			return
		for node in lanes.ports:
			if not _signal_eligible(node):
				continue
			_install_signal_plan(node)
			_signal_nodes.append(node)
		return
	_drop_stale_signal_overrides()
	var affected := {}
	for key in lanes.dirty_keys:
		affected[key] = true
	for edge_id in lanes.dirty_edges:
		var ends: Vector2i = lanes.edge_nodes.get(edge_id, Vector2i(-1, -1))
		if ends.x >= 0:
			affected[ends.x] = true
		if ends.y >= 0:
			affected[ends.y] = true
	var kept := PackedInt32Array()
	for node in _signal_nodes:
		if affected.has(node) or not _signal_eligible(node):
			signals.remove_plan(node)
			continue
		kept.append(node)
	_signal_nodes = kept
	for node: int in affected:
		if not _signal_eligible(node):
			continue
		_install_signal_plan(node)
		if not _signal_nodes.has(node):
			_signal_nodes.append(node)


# @AI:FN <=_rebuild_signals ; a junction key gets a plan only with enough arms, no ramp and lights on
func _signal_eligible(node: int) -> bool:
	if lanes.arm_count(node) < SIGNAL_MIN_ARMS or lanes.ramps.has(node):
		return false
	return _junction_lights_on(node)


# @AI:FN <=_rebuild_signals ; stored custom plan first, default plan from the arm angles second
func _install_signal_plan(node: int) -> void:
	if graph.has_method("get_junction_design"):
		var design := graph.get_junction_design(node) as JunctionDesign
		if design != null and design.signal_plan != null:
			var custom := design.signal_plan.duplicate_plan()
			custom.node_id = node
			signals.set_plan(custom)
			return
	var angles := PackedFloat32Array()
	for angle in lanes.arm_angles(node):
		angles.append(rad_to_deg(angle))
	var plan := SignalPlan.make_default(node, angles)
	for phase in plan.phases:
		phase["green"] = SIGNAL_GREEN
		phase["yellow"] = SIGNAL_YELLOW
		phase["all_red"] = SIGNAL_ALL_RED
	_apply_signal_overrides(node, plan)
	signals.set_plan(plan)


# @AI:FN <=_rebuild_signals ; graph is duck typed, a missing query keeps the auto plan
func _junction_lights_on(node: int) -> bool:
	if graph != null and graph.has_method("get_junction_lights"):
		return bool(graph.get_junction_lights(node))
	return true


# @AI:FN <=_rebuild_signals ; per phase user timing wins over the rebuilt constants
func _apply_signal_overrides(node: int, plan: SignalPlan) -> void:
	var rows: PackedVector3Array = _signal_timing_overrides.get(node, PackedVector3Array())
	if rows.is_empty():
		return
	var count := mini(rows.size(), plan.phases.size())
	for i in count:
		var row := rows[i]
		plan.phases[i]["green"] = row.x
		plan.phases[i]["yellow"] = row.y
		plan.phases[i]["all_red"] = row.z


# @AI:FN <=_rebuild_signals ; a removed junction must not resurrect stale timing after an undo
func _drop_stale_signal_overrides() -> void:
	if _signal_timing_overrides.is_empty() or graph == null:
		return
	var stale := PackedInt32Array()
	for node: int in _signal_timing_overrides:
		if not _graph_has_node(node):
			stale.append(node)
	for node in stale:
		_signal_timing_overrides.erase(node)


# @AI:FN <=_rebuild_signals, signal_statuses ; graph is duck typed, nodes may be absent
func _graph_has_node(node: int) -> bool:
	if graph == null or node < 0:
		return false
	var nodes: Variant = graph.get("nodes")
	if nodes is Dictionary:
		return nodes.has(node)
	return false


# @AI:BLOCK tags=spawn,sink,incremental ; inflow lanes and route sinks, maintained per dirty edge
# @AI:FN <=rebuild ; a lane with no continuation is a destination for the route planner
# @AI:WHY edge sweep: the old lane sweep paid total_lanes, a sparse table is mostly unused ids
func _rebuild_sinks() -> void:
	_sinks = PackedInt32Array()
	if lanes == null:
		return
	for edge_id in _sorted_edge_ids():
		if _edge_is_sink(edge_id):
			_sinks.append(edge_id)


# @AI:FN <=_rebuild_sinks, _rebuild_spawn_lanes ; edge ids with a lane row, ascending like a lane id sweep
func _sorted_edge_ids() -> PackedInt32Array:
	var ids := PackedInt32Array()
	if lanes == null:
		return ids
	for edge_id in lanes.edge_slots:
		ids.append(int(edge_id))
	ids.sort()
	return ids


# @AI:FN <=_rebuild_sinks, _refresh_sinks ; true when this edge owns a drivable lane with no continuation
func _edge_is_sink(edge_id: int) -> bool:
	for slot in lanes.edge_slots.get(edge_id, PackedInt32Array()):
		var lane_id := LaneGraph.encode(edge_id, slot)
		if lanes.is_valid(lane_id) and lanes.next_of(lane_id) < 0:
			return true
	return false


# @AI:FN <=rebuild ; patch the sink list in place, only dirty edges can gain or lose a dead end
# @AI:WHY ascending order: _ensure_route picks from this list by index, so the order must match a full sweep
func _refresh_sinks() -> void:
	if lanes == null:
		_sinks = PackedInt32Array()
		return
	for edge_id in lanes.dirty_edges:
		var at := _sinks.find(edge_id)
		if at >= 0:
			_sinks.remove_at(at)
	for edge_id in lanes.dirty_edges:
		if _edge_is_sink(edge_id):
			_sinks = _insert_sorted(_sinks, edge_id)


# @AI:FN <=rebuild ; a rebuilt table invalidates every cached route id
func _clear_routes() -> void:
	var rows := vehicles.lane.size()
	for id in rows:
		vehicles.route[id] = -1
		vehicles.route_pos[id] = -1
		# 在补片上行驶时保留仍有效的出口，其他路段的重建不应让车突然改道。
		var lane := vehicles.lane[id]
		if vehicles.ramp_next[id] >= 0 and lanes.is_valid(lane) and vehicles.s[id] >= lanes.run_of(lane):
			var ramp := lanes.ramps.get(lanes.exit_node[lane]) as LaneGraph.RampConnection
			if ramp != null and ramp.targets.has(lane) and ramp.targets[lane].has(vehicles.ramp_next[id]):
				continue
		vehicles.ramp_next[id] = -1


# 共用出口的车辆在到达裁剪面前完成选路。跟驰、动画和转入下游使用同一目标。
func _select_ramp_exits() -> void:
	for id in vehicles.lane.size():
		var lane := vehicles.lane[id]
		if not lanes.is_valid(lane) or not lanes.ramps.has(lanes.exit_node[lane]):
			continue
		if vehicles.ramp_next[id] >= 0 or lanes.manual_next_of(lane):
			continue
		var ramp := lanes.ramps[lanes.exit_node[lane]]
		if not ramp.targets.has(lane) or ramp.targets[lane].size() < 2:
			continue
		var goal := ChangeSystem.route_edge_ahead(vehicles, lanes, routes, id, lane)
		if goal < 0:
			goal = lanes.edge_id_of[lanes.next_of(lane)]
		var selected := ramp.to_edge(lane, goal)
		# 同一主路车道可能扇出至两条匝道车道，仅在同向候选中选择。
		for candidate in ramp.targets[lane]:
			if candidate != selected and lanes.edge_id_of[candidate] == goal and _entry_load(candidate) < _entry_load(selected):
				selected = candidate
		vehicles.ramp_next[id] = selected if selected >= 0 else lanes.next_of(lane)


# @AI:FN <=step ; a released edge leaves its cars without a lane, those cars leave the sim
# @AI:WHY column read: is_valid is a method call, this loop runs for every row on every fixed step
func _retire_orphans() -> void:
	var total := lanes.total_lanes
	var length := lanes.length
	var rows := vehicles.lane.size()
	for id in rows:
		var lane := vehicles.lane[id]
		if lane < 0:
			continue
		if lane < total and length[lane] > 0.0:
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
		vehicles.ramp_next[id] = -1


# @AI:FN <=_advance_lanes ; the lane topology owns the exit, the route only covers a lane with no link
# @AI:WHY locked exit: once the car is on the lane its turn is fixed, so no direction change mid junction
func _next_lane(id: int, lane: int) -> int:
	var locked := lanes.next_of(lane)
	if lanes.ramps.has(lanes.exit_node[lane]):
		# 不能在通过鼻端后重新选队列短的车道，否则会横跳或跨越隔离带。
		return vehicles.ramp_next[id] if vehicles.ramp_next[id] >= 0 else locked
	if locked >= 0:
		if lanes.wait_stop_of(lane) >= 0.0:
			vehicles.route[id] = -1
			vehicles.route_pos[id] = -1
			return locked
		# @AI:WHY guide wins over everything: a user drawn pair owns this turn, the planned route must not override it
		if lanes.manual_next_of(lane):
			vehicles.route[id] = -1
			vehicles.route_pos[id] = -1
		return _prefer_clear(id, locked, lane)
	var route := _ensure_route(id, lane)
	if route >= 0:
		var edges := routes.edges(route)
		var pos := vehicles.route_pos[id]
		if pos >= 0 and pos + 1 < edges.size():
			var entry := lanes.entry_lane(lanes.exit_node[lane], edges[pos + 1], lanes.slot_of[lane])
			# @AI:WHY node check: a route edge that does not touch this junction must not teleport the car
			if entry >= 0 and lanes.entry_node[entry] == lanes.exit_node[lane]:
				vehicles.route_pos[id] = pos + 1
				return _prefer_clear(id, entry, lane)
		vehicles.route[id] = -1
		vehicles.route_pos[id] = -1
	return -1


# @AI:BLOCK tags=entry,queue.balance,approach ; spread the traffic of one approach over its equal lanes
# @AI:FN <=_next_lane ; weighted pick among the entry lanes that leave on the same edge
# @AI:INVARIANT candidates stay within ENTRY_STEP slots of entry, so the junction hop never swerves
# @AI:WHY not the plain entry lane: several lanes may carry the planned turn, the nearest one may be the busy one
# @AI:WHY weight not argmin: a car does not always take the shortest queue, so the flow keeps some spread
func _prefer_clear(id: int, entry: int, from_lane: int) -> int:
	var candidates := lanes.entry_lanes(lanes.exit_node[from_lane], lanes.edge_id_of[entry])
	if candidates.size() < 2:
		return entry
	var want := _entry_next_edge(entry)
	var slot: int = lanes.slot_of[entry]
	# @AI:WHY a transition spans the whole road: the lane count changes there, so every lane that keeps
	# @AI:WHY the turn is a valid entry, not only the neighbour of the geometric continuation
	var span := LaneGraph.MAX_SLOTS if _is_transition(lanes.exit_node[from_lane]) else ENTRY_STEP
	var pool := PackedInt32Array()
	var weights := PackedFloat32Array()
	var total := 0.0
	for cand: int in candidates:
		if _entry_next_edge(cand) != want or absi(lanes.slot_of[cand] - slot) > span:
			continue
		var weight := 1.0 / (1.0 + float(_entry_load(cand)))
		pool.append(cand)
		weights.append(weight)
		total += weight
	if pool.size() < 2:
		return entry
	# @AI:WHY hash salt: a replay of the same id and lane must pick the same entry, no RNG state
	# @AI:WHY not argmin: equal loads still draw a random lane, so the fleet keeps a natural spread
	var roll := total * _unit(id, from_lane)
	var last := pool.size() - 1
	for i in pool.size():
		roll -= weights[i]
		if roll <= 0.0:
			return pool[i]
	return pool[last]


# @AI:FN <=_prefer_clear ; true at a lane count transition, that node carries no real junction arms
# @AI:WHY a transition: the lanes continue straight, so a full width entry pick reads as one merge
func _is_transition(key: int) -> bool:
	return lanes.arm_count(key) < ChangeSystem.JUNCTION_ARMS


# @AI:FN <=_prefer_clear ; downstream edge of an entry lane, -1 at a dead end
func _entry_next_edge(entry: int) -> int:
	var nxt: int = lanes.next_of(entry)
	return lanes.edge_id_of[nxt] if nxt >= 0 else -1


# @AI:FN <=_prefer_clear ; cars standing in the last QUEUE_RANGE metres of a lane
# @AI:WHY the tail only: a few fast cars on an empty approach are not a queue
func _entry_load(lane: int) -> int:
	var slice := FollowSystem.lane_slice(vehicles, lane)
	var from := lanes.lane_length(lane) - QUEUE_RANGE
	var count := 0
	for other: int in slice:
		if vehicles.s[other] >= from:
			count += 1
	return count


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
	for edge_id in _sorted_edge_ids():
		for slot in lanes.edge_slots.get(edge_id, PackedInt32Array()):
			var lane_id := LaneGraph.encode(edge_id, slot)
			if not lanes.is_valid(lane_id):
				continue
			var node := lanes.entry_node[lane_id]
			if node < 0 or _degree(node) != 1:
				continue
			_spawn_lanes.append(lane_id)
			# @AI:WHY split the pool: a car spawned on a lane with no onward link would vanish immediately
			if lanes.next_of(lane_id) >= 0:
				_spawn_through.append(lane_id)


# @AI:FN <=rebuild ; patch the inflow lists in place, only lanes of dirty edges can gain or lose a source
# @AI:WHY ascending order: spawn_one picks from the pool by hash index, so the order must match a full sweep
func _refresh_spawn_lanes() -> void:
	if lanes == null:
		_spawn_lanes = PackedInt32Array()
		_spawn_through = PackedInt32Array()
		return
	var dirty := {}
	for edge_id in lanes.dirty_edges:
		dirty[edge_id] = true
	_spawn_lanes = _drop_edges(_spawn_lanes, dirty)
	_spawn_through = _drop_edges(_spawn_through, dirty)
	for edge_id in lanes.dirty_edges:
		for slot in lanes.edge_slots.get(edge_id, PackedInt32Array()):
			var lane_id := LaneGraph.encode(edge_id, slot)
			if not lanes.is_valid(lane_id):
				continue
			var node := lanes.entry_node[lane_id]
			if node < 0 or _degree(node) != 1:
				continue
			_spawn_lanes = _insert_sorted(_spawn_lanes, lane_id)
			if lanes.next_of(lane_id) >= 0:
				_spawn_through = _insert_sorted(_spawn_through, lane_id)


# @AI:FN <=_refresh_spawn_lanes ; lanes whose edge is not dirty keep their slot in the inflow list
static func _drop_edges(list: PackedInt32Array, dirty: Dictionary) -> PackedInt32Array:
	var kept := PackedInt32Array()
	for lane_id in list:
		if dirty.has(LaneGraph.edge_of(lane_id)):
			continue
		kept.append(lane_id)
	return kept


# @AI:FN <=_refresh_sinks, _refresh_spawn_lanes ; keep a lane or edge id list ascending, like a full sweep
static func _insert_sorted(list: PackedInt32Array, value: int) -> PackedInt32Array:
	var lo := 0
	var hi := list.size()
	while lo < hi:
		var mid := (lo + hi) >> 1
		if list[mid] < value:
			lo = mid + 1
		else:
			hi = mid
	if lo < list.size() and list[lo] == value:
		return list
	list.insert(lo, value)
	return list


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
