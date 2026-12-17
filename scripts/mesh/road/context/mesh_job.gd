class_name MeshJob
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_job|deps=none|callers=road_mesh_builder.gd,job/mesh_pipeline.gd,job/mesh_dispatch.gd,paint/mesh_node_paint.gd|risk=4
#@ai:tags=mesh,job.scope,dirty.set,phase,budget,worker.batch,upload.layer
# @AI:INVARIANT pure record: no function reaches the graph, the caches or a Node
# @AI:INVARIANT packed fields are written by direct member access only: a getter would copy them
# @AI:INVARIANT one job per staged rebuild: collect -> mesh -> upload -> detail, then IDLE
# @AI:WHY kept apart from the context: a job is transient, the context lives as long as the facade

# @AI:VAR staged rebuild: input frames only schedule work; each frame spends a fixed budget
# @AI:VAR MESH dispatches worker batches once and harvests them across frames, never blocks a frame
enum RebuildPhase { IDLE, COLLECT, MESH, PUBLISH, UPLOAD_BASE, CUSTOM, UPLOAD_MARKINGS, DETAIL }

const REBUILD_BUDGET_USEC := 5000
# @AI:VAR spike probe: one line per frame above the threshold names the broken subsystem
const PERF_SPIKE := false
const PERF_SPIKE_USEC := 3000
# @AI:VAR compose budget: the drain resumes per layer, one slice costs a fraction of a chunk
# @AI:SYNC upload/mesh_lod_planner.gd:COMPOSE_BUDGET_USEC ; keep both values equal
const COMPOSE_BUDGET_USEC := 900
const REBUILD_DELAY_MAX := 0.2
const REBUILD_CONTINUOUS_MS := 700
const REBUILD_SLOW_MS := 2000

# @AI:VAR parallel geometry: one task per batch, the main thread merges finished tasks only
const PARALLEL_MIN_ITEMS := 6
const PARALLEL_BATCH_EDGES := 16
const PARALLEL_BATCH_NODES := 4

var phase := RebuildPhase.IDLE
var pending_delay := -1.0
var restart_pending := false
var last_done_ms := 0

# @AI:VAR worker batches of the current job; task_id < 0 marks an inline batch
var tasks: Array[MeshTask] = []
var mesh_dispatched := false
var collect_task_cursor := 0
var merge_task_cursor := 0
var geometry_error := ""

# @AI:VAR rebuild timing: start of the staged job, drives the slow-rebuild warning
var start_ms := 0

# @AI:VAR job scope: all=true rebuilds every id, otherwise only the dirty ids
var all := false
var custom := false
var edges: PackedInt32Array = []
var nodes: PackedInt32Array = []
# @AI:VAR paint-only scope: marking layers of these edges, base parts and node info stay untouched
var paint: PackedInt32Array = []
# @AI:VAR face-node scope: hull, seam paint and zebra of these nodes only, no incident edge sweep
# @AI:SCHEMA fed by dirty.face_nodes, curve edits and transition overrides; _collect_paint_nodes appends
var face_nodes: PackedInt32Array = []
# @AI:VAR decal-only marker: lane arrow and guide edits need the sticker pass only
var decal := false
# @AI:VAR decal scope: empty = every edge, otherwise only these roads rebuild their stickers
var decal_edges: PackedInt32Array = []
# @AI:VAR cached parts the delete queue evicted in this job, 0 on a job without deletions
# @AI:WHY counted: a dropped part cleared its chunks, only a follow-up job uploads that cleanup
var dropped_parts := 0
var deleted_edges := PackedInt32Array()
var deleted_nodes := PackedInt32Array()
var cursor := 0
var info: Dictionary[int, NodeInfo] = {}

# @AI:VAR upload gating: marking layers of this job, a job scope list only
var upload_layers: PackedStringArray = []

# @AI:VAR drag state: the pipeline limits geometry rebuilds to its configured drag interval
var dragging := false


# @AI:FN <=job/mesh_pipeline.gd:_begin_rebuild ; reset every scope list before the dirty set is read
func clear_scope() -> void:
	cursor = 0
	tasks.clear()
	mesh_dispatched = false
	collect_task_cursor = 0
	merge_task_cursor = 0
	geometry_error = ""
	upload_layers.clear()
	edges = PackedInt32Array()
	nodes = PackedInt32Array()
	paint = PackedInt32Array()
	face_nodes = PackedInt32Array()
	dropped_parts = 0
	info = {}


# @AI:FN <=job/mesh_pipeline.gd:_merge_dirty_scope ; dedup face-node scope, a panel member maps to its rep
func has_face_node(nid: int) -> bool:
	return face_nodes.has(nid)


# @AI:FN <=job/mesh_dispatch.gd:_dispatch_mesh ; split the scope into batches, tiny jobs stay inline
func geometry_items() -> int:
	return edges.size() + nodes.size()
