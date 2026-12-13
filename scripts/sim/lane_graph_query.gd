class_name LaneGraphQuery
extends LaneGraphData

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_graph_query|extends=lane_graph_data.gd|deps=lane_graph_data.gd,road_geometry.gd|next=lane_graph_builder.gd|risk=3
#@ai:tags=sim,lane,graph,query,route.state,turn.cap,face.pose
# @AI:IMPL read side of the table: route_planner, follow_system and sim_view need nothing else
# @AI:INVARIANT every id is range checked here, so a consumer never indexes a stale row


# @AI:FN <=_link_next_lane ; nearest same-direction lane of an outgoing edge at a port key
func entry_lane(key: int, edge_id: int, from_slot: int) -> int:
	if not edge_slots.has(edge_id) or not edge_nodes.has(edge_id):
		return -1
	var want_forward: bool = edge_nodes[edge_id].x == key
	var best := -1
	var best_delta := MAX_SLOTS
	for slot in edge_slots[edge_id]:
		var lane_id := encode(edge_id, slot)
		if not is_valid(lane_id):
			continue
		# @AI:WHY compare the a->b flag: forward == 1 already means b->a, the inverse of want_forward
		if (forward[lane_id] == 1) == want_forward:
			continue
		var delta := absi(slot - from_slot)
		if delta < best_delta:
			best_delta = delta
			best = lane_id
	return best


# @AI:FN <=_fill_lane_row ; other port key of an edge, -1 when the edge is unknown
func _other_node(edge_id: int, key: int) -> int:
	var ends: Vector2i = edge_nodes.get(edge_id, Vector2i(-1, -1))
	if ends.x == key:
		return ends.y
	if ends.y == key:
		return ends.x
	return -1


# @AI:FN <=_build_links, route_planner ; directed edge state, one per (edge, exit port key)
static func state_for(edge_id: int, exit_node_id: int) -> int:
	return (edge_id << 32) | (exit_node_id & 0xFFFFFFFF)


# @AI:FN <=route_planner ; edge part of a directed state
static func state_edge(state: int) -> int:
	return state >> 32


# @AI:FN <=route_planner ; exit node part of a directed state
static func state_exit(state: int) -> int:
	return state & 0xFFFFFFFF


# @AI:FN <=link_next, route_planner ; downstream states, straightest first, empty at a dead end
func next_states(state: int) -> PackedInt64Array:
	var states: PackedInt64Array = link_next.get(state, PackedInt64Array())
	return states


# @AI:FN <=route_planner ; travel dot between two edges at their shared node, 1.0 when unlinked
func turn_dot(from_edge: int, to_edge: int) -> float:
	var dot: float = link_dot.get((from_edge << 32) | to_edge, 1.0)
	return dot


# @AI:FN <=route_planner ; metres of an edge curve, 0 when unknown
func edge_length(edge_id: int) -> float:
	var metres: float = edge_len.get(edge_id, 0.0)
	return metres


# @AI:FN <=route_planner ; slowest travel lane of an edge, DEFAULT_SPEED when unknown
func edge_speed_of(edge_id: int) -> float:
	var metres: float = edge_speed.get(edge_id, DEFAULT_SPEED)
	return maxf(metres, 1.0)


# @AI:FN <=route_planner ; world position of a port key, the group centre for a junction, zero when missing
func node_position(key: int) -> Vector3:
	var pos: Vector3 = node_pos.get(key, Vector3.ZERO)
	return pos


# @AI:FN <=_build_ports ; arm count of a junction key, 0 when the key is not a port
# @AI:INVARIANT a group key counts every member arm, so a welded junction reads as a full crossing
func arm_count(key: int) -> int:
	var list: PackedInt32Array = ports.get(key, PackedInt32Array())
	return list.size()


# @AI:FN <=sim_world signal plans ; outward arm angles in radians, empty when unknown
func arm_angles(key: int) -> PackedFloat32Array:
	var angles: PackedFloat32Array = port_angles.get(key, PackedFloat32Array())
	return angles


