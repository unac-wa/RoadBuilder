extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=follow_system_selftest|deps=vehicle_store.gd,follow_system.gd|callers=none|risk=2
#@ai:tags=test,sim,follow,idm,lane,free_flow,car_following,substep,isolation,noise,eta,reproducible
# @AI:INVARIANT exits 0 only when every assertion passed
# @AI:CONSTRAINT public api only: no private field is read here
# @AI:FN run: godot --headless --path <project> --script res://tests/test_follow_system.gd

const DT := 0.1
const FREE_FLOW_TICKS := 50
const CAR_FOLLOW_TICKS := 30
const NOISE_TICKS := 600
const BARRIER_TICKS := 250

var _failures := 0


# @AI:INNER fixed stop line provider, mirrors CrossingSystem without a lane table
class FakeBarrier extends RefCounted:
	var line := 100.0
	var hold := 0.5
	var hard_stop := true

	func barrier_for(_lane_id: int) -> float:
		return line

	func hold_gap(_lane_id: int) -> float:
		return hold

	func is_hard(_lane_id: int) -> bool:
		return hard_stop



# @AI:FN engine entry ; runs every case, then quits with the verdict
func _initialize() -> void:
	_test_free_flow()
	_test_car_following()
	_test_guards()
	_test_lane_isolation()
	_test_stochastic()
	_test_lane_index()
	_test_release_stops()
	_test_stop_barrier()
	print("follow system: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; a lone car accelerates towards desired speed and never overshoots it
func _test_free_flow() -> void:
	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = 0
	store.s[id] = 0.0
	store.speed[id] = 0.0
	store.desired_speed[id] = 20.0

	# @AI:VAR monotonic check: s must grow on every tick of a free road
	var monotonic := true
	var previous := store.s[id]
	for _tick in FREE_FLOW_TICKS:
		FollowSystem.tick(store, null, DT, 0.0)
		if store.s[id] <= previous:
			monotonic = false
		previous = store.s[id]

	_assert(store.speed[id] > 0.0, "free flow: speed grew from standstill")
	_assert(store.speed[id] <= 20.5, "free flow: speed capped near desired, got %.3f" % store.speed[id])
	_assert(store.s[id] > 0.0, "free flow: s advanced, got %.3f" % store.s[id])
	_assert(monotonic, "free flow: s is strictly increasing")


# @AI:FN <=_initialize ; a fast follower brakes behind a stopped leader and keeps the gap
func _test_car_following() -> void:
	var store := VehicleStore.new()
	var leader := store.alloc()
	var follower := store.alloc()
	store.lane[leader] = 0
	store.s[leader] = 40.0
	store.speed[leader] = 0.0
	store.desired_speed[leader] = 0.0
	store.lane[follower] = 0
	store.s[follower] = 0.0
	store.speed[follower] = 15.0
	store.desired_speed[follower] = 20.0

	for _tick in CAR_FOLLOW_TICKS:
		FollowSystem.tick(store, null, DT, 0.0)

	var limit := store.s[leader] - FollowSystem.VEHICLE_LENGTH + 0.5
	_assert(store.speed[follower] < 13.0, "car following: speed dropped from 15 to %.3f" % store.speed[follower])
	_assert(store.s[follower] <= limit, "car following: gap kept, s=%.3f limit=%.3f" % [store.s[follower], limit])
	# @AI:VAR desired_speed=0 is floored to 1 m/s, so a leaderless stopped car can only creep
	_assert(store.speed[leader] <= 1.05, "car following: leader crests at the v0 floor, got %.3f" % store.speed[leader])


# @AI:FN <=_initialize ; null store, empty store and dt=0 must be inert
func _test_guards() -> void:
	FollowSystem.tick(null, null, DT, 0.0)

	var empty := VehicleStore.new()
	FollowSystem.tick(empty, null, DT, 0.0)
	_assert(empty.count() == 0 and empty.lane.size() == 0, "guard: empty store untouched")

	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = 0
	store.s[id] = 12.0
	store.speed[id] = 5.0
	store.desired_speed[id] = 20.0
	FollowSystem.tick(store, null, 0.0, 0.0)
	_assert(store.s[id] == 12.0, "guard: dt=0 leaves s untouched, got %.3f" % store.s[id])
	_assert(store.speed[id] == 5.0, "guard: dt=0 leaves speed untouched, got %.3f" % store.speed[id])

	# @AI:VAR a fresh row carries lane = -1, so it must be skipped by the pass
	var unset := VehicleStore.new()
	var idle := unset.alloc()
	unset.s[idle] = 12.0
	unset.speed[idle] = 5.0
	unset.desired_speed[idle] = 20.0
	FollowSystem.tick(unset, null, DT, 0.0)
	_assert(unset.count() == 1, "guard: lane -1 row keeps the count")
	_assert(unset.s[idle] == 12.0, "guard: lane -1 row is not simulated, got %.3f" % unset.s[idle])


# @AI:FN <=_initialize ; same s on two lanes: only the lane with a leader brakes
func _test_lane_isolation() -> void:
	var store := VehicleStore.new()
	var blocked_leader := store.alloc()
	var blocked_follower := store.alloc()
	var lonely := store.alloc()
	store.lane[blocked_leader] = 0
	store.s[blocked_leader] = 10.0
	store.speed[blocked_leader] = 0.0
	store.desired_speed[blocked_leader] = 0.0
	store.lane[blocked_follower] = 0
	store.s[blocked_follower] = 0.0
	store.speed[blocked_follower] = 10.0
	store.desired_speed[blocked_follower] = 20.0
	store.lane[lonely] = 1
	store.s[lonely] = 0.0
	store.speed[lonely] = 10.0
	store.desired_speed[lonely] = 20.0

	for _tick in 10:
		FollowSystem.tick(store, null, DT, 0.0)

	_assert(store.speed[lonely] > 10.0, "isolation: lonely car keeps accelerating, got %.3f" % store.speed[lonely])
	_assert(store.speed[blocked_follower] <= 10.0, "isolation: blocked car did not accelerate, got %.3f" % store.speed[blocked_follower])
	_assert(store.speed[lonely] > store.speed[blocked_follower], "isolation: lane 1 is unaffected by lane 0 leader")
	_assert(store.s[lonely] > store.s[blocked_follower], "isolation: lane 1 advanced further, %.3f vs %.3f" % [store.s[lonely], store.s[blocked_follower]])


# @AI:FN <=_initialize ; MA-IDM residual: zero mean, sigma_k scale, serial correlation, replayable
func _test_stochastic() -> void:
	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = 0
	store.speed[id] = 20.0
	store.desired_speed[id] = 20.0

	FollowSystem.tick(store, null, DT, 0.0)
	_assert(store.noise[id] == 0.0, "noise: noise_std=0 leaves the residual column untouched")

	# @AI:VAR sample the residual process long enough for the OU statistics to settle
	var samples := PackedFloat32Array()
	for _tick in NOISE_TICKS:
		FollowSystem.tick(store, null, DT)
		samples.append(store.noise[id])

	var mean := 0.0
	for value in samples:
		mean += value
	mean /= float(samples.size())

	var variance := 0.0
	var lag := 0.0
	for k in samples.size():
		variance += (samples[k] - mean) * (samples[k] - mean)
		if k > 0:
			lag += (samples[k] - mean) * (samples[k - 1] - mean)
	variance /= float(samples.size())
	var std := sqrt(variance)
	var autocorr := lag / maxf(variance * float(samples.size() - 1), 0.000001)

	_assert(absf(mean) < 0.05, "noise: residual mean near zero, got %.3f" % mean)
	_assert(std > 0.12 and std < 0.30, "noise: residual std near sigma_k, got %.3f" % std)
	_assert(autocorr > 0.7, "noise: residual is serially correlated, lag1=%.3f" % autocorr)

	# @AI:VAR hierarchical draw: same spawn seed must reproduce, and it must off the pooled mean
	var first := VehicleStore.new()
	var second := VehicleStore.new()
	var first_id := first.alloc()
	var second_id := second.alloc()
	first.desired_speed[first_id] = 18.0
	second.desired_speed[second_id] = 18.0
	FollowSystem.sample_driver(first, first_id, 7)
	FollowSystem.sample_driver(second, second_id, 7)
	_assert(is_equal_approx(first.desired_speed[first_id], second.desired_speed[second_id]), "noise: same spawn seed replays v0")
	_assert(is_equal_approx(first.time_headway[first_id], second.time_headway[second_id]), "noise: same spawn seed replays T")
	_assert(is_equal_approx(first.accel_max[first_id], second.accel_max[second_id]), "noise: same spawn seed replays a")
	var drawn := absf(first.time_headway[first_id] - FollowSystem.HIER_T_MEDIAN)
	drawn = maxf(drawn, absf(first.accel_max[first_id] - FollowSystem.HIER_A_MEDIAN))
	_assert(drawn > 0.0001, "noise: driver draw leaves the pooled mean, delta=%.5f" % drawn)


# @AI:FN <=_initialize ; row ids are created out of s order, the lane index must still find the leader
func _test_lane_index() -> void:
	var store := VehicleStore.new()
	var tail := store.alloc()
	var head := store.alloc()
	var middle := store.alloc()
	store.lane[tail] = 0
	store.s[tail] = 0.0
	store.speed[tail] = 12.0
	store.desired_speed[tail] = 15.0
	store.lane[head] = 0
	store.s[head] = 60.0
	store.speed[head] = 0.0
	store.desired_speed[head] = 0.0
	store.lane[middle] = 0
	store.s[middle] = 30.0
	store.speed[middle] = 12.0
	store.desired_speed[middle] = 15.0

	for _tick in 40:
		FollowSystem.tick(store, null, DT, 0.0)

	_assert(store.s[tail] < store.s[middle], "lane index: tail stays behind the middle car")
	_assert(store.s[middle] < store.s[head], "lane index: middle stays behind the parked head")
	_assert(store.speed[middle] < 12.0, "lane index: middle brakes for the head, got %.3f" % store.speed[middle])
	_assert(store.speed[head] <= 1.05, "lane index: parked head only creeps, got %.3f" % store.speed[head])


# @AI:FN <=_initialize ; a released row leaves the lane index and stops moving
func _test_release_stops() -> void:
	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = 0
	store.s[id] = 10.0
	store.speed[id] = 10.0
	store.desired_speed[id] = 20.0
	FollowSystem.tick(store, null, DT, 0.0)

	var moved := store.s[id]
	store.release(id)
	FollowSystem.tick(store, null, DT, 0.0)

	_assert(store.lane[id] == -1, "release: lane cleared on the freed row")
	_assert(store.s[id] == moved, "release: freed row keeps its s, got %.3f" % store.s[id])


# @AI:FN <=_initialize ; a red light parks the nose in the random band behind the painted line
func _test_stop_barrier() -> void:
	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = 0
	store.s[id] = 0.0
	store.speed[id] = 15.0
	store.desired_speed[id] = 20.0
	var barrier := FakeBarrier.new()
	var crossed := false
	for _tick in BARRIER_TICKS:
		FollowSystem.tick(store, null, DT, 0.0, barrier)
		if store.s[id] + FollowSystem.VEHICLE_LENGTH * 0.5 > barrier.line:
			crossed = true
	var nose := barrier.line - (store.s[id] + FollowSystem.VEHICLE_LENGTH * 0.5)
	_assert(not crossed, "barrier: the nose never crosses the stop line")
	_assert(nose >= 0.1 and nose <= 1.0, "barrier: parks in the random band, nose gap=%.2f" % nose)
	_assert(store.speed[id] < 0.1, "barrier: the car comes to rest, v=%.3f" % store.speed[id])

	# @AI:VAR a car past the line is already inside the junction, so it must clear it
	var inside := VehicleStore.new()
	var clear_id := inside.alloc()
	inside.lane[clear_id] = 0
	inside.s[clear_id] = barrier.line + 1.0
	inside.speed[clear_id] = 10.0
	inside.desired_speed[clear_id] = 20.0
	FollowSystem.tick(inside, null, DT, 0.0, barrier)
	_assert(inside.speed[clear_id] > 10.0, "barrier: a car past the line keeps going, v=%.3f" % inside.speed[clear_id])


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, label: String) -> void:
	if condition:
		print("PASS %s" % label)
		return
	_failures += 1
	print("FAIL: %s" % label)
