class_name LaneGraphFill

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_graph_fill|deps=lane_graph.gd,lane_graph_source.gd,lane_group.gd,curve_sample.gd,road_geometry.gd|callers=lane_graph_build.gd|risk=3
#@ai:tags=sim,lane,graph,fill,lane.row,face.cache,stop.line,solid.zone,port.key,junction.rep,port.bucket,next.lane,continuation,gap,neighbor,lane.change,turn.link
# @AI:IMPL all static: the first parameter t is the LaneGraph table this pass reads and writes
# @AI:IMPL three link passes: downstream lane, same direction neighbours, then the junction gap
# @AI:IMPL one row per travel lane: geometry, trims, stop line, speed, then the cached faces
# @AI:INVARIANT port key = junction rep, all member arms share one port bucket
# @AI:CONSTRAINT a static function never reaches an implicit instance: every table access goes through t

const JunctionPath = preload("res://scripts/core/road/junction_lane_path.gd")


# @AI:BLOCK tags=port.key,junction.rep,port.bucket ; one port bucket per port key, ordered by outward angle
# @AI:FN <=lane_graph_build.full ; bucket arms by key, the order must match road_mesh_builder NodeInfo.arms
# @AI:WHY physical end: the outward dir keeps the true heading of that member arm, the key would not
static func _ports(t: LaneGraph, graph, curves: Dictionary) -> void:
	var buckets: Dictionary[int, Array] = {}
	t.port_edges.clear()
	for edge_id in curves:
		var curve: CurveSample = curves[edge_id]
		var edge = graph.edges.get(edge_id)
		var keys := LaneGraphSource._keys_of(graph, curve)
		t.node_pos[keys.x] = LaneGraphSource._key_pos(graph, keys.x, curve.p0)
		t.node_pos[keys.y] = LaneGraphSource._key_pos(graph, keys.y, curve.p3)
		t.edge_nodes[edge_id] = keys
		t.edge_len[edge_id] = curve.total
		t.edge_speed[edge_id] = LaneGraph.DEFAULT_SPEED
		_add_port(buckets, keys.x, edge_id, _outward(curve, edge, int(curve.a)))
		_add_port(buckets, keys.y, edge_id, _outward(curve, edge, int(curve.b)))
		_port_index_add(t, keys.x, edge_id)
		_port_index_add(t, keys.y, edge_id)
	for key in buckets:
		var list: Array = buckets[key]
		list.sort_custom(_port_less)
		var ids := PackedInt32Array()
		var angles := PackedFloat32Array()
		var dirs := PackedVector3Array()
		for port in list:
			ids.append(port.edge)
			angles.append(port.angle)
			dirs.append(port.dir)
		t.ports[key] = ids
		t.port_angles[key] = angles
		t.port_dirs[key] = dirs
	_links(t)


# @AI:FN <=_ports ; add one arm to the key index, duplicates rejected
static func _port_index_add(t: LaneGraph, key: int, edge_id: int) -> void:
	var list: PackedInt32Array = t.port_edges.get(key, PackedInt32Array())
	if list.has(edge_id):
		return
	list.append(edge_id)
	t.port_edges[key] = list


# @AI:FN <=_ports ; append one arm to its key bucket
static func _add_port(buckets: Dictionary[int, Array], key: int, edge_id: int, dir: Vector3) -> void:
	var port := LaneGraph.Port.new()
	port.edge = edge_id
	port.dir = dir
	port.angle = atan2(dir.z, dir.x)
	var bucket: Array = buckets.get(key, [])
	bucket.append(port)
	buckets[key] = bucket


# @AI:FN <=_ports, lane_graph_build._rebuild_node ; outward direction with three fallbacks: edge override, curve dir, chord
static func _outward(curve: CurveSample, edge, node: int) -> Vector3:
	var dir := RoadGeometry.arm_outward_curve(curve, node)
	if dir.length_squared() < LaneGraph.MIN_DIR and edge != null:
		dir = edge.get_tangent(node)
	if dir.length_squared() < LaneGraph.MIN_DIR:
		var here := curve.p0 if node == curve.a else curve.p3
		var other := curve.p3 if node == curve.a else curve.p0
		dir = other - here
	if dir.length_squared() < LaneGraph.MIN_DIR:
		return Vector3.ZERO
	return dir.normalized()


