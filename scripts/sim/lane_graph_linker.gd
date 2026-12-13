class_name LaneGraphLinker
extends LaneGraphBuilder

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_graph_linker|extends=lane_graph_builder.gd|deps=lane_graph_data.gd|next=lane_graph_filler.gd|risk=3
#@ai:tags=sim,lane,graph,next.lane,continuation,gap,neighbor,lane.change
# @AI:IMPL three link passes: downstream lane, same direction neighbours, then the junction gap


# @AI:BLOCK tags=next.lane,continuation ; one downstream lane per lane, guide pair first
# @AI:FN <=_build_full ; manual guide override first, straightest downstream second
# @AI:WHY the guide wire is the owner of the turn: a user drawn pair must win over the geometry
func _link_next(graph) -> void:
	for lane_id in live_lanes:
		_link_next_lane(graph, lane_id)


# @AI:FN <=_link_next, _step ; rewrite one row of next_lane and manual
func _link_next_lane(graph, lane_id: int) -> void:
	var manual_id := _manual_next(graph, lane_id)
	if manual_id >= 0:
		next_lane[lane_id] = manual_id
		manual[lane_id] = 1
		return
	var states := next_states(state_for(edge_id_of[lane_id], exit_node[lane_id]))
	if states.is_empty():
		return
	var next_edge := state_edge(states[0])
	var target := entry_lane(exit_node[lane_id], next_edge, slot_of[lane_id])
	if target >= 0:
		next_lane[lane_id] = target


# @AI:FN <=_link_next_lane ; lane of the stored guide pair of this entry lane, -1 when the user drew none
# @AI:WHY design on the key: designs are stored on the junction rep, which is exactly the port key
func _manual_next(graph, lane_id: int) -> int:
	if graph == null or not graph.has_method("get_junction_design"):
		return -1
	var design = graph.get_junction_design(exit_node[lane_id])
	if design == null:
		return -1
	for row in design.guide_overrides:
		if int(row.x) != edge_id_of[lane_id] or int(row.y) != slot_of[lane_id]:
			continue
		var target := encode(int(row.z), int(row.w))
		if is_valid(target):
			return target
	return -1


# @AI:FN <=_fill_edge ; same direction neighbours across a non median lane, plus the boundary style
func _link_neighbors_edge(edge_id: int) -> void:
	for slot in edge_slots.get(edge_id, PackedInt32Array()):
		_link_neighbor_row(encode(edge_id, slot))


# @AI:FN <=_link_neighbors_edge ; one lane: nearest same heading neighbour on each side
# @AI:WHY reset first: a stripped boundary must not keep the neighbour of the previous build
func _link_neighbor_row(lane_id: int) -> void:
	var edge_id: int = edge_id_of[lane_id]
	var slot := slot_of[lane_id]
	var want_forward: bool = forward[lane_id] == 1
	left_lane[lane_id] = -1
	right_lane[lane_id] = -1
	cross_left[lane_id] = 0
	cross_right[lane_id] = 0
	var lower := _neighbor_slot(edge_id, slot, -1, want_forward)
	if lower >= 0:
		right_lane[lane_id] = encode(edge_id, lower)
		cross_right[lane_id] = 1 if _crossable(edge_id, slot) else 0
	var upper := _neighbor_slot(edge_id, slot, 1, want_forward)
	if upper >= 0:
		left_lane[lane_id] = encode(edge_id, upper)
		cross_left[lane_id] = 1 if _crossable(edge_id, slot + 1) else 0


# @AI:FN <=_link_neighbor_row ; nearest drivable slot step with the same travel heading
func _neighbor_slot(edge_id: int, slot: int, step: int, want_forward: bool) -> int:
	var probe := slot + step
	while probe >= 0 and probe < MAX_SLOTS:
		var lane_id := encode(edge_id, probe)
		if not is_valid(lane_id):
			return -1
		if (forward[lane_id] == 1) == want_forward:
			return probe
		probe += step
	return -1


# @AI:FN <=_link_neighbor_row ; a SOLID override blocks, AUTO and every dash stay crossable
func _crossable(edge_id: int, boundary: int) -> bool:
	var forms: Dictionary = boundary_forms.get(edge_id, {})
	return int(forms.get(boundary, 0)) != 2


# @AI:BLOCK tags=junction,gap,face ; the junction interior is charged to the incoming lane
# @AI:FN <=_build_full ; every lane with a continuation grows by the distance between the two faces
# @AI:WHY cached faces: two point_at_station and two tangents per lane were pure repeat work
func _link_gaps() -> void:
	for lane_id in live_lanes:
		_link_gap_lane(lane_id)


# @AI:FN <=_link_gaps, _step ; one row: gap = exit face to the next entry face
# @AI:INVARIANT length must hold the bare run when this runs, the gap is added on top of it
func _link_gap_lane(lane_id: int) -> void:
	var next := next_lane[lane_id]
	if next < 0:
		return
	var gap := _out_p[lane_id].distance_to(_in_p[next])
	next_gap[lane_id] = gap
	length[lane_id] += gap
