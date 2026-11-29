class_name RoadMeshBuilder
extends RoadMeshJunction

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_part4_orchestrator|extends=road_mesh_junction.gd|deps=road_mesh_junction.gd,road_mesh_markings.gd,road_mesh_base.gd,marking_row.gd,paint_mark.gd|callers=main.gd,main_base.gd|risk=5
#@ai:split=part4/4|parts=road_mesh_base.gd,road_mesh_markings.gd,road_mesh_junction.gd
#@ai:tags=mesh,rebuild,incremental,part.cache,dirty.set,drag,sample,node.info,tangent,pick,highlight,anchor,trim.absorb
# @AI:INVARIANT full mesh invariant list + layer heights live in road_mesh_base.gd (part 1)
# @AI:INVARIANT every upload composes cached clean parts + this job parts; no part is dropped
# @AI:INVARIANT a layer uploads only when a part of that layer changed; its flag clears on upload
# @AI:INVARIANT part cache and anchor tables are cleared only on an all=true job
# @AI:SYNC road_graph.gd:take_dirty

# @AI:VAR node info reuse: pick/gizmo paths must not recompute the whole graph per call
var _info_cache: Dictionary[int, NodeInfo] = {}
var _info_dirty := true



# @AI:BLOCK tags=api,setup
# @AI:FN <=main.gd:_ready ; one-time wiring; all meshes rebuilt here first time
func setup(g: RoadGraph) -> void:
	graph = g
	_info_cache.clear()
	_info_dirty = true
	_edge_parts.clear()
	_node_parts.clear()
	_crosswalk_parts.clear()
	_cache_ready = false
	_asphalt = MeshLayer.new(self, "Asphalt", ProceduralTextures.asphalt_material(), true)
	_sidewalk = MeshLayer.new(self, "Sidewalk", ProceduralTextures.sidewalk_material(), true)
	_markings_white = MeshLayer.new(self, "MarkingsWhite", ProceduralTextures.marking_material(Color(0.72, 0.73, 0.7)))
	_markings_yellow = MeshLayer.new(self, "MarkingsYellow", ProceduralTextures.marking_material(Color(0.95, 0.78, 0.18)))
	_markings_orange = MeshLayer.new(self, "MarkingsOrange", ProceduralTextures.marking_material(Color(0.95, 0.34, 0.12)))
	# @AI:WHY rubber feel: bus red is heavily desaturated and matte, bike green keeps the defaults
	var bus_tint := ProceduralTextures.lane_tint_material(Color(0.24, 0.075, 0.06))
	bus_tint.set_shader_parameter("tint_saturation", 0.45)
	bus_tint.set_shader_parameter("tint_roughness", 0.97)
	# @AI:WHY higher lum reference: the bus red must stay dark under Forward+ ambient fill
	bus_tint.set_shader_parameter("tint_luma", 0.24)
	# @AI:WHY paint/tint stay shadowless: they float above the asphalt and would cast an offset ghost line
	_tint_bus = MeshLayer.new(self, "LaneTintBus", bus_tint)
	_tint_bike = MeshLayer.new(self, "LaneTintBike", ProceduralTextures.lane_tint_material(Color(0.09, 0.21, 0.13)))
	# @AI:WHY bike green matched to bus red: darker, less saturated, higher lum reference
	var bike_tint := _tint_bike.material as ShaderMaterial
	bike_tint.set_shader_parameter("tint_saturation", 0.5)
	bike_tint.set_shader_parameter("tint_roughness", 0.97)
	bike_tint.set_shader_parameter("tint_luma", 0.22)
	_median_green = MeshLayer.new(self, "MedianGreen", ProceduralTextures.median_green_material(), true)
	_median_rail = MeshLayer.new(self, "MedianRail", ProceduralTextures.median_rail_material(), true)
	_selection = MeshLayer.new(self, "EdgeSelection", ProceduralTextures.marker_material(Color(1.0, 0.78, 0.2, 0.22)))
	_highlight = MeshLayer.new(self, "HoverHighlight", ProceduralTextures.marker_material(Color(0.25, 0.9, 1.0, 0.42)))
	_custom_white = MeshLayer.new(self, "CustomLinesWhite", ProceduralTextures.marking_material(Color(0.72, 0.73, 0.7)))
	_custom_yellow = MeshLayer.new(self, "CustomLinesYellow", ProceduralTextures.marking_material(Color(0.95, 0.78, 0.18)))
	_custom_orange = MeshLayer.new(self, "CustomLinesOrange", ProceduralTextures.marking_material(Color(0.95, 0.34, 0.12)))
	_traffic = TrafficLightSystem.new()
	_traffic.name = "TrafficLights"
	add_child(_traffic)
	graph.changed.connect(_on_graph_changed)
	rebuild()


