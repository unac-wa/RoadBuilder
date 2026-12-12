class_name RoadMeshBuilder
extends RoadMeshJunctionDesign

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_orchestrator|extends=road_mesh_junction_design.gd|deps=road_mesh_junction_design.gd,road_mesh_junction.gd,paint/road_mesh_edge_paint.gd,road_mesh_base.gd,road_sampler.gd,mesh_snapshot.gd,mesh_task.gd,paint_sink.gd,sector_grid.gd,sector_lod.gd,sector_layer.gd,marking_row.gd,paint_mark.gd|callers=main.gd,main_base.gd|risk=5
#@ai:chain=road_mesh_base.gd,paint/road_mesh_edge_paint.gd,paint/road_mesh_median.gd,paint/road_mesh_transition_paint.gd,paint/road_mesh_anchor_store.gd,paint/road_mesh_crosswalk.gd,paint/road_mesh_custom_paint.gd,road_mesh_junction.gd,junction/road_mesh_junction_design.gd,road_mesh_builder.gd
#@ai:tags=mesh,rebuild,incremental,part.cache,dirty.set,drag,sample,curve.cache,curve.planar,node.info,tangent,pick,highlight,anchor,trim.absorb,sector,lod,chunk,worker.thread,parallel,snapshot,junction.prop,node.band,frustum.cull,owner.slot,part.owner,dedupe,overdraw,arm.face,junction.rep
# @AI:INVARIANT full mesh invariant list + layer heights live in road_mesh_base.gd
# @AI:INVARIANT every upload composes cached clean parts + this job parts; no part is dropped
# @AI:INVARIANT geometry of MESH phase runs on worker threads against a frozen MeshSnapshot
# @AI:INVARIANT a worker writes its own MeshTask only: no builder field, no Node, no material
# @AI:INVARIANT snap is null outside a job, so every _snap_* resolver falls back to the live graph
# @AI:INVARIANT a layer uploads only when a part of that layer changed; its flag clears on upload
# @AI:INVARIANT part cache and anchor tables are cleared only on an all=true job
# @AI:INVARIANT one chunk area is drawn by one tier: a coarse chunk needs a uniform cell tier
# @AI:INVARIANT one part is drawn by one chunk: the chunk holding its owner slot, never its 2..4 cells
# @AI:INVARIANT the owner slot is geometry only: no tier, no camera, no plan may change the owner
# @AI:INVARIANT every composed chunk rebases planar uv on its own origin, paint stays band-local
# @AI:INVARIANT a cell outside the padded camera frustum is dropped only after FRUSTUM_CULL_PLANS plans
# @AI:SYNC road_graph.gd:take_dirty
# @AI:SYNC sector_lod.gd:LAYER_FULL ; layer names must match LAYER_ORDER below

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


# @AI:FN <=pick/presenter ; empty when the node owns no guide endpoint row
func get_junction_guide_points(nid: int) -> Array:
	return _guide_points.get(nid, [])


# @AI:FN scene node of main.tscn ; self-wires to %RoadGraph, standalone instances keep calling setup()
func _ready() -> void:
	if get_owner() == null:
		return
	var source := get_node_or_null("%RoadGraph") as RoadGraph
	if source == null:
		return
	setup(source)


# @AI:BLOCK tags=api,setup
# @AI:FN <=_ready ; one-time wiring, main.gd no longer calls it, all meshes rebuilt here first time
func setup(g: RoadGraph) -> void:
	graph = g
	snap = null
	_tasks.clear()
	_info_cache.clear()
	_info_dirty = true
	_edge_geo.clear()
	_guide_points.clear()
	_edge_parts.clear()
	_node_parts.clear()
	_crosswalk_parts.clear()
	_clear_sector_index()
	_cache_ready = false
	_asphalt = SectorLayer.new(self, "Asphalt", ProceduralTextures.asphalt_material(), true)
	_sidewalk = SectorLayer.new(self, "Sidewalk", ProceduralTextures.sidewalk_material(), true)
	_markings_white = SectorLayer.new(self, "MarkingsWhite", ProceduralTextures.marking_material(Color(0.72, 0.73, 0.7)))
	_markings_yellow = SectorLayer.new(self, "MarkingsYellow", ProceduralTextures.marking_material(Color(0.95, 0.78, 0.18)))
	_markings_orange = SectorLayer.new(self, "MarkingsOrange", ProceduralTextures.marking_material(Color(0.95, 0.34, 0.12)))
	# @AI:WHY rubber feel: bus red is heavily desaturated and matte, bike green keeps the defaults
	var bus_tint := ProceduralTextures.lane_tint_material(Color(0.24, 0.075, 0.06))
	bus_tint.set_shader_parameter("tint_saturation", 0.45)
	bus_tint.set_shader_parameter("tint_roughness", 0.97)
	# @AI:WHY higher lum reference: the bus red must stay dark under Forward+ ambient fill
	bus_tint.set_shader_parameter("tint_luma", 0.24)
	# @AI:WHY paint/tint stay shadowless: they float above the asphalt and would cast an offset ghost line
	_tint_bus = SectorLayer.new(self, "LaneTintBus", bus_tint)
	_tint_bike = SectorLayer.new(self, "LaneTintBike", ProceduralTextures.lane_tint_material(Color(0.09, 0.21, 0.13)))
	# @AI:WHY bike green matched to bus red: darker, less saturated, higher lum reference
	var bike_tint := _tint_bike.material as ShaderMaterial
	bike_tint.set_shader_parameter("tint_saturation", 0.5)
	bike_tint.set_shader_parameter("tint_roughness", 0.97)
	bike_tint.set_shader_parameter("tint_luma", 0.22)
	_median_green = SectorLayer.new(self, "MedianGreen", ProceduralTextures.median_green_material(), true)
	_median_rail = SectorLayer.new(self, "MedianRail", ProceduralTextures.median_rail_material(), true)
	_sector_layers = {
		LAYER_ASPHALT: _asphalt,
		LAYER_SIDEWALK: _sidewalk,
		LAYER_WHITE: _markings_white,
		LAYER_YELLOW: _markings_yellow,
		LAYER_ORANGE: _markings_orange,
		LAYER_BUS: _tint_bus,
		LAYER_BIKE: _tint_bike,
		LAYER_MEDIAN_GREEN: _median_green,
		LAYER_MEDIAN_RAIL: _median_rail,
	}
	_selection = MeshLayer.new(self, "EdgeSelection", ProceduralTextures.marker_material(Color(1.0, 0.78, 0.2, 0.22)))
	_highlight = MeshLayer.new(self, "HoverHighlight", ProceduralTextures.marker_material(Color(0.25, 0.9, 1.0, 0.42)))
	_custom_white = SectorLayer.new(self, "CustomLinesWhite", ProceduralTextures.marking_material(Color(0.72, 0.73, 0.7)))
	_custom_yellow = SectorLayer.new(self, "CustomLinesYellow", ProceduralTextures.marking_material(Color(0.95, 0.78, 0.18)))
	_custom_orange = SectorLayer.new(self, "CustomLinesOrange", ProceduralTextures.marking_material(Color(0.95, 0.34, 0.12)))
	_overlay_layers = {
		OVERLAY_CUSTOM_WHITE: _custom_white,
		OVERLAY_CUSTOM_YELLOW: _custom_yellow,
		OVERLAY_CUSTOM_ORANGE: _custom_orange,
	}
	_setup_arrow_stickers()
	_traffic = TrafficLightSystem.new()
	_traffic.name = "TrafficLights"
	add_child(_traffic)
	graph.changed.connect(_on_graph_changed)
	rebuild()


# @AI:FN <=_setup_arrow_stickers ; "res://stickers/<name><suffix>.png", "" for an unknown shape
func _arrow_sticker_path(arrow: int, suffix: int) -> String:
	var index := arrow - Lane.Arrow.STRAIGHT
	if index < 0 or index >= ARROW_STICKER_NAMES.size():
		return ""
	return "res://stickers/%s%d.png" % [ARROW_STICKER_NAMES[index], suffix]


# @AI:FN <=setup ; one chunked decal layer per existing file, missing sizes fall back to xx2
# @AI:INVARIANT sticker textures load on the main thread: workers only read the table
func _setup_arrow_stickers() -> void:
	for layer: SectorLayer in _arrow_sticker_layers.values():
		layer.discard()
	for key: int in _arrow_sticker_layers:
		var id := _overlay_id_arrow(key)
		_overlay_cells.erase(id)
		_overlay_layers.erase(id)
	_arrow_sticker_layers.clear()
	_arrow_stickers.clear()
	_reset_arrow_decals()
	for arrow_index in ARROW_STICKER_NAMES.size():
		var arrow := Lane.Arrow.STRAIGHT + arrow_index
		for suffix_id in [ARROW_STICKER_S3, ARROW_STICKER_S6, ARROW_STICKER_S9, ARROW_STICKER_S4_5]:
			var suffix: int = suffix_id
			var path := _arrow_sticker_path(arrow, suffix)
			if not ResourceLoader.exists(path):
				continue
			var texture := load(path) as Texture2D
			if texture == null:
				continue
			var key := arrow * ARROW_STICKER_STRIDE + suffix
			_arrow_stickers[key] = texture
			var layer := SectorLayer.new(self, "ArrowSticker%d_%d" % [arrow, suffix], ProceduralTextures.arrow_sticker_material(texture))
			_arrow_sticker_layers[key] = layer
			_overlay_layers[_overlay_id_arrow(key)] = layer


# @AI:FN <=main_ui.gd:_on_crosswalks_toggled ; rebuild is cheap enough to run eagerly
func set_show_crosswalks(value: bool) -> void:
	show_crosswalks = value
	rebuild()


# @AI:FN <=main_ui.gd:_on_lights_toggled ; empty specs clear existing signals
func set_show_traffic_lights(value: bool) -> void:
	show_traffic_lights = value
	rebuild()


# @AI:FN <=selection_presenter.gd:_update_markers ; selection ribbon only: no full mesh pass
func set_selected_edge(eid: int) -> void:
	if selected_edge == eid:
		return
	selected_edge = eid
	_flush_selection()


# @AI:FN <=set_selected_edge, _finish_rebuild ; rebuild the selection layer alone
func _flush_selection() -> void:
	var selection := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	if selected_edge != -1 and graph != null and graph.edges.has(selected_edge):
		var curve: CurveSample = _edge_curves.get(selected_edge)
		if curve == null:
			curve = _sample_edge(selected_edge, _collect_node_info())
		if curve != null:
			_build_selection_ribbon(curve, selection)
	_selection.upload(selection)


# @AI:FN <=road_topology.gd:split_edge ; cached sample of the last rebuild
# @AI:WHY fallback only runs for half edges created mid-surgery: cache is stale until flush
func get_edge_curve(eid: int) -> CurveSample:
	if _edge_curves.has(eid):
		return _edge_curves[eid]
	if graph == null or not graph.edges.has(eid):
		return null
	return _sample_edge(eid, _collect_node_info())


# @AI:FN <=road_area_builder._mark_dirty ; scope of the last finished job, read only
# @AI:WHY accessor: the collision pass must not rebuild every edge for one edited marking row
func last_job_edges() -> PackedInt32Array:
	return _job_edges


# @AI:FN <=road_area_builder._mark_dirty ; true when the last job rebuilt the whole graph
func last_job_all() -> bool:
	return _job_all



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


# @AI:FN <=setup/setters ; schedule the staged rebuild, work starts on a later frame
# @AI:WHY no inline mesh pass: a full rebuild here would stall the click frame
func rebuild() -> void:
	if graph == null or _asphalt == null:
		return
	_info_dirty = true
	_schedule_rebuild(false)


# @AI:FN <=rebuild, _on_graph_changed ; idle -> start, busy -> restart once after the job
# @AI:WHY drag never staggers: one job per frame already coalesces the mouse-move churn
func _schedule_rebuild(stagger: bool) -> void:
	if _phase != RebuildPhase.IDLE:
		_restart_pending = true
		return
	if _pending_delay >= 0.0:
		return
	var delay := 0.0
	if not _dragging and stagger and Time.get_ticks_msec() - _last_done_ms > REBUILD_CONTINUOUS_MS:
		delay = randf() * REBUILD_DELAY_MAX
	_pending_delay = delay


# @AI:FN <=road_graph.changed (connected in setup) ; marks state only, never builds inline
# @AI:WHY no direct dirty flags: a decal-only edit must not resample node info or reindex space
func _on_graph_changed() -> void:
	_schedule_rebuild(true)


# @AI:FN engine loop ; drives the staged rebuild, one budget slice per frame
# @AI:WHY probe wrapper: a spike line names the subsystem that broke the frame budget
func _process(delta: float) -> void:
	if not PERF_SPIKE:
		_process_frame(delta)
		return
	var start := Time.get_ticks_usec()
	_process_frame(delta)
	var elapsed := Time.get_ticks_usec() - start
	if elapsed >= PERF_SPIKE_USEC:
		print("PERF SPIKE road_mesh %.2fms phase=%d queue=%d" % [elapsed / 1000.0, _phase, _compose_queue.size()])


# @AI:FN <=_process ; one rebuild slice or the visible plan drain
func _process_frame(delta: float) -> void:
	if _phase != RebuildPhase.IDLE:
		_step_rebuild()
		# @AI:WHY same slice: the CUSTOM phase swapped a decal surface, the upload must land before the render
		_drain_overlay()
		return
	var probe_start := Time.get_ticks_usec() if PERF_SPIKE else 0
	_tick_lod()
	var probe_lod := Time.get_ticks_usec() if PERF_SPIKE else 0
	_drain_compose()
	var probe_compose := Time.get_ticks_usec() if PERF_SPIKE else 0
	_drain_overlay()
	if PERF_SPIKE:
		var done := Time.get_ticks_usec()
		if done - probe_start >= 2000:
			print("PERF IDLE lod=%.2fms compose=%.2fms overlay=%.2fms queue=%d" % [(probe_lod - probe_start) / 1000.0, (probe_compose - probe_lod) / 1000.0, (done - probe_compose) / 1000.0, _compose_queue.size()])
	if _pending_delay < 0.0:
		return
	_pending_delay -= delta
	if _pending_delay > 0.0:
		return
	_pending_delay = -1.0
	_begin_rebuild()
	# @AI:WHY same frame: starting the job and waiting for the next frame costs a visible step
	_step_rebuild()


# @AI:FN <=main_base.gd drag mirror ; only records the flag, drag skips the stagger delay
# @AI:SYNC main_base.gd:_sync_builder_dragging
func set_dragging(value: bool) -> void:
	_dragging = value


