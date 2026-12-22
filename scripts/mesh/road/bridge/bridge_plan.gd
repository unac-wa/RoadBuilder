class_name RoadBridgePlan
extends RefCounted

const Footprint := preload("res://scripts/mesh/road/bridge/bridge_footprint.gd")
const BridgeMesh := preload("res://scripts/mesh/road/bridge/bridge_mesh.gd")

const START_HEIGHT := 1.6
const DECK_DEPTH := 1.0
const MAX_SPAN := 36.0
const MAX_CANTILEVER := MAX_SPAN * 0.5
const FOOTING_RADIUS := 0.85
const WALK_CLEAR_WIDTH := 1.8
const STATION_STEP := 0.5

var edge_id := -1
var curve: CurveSample
var deck_width := Vector2.ZERO
var intervals: Array[Vector2] = []
var stations := PackedFloat32Array()
var invalid_manual_stations := PackedFloat32Array()
var unsupported_spans: Array[Vector2] = []
var min_clearance := INF
var clearance_position := Vector3.INF
var clearance_edge := -1
var bounds := Rect2()

var _blocked: Array[Footprint.Patch] = []
var _sidewalk: Array[Footprint.Patch] = []
var _underside: Array[Footprint.Patch] = []
var _rows: Array[Array] = []


static func build(graph: RoadGraph, eid: int, manual_stations := PackedFloat32Array(), curve_source := Callable(), node_info: Dictionary = {}, edge_query := Callable()) -> RoadBridgePlan:
	var plan := new()
	plan.edge_id = eid
	var edge: RoadEdge = graph.edges.get(eid)
	if edge == null:
		return plan
	# Monotone profiles preserve endpoint extrema. A ground-only edge need not
	# enter the road sampler, even when this is a full network rebuild.
	if maxf(graph.get_node_height(edge.a), graph.get_node_height(edge.b)) < START_HEIGHT:
		plan.invalid_manual_stations = manual_stations.duplicate()
		return plan
	if not curve_source.is_valid():
		var sampler := _sampler(graph)
		var info := sampler.collect_node_info()
		node_info = info
		curve_source = func(id: int) -> CurveSample: return sampler.sample_edge(id, info)
	plan.curve = curve_source.call(eid)
	if plan.curve == null:
		plan.invalid_manual_stations = manual_stations.duplicate()
		return plan
	plan.deck_width = Vector2(-plan.curve.half_width - edge.sidewalk_right, plan.curve.half_width + edge.sidewalk_left)
	# 匝道补片替换主路铺面，主路下方的跨距和支撑仍连续计算。
	var support_a := _main_patch(node_info.get(edge.a), eid)
	var support_b := _main_patch(node_info.get(edge.b), eid)
	plan.intervals = _find_intervals(plan.curve, support_a, support_b)
	if plan.intervals.is_empty():
		plan.invalid_manual_stations = manual_stations.duplicate()
		return plan
	plan._collect_deck()
	plan._collect_roads(graph, curve_source, node_info, edge_query)
	plan._place_piers(manual_stations)
	if support_a or support_b:
		plan._rows.clear()
		for span in _find_intervals(plan.curve):
			plan._rows.append(Footprint.rings(plan.curve, span))
	plan._blocked.clear()
	plan._sidewalk.clear()
	plan._underside.clear()
	return plan


static func _sampler(graph: RoadGraph) -> MeshNodePaint:
	var context := MeshContext.new()
	context.graph = graph
	var sampler := MeshNodePaint.new()
	sampler.ctx = context
	sampler.job = MeshJob.new()
	return sampler


static func edge_bounds(graph: RoadGraph, eid: int, curve_source := Callable()) -> Rect2:
	var edge: RoadEdge = graph.edges.get(eid)
	if edge == null:
		return Rect2()
	var road_curve: CurveSample
	if curve_source.is_valid():
		road_curve = curve_source.call(eid)
	else:
		var sampler := _sampler(graph)
		road_curve = sampler.sample_edge(eid, sampler.collect_node_info())
	return _edge_bounds(edge, road_curve)


static func _edge_bounds(edge: RoadEdge, road_curve: CurveSample) -> Rect2:
	if road_curve == null or road_curve.points.is_empty():
		return Rect2()
	var result := Rect2(PointUtil.point_to_xz(road_curve.points[0]), Vector2.ZERO)
	for point in road_curve.points:
		result = result.expand(PointUtil.point_to_xz(point))
	var width := maxf(edge.sidewalk_left, edge.sidewalk_right) + road_curve.half_width
	var shift := maxf(absf(edge.offset_a), absf(edge.offset_b))
	return result.grow(width + shift)


func has_bridge() -> bool:
	return not intervals.is_empty()


