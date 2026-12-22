class_name RoadEdge
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_edge_model|deps=lane_group.gd,sidewalk_prop_settings.gd|callers=road_graph.gd,road_mesh_builder.gd,main.gd,hud.gd|risk=4
#@ai:tags=edge,lane.group,marking,param,slot,offset,prop,sidewalk.tree,elevation,vertical.curve
# @AI:INVARIANT width is road surface width; lane_group owns lanes and their offset
# @AI:INVARIANT ctrl_a/ctrl_b are endpoint-relative offsets, y forced 0
# @AI:INVARIANT tangent_start/end are OUTWARD dirs from their endpoint; ZERO = auto
# @AI:INVARIANT offset_*/slide_* are per-end face shifts: lateral (+left of a->b), slide (setback >=0)
# @AI:INVARIANT marking_forms is sparse: a missing slot resolves to AUTO
# @AI:INVARIANT lane_group.offset shifts lanes only; curb lines stay on the road edge

enum Kind { ROAD, SIDEWALK }

const DEFAULT_SIDEWALK_WIDTH := 3.0

var kind: Kind = Kind.ROAD

enum Param {
	WIDTH,
	SIDEWALK_LEFT,
	SIDEWALK_RIGHT,
	STOP_SOLID,
	VERTICAL_CURVE_A,
	VERTICAL_CURVE_B,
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
const DEFAULT_WIDTH := 14.0
const DEFAULT_SIDEWALK := 3.0
const DEFAULT_STOP_SOLID := 20.0
# @AI:VAR zebra band depth along the arm = pedestrian left-right length; stop line follows it
const DEFAULT_CROSSWALK_LENGTH := 3.5
const CROSSWALK_LENGTH_MIN := 2.0
const CROSSWALK_LENGTH_MAX := 6.0

# @AI:VAR topology + surface params
var a := 0
var b := 0
var width := DEFAULT_WIDTH
var sidewalk_left := DEFAULT_SIDEWALK
var sidewalk_right := DEFAULT_SIDEWALK
var stop_solid := DEFAULT_STOP_SOLID

# @AI:VAR lane group: lanes + lateral offset, independent of the road surface
var lane_group := LaneGroup.new()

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

# @AI:VAR crosswalk band depth per end, metres
var crosswalk_length_a := DEFAULT_CROSSWALK_LENGTH
var crosswalk_length_b := DEFAULT_CROSSWALK_LENGTH

# @AI:VAR vertical ease length per end, metres; 0 = follow the auto shared grade
# @AI:INVARIANT elevation itself lives on the nodes; this only shapes the transition
var vertical_curve_a := 0.0
var vertical_curve_b := 0.0
# 自 A 端起算的手动墩位。自动选址随下方道路变化，无须写入存档。
var bridge_piers := PackedFloat32Array()

# @AI:VAR bike strip stop-line retreat per side, metres, 0 = flush with the crosswalk
var bike_setback_left := 0.0
var bike_setback_right := 0.0

# @AI:VAR marking overrides: slot -> MarkingForm, sparse
var marking_forms: Dictionary[int, int] = {}

# @AI:VAR marking colour overrides: slot -> MarkingColor, sparse
var marking_colors: Dictionary[int, int] = {}

# @AI:VAR marking pattern overrides: slot -> MarkingPattern, sparse
var marking_patterns: Dictionary[int, int] = {}

# @AI:VAR sidewalk prop override for this edge; null = follow the global settings record
var prop_override: SidewalkPropSettings = null


# @AI:BLOCK tags=param,end.offset,tangent
# @AI:FN <=RoadGraph.add_edge
func _init(p_a: int = 0, p_b: int = 0) -> void:
	a = p_a
	b = p_b


# @AI:FN <=RoadGraph.set_edge_param ; whitelisted params only
func set_param(param: int, value: float) -> void:
	if is_sidewalk() and param in [Param.SIDEWALK_LEFT, Param.SIDEWALK_RIGHT, Param.STOP_SOLID]:
		return
	match param:
		Param.WIDTH:
			width = value
		Param.SIDEWALK_LEFT:
			sidewalk_left = value
		Param.SIDEWALK_RIGHT:
			sidewalk_right = value
		Param.STOP_SOLID:
			stop_solid = value
		Param.VERTICAL_CURVE_A:
			vertical_curve_a = maxf(0.0, value)
		Param.VERTICAL_CURVE_B:
			vertical_curve_b = maxf(0.0, value)


# @AI:FN <=HUD default sliders, main defaults mirror ; safe for unknown params
func is_sidewalk() -> bool:
	return kind == Kind.SIDEWALK


static func kind_from_value(value: Variant) -> Kind:
	if (value is int or value is float) and value == Kind.SIDEWALK:
		return Kind.SIDEWALK
	return Kind.ROAD


func enforce_kind() -> void:
	if not is_sidewalk():
		return
	sidewalk_left = 0.0
	sidewalk_right = 0.0
	stop_solid = 0.0
	bike_setback_left = 0.0
	bike_setback_right = 0.0
	lane_group = LaneGroup.new()
	marking_forms.clear()
	marking_colors.clear()
	marking_patterns.clear()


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
		Param.VERTICAL_CURVE_A:
			return vertical_curve_a
		Param.VERTICAL_CURVE_B:
			return vertical_curve_b
	return 0.0


# @AI:FN <=mesh builder elevation profile, HUD push
func get_vertical_curve(at_b: bool) -> float:
	return vertical_curve_b if at_b else vertical_curve_a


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


# @AI:FN <=road graph queries, mesh builder
func other_node(node_id: int) -> int:
	return b if node_id == a else a


# @AI:FN <=road graph cascades, mesh builder checks
func has_node(node_id: int) -> bool:
	return node_id == a or node_id == b


# @AI:BLOCK tags=marking.override,sparse
# @AI:FN <=RoadMeshBuilder paint + transition specs, HUD mirror ; missing = AUTO
func get_marking_form(slot: int) -> int:
	return marking_forms.get(slot, MarkingForm.AUTO)


# @AI:FN <=RoadGraph.set_marking_form ; AUTO erased to keep the override map sparse
func set_marking_form(slot: int, form: int) -> void:
	if is_sidewalk():
		return
	if form == MarkingForm.AUTO:
		marking_forms.erase(slot)
		return
	marking_forms[slot] = clampi(form, 0, MARKING_FORM_COUNT - 1)


# @AI:FN <=RoadMeshBuilder paint, HUD mirror ; missing = AUTO
func get_marking_color(slot: int) -> int:
	return marking_colors.get(slot, MarkingColor.AUTO)


# @AI:FN <=RoadGraph.set_marking_color ; AUTO erased to keep the override map sparse
func set_marking_color(slot: int, color: int) -> void:
	if is_sidewalk():
		return
	if color == MarkingColor.AUTO:
		marking_colors.erase(slot)
		return
	marking_colors[slot] = clampi(color, 0, MARKING_COLOR_COUNT - 1)


# @AI:FN <=RoadMeshBuilder paint, HUD mirror ; missing = AUTO (single strand)
func get_marking_pattern(slot: int) -> int:
	return marking_patterns.get(slot, MarkingPattern.AUTO)


# @AI:FN <=RoadGraph.set_marking_pattern ; AUTO erased to keep the override map sparse
func set_marking_pattern(slot: int, pattern: int) -> void:
	if is_sidewalk():
		return
	if pattern == MarkingPattern.AUTO:
		marking_patterns.erase(slot)
		return
	marking_patterns[slot] = clampi(pattern, 0, MARKING_PATTERN_COUNT - 1)


# @AI:BLOCK tags=prop.override,sidewalk.tree
# @AI:FN <=SidewalkPropBuilder.rebuild, HUD mirror ; null = global settings apply
func get_prop_override() -> SidewalkPropSettings:
	return prop_override


# @AI:FN <=RoadGraph.set_edge_prop_override ; stores a copy, null clears the override
func set_prop_override(p_settings: SidewalkPropSettings) -> void:
	prop_override = p_settings.copy() if p_settings != null else null


# The automatic curb strips follow the direction of the outermost lane. They
# have their own stop lines and lamps, but no numbered LaneGraph slot.
func inbound_bike_strips(at_a: bool) -> Dictionary[int, float]:
	var strips: Dictionary[int, float] = {}
	if lane_group.lanes.is_empty():
		return strips
	var widths := BikeLaneCalculator.compute(width, lane_group.total_width(), lane_group.offset)
	if widths.x >= BikeLaneCalculator.MIN_BIKE_WIDTH and lane_group.lanes.back().forward == at_a:
		strips[SignalPlan.BIKE_LEFT_SLOT] = (width - widths.x) * 0.5
	if widths.y >= BikeLaneCalculator.MIN_BIKE_WIDTH and lane_group.lanes.front().forward == at_a:
		strips[SignalPlan.BIKE_RIGHT_SLOT] = (widths.y - width) * 0.5
	return strips


# @AI:FN <=RoadGraph.reverse_lane_group ; mirrors every slot-keyed marking override
# @AI:WHY lanes swap sides but slots keep their keys: paint set on the old side would stay there
# @AI:INVARIANT interior slot i -> lane_count - i; left/right and curb left/right pairs swap
func mirror_markings(lane_count: int) -> void:
	marking_forms = _mirror_slots(marking_forms, lane_count)
	marking_colors = _mirror_slots(marking_colors, lane_count)
	marking_patterns = _mirror_slots(marking_patterns, lane_count)
	var left := bike_setback_left
	bike_setback_left = bike_setback_right
	bike_setback_right = left


# @AI:FN <=mirror_markings ; one sparse map mirrored, AUTO holes stay holes
func _mirror_slots(source: Dictionary[int, int], lane_count: int) -> Dictionary[int, int]:
	var result: Dictionary[int, int] = {}
	for slot in source:
		result[_mirror_slot(slot, lane_count)] = source[slot]
	return result


# @AI:FN <=_mirror_slots ; slot key of the mirrored boundary
func _mirror_slot(slot: int, lane_count: int) -> int:
	match slot:
		SLOT_LANE_LEFT:
			return SLOT_LANE_RIGHT
		SLOT_LANE_RIGHT:
			return SLOT_LANE_LEFT
		SLOT_CURB_LEFT:
			return SLOT_CURB_RIGHT
		SLOT_CURB_RIGHT:
			return SLOT_CURB_LEFT
	if slot > 0 and slot < lane_count:
		return lane_count - slot
	return slot


# @AI:FN <=RoadGraph.set_crosswalk_length ; value clamped to range and 0.25 grid
func set_crosswalk_length(at_b: bool, value: float) -> void:
	var clamped := clampf(snappedf(value, 0.25), CROSSWALK_LENGTH_MIN, CROSSWALK_LENGTH_MAX)
	if at_b:
		crosswalk_length_b = clamped
		return
	crosswalk_length_a = clamped


# @AI:FN <=RoadMeshBuilder zebra, stop line, HUD mirror
func get_crosswalk_length(at_b: bool) -> float:
	return crosswalk_length_b if at_b else crosswalk_length_a


# @AI:BLOCK tags=edge.serialize,deep.copy,storage
# @AI:FN <=RoadState.capture ; deep copy so a snapshot never shares lanes with the graph
func copy() -> RoadEdge:
	var result := RoadEdge.new(a, b)
	result.kind = kind
	result.width = width
	result.sidewalk_left = sidewalk_left
	result.sidewalk_right = sidewalk_right
	result.stop_solid = stop_solid
	result.lane_group = lane_group.copy()
	result.ctrl_a = ctrl_a
	result.ctrl_b = ctrl_b
	result.manual_curve = manual_curve
	result.tangent_start = tangent_start
	result.tangent_end = tangent_end
	result.offset_a = offset_a
	result.offset_b = offset_b
	result.slide_a = slide_a
	result.slide_b = slide_b
	result.crosswalk_length_a = crosswalk_length_a
	result.crosswalk_length_b = crosswalk_length_b
	result.vertical_curve_a = vertical_curve_a
	result.vertical_curve_b = vertical_curve_b
	result.bridge_piers = bridge_piers.duplicate()
	result.bike_setback_left = bike_setback_left
	result.bike_setback_right = bike_setback_right
	result.marking_forms = marking_forms.duplicate()
	result.marking_colors = marking_colors.duplicate()
	result.marking_patterns = marking_patterns.duplicate()
	result.prop_override = prop_override.copy() if prop_override != null else null
	result.enforce_kind()
	return result


# @AI:FN <=RoadState.to_dict ; flat record, sparse maps as [slot, value, ...] pairs
func to_dict() -> Dictionary:
	var data := {
		"a": a,
		"b": b,
		"kind": kind,
		"width": width,
		"sidewalk_left": sidewalk_left,
		"sidewalk_right": sidewalk_right,
		"stop_solid": stop_solid,
		"lanes": lane_group.to_dict(),
		"ctrl_a": ctrl_a,
		"ctrl_b": ctrl_b,
		"manual_curve": manual_curve,
		"tangent_start": tangent_start,
		"tangent_end": tangent_end,
		"offset_a": offset_a,
		"offset_b": offset_b,
		"slide_a": slide_a,
		"slide_b": slide_b,
		"crosswalk_length_a": crosswalk_length_a,
		"crosswalk_length_b": crosswalk_length_b,
		"vertical_curve_a": vertical_curve_a,
		"vertical_curve_b": vertical_curve_b,
		"bridge_piers": bridge_piers.duplicate(),
		"bike_setback_left": bike_setback_left,
		"bike_setback_right": bike_setback_right,
		"forms": _flat_pairs(marking_forms),
		"colors": _flat_pairs(marking_colors),
		"patterns": _flat_pairs(marking_patterns),
	}
	# @AI:WHY optional key: edges without an override keep the old record untouched
	if prop_override != null:
		data["props"] = prop_override.to_dict()
	return data


# @AI:FN <=RoadState.from_dict ; every stored value re-clamped, AUTO entries dropped
static func from_dict(data: Dictionary) -> RoadEdge:
	var edge := RoadEdge.new(int(data.get("a", 0)), int(data.get("b", 0)))
	edge.kind = kind_from_value(data.get("kind"))
	var default_width := DEFAULT_SIDEWALK_WIDTH if edge.is_sidewalk() else DEFAULT_WIDTH
	edge.width = clampf(float(data.get("width", default_width)), 1.0, 80.0)
	edge.sidewalk_left = clampf(float(data.get("sidewalk_left", DEFAULT_SIDEWALK)), 0.0, 20.0)
	edge.sidewalk_right = clampf(float(data.get("sidewalk_right", DEFAULT_SIDEWALK)), 0.0, 20.0)
	edge.stop_solid = clampf(float(data.get("stop_solid", DEFAULT_STOP_SOLID)), 0.0, 200.0)
	var raw_group: Variant = data.get("lanes", {})
	edge.lane_group = LaneGroup.from_dict(raw_group if raw_group is Dictionary else {})
	edge.ctrl_a = _flat(data.get("ctrl_a", Vector3.ZERO))
	edge.ctrl_b = _flat(data.get("ctrl_b", Vector3.ZERO))
	edge.manual_curve = bool(data.get("manual_curve", false))
	edge.tangent_start = _flat(data.get("tangent_start", Vector3.ZERO))
	edge.tangent_end = _flat(data.get("tangent_end", Vector3.ZERO))
	edge.offset_a = float(data.get("offset_a", 0.0))
	edge.offset_b = float(data.get("offset_b", 0.0))
	edge.slide_a = maxf(0.0, float(data.get("slide_a", 0.0)))
	edge.slide_b = maxf(0.0, float(data.get("slide_b", 0.0)))
	edge.crosswalk_length_a = clampf(float(data.get("crosswalk_length_a", DEFAULT_CROSSWALK_LENGTH)), CROSSWALK_LENGTH_MIN, CROSSWALK_LENGTH_MAX)
	edge.crosswalk_length_b = clampf(float(data.get("crosswalk_length_b", DEFAULT_CROSSWALK_LENGTH)), CROSSWALK_LENGTH_MIN, CROSSWALK_LENGTH_MAX)
	edge.vertical_curve_a = maxf(0.0, float(data.get("vertical_curve_a", 0.0)))
	edge.vertical_curve_b = maxf(0.0, float(data.get("vertical_curve_b", 0.0)))
	var piers: Variant = data.get("bridge_piers")
	if piers is PackedFloat32Array:
		for station: float in piers:
			if is_finite(station) and station >= 0.0:
				edge.bridge_piers.append(station)
	edge.bike_setback_left = clampf(float(data.get("bike_setback_left", 0.0)), 0.0, Lane.SETBACK_MAX)
	edge.bike_setback_right = clampf(float(data.get("bike_setback_right", 0.0)), 0.0, Lane.SETBACK_MAX)
	_read_flat_pairs(data.get("forms", PackedInt32Array()), edge.marking_forms, MARKING_FORM_COUNT)
	_read_flat_pairs(data.get("colors", PackedInt32Array()), edge.marking_colors, MARKING_COLOR_COUNT)
	_read_flat_pairs(data.get("patterns", PackedInt32Array()), edge.marking_patterns, MARKING_PATTERN_COUNT)
	# @AI:BOUNDARY any stale or mistyped "props" value restores "no override"
	var raw_props: Variant = data.get("props", null)
	edge.prop_override = null
	if raw_props is Dictionary:
		var props_data: Dictionary = raw_props
		edge.prop_override = SidewalkPropSettings.from_dict(props_data)
	edge.enforce_kind()
	return edge


# @AI:FN <=to_dict ; slot -> value map flattened to [slot, value, ...]
static func _flat_pairs(source: Dictionary[int, int]) -> PackedInt32Array:
	var rows := PackedInt32Array()
	for slot in source:
		rows.append(int(slot))
		rows.append(int(source[slot]))
	return rows


# @AI:FN <=from_dict ; pairs -> typed map, AUTO and out-of-range values dropped
static func _read_flat_pairs(raw: Variant, target: Dictionary[int, int], limit: int) -> void:
	if not (raw is PackedInt32Array or raw is Array):
		return
	var rows: Array = Array(raw) if raw is PackedInt32Array else raw
	for i in range(0, rows.size() - 1, 2):
		var value := int(rows[i + 1])
		if value <= 0 or value >= limit:
			continue
		target[int(rows[i])] = value


# @AI:FN <=from_dict ; y forced 0 so restored curves stay planar
static func _flat(raw: Variant) -> Vector3:
	if not raw is Vector3:
		return Vector3.ZERO
	var value: Vector3 = raw
	return Vector3(value.x, 0.0, value.z)