# @AI:FN <=main_ui.gd:_on_crosswalks_toggled ; rebuild is cheap enough to run eagerly
func set_show_crosswalks(value: bool) -> void:
	show_crosswalks = value
	rebuild()


# @AI:FN <=main_ui.gd:_on_lights_toggled ; empty specs clear existing signals
func set_show_traffic_lights(value: bool) -> void:
	show_traffic_lights = value
	rebuild()


# @AI:FN <=main_ui.gd:_update_markers ; selection ribbon only: no full mesh pass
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



# @AI:BLOCK tags=rebuild,layer,staged
# @AI:VAR staged rebuild: input frames only schedule work; each frame spends a fixed budget
enum RebuildPhase { IDLE, COLLECT, BASE_EDGES, BASE_NODES, UPLOAD_BASE, EDGE_MARKINGS, GLOBAL_MARKINGS, UPLOAD_MARKINGS, DETAIL }

const REBUILD_BUDGET_USEC := 5000
const REBUILD_DELAY_MAX := 0.2
const REBUILD_CONTINUOUS_MS := 700
const REBUILD_SLOW_MS := 2000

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
const UPLOAD_BASE_LAYERS: Array[String] = [LAYER_ASPHALT, LAYER_SIDEWALK]
const UPLOAD_MARKING_LAYERS: Array[String] = [LAYER_WHITE, LAYER_YELLOW, LAYER_ORANGE, LAYER_BUS, LAYER_BIKE, LAYER_MEDIAN_GREEN, LAYER_MEDIAN_RAIL]
const NODE_UPLOAD_LAYERS: Array[String] = [LAYER_ASPHALT, LAYER_SIDEWALK, LAYER_WHITE, LAYER_YELLOW, LAYER_ORANGE, LAYER_MEDIAN_GREEN, LAYER_MEDIAN_RAIL]
const CROSSWALK_UPLOAD_LAYERS: Array[String] = [LAYER_WHITE, LAYER_YELLOW, LAYER_ORANGE]

var _phase := RebuildPhase.IDLE
var _pending_delay := -1.0
var _restart_pending := false
var _last_done_ms := 0

# @AI:VAR rebuild timing: start of the staged job, drives the slow-rebuild warning
var _job_start_ms := 0

# @AI:VAR job scope: all=true rebuilds every id, otherwise only the dirty ids
var _job_all := false
var _job_custom := false
var _job_edges: PackedInt32Array = []
var _job_nodes: PackedInt32Array = []
var _job_cursor := 0
var _job_info: Dictionary[int, NodeInfo] = {}

# @AI:VAR upload gating: layers touched by this job, erased one by one as they upload
var _dirty_layers: Dictionary[String, bool] = {}
var _upload_layers: Array[String] = []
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
func _on_graph_changed() -> void:
	_spatial_dirty = true
	_info_dirty = true
	_schedule_rebuild(true)


# @AI:FN engine loop ; drives the staged rebuild, one budget slice per frame
func _process(delta: float) -> void:
	if _phase != RebuildPhase.IDLE:
		_step_rebuild()
		return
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
	_upload_layers.clear()
	_upload_usec = 0
	_job_start_ms = Time.get_ticks_msec()
	var dirty := graph.take_dirty()
	_job_all = bool(dirty["all"]) or not _cache_ready
	_job_edges = PackedInt32Array()
	_job_nodes = PackedInt32Array()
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
		_collect_all_scope()
		_mark_dirty(UPLOAD_BASE_LAYERS)
		_mark_dirty(UPLOAD_MARKING_LAYERS)
	else:
		_merge_dirty_scope(dirty)
	_job_custom = _job_all or _custom_links_touched()
	Log.debug("mesh rebuild begin edges=%d nodes=%d all=%s" % [_job_edges.size(), _job_nodes.size(), str(_job_all)], "road_mesh_builder", "_begin_rebuild")
	_phase = RebuildPhase.COLLECT


# @AI:FN <=_begin_rebuild all branch ; whole graph in edge-then-node draw order
func _collect_all_scope() -> void:
	for eid in graph.edges:
		_job_edges.append(eid)
	for nid in graph.nodes:
		_job_nodes.append(nid)


# @AI:FN <=_begin_rebuild incremental branch ; dirty ids + both ends of every dirty edge
# @AI:WHY endpoints join the node set: hull, trim and seam paint read both faces
func _merge_dirty_scope(dirty: Dictionary) -> void:
	_job_edges = dirty["edges"]
	_job_nodes = dirty["nodes"]
	for eid in _job_edges:
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			continue
		if not _job_nodes.has(edge.a):
			_job_nodes.append(edge.a)
		if not _job_nodes.has(edge.b):
			_job_nodes.append(edge.b)
	# @AI:WHY junction trim reads every arm width: a width edit reshapes the neighbour ribbons too
	for nid in _job_nodes:
		for inc in graph.incident_edges(nid):
			if not _job_edges.has(inc):
				_job_edges.append(inc)


