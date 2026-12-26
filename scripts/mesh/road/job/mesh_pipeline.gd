class_name MeshPipeline
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_pipeline|deps=context/mesh_context.gd,context/mesh_job.gd,context/mesh_paint_job.gd,job/mesh_dispatch.gd,mesh_snapshot.gd,mesh_task.gd,upload/mesh_sector_publisher.gd,upload/mesh_lod_planner.gd,paint/mesh_edge_paint.gd,paint/mesh_node_paint.gd,paint/mesh_marks.gd|callers=road_mesh_builder.gd|risk=5
#@ai:tags=rebuild,staged,dirty.scope,scope,prune,freeze,selection,decal,paint.fallback,upload,compose,signal,delete.queue,layer.mask,pending.check
# @AI:INVARIANT every upload composes cached clean parts + this job parts; no part is dropped
# @AI:INVARIANT part cache and anchor tables are cleared only on an all=true job
# @AI:INVARIANT the facade owns the Node children: this part only uploads through injected layers
# @AI:INVARIANT deleted ids leave the cache through the graph delete queue, never through a full table scan
# @AI:INVARIANT a chunk upload carries a layer mask: only the invalidated layers of that chunk recompose
# @AI:SIGNAL rebuild_finished ; emitted at the end of _finish_rebuild, the facade re-emits mesh_rebuilt
# @AI:CONNECT road_mesh_builder.gd:setup connects rebuild_finished -> _on_rebuild_finished
# @AI:SYNC road_graph.gd:take_dirty,take_deleted ; scoped dirty schema feeds _begin_rebuild

# @AI:VAR injected collaborators: shared context, job record, flow parts and the mesh parts
var ctx: MeshContext
var job: MeshJob
var publisher: MeshSectorPublisher
var planner: MeshLodPlanner
var dispatch: MeshDispatch
var edge_paint: MeshEdgePaint
var node_paint: MeshNodePaint
var marks: MeshMarks
# @AI:VAR selection layer: MeshLayer node child, owned by road_mesh_builder.gd
var selection: MeshLayer

# @AI:SIGNAL rebuilt: re-emitted by the facade as mesh_rebuilt
signal rebuild_finished
signal rebuild_rejected(reason: String)
# @AI:VAR job budget aliases: values are defined in context/mesh_job.gd only
const REBUILD_BUDGET_USEC := MeshJob.REBUILD_BUDGET_USEC
const PERF_SPIKE := MeshJob.PERF_SPIKE
const REBUILD_DELAY_MAX := MeshJob.REBUILD_DELAY_MAX
const REBUILD_CONTINUOUS_MS := MeshJob.REBUILD_CONTINUOUS_MS
const REBUILD_SLOW_MS := MeshJob.REBUILD_SLOW_MS
const DRAG_REBUILD_INTERVAL_USEC := 16667
var _last_drag_rebuild_usec := 0
var _geometry_dragging := false
var _rebuild_on_next_change := false
var _previous_info: Dictionary[int, NodeInfo] = {}
var _previous_tangents: Dictionary[int, Dictionary] = {}
var _previous_seams: Dictionary[int, bool] = {}


# @AI:VAR confirm-frame surface check record: one worker owns one node or edge validation
class PendingSurfaceCheck:
	extends RefCounted
	var nid := -1
	var eid := -1
	var error := ""

# @AI:FN <=set_selected_edge, _finish_rebuild ; rebuild the selection layer alone
func flush_selection() -> void:
	var ribbon := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	if ctx.selected_edge != -1 and ctx.graph != null and ctx.graph.edges.has(ctx.selected_edge):
		var curve: CurveSample = ctx.edge_curves.get(ctx.selected_edge)
		# @AI:WHY no fallback collect: collect_node_info outside COLLECT rebuilds every node on the main thread
		# @AI:CONSTRAINT a missing curve waits for the next rebuild, the selection layer skips this pass
		if curve != null:
			edge_paint.build_selection_ribbon(curve, ribbon)
	selection.upload(ribbon)


# @AI:FN <=setup/setters ; schedule the staged rebuild, work starts on a later frame
# @AI:WHY no inline mesh pass: a full rebuild here would stall the click frame
func rebuild() -> void:
	if ctx.graph == null:
		return
	ctx.info_cache.dirty = true
	_schedule_rebuild(false)


func set_geometry_dragging(value: bool) -> void:
	if value and not _geometry_dragging:
		_last_drag_rebuild_usec = Time.get_ticks_usec()
		# 按下前已经排队的更新也合并进首次拖动，避免连续启动两个任务。
		if job.phase == MeshJob.RebuildPhase.IDLE and job.pending_delay >= 0.0:
			job.pending_delay = DRAG_REBUILD_INTERVAL_USEC / 1000000.0
	_geometry_dragging = value


