class_name FollowSystem
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.follow_system|deps=vehicle_store.gd|callers=main.gd|risk=3
#@ai:tags=sim,follow,vehicle,idm,lane,car_following,gap,leader,bucket,semi_implicit,noise,eta,ou,ma.idm,bayesian,calibration,hierarchy,safe.gap,ttc,emergency,spill,junction.gate,turn.cap,manoeuvre,lane_cache,lane.table,stale,rebuild,bounds
# @AI:IMPL IDM car following: keep one s-sorted id list per lane, compute every acceleration,
# @AI:IMPL then integrate, so a leader is always read from the pre-integration state.
# @AI:IMPL stochastic term: MA-IDM residual eta on top of IDM, Ornstein-Uhlenbeck state per car.
# @AI:INVARIANT two-phase update: the result never depends on row id order
# @AI:INVARIANT the per-lane id list is cached per store, compacted and insertion-sorted, never rebuilt
# @AI:INVARIANT static entry with an internal per-store index, safe to call headless
# @AI:INVARIANT only the s, speed and noise columns are written; lane, route, T, a, v0 are inputs
# @AI:CONSTRAINT no mesh, no Node, no file access, no Log dependency (must run under --script)

# @AI:VAR IDM parameters: comfortable accel/brake, safe time headway, standstill gap, accel exponent
const ACCEL_MAX := 2.5
const BRAKE_COMFORT := 2.0
const TIME_HEADWAY := 1.2
const STANDSTILL_GAP := 2.0
const ACCEL_EXPONENT := 4.0

# @AI:VAR vehicle length: bumper-to-bumper gap measures free space, not centre distance
const VEHICLE_LENGTH := 4.6

# @AI:VAR integration guard: a huge dt must not tunnel through the leader
const MAX_STEP := 0.1

# @AI:VAR floor values: gap, desired speed and a are divisors, so none may reach zero
const MIN_GAP := 0.1
const MIN_DESIRED_SPEED := 1.0
const MIN_ACCEL := 0.1

# @AI:VAR hard brake limit keeps one frame from producing a teleporting stop
const BRAKE_MAX := 9.0

# @AI:VAR graded avoidance: three braking levels on top of IDM, warning -> hard -> emergency
# @AI:WHY graded: one fixed emergency level would either brake for nothing or never brake enough
const BRAKE_WARN := 3.0
const BRAKE_HARD := 5.0

# @AI:VAR time to collision gates, seconds, small enough that IDM keeps the comfortable regime
const TTC_WARN := 2.4
const TTC_HARD := 1.2
const TTC_EMERGENCY := 0.6

# @AI:VAR bumper gap below which contact is already happening, metres
const GAP_EMERGENCY := 1.0

# @AI:VAR adaptive safe gap: share of v*T_n kept at low / high speed relative to the desired speed
# @AI:WHY ratio scaling: the same driver keeps a longer gap at speed than while creeping
const SAFE_GAP_LOW := 0.65
const SAFE_GAP_HIGH := 1.0

# @AI:VAR share of the adaptive safe gap that trips each braking level
const WARN_RATIO := 0.8
const HARD_RATIO := 0.55
const EMERGENCY_RATIO := 0.35

# @AI:VAR junction spill: the queue on the downstream lane is a leader across the junction mouth
const SPILL_RANGE := 40.0

# @AI:VAR box gate: a slow car this close to the downstream entry blocks the junction for newcomers
const EXIT_CLEAR := 8.0
const EXIT_CLEAR_SPEED := 1.0

# @AI:VAR turn profile: deceleration used to fade the turn ceiling in over the approach
# @AI:VAR release: after this share of the junction arc the ceiling rises back to the free speed
# @AI:VAR manoeuvre: speed ceiling share kept while a lane change is in progress
const TURN_DECEL := 2.5
const TURN_RELEASE_START := 0.5
const MANOEUVRE_SCALE := 0.8

# @AI:VAR stop line barrier: a standing wall at the light, only worth checking inside this range
# @AI:VAR yellow dilemma: a car that cannot stop at this decel keeps going instead of locking up
# @AI:VAR settle window: close and slow enough, brake fully so the creep stops inside the band
const BARRIER_RANGE := 80.0
const BARRIER_YELLOW_DECEL := 2.0
const BARRIER_SETTLE_GAP := 0.2
const BARRIER_SETTLE_SPEED := 0.3
const BARRIER_RESPONSE := 0.35

# @AI:VAR barrier cache sentinels: mirror the provider, a released lane is -1 m and holds 0.5 m
# @AI:WHY local copies: the file must stay free of a provider dependency to run under --script
const NO_BARRIER := -1.0
const HOLD_MIN := 0.5

