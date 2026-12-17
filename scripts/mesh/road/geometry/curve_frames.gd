class_name RoadCurveFrames

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_curve_frames|deps=road_geometry.gd,curve_sample.gd,curve_util.gd|callers=context/mesh_context.gd,paint/mesh_edge_paint.gd,paint/mesh_marks.gd,paint/mesh_marks.gd,road_mesh_builder.gd|risk=3
#@ai:tags=curve,offset,lateral,dir,end.tangent,pick,distance,height,layer
# @AI:VAR endpoint tangent snap: matches the ribbon endpoint laterals exactly
const END_DIR_TOLERANCE := 0.05


# @AI:FN <=context/mesh_context.gd:pick_edge_at, paint/mesh_marks.gd:pick_marking, paint/mesh_marks.gd:_pick_edge_marking ; XZ footprint distance
# @AI:WHY flatten both sides: an elevated deck must stay pickable, and the cursor point now sits on the deck it aims at
static func distance_to_polyline(point: Vector3, points: PackedVector3Array) -> float:
	var flat_point := RoadGeometry.at_height(point, -point.y)
	var best := INF
	for i in range(points.size() - 1):
		var a := RoadGeometry.at_height(points[i], -points[i].y)
		var b := RoadGeometry.at_height(points[i + 1], -points[i + 1].y)
		best = minf(best, RoadGeometry.distance_to_segment(flat_point, a, b))
	return best


# @AI:FN <=context/mesh_context.gd:pick_edge_at ; XZ distance to one polyline plus the deck height there
# @AI:INVARIANT result.x = flat distance ; result.y = span height at that same flat projection
# @AI:WHY one pass: the layer gate needs exactly the span the distance already walks
static func pick_metrics(point: Vector3, points: PackedVector3Array) -> Vector2:
	var flat_point := RoadGeometry.at_height(point, -point.y)
	var best := INF
	var best_height := point.y
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var ab := b - a
		ab.y = 0.0
		var flat_a := RoadGeometry.at_height(a, -a.y)
		var length_sq := maxf(ab.length_squared(), RoadGeometry.MIN_LENGTH)
		var t := clampf((flat_point - flat_a).dot(ab) / length_sq, 0.0, 1.0)
		var distance := (flat_point - flat_a - ab * t).length()
		if distance < best:
			best = distance
			best_height = lerpf(a.y, b.y, t)
	return Vector2(best, best_height)


# @AI:FN <=context/mesh_context.gd:_offset_points, _build_lane_tint ; <=paint/mesh_edge_paint.gd, paint/mesh_marks.gd paint passes
# @AI:WHY lazy table: a clipped span reuses the curve sample offsets, only the two cut ends are evaluated
static func point_offsets(points: PackedVector3Array, start_s: float, curve: CurveSample) -> PackedFloat64Array:
	var count := points.size()
	var result: PackedFloat64Array = []
	if count == 0:
		return result
	var run := sample_run(curve, points, start_s)
	if run.x < 0 or run.y + run.z < count - 1:
		return _calc_point_offsets(points, start_s, curve)
	var head := run.y
	var matched := run.z
	var table := curve.offset_table()
	result.resize(count)
	result[0] = curve.offset_at(start_s)
	for k in range(1, head + matched):
		result[k] = table[run.x + k - head]
	if head + matched < count:
		var last := count - 1
		var station := curve.station_table()[run.x + matched - 1]
		result[last] = curve.offset_at(station + points[last - 1].distance_to(points[last]))
	return result


# @AI:FN <=point_offsets fallback ; accumulate the span arclength, no table reuse
static func _calc_point_offsets(points: PackedVector3Array, start_s: float, curve: CurveSample) -> PackedFloat64Array:
	var result: PackedFloat64Array = []
	var s := start_s
	for i in points.size():
		if i > 0:
			s += points[i - 1].distance_to(points[i])
		result.append(curve.offset_at(s))
	return result


# @AI:FN <=context/mesh_context.gd:_end_corners, _sidewalk_start ; travel dir at station s, snapped to stored end dirs
# @AI:WHY snap within END_DIR_TOLERANCE: matches the ribbon endpoint laterals exactly
static func dir_at(curve: CurveSample, s: float) -> Vector3:
	if s <= END_DIR_TOLERANCE:
		return curve.start_dir
	if s >= curve.total - END_DIR_TOLERANCE:
		return curve.end_dir
	return segment_dir_at(curve, s)


# @AI:FN <=dir_at, context/mesh_context.gd:_end_tangent ; raw sampled segment dir at station s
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
	if curve.manual and curve.params.size() == points.size():
		var span := curve.cum[i + 1] - curve.cum[i]
		var fraction := clampf((station - curve.cum[i]) / span, 0.0, 1.0) if span > RoadGeometry.MIN_LENGTH else 0.0
		var parameter := RoadGeometry.param_between(curve, i, fraction)
		var derivative := curve.p0.bezier_derivative(curve.ctrl_a, curve.ctrl_b, curve.p3, parameter)
		if not derivative.is_zero_approx():
			return derivative.normalized()
	var dir := points[i + 1] - points[i]
	if dir.length() < RoadGeometry.MIN_LENGTH:
		dir = Vector3.FORWARD
	return dir.normalized()


