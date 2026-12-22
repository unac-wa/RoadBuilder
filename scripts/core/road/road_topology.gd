class_name RoadTopology
extends RoadTopologyOps

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_topology_surgery|extends=road_topology_ops.gd|deps=road_graph.gd,road_edge.gd,curve_sample.gd,point_hit.gd,ramp_port.gd|callers=main.gd,chain_builder.gd,input_build.gd|risk=4
#@ai:chain=road_topology_base.gd,road_topology_ops.gd,road_topology.gd
#@ai:tags=topology,join,edge.cross,junction.capture,junction.finish,curve.split,ramp.port,ramp.attach
# @AI:INVARIANT a split keeps every painted attribute: the road reads identical through the new node
# @AI:INVARIANT the new node gets explicit face tangents: deg-2 seams stay smooth, junctions stay square
# @AI:INVARIANT crossings closer than MIN_SPLIT_OFFSET to a face are rejected: junction trim needs room
# @AI:INVARIANT a split half under SHORT_STUB_LENGTH with a leaf far node is pruned into the junction
# @AI:INVARIANT a junction member never takes part in a weld, an absorb or a split: one member owns one arm
# @AI:INVARIANT curve t always comes from RoadGeometry.param_between, never from an index fraction
# @AI:HAZARD graph mutates in place: every id the caller cached may die on split


# @AI:FN <=junction_add_leg_node, junction_add_leg_pair, main_input.gd:_build_target ; capture verdict of one new arm
# @AI:SCHEMA capture: ok:bool ; point:Vector3 ; node:int (rep on success, -1 on refusal) ; reason:String
# @AI:INVARIANT a refused capture leaves the graph untouched
func junction_try_capture(point: Vector3, jid: int, dir: Vector3, half_width: float, report := true) -> Dictionary:
	return _capture(point, jid, dir, half_width, false, report)


# @AI:FN <=main_input.gd:_build_target, main_input.gd:_attach_fresh_node ; new member node as the leg end, -1 on refusal
# @AI:INVARIANT a refused capture creates no node: the existing group keeps every member where it was
func junction_add_leg_node(point: Vector3, jid: int, dir: Vector3, half_width: float) -> int:
	return junction_add_captured_leg(jid, junction_try_capture(point, jid, dir, half_width))


func junction_add_captured_leg(jid: int, capture: Dictionary) -> int:
	var group := graph.junction_group(jid)
	if group == null or not capture.get("ok", false) or group.rep != int(capture["node"]):
		return -1
	var nid := graph.add_node(capture["point"], graph.get_node_height(group.rep))
	if not graph.add_junction_member(jid, nid):
		graph.remove_node(nid)
		return -1
	if JunctionConfig.is_debug_on():
		Log.info("group=%d rep=%d members=%d arm=edge:-1 angle=%.1f gap=%.2f reason=added_node=%d" % [jid, group.rep, group.member_count(), float(capture["angle"]), float(capture["gap"]), nid], "junction", "junction_add_leg_node")
	return nid


# @AI:FN <=chain_builder.gd:create_chain ; two members for a leg crossing the group, empty on refusal
# @AI:INVARIANT both members sit on the same seam: the road surface stays continuous through the body
# @AI:WHY a pass-through has road on both sides: the stub rule is skipped, the seam snaps to the hull face
func junction_add_leg_pair(point: Vector3, jid: int, dir: Vector3, half_width: float) -> PackedInt32Array:
	var result := PackedInt32Array()
	var capture := _capture(point, jid, dir, half_width, true)
	if not bool(capture["ok"]):
		return result
	var group := graph.junction_group(jid)
	if group == null:
		return result
	var height := graph.get_node_height(group.rep)
	var first := graph.add_node(capture["point"], height)
	var second := graph.add_node(capture["point"], height)
	if not graph.add_junction_member(jid, first):
		graph.remove_node(first)
		graph.remove_node(second)
		return result
	if not graph.add_junction_member(jid, second):
		graph.remove_junction_member(jid, first)
		graph.remove_node(first)
		graph.remove_node(second)
		return result
	result.append(first)
	result.append(second)
	if JunctionConfig.is_debug_on():
		Log.info("group=%d rep=%d members=%d arm=edge:-1 angle=%.1f gap=%.2f reason=added_pair=%d,%d" % [jid, group.rep, group.member_count(), float(capture["angle"]), float(capture["gap"]), first, second], "junction", "junction_add_leg_pair")
	return result


