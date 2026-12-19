class_name VehicleStore
extends EntitySlotStore

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.vehicle_store|deps=entity_slot_store.gd|callers=follow_system.gd,crossing_system.gd|risk=3
#@ai:tags=sim,vehicle,column,store,slot,time.headway,accel.max,noise,eta
# @AI:SKELETON empty implementation, signature change must sync docs/05_planning/P0-P2细化执行单.md 4.3
# @AI:INVARIANT row index is the entity id; released ids are reused via the free slot stack
# @AI:INVARIANT release() resets lane to -1, so lane >= 0 alone means live and simulated
# @AI:INVARIANT one column per attribute; a new column only touches _push_row and columns()
# @AI:CONSTRAINT no mesh, no Node, no per-entity RefCounted

# @AI:VAR lane: lane id (-1 = unset) | s: metres along lane | speed,desired_speed: m/s | route: route id
var lane := PackedInt32Array()
var s := PackedFloat32Array()
var speed := PackedFloat32Array()
var desired_speed := PackedFloat32Array()
var route := PackedInt32Array()

# @AI:VAR routing progress: index of the current edge inside the route, -1 = no route
# @AI:VAR lane change cooldown: seconds left before this car may change again
# @AI:VAR lane change debounce: extra threshold on the current lane, m/s^2, decays to 0
# @AI:VAR manoeuvre: seconds left of the lateral blend, the speed cap is lowered while it runs
var route_pos := PackedInt32Array()
# 匝道口共享车道上按路线选择的出口。-1 沿用车道默认直行。
var ramp_next := PackedInt32Array()
var change_cool := PackedFloat32Array()
var stay_bias := PackedFloat32Array()
var manoeuvre := PackedFloat32Array()

# The lane whose signal admitted this vehicle beyond its original stop line.
var signal_pass_lane := PackedInt32Array()

# @AI:VAR hierarchical IDM: per-driver T_n s | a_n m/s^2 | noise = eta_n m/s^2 residual state
var time_headway := PackedFloat32Array()
var accel_max := PackedFloat32Array()
var noise := PackedFloat32Array()

# @AI:VAR row defaults equal the pooled IDM means, so an untouched row behaves as plain IDM
# @AI:SYNC follow_system.gd:TIME_HEADWAY ; follow_system.gd:ACCEL_MAX
const DEFAULT_TIME_HEADWAY := 1.2
const DEFAULT_ACCEL_MAX := 2.5


# @AI:FN =>systems ; name -> Packed*Array, caller reads by name and never by index
func columns() -> Dictionary:
	return {
		"lane": lane,
		"s": s,
		"speed": speed,
		"desired_speed": desired_speed,
		"route": route,
		"route_pos": route_pos,
		"ramp_next": ramp_next,
		"change_cool": change_cool,
		"stay_bias": stay_bias,
		"manoeuvre": manoeuvre,
		"signal_pass_lane": signal_pass_lane,
		"time_headway": time_headway,
		"accel_max": accel_max,
		"noise": noise,
	}


# @AI:FN <=FollowSystem,CrossingSystem ; clears the lane and residual so a freed row stops simulating
# @AI:WHY override instead of a base hook: only this store knows which columns carry liveness
func release(id: int) -> void:
	if id < 0 or id >= _alive.size() or _alive[id] == 0:
		return
	super.release(id)
	lane[id] = -1
	noise[id] = 0.0
	route[id] = -1
	route_pos[id] = -1
	ramp_next[id] = -1
	change_cool[id] = 0.0
	stay_bias[id] = 0.0
	manoeuvre[id] = 0.0
	signal_pass_lane[id] = -1


# @AI:FN <=EntitySlotStore.alloc ; appends one default row to every column
func _push_row() -> void:
	super._push_row()
	lane.append(-1)
	s.append(0.0)
	speed.append(0.0)
	desired_speed.append(0.0)
	route.append(-1)
	route_pos.append(-1)
	ramp_next.append(-1)
	change_cool.append(0.0)
	stay_bias.append(0.0)
	manoeuvre.append(0.0)
	signal_pass_lane.append(-1)
	time_headway.append(DEFAULT_TIME_HEADWAY)
	accel_max.append(DEFAULT_ACCEL_MAX)
	noise.append(0.0)
