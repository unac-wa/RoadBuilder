class_name RoadTopology
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=road_topology_surgery|deps=road_graph.gd,road_edge.gd,curve_sample.gd,road_geometry.gd,point_hit.gd,junction_config.gd,curve_util.gd,point_util.gd|callers=main.gd,chain_builder.gd|risk=4
#@ai:tags=topology,split,cross,junction.auto,merge,body.reach,curve.cross,absorb.guard,weld.guard,junction.capture,group.reach,leg.attach,seam.pair,member.guard,height.gate,junction.near.cleanup,node.prune,seam.dissolve
# @AI:INVARIANT a split keeps every painted attribute: the road reads identical through the new node
# @AI:INVARIANT the new node gets explicit face tangents: deg-2 seams stay smooth, junctions stay square
# @AI:INVARIANT crossings closer than MIN_SPLIT_OFFSET to a face are rejected: junction trim needs room
# @AI:INVARIANT a split half under SHORT_STUB_LENGTH with a leaf far node is pruned into the junction
# @AI:INVARIANT a junction member never takes part in a weld, an absorb or a split: one member owns one arm
# @AI:HAZARD graph mutates in place: every id the caller cached may die on split

const MIN_SPLIT_OFFSET := 2.0
const MERGE_RADIUS := 0.75
const CANDIDATE_MARGIN := 30.0
const PARALLEL_EPS := 0.0001
const MIN_SEGMENT_LENGTH := 0.0001

# @AI:VAR auto junction cleanup: a split half shorter than this stops being a road
const SHORT_STUB_LENGTH := 12.0
# @AI:VAR junction splits hug the face: the leftover sliver is pruned right after
const MIN_STUB_SPLIT_OFFSET := 0.5
# @AI:VAR junction welding: nodes closer than this collapse before a junction is made
const AUTO_WELD_RADIUS := 2.0
# @AI:VAR junction arm absorption: arms shorter than half width + pad are hidden by the body
const JUNCTION_ARM_PAD := 3.0
const ABSORB_PASSES := 4
# @AI:VAR mirrors road_mesh_base.TRIM_MAX_RATIO: a trim pinned to the clamp is a full-body arm
const JUNCTION_TRIM_CLAMP := 0.45

# @AI:VAR graph + providers: curve_source(eid) -> CurveSample; candidate_source(a, b, margin) -> edge ids
var graph: RoadGraph
var _curve_source: Callable
var _candidate_source: Callable


# @AI:BLOCK tags=split,dissolve,inherit
# @AI:FN <=main.gd:_ready
func _init(g: RoadGraph, curve_source: Callable, candidate_source: Callable) -> void:
	graph = g
	_curve_source = curve_source
	_candidate_source = candidate_source


# @AI:FN <=main.gd build auto split, split tool, join tool
# @AI:SCHEMA split_result: node:int ; lower:int ; upper:int ; empty on failure
# @AI:VAR reuse_node: caller already owns a node at the crossing (join tool second split)
# @AI:VAR lock_tangents: junction splits pin the seam; plain split keeps deg-2 pass-through
func split_edge(edge_id: int, point: Vector3, reuse_node: int = -1, lock_tangents: bool = true, guard: float = MIN_SPLIT_OFFSET) -> Dictionary:
	var params := _split_params(edge_id, point, reuse_node, guard)
	if params.is_empty():
		return {}
	var edge: RoadEdge = graph.edges[edge_id]
	var curve: CurveSample = params["curve"]
	var t := float(params["t"])
	var split_point: Vector3 = params["point"]
	# @AI:WHY curve sample: a split on a ramp must place the new node on the deck, not the ground
	var elevation := RoadGeometry.point_at_station(curve, t * curve.total).y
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
	graph.remove_edge(edge_id)
	return {"node": node_id, "lower": lower_id, "upper": upper_id}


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


# @AI:FN <=dissolve_node ; control offset of the sampled curve at node_id, relative to that end
func _end_ctrl(edge_id: int, node_id: int) -> Vector3:
	var curve: CurveSample = _curve_source.call(edge_id)
	if curve == null:
		return Vector3.ZERO
	if curve.a == node_id:
		return curve.ctrl_a - curve.p0
	return curve.ctrl_b - curve.p3


# @AI:BLOCK tags=crossing.scan,curve.cross,node.hit,apply
# @AI:FN <=main.gd build auto junction ; every centreline crossing of a straight new leg
# @AI:SCHEMA crossing_record: edge:int ; ta:float ; te:float ; point:Vector3 ; node:int (added by apply_crossings)
func segment_crossings(a: Vector3, b: Vector3, skip_nodes: PackedInt32Array, height_a := 0.0, height_b := 0.0) -> Array[Dictionary]:
	var records: Array[Dictionary] = []
	if not _candidate_source.is_valid():
		return records
	var candidates: Array = _candidate_source.call(a, b, CANDIDATE_MARGIN)
	for eid in candidates:
		_collect_crossings(int(eid), a, b, skip_nodes, records, height_a, height_b)
	records.sort_custom(_crossing_along_leg_less)
	return records


