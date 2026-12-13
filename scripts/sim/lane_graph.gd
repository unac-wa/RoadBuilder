class_name LaneGraph
extends LaneGraphFiller

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_topology|extends=lane_graph_filler.gd|deps=lane.gd,lane_group.gd,road_geometry.gd|callers=follow_system.gd,sim_world.gd,crossing_system.gd,route_planner.gd,change_system.gd,sim_view.gd|risk=3
#@ai:chain=lane_graph_data.gd,lane_graph_query.gd,lane_graph_builder.gd,lane_graph_linker.gd,lane_graph_filler.gd,lane_graph.gd
#@ai:tags=sim,lane,graph,lane_id,encode,next.lane,stop.line,solid.zone,stop.solid,speed.limit,arm,junction,turn,edge.link,routing,incremental,dirty.edge,dirty.node,version,face.cache,port.key,junction.rep,port.bucket,key.index
# @AI:IMPL flat lane table for the sim: one integer id per drivable lane, no Lane or RoadEdge reference held
# @AI:IMPL the road source is duck typed: it only needs edges and edge.get_tangent
# @AI:IMPL junction groups: a port bucket, an arm list and a signal plan all live on the group rep
# @AI:IMPL build() patches the previous table in place for a small dirty set, full pass otherwise
# @AI:WHY duck typing: RoadGraph is a Node that logs through the Log autoload, which is missing under --script
# @AI:INVARIANT lane_id = (edge_id << SLOT_BITS) | slot; slot is the index inside LaneGroup.lanes
# @AI:INVARIANT one Packed*Array per attribute, indexed by lane_id; length 0 marks an unused id
# @AI:INVARIANT s is measured from the travel start: forward lanes use curve s, backward lanes use total - s
# @AI:INVARIANT only travel lanes exist here: median kinds are skipped, their slot stays unused
# @AI:INVARIANT smaller slot sits on the RIGHT of travel: the paint cursor grows toward the left
# @AI:INVARIANT boundary index i is the line between slot i-1 and slot i, so it is slot i's right boundary
# @AI:INVARIANT arm index follows the outward angle order, the same order the mesh junction uses
# @AI:INVARIANT port key = junction rep, all member arms share one port bucket
# @AI:INVARIANT edge_nodes holds port keys: a key is a real node id, its position is the group centre
# @AI:WHY key not physical id: one junction group must present a single junction to lights and arms
# @AI:INVARIANT directed edge state = (edge_id << 32) | exit_node, the only routing state here
# @AI:INVARIANT version grows on every rebuild and dirty_edges lists what the last patch touched
# @AI:CONSTRAINT no mesh, no Node, no file access, no Log dependency (must run under --script)
# @AI:CONSTRAINT the incremental path never scans the whole lane table: only the guard is O(edges)
# @AI:WHY no live_lanes repair: the guard rejects any lane count change, so a row never loses validity
# @AI:SYNC docs/模拟架构.md:5.2


# @AI:FN <=sim_world, route_planner, tests ; compile the road graph
# @AI:IMPL prev is patched in place when the dirty set is small, else a fresh table is returned
# @AI:WHY prev: the incremental path needs the previous rows, and the same object keeps the view caches
static func build(graph, curve_of: Callable, dirty: Dictionary = {}, prev: LaneGraph = null) -> LaneGraph:
	if graph == null:
		return LaneGraph.new()
	if prev != null and _steppable(graph, dirty, prev) and prev._step(graph, curve_of, dirty):
		return prev
	return _build_full(graph, curve_of)


# @AI:FN <=build ; the reference pipeline: every edge, every node, every lane
static func _build_full(graph, curve_of: Callable) -> LaneGraph:
	var result := LaneGraph.new()
	var curves := _sample_curves(graph, curve_of)
	result._allocate(graph)
	result._build_ports(graph, curves)
	result._fill_lanes(graph, curves)
	result._link_next(graph)
	result._link_gaps()
	result._compute_turn_caps()
	result._snapshot(graph)
	result.version = _bump()
	return result


