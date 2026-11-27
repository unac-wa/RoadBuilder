class_name CrossingSystem
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.crossing_system|deps=vehicle_store.gd,pedestrian_store.gd,entity_bus.gd|callers=main.gd|risk=3
#@ai:tags=sim,crossing,pedestrian,request,yield
# @AI:SKELETON empty implementation, signature change must sync docs/PLAN_P0_P2.md 4.3
# @AI:INVARIANT stateless static entry, safe to call headless
# @AI:CONSTRAINT no mesh, no Node; must not write stores during the skeleton stage

# @AI:FN <=main.gd per-frame ; TODO crossing request/release arbitration
static func tick(stores: Array, bus: EntityBus, dt: float) -> void:
	pass
