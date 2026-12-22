class_name MeshDispatch
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_dispatch|deps=context/mesh_context.gd,context/mesh_job.gd,context/mesh_paint_job.gd,mesh_task.gd,mesh_snapshot.gd,paint_sink.gd,paint/mesh_edge_paint.gd,paint/mesh_node_paint.gd,paint/mesh_marks.gd,upload/mesh_sector_publisher.gd|callers=job/mesh_pipeline.gd|risk=5
#@ai:tags=worker.thread,parallel,task,merge,paint.sink,guide.row,part.cache,delete.guard,layer.mask
# @AI:INVARIANT geometry of the MESH phase runs on worker threads against a frozen MeshSnapshot
# @AI:INVARIANT a worker writes its own MeshTask, its own MeshPaintJob and its own target builders only
# @AI:INVARIANT every geometry task runs on WorkerThreadPool: the main thread never builds geometry inline
# @AI:INVARIANT worker tasks are observed only after completion; the wait call never blocks on a live task
# @AI:INVARIANT publication uses one snapshot; later topology changes are handled by the next job
# @AI:HAZARD add_task error: task_id < 0 falls back to _run_mesh_task on the main thread, never to a blocking wait

# @AI:VAR injected context, job record, publisher and the three paint parts
var ctx: MeshContext
var job: MeshJob
var publisher: MeshSectorPublisher
var edge_paint: MeshEdgePaint
var node_paint: MeshNodePaint
var marks: MeshMarks
# @AI:FN <=_step_rebuild MESH ; split into worker batches, even a one-edge drag leaves the main thread
# @AI:WHY all worker: a new road or junction job is small, and inline geometry is the exact main-thread stall
func dispatch_mesh() -> void:
	job.tasks.clear()
	job.collect_task_cursor = 0
	job.merge_task_cursor = 0
	job.geometry_error = ""
	for batch in MeshChunkMath.split_ids(job.edges, PARALLEL_BATCH_EDGES):
		var task := MeshTask.new(MeshTask.Kind.EDGE, batch)
		_dispatch_task(task, "road_mesh_edge")
		job.tasks.append(task)
	for batch in MeshChunkMath.split_ids(job.nodes, PARALLEL_BATCH_NODES):
		var task := MeshTask.new(MeshTask.Kind.NODE, batch)
		_dispatch_task(task, "road_mesh_node")
		job.tasks.append(task)
	for batch in MeshChunkMath.split_ids(job.paint, PARALLEL_BATCH_EDGES):
		var paint_task := MeshTask.new(MeshTask.Kind.EDGE, batch)
		paint_task.paint_only = true
		_dispatch_task(paint_task, "road_mesh_paint")
		job.tasks.append(paint_task)
	for batch in MeshChunkMath.split_ids(job.face_nodes, PARALLEL_BATCH_NODES):
		var seam_task := MeshTask.new(MeshTask.Kind.NODE, batch)
		_dispatch_task(seam_task, "road_mesh_face")
		job.tasks.append(seam_task)


# @AI:FN <=dispatch_mesh ; hand one task to the worker pool, mark inline fallback on pool refusal
func _dispatch_task(task: MeshTask, tag: String) -> void:
	var task_id := WorkerThreadPool.add_task(_run_mesh_task.bind(task), false, tag)
	if task_id >= 0:
		task.task_id = task_id
		task.dispatched = true


func collect_mesh(deadline: int) -> bool:
	while job.collect_task_cursor < job.tasks.size():
		if Time.get_ticks_usec() >= deadline:
			return false
		var task: MeshTask = job.tasks[job.collect_task_cursor]
		if task.dispatched:
			if not WorkerThreadPool.is_task_completed(task.task_id):
				return false
			WorkerThreadPool.wait_for_task_completion(task.task_id)
		else:
			_run_mesh_task(task)
		if job.geometry_error.is_empty():
			job.geometry_error = task.geometry_error
		job.collect_task_cursor += 1
	return true


