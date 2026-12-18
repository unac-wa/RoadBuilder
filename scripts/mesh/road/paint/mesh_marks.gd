class_name MeshMarks
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_marks|deps=context/mesh_context.gd,paint/mesh_edge_paint.gd,paint/mesh_node_paint.gd,seam_spec.gd,arm_info.gd,paint_sink.gd,signal_spec.gd,traffic_light_system.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd|callers=job/mesh_dispatch.gd,job/mesh_pipeline.gd,road_mesh_builder.gd|risk=5
#@ai:tags=mesh,median,transition.marking,anchor,hover,highlight,pick,crosswalk,zebra,custom.line,bezier,traffic.light,seam,arm.face
# @AI:INVARIANT hover state lives in the context: this part only reads and rewrites it
# @AI:INVARIANT a hover change re-uploads the cyan layer only; no rebuild is triggered here
# @AI:INVARIANT worker path: pick rows leave through MeshPaintJob.sink, the main thread merges them

# @AI:VAR injected context and the two main-thread Node owners this part publishes into
var ctx: MeshContext
# @AI:VAR hover layer: MeshLayer node child, owned by road_mesh_builder.gd
var highlight_layer: MeshLayer
# @AI:VAR signal poles: TrafficLightSystem node child, owned by road_mesh_builder.gd
var traffic: TrafficLightSystem
# @AI:VAR median strip body: edge strips and seam bands must loft identically
var edge_paint: MeshEdgePaint
# @AI:VAR nid -> cached signal specs; scoped jobs recompute only their own junctions
# @AI:SCHEMA traffic_specs: nid:int -> Array[SignalSpec]
var traffic_specs: Dictionary[int, Array] = {}
# @AI:VAR set when a deleted junction leaves the cache: the next traffic pass must rebuild
var traffic_dirty := true
# @AI:VAR constant aliases: every value is defined in context/mesh_context.gd only
const MARK_Y := MeshContext.MARK_Y
const UP := MeshContext.UP
const CURVE_STEP_LENGTH := MeshContext.CURVE_STEP_LENGTH
const DEGREE_PASS_THROUGH := MeshContext.DEGREE_PASS_THROUGH
const MIN_MARKING_SPAN := MeshContext.MIN_MARKING_SPAN
const MIN_MARKING_SEGMENT := MeshContext.MIN_MARKING_SEGMENT
const BOUNDARY_HALF_WIDTH := MeshContext.BOUNDARY_HALF_WIDTH
const EDGE_LINE_INSET := MeshContext.EDGE_LINE_INSET
const EDGE_LINE_MIN_CLEAR := MeshContext.EDGE_LINE_MIN_CLEAR
const MIN_EDGE_OFFSET := MeshContext.MIN_EDGE_OFFSET
const LINE_WIDTH := MeshContext.LINE_WIDTH
const LANE_TINT_CLAMP := MeshContext.LANE_TINT_CLAMP
const MIN_TINT_WIDTH := MeshContext.MIN_TINT_WIDTH
const OVERLAY_CUSTOM_WHITE := MeshContext.OVERLAY_CUSTOM_WHITE
const OVERLAY_CUSTOM_YELLOW := MeshContext.OVERLAY_CUSTOM_YELLOW
const OVERLAY_CUSTOM_ORANGE := MeshContext.OVERLAY_CUSTOM_ORANGE
const MIN_MEDIAN_WIDTH := MeshContext.MIN_MEDIAN_WIDTH
const TRANSITION_MARK_MATCH := MeshContext.TRANSITION_MARK_MATCH
const TRANSITION_MARK_MARGIN := MeshContext.TRANSITION_MARK_MARGIN
const CENTRE_MARK_PAIR := MeshContext.CENTRE_MARK_PAIR
const HIGHLIGHT_LIFT := MeshContext.HIGHLIGHT_LIFT
const HIGHLIGHT_WIDTH_PAD := MeshContext.HIGHLIGHT_WIDTH_PAD
const ANCHOR_DOT_HALF := MeshContext.ANCHOR_DOT_HALF
const CUSTOM_LINE_WIDTH := MeshContext.CUSTOM_LINE_WIDTH
const CUSTOM_LINE_LIFT := MeshContext.CUSTOM_LINE_LIFT
const CUSTOM_LINE_CURVE_RATIO := MeshContext.CUSTOM_LINE_CURVE_RATIO
const CUSTOM_LINE_CURVE_MAX := MeshContext.CUSTOM_LINE_CURVE_MAX
const CUSTOM_LINE_CURVE_RATIO_MAX := MeshContext.CUSTOM_LINE_CURVE_RATIO_MAX
const ZEBRA_START_PAD := MeshContext.ZEBRA_START_PAD
const ZEBRA_WIDTH := MeshContext.ZEBRA_WIDTH
const ZEBRA_PITCH_MIN := MeshContext.ZEBRA_PITCH_MIN
const ZEBRA_PITCH_MAX := MeshContext.ZEBRA_PITCH_MAX
const ZEBRA_PITCH_TARGET := MeshContext.ZEBRA_PITCH_TARGET
const ZEBRA_SIDE_PAD := MeshContext.ZEBRA_SIDE_PAD
const ZEBRA_EDGE_PAD := MeshContext.ZEBRA_EDGE_PAD
const STOP_LINE_GAP := MeshContext.STOP_LINE_GAP
const STOP_LINE_WIDTH := MeshContext.STOP_LINE_WIDTH
const CURB_HEIGHT := MeshContext.CURB_HEIGHT
const CROSSWALK_LINE_WIDTH := MeshContext.CROSSWALK_LINE_WIDTH
const ZEBRA_STRIPE_LIMIT := MeshContext.ZEBRA_STRIPE_LIMIT
const CROSSWALK_PICK_BIAS := MeshContext.CROSSWALK_PICK_BIAS
const CUSTOM_PICK_BIAS := MeshContext.CUSTOM_PICK_BIAS




# @AI:BLOCK tags=transition.median,median.run,strip.points,pairing
# @AI:FN <=_build_transition ; joins both faces' median runs across a deg-2 seam
# @AI:INVARIANT run fractions use the arm frame of _add_slot_specs: b-end arms mirror it
# @AI:WHY one face without medians tapers to a point instead of a floating stub
func build_transition_median(nid: int, start_arm: ArmInfo, end_arm: ArmInfo, left_points: PackedVector3Array, right_points: PackedVector3Array, green: SurfaceBuilder, rail: SurfaceBuilder) -> void:
	if ctx.graph == null or not ctx.snap_transition_median(nid):
		return
	if left_points.size() < 2 or right_points.size() < 2:
		return
	var start_runs := _arm_median_runs(start_arm, -1.0)
	var end_runs := _arm_median_runs(end_arm, 1.0)
	if start_runs.is_empty() and end_runs.is_empty():
		return
	for band in _pair_median_runs(start_runs, end_runs, ctx.snap_transition_median_pairs(nid)):
		var builder := rail if int(band["kind"]) == Lane.Kind.MEDIAN_RAIL else green
		_build_median_band(
			left_points, right_points,
			float(band["lo0"]), float(band["hi0"]), float(band["lo1"]), float(band["hi1"]),
			int(band["kind"]), builder)