# @AI:FN <=build_laterals, point_offsets ; longest sample run of points: (sample_start, head, matched)
# @AI:INVARIANT head is 0 or 1 (one interpolated span start); (-1, -1, 0) means no reuse
# @AI:WHY hint narrowed by station: the cut sits next to the sample that holds its station
static func sample_run(curve: CurveSample, points: PackedVector3Array, from_s: float) -> Vector3i:
	var samples := curve.points
	var count := points.size()
	if count == 0 or samples.size() < 2:
		return Vector3i(-1, -1, 0)
	var hint := 0
	if curve.cum.size() == samples.size():
		hint = RoadGeometry.station_index(curve.cum, clampf(from_s, 0.0, curve.total))
	var lo := maxi(hint - 1, 0)
	var hi := mini(hint + 2, samples.size() - 1)
	for head in range(2):
		if head >= count:
			break
		for start in range(lo, hi + 1):
			if samples[start] != points[head]:
				continue
			var matched := 0
			while (
				head + matched < count
				and start + matched < samples.size()
				and samples[start + matched] == points[head + matched]
			):
				matched += 1
			if matched > 0:
				return Vector3i(start, head, matched)
	return Vector3i(-1, -1, 0)


# @AI:FN <=paint/mesh_edge_paint.gd:_build_edge_surface, _build_sidewalk_side, _build_selection_ribbon ; <=paint/mesh_marks.gd:_build_median_strip ; per-point lateral
# @AI:WHY interior points use central difference: calc_tangents already does, endpoints snap to the stored face dirs
# @AI:WHY lazy table: a clipped span only rebuilds its two cut ends, the samples come from the curve
static func build_laterals(points: PackedVector3Array, curve: CurveSample, from_s: float, to_s: float) -> PackedVector3Array:
	var point_count := points.size()
	if point_count < 2:
		return PackedVector3Array()
	var run := sample_run(curve, points, from_s)
	if run.x < 0 or run.y + run.z < point_count - 1:
		return _calc_laterals(points, curve, from_s, to_s)
	var head := run.y
	var matched := run.z
	var table := curve.lateral_table()
	var laterals := PackedVector3Array()
	laterals.resize(point_count)
	for k in matched:
		laterals[head + k] = table[run.x + k]
	if curve.manual:
		laterals[0] = _face_lateral(dir_at(curve, from_s))
		laterals[point_count - 1] = _face_lateral(dir_at(curve, to_s))
	else:
		laterals[0] = _start_lateral(points, curve, from_s)
		laterals[point_count - 1] = _end_lateral(points, curve, to_s)
	# @AI:WHY rings beside a cut: their neighbour is the interpolated end, not a sample
	if not curve.manual and head > 0 and point_count > 2:
		laterals[1] = _chord_lateral(points[2] - points[0])
	if not curve.manual and head + matched < point_count and point_count > 2:
		laterals[point_count - 2] = _chord_lateral(points[point_count - 1] - points[point_count - 3])
	return laterals


# @AI:FN <=build_laterals fallback ; tangents over the clipped span, no table reuse
static func _calc_laterals(points: PackedVector3Array, curve: CurveSample, from_s: float, to_s: float) -> PackedVector3Array:
	var point_count := points.size()
	if curve.manual:
		var laterals := PackedVector3Array()
		var station := from_s
		laterals.append(_face_lateral(dir_at(curve, station)))
		for i in range(1, point_count - 1):
			station += RoadGeometry.flat_distance(points[i - 1], points[i])
			laterals.append(_face_lateral(dir_at(curve, station)))
		laterals.append(_face_lateral(dir_at(curve, to_s)))
		return laterals
	var tangents := CurveUtil.calc_tangents(points)
	if from_s <= END_DIR_TOLERANCE:
		tangents[0] = curve.start_dir
	if to_s >= curve.total - END_DIR_TOLERANCE:
		tangents[point_count - 1] = curve.end_dir
	for i: int in range(point_count):
		if tangents[i].length() < RoadGeometry.MIN_LENGTH:
			tangents[i] = Vector3.FORWARD
	return CurveUtil.calc_sidedirs(tangents)


# @AI:FN <=build_laterals ; span start lateral: face dir when it reaches the face, else chord diff
static func _start_lateral(points: PackedVector3Array, curve: CurveSample, from_s: float) -> Vector3:
	if from_s <= END_DIR_TOLERANCE:
		return _face_lateral(curve.start_dir)
	return _chord_lateral(points[1] - points[0])


# @AI:FN <=build_laterals ; span end lateral: face dir when it reaches the face, else chord diff
static func _end_lateral(points: PackedVector3Array, curve: CurveSample, to_s: float) -> Vector3:
	if to_s >= curve.total - END_DIR_TOLERANCE:
		return _face_lateral(curve.end_dir)
	return _chord_lateral(points[points.size() - 1] - points[points.size() - 2])


# @AI:FN <=_start_lateral, _end_lateral ; stored face dir already is a tangent
static func _face_lateral(dir: Vector3) -> Vector3:
	var tangent := dir
	if tangent.length() < RoadGeometry.MIN_LENGTH:
		tangent = Vector3.FORWARD
	return tangent.cross(Vector3.UP).normalized()


# @AI:FN <=_start_lateral, _end_lateral ; chord dir normalized first, mirrors calc_tangents
static func _chord_lateral(dir: Vector3) -> Vector3:
	var tangent := dir.normalized()
	if tangent.length() < RoadGeometry.MIN_LENGTH:
		tangent = Vector3.FORWARD
	return tangent.cross(Vector3.UP).normalized()
