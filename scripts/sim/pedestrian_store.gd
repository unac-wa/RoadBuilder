class_name PedestrianStore
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.pedestrian_store|deps=none|callers=crossing_system.gd|risk=3
#@ai:tags=sim,pedestrian,column,store,slot
# @AI:SKELETON empty implementation, signature change must sync docs/PLAN_P0_P2.md 4.3
# @AI:INVARIANT row index is the entity id; released ids are reused via the free slot stack
# @AI:INVARIANT one column per attribute; a new column only touches _push_row and columns()
# @AI:CONSTRAINT no mesh, no Node, no per-entity RefCounted

# @AI:VAR path: sidewalk path id (-1 = unset) | s: metres along path | speed: m/s | state: pedestrian state id
var path := PackedInt32Array()
var s := PackedFloat32Array()
var speed := PackedFloat32Array()
var state := PackedInt32Array()

# @AI:VAR _alive: 1 = occupied row | _free: released ids, LIFO | _live: active count
var _alive := PackedByteArray()
var _free := PackedInt32Array()
var _live := 0


# @AI:FN =>CrossingSystem ; reuses a free slot before growing the columns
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


# @AI:FN <=CrossingSystem ; invalid or already released id is a no-op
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
		"path": path,
		"s": s,
		"speed": speed,
		"state": state,
	}


# @AI:FN <=alloc ; appends one default row to every column
func _push_row() -> void:
	path.append(-1)
	s.append(0.0)
	speed.append(0.0)
	state.append(0)
	_alive.append(0)
