class_name CollisionSystem
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.collision_system|deps=vehicle_store.gd,follow_system.gd,lane_graph.gd|callers=sim_world.gd|risk=3
#@ai:tags=sim,collision,overlap,separation,position.correction,jam,evacuation,queue,unstick,spillback
# @AI:IMPL last safety net: after the IDM pass, push overlapping followers back and open a jam
# @AI:IMPL separation is a cascade from the front car backwards, so a moved car is never hit again
# @AI:IMPL jam release only frees the debounce when a lateral escape actually exists
# @AI:INVARIANT only the s, speed, change_cool and stay_bias columns are written
# @AI:INVARIANT no car is pushed below s = 0; the junction gate owns the never overfill rule
# @AI:WHY after the integration: a correction belongs on the result, it must never feed back into IDM
# @AI:CONSTRAINT no mesh, no Node, no file access, no Log dependency (must run under --script)

# @AI:VAR minimum free space between two bumpers of the same lane, metres
const MIN_BUMPER_GAP := 1.0

# @AI:VAR jam: both cars slower than UNSTICK_SPEED and closer than UNSTICK_GAP free each other
const UNSTICK_SPEED := 0.3
const UNSTICK_GAP := 2.5



# @AI:FN <=sim_world step, right after FollowSystem.tick ; corrections applied this step
static func tick(store: VehicleStore, lanes: LaneGraph) -> int:
	if store == null or lanes == null:
		return 0
	var fixed := 0
	for lane_id in FollowSystem.occupied_lanes(store):
		fixed += _separate_lane(store, lanes, lane_id)
	return fixed


# @AI:FN <=tick ; one lane, walked from the frontmost car to the last
# @AI:WHY backwards: the car ahead has already been placed, so the follower is corrected against it
static func _separate_lane(store: VehicleStore, lanes: LaneGraph, lane_id: int) -> int:
	var car_ids := FollowSystem.lane_slice(store, lane_id)
	var fixed := 0
	var front := -1
	for k in range(car_ids.size() - 1, -1, -1):
		var id := car_ids[k]
		if lanes.ramps.has(lanes.exit_node[lane_id]) and lanes.length[lane_id] - store.s[id] < maxf(FollowSystem.VEHICLE_LENGTH * 2.0, lanes.ramps[lanes.exit_node[lane_id]].merge_overlap_m):
			var ahead := FollowSystem.merge_leader(store, lanes, id)
			if ahead >= 0:
				var remaining := lanes.length[store.lane[ahead]] - store.s[ahead]
				var limit := lanes.length[lane_id] - remaining - FollowSystem.VEHICLE_LENGTH - MIN_BUMPER_GAP
				if store.s[id] > limit:
					store.s[id] = maxf(limit, 0.0)
					store.speed[id] = minf(store.speed[id], store.speed[ahead])
					fixed += 1
		if front >= 0:
			var gap := store.s[front] - store.s[id] - FollowSystem.VEHICLE_LENGTH
			if gap < MIN_BUMPER_GAP:
				var want := store.s[front] - FollowSystem.VEHICLE_LENGTH - MIN_BUMPER_GAP
				if want < store.s[id]:
					store.s[id] = maxf(want, 0.0)
					store.speed[id] = minf(store.speed[id], store.speed[front])
					fixed += 1
					gap = MIN_BUMPER_GAP
			# @AI:BLOCK tags=jam,evacuation ; a stopped cluster may spread sideways at once
			if gap < UNSTICK_GAP and store.speed[id] < UNSTICK_SPEED and store.speed[front] < UNSTICK_SPEED:
				if lanes.change_target(lane_id) >= 0:
					store.change_cool[id] = 0.0
					store.stay_bias[id] = 0.0
		front = id
	return fixed
