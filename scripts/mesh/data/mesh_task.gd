class_name MeshTask
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_parallel_task|deps=paint_sink.gd|callers=road_mesh_builder.gd|risk=3
#@ai:tags=mesh,worker.thread,batch,result
# @AI:INVARIANT exactly one worker writes a task; the main thread reads it only after completion
# @AI:INVARIANT a task touches no builder field, no Node and no SceneTree
# @AI:VAR task_id < 0 means deferred main-thread execution, dispatched/completed are main-thread only
# @AI:VAR merge_cursor advances after each result; the job cursor advances only after its sink

enum Kind { EDGE, NODE }

var kind := Kind.EDGE
var batch: PackedInt32Array = PackedInt32Array()
var task_id := -1
var dispatched := false
var completed := false
var merge_cursor := 0
# @AI:VAR true = rebuild the marking layers only, the asphalt, sidewalk and median parts stay
var paint_only := false
var sink := PaintSink.new()

# @AI:SCHEMA edge_results[]: eid:int ; curve:CurveSample ; parts:Dictionary[layer -> SurfaceBuilder]
# @AI:SCHEMA edge_results[].paint_only: bool, present only on a paint-only task (merge keeps base parts)
# @AI:VAR a null curve result still carries paint_only: the merge clears the old marking coverage
var edge_results: Array[Dictionary] = []
# @AI:SCHEMA node_results[]: nid:int ; parts:Dictionary ; crosswalks:Dictionary
var node_results: Array[Dictionary] = []


# @AI:FN <=road_mesh_builder._dispatch_mesh
func _init(p_kind: int = Kind.EDGE, p_batch := PackedInt32Array()) -> void:
	kind = p_kind
	batch = p_batch
