class_name FollowSystem
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.follow_system|deps=vehicle_store.gd|callers=main.gd|risk=3
#@ai:tags=sim,follow,vehicle,idm,lane,car_following,gap,leader,bucket,semi_implicit
# @AI:IMPL IDM car following: bucket rows per lane, sort each lane by s, give every car an
# @AI:IMPL acceleration (free term + leader interaction term) and integrate it in substeps.
# @AI:INVARIANT stateless static entry, safe to call headless
# @AI:INVARIANT only the s and speed columns are written; lane and route are read only inputs
# @AI:CONSTRAINT no mesh, no Node, no file access, no Log dependency (must run under --script)

# @AI:VAR IDM parameters: comfortable accel/brake, safe time headway, standstill gap, accel exponent
const ACCEL_MAX := 1.5
const BRAKE_COMFORT := 2.0
const TIME_HEADWAY := 1.2
const STANDSTILL_GAP := 2.0
const ACCEL_EXPONENT := 4.0

# @AI:VAR vehicle length: bumper-to-bumper gap measures free space, not centre distance
const VEHICLE_LENGTH := 4.6

# @AI:VAR integration guard: a huge dt must not tunnel through the leader
const MAX_STEP := 0.1

# @AI:VAR floor values: gap and desired speed are divisors, so neither may reach zero
const MIN_GAP := 0.1
const MIN_DESIRED_SPEED := 1.0

# @AI:VAR hard brake limit keeps one frame from producing a teleporting stop
const BRAKE_MAX := 9.0



# @AI:FN <=main.gd per-frame ; one IDM pass over every vehicle that sits on a lane
static func tick(store: VehicleStore, lane_graph: RefCounted, dt: float) -> void:
	if store == null or dt <= 0.0:
		return

	# @AI:BLOCK tags=idm,lane_bucket ; every column grows together, so the lane row count bounds all ids
	var rows := store.lane.size()
	if rows == 0:
		return

	# @AI:VAR bucket: lane id -> row ids. The key stays an int, no string key travels through the sim
	var groups: Dictionary[int, Array] = {}
	for id in rows:
		var row_lane := store.lane[id]
		# @AI:INVARIANT release() leaves the old lane value behind, so lane >= 0 is the only
		# @AI:INVARIANT liveness test available here; released rows simply are not simulated
		if row_lane < 0:
			continue
		var bucket: Array = groups.get(row_lane, [])
		bucket.append(id)
		groups[row_lane] = bucket

	# @AI:BLOCK tags=idm,sort,leader ; sort inside a lane only, so index k+1 is the current leader
	var by_s := func(a: int, b: int) -> bool:
		if store.s[a] == store.s[b]:
			return a < b
		return store.s[a] < store.s[b]

	for lane_key in groups:
		var lane_rows: Array = groups[lane_key]
		lane_rows.sort_custom(by_s)
		var last := lane_rows.size() - 1
		for k in lane_rows.size():
			var id: int = lane_rows[k]
			var leader := -1
			if k < last:
				# @AI:INVARIANT ascending s: the next entry is the nearest car ahead in this lane
				leader = lane_rows[k + 1]
			var accel := _accel_for(store, id, leader)
			_integrate(store, id, accel, dt, lane_graph, lane_key)


# @AI:FN <=tick ; IDM acceleration, leader < 0 means free road
static func _accel_for(store: VehicleStore, id: int, leader: int) -> float:
	var v := store.speed[id]
	var v0 := maxf(store.desired_speed[id], MIN_DESIRED_SPEED)
	var free_term := 1.0 - pow(v / v0, ACCEL_EXPONENT)
	if leader < 0:
		return clampf(ACCEL_MAX * free_term, -BRAKE_MAX, ACCEL_MAX)

	# @AI:INVARIANT gap is free space between bumpers, dv positive means closing in
	var gap := store.s[leader] - store.s[id] - VEHICLE_LENGTH
	var dv := v - store.speed[leader]
	var closing := v * TIME_HEADWAY + v * dv / (2.0 * sqrt(ACCEL_MAX * BRAKE_COMFORT))
	var s_star := STANDSTILL_GAP + maxf(0.0, closing)
	var accel := ACCEL_MAX * (free_term - pow(s_star / maxf(gap, MIN_GAP), 2.0))
	return clampf(accel, -BRAKE_MAX, ACCEL_MAX)


# @AI:FN <=tick ; semi-implicit substeps with a frozen accel, so a large dt stays stable
static func _integrate(store: VehicleStore, id: int, accel: float, dt: float, lane_graph: RefCounted, lane_id: int) -> void:
	var steps := ceili(dt / MAX_STEP)
	var h := dt / float(steps)
	var v := store.speed[id]
	var pos := store.s[id]
	for _step in steps:
		var v_new := maxf(v + accel * h, 0.0)
		# @AI:INVARIANT trapezoid on the speed pair avoids the overshoot of pure Euler
		pos += 0.5 * (v + v_new) * h
		v = v_new
	store.speed[id] = v
	store.s[id] = _clamp_to_lane(pos, lane_graph, lane_id)


# @AI:FN <=_integrate ; keep s inside [0, lane length], lane_graph may be null or graph-only
static func _clamp_to_lane(pos: float, lane_graph: RefCounted, lane_id: int) -> float:
	var clamped := maxf(pos, 0.0)
	if lane_graph == null:
		return clamped
	if not lane_graph.has_method("lane_length"):
		return clamped
	var length := float(lane_graph.call("lane_length", lane_id))
	if length <= 0.0:
		return clamped
	return clampf(clamped, 0.0, length)