# @AI:FN <=_begin_rebuild ; custom links resolve node anchors: any touched node needs the pass
# @AI:WHY skipped pass keeps the previous custom layers: they are separate from the base layers
func _custom_links_touched() -> bool:
	for link in graph.custom_markings:
		for key in ["a", "b"]:
			var vertex: Dictionary = link[key]
			var nid := int(vertex.get("node", -1))
			if _job_nodes.has(nid):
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
	while _phase != RebuildPhase.IDLE:
		match _phase:
			RebuildPhase.COLLECT:
				_job_info = _collect_node_info()
				_job_cursor = 0
				_phase = RebuildPhase.BASE_EDGES
			RebuildPhase.BASE_EDGES:
				while _job_cursor < _job_edges.size():
					var eid := _job_edges[_job_cursor]
					_job_cursor += 1
					_build_edge_base(eid)
					if Time.get_ticks_usec() >= deadline:
						return
				_job_cursor = 0
				_phase = RebuildPhase.BASE_NODES
			RebuildPhase.BASE_NODES:
				# @AI:WHY junction surfaces share the pass: they are built inside the hull path
				while _job_cursor < _job_nodes.size():
					var nid := _job_nodes[_job_cursor]
					_job_cursor += 1
					_build_node_part(nid)
					if Time.get_ticks_usec() >= deadline:
						return
				_job_cursor = 0
				_phase = RebuildPhase.UPLOAD_BASE
			RebuildPhase.UPLOAD_BASE:
				for layer in UPLOAD_BASE_LAYERS:
					_upload_layer(layer)
				_job_cursor = 0
				_phase = RebuildPhase.EDGE_MARKINGS
			RebuildPhase.EDGE_MARKINGS:
				while _job_cursor < _job_edges.size():
					var eid := _job_edges[_job_cursor]
					_job_cursor += 1
					_build_edge_paint(eid)
					if Time.get_ticks_usec() >= deadline:
						return
				_job_cursor = 0
				_phase = RebuildPhase.GLOBAL_MARKINGS
			RebuildPhase.GLOBAL_MARKINGS:
				# @AI:WHY custom links resolve after transitions: their vertex cache exists only now
				if _job_custom:
					_rebuild_custom_layer()
				for nid in _job_nodes:
					_build_crosswalk_part(nid)
				_upload_layers.clear()
				for layer in UPLOAD_MARKING_LAYERS:
					if _dirty_layers.has(layer):
						_upload_layers.append(layer)
				_job_cursor = 0
				_phase = RebuildPhase.UPLOAD_MARKINGS
			RebuildPhase.UPLOAD_MARKINGS:
				# @AI:WHY resumable: seven full-layer composes must not eat one frame's budget
				while _job_cursor < _upload_layers.size():
					_upload_layer(_upload_layers[_job_cursor])
					_job_cursor += 1
					if Time.get_ticks_usec() >= deadline:
						return
				_upload_layers.clear()
				_phase = RebuildPhase.DETAIL
			RebuildPhase.DETAIL:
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
	_job_info = {}
	_spatial_dirty = true
	_phase = RebuildPhase.IDLE
	if _job_all:
		_cache_ready = true
	_last_done_ms = Time.get_ticks_msec()
	var elapsed := _last_done_ms - _job_start_ms
	var upload_ms := roundi(_upload_usec / 1000.0)
	var summary := "rebuilt edges=%d nodes=%d all=%s cost_ms=%d upload_ms=%d" % [_job_edges.size(), _job_nodes.size(), str(_job_all), elapsed, upload_ms]
	if elapsed >= REBUILD_SLOW_MS:
		Log.warn(summary, "road_mesh_builder", "_finish_rebuild")
	else:
		Log.debug(summary, "road_mesh_builder", "_finish_rebuild")
	_flush_selection()
	_rebuild_highlight()
	# @AI:WHY restart also while dragging: the mesh must keep following the cursor
	if _restart_pending:
		_restart_pending = false
		_schedule_rebuild(false)