# @AI:FN <=_step_rebuild PUBLISH ; process one bounded task/result/sink operation per budget check
# @AI:INVARIANT stable task/result cursors ensure every result is merged exactly once
func publish_mesh(deadline: int) -> bool:
	while job.merge_task_cursor < job.tasks.size():
		var task := job.tasks[job.merge_task_cursor]
		var result_count := task.edge_results.size() if task.kind == MeshTask.Kind.EDGE else task.node_results.size()
		while task.merge_cursor < result_count:
			if Time.get_ticks_usec() >= deadline:
				return false
			_merge_task_result(task, task.merge_cursor)
			task.merge_cursor += 1
		if Time.get_ticks_usec() >= deadline:
			return false
		_merge_sink(task.sink)
		job.merge_task_cursor += 1
	job.tasks.clear()
	job.merge_task_cursor = 0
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
				# @AI:WHY still report: a too-short edge must drop its stale curve and paint on merge
				task.edge_results.append({"eid": eid, "curve": null, "parts": {}, "paint_only": task.paint_only})
				continue
			edge_paint.build_edge(paint, eid, curve, task.paint_only)
			var edge_row := paint.take_parts()
			if not task.paint_only and task.geometry_error.is_empty() and edge_feeds_connection(ctx, curve):
				task.geometry_error = structural_surface_error("路段 #%d" % eid, edge_row, ctx.snap.relaxed_build, ctx.snap_edge(eid).is_sidewalk())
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
		if not ctx.snap.relaxed_build and task.geometry_error.is_empty():
			task.geometry_error = "节点 #%d 缺少冻结的连接数据" % nid
		return
	node_paint.build_node(paint, nid)
	var crosswalk_row := {}
	# @AI:WHY ramp: synthetic 3-arm node never carries a zebra or crosswalk
	if node.is_junction() and not node.ramp and ctx.snap_crosswalk(nid):
		var zebra := MeshPaintJob.new()
		zebra.setup(ctx, ctx.snap.info, task.sink)
		marks.build_crosswalks(nid, node, zebra)
		crosswalk_row = zebra.take_parts()
	var parts := paint.take_parts()
	if node.is_junction() and task.geometry_error.is_empty():
		task.geometry_error = structural_surface_error("节点 #%d 的连接" % nid, parts, ctx.snap.relaxed_build, node_paint.is_sidewalk_node(node))
	task.node_results.append({"nid": nid, "parts": parts, "crosswalks": crosswalk_row})
	paint.layers.clear()


static func edge_feeds_connection(context: MeshContext, curve: CurveSample) -> bool:
	return context.snap_degree(curve.a) >= 3 or context.snap_degree(curve.b) >= 3


static func structural_surface_error(owner: String, parts: Dictionary, relaxed := false, sidewalk_only := false) -> String:
	if relaxed:
		return ""
	var road_layer := MeshContext.LAYER_SIDEWALK if sidewalk_only else MeshContext.LAYER_ASPHALT
	var road_surface: SurfaceBuilder = parts.get(road_layer)
	if road_surface == null or road_surface.is_empty():
		return "%s没有路面" % owner
	for layer: String in MeshContext.UPLOAD_BASE_LAYERS:
		var surface: SurfaceBuilder = parts.get(layer)
		if surface == null:
			continue
		var report := surface.quality_report()
		if not report.is_clean():
			return "%s的 %s 网格未通过校验（%s）" % [owner, layer, report.summary()]
	return ""


# @AI:FN <=publish_mesh ; main thread only: merge one edge or node result at a time
func _merge_task_result(task: MeshTask, index: int) -> void:
	if task.kind == MeshTask.Kind.EDGE:
		_merge_edge_result(task.edge_results[index])
		return
	_merge_node_result(task.node_results[index])


# @AI:FN <=_merge_task_result ; curve cache, part cache and the layer mask of one edge result
# @AI:WHY full mask: a geometry task rebuilds every layer of that edge, medians included
func _merge_edge_result(result: Dictionary) -> void:
	var eid := int(result["eid"])
	var curve: CurveSample = result["curve"]
	if curve == null:
		ctx.edge_curves.erase(eid)
		# @AI:WHY empty paint: a vanished marking row must clear the old coverage of its cells
		if result.get("paint_only", false):
			_merge_paint_parts(eid, {})
		return
	if result.get("paint_only", false):
		_merge_paint_parts(eid, result["parts"])
		if not ctx.edge_curves.has(eid):
			ctx.edge_curves[eid] = curve
		return
	ctx.edge_curves[eid] = curve
	var edge_row: Dictionary = result["parts"]
	ctx.parts.edge_parts[eid] = edge_row
	publisher.index_part(PART_EDGE, eid, edge_row, LAYER_MASK_ALL)