# @AI:VAR MA-IDM residual: HighD posterior sigma_k m/s^2 and GP lengthscale s (Zhang & Sun 2024)
# @AI:SOURCE arxiv:2210.03571 Table posterior mean, sigma_k ~ 0.202, ell ~ 1.435
const NOISE_STD := 0.202
const NOISE_TAU := 1.435

# @AI:VAR hierarchical draw spread: log-normal sigma for v0, T and a across the driver population
const HIER_V0_SPREAD := 0.12
const HIER_T_SPREAD := 0.20
const HIER_A_SPREAD := 0.15

# @AI:VAR hierarchical medians, only used when the caller left the matching column unset
const HIER_V0_MEDIAN := 15.0
const HIER_T_MEDIAN := 1.2
const HIER_A_MEDIAN := 2.5

# @AI:VAR noise step counter: salt for the hash gaussian, keeps a replay bit-exact without an RNG
static var _step := 0

# @AI:VAR acceleration scratch buffer, resized to the row count per tick
static var _accel := PackedFloat32Array()

# @AI:VAR per-store lane index: instance id -> {owner, order, member}; weakref drops recycled stores
static var _caches: Dictionary[int, Dictionary] = {}

# @AI:VAR front car of every occupied lane, refreshed once per tick instead of per car
# @AI:WHY one table: spill and the exit gate ask for the same downstream leader, 2 dictionary walks per car
static var _front := PackedInt32Array()
static var _front_lanes := PackedInt32Array()

# @AI:VAR per step lane table: every constant lane read of one occupied lane, indexed by lane id
# @AI:WHY hoisted: turn cap, run, span, gate and barrier are the same for all cars of a lane in a step
static var _lane_cache_ready := false
static var _lane_cap := PackedFloat32Array()
static var _lane_run := PackedFloat64Array()
static var _lane_span := PackedFloat32Array()
static var _lane_next_front := PackedInt32Array()
static var _lane_barrier := PackedFloat32Array()
static var _lane_inner_stop := PackedFloat32Array()
static var _lane_wait_approach := PackedFloat32Array()
static var _lane_wait_signal := PackedInt32Array()
static var _lane_hold := PackedFloat32Array()
static var _lane_hard := PackedByteArray()

# @AI:VAR cached OU coefficients: exp and sqrt are recomputed only when dt or sigma changes
static var _cached_dt := -1.0
static var _cached_std := -1.0
static var _phi := 0.0
static var _sigma_step := 0.0

# @AI:VAR standard normal table: log plus cos costs ~1 us per car, a table lookup costs ~60 ns
const GAUSS_TABLE_SIZE := 1024
static var _gauss_table := PackedFloat32Array()



