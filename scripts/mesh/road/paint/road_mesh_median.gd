class_name RoadMeshMedian
extends RoadMeshEdgePaint

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_paint_median|extends=road_mesh_edge_paint.gd|deps=road_mesh_edge_paint.gd,arm_info.gd,curve_sample.gd,surface_builder.gd,math_util.gd|next=road_mesh_transition_paint.gd|risk=5
#@ai:tags=mesh,median,strip,rail,transition.median,run.pairing,cap


# @AI:BLOCK tags=median,strip,rail
# @AI:FN <=_task_edge ; raised strips for every median lane, one builder per kind
# @AI:INVARIANT strip bands follow the lane layout, clamped inside the asphalt like paint
func _build_edge_median(edge: RoadEdge, curve: CurveSample, green: SurfaceBuilder, rail: SurfaceBuilder) -> void:
	var span := _marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SPAN:
		return
	var lane_group := edge.lane_group
	var cursor := -lane_group.total_width() * 0.5 + lane_group.offset
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		if Lane.is_median(lane.kind):
			var target := green
			if lane.kind == Lane.Kind.MEDIAN_RAIL:
				target = rail
			# @AI:WHY median follows its own two edge lines: each side resolves separately
			var retreat_a := maxf(_boundary_trim(edge, lane_index, true), _boundary_trim(edge, lane_index + 1, true))
			var retreat_b := maxf(_boundary_trim(edge, lane_index, false), _boundary_trim(edge, lane_index + 1, false))
			# @AI:WHY own retreat on top: the min rule of _boundary_trim may swallow it
			retreat_a = maxf(retreat_a, _lane_end_trim(edge, lane_index, true))
			retreat_b = maxf(retreat_b, _lane_end_trim(edge, lane_index, false))
			var strip_a := span.x + retreat_a
			var strip_b := maxf(strip_a, span.y - retreat_b)
			_build_median_strip(curve, Vector2(strip_a, strip_b), cursor, cursor + lane.width, lane.kind, target)
		cursor += lane.width


# @AI:BLOCK tags=transition.median,median.run,strip.points,pairing
# @AI:FN <=_build_transition ; joins both faces' median runs across a deg-2 seam
# @AI:INVARIANT run fractions use the arm frame of _add_slot_specs: b-end arms mirror it
# @AI:WHY one face without medians tapers to a point instead of a floating stub
func _build_transition_median(nid: int, start_arm: ArmInfo, end_arm: ArmInfo, left_points: PackedVector3Array, right_points: PackedVector3Array, green: SurfaceBuilder, rail: SurfaceBuilder) -> void:
	if graph == null or not _snap_transition_median(nid):
		return
	if left_points.size() < 2 or right_points.size() < 2:
		return
	var start_runs := _arm_median_runs(start_arm, -1.0)
	var end_runs := _arm_median_runs(end_arm, 1.0)
	if start_runs.is_empty() and end_runs.is_empty():
		return
	for band in _pair_median_runs(start_runs, end_runs, _snap_transition_median_pairs(nid)):
		var builder := rail if int(band["kind"]) == Lane.Kind.MEDIAN_RAIL else green
		_build_median_band(
			left_points, right_points,
			float(band["lo0"]), float(band["hi0"]), float(band["lo1"]), float(band["hi1"]),
			int(band["kind"]), builder)


# @AI:FN <=_build_transition_median ; one face-fraction run per median lane
# @AI:INVARIANT same lane frame as _build_edge_median: offset + accumulated lane widths
func _arm_median_runs(arm: ArmInfo, band_sign: float) -> Array[Dictionary]:
	var runs: Array[Dictionary] = []
	if graph == null or arm.half_width <= RoadGeometry.EPS:
		return runs
	var edge: RoadEdge = _snap_edge(arm.edge_id)
	if edge == null:
		return runs
	var lane_group := edge.lane_group
	var lanes := lane_group.lanes
	var cursor := -lane_group.total_width() * 0.5 + lane_group.offset
	for lane_index in lanes.size():
		var lane := lanes[lane_index]
		var lo := cursor
		var hi := cursor + lane.width
		cursor = hi
		if not Lane.is_median(lane.kind):
			continue
		var f_lo := band_sign * (lo if arm.at_a else -lo) / arm.half_width
		var f_hi := band_sign * (hi if arm.at_a else -hi) / arm.half_width
		var run_lo := minf(f_lo, f_hi)
		var run_hi := maxf(f_lo, f_hi)
		# @AI:WHY metre compare: the run span is a half-width ratio, a 0.25 m rail is only ~0.036
		if (run_hi - run_lo) * arm.half_width < MIN_MEDIAN_WIDTH:
			continue
		runs.append({
			"lo": run_lo, "hi": run_hi, "kind": lane.kind,
			"edge": arm.edge_id, "lane": lane_index,
		})
	return runs