# @AI:FN <=_build_transition_median ; one face-fraction run per median lane
# @AI:INVARIANT same lane frame as _build_edge_median: offset + accumulated lane widths
func _arm_median_runs(arm: ArmInfo, band_sign: float) -> Array[Dictionary]:
	var runs: Array[Dictionary] = []
	if ctx.graph == null or arm.half_width <= RoadGeometry.EPS:
		return runs
	var edge: RoadEdge = ctx.snap_edge(arm.edge_id)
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


# @AI:FN <=_pair_median_runs ; consume the per node manual rows of ctx.graph.transition_median_pairs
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
	edge_paint.build_median_strip_points(lo_points, hi_points, kind, builder, false)







# @AI:BLOCK tags=transition.marking,anchor,spec
# @AI:FN <=_build_transition ; paint the seam by pairing both faces' marking lists
# @AI:INVARIANT mirrors _build_edge_markings: every road line is painted here
# @AI:WHY pair by face fraction: raw offsets belong to two different road widths
# @AI:HAZARD strict slot pairing alone dropped lines on lane count, offset and width changes
func build_transition_markings(nid: int, start_arm: ArmInfo, end_arm: ArmInfo, left_points: PackedVector3Array, right_points: PackedVector3Array, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, sink: PaintSink) -> void:
	var painters: Dictionary[int, SurfaceBuilder] = {
		RoadEdge.MarkingColor.WHITE: white,
		RoadEdge.MarkingColor.YELLOW: yellow,
		RoadEdge.MarkingColor.ORANGE: orange,
	}
	var start_specs := arm_marking_specs(start_arm, -1.0)
	var end_specs := arm_marking_specs(end_arm, 1.0)
	# @AI:WHY cache from slot geometry: vertices must survive a NONE paint
	_cache_transition_anchors(
		nid, start_arm, end_arm,
		_arm_anchor_specs(start_arm, -1.0), _arm_anchor_specs(end_arm, 1.0),
		left_points, right_points, sink)
	if start_specs.is_empty() or end_specs.is_empty():
		return
	var matches := pair_specs(start_specs, end_specs)
	for pairing in matches:
		var from_spec: SeamSpec = pairing["from"]
		var to_spec: SeamSpec = pairing["to"]
		# @AI:WHY node override: the seam style is stored on the node, never on the roads
		var override := ctx.snap_transition_form(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot)
		var override_color := ctx.snap_transition_color(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot)
		var override_pattern := ctx.snap_transition_pattern(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot)
		_draw_transition_mark(nid, left_points, right_points, from_spec, to_spec, painters, override, override_color, override_pattern, sink)


# @AI:FN <=_build_transition_markings ; slot pairing first, face fraction fallback for leftovers
# @AI:WHY a dropped or merged lane has no equal slot: its line must still reach the far face
# @AI:INVARIANT every spec of both faces joins at least one pairing
func pair_specs(start_specs: Array[SeamSpec], end_specs: Array[SeamSpec]) -> Array[Dictionary]:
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
func arm_marking_specs(arm: ArmInfo, band_sign: float) -> Array[SeamSpec]:
	var specs: Array[SeamSpec] = []
	var edge: RoadEdge = ctx.snap_edge(arm.edge_id)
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
				var auto := ctx.auto_boundary(edge, lane_index)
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
	var color := ctx.slot_color(edge, slot, auto_color)
	var pattern := edge.get_marking_pattern(slot)
	var rows := MeshMarkingRules.form_rows(edge.get_marking_form(slot), offset, width, auto_form, color, pattern, auto_pattern)
	for i in rows.size():
		var row := rows[i]
		var frame := row.offset if arm.at_a else -row.offset
		var f := band_sign * frame / arm.half_width
		if absf(f) > 1.0 - TRANSITION_MARK_MARGIN:
			continue
		var is_centre := slot > 0 and ctx.boundary_is_centre(edge, slot)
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
	var edge: RoadEdge = ctx.snap_edge(arm.edge_id)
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
				var auto := ctx.auto_boundary(edge, lane_index)
				var centre := ctx.boundary_is_centre(edge, lane_index)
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
func _draw_transition_mark(nid: int, left_points: PackedVector3Array, right_points: PackedVector3Array, from: SeamSpec, to: SeamSpec, painters: Dictionary[int, SurfaceBuilder], override: int, override_color: int, override_pattern: int, sink: PaintSink) -> void:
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
	var from_edge: RoadEdge = ctx.snap_edge(from.edge)
	if from_edge != null:
		var from_at_a := from.at_a
		phase_advance = ctx.road_dash_advance(from_edge, from.edge, from_at_a, from.slot)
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
			var painter := ctx.paint_builder(painters, row.color)
			var points := MeshRibbon.transition_band_points(left_points, right_points, f0, f1, row.offset)
			if row.dash_len > 0.0:
				_draw_transition_dashes(painter, points, row.width, row.dash_len, row.dash_period, phase_advance, phase_sign)
			else:
				MeshRibbon.draw_solid_polyline(painter, points, row.width)
		return
	# @AI:WHY AUTO draws per paired row: patterns already expanded into separate strands
	var painter := ctx.paint_builder(painters, auto_color)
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





# @AI:FN <=_build_intersection_surface ; one vertex group per junction arm face
# @AI:INVARIANT frame mirrors _append_anchor_spec: band_sign 1 maps positive offsets to c_left
# @AI:WHY slot geometry not paint rows: deleting a paint keeps its vertex pickable
func cache_junction_anchors(nid: int, node: NodeInfo, sink: PaintSink) -> void:
	var groups: Array = []
	for arm in node.arms:
		var group: Array = []
		for spec in _arm_anchor_specs(arm, 1.0):
			group.append(_anchor_from_spec(spec, arm.c_left, arm.c_right, -arm.tangent))
		groups.append(group)
	sink.anchors[nid] = groups


