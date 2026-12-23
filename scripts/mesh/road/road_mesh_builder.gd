class_name RoadMeshBuilder
extends Node3D

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_orchestrator|deps=context/mesh_context.gd,context/mesh_job.gd,context/mesh_paint_job.gd,job/mesh_pipeline.gd,job/mesh_dispatch.gd,paint/mesh_edge_paint.gd,paint/mesh_node_paint.gd,paint/mesh_marks.gd,geometry/road_mesh_geometry.gd,cache/mesh_part_cache.gd,cache/mesh_node_info_cache.gd,cache/mesh_sector_index.gd,upload/mesh_sector_publisher.gd,upload/mesh_lod_planner.gd,sector_layer.gd,traffic_light_system.gd|callers=main.gd,main_base.gd,main_ui.gd,road_area_builder.gd,sidewalk_prop_builder.gd,arm_pick.gd,tests/test_mesh_hash.gd|risk=5
#@ai:chain=road_mesh_builder.gd
#@ai:tags=mesh,rebuild,incremental,part.cache,dirty.set,drag,sample,curve.cache,node.info,pick,highlight,anchor,sector,lod,chunk,worker.thread,facade,composition.root,owner.slot
# @AI:WHY composition over the old 15 deep chain: one Node facade, one context, one job, three paint parts
# @AI:INVARIANT full mesh invariant list + layer heights live in context/mesh_context.gd
# @AI:INVARIANT no part holds a RoadMeshBuilder reference: every dependency is injected in setup()
# @AI:INVARIANT a worker writes its own MeshTask and MeshPaintJob only, never a context field
# @AI:INVARIANT snap is null outside a job, so every _ctx.snap_* resolver falls back to the live graph
# @AI:INVARIANT a layer uploads only when a part of that layer changed; its flag clears on upload
# @AI:INVARIANT one configuration site: every constant is defined in context/mesh_context.gd and aliased here
# @AI:SYNC road_graph.gd:take_dirty
# @AI:SYNC sector_lod.gd:LAYER_FULL ; layer names must match LAYER_ORDER

