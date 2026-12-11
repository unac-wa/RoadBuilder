class_name RoadMeshJunctionDesign
extends RoadMeshJunction

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_junction_design|extends=road_mesh_junction.gd|deps=road_mesh_junction.gd,junction_design.gd,arm_info.gd,node_info.gd,surface_builder.gd,paint_sink.gd,road_geometry.gd|next=road_mesh_builder.gd|risk=5
#@ai:tags=junction.design,guide.line,lane.link,channelization,wait.area,trim,worker.thread
# @AI:INVARIANT worker path: design rows come from snap, pick rows leave through sink.guide_points
# @AI:INVARIANT every quad hangs off the arm face frame: trim, arm.dir, half_width; no hull re-derivation
# @AI:WHY right positive: the arm frame measures r to the right of the entering travel, lanes included

# @AI:VAR lane link endpoints: 1 m clearance past the stop line
const DESIGN_FACE_MARGIN := 1.0

# @AI:VAR channelization: 6 m tail clearance, 4 m minimum run, 1 m sampling
const CHANNEL_TAIL_MARGIN := 6.0
const CHANNEL_MIN_AVAIL := 4.0
const CHANNEL_MIN_TAPER := 4.0
const CHANNEL_STEP := 1.0
const CHANNEL_MIN_WIDTH := 0.05
const CHANNEL_MIN_ISLAND := 0.3

# @AI:VAR wait area: remaining depth, inner end clamp, left-hand lane budget
const WAIT_MIN_DEPTH := 1.5
const WAIT_END_MIN := 0.4
const WAIT_MAX_LANES := 2


# @AI:FN <=road_mesh_junction._build_intersection_surface ; design paint after hull, bands and anchors
func _build_junction_design(nid: int, node: NodeInfo, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, sink: PaintSink) -> void:
	# @AI:WHY junction key: a hull-less merged group collects every member arm under one rep
	var key := _junction_key(nid)
	# @AI:WHY 只排除死胡同: deg-2 过渡段同样需要导向端点做车道变更
	# @AI:WHY grouped dead end: a member merged onto a junction still needs its guide endpoints
	if node.arms.is_empty() or (node.arms.size() < 2 and key == nid):
		return
	var safe: JunctionDesign = _junction_design(key)
	if safe == null:
		safe = JunctionDesign.new()
	_collect_guide_points(key, node, sink)
	# @AI:WHY 渠化与待行区只属于真交口: 过渡段只采集端点
	if node.is_junction():
		_build_channelization(node, safe, asphalt, sidewalk, white)
		_build_wait_areas(node, safe, white)


# @AI:FN <=_build_junction_design ; rep of the group this node renders for, plain node keeps its id
# @AI:WHY snapshot first: the worker must not read the live group table mid job
func _junction_key(nid: int) -> int:
	if snap != null:
		var group_row: JunctionGroup = snap.junction(nid)
		if group_row != null:
			return group_row.rep
	return nid


# @AI:FN <=_build_junction_design ; frozen row on a worker, live row on the main thread
# @AI:INVARIANT a running job never falls back to the live graph: the HUD may rewrite it mid-job
func _junction_design(nid: int) -> JunctionDesign:
	if snap != null:
		return snap.design(nid)
	if graph == null:
		return null
	return graph.get_junction_design(nid)


# @AI:BLOCK tags=junction.design,guide.line,lane.link,manual.override
# @AI:FN <=_build_junction_design ; 登记所有机动车道端点, 不画线: 对接关系只写进 design.guide_overrides
# @AI:WHY margin 1 m: the endpoint starts past the stop line, clear of the zebra band edge
func _collect_guide_points(nid: int, node: NodeInfo, sink: PaintSink) -> void:
	var rows: Array = sink.guide_points.get(nid, [])
	for arm in node.arms:
		if arm.absorbed:
			continue
		var edge := _snap_edge(arm.edge_id)
		if edge == null:
			continue
		var centers := _lane_centers(edge)
		if centers.is_empty():
			continue
		var travel := -arm.dir
		for lane_index in edge.lane_group.lanes.size():
			var lane := edge.lane_group.lanes[lane_index]
			if Lane.is_median(lane.kind):
				continue
			var p0 := _arm_point(node, arm, node.get_trim(arm.edge_id) + DESIGN_FACE_MARGIN, _right_offset(arm, centers[lane_index]))
			# @AI:WHY 端点无条件登记: 编辑模式靠这一行拿到小球, in 区分进口(true)与出口(false)
			rows.append({"edge": arm.edge_id, "lane": lane_index, "pos": p0, "dir": travel, "in": _lane_enters(arm, lane)})
	if not rows.is_empty():
		sink.guide_points[nid] = rows


