class_name RampProbe
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_probe|deps=ramp_port.gd,road_graph.gd,road_edge.gd,road_geometry.gd,curve_sample.gd,junction_config.gd,road_topology_base.gd|callers=input_build.gd|risk=4
#@ai:tags=ramp,probe,mouth,edge.trigger,angle,height.gate,ambiguous,split.guard
# @AI:INVARIANT pure detection: reads frozen curves and edges only, never mutates the graph
# @AI:INVARIANT mouth requires -band_inside_tol <= e_edge <= mouth_tol and |d - offset| > near_center_ratio * hw
# @AI:INVARIANT angle is acos(|t_branch dot t_old|) in [0, 90] degrees
# 车道从负横向到正横向排列，forward=true 从 b 驶向 a。以近侧实际车道判定方向。

const EDGE_EPS := 0.0001
const ORDER_EDGE_TOL := 0.0001
const ORDER_ANGLE_TOL := 0.0001
const ORDER_WIDTH_TOL := 0.0001
# @AI:VAR ambiguity tolerances: near-tied candidates reject with reason ambiguous
const AMBIGUOUS_EDGE_TOL := 0.05
const AMBIGUOUS_ANGLE_TOL := 0.5
const AMBIGUOUS_WIDTH_TOL := 0.01
const REASON_ORDER: Array[StringName] = [
	&"near_center",
	&"angle_too_large",
	&"side_conflict",
	&"inward",
	&"height",
	&"near_junction",
	&"split_guard",
	&"ambiguous",
	&"no_edge",
]


class Result:
	extends RefCounted

	var ok := false
	var port: RampPort = null
	var reason := ""


class Candidate:
	extends RefCounted

	var edge_id := -1
	var port: RampPort = null
	var edge_distance := 0.0
	var angle_deg := 0.0
	var half_width := 0.0
	var has_room := false


static func reason_text(reason: String) -> String:
	match reason:
		"near_center":
			return "匝道落点需要靠近主路车行道外缘"
		"angle_too_large":
			return "匝道接入角度过大，请沿主路方向调整"
		"side_conflict":
			return "匝道与近侧车道方向不符，请反向绘制或更换接入侧"
		"inward":
			return "匝道从主路外侧接入，请调整控制点"
		"height":
			return "匝道落点与主路标高不一致"
		"near_junction":
			return "匝道接入点距现有交口过近"
		"split_guard":
			return "匝道接入点距路段端面过近"
		"ambiguous":
			return "匝道同时贴近多条道路，请调整位置"
	return "未找到可接入的主路车行道外缘"


# @AI:BLOCK tags=ramp,probe,mouth,edge.trigger,angle,height.gate,ambiguous,split.guard
# @AI:FN <=input_build.gd:_resolve_ramp ; endpoint mouth probe against old asphalt bands
# @AI:SCHEMA probe_result: ok:bool ; port:RampPort ; reason:String
# @AI:VAR branch_tangent: into port for merge or BIDIR, out for diverge. A control gives the exact tangent after snap.
# @AI:VAR skip_nodes: old edges touching these nodes are not candidates
static func probe_endpoint(graph: RoadGraph, candidate_source: Callable, curve_source: Callable, endpoint: Vector3, branch_tangent: Vector3, branch_height: float, ramp_kind: int = RampPort.Kind.MERGE, branch_width: float = 0.0, skip_nodes: PackedInt32Array = PackedInt32Array(), report := true, control := Vector3.INF) -> Result:
	var result := Result.new()
	var tangent := RoadGeometry.flat_normalized(branch_tangent)
	if not candidate_source.is_valid() or not curve_source.is_valid() or tangent.length() < RoadGeometry.EPS:
		return _finish_miss(result, &"no_edge", endpoint, ramp_kind, report)
	var margin := maxf(branch_width, 0.0) * 0.5 + JunctionConfig.ramp_band_margin
	var raw_ids: Variant = candidate_source.call(endpoint, endpoint, margin)
	if not (raw_ids is Array or raw_ids is PackedInt32Array):
		return _finish_miss(result, &"no_edge", endpoint, ramp_kind, report)
	var candidates: Array[Candidate] = []
	var reasons: Dictionary[StringName, bool] = {}
	for raw_id in raw_ids:
		var reason := _evaluate_candidate(graph, curve_source, int(raw_id), endpoint, tangent, branch_height, ramp_kind, skip_nodes, candidates, control)
		if not reason.is_empty():
			reasons[reason] = true
	if candidates.is_empty():
		return _finish_miss(result, _pick_reason(reasons), endpoint, ramp_kind, report)
	candidates.sort_custom(_candidate_better)
	var best: Candidate = candidates[0]
	if candidates.size() > 1 and _ambiguous(best, candidates[1]):
		return _finish_miss(result, &"ambiguous", endpoint, ramp_kind, report)
	result.ok = true
	result.port = best.port
	result.reason = "ok"
	if report:
		Log.info("ramp probe ok edge=%d station=%.2f angle=%.1f side=%d ramp_kind=%d e_edge=%.2f" % [
			best.edge_id, best.port.split_station, best.port.angle_deg, best.port.side, best.port.ramp_kind, best.edge_distance,
		], "junction", "probe_endpoint")
	return result