# @AI:FN <=chain_builder.gd:create_chain, main_input.gd:_curve_click ; turn a deg-2 seam into two members of the group
# @AI:SYNC road_graph.gd:commit_scoped
# @AI:INVARIANT the seam is a plain degree 2 node: splitting a member would give one arm two nodes
# @AI:INVARIANT both halves keep the seam position and height: the drawn road shape does not change
# @AI:WHY endpoint rewrite instead of add_edge: the two halves keep their own curve and painted data
func junction_pair_from_seam(seam_node: int, jid: int) -> PackedInt32Array:
	var result := PackedInt32Array()
	var group := graph.junction_group(jid)
	if group == null:
		return result
	if not graph.nodes.has(seam_node) or graph.is_junction_member(seam_node):
		Log.warn("group=%d rep=%d members=%d arm=edge:-1 angle=0.0 gap=0.00 reason=seam_member" % [jid, group.rep, group.member_count()], "junction", "junction_pair_from_seam")
		return result
	var ids := graph.incident_edges(seam_node)
	if ids.size() != 2:
		Log.warn("group=%d rep=%d members=%d arm=edge:-1 angle=0.0 gap=0.00 reason=seam_degree:%d" % [jid, group.rep, group.member_count(), ids.size()], "junction", "junction_pair_from_seam")
		return result
	ids.sort()
	var origin: Vector3 = graph.nodes[seam_node]
	var height := graph.get_node_height(seam_node)
	for eid in ids:
		var edge: RoadEdge = graph.edges.get(eid, null)
		if edge == null:
			Log.warn("group=%d rep=%d members=%d arm=edge:%d angle=0.0 gap=0.00 reason=seam_edge" % [jid, group.rep, group.member_count(), eid], "junction", "junction_pair_from_seam")
			return PackedInt32Array()
		var fresh := graph.add_node(origin, height)
		if edge.a == seam_node:
			edge.a = fresh
		else:
			edge.b = fresh
		graph.mark_edge(eid)
		result.append(fresh)
	# @AI:WHY invalidate: remove_node reads the incident list, the rewritten edges must be gone from it
	graph.invalidate_adjacency()
	graph.touch_spatial_node(seam_node)
	graph.remove_node(seam_node)
	for fresh in result:
		if not graph.add_junction_member(jid, fresh):
			return PackedInt32Array()
	# @AI:WHY scoped commit: remove_node saw no incident arm, the fresh members and their arms need the dirty marks
	var seed_nodes := PackedInt32Array()
	seed_nodes.append_array(result)
	for member in group.members:
		if graph.nodes.has(member) and not seed_nodes.has(member):
			seed_nodes.append(member)
	graph.commit_scoped(seed_nodes, ids)
	if JunctionConfig.is_debug_on():
		Log.info("group=%d rep=%d members=%d arm=edge:-1 angle=0.0 gap=0.00 reason=seam_pair=%d,%d" % [jid, group.rep, group.member_count(), result[0], result[1]], "junction", "junction_pair_from_seam")
	return result