# @AI:FN <=_build_transition_median ; manual links first, nearest-centre auto for the rest
# @AI:WHY manual rows carry edge+lane identity: widths and centres drift, the lane itself does not
# @AI:WHY drop an extra run when the far face has other medians: two strips would overlap
func _pair_median_runs(start_runs: Array[Dictionary], end_runs: Array[Dictionary], manual: Array) -> Array[Dictionary]:
	var bands: Array[Dictionary] = []
	var taken_start: Dictionary[int, bool] = {}
	var taken_end: Dictionary[int, bool] = {}
	_apply_manual_runs(start_runs, end_runs, manual, bands, taken_start, taken_end)
	var free_start: Array[Dictionary] = []
	var free_end: Array[Dictionary] = []
	for i in start_runs.size():
		if not taken_start.has(i):
			free_start.append(start_runs[i])
	for j in end_runs.size():
		if not taken_end.has(j):
			free_end.append(end_runs[j])
	if free_end.is_empty():
		for run in free_start:
			var centre := _run_centre(run)
			bands.append(_median_band_row(float(run["lo"]), float(run["hi"]), centre, centre, int(run["kind"])))
		return bands
	if free_start.is_empty():
		for run in free_end:
			var centre := _run_centre(run)
			bands.append(_median_band_row(centre, centre, float(run["lo"]), float(run["hi"]), int(run["kind"])))
		return bands
	var used_end: Dictionary[int, bool] = {}
	for run in free_start:
		var best := -1
		var best_delta := INF
		for j in free_end.size():
			if used_end.has(j):
				continue
			var other := free_end[j]
			var delta := absf(_run_centre(run) - _run_centre(other))
			# @AI:WHY kind bonus: a green run must prefer a green partner over a closer rail
			if int(other["kind"]) == int(run["kind"]):
				delta -= TRANSITION_MARK_MATCH
			if delta < best_delta:
				best_delta = delta
				best = j
		if best < 0:
			continue
		used_end[best] = true
		var far := free_end[best]
		bands.append(_median_band_row(
			float(run["lo"]), float(run["hi"]), float(far["lo"]), float(far["hi"]), _band_kind(run, far)))
	return bands


# @AI:FN <=_pair_median_runs ; consume the per node manual rows of graph.transition_median_pairs
# @AI:INVARIANT row = [edge_a, lane_a, edge_b, lane_b]; lane_b < 0 means that run stays unjoined
func _apply_manual_runs(start_runs: Array[Dictionary], end_runs: Array[Dictionary], manual: Array, bands: Array[Dictionary], taken_start: Dictionary[int, bool], taken_end: Dictionary[int, bool]) -> void:
	for entry in manual:
		if not entry is PackedInt32Array or entry.size() < 4:
			continue
		var edge_a := int(entry[0])
		var lane_a := int(entry[1])
		var edge_b := int(entry[2])
		var lane_b := int(entry[3])
		var start_index := _run_index(start_runs, edge_a, lane_a)
		if lane_b < 0 or edge_b < 0:
			if start_index >= 0:
				taken_start[start_index] = true
			else:
				var skip_index := _run_index(end_runs, edge_a, lane_a)
				if skip_index >= 0:
					taken_end[skip_index] = true
			continue
		var end_index := _run_index(end_runs, edge_b, lane_b)
		# @AI:WHY reversed lookup: the stored pair may start on the end face
		if start_index < 0 or end_index < 0:
			start_index = _run_index(start_runs, edge_b, lane_b)
			end_index = _run_index(end_runs, edge_a, lane_a)
		if start_index < 0 or end_index < 0:
			continue
		if taken_start.has(start_index) or taken_end.has(end_index):
			continue
		taken_start[start_index] = true
		taken_end[end_index] = true
		var first := start_runs[start_index]
		var second := end_runs[end_index]
		bands.append(_median_band_row(
			float(first["lo"]), float(first["hi"]), float(second["lo"]), float(second["hi"]), _band_kind(first, second)))


