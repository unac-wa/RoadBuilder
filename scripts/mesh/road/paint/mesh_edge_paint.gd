class_name MeshEdgePaint
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_edge_paint|deps=context/mesh_context.gd,marking_row.gd,edge_paint_context.gd,curve_sample.gd,node_info.gd,surface_builder.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd|callers=job/mesh_dispatch.gd,job/mesh_pipeline.gd,road_mesh_builder.gd|risk=5
#@ai:tags=mesh,edge.sweep,sweep.span,sidewalk,selection,marking,stop.line,direction.arrow,arrow.sticker,lane.tint,median,strip,rail,delete.set
# @AI:INVARIANT paint order: MARK_Y > TINT_Y > ROAD_Y, all defined in context/mesh_context.gd
# @AI:INVARIANT a worker writes this part only through MeshPaintJob, never a context field

# @AI:VAR injected context: graph, snapshot, caches, constants and the shared paint primitives
var ctx: MeshContext
# @AI:VAR constant aliases: every value is defined in context/mesh_context.gd only
const CURB_HEIGHT := MeshContext.CURB_HEIGHT
const TINT_Y := MeshContext.TINT_Y
const MARK_Y := MeshContext.MARK_Y
const UP := MeshContext.UP
const MIN_SIDEWALK := MeshContext.MIN_SIDEWALK
const MIN_SIDEWALK_SPAN := MeshContext.MIN_SIDEWALK_SPAN
const SELECTION_INSET := MeshContext.SELECTION_INSET
const SELECTION_LIFT := MeshContext.SELECTION_LIFT
const MIN_MARKING_SPAN := MeshContext.MIN_MARKING_SPAN
const BOUNDARY_HALF_WIDTH := MeshContext.BOUNDARY_HALF_WIDTH
const EDGE_LINE_INSET := MeshContext.EDGE_LINE_INSET
const EDGE_LINE_MIN_CLEAR := MeshContext.EDGE_LINE_MIN_CLEAR
const MIN_EDGE_OFFSET := MeshContext.MIN_EDGE_OFFSET
const LINE_WIDTH := MeshContext.LINE_WIDTH
const LANE_TINT_CLAMP := MeshContext.LANE_TINT_CLAMP
const MIN_TINT_WIDTH := MeshContext.MIN_TINT_WIDTH
const ARROW_STICKER_LIFT := MeshContext.ARROW_STICKER_LIFT
const ARROW_STICKER_SEGMENT := MeshContext.ARROW_STICKER_SEGMENT
const ZEBRA_START_PAD := MeshContext.ZEBRA_START_PAD
const STOP_LINE_GAP := MeshContext.STOP_LINE_GAP
const STOP_LINE_WIDTH := MeshContext.STOP_LINE_WIDTH
const DASH_LOOP_LIMIT := MeshContext.DASH_LOOP_LIMIT


# @AI:INVARIANT layer heights and mesh layer vars live in context/mesh_context.gd
# @AI:INVARIANT paint order: MARK_Y > TINT_Y > ROAD_Y, defined in context/mesh_context.gd


# @AI:VAR direction arrow base units in centimetres: docs/02_road_mesh/纵向标线标准_GB5768.3-2025.md 图 10, scaled by length / 3 m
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


# @AI:BLOCK tags=edge,sweep,sweep.span,sidewalk,selection
# @AI:SCHEMA points/laterals/stations/offsets share one index; stations are true arc positions
class SweepSpan:
	var points := PackedVector3Array()
	var laterals := PackedVector3Array()
	var stations := PackedFloat64Array()
	var offsets := PackedFloat64Array()


	# @AI:FN <=_slice_sweep ; append one interpolated cut
	func append_cut(curve: CurveSample, point: Vector3, lateral: Vector3, station: float) -> void:
		points.append(point)
		laterals.append(lateral)
		stations.append(station)
		offsets.append(curve.offset_at(station))