# @AI:FN <=rebuild, _on_graph_changed ; idle -> start, busy -> restart once after the job
# @AI:WHY dragging is rate-limited separately so the preview road can follow without rebuilding on every input event
func _schedule_rebuild(stagger: bool) -> void:
	if job.phase != MeshJob.RebuildPhase.IDLE:
		job.restart_pending = true
		return
	if job.pending_delay >= 0.0:
		return
	var delay := 0.0
	if ctx.dragging or _drag_rebuild_delay_seconds(Time.get_ticks_usec()) > 0.0:
		delay = _drag_rebuild_delay_seconds(Time.get_ticks_usec())
	elif stagger and Time.get_ticks_msec() - job.last_done_ms > REBUILD_CONTINUOUS_MS:
		delay = randf() * REBUILD_DELAY_MAX
	job.pending_delay = delay


func _drag_rebuild_delay_seconds(now_usec: int) -> float:
	if _last_drag_rebuild_usec <= 0:
		return 0.0
	var elapsed := now_usec - _last_drag_rebuild_usec
	return maxf(0.0, float(DRAG_REBUILD_INTERVAL_USEC - elapsed) / 1000000.0)


# @AI:FN <=road_graph.changed (connected in setup) ; marks state only, never builds inline
# @AI:WHY no direct dirty flags: a decal-only edit must not resample node info or reindex space
func on_graph_changed() -> void:
	_schedule_rebuild(true)


# @AI:FN <=_process ; one rebuild slice or the visible plan drain
func tick(delta: float) -> void:
	if job.phase != MeshJob.RebuildPhase.IDLE:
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
	if job.pending_delay < 0.0:
		return
	job.pending_delay -= delta
	if job.pending_delay > 0.0:
		return
	job.pending_delay = -1.0
	if ctx.dragging:
		_last_drag_rebuild_usec = Time.get_ticks_usec()
	_begin_rebuild()
	# @AI:WHY same frame: starting the job and waiting for the next frame costs a visible step
	_step_rebuild()


# @AI:FN <=road_mesh_builder.setup, _begin_rebuild all branch ; full job drops the index, the build repopulates it
# @AI:WHY split: the publisher owns the sector layers and chunk tables, the planner owns the plan and its queues
func clear_sector_index() -> void:
	for id: int in ctx.overlay_layers:
		ctx.overlay_layers[id].clear_cache()
	publisher.clear()
	planner.clear()


# @AI:FN <=_process ; snapshot the dirty scope, stale curves stay usable until replaced
# @AI:INVARIANT all=true is the only path that clears the part and anchor caches
func _begin_rebuild() -> void:
	job.restart_pending = false
	job.cursor = 0
	job.tasks.clear()
	job.mesh_dispatched = false
	job.upload_layers.clear()
	publisher.upload_usec = 0
	publisher.reset_cursors()
	planner.dirty_all_cells = false
	job.start_ms = Time.get_ticks_msec()
	var dirty := ctx.graph.take_dirty()
	var deleted := ctx.graph.take_deleted()
	job.deleted_edges = PackedInt32Array()
	job.deleted_nodes = PackedInt32Array()
	for eid: int in deleted["edges"]:
		if not ctx.graph.edges.has(eid):
			job.deleted_edges.append(eid)
	for nid: int in deleted["nodes"]:
		if not ctx.graph.nodes.has(nid):
			job.deleted_nodes.append(nid)
	job.all = bool(dirty["all"]) or not ctx.parts.ready or _rebuild_on_next_change
	_rebuild_on_next_change = false
	job.edges = PackedInt32Array()
	job.nodes = PackedInt32Array()
	job.paint = PackedInt32Array()
	job.face_nodes = PackedInt32Array()
	job.decal = bool(dirty.get("decal", false))
	job.decal_edges = dirty["decal_edges"]
	if job.all:
		# @AI:WHY escalation: an unscoped or incomplete cache would leave stale geometry
		if not ctx.parts.ready and not bool(dirty["all"]):
			Log.debug("mesh rebuild escalated: part cache not ready", "road_mesh_builder", "_begin_rebuild")
		_collect_all_scope()
	else:
		_merge_dirty_scope(dirty)
		# @AI:WHY skip the overlap: a geometry task already rebuilds every layer of that edge
		for eid in dirty["paint_edges"]:
			if not job.edges.has(eid):
				job.paint.append(eid)
		_collect_paint_nodes()
	# @AI:WHY scoped only: a decal or paint job leaves the bands, the node info and the spatial hash intact
	var geometry_scope := job.all or not job.edges.is_empty() or not job.nodes.is_empty() or not job.face_nodes.is_empty()
	if geometry_scope:
		ctx.info_cache.dirty = true
	job.custom = job.all or bool(dirty.get("custom", false)) or _custom_links_touched()
	Log.debug("mesh rebuild begin edges=%d nodes=%d all=%s" % [job.edges.size(), job.nodes.size(), str(job.all)], "road_mesh_builder", "_begin_rebuild")
	job.phase = MeshJob.RebuildPhase.COLLECT