# @AI:FN <=main.gd per-frame ; two-phase IDM pass, phase 1 writes accel, phase 2 integrates
# @AI:FN noise_std = 0 falls back to the deterministic IDM, which is the ablation baseline
# @AI:FN barriers: optional stop line provider, needs barrier_for(lane) and is_hard(lane)
static func tick(store: VehicleStore, lane_graph: LaneGraph, dt: float, noise_std: float = NOISE_STD, barriers: RefCounted = null) -> void:
	_lane_cache_ready = false
	if store == null or dt <= 0.0:
		return

	var rows := store.lane.size()
	if rows == 0:
		return

	var has_noise := noise_std > 0.0
	if has_noise:
		_prepare_noise(dt, noise_std)

	# @AI:BLOCK tags=lane_index,bucket,leader ; keep the previous order, so sorting costs only the new rows
	var cache := _lane_cache(store)
	var order: Dictionary = cache["order"]
	var member: PackedInt32Array = cache["member"]
	if member.size() != rows:
		member.resize(rows)

	# @AI:WHY bounds: a net rebuild remaps lane ids one step later, a stale id must not index the lane tables
	var lane_total := lane_graph.total_lanes if lane_graph != null else -1
	for lane in order.keys():
		var car_ids: PackedInt32Array = order[lane]
		var valid: bool = lane_total < 0 or lane < lane_total
		var write := 0
		for read in car_ids.size():
			var id := car_ids[read]
			if valid and store.lane[id] == lane:
				# Reuse the packed array until a departure actually changes its contents.
				if write != read:
					car_ids[write] = id
				write += 1
			elif member[id] == lane + 1:
				member[id] = 0
		if write == 0:
			order.erase(lane)
		elif write != car_ids.size():
			car_ids.resize(write)
			order[lane] = car_ids

	for id in rows:
		var lane := store.lane[id]
		if lane < 0 or (lane_total >= 0 and lane >= lane_total) or member[id] == lane + 1:
			continue
		# @AI:INVARIANT ascending s inside a lane, so index k+1 is the nearest car ahead
		var car_ids: PackedInt32Array = order.get(lane, PackedInt32Array())
		var pos := car_ids.size()
		while pos > 0 and store.s[car_ids[pos - 1]] > store.s[id]:
			pos -= 1
		car_ids.insert(pos, id)
		order[lane] = car_ids
		member[id] = lane + 1
	cache["member"] = member
	_fill_front(lane_graph, order)
	_prepare_lane_cache(lane_graph, barriers, order)

	# @AI:BLOCK tags=idm,accel_pass ; every leader reads the state before any integration
	_accel.resize(rows)
	for lane in order:
		var car_ids: PackedInt32Array = order[lane]
		var last := car_ids.size() - 1
		var approach := _lane_wait_approach[lane] if _lane_cache_ready else NO_BARRIER
		for k in car_ids.size():
			var id := car_ids[k]
			var pass_lane := store.signal_pass_lane[id]
			if pass_lane >= 0 and (pass_lane != lane or approach < 0.0 or store.s[id] + VEHICLE_LENGTH * 0.5 <= approach):
				store.signal_pass_lane[id] = -1
			var leader := -1
			if k < last:
				leader = car_ids[k + 1]
			var accel := _accel_for(store, id, leader, barriers, lane, lane_graph)
			if lane_graph != null and not lane_graph.ramps.is_empty():
				var ahead := merge_leader(store, lane_graph, id)
				if ahead >= 0:
					var gap := lane_graph.length[lane] - store.s[id] - (lane_graph.length[store.lane[ahead]] - store.s[ahead])
					accel = minf(accel, accel_gap(store, id, gap - VEHICLE_LENGTH, store.speed[ahead]))
			# @AI:WHY residual on top of IDM: a deterministic chain never seeds a stop-and-go wave
			if has_noise:
				accel = clampf(accel + _advance_noise(store, id), -BRAKE_MAX, maxf(store.accel_max[id], ACCEL_MAX) + NOISE_STD)
			_accel[id] = accel

	var steps := ceili(dt / MAX_STEP)
	var step_duration := dt / float(steps)
	for lane in order:
		var car_ids: PackedInt32Array = order[lane]
		var length := lane_graph.lane_length(lane) if lane_graph != null else 0.0
		var approach := _lane_wait_approach[lane] if _lane_cache_ready else NO_BARRIER
		var wait_signal := _lane_wait_signal[lane] if _lane_cache_ready else SignalController.STATE_NONE
		for id in car_ids:
			var before := store.s[id]
			_integrate(store, id, _accel[id], steps, step_duration, length)
			if _lane_cache_ready and (_lane_hard[lane] != 0 or _lane_inner_stop[lane] >= 0.0):
				# A large step or residual driver noise must not jump a closed line.
				var line := _line_for(lane, before, store.signal_pass_lane[id] == lane)
				var limit := line - VEHICLE_LENGTH * 0.5
				if line >= 0.0 and _hard_line(lane, line) and before <= limit and store.s[id] > limit:
					store.s[id] = maxf(before, limit - _lane_hold[lane])
					store.speed[id] = 0.0
			if approach >= 0.0 and store.s[id] + VEHICLE_LENGTH * 0.5 > approach:
				# Full release grants passage through the junction. A vehicle
				# can also commit by crossing the approach line on yellow.
				var crossed_on_yellow := wait_signal == SignalPlan.State.YELLOW and before + VEHICLE_LENGTH * 0.5 <= approach
				if wait_signal == SignalPlan.State.GREEN or crossed_on_yellow:
					store.signal_pass_lane[id] = lane

	_step += 1


# 不同进路汇入同一条车道时，以距共用出口的余程排序。等距时主线优先。
static func merge_leader(store: VehicleStore, lanes: LaneGraph, id: int) -> int:
	var lane := store.lane[id]
	var remaining := lanes.length[lane] - store.s[id]
	if not lanes.ramps.has(lanes.exit_node[lane]):
		return -1
	var ramp := lanes.ramps[lanes.exit_node[lane]]
	if remaining > ramp.merge_overlap_m + SPILL_RANGE:
		return -1
	var target := store.ramp_next[id] if store.ramp_next[id] >= 0 else lanes.next_lane[lane]
	if not ramp.feeders.has(target):
		return -1
	var sources := ramp.feeders[target]
	var best := -1
	var closest := -INF
	for other in sources:
		if other == lane:
			continue
		var ids := lane_slice(store, other)
		for k in range(ids.size() - 1, -1, -1):
			var vehicle := ids[k]
			var distance := lanes.length[other] - store.s[vehicle]
			if distance > remaining:
				break
			if distance == remaining and sources.find(other) > sources.find(lane):
				continue
			var dest := store.ramp_next[vehicle] if store.ramp_next[vehicle] >= 0 else lanes.next_lane[other]
			if dest == target and distance > closest:
				closest = distance
				best = vehicle
	return best


