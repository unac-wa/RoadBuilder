class_name MeshDispatch
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_dispatch|deps=context/mesh_context.gd,context/mesh_job.gd,context/mesh_paint_job.gd,mesh_task.gd,mesh_snapshot.gd,paint_sink.gd,paint/mesh_edge_paint.gd,paint/mesh_node_paint.gd,paint/mesh_marks.gd,upload/mesh_sector_publisher.gd|callers=job/mesh_pipeline.gd|risk=5
#@ai:tags=worker.thread,parallel,task,merge,paint.sink,guide.row,part.cache
# @AI:INVARIANT geometry of the MESH phase runs on worker threads against a frozen MeshSnapshot
# @AI:INVARIANT a worker writes its own MeshTask, its own MeshPaintJob and its own target builders only
# @AI:INVARIANT the main thread merges finished tasks only, never waits inside the budget slice

# @AI:VAR injected context, job record, publisher and the three paint parts
var ctx: MeshContext
var job: MeshJob
var publisher: MeshSectorPublisher
var edge_paint: MeshEdgePaint
var node_paint: MeshNodePaint
var marks: MeshMarks
# @AI:FN <=_step_rebuild MESH ; split the scope into batches, tiny jobs stay inline
# @AI:WHY inline below the threshold: a one-edge drag loses more to thread handoff than it gains
func dispatch_mesh() -> void:
	job.tasks.clear()
	var parallel := job.edges.size() + job.nodes.size() > PARALLEL_MIN_ITEMS
	for batch in MeshChunkMath.split_ids(job.edges, PARALLEL_BATCH_EDGES):
		var task := MeshTask.new(MeshTask.Kind.EDGE, batch)
		if parallel:
			task.task_id = WorkerThreadPool.add_task(_run_mesh_task.bind(task), false, "road_mesh_edge")
		else:
			_run_mesh_task(task)
		job.tasks.append(task)
	for batch in MeshChunkMath.split_ids(job.nodes, PARALLEL_BATCH_NODES):
		var task := MeshTask.new(MeshTask.Kind.NODE, batch)
		if parallel:
			task.task_id = WorkerThreadPool.add_task(_run_mesh_task.bind(task), false, "road_mesh_node")
		else:
			_run_mesh_task(task)
		job.tasks.append(task)
	for eid in job.paint:
		# @AI:WHY inline: one marking row edit touches a single edge, a thread handoff would cost more
		var paint_task := MeshTask.new(MeshTask.Kind.EDGE, PackedInt32Array([eid]))
		paint_task.paint_only = true
		_run_mesh_task(paint_task)
		job.tasks.append(paint_task)
	for nid in job.face_nodes:
		# @AI:WHY full node task: the seam paint and its anchor cache come out of the same pass
		var seam_task := MeshTask.new(MeshTask.Kind.NODE, PackedInt32Array([nid]))
		_run_mesh_task(seam_task)
		job.tasks.append(seam_task)


# @AI:FN <=_step_rebuild MESH ; merge finished tasks only, never wait inside the budget slice
# @AI:INVARIANT a task merges once: the list is rebuilt by the next dispatch
func harvest_mesh() -> bool:
	for task in job.tasks:
		if task.task_id >= 0 and not WorkerThreadPool.is_task_completed(task.task_id):
			return false
	for task in job.tasks:
		if task.task_id >= 0:
			WorkerThreadPool.wait_for_task_completion(task.task_id)
		_merge_task(task)
	job.tasks.clear()
	return true