# @AI:FN <=_finish_rebuild ; part cache and anchor tables follow the graph
func _prune_dead_parts() -> void:
	for eid in _edge_curves.keys():
		if not graph.edges.has(eid):
			_edge_curves.erase(eid)
	for eid in _edge_parts.keys():
		if not graph.edges.has(eid):
			_edge_parts.erase(eid)
	for nid in _node_parts.keys():
		if not graph.nodes.has(nid):
			_node_parts.erase(nid)
	for nid in _crosswalk_parts.keys():
		if not graph.nodes.has(nid):
			_crosswalk_parts.erase(nid)
	for nid in _paint_anchors.keys():
		if not graph.nodes.has(nid):
			_paint_anchors.erase(nid)


# @AI:BLOCK tags=part.cache,compose,upload
# @AI:FN <=BASE_EDGES ; resample one edge, cache its ribbons, keep the curve for later phases
func _build_edge_base(eid: int) -> void:
	_edge_parts.erase(eid)
	_mark_dirty(UPLOAD_BASE_LAYERS)
	if not graph.edges.has(eid):
		_edge_curves.erase(eid)
		return
	var curve := _sample_edge(eid, _job_info)
	if curve == null:
		_edge_curves.erase(eid)
		return
	_edge_curves[eid] = curve
	var asphalt := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
	var sidewalk := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	_build_edge_surface(eid, curve, asphalt, sidewalk)
	var parts := {}
	_store_part(parts, LAYER_ASPHALT, asphalt)
	_store_part(parts, LAYER_SIDEWALK, sidewalk)
	_edge_parts[eid] = parts


# @AI:FN <=EDGE_MARKINGS ; one edge's paint rows appended to its cached parts
func _build_edge_paint(eid: int) -> void:
	_mark_dirty(UPLOAD_MARKING_LAYERS)
	var curve: CurveSample = _edge_curves.get(eid)
	if curve == null or not graph.edges.has(eid):
		return
	var white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var yellow := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var orange := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var bus := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
	var bike := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
	var median_green := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	var median_rail := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	_build_edge_markings(eid, curve, _job_info, white, yellow, orange, bus, bike)
	_build_edge_median(graph.edges[eid], curve, median_green, median_rail)
	var parts: Dictionary = _edge_parts.get(eid, {})
	_store_part(parts, LAYER_WHITE, white)
	_store_part(parts, LAYER_YELLOW, yellow)
	_store_part(parts, LAYER_ORANGE, orange)
	_store_part(parts, LAYER_BUS, bus)
	_store_part(parts, LAYER_BIKE, bike)
	_store_part(parts, LAYER_MEDIAN_GREEN, median_green)
	_store_part(parts, LAYER_MEDIAN_RAIL, median_rail)
	_edge_parts[eid] = parts


# @AI:FN <=BASE_NODES ; one node's hull/transition surface into cached parts
# @AI:WHY anchors and seam records are keyed by node: stale entries die with the old parts
func _build_node_part(nid: int) -> void:
	_node_parts.erase(nid)
	_drop_node_paint(nid)
	_mark_dirty(NODE_UPLOAD_LAYERS)
	if not graph.nodes.has(nid):
		return
	var node: NodeInfo = _job_info.get(nid)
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
	_build_intersection_surface(nid, _job_info, asphalt, sidewalk, white, yellow, orange, median_green, median_rail)
	var parts := {}
	_store_part(parts, LAYER_ASPHALT, asphalt)
	_store_part(parts, LAYER_SIDEWALK, sidewalk)
	_store_part(parts, LAYER_WHITE, white)
	_store_part(parts, LAYER_YELLOW, yellow)
	_store_part(parts, LAYER_ORANGE, orange)
	_store_part(parts, LAYER_MEDIAN_GREEN, median_green)
	_store_part(parts, LAYER_MEDIAN_RAIL, median_rail)
	_node_parts[nid] = parts


# @AI:FN <=_build_node_part ; forget one node's seam paint and vertex anchors
func _drop_node_paint(nid: int) -> void:
	_paint_anchors.erase(nid)
	if _transition_paints.is_empty():
		return
	var kept: Array[Dictionary] = []
	for paint in _transition_paints:
		if int(paint["node"]) != nid:
			kept.append(paint)
	_transition_paints = kept


# @AI:FN <=GLOBAL_MARKINGS ; one node's zebra parts, stale pick records dropped first
# @AI:WHY node scoped: the zebra reads the node trim and every arm width, nothing else
func _build_crosswalk_part(nid: int) -> void:
	_crosswalk_parts.erase(nid)
	_drop_crosswalk_paint(nid)
	_mark_dirty(CROSSWALK_UPLOAD_LAYERS)
	var node: NodeInfo = _job_info.get(nid)
	if node == null or not node.is_junction() or not graph.nodes.has(nid):
		return
	var scope: Dictionary[int, NodeInfo] = {}
	scope[nid] = node
	var white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var yellow := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var orange := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	_build_crosswalks(scope, white, yellow, orange)
	var parts := {}
	_store_part(parts, LAYER_WHITE, white)
	_store_part(parts, LAYER_YELLOW, yellow)
	_store_part(parts, LAYER_ORANGE, orange)
	_crosswalk_parts[nid] = parts