# @AI:FN <=_process ; snapshot the dirty scope, stale curves stay usable until replaced
# @AI:INVARIANT all=true is the only path that clears the part and anchor caches
func _begin_rebuild() -> void:
	_restart_pending = false
	_job_cursor = 0
	_tasks.clear()
	_mesh_dispatched = false
	_upload_layers.clear()
	_upload_usec = 0
	_upload_layer_name = ""
	_upload_chunk_keys.clear()
	_upload_cursor = 0
	_upload_base_cursor = 0
	_dirty_all_cells = false
	_job_start_ms = Time.get_ticks_msec()
	var dirty := graph.take_dirty()
	_job_all = bool(dirty["all"]) or not _cache_ready
	_job_edges = PackedInt32Array()
	_job_nodes = PackedInt32Array()
	_job_paint = PackedInt32Array()
	_job_face_nodes = PackedInt32Array()
	_job_decal = bool(dirty.get("decal", false))
	_job_decal_edges = dirty["decal_edges"]
	if _job_all:
		# @AI:WHY escalation: an unscoped or incomplete cache would leave stale geometry
		if not _cache_ready and not bool(dirty["all"]):
			Log.debug("mesh rebuild escalated: part cache not ready", "road_mesh_builder", "_begin_rebuild")
		_edge_parts.clear()
		_node_parts.clear()
		_crosswalk_parts.clear()
		_paint_anchors.clear()
		_transition_paints.clear()
		_crosswalk_paints.clear()
		# @AI:WHY clear: guide rows append per member task, a full pass must not stack the old rows
		_guide_points.clear()
		_clear_sector_index()
		_collect_all_scope()
		_mark_dirty(UPLOAD_BASE_LAYERS)
		_mark_dirty(UPLOAD_MARKING_LAYERS)
	else:
		# @AI:WHY before the scope merge: a deleted part dirties its chunks inside this job
		_prune_dead_parts()
		_merge_dirty_scope(dirty)
		# @AI:WHY skip the overlap: a geometry task already rebuilds every layer of that edge
		for eid in dirty["paint_edges"]:
			if not _job_edges.has(eid):
				_job_paint.append(eid)
		_collect_paint_nodes()
	# @AI:WHY scoped only: a decal or paint job leaves the bands, the node info and the spatial hash intact
	var geometry_scope := _job_all or not _job_edges.is_empty() or not _job_nodes.is_empty() or not _job_face_nodes.is_empty()
	if geometry_scope:
		_node_prop_band_map.clear()
		_info_dirty = true
	_job_custom = _job_all or _custom_links_touched()
	Log.debug("mesh rebuild begin edges=%d nodes=%d all=%s" % [_job_edges.size(), _job_nodes.size(), str(_job_all)], "road_mesh_builder", "_begin_rebuild")
	_phase = RebuildPhase.COLLECT


# @AI:FN <=_begin_rebuild all branch ; whole graph in edge-then-node draw order
func _collect_all_scope() -> void:
	for eid in graph.edges:
		_job_edges.append(eid)
	for nid in graph.nodes:
		_job_nodes.append(nid)


# @AI:FN <=_begin_rebuild incremental branch ; dirty ids expanded by exactly one hop
# @AI:INVARIANT an edge edit reaches its two faces, a node edit reaches every incident edge, never twice
# @AI:WHY no second hop: the old endpoint escalation rebuilt a whole junction for one handle drag
func _merge_dirty_scope(dirty: Dictionary) -> void:
	_job_edges = dirty["edges"]
	_job_nodes = dirty["nodes"]
	for nid in dirty["face_nodes"]:
		_add_face_node(int(nid))
	# @AI:WHY face only: a bent curve reshapes its own road, the neighbour sweeps stay cached
	for eid in _job_edges:
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			continue
		_add_face_node(edge.a)
		_add_face_node(edge.b)
	# @AI:WHY one hop: a moved node reshapes every road touching it, and nothing further out
	for nid in _job_nodes:
		for inc in graph.incident_edges(nid):
			if not _job_edges.has(inc):
				_job_edges.append(inc)
	# @AI:WHY rep joins: the group panel owns every member face, one member edit reshapes it whole
	for index in _job_nodes.size():
		_add_face_node(_job_nodes[index])


# @AI:FN <=_merge_dirty_scope ; dedup face-node scope, a panel member maps to its panel rep
func _add_face_node(nid: int) -> void:
	var target := _render_owner(nid)
	if not graph.nodes.has(target):
		return
	if _job_nodes.has(target) or _job_face_nodes.has(target):
		return
	_job_face_nodes.append(target)


# @AI:FN <=_add_face_node, _trim_owner, _info_rebuild_arms ; the info entry that renders this node end
# @AI:WHY hull-less merge: its members keep their own face entry, the group only shares junction data
func _render_owner(nid: int) -> int:
	if not _renders_panel(nid):
		return nid
	return graph.junction_rep(nid)


# @AI:FN <=_render_owner ; true when this member feeds the synthetic hull
func _renders_panel(nid: int) -> bool:
	if not graph.is_junction_member(nid):
		return false
	var group := graph.junction_group(graph.junction_of(nid))
	return group != null and group.panel_members.has(nid)


# @AI:FN <=_step_rebuild CUSTOM phase ; edges whose sticker decals this job repaints
# @AI:INVARIANT whole graph only for an all job or a decal job without edge ids
func _arrow_decal_scope() -> PackedInt32Array:
	var scope := PackedInt32Array()
	if _job_all or (_job_decal and _job_decal_edges.is_empty()):
		for eid in graph.edges:
			scope.append(eid)
		return scope
	for eid in _job_edges:
		if not scope.has(eid):
			scope.append(eid)
	if not _job_decal:
		return scope
	for eid in _job_decal_edges:
		if not scope.has(eid):
			scope.append(eid)
	return scope


# @AI:FN <=_step_rebuild CUSTOM phase ; sticker-less arrows fall back to vector marking geometry
# @AI:WHY one extra job per edge only: an edge already in this scope is repainted anyway
func _apply_arrow_paint_fallback() -> void:
	for key in _arrow_paint_needed:
		var eid := int(key)
		if _arrow_paint_edges.has(eid) or _job_edges.has(eid):
			continue
		graph.mark_edge(eid)
		_schedule_rebuild(false)
	_arrow_paint_edges = _arrow_paint_needed


# @AI:FN <=_begin_rebuild incremental branch ; seam paint of both ends follows the marking overrides
func _collect_paint_nodes() -> void:
	for eid in _job_paint:
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			continue
		for nid in [edge.a, edge.b]:
			_add_face_node(nid)


# @AI:FN <=_prepare_scope ; one node drop: parts, crosswalk parts and every pick cache
func _drop_node_scope(nid: int) -> void:
	_node_parts.erase(nid)
	_unindex_part(MeshChunkMath.part_handle(PART_NODE, nid))
	_crosswalk_parts.erase(nid)
	_unindex_part(MeshChunkMath.part_handle(PART_CROSSWALK, nid))
	_drop_node_paint(nid)
	_drop_crosswalk_paint(nid)
	_guide_points.erase(nid)


# @AI:FN <=_begin_rebuild ; custom links resolve node anchors: any touched node needs the pass
# @AI:WHY skipped pass keeps the previous custom layers: they are separate from the base layers
func _custom_links_touched() -> bool:
	if _job_nodes.is_empty() and _job_edges.is_empty() and _job_face_nodes.is_empty():
		# @AI:WHY short circuit: a paint or decal job cannot move a custom link anchor
		return false
	for link in graph.custom_markings:
		for key in ["a", "b"]:
			var vertex: Dictionary = link[key]
			var nid := int(vertex.get("node", -1))
			if _job_nodes.has(nid) or _job_face_nodes.has(nid):
				return true
			for eid in graph.incident_edges(nid):
				if _job_edges.has(eid):
					return true
	return false


# @AI:FN <=_process ; phases chain inside one budget slice, small jobs land in a single frame
# @AI:WHY staged uploads: asphalt/sidewalk first, paint next, details last so the base reads first
# @AI:WHY one phase per frame added ~8 frames of drag latency: keep chaining until the budget is gone
func _step_rebuild() -> void:
	var deadline := Time.get_ticks_usec() + REBUILD_BUDGET_USEC
	_budget_deadline = deadline
	while _phase != RebuildPhase.IDLE:
		match _phase:
			RebuildPhase.COLLECT:
				_job_info = _collect_node_info()
				_prepare_scope()
				_freeze_snapshot()
				_job_cursor = 0
				_phase = RebuildPhase.MESH
			RebuildPhase.MESH:
				# @AI:WHY yield the whole frame: workers own the geometry time, the slice only merges
				if not _mesh_dispatched:
					_dispatch_mesh()
					_mesh_dispatched = true
					return
				if not _harvest_mesh():
					return
				_mesh_dispatched = false
				_job_cursor = 0
				_phase = RebuildPhase.UPLOAD_BASE
			RebuildPhase.UPLOAD_BASE:
				# @AI:WHY resumable: one layer composes many sector chunks, so a layer may span several slices
				if not _upload_base_layers():
					return
				_job_cursor = 0
				_phase = RebuildPhase.CUSTOM
			RebuildPhase.CUSTOM:
				# @AI:WHY after the merge: custom links resolve the anchors the workers just cached
				if _job_custom:
					_rebuild_custom_layer()
				# @AI:WHY gated: a paint-only job cannot move an arrow, the sticker pass is pure waste
				if _job_all or _job_decal or not _job_edges.is_empty() or not _job_nodes.is_empty():
					_rebuild_arrow_stickers(_arrow_decal_scope())
					_apply_arrow_paint_fallback()
				_upload_layers.clear()
				for layer in UPLOAD_MARKING_LAYERS:
					if _dirty_layers.has(layer):
						_upload_layers.append(layer)
				_job_cursor = 0
				_phase = RebuildPhase.UPLOAD_MARKINGS
			RebuildPhase.UPLOAD_MARKINGS:
				# @AI:WHY resumable: seven layers times N dirty chunks must not eat one frame
				while _job_cursor < _upload_layers.size():
					if not _upload_layer(_upload_layers[_job_cursor]):
						return
					_job_cursor += 1
					if Time.get_ticks_usec() >= deadline:
						return
				_upload_layers.clear()
				_phase = RebuildPhase.DETAIL
			RebuildPhase.DETAIL:
				# @AI:WHY plan refresh before the uploads finish: new parts must become visible now
				_lod_force = true
				_tick_lod()
				_build_traffic(_job_info)
				_finish_rebuild()
			_:
				_phase = RebuildPhase.IDLE
		if Time.get_ticks_usec() >= deadline:
			return


# @AI:FN <=_step_rebuild ; drop dead ids, then queue the pass that arrived mid-job
# @AI:INVARIANT deleted nodes and edges leave no cached geometry or pick record behind
func _finish_rebuild() -> void:
	_prune_dead_parts()
	# @AI:WHY grid ops run once per job: subdivision must not thrash between frames
	if not _grid.plan(SectorGrid.MAX_OPS_PER_JOB).is_empty():
		_lod_force = true
	# @AI:WHY release before the info: the snapshot borrows _job_info, the next job freezes a new one
	snap = null
	_tasks.clear()
	_mesh_dispatched = false
	# @AI:WHY here: the prop builder reads the bands right after mesh_rebuilt, main thread only
	# @AI:WHY scoped only: a decal-only job moved no geometry, the previous bands stay valid
	var scoped := _job_all or not _job_edges.is_empty() or not _job_nodes.is_empty() or not _job_face_nodes.is_empty()
	if scoped:
		var band_info: Dictionary[int, NodeInfo] = _job_info
		if band_info.is_empty():
			band_info = _collect_node_info()
		_build_node_prop_band_cache(band_info)
	_job_info = {}
	# @AI:WHY before the flush: 端点行必须在 mesh_rebuilt 之前就位, 否则小球要等下一次作业
	_refresh_merged_guide_rows()
	# @AI:WHY only the rebuilt edges entered the index: no need to rasterise the whole network
	if _job_all:
		_spatial_dirty = true
		_spatial_stale.clear()
	elif not _job_edges.is_empty():
		mark_spatial_stale(_job_edges)
	_phase = RebuildPhase.IDLE
	if _job_all:
		_cache_ready = true
		_lod_force = true
	_dirty_chunks.clear()
	_dirty_all_cells = false
	_upload_layer_name = ""
	_upload_chunk_keys.clear()
	_upload_cursor = 0
	_last_done_ms = Time.get_ticks_msec()
	var elapsed := _last_done_ms - _job_start_ms
	var upload_ms := roundi(_upload_usec / 1000.0)
	var summary := "rebuilt edges=%d nodes=%d all=%s cost_ms=%d upload_ms=%d sectors=%d" % [_job_edges.size(), _job_nodes.size(), str(_job_all), elapsed, upload_ms, _visible_chunks.size()]
	if elapsed >= REBUILD_SLOW_MS:
		Log.warn(summary, "road_mesh_builder", "_finish_rebuild")
	else:
		Log.debug(summary, "road_mesh_builder", "_finish_rebuild")
	_flush_selection()
	_rebuild_highlight()
	# @AI:WHY after the flush: listeners read the settled curve cache, never a half merged job
	mesh_rebuilt.emit()
	# @AI:WHY restart also while dragging: the mesh must keep following the cursor
	if _restart_pending:
		_restart_pending = false
		_schedule_rebuild(false)


# @AI:FN <=_finish_rebuild, _begin_rebuild incremental branch ; cache follows the graph
# @AI:WHY layer flags on removal: a dropped part leaves stale vertices in the chunk mesh
func _prune_dead_parts() -> void:
	var removed := false
	for eid in _edge_curves.keys():
		if not graph.edges.has(eid):
			_edge_curves.erase(eid)
			_edge_geo.erase(eid)
			# @AI:WHY immediate: a deleted edge must leave the spatial hash even mid job
			_spatial_stale[eid] = true
	for eid in _edge_parts.keys():
		if not graph.edges.has(eid):
			_unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
			_edge_parts.erase(eid)
			removed = true
	for nid in _node_parts.keys():
		if not graph.nodes.has(nid):
			_unindex_part(MeshChunkMath.part_handle(PART_NODE, nid))
			_node_parts.erase(nid)
			removed = true
	for nid in _crosswalk_parts.keys():
		if not graph.nodes.has(nid):
			_unindex_part(MeshChunkMath.part_handle(PART_CROSSWALK, nid))
			_crosswalk_parts.erase(nid)
			removed = true
	for nid in _paint_anchors.keys():
		if not graph.nodes.has(nid):
			_paint_anchors.erase(nid)
	if removed:
		_mark_dirty(LAYER_ORDER)


# @AI:BLOCK tags=part.cache,parallel,dispatch,harvest
# @AI:FN <=COLLECT ; stale cache of every scope owner dropped before dispatch, main thread only
# @AI:WHY here: unindexing rewrites the sector index and the chunk dirty set
func _prepare_scope() -> void:
	_mark_dirty(UPLOAD_BASE_LAYERS)
	_mark_dirty(UPLOAD_MARKING_LAYERS)
	for eid in _job_edges:
		_edge_parts.erase(eid)
		_unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
		if not graph.edges.has(eid):
			_edge_curves.erase(eid)
	for nid in _job_nodes:
		_drop_node_scope(nid)
	# @AI:WHY face nodes: the seam paint reads marking overrides, the hull is rebuilt from unchanged arms
	for nid in _job_face_nodes:
		_drop_node_scope(nid)


# @AI:FN <=COLLECT ; immutable job view: workers read it while the user keeps editing the live graph
# @AI:WHY copy the scope edges: a lane edit mutates the live RoadEdge a worker would otherwise read
func _freeze_snapshot() -> void:
	var frozen := MeshSnapshot.new(graph)
	frozen.info = _job_info
	frozen.nodes = graph.nodes.duplicate()
	frozen.node_heights = graph.node_heights.duplicate()
	for eid in _job_edges:
		var edge: RoadEdge = graph.edges.get(eid)
		if edge != null:
			frozen.edges[eid] = edge.copy()
	# @AI:WHY frozen too: the paint task samples the curve on a worker thread
	for eid in _job_paint:
		if frozen.edges.has(eid):
			continue
		var paint_edge: RoadEdge = graph.edges.get(eid)
		if paint_edge != null:
			frozen.edges[eid] = paint_edge.copy()
	for nid in _job_nodes:
		if not graph.nodes.has(nid):
			continue
		frozen.incident[nid] = graph.incident_edges(nid)
		frozen.freeze_transition(graph, nid)
		frozen.freeze_design(graph, nid)
		frozen.freeze_junction(graph, nid)
	# @AI:WHY face nodes need the same frozen view: the seam pairing reads every arm
	for nid in _job_face_nodes:
		if frozen.incident.has(nid) or not graph.nodes.has(nid):
			continue
		frozen.incident[nid] = graph.incident_edges(nid)
		frozen.freeze_transition(graph, nid)
		frozen.freeze_design(graph, nid)
		frozen.freeze_junction(graph, nid)
	snap = frozen