# @AI:FN <=lane_graph_build._rebuild_node ; outward dir at the PHYSICAL end that belongs to key, never at the key
# @AI:WHY physical: the key of a group centre would collapse every arm heading onto one point
static func _outward_at_key(graph, curve: CurveSample, edge, key: int) -> Vector3:
	var keys := LaneGraphSource._keys_of(graph, curve)
	if keys.x == key:
		return _outward(curve, edge, int(curve.a))
	if keys.y == key:
		return _outward(curve, edge, int(curve.b))
	return Vector3.ZERO


# @AI:FN <=_ports ; rank every outgoing arm by how straight it continues the incoming travel
# @AI:WHY one slot per incoming state: a car keeps exactly one continuation, routing picks the rest
static func _links(t: LaneGraph) -> void:
	for node in t.ports:
		_rebuild_node_links(t, node, PackedInt32Array())


# @AI:FN <=_links, lane_graph_build._rebuild_node ; re-rank the continuations of one port key
# @AI:VAR old_ids: arms of the previous list, their routing rows are dropped before the rewrite
static func _rebuild_node_links(t: LaneGraph, key: int, old_ids: PackedInt32Array) -> void:
	for i in old_ids.size():
		var from_edge := old_ids[i]
		t.link_next.erase(LaneGraph.state_for(from_edge, key))
		for j in old_ids.size():
			t.link_dot.erase((from_edge << 32) | old_ids[j])
	var ids: PackedInt32Array = t.ports.get(key, PackedInt32Array())
	var dirs: PackedVector3Array = t.port_dirs.get(key, PackedVector3Array())
	for i in ids.size():
		var from_edge := ids[i]
		var in_dir := -dirs[i]
		var ranked: Array = []
		for j in ids.size():
			if j == i:
				continue
			var dot := in_dir.dot(dirs[j])
			if dot <= LaneGraph.MIN_TURN_DOT:
				continue
			var port := LaneGraph.Port.new()
			port.edge = ids[j]
			port.dot = dot
			ranked.append(port)
		ranked.sort_custom(_port_dot_less)
		var states := PackedInt64Array()
		for port in ranked:
			var next_exit := t._other_node(port.edge, key)
			if next_exit < 0:
				continue
			states.append(LaneGraph.state_for(port.edge, next_exit))
			t.link_dot[(from_edge << 32) | port.edge] = port.dot
		t.link_next[LaneGraph.state_for(from_edge, key)] = states


# @AI:FN <=_ports, lane_graph_build._rebuild_node ; ascending angle, the mesh junction uses the same order
static func _port_less(a: LaneGraph.Port, b: LaneGraph.Port) -> bool:
	return a.angle < b.angle


# @AI:FN <=_links ; straightest continuation first
static func _port_dot_less(a: LaneGraph.Port, b: LaneGraph.Port) -> bool:
	return a.dot > b.dot


# @AI:BLOCK tags=fill,lane.row,face.cache ; one row per travel lane, medians are skipped
# @AI:FN <=lane_graph_build.full ; every edge with a usable curve
static func _fill_lanes(t: LaneGraph, graph, curves: Dictionary) -> void:
	t.live_lanes = PackedInt32Array()
	for edge_id in curves:
		_fill_edge(t, graph, curves[edge_id], edge_id)