# @AI:BLOCK tags=front.table,spill,junction.gate ; one pass per tick over the occupied lanes
# @AI:FN <=tick ; lane id -> smallest s id, cleared in place so no per tick allocation
static func _fill_front(lanes: LaneGraph, order: Dictionary) -> void:
	if lanes == null:
		return
	var total := lanes.total_lanes
	if _front.size() != total:
		_front.resize(total)
		_front.fill(-1)
		_front_lanes.resize(0)
	else:
		for lane in _front_lanes:
			_front[lane] = -1
		_front_lanes.resize(0)
	for lane in order:
		var car_ids: PackedInt32Array = order[lane]
		if car_ids.is_empty():
			continue
		_front[lane] = car_ids[0]
		_front_lanes.append(lane)


# @AI:FN <=_spill_pair, _apply_exit_gate ; leader of a lane as seen by this tick, -1 when empty
static func _front_of(lane_id: int) -> int:
	if lane_id < 0 or lane_id >= _front.size():
		return -1
	return _front[lane_id]


# @AI:BLOCK tags=lane_cache,turn.cap,junction.gate,barrier ; one pass per step over the occupied lanes
# @AI:FN <=tick ; hoists every constant lane read of _turn_limit, _apply_exit_gate and _apply_barrier
# @AI:WHY constant inside a step: one table beats a property read plus three method calls per car
static func _prepare_lane_cache(lanes: LaneGraph, barriers: RefCounted, order: Dictionary) -> void:
	if lanes == null:
		return
	var total := lanes.total_lanes
	if _lane_cap.size() != total:
		_lane_cap.resize(total)
		_lane_run.resize(total)
		_lane_span.resize(total)
		_lane_next_front.resize(total)
		_lane_barrier.resize(total)
		_lane_inner_stop.resize(total)
		_lane_wait_approach.resize(total)
		_lane_wait_signal.resize(total)
		_lane_hold.resize(total)
		_lane_hard.resize(total)
	var has_barrier := barriers != null
	var crossing := barriers as CrossingSystem
	# The acceleration pass reads these columns only for occupied lanes, so overwrite those rows.
	for lane in order:
		_lane_cap[lane] = lanes.turn_cap[lane]
		_lane_run[lane] = lanes.length[lane] - lanes.next_gap[lane]
		_lane_span[lane] = maxf(lanes.next_gap[lane], MIN_GAP)
		_lane_next_front[lane] = _front_of(lanes.next_lane[lane])
		_lane_barrier[lane] = barriers.barrier_for(lane) if has_barrier else NO_BARRIER
		_lane_inner_stop[lane] = crossing.inner_stop_s[lane] if crossing != null and lane < crossing.inner_stop_s.size() else NO_BARRIER
		var wait_signal := crossing.wait_signal[lane] if crossing != null and lane < crossing.wait_signal.size() else SignalController.STATE_NONE
		_lane_wait_signal[lane] = wait_signal
		_lane_wait_approach[lane] = lanes.stop_line[lane] if wait_signal != SignalController.STATE_NONE else NO_BARRIER
		_lane_hold[lane] = barriers.hold_gap(lane) if has_barrier else HOLD_MIN
		if has_barrier:
			_lane_hard[lane] = 1 if barriers.is_hard(lane) else 0
		else:
			_lane_hard[lane] = 0
	_lane_cache_ready = true


static func _line_for(lane: int, station: float, has_pass: bool) -> float:
	if has_pass:
		return NO_BARRIER
	var outer := _lane_barrier[lane]
	if _lane_inner_stop[lane] < 0.0:
		return outer
	if station + VEHICLE_LENGTH * 0.5 > outer:
		return _lane_inner_stop[lane]
	return outer


static func _hard_line(lane: int, line: float) -> bool:
	return _lane_hard[lane] != 0 or line == _lane_inner_stop[lane]


# @AI:FN <=tick ; per-store index, a weakref tells a live store from a recycled instance id
static func _lane_cache(store: VehicleStore) -> Dictionary:
	var key := int(store.get_instance_id())
	var cache: Dictionary = _caches.get(key, {})
	var owner: WeakRef = cache.get("owner", null)
	if owner != null and owner.get_ref() == store:
		return cache
	cache = {"owner": weakref(store), "order": {}, "member": PackedInt32Array()}
	_caches[key] = cache
	_prune_caches()
	return cache


# @AI:FN <=_lane_cache ; dead stores are dropped so the cache cannot grow without bound
static func _prune_caches() -> void:
	for key in _caches.keys():
		var owner: WeakRef = _caches[key]["owner"]
		if owner.get_ref() == null:
			_caches.erase(key)


