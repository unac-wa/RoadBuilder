class_name RoadMeshMarkings
extends RoadMeshBase

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_part2_paint|extends=road_mesh_base.gd|deps=road_mesh_base.gd,marking_row.gd,slot_geometry.gd,seam_spec.gd,edge_paint_context.gd,curve_sample.gd,node_info.gd,surface_builder.gd|next=road_mesh_junction.gd|risk=5
#@ai:split=part2/4|next=road_mesh_junction.gd
#@ai:tags=mesh,edge.sweep,sidewalk,selection,marking,stop.line,transition.marking,seam,anchor,crosswalk,traffic,custom.line,paint.cache,direction.arrow
# @AI:INVARIANT layer heights + mesh layer vars live in road_mesh_base.gd (part 1)
# @AI:INVARIANT paint order: MARK_Y > TINT_Y > ROAD_Y, set once in part 1

# @AI:VAR direction arrow base units in centimetres: docs/arrows.md figure 42, scaled by length / 3 m
const ARROW_BASE_WIDTH := 0.15
const ARROW_HEAD_RATIO := 3.0
# @AI:VAR arrow tip gap behind the stop-line band: the first group sits clear of the zebra
const ARROW_GAP := 2.0
const ARROW_END_PAD := 1.0
const ARROW_TOTAL_LENGTH := 300.0
const ARROW_STEM_HEIGHT := 180.0
const ARROW_BEND_OFFSET := 30.0
const ARROW_BEND_HEIGHT := 210.0
const ARROW_APEX_OFFSET := 120.0
const ARROW_LOOP_RADIUS := 37.5
const ARROW_LOOP_STEPS := 12
const ARROW_UTURN_STEM := 120.0
const ARROW_UTURN_DROP := 100.0
const ARROW_UTURN_HEAD := 100.0
const ARROW_CENTIMETRE := 0.01



# @AI:BLOCK tags=edge,sweep,sidewalk,selection
# @AI:FN <=rebuild per edge ; asphalt ribbon +/-hw, then independent left/right sidewalks
# @AI:INVARIANT asphalt sweeps [trim-1.2, total-trim+1.2]; sidewalks sweep exact trims
# @AI:WHY sidewalk walls only at outer edges + dead ends: junction corners get patches
func _build_edge_surface(eid: int, curve: CurveSample, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder) -> void:
	var edge := _snap_edge(eid)
	if edge == null:
		return
	var half_width := curve.half_width
	var jitter := float((eid * EDGE_JITTER_STRIDE) % EDGE_JITTER_MOD) * EDGE_JITTER_STEP
	var road_y := ROAD_Y + jitter
	#@!begin critical (reason=asphalt_overlap_hides_junction_seam)
	var trim_a := maxf(0.0, curve.trim_a - ASPHALT_END_OVERLAY)
	var trim_b := maxf(0.0, curve.trim_b - ASPHALT_END_OVERLAY)
	var asphalt_points := RoadGeometry.clip_curve(curve, trim_a, curve.total - trim_b)
	if asphalt_points.size() >= 2:
		var laterals := RoadCurveFrames.build_laterals(asphalt_points, curve, trim_a, curve.total - trim_b)
		var offsets := RoadCurveFrames.point_offsets(asphalt_points, trim_a, curve)
		for i in range(asphalt_points.size() - 1):
			var a := asphalt_points[i]
			var b := asphalt_points[i + 1]
			var la := laterals[i]
			var lb := laterals[i + 1]
			var oa := offsets[i]
			var ob := offsets[i + 1]
			asphalt.add_quad(
				RoadGeometry.at_height(a + la * (oa - half_width), road_y),
				RoadGeometry.at_height(b + lb * (ob - half_width), road_y),
				RoadGeometry.at_height(b + lb * (ob + half_width), road_y),
				RoadGeometry.at_height(a + la * (oa + half_width), road_y), UP)
	#@!end critical
	# @AI:WHY both sidewalks empty => skip wall work entirely (lane-only visual)
	if edge.sidewalk_left <= MIN_SIDEWALK and edge.sidewalk_right <= MIN_SIDEWALK:
		return
	_build_sidewalk_side(curve, sidewalk, 1.0, edge.sidewalk_left)
	_build_sidewalk_side(curve, sidewalk, -1.0, edge.sidewalk_right)


# @AI:FN <=_build_edge_surface twice (left/right) ; one sidewalk ribbon + walls + caps
# @AI:WHY inset per side: corner patch owns the pocket square, ribbon starts past it
func _build_sidewalk_side(curve: CurveSample, sidewalk: SurfaceBuilder, sign: float, sw_width: float) -> void:
	if sw_width <= MIN_SIDEWALK:
		return
	var from_inset := curve.inset_left_a if sign > 0.0 else curve.inset_right_a
	var to_inset := curve.inset_left_b if sign > 0.0 else curve.inset_right_b
	var from_s := curve.trim_a + from_inset
	var to_s := curve.total - curve.trim_b - to_inset
	if to_s - from_s < MIN_SIDEWALK_SPAN:
		return
	var points := RoadGeometry.clip_curve(curve, from_s, to_s)
	if points.size() < 2:
		return
	var laterals := RoadCurveFrames.build_laterals(points, curve, from_s, to_s)
	var offsets := RoadCurveFrames.point_offsets(points, from_s, curve)
	var half_width := curve.half_width
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var la := laterals[i]
		var lb := laterals[i + 1]
		var oa := offsets[i]
		var ob := offsets[i + 1]
		var inner0 := a + la * (oa + half_width * sign)
		var inner1 := b + lb * (ob + half_width * sign)
		var outer0 := a + la * (oa + (half_width + sw_width) * sign)
		var outer1 := b + lb * (ob + (half_width + sw_width) * sign)
		sidewalk.add_quad(
			RoadGeometry.at_height(inner0, CURB_HEIGHT), RoadGeometry.at_height(inner1, CURB_HEIGHT),
			RoadGeometry.at_height(outer1, CURB_HEIGHT), RoadGeometry.at_height(outer0, CURB_HEIGHT), UP)
		sidewalk.add_wall(RoadGeometry.at_height(inner0, 0.0), RoadGeometry.at_height(inner1, 0.0), CURB_HEIGHT, -la * sign)
		sidewalk.add_wall(RoadGeometry.at_height(outer0, 0.0), RoadGeometry.at_height(outer1, 0.0), CURB_HEIGHT, la * sign)
	# @AI:WHY dead-end caps: degree<=1 has no junction patch, the ribbon would float open
	if _snap_degree(curve.a) <= 1:
		var lat0 := laterals[0]
		var start := points[0]
		var s0 := offsets[0]
		var inner_start := start + lat0 * (s0 + half_width * sign)
		var outer_start := start + lat0 * (s0 + (half_width + sw_width) * sign)
		var dir0 := RoadGeometry.travel_from_lateral(lat0)
		sidewalk.add_wall(
			RoadGeometry.at_height(inner_start, 0.0), RoadGeometry.at_height(outer_start, 0.0),
			CURB_HEIGHT, -dir0)
	if _snap_degree(curve.b) <= 1:
		var lat1 := laterals[laterals.size() - 1]
		var finish := points[points.size() - 1]
		var s1 := offsets[offsets.size() - 1]
		var inner_end := finish + lat1 * (s1 + half_width * sign)
		var outer_end := finish + lat1 * (s1 + (half_width + sw_width) * sign)
		var dir1 := RoadGeometry.travel_from_lateral(lat1)
		sidewalk.add_wall(
			RoadGeometry.at_height(inner_end, 0.0), RoadGeometry.at_height(outer_end, 0.0),
			CURB_HEIGHT, dir1)


# @AI:FN <=road_mesh_builder._flush_selection when selected_edge valid ; translucent ribbon inset from trims
# @AI:WHY lift above MARK_Y: selection must read over paint and crosswalks
func _build_selection_ribbon(curve: CurveSample, selection: SurfaceBuilder) -> void:
	var from_s := curve.trim_a + SELECTION_INSET
	var to_s := curve.total - curve.trim_b - SELECTION_INSET
	var clipped := RoadGeometry.clip_curve(curve, from_s, to_s)
	if clipped.size() < 2:
		return
	var half_width := curve.half_width * SELECTION_WIDTH_RATIO
	var laterals := RoadCurveFrames.build_laterals(clipped, curve, from_s, to_s)
	var offsets := RoadCurveFrames.point_offsets(clipped, from_s, curve)
	for i in range(clipped.size() - 1):
		var a := clipped[i]
		var b := clipped[i + 1]
		var la := laterals[i]
		var lb := laterals[i + 1]
		var oa := offsets[i]
		var ob := offsets[i + 1]
		selection.add_quad(
			RoadGeometry.at_height(a + la * (oa - half_width), SELECTION_LIFT),
			RoadGeometry.at_height(b + lb * (ob - half_width), SELECTION_LIFT),
			RoadGeometry.at_height(b + lb * (ob + half_width), SELECTION_LIFT),
			RoadGeometry.at_height(a + la * (oa + half_width), SELECTION_LIFT), UP)



