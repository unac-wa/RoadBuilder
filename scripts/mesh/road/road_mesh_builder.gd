class_name RoadMeshBuilder
extends RoadMeshRebuildPipeline

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_orchestrator|extends=road_mesh_rebuild_pipeline.gd|deps=road_mesh_junction_design.gd,road_mesh_junction.gd,paint/road_mesh_edge_paint.gd,road_mesh_base.gd,road_sampler.gd,mesh_snapshot.gd,mesh_task.gd,paint_sink.gd,sector_grid.gd,sector_lod.gd,sector_layer.gd,marking_row.gd,paint_mark.gd,upload/mesh_sector_publisher.gd,upload/mesh_lod_planner.gd|callers=main.gd,main_base.gd|risk=5
#@ai:chain=road_mesh_base.gd,paint/road_mesh_edge_paint.gd,paint/road_mesh_median.gd,paint/road_mesh_transition_paint.gd,paint/road_mesh_anchor_store.gd,paint/road_mesh_highlight.gd,paint/road_mesh_crosswalk.gd,paint/road_mesh_custom_paint.gd,road_mesh_junction.gd,junction/road_mesh_junction_design.gd,road_mesh_state.gd,road_mesh_node_info.gd,road_mesh_task_merge.gd,road_mesh_rebuild_pipeline.gd,road_mesh_builder.gd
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

# @AI:FN <=pick/presenter ; empty when the node owns no guide endpoint row
func get_junction_guide_points(nid: int) -> Array:
	return info_cache.guide_points.get(nid, [])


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
	publisher.setup(parts, sector_index)
	planner.setup(get_viewport(), publisher, sector_index)
	info_cache.info.clear()
	info_cache.dirty = true
	info_cache.edge_geo.clear()
	info_cache.guide_points.clear()
	parts.edge_parts.clear()
	parts.node_parts.clear()
	parts.crosswalk_parts.clear()
	_clear_sector_index()
	parts.ready = false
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
	# @AI:WHY by reference: the paint scripts keep publishing into these tables, the planner drains them
	planner.bind_overlay(_overlay_layers, _overlay_cells, _overlay_dirty, _overlay_queue, _overlay_queued)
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
		print("PERF SPIKE road_mesh %.2fms phase=%d queue=%d" % [elapsed / 1000.0, _phase, planner.compose_pending()])


# @AI:FN <=main_base.gd drag mirror ; only records the flag, drag skips the stagger delay
# @AI:SYNC main_base.gd:_sync_builder_dragging
func set_dragging(value: bool) -> void:
	_dragging = value
