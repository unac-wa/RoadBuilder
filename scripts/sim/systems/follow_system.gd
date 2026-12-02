class_name FollowSystem
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.follow_system|deps=vehicle_store.gd|callers=main.gd|risk=3
#@ai:tags=sim,follow,vehicle,idm,lane,car_following,gap,leader,bucket,semi_implicit,noise,eta,ou,ma.idm,bayesian,calibration,hierarchy
# @AI:IMPL IDM car following: keep one s-sorted id list per lane, compute every acceleration,
# @AI:IMPL then integrate, so a leader is always read from the pre-integration state.
# @AI:IMPL stochastic term: MA-IDM residual eta on top of IDM, Ornstein-Uhlenbeck state per car.
# @AI:INVARIANT two-phase update: the result never depends on row id order
# @AI:INVARIANT the per-lane id list is cached per store, compacted and insertion-sorted, never rebuilt
# @AI:INVARIANT static entry with an internal per-store index, safe to call headless
# @AI:INVARIANT only the s, speed and noise columns are written; lane, route, T, a, v0 are inputs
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

# @AI:VAR floor values: gap, desired speed and a are divisors, so none may reach zero
const MIN_GAP := 0.1
const MIN_DESIRED_SPEED := 1.0
const MIN_ACCEL := 0.1

# @AI:VAR hard brake limit keeps one frame from producing a teleporting stop
const BRAKE_MAX := 9.0

# @AI:VAR stop line barrier: a standing wall at the light, only worth checking inside this range
# @AI:VAR yellow dilemma: a car that cannot stop at this decel keeps going instead of locking up
# @AI:VAR settle window: close and slow enough, brake fully so the creep stops inside the band
const BARRIER_RANGE := 80.0
const BARRIER_YELLOW_DECEL := 2.0
const BARRIER_SETTLE_GAP := 0.2
const BARRIER_SETTLE_SPEED := 0.3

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
const HIER_A_MEDIAN := 1.5

# @AI:VAR noise step counter: salt for the hash gaussian, keeps a replay bit-exact without an RNG
static var _step := 0

# @AI:VAR frame scratch buffers, reused across stores; both are resized to the row count per tick
static var _active := PackedByteArray()
static var _accel := PackedFloat32Array()

# @AI:VAR per-store lane index: instance id -> {owner, order, member}; weakref drops recycled stores
static var _caches: Dictionary[int, Dictionary] = {}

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
static func tick(store: VehicleStore, lane_graph: RefCounted, dt: float, noise_std: float = NOISE_STD, barriers: RefCounted = null) -> void:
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

	_active.resize(rows)
	_active.fill(0)
	for id in rows:
		if store.lane[id] >= 0:
			_active[id] = 1

	for lane in order.keys():
		var arr: PackedInt32Array = order[lane]
		var write := 0
		for read in arr.size():
			var id := arr[read]
			# @AI:WHY check the lane too: an id may be recycled by another store in the same frame slot
			if _active[id] == 1 and store.lane[id] == lane:
				arr[write] = id
				member[id] = lane + 1
				write += 1
			elif member[id] == lane + 1:
				member[id] = 0
		arr.resize(write)
		if write == 0:
			order.erase(lane)
		else:
			order[lane] = arr

	for id in rows:
		if _active[id] == 0:
			continue
		var lane := store.lane[id]
		if member[id] == lane + 1:
			continue
		# @AI:INVARIANT ascending s inside a lane, so index k+1 is the nearest car ahead
		var arr: PackedInt32Array = order.get(lane, PackedInt32Array())
		var pos := arr.size()
		while pos > 0 and store.s[arr[pos - 1]] > store.s[id]:
			pos -= 1
		arr.insert(pos, id)
		order[lane] = arr
		member[id] = lane + 1
	cache["member"] = member

	# @AI:BLOCK tags=idm,accel_pass ; every leader reads the state before any integration
	_accel.resize(rows)
	for lane in order:
		var arr: PackedInt32Array = order[lane]
		var last := arr.size() - 1
		for k in arr.size():
			var id := arr[k]
			var leader := -1
			if k < last:
				leader = arr[k + 1]
			var accel := _accel_for(store, id, leader, barriers, lane)
			# @AI:WHY residual on top of IDM: a deterministic chain never seeds a stop-and-go wave
			if has_noise:
				accel = clampf(accel + _advance_noise(store, id), -BRAKE_MAX, maxf(store.accel_max[id], ACCEL_MAX) + NOISE_STD)
			_accel[id] = accel

	for lane in order:
		var arr: PackedInt32Array = order[lane]
		for id in arr:
			_integrate(store, id, _accel[id], dt, lane_graph, lane)

	_step += 1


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
static func _accel_for(store: VehicleStore, id: int, leader: int, barriers: RefCounted, lane_id: int) -> float:
	var v := store.speed[id]
	var v0 := maxf(store.desired_speed[id], MIN_DESIRED_SPEED)
	var a_max := maxf(store.accel_max[id], MIN_ACCEL)
	var free_term := 1.0 - pow(v / v0, ACCEL_EXPONENT)
	var accel := a_max * free_term
	if leader >= 0:
		var gap := store.s[leader] - store.s[id] - VEHICLE_LENGTH
		accel = _idm_pair(store, id, gap, store.speed[leader], a_max, free_term)
	accel = _apply_barrier(store, id, lane_id, barriers, accel)
	return clampf(accel, -BRAKE_MAX, a_max)