# @AI:FN <=main_input.gd:_curve_click ; centreline crossings of the sampled curve of an arc/complex build
# @AI:SYNC main_input.gd:_curve_click
# @AI:SCHEMA curve_crossing_record: edge:int ; ta:float ; te:float ; point:Vector3 ; node:int (set by apply_crossings)
# @AI:INVARIANT ta is the arc position along the whole new curve, so apply_crossings must not reorder it
func curve_crossings(points: PackedVector3Array, skip_nodes: PackedInt32Array, height_a := 0.0, height_b := 0.0) -> Array[Dictionary]:
	var records: Array[Dictionary] = []
	if not _candidate_source.is_valid() or points.size() < 2:
		return records
	var leg_total := 0.0
	for i in range(points.size() - 1):
		leg_total += points[i].distance_to(points[i + 1])
	if leg_total <= MIN_SEGMENT_LENGTH:
		return records
	var guard := minf(MIN_SPLIT_OFFSET, leg_total * 0.25)
	var ahead := 0.0
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var seen: Dictionary[int, bool] = {}
		var candidates: Array = _candidate_source.call(a, b, CANDIDATE_MARGIN)
		for eid in candidates:
			var edge_id := int(eid)
			if seen.has(edge_id):
				continue
			seen[edge_id] = true
			_collect_curve_crossings(edge_id, a, b, ahead, leg_total, guard, skip_nodes, records, height_a, height_b)
		ahead += a.distance_to(b)
	records.sort_custom(_crossing_along_leg_less)
	return records


# @AI:FN <=main_input.gd:_curve_click ; existing junction nodes the sampled curve runs through
# @AI:WHY deg-2 nodes are skipped: their seams are real edges, a split there already connects
# @AI:INVARIANT a member is skipped: the leg reuses the whole group, never a single arm of it
# @AI:SCHEMA curve_node_hit: ta:float ; node:int ; group:int (group hits only)
func node_hits_on_curve(points: PackedVector3Array, skip_nodes: PackedInt32Array, height_a := 0.0, height_b := 0.0) -> Array[Dictionary]:
	var records: Array[Dictionary] = []
	if points.size() < 2:
		return records
	var total := 0.0
	for i in range(points.size() - 1):
		total += points[i].distance_to(points[i + 1])
	if total <= MIN_SEGMENT_LENGTH:
		return records
	var ahead := 0.0
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var ab := b - a
		var span := ab.length()
		var span_squared := maxf(ab.length_squared(), MIN_SEGMENT_LENGTH)
		for nid in graph.nodes:
			if skip_nodes.has(nid) or graph.degree(nid) < 3 or graph.is_junction_member(int(nid)):
				continue
			var point: Vector3 = graph.nodes[nid]
			var ta := (point - a).dot(ab) / span_squared
			if ta <= 0.0 or ta >= 1.0:
				continue
			if point.distance_to(a + ab * ta) > maxf(AUTO_WELD_RADIUS, body_reach(int(nid))):
				continue
			# @AI:WHY height gate: this leg never reuses a node on a far deck
			if absf(graph.get_node_height(int(nid)) - lerpf(height_a, height_b, (ahead + span * ta) / total)) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
				continue
			records.append({"ta": (ahead + span * ta) / total, "node": nid})
		_append_group_curve_hits(a, ab, span, span_squared, ahead, total, skip_nodes, records, height_a, height_b)
		ahead += span
	records.sort_custom(_crossing_along_leg_less)
	return records


# @AI:FN <=node_hits_on_curve ; group centres the sampled curve runs through
# @AI:WHY one member per arm: a curve inside the hull owns no arm node, the group is the chain stop
func _append_group_curve_hits(a: Vector3, ab: Vector3, span: float, span_squared: float, ahead: float, total: float, skip_nodes: PackedInt32Array, records: Array[Dictionary], height_a := 0.0, height_b := 0.0) -> void:
	for jid in graph.junctions:
		var group: JunctionGroup = graph.junction_group(int(jid))
		if group == null or skip_nodes.has(group.rep):
			continue
		var ta := (group.center - a).dot(ab) / span_squared
		if ta <= 0.0 or ta >= 1.0:
			continue
		if group.center.distance_to(a + ab * ta) > maxf(AUTO_WELD_RADIUS, body_reach(group.rep)):
			continue
		# @AI:WHY height gate: a group on a far deck is not a chain stop
		if absf(graph.get_node_height(group.rep) - lerpf(height_a, height_b, (ahead + span * ta) / total)) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		records.append({"ta": (ahead + span * ta) / total, "node": group.rep, "group": int(jid)})


# @AI:FN <=main_input.gd:_curve_click ; ascending ta order for the merged split targets
func sort_targets_by_ta(records: Array[Dictionary]) -> void:
	records.sort_custom(_crossing_along_leg_less)


