extends SceneTree

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_skeleton_selftest|deps=vehicle_store.gd,pedestrian_store.gd,entity_bus.gd,signal_plan.gd,signal_controller.gd,signal_conflict.gd,pedestrian_graph.gd,network_fixture.gd|callers=none|risk=2
#@ai:tags=test,sim,skeleton,store,bus,signal
# @AI:INVARIANT exits 0 only when every assertion passed
# @AI:CONSTRAINT public api only: no private field is read here
# @AI:FN run: godot --headless --path <project> --script res://tests/test_sim_skeleton.gd

const CENTER_NID := 1
const CROSS_ARM_COUNT := 4

var _failures := 0



# @AI:FN engine entry ; runs every case, then quits with the verdict
func _initialize() -> void:
	_test_vehicle_store()
	_test_pedestrian_store()
	_test_entity_bus()
	var plan := _test_signal_plan()
	_test_signal_controller(plan)
	_test_signal_conflict()
	_test_pedestrian_graph()
	_test_systems_idle()
	print("RESULT %s" % ("PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


# @AI:FN <=_initialize ; distinct ids, released id reused, live count
func _test_vehicle_store() -> void:
	var store := VehicleStore.new()
	var first := store.alloc()
	var second := store.alloc()
	_assert(first != second, "vehicle alloc gives distinct ids")
	_assert(store.count() == 2, "vehicle count after two alloc")
	store.release(first)
	_assert(store.count() == 1, "vehicle release drops count")
	_assert(store.alloc() == first, "vehicle alloc reuses the released id")
	_assert(store.count() == 2, "vehicle count restored after reuse")


# @AI:FN <=_initialize ; same slot contract as VehicleStore
func _test_pedestrian_store() -> void:
	var store := PedestrianStore.new()
	var first := store.alloc()
	var second := store.alloc()
	_assert(first != second, "pedestrian alloc gives distinct ids")
	_assert(store.count() == 2, "pedestrian count after two alloc")
	store.release(first)
	_assert(store.count() == 1, "pedestrian release drops count")
	_assert(store.alloc() == first, "pedestrian alloc reuses the released id")
	_assert(store.count() == 2, "pedestrian count restored after reuse")


# @AI:FN <=_initialize ; push then drain returns every record and clears the queue
func _test_entity_bus() -> void:
	var bus := EntityBus.new()
	bus.push(EntityBus.Kind.CROSSING_REQUEST, {"pedestrian": 7, "arm": 2})
	bus.push(EntityBus.Kind.CROSSING_RELEASE, {})
	_assert(bus.size() == 2, "bus queues two records")
	var rows := bus.drain()
	_assert(rows.size() == 2, "bus drain returns two records")
	_assert(bus.size() == 0, "bus queue empty after drain")
	_assert(int(rows[0].get("kind", -1)) == EntityBus.Kind.CROSSING_REQUEST, "bus keeps the kind")
	var payload: Dictionary = rows[0].get("payload", {})
	_assert(int(payload.get("pedestrian", -1)) == 7, "bus keeps the payload verbatim")
	_assert(int(payload.get("arm", -1)) == 2, "bus keeps every payload field")


# @AI:FN <=_initialize ; four cross arms give two phases
func _test_signal_plan() -> SignalPlan:
	var angles := NetworkFixture.angles_of(NetworkFixture.cross(), CENTER_NID)
	_assert(angles.size() == CROSS_ARM_COUNT, "cross centre has four arms")
	var plan := SignalPlan.make_default(CENTER_NID, angles)
	_assert(plan.phases.size() == 2, "cross default plan has two phases")
	_assert(plan.cycle_length() > 0.0, "cycle length positive")
	return plan


# @AI:FN <=_initialize ; set_plan, t=0 green/red split, tick into the yellow window
func _test_signal_controller(plan: SignalPlan) -> void:
	var controller := SignalController.new()
	controller.set_plan(plan)
	_assert(controller.has_plan(plan.node_id), "controller takes the plan")
	var first_phase: Dictionary = plan.phases[0]
	var phase_arms: PackedInt32Array = first_phase.get("arms", PackedInt32Array())
	var live_arm := phase_arms[0]
	var idle_arm := _arm_outside(phase_arms, CROSS_ARM_COUNT)
	_assert(idle_arm >= 0, "one arm stays outside phase 0")
	_assert(controller.state_for(plan.node_id, live_arm) == SignalPlan.State.GREEN, "phase 0 arm is green at t=0")
	_assert(controller.state_for(plan.node_id, idle_arm) == SignalPlan.State.RED, "arm outside phase 0 is red at t=0")
	controller.tick(float(first_phase.get("green", 0.0)) + 0.5)
	_assert(controller.state_for(plan.node_id, live_arm) == SignalPlan.State.YELLOW, "phase 0 arm is yellow after the green window")


# @AI:FN <=_initialize ; every arm in one phase must conflict
func _test_signal_conflict() -> void:
	var angles := NetworkFixture.angles_of(NetworkFixture.cross(), CENTER_NID)
	var all_arms := PackedInt32Array()
	for arm in CROSS_ARM_COUNT:
		all_arms.append(arm)
	var pairs := SignalConflict.phase_conflicts(angles, all_arms)
	_assert(not pairs.is_empty(), "four arms in one phase conflict")


# @AI:FN <=_initialize ; skeleton compile returns an empty graph
func _test_pedestrian_graph() -> void:
	var graph := RoadGraph.new()
	var walk := PedestrianGraph.build(graph)
	_assert(walk != null, "pedestrian graph builds")
	_assert(walk.is_empty(), "skeleton pedestrian graph is empty")
	graph.free()


# @AI:FN <=_initialize ; idle systems never touch the stores
func _test_systems_idle() -> void:
	var vehicles := VehicleStore.new()
	var walkers := PedestrianStore.new()
	vehicles.alloc()
	walkers.alloc()
	var bus := EntityBus.new()
	FollowSystem.tick(vehicles, null, 0.1)
	var crossing := CrossingSystem.new()
	crossing.tick(null, null)
	_assert(vehicles.count() == 1, "follow tick keeps the vehicle count")
	_assert(walkers.count() == 1, "crossing tick keeps the pedestrian count")
	_assert(bus.size() == 0, "crossing tick pushes no event")


# @AI:FN <=_test_signal_controller ; first index in 0 .. arm_count-1 outside the phase
func _arm_outside(arms: PackedInt32Array, arm_count: int) -> int:
	for arm in arm_count:
		if not arms.has(arm):
			return arm
	return -1


# @AI:FN <=_initialize ; assertion sink
func _assert(condition: bool, label: String) -> void:
	if condition:
		print("PASS %s" % label)
		return
	_failures += 1
	print("FAIL %s" % label)
