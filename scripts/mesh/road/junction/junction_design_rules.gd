class_name JunctionDesignRules

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=junction_design_rules|deps=node_info.gd,arm_info.gd,road_edge.gd,lane.gd,junction_design.gd,road_geometry.gd|callers=junction/road_mesh_junction_design.gd|risk=4
#@ai:tags=junction.design,wait.area,channelization,lane.center,arm.frame
# @AI:INVARIANT stateless: NodeInfo + ArmInfo + constants only, no paint target and no job state
# @AI:WHY right positive: the arm frame measures r to the right of the entering travel, lanes included
# @AI:CONSTRAINT r is positive to the right of the entering travel: lateral() is right of the arm dir

# @AI:VAR wait area: left-hand lane budget
const WAIT_MAX_LANES := 2


# @AI:BLOCK tags=junction.design,lane.center,arm.frame
# @AI:FN <=junction/road_mesh_junction_design.gd:_build_channelization ; narrowest width of one rail pair at sample i
static func rail_gap(outer: PackedVector3Array, inner: PackedVector3Array, i: int) -> float:
	return minf(outer[i].distance_to(inner[i]), outer[i + 1].distance_to(inner[i + 1]))


# @AI:FN <=junction/road_mesh_junction_design.gd:_build_wait_areas ; STRAIGHT spans every approach lane, LEFT the two leftmost ones
# @AI:INVARIANT left = negative r: the arm frame measures r to the right of the entering travel
static func wait_span(arm: ArmInfo, edge: RoadEdge, kind: int) -> Vector2:
	var lanes := edge.lane_group.lanes
	var centers := lane_centers(edge)
	var lo := INF
	var hi := -INF
	if kind == JunctionDesign.WaitKind.STRAIGHT:
		for i in lanes.size():
			if Lane.is_median(lanes[i].kind) or not lane_enters(arm, lanes[i]):
				continue
			var r := right_offset(arm, centers[i])
			lo = minf(lo, r - lanes[i].width * 0.5)
			hi = maxf(hi, r + lanes[i].width * 0.5)
	else:
		var picked: Array[int] = []
		for i in wait_order(arm, lanes.size()):
			if picked.size() >= WAIT_MAX_LANES:
				break
			if Lane.is_median(lanes[i].kind) or not lane_enters(arm, lanes[i]):
				if picked.is_empty():
					continue
				break
			picked.append(i)
		for i in picked:
			var r := right_offset(arm, centers[i])
			lo = minf(lo, r - lanes[i].width * 0.5)
			hi = maxf(hi, r + lanes[i].width * 0.5)
	if lo == INF or hi == -INF:
		return Vector2.ZERO
	return Vector2(clampf(lo, -arm.half_width, arm.half_width), clampf(hi, -arm.half_width, arm.half_width))


# @AI:FN <=wait_span ; lane index walk that starts at the leftmost lane of the arm frame
static func wait_order(arm: ArmInfo, count: int) -> PackedInt32Array:
	var order := PackedInt32Array()
	for i in count:
		order.append((count - 1 - i) if arm.at_a else i)
	return order


# @AI:FN <=junction/road_mesh_junction_design.gd:_collect_guide_points, wait_span ; centre of every lane in the edge frame, index 0 leftmost from a to b
static func lane_centers(edge: RoadEdge) -> PackedFloat32Array:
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


# @AI:FN <=junction/road_mesh_junction_design.gd:_collect_guide_points, wait_span ; entry lanes arrive at the a face when forward
static func lane_enters(arm: ArmInfo, lane: Lane) -> bool:
	return lane.forward == arm.at_a


# @AI:FN <=junction/road_mesh_junction_design.gd:_collect_guide_points, wait_span ; edge frame offset -> metres right of the entering travel
# @AI:INVARIANT at_a mirrors the axis: the lane frame is always viewed from a to b
static func right_offset(arm: ArmInfo, offset: float) -> float:
	return -offset if arm.at_a else offset


# @AI:FN <=arm_point ; face elevation keeps a graded arm on its own deck
static func arm_face_y(arm: ArmInfo) -> float:
	return (arm.c_left.y + arm.c_right.y) * 0.5


# @AI:FN <=junction/road_mesh_junction_design.gd:_collect_guide_points, _build_channelization, _build_wait_areas ; station along the arm, r metres right of the entering travel
static func arm_point(node: NodeInfo, arm: ArmInfo, station: float, r: float) -> Vector3:
	var point := node.pos + arm.dir * station - RoadGeometry.lateral(arm.dir) * r
	point.y = arm_face_y(arm)
	return point
