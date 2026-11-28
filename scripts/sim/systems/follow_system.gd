class_name FollowSystem
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.follow_system|deps=vehicle_store.gd|callers=main.gd|risk=3
#@ai:tags=sim,follow,vehicle,idm,lane,car_following,gap,leader,bucket,semi_implicit,noise,eta,ou,ma.idm,bayesian,calibration,hierarchy
# @AI:IMPL IDM car following: bucket rows per lane, sort each lane by s, give every car an
# @AI:IMPL acceleration (free term + leader interaction term) and integrate it in substeps.
# @AI:IMPL stochastic term: MA-IDM residual eta on top of IDM, Ornstein-Uhlenbeck state per car.
# @AI:INVARIANT stateless static entry, safe to call headless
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

# @AI:VAR cached OU coefficients: exp and sqrt are recomputed only when dt or sigma changes
static var _cached_dt := -1.0
static var _cached_std := -1.0
static var _phi := 0.0
static var _sigma_step := 0.0



# @AI:FN <=main.gd per-frame ; one IDM pass over every vehicle that sits on a lane
# @AI:FN noise_std = 0 falls back to the deterministic IDM, which is the ablation baseline
static func tick(store: VehicleStore, lane_graph: RefCounted, dt: float, noise_std: float = NOISE_STD) -> void:
	if store == null or dt <= 0.0:
		return

	# @AI:BLOCK tags=idm,lane_bucket ; every column grows together, so the lane row count bounds all ids
	var rows := store.lane.size()
	if rows == 0:
		return

	var has_noise := noise_std > 0.0
	if has_noise:
		_prepare_noise(dt, noise_std)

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
		var s_a := store.s[a]
		var s_b := store.s[b]
		if s_a == s_b:
			return a < b
		return s_a < s_b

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
			# @AI:WHY residual on top of IDM: a deterministic chain never seeds a stop-and-go wave
			if has_noise:
				accel = clampf(accel + _advance_noise(store, id), -BRAKE_MAX, maxf(store.accel_max[id], ACCEL_MAX) + NOISE_STD)
			_integrate(store, id, accel, dt, lane_graph, lane_key)

	_step += 1


# @AI:FN <=tick ; IDM acceleration, leader < 0 means free road
# @AI:INVARIANT T_n and a_n come from the row, so heterogeneous drivers need no extra pass
static func _accel_for(store: VehicleStore, id: int, leader: int) -> float:
	var v := store.speed[id]
	var v0 := maxf(store.desired_speed[id], MIN_DESIRED_SPEED)
	var a_max := maxf(store.accel_max[id], MIN_ACCEL)
	var free_term := 1.0 - pow(v / v0, ACCEL_EXPONENT)
	if leader < 0:
		return clampf(a_max * free_term, -BRAKE_MAX, a_max)

	# @AI:INVARIANT gap is free space between bumpers, dv positive means closing in
	var gap := store.s[leader] - store.s[id] - VEHICLE_LENGTH
	var dv := v - store.speed[leader]
	var headway := maxf(store.time_headway[id], 0.0)
	var closing := v * headway + v * dv / (2.0 * sqrt(a_max * BRAKE_COMFORT))
	var s_star := STANDSTILL_GAP + maxf(0.0, closing)
	var accel := a_max * (free_term - pow(s_star / maxf(gap, MIN_GAP), 2.0))
	return clampf(accel, -BRAKE_MAX, a_max)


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


# @AI:FN <=_advance_noise,sample_driver ; Box-Muller on an integer hash, no global RNG state
static func _gauss(a: int, b: int) -> float:
	var u1 := maxf(_hash_unit(a, b), 0.000001)
	var u2 := _hash_unit(a, b + 15551)
	return sqrt(-2.0 * log(u1)) * cos(TAU * u2)


# @AI:FN <=_gauss ; uniform in [0,1) from a 32-bit mix, masking keeps every product in int64 range
static func _hash_unit(a: int, b: int) -> float:
	var h := (a * 374761393 + b * 668265263 + 1442695041) & 0xFFFFFFFF
	h = (h ^ (h >> 13)) & 0xFFFFFFFF
	h = (h * 1274126177) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return float((h >> 8) & 0xFFFF) / 65536.0