# @AI:FN <=_begin_rebuild all branch ; whole ctx.graph in edge-then-node draw order
func _collect_all_scope() -> void:
	for eid in ctx.graph.edges:
		job.edges.append(eid)
	for nid in ctx.graph.nodes:
		job.nodes.append(nid)


# @AI:FN <=_begin_rebuild incremental branch ; dirty ids expanded by exactly one hop
# @AI:INVARIANT direct edge edits reach both endpoint faces, swept junction arms only their own edge
# @AI:WHY no second hop here: road_graph._mark_affected_scope already feeds every junction arm as a dirty edge
func _merge_dirty_scope(dirty: Dictionary) -> void:
	# @AI:WHY live filter: a deleted id in the scope made _info_scope_reps bail out to a full collect
	job.edges = PackedInt32Array()
	for eid in dirty["edges"]:
		var live_eid := int(eid)
		if ctx.graph.edges.has(live_eid) and not job.edges.has(live_eid):
			job.edges.append(live_eid)
	job.nodes = PackedInt32Array()
	for nid in dirty["nodes"]:
		var live_nid := int(nid)
		if ctx.graph.nodes.has(live_nid) and not job.nodes.has(live_nid):
			job.nodes.append(live_nid)
	for nid in dirty["face_nodes"]:
		_add_face_node(int(nid))
	# @AI:WHY no edge endpoint sweep: graph mark_edge already adds faces for direct edits, swept arms keep far panels cached
	# @AI:WHY one hop: a moved node reshapes every road touching it, and nothing further out
	for nid in job.nodes:
		for inc in ctx.graph.incident_edges(nid):
			if not job.edges.has(inc):
				job.edges.append(inc)
	# @AI:WHY rep joins: the group panel owns every member face, one member edit reshapes it whole
	for index in job.nodes.size():
		_add_face_node(job.nodes[index])


# @AI:FN <=_merge_dirty_scope ; dedup face-node scope, a panel member maps to its panel rep
func _add_face_node(nid: int) -> void:
	var target := node_paint.render_owner(nid)
	if not ctx.graph.nodes.has(target):
		return
	if job.nodes.has(target) or job.face_nodes.has(target):
		return
	job.face_nodes.append(target)


# @AI:FN <=_step_rebuild CUSTOM phase ; edges whose sticker decals this job repaints
# @AI:INVARIANT whole ctx.graph only for an all job or a decal job without edge ids
func _arrow_decal_scope() -> PackedInt32Array:
	var scope := PackedInt32Array()
	if job.all or (job.decal and job.decal_edges.is_empty()):
		for eid in ctx.graph.edges:
			scope.append(eid)
		return scope
	for eid in job.edges:
		if not scope.has(eid):
			scope.append(eid)
	if not job.decal:
		return scope
	for eid in job.decal_edges:
		if not scope.has(eid):
			scope.append(eid)
	return scope


# @AI:FN <=_step_rebuild CUSTOM phase ; sticker-less arrows fall back to vector marking geometry
# @AI:WHY one extra job per edge only: an edge already in this scope is repainted anyway
func _apply_arrow_paint_fallback() -> void:
	for key in ctx.arrow_paint_needed:
		var eid := int(key)
		if ctx.arrow_paint_edges.has(eid) or job.edges.has(eid):
			continue
		ctx.graph.mark_edge(eid)
		_schedule_rebuild(false)
	ctx.arrow_paint_edges = ctx.arrow_paint_needed


# @AI:FN <=_begin_rebuild incremental branch ; seam paint of both ends follows the marking overrides
func _collect_paint_nodes() -> void:
	for eid in job.paint:
		var edge: RoadEdge = ctx.graph.edges.get(eid)
		if edge == null:
			continue
		for nid in [edge.a, edge.b]:
			_add_face_node(nid)


# @AI:BLOCK tags=delete.queue,cache.evict
# @AI:FN <=_begin_rebuild, _finish_rebuild ; evict the caches of every id the graph recorded as deleted
# @AI:INVARIANT a recorded id that exists again is skipped: undo restore must keep its geometry
# @AI:WHY returns the dropped part count: the caller decides whether a follow-up upload is needed
func _publish_deletions() -> int:
	var dropped := 0
	for id in job.deleted_edges:
		ctx.deleted_edges[id] = true
		if _drop_edge_cache(id):
			dropped += 1
	for id in job.deleted_nodes:
		# @AI:WHY here not in _drop_node_cache: a scope drop runs after the collect, it would erase a live entry
		ctx.info_cache.info.erase(id)
		ctx.node_tangent_override.erase(id)
		ctx.seam_band_nodes.erase(id)
		node_paint.node_prop_band_map.erase(id)
		marks.drop_traffic_node(id)
		if _drop_node_cache(id):
			dropped += 1
	return dropped


