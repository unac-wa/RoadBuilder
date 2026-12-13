class_name LaneGraphBuilder
extends LaneGraphQuery

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_graph_builder|extends=lane_graph_query.gd|deps=lane_graph_data.gd,lane_group.gd,curve_sample.gd,road_geometry.gd|next=lane_graph_linker.gd|risk=3
#@ai:tags=sim,lane,graph,build,port.key,junction.rep,port.bucket,arm
# @AI:IMPL hard pass over the source graph: curves, column sizes, port buckets, then the routing rank
# @AI:INVARIANT port key = junction rep, all member arms share one port bucket


# @AI:FN <=_build_full ; one curve sample per edge, edges without geometry are dropped
static func _sample_curves(graph, curve_of: Callable) -> Dictionary:
	var curves := {}
	for edge_id in graph.edges:
		var curve: CurveSample = curve_of.call(int(edge_id))
		if curve == null or curve.total <= 0.0:
			continue
		curves[int(edge_id)] = curve
	return curves


# @AI:FN <=_steppable, _fill_edge ; drivable slot list of one edge, medians skipped
static func _drivable_slots(edge) -> PackedInt32Array:
	var slots := PackedInt32Array()
	var group: LaneGroup = edge.lane_group
	if group == null:
		return slots
	for slot in group.lanes.size():
		if not Lane.is_median(group.lanes[slot].kind):
			slots.append(slot)
	return slots


# @AI:BLOCK tags=port.key,junction.rep,port.bucket ; physical node end to port key, one bucket per group
# @AI:FN <=_build_ports, _fill_edge, _step ; port key of a physical end: the junction rep, else the node
# @AI:WHY guarded: a test fixture graph carries no junction table, then every node is its own key
static func _key_of(graph, node: int) -> int:
	if graph != null and graph.has_method("junction_rep"):
		return int(graph.junction_rep(node))
	return node


# @AI:FN <=_build_ports, _fill_edge, _step ; the two port keys of a curve, in curve a/b order
static func _keys_of(graph, curve: CurveSample) -> Vector2i:
	return Vector2i(_key_of(graph, int(curve.a)), _key_of(graph, int(curve.b)))


# @AI:FN <=_build_ports, _step ; group centre for a junction key, the given fallback otherwise
static func _key_pos(graph, key: int, fallback: Vector3) -> Vector3:
	if graph != null and graph.has_method("is_junction_member") and graph.has_method("junction_center"):
		if graph.is_junction_member(key):
			return graph.junction_center(key)
	return fallback


# @AI:FN <=_step ; incident edge ids of a physical node, empty when the source cannot answer
static func _incident_of(graph, node: int) -> PackedInt32Array:
	if graph != null and graph.has_method("incident_edges"):
		return graph.incident_edges(node)
	return PackedInt32Array()


# @AI:FN <=_step ; add both stored port keys of one edge, so a bucket that lost this arm is visited
# @AI:WHY old keys: when a node joins a group its arm moves to the rep bucket, the old bucket keeps a copy
func _add_old_keys(dirty_keys: Dictionary, edge_id: int) -> void:
	var ends: Vector2i = edge_nodes.get(edge_id, Vector2i(-1, -1))
	if ends.x < 0:
		return
	dirty_keys[ends.x] = true
	dirty_keys[ends.y] = true


# @AI:FN <=_build_ports ; add one arm to the key index, duplicates rejected
func _port_index_add(key: int, edge_id: int) -> void:
	var list: PackedInt32Array = port_edges.get(key, PackedInt32Array())
	if list.has(edge_id):
		return
	list.append(edge_id)
	port_edges[key] = list


# @AI:FN <=_rebuild_node ; true when the current port keys of this edge include key
func _arm_at(edge_id: int, key: int) -> bool:
	var ends: Vector2i = edge_nodes.get(edge_id, Vector2i(-1, -1))
	return ends.x == key or ends.y == key