# @AI:BLOCK tags=junction.design,channelization
# @AI:FN <=_build_junction_design ; one right-turn taper, its raised divider and its edge line
# @AI:WHY inside the roadway: everything past the kerb line is already sidewalk, a band there is buried
func _build_channelization(node: NodeInfo, design: JunctionDesign, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder) -> void:
	for arm in node.arms:
		if arm.absorbed or not design.channelization.has(arm.edge_id):
			continue
		var row: Vector4 = design.channelization[arm.edge_id]
		if row.x < 0.5 or row.y <= 0.0:
			continue
		var edge := _snap_edge(arm.edge_id)
		if edge == null:
			continue
		var trim := node.get_trim(arm.edge_id)
		# @AI:WHY chord instead of curve.total: the chord is frozen in snap, the arc is not
		var avail := _snap_node(edge.a).distance_to(_snap_node(edge.b)) - trim - CHANNEL_TAIL_MARGIN
		if avail < CHANNEL_MIN_AVAIL:
			continue
		var taper := clampf(row.z, CHANNEL_MIN_TAPER, avail)
		var lane_w := row.y
		var island_w := row.w
		var kerb := arm.half_width
		var steps := maxi(int(ceil(taper / CHANNEL_STEP)), 1)
		# @AI:VAR three parallel rails: kerb edge, band inner edge, island inner edge
		var kerb_pts := PackedVector3Array()
		var band_pts := PackedVector3Array()
		var island_pts := PackedVector3Array()
		for step in range(steps + 1):
			var d := taper * float(step) / float(steps)
			var w := 1.0 - d / taper
			var station := trim + d
			kerb_pts.append(_arm_point(node, arm, station, kerb))
			band_pts.append(_arm_point(node, arm, station, kerb - lane_w * w))
			island_pts.append(_arm_point(node, arm, station, kerb - (lane_w + island_w) * w))
		var road_y := ROAD_Y + HULL_LIFT
		for i in range(steps):
			if _rail_gap(kerb_pts, band_pts, i) < CHANNEL_MIN_WIDTH:
				continue
			asphalt.add_quad(
				RoadGeometry.at_height(kerb_pts[i], road_y), RoadGeometry.at_height(kerb_pts[i + 1], road_y),
				RoadGeometry.at_height(band_pts[i + 1], road_y), RoadGeometry.at_height(band_pts[i], road_y), UP)
		if island_w > 0.0:
			for i in range(steps):
				if _rail_gap(band_pts, island_pts, i) < CHANNEL_MIN_ISLAND:
					continue
				_loft_curb_segment(node.pos, sidewalk, band_pts[i], band_pts[i + 1], island_pts[i], island_pts[i + 1], false)
		# @AI:WHY island rail: with no island the band inner edge is the visible border
		_draw_solid_polyline(white, island_pts, LINE_WIDTH, MARK_Y)


# @AI:FN <=_build_channelization ; narrowest width of one rail pair at sample i
func _rail_gap(outer: PackedVector3Array, inner: PackedVector3Array, i: int) -> float:
	return minf(outer[i].distance_to(inner[i]), outer[i + 1].distance_to(inner[i + 1]))


# @AI:BLOCK tags=junction.design,wait.area
# @AI:FN <=_build_junction_design ; one dashed box per enabled arm, inside the junction panel
# @AI:WHY near/far: the box grows from the stop line toward the panel centre, never crosses it
func _build_wait_areas(node: NodeInfo, design: JunctionDesign, white: SurfaceBuilder) -> void:
	for arm in node.arms:
		if arm.absorbed or not design.wait_areas.has(arm.edge_id):
			continue
		var row: Vector3 = design.wait_areas[arm.edge_id]
		var kind := int(round(row.x))
		if kind != JunctionDesign.WaitKind.STRAIGHT and kind != JunctionDesign.WaitKind.LEFT:
			continue
		var edge := _snap_edge(arm.edge_id)
		if edge == null:
			continue
		var span := _wait_span(arm, edge, kind)
		if span.y - span.x <= RoadGeometry.MIN_LENGTH:
			continue
		var trim := node.get_trim(arm.edge_id)
		var near := trim - row.z
		var far := maxf(near - row.y, WAIT_END_MIN)
		if near <= 0.0 or near - far < WAIT_MIN_DEPTH:
			continue
		var shape := _dash_shape(RoadEdge.MarkingForm.DASH_4_6)
		var dash := shape.x
		var period := shape.x + shape.y
		var end_row := PackedVector3Array([
			_arm_point(node, arm, far, span.x), _arm_point(node, arm, far, span.y)])
		_draw_dashed_polyline(white, end_row, LINE_WIDTH, dash, period, MARK_Y)
		for r in [span.x, span.y]:
			var side := PackedVector3Array([
				_arm_point(node, arm, far, r), _arm_point(node, arm, near, r)])
			_draw_dashed_polyline(white, side, LINE_WIDTH, dash, period, MARK_Y)


