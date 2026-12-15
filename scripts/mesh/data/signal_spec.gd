class_name SignalSpec
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=traffic_signal_spec|deps=none|callers=road_mesh_builder.gd,traffic_light_system.gd|risk=2
#@ai:tags=traffic,signal,spec,phase
# @AI:INVARIANT identity = (node_id, edge_id, phase); rebuild reuses units with equal identity

# @AI:VAR identity: junction node, source edge, phase group (0 or 1)
var node_id := -1
var edge_id := -1
var phase := 0

# @AI:VAR placement frame: node pos, outward dir, trims and widths
var pos := Vector3.ZERO
var dir := Vector3.ZERO
var half_width := 0.0
var sidewalk := 0.0
var trim := 0.0