# @AI:BLOCK tags=incremental,dirty.edge,dirty.node,guard ; patch the previous table instead of a full pass
# @AI:FN <=build ; true when the dirty set can be patched without risking a stale row
# @AI:WHY the guard first: correctness beats speed, any doubt falls back to the full pipeline
static func _steppable(graph, dirty: Dictionary, prev: LaneGraph) -> bool:
	if prev == null or prev.total_lanes <= 0 or dirty.is_empty():
		return false
	if bool(dirty.get("all", false)):
		return false
	var edges: PackedInt32Array = dirty.get("edges", PackedInt32Array())
	var nodes: PackedInt32Array = dirty.get("nodes", PackedInt32Array())
	if edges.is_empty() and nodes.is_empty():
		return false
	var edge_total: int = graph.edges.size()
	if edge_total != prev._edge_count:
		return false
	var node_count := _node_count_of(graph)
	if node_count >= 0 and prev._node_count >= 0 and node_count != prev._node_count:
		return false
	if edges.size() * DIRTY_SHARE > edge_total:
		return false
	for edge_id in edges:
		if not graph.edges.has(edge_id):
			return false
		if not prev.edge_nodes.has(edge_id):
			return false
		if edge_id > prev._max_edge:
			return false
		# @AI:WHY the exact slot list: a moved median keeps the count but swaps two rows
		if _drivable_slots(graph.edges[edge_id]) != prev.edge_slots.get(edge_id, PackedInt32Array()):
			return false
	return true


# @AI:FN <=build ; rebuild the rows of the dirty edges and of the lanes feeding their keys
# @AI:WHY false before any write: a degenerate fresh curve must not leave a half patched table
func _step(graph, curve_of: Callable, dirty: Dictionary) -> bool:
	var patch: PackedInt32Array = dirty.get("edges", PackedInt32Array())
	var nodes: PackedInt32Array = dirty.get("nodes", PackedInt32Array())
	var curves := {}
	for edge_id in patch:
		var curve: CurveSample = curve_of.call(edge_id)
		if curve == null or curve.total <= 0.0:
			return false
		curves[edge_id] = curve
	# @AI:BLOCK tags=port.key,junction.rep ; every touched bucket, old key of a patched arm included
	var dirty_keys := {}
	for node in nodes:
		dirty_keys[_key_of(graph, node)] = true
		for edge_id in _incident_of(graph, node):
			_add_old_keys(dirty_keys, edge_id)
	for edge_id in patch:
		_add_old_keys(dirty_keys, edge_id)
	for edge_id: int in curves:
		var curve: CurveSample = curves[edge_id]
		var keys := _keys_of(graph, curve)
		node_pos[keys.x] = _key_pos(graph, keys.x, curve.p0)
		node_pos[keys.y] = _key_pos(graph, keys.y, curve.p3)
		edge_nodes[edge_id] = keys
		edge_len[edge_id] = curve.total
		dirty_keys[keys.x] = true
		dirty_keys[keys.y] = true
	for key: int in dirty_keys:
		if not _arms_covered(graph, curves, key):
			return false
	for key: int in dirty_keys:
		# @AI:WHY again: a moved member shifts the group centre without any curve patch
		var old_pos: Vector3 = node_pos.get(key, Vector3.ZERO)
		node_pos[key] = _key_pos(graph, key, old_pos)
		_rebuild_node(graph, curves, key)
	for edge_id: int in curves:
		_fill_edge(graph, curves[edge_id], edge_id)
	var refresh := _refresh_set(curves, dirty_keys)
	_reset_rows(graph, curves, refresh)
	for lane_id in refresh:
		_link_next_lane(graph, lane_id)
	for lane_id in refresh:
		_link_gap_lane(lane_id)
	for lane_id in refresh:
		_turn_cap_lane(lane_id)
	dirty_edges = _dirty_reach(curves, dirty_keys)
	_snapshot(graph)
	version = _bump()
	return true


# @AI:FN <=_step ; lanes whose row depends on the patch: the dirty edges and every lane of a dirty key arm
# @AI:WHY no exit filter: a stored exit_node may still hold the old physical id after a key change
func _refresh_set(curves: Dictionary, dirty_keys: Dictionary) -> PackedInt32Array:
	var refresh := PackedInt32Array()
	var seen := {}
	for edge_id: int in curves:
		for slot in edge_slots[edge_id]:
			var lane_id := encode(edge_id, slot)
			seen[lane_id] = true
			refresh.append(lane_id)
	for key: int in dirty_keys:
		for edge_id in port_edges.get(key, PackedInt32Array()):
			for slot in edge_slots.get(edge_id, PackedInt32Array()):
				var lane_id := encode(edge_id, slot)
				if seen.has(lane_id):
					continue
				seen[lane_id] = true
				refresh.append(lane_id)
	return refresh