# @AI:FN <=main_base._create_chain ; existing nodes the new leg passes through
# @AI:WHY a leg through a junction node crosses no segment: reuse that node as a chain stop
# @AI:INVARIANT a member is skipped: reusing an arm node would give it a second arm
# @AI:SCHEMA leg_node_hit: ta:float ; node:int ; group:int (group hits only, node is the rep)
func node_hits_on_leg(a: Vector3, b: Vector3, skip_nodes: PackedInt32Array, height_a := 0.0, height_b := 0.0) -> Array[Dictionary]:
	var records: Array[Dictionary] = []
	var span := b - a
	var length_squared := maxf(span.length_squared(), MIN_SEGMENT_LENGTH)
	for nid in graph.nodes:
		if skip_nodes.has(nid) or graph.is_junction_member(int(nid)):
			continue
		var point: Vector3 = graph.nodes[nid]
		var ta := (point - a).dot(span) / length_squared
		if ta <= 0.0 or ta >= 1.0:
			continue
		# @AI:WHY body reach instead of the weld radius: a wide junction hides its own asphalt,
		# @AI:WHY so a leg through the road must reuse that node or the new road never connects
		if RoadGeometry.distance_to_segment(point, a, b) > maxf(AUTO_WELD_RADIUS, body_reach(int(nid))):
			continue
		# @AI:WHY height gate: this leg never reuses a node on a far deck
		if absf(graph.get_node_height(int(nid)) - lerpf(height_a, height_b, ta)) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		records.append({"ta": ta, "node": nid})
	# @AI:WHY group centres: a leg across an existing junction inherits the group, never a single arm node
	for jid in graph.junctions:
		var group: JunctionGroup = graph.junction_group(int(jid))
		if group == null or skip_nodes.has(group.rep):
			continue
		var ta := (group.center - a).dot(span) / length_squared
		if ta <= 0.0 or ta >= 1.0:
			continue
		if RoadGeometry.distance_to_segment(group.center, a, b) > maxf(AUTO_WELD_RADIUS, body_reach(group.rep)):
			continue
		# @AI:WHY height gate: a group on a far deck is not a chain stop
		if absf(graph.get_node_height(group.rep) - lerpf(height_a, height_b, ta)) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		records.append({"ta": ta, "node": group.rep, "group": int(jid)})
	records.sort_custom(_crossing_along_leg_less)
	return records


# @AI:FN <=main.gd build auto junction ; split crossed roads, nodes ordered along the new leg
# @AI:WHY per-edge ascending te: a second crossing of the same road lives on its upper half
func apply_crossings(records: Array[Dictionary], keep: PackedInt32Array = []) -> PackedInt32Array:
	var groups: Dictionary[int, Array] = {}
	for record in records:
		var eid := int(record["edge"])
		var group: Array = groups.get(eid, [])
		group.append(record)
		groups[eid] = group
	var created: Array[Dictionary] = []
	for eid in groups:
		var group: Array = groups[eid]
		group.sort_custom(_crossing_along_edge_less)
		var current := eid
		for record in group:
			var result := split_for_junction(current, record["point"])
			if result.is_empty():
				continue
			record["node"] = int(result["node"])
			created.append(record)
			current = int(result["upper"])
	created.sort_custom(_crossing_along_leg_less)
	var nodes: PackedInt32Array = []
	for record in created:
		prune_short_stubs(int(record["node"]))
		absorb_short_arms(int(record["node"]), keep)
		nodes.append(int(record["node"]))
	return nodes


# @AI:BLOCK tags=stub.prune,arm.absorb,trim.reach,absorb.guard,weld.guard
# @AI:FN <=apply_crossings, join_edges, main_input.gd:_build_target ; hand a sliver road end to the junction
# @AI:INVARIANT prune only leaf strips: the far node must own no other edge
# @AI:INVARIANT never prune every arm: the junction must keep one real road to sit on
# @AI:INVARIANT a group member is skipped: one member owns one arm, welding it would swallow that leg
# @AI:WHY a strip shorter than the junction body reads as a broken spur, so it is absorbed
func prune_short_stubs(node_id: int) -> void:
	if not graph.nodes.has(node_id) or graph.is_junction_member(node_id):
		return
	var strips := graph.incident_edges(node_id)
	var doomed: PackedInt32Array = []
	var doomed_far: PackedInt32Array = []
	for eid in strips:
		if not graph.edges.has(eid):
			continue
		var curve: CurveSample = _curve_source.call(eid)
		if curve == null or curve.total >= SHORT_STUB_LENGTH:
			continue
		var edge: RoadEdge = graph.edges[eid]
		var far := edge.other_node(node_id)
		# @AI:WHY degree 1 only: a far node with 2+ arms belongs to another junction
		if graph.degree(far) != 1:
			continue
		doomed.append(eid)
		doomed_far.append(far)
	# @AI:WHY both halves short means the whole road is short: absorbing it would erase it
	if doomed.size() >= strips.size():
		return
	for i in doomed.size():
		graph.remove_edge(doomed[i])
		if graph.degree(doomed_far[i]) == 0:
			graph.remove_node(doomed_far[i])


# @AI:FN <=absorb_short_arms, absorb_inside_trim ; true only for a leaf sliver end
# @AI:WHY 只吸收叶子残段: a far node of degree >= 2 may hang other roads, welding it would merge them
func _can_absorb(far: int, keep: PackedInt32Array) -> bool:
	if far < 0 or not graph.nodes.has(far):
		return false
	if keep.has(far):
		return false
	return graph.degree(far) <= 1


