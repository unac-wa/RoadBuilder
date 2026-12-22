class_name MarkingCatalog
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=marking_catalog|deps=road_edge.gd,lane.gd|callers=context/mesh_context.gd,paint/mesh_marking_rules.gd,hud/block/marking_page.gd,hud/style/hud_style.gd|risk=2
#@ai:tags=marking,form,catalog,dash.geometry,label,extension.point,auto.spec,flow
# @AI:INVARIANT label index == RoadEdge.MarkingForm value: the enum order is the table order
# @AI:INVARIANT a form without a dash row paints solid: Vector2.ZERO is the solid shape
# @AI:EXTEND a new paint form needs one enum value in road_edge.gd, one label and one dash row here

# @AI:VAR HUD labels per form, index = RoadEdge.MarkingForm value
const FORM_LABELS: PackedStringArray = [
	"自动", "无", "实线",
	"4-6线(对向可变)", "6-9线(同向可跨)", "3-9线(同向可跨)", "2-4线(同向可跨)",
	".6-.3线(路侧开口)", ".5-.5线(待转区)", "1-1线(换道)", "2-2线(导向)",
]

# @AI:VAR dash geometry per form: x = segment metres, y = gap metres, absent = solid
# @AI:SCHEMA DASH_ROWS: form:int -> Vector2(segment_len, gap_len)
const DASH_ROWS: Dictionary[int, Vector2] = {
	RoadEdge.MarkingForm.DASH_4_6: Vector2(4.0, 6.0),
	RoadEdge.MarkingForm.DASH_6_9: Vector2(6.0, 9.0),
	RoadEdge.MarkingForm.DASH_3_9: Vector2(3.0, 9.0),
	RoadEdge.MarkingForm.DASH_2_4: Vector2(2.0, 4.0),
	RoadEdge.MarkingForm.DASH_0_6_0_3: Vector2(0.6, 0.3),
	RoadEdge.MarkingForm.DASH_0_5_0_5: Vector2(0.5, 0.5),
	RoadEdge.MarkingForm.DASH_1_1: Vector2(1.0, 1.0),
	RoadEdge.MarkingForm.DASH_2_2: Vector2(2.0, 2.0),
}


# @AI:FN <=context/mesh_context.gd:_dash_shape ; segment length / gap in metres, ZERO for a solid form
static func dash_shape(form: int) -> Vector2:
	return DASH_ROWS.get(form, Vector2.ZERO)


# @AI:FN <=hud marking form option lists ; HUD label of one form, empty for an unknown value
static func label(form: int) -> String:
	if form < 0 or form >= FORM_LABELS.size():
		return ""
	return FORM_LABELS[form]


# @AI:FN <=hud option list builders ; number of selectable forms
static func form_count() -> int:
	return FORM_LABELS.size()


# @AI:BLOCK tags=marking.auto.spec,flow,boundary
# 负编号是独立标线槽位，只有内部车道分界能用作车道索引。
static func auto_slot(lanes: Array[Lane], slot: int) -> Vector3i:
	if slot >= 1 and slot < lanes.size():
		return auto_boundary(lanes, slot)
	if slot == RoadEdge.SLOT_CROSSWALK_A or slot == RoadEdge.SLOT_CROSSWALK_B:
		return Vector3i(RoadEdge.MarkingForm.AUTO, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)


# @AI:FN <=context/mesh_context.gd:auto_boundary, paint/mesh_marking_rules.gd:flow_forward ; travel direction of nearest non-median lane, -1 = none
static func flow_forward(lanes: Array[Lane], index: int, step: int) -> int:
	var i := index
	while i >= 0 and i < lanes.size():
		if not Lane.is_median(lanes[i].kind):
			return 1 if lanes[i].forward else 0
		i += step
	return -1


# @AI:FN <=context/mesh_context.gd:auto_boundary, hud/block/marking_page.gd:auto_marking_spec ; AUTO spec of one interior boundary, x=form y=color z=pattern
# @AI:INVARIANT lane_index = right lane of the boundary, in [1, lanes.size())
# @AI:WHY single source: road paint, junction seams and HUD labels must resolve AUTO alike
static func auto_boundary(lanes: Array[Lane], lane_index: int) -> Vector3i:
	var left := lanes[lane_index - 1]
	var right := lanes[lane_index]
	# @AI:WHY median flanks: opposing road directions turn the pair yellow, always single strand
	if Lane.is_median(left.kind) or Lane.is_median(right.kind):
		var left_flow := flow_forward(lanes, lane_index - 1, -1)
		var right_flow := flow_forward(lanes, lane_index, 1)
		var median_color := RoadEdge.MarkingColor.WHITE
		if left_flow >= 0 and right_flow >= 0 and left_flow != right_flow:
			median_color = RoadEdge.MarkingColor.YELLOW
		return Vector3i(RoadEdge.MarkingForm.SOLID, median_color, RoadEdge.MarkingPattern.SINGLE)
	if left.forward != right.forward:
		var forward := 0
		var backward := 0
		for lane in lanes:
			if Lane.is_median(lane.kind):
				continue
			if lane.forward:
				forward += 1
			else:
				backward += 1
		if mini(forward, backward) >= 2:
			return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.DOUBLE)
		return Vector3i(RoadEdge.MarkingForm.DASH_4_6, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.SINGLE)
	if left.kind == Lane.Kind.BUS or right.kind == Lane.Kind.BUS:
		return Vector3i(RoadEdge.MarkingForm.DASH_4_6, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.SINGLE)
	if left.kind == Lane.Kind.BIKE or right.kind == Lane.Kind.BIKE:
		return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	return Vector3i(RoadEdge.MarkingForm.DASH_2_4, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