# @AI:FN <=_rebuild_node ; outward dir at the PHYSICAL end that belongs to key, never at the key
# @AI:WHY physical: the key of a group centre would collapse every arm heading onto one point
func _outward_at_key(graph, curve: CurveSample, edge, key: int) -> Vector3:
	var keys := _keys_of(graph, curve)
	if keys.x == key:
		return _outward(curve, edge, int(curve.a))
	if keys.y == key:
		return _outward(curve, edge, int(curve.b))
	return Vector3.ZERO


# @AI:FN <=_step ; true when every arm of a key is reachable from its old list or from the patch
# @AI:WHY net: a node that joins a group brings an arm no source here knows, so the full pass is safer
# @AI:INVARIANT an edge with no curve row is ignored: it was never a port arm of any bucket
func _arms_covered(graph, curves: Dictionary, key: int) -> bool:
	for edge_id in _arms_of(graph, key):
		if not edge_nodes.has(edge_id) or curves.has(edge_id) or _arm_at(edge_id, key):
			continue
		return false
	return true


# @AI:FN <=_arms_covered ; arm candidates of a key: the whole group for a member, the node itself otherwise
static func _arms_of(graph, key: int) -> PackedInt32Array:
	if graph == null:
		return PackedInt32Array()
	if graph.has_method("junction_incident_edges"):
		return graph.junction_incident_edges(key)
	if graph.has_method("incident_edges"):
		return graph.incident_edges(key)
	return PackedInt32Array()


# @AI:FN <=_build_links, _rebuild_node ; re-rank the continuations of one port key
# @AI:VAR old_ids: arms of the previous list, their routing rows are dropped before the rewrite
func _rebuild_node_links(key: int, old_ids: PackedInt32Array) -> void:
	for i in old_ids.size():
		var from_edge := old_ids[i]
		link_next.erase(state_for(from_edge, key))
		for j in old_ids.size():
			link_dot.erase((from_edge << 32) | old_ids[j])
	var ids: PackedInt32Array = ports.get(key, PackedInt32Array())
	var dirs: PackedVector3Array = port_dirs.get(key, PackedVector3Array())
	for i in ids.size():
		var from_edge := ids[i]
		var in_dir := -dirs[i]
		var ranked: Array[Port] = []
		for j in ids.size():
			if j == i:
				continue
			var dot := in_dir.dot(dirs[j])
			if dot <= MIN_TURN_DOT:
				continue
			var port := Port.new()
			port.edge = ids[j]
			port.dot = dot
			ranked.append(port)
		ranked.sort_custom(_port_dot_less)
		var states := PackedInt64Array()
		for port in ranked:
			var next_exit := _other_node(port.edge, key)
			if next_exit < 0:
				continue
			states.append(state_for(port.edge, next_exit))
			link_dot[(from_edge << 32) | port.edge] = port.dot
		link_next[state_for(from_edge, key)] = states


# @AI:FN <=_build_full, _step ; remember the structure the next guard compares against
func _snapshot(graph) -> void:
	_edge_count = graph.edges.size()
	_node_count = _node_count_of(graph)


# @AI:FN <=_steppable, _snapshot ; graph node count, -1 when the source cannot answer
static func _node_count_of(graph) -> int:
	var nodes: Variant = graph.get("nodes")
	if nodes is Dictionary:
		return (nodes as Dictionary).size()
	return -1


# @AI:FN <=_build_full, _step ; one version stamp per rebuild, never repeated by a later table
static func _bump() -> int:
	_serial += 1
	return _serial


