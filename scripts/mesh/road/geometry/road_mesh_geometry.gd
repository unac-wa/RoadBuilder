class_name RoadMeshGeometry

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_mesh_geometry|deps=mesh_chunk_math.gd,arm_info.gd|callers=paint/mesh_node_paint.gd|risk=3
#@ai:tags=grade,elevation,hermite,tangent,sort,arm
# @AI:INVARIANT stateless: planar samples and scalar profiles arrive as parameters
# @AI:CONSTRAINT _handle_length stays in paint/mesh_node_paint.gd: it reads _seam_band_nodes + snap


# @AI:FN <=paint/mesh_node_paint.gd:_sample_edge ; copy with y written on every sample so at_height lifts inherit the grade
# @AI:INVARIANT cum keeps the planar arc length: trims, clips and markings never shift
# @AI:WHY cubic Hermite: a ramp eases out of the node instead of kinking at the seam
# @AI:WHY returns a copy: the planar polyline stays cached and unmodified
static func apply_elevation(planar: PackedVector3Array, cum: PackedFloat32Array, span: float, h_a: float, h_b: float, m_a: float, m_b: float) -> PackedVector3Array:
	var points := planar
	for i in points.size():
		var t := clampf(cum[i] / span, 0.0, 1.0)
		var point := points[i]
		point.y = MeshChunkMath.hermite_scalar(h_a, h_b, m_a, m_b, t)
		points[i] = point
	return points


# @AI:FN <=apply_elevation, paint/mesh_node_paint.gd:_sample_edge ; monotone limit: a tangent may not overshoot the end heights
# @AI:WHY without it a level edge next to a ramp inherits the through grade and dives below ground
static func limit_tangent(m: float, h_a: float, h_b: float) -> float:
	var delta := h_b - h_a
	if is_zero_approx(delta):
		return 0.0
	if delta > 0.0:
		return clampf(m, 0.0, 3.0 * delta)
	return clampf(m, 3.0 * delta, 0.0)


# @AI:FN <=paint/mesh_node_paint.gd:_collect_node_info ; arms ordered CCW by outward angle
static func arm_angle_less(a: ArmInfo, b: ArmInfo) -> bool:
	return a.angle < b.angle

# @AI:BLOCK tags=curve,offset,corner,sidewalk
# @AI:FN <=_collect_node_info ; end-face corners, identical to the sweep laterals
# @AI:INVARIANT c_left/c_right follow arm outward dir (a end = start, b end = reversed)
# @AI:WHY endpoint-only: the old code clipped and built laterals for the whole remaining curve
static func end_corners(curve: CurveSample, nid: int, s: float, half_width: float) -> PackedVector3Array:
	var at_a := nid == curve.a
	var station := s if at_a else curve.total - s
	var center := RoadGeometry.point_at_station(curve, station)
	var travel_lat := face_lateral(curve, station)
	# @AI:WHY shift by travel lateral: offset is +left of travel for both ends
	if at_a:
		var move_a := travel_lat * curve.offset_a
		return [center + move_a + travel_lat * half_width, center + move_a - travel_lat * half_width]
	var move_b := travel_lat * curve.offset_b
	return [center + move_b - travel_lat * half_width, center + move_b + travel_lat * half_width]


# @AI:FN <=_collect_node_info ; sidewalk ribbon start cross-section at trim + inset
# @AI:INVARIANT same clip/lateral path as the sweep ribbons, else patch edges gap
# @AI:WHY trim is an argument: cached curves still hold trim 0 from the first pass
static func sidewalk_start(curve: CurveSample, nid: int, trim: float, half_width: float, sw: float, inset: float, sgn: float) -> PackedVector3Array:
	var at_a := nid == curve.a
	var station := trim + inset if at_a else curve.total - trim - inset
	var center := RoadGeometry.point_at_station(curve, station)
	var travel_lat := face_lateral(curve, station)
	# @AI:WHY shift by travel lateral: patch ring corners must equal the shifted ribbon faces
	if at_a:
		var move_a := travel_lat * curve.offset_a
		var side_a := travel_lat * sgn
		return [center + move_a + side_a * half_width, center + move_a + side_a * (half_width + sw)]
	var move_b := travel_lat * curve.offset_b
	var side_b := -travel_lat * sgn
	return [center + move_b + side_b * half_width, center + move_b + side_b * (half_width + sw)]