# @AI:FN <=_step_rebuild MESH ; split the scope into batches, tiny jobs stay inline
# @AI:WHY inline below the threshold: a one-edge drag loses more to thread handoff than it gains
func _dispatch_mesh() -> void:
	_tasks.clear()
	var parallel := _job_edges.size() + _job_nodes.size() > PARALLEL_MIN_ITEMS
	for batch in MeshChunkMath.split_ids(_job_edges, PARALLEL_BATCH_EDGES):
		var task := MeshTask.new(MeshTask.Kind.EDGE, batch)
		if parallel:
			task.task_id = WorkerThreadPool.add_task(_run_mesh_task.bind(task), false, "road_mesh_edge")
		else:
			_run_mesh_task(task)
		_tasks.append(task)
	for batch in MeshChunkMath.split_ids(_job_nodes, PARALLEL_BATCH_NODES):
		var task := MeshTask.new(MeshTask.Kind.NODE, batch)
		if parallel:
			task.task_id = WorkerThreadPool.add_task(_run_mesh_task.bind(task), false, "road_mesh_node")
		else:
			_run_mesh_task(task)
		_tasks.append(task)
	for eid in _job_paint:
		# @AI:WHY inline: one marking row edit touches a single edge, a thread handoff would cost more
		var paint_task := MeshTask.new(MeshTask.Kind.EDGE, PackedInt32Array([eid]))
		paint_task.paint_only = true
		_run_mesh_task(paint_task)
		_tasks.append(paint_task)
	for nid in _job_face_nodes:
		# @AI:WHY full node task: the seam paint and its anchor cache come out of the same pass
		var seam_task := MeshTask.new(MeshTask.Kind.NODE, PackedInt32Array([nid]))
		_run_mesh_task(seam_task)
		_tasks.append(seam_task)


# @AI:FN <=_step_rebuild MESH ; merge finished tasks only, never wait inside the budget slice
# @AI:INVARIANT a task merges once: the list is rebuilt by the next dispatch
func _harvest_mesh() -> bool:
	for task in _tasks:
		if task.task_id >= 0 and not WorkerThreadPool.is_task_completed(task.task_id):
			return false
	for task in _tasks:
		if task.task_id >= 0:
			WorkerThreadPool.wait_for_task_completion(task.task_id)
		_merge_task(task)
	_tasks.clear()
	return true


# @AI:FN <=WorkerThreadPool.add_task, _dispatch_mesh inline ; the only worker entry point
# @AI:INVARIANT no builder field, no Node, no material and no mesh is touched inside
func _run_mesh_task(task: MeshTask) -> void:
	if snap == null:
		return
	if task.kind == MeshTask.Kind.EDGE:
		for eid in task.batch:
			_task_edge(eid, task)
		return
	for nid in task.batch:
		_task_node(nid, task)


# @AI:FN <=_run_mesh_task ; one edge: ribbon sweep plus its paint rows, worker thread
func _task_edge(eid: int, task: MeshTask) -> void:
	# @AI:WHY no cache: _edge_geo is main-thread only, a worker would race on it
	var curve := _sample_edge(eid, snap.info, false)
	if curve == null:
		# @AI:WHY still report: a too-short edge must drop its stale curve on merge
		task.edge_results.append({"eid": eid, "curve": null, "parts": {}})
		return
	if task.paint_only:
		# @AI:WHY skip surface and median: a marking row edit cannot change the swept geometry
		var paint_white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		var paint_yellow := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		var paint_orange := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		var paint_bus := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
		var paint_bike := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
		_build_edge_markings(eid, curve, snap.info, paint_white, paint_yellow, paint_orange, paint_bus, paint_bike)
		var paint_parts := {}
		_store_part(paint_parts, LAYER_WHITE, paint_white)
		_store_part(paint_parts, LAYER_YELLOW, paint_yellow)
		_store_part(paint_parts, LAYER_ORANGE, paint_orange)
		_store_part(paint_parts, LAYER_BUS, paint_bus)
		_store_part(paint_parts, LAYER_BIKE, paint_bike)
		task.edge_results.append({"eid": eid, "curve": curve, "parts": paint_parts, "paint_only": true})
		return
	var asphalt := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
	var sidewalk := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	_build_edge_surface(eid, curve, asphalt, sidewalk)
	var white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var yellow := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var orange := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var bus := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
	var bike := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
	var median_green := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	var median_rail := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	_build_edge_markings(eid, curve, snap.info, white, yellow, orange, bus, bike)
	var edge := _snap_edge(eid)
	if edge != null:
		_build_edge_median(edge, curve, median_green, median_rail)
	var parts := {}
	_store_part(parts, LAYER_ASPHALT, asphalt)
	_store_part(parts, LAYER_SIDEWALK, sidewalk)
	_store_part(parts, LAYER_WHITE, white)
	_store_part(parts, LAYER_YELLOW, yellow)
	_store_part(parts, LAYER_ORANGE, orange)
	_store_part(parts, LAYER_BUS, bus)
	_store_part(parts, LAYER_BIKE, bike)
	_store_part(parts, LAYER_MEDIAN_GREEN, median_green)
	_store_part(parts, LAYER_MEDIAN_RAIL, median_rail)
	task.edge_results.append({"eid": eid, "curve": curve, "parts": parts})


# @AI:FN <=_run_mesh_task ; one node: hull or seam band, its paint and its zebra, worker thread
# @AI:WHY pickup caches leave through the sink: the builder caches belong to the main thread
func _task_node(nid: int, task: MeshTask) -> void:
	var node: NodeInfo = snap.info.get(nid)
	if node == null:
		return
	var asphalt := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
	var sidewalk := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	var white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var yellow := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var orange := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	# @AI:WHY sidewalk uv scale: joined medians must match the edge strip builders
	var median_green := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	var median_rail := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	_build_intersection_surface(nid, snap.info, asphalt, sidewalk, white, yellow, orange, median_green, median_rail, task.sink)
	var parts := {}
	_store_part(parts, LAYER_ASPHALT, asphalt)
	_store_part(parts, LAYER_SIDEWALK, sidewalk)
	_store_part(parts, LAYER_WHITE, white)
	_store_part(parts, LAYER_YELLOW, yellow)
	_store_part(parts, LAYER_ORANGE, orange)
	_store_part(parts, LAYER_MEDIAN_GREEN, median_green)
	_store_part(parts, LAYER_MEDIAN_RAIL, median_rail)
	var crosswalks := {}
	if node.is_junction() and show_crosswalks:
		var scope: Dictionary[int, NodeInfo] = {}
		scope[nid] = node
		var cw_white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		var cw_yellow := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		var cw_orange := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		_build_crosswalks(scope, cw_white, cw_yellow, cw_orange, task.sink)
		_store_part(crosswalks, LAYER_WHITE, cw_white)
		_store_part(crosswalks, LAYER_YELLOW, cw_yellow)
		_store_part(crosswalks, LAYER_ORANGE, cw_orange)
	task.node_results.append({"nid": nid, "parts": parts, "crosswalks": crosswalks})


# @AI:FN <=_harvest_mesh ; main thread only: curves, parts, sector index and pick caches land here
func _merge_task(task: MeshTask) -> void:
	for result in task.edge_results:
		var eid := int(result["eid"])
		var curve: CurveSample = result["curve"]
		if curve == null:
			_edge_curves.erase(eid)
			continue
		if result.get("paint_only", false):
			_merge_paint_parts(eid, result["parts"])
			if not _edge_curves.has(eid):
				_edge_curves[eid] = curve
			continue
		_edge_curves[eid] = curve
		var parts: Dictionary = result["parts"]
		_edge_parts[eid] = parts
		_index_part(PART_EDGE, eid, parts)
	for result in task.node_results:
		var nid := int(result["nid"])
		var parts: Dictionary = result["parts"]
		_node_parts[nid] = parts
		_index_part(PART_NODE, nid, parts)
		var crosswalks: Dictionary = result["crosswalks"]
		if crosswalks.is_empty():
			continue
		_crosswalk_parts[nid] = crosswalks
		_index_part(PART_CROSSWALK, nid, crosswalks)
	_merge_sink(task.sink)


# @AI:FN <=_merge_task paint-only result ; swap the marking layers, keep asphalt, sidewalk, median
# @AI:INVARIANT the parts dictionary is shared with the cell index: mutate in place, then reindex
func _merge_paint_parts(eid: int, paint: Dictionary) -> void:
	var parts: Dictionary = _edge_parts.get(eid, {})
	for layer in EDGE_PAINT_LAYERS:
		parts.erase(layer)
	for layer in paint:
		parts[layer] = paint[layer]
	if parts.is_empty():
		_edge_parts.erase(eid)
		_unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
		return
	_edge_parts[eid] = parts
	_index_part(PART_EDGE, eid, parts)


# @AI:FN <=_merge_task ; worker paint caches folded back, one node owns one anchor entry
func _merge_sink(sink: PaintSink) -> void:
	for nid in sink.anchors:
		_paint_anchors[int(nid)] = sink.anchors[nid]
	if not sink.transition_paints.is_empty():
		_transition_paints.append_array(sink.transition_paints)
	if not sink.crosswalk_paints.is_empty():
		_crosswalk_paints.append_array(sink.crosswalk_paints)
	if not sink.guide_points.is_empty():
		for node_id in sink.guide_points:
			var key := int(node_id)
			# @AI:WHY merge by edge+lane: a hull-less merged group fills one rep key from several tasks
			var rows: Array = _guide_points.get(key, []).duplicate()
			for row in sink.guide_points[node_id]:
				var replaced := false
				for index in rows.size():
					if int(rows[index].get("edge", -1)) == int(row.get("edge", -1)) and int(rows[index].get("lane", -1)) == int(row.get("lane", -1)):
						rows[index] = row
						replaced = true
						break
				if not replaced:
					rows.append(row)
			_guide_points[key] = rows



# @AI:BLOCK tags=junction.design,guide.line,node.merge
# @AI:FN <=_finish_rebuild ; merged group keys get a live fallback row set, every member arm owns a ball
# @AI:WHY 主线程重算: 成员任务可能不在本次作业作用域内, 只靠 worker sink 会让并入路段端点整批缺失
# @AI:INVARIANT key = group.rep ; 面板手臂先入, 成员手臂后入, 由 _merge_sink 按 edge+lane 去重
func _refresh_merged_guide_rows() -> void:
	if graph == null:
		return
	var info := _collect_node_info()
	for jid in graph.junctions:
		var group: JunctionGroup = graph.junctions[jid]
		if group == null or not group.merged:
			continue
		var key := group.rep
		var sink := PaintSink.new()
		# @AI:WHY panel first: 面板组的成员条目没有手臂, 手臂只挂在合成 NodeInfo 上
		if _renders_panel(key):
			var panel_node: NodeInfo = info.get(key)
			if panel_node != null:
				_collect_guide_points(key, panel_node, sink)
		for member in group.members:
			var node: NodeInfo = info.get(member)
			if node == null or node.arms.is_empty():
				continue
			_collect_guide_points(key, node, sink)
		# @AI:WHY erase first: 旧行可能属于已解散的并入成员, 整键重建比增量合并更稳
		_guide_points.erase(key)
		_merge_sink(sink)


# @AI:FN <=_prepare_scope ; forget one node's seam paint and vertex anchors
func _drop_node_paint(nid: int) -> void:
	_paint_anchors.erase(nid)
	if _transition_paints.is_empty():
		return
	var kept: Array[Dictionary] = []
	for paint in _transition_paints:
		if int(paint["node"]) != nid:
			kept.append(paint)
	_transition_paints = kept


# @AI:FN <=_prepare_scope ; forget one node's zebra pick records
func _drop_crosswalk_paint(nid: int) -> void:
	if _crosswalk_paints.is_empty():
		return
	var kept: Array[Dictionary] = []
	for paint in _crosswalk_paints:
		if int(paint["node"]) != nid:
			kept.append(paint)
	_crosswalk_paints = kept


# @AI:FN <=_task_edge, _task_node
# @AI:WHY empty parts are dropped: the cache must stay small on lane-only or paint-free edges
func _store_part(parts: Dictionary, layer: String, builder: SurfaceBuilder) -> void:
	if builder != null and not builder.is_empty():
		parts[layer] = builder


# @AI:FN <=_prepare_scope
func _mark_dirty(layers: PackedStringArray) -> void:
	for layer in layers:
		_dirty_layers[layer] = true


# @AI:BLOCK tags=sector,chunk,index,lod,upload,prop.bridge
# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; one name for the shared 128m cell grid
# @AI:WHY query per cell: props bucket on the same grid, two independent cull paths would disagree
func is_cell_visible(cell: Vector2i) -> bool:
	return _cell_tier.has(cell)


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; false until the first plan exists
# @AI:WHY guard: without a plan every cell would read as hidden and every tree would vanish
func has_visible_plan() -> bool:
	return not _cell_tier.is_empty()


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; plan keys as a list, caller must not mutate
# @AI:WHY list: the prop builder walks visible cells once per refresh instead of probing per cache entry
func visible_cells() -> Array[Vector2i]:
	var cells: Array[Vector2i] = []
	for cell: Vector2i in _cell_tier:
		cells.append(cell)
	return cells


# @AI:FN <=_merge_task, _unindex_part, _prune_dead_parts
# @AI:INVARIANT the parts dictionary is shared with _edge_parts/_node_parts/_crosswalk_parts: no copy lives here
# @AI:CONSTRAINT every *_parts write point must call _index_part right after the store: an unindexed
# part never reaches _compose_cell, which is why the zebra layer drew nothing until it was indexed
# @AI:WHY two records: _part_cells keeps every crossed cell for pick and for the split heuristic,
# _part_slot alone decides which chunk composes the part
func _index_part(kind: int, owner: int, parts: Dictionary) -> void:
	var handle := MeshChunkMath.part_handle(kind, owner)
	_unindex_part(handle)
	if parts.is_empty():
		return
	var box := AABB()
	var has_box := false
	for layer in parts:
		var part: SurfaceBuilder = parts[layer]
		if part == null or part.is_empty():
			continue
		if has_box:
			box = box.merge(part.bounds())
		else:
			box = part.bounds()
			has_box = true
	var cells: Array[Vector2i] = []
	if has_box:
		cells = _grid.covers(box)
	if cells.is_empty():
		return
	for base_key in cells:
		_grid.add_cell(base_key)
		if kind == PART_EDGE:
			_grid.count_edge(base_key, 1)
		var bucket: Dictionary = _cell_index.get(base_key, {})
		bucket[handle] = parts
		_cell_index[base_key] = bucket
	_part_cells[handle] = cells
	_part_aabb[handle] = box
	_part_slot[handle] = _owner_slot(box)
	_mark_chunks_dirty(box)


# @AI:FN <=_index_part ; the one slot a part owns, the chunk holding it is the only one drawing it
# @AI:WHY box centre: a part crossing a cell line still lands on exactly one slot, so the 2..4 cells
# it is indexed in cannot each paste it again
func _owner_slot(box: AABB) -> Vector2i:
	var centre := box.get_center()
	return Vector2i(floori(centre.x / OWNER_SLOT), floori(centre.z / OWNER_SLOT))


