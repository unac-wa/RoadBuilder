class_name ChangeSystem
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.change_system|deps=vehicle_store.gd,lane_graph.gd,follow_system.gd,route_planner.gd|callers=sim_world.gd|risk=3
#@ai:tags=sim,change,lane,mobil,keep.right,strategic,route,gap,cooldown,bias,politeness,lookahead,stay.bias,solid.zone,manoeuvre
# @AI:IMPL simplified MOBIL: one lane change per car per tick, right lane tried first
# @AI:IMPL a change is a pure relabel: the car keeps s, speed and route, only lane and cooldown are written
# @AI:INVARIANT only the lane, change_cool and stay_bias columns are written; s, speed, route, route_pos are inputs
# @AI:INVARIANT a car changes at most once per tick and only while its cooldown is zero
# @AI:INVARIANT no change starts inside the approach solid zone or when the manoeuvre would overrun the lane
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

# @AI:VAR anti ping-pong: a change grants its new lane this stay bias, m/s^2, faded over STAY_TIME s
# @AI:WHY b_stay: the bias is added to the threshold, so switching back needs a clearly better gain
const STAY_BIAS := 0.3
const STAY_TIME := 2.0
const STAY_RATE := STAY_BIAS / STAY_TIME

# @AI:VAR manoeuvre length: the change must fit in the lane, max(floor, speed * time)
# @AI:SYNC sim_view.gd:LANE_CHANGE_TIME ; the lateral blend lasts the same CHANGE_TIME
const MIN_CHANGE_DIST := 12.0
const CHANGE_TIME := 1.6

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

	# @AI:BLOCK tags=cooldown,stay.bias ; both timers decay even for a car every other guard skips
	for id in rows:
		store.change_cool[id] = maxf(0.0, store.change_cool[id] - dt)
		store.stay_bias[id] = maxf(0.0, store.stay_bias[id] - STAY_RATE * dt)
		store.manoeuvre[id] = maxf(0.0, store.manoeuvre[id] - dt)

	# @AI:BLOCK tags=decision,gap,solid.zone,manoeuvre ; one candidate list per car, rebuilt only when the car is eligible
	for id in rows:
		var lane := store.lane[id]
		if lane < 0 or not lanes.is_valid(lane):
			continue
		if store.change_cool[id] > 0.0:
			continue
		var s := store.s[id]
		var run := lanes.run_of(lane)
		# @AI:WHY inside the junction gap: the car is on the turn arc, a lateral move would snap it
		if s > run:
			continue
		# @AI:WHY the solid zone is a hard block: the paint says no lateral move, free or strategic
		var solid := lanes.solid_from(lane)
		if solid >= 0.0 and s >= solid:
			continue
		# @AI:WHY room gate: a change that cannot finish before the solid zone or the face is a sideways drift
		var limit := solid if solid >= 0.0 else run
		var need := maxf(MIN_CHANGE_DIST, store.speed[id] * CHANGE_TIME)
		if s + need > limit:
			continue
		var pair := FollowSystem.neighbors(store, lane, s, id)
		var a_now := FollowSystem.accel_for(store, id, pair.x)
		var strategic := _strategic_edge(store, lanes, routes, id, lane)
		var goal := -1
		# @AI:VAR b_stay: the current lane keeps this extra threshold while its bias decays
		var threshold := THRESHOLD + store.stay_bias[id]
		if strategic != -1:
			var reach := maxf(MIN_LOOKAHEAD, store.speed[id] * LOOKAHEAD_TIME)
			# @AI:WHY gate by distance: a strategic change far from the lane end would only churn lanes
			if lanes.lane_length(lane) - s < reach:
				goal = strategic
				threshold = STRATEGIC_THRESHOLD + store.stay_bias[id]
		# @AI:WHY a free change needs a leader: with a free road there is no gain to collect
		if goal == -1 and pair.x < 0:
			continue
		if _try_candidates(store, lanes, id, lane, s, a_now, goal, threshold):
			store.change_cool[id] = COOLDOWN
			store.stay_bias[id] = STAY_BIAS
			# @AI:WHY manoeuvre: FollowSystem lowers the speed ceiling while the lateral blend runs
			store.manoeuvre[id] = CHANGE_TIME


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
