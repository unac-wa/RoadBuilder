class_name RoadMeshState
extends RoadMeshJunctionDesign

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_state|extends=junction/road_mesh_junction_design.gd|deps=none|next=road_mesh_node_info.gd|risk=5
#@ai:tags=mesh,state,job.scope,lod,sector,layer,part.cache
# @AI:INVARIANT pure data: constants, tables and flags only, no function body lives here
# @AI:INVARIANT higher layers read and write these fields, never the reverse
# @AI:FN <=_finish_rebuild ; one emit per completed staged job, after caches and selection settle
# @AI:SIG emit=_finish_rebuild ; connect=road_area_builder.gd:setup,sidewalk_prop_builder.gd:_on_road_rebuilt,tests/test_mesh_hash.gd:_ready
signal mesh_rebuilt

# @AI:VAR node info reuse: pick/gizmo paths must not recompute the whole graph per call
var _info_cache: Dictionary[int, NodeInfo] = {}
var _info_dirty := true

# @AI:SCHEMA CurveGeo: p0:Vector3 ; ctrl_a:Vector3 ; ctrl_b:Vector3 ; p3:Vector3 ; h_a:float ; h_b:float ; m_a:float ; m_b:float ; planar:PackedVector3Array ; params:PackedFloat32Array ; points:PackedVector3Array ; cum:PackedFloat32Array ; total:float
# @AI:WHY two signatures: a ramp edit moves y only, the planar polyline stays reusable
class CurveGeo:
	var p0 := Vector3.ZERO
	var ctrl_a := Vector3.ZERO
	var ctrl_b := Vector3.ZERO
	var p3 := Vector3.ZERO

	var h_a := 0.0
	var h_b := 0.0
	var m_a := 0.0
	var m_b := 0.0

	var planar := PackedVector3Array()
	# @AI:VAR bezier t per planar sample: topology needs it, an index fraction is not a parameter
	var params := PackedFloat32Array()
	var points := PackedVector3Array()
	var cum := PackedFloat32Array()
	var total := 0.0


	# @AI:FN <=_sample_edge ; identical cubic inputs mean an identical polyline
	func matches_planar(point_a: Vector3, control_a: Vector3, control_b: Vector3, point_b: Vector3) -> bool:
		return p0 == point_a and ctrl_a == control_a and ctrl_b == control_b and p3 == point_b


# @AI:VAR per-edge sample cache: points/cum/total reused while the cubic inputs stay identical
# @AI:WHY a drag moves 2..4 edges, yet every drag frame used to resample the whole network
# @AI:INVARIANT main thread only: the worker path passes use_cache = false
var _edge_geo: Dictionary[int, CurveGeo] = {}


# @AI:VAR junction lane link endpoints: nid -> Array[Dictionary{edge, lane, pos, dir, in}]
# @AI:INVARIANT filled by _merge_sink on the main thread, read only by pick/presenter code
var _guide_points: Dictionary[int, Array] = {}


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

# @AI:VAR upload gating: layers touched by this job, erased one by one as they upload
var _dirty_layers: Dictionary[String, bool] = {}
var _upload_layers: PackedStringArray = []
var _upload_usec := 0

# @AI:VAR drag state: input frames schedule the next job at a fixed throttle
var _dragging := false

# @AI:VAR true once the part cache mirrors the whole graph: incremental jobs are then safe
var _cache_ready := false

# @AI:VAR part cache: unchanged geometry survives every upload, only dirty parts are rebuilt
# @AI:SCHEMA _edge_parts: eid:int -> (layer:String -> SurfaceBuilder)
var _edge_parts: Dictionary[int, Dictionary] = {}
# @AI:SCHEMA _node_parts: nid:int -> (layer:String -> SurfaceBuilder)
var _node_parts: Dictionary[int, Dictionary] = {}
# @AI:SCHEMA _crosswalk_parts: nid:int -> (layer:String -> SurfaceBuilder)
var _crosswalk_parts: Dictionary[int, Dictionary] = {}

# @AI:VAR sector plan: content-driven grid, per-cell LOD tier table, pooled chunk layers
# @AI:SCHEMA _sector_layers: layer:String -> SectorLayer ; nine base layers only, overlays chunk per base cell
var _grid := SectorGrid.new()
var _lod := SectorLod.new()
var _sector_layers: Dictionary[String, SectorLayer] = {}

# @AI:VAR sector part index: one record per owner, values are the cached part dictionaries
# @AI:SCHEMA _cell_index: base:Vector2i -> (handle:int -> (layer:String -> SurfaceBuilder))
# @AI:SCHEMA _part_cells: handle:int -> Array[Vector2i] ; _part_aabb: handle:int -> AABB
var _cell_index: Dictionary[Vector2i, Dictionary] = {}
var _part_cells: Dictionary[int, Array] = {}
var _part_aabb: Dictionary[int, AABB] = {}

# @AI:VAR drawing ownership: the 32m slot of each part, the only chunk that may compose it
# @AI:SCHEMA _part_slot: handle:int -> Vector2i ; kept apart from _part_cells, pick reads those
var _part_slot: Dictionary[int, Vector2i] = {}

# @AI:VAR visible chunk plan, key = (cell_size:int, key.x, key.y) -> layer bit mask
var _visible_chunks: Dictionary[Vector3i, int] = {}
var _cell_tier: Dictionary[Vector2i, int] = {}

# @AI:VAR frustum cull state: world planes of the viewport camera + hidden streak per base cell
var _frustum_planes: Array[Plane] = []
var _cull_misses: Dictionary[Vector2i, int] = {}

# @AI:VAR chunk upload state: dirty chunks + the compose queue of chunks that lost their mesh
var _dirty_chunks: Dictionary[Vector3i, bool] = {}
var _dirty_all_cells := false
var _compose_queue: Array[Vector3i] = []
var _compose_cursor := 0
# @AI:VAR layer cursor inside the current chunk: the drain resumes at the next layer, not the next chunk
var _compose_layer := 0
# @AI:VAR queue membership probe: rebuilding the plan must not append the same chunk twice
var _queued_scratch: Dictionary[Vector3i, bool] = {}
# @AI:VAR near-first compose: the queue is sorted by distance to this camera each plan refresh
var _compose_cam := Vector3.ZERO
# @AI:VAR reused per-layer visibility probe: SectorLayer.hide_others only reads it, never keeps it
var _wanted_scratch: Dictionary[Vector3i, bool] = {}

# @AI:VAR resumable chunk upload: one layer may own hundreds of chunks across frames
var _upload_layer_name := ""
var _upload_chunk_keys: Array[Vector3i] = []
var _upload_cursor := 0
var _upload_base_cursor := 0
var _budget_deadline := 0

# @AI:VAR LOD refresh throttle: camera step, view turn or timeout only, never per frame
var _lod_cam := Vector3(INF, INF, INF)
var _lod_dir := Vector3.ZERO
var _lod_last_ms := -1000
var _lod_force := true