# @AI:FN <=_apply_manual_runs ; index of the run stored for one edge-lane pair, -1 = absent
func _run_index(runs: Array[Dictionary], edge: int, lane: int) -> int:
	for i in runs.size():
		if int(runs[i]["edge"]) == edge and int(runs[i]["lane"]) == lane:
			return i
	return -1


# @AI:FN <=_pair_median_runs, _apply_manual_runs ; shared profile of one band
# @AI:WHY wider side wins: a rail meeting green keeps the heavier profile
func _band_kind(near: Dictionary, far: Dictionary) -> int:
	var kind := int(near["kind"])
	if int(far["kind"]) == kind:
		return kind
	return int(far["kind"]) if _run_width(far) > _run_width(near) else kind


# @AI:FN <=_pair_median_runs ; flat band record: both faces plus the shared kind
func _median_band_row(lo0: float, hi0: float, lo1: float, hi1: float, kind: int) -> Dictionary:
	return {"lo0": lo0, "hi0": hi0, "lo1": lo1, "hi1": hi1, "kind": kind}


# @AI:FN <=_pair_median_runs ; mid fraction of one run
func _run_centre(run: Dictionary) -> float:
	return (float(run["lo"]) + float(run["hi"])) * 0.5


# @AI:FN <=_pair_median_runs ; face fraction width of one run
func _run_width(run: Dictionary) -> float:
	return absf(float(run["hi"]) - float(run["lo"]))


# @AI:FN <=_build_transition_median ; strip between two face fraction pairs
# @AI:WHY smoothstep: a linear width ramp kinks at both faces
func _build_median_band(left_points: PackedVector3Array, right_points: PackedVector3Array, lo0: float, hi0: float, lo1: float, hi1: float, kind: int, builder: SurfaceBuilder) -> void:
	var count := mini(left_points.size(), right_points.size())
	if count < 2:
		return
	var lo_points: PackedVector3Array = []
	var hi_points: PackedVector3Array = []
	for i in count:
		var t := MathUtil.smoothstep01(float(i) / float(count - 1))
		var lo_f := lerpf(lo0, lo1, t)
		var hi_f := lerpf(hi0, hi1, t)
		# @AI:WHY same mapping as _transition_band_points: f spans -1..1 across the band
		lo_points.append(left_points[i].lerp(right_points[i], (1.0 - lo_f) * 0.5))
		hi_points.append(left_points[i].lerp(right_points[i], (1.0 - hi_f) * 0.5))
	# @AI:WHY no caps: the edge strips cap the same face planes, a second cap would z-fight
	_build_median_strip_points(lo_points, hi_points, kind, builder, false)


# @AI:FN <=_build_edge_median ; one strip between two lane-frame offsets
func _build_median_strip(curve: CurveSample, span: Vector2, from_offset: float, to_offset: float, kind: int, builder: SurfaceBuilder) -> void:
	var limit := curve.half_width - EDGE_LINE_INSET
	var lo := clampf(from_offset, -limit, limit)
	var hi := clampf(to_offset, -limit, limit)
	if hi - lo < MIN_MEDIAN_WIDTH:
		return
	var points := RoadGeometry.clip_curve(curve, span.x, span.y)
	if points.size() < 2:
		return
	var point_offsets := RoadCurveFrames.point_offsets(points, span.x, curve)
	var laterals := RoadCurveFrames.build_laterals(points, curve, span.x, span.y)
	var lo_points: PackedVector3Array = []
	var hi_points: PackedVector3Array = []
	for i in points.size():
		lo_points.append(points[i] + laterals[i] * (point_offsets[i] + lo))
		hi_points.append(points[i] + laterals[i] * (point_offsets[i] + hi))
	_build_median_strip_points(lo_points, hi_points, kind, builder, true)