# @AI:VAR planned arm: the build chain's own direction and half width, counted before its edges exist
# @AI:WHY without it a T junction only measured the crossed road: the new road width was ignored
# @AI:INVARIANT a weld never leaves a bare node: a lone leaf arm is refused
# @AI:INVARIANT a group member is skipped: its arms are the group, not a sliver of another junction
# @AI:WHY a blocked arm stays listed: retrying the same refused weld every pass would spin forever
func absorb_short_arms(node_id: int, keep: PackedInt32Array = [], planned: Array[Vector3] = [], planned_half := 0.0) -> void:
	if graph.is_junction_member(node_id):
		return
	var blocked: PackedInt32Array = []
	for _pass in ABSORB_PASSES:
		# @AI:WHY not degree 2 only: prune_short_stubs drops a leaf arm first and every weld lowers
		# @AI:WHY the degree, so a second short arm used to survive next to the junction
		if not graph.nodes.has(node_id) or graph.degree(node_id) == 0:
			return
		var strips := graph.incident_edges(node_id)
		var target := -1
		var target_far := -1
		for eid in strips:
			if not graph.edges.has(eid) or blocked.has(eid):
				continue
			var curve: CurveSample = _curve_source.call(eid)
			if curve == null or curve.total >= _arm_reach(node_id, eid, planned, planned_half):
				continue
			var far := graph.edges[eid].other_node(node_id)
			if not graph.nodes.has(far):
				continue
			if keep.has(far):
				# @AI:WHY the kept node is the chain endpoint: fold this junction into it instead
				graph.weld_node(node_id, far)
				return
			# @AI:WHY skip one ineligible arm only: the remaining arms must still be scanned
			if not _can_absorb(far, keep):
				continue
			target = eid
			target_far = far
			break
		if target == -1:
			return
		# @AI:WHY lone short leaf arm is the whole road: folding it would leave an orphan node
		if strips.size() == 1 and graph.degree(target_far) == 1:
			return
		if not graph.weld_node(target_far, node_id):
			blocked.append(target)
			continue


# @AI:FN <=_create_chain, join_edges ; weld every arm fully hidden by the real junction trim
# @AI:WHY mesh trim is the only true threshold: it already folds road width, skew and fillets
# @AI:INVARIANT a group member is skipped: the group owns its arms, the trim rule is not applied to it
# @AI:HAZARD needs a junction: below degree 3 there is no body, so the arm reach test is used instead
func absorb_inside_trim(node_id: int, keep: PackedInt32Array = []) -> void:
	if graph.is_junction_member(node_id):
		return
	var blocked: PackedInt32Array = []
	for _pass in ABSORB_PASSES:
		if not graph.nodes.has(node_id) or graph.degree(node_id) < 3:
			return
		var strips := graph.incident_edges(node_id)
		if strips.size() <= 1:
			return
		var target := -1
		var target_far := -1
		for eid in strips:
			if not graph.edges.has(eid) or blocked.has(eid):
				continue
			var curve: CurveSample = _curve_source.call(eid)
			if curve == null:
				continue
			var trim := curve.trim_a if curve.a == node_id else curve.trim_b
			var far := graph.edges[eid].other_node(node_id)
			if not graph.nodes.has(far):
				continue
			# @AI:WHY the builder cache is one frame stale: a junction made this click still reports
			# @AI:WHY trim 0, so the body reach stands in for it until the rebuild lands
			if trim <= 0.001:
				# @AI:WHY a guessed reach never folds the junction away: only the real trim may
				if keep.has(far) or curve.total > _arm_reach(node_id, eid):
					continue
			# @AI:WHY clamp test: mesh caps trim at this ratio, a capped arm lies fully inside
			elif trim < curve.total * JUNCTION_TRIM_CLAMP - 0.001:
				continue
			if keep.has(far):
				graph.weld_node(node_id, far)
				return
			# @AI:WHY skip one ineligible arm only: the remaining arms must still be scanned
			if not _can_absorb(far, keep):
				continue
			target = eid
			target_far = far
			break
		if target == -1:
			return
		if not graph.weld_node(target_far, node_id):
			blocked.append(target)


