class_name LaneGroup
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=lane_group_model|deps=lane.gd|callers=road_edge.gd,road_graph.gd,road_topology.gd,hud_editor.gd|risk=3
#@ai:tags=lane.group,offset,total,direction,reverse,mirror
# @AI:INVARIANT index 0 is leftmost viewed from a to b
# @AI:INVARIANT offset is lateral metres: +left of a->b, paint follows
# @AI:INVARIANT at least MIN_LANES lanes: zero lanes break markings
# @AI:INVARIANT speed_limits is parallel to lanes: same size, index aligned, 0 = unset
# @AI:INVARIANT total width may exceed road width; the mesh clamps paint

const MIN_LANES := 1
const DEFAULT_FORWARD_LANES := 2
const DEFAULT_BACKWARD_LANES := 2
const MAX_SPEED_LIMIT := 120
const SPEED_LIMIT_STEP := 5

# @AI:VAR lane stack: index 0 is leftmost when viewed from a to b
var lanes: Array[Lane] = []

# @AI:VAR per lane speed limit in km/h: index matches lanes, 0 = unset
var speed_limits: PackedInt32Array = []

# @AI:VAR group lateral shift: +left of a->b
var offset := 0.0


# @AI:BLOCK tags=lane.group.crud,speed.limit,reverse
# @AI:FN <=RoadGraph.add_edge when no lane source is given
static func make_default() -> LaneGroup:
	var group := LaneGroup.new()
	group.replace_lanes(_default_lanes())
	return group


# @AI:FN <=make_default ; 2 forward + 2 backward motor lanes
static func _default_lanes() -> Array[Lane]:
	var result: Array[Lane] = []
	var total := DEFAULT_FORWARD_LANES + DEFAULT_BACKWARD_LANES
	for i in total:
		result.append(Lane.new(Lane.DEFAULT_WIDTH, Lane.Kind.MOTOR, i < DEFAULT_FORWARD_LANES))
	return result


# @AI:FN <=mesh layout, HUD total label, junction seam check
func total_width() -> float:
	var total := 0.0
	for lane in lanes:
		total += lane.width
	return total


# @AI:FN <=mesh, HUD, marking slot rows
func lane_count() -> int:
	return lanes.size()


# @AI:FN <=_auto_boundary ; lanes driving from a to b
# @AI:WHY median skipped: a median carries no driving direction, its forward only picks the retreat end
func forward_count() -> int:
	var total := 0
	for lane in lanes:
		if lane.forward and not Lane.is_median(lane.kind):
			total += 1
	return total


# @AI:FN <=_auto_boundary ; lanes driving from b to a
# @AI:WHY median skipped: a median carries no driving direction, its forward only picks the retreat end
func backward_count() -> int:
	var total := 0
	for lane in lanes:
		if not lane.forward and not Lane.is_median(lane.kind):
			total += 1
	return total


# @AI:FN <=set_speed_limit, HUD ; snap raw input to a legal step, 0 = unset
static func snap_speed(value: int) -> int:
	var stepped := int(round(float(value) / SPEED_LIMIT_STEP)) * SPEED_LIMIT_STEP
	return clampi(stepped, 0, MAX_SPEED_LIMIT)


# @AI:FN <=RoadGraph.set_lane_speed ; 0 clears the limit
func set_speed_limit(index: int, value: int) -> void:
	if index < 0 or index >= lanes.size():
		return
	if speed_limits.size() != lanes.size():
		speed_limits.resize(lanes.size())
	speed_limits[index] = snap_speed(value)


# @AI:FN <=RoadGraph.add_lane ; inserts the lane and its limit together
func insert_lane(index: int, lane: Lane, speed_limit := 0) -> void:
	var at := clampi(index, 0, lanes.size())
	lanes.insert(at, lane)
	speed_limits.insert(at, snap_speed(speed_limit))


# @AI:FN <=RoadGraph.remove_lane ; keeps the arrays aligned
func remove_lane_at(index: int) -> void:
	if index < 0 or index >= lanes.size():
		return
	lanes.remove_at(index)
	if index < speed_limits.size():
		speed_limits.remove_at(index)


# @AI:FN <=RoadGraph.reverse_lane_group ; mirror the stack, flip every travel lane
# @AI:INVARIANT total_width is unchanged: the same widths are only reordered
# @AI:WHY median lanes keep forward: their slot mirrors, direction has no meaning
func reverse_order() -> void:
	if speed_limits.size() != lanes.size():
		speed_limits.resize(lanes.size())
	var mirrored: Array[Lane] = []
	var mirrored_speeds := PackedInt32Array()
	for i in range(lanes.size() - 1, -1, -1):
		var lane := lanes[i]
		if not Lane.is_median(lane.kind):
			lane.forward = not lane.forward
		mirrored.append(lane)
		mirrored_speeds.append(speed_limits[i])
	lanes = mirrored
	speed_limits = mirrored_speeds


# @AI:FN <=HUD selection clamp ; caller checks is_empty first
func clamp_index(index: int) -> int:
	return clampi(index, 0, lanes.size() - 1)


# @AI:FN <=RoadGraph.add_edge, RoadTopology split/dissolve ; deep copy
func copy() -> LaneGroup:
	var result := LaneGroup.new()
	result.offset = offset
	result.replace_lanes(lanes, speed_limits)
	return result


# @AI:FN <=copy, LanePreset.apply_to ; replaces lanes and limits in place
func replace_lanes(source: Array[Lane], limits := PackedInt32Array()) -> void:
	lanes.clear()
	for lane in source:
		lanes.append(lane.copy())
	speed_limits = limits.duplicate()
	speed_limits.resize(lanes.size())
	for i in speed_limits.size():
		speed_limits[i] = snap_speed(speed_limits[i])


# @AI:BLOCK tags=lane.group.serialize,storage
# @AI:FN <=RoadEdge.to_dict ; plain lane rows, typed records do not round-trip
func to_dict() -> Dictionary:
	var lane_rows: Array[Dictionary] = []
	for lane in lanes:
		lane_rows.append({
			"width": lane.width,
			"kind": lane.kind,
			"forward": lane.forward,
			"setback": lane.setback,
			"arrow": lane.arrow,
			"arrow_size": lane.arrow_size,
		})
	return {
		"offset": offset,
		"lanes": lane_rows,
		"speeds": Array(speed_limits),
	}


# @AI:FN <=RoadEdge.from_dict ; rebuilds clamped lanes, an empty stack falls back to default
static func from_dict(data: Dictionary) -> LaneGroup:
	var group := LaneGroup.new()
	group.offset = float(data.get("offset", 0.0))
	var lane_rows: Variant = data.get("lanes", [])
	if lane_rows is Array:
		for row in lane_rows:
			if not row is Dictionary:
				continue
			group.lanes.append(Lane.from_row(row))
	var raw_speeds: Variant = data.get("speeds", [])
	if raw_speeds is Array or raw_speeds is PackedInt32Array:
		for value in raw_speeds:
			group.speed_limits.append(snap_speed(int(value)))
	group.speed_limits.resize(group.lanes.size())
	if group.lanes.is_empty():
		group.replace_lanes(_default_lanes())
	return group