# @AI:FN <=_index_part, _prune_dead_parts ; delete must drop every cell entry of the owner
func _unindex_part(handle: int) -> void:
	if not _part_cells.has(handle):
		return
	var cells: Array = _part_cells[handle]
	var kind := handle >> PART_KIND_SHIFT
	for base_key in cells:
		var bucket: Dictionary = _cell_index.get(base_key, {})
		bucket.erase(handle)
		if kind == PART_EDGE:
			_grid.count_edge(base_key, -1)
		if bucket.is_empty():
			_cell_index.erase(base_key)
			_grid.remove_cell(base_key)
	if _part_aabb.has(handle):
		_mark_chunks_dirty(_part_aabb[handle])
	_part_cells.erase(handle)
	_part_aabb.erase(handle)
	_part_slot.erase(handle)


# @AI:FN <=_index_part, _unindex_part ; the part box touches every size, the plan keeps one
func _mark_chunks_dirty(box: AABB) -> void:
	if not box.position.is_finite() or not box.end.is_finite():
		return
	for size in SECTOR_SIZES:
		var chunk_size := float(size)
		for key in MeshChunkMath.chunk_keys_in_rect(box.position.x, box.position.z, box.end.x, box.end.z, chunk_size):
			_dirty_chunks[Vector3i(size, key.x, key.y)] = true


# @AI:FN <=setup, _begin_rebuild all branch ; full job drops the index, the build repopulates it
func _clear_sector_index() -> void:
	for layer in LAYER_ORDER:
		var sector: SectorLayer = _sector_layers.get(layer)
		if sector != null:
			sector.clear_cache()
	for id: int in _overlay_layers:
		_overlay_layers[id].clear_cache()
	_cell_index.clear()
	_part_cells.clear()
	_part_aabb.clear()
	_part_slot.clear()
	_grid.clear()
	_lod.clear()
	_dirty_chunks.clear()
	_compose_queue.clear()
	_compose_cursor = 0
	_compose_layer = 0
	_queued_scratch.clear()
	_overlay_queue.clear()
	_overlay_queued.clear()
	_overlay_dirty.clear()
	_visible_chunks.clear()
	_cell_tier.clear()
	_cull_misses.clear()
	_dirty_all_cells = true


# @AI:FN <=_compose_cell, _chunk_conflict ; base cells under one chunk key
func _base_cells_for(chunk_size: float, key: Vector2i) -> Array[Vector2i]:
	var x0 := float(key.x) * chunk_size
	var z0 := float(key.y) * chunk_size
	var last := chunk_size - 0.001
	return _grid.covers(AABB(Vector3(x0, 0.0, z0), Vector3(last, 0.0, last)))


# @AI:FN <=_upload_base_layers, _step_rebuild UPLOAD_MARKINGS phase ; dirty chunks of one layer, resumable
# @AI:WHY chunk cursor: one layer owns hundreds of chunks after a full rebuild
# @AI:INVARIANT the dirty flag clears only when the last chunk of the layer is uploaded
func _upload_layer(layer: String) -> bool:
	if not _dirty_layers.has(layer):
		return true
	if _upload_layer_name != layer:
		_upload_layer_name = layer
		_upload_chunk_keys = _collect_dirty_chunks(layer)
		_upload_cursor = 0
	var started := Time.get_ticks_usec()
	while _upload_cursor < _upload_chunk_keys.size():
		var chunk: Vector3i = _upload_chunk_keys[_upload_cursor]
		_upload_cursor += 1
		if _chunk_visible(layer, chunk):
			_upload_chunk_cell(layer, float(chunk.x), Vector2i(chunk.y, chunk.z))
		if Time.get_ticks_usec() >= _budget_deadline:
			_upload_usec += Time.get_ticks_usec() - started
			return false
	_upload_usec += Time.get_ticks_usec() - started
	_upload_layer_name = ""
	_upload_chunk_keys.clear()
	_upload_cursor = 0
	_dirty_layers.erase(layer)
	return true


# @AI:FN <=UPLOAD_BASE ; resumable two-layer pass
func _upload_base_layers() -> bool:
	while _upload_base_cursor < UPLOAD_BASE_LAYERS.size():
		if not _upload_layer(UPLOAD_BASE_LAYERS[_upload_base_cursor]):
			return false
		_upload_base_cursor += 1
	return true


# @AI:FN <=_upload_layer ; dirty chunks this layer must repaint, visible ones only
# @AI:WHY hidden chunks are evicted: a retained mesh would keep stale geometry until it shows again
func _collect_dirty_chunks(layer: String) -> Array[Vector3i]:
	var keys: Array[Vector3i] = []
	var bit := MeshChunkMath.layer_bit(layer)
	if _dirty_all_cells:
		# @AI:WHY full job: _clear_sector_index emptied the plan, so this pass yields no key here;
		# the repaint of a full job rides the compose queue that _apply_visibility fills in DETAIL
		for chunk in _visible_chunks:
			var cell: Vector3i = chunk
			if (_visible_chunks[cell] & bit) != 0:
				keys.append(cell)
		return keys
	var sector: SectorLayer = _sector_layers.get(layer)
	for chunk in _dirty_chunks:
		var cell: Vector3i = chunk
		if not _visible_chunks.has(cell) or (_visible_chunks[cell] & bit) == 0:
			if sector != null:
				sector.clear_cell(float(cell.x), Vector2i(cell.y, cell.z))
			continue
		keys.append(cell)
	return keys


# @AI:FN <=_upload_layer ; layer bit test for one chunk
func _chunk_visible(layer: String, chunk: Vector3i) -> bool:
	var mask: int = _visible_chunks.get(chunk, 0)
	return (mask & MeshChunkMath.layer_bit(layer)) != 0


# @AI:FN <=_compose_chunk, _upload_layer ; compose one cached chunk and swap its mesh
func _upload_chunk_cell(layer: String, chunk_size: float, key: Vector2i) -> void:
	var sector: SectorLayer = _sector_layers.get(layer)
	if sector == null:
		return
	var probe := Time.get_ticks_usec() if PERF_SPIKE else 0
	var surface := _compose_cell(layer, chunk_size, key)
	if PERF_SPIKE:
		var composed := Time.get_ticks_usec()
		if composed - probe >= 1000:
			print("PERF CHUNK compose layer=%s size=%.0f key=%s verts=%d cost=%.2fms" % [layer, chunk_size, str(key), surface._verts.size(), (composed - probe) / 1000.0])
	if surface.is_empty():
		sector.mark_empty(chunk_size, key)
	else:
		sector.upload_cell(chunk_size, key, surface)
	if PERF_SPIKE:
		var done := Time.get_ticks_usec()
		if done - probe >= 1000:
			print("PERF CHUNK upload layer=%s size=%.0f cost=%.2fms" % [layer, chunk_size, (done - probe) / 1000.0])


# @AI:FN <=_upload_chunk_cell ; the parts this chunk owns, seen dedup over the crossed base cells
# @AI:WHY owner filter: a part is indexed in every cell it crosses AND a subdivided cell hands its
# whole bucket to each leaf chunk, so membership alone pasted one part into 2..16 chunk meshes
# @AI:INVARIANT one part reaches one chunk mesh only, the chunk holding its _part_slot
# @AI:INVARIANT uv grid: parts are built with uv_origin 0, so every chunk shares one world uv grid
# @AI:CONSTRAINT SurfaceBuilder.append_from copies buffers, no triangle is recomputed
func _compose_cell(layer: String, chunk_size: float, key: Vector2i) -> SurfaceBuilder:
	var result := SurfaceBuilder.new(_layer_uv_scale(layer))
	var origin := Vector2(key.x, key.y) * chunk_size
	result.uv_origin = origin
	var cells := _base_cells_for(chunk_size, key)
	if cells.size() == 1:
		# @AI:WHY single base cell: handles are unique inside one bucket, so seen dedup is dead weight
		var only_bucket: Dictionary = _cell_index.get(cells[0], {})
		for handle in only_bucket:
			var id2: int = handle
			if not _chunk_owns(_part_slot[id2], chunk_size, key):
				continue
			var only_parts: Dictionary = only_bucket[id2]
			result.append_from(only_parts.get(layer))
		return result
	var seen: Dictionary[int, bool] = {}
	for base_key in cells:
		var bucket: Dictionary = _cell_index.get(base_key, {})
		for handle in bucket:
			var id: int = handle
			if seen.has(id):
				continue
			seen[id] = true
			if not _chunk_owns(_part_slot[id], chunk_size, key):
				continue
			var parts: Dictionary = bucket[id]
			result.append_from(parts.get(layer))
	return result


# @AI:FN <=_compose_cell ; does this chunk hold one owner slot whole
# @AI:INVARIANT dyadic nesting: every chunk size is a power of two multiple of OWNER_SLOT, so one
# slot sits inside exactly one chunk per size and inside that chunk's parent at every coarser size
# @AI:INVARIANT a visible cell is tiled by its own chunks, so its owner chunk always reaches the plan
func _chunk_owns(slot: Vector2i, chunk_size: float, key: Vector2i) -> bool:
	var origin := Vector2(key.x, key.y) * chunk_size
	var x := float(slot.x) * OWNER_SLOT
	var z := float(slot.y) * OWNER_SLOT
	return (
		x >= origin.x and x + OWNER_SLOT <= origin.x + chunk_size
		and z >= origin.y and z + OWNER_SLOT <= origin.y + chunk_size
	)


# @AI:FN <=_compose_cell ; uv density must match what the cached part was built with
func _layer_uv_scale(layer: String) -> float:
	if layer == LAYER_ASPHALT:
		return SurfaceBuilder.ASPHALT_UV_SCALE
	if layer == LAYER_SIDEWALK:
		return SurfaceBuilder.SIDEWALK_UV_SCALE
	return SurfaceBuilder.MARKING_UV_SCALE


# @AI:BLOCK tags=lod,visibility,plan
# @AI:FN <=_process, DETAIL ; throttled visible chunk plan, never a geometry pass
# @AI:WHY camera step, view turn + 100ms gate: the plan walks every non-empty cell and must not run per frame
# @AI:WHY track the view direction: a pure rotation keeps the camera in place yet changes the frustum
func _tick_lod() -> void:
	var now := Time.get_ticks_msec()
	var cam := _camera_position()
	var forward := _camera_forward()
	if not _lod_force:
		if now - _lod_last_ms < LOD_REFRESH_MS and cam.distance_to(_lod_cam) < LOD_MOVE_STEP and forward.dot(_lod_dir) > LOD_TURN_DOT:
			return
	_lod_force = false
	_lod_last_ms = now
	_lod_cam = cam
	_lod_dir = forward
	_rebuild_visible_plan(cam)


# @AI:FN <=_tick_lod ; viewport camera only: the builder owns no camera reference
func _camera_position() -> Vector3:
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		return cam.global_position
	if _lod_cam.is_finite():
		return _lod_cam
	return Vector3.ZERO


# @AI:FN <=_tick_lod ; camera look direction, the last one when no camera exists yet
func _camera_forward() -> Vector3:
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		return -cam.global_transform.basis.z
	if _lod_dir != Vector3.ZERO:
		return _lod_dir
	return Vector3.FORWARD


# @AI:FN <=_tick_lod ; tier per base cell, then one tier per drawn chunk area
# @AI:INVARIANT a coarse chunk is planned only when every covered cell shares its tier
# @AI:WHY merge neighbours: 9 layers times 128m chunks would triple the draw call count
func _rebuild_visible_plan(cam: Vector3) -> void:
	_cell_tier.clear()
	var cull := _update_frustum()
	for base_key in _grid.cells():
		var box := _grid.cell_aabb(base_key)
		var distance := _horizontal_distance(cam, box)
		if distance > LOD_VIEW_RADIUS:
			_cull_misses.erase(base_key)
			continue
		if cull and not _cell_survives_cull(base_key, box):
			continue
		_cell_tier[base_key] = _lod.tier_for_cell(base_key, distance)
	var plan: Dictionary[Vector3i, int] = {}
	for base_key in _cell_tier:
		var tier: int = _cell_tier[base_key]
		var chunk_size := _chunk_size_for(base_key, tier)
		if tier == 0 or chunk_size <= int(SectorGrid.BASE_CELL):
			for key in MeshChunkMath.chunk_keys_of_cell(base_key, float(chunk_size)):
				_plan_add(plan, chunk_size, key, _tier_mask(tier))
			continue
		var key := MeshChunkMath.chunk_key_of(base_key, chunk_size)
		if _chunk_conflict(chunk_size, key, tier):
			for fallback in MeshChunkMath.chunk_keys_of_cell(base_key, SectorGrid.BASE_CELL):
				_plan_add(plan, int(SectorGrid.BASE_CELL), fallback, _tier_mask(tier))
			continue
		_plan_add(plan, chunk_size, key, _tier_mask(tier))
	# @AI:WHY invalidated plan: a full job cleared the chunk table and must re-apply it once
	var changed := _dirty_all_cells or plan.size() != _visible_chunks.size()
	if not changed:
		for chunk in plan:
			var cell: Vector3i = chunk
			if _visible_chunks.get(cell, -1) != plan[cell]:
				changed = true
				break
	if not changed:
		return
	_visible_chunks = plan
	_apply_visibility(cam)


# @AI:FN <=_rebuild_visible_plan ; LOD0 follows the leaf size, coarser tiers merge cells
func _chunk_size_for(base_key: Vector2i, tier: int) -> int:
	if tier == 0:
		return int(_grid.leaf_size(base_key))
	return int(_lod.cell_size_for_tier(tier))


# @AI:FN <=_rebuild_visible_plan ; a merged chunk must not swallow a finer tier cell
func _chunk_conflict(chunk_size: int, key: Vector2i, tier: int) -> bool:
	for base_key in _base_cells_for(float(chunk_size), key):
		if _cell_tier.has(base_key) and _cell_tier[base_key] != tier:
			return true
	return false


# @AI:FN <=_rebuild_visible_plan ; one chunk entry, masks union over the shared area
func _plan_add(plan: Dictionary[Vector3i, int], chunk_size: int, key: Vector2i, mask: int) -> void:
	var chunk := Vector3i(chunk_size, key.x, key.y)
	plan[chunk] = plan.get(chunk, 0) | mask


# @AI:FN <=_apply_visibility ; layer bit mask of one tier
func _tier_mask(tier: int) -> int:
	var mask := 0
	for layer in _lod.layers_for_tier(tier):
		mask |= MeshChunkMath.layer_bit(layer)
	return mask


# @AI:FN <=_rebuild_visible_plan ; visibility toggles only, missing meshes go to the queue
# @AI:WHY pooled instances: a tier switch reuses the node, only mesh and visible change
# @AI:WHY cached show: a chunk that left the frustum and came back must not compose again
func _apply_visibility(cam: Vector3) -> void:
	_compose_cam = cam
	_keep_pending_compose()
	for layer in LAYER_ORDER:
		var sector: SectorLayer = _sector_layers.get(layer)
		if sector == null:
			continue
		var bit := MeshChunkMath.layer_bit(layer)
		# @AI:WHY one scratch probe: a fresh dictionary per layer allocated 9 times per plan refresh
		_wanted_scratch.clear()
		for chunk in _visible_chunks:
			var cell: Vector3i = chunk
			if (_visible_chunks[cell] & bit) == 0:
				continue
			_wanted_scratch[cell] = true
			var key := Vector2i(cell.y, cell.z)
			# @AI:WHY invalidated index: a full job rebuilt every part, so a kept chunk mesh is stale
			if _dirty_all_cells or not sector.has_cell(float(cell.x), key):
				_enqueue_compose(cell)
			else:
				sector.show_cell(float(cell.x), key)
		# @AI:WHY deferred: the old chunk keeps drawing until the compose drain lands its replacement
		sector.hide_others(_wanted_scratch)
	_queue_overlay_visibility()
	_sort_compose_queue()
	if _compose_queue.is_empty():
		_flush_deferred_hides()