# @AI:FN <=tick, change_system ; IDM acceleration, leader < 0 means free road
# @AI:INVARIANT T_n and a_n come from the row, so heterogeneous drivers need no extra pass
# @AI:WHY lanes needed: the speed ceiling of the turn ahead and the downstream queue live there
static func _accel_for(store: VehicleStore, id: int, leader: int, barriers: RefCounted, lane_id: int, lanes: LaneGraph = null) -> float:
	var v := store.speed[id]
	var v0 := maxf(store.desired_speed[id], MIN_DESIRED_SPEED)
	v0 = minf(v0, _turn_limit(store, id, lanes, lane_id, v0))
	if store.manoeuvre[id] > 0.0:
		v0 = maxf(v0 * MANOEUVRE_SCALE, MIN_DESIRED_SPEED)
	var a_max := maxf(store.accel_max[id], MIN_ACCEL)
	# @AI:WHY squared by hand: pow() is a transcendental call, and the exponent is always an integer
	var ratio := v / v0
	var ratio2 := ratio * ratio
	var free_term := 1.0 - ratio2 * ratio2
	var accel := a_max * free_term
	if leader >= 0:
		var gap := store.s[leader] - store.s[id] - VEHICLE_LENGTH
		accel = _idm_pair(store, id, gap, store.speed[leader], a_max, free_term)
		accel = _avoid(store, id, gap, store.speed[leader], accel)
		accel = _apply_barrier(store, id, lane_id, barriers, accel)
		accel = _apply_exit_gate(store, id, lanes, lane_id, accel)
	else:
		# @AI:BLOCK tags=spill,junction.gate ; no leader in this lane: look across the junction mouth
		var spill := _spill_pair(store, lanes, lane_id, store.s[id], store.ramp_next[id])
		if spill.x >= 0.0:
			accel = _idm_pair(store, id, spill.x, spill.y, a_max, free_term)
			accel = _avoid(store, id, spill.x, spill.y, accel)
		accel = _apply_barrier(store, id, lane_id, barriers, accel)
		accel = _apply_exit_gate(store, id, lanes, lane_id, accel)
	return clampf(accel, -BRAKE_MAX, a_max)


# @AI:FN <=change_system, integration tests ; acceleration with a hypothetical gap and leader speed
static func accel_gap(store: VehicleStore, id: int, gap: float, leader_speed: float) -> float:
	var v0 := maxf(store.desired_speed[id], MIN_DESIRED_SPEED)
	var a_max := maxf(store.accel_max[id], MIN_ACCEL)
	var ratio := store.speed[id] / v0
	var ratio2 := ratio * ratio
	var free_term := 1.0 - ratio2 * ratio2
	var accel := _idm_pair(store, id, gap, leader_speed, a_max, free_term)
	return clampf(_avoid(store, id, gap, leader_speed, accel), -BRAKE_MAX, a_max)


# @AI:FN <=change_system ; acceleration of a live car against its current leader
static func accel_for(store: VehicleStore, id: int, leader: int) -> float:
	return _accel_for(store, id, leader, null, -1)


# @AI:FN <=_accel_for, accel_gap ; IDM pair term, gap is free space between bumpers
static func _idm_pair(store: VehicleStore, id: int, gap: float, leader_speed: float, a_max: float, free_term: float) -> float:
	var v := store.speed[id]
	var dv := v - leader_speed
	var headway := maxf(store.time_headway[id], 0.0)
	var closing := v * headway + v * dv / (2.0 * sqrt(a_max * BRAKE_COMFORT))
	var s_star := STANDSTILL_GAP + maxf(0.0, closing)
	var share := s_star / maxf(gap, MIN_GAP)
	return a_max * (free_term - share * share)