# @AI:VAR constant aliases: every value is defined in context/mesh_context.gd only
const CURB_HEIGHT := MeshContext.CURB_HEIGHT
const ROAD_Y := MeshContext.ROAD_Y
const TINT_Y := MeshContext.TINT_Y
const MARK_Y := MeshContext.MARK_Y
const HULL_LIFT := MeshContext.HULL_LIFT
const BAND_BOTTOM := MeshContext.BAND_BOTTOM
const UP := MeshContext.UP
const MIN_EDGE_LENGTH := MeshContext.MIN_EDGE_LENGTH
const TRIM_MAX_RATIO := MeshContext.TRIM_MAX_RATIO
const MIN_MID_SEGMENT := MeshContext.MIN_MID_SEGMENT
const CURVE_SAGITTA := MeshContext.CURVE_SAGITTA
const CURVE_STEP_LENGTH := MeshContext.CURVE_STEP_LENGTH
const HANDLE_LENGTH_DIVISOR := MeshContext.HANDLE_LENGTH_DIVISOR
const HANDLE_CHORD_DIVISOR := MeshContext.HANDLE_CHORD_DIVISOR
const HANDLE_MIN_RATIO := MeshContext.HANDLE_MIN_RATIO
const HANDLE_MAX_RATIO := MeshContext.HANDLE_MAX_RATIO
const MIN_SIDEWALK := MeshContext.MIN_SIDEWALK
const MIN_SIDEWALK_SPAN := MeshContext.MIN_SIDEWALK_SPAN
const END_DIR_TOLERANCE := MeshContext.END_DIR_TOLERANCE
const SELECTION_INSET := MeshContext.SELECTION_INSET
const SELECTION_LIFT := MeshContext.SELECTION_LIFT
const CROSSWALK_PAD := MeshContext.CROSSWALK_PAD
const DEAD_END_PAD := MeshContext.DEAD_END_PAD
const DEGREE_PASS_THROUGH := MeshContext.DEGREE_PASS_THROUGH
const MIN_MARKING_SPAN := MeshContext.MIN_MARKING_SPAN
const MIN_MARKING_SEGMENT := MeshContext.MIN_MARKING_SEGMENT
const BOUNDARY_HALF_WIDTH := MeshContext.BOUNDARY_HALF_WIDTH
const EDGE_LINE_INSET := MeshContext.EDGE_LINE_INSET
const EDGE_LINE_MIN_CLEAR := MeshContext.EDGE_LINE_MIN_CLEAR
const MIN_EDGE_OFFSET := MeshContext.MIN_EDGE_OFFSET
const LINE_WIDTH := MeshContext.LINE_WIDTH
const DOUBLE_LINE_CLEAR := MeshContext.DOUBLE_LINE_CLEAR
const SOLID_STUB := MeshContext.SOLID_STUB
const LANE_TINT_CLAMP := MeshContext.LANE_TINT_CLAMP
const MIN_TINT_WIDTH := MeshContext.MIN_TINT_WIDTH
const ARROW_STICKER_LIFT := MeshContext.ARROW_STICKER_LIFT
const ARROW_STICKER_SEGMENT := MeshContext.ARROW_STICKER_SEGMENT
const ARROW_STICKER_NAMES := MeshContext.ARROW_STICKER_NAMES
const ARROW_STICKER_S3 := MeshContext.ARROW_STICKER_S3
const ARROW_STICKER_S6 := MeshContext.ARROW_STICKER_S6
const ARROW_STICKER_S9 := MeshContext.ARROW_STICKER_S9
const ARROW_STICKER_S4_5 := MeshContext.ARROW_STICKER_S4_5
const ARROW_STICKER_DEFAULT := MeshContext.ARROW_STICKER_DEFAULT
const ARROW_STICKER_STRIDE := MeshContext.ARROW_STICKER_STRIDE
const ARROW_STICKER_SPLIT_S9 := MeshContext.ARROW_STICKER_SPLIT_S9
const ARROW_STICKER_SPLIT_S6 := MeshContext.ARROW_STICKER_SPLIT_S6
const ARROW_STICKER_SPLIT_S4_5 := MeshContext.ARROW_STICKER_SPLIT_S4_5
const OVERLAY_CUSTOM_WHITE := MeshContext.OVERLAY_CUSTOM_WHITE
const OVERLAY_CUSTOM_YELLOW := MeshContext.OVERLAY_CUSTOM_YELLOW
const OVERLAY_CUSTOM_ORANGE := MeshContext.OVERLAY_CUSTOM_ORANGE
const OVERLAY_ARROW_BASE := MeshContext.OVERLAY_ARROW_BASE
const MEDIAN_GREEN_HEIGHT := MeshContext.MEDIAN_GREEN_HEIGHT
const MEDIAN_RAIL_HEIGHT := MeshContext.MEDIAN_RAIL_HEIGHT
const MEDIAN_RAIL_LOWER := MeshContext.MEDIAN_RAIL_LOWER
const MEDIAN_RAIL_UPPER := MeshContext.MEDIAN_RAIL_UPPER
const MEDIAN_RAIL_POST_STEP := MeshContext.MEDIAN_RAIL_POST_STEP
const MIN_MEDIAN_WIDTH := MeshContext.MIN_MEDIAN_WIDTH
const MEDIAN_LINE_CLEARANCE := MeshContext.MEDIAN_LINE_CLEARANCE
const CORNER_RADIUS := MeshContext.CORNER_RADIUS
const CORNER_ARC_STEPS := MeshContext.CORNER_ARC_STEPS
const CORNER_MIN_GAP := MeshContext.CORNER_MIN_GAP
const STRAIGHT_PAIR_DOT := MeshContext.STRAIGHT_PAIR_DOT
const MIN_CORNER_SIDEWALK := MeshContext.MIN_CORNER_SIDEWALK
const MIN_CAP_LENGTH := MeshContext.MIN_CAP_LENGTH
const TRANSITION_MIN := MeshContext.TRANSITION_MIN
const TRANSITION_MAX := MeshContext.TRANSITION_MAX
const TRANSITION_WIDTH_K := MeshContext.TRANSITION_WIDTH_K
const TRANSITION_STEP_LENGTH := MeshContext.TRANSITION_STEP_LENGTH
const TRANSITION_EPS := MeshContext.TRANSITION_EPS
const TRANSITION_TANGENT_RATIO := MeshContext.TRANSITION_TANGENT_RATIO
const TRANSITION_ANGLE_K := MeshContext.TRANSITION_ANGLE_K
const TRANSITION_FOLD_DOT := MeshContext.TRANSITION_FOLD_DOT
const TRANSITION_FOLD_RATIO := MeshContext.TRANSITION_FOLD_RATIO
const TRANSITION_MARK_MATCH := MeshContext.TRANSITION_MARK_MATCH
const TRANSITION_MARK_MARGIN := MeshContext.TRANSITION_MARK_MARGIN
const TRANSITION_PARALLEL_EPS := MeshContext.TRANSITION_PARALLEL_EPS
const CENTRE_MARK_PAIR := MeshContext.CENTRE_MARK_PAIR
const HIGHLIGHT_LIFT := MeshContext.HIGHLIGHT_LIFT
const HIGHLIGHT_WIDTH_PAD := MeshContext.HIGHLIGHT_WIDTH_PAD
const ANCHOR_DOT_HALF := MeshContext.ANCHOR_DOT_HALF
const CUSTOM_LINE_WIDTH := MeshContext.CUSTOM_LINE_WIDTH
const CUSTOM_LINE_LIFT := MeshContext.CUSTOM_LINE_LIFT
const CUSTOM_LINE_CURVE_MAX := MeshContext.CUSTOM_LINE_CURVE_MAX
const CUSTOM_LINE_CURVE_PERCENT_MAX := MeshContext.CUSTOM_LINE_CURVE_PERCENT_MAX
const CUSTOM_LINE_CURVE_RATIO_MAX := MeshContext.CUSTOM_LINE_CURVE_RATIO_MAX
const ZEBRA_START_PAD := MeshContext.ZEBRA_START_PAD
const ZEBRA_WIDTH := MeshContext.ZEBRA_WIDTH
const ZEBRA_GAP_MIN := MeshContext.ZEBRA_GAP_MIN
const ZEBRA_GAP_MAX := MeshContext.ZEBRA_GAP_MAX
const ZEBRA_PITCH_MIN := MeshContext.ZEBRA_PITCH_MIN
const ZEBRA_PITCH_MAX := MeshContext.ZEBRA_PITCH_MAX
const ZEBRA_PITCH_TARGET := MeshContext.ZEBRA_PITCH_TARGET
const ZEBRA_SIDE_PAD := MeshContext.ZEBRA_SIDE_PAD
const ZEBRA_EDGE_PAD := MeshContext.ZEBRA_EDGE_PAD
const CROSSWALK_PAD_MARGIN := MeshContext.CROSSWALK_PAD_MARGIN
const STOP_LINE_GAP := MeshContext.STOP_LINE_GAP
const STOP_LINE_WIDTH := MeshContext.STOP_LINE_WIDTH
const CROSSWALK_LINE_WIDTH := MeshContext.CROSSWALK_LINE_WIDTH
const DASH_LOOP_LIMIT := MeshContext.DASH_LOOP_LIMIT
const ZEBRA_STRIPE_LIMIT := MeshContext.ZEBRA_STRIPE_LIMIT
const SPATIAL_PAD := MeshContext.SPATIAL_PAD
const CROSSWALK_PICK_BIAS := MeshContext.CROSSWALK_PICK_BIAS
const CUSTOM_PICK_BIAS := MeshContext.CUSTOM_PICK_BIAS

