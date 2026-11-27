class_name FollowSystem
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim.follow_system|deps=vehicle_store.gd|callers=main.gd|risk=3
#@ai:tags=sim,follow,vehicle,idm,lane
# @AI:SKELETON empty implementation, signature change must sync docs/PLAN_P0_P2.md 4.3
# @AI:INVARIANT stateless static entry, safe to call headless
# @AI:CONSTRAINT no mesh, no Node; must not write store during the skeleton stage

# @AI:FN <=main.gd per-frame ; TODO IDM acceleration + MOBIL lane change
static func tick(store: VehicleStore, lane_graph: RefCounted, dt: float) -> void:
	pass
