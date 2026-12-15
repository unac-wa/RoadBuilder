class_name SlotGeometry
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=slot_geometry|callers=context/mesh_context.gd,road_mesh_builder.gd|risk=2
#@ai:tags=marking,slot,highlight,geometry
# @AI:INVARIANT valid=false means the slot falls outside the painted band

var valid := false
var offset := 0.0
var width := 0.0
var form := 0
var color := 0
var pattern := 0