# @AI:FN <=_accel_for ; a red or yellow stop line is a wall in front of the bumper
# @AI:WHY nose distance: s is the body centre, so the painted line blocks s + half length
# @AI:WHY v^2 / 2g instead of an IDM pair: the pair term always leaves a 2 m standstill gap
# @AI:WHY past the line means already inside the junction, so the car must clear it
static func _apply_barrier(store: VehicleStore, id: int, lane_id: int, barriers: RefCounted, accel: float) -> float:
	# @AI:WHY cache first: with no provider the table holds NO_BARRIER, so the same early return holds
	# @AI:WHY bounds: accel_for calls in with lane -1, a negative index would read the last lane
	var cached := _lane_cache_ready and lane_id >= 0 and lane_id < _lane_barrier.size()
	var line: float
	if cached:
		line = _line_for(lane_id, store.s[id], store.signal_pass_lane[id] == lane_id)
	else:
		if barriers == null:
			return accel
		line = barriers.barrier_for(lane_id)
	if line < 0.0:
		return accel
	var v := store.speed[id]
	var nose := line - store.s[id] - VEHICLE_LENGTH * 0.5
	if nose < 0.0 or nose > BARRIER_RANGE:
		return accel
	var hard: bool = _hard_line(lane_id, line) if cached else barriers.is_hard(lane_id)
	if not hard and nose < v * v / (2.0 * BARRIER_YELLOW_DECEL):
		return accel
	var hold: float = _lane_hold[lane_id] if cached else float(barriers.hold_gap(lane_id))
	var gap := nose - hold
	# When a green entry moves the barrier to the inner line, a stopped queue
	# must be able to start again. Blend into comfortable braking at the limit.
	if gap > BARRIER_SETTLE_GAP and v * v < 2.0 * BRAKE_COMFORT * gap:
		var target := sqrt(2.0 * BRAKE_COMFORT * gap)
		return minf(accel, (target - v) / BARRIER_RESPONSE - BRAKE_COMFORT)
	return minf(accel, _brake_for_wall(v, gap))


# @AI:FN <=_apply_barrier, _apply_exit_gate ; deceleration that parks the nose on a wall
# @AI:INVARIANT v^2 / 2g touches zero exactly at the wall, so the bumper never crosses it
static func _brake_for_wall(v: float, nose: float) -> float:
	if nose <= BARRIER_SETTLE_GAP and v <= BARRIER_SETTLE_SPEED:
		return -BRAKE_MAX
	return maxf(-v * v / (2.0 * maxf(nose, MIN_GAP)), -BRAKE_MAX)


# @AI:BLOCK tags=safe.gap,ttc,emergency ; three level filter, only while actually closing on a leader
# @AI:FN <=_accel_for, accel_gap ; never relaxes IDM, it only caps the output downward
# @AI:WHY closing only: a leader that pulls away must not trigger a phantom brake
static func _avoid(store: VehicleStore, id: int, gap: float, leader_speed: float, accel: float) -> float:
	if gap <= GAP_EMERGENCY:
		return minf(accel, -BRAKE_MAX)
	var v := store.speed[id]
	var closing := v - leader_speed
	if closing <= 0.0:
		return accel
	var safe := safe_gap(store, id, v)
	var ttc := gap / closing
	if gap < safe * EMERGENCY_RATIO or ttc <= TTC_EMERGENCY:
		return minf(accel, -BRAKE_MAX)
	if gap < safe * HARD_RATIO or ttc <= TTC_HARD:
		return minf(accel, -BRAKE_HARD)
	if gap < safe * WARN_RATIO or ttc <= TTC_WARN:
		return minf(accel, -BRAKE_WARN)
	return accel


# @AI:FN <=_avoid, tests ; adaptive safe gap: grows with speed and with the share of the desired speed
# @AI:WHY T_n per driver: an aggressive driver keeps a shorter gap than a timid one at the same speed
static func safe_gap(store: VehicleStore, id: int, v: float) -> float:
	var limit := maxf(store.desired_speed[id], MIN_DESIRED_SPEED)
	var ratio := clampf(v / limit, 0.0, 1.0)
	var headway := maxf(store.time_headway[id], 0.0) * lerpf(SAFE_GAP_LOW, SAFE_GAP_HIGH, ratio)
	return STANDSTILL_GAP + v * headway


# @AI:FN <=_accel_for ; speed ceiling of the turn ahead, faded in over the approach
# @AI:WHY v^2 = cap^2 + 2 a d: the car brakes early instead of crawling the whole approach
# @AI:WHY release: the last part of the arc already accelerates out, a full stop after the turn is waste
static func _turn_limit(store: VehicleStore, id: int, lanes: LaneGraph, lane_id: int, v0: float) -> float:
	if lanes == null or lane_id < 0:
		return INF
	# @AI:WHY column reads: run_of / gap_of / turn_cap_of are method calls on the per car path
	# @AI:WHY cached: the per step table replaces the same three lane reads for every car of a lane
	var cap: float = _lane_cap[lane_id] if _lane_cache_ready else lanes.turn_cap[lane_id]
	if cap <= 0.0:
		return INF
	var s := store.s[id]
	var run: float = _lane_run[lane_id] if _lane_cache_ready else (lanes.length[lane_id] - lanes.next_gap[lane_id])
	if s <= run:
		return sqrt(cap * cap + 2.0 * TURN_DECEL * (run - s))
	# @AI:BLOCK tags=turn,release ; inside the junction arc: raise the ceiling back to v0
	var span: float = _lane_span[lane_id] if _lane_cache_ready else maxf(lanes.next_gap[lane_id], MIN_GAP)
	var progress := clampf((s - run) / span, 0.0, 1.0)
	if progress <= TURN_RELEASE_START:
		return cap
	var eased := (progress - TURN_RELEASE_START) / (1.0 - TURN_RELEASE_START)
	return lerpf(cap, v0, eased * eased)