# @AI:FN <=_build_wait_areas ; STRAIGHT spans every approach lane, LEFT the two leftmost ones
# @AI:INVARIANT left = negative r: the arm frame measures r to the right of the entering travel
func _wait_span(arm: ArmInfo, edge: RoadEdge, kind: int) -> Vector2:
	var lanes := edge.lane_group.lanes
	var centers := _lane_centers(edge)
	var lo := INF
	var hi := -INF
	if kind == JunctionDesign.WaitKind.STRAIGHT:
		for i in lanes.size():
			if Lane.is_median(lanes[i].kind) or not _lane_enters(arm, lanes[i]):
				continue
			var r := _right_offset(arm, centers[i])
			lo = minf(lo, r - lanes[i].width * 0.5)
			hi = maxf(hi, r + lanes[i].width * 0.5)
	else:
		var picked: Array[int] = []
		for i in _wait_order(arm, lanes.size()):
			if picked.size() >= WAIT_MAX_LANES:
				break
			if Lane.is_median(lanes[i].kind) or not _lane_enters(arm, lanes[i]):
				if picked.is_empty():
					continue
				break
			picked.append(i)
		for i in picked:
			var r := _right_offset(arm, centers[i])
			lo = minf(lo, r - lanes[i].width * 0.5)
			hi = maxf(hi, r + lanes[i].width * 0.5)
	if lo == INF or hi == -INF:
		return Vector2.ZERO
	return Vector2(clampf(lo, -arm.half_width, arm.half_width), clampf(hi, -arm.half_width, arm.half_width))


# @AI:FN <=_wait_span ; lane index walk that starts at the leftmost lane of the arm frame
func _wait_order(arm: ArmInfo, count: int) -> PackedInt32Array:
	var order := PackedInt32Array()
	for i in count:
		order.append((count - 1 - i) if arm.at_a else i)
	return order


# @AI:BLOCK tags=junction.design,frame
# @AI:FN <=every design geometry ; centre of every lane in the edge frame, index 0 leftmost from a to b
func _lane_centers(edge: RoadEdge) -> PackedFloat32Array:
	var group := edge.lane_group
	var centers := PackedFloat32Array()
	if group.lanes.is_empty():
		return centers
	centers.resize(group.lanes.size())
	var cursor := -group.total_width() * 0.5 + group.offset
	for i in group.lanes.size():
		centers[i] = cursor + group.lanes[i].width * 0.5
		cursor += group.lanes[i].width
	return centers


# @AI:FN <=_collect_guide_points, _wait_span ; entry lanes arrive at the a face when forward
func _lane_enters(arm: ArmInfo, lane: Lane) -> bool:
	return lane.forward == arm.at_a


# @AI:FN <=_collect_guide_points, _wait_span ; edge frame offset -> metres right of the entering travel
# @AI:INVARIANT at_a mirrors the axis: the lane frame is always viewed from a to b
func _right_offset(arm: ArmInfo, offset: float) -> float:
	return -offset if arm.at_a else offset


# @AI:FN <=_arm_point ; face elevation keeps a graded arm on its own deck
func _arm_face_y(arm: ArmInfo) -> float:
	return (arm.c_left.y + arm.c_right.y) * 0.5


# @AI:FN <=_collect_guide_points, _build_channelization, _build_wait_areas
# @AI:INVARIANT r is positive to the right of the entering travel: lateral() is right of the arm dir
func _arm_point(node: NodeInfo, arm: ArmInfo, station: float, r: float) -> Vector3:
	var point := node.pos + arm.dir * station - RoadGeometry.lateral(arm.dir) * r
	point.y = _arm_face_y(arm)
	return point