func build_node(material: Material = null) -> Node3D:
	return BridgeMesh.build(edge_id, _rows, deck_width, curve, stations, DECK_DEPTH, FOOTING_RADIUS, material)


static func _main_patch(node: NodeInfo, eid: int) -> bool:
	return node != null and node.ramp and node.ramp_plan != null and node.ramp_plan.valid \
		and eid in [node.ramp_plan.double_edge, node.ramp_plan.single_edge]


static func _find_intervals(road_curve: CurveSample, support_a := false, support_b := false) -> Array[Vector2]:
	var result: Array[Vector2] = []
	if road_curve.points.size() < 2 or road_curve.cum.size() != road_curve.points.size():
		return result
	var start := -1.0
	for index in road_curve.points.size():
		var above := road_curve.points[index].y >= START_HEIGHT
		if index == 0:
			if above:
				start = 0.0
			continue
		if above == (start >= 0.0):
			continue
		var t := inverse_lerp(road_curve.points[index - 1].y, road_curve.points[index].y, START_HEIGHT)
		var crossing := lerpf(road_curve.cum[index - 1], road_curve.cum[index], t)
		if above:
			start = crossing
		else:
			_append_clipped(result, road_curve, start, crossing, support_a, support_b)
			start = -1.0
	if start >= 0.0:
		_append_clipped(result, road_curve, start, road_curve.total, support_a, support_b)
	return result


static func _append_clipped(result: Array[Vector2], road_curve: CurveSample, a: float, b: float, support_a: bool, support_b: bool) -> void:
	var span := Vector2(a if support_a else maxf(a, road_curve.trim_a), b if support_b else minf(b, road_curve.total - road_curve.trim_b))
	if span.y - span.x >= RoadGeometry.EPS:
		result.append(span)


func _collect_deck() -> void:
	var first := true
	for interval in intervals:
		var rows := Footprint.rings(curve, interval)
		_rows.append(rows)
		for ring in rows:
			var left := PointUtil.point_to_xz(ring.center + ring.lateral * deck_width.x)
			var right := PointUtil.point_to_xz(ring.center + ring.lateral * deck_width.y)
			if first:
				bounds = Rect2(left, Vector2.ZERO)
				first = false
			bounds = bounds.expand(left).expand(right)
	bounds = bounds.grow(FOOTING_RADIUS)
	for rows: Array[Footprint.Ring] in _rows:
		_underside.append_array(Footprint.band(rows, bounds, deck_width, MeshContext.ROAD_Y - DECK_DEPTH, edge_id))


func _collect_roads(graph: RoadGraph, source: Callable, node_info: Dictionary, edge_query: Callable) -> void:
	var candidates: Dictionary[int, bool] = {}
	if edge_query.is_valid():
		for rows: Array[Footprint.Ring] in _rows:
			for index in range(rows.size() - 1):
				var margin := maxf(absf(deck_width.x), absf(deck_width.y)) + FOOTING_RADIUS + 24.0
				for eid: int in edge_query.call(rows[index].center, rows[index + 1].center, margin):
					candidates[eid] = true
	else:
		for eid in graph.edges:
			candidates[eid] = true
	var panel_nodes: Dictionary[int, bool] = {}
	for eid in candidates:
		if eid == edge_id:
			continue
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			continue
		var road_curve: CurveSample = source.call(eid)
		if road_curve == null or not bounds.intersects(_edge_bounds(edge, road_curve), true):
			continue
		_collect_edge(edge, road_curve, eid)
		panel_nodes[graph.junction_rep(edge.a)] = true
		panel_nodes[graph.junction_rep(edge.b)] = true
	# The patch can overhang both approach ribbons, so also consider junctions
	# reached by the plan's bounding rectangle.
	var a := Vector3(bounds.position.x, 0.0, bounds.position.y)
	var b := Vector3(bounds.end.x, 0.0, bounds.end.y)
	for nid in graph.spatial_nodes(a, b, 24.0):
		panel_nodes[graph.junction_rep(nid)] = true
	for nid in panel_nodes:
		var node: NodeInfo = node_info.get(nid)
		if node != null:
			_collect_panel(node)


func _collect_edge(edge: RoadEdge, road_curve: CurveSample, eid: int) -> void:
	var rows := Footprint.rings(road_curve, Vector2(road_curve.trim_a, road_curve.total - road_curve.trim_b))
	var half := road_curve.half_width
	var cursor := -edge.lane_group.total_width() * 0.5 + edge.lane_group.offset
	var travel_start := -half
	for lane in edge.lane_group.lanes:
		if lane.kind == Lane.Kind.MEDIAN_GREEN:
			var start := clampf(cursor, -half, half)
			var end := clampf(cursor + lane.width, -half, half)
			_collect_travel(rows, Vector2(travel_start, start), eid)
			travel_start = end
		cursor += lane.width
	_collect_travel(rows, Vector2(travel_start, half), eid)
	_collect_walk(road_curve, eid, -1.0, edge.sidewalk_right)
	_collect_walk(road_curve, eid, 1.0, edge.sidewalk_left)