# @AI:FN <=_fill_lanes, lane_graph_build.step ; rewrite every travel lane of one edge, then its neighbours
static func _fill_edge(t: LaneGraph, graph, curve: CurveSample, edge_id: int) -> void:
	var edge = graph.edges.get(edge_id)
	if edge == null:
		return
	var group: LaneGroup = edge.lane_group
	var centers := LaneGraph.lane_centers(group)
	var solid_len := _stop_solid_of(edge)
	var keys := LaneGraphSource._keys_of(graph, curve)
	var slots := PackedInt32Array()
	var edge_min := INF
	for slot in group.lanes.size():
		var lane: Lane = group.lanes[slot]
		if Lane.is_median(lane.kind):
			continue
		slots.append(slot)
		var lane_id := LaneGraph.encode(edge_id, slot)
		# @AI:WHY before the fill: a row that was unused must join the compact list exactly once
		if t.length[lane_id] <= 0.0:
			t.live_lanes.append(lane_id)
		_fill_lane_row(t, edge, curve, group, centers, slot, solid_len, edge_id, keys)
		edge_min = minf(edge_min, t.speed_limit[lane_id])
	t.edge_slots[edge_id] = slots
	t.edge_speed[edge_id] = edge_min if edge_min < INF else LaneGraph.DEFAULT_SPEED
	t.boundary_forms[edge_id] = _read_boundaries(edge, group.lanes.size())
	t.edge_len[edge_id] = curve.total
	t.edge_nodes[edge_id] = keys
	_link_neighbors_edge(t, edge_id)


# @AI:FN <=_fill_edge ; one travel lane: geometry, trims, stop line, speed, face cache
# @AI:VAR keys: port keys of the curve ends, entry and exit are rewritten with them
static func _fill_lane_row(t: LaneGraph, edge, curve: CurveSample, group: LaneGroup, centers: PackedFloat32Array, slot: int, solid_len: float, edge_id: int, keys: Vector2i) -> void:
	var lane: Lane = group.lanes[slot]
	var lane_id := LaneGraph.encode(edge_id, slot)
	# @AI:INVARIANT forward means b->a: the paint layer puts a forward stop line and arrow at the a end
	var trip_exit := keys.x if lane.forward else keys.y
	t.width[lane_id] = lane.width
	t.center[lane_id] = centers[slot]
	t.forward[lane_id] = 1 if lane.forward else 0
	t.edge_id_of[lane_id] = edge_id
	t.slot_of[lane_id] = slot
	t.entry_node[lane_id] = keys.y if lane.forward else keys.x
	t.exit_node[lane_id] = trip_exit
	t.arm_index[lane_id] = t._arm_of(trip_exit, edge_id)
	# @AI:WHY both faces: the turn must run across the junction, so s starts and ends on the trim
	var trim_in: float = curve.trim_b if lane.forward else curve.trim_a
	var trim_exit: float = curve.trim_a if lane.forward else curve.trim_b
	t.trim_entry[lane_id] = trim_in
	var base := maxf(curve.total - trim_in - trim_exit, LaneGraph.MIN_LANE_LEN)
	t.length[lane_id] = base
	t.next_gap[lane_id] = 0.0
	_write_stop_line(t, edge, lane, lane_id, base, solid_len)
	var raw_speed: int = group.speed_limits[slot] if slot < group.speed_limits.size() else 0
	t.speed_limit[lane_id] = float(raw_speed) / 3.6 if raw_speed > 0 else LaneGraph.DEFAULT_SPEED
	_write_faces(t, lane_id, curve)


# @AI:FN <=_fill_lane_row, lane_graph_build._reset_rows ; stop line and approach solid zone measured from the entry face
# @AI:INVARIANT a band only exists at a junction: an arm count below three carries none
# @AI:WHY exit_node holds a port key: a welded group reaches three arms where a member alone would not
static func _write_stop_line(t: LaneGraph, edge, lane: Lane, lane_id: int, base: float, solid_len: float) -> void:
	var band: float = edge.crosswalk_length_a if lane.forward else edge.crosswalk_length_b
	var reach := LaneGraph.STOP_PAD + band + LaneGraph.STOP_GAP + lane.setback
	if t.arm_count(t.exit_node[lane_id]) >= 3:
		# @AI:INVARIANT measured from the entry face, so the nose still lands on the painted band
		t.stop_line[lane_id] = base - reach - LaneGraph.STOP_WIDTH
		# @AI:INVARIANT the solid zone ends on the stop line, same length the paint layer uses
		t.solid_s[lane_id] = maxf(t.stop_line[lane_id] - (lane.setback + solid_len), 0.0)
	else:
		t.stop_line[lane_id] = LaneGraph.NO_STOP_LINE
		t.solid_s[lane_id] = LaneGraph.NO_SOLID


