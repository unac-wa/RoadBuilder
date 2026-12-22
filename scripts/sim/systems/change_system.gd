class_name ChangeSystem
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.change_system|deps=vehicle_store.gd,lane_graph.gd,follow_system.gd,route_planner.gd|callers=sim_world.gd|risk=3
#@ai:tags=sim,change,lane,mobil,keep.right,strategic,route,gap,cooldown,bias,politeness,lookahead,stay.bias,solid.zone,manoeuvre,turn.lane,transition,lane.drop,merge,chain
# @AI:IMPL simplified MOBIL: one lane change per car per tick, right lane tried first
# @AI:IMPL a change is a pure relabel: the car keeps s, speed and route, only lane and cooldown are written
# @AI:IMPL route gate: a free change keeps the lane's locked turn, only a route target may cross turns
# @AI:IMPL transition lane drop: a lane whose continuation shifts slot is left early, not on the face
# @AI:IMPL chain guard: behind a car that just merged, a second change needs a real gap, so no copy wave
# @AI:INVARIANT only the lane, change_cool and stay_bias columns are written; s, speed, route, route_pos are inputs
# @AI:INVARIANT a car changes at most once per tick and only while its cooldown is zero
# @AI:INVARIANT no change starts inside the approach solid zone or when the manoeuvre would overrun the lane
# @AI:INVARIANT a free change may only join a lane whose turn matches, a turn lane needs the route target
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

# @AI:VAR transition sentinel: the lane tapers into another slot, so any adjacent lane that carries on wins
const MERGE_AHEAD := -3

# @AI:VAR chain guard: behind a car that merged this recently, a second car needs this bumper gap, metres
# @AI:WHY the manoeuvre column: a car that just changed keeps it above zero, so a copy wave is visible there
const CHAIN_GAP := 12.0

# @AI:VAR route gate: a free change keeps the turn its lane will take
# @AI:WHY transition: a deg-2 node only realigns slots, the turn is decided at the next junction
const TURN_HOPS := 6
const JUNCTION_ARMS := 3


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
		# 匝道补片的附加车道仅在全宽区换道，由连接轨迹控制横移，保持路线目标。
		if s > run:
			if lanes.ramps.has(lanes.exit_node[lane]):
				var target := store.ramp_next[id] if store.ramp_next[id] >= 0 else lanes.next_lane[lane]
				var path := lanes.ramp_path(lane, target)
				if path != null and path.change_start >= 0.0:
					var u := (s - run) / maxf(lanes.gap_of(lane), RoadGeometry.EPS)
					if u >= path.change_start and u < path.change_end:
						store.manoeuvre[id] = dt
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
		var route_edge := route_edge_ahead(store, lanes, routes, id, lane)
		var onward := _onward_edge(lanes, lane)
		var strategic := _strategic_edge(lanes, route_edge, lane)
		var goal := -1
		# @AI:VAR b_stay: the current lane keeps this extra threshold while its bias decays
		var threshold := THRESHOLD + store.stay_bias[id]
		if strategic != -1:
			var reach := maxf(MIN_LOOKAHEAD, store.speed[id] * LOOKAHEAD_TIME)
			# @AI:WHY gate by distance: a strategic change far from the lane end would only churn lanes
			var ramp := lanes.ramps.has(lanes.exit_node[lane])
			if ramp:
				reach += maxi(0, _ramp_distance(lanes, lane, route_edge) - 1) * store.speed[id] * COOLDOWN
			if (run if ramp else lanes.lane_length(lane)) - s < reach:
				goal = strategic
				threshold = STRATEGIC_THRESHOLD + store.stay_bias[id]
		# @AI:BLOCK tags=transition,lane.drop,merge ; a lane that tapers off is left before the face
		# @AI:WHY early: crossing a lane drop on the face is a forced cut in, an early change is a smooth move
		if goal == -1 and _lane_drop(lanes, lane):
			var drop_reach := maxf(MIN_LOOKAHEAD, store.speed[id] * LOOKAHEAD_TIME)
			if lanes.lane_length(lane) - s < drop_reach:
				goal = MERGE_AHEAD
				threshold = STRATEGIC_THRESHOLD + store.stay_bias[id]
		# @AI:WHY a free change needs a leader: with a free road there is no gain to collect
		if goal == -1 and pair.x < 0:
			continue
		if _try_candidates(store, lanes, id, lane, s, a_now, goal, threshold, onward, route_edge):
			store.change_cool[id] = COOLDOWN
			store.stay_bias[id] = STAY_BIAS
			# @AI:WHY manoeuvre: FollowSystem lowers the speed ceiling while the lateral blend runs
			store.manoeuvre[id] = CHANGE_TIME