# @AI:FN <=_build_custom_lines, paint/mesh_marks.gd:rebuild_highlight ; anchor reference -> entry, empty when stale
# @AI:WHY empty dictionary: Vector3.ZERO is a legal road position near the origin
func _resolve_anchor(ref: Dictionary) -> Dictionary:
	var nid := int(ref.get("node", -1))
	if not ctx.paint_anchors.has(nid):
		return {}
	var groups: Array = ctx.paint_anchors[nid]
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
	for nid in ctx.paint_anchors:
		var groups: Array = ctx.paint_anchors[nid]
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
	if ctx.graph == null or a.is_empty() or b.is_empty():
		return false
	# @AI:WHY toggle: linking an already linked vertex pair deletes that paint
	# @AI:WHY 循环删干净: 旧存档或重复写入会留下同一对的多行, 只删一行会让"再次点击即删除"失效
	var existing := ctx.graph.find_custom_marking(a, b)
	if existing != -1:
		while existing != -1:
			ctx.graph.remove_custom_marking(existing)
			existing = ctx.graph.find_custom_marking(a, b)
		return false
	ctx.graph.add_custom_marking(a, b, form, color, pattern, MeshContext.curve_percent_from_ratio(ctx.custom_line_curve_ratio))
	return true



# @AI:INVARIANT hover state lives in context/mesh_context.gd: this layer only reads and rewrites it
# @AI:INVARIANT a hover change re-uploads the cyan layer only; no rebuild is triggered here


# @AI:BLOCK tags=hover,highlight,lane.hover
# @AI:FN <=main.gd lane hover ; highlight one lane band of the selected edge
func set_hover_lane(index: int) -> void:
	if ctx.hover_lane == index:
		return
	ctx.hover_lane = index
	rebuild_highlight()


# @AI:FN <=main_base.gd:_sync_lane_highlight ; persistent band under the HUD-selected lane
func set_selected_lane(index: int) -> void:
	if ctx.selected_lane_highlight == index:
		return
	ctx.selected_lane_highlight = index
	rebuild_highlight()


# @AI:FN <=main.gd marking hover ; highlight one painted slot of the selected edge
func set_hover_marking(slot: int) -> void:
	if ctx.hover_marking == slot:
		return
	ctx.hover_marking = slot
	rebuild_highlight()


# @AI:FN <=main.gd line tool ; hovered vertex, empty dictionary clears
func set_hover_anchor(anchor: Dictionary) -> void:
	if _same_anchor(ctx.hover_anchor_ref, anchor):
		return
	ctx.hover_anchor_ref = anchor.duplicate()
	rebuild_highlight()


# @AI:FN <=main.gd line tool ; first picked vertex stays lit until the second pick
func set_pending_anchor(anchor: Dictionary) -> void:
	if _same_anchor(ctx.pending_anchor_ref, anchor):
		return
	ctx.pending_anchor_ref = anchor.duplicate()
	rebuild_highlight()


# @AI:FN <=selection_presenter.gd:_build_junction_markings ; AUTO colour of a custom link reads its anchors
func anchor_is_yellow(ref: Dictionary) -> bool:
	var anchor := _resolve_anchor(ref)
	return bool(anchor.get("yellow", false))


# @AI:FN <=main.gd tool switch ; line tool shows every exposed vertex
func set_show_anchors(on: bool) -> void:
	if ctx.show_anchors == on:
		return
	ctx.show_anchors = on
	rebuild_highlight()



# @AI:BLOCK tags=pick,marking,spatial
# @AI:FN <=main.gd line tool ; nearest painted row under the cursor, null when none
# @AI:WHY slot centrelines only: dashed gaps still hover, the click only needs to graze the paint
func pick_marking(point: Vector3, max_dist: float) -> PaintMark:
	var best: PaintMark = null
	var best_distance := max_dist
	if ctx.graph == null:
		return best
	ctx.ensure_spatial()
	for eid in ctx.spatial.query_segment(point, point, max_dist):
		if not ctx.graph.edges.has(eid):
			continue
		var curve: CurveSample = ctx.edge_curves.get(eid)
		if curve == null:
			continue
		var found := _pick_edge_marking(eid, ctx.graph.edges[eid], curve, point, best_distance)
		if found != null:
			best_distance = found.distance
			best = found
	for paint in ctx.transition_paints:
		# @AI:WHY stale cache window: a just deleted seam must not hover before the rebuild lands
		if ctx.graph.get_transition_form(
			int(paint["node"]), int(paint["edge_a"]), int(paint["slot_a"]),
			int(paint["edge_b"]), int(paint["slot_b"])) == RoadEdge.MarkingForm.NONE:
			continue
		var points: PackedVector3Array = paint["points"]
		var distance := RoadCurveFrames.distance_to_polyline(point, points)
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.TRANSITION
		best.node = int(paint["node"])
		best.edge_a = int(paint["edge_a"])
		best.slot_a = int(paint["slot_a"])
		best.edge_b = int(paint["edge_b"])
		best.slot_b = int(paint["slot_b"])
		best.distance = distance
	for paint in ctx.crosswalk_paints:
		var distance := _crosswalk_distance(point, paint)
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.CROSSWALK
		best.node = int(paint["node"])
		best.edge = int(paint["edge"])
		best.slot = int(paint["slot"])
		best.distance = distance
	for paint in ctx.custom_paints:
		var points: PackedVector3Array = paint["points"]
		var distance := RoadCurveFrames.distance_to_polyline(point, points) - CUSTOM_PICK_BIAS
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.CUSTOM
		best.id = int(paint["id"])
		best.distance = distance
	return best


# @AI:FN <=pick_marking ; flat distance to the crosswalk box, zero inside
func _crosswalk_distance(point: Vector3, paint: Dictionary) -> float:
	var center: Vector3 = paint["center"]
	var dir: Vector3 = paint["dir"]
	var lat: Vector3 = paint["lat"]
	var delta := point - center
	# @AI:WHY flattened: picking runs on the plan plane, so deck elevation must not bias the reach
	delta.y = 0.0
	var flat_dir := Vector3(dir.x, 0.0, dir.z)
	if flat_dir.length() > RoadGeometry.MIN_LENGTH:
		dir = flat_dir.normalized()
	var along := maxf(absf(delta.dot(dir)) - float(paint["length"]) * 0.5, 0.0)
	var across := maxf(absf(delta.dot(lat)) - float(paint["half"]), 0.0)
	return sqrt(along * along + across * across) + CROSSWALK_PICK_BIAS