# @AI:BLOCK tags=marking,edge,stop.line,lane.tint
# @AI:FN <=rebuild per edge ; boundaries, edge lines, stop lines, bus/bike tints
# @AI:INVARIANT degree-2 pads=0; curb lines ignore lane_offset
# @AI:WHY one EdgePaintContext keeps the long paint signatures short and typed
func _build_edge_markings(eid: int, curve: CurveSample, info: Dictionary[int, NodeInfo], white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, bus: SurfaceBuilder, bike: SurfaceBuilder) -> void:
	var edge := _snap_edge(eid)
	if edge == null:
		return
	var a_deg := _snap_degree(curve.a)
	var b_deg := _snap_degree(curve.b)
	var span := _marking_span(curve, edge)
	var s0 := span.x
	var s1 := span.y
	if s1 - s0 < MIN_MARKING_SPAN:
		return
	var half_width := curve.half_width
	var lane_group := edge.lane_group
	var lane_total := lane_group.total_width()
	var lane_offset := lane_group.offset
	var ctx := EdgePaintContext.new()
	ctx.edge = edge
	ctx.curve = curve
	ctx.white = white
	ctx.yellow = yellow
	ctx.orange = orange
	ctx.s0 = s0
	ctx.s1 = s1
	ctx.a_deg = a_deg
	ctx.b_deg = b_deg
	ctx.solid_len = edge.stop_solid
	ctx.seam_a = _seam_has_transition(info, curve.a)
	ctx.seam_b = _seam_has_transition(info, curve.b)
	# @AI:VAR interior boundaries: AUTO follows _auto_boundary (direction + lane kinds)
	var cursor := -lane_total * 0.5
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		if lane_index > 0:
			var boundary := cursor + lane_offset
			if absf(boundary) + BOUNDARY_HALF_WIDTH <= half_width - EDGE_LINE_INSET:
				# @AI:WHY setback pockets: a receded lane drags its two boundaries back with it
				var auto := _auto_boundary(edge, lane_index)
				_paint_marking(ctx, lane_index, boundary + _median_line_shift(lane_group.lanes, lane_index), LINE_WIDTH, auto.x, auto.y, auto.z,
					_boundary_approach(edge, lane_index, false),
					_boundary_approach(edge, lane_index, true), true,
					_boundary_trim(edge, lane_index, true), _boundary_trim(edge, lane_index, false))
		cursor += lane.width
	# @AI:WHY layout edge lines: skip when coincident with the road edge to avoid double paint
	var layout_left := lane_total * 0.5 + lane_offset
	var layout_right := -lane_total * 0.5 + lane_offset
	var last_lane := lane_group.lanes.size() - 1
	# @AI:WHY group edge lines border the bike strip: same direction, so the shallower retreat wins
	var has_bike_l := BikeLaneCalculator.left_width(edge.width, lane_total, lane_offset) > BikeLaneCalculator.MIN_BIKE_WIDTH
	var has_bike_r := BikeLaneCalculator.right_width(edge.width, lane_total, lane_offset) > BikeLaneCalculator.MIN_BIKE_WIDTH
	var trim_la := _lane_end_trim(edge, last_lane, true)
	var trim_lb := _lane_end_trim(edge, last_lane, false)
	if has_bike_l:
		trim_la = minf(trim_la, _bike_end_trim(edge, true, true))
		trim_lb = minf(trim_lb, _bike_end_trim(edge, true, false))
	var trim_ra := _lane_end_trim(edge, 0, true)
	var trim_rb := _lane_end_trim(edge, 0, false)
	if has_bike_r:
		trim_ra = minf(trim_ra, _bike_end_trim(edge, false, true))
		trim_rb = minf(trim_rb, _bike_end_trim(edge, false, false))
	if absf(layout_left) < half_width - EDGE_LINE_MIN_CLEAR:
		_paint_marking(ctx, RoadEdge.SLOT_LANE_LEFT, layout_left, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE, false, false, false, trim_la, trim_lb)
	if absf(layout_right) < half_width - EDGE_LINE_MIN_CLEAR:
		_paint_marking(ctx, RoadEdge.SLOT_LANE_RIGHT, layout_right, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE, false, false, false, trim_ra, trim_rb)
	var edge_offset := half_width - EDGE_LINE_INSET
	if edge_offset > MIN_EDGE_OFFSET:
		_paint_marking(ctx, RoadEdge.SLOT_CURB_LEFT, edge_offset, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE, false, false, false)
		_paint_marking(ctx, RoadEdge.SLOT_CURB_RIGHT, -edge_offset, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE, false, false, false)
	# @AI:VAR special lane tints: bus red, bike green; motor and median skipped
	cursor = -lane_total * 0.5 + lane_offset
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		if Lane.is_median(lane.kind):
			cursor += lane.width
			continue
		if lane.kind != Lane.Kind.MOTOR:
			var target := bus if lane.kind == Lane.Kind.BUS else bike
			var lane_start := clampf(cursor, -half_width + LANE_TINT_CLAMP, half_width - LANE_TINT_CLAMP)
			var lane_end := clampf(cursor + lane.width, -half_width + LANE_TINT_CLAMP, half_width - LANE_TINT_CLAMP)
			if lane_end - lane_start >= MIN_TINT_WIDTH:
				var tint_s0 := s0 + _lane_end_trim(edge, lane_index, true)
				var tint_s1 := maxf(tint_s0, s1 - _lane_end_trim(edge, lane_index, false))
				_build_lane_tint(lane_start, lane_end, tint_s0, tint_s1, curve, target)
		cursor += lane.width
	_build_stop_lines(curve, ctx)
	_build_direction_arrows(curve, ctx, lane_group, s0, s1)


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
			var strip_a := span.x + maxf(_boundary_trim(edge, lane_index, true), _boundary_trim(edge, lane_index + 1, true))
			var strip_b := maxf(strip_a, span.y - maxf(_boundary_trim(edge, lane_index, false), _boundary_trim(edge, lane_index + 1, false)))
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
		var t := _smoothstep(float(i) / float(count - 1))
		var lo_f := lerpf(lo0, lo1, t)
		var hi_f := lerpf(hi0, hi1, t)
		# @AI:WHY same mapping as _transition_band_points: f spans -1..1 across the band
		lo_points.append(left_points[i].lerp(right_points[i], (1.0 - lo_f) * 0.5))
		hi_points.append(left_points[i].lerp(right_points[i], (1.0 - hi_f) * 0.5))
	# @AI:WHY no caps: the edge strips cap the same face planes, a second cap would z-fight
	_build_median_strip_points(lo_points, hi_points, kind, builder, false)


# @AI:FN <=_build_edge_markings, _build_edge_median, main_ui HUD ; effective retreat at one end
# @AI:INVARIANT forward lanes stop at the a end, reverse lanes at the b end, so the other end is 0
func _lane_end_trim(edge: RoadEdge, index: int, at_a: bool) -> float:
	var lanes := edge.lane_group.lanes
	if index < 0 or index >= lanes.size():
		return 0.0
	var lane := lanes[index]
	if not Lane.is_median(lane.kind):
		return lane.setback if lane.forward == at_a else 0.0
	# @AI:WHY walk across the whole median run: a wide strip still belongs to both road sides
	var trim := 0.0
	var i := index - 1
	while i >= 0:
		if not Lane.is_median(lanes[i].kind):
			trim = maxf(trim, _lane_end_trim(edge, i, at_a))
			break
		i -= 1
	var j := index + 1
	while j < lanes.size():
		if not Lane.is_median(lanes[j].kind):
			trim = maxf(trim, _lane_end_trim(edge, j, at_a))
			break
		j += 1
	return trim


# @AI:FN <=_build_edge_markings ; boundary retreat: same direction keeps the shallower, opposite the deeper
# @AI:WHY median edges look across the whole strip: both side lines resolve on their own road lanes
func _boundary_trim(edge: RoadEdge, slot: int, at_a: bool) -> float:
	var lanes := edge.lane_group.lanes
	if slot <= 0 or slot >= lanes.size():
		return 0.0
	var trim_left := _lane_end_trim(edge, slot - 1, at_a)
	var trim_right := _lane_end_trim(edge, slot, at_a)
	var left := _flow_forward(lanes, slot - 1, -1)
	var right := _flow_forward(lanes, slot, 1)
	# @AI:WHY no road lane on one side (outer median): keep the conservative deeper retreat
	if left < 0 or right < 0:
		return maxf(trim_left, trim_right)
	return minf(trim_left, trim_right) if left == right else maxf(trim_left, trim_right)


# @AI:FN <=_build_edge_markings ; bike strip retreat at one end, follows its outer lane direction
func _bike_end_trim(edge: RoadEdge, left: bool, at_a: bool) -> float:
	var lanes := edge.lane_group.lanes
	if lanes.is_empty():
		return 0.0
	var forward: bool = lanes.back().forward if left else lanes[0].forward
	if forward != at_a:
		return 0.0
	return edge.bike_setback_left if left else edge.bike_setback_right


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


# @AI:FN <=_build_edge_markings ; paint one slot by its MarkingForm rows
# @AI:INVARIANT offset already includes lane_offset
func _paint_marking(ctx: EdgePaintContext, slot: int, offset: float, width: float, auto_form: int, auto_color: int, auto_pattern: int, approach_a: bool, approach_b: bool, zoned: bool, trim_a := 0.0, trim_b := 0.0) -> void:
	var edge := ctx.edge
	var curve := ctx.curve
	# @AI:WHY per end: forward lanes stop at the a face, reverse lanes at the b face
	var s0 := minf(ctx.s1, ctx.s0 + trim_a)
	var s1 := maxf(s0, ctx.s1 - trim_b)
	var a_deg := ctx.a_deg
	var b_deg := ctx.b_deg
	var solid_len := ctx.solid_len
	var seam_a := ctx.seam_a
	var seam_b := ctx.seam_b
	var color := _slot_color(edge, slot, auto_color)
	var rows := _form_rows(edge.get_marking_form(slot), offset, width, auto_form, color, edge.get_marking_pattern(slot), auto_pattern)
	# @AI:WHY rows differ only by offset: clip + shifts are row-invariant, compute once per slot
	var span_clipped := RoadGeometry.clip_curve(curve, s0, s1)
	var span_offsets := RoadCurveFrames.point_offsets(span_clipped, s0, curve)
	for row in rows:
		var builder := ctx.builder_for(row.color)
		var row_offset := row.offset
		var row_width := row.width
		var dash_len := row.dash_len
		if dash_len > 0.0:
			if zoned and row.zoned:
				_draw_dashed_boundary(row_offset, s0, s1, curve, builder, row_width, dash_len, row.dash_period, a_deg, b_deg, solid_len, approach_a, approach_b, seam_a, seam_b)
			else:
				_draw_offset_line(row_offset, s0, s1, curve, builder, row_width, true, dash_len, row.dash_period, span_clipped, span_offsets)
		else:
			_draw_offset_line(row_offset, s0, s1, curve, builder, row_width, false, 0.0, 0.0, span_clipped, span_offsets)