func _collect_travel(rows: Array[Footprint.Ring], offsets: Vector2, eid: int) -> void:
	var patches := Footprint.band(rows, bounds, offsets, MeshContext.ROAD_Y, eid)
	_blocked.append_array(patches)
	_measure_clearance(patches)


func _collect_walk(road_curve: CurveSample, eid: int, side: float, width: float) -> void:
	if width <= MeshContext.MIN_SIDEWALK:
		return
	var inset_a := road_curve.inset_left_a if side > 0.0 else road_curve.inset_right_a
	var inset_b := road_curve.inset_left_b if side > 0.0 else road_curve.inset_right_b
	var rows := Footprint.rings(road_curve, Vector2(road_curve.trim_a + inset_a, road_curve.total - road_curve.trim_b - inset_b))
	var inner := road_curve.half_width * side
	var outer := inner + width * side
	var gap := inner + minf(width, WALK_CLEAR_WIDTH) * side
	var lift := MeshContext.CURB_HEIGHT
	var patches := Footprint.band(rows, bounds, _ordered(inner, outer), lift, eid)
	_sidewalk.append_array(patches)
	_blocked.append_array(Footprint.band(rows, bounds, _ordered(inner, gap), lift, eid))
	_measure_clearance(patches)


static func _ordered(a: float, b: float) -> Vector2:
	return Vector2(minf(a, b), maxf(a, b))


func _collect_panel(node: NodeInfo) -> void:
	if not node.geometry_valid:
		return
	var owned := false
	var eid := -1
	for arm in node.arms:
		owned = owned or arm.edge_id == edge_id
		if eid < 0:
			eid = arm.edge_id
	var patches: Array[Footprint.Patch] = []
	if node.ramp and node.ramp_plan != null and node.ramp_plan.valid:
		var vertices := node.ramp_plan.surface.asphalt_triangles
		for index in range(0, vertices.size(), 3):
			Footprint.append_patch(patches, bounds, vertices[index] + Vector3.UP * MeshContext.ROAD_Y, vertices[index + 1] + Vector3.UP * MeshContext.ROAD_Y, vertices[index + 2] + Vector3.UP * MeshContext.ROAD_Y, eid)
	elif node.hull.size() >= 3:
		var indices := Geometry2D.triangulate_polygon(node.hull)
		for index in range(0, indices.size(), 3):
			Footprint.append_patch(patches, bounds, _hull_point(node, indices[index]), _hull_point(node, indices[index + 1]), _hull_point(node, indices[index + 2]), eid)
		for index in mini(node.corner_inner.size(), node.corner_outer.size()):
			var inner := node.corner_inner[index]
			var outer := node.corner_outer[index]
			for point in range(mini(inner.size(), outer.size()) - 1):
				var lift := Vector3.UP * MeshContext.CURB_HEIGHT
				Footprint.append_patch(patches, bounds, inner[point] + lift, inner[point + 1] + lift, outer[point + 1] + lift, eid)
				Footprint.append_patch(patches, bounds, inner[point] + lift, outer[point + 1] + lift, outer[point] + lift, eid)
	_blocked.append_array(patches)
	if not owned:
		_measure_clearance(patches)


static func _hull_point(node: NodeInfo, index: int) -> Vector3:
	var p := node.hull[index]
	var height := node.hull_y[index] if node.hull_y.size() == node.hull.size() else node.elev
	return Vector3(p.x, height + MeshContext.ROAD_Y, p.y)


func _measure_clearance(patches: Array[Footprint.Patch]) -> void:
	for upper in _underside:
		for lower in patches:
			var overlap := Footprint.common_points(upper, lower)
			if overlap.is_empty():
				continue
			var positive := Vector2.INF
			var negative := Vector2.INF
			for point in overlap:
				var distance := upper.height(point) - lower.height(point)
				if distance <= -DECK_DEPTH + RoadGeometry.EPS:
					negative = point
					continue
				positive = point
				_update_clearance(upper, point, distance, lower.edge_id)
			if negative.is_finite() and positive.is_finite():
				# The travel surface crosses the upper road surface inside the
				# overlap. The crossing itself is a full-depth interference.
				var a := upper.height(negative) - lower.height(negative)
				var b := upper.height(positive) - lower.height(positive)
				var meeting := negative.lerp(positive, clampf(inverse_lerp(a, b, -DECK_DEPTH), 0.0, 1.0))
				_update_clearance(upper, meeting, -DECK_DEPTH, lower.edge_id)


