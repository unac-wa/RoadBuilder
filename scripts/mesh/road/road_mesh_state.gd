class_name RoadMeshState
extends RoadMeshJunctionDesign

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_state|extends=junction/road_mesh_junction_design.gd|deps=cache/mesh_part_cache.gd,cache/mesh_node_info_cache.gd,cache/mesh_sector_index.gd,upload/mesh_sector_publisher.gd,upload/mesh_lod_planner.gd,sector_grid.gd,sector_lod.gd|next=road_mesh_node_info.gd|risk=5
#@ai:tags=mesh,state,job.scope,lod,sector,layer,part.cache,upload,compose
# @AI:INVARIANT pure data: constants, tables and flags only, no function body lives here
# @AI:INVARIANT higher layers read and write these fields, never the reverse
# @AI:FN <=_finish_rebuild ; one emit per completed staged job, after caches and selection settle
# @AI:SIG emit=_finish_rebuild ; connect=road_area_builder.gd:setup,sidewalk_prop_builder.gd:_on_road_rebuilt,tests/test_mesh_hash.gd:_ready
signal mesh_rebuilt

# @AI:VAR shared state parts: every layer above this file reads and writes them, composition only
# @AI:SCHEMA parts: eid/nid -> (layer:String -> SurfaceBuilder) ; info_cache: nid -> NodeInfo ; sector_index: chunk plan
var parts := MeshPartCache.new()
var info_cache := MeshNodeInfoCache.new()
var sector_index := MeshSectorIndex.new()
# @AI:VAR flow parts: resumable upload and the visible chunk plan, wired by road_mesh_builder.setup
# @AI:SCHEMA publisher: sector layers + dirty layers ; planner: viewport + plan + compose queue
var publisher := MeshSectorPublisher.new()
var planner := MeshLodPlanner.new()


# @AI:BLOCK tags=rebuild,layer,staged,parallel
# @AI:VAR staged rebuild: input frames only schedule work; each frame spends a fixed budget
# @AI:VAR MESH dispatches worker batches once and harvests them across frames, never blocks a frame
enum RebuildPhase { IDLE, COLLECT, MESH, UPLOAD_BASE, CUSTOM, UPLOAD_MARKINGS, DETAIL }

const REBUILD_BUDGET_USEC := 5000
# @AI:VAR 尖峰探针: 本节点单帧超过阈值就打印一行, 用于定位卡顿来源
const PERF_SPIKE := false
const PERF_SPIKE_USEC := 3000
# @AI:VAR compose 与 overlay 的每帧预算: 相机移动时它们每帧都在跑, 共用 5ms 会把帧预算吃满
# @AI:WHY 900: the drain now resumes per layer, so a slice costs a fraction of a chunk
# @AI:SYNC upload/mesh_lod_planner.gd:COMPOSE_BUDGET_USEC ; keep both values equal
const COMPOSE_BUDGET_USEC := 900
const REBUILD_DELAY_MAX := 0.2
const REBUILD_CONTINUOUS_MS := 700
const REBUILD_SLOW_MS := 2000

# @AI:VAR parallel geometry: one task per batch, the main thread merges finished tasks only
const PARALLEL_MIN_ITEMS := 6
const PARALLEL_BATCH_EDGES := 16
const PARALLEL_BATCH_NODES := 4

# @AI:VAR part cache keys: one SurfaceBuilder per edge/node and layer
const LAYER_ASPHALT := "asphalt"
const LAYER_SIDEWALK := "sidewalk"
const LAYER_WHITE := "white"
const LAYER_YELLOW := "yellow"
const LAYER_ORANGE := "orange"
const LAYER_BUS := "bus"
const LAYER_BIKE := "bike"
const LAYER_MEDIAN_GREEN := "median_green"
const LAYER_MEDIAN_RAIL := "median_rail"

# @AI:VAR upload gating: only layers whose cached parts changed are recomposed and uploaded
const UPLOAD_BASE_LAYERS: PackedStringArray = [LAYER_ASPHALT, LAYER_SIDEWALK]
const UPLOAD_MARKING_LAYERS: PackedStringArray = [LAYER_WHITE, LAYER_YELLOW, LAYER_ORANGE, LAYER_BUS, LAYER_BIKE, LAYER_MEDIAN_GREEN, LAYER_MEDIAN_RAIL]
# @AI:VAR layers a paint-only job rebuilds: marking rows only, base and median parts stay cached
const EDGE_PAINT_LAYERS: Array[String] = [LAYER_WHITE, LAYER_YELLOW, LAYER_ORANGE, LAYER_BUS, LAYER_BIKE]