# @AI:FN <=_consume_deleted ; curve, sample cache, part index and spatial record of one dead edge
func _drop_edge_cache(eid: int) -> bool:
	ctx.edge_curves.erase(eid)
	ctx.info_cache.edge_geo.erase(eid)
	# @AI:WHY immediate: a deleted edge must leave the spatial hash even mid job
	ctx.spatial_stale[eid] = true
	if not ctx.parts.edge_parts.has(eid):
		return false
	ctx.parts.edge_parts.erase(eid)
	publisher.unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
	return true


# @AI:FN <=_consume_deleted, _drop_node_scope ; hull, zebra part index and every pick record of one node
func _drop_node_cache(nid: int) -> bool:
	var dropped := 0
	if ctx.parts.node_parts.has(nid) or ctx.parts.crosswalk_parts.has(nid):
		dropped = 1
	ctx.parts.node_parts.erase(nid)
	publisher.unindex_part(MeshChunkMath.part_handle(PART_NODE, nid))
	ctx.parts.crosswalk_parts.erase(nid)
	publisher.unindex_part(MeshChunkMath.part_handle(PART_CROSSWALK, nid))
	dispatch.drop_node_paint(nid)
	dispatch.drop_crosswalk_paint(nid)
	ctx.info_cache.guide_points.erase(nid)
	node_paint.node_prop_band_map.erase(nid)
	return dropped > 0


# @AI:FN <=_prepare_scope ; one node drop: parts, crosswalk parts and every pick cache
func _drop_node_scope(nid: int) -> void:
	_drop_node_cache(nid)


# @AI:FN <=_begin_rebuild ; custom links resolve node anchors: any touched node needs the pass
# @AI:WHY skipped pass keeps the previous custom layers: they are separate from the base layers
# @AI:WHY deleted anchor: a cascade delete or undo can drop a node a link still points at
func _custom_links_touched() -> bool:
	var geometry_scope := not job.nodes.is_empty() or not job.edges.is_empty() or not job.face_nodes.is_empty()
	for link in ctx.graph.custom_markings:
		for key in ["a", "b"]:
			var vertex: Dictionary = link[key]
			var nid := int(vertex.get("node", -1))
			if not ctx.graph.nodes.has(nid):
				return true
			# @AI:WHY short circuit: a paint or decal job cannot move a custom link anchor
			if not geometry_scope:
				continue
			if job.nodes.has(nid) or job.face_nodes.has(nid):
				return true
			for eid in ctx.graph.incident_edges(nid):
				if job.edges.has(eid):
					return true
	return false


# @AI:FN <=_step_rebuild DETAIL ; junction reps whose info this job refreshed
# @AI:WHY scoped: paint, decal and delete jobs carry no junction change, the cached traffic stays
func _traffic_scope() -> PackedInt32Array:
	var scope := PackedInt32Array()
	if job.all:
		return scope
	for nid in job.nodes:
		_add_traffic_rep(scope, nid)
	for nid in job.face_nodes:
		_add_traffic_rep(scope, nid)
	return scope


# @AI:FN <=_traffic_scope ; map a dirty member to its panel rep, deduplicated
func _add_traffic_rep(scope: PackedInt32Array, nid: int) -> void:
	if not ctx.graph.nodes.has(nid):
		return
	var rep := node_paint.render_owner(nid)
	if not scope.has(rep):
		scope.append(rep)


