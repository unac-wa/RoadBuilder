class_name RoadMeshRebuildPipeline
extends RoadMeshTaskMerge

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_rebuild_pipeline|extends=road_mesh_task_merge.gd|deps=road_mesh_task_merge.gd,mesh_snapshot.gd,mesh_task.gd,rebuild_phase.gd,upload/mesh_sector_publisher.gd,upload/mesh_lod_planner.gd|next=road_mesh_builder.gd|risk=5
#@ai:tags=rebuild,staged,dirty.scope,scope,prune,freeze,selection,decal,paint.fallback,upload,compose
# @AI:INVARIANT every upload composes cached clean parts + this job parts; no part is dropped
# @AI:INVARIANT part cache and anchor tables are cleared only on an all=true job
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


# @AI:FN <=setup/setters ; schedule the staged rebuild, work starts on a later frame
# @AI:WHY no inline mesh pass: a full rebuild here would stall the click frame
func rebuild() -> void:
	if graph == null or _asphalt == null:
		return
	info_cache.dirty = true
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


# @AI:FN <=_process ; one rebuild slice or the visible plan drain
func _process_frame(delta: float) -> void:
	if _phase != RebuildPhase.IDLE:
		_step_rebuild()
		# @AI:WHY same slice: the CUSTOM phase swapped a decal surface, the upload must land before the render
		planner.drain_overlay()
		return
	var probe_start := Time.get_ticks_usec() if PERF_SPIKE else 0
	planner.tick_lod()
	var probe_lod := Time.get_ticks_usec() if PERF_SPIKE else 0
	planner.drain_compose()
	var probe_compose := Time.get_ticks_usec() if PERF_SPIKE else 0
	planner.drain_overlay()
	if PERF_SPIKE:
		var done := Time.get_ticks_usec()
		if done - probe_start >= 2000:
			print("PERF IDLE lod=%.2fms compose=%.2fms overlay=%.2fms queue=%d" % [(probe_lod - probe_start) / 1000.0, (probe_compose - probe_lod) / 1000.0, (done - probe_compose) / 1000.0, planner.compose_pending()])
	if _pending_delay < 0.0:
		return
	_pending_delay -= delta
	if _pending_delay > 0.0:
		return
	_pending_delay = -1.0
	_begin_rebuild()
	# @AI:WHY same frame: starting the job and waiting for the next frame costs a visible step
	_step_rebuild()


# @AI:FN <=road_mesh_builder.setup, _begin_rebuild all branch ; full job drops the index, the build repopulates it
# @AI:WHY split: the publisher owns the sector layers and chunk tables, the planner owns the plan and its queues
func _clear_sector_index() -> void:
	for id: int in _overlay_layers:
		_overlay_layers[id].clear_cache()
	publisher.clear()
	planner.clear()