# @AI:FN <=_apply_visibility ; the unfinished tail survives a plan refresh, stale ids are dropped
# @AI:WHY no reset: a refresh every 100ms would restart the queue and starve the far chunks
func _keep_pending_compose() -> void:
	var pending: Array[Vector3i] = []
	for index in range(_compose_cursor, _compose_queue.size()):
		var waiting: Vector3i = _compose_queue[index]
		if _visible_chunks.has(waiting):
			pending.append(waiting)
	_compose_queue = pending
	_compose_cursor = 0
	_compose_layer = 0
	_queued_scratch.clear()
	for chunk in _compose_queue:
		_queued_scratch[chunk] = true


# @AI:FN <=_apply_visibility ; a chunk joins the queue once, the drain clears it
func _enqueue_compose(chunk: Vector3i) -> void:
	if _queued_scratch.has(chunk):
		return
	_queued_scratch[chunk] = true
	_compose_queue.append(chunk)


# @AI:FN <=_apply_visibility ; near chunks compose first, a far hole stays unnoticed
func _sort_compose_queue() -> void:
	if _compose_queue.size() > 1:
		_compose_queue.sort_custom(_chunk_nearer)


# @AI:FN <=_sort_compose_queue ; flat squared distance from the chunk centre to the camera
func _chunk_nearer(a: Vector3i, b: Vector3i) -> bool:
	return _chunk_distance(a) < _chunk_distance(b)


# @AI:FN <=_chunk_nearer ; squared XZ distance, no sqrt per comparison
func _chunk_distance(chunk: Vector3i) -> float:
	var edge := float(chunk.x)
	var dx := (float(chunk.y) + 0.5) * edge - _compose_cam.x
	var dz := (float(chunk.z) + 0.5) * edge - _compose_cam.z
	return dx * dx + dz * dz


# @AI:FN <=_apply_visibility, _drain_compose ; swap in every deferred chunk only once nothing waits
func _flush_deferred_hides() -> void:
	for layer in LAYER_ORDER:
		var sector: SectorLayer = _sector_layers.get(layer)
		if sector != null:
			sector.flush_deferred()
	for id: int in _overlay_layers:
		_overlay_layers[id].flush_deferred()


# @AI:FN <=_process ; compose visible chunks that carry no mesh yet, one budget slice
# @AI:WHY layer cursor: one chunk spans up to 9 layers, draining a whole chunk cost 1~2ms per frame
func _drain_compose() -> void:
	if _compose_cursor >= _compose_queue.size():
		_compose_queue.clear()
		_compose_cursor = 0
		_compose_layer = 0
		# @AI:WHY here: every wanted chunk is drawn, the replaced chunks can hide without a hole
		_flush_deferred_hides()
		return
	var deadline := Time.get_ticks_usec() + COMPOSE_BUDGET_USEC
	while _compose_cursor < _compose_queue.size():
		var chunk: Vector3i = _compose_queue[_compose_cursor]
		var mask: int = _visible_chunks.get(chunk, 0)
		if mask == 0:
			_compose_cursor += 1
			_compose_layer = 0
			continue
		while _compose_layer < LAYER_ORDER.size():
			var index := _compose_layer
			_compose_layer += 1
			if (mask & (1 << index)) == 0:
				continue
			_upload_chunk_cell(LAYER_ORDER[index], float(chunk.x), Vector2i(chunk.y, chunk.z))
			if Time.get_ticks_usec() >= deadline:
				return
		_compose_cursor += 1
		_compose_layer = 0
	_compose_queue.clear()
	_compose_cursor = 0
	_flush_deferred_hides()


# @AI:BLOCK tags=overlay,chunk,sector,upload
# @AI:FN <=_process ; overlay chunk meshes follow the plan inside the compose budget
# @AI:WHY budget: a camera step can flip hundreds of overlay cells at once
func _drain_overlay() -> void:
	if _overlay_queue.is_empty():
		return
	var deadline := Time.get_ticks_usec() + COMPOSE_BUDGET_USEC
	while not _overlay_queue.is_empty():
		var cell: Vector2i = _overlay_queue.pop_back()
		_overlay_queued.erase(cell)
		_sync_overlay_cell(cell)
		if Time.get_ticks_usec() >= deadline:
			return


# @AI:FN <=_drain_overlay ; one base cell, every overlay id: upload when wanted, hide otherwise
# @AI:INVARIANT has_cell guard: an unchanged visible cell keeps its mesh across plan refreshes
# @AI:WHY dirty swap: a repainted cell keeps its old mesh until this upload, so no sticker blinks
# @AI:WHY hide not clear: the cached surface survives, a returning cell shows without a re-upload
func _sync_overlay_cell(cell: Vector2i) -> void:
	var wanted := _overlay_cell_visible(cell)
	var dirty := _overlay_dirty.has(cell)
	_overlay_dirty.erase(cell)
	for id: int in _overlay_layers:
		var sector: SectorLayer = _overlay_layers[id]
		var buckets: Dictionary = _overlay_cells.get(id, {})
		var surface: SurfaceBuilder = buckets.get(cell)
		var composed := surface != null and not surface.is_empty()
		if wanted and composed:
			if dirty or not sector.has_cell(SectorGrid.BASE_CELL, cell):
				sector.upload_cell(SectorGrid.BASE_CELL, cell, surface)
			else:
				sector.show_cell(SectorGrid.BASE_CELL, cell)
			continue
		# @AI:WHY dirty clears: a hidden cell that lost its content must not keep the old mesh
		if composed and not dirty:
			sector.hide_cell(SectorGrid.BASE_CELL, cell)
		else:
			sector.clear_cell(SectorGrid.BASE_CELL, cell)


# @AI:FN <=_sync_overlay_cell ; overlays draw on the near and mid tiers only
# @AI:WHY no far tier: a 128m decal chunk at 1km is a sub-pixel smear that only costs a draw call
func _overlay_cell_visible(cell: Vector2i) -> bool:
	var tier := int(_cell_tier.get(cell, -1))
	return tier == 0 or tier == 1


# @AI:FN <=_rebuild_visible_plan ; flat distance from the camera to a cell box, y ignored
func _horizontal_distance(point: Vector3, box: AABB) -> float:
	var dx := maxf(maxf(box.position.x - point.x, 0.0), point.x - box.end.x)
	var dz := maxf(maxf(box.position.z - point.z, 0.0), point.z - box.end.z)
	return sqrt(dx * dx + dz * dz)


# @AI:FN <=_rebuild_visible_plan ; world planes of the active camera, empty array means cull off
# @AI:WHY engine planes: Godot derives them from projection * inverse view, no manual math to drift
# @AI:WHY flip: Godot returns outward normals, the box test below expects the inside as positive
func _update_frustum() -> bool:
	_frustum_planes.clear()
	var cam := get_viewport().get_camera_3d()
	if cam == null:
		return false
	var planes := cam.get_frustum()
	if planes.is_empty():
		return false
	var probe := cam.global_position - cam.global_transform.basis.z * 2.0
	for index in planes.size():
		var plane: Plane = planes[index]
		if plane.distance_to(probe) < 0.0:
			plane = Plane(-plane.normal, -plane.d)
		_frustum_planes.append(plane)
	return true


# @AI:FN <=_rebuild_visible_plan ; padded box test plus a hidden streak so a turn cannot thrash
# @AI:WHY streak: leaving the plan costs a deferred hide plus a draw call, a short turn must not spend it
func _cell_survives_cull(base_key: Vector2i, box: AABB) -> bool:
	if _box_overlaps_frustum(box.grow(FRUSTUM_PAD)):
		_cull_misses.erase(base_key)
		return true
	var misses := int(_cull_misses.get(base_key, 0)) + 1
	_cull_misses[base_key] = misses
	return misses < FRUSTUM_CULL_PLANS


# @AI:FN <=_cell_survives_cull ; positive vertex test: six dot products per cell, no corner loop
func _box_overlaps_frustum(box: AABB) -> bool:
	for plane in _frustum_planes:
		var normal := plane.normal
		var support := Vector3(
			box.end.x if normal.x >= 0.0 else box.position.x,
			box.end.y if normal.y >= 0.0 else box.position.y,
			box.end.z if normal.z >= 0.0 else box.position.z)
		if plane.distance_to(support) < 0.0:
			return false
	return true



# @AI:BLOCK tags=tangent,node
# @AI:FN <=_collect_node_info first ; only fully-auto matching degree-2 nodes share one travel tangent
# @AI:WHY a shared tangent dragged the neighbour out of shape: manual and banded ends keep their own dir
# @AI:INVARIANT manual and banded seams are stitched by _build_transition instead of forced parallel
func _resolve_node_tangents() -> void:
	_node_tangent_override.clear()
	_seam_band_nodes.clear()
	for nid in graph.nodes:
		if graph.degree(nid) != DEGREE_PASS_THROUGH:
			continue
		var inc := graph.incident_edges(nid)
		var e1 := inc[0]
		var e2 := inc[1]
		if graph.edges[e1].manual_curve or graph.edges[e2].manual_curve:
			continue
		# @AI:WHY a band already bridges width, lane and form deltas: sharing the tangent only bent the far end
		if _seam_band_expected(nid, e1, e2):
			_seam_band_nodes[nid] = true
			continue
		var travel := _shared_travel(nid, e1, e2)
		if travel.length() < RoadGeometry.EPS:
			continue
		var dirs: Dictionary[int, Vector3] = {}
		dirs[e1] = -travel
		dirs[e2] = travel
		_node_tangent_override[nid] = dirs


# @AI:FN <=_resolve_node_tangents ; mirrors _arm_attributes_match from raw edge data only
# @AI:INVARIANT curve-free: runs before any ArmInfo or CurveSample exists
# @AI:WHY slides and face offsets also push the two faces apart, so they earn a band too
func _seam_band_expected(nid: int, e1: int, e2: int) -> bool:
	if not _arm_attributes_match(_raw_arm(nid, e1), _raw_arm(nid, e2)):
		return true
	var edge1 := _snap_edge(e1)
	var edge2 := _snap_edge(e2)
	if edge1 == null or edge2 == null:
		return true
	var at_b1 := edge1.b == nid
	var at_b2 := edge2.b == nid
	if absf(edge1.get_slide(at_b1) - edge2.get_slide(at_b2)) > TRANSITION_EPS:
		return true
	return absf(edge1.get_offset(at_b1) - edge2.get_offset(at_b2)) > TRANSITION_EPS


# @AI:FN <=_seam_band_expected ; minimal arm: own-chord dir plus the face parameters only
func _raw_arm(nid: int, eid: int) -> ArmInfo:
	var edge := _snap_edge(eid)
	var arm := ArmInfo.new(eid, _raw_outward(nid, eid))
	arm.at_a = edge.a == nid
	arm.half_width = edge.width * 0.5
	# @AI:WHY mirrored at the b end: arm-left width acts on edge sidewalk_right
	if arm.at_a:
		arm.sidewalk_left = edge.sidewalk_left
		arm.sidewalk_right = edge.sidewalk_right
	else:
		arm.sidewalk_left = edge.sidewalk_right
		arm.sidewalk_right = edge.sidewalk_left
	return arm


# @AI:FN <=_resolve_node_tangents ; explicit edge tangent > chord through both neighbours
# @AI:INVARIANT manual edges never reach here: they keep their own endpoint dirs
func _shared_travel(nid: int, e1: int, e2: int) -> Vector3:
	var ov1 := _edge_override(nid, e1)
	if ov1 != Vector3.ZERO:
		return (-ov1).normalized()
	var ov2 := _edge_override(nid, e2)
	if ov2 != Vector3.ZERO:
		return ov2.normalized()
	# @AI:WHY both auto: chord through both neighbour nodes keeps the seam straight
	var other1 := _snap_other(e1, nid)
	var other2 := _snap_other(e2, nid)
	var chord := RoadGeometry.arm_outward_chord(_snap_node(other2), _snap_node(other1))
	if chord == Vector3.ZERO:
		return (-_raw_outward(nid, e1)).normalized()
	return chord


# @AI:FN <=_collect_node_info, _sample_edge ; single source of endpoint tangents
# @AI:SYNC road_graph.gd:set_edge_tangents
# @AI:WHY hull/trim and sweep must share one resolved dir, else ends rotate apart
# @AI:WHY no chord fallback: banded and manual ends keep their own dir instead of the shared one
func _outward(nid: int, eid: int) -> Vector3:
	if _node_tangent_override.has(nid):
		var table := _node_tangent_override[nid]
		if table.has(eid):
			return table[eid]
	return _raw_outward(nid, eid)


# @AI:FN <=_raw_outward, _sample_edge ; explicit edge-level reload only
func _edge_override(nid: int, eid: int) -> Vector3:
	var edge := _snap_edge(eid)
	if edge == null:
		return Vector3.ZERO
	var ov := edge.get_tangent(nid)
	if ov.length() < RoadGeometry.EPS:
		return Vector3.ZERO
	return ov.normalized()


# @AI:FN <=_outward, _resolve_node_tangents ; edge override > manual ctrl > baseline
func _raw_outward(nid: int, eid: int) -> Vector3:
	var ov := _edge_override(nid, eid)
	if ov != Vector3.ZERO:
		return ov
	var edge := _snap_edge(eid)
	if edge == null:
		return Vector3.FORWARD
	if edge.manual_curve:
		var offset := edge.ctrl_a if nid == edge.a else edge.ctrl_b
		if offset.length() > RoadGeometry.EPS:
			return offset.normalized()
	var other := _snap_other(eid, nid)
	var chord := RoadGeometry.arm_outward_chord(_snap_node(other), _snap_node(nid))
	if chord == Vector3.ZERO:
		return Vector3.FORWARD
	return chord


# @AI:FN <=_sample_edge auto-curve lengths ; degree-2 scaled by neighbour span, clamped
func _handle_length(nid: int, eid: int, chord_len: float) -> float:
	# @AI:WHY banded and endpoint nodes size the handle locally: a neighbour move must not reshape this curve
	if _snap_degree(nid) != DEGREE_PASS_THROUGH or _seam_band_nodes.has(nid):
		return chord_len / HANDLE_LENGTH_DIVISOR
	var other_edge := -1
	for inc in _snap_incident(nid):
		if inc != eid:
			other_edge = inc
			break
	if other_edge == -1:
		return chord_len / HANDLE_LENGTH_DIVISOR
	var current_other := _snap_other(eid, nid)
	var previous := _snap_other(other_edge, nid)
	var span := _snap_node(current_other).distance_to(_snap_node(previous)) / HANDLE_CHORD_DIVISOR
	return clampf(span, chord_len * HANDLE_MIN_RATIO, chord_len * HANDLE_MAX_RATIO)



