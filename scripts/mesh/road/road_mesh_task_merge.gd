class_name RoadMeshTaskMerge
extends RoadMeshNodeInfo

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_task_merge|extends=road_mesh_node_info.gd|deps=road_mesh_node_info.gd,mesh_task.gd,mesh_snapshot.gd,paint_sink.gd,node_info.gd,arm_face.gd,upload/mesh_sector_publisher.gd|next=road_mesh_rebuild_pipeline.gd|risk=5
#@ai:tags=worker.thread,parallel,task,merge,paint.sink,guide.row,part.cache
# @AI:INVARIANT geometry of the MESH phase runs on worker threads against a frozen MeshSnapshot
# @AI:INVARIANT a worker writes its own MeshTask only: no builder field, no Node, no material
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
	# @AI:WHY no cache: info_cache.edge_geo is main-thread only, a worker would race on it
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
	var layer_parts := {}
	_store_part(layer_parts, LAYER_ASPHALT, asphalt)
	_store_part(layer_parts, LAYER_SIDEWALK, sidewalk)
	_store_part(layer_parts, LAYER_WHITE, white)
	_store_part(layer_parts, LAYER_YELLOW, yellow)
	_store_part(layer_parts, LAYER_ORANGE, orange)
	_store_part(layer_parts, LAYER_BUS, bus)
	_store_part(layer_parts, LAYER_BIKE, bike)
	_store_part(layer_parts, LAYER_MEDIAN_GREEN, median_green)
	_store_part(layer_parts, LAYER_MEDIAN_RAIL, median_rail)
	task.edge_results.append({"eid": eid, "curve": curve, "parts": layer_parts})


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
	var layer_parts := {}
	_store_part(layer_parts, LAYER_ASPHALT, asphalt)
	_store_part(layer_parts, LAYER_SIDEWALK, sidewalk)
	_store_part(layer_parts, LAYER_WHITE, white)
	_store_part(layer_parts, LAYER_YELLOW, yellow)
	_store_part(layer_parts, LAYER_ORANGE, orange)
	_store_part(layer_parts, LAYER_MEDIAN_GREEN, median_green)
	_store_part(layer_parts, LAYER_MEDIAN_RAIL, median_rail)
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
	task.node_results.append({"nid": nid, "parts": layer_parts, "crosswalks": crosswalks})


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
		var edge_row: Dictionary = result["parts"]
		parts.edge_parts[eid] = edge_row
		publisher.index_part(PART_EDGE, eid, edge_row)
	for result in task.node_results:
		var nid := int(result["nid"])
		var node_row: Dictionary = result["parts"]
		parts.node_parts[nid] = node_row
		publisher.index_part(PART_NODE, nid, node_row)
		var crosswalks: Dictionary = result["crosswalks"]
		if crosswalks.is_empty():
			continue
		parts.crosswalk_parts[nid] = crosswalks
		publisher.index_part(PART_CROSSWALK, nid, crosswalks)
	_merge_sink(task.sink)


# @AI:FN <=_merge_task paint-only result ; swap the marking layers, keep asphalt, sidewalk, median
# @AI:INVARIANT the parts dictionary is shared with the cell index: mutate in place, then reindex
func _merge_paint_parts(eid: int, paint: Dictionary) -> void:
	var row: Dictionary = parts.edge_parts.get(eid, {})
	for layer in EDGE_PAINT_LAYERS:
		row.erase(layer)
	for layer in paint:
		row[layer] = paint[layer]
	if row.is_empty():
		parts.edge_parts.erase(eid)
		publisher.unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
		return
	parts.edge_parts[eid] = row
	publisher.index_part(PART_EDGE, eid, row)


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
			var rows: Array = info_cache.guide_points.get(key, []).duplicate()
			for row in sink.guide_points[node_id]:
				var replaced := false
				for index in rows.size():
					if int(rows[index].get("edge", -1)) == int(row.get("edge", -1)) and int(rows[index].get("lane", -1)) == int(row.get("lane", -1)):
						rows[index] = row
						replaced = true
						break
				if not replaced:
					rows.append(row)
			info_cache.guide_points[key] = rows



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
		info_cache.guide_points.erase(key)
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
func _store_part(layer_parts: Dictionary, layer: String, builder: SurfaceBuilder) -> void:
	if builder != null and not builder.is_empty():
		layer_parts[layer] = builder