# @AI:FN <=_build_edge_markings ; one stop line per approaching lane, always drawn
# @AI:INVARIANT inside end = lane partition, outside end = curb line: meets the centre paint
# @AI:WHY per lane: one skewed quad failed on asymmetric lanes and curved arms
func _build_stop_lines(curve: CurveSample, ctx: EdgePaintContext) -> void:
	var edge := ctx.edge
	var form := edge.get_marking_form(RoadEdge.SLOT_STOP_LINE)
	if form == RoadEdge.MarkingForm.NONE:
		return
	var color := _slot_color(edge, RoadEdge.SLOT_STOP_LINE, RoadEdge.MarkingColor.WHITE)
	var painter := ctx.builder_for(color)
	var a_deg := _snap_degree(curve.a)
	var b_deg := _snap_degree(curve.b)
	if a_deg < 3 and b_deg < 3:
		return
	var lane_group := edge.lane_group
	var lane_total := lane_group.total_width()
	if lane_total <= RoadGeometry.EPS:
		return
	var curb := curve.half_width - EDGE_LINE_INSET
	var group_lo := clampf(-lane_total * 0.5 + lane_group.offset, -curb, curb)
	var group_hi := clampf(lane_total * 0.5 + lane_group.offset, -curb, curb)
	# @AI:VAR side bike strips: they own a separate stop line with an independent retreat
	var bike_left := BikeLaneCalculator.left_width(edge.width, lane_total, lane_group.offset)
	var bike_right := BikeLaneCalculator.right_width(edge.width, lane_total, lane_group.offset)
	# @AI:VAR outer medians must not steal the curb extension from the road lane beside them
	var first_road := -1
	var last_road := -1
	for i in lane_group.lanes.size():
		if not Lane.is_median(lane_group.lanes[i].kind):
			if first_road == -1:
				first_road = i
			last_road = i
	var cursor := -lane_total * 0.5 + lane_group.offset
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		var neg := cursor
		var pos := cursor + lane.width
		cursor += lane.width
		# @AI:WHY a median never carries a stop line: it is not an approach lane
		if Lane.is_median(lane.kind):
			continue
		# @AI:WHY outermost road lanes reach the curb only when no bike strip takes that space
		if lane_index == first_road and bike_right <= BikeLaneCalculator.MIN_BIKE_WIDTH and curb > MIN_EDGE_OFFSET:
			neg = -curb
		if lane_index == last_road and bike_left <= BikeLaneCalculator.MIN_BIKE_WIDTH and curb > MIN_EDGE_OFFSET:
			pos = curb
		# @AI:WHY lane_offset can push a lane past the curb: keep paint on the asphalt
		neg = clampf(neg, -curb, curb)
		pos = clampf(pos, -curb, curb)
		if pos - neg <= RoadGeometry.MIN_LENGTH:
			continue
		if a_deg >= 3 and lane.forward:
			_paint_stop_form(curve, painter, neg, pos, true, form, edge.get_crosswalk_length(false), lane.setback)
		if b_deg >= 3 and not lane.forward:
			_paint_stop_form(curve, painter, neg, pos, false, form, edge.get_crosswalk_length(true), lane.setback)
	# @AI:WHY bike strip band: independent from the first lane so each side can recede alone
	var lanes := lane_group.lanes
	if bike_right > BikeLaneCalculator.MIN_BIKE_WIDTH and not lanes.is_empty():
		_paint_bike_stop(curve, painter, -curb, group_lo, form, edge, lanes[0].forward, a_deg, b_deg, edge.bike_setback_right)
	if bike_left > BikeLaneCalculator.MIN_BIKE_WIDTH and not lanes.is_empty():
		_paint_bike_stop(curve, painter, group_hi, curb, form, edge, lanes.back().forward, a_deg, b_deg, edge.bike_setback_left)


# @AI:FN <=_build_stop_lines ; one bike strip band, follows the outer lane direction
func _paint_bike_stop(curve: CurveSample, painter: SurfaceBuilder, neg: float, pos: float, form: int, edge: RoadEdge, forward: bool, a_deg: int, b_deg: int, setback: float) -> void:
	if pos - neg <= RoadGeometry.MIN_LENGTH:
		return
	if a_deg >= 3 and forward:
		_paint_stop_form(curve, painter, neg, pos, true, form, edge.get_crosswalk_length(false), setback)
	if b_deg >= 3 and not forward:
		_paint_stop_form(curve, painter, neg, pos, false, form, edge.get_crosswalk_length(true), setback)


# @AI:FN <=_build_stop_lines ; MarkingForm -> stop line paint, AUTO = solid band
# @AI:WHY period = segment + gap: the stop band must not squeeze its gaps
func _paint_stop_form(curve: CurveSample, painter: SurfaceBuilder, neg: float, pos: float, at_a: bool, form: int, band: float, setback := 0.0) -> void:
	var resolved := RoadEdge.MarkingForm.SOLID if form == RoadEdge.MarkingForm.AUTO else form
	var shape := _dash_shape(resolved)
	_paint_stop_line(curve, painter, neg, pos, at_a, band, shape.x, shape.x + shape.y, setback)


# @AI:FN <=_paint_stop_form ; short cross-road band at the stop position
# @AI:INVARIANT spans two lane-frame offsets: neighbouring lane bands stay parallel
func _paint_stop_line(curve: CurveSample, painter: SurfaceBuilder, neg: float, pos: float, at_a: bool, band: float, dash_len: float, dash_period: float, setback := 0.0) -> void:
	var reach := ZEBRA_START_PAD + band + STOP_LINE_GAP + setback
	var s_lo := curve.total - curve.trim_b - reach - STOP_LINE_WIDTH
	var s_hi := curve.total - curve.trim_b - reach
	if at_a:
		s_lo = curve.trim_a + reach
		s_hi = s_lo + STOP_LINE_WIDTH
	if s_lo < 0.0 or s_hi > curve.total:
		return
	var clipped := RoadGeometry.clip_curve(curve, s_lo, s_hi)
	if clipped.size() < 2:
		return
	if dash_len > 0.0:
		_draw_stop_dashes(painter, curve, clipped, s_lo, neg, pos, dash_len, dash_period)
		return
	_add_stop_band(painter, curve, clipped, s_lo, neg, pos)


# @AI:FN <=_paint_stop_line dashed path ; dash the band across the carriageway
# @AI:WHY lateral t accumulates across the band: dash phase stays continuous over lanes
func _draw_stop_dashes(painter: SurfaceBuilder, curve: CurveSample, clipped: PackedVector3Array, s_lo: float, neg: float, pos: float, dash_len: float, dash_period: float) -> void:
	var span := pos - neg
	if not is_finite(span) or span <= RoadGeometry.MIN_LENGTH:
		return
	# @AI:WHY degenerate dash spec (NaN / zero gap) would never advance: draw the whole band
	if not is_finite(dash_len) or not is_finite(dash_period) or dash_len <= 0.0 or dash_period <= dash_len:
		_add_stop_band(painter, curve, clipped, s_lo, neg, pos)
		return
	var t := 0.0
	var guard := 0
	while t < span - RoadGeometry.MIN_LENGTH and guard < DASH_LOOP_LIMIT:
		guard += 1
		var phase := fmod(t, dash_period)
		if phase < dash_len:
			var run := minf(dash_len - phase, span - t)
			if run <= RoadGeometry.MIN_LENGTH:
				break
			_add_stop_band(painter, curve, clipped, s_lo, neg + t, neg + t + run)
			t += run
		else:
			var skip := minf(dash_period - phase, span - t)
			if skip <= RoadGeometry.MIN_LENGTH:
				break
			t += skip


# @AI:FN <=_paint_stop_line solid path, _draw_stop_dashes ; lateral sub-band quad strip
func _add_stop_band(painter: SurfaceBuilder, curve: CurveSample, clipped: PackedVector3Array, s_lo: float, from_offset: float, to_offset: float) -> void:
	# @AI:WHY both laterals shift the same points: the shift table is computed once
	var point_offsets := RoadCurveFrames.point_offsets(clipped, s_lo, curve)
	var from_points := _offset_points(clipped, from_offset, Vector3.ZERO, Vector3.ZERO, curve, s_lo, point_offsets)
	var to_points := _offset_points(clipped, to_offset, Vector3.ZERO, Vector3.ZERO, curve, s_lo, point_offsets)
	var count := mini(from_points.size(), to_points.size())
	var run := 0.0
	for i in range(count - 1):
		var next_run := run + from_points[i].distance_to(from_points[i + 1])
		painter.add_band_quad(
			RoadGeometry.at_height(from_points[i], MARK_Y),
			RoadGeometry.at_height(from_points[i + 1], MARK_Y),
			RoadGeometry.at_height(to_points[i + 1], MARK_Y),
			RoadGeometry.at_height(to_points[i], MARK_Y), UP,
			Vector2(0.0, run), Vector2(0.0, next_run), Vector2(1.0, next_run), Vector2(1.0, run))
		run = next_run



