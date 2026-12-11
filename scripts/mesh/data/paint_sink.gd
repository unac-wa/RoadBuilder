class_name PaintSink
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_paint_sink|deps=none|callers=mesh_task.gd,road_mesh_builder.gd,road_mesh_junction.gd,junction/road_mesh_junction_design.gd,paint/road_mesh_anchor_store.gd,paint/road_mesh_crosswalk.gd,paint/road_mesh_transition_paint.gd|risk=3
#@ai:tags=mesh,paint.cache,thread,worker.local,junction.design,guide.line
# @AI:INVARIANT one sink per worker task: it must never be shared across threads
# @AI:WHY collect here: the pick caches are builder fields, a worker may not write them directly

# @AI:SCHEMA anchors: nid:int -> Array[Array[anchor]] ; group 0 = start face, 1 = end face
var anchors: Dictionary[int, Array] = {}
# @AI:SCHEMA transition_paints[]: node ; edge_a ; slot_a ; edge_b ; slot_b ; points ; width ; dashed
var transition_paints: Array[Dictionary] = []
# @AI:SCHEMA crosswalk_paints[]: node ; edge ; slot ; center ; dir ; lat ; half ; length
var crosswalk_paints: Array[Dictionary] = []
# @AI:SCHEMA guide_points: junction rep:int -> Array[Dictionary{edge:int, lane:int, pos:Vector3, dir:Vector3, in:bool}]
# @AI:VAR lane link endpoints (in=true 进口, false 出口), written by the workers, merged on the main thread
# @AI:WHY rep key: a hull-less merged group collects every member arm under its rep
var guide_points: Dictionary[int, Array] = {}