# @AI:FN <=_merge_task_result ; hull, zebra and their index records of one node result
func _merge_node_result(result: Dictionary) -> void:
	var nid := int(result["nid"])
	var node_row: Dictionary = result["parts"]
	ctx.parts.node_parts[nid] = node_row
	publisher.index_part(PART_NODE, nid, node_row, LAYER_MASK_ALL)
	var crosswalks: Dictionary = result["crosswalks"]
	if crosswalks.is_empty():
		return
	ctx.parts.crosswalk_parts[nid] = crosswalks
	publisher.index_part(PART_CROSSWALK, nid, crosswalks, LAYER_MASK_ALL)


# @AI:FN <=_merge_task paint-only result ; swap the marking layers, keep asphalt, sidewalk, median
# @AI:INVARIANT the parts dictionary is shared with the cell index: mutate in place, then reindex
# @AI:WHY paint mask: the base builders of this row are untouched, so their chunk meshes stay valid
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
	publisher.index_part(PART_EDGE, eid, row, LAYER_MASK_PAINT)


# @AI:FN <=_merge_task ; worker paint caches folded back, one node owns one anchor entry
# @AI:INVARIANT rows of a node deleted while the task ran are dropped: a pick cache never outlives its node
func _merge_sink(sink: PaintSink) -> void:
	for nid in sink.anchors:
		var key := int(nid)
		if not ctx.graph.nodes.has(key):
			continue
		ctx.paint_anchors[key] = sink.anchors[nid]
	_merge_sink_rows(sink.transition_paints, ctx.transition_paints)
	_merge_sink_rows(sink.crosswalk_paints, ctx.crosswalk_paints)
	if not sink.guide_points.is_empty():
		for node_id in sink.guide_points:
			var key := int(node_id)
			if not ctx.graph.nodes.has(key):
				continue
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


# @AI:FN <=_merge_sink ; append the rows whose owner node still exists
func _merge_sink_rows(source: Array[Dictionary], target: Array[Dictionary]) -> void:
	for row in source:
		if ctx.graph.nodes.has(int(row.get("node", -1))):
			target.append(row)


# @AI:BLOCK tags=junction.design,guide.line,node.merge
# @AI:FN <=_finish_rebuild ; merged group keys touched by this job get a live fallback row set
# @AI:WHY scoped: 全局遍历并入组会在主线程重算所有节点, 新建交口只需要本次作用域内的组
# @AI:INVARIANT key = group.rep ; 面板手臂先入, 成员手臂后入, 由 _merge_sink 按 edge+lane 去重
# @AI:INVARIANT reads ctx.info_cache.info only: never calls collect_node_info on the main thread
func refresh_merged_guide_rows() -> void:
	if ctx.graph == null:
		return
	var info: Dictionary[int, NodeInfo] = ctx.info_cache.info
	if info.is_empty():
		return
	for jid in _touched_merged_groups():
		var group: JunctionGroup = ctx.graph.junctions.get(jid)
		if group == null or not group.merged:
			continue
		var key := group.rep
		if not ctx.graph.nodes.has(key):
			continue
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


# @AI:FN <=refresh_merged_guide_rows ; merged junction ids touched by this job scope
# @AI:INVARIANT all job covers every merged group; a scoped job resolves member edits via junction_of
func _touched_merged_groups() -> PackedInt32Array:
	var jids := PackedInt32Array()
	if job.all:
		for jid in ctx.graph.junctions:
			var all_group: JunctionGroup = ctx.graph.junctions[jid]
			if all_group != null and all_group.merged:
				jids.append(int(jid))
		return jids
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
		if jid < 0 or jids.has(jid):
			continue
		var group: JunctionGroup = ctx.graph.junctions.get(jid)
		if group != null and group.merged:
			jids.append(jid)
	return jids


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
const PARALLEL_BATCH_EDGES := MeshJob.PARALLEL_BATCH_EDGES
const PARALLEL_BATCH_NODES := MeshJob.PARALLEL_BATCH_NODES


# @AI:VAR constant aliases: values are defined in the mesh context only
const EDGE_PAINT_LAYERS := MeshContext.EDGE_PAINT_LAYERS
const LAYER_MASK_ALL := MeshContext.LAYER_MASK_ALL
const LAYER_MASK_PAINT := MeshContext.LAYER_MASK_PAINT
const PART_EDGE := MeshContext.PART_EDGE
const PART_NODE := MeshContext.PART_NODE
const PART_CROSSWALK := MeshContext.PART_CROSSWALK