# @AI:FN <=_process ; phases chain inside one budget slice, small jobs land in a single frame
# @AI:WHY staged uploads: asphalt/sidewalk first, paint next, details last so the base reads first
# @AI:WHY one phase per frame added ~8 frames of drag latency: keep chaining until the budget is gone
func _step_rebuild() -> void:
	var deadline := Time.get_ticks_usec() + REBUILD_BUDGET_USEC
	publisher.budget_deadline = deadline
	while job.phase != MeshJob.RebuildPhase.IDLE:
		match job.phase:
			MeshJob.RebuildPhase.COLLECT:
				# @AI:WHY guard: an empty geometry scope made collect_node_info clear the cache and rebuild every node
				if job.all or not job.edges.is_empty() or not job.nodes.is_empty() or not job.face_nodes.is_empty():
					if not _collect_valid_geometry():
						return
				else:
					job.info = ctx.info_cache.info
				_freeze_snapshot()
				job.cursor = 0
				job.phase = MeshJob.RebuildPhase.MESH
			MeshJob.RebuildPhase.MESH:
				# @AI:WHY yield the whole frame: workers own the geometry time, the slice only merges
				if not job.mesh_dispatched:
					dispatch.dispatch_mesh()
					job.mesh_dispatched = true
					return
				if not dispatch.collect_mesh(deadline):
					return
				if not job.geometry_error.is_empty():
					_reject_rebuild(job.geometry_error)
					return
				_begin_publication()
				job.phase = MeshJob.RebuildPhase.PUBLISH
			MeshJob.RebuildPhase.PUBLISH:
				if not dispatch.publish_mesh(deadline):
					return
				job.mesh_dispatched = false
				job.cursor = 0
				job.phase = MeshJob.RebuildPhase.UPLOAD_BASE
			MeshJob.RebuildPhase.UPLOAD_BASE:
				# @AI:WHY resumable: one layer composes many sector chunks, so a layer may span several slices
				if not publisher.upload_base_layers(planner.visible_plan(), planner.dirty_all_cells):
					return
				job.cursor = 0
				job.phase = MeshJob.RebuildPhase.CUSTOM
			MeshJob.RebuildPhase.CUSTOM:
				# @AI:WHY after the merge: custom links resolve the anchors the workers just cached
				if job.custom:
					marks.rebuild_custom_layer()
				# @AI:WHY gated: a paint-only job cannot move an arrow, the sticker pass is pure waste
				# @AI:WHY delete queue: a delete-only job still prunes the vanished edge stickers
				if job.all or job.decal or not job.edges.is_empty() or not job.nodes.is_empty() or not ctx.deleted_edges.is_empty():
					edge_paint.rebuild_arrow_stickers(_arrow_decal_scope(), job.all, ctx.deleted_edges)
					_apply_arrow_paint_fallback()
				job.upload_layers.clear()
				for layer in UPLOAD_MARKING_LAYERS:
					if publisher.dirty_layers.has(layer):
						job.upload_layers.append(layer)
				job.cursor = 0
				job.phase = MeshJob.RebuildPhase.UPLOAD_MARKINGS
			MeshJob.RebuildPhase.UPLOAD_MARKINGS:
				# @AI:WHY resumable: seven layers times N dirty chunks must not eat one frame
				while job.cursor < job.upload_layers.size():
					if not publisher.upload_layer(job.upload_layers[job.cursor], planner.visible_plan(), planner.dirty_all_cells):
						return
					job.cursor += 1
					if Time.get_ticks_usec() >= deadline:
						return
				job.upload_layers.clear()
				job.phase = MeshJob.RebuildPhase.DETAIL
			MeshJob.RebuildPhase.DETAIL:
				# @AI:WHY plan refresh before the uploads finish: new parts must become visible now
				planner.force_refresh()
				planner.tick_lod()
				marks.build_traffic(job.info, _traffic_scope(), job.all)
				_finish_rebuild()
			_:
				job.phase = MeshJob.RebuildPhase.IDLE
		if Time.get_ticks_usec() >= deadline:
			return


func _collect_valid_geometry() -> bool:
	_previous_info = ctx.info_cache.info.duplicate()
	_previous_tangents = ctx.node_tangent_override.duplicate()
	_previous_seams = ctx.seam_band_nodes.duplicate()
	_seed_member_info()
	job.info = node_paint.collect_node_info()
	# 在分派铺面任务之前保留求解器的诊断，只检查本轮更新范围。
	var error := _connection_error()
	if not error.is_empty():
		_reject_rebuild(error)
		return false
	return true


func _reject_rebuild(error: String) -> void:
	Log.warn("保留原路面。" + error, "road_mesh_builder", "_reject_rebuild")
	ctx.snap = null
	ctx.info_cache.info = _previous_info
	ctx.node_tangent_override = _previous_tangents
	ctx.seam_band_nodes = _previous_seams
	ctx.info_cache.edge_geo.clear()
	_previous_info = {}
	_previous_tangents = {}
	_previous_seams = {}
	job.clear_scope()
	job.phase = MeshJob.RebuildPhase.IDLE
	_rebuild_on_next_change = true
	rebuild_rejected.emit(error)
	if job.restart_pending:
		job.restart_pending = false
		_schedule_rebuild(false)


static func pending_geometry(graph: RoadGraph) -> MeshPipeline:
	# Build confirmation derives the same scoped faces without reading or editing a running job.
	var check := MeshPipeline.new()
	check.ctx = MeshContext.new()
	check.ctx.graph = graph
	check.job = MeshJob.new()
	check.job.phase = MeshJob.RebuildPhase.COLLECT
	check.node_paint = MeshNodePaint.new()
	check.node_paint.ctx = check.ctx
	check.node_paint.job = check.job
	check._merge_dirty_scope(graph.pending_geometry())
	if check.job.edges.is_empty() and check.job.nodes.is_empty() and check.job.face_nodes.is_empty():
		return null
	check._seed_member_info()
	check.job.info = check.node_paint.collect_node_info()
	return check