# @AI:FN <=_build_crosswalk_part ; forget one node's zebra pick records
func _drop_crosswalk_paint(nid: int) -> void:
	if _crosswalk_paints.is_empty():
		return
	var kept: Array[Dictionary] = []
	for paint in _crosswalk_paints:
		if int(paint["node"]) != nid:
			kept.append(paint)
	_crosswalk_paints = kept


# @AI:FN <=_build_edge_base, _build_edge_paint, _build_node_part, _build_crosswalk_part
# @AI:WHY empty parts are dropped: the cache must stay small on lane-only or paint-free edges
func _store_part(parts: Dictionary, layer: String, builder: SurfaceBuilder) -> void:
	if builder != null and not builder.is_empty():
		parts[layer] = builder


# @AI:FN <=_begin_rebuild, _build_edge_base, _build_edge_paint, _build_node_part, _build_crosswalk_part
func _mark_dirty(layers: Array[String]) -> void:
	for layer in layers:
		_dirty_layers[layer] = true


# @AI:FN <=UPLOAD_BASE, UPLOAD_MARKINGS ; untouched layers keep their previous mesh
func _upload_layer(layer: String) -> void:
	if not _dirty_layers.has(layer):
		return
	_dirty_layers.erase(layer)
	var started := Time.get_ticks_usec()
	match layer:
		LAYER_ASPHALT:
			_asphalt.upload(_compose_layer(LAYER_ASPHALT))
		LAYER_SIDEWALK:
			_sidewalk.upload(_compose_layer(LAYER_SIDEWALK))
		LAYER_WHITE:
			_markings_white.upload(_compose_layer(LAYER_WHITE))
		LAYER_YELLOW:
			_markings_yellow.upload(_compose_layer(LAYER_YELLOW))
		LAYER_ORANGE:
			_markings_orange.upload(_compose_layer(LAYER_ORANGE))
		LAYER_BUS:
			_tint_bus.upload(_compose_layer(LAYER_BUS))
		LAYER_BIKE:
			_tint_bike.upload(_compose_layer(LAYER_BIKE))
		LAYER_MEDIAN_GREEN:
			_median_green.upload(_compose_layer(LAYER_MEDIAN_GREEN))
		LAYER_MEDIAN_RAIL:
			_median_rail.upload(_compose_layer(LAYER_MEDIAN_RAIL))
	_upload_usec += Time.get_ticks_usec() - started


# @AI:FN <=UPLOAD_BASE, UPLOAD_MARKINGS ; cached parts into one layer
# @AI:WHY MeshLayer.upload replaces the whole mesh: untouched geometry must be carried over
# @AI:CONSTRAINT SurfaceBuilder.append_from copies buffers, no triangle is recomputed
func _compose_layer(layer: String) -> SurfaceBuilder:
	var result := SurfaceBuilder.new(_layer_uv_scale(layer))
	for eid in graph.edges:
		var edge_parts: Dictionary = _edge_parts.get(eid, {})
		result.append_from(edge_parts.get(layer))
	for nid in graph.nodes:
		var node_parts: Dictionary = _node_parts.get(nid, {})
		result.append_from(node_parts.get(layer))
		var zebra_parts: Dictionary = _crosswalk_parts.get(nid, {})
		result.append_from(zebra_parts.get(layer))
	return result


# @AI:FN <=_compose_layer ; uv density must match what the cached part was built with
func _layer_uv_scale(layer: String) -> float:
	if layer == LAYER_ASPHALT:
		return SurfaceBuilder.ASPHALT_UV_SCALE
	if layer == LAYER_SIDEWALK:
		return SurfaceBuilder.SIDEWALK_UV_SCALE
	return SurfaceBuilder.MARKING_UV_SCALE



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
	var edge1 := graph.edges[e1]
	var edge2 := graph.edges[e2]
	var at_b1 := edge1.b == nid
	var at_b2 := edge2.b == nid
	if absf(edge1.get_slide(at_b1) - edge2.get_slide(at_b2)) > TRANSITION_EPS:
		return true
	return absf(edge1.get_offset(at_b1) - edge2.get_offset(at_b2)) > TRANSITION_EPS


