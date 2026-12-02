class_name ChangeSystem
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.change_system|deps=vehicle_store.gd,lane_graph.gd,follow_system.gd,route_planner.gd|callers=sim_world.gd|risk=3
#@ai:tags=sim,change,lane,mobil,keep.right,strategic,route,gap,cooldown,bias,politeness,lookahead
# @AI:IMPL simplified MOBIL: one lane change per car per tick, right lane tried first
# @AI:IMPL a change is a pure relabel: the car keeps s, speed and route, only lane and cooldown are written
# @AI:INVARIANT only the lane and change_cool columns are written; s, speed, route, route_pos are inputs
# @AI:INVARIANT a car changes at most once per tick and only while its cooldown is zero
# @AI:INVARIANT every acceleration comes from FollowSystem, so change and follow share one IDM
# @AI:WHY right lane first plus BIAS_RIGHT: keep-right traffic needs no extra rule pass
# @AI:CONSTRAINT no mesh, no Node, no file access, no Log dependency (must run under --script)

# @AI:VAR MOBIL safety: the new follower may not brake harder than this, m/s^2
const B_SAFE := 4.0

# @AI:VAR MOBIL welfare: weight of the follower loss, 0.25 stays polite without freezing traffic
const POLITENESS := 0.25

# @AI:VAR gain gate: a free change needs a real gain, a strategic one accepts a small loss
const THRESHOLD := 0.2
const STRATEGIC_THRESHOLD := -0.8

# @AI:VAR keep right: a change onto right_lane gets this fixed bonus, m/s^2
const BIAS_RIGHT := 0.2

# @AI:VAR cooldown written on a successful change, seconds
const COOLDOWN := 2.5

# @AI:VAR strategic window: start trying this many seconds of travel before the lane end
const LOOKAHEAD_TIME := 4.0
const MIN_LOOKAHEAD := 30.0

# @AI:VAR gap floors: below MIN_GAP a pair is unusable, FAR_GAP stands for an empty side
const MIN_GAP := 1.0
const FAR_GAP := 1000.0

# @AI:VAR strategic sentinel: the lane has no downstream at all, any onward lane is an improvement
const ANY_DOWNSTREAM := -2



# @AI:FN <=sim_world per-frame ; decay the cooldown, then one strategic or free change per car
# @AI:FN routes may be null: only free changes and dead end escapes stay available
static func tick(store: VehicleStore, lanes: LaneGraph, routes: RoutePlanner, dt: float) -> void:
	if store == null or lanes == null or dt <= 0.0:
		return

	var rows := store.lane.size()
	if rows == 0:
		return

	# @AI:BLOCK tags=cooldown ; the cooldown is shared with the caller, so it decays even for a blocked car
	for id in rows:
		store.change_cool[id] = maxf(0.0, store.change_cool[id] - dt)

	# @AI:BLOCK tags=decision,gap ; one candidate list per car, rebuilt only when the car is eligible
	for id in rows:
		var lane := store.lane[id]
		if lane < 0 or not lanes.is_valid(lane):
			continue
		if store.change_cool[id] > 0.0:
			continue
		var s := store.s[id]
		# @AI:WHY inside the junction gap: the car is on the turn arc, a lateral move would snap it
		if s > lanes.run_of(lane):
			continue
		var pair := FollowSystem.neighbors(store, lane, s, id)
		var a_now := FollowSystem.accel_for(store, id, pair.x)
		var strategic := _strategic_edge(store, lanes, routes, id, lane)
		var goal := -1
		var threshold := THRESHOLD
		if strategic != -1:
			var reach := maxf(MIN_LOOKAHEAD, store.speed[id] * LOOKAHEAD_TIME)
			# @AI:WHY gate by distance: a strategic change far from the lane end would only churn lanes
			if lanes.lane_length(lane) - s < reach:
				goal = strategic
				threshold = STRATEGIC_THRESHOLD
		# @AI:WHY a free change needs a leader: with a free road there is no gain to collect
		if goal == -1 and pair.x < 0:
			continue
		if _try_candidates(store, lanes, id, lane, s, a_now, goal, threshold):
			store.change_cool[id] = COOLDOWN