# @AI:BLOCK tags=direction.arrow,lane.arrow,gb5768.3,arrow.shape
# @AI:FN <=_build_edge_markings ; one guidance arrow group per travel lane, before its stop line
# @AI:INVARIANT arrow faces the arrival end: forward lanes arrive at a, reverse lanes at b
# @AI:WHY white only: GB 5768.3-2025 line 30 paints every direction arrow white
func _build_direction_arrows(curve: CurveSample, ctx: EdgePaintContext, lane_group: LaneGroup, s0: float, s1: float) -> void:
	var lane_total := lane_group.total_width()
	if lane_total <= RoadGeometry.EPS:
		return
	var painter := ctx.white
	var half_width := curve.half_width
	var cursor := -lane_total * 0.5 + lane_group.offset
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		var center := cursor + lane.width * 0.5
		cursor += lane.width
		if Lane.is_median(lane.kind):
			continue
		var arrow := Lane.resolve_arrow(lane)
		if arrow == Lane.Arrow.NONE:
			continue
		var limit := lane_group.speed_limits[lane_index] if lane_index < lane_group.speed_limits.size() else 0
		var length := Lane.arrow_length(lane.arrow_size, limit)
		# @AI:WHY skip: a matching sticker file paints this size on the main thread
		if _arrow_sticker_key(arrow, length) >= 0:
			continue
		var scale := length / Lane.ARROW_BASE_LENGTH
		# @AI:WHY bbox span: a turn arrow is wider than its head base, so the curb test needs the real reach
		if absf(center) + _arrow_cm(_arrow_half_span_cm(arrow), scale) > half_width - EDGE_LINE_INSET:
			continue
		var at_a := lane.forward
		var tip := _arrow_tip_station(curve, ctx.edge, ctx.a_deg, ctx.b_deg, lane, at_a)
		# @AI:WHY extent not length: the U-turn shape stops at its loop, it must not leave a gap
		var extent := _arrow_cm(_arrow_extent_cm(arrow), scale)
		var tail := tip + extent if at_a else tip - extent
		if at_a:
			if tip < s0 or tail > s1:
				continue
		else:
			if tail < s0 or tip > s1:
				continue
		# @AI:WHY recentre: a one-sided turn shape would otherwise hang over the neighbouring lane
		var sign := -1.0 if at_a else 1.0
		var shift := -_arrow_cm(_arrow_centre_cm(arrow), scale)
		_paint_arrow(painter, curve, center + sign * shift, tail, scale, at_a, arrow)


# @AI:FN <=_build_direction_arrows, _build_edge_arrow_stickers ; upstream of the stop line
# @AI:INVARIANT reuses the stop-line reach so the arrow never lands under the zebra band
func _arrow_tip_station(curve: CurveSample, edge: RoadEdge, a_deg: int, b_deg: int, lane: Lane, at_a: bool) -> float:
	var deg := a_deg if at_a else b_deg
	var band := edge.get_crosswalk_length(not at_a)
	if deg >= 3:
		var reach := ZEBRA_START_PAD + band + STOP_LINE_GAP + lane.setback + STOP_LINE_WIDTH + ARROW_GAP
		return curve.trim_a + reach if at_a else curve.total - curve.trim_b - reach
	return curve.trim_a + ARROW_END_PAD if at_a else curve.total - curve.trim_b - ARROW_END_PAD


# @AI:FN <=_build_direction_arrows ; shape length along travel in base centimetres
func _arrow_extent_cm(arrow: int) -> float:
	if arrow == Lane.Arrow.U_TURN:
		return ARROW_UTURN_STEM + ARROW_LOOP_RADIUS
	return ARROW_TOTAL_LENGTH


# @AI:FN <=_build_direction_arrows ; shape bbox centre in base centimetres, -x = left of travel
func _arrow_centre_cm(arrow: int) -> float:
	var half_width := ARROW_BASE_WIDTH * 0.5 / ARROW_CENTIMETRE
	match arrow:
		Lane.Arrow.LEFT:
			return (half_width - ARROW_APEX_OFFSET) * 0.5
		Lane.Arrow.RIGHT:
			return (ARROW_APEX_OFFSET - half_width) * 0.5
		Lane.Arrow.U_TURN:
			return (half_width - ARROW_LOOP_RADIUS * 2.0 - ARROW_HEAD_RATIO * half_width) * 0.5
	return 0.0


# @AI:FN <=_build_direction_arrows ; half of the shape bbox width in base centimetres
func _arrow_half_span_cm(arrow: int) -> float:
	var half_width := ARROW_BASE_WIDTH * 0.5 / ARROW_CENTIMETRE
	match arrow:
		Lane.Arrow.LEFT, Lane.Arrow.RIGHT:
			return (ARROW_APEX_OFFSET + half_width) * 0.5
		Lane.Arrow.LEFT_RIGHT:
			return ARROW_APEX_OFFSET
		Lane.Arrow.U_TURN:
			return (ARROW_LOOP_RADIUS * 2.0 + ARROW_HEAD_RATIO * half_width + half_width) * 0.5
	return ARROW_HEAD_RATIO * half_width


# @AI:FN <=_build_direction_arrows ; dispatch one arrow shape, local y runs from tail to tip
func _paint_arrow(painter: SurfaceBuilder, curve: CurveSample, center: float, tail_s: float, scale: float, at_a: bool, arrow: int) -> void:
	match arrow:
		Lane.Arrow.STRAIGHT:
			_paint_arrow_straight(painter, curve, center, tail_s, scale, at_a)
		Lane.Arrow.LEFT:
			_paint_arrow_turn(painter, curve, center, tail_s, scale, at_a, -1.0, true)
		Lane.Arrow.RIGHT:
			_paint_arrow_turn(painter, curve, center, tail_s, scale, at_a, 1.0, true)
		Lane.Arrow.LEFT_RIGHT:
			_paint_arrow_turn(painter, curve, center, tail_s, scale, at_a, -1.0, true)
			_paint_arrow_turn(painter, curve, center, tail_s, scale, at_a, 1.0, false)
		Lane.Arrow.U_TURN:
			_paint_arrow_uturn(painter, curve, center, tail_s, scale, at_a)


# @AI:FN <=_paint_arrow ; straight stem plus a 3W triangular head
func _paint_arrow_straight(painter: SurfaceBuilder, curve: CurveSample, center: float, tail_s: float, scale: float, at_a: bool) -> void:
	var width := ARROW_BASE_WIDTH * scale
	var stem := _arrow_cm(ARROW_STEM_HEIGHT, scale)
	var total := _arrow_cm(ARROW_TOTAL_LENGTH, scale)
	_arrow_segment(painter, curve, center, tail_s, at_a, Vector2.ZERO, Vector2(0.0, stem), width, width)
	_arrow_segment(painter, curve, center, tail_s, at_a, Vector2(0.0, stem), Vector2(0.0, total), width * ARROW_HEAD_RATIO, 0.0)


# @AI:FN <=_paint_arrow ; 45 deg turn branch: stem, bend, then a 3W head toward branch side
# @AI:WHY with_stem=false: the left/right pair shares one stem, overlapping paint would z-fight
func _paint_arrow_turn(painter: SurfaceBuilder, curve: CurveSample, center: float, tail_s: float, scale: float, at_a: bool, branch: float, with_stem: bool) -> void:
	var width := ARROW_BASE_WIDTH * scale
	var stem := _arrow_cm(ARROW_STEM_HEIGHT, scale)
	var bend := Vector2(branch * _arrow_cm(ARROW_BEND_OFFSET, scale), _arrow_cm(ARROW_BEND_HEIGHT, scale))
	var apex := Vector2(branch * _arrow_cm(ARROW_APEX_OFFSET, scale), _arrow_cm(ARROW_TOTAL_LENGTH, scale))
	if with_stem:
		_arrow_segment(painter, curve, center, tail_s, at_a, Vector2.ZERO, Vector2(0.0, stem), width, width)
	_arrow_segment(painter, curve, center, tail_s, at_a, Vector2(0.0, stem), bend, width, width)
	_arrow_segment(painter, curve, center, tail_s, at_a, bend, apex, width * ARROW_HEAD_RATIO, 0.0)


# @AI:FN <=_paint_arrow ; U-turn: stem, back loop, drop and a downward 3W head
func _paint_arrow_uturn(painter: SurfaceBuilder, curve: CurveSample, center: float, tail_s: float, scale: float, at_a: bool) -> void:
	var width := ARROW_BASE_WIDTH * scale
	var stem := _arrow_cm(ARROW_UTURN_STEM, scale)
	var radius := _arrow_cm(ARROW_LOOP_RADIUS, scale)
	var drop := _arrow_cm(ARROW_UTURN_DROP, scale)
	var head := _arrow_cm(ARROW_UTURN_HEAD, scale)
	_arrow_segment(painter, curve, center, tail_s, at_a, Vector2.ZERO, Vector2(0.0, stem), width, width)
	var previous := Vector2(0.0, stem)
	for loop_index in range(1, ARROW_LOOP_STEPS + 1):
		var angle := PI * float(loop_index) / float(ARROW_LOOP_STEPS)
		var point := Vector2(-radius + radius * cos(angle), stem + radius * sin(angle))
		_arrow_segment(painter, curve, center, tail_s, at_a, previous, point, width, width)
		previous = point
	_arrow_segment(painter, curve, center, tail_s, at_a, Vector2(-radius * 2.0, stem), Vector2(-radius * 2.0, drop), width, width)
	_arrow_segment(painter, curve, center, tail_s, at_a, Vector2(-radius * 2.0, drop), Vector2(-radius * 2.0, drop - head), width * ARROW_HEAD_RATIO, 0.0)