# @AI:FN <=_seam_band_expected ; minimal arm: own-chord dir plus the face parameters only
func _raw_arm(nid: int, eid: int) -> ArmInfo:
	var edge := graph.edges[eid]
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
	var other1 := graph.other_node(e1, nid)
	var other2 := graph.other_node(e2, nid)
	var chord := graph.nodes[other2] - graph.nodes[other1]
	if chord.length() < RoadGeometry.EPS:
		return (-_raw_outward(nid, e1)).normalized()
	return chord.normalized()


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
	var ov := graph.edges[eid].get_tangent(nid)
	if ov.length() < RoadGeometry.EPS:
		return Vector3.ZERO
	return ov.normalized()


# @AI:FN <=_outward, _resolve_node_tangents ; edge override > manual ctrl > baseline
func _raw_outward(nid: int, eid: int) -> Vector3:
	var ov := _edge_override(nid, eid)
	if ov != Vector3.ZERO:
		return ov
	var edge := graph.edges[eid]
	if edge.manual_curve:
		var offset := edge.ctrl_a if nid == edge.a else edge.ctrl_b
		if offset.length() > RoadGeometry.EPS:
			return offset.normalized()
	var other := graph.other_node(eid, nid)
	var base := graph.nodes[other] - graph.nodes[nid]
	if base.length() < RoadGeometry.EPS:
		return Vector3.FORWARD
	return base.normalized()


# @AI:FN <=_sample_edge auto-curve lengths ; degree-2 scaled by neighbour span, clamped
func _handle_length(nid: int, eid: int, chord_len: float) -> float:
	# @AI:WHY banded and endpoint nodes size the handle locally: a neighbour move must not reshape this curve
	if graph.degree(nid) != DEGREE_PASS_THROUGH or _seam_band_nodes.has(nid):
		return chord_len / HANDLE_LENGTH_DIVISOR
	var other_edge := -1
	for inc in graph.incident_edges(nid):
		if inc != eid:
			other_edge = inc
			break
	if other_edge == -1:
		return chord_len / HANDLE_LENGTH_DIVISOR
	var current_other := graph.other_node(eid, nid)
	var previous := graph.other_node(other_edge, nid)
	var span := graph.nodes[current_other].distance_to(graph.nodes[previous]) / HANDLE_CHORD_DIVISOR
	return clampf(span, chord_len * HANDLE_MIN_RATIO, chord_len * HANDLE_MAX_RATIO)



# @AI:BLOCK tags=sample,curve,control.point
# @AI:FN <=rebuild, get_edge_control_points, get_arm_face
# @AI:INVARIANT manual handles are endpoint-relative offsets
# @AI:WHY trim/insets copied from node info: arc hidden under junction asphalt
func _sample_edge(eid: int, info: Dictionary[int, NodeInfo]) -> CurveSample:
	var edge := graph.edges[eid]
	var a_id := edge.a
	var b_id := edge.b
	var a_pos := graph.nodes[a_id]
	var b_pos := graph.nodes[b_id]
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
	var steps := clampi(int(ceil(length / CURVE_STEP_LENGTH)), CURVE_MIN_STEPS, CURVE_MAX_STEPS)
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
	# @AI:WHY fused arclength: cum feeds clip_curve binary search, no second polyline pass
	var acc := 0.0
	curve.points.append(RoadGeometry.bezier_point(a_pos, c1, c2, b_pos, 0.0))
	curve.cum.append(0.0)
	for i in range(1, steps + 1):
		var point := RoadGeometry.bezier_point(a_pos, c1, c2, b_pos, float(i) / float(steps))
		acc += curve.points[i - 1].distance_to(point)
		curve.points.append(point)
		curve.cum.append(acc)
	curve.total = acc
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


# @AI:FN <=main.gd curve markers, handle drag
# @AI:HAZARD recomputes node info: O(E) per call; click-rate usage only
func get_edge_control_points(eid: int) -> CurveSample:
	if graph == null or not graph.edges.has(eid):
		return null
	var info := _collect_node_info()
	return _sample_edge(eid, info)


# @AI:FN <=main_ui.gd:_build_junction_arms, _rebuild_arm_handles ; arm face frame for gizmos
# @AI:INVARIANT center == node + outward*trim + left*lateral
# @AI:HAZARD recomputes node info: O(E) per call; selection/graph-change rate only
func get_arm_face(nid: int, eid: int) -> ArmFace:
	if graph == null or not graph.nodes.has(nid) or not graph.edges.has(eid):
		return null
	var edge := graph.edges[eid]
	if not edge.has_node(nid):
		return null
	var info := _collect_node_info()
	var curve := _sample_edge(eid, info)
	if curve == null:
		return null
	var at_a := nid == curve.a
	var trim := info[nid].get_trim(eid)
	var tangent := (curve.start_dir if at_a else curve.end_dir).normalized()
	var left := RoadGeometry.lateral(tangent)
	var outward := tangent if at_a else -tangent
	var lateral := curve.offset_a if at_a else curve.offset_b
	var face := ArmFace.new()
	face.center = graph.nodes[nid] + outward * trim + left * lateral
	face.outward = outward
	face.left = left
	face.half_width = edge.width * 0.5
	face.lateral = lateral
	face.slide = edge.get_slide(not at_a)
	return face


