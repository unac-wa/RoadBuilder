class_name EntitySlotStore
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.slot_store|deps=none|callers=vehicle_store.gd,pedestrian_store.gd|risk=3
#@ai:tags=sim,store,slot,pool,column,entity
# @AI:INVARIANT row index is the entity id; released ids are reused via the free slot stack
# @AI:INVARIANT a subclass adds a column only in _push_row and columns()
# @AI:CONSTRAINT no mesh, no Node, no per-entity RefCounted

# @AI:VAR _alive: 1 = occupied row | _free: released ids, LIFO | _live: active count
var _alive := PackedByteArray()
var _free := PackedInt32Array()
var _live := 0


# @AI:FN =>subclasses, systems ; reuses a free slot before growing the columns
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


# @AI:FN <=subclasses, systems ; invalid or already released id is a no-op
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


# @AI:FN <=alloc ; subclass appends its own columns after super._push_row()
func _push_row() -> void:
	_alive.append(0)