# @AI:FN <=_fill_lane_row ; cache both faces once: the gap pass and the view read them
# @AI:WHY here: point_at_station and the tangent lookup were paid per gap and per view lane
static func _write_faces(t: LaneGraph, lane_id: int, curve: CurveSample) -> void:
	var entry := t.face_pose(lane_id, false, curve)
	var exit := t.face_pose(lane_id, true, curve)
	t._in_p[lane_id] = entry.origin
	t._in_t[lane_id] = entry.basis.x
	t._out_p[lane_id] = exit.origin
	t._out_t[lane_id] = exit.basis.x


# @AI:FN <=_fill_edge, lane_graph_build._reset_rows ; painted approach solid length of the edge, 0 when the source carries none
# @AI:WHY duck typed: the sim layer never imports RoadEdge, and a test fixture may omit the field
static func _stop_solid_of(edge) -> float:
	var value: Variant = edge.get("stop_solid")
	if value == null:
		return 0.0
	return float(value)


# @AI:FN <=_fill_edge ; snapshot of the sparse boundary overrides, AUTO resolves to crossable
static func _read_boundaries(edge, lane_total: int) -> Dictionary:
	var forms := {}
	if not edge.has_method("get_marking_form"):
		return forms
	for boundary in lane_total + 1:
		forms[boundary] = int(edge.get_marking_form(boundary))
	return forms


# @AI:BLOCK tags=next.lane,continuation ; one downstream lane per lane, guide pair first
# @AI:FN <=lane_graph_build.full ; manual guide override first, straightest downstream second
# @AI:WHY the guide wire is the owner of the turn: a user drawn pair must win over the geometry
static func _link_next(t: LaneGraph, graph) -> void:
	for lane_id in t.live_lanes:
		_link_next_lane(t, graph, lane_id)


# @AI:FN <=_link_next, lane_graph_build.step ; rewrite one row of next_lane and manual
static func _link_next_lane(t: LaneGraph, graph, lane_id: int) -> void:
	t.wait_paths.erase(lane_id)
	var key := t.exit_node[lane_id]
	var design = graph.get_junction_design(key) if graph.has_method("get_junction_design") else null
	if design is JunctionDesign and t.arm_count(key) >= 3:
		var path := _wait_path(t, graph, lane_id, design)
		if path != null:
			t.wait_paths[lane_id] = path
			t.next_lane[lane_id] = LaneGraph.encode(path.target.edge, path.target.slot)
			t.manual[lane_id] = 1 if path.manual else 0
			return
	var manual_id := _manual_next(t, design, lane_id)
	if manual_id >= 0:
		t.next_lane[lane_id] = manual_id
		t.manual[lane_id] = 1
		return
	var states := t.next_states(LaneGraph.state_for(t.edge_id_of[lane_id], t.exit_node[lane_id]))
	if states.is_empty():
		return
	var next_edge := LaneGraph.state_edge(states[0])
	var target := t.entry_lane(t.exit_node[lane_id], next_edge, t.slot_of[lane_id])
	if target >= 0:
		t.next_lane[lane_id] = target


# @AI:FN <=_link_next_lane ; lane of a stored guide pair that departs from the source lane's exit, else -1
# @AI:WHY design on the key: designs are stored on the junction rep, which is exactly the port key
static func _manual_next(t: LaneGraph, design, lane_id: int) -> int:
	var exit_key := t.exit_node[lane_id]
	if design == null:
		return -1
	for row in design.guide_overrides:
		if int(row.x) != t.edge_id_of[lane_id] or int(row.y) != t.slot_of[lane_id]:
			continue
		var target := LaneGraph.encode(int(row.z), int(row.w))
		if t.is_valid(target) and t.entry_node[target] == exit_key:
			return target
	return -1