# @AI:FN <=pick_marking ; closest paintable slot of one edge, stop line included
func _pick_edge_marking(eid: int, edge: RoadEdge, curve: CurveSample, point: Vector3, max_dist: float) -> PaintMark:
	var best: PaintMark = null
	var best_distance := max_dist
	var span := ctx.marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SEGMENT:
		return best
	var clipped := RoadGeometry.clip_curve(curve, span.x, span.y)
	if clipped.size() < 2:
		return best
	var slots: PackedInt32Array = []
	for i in range(1, edge.lane_group.lanes.size()):
		slots.append(i)
	slots.append(RoadEdge.SLOT_LANE_LEFT)
	slots.append(RoadEdge.SLOT_LANE_RIGHT)
	slots.append(RoadEdge.SLOT_CURB_LEFT)
	slots.append(RoadEdge.SLOT_CURB_RIGHT)
	# @AI:WHY every slot shares one clip: shifts depend on span.x only, cache them once
	var row_offsets := RoadCurveFrames.point_offsets(clipped, span.x, curve)
	for slot in slots:
		if edge.get_marking_form(slot) == RoadEdge.MarkingForm.NONE:
			continue
		var geometry := ctx.slot_geometry(edge, slot, curve.half_width)
		if not geometry.valid:
			continue
		var points := MeshRibbon.offset_points(clipped, geometry.offset, Vector3.ZERO, Vector3.ZERO, curve, span.x, row_offsets)
		var distance := RoadCurveFrames.distance_to_polyline(point, points)
		if distance < best_distance:
			best_distance = distance
			best = PaintMark.new()
			best.kind = PaintMark.Kind.EDGE
			best.edge = eid
			best.slot = slot
			best.distance = distance
	if edge.get_marking_form(RoadEdge.SLOT_STOP_LINE) != RoadEdge.MarkingForm.NONE:
		var stop := _pick_stop_line(point, curve, edge, best_distance)
		if stop < best_distance:
			best = PaintMark.new()
			best.kind = PaintMark.Kind.EDGE
			best.edge = eid
			best.slot = RoadEdge.SLOT_STOP_LINE
			best.distance = stop
	return best


# @AI:FN <=_pick_edge_marking ; nearest of the two junction approach stop bands
func _pick_stop_line(point: Vector3, curve: CurveSample, edge: RoadEdge, max_dist: float) -> float:
	if curve.half_width - EDGE_LINE_INSET <= MIN_EDGE_OFFSET:
		return INF
	var best := INF
	if ctx.graph.degree(curve.a) >= 3:
		var reach_a := ZEBRA_START_PAD + edge.get_crosswalk_length(false) + STOP_LINE_GAP
		best = minf(best, _stop_band_distance(point, curve, curve.trim_a + reach_a))
	if ctx.graph.degree(curve.b) >= 3:
		var reach_b := ZEBRA_START_PAD + edge.get_crosswalk_length(true) + STOP_LINE_GAP
		best = minf(best, _stop_band_distance(point, curve, curve.total - curve.trim_b - reach_b - STOP_LINE_WIDTH))
	return best if best <= max_dist else INF


# @AI:FN <=_pick_stop_line ; flat distance from the point to the full-width stop band
func _stop_band_distance(point: Vector3, curve: CurveSample, station: float) -> float:
	var clipped := RoadGeometry.clip_curve(curve, station, station + STOP_LINE_WIDTH)
	if clipped.size() < 2:
		return INF
	var middle := (clipped[0] + clipped[clipped.size() - 1]) * 0.5
	# @AI:WHY drop the deck elevation: the pick point lives on the plan plane, not the deck
	middle.y = point.y
	var dir := clipped[clipped.size() - 1] - clipped[0]
	if dir.length() < RoadGeometry.MIN_LENGTH:
		return INF
	var curb := curve.half_width - EDGE_LINE_INSET
	var lat := RoadGeometry.lateral(dir.normalized())
	return RoadGeometry.distance_to_segment(point, middle + lat * curb, middle - lat * curb)


# @AI:FN <=main.gd line tool ; cyan overlay for the hovered paint, null clears it
func set_hover_paint(mark: PaintMark) -> void:
	if _same_paint(ctx.hover_paint, mark):
		return
	ctx.hover_paint = mark
	rebuild_highlight()


# @AI:FN <=set_hover_paint ; identity compare: pick results carry a distance key
func _same_paint(a: PaintMark, b: PaintMark) -> bool:
	if a == null or b == null:
		return a == b
	if a.kind != b.kind:
		return false
	if a.kind == PaintMark.Kind.TRANSITION:
		return (
			a.node == b.node
			and a.edge_a == b.edge_a and a.slot_a == b.slot_a
			and a.edge_b == b.edge_b and a.slot_b == b.slot_b
		)
	if a.kind == PaintMark.Kind.CUSTOM:
		return a.id == b.id
	return a.edge == b.edge and a.slot == b.slot



# @AI:BLOCK tags=highlight,paint
# @AI:FN <=rebuild_highlight ; highlight one hovered row, transition or crosswalk paint
func _build_paint_highlight(mark: PaintMark, builder: SurfaceBuilder) -> void:
	if mark == null:
		return
	if mark.kind == PaintMark.Kind.TRANSITION:
		var paint := _find_transition_paint(mark)
		if paint.is_empty():
			return
		_highlight_polyline(paint["points"], float(paint["width"]), builder)
		return
	if mark.kind == PaintMark.Kind.CROSSWALK:
		var crosswalk := _find_crosswalk_paint(mark.edge, mark.slot)
		if crosswalk.is_empty():
			return
		_highlight_crosswalk(crosswalk, builder)
		return
	if mark.kind == PaintMark.Kind.CUSTOM:
		var custom := _find_custom_paint(mark.id)
		if custom.is_empty():
			return
		_highlight_polyline(custom["points"], CUSTOM_LINE_WIDTH, builder)
		return
	var eid := mark.edge
	if not ctx.graph.edges.has(eid):
		return
	var curve: CurveSample = ctx.edge_curves.get(eid)
	if curve == null:
		return
	_build_marking_highlight(ctx.graph.edges[eid], curve, mark.slot, builder)


# @AI:FN <=_build_paint_highlight ; cached transition paint by its two source slots
func _find_transition_paint(mark: PaintMark) -> Dictionary:
	for paint in ctx.transition_paints:
		if (
			int(paint["node"]) == mark.node
			and int(paint["edge_a"]) == mark.edge_a
			and int(paint["slot_a"]) == mark.slot_a
			and int(paint["edge_b"]) == mark.edge_b
			and int(paint["slot_b"]) == mark.slot_b
		):
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; cached crosswalk box by edge + end slot
func _find_crosswalk_paint(edge: int, slot: int) -> Dictionary:
	for paint in ctx.crosswalk_paints:
		if int(paint["edge"]) == edge and int(paint["slot"]) == slot:
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; one padded cyan quad over the whole crosswalk box
func _highlight_crosswalk(paint: Dictionary, builder: SurfaceBuilder) -> void:
	var center: Vector3 = paint["center"]
	var dir: Vector3 = paint["dir"]
	var lat: Vector3 = paint["lat"]
	var reach := float(paint["half"]) + HIGHLIGHT_WIDTH_PAD * 0.5
	var half := float(paint["length"]) * 0.5 + HIGHLIGHT_WIDTH_PAD * 0.5
	# @AI:WHY four explicit corners: the overlay must climb with the deck instead of floating flat
	var y := MARK_Y + HIGHLIGHT_LIFT
	builder.add_quad(
		RoadGeometry.at_height(center - dir * half - lat * reach, y),
		RoadGeometry.at_height(center + dir * half - lat * reach, y),
		RoadGeometry.at_height(center + dir * half + lat * reach, y),
		RoadGeometry.at_height(center - dir * half + lat * reach, y), UP)


