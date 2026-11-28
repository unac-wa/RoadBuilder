extends SceneTree

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=follow_system_selftest|deps=vehicle_store.gd,follow_system.gd|callers=none|risk=2
#@ai:tags=test,sim,follow,idm,lane,free_flow,car_following,substep,isolation
# @AI:INVARIANT exits 0 only when every assertion passed
# @AI:CONSTRAINT public api only: no private field is read here
# @AI:FN run: godot --headless --path <project> --script res://tests/test_follow_system.gd

const DT := 0.1
const FREE_FLOW_TICKS := 50
const CAR_FOLLOW_TICKS := 30

var _failures := 0



# @AI:FN engine entry ; runs every case, then quits with the verdict
func _initialize() -> void:
	_test_free_flow()
	_test_car_following()
	_test_guards()
	_test_lane_isolation()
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
		FollowSystem.tick(store, null, DT)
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
		FollowSystem.tick(store, null, DT)

	var limit := store.s[leader] - FollowSystem.VEHICLE_LENGTH + 0.5
	_assert(store.speed[follower] < 13.0, "car following: speed dropped from 15 to %.3f" % store.speed[follower])
	_assert(store.s[follower] <= limit, "car following: gap kept, s=%.3f limit=%.3f" % [store.s[follower], limit])
	# @AI:VAR desired_speed=0 is floored to 1 m/s, so a leaderless stopped car can only creep
	_assert(store.speed[leader] <= 1.05, "car following: leader crests at the v0 floor, got %.3f" % store.speed[leader])


# @AI:FN <=_initialize ; null store, empty store and dt=0 must be inert
func _test_guards() -> void:
	FollowSystem.tick(null, null, DT)

	var empty := VehicleStore.new()
	FollowSystem.tick(empty, null, DT)
	_assert(empty.count() == 0 and empty.lane.size() == 0, "guard: empty store untouched")

	var store := VehicleStore.new()
	var id := store.alloc()
	store.lane[id] = 0
	store.s[id] = 12.0
	store.speed[id] = 5.0
	store.desired_speed[id] = 20.0
	FollowSystem.tick(store, null, 0.0)
	_assert(store.s[id] == 12.0, "guard: dt=0 leaves s untouched, got %.3f" % store.s[id])
	_assert(store.speed[id] == 5.0, "guard: dt=0 leaves speed untouched, got %.3f" % store.speed[id])

	# @AI:VAR a fresh row carries lane = -1, so it must be skipped by the pass
	var unset := VehicleStore.new()
	var idle := unset.alloc()
	unset.s[idle] = 12.0
	unset.speed[idle] = 5.0
	unset.desired_speed[idle] = 20.0
	FollowSystem.tick(unset, null, DT)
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
		FollowSystem.tick(store, null, DT)

	_assert(store.speed[lonely] > 10.0, "isolation: lonely car keeps accelerating, got %.3f" % store.speed[lonely])
	_assert(store.speed[blocked_follower] <= 10.0, "isolation: blocked car did not accelerate, got %.3f" % store.speed[blocked_follower])
	_assert(store.speed[lonely] > store.speed[blocked_follower], "isolation: lane 1 is unaffected by lane 0 leader")
	_assert(store.s[lonely] > store.s[blocked_follower], "isolation: lane 1 advanced further, %.3f vs %.3f" % [store.s[lonely], store.s[blocked_follower]])


# @AI:FN <=tests ; assertion sink
func _assert(condition: bool, label: String) -> void:
	if condition:
		print("PASS %s" % label)
		return
	_failures += 1
	print("FAIL: %s" % label)