# @AI:FN <=main_ui.gd:_build_junction_markings ; seam pairs the transition node really paints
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



# @AI:BLOCK tags=node.info,arm.face
# @AI:FN <=rebuild, get_edge_control_points, get_arm_face ; derives arms, trim, loop and bands
# @AI:INVARIANT trim = max(own half width, every apex projection + CORNER_RADIUS), one pass
# @AI:WHY shared corners kill the road/junction seam: both meshes use identical points
# @AI:WHY three passes: the pair budget needs both raw trims before any face is placed
func _collect_node_info() -> Dictionary[int, NodeInfo]:
	if not _info_dirty:
		return _info_cache
	_resolve_node_tangents()
	var info: Dictionary[int, NodeInfo] = {}
	for nid in graph.nodes:
		info[nid] = NodeInfo.new(graph.nodes[nid])
	for eid in graph.edges:
		var edge := graph.edges[eid]
		var a_id := edge.a
		var b_id := edge.b
		if graph.nodes[a_id].distance_to(graph.nodes[b_id]) < MIN_EDGE_LENGTH:
			continue
		var half_width := edge.width * 0.5
		var arm_a := ArmInfo.new(eid, _outward(a_id, eid))
		arm_a.at_a = true
		arm_a.half_width = half_width
		arm_a.sidewalk_left = edge.sidewalk_left
		arm_a.sidewalk_right = edge.sidewalk_right
		info[a_id].arms.append(arm_a)
		# @AI:WHY mirrored at b: arm-left width acts on edge sidewalk_right
		var arm_b := ArmInfo.new(eid, _outward(b_id, eid))
		arm_b.at_a = false
		arm_b.half_width = half_width
		arm_b.sidewalk_left = edge.sidewalk_right
		arm_b.sidewalk_right = edge.sidewalk_left
		info[b_id].arms.append(arm_b)
	# @AI:VAR one curve per edge, sampled once; trim lookups fall back to 0 in this pass
	var curves: Dictionary[int, CurveSample] = {}
	for eid in graph.edges:
		curves[eid] = _sample_edge(eid, info)
	# @AI:VAR pass 1: raw trims + hull corners; no face is placed yet
	var corners_by_node: Dictionary[int, PackedVector3Array] = {}
	var raw_trim: Dictionary[int, Vector2] = {}
	for nid in info:
		var node: NodeInfo = info[nid]
		node.arms.sort_custom(_arm_angle_less)
		# @AI:VAR deg-2 mismatch splits the vertex: both faces + a transition band
		if node.arms.size() == DEGREE_PASS_THROUGH:
			node.transition_length = _transition_length(nid, node, curves)
		var corners: PackedVector3Array = []
		if node.is_junction():
			corners = _junction_corners(node)
			corners_by_node[nid] = corners
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			# @AI:VAR slide pulls the end face back; normalised to this node end
			var slide := graph.edges[arm.edge_id].get_slide(nid == curve.b)
			var trim := 0.0
			if node.is_junction():
				trim = _junction_trim(node, corners, arm, curve, nid)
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
	for eid in curves:
		var curve: CurveSample = curves[eid]
		if curve == null:
			continue
		var pair: Vector2 = raw_trim.get(eid, Vector2.ZERO)
		if pair.x + pair.y <= curve.total - MIN_MID_SEGMENT:
			continue
		for nid in [curve.a, curve.b]:
			var short_node: NodeInfo = info[nid]
			if not short_node.is_junction():
				continue
			for short_arm in short_node.arms:
				if short_arm.edge_id == eid:
					short_arm.absorbed = true
	# @AI:VAR pass 2: drawable trims, clamped per end, then scaled to the pair budget
	for nid in info:
		var node: NodeInfo = info[nid]
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				node.trim[arm.edge_id] = 0.0
				continue
			var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
			var trim := pair.x if arm.at_a else pair.y
			node.trim[arm.edge_id] = minf(trim, curve.total * TRIM_MAX_RATIO)
	for eid in curves:
		var curve: CurveSample = curves[eid]
		if curve == null:
			continue
		var node_a: NodeInfo = info[curve.a]
		var node_b: NodeInfo = info[curve.b]
		var sum := node_a.get_trim(eid) + node_b.get_trim(eid)
		var budget := maxf(curve.total - MIN_MID_SEGMENT, 0.0)
		if sum <= budget or sum <= 0.0:
			continue
		var scale := budget / sum
		node_a.trim[eid] = node_a.get_trim(eid) * scale
		node_b.trim[eid] = node_b.get_trim(eid) * scale
	# @AI:VAR pass 3: end faces, ribbons and the junction loop from the final trims
	for nid in info:
		var node: NodeInfo = info[nid]
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				arm.c_left = node.pos
				arm.c_right = node.pos
				continue
			var trim := node.get_trim(arm.edge_id)
			var end_corners := _end_corners(curve, nid, trim, arm.half_width)
			arm.c_left = end_corners[0]
			arm.c_right = end_corners[1]
			# @AI:VAR real face tangent drives the seam Hermite: linear arm.dir leaves gaps
			arm.tangent = _end_tangent(curve, nid, trim)
			if arm.tangent.length() < RoadGeometry.EPS:
				arm.tangent = arm.dir
		# @AI:WHY inset stays 0: corner bands begin exactly on the ribbon start faces
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			var trim := node.get_trim(arm.edge_id)
			var start_left := _sidewalk_start(curve, nid, trim, arm.half_width, arm.sidewalk_left, 0.0, 1.0)
			var start_right := _sidewalk_start(curve, nid, trim, arm.half_width, arm.sidewalk_right, 0.0, -1.0)
			if start_left.size() == 2:
				arm.set_start_left(start_left[0], start_left[1])
			if start_right.size() == 2:
				arm.set_start_right(start_right[0], start_right[1])
		# @AI:WHY degree<3 owns no loop: deg-2 mismatch is handled by _build_transition
		if not node.is_junction():
			continue
		node.hull = _build_junction_loop(node, corners_by_node.get(nid, PackedVector3Array()))
	_info_cache = info
	_info_dirty = false
	return info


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