# @AI:BLOCK tags=sample,curve,control.point,curve.cache
# @AI:FN <=rebuild, get_edge_control_points, get_arm_face
# @AI:INVARIANT manual handles are endpoint-relative offsets
# @AI:WHY trim/insets copied from node info: arc hidden under junction asphalt
# @AI:WHY cache: a drag resamples only the edges it moved, the rest reuse polyline and arclength
# @AI:HAZARD use_cache = false on worker threads: _edge_geo is a main-thread table
func _sample_edge(eid: int, info: Dictionary[int, NodeInfo], use_cache := true) -> CurveSample:
	var edge := _snap_edge(eid)
	if edge == null:
		return null
	var a_id := edge.a
	var b_id := edge.b
	var a_pos := _snap_node(a_id)
	var b_pos := _snap_node(b_id)
	var chord := b_pos - a_pos
	var length := chord.length()
	if length < MIN_EDGE_LENGTH:
		return null
	var c1: Vector3
	var c2: Vector3
	# @AI:WHY resolved once per end: controls and end dirs read the same outward
	var start_out := _outward(a_id, eid)
	var end_out := _outward(b_id, eid)
	if edge.manual_curve:
		c1 = a_pos + edge.ctrl_a
		c2 = b_pos + edge.ctrl_b
	else:
		c1 = a_pos + start_out * _handle_length(a_id, eid, length)
		c2 = b_pos + end_out * _handle_length(b_id, eid, length)
	# @AI:WHY end_dir = b - c2 (incoming direction): sweep needs the travel-side lateral
	# @AI:WHY resolved via _outward: node reload must steer manual curves too
	var start_dir := start_out
	var end_dir := -end_out
	if start_dir.length() < RoadGeometry.EPS:
		start_dir = chord.normalized()
	else:
		start_dir = start_dir.normalized()
	if end_dir.length() < RoadGeometry.EPS:
		end_dir = chord.normalized()
	else:
		end_dir = end_dir.normalized()
	# @AI:WHY cache hit: the cubic inputs are identical, so the polyline cannot differ
	var geo: CurveGeo = null
	if use_cache:
		geo = _edge_geo.get(eid)
	if geo == null or not geo.matches_planar(a_pos, c1, c2, b_pos):
		# @AI:WHY sagitta driven: a 1m connector no longer pays 8 steps, a long bend keeps its arc
		# @AI:WHY endpoint band comes from sample_cubic: junction trim walks samples from the face
		var sampled := RoadSampler.sample_cubic(a_pos, c1, c2, b_pos, CURVE_SAGITTA)
		var samples := sampled.points
		geo = CurveGeo.new()
		geo.p0 = a_pos
		geo.ctrl_a = c1
		geo.ctrl_b = c2
		geo.p3 = b_pos
		geo.planar = samples
		# @AI:WHY cached with the polyline: both derive from the same planar cubic
		geo.params = sampled.params
		# @AI:WHY fused arclength: cum feeds clip_curve binary search, no second polyline pass
		geo.cum.resize(samples.size())
		geo.cum[0] = 0.0
		var acc := 0.0
		for i in range(1, samples.size()):
			acc += samples[i - 1].distance_to(samples[i])
			geo.cum[i] = acc
		geo.total = acc
		if use_cache:
			_edge_geo[eid] = geo
	# @AI:WHY separate elevation signature: a ramp edit rewrites y only, the planar polyline stays valid
	var span := maxf(geo.total, RoadGeometry.MIN_LENGTH)
	var h_a := _snap_height(a_id)
	var h_b := _snap_height(b_id)
	var m_a := _limit_tangent(_end_grade(eid, edge, a_id, false, span) * span, h_a, h_b)
	var m_b := _limit_tangent(_end_grade(eid, edge, b_id, true, span) * span, h_a, h_b)
	if geo.points.is_empty() or geo.h_a != h_a or geo.h_b != h_b or geo.m_a != m_a or geo.m_b != m_b:
		geo.points = _apply_elevation(geo.planar, geo.cum, span, h_a, h_b, m_a, m_b)
		geo.h_a = h_a
		geo.h_b = h_b
		geo.m_a = m_a
		geo.m_b = m_b
	var curve := CurveSample.new()
	curve.a = a_id
	curve.b = b_id
	curve.p0 = a_pos
	curve.p3 = b_pos
	curve.ctrl_a = c1
	curve.ctrl_b = c2
	curve.start_dir = start_dir
	curve.end_dir = end_dir
	curve.manual = edge.manual_curve
	curve.half_width = edge.width * 0.5
	curve.points = geo.points
	curve.cum = geo.cum
	curve.params = geo.params
	curve.total = geo.total
	# @AI:VAR corner insets keep arm sidewalk ribbons out of the junction pocket square
	var node_a: NodeInfo = info[a_id]
	var node_b: NodeInfo = info[b_id]
	curve.trim_a = node_a.get_trim(eid)
	curve.trim_b = node_b.get_trim(eid)
	curve.inset_left_a = node_a.get_inset_left(eid)
	curve.inset_right_a = node_a.get_inset_right(eid)
	curve.inset_left_b = node_b.get_inset_left(eid)
	curve.inset_right_b = node_b.get_inset_right(eid)
	curve.offset_a = edge.offset_a
	curve.offset_b = edge.offset_b
	return curve


# @AI:FN <=_sample_edge ; copy with y written on every sample so at_height lifts inherit the grade
# @AI:INVARIANT cum keeps the planar arc length: trims, clips and markings never shift
# @AI:WHY cubic Hermite: a ramp eases out of the node instead of kinking at the seam
# @AI:WHY returns a copy: the planar polyline stays cached and unmodified
func _apply_elevation(planar: PackedVector3Array, cum: PackedFloat32Array, span: float, h_a: float, h_b: float, m_a: float, m_b: float) -> PackedVector3Array:
	var points := planar
	for i in points.size():
		var t := clampf(cum[i] / span, 0.0, 1.0)
		var point := points[i]
		point.y = MeshChunkMath.hermite_scalar(h_a, h_b, m_a, m_b, t)
		points[i] = point
	return points


# @AI:FN <=_apply_elevation ; monotone limit: a tangent may not overshoot the end heights
# @AI:WHY without it a level edge next to a ramp inherits the through grade and dives below ground
func _limit_tangent(m: float, h_a: float, h_b: float) -> float:
	var delta := h_b - h_a
	if is_zero_approx(delta):
		return 0.0
	if delta > 0.0:
		return clampf(m, 0.0, 3.0 * delta)
	return clampf(m, 3.0 * delta, 0.0)


# @AI:FN <=_apply_elevation ; outward slope at one end, blended toward 0 by the ease length
# @AI:WHY deg-2 shares the through grade: both incident edges compute the same value, no kink
# @AI:INVARIANT vertical_curve / span = 1 makes the road leave the node perfectly level
func _end_grade(eid: int, edge: RoadEdge, nid: int, at_b: bool, span: float) -> float:
	var grade := 0.0
	if _snap_degree(nid) == DEGREE_PASS_THROUGH:
		var far := _snap_other(eid, nid)
		var neighbour := -1
		for inc in _snap_incident(nid):
			if inc != eid:
				neighbour = inc
				break
		var far_other := _snap_other(neighbour, nid) if neighbour != -1 else -1
		if far != -1 and far_other != -1:
			var reach := span + RoadGeometry.flat_distance(_snap_node(nid), _snap_node(far_other))
			if reach > RoadGeometry.MIN_LENGTH:
				grade = (_snap_height(far) - _snap_height(far_other)) / reach
	if at_b:
		grade = -grade
	var ease := clampf(edge.get_vertical_curve(at_b) / span, 0.0, 1.0)
	return lerpf(grade, 0.0, ease)


# @AI:FN <=main.gd curve markers, handle drag
# @AI:HAZARD recomputes node info: O(E) per call; click-rate usage only
func get_edge_control_points(eid: int) -> CurveSample:
	if graph == null or not graph.edges.has(eid):
		return null
	var info := _collect_node_info()
	return _sample_edge(eid, info)


# @AI:FN <=selection_presenter.gd:_build_junction_arms, _rebuild_arm_handles ; arm face frame for gizmos
# @AI:INVARIANT center == arm end node + outward*trim + left*lateral
# @AI:WHY group aware: a panel owns every member arm, a hull-less merge owns one arm per member info
# @AI:HAZARD recomputes node info: O(E) per call; selection/graph-change rate only
func get_arm_face(nid: int, eid: int) -> ArmFace:
	if graph == null or not graph.nodes.has(nid) or not graph.edges.has(eid):
		return null
	var info := _collect_node_info()
	var rep := graph.junction_rep(nid) if graph.is_junction_member(nid) else nid
	var node: NodeInfo = info.get(rep)
	var arm := _find_arm(node, eid)
	# @AI:WHY fallback: a hull-less merged group keeps every arm on its own member info
	if arm == null and graph.is_junction_member(nid):
		var memb_edge: RoadEdge = graph.edges[eid]
		for end_nid in PackedInt32Array([memb_edge.a, memb_edge.b]):
			if graph.junction_rep(end_nid) != rep:
				continue
			var end_node: NodeInfo = info.get(_render_owner(end_nid))
			var found := _find_arm(end_node, eid)
			if found == null:
				continue
			node = end_node
			arm = found
			break
	if node == null or arm == null:
		return null
	var curve := _sample_edge(eid, info)
	if curve == null:
		return null
	var at_a := arm.at_a
	# @AI:WHY the arm end, not the info key: a group face sits at its own member node
	var end := curve.a if at_a else curve.b
	if not graph.nodes.has(end):
		return null
	var edge := graph.edges[eid]
	var trim := node.get_trim(eid)
	var tangent := (curve.start_dir if at_a else curve.end_dir).normalized()
	var left := RoadGeometry.lateral(tangent)
	var outward := tangent if at_a else -tangent
	var lateral := curve.offset_a if at_a else curve.offset_b
	var face := ArmFace.new()
	face.center = graph.nodes[end] + outward * trim + left * lateral
	# @AI:WHY node elevation: the gizmo must grab the face where the ramp actually leaves it
	face.center.y = graph.get_node_height(end)
	face.outward = outward
	face.left = left
	face.half_width = edge.width * 0.5
	face.lateral = lateral
	face.slide = edge.get_slide(not at_a)
	return face


# @AI:FN <=get_arm_face ; first arm of this info entry that leaves through eid
func _find_arm(node: NodeInfo, eid: int) -> ArmInfo:
	if node == null:
		return null
	for candidate in node.arms:
		if candidate.edge_id == eid:
			return candidate
	return null


# @AI:FN <=selection_presenter.gd:_build_junction_markings ; seam pairs the transition node really paints
# @AI:WHY HUD must mirror _build_transition_markings: a row that paints nothing must not exist
# @AI:HAZARD recomputes node info: O(E) per call, selection/HUD refresh rate only
func get_transition_seams(nid: int) -> Array[Dictionary]:
	var seams: Array[Dictionary] = []
	if graph == null or not graph.nodes.has(nid):
		return seams
	var node: NodeInfo = _collect_node_info().get(nid)
	if node == null or node.arms.size() != DEGREE_PASS_THROUGH or node.transition_length <= 0.0:
		return seams
	var start_specs := _arm_marking_specs(node.arms[0], -1.0)
	var end_specs := _arm_marking_specs(node.arms[1], 1.0)
	if start_specs.is_empty() or end_specs.is_empty():
		return seams
	var seen: Dictionary[String, bool] = {}
	for pairing in _pair_specs(start_specs, end_specs):
		var from_spec: SeamSpec = pairing["from"]
		var to_spec: SeamSpec = pairing["to"]
		# @AI:WHY deleted seam: a NONE override paints nothing, so its HUD row must vanish
		if graph.get_transition_form(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot) == RoadEdge.MarkingForm.NONE:
			continue
		var id := "%d:%d|%d:%d" % [from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot]
		if seen.has(id):
			continue
		seen[id] = true
		seams.append({
			"edge_a": from_spec.edge,
			"slot_a": from_spec.slot,
			"edge_b": to_spec.edge,
			"slot_b": to_spec.slot,
		})
	return seams



# @AI:BLOCK tags=node.info,arm.face,node.info.scope
# @AI:FN <=rebuild, get_edge_control_points, get_arm_face ; derives arms, trim, loop and bands
# @AI:INVARIANT trim = max(own half width, every apex projection + CORNER_RADIUS), one pass
# @AI:WHY shared corners kill the road/junction seam: both meshes use identical points
# @AI:WHY three passes: the pair budget needs both raw trims before any face is placed
# @AI:INVARIANT a junction member owns no arms: its panel, bands and dead end belong to the group rep
# @AI:WHY incremental: only the panels of this job are derived, the rest keep hull and corner bands
func _collect_node_info() -> Dictionary[int, NodeInfo]:
	# @AI:WHY reuse the frozen info: recomputing would clear the tangent tables a worker is reading
	if snap != null:
		return snap.info
	if not _info_dirty:
		# @AI:WHY count guard: a node added after the last rebuild must not crash the trim lookup
		if _info_cache.size() == graph.nodes.size():
			return _info_cache
		_info_dirty = true
	_resolve_node_tangents()
	# @AI:VAR empty scope = full rebuild: first build, node add/remove, or a broken job view
	var scope := _info_scope_reps()
	if scope.is_empty():
		_info_cache.clear()
		scope = _info_all_reps()
	_info_rebuild_nodes(scope)
	var info := _info_cache
	_info_rebuild_arms(scope)
	# @AI:VAR one curve per rebuilt panel arm; an untouched edge keeps its cached sample
	var curves := _info_scope_curves(scope)
	# @AI:VAR pass 1: raw trims + hull corners; no face is placed yet
	var corners_by_node: Dictionary[int, PackedVector3Array] = {}
	var raw_trim: Dictionary[int, Vector2] = {}
	for nid in scope:
		var node: NodeInfo = info[nid]
		node.arms.sort_custom(_arm_angle_less)
		# @AI:VAR deg-2 mismatch splits the vertex: both faces + a transition band
		if node.arms.size() == DEGREE_PASS_THROUGH:
			node.transition_length = _transition_length(nid, node, curves)
		var corners: PackedVector3Array = []
		if node.is_junction():
			corners = _junction_corners(node)
			# @AI:WHY before the trim pass: a nose apex must not stretch the cut of its arms
			_drop_nose_corners(node, corners)
			corners_by_node[nid] = corners
		# @AI:VAR group cut budget: every apex reach plus half the widest arm, shared by all members
		# @AI:WHY d_clip = d_max + 0.5 * max_width: one ring cut keeps the group hull convex
		var clip := _group_clip(node, corners) if node.junction else INF
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			# @AI:VAR slide pulls the end face back; normalised to this arm end
			var slide := graph.edges[arm.edge_id].get_slide(not arm.at_a)
			var trim := 0.0
			if node.is_junction():
				# @AI:WHY own apexes: a group arm is cut to its two miters, not to the ring maximum
				var own := _own_corners(node, corners, arm) if node.junction else corners
				trim = minf(_junction_trim(node, own, arm, curve), clip)
			elif node.transition_length > 0.0:
				trim = node.transition_length * 0.5
			trim += slide
			var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
			if arm.at_a:
				pair.x = trim
			else:
				pair.y = trim
			raw_trim[arm.edge_id] = pair
	# @AI:VAR pass 1.5: too-short edge -> junction ends absorb, hull bridges the mouth
	# @AI:WHY clamping alone pulled the face inside the hull and notched every neighbor
	for nid in scope:
		var short_node: NodeInfo = info[nid]
		if not short_node.is_junction():
			continue
		for short_arm in short_node.arms:
			var short_curve: CurveSample = curves.get(short_arm.edge_id)
			if short_curve == null:
				continue
			var short_pair: Vector2 = raw_trim.get(short_arm.edge_id, Vector2.ZERO)
			if short_pair.x + short_pair.y > short_curve.total - MIN_MID_SEGMENT:
				short_arm.absorbed = true
	# @AI:VAR pass 2: drawable trims, clamped per end, then scaled to the pair budget
	for nid in scope:
		var node: NodeInfo = info[nid]
		# @AI:WHY junction ratio: a group face may reach further than a plain node end
		var ratio := JunctionConfig.max_trim_ratio if node.junction else TRIM_MAX_RATIO
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				node.trim[arm.edge_id] = 0.0
				continue
			var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
			var trim := pair.x if arm.at_a else pair.y
			node.trim[arm.edge_id] = minf(trim, curve.total * ratio)
	for eid in curves:
		var curve: CurveSample = curves[eid]
		if curve == null:
			continue
		var node_a := _trim_owner(info, curve.a)
		var node_b := _trim_owner(info, curve.b)
		if node_a == null or node_b == null:
			continue
		var sum := node_a.get_trim(eid) + node_b.get_trim(eid)
		var budget := maxf(curve.total - MIN_MID_SEGMENT, 0.0)
		if sum <= budget or sum <= 0.0:
			continue
		var scale := budget / sum
		node_a.trim[eid] = node_a.get_trim(eid) * scale
		node_b.trim[eid] = node_b.get_trim(eid) * scale
	# @AI:WHY mirror after the budget: _sample_edge reads the member entry, the panel reads the group
	for nid in scope:
		var group_node: NodeInfo = info[nid]
		if not group_node.junction:
			continue
		for arm in group_node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			var reach := group_node.get_trim(arm.edge_id)
			arm.face_reach = reach
			var member_node: NodeInfo = info.get(curve.a if arm.at_a else curve.b)
			if member_node != null and member_node != group_node:
				member_node.trim[arm.edge_id] = reach
	# @AI:VAR pass 3: end faces, ribbons and the junction loop from the final trims
	for nid in scope:
		var node: NodeInfo = info[nid]
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				arm.c_left = node.pos
				arm.c_right = node.pos
				continue
			# @AI:WHY the arm end, not the info key: a group face sits at its own member node
			var end_nid := curve.a if arm.at_a else curve.b
			var trim := node.get_trim(arm.edge_id)
			var end_corners := _end_corners(curve, end_nid, trim, arm.half_width)
			arm.c_left = end_corners[0]
			arm.c_right = end_corners[1]
			# @AI:VAR real face tangent drives the seam Hermite: linear arm.dir leaves gaps
			arm.tangent = _end_tangent(curve, end_nid, trim)
			if arm.tangent.length() < RoadGeometry.EPS:
				arm.tangent = arm.dir
		# @AI:WHY inset stays 0: corner bands begin exactly on the ribbon start faces
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			var end_nid := curve.a if arm.at_a else curve.b
			var trim := node.get_trim(arm.edge_id)
			var start_left := _sidewalk_start(curve, end_nid, trim, arm.half_width, arm.sidewalk_left, 0.0, 1.0)
			var start_right := _sidewalk_start(curve, end_nid, trim, arm.half_width, arm.sidewalk_right, 0.0, -1.0)
			if start_left.size() == 2:
				arm.set_start_left(start_left[0], start_left[1])
			if start_right.size() == 2:
				arm.set_start_right(start_right[0], start_right[1])
		# @AI:WHY degree<3 owns no loop: deg-2 mismatch is handled by _build_transition
		if not node.is_junction():
			continue
		node.hull = _build_junction_loop(node, corners_by_node.get(nid, PackedVector3Array()))
	_info_dirty = false
	return info