# @AI:FN <=_build_paint_highlight ; cached custom link centreline by id
func _find_custom_paint(id: int) -> Dictionary:
	for paint in ctx.custom_paints:
		if int(paint["id"]) == id:
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; padded cyan quads along a paint polyline
func _highlight_polyline(points: PackedVector3Array, width: float, builder: SurfaceBuilder) -> void:
	for i in range(points.size() - 1):
		ctx.highlight_quad(builder, points[i], points[i + 1], width + HIGHLIGHT_WIDTH_PAD)


# @AI:FN <=rebuild, set_hover_* ; rebuilds only the cyan hover layer
# @AI:WHY separate from rebuild: HUD hover must not resample the whole network
func rebuild_highlight() -> void:
	if highlight_layer == null:
		return
	var surface := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var edge := ctx.graph.edges.get(ctx.selected_edge) as RoadEdge
	var curve := ctx.edge_curves.get(ctx.selected_edge) as CurveSample
	if edge != null and curve != null:
		if ctx.selected_lane_highlight >= 0 and ctx.selected_lane_highlight < edge.lane_group.lanes.size():
			_build_lane_highlight(edge, curve, ctx.selected_lane_highlight, surface)
		# @AI:WHY dedupe: hover and selection paint the same band and would z-fight
		if ctx.hover_lane >= 0 and ctx.hover_lane != ctx.selected_lane_highlight and ctx.hover_lane < edge.lane_group.lanes.size():
			_build_lane_highlight(edge, curve, ctx.hover_lane, surface)
		if ctx.hover_marking != 0:
			if ctx.hover_marking == RoadEdge.SLOT_CROSSWALK_A or ctx.hover_marking == RoadEdge.SLOT_CROSSWALK_B:
				var crosswalk := _find_crosswalk_paint(ctx.selected_edge, ctx.hover_marking)
				if not crosswalk.is_empty():
					_highlight_crosswalk(crosswalk, surface)
			else:
				_build_marking_highlight(edge, curve, ctx.hover_marking, surface)
	if ctx.show_anchors:
		for nid in ctx.paint_anchors:
			var groups: Array = ctx.paint_anchors[nid]
			for group in groups.size():
				var list: Array = groups[group]
				for entry in list:
					var pos: Vector3 = entry["pos"]
					_add_anchor_quad(pos, surface, ANCHOR_DOT_HALF)
	if not ctx.hover_anchor_ref.is_empty():
		var hover := _resolve_anchor(ctx.hover_anchor_ref)
		if not hover.is_empty():
			_add_anchor_quad(hover["pos"], surface, ANCHOR_DOT_HALF * 1.8)
	if not ctx.pending_anchor_ref.is_empty():
		var pending := _resolve_anchor(ctx.pending_anchor_ref)
		if not pending.is_empty():
			_add_anchor_quad(pending["pos"], surface, ANCHOR_DOT_HALF * 1.8)
	if ctx.hover_paint != null:
		_build_paint_highlight(ctx.hover_paint, surface)
	highlight_layer.upload(surface)



# @AI:BLOCK tags=highlight,lane
# @AI:FN <=rebuild_highlight ; whole lane band, clamped to the curb like the tint
func _build_lane_highlight(edge: RoadEdge, curve: CurveSample, index: int, builder: SurfaceBuilder) -> void:
	var span := ctx.marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SPAN:
		return
	var half := curve.half_width
	var lane_group := edge.lane_group
	var cursor := -lane_group.total_width() * 0.5 + lane_group.offset
	for i in index:
		cursor += lane_group.lanes[i].width
	var lane_start := clampf(cursor, -half + LANE_TINT_CLAMP, half - LANE_TINT_CLAMP)
	var lane_end := clampf(cursor + lane_group.lanes[index].width, -half + LANE_TINT_CLAMP, half - LANE_TINT_CLAMP)
	if lane_end - lane_start < MIN_TINT_WIDTH:
		return
	ctx.build_lane_tint(lane_start, lane_end, span.x, span.y, curve, builder, MeshContext.LANE_HIGHLIGHT_LIFT)


# @AI:FN <=rebuild_highlight ; highlight one slot by its painted rows, dashed or not
func _build_marking_highlight(edge: RoadEdge, curve: CurveSample, slot: int, builder: SurfaceBuilder) -> void:
	if slot == RoadEdge.SLOT_STOP_LINE:
		_build_stop_highlight(edge, curve, builder)
		return
	var span := ctx.marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SEGMENT:
		return
	var geometry := ctx.slot_geometry(edge, slot, curve.half_width)
	if not geometry.valid:
		return
	var clipped := RoadGeometry.clip_curve(curve, span.x, span.y)
	if clipped.size() < 2:
		return
	var color := ctx.slot_color(edge, slot, geometry.color)
	var rows := MeshMarkingRules.form_rows(edge.get_marking_form(slot), geometry.offset, geometry.width, geometry.form, color, edge.get_marking_pattern(slot), geometry.pattern)
	# @AI:WHY rows share one clip: shifts depend on span.x only, cache them once
	var row_offsets := RoadCurveFrames.point_offsets(clipped, span.x, curve)
	for row in rows:
		var points := MeshRibbon.offset_points(clipped, row.offset, Vector3.ZERO, Vector3.ZERO, curve, span.x, row_offsets)
		for i in range(points.size() - 1):
			ctx.highlight_quad(builder, points[i], points[i + 1], row.width + HIGHLIGHT_WIDTH_PAD)


# @AI:FN <=_build_marking_highlight ; stop line row: one band across the carriageway per approach
func _build_stop_highlight(edge: RoadEdge, curve: CurveSample, builder: SurfaceBuilder) -> void:
	if edge.get_marking_form(RoadEdge.SLOT_STOP_LINE) == RoadEdge.MarkingForm.NONE:
		return
	var curb := curve.half_width - EDGE_LINE_INSET
	if curb <= MIN_EDGE_OFFSET:
		return
	var reach_a := ZEBRA_START_PAD + edge.get_crosswalk_length(false) + STOP_LINE_GAP
	var reach_b := ZEBRA_START_PAD + edge.get_crosswalk_length(true) + STOP_LINE_GAP
	if ctx.graph.degree(curve.a) >= 3:
		_highlight_stop_band(curve, curb, curve.trim_a + reach_a, builder)
	if ctx.graph.degree(curve.b) >= 3:
		_highlight_stop_band(curve, curb, curve.total - curve.trim_b - reach_b - STOP_LINE_WIDTH, builder)