# @AI:FN <=tick ; right candidate first, first accepted target wins and ends the car
static func _try_candidates(store: VehicleStore, lanes: LaneGraph, id: int, lane: int, s: float, a_now: float, goal: int, threshold: float, onward: int, route_edge: int) -> bool:
	var candidates := PackedInt32Array()
	if lanes.cross_right[lane] == 1 and lanes.is_valid(lanes.right_lane[lane]):
		candidates.append(lanes.right_lane[lane])
	if lanes.cross_left[lane] == 1 and lanes.is_valid(lanes.left_lane[lane]):
		candidates.append(lanes.left_lane[lane])

	for target in candidates:
		if not _can_continue(lanes, lane, target, goal):
			continue
		if not _route_ok(lanes, lane, target, goal, onward, route_edge):
			continue
		var tpair := FollowSystem.neighbors(store, target, s, id)
		var gap_front := FAR_GAP
		var front_speed := 0.0
		if tpair.x >= 0:
			gap_front = store.s[tpair.x] - s - FollowSystem.VEHICLE_LENGTH
			if gap_front < MIN_GAP:
				continue
			# @AI:WHY chain guard: the car ahead just merged in, packing right behind him is a copy wave
			if gap_front < CHAIN_GAP and store.manoeuvre[tpair.x] > 0.0:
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
			store.ramp_next[id] = -1
			store.signal_pass_lane[id] = -1
			return true
	return false


# @AI:FN <=_try_candidates ; the candidate must carry the car onward, by next lane or by strategic edge
static func _can_continue(lanes: LaneGraph, lane: int, target: int, goal: int) -> bool:
	if lanes.next_of(target) >= 0:
		return true
	if goal < 0 or goal == ANY_DOWNSTREAM:
		return false
	return lanes.entry_lane(lanes.exit_node[lane], goal, lanes.slot_of[target]) >= 0


# @AI:BLOCK tags=route,turn.lane,transition,onward ; keep a change on the lane's locked turn
# @AI:FN <=_try_candidates ; keep the change on the same turn unless it moves toward the route
# @AI:INVARIANT two lanes of the same turn may always exchange, a turn lane needs the route target
static func _route_ok(lanes: LaneGraph, lane: int, target: int, goal: int, onward: int, route_edge: int) -> bool:
	if route_edge >= 0 and lanes.ramps.has(lanes.exit_node[lane]):
		var distance := _ramp_distance(lanes, lane, route_edge)
		var after := _ramp_distance(lanes, target, route_edge)
		return after == 0 or (goal >= 0 and after < distance)
	if goal == ANY_DOWNSTREAM or goal == MERGE_AHEAD:
		return true
	if goal >= 0:
		return _passes_edge(lanes, target, goal)
	if onward < 0:
		return true
	if _onward_edge(lanes, target) == onward:
		return true
	return route_edge >= 0 and _passes_edge(lanes, target, route_edge)


