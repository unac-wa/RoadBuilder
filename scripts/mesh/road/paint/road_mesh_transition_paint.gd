class_name RoadMeshTransitionPaint
extends RoadMeshMedian

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_paint_transition|extends=road_mesh_median.gd|deps=road_mesh_median.gd,seam_spec.gd,arm_info.gd,surface_builder.gd,paint_sink.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd|next=road_mesh_anchor_store.gd|risk=5
#@ai:tags=mesh,transition.marking,seam,spec.pairing,dash.continuation,anchor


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
				_add_slot_specs(specs, edge, arm, band_sign, lane_index, boundary + MeshMarkingRules.median_line_shift(lane_group.lanes, lane_index), LINE_WIDTH, auto.x, auto.y, auto.z)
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
	var rows := MeshMarkingRules.form_rows(edge.get_marking_form(slot), offset, width, auto_form, color, pattern, auto_pattern)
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
				_append_anchor_spec(specs, arm, band_sign, lane_index, boundary + MeshMarkingRules.median_line_shift(lane_group.lanes, lane_index), LINE_WIDTH, centre, auto.y == RoadEdge.MarkingColor.YELLOW)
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
	# @AI:WHY deleted seam: no paint record, so hover/click cannot revive an invisible line
	if override == RoadEdge.MarkingForm.NONE:
		return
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
		"points": MeshRibbon.transition_band_points(left_points, right_points, f0, f1, 0.0),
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
		var rows := MeshMarkingRules.form_rows(override, 0.0, width, RoadEdge.MarkingForm.SOLID, auto_color, override_pattern)
		for row in rows:
			var painter := _paint_builder(painters, row.color)
			var points := MeshRibbon.transition_band_points(left_points, right_points, f0, f1, row.offset)
			if row.dash_len > 0.0:
				_draw_transition_dashes(painter, points, row.width, row.dash_len, row.dash_period, phase_advance, phase_sign)
			else:
				MeshRibbon.draw_solid_polyline(painter, points, row.width)
		return
	# @AI:WHY AUTO draws per paired row: patterns already expanded into separate strands
	var painter := _paint_builder(painters, auto_color)
	var points := MeshRibbon.transition_band_points(left_points, right_points, f0, f1, 0.0)
	if dash_len > 0.0:
		_draw_transition_dashes(painter, points, width, dash_len, dash_period, phase_advance, phase_sign)
		return
	MeshRibbon.draw_solid_polyline(painter, points, width)


# @AI:FN <=_draw_transition_mark ; dashed seam in the start road's own phase, direction included
# @AI:INVARIANT the dash spec is never rescaled: a 2-4 line keeps 2 m segments and 4 m gaps
# @AI:WHY no gap flex: re-phasing the whole band on every slide step made segments pop in and out
# @AI:WHY reverse the run when it opposes the road: forward-only dashes keep the pattern in step
func _draw_transition_dashes(painter: SurfaceBuilder, points: PackedVector3Array, width: float, dash_len: float, dash_period: float, advance: float, sign: float) -> void:
	if sign >= 0.0:
		MeshRibbon.draw_dashed_polyline(painter, points, width, dash_len, dash_period, MARK_Y, advance)
		return
	var draw_points := points.duplicate()
	draw_points.reverse()
	MeshRibbon.draw_dashed_polyline(painter, draw_points, width, dash_len, dash_period, MARK_Y, advance - MeshRibbon.polyline_length(points))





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