# @AI:FN <=_paint_arrow_* ; base centimetre -> scaled metre
func _arrow_cm(value: float, scale: float) -> float:
	return value * ARROW_CENTIMETRE * scale


# @AI:FN <=_paint_arrow_* ; project one local arrow edge onto the lane frame
# @AI:INVARIANT local x < 0 = left of travel ; lateral() is right of the a->b direction
func _arrow_world_point(curve: CurveSample, center: float, tail_s: float, at_a: bool, local: Vector2) -> Vector3:
	var sign := -1.0 if at_a else 1.0
	var station := clampf(tail_s + sign * local.y, 0.0, curve.total)
	var point := RoadGeometry.point_at_station(curve, station)
	var lat := RoadGeometry.lateral(RoadCurveFrames.segment_dir_at(curve, station))
	var offset := center + sign * local.x
	return point + lat * offset


# @AI:FN <=_paint_arrow_* ; one tapered band segment with band-local uv for the paint bevel
func _arrow_segment(painter: SurfaceBuilder, curve: CurveSample, center: float, tail_s: float, at_a: bool, from: Vector2, to: Vector2, width_from: float, width_to: float) -> void:
	var a := _arrow_world_point(curve, center, tail_s, at_a, from)
	var b := _arrow_world_point(curve, center, tail_s, at_a, to)
	var run := a.distance_to(b)
	if run < RoadGeometry.EPS:
		return
	var lat := RoadGeometry.lateral((b - a).normalized()) * 0.5
	var a0 := RoadGeometry.at_height(a - lat * width_from, MARK_Y)
	var a1 := RoadGeometry.at_height(a + lat * width_from, MARK_Y)
	var b0 := RoadGeometry.at_height(b - lat * width_to, MARK_Y)
	var b1 := RoadGeometry.at_height(b + lat * width_to, MARK_Y)
	painter.add_band_quad(a0, b0, b1, a1, UP,
		Vector2(0.0, 0.0), Vector2(0.0, run), Vector2(1.0, run), Vector2(1.0, 0.0))


# @AI:BLOCK tags=direction.arrow,sticker,texture,decal
# @AI:FN <=_step_rebuild CUSTOM phase ; rebuild every sticker decal on the main thread
# @AI:INVARIANT decals read live edge lane data, so arrow type / width edits need no worker pass
func _rebuild_arrow_stickers() -> void:
	if _arrow_sticker_layers.is_empty():
		return
	var builders: Dictionary[int, SurfaceBuilder] = {}
	for key in _arrow_sticker_layers:
		builders[key] = SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	for key in graph.edges.keys():
		var eid := int(key)
		var curve: CurveSample = _edge_curves.get(eid)
		if curve == null:
			continue
		var edge := _snap_edge(eid)
		if edge == null:
			continue
		_build_edge_arrow_stickers(curve, edge, builders)
	for key in _arrow_sticker_layers:
		_arrow_sticker_layers[key].upload(builders[key])


# @AI:FN <=_rebuild_arrow_stickers ; one decal group per sticker-backed lane
func _build_edge_arrow_stickers(curve: CurveSample, edge: RoadEdge, builders: Dictionary[int, SurfaceBuilder]) -> void:
	var a_deg := _snap_degree(curve.a)
	var b_deg := _snap_degree(curve.b)
	var span := _marking_span(curve, edge)
	var s0 := span.x
	var s1 := span.y
	if s1 - s0 < MIN_MARKING_SPAN:
		return
	var lane_group := edge.lane_group
	var lane_total := lane_group.total_width()
	if lane_total <= RoadGeometry.EPS:
		return
	var half_width := curve.half_width
	var cursor := -lane_total * 0.5 + lane_group.offset
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		var center := cursor + lane.width * 0.5
		cursor += lane.width
		if Lane.is_median(lane.kind):
			continue
		var arrow := Lane.resolve_arrow(lane)
		var limit := lane_group.speed_limits[lane_index] if lane_index < lane_group.speed_limits.size() else 0
		var length := Lane.arrow_length(lane.arrow_size, limit)
		var key := _arrow_sticker_key(arrow, length)
		if key < 0:
			continue
		var texture: Texture2D = _arrow_stickers[key]
		var texture_height := float(texture.get_height())
		if texture_height <= 0.0:
			continue
		var half_span := length * float(texture.get_width()) / texture_height * 0.5
		if absf(center) + half_span > half_width - EDGE_LINE_INSET:
			continue
		var at_a := lane.forward
		var tip := _arrow_tip_station(curve, edge, a_deg, b_deg, lane, at_a)
		var tail := tip + length if at_a else tip - length
		if at_a:
			if tip < s0 or tail > s1:
				continue
		else:
			if tail < s0 or tip > s1:
				continue
		_paint_arrow_sticker(builders[key], curve, center, tail, length, half_span, at_a)


# @AI:FN <=_build_edge_arrow_stickers ; curve-conforming decal strips, texture v=0 at the tip
func _paint_arrow_sticker(builder: SurfaceBuilder, curve: CurveSample, center: float, tail_s: float, length: float, half_span: float, at_a: bool) -> void:
	var segments := maxi(1, int(ceil(length / ARROW_STICKER_SEGMENT)))
	var lift := MARK_Y + ARROW_STICKER_LIFT
	for segment in segments:
		var y0 := length * float(segment) / float(segments)
		var y1 := length * float(segment + 1) / float(segments)
		var v0 := 1.0 - y0 / length
		var v1 := 1.0 - y1 / length
		var a0 := _arrow_world_point(curve, center, tail_s, at_a, Vector2(-half_span, y0))
		var a1 := _arrow_world_point(curve, center, tail_s, at_a, Vector2(half_span, y0))
		var b0 := _arrow_world_point(curve, center, tail_s, at_a, Vector2(-half_span, y1))
		var b1 := _arrow_world_point(curve, center, tail_s, at_a, Vector2(half_span, y1))
		builder.add_band_quad(
			RoadGeometry.at_height(a0, lift), RoadGeometry.at_height(b0, lift),
			RoadGeometry.at_height(b1, lift), RoadGeometry.at_height(a1, lift), UP,
			Vector2(0.0, v0), Vector2(0.0, v1), Vector2(1.0, v1), Vector2(1.0, v0))


# @AI:BLOCK tags=transition.marking,anchor,spec
# @AI:FN <=_build_transition ; paint the seam by pairing both faces' marking lists
# @AI:INVARIANT mirrors _build_edge_markings: every road line is painted here
# @AI:WHY pair by face fraction: raw offsets belong to two different road widths
# @AI:HAZARD strict slot pairing alone dropped lines on lane count, offset and width changes
func _build_transition_markings(nid: int, start_arm: ArmInfo, end_arm: ArmInfo, left_points: PackedVector3Array, right_points: PackedVector3Array, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, sink: PaintSink) -> void:
	var painters := {"white": white, "yellow": yellow, "orange": orange}
	var start_specs := _arm_marking_specs(start_arm, -1.0)
	var end_specs := _arm_marking_specs(end_arm, 1.0)
	# @AI:WHY cache from slot geometry: vertices must survive a NONE paint
	_cache_transition_anchors(
		nid, start_arm, end_arm,
		_arm_anchor_specs(start_arm, -1.0), _arm_anchor_specs(end_arm, 1.0),
		left_points, right_points, sink)
	if start_specs.is_empty() or end_specs.is_empty():
		return
	var matches := _pair_specs(start_specs, end_specs)
	for pairing in matches:
		var from_spec: SeamSpec = pairing["from"]
		var to_spec: SeamSpec = pairing["to"]
		# @AI:WHY node override: the seam style is stored on the node, never on the roads
		var override := _snap_transition_form(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot)
		var override_color := _snap_transition_color(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot)
		var override_pattern := _snap_transition_pattern(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot)
		_draw_transition_mark(nid, left_points, right_points, from_spec, to_spec, painters, override, override_color, override_pattern, sink)


# @AI:FN <=_build_transition_markings ; slot pairing first, face fraction fallback for leftovers
# @AI:WHY a dropped or merged lane has no equal slot: its line must still reach the far face
# @AI:INVARIANT every spec of both faces joins at least one pairing
func _pair_specs(start_specs: Array[SeamSpec], end_specs: Array[SeamSpec]) -> Array[Dictionary]:
	var matches: Array[Dictionary] = []
	var taken_start: Dictionary[int, bool] = {}
	var taken_end: Dictionary[int, bool] = {}
	for i in start_specs.size():
		var spec := start_specs[i]
		var best := -1
		var best_delta := TRANSITION_MARK_MATCH
		for j in end_specs.size():
			if taken_end.has(j):
				continue
			var other := end_specs[j]
			# @AI:WHY pair key must agree: nearest-only pairing made parallel lines cross itself
			if spec.pair != other.pair:
				continue
			var delta := absf(spec.f - other.f)
			if delta < best_delta:
				best_delta = delta
				best = j
		if best < 0:
			continue
		taken_start[i] = true
		taken_end[best] = true
		matches.append({"from": spec, "to": end_specs[best]})
	_uncross_matches(matches)
	# @AI:VAR fallback 1: merged lanes converge onto the nearest far line
	for i in start_specs.size():
		if taken_start.has(i):
			continue
		var j := _nearest_face_spec(start_specs[i], end_specs)
		if j < 0:
			continue
		taken_end[j] = true
		matches.append({"from": start_specs[i], "to": end_specs[j]})
	# @AI:VAR fallback 2: added lanes grow out of the nearest near line
	for j in end_specs.size():
		if taken_end.has(j):
			continue
		var i := _nearest_face_spec(end_specs[j], start_specs)
		if i < 0:
			continue
		matches.append({"from": start_specs[i], "to": end_specs[j]})
	return matches