# @AI:FN <=WorkerThreadPool.add_task, dispatch_mesh inline ; the only worker entry point
# @AI:INVARIANT no facade field, no Node, no material and no mesh is touched inside
# @AI:INVARIANT one MeshPaintJob per task: its builders and its sink stay task local
func _run_mesh_task(task: MeshTask) -> void:
	if ctx.snap == null:
		return
	var paint := MeshPaintJob.new()
	paint.setup(ctx, ctx.snap.info, task.sink)
	if task.kind == MeshTask.Kind.EDGE:
		for eid in task.batch:
			# @AI:WHY no cache: info_cache.edge_geo is main-thread only, a worker would race on it
			var curve: CurveSample = node_paint.sample_edge(eid, ctx.snap.info, false)
			if curve == null:
				# @AI:WHY still report: a too-short edge must drop its stale curve on merge
				task.edge_results.append({"eid": eid, "curve": null, "parts": {}})
				continue
			edge_paint.build_edge(paint, eid, curve, task.paint_only)
			var edge_row := paint.take_parts()
			paint.layers.clear()
			task.edge_results.append({"eid": eid, "curve": curve, "parts": edge_row, "paint_only": task.paint_only})
		return
	for nid in task.batch:
		_build_node(nid, task, paint)


# @AI:FN <=_run_mesh_task ; one node: hull and seam paint, plus the zebra when the node is a junction
# @AI:WHY a second paint job: the zebra owns its own builders while the pick sink is shared
func _build_node(nid: int, task: MeshTask, paint: MeshPaintJob) -> void:
	var node: NodeInfo = ctx.snap.info.get(nid)
	if node == null:
		return
	node_paint.build_node(paint, nid)
	var crosswalk_row := {}
	if node.is_junction() and ctx.show_crosswalks:
		var zebra := MeshPaintJob.new()
		zebra.setup(ctx, ctx.snap.info, task.sink)
		marks.build_crosswalks(nid, node, zebra)
		crosswalk_row = zebra.take_parts()
	task.node_results.append({"nid": nid, "parts": paint.take_parts(), "crosswalks": crosswalk_row})
	paint.layers.clear()


# @AI:FN <=_harvest_mesh ; main thread only: curves, parts, sector index and pick caches land here
func _merge_task(task: MeshTask) -> void:
	for result in task.edge_results:
		var eid := int(result["eid"])
		var curve: CurveSample = result["curve"]
		if curve == null:
			ctx.edge_curves.erase(eid)
			continue
		if result.get("paint_only", false):
			_merge_paint_parts(eid, result["parts"])
			if not ctx.edge_curves.has(eid):
				ctx.edge_curves[eid] = curve
			continue
		ctx.edge_curves[eid] = curve
		var edge_row: Dictionary = result["parts"]
		ctx.parts.edge_parts[eid] = edge_row
		publisher.index_part(PART_EDGE, eid, edge_row)
	for result in task.node_results:
		var nid := int(result["nid"])
		var node_row: Dictionary = result["parts"]
		ctx.parts.node_parts[nid] = node_row
		publisher.index_part(PART_NODE, nid, node_row)
		var crosswalks: Dictionary = result["crosswalks"]
		if crosswalks.is_empty():
			continue
		ctx.parts.crosswalk_parts[nid] = crosswalks
		publisher.index_part(PART_CROSSWALK, nid, crosswalks)
	_merge_sink(task.sink)


# @AI:FN <=_merge_task paint-only result ; swap the marking layers, keep asphalt, sidewalk, median
# @AI:INVARIANT the parts dictionary is shared with the cell index: mutate in place, then reindex
func _merge_paint_parts(eid: int, paint: Dictionary) -> void:
	var row: Dictionary = ctx.parts.edge_parts.get(eid, {})
	for layer in EDGE_PAINT_LAYERS:
		row.erase(layer)
	for layer in paint:
		row[layer] = paint[layer]
	if row.is_empty():
		ctx.parts.edge_parts.erase(eid)
		publisher.unindex_part(MeshChunkMath.part_handle(PART_EDGE, eid))
		return
	ctx.parts.edge_parts[eid] = row
	publisher.index_part(PART_EDGE, eid, row)