# @AI:FN <=_build_stop_highlight ; full-width quad strip at one stop position
# @AI:WHY mirrors _build_lane_tint: same clip, shared shift table, same quad winding
func _highlight_stop_band(curve: CurveSample, curb: float, s0: float, builder: SurfaceBuilder) -> void:
	ctx.build_lane_tint(curb, -curb, s0, s0 + STOP_LINE_WIDTH, curve, builder, MARK_Y + HIGHLIGHT_LIFT)


# @AI:FN <=rebuild_highlight ; anchor dot
# @AI:WHY pos.y kept: the slot dot must sit on the deck edge of a graded junction, not on the ground
func _add_anchor_quad(pos: Vector3, builder: SurfaceBuilder, half: float) -> void:
	var y := MARK_Y + HIGHLIGHT_LIFT * 2.0
	builder.add_quad(
		RoadGeometry.at_height(Vector3(pos.x - half, pos.y, pos.z - half), y),
		RoadGeometry.at_height(Vector3(pos.x - half, pos.y, pos.z + half), y),
		RoadGeometry.at_height(Vector3(pos.x + half, pos.y, pos.z + half), y),
		RoadGeometry.at_height(Vector3(pos.x + half, pos.y, pos.z - half), y), UP)





# @AI:BLOCK tags=crosswalk,traffic,zebra
# @AI:FN <=rebuild ; zebra stripes per junction arm, form read from the edge's end slot
# @AI:WHY s0=trim+0.8 clears the hull edge; stripes 0.45m wide with an adaptive 0.6~0.8m gap
# @AI:WHY stop lines live on the road segment, not in this crosswalk block
# @AI:FN <=road_mesh_builder._task_node ; single node scope, worker thread
# @AI:INVARIANT pickup rows go to sink: the builder cache is written by the main thread only
func _build_crosswalks(info: Dictionary[int, NodeInfo], white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, sink: PaintSink) -> void:
	var painters: Dictionary[int, SurfaceBuilder] = {
		RoadEdge.MarkingColor.WHITE: white,
		RoadEdge.MarkingColor.YELLOW: yellow,
		RoadEdge.MarkingColor.ORANGE: orange,
	}
	var yv := Vector3(0.0, MARK_Y, 0.0)
	for nid in info:
		var node: NodeInfo = info[nid]
		if not node.is_junction():
			continue
		# @AI:WHY ramp: patch owns markings, no zebra across a merge or diverge mouth
		if node.ramp:
			continue
		if not ctx.snap_crosswalk(nid):
			continue
		for arm in node.arms:
			# @AI:WHY absorbed arms own no face: the hull bridges their mouth, a zebra there floats
			if arm.absorbed:
				continue
			var edge: RoadEdge = ctx.snap_edge(arm.edge_id)
			if edge == null:
				continue
			# @AI:WHY arm.at_a, not edge.b == nid: a junction group arm leaves its own member node
			var slot := RoadEdge.SLOT_CROSSWALK_A if arm.at_a else RoadEdge.SLOT_CROSSWALK_B
			var form := edge.get_marking_form(slot)
			if form == RoadEdge.MarkingForm.NONE:
				continue
			var color := edge.get_marking_color(slot)
			if color == RoadEdge.MarkingColor.AUTO:
				color = RoadEdge.MarkingColor.WHITE
			var painter := ctx.paint_builder(painters, color)
			var reach := arm.half_width - ZEBRA_EDGE_PAD
			if reach <= MIN_EDGE_OFFSET:
				continue
			var band := edge.get_crosswalk_length(not arm.at_a)
			var pad := node.get_trim(arm.edge_id) + ZEBRA_START_PAD
			var dir := arm.dir
			# @AI:WHY curve frame: tangent and elevation must both follow the ribbon under the paint
			var face_y := (arm.c_left.y + arm.c_right.y) * 0.5
			var near_y := face_y
			var far_y := face_y
			# @AI:WHY frozen curve: the worker thread must not read the main thread edge_curves cache
			var curve: CurveSample = ctx.snap_curve(arm.edge_id)
			var center := node.pos + dir * (pad + band * 0.5)
			var near_pos := center - dir * (band * 0.5)
			var far_pos := center + dir * (band * 0.5)
			if curve != null:
				var at_a := arm.at_a
				var face_s := curve.trim_a if at_a else curve.total - curve.trim_b
				var step := 1.0 if at_a else -1.0
				var s_near := face_s + step * ZEBRA_START_PAD
				var s_far := face_s + step * (ZEBRA_START_PAD + band)
				var s_mid := face_s + step * (ZEBRA_START_PAD + band * 0.5)
				dir = RoadCurveFrames.dir_at(curve, s_mid) * step
				# @AI:WHY station frame: curve trim, setback and elevation stay identical to the edge ribbon
				near_pos = RoadGeometry.point_at_station(curve, s_near)
				far_pos = RoadGeometry.point_at_station(curve, s_far)
				near_y = near_pos.y
				far_y = far_pos.y
				center = RoadGeometry.point_at_station(curve, s_mid)
			var lat := RoadGeometry.lateral(dir)
			center.y = (near_y + far_y) * 0.5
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
func _draw_crosswalk_form(center: Vector3, dir: Vector3, lat: Vector3, reach: float, form: int, painters: Dictionary[int, SurfaceBuilder], color: int, yv: Vector3, pattern := RoadEdge.MarkingPattern.AUTO) -> void:
	for row in MeshMarkingRules.form_rows(form, 0.0, CROSSWALK_LINE_WIDTH, RoadEdge.MarkingForm.SOLID, color, pattern):
		var painter := ctx.paint_builder(painters, row.color)
		var shift := row.offset
		# @AI:VAR row offset runs along the arm: strands stay parallel to the crossing line
		var a := center + dir * shift + lat * -reach + yv
		var b := center + dir * shift + lat * reach + yv
		var points: PackedVector3Array = [a, b]
		if row.dash_len > 0.0:
			MeshRibbon.draw_dashed_polyline(painter, points, row.width, row.dash_len, row.dash_period)
		else:
			MeshRibbon.draw_solid_polyline(painter, points, row.width)


# @AI:SYNC traffic_light_system.gd:rebuild
# @AI:FN <=job/mesh_pipeline.gd:_step_rebuild DETAIL ; scoped traffic refresh, flattened only on a change
# @AI:WHY per node cache: only changed approach geometry updates the signal system
func build_traffic(info: Dictionary[int, NodeInfo], scope: PackedInt32Array, full: bool) -> void:
	if traffic == null:
		return
	var changed := full or traffic_dirty
	traffic_dirty = false
	if full:
		traffic_specs.clear()
		for nid in info:
			_cache_traffic_node(info, int(nid))
	else:
		var affected: Dictionary[int, bool] = {}
		for nid in scope:
			affected[nid] = true
			for member in ctx.graph.junction_members(nid):
				affected[member] = true
		for nid in affected:
			if _cache_traffic_node(info, nid):
				changed = true
	if not changed:
		return
	var specs: Array[SignalSpec] = []
	for nid in traffic_specs:
		for spec in traffic_specs[nid]:
			specs.append(spec)
	traffic.rebuild(specs)