# @AI:VAR sector plane: chunk sizes divide the world plane, mask index follows LAYER_ORDER
# @AI:SYNC geometry/mesh_chunk_math.gd:LAYER_ORDER ; value defined there only
const LAYER_ORDER: PackedStringArray = MeshChunkMath.LAYER_ORDER
const SECTOR_SIZES: Array[int] = [32, 64, 128, 256, 512]

# @AI:VAR drawing ownership: finest slot a part can own, = BASE_CELL >> MAX_LEVEL, metres
# @AI:SYNC sector/sector_grid.gd:MAX_LEVEL ; a deeper subdivision must lower this value and SECTOR_SIZES
const OWNER_SLOT := 32

# @AI:VAR part handle: kind in the high bits so one index table serves edges, nodes and zebras
const PART_EDGE := 0
const PART_NODE := 1
const PART_CROSSWALK := 2
# @AI:SYNC geometry/mesh_chunk_math.gd:PART_KIND_SHIFT ; value defined there only
const PART_KIND_SHIFT := MeshChunkMath.PART_KIND_SHIFT

# @AI:VAR LOD refresh gate: camera step and timeout, visible radius caps drawn chunks
const LOD_VIEW_RADIUS := 1500.0
const LOD_MOVE_STEP := 8.0
const LOD_REFRESH_MS := 100
# @AI:VAR view direction gate: frustum culling must follow a rotation that keeps the camera in place
const LOD_TURN_DOT := 0.999

# @AI:VAR frustum cull: pad the cell box, drop a cell only after it stays hidden for N plans
# @AI:WHY hysteresis: dropping a chunk frees its mesh, a fast camera turn would recompose every frame
const FRUSTUM_PAD := 64.0
const FRUSTUM_CULL_PLANS := 2

var _phase := RebuildPhase.IDLE
var _pending_delay := -1.0
var _restart_pending := false
var _last_done_ms := 0

# @AI:VAR worker batches of the current job; task_id < 0 marks an inline batch
var _tasks: Array[MeshTask] = []
var _mesh_dispatched := false

# @AI:VAR rebuild timing: start of the staged job, drives the slow-rebuild warning
var _job_start_ms := 0

# @AI:VAR job scope: all=true rebuilds every id, otherwise only the dirty ids
var _job_all := false
var _job_custom := false
var _job_edges: PackedInt32Array = []
var _job_nodes: PackedInt32Array = []
# @AI:VAR paint-only scope: marking layers of these edges, base parts and node info stay untouched
var _job_paint: PackedInt32Array = []
# @AI:VAR face-node scope: hull, seam paint and zebra of these nodes only, no incident edge sweep
# @AI:SCHEMA fed by dirty.face_nodes, curve edits and transition overrides; _collect_paint_nodes appends
var _job_face_nodes: PackedInt32Array = []
# @AI:VAR decal-only marker: lane arrow and guide edits need the sticker pass only
var _job_decal := false
# @AI:VAR decal scope: empty = every edge, otherwise only these roads rebuild their stickers
var _job_decal_edges: PackedInt32Array = []
var _job_cursor := 0
var _job_info: Dictionary[int, NodeInfo] = {}

# @AI:VAR upload gating: marking layers of this job, a job scope list only
# @AI:WHY kept here: a Packed array cannot be shared with a part, the pipeline owns this scope
var _upload_layers: PackedStringArray = []

# @AI:VAR drag state: input frames schedule the next job at a fixed throttle
var _dragging := false

# @AI:VAR test-facing forwarder: tests/test_junction_ribbon.gd reads the node part cache directly
var _node_parts: Dictionary[int, Dictionary]:
	get:
		return parts.node_parts
	set(value):
		parts.node_parts = value

# @AI:VAR moved out: sector layers, dirty layers, dirty chunks and the upload cursors
# @AI:SYNC upload/mesh_sector_publisher.gd ; owner of every upload field
# @AI:VAR moved out: visible plan, cell tiers, frustum cull, compose queue and the LOD throttle
# @AI:SYNC upload/mesh_lod_planner.gd ; owner of every plan field