# @AI:FN <=_step ; strip the old junction gap and the old routing, so the three passes can refill them
# @AI:WHY key rewrite: entry/exit are port keys, a group join moves both without touching the geometry
# @AI:WHY base length: the row outside a dirty edge is unchanged, only its gap must be re-measured
func _reset_rows(graph, curves: Dictionary, refresh: PackedInt32Array) -> void:
	for lane_id in refresh:
		var edge_id: int = edge_id_of[lane_id]
		var ends: Vector2i = edge_nodes.get(edge_id, Vector2i(-1, -1))
		if ends.x < 0:
			continue
		entry_node[lane_id] = ends.y if forward[lane_id] == 1 else ends.x
		exit_node[lane_id] = ends.x if forward[lane_id] == 1 else ends.y
		arm_index[lane_id] = _arm_of(exit_node[lane_id], edge_id)
		if not curves.has(edge_id):
			var edge = graph.edges.get(edge_id)
			if edge == null:
				continue
			var base := maxf(length[lane_id] - next_gap[lane_id], MIN_LANE_LEN)
			length[lane_id] = base
			next_gap[lane_id] = 0.0
			_write_stop_line(edge, edge.lane_group.lanes[slot_of[lane_id]], lane_id, base, _stop_solid_of(edge))
		next_lane[lane_id] = -1
		manual[lane_id] = 0
		turn_cap[lane_id] = 0.0
		turn_side[lane_id] = 0


# @AI:FN <=_step ; edge ids the view must forget: the patch plus every arm of a dirty key
func _dirty_reach(curves: Dictionary, dirty_keys: Dictionary) -> PackedInt32Array:
	var reach := PackedInt32Array()
	var seen := {}
	for edge_id: int in curves:
		seen[edge_id] = true
		reach.append(edge_id)
	for key: int in dirty_keys:
		for edge_id in port_edges.get(key, PackedInt32Array()):
			if seen.has(edge_id):
				continue
			seen[edge_id] = true
			reach.append(edge_id)
	return reach


# @AI:FN <=_step, _build_links ; replace the port list and the routing rows of one port key
# @AI:WHY filter: a node that joins or leaves a group moves its arm to another key, the stale copy must go
# @AI:WHY cached dirs: a non dirty arm keeps its outward direction, so no curve resample is paid
func _rebuild_node(graph, curves: Dictionary, key: int) -> void:
	var old_ids: PackedInt32Array = ports.get(key, PackedInt32Array())
	var old_dirs: PackedVector3Array = port_dirs.get(key, PackedVector3Array())
	var ids := PackedInt32Array()
	var dirs := PackedVector3Array()
	for i in old_ids.size():
		var edge_id := old_ids[i]
		if not _arm_at(edge_id, key):
			continue
		if curves.has(edge_id):
			dirs.append(_outward_at_key(graph, curves[edge_id], graph.edges.get(edge_id), key))
		elif i < old_dirs.size():
			# @AI:WHY i not ids.size(): a dropped arm must not shift the cached dir of the next arm
			dirs.append(old_dirs[i])
		else:
			dirs.append(Vector3.ZERO)
		ids.append(edge_id)
	for edge_id: int in curves:
		if old_ids.has(edge_id) or not _arm_at(edge_id, key):
			continue
		ids.append(edge_id)
		dirs.append(_outward_at_key(graph, curves[edge_id], graph.edges.get(edge_id), key))
	if ids.is_empty():
		ports.erase(key)
		port_angles.erase(key)
		port_dirs.erase(key)
		port_edges.erase(key)
		_rebuild_node_links(key, old_ids)
		return
	port_edges[key] = ids.duplicate()
	var list: Array[Port] = []
	for i in ids.size():
		var port := Port.new()
		port.edge = ids[i]
		port.dir = dirs[i]
		port.angle = atan2(dirs[i].z, dirs[i].x)
		list.append(port)
	list.sort_custom(_port_less)
	var port_ids := PackedInt32Array()
	var angles := PackedFloat32Array()
	var out_dirs := PackedVector3Array()
	for port in list:
		port_ids.append(port.edge)
		angles.append(port.angle)
		out_dirs.append(port.dir)
	ports[key] = port_ids
	port_angles[key] = angles
	port_dirs[key] = out_dirs
	_rebuild_node_links(key, old_ids)