func _update_clearance(upper: Footprint.Patch, point: Vector2, distance: float, eid: int) -> void:
	if distance < min_clearance:
		min_clearance = distance
		clearance_position = Vector3(point.x, upper.height(point), point.y)
		clearance_edge = eid


func _place_piers(manual_stations: PackedFloat32Array) -> void:
	var authored := manual_stations.duplicate()
	authored.sort()
	var used := PackedFloat32Array()
	for interval in intervals:
		var start := interval.x
		var left_virtual := true
		for station in authored:
			if not is_finite(station) or station < interval.x or station > interval.y:
				continue
			if not left_virtual and station - start < FOOTING_RADIUS * 2.0:
				continue
			if _pier_rank(station) < 0:
				continue
			_fill_span(start, station, left_virtual, false)
			stations.append(station)
			used.append(station)
			start = station
			left_virtual = false
		_fill_span(start, interval.y, left_virtual, true)
	for station in authored:
		var index := used.find(station)
		if index != -1:
			used.remove_at(index)
		else:
			invalid_manual_stations.append(station)


func _pier_rank(station: float) -> int:
	var ring := Footprint.Ring.new(curve, station)
	var center := PointUtil.point_to_xz(ring.center)
	var top := ring.center.y + MeshContext.ROAD_Y - DECK_DEPTH
	for patch in _blocked:
		if patch.meets_footing(center, top, FOOTING_RADIUS):
			return -1
	for patch in _sidewalk:
		if patch.meets_footing(center, top, FOOTING_RADIUS):
			return 1
	return 0


func _fill_span(a: float, b: float, left_virtual: bool, right_virtual: bool) -> void:
	if b - a < RoadGeometry.EPS and not (left_virtual and right_virtual):
		return
	var options := PackedFloat32Array([a])
	var rank := PackedByteArray([0])
	var steps := maxi(ceili((b - a) / STATION_STEP), 2)
	var minimum := FOOTING_RADIUS * 2.0
	for index in range(1, steps):
		var station := lerpf(a, b, float(index) / float(steps))
		if (not left_virtual and station - a < minimum) or (not right_virtual and b - station < minimum):
			continue
		var preference := _pier_rank(station)
		if preference >= 0:
			options.append(station)
			rank.append(preference)
	# 整个短跨都被桥下道路占满时允许直接跨过，避免为放墩侵入车行道。
	if left_virtual and right_virtual and options.size() == 1 and b - a <= MAX_SPAN:
		return
	options.append(b)
	rank.append(0)
	var last := options.size() - 1
	var costs := PackedFloat64Array()
	costs.resize(options.size())
	var previous := PackedInt32Array()
	previous.resize(options.size())
	# Ordered candidates form a shortest-path problem. An overlong gap carries
	# a cost even when unavoidable so both of its reachable sides keep piers.
	for end in range(1, options.size()):
		costs[end] = INF
		for begin in range(end - 1, -1, -1):
			var distance := options[end] - options[begin]
			var limit := _span_limit(begin == 0 and left_virtual, end == last and right_virtual)
			var excess := maxf(distance - limit, 0.0)
			if excess > 0.0 and 100000.0 + excess * 100.0 >= costs[end] and begin != 0:
				break
			# 有可用墩位时保留实际支撑，分别限制两端的悬挑。
			if begin == 0 and end == last and left_virtual and right_virtual:
				excess = maxf(distance, RoadGeometry.EPS)
			var cost := costs[begin] + 10.0 + rank[end] * 1000.0 + pow(distance / limit, 2.0)
			if excess > RoadGeometry.EPS * 0.5:
				cost += 100000.0 + excess * 100.0
			if cost < costs[end]:
				costs[end] = cost
				previous[end] = begin
	var chosen := PackedInt32Array([last])
	while chosen[-1] > 0:
		chosen.append(previous[chosen[-1]])
	chosen.reverse()
	for index in range(1, chosen.size()):
		var begin := chosen[index - 1]
		var end := chosen[index]
		var distance := options[end] - options[begin]
		var limit := _span_limit(begin == 0 and left_virtual, end == last and right_virtual)
		if distance > limit + RoadGeometry.EPS or (begin == 0 and end == last and left_virtual and right_virtual):
			unsupported_spans.append(Vector2(options[begin], options[end]))
		if end < last:
			stations.append(options[end])


static func _span_limit(left_virtual: bool, right_virtual: bool) -> float:
	return MAX_CANTILEVER if left_virtual or right_virtual else MAX_SPAN