# @AI:VAR job budget aliases: values are defined in context/mesh_job.gd only
const PERF_SPIKE := MeshJob.PERF_SPIKE
const PERF_SPIKE_USEC := MeshJob.PERF_SPIKE_USEC


# @AI:VAR node layers: Node children of this builder, injected into the parts that upload
var _asphalt: SectorLayer
var _sidewalk: SectorLayer
var _markings_white: SectorLayer
var _markings_yellow: SectorLayer
var _markings_orange: SectorLayer
var _tint_bus: SectorLayer
var _tint_bike: SectorLayer
var _median_green: SectorLayer
var _median_rail: SectorLayer
var _custom_white: SectorLayer
var _custom_yellow: SectorLayer
var _custom_orange: SectorLayer
var _selection: MeshLayer
var _highlight: MeshLayer
var _traffic: TrafficLightSystem
var _signal_state_provider: Callable

# @AI:VAR composition root: one context, one job record, one flow part per stage and three paint parts
var _ctx := MeshContext.new()
var _job := MeshJob.new()
var _pipeline := MeshPipeline.new()
var _dispatch := MeshDispatch.new()
var _edge_paint := MeshEdgePaint.new()
var _node_paint := MeshNodePaint.new()
var _marks := MeshMarks.new()
var publisher := MeshSectorPublisher.new()
var planner := MeshLodPlanner.new()

# @AI:VAR out of chain test hooks: the mesh tests set this before setup, the facade only records it
var validate_parts := false

# @AI:SIGNAL mesh_rebuilt ; emitted once per finished job, after every upload and the guide rows
# @AI:CONNECT road_area_builder.gd:_on_mesh_rebuilt, sidewalk_prop_builder.gd:_on_mesh_rebuilt, tests/test_mesh_hash.gd
signal mesh_rebuilt
var bridges := preload("res://scripts/mesh/road/bridge/bridge_layer.gd").new()
signal mesh_rebuild_rejected(reason: String)


# @AI:VAR data parts: single owner is the context, external callers read them through here
var parts: MeshPartCache:
	get:
		return _ctx.parts

var info_cache: MeshNodeInfoCache:
	get:
		return _ctx.info_cache

var sector_index: MeshSectorIndex:
	get:
		return _ctx.sector_index

var custom_line_curve_ratio: float:
	get:
		return _ctx.custom_line_curve_ratio
	set(value):
		_ctx.custom_line_curve_ratio = value


# @AI:FN scene node of main.tscn ; self-wires to %RoadGraph, standalone instances keep calling setup()
func _ready() -> void:
	if get_owner() == null:
		return
	var source := get_node_or_null("%RoadGraph") as RoadGraph
	if source == null:
		return
	setup(source)