static func pending_connection_error(graph: RoadGraph, check_bridges := Callable(), require_ramp := false) -> String:
	if graph == null or (graph.relaxed_build and not check_bridges.is_valid() and not require_ramp):
		return ""
	var check := pending_geometry(graph)
	if check == null:
		return ""
	var error := check._connection_error()
	if not error.is_empty():
		return error
	if require_ramp:
		for node in check.job.info.values():
			if node.ramp and (not node.geometry_valid or node.ramp_plan == null or not node.ramp_plan.valid):
				return "匝道接入无法闭合，请移动接入口或调整变速车道长度"
	if check_bridges.is_valid():
		error = check_bridges.call(check.job, check.node_paint)
		if not error.is_empty() or graph.relaxed_build:
			return error
	check._freeze_snapshot()
	return check._check_pending_surfaces()


# @AI:BLOCK tags=pending.check,confirm.surface,worker
# @AI:FN <=pending_connection_error ; node then edge surface checks, deterministic first error
# @AI:WHY workers: confirm must not serialize the same node/edge surface builds the rebuild repeats
func _check_pending_surfaces() -> String:
	marks = MeshMarks.new()
	marks.ctx = ctx
	edge_paint = MeshEdgePaint.new()
	edge_paint.ctx = ctx
	marks.edge_paint = edge_paint
	node_paint.marks = marks
	var checks: Array[PendingSurfaceCheck] = []
	for nid in job.info:
		var node: NodeInfo = job.info[nid]
		if not node.is_junction():
			continue
		var node_check := PendingSurfaceCheck.new()
		node_check.nid = nid
		checks.append(node_check)
	for eid in job.edges:
		var edge_check := PendingSurfaceCheck.new()
		edge_check.eid = eid
		checks.append(edge_check)
	if checks.is_empty():
		return ""
	if checks.size() > 1:
		var task_ids := PackedInt64Array()
		for check in checks:
			task_ids.append(WorkerThreadPool.add_task(_run_pending_surface_check.bind(check), false, "road_mesh_pending_check"))
		for i in checks.size():
			if task_ids[i] >= 0:
				WorkerThreadPool.wait_for_task_completion(task_ids[i])
			else:
				_run_pending_surface_check(checks[i])
	else:
		_run_pending_surface_check(checks[0])
	for check in checks:
		if not check.error.is_empty():
			return check.error
	return ""


func _run_pending_surface_check(check: PendingSurfaceCheck) -> void:
	if check.nid >= 0:
		var node: NodeInfo = job.info.get(check.nid)
		if node == null:
			return
		var paint := MeshPaintJob.new()
		paint.setup(ctx, job.info, PaintSink.new())
		node_paint.build_node(paint, check.nid)
		check.error = MeshDispatch.structural_surface_error("节点 #%d 的连接" % check.nid, paint.take_parts(), ctx.snap.relaxed_build, node_paint.is_sidewalk_node(node))
		return
	var eid := check.eid
	var curve := node_paint.sample_edge(eid, job.info, false)
	if curve == null or not MeshDispatch.edge_feeds_connection(ctx, curve):
		return
	var asphalt := SurfaceBuilder.new()
	var sidewalk := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	edge_paint.build_edge_surface(eid, curve, asphalt, sidewalk)
	check.error = MeshDispatch.structural_surface_error("路段 #%d" % eid, {
		MeshContext.LAYER_ASPHALT: asphalt, MeshContext.LAYER_SIDEWALK: sidewalk,
	}, ctx.snap.relaxed_build, ctx.snap_edge(eid).is_sidewalk())


func _connection_error() -> String:
	if ctx.graph.relaxed_build:
		return ""
	for nid in node_paint.last_scope_nodes:
		var node: NodeInfo = job.info.get(nid)
		if node != null and not node.geometry_valid:
			return "节点 #%d 的连接无法闭合（%s）" % [nid, node.degradation_reason]
	return ""


func _begin_publication() -> void:
	_previous_info = {}
	_previous_tangents = {}
	_previous_seams = {}
	ctx.deleted_edges.clear()
	job.dropped_parts = _publish_deletions()
	if job.all:
		ctx.parts.edge_parts.clear()
		ctx.parts.node_parts.clear()
		ctx.parts.crosswalk_parts.clear()
		ctx.edge_curves.clear()
		ctx.paint_anchors.clear()
		ctx.transition_paints.clear()
		ctx.crosswalk_paints.clear()
		ctx.info_cache.guide_points.clear()
		node_paint.node_prop_band_map.clear()
		clear_sector_index()
		publisher.mark_dirty_mask(LAYER_MASK_ALL)
	_prepare_scope()


