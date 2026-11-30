class_name SeamSpec
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=seam_spec|callers=paint/road_mesh_transition_paint.gd,road_mesh_builder.gd|risk=2
#@ai:tags=seam,transition.marking,anchor,spec

# @AI:INVARIANT f = face fraction in [-1,1]; pair groups the strands of one slot
# @AI:INVARIANT group = slot identity; rows of one double line share it across both faces
# @AI:INVARIANT dash_len <= 0 means solid; color/yellow are mutually exclusive cues
var f := 0.0
var width := 0.0
var color := 0
var dash_len := 0.0
var dash_period := 0.0
var pair := 0
var group := 0
var edge := -1
var slot := 0
var at_a := true
var yellow := false