# @AI:FN <=probe_endpoint ; validate one candidate edge and append its port record
# @AI:INVARIANT reason order mirrors doc 3.2: height, mouth, near center, angle, tangent dot, split room, junction body
static func _evaluate_candidate(graph: RoadGraph, curve_source: Callable, edge_id: int, endpoint: Vector3, branch_tangent: Vector3, branch_height: float, ramp_kind: int, skip_nodes: PackedInt32Array, candidates: Array[Candidate], control: Vector3) -> StringName:
	if graph == null or not graph.edges.has(edge_id):
		return &"no_edge"
	var edge: RoadEdge = graph.edges[edge_id]
	if edge.is_sidewalk() or skip_nodes.has(edge.a) or skip_nodes.has(edge.b):
		return &""
	var curve: CurveSample = curve_source.call(edge_id)
	if curve == null or curve.points.size() < 2:
		return &"no_edge"
	var nearest := _nearest_on_curve(curve, endpoint)
	if not bool(nearest["ok"]):
		return &"no_edge"
	var center: Vector3 = nearest["point"]
	var station := float(nearest["station"])
	var tangent_old := RoadGeometry.flat_normalized(nearest["tangent"])
	if tangent_old.length() < RoadGeometry.EPS:
		return &"no_edge"
	var half_width := _half_width(edge, curve)
	if half_width <= RoadGeometry.EPS:
		return &"no_edge"
	var offset_old := curve.offset_at(station) if curve.total > RoadGeometry.EPS else 0.0
	var lat := RoadGeometry.lateral(tangent_old)
	var delta := Vector3(endpoint.x - center.x, 0.0, endpoint.z - center.z)
	var d := delta.dot(lat)
	var lateral := d - offset_old
	var near_center := half_width * JunctionConfig.ramp_near_center_ratio
	if absf(lateral) <= near_center:
		return &"near_center"
	var edge_distance := absf(lateral) - half_width
	if edge_distance > JunctionConfig.ramp_mouth_tol:
		return &"no_edge"
	if edge_distance < -half_width * JunctionConfig.ramp_band_inside_tol:
		return &"near_center"
	if absf(center.y - branch_height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
		return &"height"
	var side := 1 if lateral > 0.0 else -1
	var boundary := center + lat * (offset_old + float(side) * half_width)
	if control.is_finite():
		branch_tangent = RoadGeometry.flat_normalized(control - boundary if ramp_kind == RampPort.Kind.DIVERGE else boundary - control)
	var dot := branch_tangent.dot(tangent_old)
	var angle := rad_to_deg(acos(clampf(absf(dot), 0.0, 1.0)))
	if angle > JunctionConfig.ramp_max_angle_deg:
		return &"angle_too_large"
	# 允许端点与主路相切，但朝主路内部延伸的支路仍按普通交口处理。
	var outward := branch_tangent if ramp_kind == RampPort.Kind.DIVERGE else -branch_tangent
	if outward.dot(lat) * side < -RoadGeometry.EPS:
		return &"inward"
	var bidirectional := ramp_kind == RampPort.Kind.BIDIR
	var travel_sign := _near_lane_direction(edge.lane_group, side, bidirectional)
	var alignment := dot * travel_sign
	if travel_sign == 0 or (absf(alignment) if bidirectional else alignment) < JunctionConfig.ramp_tangent_dot_min:
		return &"side_conflict"
	var station_room := _has_split_room(curve, station)
	if not station_room:
		return &"split_guard"
	if _near_junction(graph, center):
		return &"near_junction"
	var port := RampPort.new()
	port.main_edge = edge_id
	port.split_station = station
	port.split_point = Vector3(center.x, center.y, center.z)
	port.side = side
	port.angle_deg = angle
	port.ramp_kind = clampi(ramp_kind, RampPort.Kind.MERGE, RampPort.Kind.BIDIR)
	port.primary_kind = port.ramp_kind
	if bidirectional:
		port.primary_kind = RampPort.Kind.MERGE if alignment > 0.0 else RampPort.Kind.DIVERGE
	port.half_width = half_width
	port.offset = offset_old
	port.port_tangent = tangent_old
	port.branch_edge_end = -1
	port.lane_map = []
	port.port_point = boundary
	var candidate := Candidate.new()
	candidate.edge_id = edge_id
	candidate.port = port
	candidate.edge_distance = edge_distance
	candidate.angle_deg = angle
	candidate.half_width = half_width
	candidate.has_room = station_room
	candidates.append(candidate)
	return &""


# 双向分支还需要能到达反向车道，不能跨过主路隔离带。
static func _near_lane_direction(group: LaneGroup, side: int, bidirectional: bool) -> int:
	var direction := 0
	for i in group.lanes.size():
		var lane := group.lanes[i if side < 0 else group.lanes.size() - i - 1]
		if Lane.is_median(lane.kind):
			break
		if lane.kind != Lane.Kind.MOTOR and lane.kind != Lane.Kind.BUS:
			continue
		var travel := -1 if lane.forward else 1
		if not bidirectional:
			return travel
		if direction == 0:
			direction = travel
		elif direction != travel:
			return direction
	return 0


# @AI:FN <=_evaluate_candidate ; half width from the curve sample, falling back to the edge width
static func _half_width(edge: RoadEdge, curve: CurveSample) -> float:
	if curve.half_width > RoadGeometry.EPS:
		return curve.half_width
	return edge.width * 0.5


# @AI:FN <=_evaluate_candidate ; split reach mirror of RoadTopologyBase._split_params
static func _has_split_room(curve: CurveSample, station: float) -> bool:
	var drawn := maxf(curve.total - curve.trim_a - curve.trim_b, 0.0)
	if drawn <= 0.0001:
		return false
	var guard := minf(RoadTopologyBase.MIN_STUB_SPLIT_OFFSET, drawn * 0.25)
	return station >= curve.trim_a + guard - EDGE_EPS and station <= curve.total - curve.trim_b - guard + EDGE_EPS


# @AI:FN <=_evaluate_candidate ; true when the split station lies inside an existing hull junction body
# @AI:WHY ramp groups excluded: their members are unwelded and own no hull body
static func _near_junction(graph: RoadGraph, point: Vector3) -> bool:
	for raw_jid in graph.spatial_groups(point, point, JunctionConfig.capture_margin):
		var group: JunctionGroup = graph.junction_group(int(raw_jid))
		if group == null or group.ramp:
			continue
		if absf(graph.get_node_height(group.rep) - point.y) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		var reach := JunctionConfig.capture_margin
		for member in group.members:
			for eid in graph.incident_edges(member):
				if graph.edges.has(eid):
					reach = maxf(reach, graph.edges[eid].width * 0.5 + JunctionConfig.capture_margin)
		if RoadGeometry.flat_distance(point, group.center) <= reach:
			return true
	return false


# @AI:FN <=_evaluate_candidate ; nearest point on the sampled old curve in XZ plus arclength and tangent
# @AI:SCHEMA curve_nearest: ok:bool ; point:Vector3 ; station:float ; tangent:Vector3
static func _nearest_on_curve(curve: CurveSample, endpoint: Vector3) -> Dictionary:
	var points := curve.points
	if points.size() < 2:
		return {"ok": false}
	var best_d2 := INF
	var best_i := 0
	var best_frac := 0.0
	var best_station := 0.0
	var acc := 0.0
	for i in range(points.size() - 1):
		var pa := points[i]
		var pb := points[i + 1]
		var seg_len := pa.distance_to(pb)
		var ex := pb.x - pa.x
		var ez := pb.z - pa.z
		var len2 := ex * ex + ez * ez
		var frac := 0.0
		if len2 > EDGE_EPS:
			frac = clampf(((endpoint.x - pa.x) * ex + (endpoint.z - pa.z) * ez) / len2, 0.0, 1.0)
		var fx := pa.x + ex * frac
		var fz := pa.z + ez * frac
		var dx := endpoint.x - fx
		var dz := endpoint.z - fz
		var d2 := dx * dx + dz * dz
		if d2 < best_d2:
			best_d2 = d2
			best_i = i
			best_frac = frac
			best_station = acc + seg_len * frac
		acc += seg_len
	var point := points[best_i].lerp(points[best_i + 1], best_frac)
	var tangent := points[best_i + 1] - points[best_i]
	# 与拓扑切分共用精确贝塞尔参数。纵断面仍由采样的里程表提供。
	if curve.params.size() == points.size() and curve.cum.size() == points.size() and curve.p0 != curve.p3:
		var param := RoadGeometry.refine_planar_param(curve, endpoint, RoadGeometry.param_between(curve, best_i, best_frac))
		best_station = RoadGeometry.station_at_param(curve, param)
		point = RoadGeometry.bezier_point(curve.p0, curve.ctrl_a, curve.ctrl_b, curve.p3, param)
		point.y = RoadGeometry.point_at_station(curve, best_station).y
		tangent = curve.p0.bezier_derivative(curve.ctrl_a, curve.ctrl_b, curve.p3, param)
	return {
		"ok": true,
		"point": point,
		"station": best_station,
		"tangent": tangent,
	}


# @AI:FN <=probe_endpoint ; deterministic ranking comparator
static func _candidate_better(a: Candidate, b: Candidate) -> bool:
	var ea := absf(a.edge_distance)
	var eb := absf(b.edge_distance)
	if absf(ea - eb) > ORDER_EDGE_TOL:
		return ea < eb
	if absf(a.angle_deg - b.angle_deg) > ORDER_ANGLE_TOL:
		return a.angle_deg < b.angle_deg
	if absf(a.half_width - b.half_width) > ORDER_WIDTH_TOL:
		return a.half_width > b.half_width
	if a.has_room != b.has_room:
		return a.has_room
	return a.edge_id < b.edge_id


# @AI:FN <=probe_endpoint ; near-tied best and second best reject with reason ambiguous
static func _ambiguous(a: Candidate, b: Candidate) -> bool:
	if absf(absf(a.edge_distance) - absf(b.edge_distance)) > AMBIGUOUS_EDGE_TOL:
		return false
	if absf(a.angle_deg - b.angle_deg) > AMBIGUOUS_ANGLE_TOL:
		return false
	if absf(a.half_width - b.half_width) > AMBIGUOUS_WIDTH_TOL:
		return false
	return a.has_room == b.has_room


# @AI:FN <=probe_endpoint ; first failure reason in doc order
static func _pick_reason(reasons: Dictionary[StringName, bool]) -> StringName:
	for reason in REASON_ORDER:
		if reasons.has(reason):
			return reason
	return &"no_edge"


# @AI:FN <=probe_endpoint ; log refusal fields and return the failed result
static func _finish_miss(result: Result, reason: StringName, endpoint: Vector3, ramp_kind: int, report: bool) -> Result:
	result.ok = false
	result.port = null
	result.reason = String(reason)
	if report:
		Log.info("ramp probe reason=%s edge=-1 station=0.00 angle=0.0 side=0 ramp_kind=%d at=(%.1f, %.1f)" % [
			reason, ramp_kind, endpoint.x, endpoint.z,
		], "junction", "probe_endpoint")
	return result