# @AI:FN <=_collect_node_info ; panels to rebuild this job, empty = full rebuild
# @AI:INVARIANT same scope as the mesh job: a panel whose part is not re-meshed keeps its old info
# @AI:WHY not global: one drag used to rebuild 64 panels and 36 junction hulls for 2..4 moved edges
func _info_scope_reps() -> PackedInt32Array:
	# @AI:WHY phase guard: a getter outside COLLECT holds the previous job scope, only a full pass is safe
	# @AI:WHY count guard: a node added or removed leaves a hole the patch cannot fill
	if _phase != RebuildPhase.COLLECT or _job_all or _info_cache.size() != graph.nodes.size():
		return PackedInt32Array()
	var seeds := PackedInt32Array()
	seeds.append_array(_job_nodes)
	seeds.append_array(_job_face_nodes)
	for eid in _job_edges:
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			return PackedInt32Array()
		seeds.append(edge.a)
		seeds.append(edge.b)
	if seeds.is_empty():
		return PackedInt32Array()
	var reps := PackedInt32Array()
	for nid in seeds:
		if not graph.nodes.has(nid):
			return PackedInt32Array()
		# @AI:WHY render owner: a hull-less member keeps its own entry, a panel member shares the rep
		var rep := _render_owner(nid)
		if reps.has(rep):
			continue
		# @AI:WHY miss: a panel without a cached entry cannot be patched, only rebuilt whole
		if not _info_cache.has(rep):
			return PackedInt32Array()
		reps.append(rep)
	return reps


# @AI:FN <=_collect_node_info full branch ; every node in one list
func _info_all_reps() -> PackedInt32Array:
	var scope := PackedInt32Array()
	for nid in graph.nodes:
		scope.append(nid)
	return scope


# @AI:FN <=_collect_node_info ; fresh entries for the scope, cached entries stay untouched
# @AI:WHY untouched entries carry hull, corner bands and face corners: rebuilding them is the cost
func _info_rebuild_nodes(scope: PackedInt32Array) -> void:
	for nid in scope:
		_info_cache[nid] = NodeInfo.new(graph.nodes[nid], graph.get_node_height(nid))
	for nid in scope:
		# @AI:WHY panel rep only: a hull-less group keeps every member entry as its own surface
		if graph.is_junction_member(nid) and graph.junction_rep(nid) == nid and _renders_panel(nid):
			_info_cache[nid] = _info_group_node(nid)


# @AI:FN <=_info_rebuild_nodes ; synthetic panel: one node per hull group, keyed by rep
# @AI:INVARIANT the panel replaces info[rep]: panel arms, hull and paint all read the group centre
# @AI:WHY has_panel gate: a merge-only group renders every member itself, the mesh must not change
func _info_group_node(rep: int) -> NodeInfo:
	var group: JunctionGroup = graph.junction_group(graph.junction_of(rep))
	if group == null or not group.has_panel() or not group.panel_members.has(rep):
		return _info_cache[rep]
	var total := 0.0
	var count := 0
	for member in group.panel_members:
		if not graph.nodes.has(member):
			continue
		total += graph.get_node_height(member)
		count += 1
	if count == 0:
		return _info_cache[rep]
	var node := NodeInfo.new(graph.junction_center(rep), total / float(count))
	node.group = rep
	node.junction = true
	return node


# @AI:FN <=_collect_node_info ; arms of every rebuilt hull panel and of every self rendering member
func _info_rebuild_arms(scope: PackedInt32Array) -> void:
	for nid in scope:
		# @AI:WHY panel members forward their arm to the rep, which is rebuilt in the same scope
		if _render_owner(nid) != nid:
			continue
		_info_append_arms(nid, _info_ring(nid))


# @AI:FN <=_info_rebuild_arms ; the members whose arms this info entry draws
func _info_ring(nid: int) -> PackedInt32Array:
	if graph.is_junction_member(nid) and graph.junction_rep(nid) == nid:
		var group := graph.junction_group(graph.junction_of(nid))
		if group != null and group.has_panel() and group.panel_members.has(nid):
			return group.panel_members
	return PackedInt32Array([nid])


# @AI:FN <=_info_rebuild_arms ; one arm per incident edge end owned by this ring
func _info_append_arms(key: int, ring: PackedInt32Array) -> void:
	var owner: NodeInfo = _info_cache[key]
	for eid in _ring_edges(ring):
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			continue
		var a_id := edge.a
		var b_id := edge.b
		if graph.nodes[a_id].distance_to(graph.nodes[b_id]) < MIN_EDGE_LENGTH:
			continue
		# @AI:WHY group internal edge: the panel hull bridges it, a ribbon there would cut the junction
		if graph.junction_of(a_id) != -1 and graph.junction_of(a_id) == graph.junction_of(b_id):
			continue
		var half_width := edge.width * 0.5
		if ring.has(a_id):
			var arm_a := ArmInfo.new(eid, _outward(a_id, eid))
			arm_a.at_a = true
			arm_a.half_width = half_width
			arm_a.sidewalk_left = edge.sidewalk_left
			arm_a.sidewalk_right = edge.sidewalk_right
			arm_a.origin = graph.nodes[a_id]
			owner.arms.append(arm_a)
		# @AI:WHY mirrored at b: arm-left width acts on edge sidewalk_right
		if ring.has(b_id):
			var arm_b := ArmInfo.new(eid, _outward(b_id, eid))
			arm_b.at_a = false
			arm_b.half_width = half_width
			arm_b.sidewalk_left = edge.sidewalk_right
			arm_b.sidewalk_right = edge.sidewalk_left
			arm_b.origin = graph.nodes[b_id]
			owner.arms.append(arm_b)


# @AI:FN <=_info_append_arms ; every edge leaving one ring member, overlaps counted once
func _ring_edges(ring: PackedInt32Array) -> PackedInt32Array:
	if ring.size() == 1:
		return graph.incident_edges(ring[0])
	var result := PackedInt32Array()
	for member in ring:
		for eid in graph.incident_edges(member):
			if not result.has(eid):
				result.append(eid)
	result.sort()
	return result


# @AI:FN <=_collect_node_info ; one sample per rebuilt arm edge, shared by both of its ends
func _info_scope_curves(scope: PackedInt32Array) -> Dictionary[int, CurveSample]:
	var curves: Dictionary[int, CurveSample] = {}
	for nid in scope:
		for arm in _info_cache[nid].arms:
			if curves.has(arm.edge_id):
				continue
			curves[arm.edge_id] = _sample_edge(arm.edge_id, _info_cache)
	return curves


# @AI:FN <=_collect_node_info trim budget ; the info entry that carries this end's trim
func _trim_owner(info: Dictionary[int, NodeInfo], nid: int) -> NodeInfo:
	return info.get(_render_owner(nid))


# @AI:FN <=_group_clip ; the two apexes flanking one arm of a sorted group ring
# @AI:WHY a group cut is per arm: the ring maximum would skew the through road of a ramp
func _own_corners(node: NodeInfo, corners: PackedVector3Array, arm: ArmInfo) -> PackedVector3Array:
	var count := node.arms.size()
	var index := node.arms.find(arm)
	if index == -1 or corners.size() != count:
		return corners
	var result := PackedVector3Array()
	result.append(corners[(index + count - 1) % count])
	result.append(corners[index])
	return result


# @AI:FN <=_collect_node_info pass 1 ; one ring cut for the whole group
# @AI:WHY shared: a per arm cut turns the hull concave and reopens the seam at the narrow arm
func _group_clip(node: NodeInfo, corners: PackedVector3Array) -> float:
	var origin := Vector2(node.pos.x, node.pos.z)
	var reach := 0.0
	var max_width := 0.0
	for arm in node.arms:
		max_width = maxf(max_width, arm.half_width * 2.0)
		reach = maxf(reach, arm.half_width)
		var dir := Vector2(arm.dir.x, arm.dir.z)
		for corner in corners:
			if not corner.is_finite():
				continue
			reach = maxf(reach, (Vector2(corner.x, corner.z) - origin).dot(dir) + CORNER_RADIUS)
	return reach + 0.5 * max_width


# @AI:FN <=sort_custom ; arms ordered CCW by outward angle
func _arm_angle_less(a: ArmInfo, b: ArmInfo) -> bool:
	return a.angle < b.angle



# @AI:BLOCK tags=hover,highlight,lane.hover
# @AI:FN <=main.gd lane hover ; highlight one lane band of the selected edge
func set_hover_lane(index: int) -> void:
	if _hover_lane == index:
		return
	_hover_lane = index
	_rebuild_highlight()


# @AI:FN <=main_base.gd:_sync_lane_highlight ; persistent band under the HUD-selected lane
func set_selected_lane(index: int) -> void:
	if _selected_lane_highlight == index:
		return
	_selected_lane_highlight = index
	_rebuild_highlight()


# @AI:FN <=main.gd marking hover ; highlight one painted slot of the selected edge
func set_hover_marking(slot: int) -> void:
	if _hover_marking == slot:
		return
	_hover_marking = slot
	_rebuild_highlight()


# @AI:FN <=main.gd line tool ; hovered vertex, empty dictionary clears
func set_hover_anchor(anchor: Dictionary) -> void:
	if _same_anchor(_hover_anchor_ref, anchor):
		return
	_hover_anchor_ref = anchor.duplicate()
	_rebuild_highlight()


# @AI:FN <=main.gd line tool ; first picked vertex stays lit until the second pick
func set_pending_anchor(anchor: Dictionary) -> void:
	if _same_anchor(_pending_anchor_ref, anchor):
		return
	_pending_anchor_ref = anchor.duplicate()
	_rebuild_highlight()


# @AI:FN <=selection_presenter.gd:_build_junction_markings ; AUTO colour of a custom link reads its anchors
func anchor_is_yellow(ref: Dictionary) -> bool:
	var anchor := _resolve_anchor(ref)
	return bool(anchor.get("yellow", false))


# @AI:FN <=main.gd tool switch ; line tool shows every exposed vertex
func set_show_anchors(on: bool) -> void:
	if _show_anchors == on:
		return
	_show_anchors = on
	_rebuild_highlight()



# @AI:BLOCK tags=pick,marking,spatial
# @AI:FN <=main.gd line tool ; nearest painted row under the cursor, null when none
# @AI:WHY slot centrelines only: dashed gaps still hover, the click only needs to graze the paint
func pick_marking(point: Vector3, max_dist: float) -> PaintMark:
	var best: PaintMark = null
	var best_distance := max_dist
	if graph == null:
		return best
	_ensure_spatial()
	for eid in _spatial.query_segment(point, point, max_dist):
		if not graph.edges.has(eid):
			continue
		var curve: CurveSample = _edge_curves.get(eid)
		if curve == null:
			continue
		var found := _pick_edge_marking(eid, graph.edges[eid], curve, point, best_distance)
		if found != null:
			best_distance = found.distance
			best = found
	for paint in _transition_paints:
		# @AI:WHY stale cache window: a just deleted seam must not hover before the rebuild lands
		if graph.get_transition_form(
			int(paint["node"]), int(paint["edge_a"]), int(paint["slot_a"]),
			int(paint["edge_b"]), int(paint["slot_b"])) == RoadEdge.MarkingForm.NONE:
			continue
		var points: PackedVector3Array = paint["points"]
		var distance := RoadCurveFrames.distance_to_polyline(point, points)
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.TRANSITION
		best.node = int(paint["node"])
		best.edge_a = int(paint["edge_a"])
		best.slot_a = int(paint["slot_a"])
		best.edge_b = int(paint["edge_b"])
		best.slot_b = int(paint["slot_b"])
		best.distance = distance
	for paint in _crosswalk_paints:
		var distance := _crosswalk_distance(point, paint)
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.CROSSWALK
		best.node = int(paint["node"])
		best.edge = int(paint["edge"])
		best.slot = int(paint["slot"])
		best.distance = distance
	for paint in _custom_paints:
		var points: PackedVector3Array = paint["points"]
		var distance := RoadCurveFrames.distance_to_polyline(point, points) - CUSTOM_PICK_BIAS
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.CUSTOM
		best.id = int(paint["id"])
		best.distance = distance
	return best