# @AI:FN <=_process ; snapshot the dirty scope, stale curves stay usable until replaced
# @AI:INVARIANT all=true is the only path that clears the part and anchor caches
func _begin_rebuild() -> void:
	_restart_pending = false
	_job_cursor = 0
	_tasks.clear()
	_mesh_dispatched = false
	_upload_layers.clear()
	publisher.upload_usec = 0
	publisher.reset_cursors()
	planner.dirty_all_cells = false
	_job_start_ms = Time.get_ticks_msec()
	var dirty := graph.take_dirty()
	_job_all = bool(dirty["all"]) or not parts.ready
	_job_edges = PackedInt32Array()
	_job_nodes = PackedInt32Array()
	_job_paint = PackedInt32Array()
	_job_face_nodes = PackedInt32Array()
	_job_decal = bool(dirty.get("decal", false))
	_job_decal_edges = dirty["decal_edges"]
	if _job_all:
		# @AI:WHY escalation: an unscoped or incomplete cache would leave stale geometry
		if not parts.ready and not bool(dirty["all"]):
			Log.debug("mesh rebuild escalated: part cache not ready", "road_mesh_builder", "_begin_rebuild")
		parts.edge_parts.clear()
		parts.node_parts.clear()
		parts.crosswalk_parts.clear()
		_paint_anchors.clear()
		_transition_paints.clear()
		_crosswalk_paints.clear()
		# @AI:WHY clear: guide rows append per member task, a full pass must not stack the old rows
		info_cache.guide_points.clear()
		_clear_sector_index()
		_collect_all_scope()
		publisher.mark_dirty(UPLOAD_BASE_LAYERS)
		publisher.mark_dirty(UPLOAD_MARKING_LAYERS)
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
		info_cache.dirty = true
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
	parts.node_parts.erase(nid)
	publisher.unindex_part(MeshChunkMath.part_handle(PART_NODE, nid))
	parts.crosswalk_parts.erase(nid)
	publisher.unindex_part(MeshChunkMath.part_handle(PART_CROSSWALK, nid))
	_drop_node_paint(nid)
	_drop_crosswalk_paint(nid)
	info_cache.guide_points.erase(nid)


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
	publisher.budget_deadline = deadline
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
				if not publisher.upload_base_layers(planner.visible_plan(), planner.dirty_all_cells):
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
					if publisher.dirty_layers.has(layer):
						_upload_layers.append(layer)
				_job_cursor = 0
				_phase = RebuildPhase.UPLOAD_MARKINGS
			RebuildPhase.UPLOAD_MARKINGS:
				# @AI:WHY resumable: seven layers times N dirty chunks must not eat one frame
				while _job_cursor < _upload_layers.size():
					if not publisher.upload_layer(_upload_layers[_job_cursor], planner.visible_plan(), planner.dirty_all_cells):
						return
					_job_cursor += 1
					if Time.get_ticks_usec() >= deadline:
						return
				_upload_layers.clear()
				_phase = RebuildPhase.DETAIL
			RebuildPhase.DETAIL:
				# @AI:WHY plan refresh before the uploads finish: new parts must become visible now
				planner.force_refresh()
				planner.tick_lod()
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
	if not sector_index.grid.plan(SectorGrid.MAX_OPS_PER_JOB).is_empty():
		planner.force_refresh()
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
		parts.ready = true
		planner.force_refresh()
	publisher.dirty_chunks.clear()
	planner.dirty_all_cells = false
	publisher.reset_cursors()
	_last_done_ms = Time.get_ticks_msec()
	var elapsed := _last_done_ms - _job_start_ms
	var upload_ms := roundi(publisher.upload_usec / 1000.0)
	var summary := "rebuilt edges=%d nodes=%d all=%s cost_ms=%d upload_ms=%d sectors=%d" % [_job_edges.size(), _job_nodes.size(), str(_job_all), elapsed, upload_ms, planner.visible_count()]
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
			info_cache.edge_geo.erase(eid)
			# @AI:WHY immediate: a deleted edge must leave the spatial hash even mid job
			_spatial_stale[eid] = true
	for eid in parts.edge_parts.keys():
		if not graph.edges.has(eid):
			publisher.unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
			parts.edge_parts.erase(eid)
			removed = true
	for nid in parts.node_parts.keys():
		if not graph.nodes.has(nid):
			publisher.unindex_part(MeshChunkMath.part_handle(PART_NODE, nid))
			parts.node_parts.erase(nid)
			removed = true
	for nid in parts.crosswalk_parts.keys():
		if not graph.nodes.has(nid):
			publisher.unindex_part(MeshChunkMath.part_handle(PART_CROSSWALK, nid))
			parts.crosswalk_parts.erase(nid)
			removed = true
	for nid in _paint_anchors.keys():
		if not graph.nodes.has(nid):
			_paint_anchors.erase(nid)
	if removed:
		publisher.mark_dirty(LAYER_ORDER)


# @AI:BLOCK tags=part.cache,parallel,dispatch,harvest
# @AI:FN <=COLLECT ; stale cache of every scope owner dropped before dispatch, main thread only
# @AI:WHY here: unindexing rewrites the sector index and the chunk dirty set
func _prepare_scope() -> void:
	publisher.mark_dirty(UPLOAD_BASE_LAYERS)
	publisher.mark_dirty(UPLOAD_MARKING_LAYERS)
	for eid in _job_edges:
		parts.edge_parts.erase(eid)
		publisher.unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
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