# @AI:FN <=junction_try_capture, junction_add_leg_node, junction_add_leg_pair ; the shared capture rule
# @AI:VAR allow_stub: the pair path has road on both sides, so only the endpoint leg is stub checked
# @AI:INVARIANT the four rules run in a fixed order: reach, angle, gap, stub
# 单端接入用指向另一端的位移。穿过交口的双端道路才同时占用两个方向。
# @AI:WHY ramp groups own no hull body: legacy capture must never add legs to them
func _capture(point: Vector3, jid: int, dir: Vector3, half_width: float, allow_stub: bool, report := true) -> Dictionary:
	var group := graph.junction_group(jid)
	if group == null:
		return _capture_miss(point, "group", group, -1, 0.0, 0.0, report)
	if group.ramp:
		return _capture_miss(point, "ramp", group, -1, 0.0, 0.0, report)
	var centre := group.center
	var max_half := _group_arm_half(jid)
	var outward := _capture_outward(point, centre, dir) if allow_stub else RoadGeometry.flat_normalized(dir)
	var distance := RoadGeometry.flat_distance(point, centre)
	if not graph.relaxed_build and distance > max_half + JunctionConfig.capture_margin:
		return _capture_miss(point, "reach", group, -1, 0.0, distance, report)
	# @AI:WHY snap to the hull face: a leg starting inside the body has no visible asphalt of its own
	# @AI:WHY pair path keeps point: its two members must stay on the drawn leg to keep the road straight
	var seam := point
	if not allow_stub and distance < max_half and outward.length() > RoadGeometry.EPS:
		seam = centre + outward * max_half
	# 用可退缩范围内的端面估计分离距离。交口内部的中心线本就会相交。
	var remaining := (point + dir - seam).dot(outward)
	if graph.relaxed_build:
		# 如果吸附会越过另一端，直接使用落点以保留短路段。
		return {"ok": true, "point": point if remaining <= RoadGeometry.EPS else seam, "node": group.rep, "reason": "ok", "angle": 0.0, "gap": 0.0}
	var probe := seam
	if not allow_stub:
		probe += outward * maxf(remaining, 0.0) * JunctionConfig.max_trim_ratio
	var angle := 180.0
	var arm_edge := -1
	var gap := INF
	for member in group.members:
		if not graph.nodes.has(member):
			continue
		# @AI:WHY every arm: a merged member owns several roads, one arm would skew the angle test
		for arm in _member_arms(member):
			var arm_dir: Vector3 = arm["dir"]
			var arm_far: Vector3 = arm["far"]
			var alignment := outward.dot(arm_dir)
			var deg := rad_to_deg(acos(clampf(absf(alignment) if allow_stub else alignment, -1.0, 1.0)))
			if deg < angle:
				angle = deg
				arm_edge = int(arm["edge"])
			gap = minf(gap, RoadGeometry.distance_to_segment(probe, graph.nodes[member], arm_far))
	if gap == INF:
		gap = distance
	if not allow_stub and remaining <= RoadGeometry.EPS:
		return _capture_miss(point, "stub", group, arm_edge, angle, gap, report)
	if angle < JunctionConfig.min_arm_angle_deg:
		return _capture_miss(point, "angle", group, arm_edge, angle, gap, report)
	if gap < (half_width + max_half) * 0.5 + JunctionConfig.min_arm_gap:
		return _capture_miss(point, "gap", group, arm_edge, angle, gap, report)
	if not allow_stub and remaining < JunctionConfig.short_stub_length:
		return _capture_miss(point, "stub", group, arm_edge, angle, gap, report)
	return {"ok": true, "point": seam, "node": group.rep, "reason": "ok", "angle": angle, "gap": gap}


# @AI:FN <=_capture ; unit direction from the group centre toward the seam side
# @AI:WHY the caller may pass either end of the same line: flip it toward the point under the cursor
func _capture_outward(point: Vector3, centre: Vector3, dir: Vector3) -> Vector3:
	var flat := RoadGeometry.flat_normalized(dir)
	var toward := RoadGeometry.flat_normalized(point - centre)
	if flat.length() < RoadGeometry.EPS:
		flat = toward
	if flat.length() < RoadGeometry.EPS:
		return Vector3.ZERO
	if toward.length() > RoadGeometry.EPS and flat.dot(toward) < 0.0:
		flat = -flat
	return flat


# @AI:FN <=_capture ; one warn row in the fixed junction field order, plus the refusal verdict
func _capture_miss(point: Vector3, reason: String, group: JunctionGroup, arm: int, angle: float, gap: float, report := true) -> Dictionary:
	if report:
		var jid := group.id if group != null else -1
		var rep := group.rep if group != null else -1
		var members := group.member_count() if group != null else 0
		Log.warn("group=%d rep=%d members=%d arm=edge:%d angle=%.1f gap=%.2f reason=%s" % [jid, rep, members, arm, angle, gap, reason], "junction", "junction_try_capture")
	return {"ok": false, "point": point, "node": -1, "reason": reason}