# @AI:FN <=rebuild per edge ; one span table, asphalt ribbon +/-hw, then left/right sidewalks
# @AI:INVARIANT asphalt and sidewalks meet their connecting patches at the exact trim
# @AI:WHY sidewalk walls only at outer edges + dead ends: junction corners get patches
func build_edge_surface(eid: int, curve: CurveSample, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder) -> void:
	var edge := ctx.snap_edge(eid)
	if edge == null:
		return
	var half_width := curve.half_width
	var span := _build_sweep_span(curve, curve.trim_a, curve.total - curve.trim_b)
	if span.points.size() >= 2:
		_build_surface_ribbon(span, half_width, ROAD_Y, sidewalk if edge.is_sidewalk() else asphalt)
	if edge.is_sidewalk():
		return
	# @AI:WHY both sidewalks empty => skip wall work entirely (lane-only visual)
	if edge.sidewalk_left <= MIN_SIDEWALK and edge.sidewalk_right <= MIN_SIDEWALK:
		return
	var port_a := _gore_port(eid, curve.a)
	var port_b := _gore_port(eid, curve.b)
	_build_sidewalk_side(curve, span, sidewalk, 1.0, edge.sidewalk_left, port_a, port_b)
	_build_sidewalk_side(curve, span, sidewalk, -1.0, edge.sidewalk_right, port_a, port_b)


# 预检和网格工作线程读取同一份冻结的补片端面。单断面两侧均由补片延续。
func _gore_port(eid: int, nid: int) -> RampPlan.Port:
	if ctx.snap == null:
		return null
	var group := ctx.snap.junction(nid)
	if group == null or not group.ramp:
		return null
	var node: NodeInfo = ctx.snap.info.get(group.rep)
	if node == null or node.ramp_plan == null:
		return null
	var plan := node.ramp_plan
	if eid == plan.double_edge:
		return plan.port_double
	return plan.port_branch if eid == plan.branch_edge else null


func _set_sweep_end(span: SweepSpan, curve: CurveSample, index: int, station: float) -> void:
	span.points[index] = RoadGeometry.point_at_station(curve, station)
	span.laterals[index] = RoadMeshGeometry.face_lateral(curve, station)
	span.stations[index] = station
	span.offsets[index] = curve.offset_at(station)


# @AI:FN <=build_edge_surface ; one clip + lateral + offset pass, reused by both sidewalks
# @AI:WHY one table per edge: the sidewalks only inset their ends, so their middle samples match
func _build_sweep_span(curve: CurveSample, from_s: float, to_s: float) -> SweepSpan:
	var span := SweepSpan.new()
	span.points = RoadGeometry.clip_curve(curve, from_s, to_s)
	var count := span.points.size()
	if count < 2:
		return span
	span.laterals = RoadCurveFrames.build_laterals(span.points, curve, from_s, to_s)
	span.stations.resize(count)
	span.offsets.resize(count)
	var s := from_s
	for i in count:
		if i > 0:
			s += RoadGeometry.flat_distance(span.points[i - 1], span.points[i])
		span.stations[i] = s
		span.offsets[i] = curve.offset_at(s)
	_set_sweep_end(span, curve, 0, from_s)
	_set_sweep_end(span, curve, count - 1, to_s)
	return span


# @AI:FN <=_build_sidewalk_side ; ends interpolated, middle shared with the asphalt span
# @AI:WHY never ctx.snap to the nearest sample: the inset runs 0.3~3m, snapping would open a corner gap
func _slice_sweep(curve: CurveSample, span: SweepSpan, from_s: float, to_s: float) -> SweepSpan:
	var slice := SweepSpan.new()
	if span.points.size() < 2:
		return slice
	slice.append_cut(curve, RoadGeometry.point_at_station(curve, from_s), _station_lateral(curve, from_s), from_s)
	for i in span.points.size():
		var station := span.stations[i]
		if station <= from_s + RoadGeometry.MIN_LENGTH or station >= to_s - RoadGeometry.MIN_LENGTH:
			continue
		slice.points.append(span.points[i])
		slice.laterals.append(span.laterals[i])
		slice.stations.append(station)
		slice.offsets.append(span.offsets[i])
	slice.append_cut(curve, RoadGeometry.point_at_station(curve, to_s), _station_lateral(curve, to_s), to_s)
	if not curve.has_cubic_frames():
		_refine_cut_laterals(slice)
	return slice


# @AI:FN <=_slice_sweep ; lateral at an interpolated cut, mirrors build_laterals end frames
func _station_lateral(curve: CurveSample, s: float) -> Vector3:
	return RoadMeshGeometry.face_lateral(curve, s)


# @AI:FN <=_slice_sweep ; rebuild the ring beside each cut, its neighbour is the moved cut point
# @AI:WHY the master table saw a full step neighbour there, the cut ring must match the old span
func _refine_cut_laterals(slice: SweepSpan) -> void:
	var count := slice.points.size()
	if count < 3:
		return
	slice.laterals[1] = _chord_lateral(slice.points[0], slice.points[2])
	slice.laterals[count - 2] = _chord_lateral(slice.points[count - 3], slice.points[count - 1])


