class_name MeshMarkingRules

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_marking_rules|deps=road_edge.gd,lane.gd,marking_catalog.gd,marking_row.gd|callers=road_mesh_base.gd,paint/road_mesh_edge_paint.gd,paint/road_mesh_median.gd,paint/road_mesh_crosswalk.gd,paint/road_mesh_transition_paint.gd,paint/road_mesh_custom_paint.gd,paint/road_mesh_highlight.gd,junction/road_mesh_junction_design.gd|risk=4
#@ai:tags=marking,marking.zone,marking.style,stop.solid,dash,width
# @AI:INVARIANT stateless: layout rules only, no paint target and no node state
# @AI:CONSTRAINT never write a mesh here: rules return offsets, lengths and rows

# @AI:VAR marking widths + pad geometry: road_mesh_base.gd aliases these, keep one definition
# @AI:SYNC road_mesh_base.gd:DEAD_END_PAD,ZEBRA_START_PAD,STOP_LINE_GAP,CROSSWALK_PAD_MARGIN,LINE_WIDTH,DOUBLE_LINE_CLEAR,MEDIAN_LINE_CLEARANCE
const DEAD_END_PAD := 0.6
const ZEBRA_START_PAD := 0.8
const STOP_LINE_GAP := 0.7
const CROSSWALK_PAD_MARGIN := 0.2
# @AI:VAR GB 5768.3-2025 line width: 15cm for every solid and dashed form
const LINE_WIDTH := 0.15
# @AI:VAR double lines: clear gap between the two strands, centre spacing = width + this
const DOUBLE_LINE_CLEAR := 0.15
# @AI:VAR clear gap between a median strip edge and its flanking lane line
const MEDIAN_LINE_CLEARANCE := 0.03


# @AI:BLOCK tags=marking.zone,stop.solid,dash.advance
# @AI:FN <=road_mesh_base.gd:_marking_span ; paint pad per node end
# @AI:WHY stop line is always drawn: paint pad must not follow the crosswalk toggle
static func marking_pad(deg: int, band: float) -> float:
	if deg >= 3:
		return ZEBRA_START_PAD + band + STOP_LINE_GAP + CROSSWALK_PAD_MARGIN
	if deg <= 1:
		return DEAD_END_PAD
	return 0.0


# @AI:FN <=road_mesh_base.gd:_draw_dashed_boundary, _road_dash_advance ; approach solid length in metres, 0 disables the zone
# @AI:WHY lane direction replaces the old half test: asymmetric roads broke it
# @AI:INVARIANT needs deg>=3 and an approaching lane on this boundary
static func stop_solid_zone(deg: int, approach: bool, length: float, span: float) -> float:
	if deg < 3 or length <= 0.0 or not approach:
		return 0.0
	return minf(length, span)


# @AI:BLOCK tags=marking.style,form,slot,median
# @AI:FN <=road_mesh_base.gd:_auto_boundary, _boundary_trim, paint/road_mesh_edge_paint.gd:_build_gap_markings ; travel direction of the nearest non-median lane
static func flow_forward(lanes: Array[Lane], index: int, step: int) -> int:
	var i := index
	while i >= 0 and i < lanes.size():
		if not Lane.is_median(lanes[i].kind):
			return 1 if lanes[i].forward else 0
		i += step
	return -1


# @AI:FN <=road_mesh_base.gd:_slot_geometry, paint/road_mesh_edge_paint.gd, paint/road_mesh_transition_paint.gd
# @AI:WHY 0.03 m gap: half the paint plus the clearance keeps the paint edge off the strip wall
# @AI:INVARIANT zero when both or neither side is a median: interior strip seams stay put
static func median_line_shift(lanes: Array[Lane], slot: int) -> float:
	if slot <= 0 or slot >= lanes.size():
		return 0.0
	var left_median := Lane.is_median(lanes[slot - 1].kind)
	var right_median := Lane.is_median(lanes[slot].kind)
	if left_median == right_median:
		return 0.0
	var shift := LINE_WIDTH * 0.5 + MEDIAN_LINE_CLEARANCE
	return shift if left_median else -shift


# @AI:FN <=road_mesh_base.gd:_paint_marking, paint/road_mesh_edge_paint.gd:_paint_slot, paint/road_mesh_crosswalk.gd, paint/road_mesh_transition_paint.gd, paint/road_mesh_highlight.gd ; expand a slot form x pattern into paint rows
# @AI:INVARIANT dash_period = segment + gap: the cycle length, never the bare gap
static func form_rows(form: int, offset: float, width: float, auto_form: int, auto_color: int, pattern := RoadEdge.MarkingPattern.AUTO, auto_pattern := RoadEdge.MarkingPattern.SINGLE) -> Array[MarkingRow]:
	var rows: Array[MarkingRow] = []
	var resolved := auto_form if form == RoadEdge.MarkingForm.AUTO else form
	if resolved == RoadEdge.MarkingForm.NONE:
		return rows
	var resolved_pattern := auto_pattern if pattern == RoadEdge.MarkingPattern.AUTO else pattern
	if resolved_pattern == RoadEdge.MarkingPattern.AUTO:
		resolved_pattern = RoadEdge.MarkingPattern.SINGLE
	var shape := dash_shape(resolved)
	var period := shape.x + shape.y
	if resolved_pattern == RoadEdge.MarkingPattern.SINGLE:
		rows.append(marking_row(offset, width, auto_color, shape.x, period, shape.x > 0.0))
		return rows
	# @AI:VAR mixed needs a dashed stride: solid base falls back to the standard 4-6 dash
	var dash_shape_row := shape
	if resolved_pattern == RoadEdge.MarkingPattern.MIXED and shape.x <= 0.0:
		dash_shape_row = dash_shape(RoadEdge.MarkingForm.DASH_4_6)
	var dash_period := dash_shape_row.x + dash_shape_row.y
	var half_gap := (width + DOUBLE_LINE_CLEAR) * 0.5
	var first_solid := resolved_pattern == RoadEdge.MarkingPattern.MIXED
	if first_solid:
		rows.append(marking_row(offset + half_gap, width, auto_color, 0.0, 0.0, false))
	else:
		rows.append(marking_row(offset + half_gap, width, auto_color, dash_shape_row.x, dash_period, true))
	rows.append(marking_row(offset - half_gap, width, auto_color, dash_shape_row.x, dash_period, true))
	return rows


# @AI:FN <=form_rows, paint/road_mesh_edge_paint.gd:_paint_solid, junction/road_mesh_junction_design.gd:_build_wait_areas ; segment length / gap in metres, ZERO for non-dashed forms
# @AI:WHY catalog owned: the dash table and the HUD labels stay one edit per new form
static func dash_shape(form: int) -> Vector2:
	return MarkingCatalog.dash_shape(form)


# @AI:FN <=form_rows ; one paint row record
static func marking_row(offset: float, width: float, color: int, dash_len: float, dash_period: float, zoned: bool) -> MarkingRow:
	return MarkingRow.new(offset, width, color, dash_len, dash_period, zoned)
