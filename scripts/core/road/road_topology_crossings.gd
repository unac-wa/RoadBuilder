class_name RoadTopologyCrossings
extends RoadTopologyCleanup

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=road_topology_crossings|extends=road_topology_cleanup.gd|deps=road_topology_cleanup.gd,road_topology_split.gd,road_graph.gd,road_edge.gd,curve_sample.gd,road_geometry.gd,junction_config.gd|next=junction_capture.gd|risk=5
#@ai:tags=crossing.scan,curve.cross,node.hit,apply,crossing.collect,segment.hit,leg.hit,sort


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
		for nid in graph.spatial_nodes(a, b, AUTO_WELD_RADIUS):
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
	for jid in graph.spatial_groups(a, a + ab, AUTO_WELD_RADIUS):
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
	for nid in graph.spatial_nodes(a, b, AUTO_WELD_RADIUS):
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
	for jid in graph.spatial_groups(a, b, AUTO_WELD_RADIUS):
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
						var te := RoadGeometry.param_between(curve, i, float(hit["u"]))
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
						var te := RoadGeometry.param_between(curve, i, u)
						records.append({
							"edge": eid,
							"ta": along / leg_total,
							"te": te,
							"point": RoadGeometry.bezier_point(curve.p0, curve.ctrl_a, curve.ctrl_b, curve.p3, te),
						})
		s += seg_len
