extends Node3D

const Plan := preload("res://scripts/mesh/road/bridge/bridge_plan.gd")
const DeckPanel := preload("res://scripts/mesh/road/bridge/bridge_panel.gd")

var plans: Dictionary[int, Plan] = {}
var _bodies: Dictionary[int, Node3D] = {}
var _panels: Dictionary[int, Node3D] = {}
var _bounds: Dictionary[int, Rect2] = {}
var _ctx: MeshContext
var _concrete := StandardMaterial3D.new()


func setup(context: MeshContext) -> void:
	name = "Bridges"
	_ctx = context
	_concrete.albedo_color = Color("a3a098")
	_concrete.roughness = 0.92


func _curve(eid: int) -> CurveSample:
	return _ctx.edge_curves.get(eid)


# 旧范围处理移走、删除的道路，新范围处理进入桥下的道路。
func affected(changed: PackedInt32Array, source: Callable, graph: RoadGraph) -> PackedInt32Array:
	var result := changed.duplicate()
	if plans.is_empty():
		return result
	for eid in changed:
		var before: Rect2 = _bounds.get(eid, Rect2())
		var after := Plan.edge_bounds(graph, eid, source)
		for bridge in plans:
			var area := plans[bridge].bounds.grow(Plan.FOOTING_RADIUS + 2.0)
			if (area.intersects(before) or area.intersects(after)) and not result.has(bridge):
				result.append(bridge)
	return result


func publish(job: MeshJob) -> void:
	var graph := _ctx.graph
	var changed := job.edges.duplicate()
	var nodes := job.nodes.duplicate()
	if job.all:
		for child in get_children():
			child.free()
		_bodies.clear()
		_panels.clear()
		plans.clear()
		_bounds.clear()
		changed = PackedInt32Array(graph.edges.keys())
		nodes = PackedInt32Array(_ctx.parts.node_parts.keys())
	else:
		changed.append_array(job.deleted_edges)
		nodes.append_array(job.deleted_nodes)
		nodes.append_array(job.face_nodes)
		changed = affected(changed, _curve, graph)
	for eid in changed:
		_replace(_bodies, eid, null)
		plans.erase(eid)
		_bounds.erase(eid)
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			continue
		_bounds[eid] = Plan.edge_bounds(graph, eid, _curve)
		var plan: Plan = Plan.build(graph, eid, edge.bridge_piers, _curve, _ctx.info_cache.info, _ctx.query_edges_near_segment)
		if plan.has_bridge():
			plans[eid] = plan
			_replace(_bodies, eid, plan.build_node(_concrete))
		if not job.all:
			for end in [edge.a, edge.b]:
				var rep := graph.junction_rep(end)
				if not nodes.has(rep):
					nodes.append(rep)
	for nid in nodes:
		var parts: Dictionary = _ctx.parts.node_parts.get(nid, {})
		_replace(_panels, nid, DeckPanel.build(parts, _concrete))


func _replace(table: Dictionary[int, Node3D], key: int, child: Node3D) -> void:
	if table.has(key):
		table[key].free()
		table.erase(key)
	if child != null:
		table[key] = child
		add_child(child)


# 验证使用本次提交计算的端面，避免从异步作业读到上一次的纵断面。
func validate_pending(job: MeshJob, sampler: MeshNodePaint) -> String:
	for plan in _pending_plans(job, sampler):
		if not plan.unsupported_spans.is_empty():
			return support_error(plan)
	return ""


func preview_edit() -> Array[Plan]:
	if _ctx.graph.node_heights.is_empty():
		return []
	var check := MeshPipeline.pending_geometry(_ctx.graph)
	if check == null:
		return []
	return _pending_plans(check.job, check.node_paint)


