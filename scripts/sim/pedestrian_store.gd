class_name PedestrianStore
extends EntitySlotStore

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.pedestrian_store|deps=entity_slot_store.gd|callers=crossing_system.gd|risk=3
#@ai:tags=sim,pedestrian,column,store,slot
# @AI:SKELETON empty implementation, signature change must sync docs/05_planning/P0-P2细化执行单.md 4.3
# @AI:INVARIANT row index is the entity id; released ids are reused via the free slot stack
# @AI:INVARIANT one column per attribute; a new column only touches _push_row and columns()
# @AI:CONSTRAINT no mesh, no Node, no per-entity RefCounted

# @AI:VAR path: sidewalk path id (-1 = unset) | s: metres along path | speed: m/s | state: pedestrian state id
var path := PackedInt32Array()
var s := PackedFloat32Array()
var speed := PackedFloat32Array()
var state := PackedInt32Array()


# @AI:FN =>crossing_system.gd ; name -> Packed*Array, caller reads by name and never by index
func columns() -> Dictionary:
	return {
		"path": path,
		"s": s,
		"speed": speed,
		"state": state,
	}


# @AI:FN <=EntitySlotStore.alloc ; appends one default row to every column
func _push_row() -> void:
	super._push_row()
	path.append(-1)
	s.append(0.0)
	speed.append(0.0)
	state.append(0)