# @AI:FN <=build_traffic ; recompute one junction node, true when its signal spec list changed
func _cache_traffic_node(info: Dictionary[int, NodeInfo], nid: int) -> bool:
	var fresh := _traffic_specs_for(info, nid)
	if fresh.is_empty():
		if not traffic_specs.has(nid):
			return false
		traffic_specs.erase(nid)
		return true
	if traffic_specs.has(nid) and _traffic_specs_equal(traffic_specs[nid], fresh):
		return false
	traffic_specs[nid] = fresh
	return true


# @AI:FN <=_cache_traffic_node ; build the signal specs of one junction node
func _traffic_specs_for(info: Dictionary[int, NodeInfo], nid: int) -> Array[SignalSpec]:
	var specs: Array[SignalSpec] = []
	var node: NodeInfo = info.get(nid)
	if node == null or node.arms.is_empty() or node.ramp or not ctx.snap_lights(nid):
		return specs
	var rep := ctx.graph.junction_rep(nid)
	var group := ctx.graph.junction_group(ctx.graph.junction_of(nid))
	if group != null and (group.ramp or (nid != rep and group.panel_members.has(nid))):
		return specs
	if not node.is_junction() and (group == null or ctx.graph.junction_degree(rep) < 3):
		return specs
	var marked_crosswalk := node.is_junction() and ctx.graph.get_junction_crosswalk(nid)
	for arm in node.arms:
		# @AI:WHY absorbed arms: a signal pole would stand inside the bridged hull mouth
		if arm.absorbed:
			continue
		var edge := ctx.snap_edge(arm.edge_id)
		if edge == null:
			edge = ctx.graph.edges.get(arm.edge_id)
			if edge == null:
				continue
		var spec := SignalSpec.new()
		spec.node_id = rep
		spec.edge_id = arm.edge_id
		var crossing_slot := RoadEdge.SLOT_CROSSWALK_A if arm.at_a else RoadEdge.SLOT_CROSSWALK_B
		spec.has_crosswalk = marked_crosswalk and arm.half_width - ZEBRA_EDGE_PAD > MIN_EDGE_OFFSET \
			and edge.get_marking_form(crossing_slot) != RoadEdge.MarkingForm.NONE
		var lanes := edge.lane_group.lanes
		var centers := JunctionDesignRules.lane_centers(edge)
		for slot in lanes.size():
			var lane := lanes[slot]
			if Lane.is_median(lane.kind) or not JunctionDesignRules.lane_enters(arm, lane):
				continue
			spec.lane_slots.append(slot)
			spec.lane_kinds.append(lane.kind)
			spec.lane_offsets.append(JunctionDesignRules.right_offset(arm, centers[slot]))
		var strips := edge.inbound_bike_strips(arm.at_a)
		for strip in strips:
			spec.lane_slots.append(strip)
			spec.lane_kinds.append(Lane.Kind.BIKE)
			spec.lane_offsets.append(JunctionDesignRules.right_offset(arm, strips[strip]))
		if spec.lane_slots.is_empty() and not spec.has_crosswalk:
			continue
		_place_traffic_spec(spec, node, arm, edge)
		specs.append(spec)
	return specs


func _place_traffic_spec(spec: SignalSpec, node: NodeInfo, arm: ArmInfo, edge: RoadEdge) -> void:
	var along := 1.2
	if spec.has_crosswalk:
		along = ZEBRA_START_PAD + edge.get_crosswalk_length(not arm.at_a) * 0.5
	spec.dir = arm.tangent if arm.tangent != Vector3.ZERO else arm.dir
	spec.pos = (arm.c_left + arm.c_right) * 0.5 + spec.dir * along
	var curve := ctx.snap_curve(arm.edge_id)
	if curve == null:
		curve = ctx.edge_curves.get(arm.edge_id)
	if curve != null:
		var step := 1.0 if arm.at_a else -1.0
		var face_s := curve.trim_a if arm.at_a else curve.total - curve.trim_b
		var open_length := maxf(0.0, curve.total - curve.trim_a - curve.trim_b)
		var station := face_s + step * minf(along, open_length * 0.45)
		var tangent := RoadGeometry.flat_normalized(RoadCurveFrames.dir_at(curve, station))
		if tangent != Vector3.ZERO:
			spec.dir = tangent * step
		spec.pos = RoadGeometry.point_at_station(curve, station) \
			+ RoadGeometry.lateral(tangent) * curve.offset_at(station)
	spec.right_pole = arm.half_width + clampf(arm.sidewalk_right * 0.45, 0.15, 1.3)
	spec.left_pole = -(arm.half_width + clampf(arm.sidewalk_left * 0.45, 0.15, 1.3))
	if not spec.lane_slots.is_empty():
		spec.vehicle_pole_pos = _far_signal_pole(spec, node, arm)


func _far_signal_pole(spec: SignalSpec, node: NodeInfo, approach: ArmInfo) -> Vector3:
	var near_pole := spec.pos - RoadGeometry.lateral(spec.dir) * spec.right_pole
	var face_center := approach.c_left.lerp(approach.c_right, 0.5)
	var far_depth := maxf((face_center - node.pos).dot(spec.dir), 0.0)
	var target := near_pole - spec.dir * ((near_pole - node.pos).dot(spec.dir) + far_depth)
	var target_xz := PointUtil.point_to_xz(target)
	var best := near_pole
	var best_dist := INF
	# Follow the actual sidewalk bands so both skewed junctions and T junctions
	# can mount the mast at the far curb.
	for band in mini(node.corner_inner.size(), node.corner_outer.size()):
		var inner := node.corner_inner[band]
		var outer := node.corner_outer[band]
		for i in range(1, mini(inner.size(), outer.size())):
			var a := inner[i - 1].lerp(outer[i - 1], 0.45)
			var b := inner[i].lerp(outer[i], 0.45)
			var t := Geometry2DUtil.closest_param_on_segment(target_xz, PointUtil.point_to_xz(a), PointUtil.point_to_xz(b))
			var point := a.lerp(b, t)
			if (point - node.pos).dot(spec.dir) >= -MIN_EDGE_OFFSET:
				continue
			if inner[i - 1].lerp(inner[i], t).distance_squared_to(point) < 0.01:
				continue
			var dist := target_xz.distance_squared_to(PointUtil.point_to_xz(point))
			if dist < best_dist:
				best_dist = dist
				best = RoadGeometry.at_height(point, CURB_HEIGHT)
	if best_dist < INF:
		return best
	# A road without a corner sidewalk can still mount a pole beside a far arm.
	for arm in node.arms:
		if arm == approach or arm.absorbed or arm.c_left.is_equal_approx(arm.c_right):
			continue
		var outward := arm.tangent if arm.tangent != Vector3.ZERO else arm.dir
		var lateral := RoadGeometry.lateral(outward)
		for side: float in [-1.0, 1.0]:
			var curb := arm.c_left if side > 0.0 else arm.c_right
			var width := arm.sidewalk_left if side > 0.0 else arm.sidewalk_right
			var point := curb + lateral * side * clampf(width * 0.45, 0.15, 1.3)
			if (point - node.pos).dot(spec.dir) >= -MIN_EDGE_OFFSET:
				continue
			var dist := target_xz.distance_squared_to(PointUtil.point_to_xz(point))
			if dist < best_dist:
				best_dist = dist
				best = RoadGeometry.at_height(point, CURB_HEIGHT if width >= 0.15 else 0.0)
	return best


