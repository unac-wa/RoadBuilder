class_name EntityBus
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.entity_bus|deps=none|callers=crossing_system.gd,main.gd|risk=2
#@ai:tags=sim,event,bus,queue,crossing
# @AI:SKELETON empty implementation, signature change must sync docs/05_planning/P0-P2细化执行单.md 4.3
# @AI:INVARIANT payload is stored verbatim; the bus never validates or rewrites it
# @AI:INVARIANT drain returns every pending record and leaves the queue empty
# @AI:CONSTRAINT vehicles and pedestrians never share state; cross-class talk goes through this bus

enum Kind {
	CROSSING_REQUEST,
	CROSSING_RELEASE,
	SIGNAL_CHANGED,
	VEHICLE_SPAWN,
	VEHICLE_DESPAWN,
}

# @AI:VAR pending records, consumed once per frame by drain
# @AI:SCHEMA queue[]: kind:int ; payload:Dictionary
var _queue: Array[Dictionary] = []


# @AI:FN <=CrossingSystem,FollowSystem
func push(kind: int, payload: Dictionary) -> void:
	_queue.append({"kind": kind, "payload": payload})


# @AI:FN =>main.gd per-frame consume ; returns and clears
func drain() -> Array[Dictionary]:
	var out: Array[Dictionary] = _queue
	_queue = []
	return out


# @AI:FN =>main.gd ; pending record count
func size() -> int:
	return _queue.size()