# @AI:BLOCK tags=junction.near.cleanup,node.prune,seam.dissolve
# @AI:FN <=join_edges, chain_builder.gd:create_chain, main_input.gd:_curve_click ; drop plain nodes closer than the weld radius to a fresh junction
# @AI:INVARIANT keep, junction members, the centre node and degree >= 3 stay untouched
# @AI:WHY degree split: a tip would leave an orphan spur so it is removed, a seam folds back into one road
# @AI:WHY snapshot ids: the loop removes and dissolves nodes, so the live dictionary must not be iterated
# @AI:HAZARD dissolves share the merge tool geometry guards: a refused dissolve leaves the node alone
func cleanup_near_junction(node_id: int, keep: PackedInt32Array = []) -> int:
	if not graph.nodes.has(node_id) or graph.is_junction_member(node_id):
		return 0
	var centre: Vector3 = graph.nodes[node_id]
	var height := graph.get_node_height(node_id)
	# @AI:WHY body aware: a wide road hides its own asphalt, a fixed weld radius misses nodes inside the hull
	var radius := maxf(JunctionConfig.weld_radius, body_reach(node_id))
	var ids := PackedInt32Array()
	for nid in graph.nodes:
		ids.append(int(nid))
	ids.sort()
	var removed := 0
	for nid in ids:
		if not graph.nodes.has(nid) or nid == node_id or keep.has(nid):
			continue
		if graph.is_junction_member(nid):
			continue
		if RoadGeometry.flat_distance(centre, graph.nodes[nid]) > radius:
			continue
		# @AI:WHY height gate: a node on a far deck does not belong to this junction
		if absf(graph.get_node_height(nid) - height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		var degree := graph.degree(nid)
		if degree == 1:
			graph.remove_node(nid)
			removed += 1
		elif degree == 2 and dissolve_node(nid) != -1:
			removed += 1
	if removed > 0:
		Log.info("junction near cleanup node=%d removed=%d radius=%.2f" % [node_id, removed, radius], "junction", "cleanup_near_junction")
	return removed


# @AI:FN <=absorb_short_arms ; arm length the junction body needs, mirrors _junction_trim
# @AI:WHY skew crossings project far: the curb apex sits at half width / tan(angle/2)
func _arm_reach(node_id: int, edge_id: int, planned: Array[Vector3] = [], planned_half := 0.0) -> float:
	var edge: RoadEdge = graph.edges[edge_id]
	var half := edge.width * 0.5
	var dir := _arm_outward(node_id, edge_id)
	if dir.length() < RoadGeometry.EPS:
		return half
	var base := graph.nodes[node_id]
	var p_a := base + RoadGeometry.lateral(dir) * half
	var reach := half
	for other in graph.incident_edges(node_id):
		if other == edge_id or not graph.edges.has(other):
			continue
		var other_edge: RoadEdge = graph.edges[other]
		reach = maxf(reach, _reach_against(base, p_a, dir, _arm_outward(node_id, other), other_edge.width * 0.5))
	for planned_dir in planned:
		reach = maxf(reach, _reach_against(base, p_a, dir, planned_dir, planned_half))
	return reach


# @AI:FN <=_arm_reach ; curb apex projection of one arm pair, 0 when the pair is parallel
func _reach_against(base: Vector3, p_a: Vector3, dir: Vector3, other_dir: Vector3, other_half: float) -> float:
	if other_dir.length() < RoadGeometry.EPS or other_half <= 0.0:
		return 0.0
	var p_b := base - RoadGeometry.lateral(other_dir) * other_half
	var hit := RoadGeometry.line_intersection(p_a, dir, p_b, other_dir)
	if not hit.is_hit():
		return 0.0
	return (hit.point - base).dot(dir) + JUNCTION_ARM_PAD


# @AI:FN <=_arm_reach ; outward face dir of one arm at the node, same source as the mesh sweep
func _arm_outward(node_id: int, edge_id: int) -> Vector3:
	var curve: CurveSample = _curve_source.call(edge_id)
	if curve == null:
		return Vector3.ZERO
	if curve.a == node_id:
		return curve.start_dir
	return -curve.end_dir


# @AI:BLOCK tags=junction.capture,group.reach,leg.attach,seam.pair,member.guard
# @AI:FN <=main_input.gd:_build_target, main_input.gd:_attach_fresh_node, chain_builder.gd:create_chain ; nearest group body holding the point
# @AI:INVARIANT reach counts the widest arm half width: capture_margin is the tolerance ring around it
# @AI:WHY O(G) is fine: a click runs the capture once, not per frame
func junction_at_point(point: Vector3) -> int:
	var best := -1
	var best_d := INF
	for jid in graph.junctions:
		var group: JunctionGroup = graph.junction_group(int(jid))
		if group == null:
			continue
		var reach := _group_arm_half(int(jid)) + JunctionConfig.capture_margin
		var distance := RoadGeometry.flat_distance(point, group.center)
		if distance <= reach and distance < best_d:
			best_d = distance
			best = int(jid)
	return best


# @AI:FN <=junction_add_leg_node, junction_add_leg_pair, main_input.gd:_build_target ; capture verdict of one new arm
# @AI:SCHEMA capture: ok:bool ; point:Vector3 ; node:int (rep on success, -1 on refusal) ; reason:String
# @AI:INVARIANT a refused capture leaves the graph untouched
func junction_try_capture(point: Vector3, jid: int, dir: Vector3, half_width: float) -> Dictionary:
	return _capture(point, jid, dir, half_width, false)


# @AI:FN <=main_input.gd:_build_target, main_input.gd:_attach_fresh_node ; new member node as the leg end, -1 on refusal
# @AI:INVARIANT a refused capture creates no node: the existing group keeps every member where it was
func junction_add_leg_node(point: Vector3, jid: int, dir: Vector3, half_width: float) -> int:
	var capture := _capture(point, jid, dir, half_width, false)
	if not bool(capture["ok"]):
		return -1
	var group := graph.junction_group(jid)
	if group == null:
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
	graph.remove_node(seam_node)
	for fresh in result:
		if not graph.add_junction_member(jid, fresh):
			return PackedInt32Array()
	if JunctionConfig.debug_on():
		Log.info("group=%d rep=%d members=%d arm=edge:-1 angle=0.0 gap=0.00 reason=seam_pair=%d,%d" % [jid, group.rep, group.member_count(), result[0], result[1]], "junction", "junction_pair_from_seam")
	return result


# @AI:FN <=junction_try_capture, junction_add_leg_node, junction_add_leg_pair ; the shared capture rule
# @AI:VAR allow_stub: the pair path has road on both sides, so only the endpoint leg is stub checked
# @AI:INVARIANT the four rules run in a fixed order: reach, angle, gap, stub
# @AI:WHY acute angle: two arms are lines, so the sign of the caller direction must not decide the verdict
func _capture(point: Vector3, jid: int, dir: Vector3, half_width: float, allow_stub: bool) -> Dictionary:
	var group := graph.junction_group(jid)
	if group == null:
		return _capture_miss(point, "group", group, -1, 0.0, 0.0)
	var centre := group.center
	var max_half := _group_arm_half(jid)
	var outward := _capture_outward(point, centre, dir)
	var distance := RoadGeometry.flat_distance(point, centre)
	if distance > max_half + JunctionConfig.capture_margin:
		return _capture_miss(point, "reach", group, -1, 0.0, distance)
	# @AI:WHY snap to the hull face: a leg starting inside the body has no visible asphalt of its own
	var seam := point
	if distance < max_half and outward.length() > RoadGeometry.EPS:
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
		return _capture_miss(point, "angle", group, arm_edge, angle, gap)
	if gap < (half_width + max_half) * 0.5 + JunctionConfig.min_arm_gap:
		return _capture_miss(point, "gap", group, arm_edge, angle, gap)
	# @AI:WHY stub rule: a snap that barely moves the point leaves no leg past the group body
	if not allow_stub and RoadGeometry.flat_distance(point, seam) < JunctionConfig.short_stub_length:
		return _capture_miss(point, "stub", group, arm_edge, angle, gap)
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
func _capture_miss(point: Vector3, reason: String, group: JunctionGroup, arm: int, angle: float, gap: float) -> Dictionary:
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


# @AI:FN <=body_reach, junction_at_point, _capture ; widest arm half width of one group, 0 when empty
# @AI:WHY the widest arm: the hull must hold the widest road the group carries
func _group_arm_half(jid: int) -> float:
	var group := graph.junction_group(jid)
	if group == null:
		return 0.0
	var half := 0.0
	for member in group.members:
		for eid in graph.incident_edges(member):
			if not graph.edges.has(eid):
				continue
			var edge: RoadEdge = graph.edges[eid]
			half = maxf(half, edge.width * 0.5)
	return half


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


# @AI:BLOCK tags=split.params,bezier.split,tangent
# @AI:FN <=split_edge ; clone paint config + keep only the preserved end face
# @AI:VAR keep_original_a: lower half keeps the source a face, upper half keeps the source b face
# @AI:WHY lane group is already deep-copied by add_edge: only surface params are inherited here
func _inherit(source: RoadEdge, target: RoadEdge, keep_original_a: bool) -> void:
	target.width = source.width
	target.sidewalk_left = source.sidewalk_left
	target.sidewalk_right = source.sidewalk_right
	target.stop_solid = source.stop_solid
	target.marking_forms = source.marking_forms.duplicate()
	target.crosswalk_length_a = source.crosswalk_length_a
	target.crosswalk_length_b = source.crosswalk_length_b
	# @AI:WHY end-local: each half keeps only the transition of the end it still owns
	target.vertical_curve_a = source.vertical_curve_a if keep_original_a else 0.0
	target.vertical_curve_b = 0.0 if keep_original_a else source.vertical_curve_b
	if keep_original_a:
		target.set_end_offset(false, source.get_offset(false), source.get_slide(false))
	else:
		target.set_end_offset(true, source.get_offset(true), source.get_slide(true))


# @AI:FN <=split_edge, join_edges ; validate and resolve split parameter, {} when illegal
# @AI:SCHEMA split_params: curve:CurveSample ; t:float ; point:Vector3
func _split_params(edge_id: int, point: Vector3, reuse_node: int, guard: float = MIN_SPLIT_OFFSET) -> Dictionary:
	if not graph.edges.has(edge_id):
		return {}
	var edge: RoadEdge = graph.edges[edge_id]
	var curve: CurveSample = _curve_source.call(edge_id)
	if curve == null or curve.points.size() < 2:
		return {}
	if reuse_node != -1:
		if not graph.nodes.has(reuse_node) or edge.has_node(reuse_node):
			return {}
		point = graph.nodes[reuse_node]
	# @AI:WHY the reach shrinks with the drawn band: trim-heavy junctions leave a narrow strip, and a
	# @AI:WHY total-based reach pushed every crossing into the trim, so wide roads got no auto junction
	var drawn := maxf(curve.total - curve.trim_a - curve.trim_b, 0.0)
	if drawn <= MIN_SEGMENT_LENGTH:
		return {}
	var t := _curve_param(curve, point)
	var split_point := RoadGeometry.bezier_point(curve.p0, curve.ctrl_a, curve.ctrl_b, curve.p3, t)
	var reach := minf(guard, drawn * 0.25)
	var s := _arc_at_param(curve, t)
	if s < curve.trim_a + reach or s > curve.total - curve.trim_b - reach:
		return {}
	return {"curve": curve, "t": t, "point": split_point}


# @AI:FN <=main.gd build path, apply_crossings ; split that may land right next to a face
# @AI:WHY the resulting sliver is pruned at once: only degenerate halves must be refused
func split_for_junction(edge_id: int, point: Vector3, reuse_node: int = -1) -> Dictionary:
	return split_edge(edge_id, point, reuse_node, true, MIN_STUB_SPLIT_OFFSET)


# @AI:FN <=_split_params ; Bezier t of the nearest point on the sampled polyline
# @AI:WHY samples are uniform in t: the index fraction IS the Bezier parameter, no arclength guess
func _curve_param(curve: CurveSample, point: Vector3) -> float:
	var count := curve.points.size()
	var best_t := 0.0
	var best_d := INF
	for i in range(count - 1):
		var a := curve.points[i]
		var b := curve.points[i + 1]
		var ab := b - a
		var length_squared := maxf(ab.length_squared(), MIN_SEGMENT_LENGTH)
		var frac := clampf((point - a).dot(ab) / length_squared, 0.0, 1.0)
		var distance := point.distance_to(a + ab * frac)
		if distance < best_d:
			best_d = distance
			best_t = (i + frac) / float(count - 1)
	return best_t


# @AI:FN <=_split_params ; arc length at Bezier t, trims and guards are metres
func _arc_at_param(curve: CurveSample, t: float) -> float:
	var count := curve.points.size() - 1
	var scaled := clampf(t, 0.0, 1.0) * count
	var index := mini(int(scaled), count - 1)
	var s := 0.0
	for i in index:
		s += curve.points[i].distance_to(curve.points[i + 1])
	return s + curve.points[index].distance_to(curve.points[index + 1]) * (scaled - index)


# @AI:FN <=split_edge manual path ; de Casteljau control points, endpoint-relative
# @AI:SCHEMA bezier_halves: left_out:Vector3 ; left_in:Vector3 ; right_out:Vector3 ; right_in:Vector3
func _bezier_split(curve: CurveSample, t: float) -> Dictionary:
	var p0 := curve.p0
	var p1 := curve.ctrl_a
	var p2 := curve.ctrl_b
	var p3 := curve.p3
	var q0 := p0.lerp(p1, t)
	var q1 := p1.lerp(p2, t)
	var q2 := p2.lerp(p3, t)
	var r0 := q0.lerp(q1, t)
	var r1 := q1.lerp(q2, t)
	var s := r0.lerp(r1, t)
	return {
		"left_out": q0 - p0,
		"left_in": r0 - s,
		"right_out": r1 - s,
		"right_in": q2 - p3,
	}


# @AI:FN <=split_edge ; clamped cubic derivative, flat unit vector
func _bezier_tangent(curve: CurveSample, t: float) -> Vector3:
	var u := 1.0 - t
	var tangent := (curve.ctrl_a - curve.p0) * (3.0 * u * u)
	tangent += (curve.ctrl_b - curve.ctrl_a) * (6.0 * u * t)
	tangent += (curve.p3 - curve.ctrl_b) * (3.0 * t * t)
	return RoadGeometry.flat_normalized(tangent)


# @AI:BLOCK tags=crossing.collect,segment.hit,curve.cross,sort
# @AI:FN <=segment_crossings ; exact polyline test against one candidate edge
# @AI:WHY the point is the Bezier sample: the new node must sit on the drawn centreline
func _collect_crossings(eid: int, a: Vector3, b: Vector3, skip_nodes: PackedInt32Array, records: Array[Dictionary], height_a := 0.0, height_b := 0.0) -> void:
	if not graph.edges.has(eid):
		return
	var edge: RoadEdge = graph.edges[eid]
	for nid in skip_nodes:
		if edge.has_node(nid):
			return
	var curve: CurveSample = _curve_source.call(eid)
	if curve == null or curve.points.size() < 2:
		return
	var guard := minf(MIN_SPLIT_OFFSET, curve.total * 0.25)
	var leg_length := a.distance_to(b)
	if leg_length < guard * 2.0:
		return
	var point_count := curve.points.size()
	var s := 0.0
	for i in range(point_count - 1):
		var p0 := curve.points[i]
		var p1 := curve.points[i + 1]
		var seg_len := p0.distance_to(p1)
		var hit := _segment_hit(a, b, p0, p1)
		if not hit.is_empty():
			var ta := float(hit["t"])
			var s_hit := s + seg_len * float(hit["u"])
			if s_hit >= guard and s_hit <= curve.total - guard:
				if ta * leg_length >= guard and (1.0 - ta) * leg_length >= guard:
					var hit_point := p0.lerp(p1, float(hit["u"]))
					# @AI:WHY a hit inside a junction body is no split: node_hits_on_leg reuses that node
					if _inside_body(hit_point):
						continue
					# @AI:WHY height gate: a deck far from this leg must not generate a junction
					if absf(hit_point.y - lerpf(height_a, height_b, ta)) <= RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
						var te := (i + float(hit["u"])) / float(point_count - 1)
						records.append({
							"edge": eid,
							"ta": ta,
							"te": te,
							"point": RoadGeometry.bezier_point(curve.p0, curve.ctrl_a, curve.ctrl_b, curve.p3, te),
						})
		s += seg_len


# @AI:FN <=curve_crossings ; crossings of one new curve segment against one candidate edge
# @AI:VAR ahead: arc length of the new curve before a ; guard: minimum distance to both new curve ends
# @AI:WHY te/ta both count whole polylines: apply_crossings splits per edge and orders per new curve
func _collect_curve_crossings(eid: int, a: Vector3, b: Vector3, ahead: float, leg_total: float, guard: float, skip_nodes: PackedInt32Array, records: Array[Dictionary], height_a := 0.0, height_b := 0.0) -> void:
	if not graph.edges.has(eid):
		return
	var edge: RoadEdge = graph.edges[eid]
	for nid in skip_nodes:
		if edge.has_node(nid):
			return
	var curve: CurveSample = _curve_source.call(eid)
	if curve == null or curve.points.size() < 2:
		return
	var leg_length := a.distance_to(b)
	if leg_length <= MIN_SEGMENT_LENGTH:
		return
	var edge_guard := minf(MIN_SPLIT_OFFSET, curve.total * 0.25)
	var point_count := curve.points.size()
	var s := 0.0
	for i in range(point_count - 1):
		var p0 := curve.points[i]
		var p1 := curve.points[i + 1]
		var seg_len := p0.distance_to(p1)
		var hit := _segment_hit(a, b, p0, p1)
		if not hit.is_empty():
			var u := float(hit["u"])
			var s_hit := s + seg_len * u
			var along := ahead + leg_length * float(hit["t"])
			if s_hit >= edge_guard and s_hit <= curve.total - edge_guard:
				if along >= guard and leg_total - along >= guard:
					var hit_point := p0.lerp(p1, u)
					# @AI:WHY a hit inside a junction body is no split: node reuse connects it instead
					# @AI:WHY height gate: a deck far from this curve must not generate a junction
					if not _inside_body(hit_point) and absf(hit_point.y - lerpf(height_a, height_b, along / leg_total)) <= RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
						var te := (i + u) / float(point_count - 1)
						records.append({
							"edge": eid,
							"ta": along / leg_total,
							"te": te,
							"point": RoadGeometry.bezier_point(curve.p0, curve.ctrl_a, curve.ctrl_b, curve.p3, te),
						})
		s += seg_len


# @AI:FN <=_collect_crossings ; true when any graph node lies within radius of the point
func _node_near(point: Vector3, radius: float) -> bool:
	for nid in graph.nodes:
		if graph.nodes[nid].distance_to(point) <= radius:
			return true
	return false


# @AI:FN <=_inside_body, node_hits_on_leg, node_hits_on_curve ; radius of the junction body centred on a node
# @AI:WHY 捕获半径只认沥青半宽: trim and arm reach made a new road grazing the junction get sucked in
# @AI:INVARIANT the capture radius only counts from degree 3: a seam hides no junction
# @AI:INVARIANT a member reports its group hull: its own physical degree is 1, the body belongs to the group
func body_reach(node_id: int) -> float:
	if not graph.nodes.has(node_id):
		return AUTO_WELD_RADIUS
	var jid := graph.junction_of(node_id)
	if jid >= 0:
		return maxf(AUTO_WELD_RADIUS, _group_arm_half(jid))
	var reach := AUTO_WELD_RADIUS
	# @AI:WHY only degree 3+ owns a junction body: a seam or a dead end must keep the plain weld radius,
	# @AI:WHY otherwise a crossing beside a mid-road node would vanish without any node to reuse
	if graph.degree(node_id) < 3:
		return reach
	for eid in graph.incident_edges(node_id):
		if not graph.edges.has(eid):
			continue
		var edge: RoadEdge = graph.edges[eid]
		reach = maxf(reach, edge.width * 0.5)
	return reach


# @AI:FN <=_collect_crossings, _collect_curve_crossings ; true when the point sits under a junction body
# @AI:WHY O(N) is fine: crossings run per click, not per frame
# @AI:WHY group check first: members are degree 1, so the per node loop alone would miss a whole junction
func _inside_body(point: Vector3) -> bool:
	if junction_at_point(point) >= 0:
		return true
	for nid in graph.nodes:
		if graph.is_junction_member(int(nid)):
			continue
		if graph.nodes[nid].distance_to(point) <= body_reach(int(nid)):
			return true
	return false


# @AI:FN <=_collect_crossings, edge_crossing ; XZ segment intersection, {} when none
# @AI:SCHEMA seg_hit: t:float (0..1 along a->b) ; u:float (0..1 along c->d)
func _segment_hit(a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> Dictionary:
	var params := CurveUtil.segment_params_2d(
		PointUtil.point_to_xz(a), PointUtil.point_to_xz(b),
		PointUtil.point_to_xz(c), PointUtil.point_to_xz(d),
		PARALLEL_EPS
	)
	if not params.is_finite():
		return {}
	if params.x <= 0.0 or params.x >= 1.0:
		return {}
	if params.y <= 0.0 or params.y >= 1.0:
		return {}
	return {"t": params.x, "u": params.y}


# @AI:FN <=segment_crossings, apply_crossings ; nearest to the leg start first
func _crossing_along_leg_less(x: Dictionary, y: Dictionary) -> bool:
	return float(x["ta"]) < float(y["ta"])


# @AI:FN <=apply_crossings ; ascending position along the crossed edge
func _crossing_along_edge_less(x: Dictionary, y: Dictionary) -> bool:
	return float(x["te"]) < float(y["te"])
