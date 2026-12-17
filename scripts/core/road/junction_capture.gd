class_name JunctionCapture
extends RoadTopologyCrossings

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_capture|extends=road_topology_crossings.gd|deps=road_topology_crossings.gd,road_topology_geom.gd,road_graph.gd,road_edge.gd,junction_group.gd,junction_config.gd|next=road_topology.gd|risk=5
#@ai:tags=junction.capture,group.reach,leg.attach,seam.pair,member.guard,arm.angle,stub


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
	if JunctionConfig.debug_on():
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
	if JunctionConfig.debug_on():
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
	if JunctionConfig.debug_on():
		Log.info("group=%d rep=%d members=%d arm=edge:-1 angle=0.0 gap=0.00 reason=seam_pair=%d,%d" % [jid, group.rep, group.member_count(), result[0], result[1]], "junction", "junction_pair_from_seam")
	return result


# @AI:FN <=junction_try_capture, junction_add_leg_node, junction_add_leg_pair ; the shared capture rule
# @AI:VAR allow_stub: the pair path has road on both sides, so only the endpoint leg is stub checked
# @AI:INVARIANT the four rules run in a fixed order: reach, angle, gap, stub
# @AI:WHY acute angle: two arms are lines, so the sign of the caller direction must not decide the verdict
# @AI:WHY ramp groups own no hull body: legacy capture must never add legs to them
func _capture(point: Vector3, jid: int, dir: Vector3, half_width: float, allow_stub: bool, report := true) -> Dictionary:
	var group := graph.junction_group(jid)
	if group == null:
		return _capture_miss(point, "group", group, -1, 0.0, 0.0, report)
	if group.ramp:
		return _capture_miss(point, "ramp", group, -1, 0.0, 0.0, report)
	var centre := group.center
	var max_half := _group_arm_half(jid)
	var outward := _capture_outward(point, centre, dir)
	var distance := RoadGeometry.flat_distance(point, centre)
	if distance > max_half + JunctionConfig.capture_margin:
		return _capture_miss(point, "reach", group, -1, 0.0, distance, report)
	# @AI:WHY snap to the hull face: a leg starting inside the body has no visible asphalt of its own
	# @AI:WHY pair path keeps point: its two members must stay on the drawn leg to keep the road straight
	var seam := point
	if not allow_stub and distance < max_half and outward.length() > RoadGeometry.EPS:
		seam = centre + outward * max_half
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
			var deg := rad_to_deg(acos(clampf(absf(outward.dot(arm_dir)), 0.0, 1.0)))
			if deg < angle:
				angle = deg
				arm_edge = int(arm["edge"])
			gap = minf(gap, RoadGeometry.distance_to_segment(seam, graph.nodes[member], arm_far))
	if gap == INF:
		gap = distance
	if angle < JunctionConfig.min_arm_angle_deg:
		return _capture_miss(point, "angle", group, arm_edge, angle, gap, report)
	if gap < (half_width + max_half) * 0.5 + JunctionConfig.min_arm_gap:
		return _capture_miss(point, "gap", group, arm_edge, angle, gap, report)
	# @AI:WHY stub rule: a snap that barely moves the point leaves no leg past the group body
	if not allow_stub and RoadGeometry.flat_distance(point, seam) < JunctionConfig.short_stub_length:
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