# @AI:FN <=_step_rebuild ; consume the mid-job deletions, then queue the pass that arrived mid-job
# @AI:INVARIANT deleted nodes and edges leave no cached geometry or pick record behind
func _finish_rebuild() -> void:
	# @AI:WHY grid ops run once per job: subdivision must not thrash between frames
	if not ctx.sector_index.grid.plan(SectorGrid.MAX_OPS_PER_JOB).is_empty():
		planner.force_refresh()
	# @AI:WHY release before the info: the snapshot borrows job.info, the next job freezes a new one
	ctx.snap = null
	job.tasks.clear()
	job.mesh_dispatched = false
	# @AI:WHY here: the prop builder reads the bands right after mesh_rebuilt, main thread only
	# @AI:WHY scoped only: a decal-only job moved no geometry, the previous bands stay valid
	var scoped := job.all or not job.edges.is_empty() or not job.nodes.is_empty() or not job.face_nodes.is_empty()
	# @AI:WHY no fallback collect: job.info already holds the scoped collect result of this job
	if scoped and not job.info.is_empty():
		node_paint.build_node_prop_band_cache(job.info, job.all)
	# @AI:WHY before the flush: 端点行必须在 mesh_rebuilt 之前就位, 否则小球要等下一次作业
	dispatch.refresh_merged_guide_rows()
	job.info = {}
	# @AI:WHY only the rebuilt edges entered the index: no need to rasterise the whole network
	if job.all:
		ctx.spatial_dirty = true
		ctx.spatial_stale.clear()
	elif not job.edges.is_empty():
		ctx.mark_spatial_stale(job.edges)
	job.phase = MeshJob.RebuildPhase.IDLE
	if job.all:
		ctx.parts.ready = true
		planner.force_refresh()
	if not job.restart_pending:
		publisher.reset_dirty()
	planner.dirty_all_cells = false
	publisher.reset_cursors()
	job.last_done_ms = Time.get_ticks_msec()
	var elapsed := job.last_done_ms - job.start_ms
	var upload_ms := roundi(publisher.upload_usec / 1000.0)
	var summary := "rebuilt edges=%d nodes=%d all=%s drops=%d cost_ms=%d upload_ms=%d sectors=%d" % [job.edges.size(), job.nodes.size(), str(job.all), job.dropped_parts, elapsed, upload_ms, planner.visible_count()]
	if elapsed >= REBUILD_SLOW_MS:
		Log.warn(summary, "road_mesh_builder", "_finish_rebuild")
	else:
		Log.debug(summary, "road_mesh_builder", "_finish_rebuild")
	flush_selection()
	marks.rebuild_highlight()
	# @AI:WHY after the flush: listeners read the settled curve cache, never a half merged job
	rebuild_finished.emit()
	# @AI:WHY restart also while dragging: the mesh must keep following the cursor
	if job.restart_pending:
		job.restart_pending = false
		_schedule_rebuild(false)


# @AI:FN <=_step_rebuild COLLECT ; bare NodeInfo entries for fresh junction members missing from the cache
# @AI:WHY read only paint part: _info_scope_reps maps a panel member to its rep, a fresh member gets no entry
# @AI:INVARIANT only missing members are seeded; cached entries keep their hull, trims and bands
func _seed_member_info() -> void:
	if job.all or ctx.graph == null:
		return
	var info: Dictionary[int, NodeInfo] = ctx.info_cache.info
	var seeds := PackedInt32Array()
	seeds.append_array(job.nodes)
	seeds.append_array(job.face_nodes)
	for eid in job.edges:
		var edge: RoadEdge = ctx.graph.edges.get(eid)
		if edge != null:
			seeds.append(edge.a)
			seeds.append(edge.b)
	for nid in seeds:
		if not ctx.graph.nodes.has(nid):
			continue
		var jid := ctx.graph.junction_of(nid)
		if jid < 0:
			continue
		var group := ctx.graph.junction_group(jid)
		if group == null:
			continue
		# @AI:WHY whole group: _info_group_node reads every member entry, even an armless one
		for member in group.members:
			if info.has(member) or not ctx.graph.nodes.has(member):
				continue
			info[member] = NodeInfo.new(ctx.graph.nodes[member], ctx.graph.get_node_height(member))


# @AI:BLOCK tags=part.cache,parallel,dispatch,harvest
# @AI:FN <=COLLECT ; stale cache of every scope owner dropped before dispatch, main thread only
# @AI:WHY here: unindexing rewrites the sector index and the chunk dirty set
# @AI:WHY layer mask: only the layers this scope rebuilds may upload, a paint job keeps the base meshes
func _prepare_scope() -> void:
	publisher.mark_dirty_mask(_scope_layers())
	for eid in job.edges:
		ctx.parts.edge_parts.erase(eid)
		publisher.unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
		if not ctx.graph.edges.has(eid):
			ctx.edge_curves.erase(eid)
	for nid in job.nodes:
		_drop_node_scope(nid)
	# @AI:WHY face nodes: the seam paint reads marking overrides, the hull is rebuilt from unchanged arms
	for nid in job.face_nodes:
		_drop_node_scope(nid)