# @AI:FN <=change_system, integration tests ; acceleration with a hypothetical gap and leader speed
static func accel_gap(store: VehicleStore, id: int, gap: float, leader_speed: float) -> float:
	var v0 := maxf(store.desired_speed[id], MIN_DESIRED_SPEED)
	var a_max := maxf(store.accel_max[id], MIN_ACCEL)
	var free_term := 1.0 - pow(store.speed[id] / v0, ACCEL_EXPONENT)
	return clampf(_idm_pair(store, id, gap, leader_speed, a_max, free_term), -BRAKE_MAX, a_max)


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
	return a_max * (free_term - pow(s_star / maxf(gap, MIN_GAP), 2.0))


# @AI:FN <=_accel_for ; a red or yellow stop line is a wall in front of the bumper
# @AI:WHY nose distance: s is the body centre, so the painted line blocks s + half length
# @AI:WHY v^2 / 2g instead of an IDM pair: the pair term always leaves a 2 m standstill gap
# @AI:WHY past the line means already inside the junction, so the car must clear it
static func _apply_barrier(store: VehicleStore, id: int, lane_id: int, barriers: RefCounted, accel: float) -> float:
	if barriers == null:
		return accel
	var line: float = barriers.barrier_for(lane_id)
	if line < 0.0:
		return accel
	var v := store.speed[id]
	var nose := line - store.s[id] - VEHICLE_LENGTH * 0.5
	if nose < 0.0 or nose > BARRIER_RANGE:
		return accel
	if not barriers.is_hard(lane_id) and nose < v * v / (2.0 * BARRIER_YELLOW_DECEL):
		return accel
	var hold: float = barriers.hold_gap(lane_id)
	var gap := nose - hold
	if gap <= BARRIER_SETTLE_GAP and v <= BARRIER_SETTLE_SPEED:
		return minf(accel, -BRAKE_MAX)
	# @AI:INVARIANT v^2 / 2g touches zero exactly at the hold point, so the car never crosses it
	return minf(accel, maxf(-v * v / (2.0 * maxf(gap, MIN_GAP)), -BRAKE_MAX))


# @AI:FN <=change_system ; leader and follower around a station, self excluded
static func neighbors(store: VehicleStore, lane_id: int, s: float, skip_id: int = -1) -> Vector2i:
	var cache: Dictionary = _caches.get(int(store.get_instance_id()), {})
	if cache.is_empty():
		return Vector2i(-1, -1)
	var order: Dictionary = cache["order"]
	var arr: PackedInt32Array = order.get(lane_id, PackedInt32Array())
	var count := arr.size()
	if count == 0:
		return Vector2i(-1, -1)
	var lo := 0
	var hi := count
	while lo < hi:
		var mid := (lo + hi) >> 1
		if store.s[arr[mid]] <= s:
			lo = mid + 1
		else:
			hi = mid
	var leader := arr[lo] if lo < count else -1
	var follower := arr[lo - 1] if lo > 0 else -1
	if leader == skip_id:
		leader = arr[lo + 1] if lo + 1 < count else -1
	if follower == skip_id:
		follower = arr[lo - 2] if lo > 1 else -1
	return Vector2i(leader, follower)


# @AI:FN <=tick ; semi-implicit substeps with a frozen accel, so a large dt stays stable
static func _integrate(store: VehicleStore, id: int, accel: float, dt: float, lane_graph: RefCounted, lane_id: int) -> void:
	var steps := ceili(dt / MAX_STEP)
	var h := dt / float(steps)
	var v := store.speed[id]
	var pos := store.s[id]
	for step_index in steps:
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
