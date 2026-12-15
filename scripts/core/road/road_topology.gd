class_name RoadTopology
extends JunctionCapture

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_topology_surgery|extends=junction_capture.gd|deps=road_graph.gd,road_edge.gd,curve_sample.gd,point_hit.gd|callers=main.gd,chain_builder.gd,input_build.gd|risk=4
#@ai:chain=road_topology_state.gd,road_topology_geom.gd,road_topology_split.gd,road_topology_cleanup.gd,road_topology_crossings.gd,junction_capture.gd,road_topology.gd
#@ai:tags=topology,join,edge.cross,junction.finish,curve.split
# @AI:INVARIANT a split keeps every painted attribute: the road reads identical through the new node
# @AI:INVARIANT the new node gets explicit face tangents: deg-2 seams stay smooth, junctions stay square
# @AI:INVARIANT crossings closer than MIN_SPLIT_OFFSET to a face are rejected: junction trim needs room
# @AI:INVARIANT a split half under SHORT_STUB_LENGTH with a leaf far node is pruned into the junction
# @AI:INVARIANT a junction member never takes part in a weld, an absorb or a split: one member owns one arm
# @AI:INVARIANT curve t always comes from RoadGeometry.param_between, never from an index fraction
# @AI:HAZARD graph mutates in place: every id the caller cached may die on split


# @AI:FN <=main.gd:_ready
func _init(g: RoadGraph, curve_source: Callable, candidate_source: Callable) -> void:
	graph = g
	_curve_source = curve_source
	_candidate_source = candidate_source


# @AI:BLOCK tags=join,edge.cross,junction.finish
# @AI:FN <=road surgery callers ; split both roads at the crossing nearest to `near`
# @AI:WHY validate before mutating: a failed second split must not orphan the first
# @AI:WHY reuse an existing node near the hit: duplicate coincident nodes break the junction
func join_edges(edge_a: int, edge_b: int, near: Vector3) -> int:
	if edge_a == edge_b or not graph.edges.has(edge_a) or not graph.edges.has(edge_b):
		return -1
	var a_edge: RoadEdge = graph.edges[edge_a]
	var b_edge: RoadEdge = graph.edges[edge_b]
	if a_edge.has_node(b_edge.a) or a_edge.has_node(b_edge.b):
		return -1
	var hit := edge_crossing(edge_a, edge_b, near)
	if not hit.is_hit():
		return -1
	var reuse := graph.nearest_node(hit.point, MERGE_RADIUS)
	var a_at_reuse := reuse != -1 and a_edge.has_node(reuse)
	var b_at_reuse := reuse != -1 and b_edge.has_node(reuse)
	if a_at_reuse and b_at_reuse:
		return -1
	if a_at_reuse:
		return _finish_join(_join_at(edge_b, hit.point, reuse))
	if b_at_reuse:
		return _finish_join(_join_at(edge_a, hit.point, reuse))
	if _split_params(edge_a, hit.point, reuse).is_empty():
		return -1
	if _split_params(edge_b, hit.point, reuse).is_empty():
		return -1
	var first := split_edge(edge_a, hit.point, reuse)
	if first.is_empty():
		return -1
	var node_id := int(first["node"])
	if split_edge(edge_b, hit.point, node_id).is_empty():
		return -1
	return _finish_join(node_id)


# @AI:FN <=join_edges ; shared tail: a completed junction also absorbs dangling slivers
func _finish_join(node_id: int) -> int:
	if node_id == -1:
		return -1
	prune_short_stubs(node_id)
	absorb_inside_trim(node_id)
	cleanup_near_junction(node_id)
	return node_id


# @AI:FN <=join_edges ; single-road split onto an existing node, -1 on failure
func _join_at(edge_id: int, point: Vector3, node_id: int) -> int:
	if split_edge(edge_id, point, node_id).is_empty():
		return -1
	return node_id


# @AI:FN <=input_build.gd:_curve_click ; cut the new curve edge at its ascending targets
# @AI:SYNC input_build.gd:_curve_click
# @AI:SCHEMA curve_split: seams:PackedInt32Array ; tail:int
# @AI:WHY targets ascend by ta and pieces stay ordered along the curve: a settled lower half never holds a later target
# @AI:INVARIANT a group target is never reused as a split node: its rep already owns one arm
func split_curve_at_targets(edge_id: int, targets: Array[Dictionary]) -> Dictionary:
	var pieces: Array[int] = [edge_id]
	var seams := PackedInt32Array()
	var cursor := 0
	for target in targets:
		var node_id := int(target["node"])
		if not graph.nodes.has(node_id):
			continue
		var in_group := target.has("group")
		var pos: Vector3 = graph.junction_center(node_id) if in_group else graph.nodes[node_id]
		var i := cursor
		while i < pieces.size():
			# @AI:WHY a group is never reused as a split node: its rep already owns one arm
			var split := split_for_junction(pieces[i], pos, -1 if in_group else node_id)
			if split.is_empty():
				i += 1
				continue
			var seam := int(split["node"])
			pieces[i] = int(split["lower"])
			pieces.insert(i + 1, int(split["upper"]))
			# @AI:WHY the seam becomes a member pair: the curve keeps one arm per member
			if in_group:
				seams.append(seam)
				junction_pair_from_seam(seam, int(target["group"]))
			cursor = i + 1
			break
	var tail := edge_id
	if not pieces.is_empty():
		tail = pieces[pieces.size() - 1]
	return {"seams": seams, "tail": tail}


# @AI:FN <=join_edges ; nearest centreline crossing between two edges
# @AI:WHY brute force is fine: join runs once per click, not per frame
func edge_crossing(edge_a: int, edge_b: int, near: Vector3) -> PointHit:
	var curve_a: CurveSample = _curve_source.call(edge_a)
	var curve_b: CurveSample = _curve_source.call(edge_b)
	if curve_a == null or curve_b == null:
		return PointHit.miss()
	var best := PointHit.miss()
	var best_d := INF
	for i in range(curve_a.points.size() - 1):
		for j in range(curve_b.points.size() - 1):
			var hit := _segment_hit(curve_a.points[i], curve_a.points[i + 1], curve_b.points[j], curve_b.points[j + 1])
			if hit.is_empty():
				continue
			var point: Vector3 = curve_a.points[i].lerp(curve_a.points[i + 1], float(hit["t"]))
			var distance := point.distance_to(near)
			if distance < best_d:
				best_d = distance
				best = PointHit.hit(point)
	return best