# @AI:FN <=_pair_specs fallback ; closest face fraction, slot and colour ignored
func _nearest_face_spec(spec: SeamSpec, list: Array[SeamSpec]) -> int:
	var best := -1
	var best_delta := INF
	for j in list.size():
		var delta := absf(spec.f - list[j].f)
		if delta < best_delta:
			best_delta = delta
			best = j
	return best


# @AI:FN <=_build_transition_markings ; keep the strands of one slot in lane order
# @AI:INVARIANT row index pairing can invert when the two faces mirror: sort both sides by f
# @AI:WHY same group = same slot: colour and width agree, so re-pairing is invisible
func _uncross_matches(matches: Array[Dictionary]) -> void:
	var groups: Dictionary[int, Array] = {}
	for pairing in matches:
		var spec: SeamSpec = pairing["from"]
		var bucket: Array = groups.get(spec.group, [])
		bucket.append(pairing)
		groups[spec.group] = bucket
	for key in groups:
		var bucket: Array = groups[key]
		if bucket.size() < 2:
			continue
		# @AI:WHY snapshot the far specs: in-place assignment would alias rows mid-loop
		var far: Array[SeamSpec] = []
		for pairing in bucket:
			far.append(pairing["to"])
		far.sort_custom(_spec_f_less)
		bucket.sort_custom(_pairing_from_less)
		for i in bucket.size():
			bucket[i]["to"] = far[i]


# @AI:FN <=_uncross_matches ; ascending start face fraction
func _pairing_from_less(a: Dictionary, b: Dictionary) -> bool:
	return (a["from"] as SeamSpec).f < (b["from"] as SeamSpec).f


# @AI:FN <=_uncross_matches ; ascending far face fraction
func _spec_f_less(a: SeamSpec, b: SeamSpec) -> bool:
	return a.f < b.f


