class_name RoadEdge
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=road_edge_model|deps=lane.gd|callers=road_graph.gd,road_mesh_builder.gd,main.gd,hud.gd|risk=4
#@ai:tags=edge,lane,marking,param,slot,offset
# @AI:INVARIANT width is road width; lanes only drive markings/tints
# @AI:INVARIANT ctrl_a/ctrl_b are endpoint-relative offsets, y forced 0
# @AI:INVARIANT tangent_start/end are OUTWARD dirs from their endpoint; ZERO = auto
# @AI:INVARIANT offset_*/slide_* are per-end face shifts: lateral (+left of a->b), slide (setback >=0)
# @AI:INVARIANT marking_forms is sparse: a missing slot resolves to AUTO
# @AI:INVARIANT lane_offset shifts the lane group only; curb lines stay on the road edge

enum Param {
	WIDTH,
	SIDEWALK_LEFT,
	SIDEWALK_RIGHT,
	STOP_SOLID,
}

# @AI:VAR paint forms per GB 5768.3-2025: AUTO = standard default by slot role, dashed = segment-gap metres
enum MarkingForm {
	AUTO,
	NONE,
	SOLID,
	DASH_4_6,
	DASH_6_9,
	DASH_3_9,
	DASH_2_4,
	DASH_0_6_0_3,
	DASH_0_5_0_5,
	DASH_1_1,
	DASH_2_2,
}

# @AI:VAR strand arrangement combined with MarkingForm: dashes share every spec across patterns
enum MarkingPattern {
	AUTO,
	SINGLE,
	DOUBLE,
	MIXED,
}

# @AI:VAR paint colours: AUTO = white, centre line yellow, orange-red only by explicit choice
enum MarkingColor {
	AUTO,
	WHITE,
	YELLOW,
	ORANGE,
}

# @AI:VAR slot ids: lane index 1..n-1 = boundary, negatives = group edges, curb, stop line, crosswalks
const SLOT_LANE_LEFT := -1
const SLOT_LANE_RIGHT := -2
const SLOT_CURB_LEFT := -3
const SLOT_CURB_RIGHT := -4
const SLOT_STOP_LINE := -5
const SLOT_CROSSWALK_A := -6
const SLOT_CROSSWALK_B := -7

const MARKING_FORM_COUNT := 11
const MARKING_PATTERN_COUNT := 4
const MARKING_COLOR_COUNT := 4
const PARAM_COUNT := 4
const DEFAULT_WIDTH := 14.0
const DEFAULT_SIDEWALK := 3.0
const DEFAULT_STOP_SOLID := 20.0

# @AI:VAR topology + surface params
var a := 0
var b := 0
var width := DEFAULT_WIDTH
var sidewalk_left := DEFAULT_SIDEWALK
var sidewalk_right := DEFAULT_SIDEWALK
var stop_solid := DEFAULT_STOP_SOLID

# @AI:VAR lane stack: index 0 is leftmost when viewed from a to b
var lanes: Array[Lane] = []

# @AI:VAR bezier overrides: manual_curve wins over auto tangents
var ctrl_a := Vector3.ZERO
var ctrl_b := Vector3.ZERO
var manual_curve := false

# @AI:VAR explicit endpoint tangents; ZERO lets the builder derive them
var tangent_start := Vector3.ZERO
var tangent_end := Vector3.ZERO

# @AI:VAR junction face shifts: a end and b end
var offset_a := 0.0
var offset_b := 0.0
var slide_a := 0.0
var slide_b := 0.0

# @AI:VAR marking overrides: slot -> MarkingForm, sparse
var marking_forms: Dictionary[int, int] = {}

# @AI:VAR marking colour overrides: slot -> MarkingColor, sparse
var marking_colors: Dictionary[int, int] = {}

# @AI:VAR marking pattern overrides: slot -> MarkingPattern, sparse
var marking_patterns: Dictionary[int, int] = {}

# @AI:VAR lane group lateral shift in metres: +left of a->b, markings/tints follow
var lane_offset := 0.0


