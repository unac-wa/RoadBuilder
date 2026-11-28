class_name VehicleStore
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.vehicle_store|deps=none|callers=follow_system.gd,crossing_system.gd|risk=3
#@ai:tags=sim,vehicle,column,store,slot,time.headway,accel.max,noise,eta
# @AI:SKELETON empty implementation, signature change must sync docs/PLAN_P0_P2.md 4.3
# @AI:INVARIANT row index is the entity id; released ids are reused via the free slot stack
# @AI:INVARIANT one column per attribute; a new column only touches _push_row and columns()
# @AI:CONSTRAINT no mesh, no Node, no per-entity RefCounted

# @AI:VAR lane: lane id (-1 = unset) | s: metres along lane | speed,desired_speed: m/s | route: route id
var lane := PackedInt32Array()
var s := PackedFloat32Array()
var speed := PackedFloat32Array()
var desired_speed := PackedFloat32Array()
var route := PackedInt32Array()

# @AI:VAR hierarchical IDM: per-driver T_n s | a_n m/s^2 | noise = eta_n m/s^2 residual state
var time_headway := PackedFloat32Array()
var accel_max := PackedFloat32Array()
var noise := PackedFloat32Array()

# @AI:VAR row defaults equal the pooled IDM means, so an untouched row behaves as plain IDM
# @AI:SYNC follow_system.gd:TIME_HEADWAY ; follow_system.gd:ACCEL_MAX
const DEFAULT_TIME_HEADWAY := 1.2
const DEFAULT_ACCEL_MAX := 1.5

# @AI:VAR _alive: 1 = occupied row | _free: released ids, LIFO | _live: active count
var _alive := PackedByteArray()
var _free := PackedInt32Array()
var _live := 0


# @AI:FN =>FollowSystem,CrossingSystem ; reuses a free slot before growing the columns
func alloc() -> int:
	var id := -1
	if _free.is_empty():
		id = _alive.size()
		_push_row()
	else:
		id = _free[_free.size() - 1]
		_free.resize(_free.size() - 1)
	_alive[id] = 1
	_live += 1
	return id


# @AI:FN <=FollowSystem,CrossingSystem ; invalid or already released id is a no-op
# @AI:WHY release, not free: Object already owns free(), an override would be a parse error
func release(id: int) -> void:
	if id < 0 or id >= _alive.size():
		return
	if _alive[id] == 0:
		return
	_alive[id] = 0
	_free.append(id)
	_live -= 1


# @AI:FN =>metrics,HUD ; active entities only
func count() -> int:
	return _live


# @AI:FN =>systems ; name -> Packed*Array, caller reads by name and never by index
func columns() -> Dictionary:
	return {
		"lane": lane,
		"s": s,
		"speed": speed,
		"desired_speed": desired_speed,
		"route": route,
		"time_headway": time_headway,
		"accel_max": accel_max,
		"noise": noise,
	}


# @AI:FN <=alloc ; appends one default row to every column
func _push_row() -> void:
	lane.append(-1)
	s.append(0.0)
	speed.append(0.0)
	desired_speed.append(0.0)
	route.append(-1)
	time_headway.append(DEFAULT_TIME_HEADWAY)
	accel_max.append(DEFAULT_ACCEL_MAX)
	noise.append(0.0)
	_alive.append(0)