# @AI:FN <=sim_world, tests ; one of the two neighbours, -1 when neither fits
func change_target(lane_id: int) -> int:
	if not is_valid(lane_id):
		return -1
	var right := right_lane[lane_id]
	if cross_right[lane_id] == 1 and is_valid(right) and next_of(right) >= 0:
		return right
	var left := left_lane[lane_id]
	if cross_left[lane_id] == 1 and is_valid(left) and next_of(left) >= 0:
		return left
	return -1


# @AI:FN <=follow_system, crossing_system ; false for a median slot or an id past the table
func is_valid(lane_id: int) -> bool:
	return lane_id >= 0 and lane_id < total_lanes and length[lane_id] > 0.0


# @AI:FN <=FollowSystem._clamp_to_lane ; metres of drivable lane, 0 when the id is unused
func lane_length(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return length[lane_id]


# @AI:FN <=sim_world spawn ; lane id of one edge slot, -1 when that slot is not drivable
func lane_at(edge_id: int, slot: int) -> int:
	var lane_id := encode(edge_id, slot)
	return lane_id if is_valid(lane_id) else -1


# @AI:FN <=sim_view ; station of the entry face, the view maps s from there
func trim_entry_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return trim_entry[lane_id]


# @AI:FN <=sim_world._next_lane ; true when the next lane came from a drawn guide pair
func manual_next_of(lane_id: int) -> bool:
	if lane_id < 0 or lane_id >= total_lanes:
		return false
	return manual[lane_id] == 1


# @AI:FN <=_link_gaps, sim_view ; drivable metres of the lane itself, junction gap excluded
func run_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return maxf(length[lane_id] - next_gap[lane_id], 0.0)


# @AI:FN <=sim_view ; junction interior metres from this exit face to the next entry face
func gap_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return next_gap[lane_id]


# @AI:FN <=_build_full, FollowSystem ; comfort speed ceiling of the turn this lane feeds, 0 = straight
# @AI:WHY radius = gap / angle: a wide junction lets the same turn be taken faster
# @AI:WHY floor: a short junction gap must not drag the whole turn down to a crawl
func _compute_turn_caps() -> void:
	for lane_id in live_lanes:
		_turn_cap_lane(lane_id)


# @AI:FN <=_compute_turn_caps, _step ; one row of turn_cap and turn_side
func _turn_cap_lane(lane_id: int) -> void:
	turn_cap[lane_id] = 0.0
	turn_side[lane_id] = 0
	var next := next_lane[lane_id]
	if next < 0:
		return
	turn_side[lane_id] = _side_of(exit_node[lane_id], edge_id_of[lane_id], edge_id_of[next])
	var dot := turn_dot(edge_id_of[lane_id], edge_id_of[next])
	if dot >= TURN_STRAIGHT_DOT:
		return
	var angle := acos(clampf(dot, -1.0, 1.0))
	var radius := maxf(next_gap[lane_id], MIN_LANE_LEN) / maxf(angle, MIN_LANE_LEN)
	var floor := maxf(speed_limit[lane_id] * TURN_SPEED_SHARE, TURN_MIN_SPEED)
	turn_cap[lane_id] = minf(speed_limit[lane_id], maxf(sqrt(TURN_LAT_ACCEL * radius), floor))


# @AI:FN <=_turn_cap_lane ; signed side of the link, from the crossing of arm in and arm out
# @AI:WHY cross.y: with Y up, a negative Y component means the exit arm sits clockwise, i.e. right
func _side_of(key: int, from_edge: int, to_edge: int) -> int:
	var ids: PackedInt32Array = ports.get(key, PackedInt32Array())
	var dirs: PackedVector3Array = port_dirs.get(key, PackedVector3Array())
	if ids.is_empty() or dirs.size() != ids.size():
		return 0
	var i := ids.find(from_edge)
	var j := ids.find(to_edge)
	if i < 0 or j < 0:
		return 0
	var cross := (-dirs[i]).cross(dirs[j])
	if absf(cross.y) <= TURN_SIDE_EPS:
		return 0
	return 1 if cross.y > 0.0 else -1


# @AI:FN <=change_system ; turn ceiling in m/s, 0 when the lane continues straight
func turn_cap_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return turn_cap[lane_id]


# @AI:FN <=crossing_system ; -1 right, 0 straight or unknown, 1 left
func turn_side_of(lane_id: int) -> int:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0
	return turn_side[lane_id]


# @AI:FN <=_write_faces, sim_view ; curve station of the entry face, s = 0 sits on it
func _entry_station(lane_id: int, curve: CurveSample) -> float:
	var entry := trim_entry[lane_id]
	return curve.total - entry if forward[lane_id] == 1 else entry


# @AI:FN <=_write_faces ; curve station of the exit face, s = run sits on it
func _exit_station(lane_id: int, curve: CurveSample) -> float:
	var entry := _entry_station(lane_id, curve)
	var run := run_of(lane_id)
	return entry - run if forward[lane_id] == 1 else entry + run


# @AI:FN <=sim_view ; face pose: origin on the lane centre, basis.x along travel
# @AI:WHY cached twin: face_pose_of reads the fill time cache, this one accepts any curve
func face_pose(lane_id: int, at_exit: bool, curve: CurveSample) -> Transform3D:
	var station := _exit_station(lane_id, curve) if at_exit else _entry_station(lane_id, curve)
	var head := RoadGeometry.point_at_station(curve, station)
	# @AI:WHY head is passed in: the direction helper used to resample the same station, a wasted lookup
	var dir := _station_dir(curve, station, head)
	var travel := -dir if forward[lane_id] == 1 else dir
	var z := travel.cross(Vector3.UP)
	if z.length_squared() < MIN_DIR:
		z = Vector3.RIGHT
	return Transform3D(Basis(travel, Vector3.UP, z.normalized()), head + RoadGeometry.lateral(dir) * center[lane_id])


# @AI:FN <=sim_view ; face pose straight from the row cache, no curve resample
# @AI:INVARIANT same result as face_pose on the curve the row was filled from
func face_pose_of(lane_id: int, at_exit: bool) -> Transform3D:
	if lane_id < 0 or lane_id >= total_lanes:
		return Transform3D.IDENTITY
	var travel := _out_t[lane_id] if at_exit else _in_t[lane_id]
	var origin := _out_p[lane_id] if at_exit else _in_p[lane_id]
	var z := travel.cross(Vector3.UP)
	if z.length_squared() < MIN_DIR:
		z = Vector3.RIGHT
	return Transform3D(Basis(travel, Vector3.UP, z.normalized()), origin)


# @AI:FN <=face_pose, _write_faces ; a to b tangent at a station, forward difference then backward fallback
static func _station_dir(curve: CurveSample, station: float, head: Vector3) -> Vector3:
	var ahead := RoadGeometry.point_at_station(curve, minf(station + 0.5, curve.total))
	var dir := ahead - head
	if dir.length_squared() < MIN_DIR:
		var back := RoadGeometry.point_at_station(curve, maxf(station - 0.5, 0.0))
		dir = head - back
	if dir.length_squared() < MIN_DIR:
		return Vector3.FORWARD
	return dir.normalized()


# @AI:FN <=sim_world, crossing_system ; downstream lane id, -1 at a dead end
func next_of(lane_id: int) -> int:
	if lane_id < 0 or lane_id >= total_lanes:
		return -1
	return next_lane[lane_id]


# @AI:FN <=sim_world, crossing_system ; stop line distance in metres, NO_STOP_LINE when absent
func stop_line_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return NO_STOP_LINE
	return stop_line[lane_id]


# @AI:FN <=change_system ; start of the painted approach solid zone in s, NO_SOLID when absent
func solid_from(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return NO_SOLID
	return solid_s[lane_id]


# @AI:FN <=sim_world signal plans ; arm index of a lane at its exit node, -1 when unknown
func arm_of(lane_id: int) -> int:
	if lane_id < 0 or lane_id >= total_lanes:
		return -1
	return arm_index[lane_id]