# @AI:FN <=RoadGraph.add_edge
func _init(p_a: int = 0, p_b: int = 0) -> void:
	a = p_a
	b = p_b


# @AI:FN <=RoadGraph.set_edge_param ; whitelisted params only
func set_param(param: int, value: float) -> void:
	match param:
		Param.WIDTH:
			width = value
		Param.SIDEWALK_LEFT:
			sidewalk_left = value
		Param.SIDEWALK_RIGHT:
			sidewalk_right = value
		Param.STOP_SOLID:
			stop_solid = value


# @AI:FN <=HUD default sliders, main defaults mirror ; safe for unknown params
func get_param(param: int) -> float:
	match param:
		Param.WIDTH:
			return width
		Param.SIDEWALK_LEFT:
			return sidewalk_left
		Param.SIDEWALK_RIGHT:
			return sidewalk_right
		Param.STOP_SOLID:
			return stop_solid
	return 0.0


# @AI:FN <=RoadMeshBuilder._sample_edge, _build_edge_markings
func get_offset(at_b: bool) -> float:
	return offset_b if at_b else offset_a


# @AI:FN <=RoadMeshBuilder._collect_node_info, get_arm_face
func get_slide(at_b: bool) -> float:
	return slide_b if at_b else slide_a


# @AI:FN <=RoadGraph.set_edge_end_offset ; slide is setback only
func set_end_offset(at_b: bool, lateral: float, slide: float) -> void:
	var setback := maxf(0.0, slide)
	if at_b:
		offset_b = lateral
		slide_b = setback
	else:
		offset_a = lateral
		slide_a = setback


# @AI:FN <=RoadMeshBuilder._edge_override ; outward dir at node_id, ZERO when unset
func get_tangent(node_id: int) -> Vector3:
	return tangent_start if node_id == a else tangent_end


# @AI:FN <=RoadGraph.set_edge_tangents ; outward dir stored per endpoint
func set_tangent(node_id: int, outward: Vector3) -> void:
	if node_id == a:
		tangent_start = outward
	else:
		tangent_end = outward


# @AI:FN <=road graph queries, mesh builder
func other_node(node_id: int) -> int:
	return b if node_id == a else a


# @AI:FN <=road graph cascades, mesh builder checks
func has_node(node_id: int) -> bool:
	return node_id == a or node_id == b


# @AI:FN <=RoadMeshBuilder paint + transition specs, HUD mirror ; missing = AUTO
func get_marking_form(slot: int) -> int:
	return marking_forms.get(slot, MarkingForm.AUTO)


# @AI:FN <=RoadGraph.set_marking_form ; AUTO erased to keep the override map sparse
func set_marking_form(slot: int, form: int) -> void:
	if form == MarkingForm.AUTO:
		marking_forms.erase(slot)
		return
	marking_forms[slot] = clampi(form, 0, MARKING_FORM_COUNT - 1)


# @AI:FN <=RoadMeshBuilder paint, HUD mirror ; missing = AUTO
func get_marking_color(slot: int) -> int:
	return marking_colors.get(slot, MarkingColor.AUTO)


# @AI:FN <=RoadGraph.set_marking_color ; AUTO erased to keep the override map sparse
func set_marking_color(slot: int, color: int) -> void:
	if color == MarkingColor.AUTO:
		marking_colors.erase(slot)
		return
	marking_colors[slot] = clampi(color, 0, MARKING_COLOR_COUNT - 1)


# @AI:FN <=RoadMeshBuilder paint, HUD mirror ; missing = AUTO (single strand)
func get_marking_pattern(slot: int) -> int:
	return marking_patterns.get(slot, MarkingPattern.AUTO)


# @AI:FN <=RoadGraph.set_marking_pattern ; AUTO erased to keep the override map sparse
func set_marking_pattern(slot: int, pattern: int) -> void:
	if pattern == MarkingPattern.AUTO:
		marking_patterns.erase(slot)
		return
	marking_patterns[slot] = clampi(pattern, 0, MARKING_PATTERN_COUNT - 1)