# @AI:FN <=_build_median_strip, _build_median_band ; strip between two boundary polylines
# @AI:INVARIANT lo_points is the right boundary, hi_points the left one of the strip
# @AI:WHY shared body: edge strips and transition bands must loft identically
func _build_median_strip_points(lo_points: PackedVector3Array, hi_points: PackedVector3Array, kind: int, builder: SurfaceBuilder, caps: bool) -> void:
	var count := mini(lo_points.size(), hi_points.size())
	if count < 2:
		return
	var height := _median_height(kind)
	var rail := kind == Lane.Kind.MEDIAN_RAIL
	var lateral := Vector3.RIGHT
	for i in range(count - 1):
		var a_lo := lo_points[i]
		var a_hi := hi_points[i]
		var b_lo := lo_points[i + 1]
		var b_hi := hi_points[i + 1]
		var across := a_hi - a_lo
		if across.length() >= RoadGeometry.EPS:
			lateral = across.normalized()
		if rail:
			# @AI:WHY skip: a tapered tail has no rail line left to draw
			if a_hi.distance_to(a_lo) < MIN_MEDIAN_WIDTH:
				continue
			_add_median_rail(builder, a_lo, a_hi, b_lo, b_hi, lateral, i % MEDIAN_RAIL_POST_STEP == 0)
			continue
		builder.add_quad(
			RoadGeometry.at_height(a_lo, height), RoadGeometry.at_height(b_lo, height),
			RoadGeometry.at_height(b_hi, height), RoadGeometry.at_height(a_hi, height), UP)
		builder.add_wall(RoadGeometry.at_height(a_lo, 0.0), RoadGeometry.at_height(b_lo, 0.0), height, -lateral)
		builder.add_wall(RoadGeometry.at_height(a_hi, 0.0), RoadGeometry.at_height(b_hi, 0.0), height, lateral)
	# @AI:WHY end caps: an open tube would show the asphalt through the strip ends
	if rail or not caps:
		return
	var last := count - 1
	var travel := lo_points[1] - lo_points[0]
	if travel.length() >= RoadGeometry.EPS:
		_add_median_cap(builder, lo_points[0], hi_points[0], height, -travel.normalized())
	travel = lo_points[last] - lo_points[last - 1]
	if travel.length() >= RoadGeometry.EPS:
		_add_median_cap(builder, lo_points[last], hi_points[last], height, travel.normalized())


# @AI:FN <=_build_median_strip ; two horizontal rail bands plus an optional post
func _add_median_rail(builder: SurfaceBuilder, a_lo: Vector3, a_hi: Vector3, b_lo: Vector3, b_hi: Vector3, lateral: Vector3, post: bool) -> void:
	_add_vertical_band(builder, a_lo, b_lo, MEDIAN_RAIL_LOWER, MEDIAN_RAIL_UPPER, -lateral)
	_add_vertical_band(builder, a_hi, b_hi, MEDIAN_RAIL_LOWER, MEDIAN_RAIL_UPPER, lateral)
	if not post:
		return
	var dir := RoadGeometry.travel_from_lateral(lateral)
	builder.add_quad(
		RoadGeometry.at_height(a_lo, 0.0), RoadGeometry.at_height(a_hi, 0.0),
		RoadGeometry.at_height(a_hi, MEDIAN_RAIL_HEIGHT), RoadGeometry.at_height(a_lo, MEDIAN_RAIL_HEIGHT), dir)


# @AI:FN <=_add_median_rail, _add_median_cap ; vertical band between two heights
func _add_vertical_band(builder: SurfaceBuilder, p0: Vector3, p1: Vector3, bottom: float, top: float, normal: Vector3) -> void:
	builder.add_quad(
		RoadGeometry.at_height(p0, bottom), RoadGeometry.at_height(p1, bottom),
		RoadGeometry.at_height(p1, top), RoadGeometry.at_height(p0, top), normal)


# @AI:FN <=_build_median_strip_points ends ; one end cap so green strips read solid
func _add_median_cap(builder: SurfaceBuilder, lo_point: Vector3, hi_point: Vector3, height: float, normal: Vector3) -> void:
	builder.add_quad(
		RoadGeometry.at_height(lo_point, 0.0), RoadGeometry.at_height(hi_point, 0.0),
		RoadGeometry.at_height(hi_point, height), RoadGeometry.at_height(lo_point, height), normal)


# @AI:FN <=_build_median_strip ; strip height per median kind
func _median_height(kind: int) -> float:
	if kind == Lane.Kind.MEDIAN_RAIL:
		return MEDIAN_RAIL_HEIGHT
	return MEDIAN_GREEN_HEIGHT
