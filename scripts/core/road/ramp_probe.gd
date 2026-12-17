class_name RampProbe
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_probe|deps=ramp_port.gd,road_graph.gd,road_edge.gd,road_geometry.gd,curve_sample.gd,junction_config.gd,road_topology_state.gd|callers=input_build.gd|risk=4
#@ai:tags=ramp,probe,mouth,edge.trigger,angle,height.gate,ambiguous,split.guard
# @AI:INVARIANT pure detection: reads frozen curves and edges only, never mutates the graph
# @AI:INVARIANT mouth requires -band_inside_tol <= e_edge <= mouth_tol and |d - offset| > near_center_ratio * hw
# @AI:INVARIANT angle is acos(|t_branch dot t_old|) in [0, 90] degrees
# @AI:WHY side-aware dot gate: right-hand traffic forward lanes sit on the -side; -side * dot is the same-side travel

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


# @AI:BLOCK tags=ramp,probe,mouth,edge.trigger,angle,height.gate,ambiguous,split.guard
# @AI:FN <=input_build.gd:_ramp_probe_point ; endpoint mouth probe against old asphalt bands
# @AI:SCHEMA probe_result: ok:bool ; port:RampPort ; reason:String
# @AI:VAR branch_tangent: branch traffic direction at the endpoint (into port for merge, out for diverge)
# @AI:VAR skip_nodes: old edges touching these nodes are not candidates
static func probe_endpoint(graph: RoadGraph, candidate_source: Callable, curve_source: Callable, endpoint: Vector3, branch_tangent: Vector3, branch_height: float, ramp_kind: int = RampPort.Kind.MERGE, branch_width: float = 0.0, skip_nodes: PackedInt32Array = PackedInt32Array(), report := true) -> Result:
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
		var reason := _evaluate_candidate(graph, curve_source, int(raw_id), endpoint, tangent, branch_height, ramp_kind, skip_nodes, candidates)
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
static func _evaluate_candidate(graph: RoadGraph, curve_source: Callable, edge_id: int, endpoint: Vector3, branch_tangent: Vector3, branch_height: float, ramp_kind: int, skip_nodes: PackedInt32Array, candidates: Array[Candidate]) -> StringName:
	if graph == null or not graph.edges.has(edge_id):
		return &"no_edge"
	var edge: RoadEdge = graph.edges[edge_id]
	if skip_nodes.has(edge.a) or skip_nodes.has(edge.b):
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
	# @AI:WHY height gate first: a far deck must never connect as a ramp
	if absf(center.y - branch_height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
		return &"height"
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
	var dot := branch_tangent.dot(tangent_old)
	var angle := rad_to_deg(acos(clampf(absf(dot), 0.0, 1.0)))
	if angle > JunctionConfig.ramp_max_angle_deg:
		return &"angle_too_large"
	var side := 1 if lateral > 0.0 else -1
	# @AI:WHY same-side travel: forward lanes sit on -lateral side, so -side * dot is their travel dot
	if dot * (-float(side)) < JunctionConfig.ramp_tangent_dot_min:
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
	port.half_width = half_width
	port.offset = offset_old
	port.port_tangent = tangent_old
	port.branch_edge_end = -1
	port.lane_map = []
	var boundary_lateral := offset_old + float(side) * half_width
	port.port_point = Vector3(center.x + lat.x * boundary_lateral, center.y, center.z + lat.z * boundary_lateral)
	var candidate := Candidate.new()
	candidate.edge_id = edge_id
	candidate.port = port
	candidate.edge_distance = edge_distance
	candidate.angle_deg = angle
	candidate.half_width = half_width
	candidate.has_room = station_room
	candidates.append(candidate)
	return &""


# @AI:FN <=_evaluate_candidate ; half width from the curve sample, falling back to the edge width
static func _half_width(edge: RoadEdge, curve: CurveSample) -> float:
	if curve.half_width > RoadGeometry.EPS:
		return curve.half_width
	return edge.width * 0.5


# @AI:FN <=_evaluate_candidate ; split reach mirror of RoadTopologySplit._split_params
static func _has_split_room(curve: CurveSample, station: float) -> bool:
	var drawn := maxf(curve.total - curve.trim_a - curve.trim_b, 0.0)
	if drawn <= 0.0001:
		return false
	var guard := minf(RoadTopologyState.MIN_STUB_SPLIT_OFFSET, drawn * 0.25)
	return station >= curve.trim_a + guard - EDGE_EPS and station <= curve.total - curve.trim_b - guard + EDGE_EPS


# @AI:FN <=_evaluate_candidate ; true when the split station lies inside an existing hull junction body
# @AI:WHY ramp groups excluded: their members are unwelded and own no hull body
static func _near_junction(graph: RoadGraph, point: Vector3) -> bool:
	for raw_jid in graph.spatial_groups(point, point, JunctionConfig.capture_margin):
		var group: JunctionGroup = graph.junction_group(int(raw_jid))
		if group == null or group.ramp:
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
	var ia := points[best_i]
	var ib := points[best_i + 1]
	var tangent := ib - ia
	if tangent.length() < RoadGeometry.EPS:
		tangent = Vector3.RIGHT
	return {
		"ok": true,
		"point": ia.lerp(ib, best_frac),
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