# @AI:BLOCK tags=spill,junction.gate ; the downstream queue seen through the junction mouth
# @AI:FN <=_accel_for ; nearest car on the next lane as (bumper gap, speed), x < 0 when none
# @AI:WHY folded gap: length already includes the junction interior, so it is the true remaining distance
static func _spill_pair(store: VehicleStore, lanes: LaneGraph, lane_id: int, s: float, selected := -1) -> Vector2:
	if lanes == null or lane_id < 0:
		return Vector2(-1.0, 0.0)
	# @AI:WHY the tick front table: the same downstream leader is asked for by every car of this lane
	var front := _lane_next_front[lane_id] if _lane_cache_ready else _front_of(lanes.next_lane[lane_id])
	if selected >= 0:
		front = _front_of(selected)
	if front < 0:
		return Vector2(-1.0, 0.0)
	var ahead := store.s[front]
	if ahead > SPILL_RANGE:
		return Vector2(-1.0, 0.0)
	var gap := lanes.length[lane_id] - s + ahead - VEHICLE_LENGTH
	return Vector2(gap, store.speed[front])


# @AI:BLOCK tags=junction.gate,box ; do not enter the box while the exit lane is backed up
# @AI:FN <=_accel_for ; a wall on the exit face when the downstream entry is occupied and slow
# @AI:WHY committed cars are exempt: a car already in the junction must clear it, not stop inside
# Two-arm transitions can store a queue. Cross-lane following still enforces the gap.
static func _apply_exit_gate(store: VehicleStore, id: int, lanes: LaneGraph, lane_id: int, accel: float) -> float:
	if lanes == null or lane_id < 0:
		return accel
	var front := _lane_next_front[lane_id] if _lane_cache_ready else _front_of(lanes.next_lane[lane_id])
	if store.ramp_next[id] >= 0:
		front = _front_of(store.ramp_next[id])
	if front < 0 or store.s[front] >= EXIT_CLEAR or store.speed[front] > EXIT_CLEAR_SPEED:
		return accel
	var s := store.s[id]
	var run: float = _lane_run[lane_id] if _lane_cache_ready else (lanes.length[lane_id] - lanes.next_gap[lane_id])
	# @AI:WHY past the face, not past run - length: a nose on the face is still blockable, only a car
	# @AI:WHY already inside the junction must be allowed to clear it instead of freezing in the box
	if s >= run:
		return accel
	var nose := run - s - VEHICLE_LENGTH * 0.5
	if nose > BARRIER_RANGE or lanes.arm_count(lanes.exit_node[lane_id]) == 2:
		return accel
	return minf(accel, _brake_for_wall(store.speed[id], nose))


# @AI:FN <=collision_system ; lanes holding at least one car in the cached index, empty before the first tick
static func occupied_lanes(store: VehicleStore) -> Array:
	var cache: Dictionary = _caches.get(int(store.get_instance_id()), {})
	if cache.is_empty():
		return []
	return cache["order"].keys()


# @AI:FN <=collision_system ; ascending s ids of one lane, the same list the leader pass uses
static func lane_slice(store: VehicleStore, lane_id: int) -> PackedInt32Array:
	var cache: Dictionary = _caches.get(int(store.get_instance_id()), {})
	if cache.is_empty():
		return PackedInt32Array()
	return cache["order"].get(lane_id, PackedInt32Array())


# @AI:FN <=_spill_pair, _apply_exit_gate, sim_world ; smallest s car of a lane, -1 when empty
static func front_on(store: VehicleStore, lane_id: int) -> int:
	if lane_id < 0:
		return -1
	var car_ids := lane_slice(store, lane_id)
	if car_ids.is_empty():
		return -1
	return car_ids[0]


# @AI:FN <=change_system ; leader and follower around a station, self excluded
static func neighbors(store: VehicleStore, lane_id: int, s: float, skip_id: int = -1) -> Vector2i:
	var cache: Dictionary = _caches.get(int(store.get_instance_id()), {})
	if cache.is_empty():
		return Vector2i(-1, -1)
	var order: Dictionary = cache["order"]
	var car_ids: PackedInt32Array = order.get(lane_id, PackedInt32Array())
	var count := car_ids.size()
	if count == 0:
		return Vector2i(-1, -1)
	var lo := 0
	var hi := count
	while lo < hi:
		var mid := (lo + hi) >> 1
		if store.s[car_ids[mid]] <= s:
			lo = mid + 1
		else:
			hi = mid
	var leader := car_ids[lo] if lo < count else -1
	var follower := car_ids[lo - 1] if lo > 0 else -1
	if leader == skip_id:
		leader = car_ids[lo + 1] if lo + 1 < count else -1
	if follower == skip_id:
		follower = car_ids[lo - 2] if lo > 1 else -1
	return Vector2i(leader, follower)