# @AI:FN <=_merge_task ; worker paint caches folded back, one node owns one anchor entry
func _merge_sink(sink: PaintSink) -> void:
	for nid in sink.anchors:
		ctx.paint_anchors[int(nid)] = sink.anchors[nid]
	if not sink.transition_paints.is_empty():
		ctx.transition_paints.append_array(sink.transition_paints)
	if not sink.crosswalk_paints.is_empty():
		ctx.crosswalk_paints.append_array(sink.crosswalk_paints)
	if not sink.guide_points.is_empty():
		for node_id in sink.guide_points:
			var key := int(node_id)
			# @AI:WHY merge by edge+lane: a hull-less merged group fills one rep key from several tasks
			var rows: Array = ctx.info_cache.guide_points.get(key, []).duplicate()
			for row in sink.guide_points[node_id]:
				var replaced := false
				for index in rows.size():
					if int(rows[index].get("edge", -1)) == int(row.get("edge", -1)) and int(rows[index].get("lane", -1)) == int(row.get("lane", -1)):
						rows[index] = row
						replaced = true
						break
				if not replaced:
					rows.append(row)
			ctx.info_cache.guide_points[key] = rows



# @AI:BLOCK tags=junction.design,guide.line,node.merge
# @AI:FN <=_finish_rebuild ; merged group keys get a live fallback row set, every member arm owns a ball
# @AI:WHY 主线程重算: 成员任务可能不在本次作业作用域内, 只靠 worker sink 会让并入路段端点整批缺失
# @AI:INVARIANT key = group.rep ; 面板手臂先入, 成员手臂后入, 由 _merge_sink 按 edge+lane 去重
func refresh_merged_guide_rows() -> void:
	if ctx.graph == null:
		return
	var info := node_paint.collect_node_info()
	for jid in ctx.graph.junctions:
		var group: JunctionGroup = ctx.graph.junctions[jid]
		if group == null or not group.merged:
			continue
		var key := group.rep
		var sink := PaintSink.new()
		# @AI:WHY panel first: 面板组的成员条目没有手臂, 手臂只挂在合成 NodeInfo 上
		if node_paint.renders_panel(key):
			var panel_node: NodeInfo = info.get(key)
			if panel_node != null:
				node_paint.collect_guide_points(key, panel_node, sink)
		for member in group.members:
			var node: NodeInfo = info.get(member)
			if node == null or node.arms.is_empty():
				continue
			node_paint.collect_guide_points(key, node, sink)
		# @AI:WHY erase first: 旧行可能属于已解散的并入成员, 整键重建比增量合并更稳
		ctx.info_cache.guide_points.erase(key)
		_merge_sink(sink)


# @AI:FN <=_prepare_scope ; forget one node's seam paint and vertex anchors
func drop_node_paint(nid: int) -> void:
	ctx.paint_anchors.erase(nid)
	if ctx.transition_paints.is_empty():
		return
	var kept: Array[Dictionary] = []
	for paint in ctx.transition_paints:
		if int(paint["node"]) != nid:
			kept.append(paint)
	ctx.transition_paints = kept


# @AI:FN <=_prepare_scope ; forget one node's zebra pick records
func drop_crosswalk_paint(nid: int) -> void:
	if ctx.crosswalk_paints.is_empty():
		return
	var kept: Array[Dictionary] = []
	for paint in ctx.crosswalk_paints:
		if int(paint["node"]) != nid:
			kept.append(paint)
	ctx.crosswalk_paints = kept


# @AI:VAR job budget aliases: values are defined in context/mesh_job.gd only
const PARALLEL_MIN_ITEMS := MeshJob.PARALLEL_MIN_ITEMS
const PARALLEL_BATCH_EDGES := MeshJob.PARALLEL_BATCH_EDGES
const PARALLEL_BATCH_NODES := MeshJob.PARALLEL_BATCH_NODES


# @AI:VAR constant aliases: values are defined in the mesh context only
const EDGE_PAINT_LAYERS := MeshContext.EDGE_PAINT_LAYERS
const PART_EDGE := MeshContext.PART_EDGE
const PART_NODE := MeshContext.PART_NODE
const PART_CROSSWALK := MeshContext.PART_CROSSWALK