# @AI:FN <=_build_full ; size every column once, so lookups never resize
func _allocate(graph) -> void:
	var max_edge := 0
	for edge_id in graph.edges:
		max_edge = maxi(max_edge, int(edge_id))
	_max_edge = max_edge
	total_lanes = (max_edge << SLOT_BITS) | SLOT_MASK
	total_lanes += 1
	length.resize(total_lanes)
	trim_entry.resize(total_lanes)
	next_gap.resize(total_lanes)
	width.resize(total_lanes)
	center.resize(total_lanes)
	speed_limit.resize(total_lanes)
	forward.resize(total_lanes)
	edge_id_of.resize(total_lanes)
	slot_of.resize(total_lanes)
	next_lane.resize(total_lanes)
	manual.resize(total_lanes)
	left_lane.resize(total_lanes)
	right_lane.resize(total_lanes)
	cross_left.resize(total_lanes)
	cross_right.resize(total_lanes)
	entry_node.resize(total_lanes)
	exit_node.resize(total_lanes)
	stop_line.resize(total_lanes)
	solid_s.resize(total_lanes)
	arm_index.resize(total_lanes)
	turn_cap.resize(total_lanes)
	turn_side.resize(total_lanes)
	_in_p.resize(total_lanes)
	_out_p.resize(total_lanes)
	_in_t.resize(total_lanes)
	_out_t.resize(total_lanes)
	speed_limit.fill(DEFAULT_SPEED)
	forward.fill(1)
	edge_id_of.fill(-1)
	slot_of.fill(-1)
	next_lane.fill(-1)
	left_lane.fill(-1)
	right_lane.fill(-1)
	entry_node.fill(-1)
	exit_node.fill(-1)
	stop_line.fill(NO_STOP_LINE)
	solid_s.fill(NO_SOLID)
	arm_index.fill(-1)


# @AI:BLOCK tags=junction,arm,port,angle,turn.link ; one port bucket per port key, ordered by outward angle
# @AI:FN <=_build_full ; bucket arms by key, the order must match road_mesh_builder NodeInfo.arms
# @AI:INVARIANT port key = junction rep, all member arms share one port bucket
# @AI:WHY physical end: the outward dir keeps the true heading of that member arm, the key would not
func _build_ports(graph, curves: Dictionary) -> void:
	var buckets: Dictionary[int, Array] = {}
	port_edges.clear()
	for edge_id in curves:
		var curve: CurveSample = curves[edge_id]
		var edge = graph.edges.get(edge_id)
		var keys := _keys_of(graph, curve)
		node_pos[keys.x] = _key_pos(graph, keys.x, curve.p0)
		node_pos[keys.y] = _key_pos(graph, keys.y, curve.p3)
		edge_nodes[edge_id] = keys
		edge_len[edge_id] = curve.total
		edge_speed[edge_id] = DEFAULT_SPEED
		_add_port(buckets, keys.x, edge_id, _outward(curve, edge, int(curve.a)))
		_add_port(buckets, keys.y, edge_id, _outward(curve, edge, int(curve.b)))
		_port_index_add(keys.x, edge_id)
		_port_index_add(keys.y, edge_id)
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
		ports[key] = ids
		port_angles[key] = angles
		port_dirs[key] = dirs
	_build_links()


# @AI:FN <=_build_ports ; append one arm to its key bucket
func _add_port(buckets: Dictionary[int, Array], key: int, edge_id: int, dir: Vector3) -> void:
	var port := Port.new()
	port.edge = edge_id
	port.dir = dir
	port.angle = atan2(dir.z, dir.x)
	var bucket: Array = buckets.get(key, [])
	bucket.append(port)
	buckets[key] = bucket


# @AI:FN <=_build_ports ; outward direction with three fallbacks: edge override, curve dir, chord
func _outward(curve: CurveSample, edge, node: int) -> Vector3:
	var dir := RoadGeometry.arm_outward_curve(curve, node)
	if dir.length_squared() < MIN_DIR and edge != null:
		dir = edge.get_tangent(node)
	if dir.length_squared() < MIN_DIR:
		var here := curve.p0 if node == curve.a else curve.p3
		var other := curve.p3 if node == curve.a else curve.p0
		dir = other - here
	if dir.length_squared() < MIN_DIR:
		return Vector3.ZERO
	return dir.normalized()


# @AI:FN <=_build_ports ; rank every outgoing arm by how straight it continues the incoming travel
# @AI:WHY one slot per incoming state: a car keeps exactly one continuation, routing picks the rest
func _build_links() -> void:
	for node in ports:
		_rebuild_node_links(node, PackedInt32Array())


# @AI:FN <=_build_ports ; ascending angle, the mesh junction uses the same order
static func _port_less(a: Port, b: Port) -> bool:
	return a.angle < b.angle


# @AI:FN <=_build_links ; straightest continuation first
static func _port_dot_less(a: Port, b: Port) -> bool:
	return a.dot > b.dot