# @AI:FN <=_refine_cut_laterals ; side dir of one chord, mirrors calc_tangents + calc_sidedirs
func _chord_lateral(from: Vector3, to: Vector3) -> Vector3:
	var dir := to - from
	if dir.length() < RoadGeometry.MIN_LENGTH:
		dir = Vector3.FORWARD
	return RoadGeometry.lateral(dir.normalized()).normalized()


# @AI:FN <=build_edge_surface ; one two-corner ring per sample, shared by neighbouring quads
# @AI:WHY ring cache: segment i's end ring is segment i+1's start ring, so each corner is built once
func _build_surface_ribbon(span: SweepSpan, half_width: float, road_y: float, surface: SurfaceBuilder) -> void:
	var count := span.points.size()
	var left_ring := PackedVector3Array()
	var right_ring := PackedVector3Array()
	left_ring.resize(count)
	right_ring.resize(count)
	for i in count:
		var point := span.points[i]
		var lateral := span.laterals[i]
		var offset := span.offsets[i]
		left_ring[i] = RoadGeometry.at_height(point + lateral * (offset - half_width), road_y)
		right_ring[i] = RoadGeometry.at_height(point + lateral * (offset + half_width), road_y)
	for i in range(count - 1):
		surface.add_quad(left_ring[i], left_ring[i + 1], right_ring[i + 1], right_ring[i], UP)


# @AI:FN <=build_edge_surface twice (left/right) ; one sidewalk ribbon + walls + caps
# @AI:WHY inset per side: corner patch owns the pocket square, ribbon starts past it
func _build_sidewalk_side(curve: CurveSample, span: SweepSpan, sidewalk: SurfaceBuilder, sign: float, sw_width: float, port_a: RampPlan.Port, port_b: RampPlan.Port) -> void:
	if sw_width <= MIN_SIDEWALK:
		return
	var from_inset := curve.inset_left_a if sign > 0.0 else curve.inset_right_a
	var to_inset := curve.inset_left_b if sign > 0.0 else curve.inset_right_b
	var from_s := curve.trim_a + from_inset
	var to_s := curve.total - curve.trim_b - to_inset
	if to_s - from_s < MIN_SIDEWALK_SPAN:
		return
	var slice := _slice_sweep(curve, span, from_s, to_s)
	var count := slice.points.size()
	if count < 2:
		return
	var half_width := curve.half_width
	var inner_foot := PackedVector3Array()
	var outer_foot := PackedVector3Array()
	var inner_top := PackedVector3Array()
	var outer_top := PackedVector3Array()
	inner_foot.resize(count)
	outer_foot.resize(count)
	inner_top.resize(count)
	outer_top.resize(count)
	var gore_a := port_a != null and port_a.gore_side == sign
	var gore_b := port_b != null and port_b.gore_side == sign
	var dead_a := ctx.snap_degree(curve.a) <= 1
	var dead_b := ctx.snap_degree(curve.b) <= 1
	var last := count - 1
	var narrowing := (gore_a and not port_a.walk_normal.is_zero_approx()) or (gore_b and not port_b.walk_normal.is_zero_approx())
	for i in count:
		var point := slice.points[i]
		var lateral := slice.laterals[i]
		var offset := slice.offsets[i]
		inner_foot[i] = point + lateral * (offset + half_width * sign)
		outer_foot[i] = point + lateral * (offset + (half_width + sw_width) * sign)
		inner_top[i] = RoadGeometry.at_height(inner_foot[i], CURB_HEIGHT)
	if narrowing:
		if gore_a:
			_taper_sidewalk(port_a, sw_width, slice, inner_foot, outer_foot, dead_b)
		if gore_b:
			_taper_sidewalk(port_b, sw_width, slice, inner_foot, outer_foot, dead_a)
	for i in count:
		outer_top[i] = RoadGeometry.at_height(outer_foot[i], CURB_HEIGHT)
	for i in range(count - 1):
		sidewalk.add_quad(inner_top[i], inner_top[i + 1], outer_top[i + 1], outer_top[i], UP)
		sidewalk.add_wall(inner_foot[i], inner_foot[i + 1], CURB_HEIGHT, -slice.laterals[i] * sign)
		var normal := slice.laterals[i] * sign
		if narrowing:
			normal = RoadGeometry.lateral(RoadGeometry.flat_normalized(outer_foot[i + 1] - outer_foot[i])) * sign
		sidewalk.add_wall(outer_foot[i], outer_foot[i + 1], CURB_HEIGHT, normal)
	if dead_a or gore_a:
		sidewalk.add_wall(inner_foot[0], outer_foot[0], CURB_HEIGHT,
			-RoadGeometry.travel_from_lateral(slice.laterals[0]))
	if dead_b or gore_b:
		sidewalk.add_wall(inner_foot[last], outer_foot[last], CURB_HEIGHT,
			RoadGeometry.travel_from_lateral(slice.laterals[last]))


