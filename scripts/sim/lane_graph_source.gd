class_name LaneGraphSource

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_graph_source|deps=lane_group.gd,lane.gd|callers=lane_graph_build.gd,lane_graph_fill.gd|risk=3
#@ai:tags=sim,lane,graph,source,duck.type,junction.rep,port.key,node.count,slot
# @AI:IMPL all static: the source graph is duck typed, this is the only file that knows its method names
# @AI:IMPL key index: a node maps to its junction rep, so one group owns one port bucket
# @AI:WHY duck typed: RoadGraph is a Node that logs through the Log autoload, which is missing under --script
# @AI:INVARIANT a test fixture may omit the junction table: then every node is its own key and its own bucket
# @AI:CONSTRAINT never import RoadGraph or RoadEdge here: the sim layer only sees edges and plain methods


# @AI:BLOCK tags=port.key,junction.rep,port.bucket ; physical node end to port key, one bucket per group
# @AI:FN <=lane_graph_build.apply_patch, lane_graph_fill._ports ; port key of a physical end: the junction rep, else the node
# @AI:WHY guarded: a test fixture graph carries no junction table, then every node is its own key
static func _key_of(graph, node: int) -> int:
	if graph != null and graph.has_method("junction_rep"):
		return int(graph.junction_rep(node))
	return node


# @AI:FN <=lane_graph_fill._ports, _fill_edge, lane_graph_build.apply_patch ; the two port keys of a curve, in curve a/b order
static func _keys_of(graph, curve: CurveSample) -> Vector2i:
	return Vector2i(_key_of(graph, int(curve.a)), _key_of(graph, int(curve.b)))


# @AI:FN <=lane_graph_fill._ports, lane_graph_build.apply_patch ; group centre for a junction key, the given fallback otherwise
static func _key_pos(graph, key: int, fallback: Vector3) -> Vector3:
	if graph != null and graph.has_method("is_junction_member") and graph.has_method("junction_center"):
		if graph.is_junction_member(key):
			return graph.junction_center(key)
	return fallback


# @AI:FN <=lane_graph_build.apply_patch ; incident edge ids of a physical node, empty when the source cannot answer
static func _incident_of(graph, node: int) -> PackedInt32Array:
	if graph != null and graph.has_method("incident_edges"):
		return graph.incident_edges(node)
	return PackedInt32Array()


static func refresh_ramp(table: LaneGraph, graph, curve_of: Callable, key: int) -> void:
	table.ramps.erase(key)
	if not table.ports.has(key) or table.arm_count(key) != 3 or not graph.has_method("junction_group") or not graph.has_method("junction_of"):
		return
	var group = graph.junction_group(graph.junction_of(key))
	if group == null or not group.ramp or group.members.size() != 2:
		return
	var member: int = group.members[1] if group.members[0] == key else group.members[0]
	var provider := curve_of.get_object()
	var plan = provider.get_ramp_plan(key) if provider != null and provider.has_method("get_ramp_plan") else null
	var ramp := LaneGraph.RampConnection.new()
	ramp.build(table, graph, key, member, plan)
	table.ramps[key] = ramp


# 逻辑合并只共享灯控，不在两个独立面板之间生成待行区。匝道没有交口面板。
static func _wait_arms(graph, key: int, edge_id: int, at_a: bool, ports: PackedInt32Array) -> PackedInt32Array:
	if not graph.has_method("junction_group") or not graph.has_method("junction_of"):
		return ports
	var group = graph.junction_group(graph.junction_of(key))
	if group == null:
		return ports
	if group.ramp:
		return PackedInt32Array()
	var edge = graph.edges[edge_id]
	var member: int = edge.a if at_a else edge.b
	if not group.has_panel() or not group.panel_members.has(member):
		return _incident_of(graph, member)
	var arms := PackedInt32Array()
	for node in group.panel_members:
		arms.append_array(_incident_of(graph, node))
	return arms


# @AI:FN <=lane_graph_build._arms_covered ; arm candidates of a key: the whole group for a member, the node itself otherwise
static func _arms_of(graph, key: int) -> PackedInt32Array:
	if graph == null:
		return PackedInt32Array()
	if graph.has_method("junction_incident_edges"):
		return graph.junction_incident_edges(key)
	if graph.has_method("incident_edges"):
		return graph.incident_edges(key)
	return PackedInt32Array()


# @AI:FN <=lane_graph_build.can_patch, _snapshot ; graph node count, -1 when the source cannot answer
static func _node_count_of(graph) -> int:
	var nodes: Variant = graph.get("nodes")
	if nodes is Dictionary:
		return (nodes as Dictionary).size()
	return -1


# @AI:FN <=lane_graph_build.can_patch, lane_graph_fill._fill_edge ; drivable slot list of one edge, medians skipped
static func _is_sidewalk(edge) -> bool:
	return edge.has_method("is_sidewalk") and edge.is_sidewalk()


static func _drivable_slots(edge) -> PackedInt32Array:
	var slots := PackedInt32Array()
	if _is_sidewalk(edge):
		return slots
	var group: LaneGroup = edge.lane_group
	if group == null:
		return slots
	for slot in group.lanes.size():
		if not Lane.is_median(group.lanes[slot].kind):
			slots.append(slot)
	return slots
