class_name LaneGraphFiller
extends LaneGraphLinker

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_graph_filler|extends=lane_graph_linker.gd|deps=lane_graph_data.gd,lane_group.gd,curve_sample.gd|next=lane_graph.gd|risk=3
#@ai:tags=sim,lane,graph,fill,lane.row,face.cache,stop.line,solid.zone
# @AI:IMPL one row per travel lane: geometry, trims, stop line, speed, then the cached faces


# @AI:BLOCK tags=fill,lane.row,face.cache ; one row per travel lane, medians are skipped
# @AI:FN <=_build_full ; every edge with a usable curve
func _fill_lanes(graph, curves: Dictionary) -> void:
	live_lanes = PackedInt32Array()
	for edge_id in curves:
		_fill_edge(graph, curves[edge_id], edge_id)


# @AI:FN <=_fill_lanes, _step ; rewrite every travel lane of one edge, then its neighbours
func _fill_edge(graph, curve: CurveSample, edge_id: int) -> void:
	var edge = graph.edges.get(edge_id)
	if edge == null:
		return
	var group: LaneGroup = edge.lane_group
	var centers := lane_centers(group)
	var solid_len := _stop_solid_of(edge)
	var keys := _keys_of(graph, curve)
	var slots := PackedInt32Array()
	var edge_min := INF
	for slot in group.lanes.size():
		var lane: Lane = group.lanes[slot]
		if Lane.is_median(lane.kind):
			continue
		slots.append(slot)
		var lane_id := encode(edge_id, slot)
		# @AI:WHY before the fill: a row that was unused must join the compact list exactly once
		if length[lane_id] <= 0.0:
			live_lanes.append(lane_id)
		_fill_lane_row(edge, curve, group, centers, slot, solid_len, edge_id, keys)
		edge_min = minf(edge_min, speed_limit[lane_id])
	edge_slots[edge_id] = slots
	edge_speed[edge_id] = edge_min if edge_min < INF else DEFAULT_SPEED
	boundary_forms[edge_id] = _read_boundaries(edge, group.lanes.size())
	edge_len[edge_id] = curve.total
	edge_nodes[edge_id] = keys
	_link_neighbors_edge(edge_id)


# @AI:FN <=_fill_edge ; one travel lane: geometry, trims, stop line, speed, face cache
# @AI:VAR keys: port keys of the curve ends, entry and exit are rewritten with them
func _fill_lane_row(edge, curve: CurveSample, group: LaneGroup, centers: PackedFloat32Array, slot: int, solid_len: float, edge_id: int, keys: Vector2i) -> void:
	var lane: Lane = group.lanes[slot]
	var lane_id := encode(edge_id, slot)
	# @AI:INVARIANT forward means b->a: the paint layer puts a forward stop line and arrow at the a end
	var trip_exit := keys.x if lane.forward else keys.y
	width[lane_id] = lane.width
	center[lane_id] = centers[slot]
	forward[lane_id] = 1 if lane.forward else 0
	edge_id_of[lane_id] = edge_id
	slot_of[lane_id] = slot
	entry_node[lane_id] = keys.y if lane.forward else keys.x
	exit_node[lane_id] = trip_exit
	arm_index[lane_id] = _arm_of(trip_exit, edge_id)
	# @AI:WHY both faces: the turn must run across the junction, so s starts and ends on the trim
	var trim_in: float = curve.trim_b if lane.forward else curve.trim_a
	var trim_exit: float = curve.trim_a if lane.forward else curve.trim_b
	trim_entry[lane_id] = trim_in
	var base := maxf(curve.total - trim_in - trim_exit, MIN_LANE_LEN)
	length[lane_id] = base
	next_gap[lane_id] = 0.0
	_write_stop_line(edge, lane, lane_id, base, solid_len)
	var raw_speed: int = group.speed_limits[slot] if slot < group.speed_limits.size() else 0
	speed_limit[lane_id] = float(raw_speed) / 3.6 if raw_speed > 0 else DEFAULT_SPEED
	_write_faces(lane_id, curve, base)


# @AI:FN <=_fill_lane_row, _reset_rows ; stop line and approach solid zone measured from the entry face
# @AI:INVARIANT a band only exists at a junction: an arm count below three carries none
# @AI:WHY exit_node holds a port key: a welded group reaches three arms where a member alone would not
func _write_stop_line(edge, lane: Lane, lane_id: int, base: float, solid_len: float) -> void:
	var band: float = edge.crosswalk_length_a if lane.forward else edge.crosswalk_length_b
	var reach := STOP_PAD + band + STOP_GAP + lane.setback
	if arm_count(exit_node[lane_id]) >= 3:
		# @AI:INVARIANT measured from the entry face, so the nose still lands on the painted band
		stop_line[lane_id] = base - reach - STOP_WIDTH
		# @AI:INVARIANT the solid zone ends on the stop line, same length the paint layer uses
		solid_s[lane_id] = maxf(stop_line[lane_id] - (lane.setback + solid_len), 0.0)
	else:
		stop_line[lane_id] = NO_STOP_LINE
		solid_s[lane_id] = NO_SOLID


# @AI:FN <=_fill_lane_row ; cache both faces once: the gap pass and the view read them
# @AI:WHY here: point_at_station and the tangent lookup were paid per gap and per view lane
func _write_faces(lane_id: int, curve: CurveSample, base: float) -> void:
	var entry_station := _entry_station(lane_id, curve)
	var head := RoadGeometry.point_at_station(curve, entry_station)
	var dir := _station_dir(curve, entry_station, head)
	var travel := -dir if forward[lane_id] == 1 else dir
	_in_p[lane_id] = head + RoadGeometry.lateral(dir) * center[lane_id]
	_in_t[lane_id] = travel
	var exit_station := entry_station - base if forward[lane_id] == 1 else entry_station + base
	var exit_head := RoadGeometry.point_at_station(curve, exit_station)
	var exit_dir := _station_dir(curve, exit_station, exit_head)
	_out_p[lane_id] = exit_head + RoadGeometry.lateral(exit_dir) * center[lane_id]
	_out_t[lane_id] = -exit_dir if forward[lane_id] == 1 else exit_dir


# @AI:FN <=_fill_edge ; painted approach solid length of the edge, 0 when the source carries none
# @AI:WHY duck typed: the sim layer never imports RoadEdge, and a test fixture may omit the field
func _stop_solid_of(edge) -> float:
	var value: Variant = edge.get("stop_solid")
	if value == null:
		return 0.0
	return float(value)


# @AI:FN <=_fill_edge ; snapshot of the sparse boundary overrides, AUTO resolves to crossable
func _read_boundaries(edge, lane_total: int) -> Dictionary:
	var forms := {}
	if not edge.has_method("get_marking_form"):
		return forms
	for boundary in lane_total + 1:
		forms[boundary] = int(edge.get_marking_form(boundary))
	return forms


# @AI:FN <=_fill_lane_row ; position of an edge inside the port list of a key, -1 when absent
func _arm_of(key: int, edge_id: int) -> int:
	var list: PackedInt32Array = ports.get(key, PackedInt32Array())
	return list.find(edge_id)