# @AI:FN <=main.gd marking hover ; highlight one painted slot of the selected edge
func set_hover_marking(slot: int) -> void:
	if _hover_marking == slot:
		return
	_hover_marking = slot
	_rebuild_highlight()


# @AI:FN <=main.gd line tool ; hovered vertex, empty dictionary clears
func set_hover_anchor(anchor: Dictionary) -> void:
	if _same_anchor(_hover_anchor, anchor):
		return
	_hover_anchor = anchor.duplicate()
	_rebuild_highlight()


# @AI:FN <=main.gd line tool ; first picked vertex stays lit until the second pick
func set_pending_anchor(anchor: Dictionary) -> void:
	if _same_anchor(_pending_anchor, anchor):
		return
	_pending_anchor = anchor.duplicate()
	_rebuild_highlight()


# @AI:FN <=main_ui.gd:_build_junction_markings ; AUTO colour of a custom link reads its anchors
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
		var points: PackedVector3Array = paint["points"]
		var distance := _distance_to_polyline(point, points)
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
		var distance := _distance_to_polyline(point, points) - CUSTOM_PICK_BIAS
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
	var row_offsets := _point_offsets(clipped, span.x, curve)
	for slot in slots:
		if edge.get_marking_form(slot) == RoadEdge.MarkingForm.NONE:
			continue
		var geometry := _slot_geometry(edge, slot, curve.half_width)
		if not geometry.valid:
			continue
		var points := _offset_points(clipped, geometry.offset, Vector3.ZERO, Vector3.ZERO, curve, span.x, row_offsets)
		var distance := _distance_to_polyline(point, points)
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
	var lat: Vector3 = paint["lat"]
	var reach := float(paint["half"])
	_highlight_quad(builder, center - lat * reach, center + lat * reach, float(paint["length"]) + HIGHLIGHT_WIDTH_PAD)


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
		if _hover_lane >= 0 and _hover_lane < edge.lane_group.lanes.size():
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
	if not _hover_anchor.is_empty():
		var hover := _resolve_anchor(_hover_anchor)
		if not hover.is_empty():
			_add_anchor_quad(hover["pos"], surface, ANCHOR_DOT_HALF * 1.8)
	if not _pending_anchor.is_empty():
		var pending := _resolve_anchor(_pending_anchor)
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
	var row_offsets := _point_offsets(clipped, span.x, curve)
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


# @AI:FN <=_rebuild_highlight ; flat square marking one exposed vertex
func _add_anchor_quad(pos: Vector3, builder: SurfaceBuilder, half: float) -> void:
	var y := MARK_Y + HIGHLIGHT_LIFT * 2.0
	builder.add_quad(
		Vector3(pos.x - half, y, pos.z - half),
		Vector3(pos.x - half, y, pos.z + half),
		Vector3(pos.x + half, y, pos.z + half),
		Vector3(pos.x + half, y, pos.z - half), UP)