# @AI:FN <=_cache_traffic_node ; exact field compare: equality keeps the cache and skips the rebuild
func _traffic_specs_equal(a: Array, b: Array) -> bool:
	if a.size() != b.size():
		return false
	for i in a.size():
		var x: SignalSpec = a[i]
		var y: SignalSpec = b[i]
		if x.node_id != y.node_id or x.edge_id != y.edge_id or not x.same_layout(y) or not x.same_placement(y):
			return false
	return true


# @AI:FN <=job/mesh_pipeline.gd:_consume_deleted ; a deleted junction leaves the cache and forces a rebuild
func drop_traffic_node(nid: int) -> void:
	if traffic_specs.erase(nid):
		traffic_dirty = true





# @AI:BLOCK tags=custom.line,bezier,tool
# @AI:FN <=rebuild, set_custom_line_curve_ratio ; repaint links only
# @AI:WHY one bucket map per colour: every quad lands in the sector cell that owns it
func rebuild_custom_layer() -> void:
	if not ctx.overlay_layers.has(OVERLAY_CUSTOM_WHITE):
		return
	var white: Dictionary[Vector2i, SurfaceBuilder] = {}
	var yellow: Dictionary[Vector2i, SurfaceBuilder] = {}
	var orange: Dictionary[Vector2i, SurfaceBuilder] = {}
	_build_custom_lines(white, yellow, orange)
	ctx.commit_overlay(OVERLAY_CUSTOM_WHITE, white)
	ctx.commit_overlay(OVERLAY_CUSTOM_YELLOW, yellow)
	ctx.commit_overlay(OVERLAY_CUSTOM_ORANGE, orange)


# @AI:FN <=main.gd line curve slider ; handle length as a chord fraction, 0 = straight
func set_custom_line_curve_ratio(ratio: float) -> void:
	var clamped := clampf(ratio, 0.0, CUSTOM_LINE_CURVE_RATIO_MAX)
	if is_equal_approx(ctx.custom_line_curve_ratio, clamped):
		return
	ctx.custom_line_curve_ratio = clamped
	rebuild_custom_layer()


# @AI:FN <=rebuild_custom_layer ; draw every stored link, dropping those whose vertices vanished
# @AI:INVARIANT ctx.graph.clear reuses node ids: dead links must not rebind to the new network
func _build_custom_lines(white: Dictionary, yellow: Dictionary, orange: Dictionary) -> void:
	ctx.custom_paints.clear()
	var painters: Dictionary[int, Dictionary] = {
		RoadEdge.MarkingColor.WHITE: white,
		RoadEdge.MarkingColor.YELLOW: yellow,
		RoadEdge.MarkingColor.ORANGE: orange,
	}
	var kept: Array[Dictionary] = []
	for link in ctx.graph.custom_markings:
		var a := _resolve_anchor(link["a"])
		var b := _resolve_anchor(link["b"])
		if a.is_empty() or b.is_empty():
			continue
		kept.append(link)
		# @AI:WHY per-link curve: editing one junction link must not bulge its siblings
		var ratio := ctx.custom_line_curve_ratio
		if link.has("curve"):
			ratio = MeshContext.curve_ratio_from_percent(float(link["curve"]))
		var points := _custom_line_points(a["pos"], b["pos"], a["dir"], b["dir"], ratio)
		if points.size() < 2:
			continue
		ctx.custom_paints.append({"id": int(link["id"]), "points": points})
		var form := int(link.get("form", RoadEdge.MarkingForm.SOLID))
		if form == RoadEdge.MarkingForm.AUTO:
			form = RoadEdge.MarkingForm.SOLID
		var color := int(link.get("color", RoadEdge.MarkingColor.AUTO))
		if color == RoadEdge.MarkingColor.AUTO:
			color = RoadEdge.MarkingColor.YELLOW if (bool(a["yellow"]) or bool(b["yellow"])) else RoadEdge.MarkingColor.WHITE
		for row in MeshMarkingRules.form_rows(form, 0.0, CUSTOM_LINE_WIDTH, RoadEdge.MarkingForm.SOLID, color, int(link.get("pattern", RoadEdge.MarkingPattern.AUTO))):
			var target: Dictionary = painters.get(row.color, white)
			var row_points := MeshRibbon.offset_polyline(points, row.offset)
			if row_points.size() < 2:
				continue
			if row.dash_len > 0.0:
				ctx.draw_dashed_polyline_cells(target, row_points, row.width, row.dash_len, row.dash_period, MARK_Y + CUSTOM_LINE_LIFT)
			else:
				ctx.draw_solid_polyline_cells(target, row_points, row.width, MARK_Y + CUSTOM_LINE_LIFT)
	# @AI:WHY silent filter: rebuild is already running, emitting changed would recurse
	if kept.size() != ctx.graph.custom_markings.size():
		ctx.graph.custom_markings = kept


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


# @AI:FN <=job/mesh_dispatch.gd:_build_node ; one junction zebra pass of a task scope
# @AI:INVARIANT pick records leave through job.sink: the context tables belong to the main thread
func build_crosswalks(nid: int, node: NodeInfo, job: MeshPaintJob) -> void:
	var scope: Dictionary[int, NodeInfo] = {}
	scope[nid] = node
	_build_crosswalks(scope, job.layer(LAYER_WHITE, SurfaceBuilder.MARKING_UV_SCALE), job.layer(LAYER_YELLOW, SurfaceBuilder.MARKING_UV_SCALE), job.layer(LAYER_ORANGE, SurfaceBuilder.MARKING_UV_SCALE), job.sink)


# @AI:VAR constant aliases: values are defined in the mesh context only
const LAYER_WHITE := MeshContext.LAYER_WHITE
const LAYER_YELLOW := MeshContext.LAYER_YELLOW
const LAYER_ORANGE := MeshContext.LAYER_ORANGE
