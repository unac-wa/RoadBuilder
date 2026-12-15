class_name PaintMark
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=paint_mark|callers=road_mesh_builder.gd,main_ui.gd,main_base.gd,main.gd|risk=3
#@ai:tags=paint,pick,hover,popup,identity

# @AI:INVARIANT kind selects which ids are valid; unused ids stay at their sentinel
enum Kind { NONE, EDGE, CROSSWALK, TRANSITION, CUSTOM }

var kind := Kind.NONE
var edge := -1
var slot := 0
var node := -1
var edge_a := -1
var slot_a := 0
var edge_b := -1
var slot_b := 0
var id := -1
var distance := INF