static func face_lateral(curve: CurveSample, station: float) -> Vector3:
	var direction := RoadGeometry.flat_normalized(RoadCurveFrames.dir_at(curve, station))
	return RoadGeometry.lateral(Vector3.FORWARD if direction.is_zero_approx() else direction)


# @AI:FN <=_collect_node_info ; unit path tangent at the face, pointing away from the node
# @AI:WHY seam Hermite needs the curve direction: arm.dir ignores bending at the trim
static func end_tangent(curve: CurveSample, nid: int, s: float) -> Vector3:
	var at_a := nid == curve.a
	var station := s if at_a else curve.total - s
	var dir := RoadCurveFrames.segment_dir_at(curve, station)
	if at_a:
		return RoadGeometry.flat_normalized(dir)
	return RoadGeometry.flat_normalized(-dir)


# @AI:FN <=_transition_length ; true when both trim-0 faces share centre + opposite tangents
# @AI:WHY angle-only joints used to skip: equal widths still leave a sidewalk wedge gap
static func faces_coincident(ctx: MeshContext, nid: int, start_arm: ArmInfo, end_arm: ArmInfo, curves: Dictionary[int, CurveSample]) -> bool:
	var start_curve: CurveSample = curves.get(start_arm.edge_id)
	var end_curve: CurveSample = curves.get(end_arm.edge_id)
	if start_curve == null or end_curve == null:
		return false
	var start_row := ctx.snap_edge(start_arm.edge_id)
	var end_row := ctx.snap_edge(end_arm.edge_id)
	if start_row == null or end_row == null:
		return false
	var start_s := start_row.get_slide(nid == start_curve.b)
	var end_s := end_row.get_slide(nid == end_curve.b)
	var start_corners := end_corners(start_curve, nid, start_s, start_arm.half_width)
	var end_corners := end_corners(end_curve, nid, end_s, end_arm.half_width)
	var start_mid := (start_corners[0] + start_corners[1]) * 0.5
	var end_mid := (end_corners[0] + end_corners[1]) * 0.5
	if start_mid.distance_to(end_mid) > TRANSITION_EPS:
		return false
	# @AI:INVARIANT both arms point outward: a straight through road gives dot = -1
	return face_tangent_dot(ctx, nid, start_arm, end_arm, curves) <= -1.0 + TRANSITION_PARALLEL_EPS


# @AI:FN <=_faces_coincident, _transition_length ; dot of both outward face tangents, 2.0 = unusable
# @AI:INVARIANT reads trim-0 face dirs: pass 1 runs before arm.tangent exists
static func face_tangent_dot(ctx: MeshContext, nid: int, start_arm: ArmInfo, end_arm: ArmInfo, curves: Dictionary[int, CurveSample]) -> float:
	var start_curve: CurveSample = curves.get(start_arm.edge_id)
	var end_curve: CurveSample = curves.get(end_arm.edge_id)
	if start_curve == null or end_curve == null:
		return 2.0
	var start_row := ctx.snap_edge(start_arm.edge_id)
	var end_row := ctx.snap_edge(end_arm.edge_id)
	if start_row == null or end_row == null:
		return 2.0
	var start_s := start_row.get_slide(nid == start_curve.b)
	var end_s := end_row.get_slide(nid == end_curve.b)
	var start_tan := end_tangent(start_curve, nid, start_s)
	var end_tan := end_tangent(end_curve, nid, end_s)
	if start_tan.length() < RoadGeometry.EPS or end_tan.length() < RoadGeometry.EPS:
		return 2.0
	return start_tan.normalized().dot(end_tan.normalized())


