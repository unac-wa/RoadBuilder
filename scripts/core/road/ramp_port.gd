class_name RampPort
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_port_record|deps=none|callers=ramp_probe.gd,input_build.gd,road_topology.gd,mesh/road/ramp/ramp_plan.gd|risk=3
#@ai:tags=ramp,port,junction,merge,diverge,bidir,mouth,lane.map
# @AI:INVARIANT split_point sits on the old centreline; port_point sits on the old asphalt boundary
# @AI:INVARIANT port_point.y equals split_point.y: branch node keeps the old deck height
# @AI:INVARIANT side is the lateral sign of the endpoint relative to the old centreline

# @AI:VAR ramp direction at the port: traffic enters main, leaves main or both
enum Kind {
	MERGE,
	DIVERGE,
	BIDIR,
}

# @AI:VAR old main road identity: edge id + split station along its a->b curve
var main_edge := -1
var split_station := 0.0
# @AI:VAR old centreline point at split station (y = old deck height)
var split_point := Vector3.ZERO
# @AI:VAR old asphalt boundary point where the branch endpoint snaps (y = old deck height)
var port_point := Vector3.ZERO
# @AI:VAR -1 right, +1 left of old a->b travel
var side := 0
var angle_deg := 0.0
# @AI:VAR ramp kind: MERGE enters main, DIVERGE leaves main, BIDIR lane refined in mesh
var ramp_kind := Kind.MERGE
# 双向口按主路近侧车流记录主方向，连接组仍沿用 MERGE / DIVERGE 两种取值。
var primary_kind := Kind.MERGE

# @AI:VAR endpoint index of the branch edge; -1 = new edge not created yet
var branch_edge_end := -1

# @AI:VAR lane mapping: branch lane -> main lane, direction = Kind
# @AI:SCHEMA lane_map: branch_lane:int ; main_lane:int ; direction:int ; main_lane -1 = new gradient lane
var lane_map: Array[Dictionary] = []

# @AI:VAR geometry helpers read by the mesh layer: old half width, lateral offset, old a->b tangent
var half_width := 0.0
var offset := 0.0
var port_tangent := Vector3.FORWARD
