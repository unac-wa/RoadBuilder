class_name RoadTopologySplit
extends RoadTopologyGeom

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_topology_split|extends=road_topology_geom.gd|deps=road_topology_geom.gd,road_graph.gd,road_edge.gd,curve_sample.gd,road_geometry.gd|next=road_topology_cleanup.gd|risk=5
#@ai:tags=split,split.edge,dissolve,merge,inherit,tangent,curve.param


# @AI:FN <=main.gd build auto split, split tool, join tool
# @AI:SCHEMA split_result: node:int ; lower:int ; upper:int ; empty on failure
# @AI:VAR reuse_node: caller already owns a node at the crossing (join tool second split)
# @AI:VAR lock_tangents: junction splits pin the seam; plain split keeps deg-2 pass-through
func split_edge(edge_id: int, point: Vector3, reuse_node: int = -1, lock_tangents: bool = true, guard: float = MIN_SPLIT_OFFSET, ignore_transition_trim := false) -> Dictionary:
	var params := _split_params(edge_id, point, reuse_node, guard, ignore_transition_trim)
	if params.is_empty():
		return {}
	var edge: RoadEdge = graph.edges[edge_id]
	var curve: CurveSample = params["curve"]
	var t := float(params["t"])
	var split_point: Vector3 = params["point"]
	# @AI:WHY curve sample: a split on a ramp must place the new node on the deck, not the ground
	var elevation := split_point.y
	var node_id := reuse_node
	if node_id == -1:
		node_id = graph.add_node(split_point, elevation)
	else:
		graph.set_node_height(node_id, elevation)
	var lower_id := graph.add_edge(edge.a, node_id, null, edge.lane_group)
	var upper_id := graph.add_edge(node_id, edge.b, null, edge.lane_group)
	if lower_id == -1 or upper_id == -1:
		return {}
	var lower: RoadEdge = graph.edges[lower_id]
	var upper: RoadEdge = graph.edges[upper_id]
	_inherit(edge, lower, true)
	_inherit(edge, upper, false)
	# @AI:WHY de Casteljau halves keep the exact curve; auto halves re-derive from the tangents below
	if edge.manual_curve:
		var shape := _bezier_split(curve, t)
		lower.manual_curve = true
		lower.ctrl_a = shape["left_out"]
		lower.ctrl_b = shape["left_in"]
		upper.manual_curve = true
		upper.ctrl_a = shape["right_out"]
		upper.ctrl_b = shape["right_in"]
	# @AI:WHY manual halves must lock: deg-2 bisector smoothing would distort the exact split
	var travel := _bezier_tangent(curve, t)
	if lock_tangents or edge.manual_curve:
		graph.set_edge_tangents(lower_id, edge.get_tangent(edge.a), -travel)
		graph.set_edge_tangents(upper_id, travel, edge.get_tangent(edge.b))
	else:
		graph.set_edge_tangents(lower_id, edge.get_tangent(edge.a), Vector3.ZERO)
		graph.set_edge_tangents(upper_id, Vector3.ZERO, edge.get_tangent(edge.b))
	if graph.last_curve_edge == edge_id:
		graph.last_curve_edge = upper_id
	var station := _arc_at_param(curve, t)
	var fold_a := ignore_transition_trim and _is_transition_node(edge.a) and station <= curve.trim_a - edge.get_slide(false) + MIN_STUB_SPLIT_OFFSET
	var fold_b := ignore_transition_trim and _is_transition_node(edge.b) and curve.total - station <= curve.trim_b - edge.get_slide(true) + MIN_STUB_SPLIT_OFFSET
	var neighbor_a := _outer_neighbor(edge.a, node_id) if fold_a else edge.a
	var neighbor_b := _outer_neighbor(edge.b, node_id) if fold_b else edge.b
	graph.remove_edge(edge_id)
	# @AI:WHY fold a transition seam the split landed in: keeping both overlaps two bodies on one edge
	if fold_a:
		dissolve_node(edge.a)
	if fold_b:
		dissolve_node(edge.b)
	if fold_a:
		lower_id = _split_side_edge(node_id, neighbor_a, lower_id)
	if fold_b:
		upper_id = _split_side_edge(node_id, neighbor_b, upper_id)
	return {"node": node_id, "lower": lower_id, "upper": upper_id}


