class_name RoadCurveFrames
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=road_curve_frames|deps=road_geometry.gd,curve_sample.gd|callers=road_mesh_base.gd,paint/road_mesh_edge_paint.gd,paint/road_mesh_median.gd,paint/road_mesh_crosswalk.gd,road_mesh_builder.gd|risk=3
#@ai:tags=curve,offset,lateral,dir,end.tangent,pick,distance
# @AI:VAR endpoint tangent snap: matches the ribbon endpoint laterals exactly
const END_DIR_TOLERANCE := 0.05


# @AI:FN <=road_mesh_base.gd:pick_edge_at, road_mesh_builder.gd:pick_marking, road_mesh_builder.gd:_pick_edge_marking ; XZ footprint distance
# @AI:WHY flatten y: an elevated deck must stay pickable from the plan view
static func distance_to_polyline(point: Vector3, points: PackedVector3Array) -> float:
	var best := INF
	for i in range(points.size() - 1):
		var a := RoadGeometry.at_height(points[i], -points[i].y)
		var b := RoadGeometry.at_height(points[i + 1], -points[i + 1].y)
		best = minf(best, RoadGeometry.distance_to_segment(point, a, b))
	return best


# @AI:FN <=road_mesh_base.gd:_offset_points, _build_lane_tint ; <=paint/road_mesh_edge_paint.gd, paint/road_mesh_median.gd paint passes
static func point_offsets(points: PackedVector3Array, start_s: float, curve: CurveSample) -> PackedFloat64Array:
	var result: PackedFloat64Array = []
	var s := start_s
	for i in points.size():
		if i > 0:
			s += points[i - 1].distance_to(points[i])
		result.append(curve.offset_at(s))
	return result


# @AI:FN <=road_mesh_base.gd:_end_corners, _sidewalk_start ; travel dir at station s, snapped to stored end dirs
# @AI:WHY snap within END_DIR_TOLERANCE: matches the ribbon endpoint laterals exactly
static func dir_at(curve: CurveSample, s: float) -> Vector3:
	if s <= END_DIR_TOLERANCE:
		return curve.start_dir
	if s >= curve.total - END_DIR_TOLERANCE:
		return curve.end_dir
	return segment_dir_at(curve, s)


# @AI:FN <=dir_at, road_mesh_base.gd:_end_tangent ; raw sampled segment dir at station s
static func segment_dir_at(curve: CurveSample, s: float) -> Vector3:
	var points := curve.points
	if points.size() < 2:
		return curve.start_dir
	var station := clampf(s, 0.0, curve.total)
	if curve.cum.size() != points.size():
		var clipped := RoadGeometry.clip_polyline(points, station, curve.total)
		if clipped.size() < 2:
			return curve.end_dir
		return (clipped[1] - clipped[0]).normalized()
	var i := RoadGeometry.station_index(curve.cum, station)
	if i >= points.size() - 1:
		i = points.size() - 2
	var dir := points[i + 1] - points[i]
	if dir.length() < RoadGeometry.MIN_LENGTH:
		dir = Vector3.FORWARD
	return dir.normalized()


# @AI:FN <=paint/road_mesh_edge_paint.gd:_build_edge_surface, _build_sidewalk_side, _build_selection_ribbon ; <=paint/road_mesh_median.gd:_build_median_strip ; per-point lateral
# @AI:WHY interior points use central difference: smooths Bezier sampling noise
static func build_laterals(points: PackedVector3Array, curve: CurveSample, from_s: float, to_s: float) -> PackedVector3Array:
	var laterals: PackedVector3Array = []
	for i in points.size():
		var dir: Vector3
		if i == 0:
			if from_s <= END_DIR_TOLERANCE:
				dir = curve.start_dir
			else:
				dir = points[1] - points[0]
		elif i == points.size() - 1:
			if to_s >= curve.total - END_DIR_TOLERANCE:
				dir = curve.end_dir
			else:
				dir = points[i] - points[i - 1]
		else:
			dir = points[i + 1] - points[i - 1]
		if dir.length() < RoadGeometry.MIN_LENGTH:
			dir = Vector3.FORWARD
		laterals.append(RoadGeometry.lateral(dir.normalized()))
	return laterals