static func _wait_path(t: LaneGraph, graph, lane_id: int, design: JunctionDesign) -> JunctionPath.Wait:
	var edge_id := t.edge_id_of[lane_id]
	var slot := t.slot_of[lane_id]
	if design.wait_for(edge_id, slot).x == JunctionDesign.WaitKind.NONE:
		return null
	var key := t.exit_node[lane_id]
	var arms := LaneGraphSource._wait_arms(graph, key, edge_id, t.forward[lane_id] == 1, t.ports[key])
	if arms.size() < 3:
		return null
	var source := JunctionPath.End.new(edge_id, slot, graph.edges[edge_id].lane_group.lanes[slot], t.face_pose_of(lane_id, true))
	var exits: Array[JunctionPath.End] = []
	for eid in arms:
		if eid == edge_id or not t.edge_nodes.has(eid) or t.edge_nodes[eid].x == t.edge_nodes[eid].y:
			continue
		var group: LaneGroup = graph.edges[eid].lane_group
		for target in t.entry_lanes(key, eid):
			var dest_slot := t.slot_of[target]
			exits.append(JunctionPath.End.new(eid, dest_slot, group.lanes[dest_slot], t.face_pose_of(target, false)))
	return JunctionPath.build(source, exits, design)


# @AI:FN <=_fill_edge ; same direction neighbours across a non median lane, plus the boundary style
static func _link_neighbors_edge(t: LaneGraph, edge_id: int) -> void:
	for slot in t.edge_slots.get(edge_id, PackedInt32Array()):
		_link_neighbor_row(t, LaneGraph.encode(edge_id, slot))


# @AI:FN <=_link_neighbors_edge ; one lane: nearest same heading neighbour on each side
# @AI:WHY reset first: a stripped boundary must not keep the neighbour of the previous build
static func _link_neighbor_row(t: LaneGraph, lane_id: int) -> void:
	var edge_id: int = t.edge_id_of[lane_id]
	var slot := t.slot_of[lane_id]
	var want_forward: bool = t.forward[lane_id] == 1
	t.left_lane[lane_id] = -1
	t.right_lane[lane_id] = -1
	t.cross_left[lane_id] = 0
	t.cross_right[lane_id] = 0
	var lower := _neighbor_slot(t, edge_id, slot, -1, want_forward)
	if lower >= 0:
		t.right_lane[lane_id] = LaneGraph.encode(edge_id, lower)
		t.cross_right[lane_id] = 1 if _crossable(t, edge_id, slot) else 0
	var upper := _neighbor_slot(t, edge_id, slot, 1, want_forward)
	if upper >= 0:
		t.left_lane[lane_id] = LaneGraph.encode(edge_id, upper)
		t.cross_left[lane_id] = 1 if _crossable(t, edge_id, slot + 1) else 0


# @AI:FN <=_link_neighbor_row ; nearest drivable slot step with the same travel heading
static func _neighbor_slot(t: LaneGraph, edge_id: int, slot: int, step: int, want_forward: bool) -> int:
	var probe := slot + step
	while probe >= 0 and probe < LaneGraph.MAX_SLOTS:
		var lane_id := LaneGraph.encode(edge_id, probe)
		if not t.is_valid(lane_id):
			return -1
		if (t.forward[lane_id] == 1) == want_forward:
			return probe
		probe += step
	return -1


# @AI:FN <=_link_neighbor_row ; a SOLID override blocks, AUTO and every dash stay crossable
static func _crossable(t: LaneGraph, edge_id: int, boundary: int) -> bool:
	var forms: Dictionary = t.boundary_forms.get(edge_id, {})
	return int(forms.get(boundary, 0)) != 2


# @AI:BLOCK tags=junction,gap,face ; the junction interior is charged to the incoming lane
# @AI:FN <=lane_graph_build.full ; every lane with a continuation grows by the distance between the two faces
# @AI:WHY cached faces: two point_at_station and two tangents per lane were pure repeat work
static func _link_gaps(t: LaneGraph) -> void:
	for lane_id in t.live_lanes:
		_link_gap_lane(t, lane_id)


# @AI:FN <=_link_gaps, lane_graph_build.step ; one row: gap = exit face to the next entry face
# @AI:INVARIANT length must hold the bare run when this runs, the gap is added on top of it
static func _link_gap_lane(t: LaneGraph, lane_id: int) -> void:
	var next := t.next_lane[lane_id]
	if next < 0:
		return
	var path: JunctionPath.Wait = t.wait_paths.get(lane_id)
	var gap := path.total if path != null else t._out_p[lane_id].distance_to(t._in_p[next])
	t.next_gap[lane_id] = gap
	t.length[lane_id] += gap
