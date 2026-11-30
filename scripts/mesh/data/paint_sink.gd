class_name PaintSink
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_paint_sink|deps=none|callers=mesh_task.gd,road_mesh_builder.gd,road_mesh_junction.gd,paint/road_mesh_anchor_store.gd,paint/road_mesh_crosswalk.gd,paint/road_mesh_transition_paint.gd|risk=3
#@ai:tags=mesh,paint.cache,thread,worker.local
# @AI:INVARIANT one sink per worker task: it must never be shared across threads
# @AI:WHY collect here: the pick caches are builder fields, a worker may not write them directly

# @AI:SCHEMA anchors: nid:int -> Array[Array[anchor]] ; group 0 = start face, 1 = end face
var anchors: Dictionary[int, Array] = {}
# @AI:SCHEMA transition_paints[]: node ; edge_a ; slot_a ; edge_b ; slot_b ; points ; width ; dashed
var transition_paints: Array[Dictionary] = []
# @AI:SCHEMA crosswalk_paints[]: node ; edge ; slot ; center ; dir ; lat ; half ; length
var crosswalk_paints: Array[Dictionary] = []