func _pending_plans(job: MeshJob, sampler: MeshNodePaint) -> Array[Plan]:
	var result: Array[Plan] = []
	var graph := _ctx.graph
	if graph.node_heights.is_empty():
		return result
	var fresh: Dictionary[int, CurveSample] = {}
	for eid in job.edges:
		if graph.edges.has(eid):
			fresh[eid] = sampler.sample_edge(eid, job.info, false)
	var source := func(eid: int) -> CurveSample: return fresh.get(eid, _curve(eid))
	var info := _ctx.info_cache.info.duplicate()
	info.merge(job.info, true)
	var query := func(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
		var ids := _ctx.query_edges_near_segment(a, b, margin)
		ids.append_array(job.edges)
		return ids
	for eid in affected(job.edges, source, graph):
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			continue
		var plan: Plan = Plan.build(graph, eid, edge.bridge_piers, source, info, query)
		if plan.has_bridge():
			result.append(plan)
	return result


static func support_error(plan: Plan) -> String:
	var span := plan.unsupported_spans[0]
	return "路段 #%d 沿程 %.1f–%.1f m 无法支撑，请移动道路或调整墩位" % [plan.edge_id, span.x, span.y]


func trial_piers(eid: int, stations: PackedFloat32Array) -> Plan:
	return Plan.build(_ctx.graph, eid, stations, _curve, _ctx.info_cache.info, _ctx.query_edges_near_segment)


# 试绘只在临时图中附加折线，已发布的曲线、端面和路段只读共享。
func preview(parts: Array[PackedVector3Array], template: RoadEdge, start: RampPort = null, end: RampPort = null) -> Array[Plan]:
	var result: Array[Plan] = []
	if parts.is_empty():
		return result
	if plans.is_empty() and maxf(parts.front()[0].y, parts.back()[-1].y) < Plan.START_HEIGHT:
		return result
	var graph := _ctx.graph
	var draft := RoadGraph.new()
	draft.edges = graph.edges.duplicate()
	draft.nodes = graph.nodes.duplicate()
	draft.node_heights = graph.node_heights.duplicate()
	draft.junctions = graph.junctions.duplicate()
	draft.node_junction = graph.node_junction.duplicate()
	var curves: Dictionary[int, CurveSample] = {}
	var ids := PackedInt32Array()
	var info := _ctx.info_cache.info
	# 连续点击可能先于上一笔的异步发布。把尚未消费的道路也加入候选。
	var pending := MeshPipeline.pending_geometry(graph)
	var pending_ids := PackedInt32Array()
	if pending != null:
		info = info.duplicate()
		info.merge(pending.job.info, true)
		pending_ids = pending.job.edges
		for pending_id in pending_ids:
			curves[pending_id] = pending.node_paint.sample_edge(pending_id, pending.job.info, false)
	var base := graph.id_counters()
	var nid := base[0]
	for points in parts:
		if points.size() < 2:
			continue
		var edge := template.copy()
		edge.bridge_piers = PackedFloat32Array()
		edge.a = nid
		edge.b = nid + 1
		var curve := CurveSample.new()
		curve.a = nid
		curve.b = nid + 1
		curve.points = points
		if points.size() == 2 and not is_equal_approx(points[0].y, points[1].y):
			var a := Vector3(points[0].x, 0.0, points[0].z)
			var b := Vector3(points[1].x, 0.0, points[1].z)
			var handle := (b - a) / MeshContext.HANDLE_LENGTH_DIVISOR
			curve.points = RoadSampler.sample_cubic(a, a + handle, b - handle, b, MeshContext.CURVE_SAGITTA).points
		curve.half_width = edge.width * 0.5
		curve.offset_a = edge.offset_a
		curve.offset_b = edge.offset_b
		curve.cum.append(0.0)
		for i in range(1, curve.points.size()):
			curve.total += RoadGeometry.flat_distance(curve.points[i - 1], curve.points[i])
			curve.cum.append(curve.total)
		if curve.total < RoadGeometry.EPS:
			continue
		curve.start_dir = RoadGeometry.flat_normalized(points[1] - points[0])
		curve.end_dir = RoadGeometry.flat_normalized(points[-1] - points[-2])
		# 接入口尚未切分，预览先扣除与主路共面的导流区。提交时采用补片实际端面。
		if start != null and ids.is_empty():
			curve.trim_a = _mouth_trim(curve, template, start)
		if end != null and ids.size() == parts.size() - 1:
			curve.trim_b = _mouth_trim(curve, template, end)
		draft.nodes[nid] = Vector3(points[0].x, 0, points[0].z)
		draft.nodes[nid + 1] = Vector3(points[-1].x, 0, points[-1].z)
		draft.node_heights[nid] = points[0].y
		draft.node_heights[nid + 1] = points[-1].y
		var eid := base[1] + ids.size()
		draft.edges[eid] = edge
		curves[eid] = curve
		ids.append(eid)
		nid += 1
	# 两端坡度取决于相邻段，必须等草稿中所有分段就绪再求纵断面。
	var sampler := Plan._sampler(draft)
	for eid in ids:
		var curve := curves[eid]
		if draft.get_node_height(curve.a) == draft.get_node_height(curve.b):
			continue
		var geo := MeshNodeInfoCache.CurveGeo.new()
		geo.planar = curve.points
		geo.cum = curve.cum
		geo.total = curve.total
		sampler.apply_profile(eid, draft.edges[eid], geo)
		curve.points = geo.points
	var source := func(id: int) -> CurveSample: return curves.get(id, _curve(id))
	var query := func(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
		var nearby := _ctx.query_edges_near_segment(a, b, margin)
		nearby.append_array(ids)
		nearby.append_array(pending_ids)
		return nearby
	var scope := affected(ids, source, draft)
	for pending_id in pending_ids:
		if not scope.has(pending_id):
			scope.append(pending_id)
	for eid in scope:
		var pins := draft.edges[eid].bridge_piers
		var plan: Plan = Plan.build(draft, eid, pins, source, info, query)
		if plan.has_bridge():
			result.append(plan)
	draft.free()
	return result


func _mouth_trim(curve: CurveSample, template: RoadEdge, port: RampPort) -> float:
	var main := _ctx.graph.edges[port.main_edge]
	var walk := main.sidewalk_left if port.side > 0 else main.sidewalk_right
	var reach := curve.half_width + maxf(template.sidewalk_left, template.sidewalk_right)
	var clearance := reach + maxf(walk, RampPlan.TARGET_GORE_WIDTH)
	return minf(curve.total * RampPort.SHARED_ARM_RATIO, clearance / maxf(0.001, sin(deg_to_rad(port.angle_deg))))
