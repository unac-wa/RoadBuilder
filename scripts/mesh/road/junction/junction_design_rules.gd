class_name JunctionDesignRules

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_design_rules|deps=node_info.gd,arm_info.gd,road_edge.gd,lane.gd,junction_design.gd,road_geometry.gd|callers=paint/mesh_node_paint.gd|risk=4
#@ai:tags=junction.design,wait.area,channelization,lane.center,arm.frame
# @AI:INVARIANT stateless: NodeInfo + ArmInfo + constants only, no paint target and no job state
# @AI:WHY right positive: the arm frame measures r to the right of the entering travel, lanes included
# @AI:CONSTRAINT r is positive to the right of the entering travel: lateral() is right of the arm dir

const JunctionPath = preload("res://scripts/core/road/junction_lane_path.gd")


static func rail_gap(outer: PackedVector3Array, inner: PackedVector3Array, i: int) -> float:
	return minf(outer[i].distance_to(inner[i]), outer[i + 1].distance_to(inner[i + 1]))


static func lane_centers(edge: RoadEdge) -> PackedFloat32Array:
	return JunctionPath.lane_centers(edge.lane_group)


static func lane_enters(arm: ArmInfo, lane: Lane) -> bool:
	return lane.forward == arm.at_a


static func right_offset(arm: ArmInfo, offset: float) -> float:
	return -offset if arm.at_a else offset


# 端面使用实际道路曲线的裁剪站距。组内道路端面可以不经过交口代表点。
static func collect_wait_ends(arm: ArmInfo, edge: RoadEdge, curve: CurveSample, design: JunctionDesign, entries: Array[JunctionPath.End], exits: Array[JunctionPath.End]) -> void:
	var centers := lane_centers(edge)
	for slot in centers.size():
		var lane := edge.lane_group.lanes[slot]
		if Lane.is_median(lane.kind):
			continue
		var enters := lane_enters(arm, lane)
		if enters and design.wait_for(arm.edge_id, slot).x == JunctionDesign.WaitKind.NONE:
			continue
		var pose := JunctionPath.face_pose(curve, arm.at_a, lane.forward, centers[slot])
		var target := entries if enters else exits
		target.append(JunctionPath.End.new(arm.edge_id, slot, lane, pose))


# @AI:FN <=arm_point ; face elevation keeps a graded arm on its own deck
static func arm_face_y(arm: ArmInfo) -> float:
	return (arm.c_left.y + arm.c_right.y) * 0.5


# @AI:FN <=paint/mesh_node_paint.gd:_collect_guide_points, _build_channelization ; station along the arm, r metres right of the entering travel
static func arm_point(node: NodeInfo, arm: ArmInfo, station: float, r: float) -> Vector3:
	var point := node.pos + arm.dir * station - RoadGeometry.lateral(arm.dir) * r
	point.y = arm_face_y(arm)
	return point