# 跨多条主线车道时逐条靠近出口，最终仍由正常的前后车距判定放行。
static func _ramp_distance(lanes: LaneGraph, lane: int, goal: int) -> int:
	var ramp := lanes.ramps[lanes.exit_node[lane]]
	var distance := LaneGraph.MAX_SLOTS
	for source in ramp.targets:
		if lanes.edge_id_of[source] == lanes.edge_id_of[lane] and ramp.to_edge(source, goal) >= 0:
			distance = mini(distance, absi(lanes.slot_of[source] - lanes.slot_of[lane]))
	return distance


# @AI:FN <=tick ; edge after the current one on the planned route, -1 when unknown
# @AI:WHY find: route_pos only advances at a dead end, so the stored cursor goes stale on a linked lane
static func route_edge_ahead(store: VehicleStore, lanes: LaneGraph, routes: RoutePlanner, id: int, lane: int) -> int:
	var route := store.route[id]
	if route < 0 or routes == null or not routes.is_valid(route):
		return -1
	var edges := routes.edges(route)
	var here: int = lanes.edge_id_of[lane]
	var pos := store.route_pos[id]
	if pos < 0 or pos >= edges.size() or edges[pos] != here:
		pos = edges.find(here)
	if pos < 0 or pos + 1 >= edges.size():
		return -1
	return edges[pos + 1]


# @AI:FN <=tick,_try_candidates ; edge this lane's locked path leaves toward at the next real junction
# @AI:WHY transition: a deg-2 hop only realigns slots, so the turn lane is only visible past them
static func _onward_edge(lanes: LaneGraph, lane: int) -> int:
	var cur := lane
	for _hop in TURN_HOPS:
		var nxt := lanes.next_of(cur)
		if nxt < 0:
			return -1
		var edge: int = lanes.edge_id_of[nxt]
		if lanes.arm_count(lanes.exit_node[cur]) >= JUNCTION_ARMS:
			return edge
		cur = nxt
	var last := lanes.next_of(cur)
	return lanes.edge_id_of[last] if last >= 0 else -1


# @AI:FN <=_strategic_edge,_route_ok ; true when the locked path enters goal before the next real junction
static func _passes_edge(lanes: LaneGraph, lane: int, goal: int) -> bool:
	var cur := lane
	for _hop in TURN_HOPS:
		if lanes.ramps.has(lanes.exit_node[cur]) and lanes.ramps[lanes.exit_node[cur]].to_edge(cur, goal) >= 0:
			return true
		var nxt := lanes.next_of(cur)
		if nxt < 0:
			return false
		if lanes.edge_id_of[nxt] == goal:
			return true
		if lanes.arm_count(lanes.exit_node[cur]) >= JUNCTION_ARMS:
			return false
		cur = nxt
	return false


# @AI:BLOCK tags=transition,lane.drop ; lane count change, the taper that has to merge
# @AI:FN <=tick ; true when this lane continues into another slot, so the lane itself tapers off
# @AI:INVARIANT manual guide pair wins: a user drawn turn is never read as a taper
# @AI:INVARIANT only a transition node: at a real junction a slot remap is a turn, not a lane drop
static func _lane_drop(lanes: LaneGraph, lane: int) -> bool:
	if lanes.manual_next_of(lane):
		return false
	if lanes.arm_count(lanes.exit_node[lane]) >= JUNCTION_ARMS:
		return false
	var nxt: int = lanes.next_of(lane)
	if nxt < 0:
		return false
	return lanes.slot_of[nxt] != lanes.slot_of[lane]


# @AI:FN <=tick ; edge the current lane cannot reach but the route wants next
# @AI:FN returns -1 when no change is needed, ANY_DOWNSTREAM when the lane is a dead end
static func _strategic_edge(lanes: LaneGraph, route_edge: int, lane: int) -> int:
	if route_edge >= 0:
		# @AI:INVARIANT the plain continuation already reaches the wanted edge, nothing to buy
		if lanes.edge_id_of[lane] == route_edge or _passes_edge(lanes, lane, route_edge):
			return -1
		return route_edge
	if lanes.next_of(lane) < 0:
		return ANY_DOWNSTREAM
	return -1
