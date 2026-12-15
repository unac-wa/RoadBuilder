class_name MarkingCatalog
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=marking_catalog|deps=road_edge.gd:MarkingForm|callers=context/mesh_context.gd,hud_base.gd|risk=2
#@ai:tags=marking,form,catalog,dash.geometry,label,extension.point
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