# @AI:FN <=_build_transition_markings ; mirror of _build_edge_markings as face fractions
# @AI:WHY band_sign flips the arm frame: seam left = arm right at the start face
# @AI:INVARIANT lane_offset and marking forms follow the painted lines of both roads
func _arm_marking_specs(arm: ArmInfo, band_sign: float) -> Array[SeamSpec]:
	var specs: Array[SeamSpec] = []
	var edge: RoadEdge = _snap_edge(arm.edge_id)
	if edge == null:
		return specs
	var half := arm.half_width
	if half <= RoadGeometry.EPS:
		return specs
	var lane_group := edge.lane_group
	var lane_total := lane_group.total_width()
	var lane_offset := lane_group.offset
	var cursor := -lane_total * 0.5
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		if lane_index > 0:
			var boundary := cursor + lane_offset
			if absf(boundary) + BOUNDARY_HALF_WIDTH <= half - EDGE_LINE_INSET:
				var auto := _auto_boundary(edge, lane_index)
				_add_slot_specs(specs, edge, arm, band_sign, lane_index, boundary + _median_line_shift(lane_group.lanes, lane_index), LINE_WIDTH, auto.x, auto.y, auto.z)
		cursor += lane.width
	var layout_left := lane_total * 0.5 + lane_offset
	var layout_right := -lane_total * 0.5 + lane_offset
	if absf(layout_left) < half - EDGE_LINE_MIN_CLEAR:
		_add_slot_specs(specs, edge, arm, band_sign, RoadEdge.SLOT_LANE_LEFT, layout_left, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	if absf(layout_right) < half - EDGE_LINE_MIN_CLEAR:
		_add_slot_specs(specs, edge, arm, band_sign, RoadEdge.SLOT_LANE_RIGHT, layout_right, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	var edge_offset := half - EDGE_LINE_INSET
	if edge_offset > MIN_EDGE_OFFSET:
		_add_slot_specs(specs, edge, arm, band_sign, RoadEdge.SLOT_CURB_LEFT, edge_offset, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
		_add_slot_specs(specs, edge, arm, band_sign, RoadEdge.SLOT_CURB_RIGHT, -edge_offset, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	return specs


# @AI:FN <=_arm_marking_specs ; form rows -> seam fractions, drop paint outside the band
# @AI:INVARIANT frame = arm-space offset: b-end arms mirror the a->b lane frame
# @AI:VAR key = slot * 8 + row: strands of one slot never cross; centre pair shares -1 - row
func _add_slot_specs(specs: Array[SeamSpec], edge: RoadEdge, arm: ArmInfo, band_sign: float, slot: int, offset: float, width: float, auto_form: int, auto_color: int, auto_pattern: int) -> void:
	var color := _slot_color(edge, slot, auto_color)
	var pattern := edge.get_marking_pattern(slot)
	var rows := _form_rows(edge.get_marking_form(slot), offset, width, auto_form, color, pattern, auto_pattern)
	for i in rows.size():
		var row := rows[i]
		var frame := row.offset if arm.at_a else -row.offset
		var f := band_sign * frame / arm.half_width
		if absf(f) > 1.0 - TRANSITION_MARK_MARGIN:
			continue
		var is_centre := slot > 0 and _boundary_is_centre(edge, slot)
		var spec := SeamSpec.new()
		spec.f = f
		spec.width = row.width
		spec.color = row.color
		spec.dash_len = row.dash_len
		spec.dash_period = row.dash_period
		spec.pair = (CENTRE_MARK_PAIR - i) if is_centre else slot * 8 + i
		spec.group = CENTRE_MARK_PAIR if is_centre else slot
		spec.edge = arm.edge_id
		spec.slot = slot
		spec.at_a = arm.at_a
		specs.append(spec)


# @AI:FN <=_cache_junction_anchors, _cache_transition_anchors ; one vertex per slot, form-independent
# @AI:WHY lane geometry only: a deleted paint must not take its slot vertex with it
func _arm_anchor_specs(arm: ArmInfo, band_sign: float) -> Array[SeamSpec]:
	var specs: Array[SeamSpec] = []
	var edge: RoadEdge = _snap_edge(arm.edge_id)
	if edge == null:
		return specs
	var half := arm.half_width
	if half <= RoadGeometry.EPS:
		return specs
	var lane_group := edge.lane_group
	var lane_total := lane_group.total_width()
	var lane_offset := lane_group.offset
	var cursor := -lane_total * 0.5
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		if lane_index > 0:
			var boundary := cursor + lane_offset
			if absf(boundary) + BOUNDARY_HALF_WIDTH <= half - EDGE_LINE_INSET:
				var auto := _auto_boundary(edge, lane_index)
				var centre := _boundary_is_centre(edge, lane_index)
				_append_anchor_spec(specs, arm, band_sign, lane_index, boundary + _median_line_shift(lane_group.lanes, lane_index), LINE_WIDTH, centre, auto.y == RoadEdge.MarkingColor.YELLOW)
		cursor += lane.width
	var layout_left := lane_total * 0.5 + lane_offset
	var layout_right := -lane_total * 0.5 + lane_offset
	if absf(layout_left) < half - EDGE_LINE_MIN_CLEAR:
		_append_anchor_spec(specs, arm, band_sign, RoadEdge.SLOT_LANE_LEFT, layout_left, LINE_WIDTH, false, false)
	if absf(layout_right) < half - EDGE_LINE_MIN_CLEAR:
		_append_anchor_spec(specs, arm, band_sign, RoadEdge.SLOT_LANE_RIGHT, layout_right, LINE_WIDTH, false, false)
	var edge_offset := half - EDGE_LINE_INSET
	if edge_offset > MIN_EDGE_OFFSET:
		_append_anchor_spec(specs, arm, band_sign, RoadEdge.SLOT_CURB_LEFT, edge_offset, LINE_WIDTH, false, false)
		_append_anchor_spec(specs, arm, band_sign, RoadEdge.SLOT_CURB_RIGHT, -edge_offset, LINE_WIDTH, false, false)
	return specs


# @AI:FN <=_arm_anchor_specs ; slot lateral offset -> face fraction, dropped outside the band
# @AI:INVARIANT slot index order matches _arm_marking_specs so links stay valid across rebuilds
# @AI:VAR is_centre pairs both strands of one centre line; yellow only seeds custom-line colour
func _append_anchor_spec(specs: Array[SeamSpec], arm: ArmInfo, band_sign: float, slot: int, offset: float, width: float, is_centre: bool, yellow: bool) -> void:
	var frame := offset if arm.at_a else -offset
	var f := band_sign * frame / arm.half_width
	if absf(f) > 1.0 - TRANSITION_MARK_MARGIN:
		return
	var spec := SeamSpec.new()
	spec.f = f
	spec.width = width
	spec.yellow = yellow
	spec.pair = CENTRE_MARK_PAIR if is_centre else slot * 8
	spec.edge = arm.edge_id
	spec.slot = slot
	specs.append(spec)


# @AI:FN <=_build_transition_markings ; one line gliding from one face fraction to the other
# @AI:WHY dashed if either side is dashed: the shorter band must not turn paint solid
# @AI:INVARIANT override AUTO follows both roads; any other form paints this seam alone
func _draw_transition_mark(nid: int, left_points: PackedVector3Array, right_points: PackedVector3Array, from: SeamSpec, to: SeamSpec, painters: Dictionary, override: int, override_color: int, override_pattern: int, sink: PaintSink) -> void:
	var auto_color := from.color
	if auto_color == RoadEdge.MarkingColor.WHITE:
		auto_color = to.color
	if override_color != RoadEdge.MarkingColor.AUTO:
		auto_color = override_color
	var width := maxf(from.width, to.width)
	var dash_len := from.dash_len
	var dash_period := from.dash_period
	if dash_len <= 0.0:
		dash_len = to.dash_len
		dash_period = to.dash_period
	var f0 := from.f
	var f1 := to.f
	# @AI:VAR seam dash continues the start road's phase, always with the standard spec
	var phase_advance := 0.0
	var phase_sign := 1.0
	var from_edge: RoadEdge = _snap_edge(from.edge)
	if from_edge != null:
		var from_at_a := from.at_a
		phase_advance = _road_dash_advance(from_edge, from.edge, from_at_a, from.slot)
		# @AI:WHY A-end seams run against the road: their phase must wind backwards
		phase_sign = -1.0 if from_at_a else 1.0
	# @AI:WHY cache before drawing: hovering and clicking need the polyline and both slots
	sink.transition_paints.append({
		"points": _transition_band_points(left_points, right_points, f0, f1, 0.0),
		"width": width,
		"dashed": dash_len > 0.0,
		"node": nid,
		"edge_a": from.edge,
		"slot_a": from.slot,
		"edge_b": to.edge,
		"slot_b": to.slot,
	})
	if override != RoadEdge.MarkingForm.AUTO:
		# @AI:WHY rows from the overlay form x pattern: one seam may be solid, dashed or hidden
		var rows := _form_rows(override, 0.0, width, RoadEdge.MarkingForm.SOLID, auto_color, override_pattern)
		for row in rows:
			var painter := _paint_builder(painters, row.color)
			var points := _transition_band_points(left_points, right_points, f0, f1, row.offset)
			if row.dash_len > 0.0:
				_draw_transition_dashes(painter, points, row.width, row.dash_len, row.dash_period, phase_advance, phase_sign)
			else:
				_draw_solid_polyline(painter, points, row.width)
		return
	# @AI:WHY AUTO draws per paired row: patterns already expanded into separate strands
	var painter := _paint_builder(painters, auto_color)
	var points := _transition_band_points(left_points, right_points, f0, f1, 0.0)
	if dash_len > 0.0:
		_draw_transition_dashes(painter, points, width, dash_len, dash_period, phase_advance, phase_sign)
		return
	_draw_solid_polyline(painter, points, width)


# @AI:FN <=_draw_transition_mark ; dashed seam in the start road's own phase, direction included
# @AI:INVARIANT the dash spec is never rescaled: a 2-4 line keeps 2 m segments and 4 m gaps
# @AI:WHY no gap flex: re-phasing the whole band on every slide step made segments pop in and out
# @AI:WHY reverse the run when it opposes the road: forward-only dashes keep the pattern in step
func _draw_transition_dashes(painter: SurfaceBuilder, points: PackedVector3Array, width: float, dash_len: float, dash_period: float, advance: float, sign: float) -> void:
	if sign >= 0.0:
		_draw_dashed_polyline(painter, points, width, dash_len, dash_period, MARK_Y, advance)
		return
	var draw_points := points.duplicate()
	draw_points.reverse()
	_draw_dashed_polyline(painter, draw_points, width, dash_len, dash_period, MARK_Y, advance - _polyline_length(points))



# @AI:BLOCK tags=crosswalk,traffic,zebra
# @AI:FN <=rebuild ; zebra stripes per junction arm, form read from the edge's end slot
# @AI:WHY s0=trim+0.8 clears the hull edge; stripes 0.45m wide with an adaptive 0.6~0.8m gap
# @AI:WHY stop lines live on the road segment, not in this crosswalk block
# @AI:FN <=road_mesh_builder._task_node ; single node scope, worker thread
# @AI:INVARIANT pickup rows go to sink: the builder cache is written by the main thread only
func _build_crosswalks(info: Dictionary[int, NodeInfo], white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, sink: PaintSink) -> void:
	if not show_crosswalks:
		return
	var painters := {"white": white, "yellow": yellow, "orange": orange}
	var yv := Vector3(0.0, MARK_Y, 0.0)
	for nid in info:
		var node: NodeInfo = info[nid]
		if not node.is_junction():
			continue
		for arm in node.arms:
			var edge: RoadEdge = _snap_edge(arm.edge_id)
			if edge == null:
				continue
			var slot := RoadEdge.SLOT_CROSSWALK_B if edge.b == nid else RoadEdge.SLOT_CROSSWALK_A
			var form := edge.get_marking_form(slot)
			if form == RoadEdge.MarkingForm.NONE:
				continue
			var color := edge.get_marking_color(slot)
			if color == RoadEdge.MarkingColor.AUTO:
				color = RoadEdge.MarkingColor.WHITE
			var painter := _paint_builder(painters, color)
			var reach := arm.half_width - ZEBRA_EDGE_PAD
			if reach <= MIN_EDGE_OFFSET:
				continue
			var band := edge.get_crosswalk_length(edge.b == nid)
			var pad := node.get_trim(arm.edge_id) + ZEBRA_START_PAD
			var dir := arm.dir
			# @AI:WHY curve frame: tangent and elevation must both follow the ribbon under the paint
			var face_y := (arm.c_left.y + arm.c_right.y) * 0.5
			var near_y := face_y
			var far_y := face_y
			var curve: CurveSample = _edge_curves.get(arm.edge_id)
			if curve != null:
				var at_a := curve.a == nid
				var face_s := curve.trim_a if at_a else curve.total - curve.trim_b
				var step := 1.0 if at_a else -1.0
				var s_mid := face_s + step * (ZEBRA_START_PAD + band * 0.5)
				dir = RoadCurveFrames.dir_at(curve, s_mid) * step
				# @AI:WHY station heights: a level band on a climb sinks under the asphalt and vanishes
				near_y = RoadGeometry.point_at_station(curve, face_s + step * ZEBRA_START_PAD).y
				far_y = RoadGeometry.point_at_station(curve, face_s + step * (ZEBRA_START_PAD + band)).y
			var lat := RoadGeometry.lateral(dir)
			var center := node.pos + dir * (pad + band * 0.5)
			center.y = (near_y + far_y) * 0.5
			var near_pos := center - dir * (band * 0.5)
			var far_pos := center + dir * (band * 0.5)
			near_pos.y = near_y
			far_pos.y = far_y
			sink.crosswalk_paints.append({
				"node": nid,
				"edge": arm.edge_id,
				"slot": slot,
				"center": center,
				"dir": dir,
				"lat": lat,
				"half": reach,
				"length": band,
			})
			if form != RoadEdge.MarkingForm.AUTO:
				_draw_crosswalk_form(center, dir, lat, reach, form, painters, color, yv, edge.get_marking_pattern(slot))
				continue
			# @AI:VAR adaptive pitch: stripe count from the span, then centre them with a 0.6~0.8m gap
			var span := (reach - ZEBRA_WIDTH) - (-arm.half_width + ZEBRA_SIDE_PAD)
			if span > 0.0:
				var count := maxi(1, int(span / ZEBRA_PITCH_TARGET) + 1)
				var pitch := ZEBRA_PITCH_MIN
				if count > 1:
					pitch = clampf(span / float(count - 1), ZEBRA_PITCH_MIN, ZEBRA_PITCH_MAX)
				var used := pitch * float(count - 1)
				var start := -arm.half_width + ZEBRA_SIDE_PAD + (span - used) * 0.5
				# @AI:WHY stripe depth is band-invariant: measure the arm span once, not per stripe
				var stripe_len := near_pos.distance_to(far_pos)
				for i in mini(count, ZEBRA_STRIPE_LIMIT):
					var stripe := start + pitch * float(i)
					painter.add_band_quad(
						near_pos + lat * stripe + yv,
						far_pos + lat * stripe + yv,
						far_pos + lat * (stripe + ZEBRA_WIDTH) + yv,
						near_pos + lat * (stripe + ZEBRA_WIDTH) + yv, UP,
						Vector2(0.0, 0.0), Vector2(0.0, stripe_len), Vector2(1.0, stripe_len), Vector2(1.0, 0.0))


# @AI:FN <=_build_crosswalks ; explicit form replaces zebra with line rows across the arm
func _draw_crosswalk_form(center: Vector3, dir: Vector3, lat: Vector3, reach: float, form: int, painters: Dictionary, color: int, yv: Vector3, pattern := RoadEdge.MarkingPattern.AUTO) -> void:
	for row in _form_rows(form, 0.0, CROSSWALK_LINE_WIDTH, RoadEdge.MarkingForm.SOLID, color, pattern):
		var painter := _paint_builder(painters, row.color)
		var shift := row.offset
		# @AI:VAR row offset runs along the arm: strands stay parallel to the crossing line
		var a := center + dir * shift + lat * -reach + yv
		var b := center + dir * shift + lat * reach + yv
		var points: PackedVector3Array = [a, b]
		if row.dash_len > 0.0:
			_draw_dashed_polyline(painter, points, row.width, row.dash_len, row.dash_period)
		else:
			_draw_solid_polyline(painter, points, row.width)


# @AI:SYNC traffic_light_system.gd:rebuild
# @AI:FN <=rebuild ; builds the spec list, delegates node lifecycle to the signal system
# @AI:WHY phase=i%2: alternating arms get opposing green windows
func _build_traffic(info: Dictionary[int, NodeInfo]) -> void:
	if _traffic == null:
		return
	var specs: Array[SignalSpec] = []
	if show_traffic_lights:
		for nid in info:
			var node: NodeInfo = info[nid]
			if not node.is_junction():
				continue
			for i in node.arms.size():
				var arm := node.arms[i]
				var spec := SignalSpec.new()
				spec.node_id = nid
				spec.edge_id = arm.edge_id
				spec.phase = i % 2
				spec.pos = node.pos
				spec.dir = arm.dir
				spec.half_width = arm.half_width
				spec.sidewalk = (arm.sidewalk_left + arm.sidewalk_right) * 0.5
				spec.trim = node.get_trim(arm.edge_id)
				specs.append(spec)
	_traffic.rebuild(specs)



# @AI:BLOCK tags=custom.line,bezier,tool
# @AI:FN <=rebuild, set_custom_line_curve_ratio ; repaint links only
func _rebuild_custom_layer() -> void:
	if _custom_white == null:
		return
	var white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var yellow := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var orange := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	_build_custom_lines(white, yellow, orange)
	_custom_white.upload(white)
	_custom_yellow.upload(yellow)
	_custom_orange.upload(orange)


# @AI:FN <=main.gd line curve slider ; handle length as a chord fraction, 0 = straight
func set_custom_line_curve_ratio(ratio: float) -> void:
	var clamped := clampf(ratio, 0.0, CUSTOM_LINE_CURVE_RATIO_MAX)
	if is_equal_approx(custom_line_curve_ratio, clamped):
		return
	custom_line_curve_ratio = clamped
	_rebuild_custom_layer()


# @AI:FN <=main.gd line curve slider ; UI percent -> chord ratio with ease-in: 100 percent == 0.90
static func curve_ratio_from_percent(percent: float) -> float:
	var t := clampf(percent, 0.0, CUSTOM_LINE_CURVE_PERCENT_MAX) / CUSTOM_LINE_CURVE_PERCENT_MAX
	return t * t * CUSTOM_LINE_CURVE_RATIO_MAX


# @AI:FN <=add_custom_line, main.gd popup ; chord ratio -> UI percent, inverse of the ease-in
static func curve_percent_from_ratio(ratio: float) -> float:
	var t := clampf(ratio, 0.0, CUSTOM_LINE_CURVE_RATIO_MAX) / CUSTOM_LINE_CURVE_RATIO_MAX
	return sqrt(t) * CUSTOM_LINE_CURVE_PERCENT_MAX


# @AI:FN <=_rebuild_custom_layer ; draw every stored link, dropping those whose vertices vanished
# @AI:INVARIANT graph.clear reuses node ids: dead links must not rebind to the new network
func _build_custom_lines(white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder) -> void:
	_custom_paints.clear()
	var painters := {"white": white, "yellow": yellow, "orange": orange}
	var kept: Array[Dictionary] = []
	for link in graph.custom_markings:
		var a := _resolve_anchor(link["a"])
		var b := _resolve_anchor(link["b"])
		if a.is_empty() or b.is_empty():
			continue
		kept.append(link)
		# @AI:WHY per-link curve: editing one junction link must not bulge its siblings
		var ratio := custom_line_curve_ratio
		if link.has("curve"):
			ratio = curve_ratio_from_percent(float(link["curve"]))
		var points := _custom_line_points(a["pos"], b["pos"], a["dir"], b["dir"], ratio)
		if points.size() < 2:
			continue
		_custom_paints.append({"id": int(link["id"]), "points": points})
		var form := int(link.get("form", RoadEdge.MarkingForm.SOLID))
		if form == RoadEdge.MarkingForm.AUTO:
			form = RoadEdge.MarkingForm.SOLID
		var color := int(link.get("color", RoadEdge.MarkingColor.AUTO))
		if color == RoadEdge.MarkingColor.AUTO:
			color = RoadEdge.MarkingColor.YELLOW if (bool(a["yellow"]) or bool(b["yellow"])) else RoadEdge.MarkingColor.WHITE
		for row in _form_rows(form, 0.0, CUSTOM_LINE_WIDTH, RoadEdge.MarkingForm.SOLID, color, int(link.get("pattern", RoadEdge.MarkingPattern.AUTO))):
			var target := _paint_builder(painters, row.color)
			var row_points := _offset_polyline(points, row.offset)
			if row_points.size() < 2:
				continue
			if row.dash_len > 0.0:
				_draw_dashed_polyline(target, row_points, row.width, row.dash_len, row.dash_period, MARK_Y + CUSTOM_LINE_LIFT)
			else:
				_draw_solid_polyline(target, row_points, row.width, MARK_Y + CUSTOM_LINE_LIFT)
	# @AI:WHY silent filter: rebuild is already running, emitting changed would recurse
	if kept.size() != graph.custom_markings.size():
		graph.custom_markings = kept


# @AI:FN <=_build_custom_lines ; cubic bezier leaving each face along its inward dir
# @AI:WHY handles scale with the chord: short connectors stay tight, long ones arc gently
func _custom_line_points(a: Vector3, b: Vector3, dir_a: Vector3, dir_b: Vector3, ratio: float) -> PackedVector3Array:
	var points: PackedVector3Array = []
	var chord := a.distance_to(b)
	if chord < MIN_MARKING_SEGMENT:
		return points
	var chord_dir := (b - a) / chord
	var reach := minf(chord * maxf(ratio, 0.0), CUSTOM_LINE_CURVE_MAX)
	var tan_a := dir_a if dir_a.length() > RoadGeometry.EPS else chord_dir
	var tan_b := dir_b if dir_b.length() > RoadGeometry.EPS else -chord_dir
	var c1 := a + tan_a.normalized() * reach
	var c2 := b + tan_b.normalized() * reach
	var steps := clampi(int(ceil(chord / CURVE_STEP_LENGTH)), 6, 64)
	for i in range(steps + 1):
		points.append(RoadGeometry.bezier_point(a, c1, c2, b, float(i) / float(steps)))
	return points



# @AI:BLOCK tags=anchor,cache
# @AI:FN <=_build_transition_markings ; both faces' vertices as face-fraction samples
# @AI:INVARIANT group 0 = start face, group 1 = end face; dir points into the node
func _cache_transition_anchors(nid: int, start_arm: ArmInfo, end_arm: ArmInfo, start_specs: Array[SeamSpec], end_specs: Array[SeamSpec], left_points: PackedVector3Array, right_points: PackedVector3Array, sink: PaintSink) -> void:
	var last := left_points.size() - 1
	if last < 0:
		return
	var groups: Array = [[], []]
	for spec in start_specs:
		groups[0].append(_anchor_from_spec(spec, left_points[0], right_points[0], -start_arm.tangent))
	for spec in end_specs:
		groups[1].append(_anchor_from_spec(spec, left_points[last], right_points[last], -end_arm.tangent))
	sink.anchors[nid] = groups


# @AI:FN <=_cache_*_anchors ; face fraction -> point plus the inward face dir for handles
func _anchor_from_spec(spec: SeamSpec, left: Vector3, right: Vector3, dir: Vector3) -> Dictionary:
	var f := spec.f
	return {
		"pos": left.lerp(right, (1.0 - f) * 0.5),
		"dir": dir,
		"pair": spec.pair,
		"yellow": spec.yellow,
	}


# @AI:FN <=_build_intersection_surface ; one vertex group per junction arm face
# @AI:INVARIANT frame mirrors _append_anchor_spec: band_sign 1 maps positive offsets to c_left
# @AI:WHY slot geometry not paint rows: deleting a paint keeps its vertex pickable
func _cache_junction_anchors(nid: int, node: NodeInfo, sink: PaintSink) -> void:
	var groups: Array = []
	for arm in node.arms:
		var group: Array = []
		for spec in _arm_anchor_specs(arm, 1.0):
			group.append(_anchor_from_spec(spec, arm.c_left, arm.c_right, -arm.tangent))
		groups.append(group)
	sink.anchors[nid] = groups


# @AI:FN <=_build_custom_lines, _rebuild_highlight ; anchor reference -> entry, empty when stale
# @AI:WHY empty dictionary: Vector3.ZERO is a legal road position near the origin
func _resolve_anchor(ref: Dictionary) -> Dictionary:
	var nid := int(ref.get("node", -1))
	if not _paint_anchors.has(nid):
		return {}
	var groups: Array = _paint_anchors[nid]
	var group := int(ref.get("group", -1))
	if group < 0 or group >= groups.size():
		return {}
	var list: Array = groups[group]
	var index := int(ref.get("index", -1))
	if index < 0 or index >= list.size():
		return {}
	var entry: Dictionary = list[index]
	return entry


# @AI:FN <=set_hover_anchor ; identity compare ignores the resolved position
func _same_anchor(a: Dictionary, b: Dictionary) -> bool:
	if a.is_empty() and b.is_empty():
		return true
	return (
		int(a.get("node", -1)) == int(b.get("node", -2))
		and int(a.get("group", -1)) == int(b.get("group", -2))
		and int(a.get("index", -1)) == int(b.get("index", -2))
	)


# @AI:FN <=main.gd line tool ; nearest face vertex under the cursor, empty when none
func pick_paint_anchor(point: Vector3, max_dist: float) -> Dictionary:
	var best: Dictionary = {}
	var best_distance := max_dist
	for nid in _paint_anchors:
		var groups: Array = _paint_anchors[nid]
		for group in groups.size():
			var list: Array = groups[group]
			for index in list.size():
				var pos: Vector3 = list[index]["pos"]
				var distance := RoadGeometry.flat_distance(point, pos)
				if distance < best_distance:
					best_distance = distance
					best = {"node": nid, "group": group, "index": index, "pos": pos}
	return best


# @AI:FN <=main.gd line tool ; two vertex picks become one painted link, repeat removes it
# @AI:INVARIANT links store anchor indices: road edits move the paint, deleted vertices drop it
func add_custom_line(a: Dictionary, b: Dictionary, form := RoadEdge.MarkingForm.SOLID, color := RoadEdge.MarkingColor.AUTO, pattern := RoadEdge.MarkingPattern.AUTO) -> bool:
	if graph == null or a.is_empty() or b.is_empty():
		return false
	# @AI:WHY toggle: linking an already linked vertex pair deletes that paint
	var existing := graph.find_custom_marking(a, b)
	if existing != -1:
		graph.remove_custom_marking(existing)
		return false
	graph.add_custom_marking(a, b, form, color, pattern, curve_percent_from_ratio(custom_line_curve_ratio))
	return true