# @AI:FN <=_ready ; one-time wiring, main.gd no longer calls it, all meshes rebuilt here first time
# @AI:WHY explicit injection: every part receives its collaborators here, no part reaches back
func setup(g: RoadGraph) -> void:
	_ctx.graph = g
	_ctx.snap = null
	_job.clear_scope()
	_pipeline.ctx = _ctx
	_pipeline.job = _job
	_pipeline.publisher = publisher
	_pipeline.planner = planner
	_pipeline.dispatch = _dispatch
	_pipeline.edge_paint = _edge_paint
	_pipeline.node_paint = _node_paint
	_pipeline.marks = _marks
	_dispatch.ctx = _ctx
	_dispatch.job = _job
	_dispatch.publisher = publisher
	_dispatch.edge_paint = _edge_paint
	_dispatch.node_paint = _node_paint
	_dispatch.marks = _marks
	_edge_paint.ctx = _ctx
	_node_paint.ctx = _ctx
	_node_paint.job = _job
	_marks.ctx = _ctx
	_marks.edge_paint = _edge_paint
	_node_paint.marks = _marks
	if not _pipeline.rebuild_finished.is_connected(_on_rebuild_finished):
		_pipeline.rebuild_finished.connect(_on_rebuild_finished)
	if not _pipeline.rebuild_rejected.is_connected(mesh_rebuild_rejected.emit):
		_pipeline.rebuild_rejected.connect(mesh_rebuild_rejected.emit)
	publisher.setup(_ctx.parts, _ctx.sector_index)
	planner.setup(get_viewport(), publisher, _ctx.sector_index)
	_ctx.info_cache.info.clear()
	_ctx.info_cache.dirty = true
	_ctx.info_cache.edge_geo.clear()
	_ctx.info_cache.guide_points.clear()
	_ctx.parts.edge_parts.clear()
	_ctx.parts.node_parts.clear()
	_ctx.parts.crosswalk_parts.clear()
	_pipeline.clear_sector_index()
	_ctx.parts.ready = false
	_asphalt = SectorLayer.new(self, "Asphalt", ProceduralTextures.asphalt_material(), true)
	_sidewalk = SectorLayer.new(self, "Sidewalk", ProceduralTextures.sidewalk_material(), true)
	_markings_white = SectorLayer.new(self, "MarkingsWhite", ProceduralTextures.marking_material(Color(0.72, 0.73, 0.7)))
	_markings_yellow = SectorLayer.new(self, "MarkingsYellow", ProceduralTextures.marking_material(Color(0.95, 0.78, 0.18)))
	_markings_orange = SectorLayer.new(self, "MarkingsOrange", ProceduralTextures.marking_material(Color(0.95, 0.34, 0.12)))
	# @AI:WHY rubber feel: bus red is heavily desaturated and matte, bike green keeps the defaults
	var bus_tint := ProceduralTextures.lane_tint_material(Color(0.24, 0.075, 0.06))
	bus_tint.set_shader_parameter(&"tint_saturation", 0.45)
	bus_tint.set_shader_parameter(&"tint_roughness", 0.97)
	# @AI:WHY higher lum reference: the bus red must stay dark under Forward+ ambient fill
	bus_tint.set_shader_parameter(&"tint_luma", 0.24)
	# @AI:WHY paint/tint stay shadowless: they float above the asphalt and would cast an offset ghost line
	_tint_bus = SectorLayer.new(self, "LaneTintBus", bus_tint)
	_tint_bike = SectorLayer.new(self, "LaneTintBike", ProceduralTextures.lane_tint_material(Color(0.09, 0.21, 0.13)))
	# @AI:WHY bike green matched to bus red: darker, less saturated, higher lum reference
	var bike_tint := _tint_bike.material as ShaderMaterial
	bike_tint.set_shader_parameter(&"tint_saturation", 0.5)
	bike_tint.set_shader_parameter(&"tint_roughness", 0.97)
	bike_tint.set_shader_parameter(&"tint_luma", 0.22)
	_median_green = SectorLayer.new(self, "MedianGreen", ProceduralTextures.median_green_material(), true)
	_median_rail = SectorLayer.new(self, "MedianRail", ProceduralTextures.median_rail_material(), true)
	publisher.sector_layers = {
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
	var selection_material := ProceduralTextures.marker_material(Color(1.0, 0.62, 0.2, 0.03))
	# Transparent sorting uses the whole mesh's origin, so keep the road tint below the lane tint.
	selection_material.render_priority = -1
	_selection = MeshLayer.new(self, "EdgeSelection", selection_material)
	_highlight = MeshLayer.new(self, "HoverHighlight", ProceduralTextures.marker_material(Color(0.25, 0.9, 1.0, 0.42)))
	_custom_white = SectorLayer.new(self, "CustomLinesWhite", ProceduralTextures.marking_material(Color(0.72, 0.73, 0.7)))
	_custom_yellow = SectorLayer.new(self, "CustomLinesYellow", ProceduralTextures.marking_material(Color(0.95, 0.78, 0.18)))
	_custom_orange = SectorLayer.new(self, "CustomLinesOrange", ProceduralTextures.marking_material(Color(0.95, 0.34, 0.12)))
	_ctx.overlay_layers = {
		OVERLAY_CUSTOM_WHITE: _custom_white,
		OVERLAY_CUSTOM_YELLOW: _custom_yellow,
		OVERLAY_CUSTOM_ORANGE: _custom_orange,
	}
	# @AI:WHY by reference: the paint parts keep publishing into these tables, the planner drains them
	planner.bind_overlay(_ctx.overlay_layers, _ctx.overlay_cells, _ctx.overlay_dirty, _ctx.overlay_queue, _ctx.overlay_queued)
	_setup_arrow_stickers()
	_setup_wait_arrow_layers()
	_traffic = TrafficLightSystem.new()
	_traffic.name = "TrafficLights"
	add_child(_traffic)
	_traffic.set_signal_state_provider(_signal_state_provider)
	_pipeline.selection = _selection
	_marks.highlight_layer = _highlight
	_marks.traffic = _traffic
	_ctx.graph.changed.connect(_pipeline.on_graph_changed)
	add_child(bridges)
	bridges.setup(_ctx)
	rebuild()


# @AI:FN graphics settings API ; change the road mesh view radius without rebuilding geometry
func set_view_distance(distance_m: float) -> void:
	planner.view_radius = maxf(distance_m, 32.0)
	planner.force_refresh()


# @AI:FN <=_setup_arrow_stickers ; "res://stickers/<name><suffix>.png", "" for an unknown shape
func _arrow_sticker_path(arrow: int, suffix: int) -> String:
	var index := arrow - Lane.Arrow.STRAIGHT
	if index < 0 or index >= ARROW_STICKER_NAMES.size():
		return ""
	return "res://stickers/%s%d.png" % [ARROW_STICKER_NAMES[index], suffix]


# @AI:FN <=setup ; one chunked decal layer per existing file, missing sizes fall back to xx2
# @AI:INVARIANT sticker textures load on the main thread: workers only read the table
func _setup_arrow_stickers() -> void:
	for layer: SectorLayer in _ctx.arrow_sticker_layers.values():
		layer.discard()
	for key: int in _ctx.arrow_sticker_layers:
		var id := _ctx.overlay_id_arrow(key)
		_ctx.overlay_cells.erase(id)
		_ctx.overlay_layers.erase(id)
	_ctx.arrow_sticker_layers.clear()
	_ctx.arrow_stickers.clear()
	_edge_paint.reset_arrow_decals()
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
			_ctx.arrow_stickers[key] = texture
			var layer := SectorLayer.new(self, "ArrowSticker%d_%d" % [arrow, suffix], ProceduralTextures.arrow_sticker_material(texture))
			_ctx.arrow_sticker_layers[key] = layer
			_ctx.overlay_layers[_ctx.overlay_id_arrow(key)] = layer


func _setup_wait_arrow_layers() -> void:
	_ctx.wait_arrow_aspects.clear()
	var layers := {
		Lane.Arrow.STRAIGHT: MeshContext.LAYER_WAIT_ARROW_STRAIGHT,
		Lane.Arrow.LEFT: MeshContext.LAYER_WAIT_ARROW_LEFT,
	}
	for arrow: int in layers:
		var key := _ctx.arrow_sticker_key(arrow, MeshContext.WAIT_ARROW_MAX_LENGTH)
		var texture: Texture2D = _ctx.arrow_stickers.get(key)
		if texture == null or texture.get_height() <= 0:
			continue
		var layer: String = layers[arrow]
		_ctx.wait_arrow_aspects[layer] = float(texture.get_width()) / float(texture.get_height())
		publisher.sector_layers[layer] = SectorLayer.new(self, "WaitArrow%d" % arrow, _ctx.arrow_sticker_layers[key].material)


# @AI:FN <=job/mesh_pipeline.gd:rebuild_finished ; the facade owns the only public rebuild signal
# @AI:INVARIANT emitted after the selection flush, the highlight and the merged guide rows
func _on_rebuild_finished() -> void:
	bridges.publish(_job)
	mesh_rebuilt.emit()


# A finished job may still be followed by a queued edit or a drag preview.
func geometry_settled() -> bool:
	return not _ctx.dragging and _job.phase == MeshJob.RebuildPhase.IDLE \
		and not _job.restart_pending and _job.pending_delay < 0.0


func set_signal_state_provider(provider: Callable) -> void:
	_signal_state_provider = provider
	if _traffic != null:
		_traffic.set_signal_state_provider(provider)


func refresh_signal_states() -> void:
	if _traffic != null:
		_traffic.refresh_states()


# @AI:FN <=selection_presenter.gd:_update_markers ; selection ribbon only: no full mesh pass
func set_selected_edge(eid: int) -> void:
	if _ctx.selected_edge == eid:
		return
	_ctx.selected_edge = eid
	_pipeline.flush_selection()


func is_sidewalk_edge(eid: int) -> bool:
	var edge: RoadEdge = _ctx.graph.edges.get(eid) if _ctx.graph != null else null
	return edge != null and edge.is_sidewalk()


func is_sidewalk_dead_end(eid: int, at_b: bool) -> bool:
	if not is_sidewalk_edge(eid):
		return false
	var edge: RoadEdge = _ctx.graph.edges[eid]
	return _ctx.graph.junction_degree(edge.b if at_b else edge.a) == 1


# @AI:FN <=road_topology.gd:split_edge ; cached sample of the last rebuild
# @AI:WHY fallback only runs for half edges created mid-surgery: cache is stale until flush
func get_edge_curve(eid: int) -> CurveSample:
	var edge: RoadEdge = _ctx.graph.edges.get(eid) if _ctx.graph != null else null
	if edge == null:
		return null
	if _ctx.edge_curves.has(eid):
		return _ctx.edge_curves[eid]
	var info: Dictionary[int, NodeInfo] = {}
	info[edge.a] = _query_entry(edge.a)
	info[edge.b] = _query_entry(edge.b)
	if info[edge.a] == null or info[edge.b] == null:
		return null
	return _sample_live_edge(eid, info)


# 车流和碰撞只读同一份端面与补片，查询时不触发几何重建。
func get_ramp_plan(rep: int) -> RampPlan:
	if _ctx == null or _ctx.graph == null or not _ctx.graph.nodes.has(rep):
		return null
	var node := _query_entry(rep)
	return node.ramp_plan if node != null and node.ramp and node.geometry_valid else null


# @AI:FN <=get_edge_curve, get_edge_control_points, get_arm_face, get_transition_seams ; one cached node entry
# @AI:WHY no collect: calling collect_node_info outside COLLECT rebuilds every node on the main thread
# @AI:WHY targeted entry: duplicating the whole cache per edge made a sim full pass O(E*N)
# @AI:HAZARD never mutate the returned entry: sampling only reads trims and arms
func _query_entry(nid: int) -> NodeInfo:
	var info: Dictionary[int, NodeInfo] = _ctx.snap.info if _ctx.snap != null else _ctx.info_cache.info
	var entry: NodeInfo = info.get(nid)
	if entry != null:
		return entry
	if _ctx.graph == null or not _ctx.graph.nodes.has(nid):
		return null
	return NodeInfo.new(_ctx.graph.nodes[nid], _ctx.graph.get_node_height(nid))


func _sample_live_edge(eid: int, info: Dictionary[int, NodeInfo]) -> CurveSample:
	if _ctx.snap == null:
		return _node_paint.sample_edge(eid, info)
	# A split or preview can query a new edge while the worker still reads an older graph.
	var live := MeshContext.new()
	live.graph = _ctx.graph
	live.info_cache = _ctx.info_cache
	live.node_tangent_override = _ctx.node_tangent_override
	live.seam_band_nodes = _ctx.seam_band_nodes
	var sampler := MeshNodePaint.new()
	sampler.ctx = live
	return sampler.sample_edge(eid, info)


# @AI:FN <=road_area_builder._mark_dirty ; scope of the last finished job, read only
# @AI:WHY accessor: the collision pass must not rebuild every edge for one edited marking row
func last_job_edges() -> PackedInt32Array:
	return _job.edges


func last_deleted_edges() -> PackedInt32Array:
	return _job.deleted_edges


# @AI:FN <=road_area_builder._mark_dirty ; true when the last job rebuilt the whole graph
func is_last_job_full() -> bool:
	return _job.all


# @AI:FN <=road_topology.gd ; spatial hash of the last rebuild, widened on demand
func query_edges_near_segment(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	return _ctx.query_edges_near_segment(a, b, margin)


# @AI:FN <=pick/presenter ; empty when the node owns no guide endpoint row
func get_junction_guide_points(nid: int) -> Array:
	return _ctx.info_cache.guide_points.get(nid, [])


# @AI:FN <=pick/presenter ; shared edge pick, height NAN follows the road surface
func pick_edge_at(point: Vector3, max_dist: float, height := NAN) -> int:
	return _ctx.pick_edge_at(point, max_dist, height)


# @AI:FN <=main_base.gd drag mirror ; drag updates use the geometry pipeline's 60 Hz interval
# @AI:SYNC main_base.gd:_sync_builder_dragging
func set_dragging(value: bool) -> void:
	_ctx.dragging = value


# @AI:FN <=main_base.gd:_sync_builder_dragging ; geometry handles use a separate rebuild interval
func set_geometry_dragging(value: bool) -> void:
	_pipeline.set_geometry_dragging(value)


# @AI:FN <=setters, graph.changed ; schedule the staged rebuild, work starts on a later frame
func rebuild() -> void:
	if _ctx.graph == null or _asphalt == null:
		return
	_pipeline.rebuild()


func pending_connection_error(require_ramp := false) -> String:
	return MeshPipeline.pending_connection_error(_ctx.graph, bridges.validate_pending, require_ramp)


# @AI:FN engine loop ; drives the staged rebuild, one budget slice per frame
# @AI:WHY probe wrapper: a spike line names the subsystem that broke the frame budget
func _process(delta: float) -> void:
	if not PERF_SPIKE:
		_pipeline.tick(delta)
		return
	var start := Time.get_ticks_usec()
	_pipeline.tick(delta)
	var elapsed := Time.get_ticks_usec() - start
	if elapsed >= PERF_SPIKE_USEC:
		print("PERF SPIKE road_mesh %.2fms phase=%d queue=%d" % [elapsed / 1000.0, _job.phase, planner.compose_pending()])


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; the visible plan is owned by upload/mesh_lod_planner.gd
# @AI:WHY forwarder: external callers keep the frozen facade, the part stays private
func has_visible_plan() -> bool:
	return publisher.has_visible_plan()


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; plan keys as a list, caller must not mutate
func visible_cells() -> Array[Vector2i]:
	return publisher.visible_cells()


# @AI:FN <=sidewalk_prop_builder._cell_visible ; one name for the shared 128m cell grid
func is_cell_visible(cell: Vector2i) -> bool:
	return publisher.is_cell_visible(cell)


# @AI:FN <=sidewalk_prop_builder._refresh_visibility ; curb and walk rim pairs of every node
func get_node_prop_band_map() -> Dictionary[int, Array]:
	return _node_paint.node_prop_band_map


# Mirrors MeshNodePaint._append_transition_band_pairs, including empty sides.
func has_prop_transition(nid: int) -> bool:
	var node := _query_entry(nid)
	return node != null and node.transition_length > 0.0 and node.arms.size() == DEGREE_PASS_THROUGH


# @AI:BLOCK tags=forward.paint,hover,anchor,custom.line
# @AI:FN <=main_base.gd, main_input.gd ; hover state is owned by the context, the paint part repaints
func set_hover_lane(index: int) -> void:
	_marks.set_hover_lane(index)


# @AI:FN <=main_base.gd, main_input.gd ; selected lane row highlight
func set_selected_lane(index: int) -> void:
	_marks.set_selected_lane(index)


# @AI:FN <=main_base.gd, main_input.gd ; hovered marking slot of the hovered edge
func set_hover_marking(slot: int) -> void:
	_marks.set_hover_marking(slot)


# @AI:FN <=main.gd, main_input.gd ; hovered paint anchor of the line tool
func set_hover_anchor(anchor: Dictionary) -> void:
	_marks.set_hover_anchor(anchor)


# @AI:FN <=main_input.gd ; first commit anchor of the pending custom line
func set_pending_anchor(anchor: Dictionary) -> void:
	_marks.set_pending_anchor(anchor)


# @AI:FN <=main_input.gd ; anchor dots follow the line tool only
func set_show_anchors(on: bool) -> void:
	_marks.set_show_anchors(on)


# @AI:FN <=main.gd, main_input.gd ; hovered marking of the eyedropper
func set_hover_paint(mark: PaintMark) -> void:
	_marks.set_hover_paint(mark)


# @AI:FN <=main_input.gd ; yellow anchors reject a custom line
func anchor_is_yellow(ref: Dictionary) -> bool:
	return _marks.anchor_is_yellow(ref)


# @AI:FN <=preview ; nearest paint anchor or an empty dictionary
func pick_paint_anchor(point: Vector3, max_dist: float) -> Dictionary:
	return _marks.pick_paint_anchor(point, max_dist)


# @AI:FN <=picker ; nearest marking row under the cursor
func pick_marking(point: Vector3, max_dist: float) -> PaintMark:
	return _marks.pick_marking(point, max_dist)


# @AI:FN <=main_input.gd ; append one custom marking link, the custom layers rebuild
func add_custom_line(a: Dictionary, b: Dictionary, form := RoadEdge.MarkingForm.SOLID, color := RoadEdge.MarkingColor.AUTO, pattern := RoadEdge.MarkingPattern.AUTO) -> bool:
	return _marks.add_custom_line(a, b, form, color, pattern)


# @AI:FN <=main_base.gd:line curve slider ; percent input, stored as a curve ratio
func set_custom_line_curve_ratio(percent: float) -> void:
	_marks.set_custom_line_curve_ratio(percent)


# @AI:FN <=main_base.gd slider ; percent -> bezier ratio, static so the UI needs no instance
static func curve_ratio_from_percent(percent: float) -> float:
	return MeshContext.curve_ratio_from_percent(percent)


# @AI:FN <=main_ui.gd slider ; bezier ratio -> percent
static func curve_percent_from_ratio(ratio: float) -> float:
	return MeshContext.curve_percent_from_ratio(ratio)


# @AI:FN <=main.gd curve markers, handle drag
# @AI:WHY cached info: never triggers a main thread collect on click
func get_edge_control_points(eid: int) -> CurveSample:
	var edge: RoadEdge = _ctx.graph.edges.get(eid) if _ctx.graph != null else null
	if edge == null:
		return null
	var info: Dictionary[int, NodeInfo] = {}
	info[edge.a] = _query_entry(edge.a)
	info[edge.b] = _query_entry(edge.b)
	if info[edge.a] == null or info[edge.b] == null:
		return null
	var curve := _sample_live_edge(eid, info)
	if curve != null and curve.sweep_degraded:
		curve.ctrl_a = curve.p0 + edge.ctrl_a
		curve.ctrl_b = curve.p3 + edge.ctrl_b
	return curve


# @AI:FN <=selection_presenter.gd:_build_junction_arms, _rebuild_arm_handles ; arm face frame for gizmos
# @AI:INVARIANT center == arm end node + outward*trim + left*lateral
# @AI:WHY group aware: a panel owns every member arm, a hull-less merge owns one arm per member info
# @AI:WHY cached info: never triggers a main thread collect when the selection refreshes
func get_arm_face(nid: int, eid: int) -> ArmFace:
	if _ctx.graph == null or not _ctx.graph.nodes.has(nid) or not _ctx.graph.edges.has(eid):
		return null
	var edge: RoadEdge = _ctx.graph.edges[eid]
	var rep := _ctx.graph.junction_rep(nid) if _ctx.graph.is_junction_member(nid) else nid
	var node: NodeInfo = _query_entry(rep)
	var arm := _find_arm(node, eid)
	# @AI:WHY fallback: a hull-less merged group keeps every arm on its own member info
	if arm == null and _ctx.graph.is_junction_member(nid):
		for end_nid in PackedInt32Array([edge.a, edge.b]):
			if _ctx.graph.junction_rep(end_nid) != rep:
				continue
			var end_node: NodeInfo = _query_entry(_node_paint.render_owner(end_nid))
			var found := _find_arm(end_node, eid)
			if found == null:
				continue
			node = end_node
			arm = found
			break
	if node == null or arm == null:
		return null
	var info: Dictionary[int, NodeInfo] = {}
	info[edge.a] = _query_entry(edge.a)
	info[edge.b] = _query_entry(edge.b)
	if info[edge.a] == null or info[edge.b] == null:
		return null
	var curve := _node_paint.sample_edge(eid, info)
	if curve == null:
		return null
	var at_a := arm.at_a
	# @AI:WHY the arm end, not the info key: a group face sits at its own member node
	var end := curve.a if at_a else curve.b
	if not _ctx.graph.nodes.has(end):
		return null
	var trim := node.get_trim(eid)
	var tangent := (curve.start_dir if at_a else curve.end_dir).normalized()
	var left := RoadGeometry.lateral(tangent)
	var outward := tangent if at_a else -tangent
	var lateral := curve.offset_a if at_a else curve.offset_b
	var face := ArmFace.new()
	face.center = _ctx.graph.nodes[end] + outward * trim + left * lateral
	# @AI:WHY node elevation: the gizmo must grab the face where the ramp actually leaves it
	face.center.y = _ctx.graph.get_node_height(end)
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
# @AI:WHY cached info: a missing node waits for the next rebuild instead of a main thread collect
func get_transition_seams(nid: int) -> Array[Dictionary]:
	var seams: Array[Dictionary] = []
	if _ctx.graph == null or not _ctx.graph.nodes.has(nid):
		return seams
	var node: NodeInfo = _query_entry(nid)
	if node == null or node.arms.size() != DEGREE_PASS_THROUGH or node.transition_length <= 0.0:
		return seams
	var start_specs := _marks.arm_marking_specs(node.arms[0], -1.0)
	var end_specs := _marks.arm_marking_specs(node.arms[1], 1.0)
	if start_specs.is_empty() or end_specs.is_empty():
		return seams
	var seen: Dictionary[String, bool] = {}
	for pairing in _marks.pair_specs(start_specs, end_specs):
		var from_spec: SeamSpec = pairing["from"]
		var to_spec: SeamSpec = pairing["to"]
		# @AI:WHY deleted seam: a NONE override paints nothing, so its HUD row must vanish
		if _ctx.graph.get_transition_form(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot) == RoadEdge.MarkingForm.NONE:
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


# @AI:VAR layer names of the MeshPaintJob tables: values defined in context/mesh_context.gd only
const LAYER_ASPHALT := MeshContext.LAYER_ASPHALT
const LAYER_SIDEWALK := MeshContext.LAYER_SIDEWALK
const LAYER_WHITE := MeshContext.LAYER_WHITE
const LAYER_YELLOW := MeshContext.LAYER_YELLOW
const LAYER_ORANGE := MeshContext.LAYER_ORANGE
const LAYER_BUS := MeshContext.LAYER_BUS
const LAYER_BIKE := MeshContext.LAYER_BIKE
const LAYER_MEDIAN_GREEN := MeshContext.LAYER_MEDIAN_GREEN
const LAYER_MEDIAN_RAIL := MeshContext.LAYER_MEDIAN_RAIL



# @AI:BLOCK tags=test.hook
# @AI:FN out of chain test hook ; the mesh tests read node info straight off the facade
func _collect_node_info() -> Dictionary[int, NodeInfo]:
	return _node_paint.collect_node_info()


# @AI:VAR out of chain test hook ; node part rows of the cache
var _node_parts: Dictionary[int, Dictionary]:
	get:
		return _ctx.parts.node_parts


# @AI:FN out of chain test hook ; marking rows of one edge into explicit builders
func _build_edge_markings(eid: int, curve: CurveSample, info: Dictionary[int, NodeInfo], white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, bus: SurfaceBuilder, bike: SurfaceBuilder) -> void:
	_edge_paint._build_edge_markings(eid, curve, info, white, yellow, orange, bus, bike)


# @AI:FN out of chain test hook ; snapshot aware edge lookup
func _snap_edge(eid: int) -> RoadEdge:
	return _ctx.snap_edge(eid)


# @AI:FN out of chain test hook ; one offset line, shared with the paint parts
func _draw_offset_line(offset: float, s0: float, s1: float, curve: CurveSample, builder: SurfaceBuilder, width: float, dashed: bool, dash_len: float, dash_period: float, clipped := PackedVector3Array(), offsets := PackedFloat64Array()) -> void:
	_ctx.draw_offset_line(offset, s0, s1, curve, builder, width, dashed, dash_len, dash_period, clipped, offsets)


# @AI:FN out of chain test hook ; offset polyline of a sampled span
func _offset_points(points: PackedVector3Array, offset: float, start_dir: Vector3, end_dir: Vector3, curve: CurveSample, start_s: float, offsets := PackedFloat64Array()) -> PackedVector3Array:
	return _ctx.offset_points(points, offset, start_dir, end_dir, curve, start_s, offsets)


# @AI:VAR constant aliases: values are defined in the mesh context only
const LAYER_ORDER := MeshContext.LAYER_ORDER