# @AI:FN <=tick ; right candidate first, first accepted target wins and ends the car
static func _try_candidates(store: VehicleStore, lanes: LaneGraph, id: int, lane: int, s: float, a_now: float, goal: int, threshold: float) -> bool:
	var candidates := PackedInt32Array()
	if lanes.cross_right[lane] == 1 and lanes.is_valid(lanes.right_lane[lane]):
		candidates.append(lanes.right_lane[lane])
	if lanes.cross_left[lane] == 1 and lanes.is_valid(lanes.left_lane[lane]):
		candidates.append(lanes.left_lane[lane])

	for target in candidates:
		if not _can_continue(lanes, lane, target, goal):
			continue
		var tpair := FollowSystem.neighbors(store, target, s, id)
		var gap_front := FAR_GAP
		var front_speed := 0.0
		if tpair.x >= 0:
			gap_front = store.s[tpair.x] - s - FollowSystem.VEHICLE_LENGTH
			if gap_front < MIN_GAP:
				continue
			front_speed = store.speed[tpair.x]
		var gap_rear := FAR_GAP
		var a_rear_new := 0.0
		if tpair.y >= 0:
			gap_rear = s - store.s[tpair.y] - FollowSystem.VEHICLE_LENGTH
			if gap_rear < MIN_GAP:
				continue
			# @AI:WHY B_SAFE on the follower: the newcomer must not force an emergency brake behind us
			a_rear_new = FollowSystem.accel_gap(store, tpair.y, gap_rear, store.speed[id])
			if a_rear_new <= -B_SAFE:
				continue
		var a_new := FollowSystem.accel_gap(store, id, gap_front, front_speed)
		var gain := a_new - a_now
		var loss := 0.0
		if tpair.y >= 0:
			var rear_leader := FollowSystem.neighbors(store, target, store.s[tpair.y], tpair.y).x
			var a_rear_old := FollowSystem.accel_for(store, tpair.y, rear_leader)
			loss = maxf(0.0, a_rear_new - a_rear_old)
		var bias := 0.0
		if target == lanes.right_lane[lane]:
			bias = BIAS_RIGHT
		if gain - POLITENESS * loss + bias > threshold:
			store.lane[id] = target
			return true
	return false


# @AI:FN <=_try_candidates ; the candidate must carry the car onward, by next lane or by strategic edge
static func _can_continue(lanes: LaneGraph, lane: int, target: int, goal: int) -> bool:
	if lanes.next_of(target) >= 0:
		return true
	if goal < 0 or goal == ANY_DOWNSTREAM:
		return false
	return lanes.entry_lane(lanes.exit_node[lane], goal, lanes.slot_of[target]) >= 0


# @AI:FN <=tick ; edge the current lane cannot reach but the route wants next
# @AI:FN returns -1 when no change is needed, ANY_DOWNSTREAM when the lane is a dead end
static func _strategic_edge(store: VehicleStore, lanes: LaneGraph, routes: RoutePlanner, id: int, lane: int) -> int:
	var next_lane := lanes.next_of(lane)
	var route := store.route[id]
	var target := -1
	if route >= 0 and routes != null and routes.is_valid(route):
		var route_pos := store.route_pos[id]
		var route_edges: PackedInt32Array = routes.edges(route)
		if route_pos >= 0 and route_pos + 1 < route_edges.size():
			target = route_edges[route_pos + 1]
	if target >= 0:
		# @AI:INVARIANT the plain continuation already reaches the wanted edge, nothing to buy
		if next_lane >= 0 and lanes.edge_id_of[next_lane] == target:
			return -1
		if lanes.edge_id_of[lane] == target:
			return -1
		return target
	if route < 0 and next_lane < 0:
		return ANY_DOWNSTREAM
	return -1
