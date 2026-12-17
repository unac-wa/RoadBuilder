class_name RoadTopologyCleanup
extends RoadTopologySplit

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_topology_cleanup|extends=road_topology_split.gd|deps=road_topology_split.gd,road_graph.gd,road_edge.gd,curve_sample.gd,road_geometry.gd,junction_config.gd|next=road_topology_crossings.gd|risk=5
#@ai:tags=stub.prune,absorb,weld,junction.near.cleanup,node.prune,seam.dissolve,arm.reach,trim.reach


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
		# @AI:WHY ramp member end: pruning its arm would orphan an unwelded member
		if graph.is_junction_member(far):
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
	if graph.is_junction_member(far):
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
	var ids := graph.spatial_nodes(centre, centre, radius)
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