# @AI:FN <=_transition_length ; widths, sidewalks, lane layout and marking forms
# @AI:WHY lane count/width/offset/form all bend the paint: any delta needs a seam
static func arm_attributes_match(ctx: MeshContext, start_arm: ArmInfo, end_arm: ArmInfo) -> bool:
	if absf(start_arm.half_width - end_arm.half_width) > TRANSITION_EPS:
		return false
	if absf(start_arm.sidewalk_left - end_arm.sidewalk_right) > TRANSITION_EPS:
		return false
	if absf(start_arm.sidewalk_right - end_arm.sidewalk_left) > TRANSITION_EPS:
		return false
	var start_edge: RoadEdge = ctx.snap_edge(start_arm.edge_id)
	var end_edge: RoadEdge = ctx.snap_edge(end_arm.edge_id)
	if start_edge == null or end_edge == null:
		return false
	var start_group := start_edge.lane_group
	var end_group := end_edge.lane_group
	if absf(start_group.offset - end_group.offset) > TRANSITION_EPS:
		return false
	if start_group.lanes.size() != end_group.lanes.size():
		return false
	for i in start_group.lanes.size():
		var start_lane := start_group.lanes[i]
		var end_lane := end_group.lanes[i]
		if absf(start_lane.width - end_lane.width) > TRANSITION_EPS:
			return false
		if start_lane.kind != end_lane.kind:
			return false
		if start_lane.forward != end_lane.forward:
			return false
	return start_edge.marking_forms == end_edge.marking_forms and start_edge.marking_patterns == end_edge.marking_patterns


# @AI:FN <=_collect_node_info ; 0 = faces coincide and every attribute agrees
# @AI:WHY widths alone skipped equal-width seams: lane layout, forms and angles differ too
# @AI:INVARIANT any non-zero result is >= TRANSITION_MIN so paint has room to glide
static func transition_length(ctx: MeshContext, nid: int, node: NodeInfo, curves: Dictionary[int, CurveSample]) -> float:
	var start_arm := node.arms[0]
	var end_arm := node.arms[1]
	if arm_attributes_match(ctx, start_arm, end_arm) and faces_coincident(ctx, nid, start_arm, end_arm, curves):
		return 0.0
	var delta := absf(start_arm.half_width - end_arm.half_width)
	delta = maxf(delta, absf(start_arm.sidewalk_left - end_arm.sidewalk_right))
	delta = maxf(delta, absf(start_arm.sidewalk_right - end_arm.sidewalk_left))
	# @AI:WHY manual seams get extra length: one handle swing can need a long graceful band
	var start_edge: RoadEdge = ctx.snap_edge(start_arm.edge_id)
	var end_edge: RoadEdge = ctx.snap_edge(end_arm.edge_id)
	if start_edge != null and end_edge != null and (start_edge.manual_curve or end_edge.manual_curve):
		var dot := face_tangent_dot(ctx, nid, start_arm, end_arm, curves)
		if dot <= 1.0:
			delta = maxf(delta, clampf((1.0 + dot) * 0.5, 0.0, 1.0) * TRANSITION_ANGLE_K)
	return clampf(maxf(delta * TRANSITION_WIDTH_K, TRANSITION_MIN), TRANSITION_MIN, TRANSITION_MAX)


# @AI:VAR constant aliases: every value is defined in context/mesh_context.gd only
const TRANSITION_MIN := MeshContext.TRANSITION_MIN
const TRANSITION_MAX := MeshContext.TRANSITION_MAX
const TRANSITION_WIDTH_K := MeshContext.TRANSITION_WIDTH_K
const TRANSITION_EPS := MeshContext.TRANSITION_EPS
const TRANSITION_ANGLE_K := MeshContext.TRANSITION_ANGLE_K
const TRANSITION_PARALLEL_EPS := MeshContext.TRANSITION_PARALLEL_EPS