# @AI:FN <=_prepare_scope ; layer bit mask this job rebuilds
# @AI:WHY geometry replaces every layer of its owner, a paint-only pass owns the marking rows only
func _scope_layers() -> int:
	if job.all or not job.edges.is_empty() or not job.nodes.is_empty() or not job.face_nodes.is_empty():
		return LAYER_MASK_ALL
	if not job.paint.is_empty():
		return LAYER_MASK_PAINT
	return 0


# @AI:FN <=COLLECT ; immutable job view: workers read it while the user keeps editing the live ctx.graph
# @AI:WHY copy the scope edges: a lane edit mutates the live RoadEdge a worker would otherwise read
func _freeze_snapshot() -> void:
	var frozen := MeshSnapshot.new()
	frozen.relaxed_build = ctx.graph.relaxed_build
	frozen.info = job.info
	frozen.nodes = ctx.graph.nodes.duplicate()
	frozen.node_heights = ctx.graph.node_heights.duplicate()
	for eid in job.edges:
		_freeze_edge(frozen, eid)
	# @AI:WHY frozen too: the paint task samples the curve on a worker thread
	for eid in job.paint:
		_freeze_edge(frozen, eid)
	if job.decal:
		for eid in _arrow_decal_scope():
			_freeze_edge(frozen, eid)
	for nid in job.nodes:
		_freeze_node(frozen, nid)
		_freeze_arm_edges(frozen, job.info.get(nid))
	# @AI:WHY face nodes need the same frozen view: the seam pairing reads every arm
	for nid in job.face_nodes:
		_freeze_node(frozen, nid)
		_freeze_arm_edges(frozen, job.info.get(nid))
	# Freeze the neighbouring edge a degree-two endpoint uses to match grade and tangents.
	for edge: RoadEdge in frozen.edges.values():
		for nid: int in [edge.a, edge.b]:
			_freeze_node(frozen, nid)
			var incident := frozen.incident_edges(nid)
			if incident.size() == 2:
				for adjacent in incident:
					_freeze_edge(frozen, adjacent)
	ctx.snap = frozen
	_freeze_scope_curves(frozen)


func _freeze_node(frozen: MeshSnapshot, nid: int) -> void:
	if frozen.incident.has(nid) or not ctx.graph.nodes.has(nid):
		return
	frozen.incident[nid] = ctx.graph.incident_edges(nid)
	frozen.freeze_transition(ctx.graph, nid)
	frozen.freeze_design(ctx.graph, nid)
	frozen.freeze_junction(ctx.graph, nid)
	frozen.freeze_crosswalk_switch(ctx.graph, nid)


func _freeze_edge(frozen: MeshSnapshot, eid: int) -> void:
	if frozen.edges.has(eid):
		return
	var edge: RoadEdge = ctx.graph.edges.get(eid)
	if edge != null:
		frozen.edges[eid] = edge.copy()


# @AI:FN <=_freeze_snapshot ; copy each direct arm edge of one scope node once
func _freeze_arm_edges(frozen: MeshSnapshot, node: NodeInfo) -> void:
	if node == null:
		return
	for arm in node.arms:
		_freeze_edge(frozen, arm.edge_id)


# @AI:FN <=_freeze_snapshot ; main thread: sample the arm curves with the same info and frozen graph as edge workers
# @AI:INVARIANT worker crosswalk code reads snap_curve only, never the main thread edge_curves cache
func _freeze_scope_curves(frozen: MeshSnapshot) -> void:
	for nid in job.nodes:
		_freeze_node_curves(frozen, job.info.get(nid))
	for nid in job.face_nodes:
		_freeze_node_curves(frozen, job.info.get(nid))


# @AI:FN <=_freeze_scope_curves ; maybe nothing to place, cache only the curve we can produce
func _freeze_node_curves(frozen: MeshSnapshot, node: NodeInfo) -> void:
	if node == null or not node.is_junction():
		return
	for arm in node.arms:
		if arm.absorbed or frozen.curves.has(arm.edge_id):
			continue
		var curve: CurveSample = node_paint.sample_edge(arm.edge_id, job.info, true)
		if curve != null:
			frozen.curves[arm.edge_id] = curve


# @AI:VAR constant aliases: values are defined in the mesh context only
const UPLOAD_MARKING_LAYERS := MeshContext.UPLOAD_MARKING_LAYERS
const LAYER_MASK_ALL := MeshContext.LAYER_MASK_ALL
const LAYER_MASK_PAINT := MeshContext.LAYER_MASK_PAINT
const PART_EDGE := MeshContext.PART_EDGE
const PART_NODE := MeshContext.PART_NODE
const PART_CROSSWALK := MeshContext.PART_CROSSWALK