# @AI:FN <=tick ; semi-implicit substeps with a frozen accel, so a large dt stays stable
static func _integrate(store: VehicleStore, id: int, accel: float, steps: int, step_duration: float, lane_length: float) -> void:
	var v := store.speed[id]
	var pos := store.s[id]
	for step_index in steps:
		var v_new := maxf(v + accel * step_duration, 0.0)
		# @AI:INVARIANT trapezoid on the speed pair avoids the overshoot of pure Euler
		pos += 0.5 * (v + v_new) * step_duration
		v = v_new
	store.speed[id] = v
	var clamped := maxf(pos, 0.0)
	store.s[id] = clamped if lane_length <= 0.0 else clampf(clamped, 0.0, lane_length)


# @AI:BLOCK tags=noise,ou,ma.idm,hierarchy ; residual process plus the hierarchical driver draw
# @AI:FN <=tick ; OU coefficients, phi = exp(-dt/ell) is the exact Matern-1/2 discretisation
static func _prepare_noise(dt: float, noise_std: float) -> void:
	if _cached_dt == dt and _cached_std == noise_std:
		return
	_cached_dt = dt
	_cached_std = noise_std
	_phi = exp(-dt / NOISE_TAU)
	_sigma_step = noise_std * sqrt(maxf(1.0 - _phi * _phi, 0.0))


# @AI:FN <=tick ; stationary std of eta equals noise_std for every dt
static func _advance_noise(store: VehicleStore, id: int) -> float:
	var eta := store.noise[id] * _phi + _sigma_step * _gauss(id, _step)
	store.noise[id] = eta
	return eta


# @AI:FN =>spawn ; hierarchical draw of v0, T and a, medians follow the row's current values
# @AI:WHY deterministic seed instead of an RNG: the same spawn seed must replay bit-exact
static func sample_driver(store: VehicleStore, id: int, seed: int) -> void:
	if store == null or id < 0 or id >= store.lane.size():
		return
	var v0_base := _positive_or(store.desired_speed, id, HIER_V0_MEDIAN)
	var headway_base := _positive_or(store.time_headway, id, HIER_T_MEDIAN)
	var accel_base := _positive_or(store.accel_max, id, HIER_A_MEDIAN)
	store.desired_speed[id] = clampf(v0_base * exp(HIER_V0_SPREAD * _gauss(seed, 1)), MIN_DESIRED_SPEED, v0_base * 1.5)
	store.time_headway[id] = clampf(headway_base * exp(HIER_T_SPREAD * _gauss(seed, 2)), 0.5, 4.0)
	store.accel_max[id] = clampf(accel_base * exp(HIER_A_SPREAD * _gauss(seed, 3)), 0.5, 4.0)


# @AI:FN <=sample_driver ; row value, median when the column is unset (<= 0)
static func _positive_or(column: PackedFloat32Array, id: int, fallback: float) -> float:
	var value := column[id]
	if value <= 0.0:
		return fallback
	return value


# @AI:FN <=_advance_noise,sample_driver ; table lookup, so the per-frame path has no transcendental call
static func _gauss(a: int, b: int) -> float:
	if _gauss_table.is_empty():
		_build_gauss_table()
	return _gauss_table[int(_hash_unit(a, b) * float(GAUSS_TABLE_SIZE))]


# @AI:FN <=_gauss ; one shot table, unit variance up to the sampling noise of GAUSS_TABLE_SIZE draws
static func _build_gauss_table() -> void:
	_gauss_table.resize(GAUSS_TABLE_SIZE)
	for k in GAUSS_TABLE_SIZE:
		var u1 := maxf(_hash_unit(k, 7919), 0.000001)
		var u2 := _hash_unit(k, 104729)
		_gauss_table[k] = sqrt(-2.0 * log(u1)) * cos(TAU * u2)


# @AI:FN <=_gauss ; uniform in [0,1) from a 32-bit mix, masking keeps every product in int64 range
static func _hash_unit(a: int, b: int) -> float:
	var h := (a * 374761393 + b * 668265263 + 1442695041) & 0xFFFFFFFF
	h = (h ^ (h >> 13)) & 0xFFFFFFFF
	h = (h * 1274126177) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return float((h >> 8) & 0xFFFF) / 65536.0