# @AI:FN <=split_edge ; neighbour beyond a transition seam before that seam is dissolved
func _outer_neighbor(node_id: int, split_node: int) -> int:
	for eid in graph.incident_edges(node_id):
		if not graph.edges.has(eid):
			continue
		var other: int = graph.edges[eid].other_node(node_id)
		if other != split_node:
			return other
	return node_id


# @AI:FN <=split_edge ; surviving half edge after a transition fold rewrote the split piece
func _split_side_edge(node_id: int, neighbor: int, fallback: int) -> int:
	if graph.edges.has(fallback) and graph.edges[fallback].other_node(node_id) == neighbor:
		return fallback
	for eid in graph.incident_edges(node_id):
		if graph.edges.has(eid) and graph.edges[eid].other_node(node_id) == neighbor:
			return eid
	return fallback


# @AI:FN <=main.gd merge tool ; fuse the two roads around a degree-2 node into one
# @AI:WHY manual arcs keep their outer control points: the fused curve must not snap straight
# @AI:INVARIANT both end faces keep their own offset/slide: only the middle node disappears
func dissolve_node(node_id: int) -> int:
	if not graph.nodes.has(node_id) or graph.degree(node_id) != 2:
		return -1
	var ids := graph.incident_edges(node_id)
	var first_id := int(ids[0])
	var second_id := int(ids[1])
	var first: RoadEdge = graph.edges[first_id]
	var second: RoadEdge = graph.edges[second_id]
	var n1 := first.other_node(node_id)
	var n2 := second.other_node(node_id)
	if not graph.nodes.has(n1) or not graph.nodes.has(n2) or n1 == n2:
		return -1
	if graph.edge_between(n1, n2) != -1:
		return -1
	var new_id := graph.add_edge(n1, n2, null, first.lane_group)
	if new_id == -1:
		return -1
	var merged: RoadEdge = graph.edges[new_id]
	_inherit(first, merged, true)
	merged.marking_colors = first.marking_colors.duplicate()
	merged.marking_patterns = first.marking_patterns.duplicate()
	merged.set_end_offset(false, first.get_offset(first.a != n1), first.get_slide(first.a != n1))
	merged.set_end_offset(true, second.get_offset(second.a != n2), second.get_slide(second.a != n2))
	merged.crosswalk_length_a = first.get_crosswalk_length(first.b == n1)
	merged.crosswalk_length_b = second.get_crosswalk_length(second.b == n2)
	merged.vertical_curve_a = first.get_vertical_curve(first.a != n1)
	merged.vertical_curve_b = second.get_vertical_curve(second.a != n2)
	if first.manual_curve or second.manual_curve:
		merged.manual_curve = true
		merged.ctrl_a = _end_ctrl(first_id, n1)
		merged.ctrl_b = _end_ctrl(second_id, n2)
	graph.set_edge_tangents(new_id, first.get_tangent(n1), second.get_tangent(n2))
	if graph.last_curve_edge == first_id or graph.last_curve_edge == second_id:
		graph.last_curve_edge = new_id
	graph.remove_edge(first_id)
	graph.remove_edge(second_id)
	graph.remove_node(node_id)
	return new_id


# @AI:FN <=main.gd build path, apply_crossings ; split that may land right next to a face
# @AI:WHY the resulting sliver is pruned at once: only degenerate halves must be refused
func split_for_junction(edge_id: int, point: Vector3, reuse_node: int = -1) -> Dictionary:
	return split_edge(edge_id, point, reuse_node, true, MIN_STUB_SPLIT_OFFSET, true)


func junction_split_point(edge_id: int, point: Vector3) -> PointHit:
	var params := _split_params(edge_id, point, -1, MIN_STUB_SPLIT_OFFSET, true)
	return PointHit.miss() if params.is_empty() else PointHit.hit(params["point"])