# 从端面向外，仅收窄到第一处可恢复原宽的横断面。远端有接缝时保留其原宽。
func _taper_sidewalk(port: RampPlan.Port, width: float, slice: SweepSpan, inner: PackedVector3Array, outer: PackedVector3Array, free_end: bool) -> void:
	var last := inner.size() - 1
	for step in (inner.size() if free_end else last):
		var i := step if port.at_a else last - step
		var across := slice.laterals[i] * port.gore_side
		var limit := port.sidewalk_width(inner[i], across, width)
		if limit >= width:
			break
		if limit < inner[i].distance_to(outer[i]):
			outer[i] = inner[i] + across * limit


# @AI:FN <=road_mesh_builder._flush_selection when ctx.selected_edge valid ; translucent ribbon inset from trims
# @AI:WHY lift above MARK_Y: selection must read over paint and crosswalks
func build_selection_ribbon(curve: CurveSample, selection: SurfaceBuilder) -> void:
	var from_s := curve.trim_a + SELECTION_INSET
	var to_s := curve.total - curve.trim_b - SELECTION_INSET
	var clipped := RoadGeometry.clip_curve(curve, from_s, to_s)
	if clipped.size() < 2:
		return
	var half_width := curve.half_width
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
	var edge := ctx.snap_edge(eid)
	if edge == null or edge.is_sidewalk():
		return
	var a_deg := _paint_degree(curve.a)
	var b_deg := _paint_degree(curve.b)
	var span := ctx.marking_span(curve, edge)
	var s0 := span.x
	var s1 := span.y
	if s1 - s0 < MIN_MARKING_SPAN:
		return
	var half_width := curve.half_width
	var lane_group := edge.lane_group
	var lane_total := lane_group.total_width()
	var lane_offset := lane_group.offset
	var paint := EdgePaintContext.new()
	paint.edge = edge
	paint.curve = curve
	paint.white = white
	paint.yellow = yellow
	paint.orange = orange
	paint.s0 = s0
	paint.s1 = s1
	paint.a_deg = a_deg
	paint.b_deg = b_deg
	paint.solid_len = edge.stop_solid
	paint.seam_a = ctx.seam_has_transition(info, curve.a)
	paint.seam_b = ctx.seam_has_transition(info, curve.b)
	# @AI:VAR interior boundaries: AUTO follows _auto_boundary (direction + lane kinds)
	var cursor := -lane_total * 0.5
	for lane_index in lane_group.lanes.size():
		var lane := lane_group.lanes[lane_index]
		if lane_index > 0:
			var boundary := cursor + lane_offset
			if absf(boundary) + BOUNDARY_HALF_WIDTH <= half_width - EDGE_LINE_INSET:
				# @AI:WHY setback pockets: a receded lane drags its two boundaries back with it
				var auto := ctx.auto_boundary(edge, lane_index)
				_paint_marking(paint, lane_index, boundary + MeshMarkingRules.median_line_shift(lane_group.lanes, lane_index), LINE_WIDTH, auto.x, auto.y, auto.z,
					ctx.boundary_approach(edge, lane_index, false),
					ctx.boundary_approach(edge, lane_index, true), true,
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
		_paint_marking(paint, RoadEdge.SLOT_LANE_LEFT, layout_left, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE, false, false, false, trim_la, trim_lb)
	if absf(layout_right) < half_width - EDGE_LINE_MIN_CLEAR:
		_paint_marking(paint, RoadEdge.SLOT_LANE_RIGHT, layout_right, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE, false, false, false, trim_ra, trim_rb)
	var edge_offset := half_width - EDGE_LINE_INSET
	if edge_offset > MIN_EDGE_OFFSET:
		_paint_marking(paint, RoadEdge.SLOT_CURB_LEFT, edge_offset, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE, false, false, false)
		_paint_marking(paint, RoadEdge.SLOT_CURB_RIGHT, -edge_offset, LINE_WIDTH, RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE, false, false, false)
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
				ctx.build_lane_tint(lane_start, lane_end, tint_s0, tint_s1, curve, target)
		cursor += lane.width
	_build_stop_lines(curve, paint)
	_build_direction_arrows(curve, paint, lane_group, s0, s1)




# @AI:FN <=_build_edge_markings ; paint one slot by its MarkingForm rows
# @AI:INVARIANT offset already includes lane_offset
func _paint_marking(paint: EdgePaintContext, slot: int, offset: float, width: float, auto_form: int, auto_color: int, auto_pattern: int, approach_a: bool, approach_b: bool, zoned: bool, trim_a := 0.0, trim_b := 0.0) -> void:
	var edge := paint.edge
	var curve := paint.curve
	# @AI:WHY per end: forward lanes stop at the a face, reverse lanes at the b face
	var s0 := minf(paint.s1, paint.s0 + trim_a)
	var s1 := maxf(s0, paint.s1 - trim_b)
	var a_deg := paint.a_deg
	var b_deg := paint.b_deg
	var solid_len := paint.solid_len
	var seam_a := paint.seam_a
	var seam_b := paint.seam_b
	var color := ctx.slot_color(edge, slot, auto_color)
	var rows := MeshMarkingRules.form_rows(edge.get_marking_form(slot), offset, width, auto_form, color, edge.get_marking_pattern(slot), auto_pattern)
	# @AI:WHY rows differ only by offset: clip + shifts are row-invariant, compute once per slot
	var span_clipped := RoadGeometry.clip_curve(curve, s0, s1)
	var span_offsets := RoadCurveFrames.point_offsets(span_clipped, s0, curve)
	for row in rows:
		var builder := paint.builder_for(row.color)
		var row_offset := row.offset
		var row_width := row.width
		var dash_len := row.dash_len
		if dash_len > 0.0:
			if zoned and row.zoned:
				ctx.draw_dashed_boundary(row_offset, s0, s1, curve, builder, row_width, dash_len, row.dash_period, a_deg, b_deg, solid_len, approach_a, approach_b, seam_a, seam_b)
			else:
				ctx.draw_offset_line(row_offset, s0, s1, curve, builder, row_width, true, dash_len, row.dash_period, span_clipped, span_offsets)
		else:
			ctx.draw_offset_line(row_offset, s0, s1, curve, builder, row_width, false, 0.0, 0.0, span_clipped, span_offsets)


# @AI:FN <=_build_edge_markings ; one stop line per approaching lane, always drawn
# @AI:INVARIANT inside end = lane partition, outside end = curb line: meets the centre paint
# @AI:WHY per lane: one skewed quad failed on asymmetric lanes and curved arms
func _build_stop_lines(curve: CurveSample, paint: EdgePaintContext) -> void:
	var edge := paint.edge
	var form := edge.get_marking_form(RoadEdge.SLOT_STOP_LINE)
	if form == RoadEdge.MarkingForm.NONE:
		return
	var color := ctx.slot_color(edge, RoadEdge.SLOT_STOP_LINE, RoadEdge.MarkingColor.WHITE)
	var painter := paint.builder_for(color)
	var a_deg := _paint_degree(curve.a)
	var b_deg := _paint_degree(curve.b)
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
	var shape := MeshMarkingRules.dash_shape(resolved)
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
	var from_points := MeshRibbon.offset_points(clipped, from_offset, Vector3.ZERO, Vector3.ZERO, curve, s_lo, point_offsets)
	var to_points := MeshRibbon.offset_points(clipped, to_offset, Vector3.ZERO, Vector3.ZERO, curve, s_lo, point_offsets)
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
func _build_direction_arrows(curve: CurveSample, paint: EdgePaintContext, lane_group: LaneGroup, s0: float, s1: float) -> void:
	var lane_total := lane_group.total_width()
	if lane_total <= RoadGeometry.EPS:
		return
	var painter := paint.white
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
		if ctx.arrow_sticker_key(arrow, length) >= 0:
			continue
		var scale := length / Lane.ARROW_BASE_LENGTH
		# @AI:WHY bbox span: a turn arrow is wider than its head base, so the curb test needs the real reach
		if absf(center) + _arrow_cm(_arrow_half_span_cm(arrow), scale) > half_width - EDGE_LINE_INSET:
			continue
		var at_a := lane.forward
		var tip := _arrow_tip_station(curve, paint.edge, paint.a_deg, paint.b_deg, lane, at_a)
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
# @AI:VAR per-edge sticker quads: eid -> (key:int -> (cell:Vector2i -> SurfaceBuilder))
var _arrow_edge_parts: Dictionary[int, Dictionary] = {}
# @AI:VAR cell ownership: key:int -> (cell:Vector2i -> (eid:int -> bool))
var _arrow_cell_owners: Dictionary[int, Dictionary] = {}


# @AI:FN <=road_mesh_builder._setup_arrow_stickers ; drop every cached decal of the previous layer set
# @AI:WHY a kept overlay plan would upload the quads of the previous sticker table
func reset_arrow_decals() -> void:
	_arrow_edge_parts.clear()
	_arrow_cell_owners.clear()
	for key: int in ctx.arrow_sticker_layers:
		ctx.overlay_cells.erase(ctx.overlay_id_arrow(key))


# @AI:FN <=job/mesh_pipeline.gd:_step_rebuild CUSTOM phase ; repaint the sticker decals of this job scope only
# @AI:INVARIANT decals read live edge lane data, so arrow type / width edits need no worker pass
# @AI:WHY per-edge cache: a curve drag used to reproject every arrow of the whole network
# @AI:VAR full: a full job owns no delete scope and re-checks every cached edge
# @AI:VAR deleted: edge ids the graph delete queue recorded, empty on an edit without removals
func rebuild_arrow_stickers(scope: PackedInt32Array, full := false, deleted: Dictionary = {}) -> void:
	if ctx.arrow_sticker_layers.is_empty():
		return
	_prune_arrow_parts(full, deleted)
	if scope.is_empty():
		return
	var touched: Dictionary[int, Dictionary] = {}
	for eid in scope:
		_arrow_drop_edge(eid, touched)
	var paint_needed: Dictionary[int, bool] = {}
	for eid in scope:
		var curve: CurveSample = ctx.edge_curves.get(eid)
		if curve == null:
			continue
		var edge := ctx.snap_edge(eid)
		if edge == null:
			continue
		var builders: Dictionary[int, Dictionary] = {}
		for key: int in ctx.arrow_sticker_layers:
			builders[key] = {}
		_build_edge_arrow_stickers(eid, curve, edge, builders, paint_needed)
		_arrow_store_edge(eid, builders, touched)
	_commit_arrow_cells(touched)
	# @AI:WHY handed to the builder: this class sits below it and cannot reach the job scope
	ctx.arrow_paint_needed = paint_needed


# @AI:FN <=rebuild_arrow_stickers ; forget one edge's quads, its cells join the repaint set
func _arrow_drop_edge(eid: int, touched: Dictionary[int, Dictionary]) -> void:
	var parts: Dictionary = _arrow_edge_parts.get(eid, {})
	for key in parts:
		var owner_cells: Dictionary = _arrow_cell_owners.get(int(key), {})
		var buckets: Dictionary = parts[key]
		for cell in buckets:
			var owners: Dictionary = owner_cells.get(cell, {})
			owners.erase(eid)
			if owners.is_empty():
				owner_cells.erase(cell)
			_touch_arrow_cell(touched, int(key), cell)
		_arrow_cell_owners[int(key)] = owner_cells
	_arrow_edge_parts.erase(eid)


# @AI:FN <=rebuild_arrow_stickers ; keep one edge's quads and register its cell ownership
func _arrow_store_edge(eid: int, builders: Dictionary[int, Dictionary], touched: Dictionary[int, Dictionary]) -> void:
	var stored := {}
	for key in builders:
		var buckets: Dictionary = builders[key]
		if buckets.is_empty():
			continue
		stored[int(key)] = buckets
		var owner_cells: Dictionary = _arrow_cell_owners.get(int(key), {})
		for cell in buckets:
			var owners: Dictionary = owner_cells.get(cell, {})
			owners[eid] = true
			owner_cells[cell] = owners
			_touch_arrow_cell(touched, int(key), cell)
		_arrow_cell_owners[int(key)] = owner_cells
	if not stored.is_empty():
		_arrow_edge_parts[eid] = stored


# @AI:FN <=_arrow_drop_edge, _arrow_store_edge ; one (sticker key, base cell) pair, dedup
func _touch_arrow_cell(touched: Dictionary[int, Dictionary], key: int, cell: Vector2i) -> void:
	var cells: Dictionary = touched.get(key, {})
	cells[cell] = true
	touched[key] = cells


# @AI:FN <=rebuild_arrow_stickers ; recompose the touched cells only
func _commit_arrow_cells(touched: Dictionary[int, Dictionary]) -> void:
	for key in touched:
		var cells: Dictionary = touched[key]
		for cell in cells:
			_commit_arrow_cell(int(key), cell)


# @AI:FN <=_commit_arrow_cells ; one overlay cell from its owner quads, empty clears the chunk
# @AI:INVARIANT mirrors _commit_overlay: the cell is marked dirty, the drain swaps its mesh
func _commit_arrow_cell(key: int, cell: Vector2i) -> void:
	var id := ctx.overlay_id_arrow(key)
	var cells: Dictionary = ctx.overlay_cells.get(id, {})
	var owner_cells: Dictionary = _arrow_cell_owners.get(key, {})
	var owners: Dictionary = owner_cells.get(cell, {})
	var surface: SurfaceBuilder = null
	if not owners.is_empty():
		surface = SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		for eid in owners:
			var parts: Dictionary = _arrow_edge_parts.get(int(eid), {})
			var buckets: Dictionary = parts.get(key, {})
			var part: SurfaceBuilder = buckets.get(cell)
			if part != null:
				surface.append_from(part)
	if surface == null or surface.is_empty():
		cells.erase(cell)
	else:
		cells[cell] = surface
	ctx.overlay_cells[id] = cells
	ctx.overlay_dirty[cell] = true
	ctx.enqueue_overlay(cell)


# @AI:FN <=rebuild_arrow_stickers ; drop quads of edges that vanished
# @AI:WHY delete set: an incremental job prunes the recorded ids, the sticker cache is never scanned
func _prune_arrow_parts(full: bool, deleted: Dictionary) -> void:
	if _arrow_edge_parts.is_empty():
		return
	var touched: Dictionary[int, Dictionary] = {}
	if full:
		for eid in _arrow_edge_parts.keys():
			if not ctx.graph.edges.has(eid):
				_arrow_drop_edge(int(eid), touched)
	else:
		for key in deleted:
			var eid := int(key)
			if _arrow_edge_parts.has(eid):
				_arrow_drop_edge(eid, touched)
	_commit_arrow_cells(touched)


# @AI:FN <=rebuild_arrow_stickers ; one decal group per sticker-backed lane
func _build_edge_arrow_stickers(eid: int, curve: CurveSample, edge: RoadEdge, builders: Dictionary, paint_needed: Dictionary) -> void:
	if edge.is_sidewalk():
		return
	var a_deg := _paint_degree(curve.a)
	var b_deg := _paint_degree(curve.b)
	var span := ctx.marking_span(curve, edge)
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
		if arrow == Lane.Arrow.NONE:
			continue
		var limit := lane_group.speed_limits[lane_index] if lane_index < lane_group.speed_limits.size() else 0
		var length := Lane.arrow_length(lane.arrow_size, limit)
		var key := ctx.arrow_sticker_key(arrow, length)
		if key < 0:
			# @AI:WHY report: this shape falls back to the vector marking, only a geometry job repaints it
			paint_needed[eid] = true
			continue
		var texture: Texture2D = ctx.arrow_stickers[key]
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
# @AI:INVARIANT one quad per strip segment, routed to the sector cell holding its centre
func _paint_arrow_sticker(buckets: Dictionary, curve: CurveSample, center: float, tail_s: float, length: float, half_span: float, at_a: bool) -> void:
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
		var p0 := RoadGeometry.at_height(a0, lift)
		var p1 := RoadGeometry.at_height(b0, lift)
		var p2 := RoadGeometry.at_height(b1, lift)
		var p3 := RoadGeometry.at_height(a1, lift)
		ctx.overlay_bucket(buckets, (p0 + p1 + p2 + p3) * 0.25).add_band_quad(
			p0, p1, p2, p3, UP,
			Vector2(0.0, v0), Vector2(0.0, v1), Vector2(1.0, v1), Vector2(1.0, v0))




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
	# @AI:WHY own setback first: the median retreat must join the flank retreats, not be dropped
	var trim := lane.setback if lane.forward == at_a else 0.0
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
	var left := MeshMarkingRules.flow_forward(lanes, slot - 1, -1)
	var right := MeshMarkingRules.flow_forward(lanes, slot, 1)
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


# @AI:VAR layer names of the MeshPaintJob tables: values defined in context/mesh_context.gd only
const LAYER_ASPHALT := MeshContext.LAYER_ASPHALT
const LAYER_SIDEWALK := MeshContext.LAYER_SIDEWALK
const LAYER_WHITE := MeshContext.LAYER_WHITE
const LAYER_YELLOW := MeshContext.LAYER_YELLOW
const LAYER_ORANGE := MeshContext.LAYER_ORANGE
const LAYER_BUS := MeshContext.LAYER_BUS
const LAYER_BIKE := MeshContext.LAYER_BIKE
const LAYER_MEDIAN_GREEN := MeshContext.LAYER_MEDIAN_GREEN
const LAYER_MEDIAN_RAIL := MeshContext.LAYER_MEDIAN_RAIL

# @AI:FN <=_build_edge_markings, _build_stop_lines, _build_edge_arrow_stickers ; ramp ports behave like plain ends
# @AI:WHY ramp member degree reports 3 for dead-end caps; stop lines and zebra pads must stay off the port
func _paint_degree(nid: int) -> int:
	if ctx.is_ramp_node(nid):
		return 0
	return ctx.snap_degree(nid)


# @AI:FN <=job/mesh_dispatch.gd:_run_mesh_task ; one edge of a task: surface, median and paint rows
# @AI:INVARIANT writes job.layers and job.sink only: the worker never sees a SectorLayer
# @AI:WHY paint_only skips surface and median: a marking row edit cannot change the swept geometry
func build_edge(job: MeshPaintJob, eid: int, curve: CurveSample, paint_only: bool) -> void:
	if paint_only:
		_build_edge_markings(eid, curve, job.info, job.layer(LAYER_WHITE, SurfaceBuilder.MARKING_UV_SCALE), job.layer(LAYER_YELLOW, SurfaceBuilder.MARKING_UV_SCALE), job.layer(LAYER_ORANGE, SurfaceBuilder.MARKING_UV_SCALE), job.layer(LAYER_BUS, SurfaceBuilder.ASPHALT_UV_SCALE), job.layer(LAYER_BIKE, SurfaceBuilder.ASPHALT_UV_SCALE))
		return
	build_edge_surface(eid, curve, job.layer(LAYER_ASPHALT, SurfaceBuilder.ASPHALT_UV_SCALE), job.layer(LAYER_SIDEWALK, SurfaceBuilder.SIDEWALK_UV_SCALE))
	# @AI:WHY sidewalk uv scale: joined medians must match the edge strip builders
	var edge: RoadEdge = ctx.snap_edge(eid)
	if edge != null and not edge.is_sidewalk():
		_build_edge_median(edge, curve, job.layer(LAYER_MEDIAN_GREEN, SurfaceBuilder.SIDEWALK_UV_SCALE), job.layer(LAYER_MEDIAN_RAIL, SurfaceBuilder.SIDEWALK_UV_SCALE))
	_build_edge_markings(eid, curve, job.info, job.layer(LAYER_WHITE, SurfaceBuilder.MARKING_UV_SCALE), job.layer(LAYER_YELLOW, SurfaceBuilder.MARKING_UV_SCALE), job.layer(LAYER_ORANGE, SurfaceBuilder.MARKING_UV_SCALE), job.layer(LAYER_BUS, SurfaceBuilder.ASPHALT_UV_SCALE), job.layer(LAYER_BIKE, SurfaceBuilder.ASPHALT_UV_SCALE))


# @AI:VAR constant aliases: values are defined in the mesh context only
const ROAD_Y := MeshContext.ROAD_Y


# @AI:BLOCK tags=median,strip,rail
# @AI:FN <=_task_edge ; raised strips for every median lane, one builder per kind
# @AI:INVARIANT strip bands follow the lane layout, clamped inside the asphalt like paint
func _build_edge_median(edge: RoadEdge, curve: CurveSample, green: SurfaceBuilder, rail: SurfaceBuilder) -> void:
	var span := ctx.marking_span(curve, edge)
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
	build_median_strip_points(lo_points, hi_points, kind, builder, true)


# @AI:FN <=_build_median_strip, _build_median_band ; strip between two boundary polylines
# @AI:INVARIANT lo_points is the right boundary, hi_points the left one of the strip
# @AI:WHY shared body: edge strips and transition bands must loft identically
func build_median_strip_points(lo_points: PackedVector3Array, hi_points: PackedVector3Array, kind: int, builder: SurfaceBuilder, caps: bool) -> void:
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
const MEDIAN_GREEN_HEIGHT := MeshContext.MEDIAN_GREEN_HEIGHT
const MEDIAN_RAIL_HEIGHT := MeshContext.MEDIAN_RAIL_HEIGHT
const MEDIAN_RAIL_LOWER := MeshContext.MEDIAN_RAIL_LOWER
const MEDIAN_RAIL_UPPER := MeshContext.MEDIAN_RAIL_UPPER
const MEDIAN_RAIL_POST_STEP := MeshContext.MEDIAN_RAIL_POST_STEP
const MIN_MEDIAN_WIDTH := MeshContext.MIN_MEDIAN_WIDTH