# @AI:FN <=pick_marking ; flat distance to the crosswalk box, zero inside
func _crosswalk_distance(point: Vector3, paint: Dictionary) -> float:
	var center: Vector3 = paint["center"]
	var dir: Vector3 = paint["dir"]
	var lat: Vector3 = paint["lat"]
	var delta := point - center
	# @AI:WHY flattened: picking runs on the plan plane, so deck elevation must not bias the reach
	delta.y = 0.0
	var flat_dir := Vector3(dir.x, 0.0, dir.z)
	if flat_dir.length() > RoadGeometry.MIN_LENGTH:
		dir = flat_dir.normalized()
	var along := maxf(absf(delta.dot(dir)) - float(paint["length"]) * 0.5, 0.0)
	var across := maxf(absf(delta.dot(lat)) - float(paint["half"]), 0.0)
	return sqrt(along * along + across * across) + CROSSWALK_PICK_BIAS


# @AI:FN <=pick_marking ; closest paintable slot of one edge, stop line included
func _pick_edge_marking(eid: int, edge: RoadEdge, curve: CurveSample, point: Vector3, max_dist: float) -> PaintMark:
	var best: PaintMark = null
	var best_distance := max_dist
	var span := _marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SEGMENT:
		return best
	var clipped := RoadGeometry.clip_curve(curve, span.x, span.y)
	if clipped.size() < 2:
		return best
	var slots: PackedInt32Array = []
	for i in range(1, edge.lane_group.lanes.size()):
		slots.append(i)
	slots.append(RoadEdge.SLOT_LANE_LEFT)
	slots.append(RoadEdge.SLOT_LANE_RIGHT)
	slots.append(RoadEdge.SLOT_CURB_LEFT)
	slots.append(RoadEdge.SLOT_CURB_RIGHT)
	# @AI:WHY every slot shares one clip: shifts depend on span.x only, cache them once
	var row_offsets := RoadCurveFrames.point_offsets(clipped, span.x, curve)
	for slot in slots:
		if edge.get_marking_form(slot) == RoadEdge.MarkingForm.NONE:
			continue
		var geometry := _slot_geometry(edge, slot, curve.half_width)
		if not geometry.valid:
			continue
		var points := _offset_points(clipped, geometry.offset, Vector3.ZERO, Vector3.ZERO, curve, span.x, row_offsets)
		var distance := RoadCurveFrames.distance_to_polyline(point, points)
		if distance < best_distance:
			best_distance = distance
			best = PaintMark.new()
			best.kind = PaintMark.Kind.EDGE
			best.edge = eid
			best.slot = slot
			best.distance = distance
	if edge.get_marking_form(RoadEdge.SLOT_STOP_LINE) != RoadEdge.MarkingForm.NONE:
		var stop := _pick_stop_line(point, curve, edge, best_distance)
		if stop < best_distance:
			best = PaintMark.new()
			best.kind = PaintMark.Kind.EDGE
			best.edge = eid
			best.slot = RoadEdge.SLOT_STOP_LINE
			best.distance = stop
	return best


# @AI:FN <=_pick_edge_marking ; nearest of the two junction approach stop bands
func _pick_stop_line(point: Vector3, curve: CurveSample, edge: RoadEdge, max_dist: float) -> float:
	if curve.half_width - EDGE_LINE_INSET <= MIN_EDGE_OFFSET:
		return INF
	var best := INF
	if graph.degree(curve.a) >= 3:
		var reach_a := ZEBRA_START_PAD + edge.get_crosswalk_length(false) + STOP_LINE_GAP
		best = minf(best, _stop_band_distance(point, curve, curve.trim_a + reach_a))
	if graph.degree(curve.b) >= 3:
		var reach_b := ZEBRA_START_PAD + edge.get_crosswalk_length(true) + STOP_LINE_GAP
		best = minf(best, _stop_band_distance(point, curve, curve.total - curve.trim_b - reach_b - STOP_LINE_WIDTH))
	return best if best <= max_dist else INF


# @AI:FN <=_pick_stop_line ; flat distance from the point to the full-width stop band
func _stop_band_distance(point: Vector3, curve: CurveSample, station: float) -> float:
	var clipped := RoadGeometry.clip_curve(curve, station, station + STOP_LINE_WIDTH)
	if clipped.size() < 2:
		return INF
	var middle := (clipped[0] + clipped[clipped.size() - 1]) * 0.5
	# @AI:WHY drop the deck elevation: the pick point lives on the plan plane, not the deck
	middle.y = point.y
	var dir := clipped[clipped.size() - 1] - clipped[0]
	if dir.length() < RoadGeometry.MIN_LENGTH:
		return INF
	var curb := curve.half_width - EDGE_LINE_INSET
	var lat := RoadGeometry.lateral(dir.normalized())
	return RoadGeometry.distance_to_segment(point, middle + lat * curb, middle - lat * curb)


# @AI:FN <=main.gd line tool ; cyan overlay for the hovered paint, null clears it
func set_hover_paint(mark: PaintMark) -> void:
	if _same_paint(_hover_paint, mark):
		return
	_hover_paint = mark
	_rebuild_highlight()


# @AI:FN <=set_hover_paint ; identity compare: pick results carry a distance key
func _same_paint(a: PaintMark, b: PaintMark) -> bool:
	if a == null or b == null:
		return a == b
	if a.kind != b.kind:
		return false
	if a.kind == PaintMark.Kind.TRANSITION:
		return (
			a.node == b.node
			and a.edge_a == b.edge_a and a.slot_a == b.slot_a
			and a.edge_b == b.edge_b and a.slot_b == b.slot_b
		)
	if a.kind == PaintMark.Kind.CUSTOM:
		return a.id == b.id
	return a.edge == b.edge and a.slot == b.slot



# @AI:BLOCK tags=highlight,paint
# @AI:FN <=_rebuild_highlight ; highlight one hovered row, transition or crosswalk paint
func _build_paint_highlight(mark: PaintMark, builder: SurfaceBuilder) -> void:
	if mark == null:
		return
	if mark.kind == PaintMark.Kind.TRANSITION:
		var paint := _find_transition_paint(mark)
		if paint.is_empty():
			return
		_highlight_polyline(paint["points"], float(paint["width"]), builder)
		return
	if mark.kind == PaintMark.Kind.CROSSWALK:
		var crosswalk := _find_crosswalk_paint(mark.edge, mark.slot)
		if crosswalk.is_empty():
			return
		_highlight_crosswalk(crosswalk, builder)
		return
	if mark.kind == PaintMark.Kind.CUSTOM:
		var custom := _find_custom_paint(mark.id)
		if custom.is_empty():
			return
		_highlight_polyline(custom["points"], CUSTOM_LINE_WIDTH, builder)
		return
	var eid := mark.edge
	if not graph.edges.has(eid):
		return
	var curve: CurveSample = _edge_curves.get(eid)
	if curve == null:
		return
	_build_marking_highlight(graph.edges[eid], curve, mark.slot, builder)


# @AI:FN <=_build_paint_highlight ; cached transition paint by its two source slots
func _find_transition_paint(mark: PaintMark) -> Dictionary:
	for paint in _transition_paints:
		if (
			int(paint["node"]) == mark.node
			and int(paint["edge_a"]) == mark.edge_a
			and int(paint["slot_a"]) == mark.slot_a
			and int(paint["edge_b"]) == mark.edge_b
			and int(paint["slot_b"]) == mark.slot_b
		):
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; cached crosswalk box by edge + end slot
func _find_crosswalk_paint(edge: int, slot: int) -> Dictionary:
	for paint in _crosswalk_paints:
		if int(paint["edge"]) == edge and int(paint["slot"]) == slot:
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; one padded cyan quad over the whole crosswalk box
func _highlight_crosswalk(paint: Dictionary, builder: SurfaceBuilder) -> void:
	var center: Vector3 = paint["center"]
	var dir: Vector3 = paint["dir"]
	var lat: Vector3 = paint["lat"]
	var reach := float(paint["half"]) + HIGHLIGHT_WIDTH_PAD * 0.5
	var half := float(paint["length"]) * 0.5 + HIGHLIGHT_WIDTH_PAD * 0.5
	# @AI:WHY four explicit corners: the overlay must climb with the deck instead of floating flat
	var y := MARK_Y + HIGHLIGHT_LIFT
	builder.add_quad(
		RoadGeometry.at_height(center - dir * half - lat * reach, y),
		RoadGeometry.at_height(center + dir * half - lat * reach, y),
		RoadGeometry.at_height(center + dir * half + lat * reach, y),
		RoadGeometry.at_height(center - dir * half + lat * reach, y), UP)


# @AI:FN <=_build_paint_highlight ; cached custom link centreline by id
func _find_custom_paint(id: int) -> Dictionary:
	for paint in _custom_paints:
		if int(paint["id"]) == id:
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; padded cyan quads along a paint polyline
func _highlight_polyline(points: PackedVector3Array, width: float, builder: SurfaceBuilder) -> void:
	for i in range(points.size() - 1):
		_highlight_quad(builder, points[i], points[i + 1], width + HIGHLIGHT_WIDTH_PAD)


# @AI:FN <=rebuild, set_hover_* ; rebuilds only the cyan hover layer
# @AI:WHY separate from rebuild: HUD hover must not resample the whole network
func _rebuild_highlight() -> void:
	if _highlight == null:
		return
	var surface := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var edge := graph.edges.get(selected_edge) as RoadEdge
	var curve := _edge_curves.get(selected_edge) as CurveSample
	if edge != null and curve != null:
		if _selected_lane_highlight >= 0 and _selected_lane_highlight < edge.lane_group.lanes.size():
			_build_lane_highlight(edge, curve, _selected_lane_highlight, surface)
		# @AI:WHY dedupe: hover and selection paint the same band and would z-fight
		if _hover_lane >= 0 and _hover_lane != _selected_lane_highlight and _hover_lane < edge.lane_group.lanes.size():
			_build_lane_highlight(edge, curve, _hover_lane, surface)
		if _hover_marking != 0:
			if _hover_marking == RoadEdge.SLOT_CROSSWALK_A or _hover_marking == RoadEdge.SLOT_CROSSWALK_B:
				var crosswalk := _find_crosswalk_paint(selected_edge, _hover_marking)
				if not crosswalk.is_empty():
					_highlight_crosswalk(crosswalk, surface)
			else:
				_build_marking_highlight(edge, curve, _hover_marking, surface)
	if _show_anchors:
		for nid in _paint_anchors:
			var groups: Array = _paint_anchors[nid]
			for group in groups.size():
				var list: Array = groups[group]
				for entry in list:
					var pos: Vector3 = entry["pos"]
					_add_anchor_quad(pos, surface, ANCHOR_DOT_HALF)
	if not _hover_anchor_ref.is_empty():
		var hover := _resolve_anchor(_hover_anchor_ref)
		if not hover.is_empty():
			_add_anchor_quad(hover["pos"], surface, ANCHOR_DOT_HALF * 1.8)
	if not _pending_anchor_ref.is_empty():
		var pending := _resolve_anchor(_pending_anchor_ref)
		if not pending.is_empty():
			_add_anchor_quad(pending["pos"], surface, ANCHOR_DOT_HALF * 1.8)
	if _hover_paint != null:
		_build_paint_highlight(_hover_paint, surface)
	_highlight.upload(surface)



# @AI:BLOCK tags=highlight,lane
# @AI:FN <=_rebuild_highlight ; whole lane band, clamped to the curb like the tint
func _build_lane_highlight(edge: RoadEdge, curve: CurveSample, index: int, builder: SurfaceBuilder) -> void:
	var span := _marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SPAN:
		return
	var half := curve.half_width
	var lane_group := edge.lane_group
	var cursor := -lane_group.total_width() * 0.5 + lane_group.offset
	for i in index:
		cursor += lane_group.lanes[i].width
	var lane_start := clampf(cursor, -half + LANE_TINT_CLAMP, half - LANE_TINT_CLAMP)
	var lane_end := clampf(cursor + lane_group.lanes[index].width, -half + LANE_TINT_CLAMP, half - LANE_TINT_CLAMP)
	if lane_end - lane_start < MIN_TINT_WIDTH:
		return
	_build_lane_tint(lane_start, lane_end, span.x, span.y, curve, builder, MARK_Y + HIGHLIGHT_LIFT)


# @AI:FN <=_rebuild_highlight ; highlight one slot by its painted rows, dashed or not
func _build_marking_highlight(edge: RoadEdge, curve: CurveSample, slot: int, builder: SurfaceBuilder) -> void:
	if slot == RoadEdge.SLOT_STOP_LINE:
		_build_stop_highlight(edge, curve, builder)
		return
	var span := _marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SEGMENT:
		return
	var geometry := _slot_geometry(edge, slot, curve.half_width)
	if not geometry.valid:
		return
	var clipped := RoadGeometry.clip_curve(curve, span.x, span.y)
	if clipped.size() < 2:
		return
	var color := _slot_color(edge, slot, geometry.color)
	var rows := _form_rows(edge.get_marking_form(slot), geometry.offset, geometry.width, geometry.form, color, edge.get_marking_pattern(slot), geometry.pattern)
	# @AI:WHY rows share one clip: shifts depend on span.x only, cache them once
	var row_offsets := RoadCurveFrames.point_offsets(clipped, span.x, curve)
	for row in rows:
		var points := _offset_points(clipped, row.offset, Vector3.ZERO, Vector3.ZERO, curve, span.x, row_offsets)
		for i in range(points.size() - 1):
			_highlight_quad(builder, points[i], points[i + 1], row.width + HIGHLIGHT_WIDTH_PAD)


# @AI:FN <=_build_marking_highlight ; stop line row: one band across the carriageway per approach
func _build_stop_highlight(edge: RoadEdge, curve: CurveSample, builder: SurfaceBuilder) -> void:
	if edge.get_marking_form(RoadEdge.SLOT_STOP_LINE) == RoadEdge.MarkingForm.NONE:
		return
	var curb := curve.half_width - EDGE_LINE_INSET
	if curb <= MIN_EDGE_OFFSET:
		return
	var reach_a := ZEBRA_START_PAD + edge.get_crosswalk_length(false) + STOP_LINE_GAP
	var reach_b := ZEBRA_START_PAD + edge.get_crosswalk_length(true) + STOP_LINE_GAP
	if graph.degree(curve.a) >= 3:
		_highlight_stop_band(curve, curb, curve.trim_a + reach_a, builder)
	if graph.degree(curve.b) >= 3:
		_highlight_stop_band(curve, curb, curve.total - curve.trim_b - reach_b - STOP_LINE_WIDTH, builder)


# @AI:FN <=_build_stop_highlight ; full-width quad strip at one stop position
# @AI:WHY mirrors _build_lane_tint: same clip, shared shift table, same quad winding
func _highlight_stop_band(curve: CurveSample, curb: float, s0: float, builder: SurfaceBuilder) -> void:
	_build_lane_tint(curb, -curb, s0, s0 + STOP_LINE_WIDTH, curve, builder, MARK_Y + HIGHLIGHT_LIFT)


# @AI:FN <=_rebuild_highlight ; anchor dot
# @AI:WHY pos.y kept: the slot dot must sit on the deck edge of a graded junction, not on the ground
func _add_anchor_quad(pos: Vector3, builder: SurfaceBuilder, half: float) -> void:
	var y := MARK_Y + HIGHLIGHT_LIFT * 2.0
	builder.add_quad(
		RoadGeometry.at_height(Vector3(pos.x - half, pos.y, pos.z - half), y),
		RoadGeometry.at_height(Vector3(pos.x - half, pos.y, pos.z + half), y),
		RoadGeometry.at_height(Vector3(pos.x + half, pos.y, pos.z + half), y),
		RoadGeometry.at_height(Vector3(pos.x + half, pos.y, pos.z - half), y), UP)
