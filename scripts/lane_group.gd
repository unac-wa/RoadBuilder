class_name LaneGroup
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=lane_group_model|deps=lane.gd|callers=road_edge.gd,road_graph.gd,road_topology.gd,hud_editor.gd|risk=3
#@ai:tags=lane.group,offset,total,direction
# @AI:INVARIANT index 0 is leftmost viewed from a to b
# @AI:INVARIANT offset is lateral metres: +left of a->b, paint follows
# @AI:INVARIANT at least MIN_LANES lanes: zero lanes break markings
# @AI:INVARIANT total width may exceed road width; the mesh clamps paint

const MIN_LANES := 1
const DEFAULT_FORWARD_LANES := 2
const DEFAULT_BACKWARD_LANES := 2

# @AI:VAR lane stack: index 0 is leftmost when viewed from a to b
var lanes: Array[Lane] = []

# @AI:VAR group lateral shift: +left of a->b
var offset := 0.0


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


# @AI:FN <=HUD selection clamp ; caller checks is_empty first
func clamp_index(index: int) -> int:
	return clampi(index, 0, lanes.size() - 1)


# @AI:FN <=RoadGraph.add_edge, RoadTopology split/dissolve ; deep copy
func copy() -> LaneGroup:
	var result := LaneGroup.new()
	result.offset = offset
	result.replace_lanes(lanes)
	return result


# @AI:FN <=copy, LanePreset.apply_to ; replaces lanes in place
func replace_lanes(source: Array[Lane]) -> void:
	lanes.clear()
	for lane in source:
		lanes.append(lane.copy())