# @AI:FN <=_capture ; outward direction and far end of every road leaving one member
# @AI:WHY list: a merged group may own several arms on the same member node
func _member_arms(member: int) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for eid in graph.incident_edges(member):
		if not graph.edges.has(eid):
			continue
		var edge: RoadEdge = graph.edges[eid]
		var dir := _arm_outward(member, eid)
		if dir.length() < RoadGeometry.EPS:
			continue
		var far := edge.other_node(member)
		if not graph.nodes.has(far):
			far = member
		result.append({"edge": int(eid), "dir": dir, "far": graph.nodes[far]})
	return result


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
	if a_edge.kind != b_edge.kind:
		return -1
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
# @AI:SCHEMA curve_split: seams:PackedInt32Array ; tail:int ; pieces:Array[int]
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
	return {"seams": seams, "tail": tail, "pieces": pieces}


# @AI:BLOCK tags=ramp.port,ramp.attach
# @AI:FN <=input_build.gd:_attach_ramp_endpoint, tests ; split old road at port station and group unwelded ramp members
# @AI:SYNC input_build.gd:_build_target
# @AI:SCHEMA ramp_attach: split_node:int ; group:int ; rep:int ; empty on refusal
# @AI:INVARIANT branch node never welds to split node: they sit a road half width apart
# @AI:INVARIANT group panel_members stays empty: the mesh layer owns the ramp transition
# @AI:WHY split first: a refused split leaves the branch node untouched for the legacy path
func attach_ramp_port(port: RampPort, branch_node: int) -> Dictionary:
	if port == null or not graph.edges.has(port.main_edge) or not graph.nodes.has(branch_node):
		Log.warn("ramp attach rejected edge=%d branch=%d reason=missing" % [port.main_edge if port != null else -1, branch_node], "junction", "attach_ramp_port")
		return {}
	if graph.is_junction_member(branch_node):
		Log.warn("ramp attach rejected edge=%d branch=%d reason=member" % [port.main_edge, branch_node], "junction", "attach_ramp_port")
		return {}
	var main_edge: RoadEdge = graph.edges[port.main_edge]
	if main_edge.is_sidewalk() or not graph.node_accepts_kind(branch_node, RoadEdge.Kind.ROAD):
		return {}
	if port.speed_lane and not port.fit_speed_lane(graph, _curve_source.call(port.main_edge)):
		return {}
	var split := split_for_junction(port.main_edge, port.split_point)
	if split.is_empty():
		Log.warn("edge=%d station=%.2f angle=%.1f side=%d ramp_kind=%d reason=split_guard" % [port.main_edge, port.split_station, port.angle_deg, port.side, port.ramp_kind], "junction", "attach_ramp_port")
		return {}
	var split_node := int(split["node"])
	if RoadGeometry.flat_distance(graph.nodes[branch_node], port.port_point) > RoadGeometry.EPS:
		graph.move_node(branch_node, port.port_point)
	graph.set_node_height(branch_node, port.port_point.y)
	var flow := port.primary_kind if port.ramp_kind == RampPort.Kind.BIDIR else port.ramp_kind
	var kind := JunctionGroup.Kind.DIVERGE if flow == RampPort.Kind.DIVERGE else JunctionGroup.Kind.MERGE
	var jid := graph.create_junction(PackedInt32Array([split_node, branch_node]), kind, split_node)
	if jid < 0:
		Log.warn("ramp attach rejected edge=%d station=%.2f angle=%.1f side=%d ramp_kind=%d reason=group" % [port.main_edge, port.split_station, port.angle_deg, port.side, port.ramp_kind], "junction", "attach_ramp_port")
		return {}
	var group := graph.junction_group(jid)
	if group == null:
		return {}
	group.ramp = true
	if port.mode_selected:
		group.ramp_speed_lane = port.speed_lane
	group.set_ramp_setting(&"run_m", port.run_m)
	group.panel_members = PackedInt32Array()
	graph.refresh_junction(jid)
	Log.info("group=%d rep=%d members=%d edge=%d station=%.2f angle=%.1f side=%d ramp_kind=%d reason=attached split=%d branch=%d" % [
		jid, group.rep, group.member_count(), port.main_edge, port.split_station, port.angle_deg, port.side, port.ramp_kind, split_node, branch_node,
	], "junction", "attach_ramp_port")
	return {"split_node": split_node, "group": jid, "rep": group.rep, "lower": split["lower"], "upper": split["upper"]}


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
