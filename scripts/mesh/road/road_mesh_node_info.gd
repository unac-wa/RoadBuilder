class_name RoadMeshNodeInfo
extends RoadMeshState

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_node_info|extends=road_mesh_state.gd|deps=road_mesh_state.gd,node_info.gd,arm_info.gd,curve_sample.gd,road_edge.gd,road_geometry.gd,road_sampler.gd|next=road_mesh_sector_upload.gd|risk=5
#@ai:tags=node.info,tangent,arm,arm.face,trim,grade,curve.cache,sample,anchor.ring
# @AI:INVARIANT node info is the only producer of tangents, trims and face frames for the mesh
# @AI:FN <=_add_face_node, _trim_owner, _info_rebuild_arms ; the info entry that renders this node end
# @AI:WHY hull-less merge: its members keep their own face entry, the group only shares junction data
func _render_owner(nid: int) -> int:
	if not _renders_panel(nid):
		return nid
	return graph.junction_rep(nid)


# @AI:FN <=_render_owner ; true when this member feeds the synthetic hull
func _renders_panel(nid: int) -> bool:
	if not graph.is_junction_member(nid):
		return false
	var group := graph.junction_group(graph.junction_of(nid))
	return group != null and group.panel_members.has(nid)


# @AI:BLOCK tags=tangent,node
# @AI:FN <=_collect_node_info first ; only fully-auto matching degree-2 nodes share one travel tangent
# @AI:WHY a shared tangent dragged the neighbour out of shape: manual and banded ends keep their own dir
# @AI:INVARIANT manual and banded seams are stitched by _build_transition instead of forced parallel
func _resolve_node_tangents() -> void:
	_node_tangent_override.clear()
	_seam_band_nodes.clear()
	for nid in graph.nodes:
		if graph.degree(nid) != DEGREE_PASS_THROUGH:
			continue
		var inc := graph.incident_edges(nid)
		var e1 := inc[0]
		var e2 := inc[1]
		if graph.edges[e1].manual_curve or graph.edges[e2].manual_curve:
			continue
		# @AI:WHY a band already bridges width, lane and form deltas: sharing the tangent only bent the far end
		if _seam_band_expected(nid, e1, e2):
			_seam_band_nodes[nid] = true
			continue
		var travel := _shared_travel(nid, e1, e2)
		if travel.length() < RoadGeometry.EPS:
			continue
		var dirs: Dictionary[int, Vector3] = {}
		dirs[e1] = -travel
		dirs[e2] = travel
		_node_tangent_override[nid] = dirs


# @AI:FN <=_resolve_node_tangents ; mirrors _arm_attributes_match from raw edge data only
# @AI:INVARIANT curve-free: runs before any ArmInfo or CurveSample exists
# @AI:WHY slides and face offsets also push the two faces apart, so they earn a band too
func _seam_band_expected(nid: int, e1: int, e2: int) -> bool:
	if not _arm_attributes_match(_raw_arm(nid, e1), _raw_arm(nid, e2)):
		return true
	var edge1 := _snap_edge(e1)
	var edge2 := _snap_edge(e2)
	if edge1 == null or edge2 == null:
		return true
	var at_b1 := edge1.b == nid
	var at_b2 := edge2.b == nid
	if absf(edge1.get_slide(at_b1) - edge2.get_slide(at_b2)) > TRANSITION_EPS:
		return true
	return absf(edge1.get_offset(at_b1) - edge2.get_offset(at_b2)) > TRANSITION_EPS


# @AI:FN <=_seam_band_expected ; minimal arm: own-chord dir plus the face parameters only
func _raw_arm(nid: int, eid: int) -> ArmInfo:
	var edge := _snap_edge(eid)
	var arm := ArmInfo.new(eid, _raw_outward(nid, eid))
	arm.at_a = edge.a == nid
	arm.half_width = edge.width * 0.5
	# @AI:WHY mirrored at the b end: arm-left width acts on edge sidewalk_right
	if arm.at_a:
		arm.sidewalk_left = edge.sidewalk_left
		arm.sidewalk_right = edge.sidewalk_right
	else:
		arm.sidewalk_left = edge.sidewalk_right
		arm.sidewalk_right = edge.sidewalk_left
	return arm


# @AI:FN <=_resolve_node_tangents ; explicit edge tangent > chord through both neighbours
# @AI:INVARIANT manual edges never reach here: they keep their own endpoint dirs
func _shared_travel(nid: int, e1: int, e2: int) -> Vector3:
	var ov1 := _edge_override(nid, e1)
	if ov1 != Vector3.ZERO:
		return (-ov1).normalized()
	var ov2 := _edge_override(nid, e2)
	if ov2 != Vector3.ZERO:
		return ov2.normalized()
	# @AI:WHY both auto: chord through both neighbour nodes keeps the seam straight
	var other1 := _snap_other(e1, nid)
	var other2 := _snap_other(e2, nid)
	var chord := RoadGeometry.arm_outward_chord(_snap_node(other2), _snap_node(other1))
	if chord == Vector3.ZERO:
		return (-_raw_outward(nid, e1)).normalized()
	return chord


# @AI:FN <=_collect_node_info, _sample_edge ; single source of endpoint tangents
# @AI:SYNC road_graph.gd:set_edge_tangents
# @AI:WHY hull/trim and sweep must share one resolved dir, else ends rotate apart
# @AI:WHY no chord fallback: banded and manual ends keep their own dir instead of the shared one
func _outward(nid: int, eid: int) -> Vector3:
	if _node_tangent_override.has(nid):
		var table := _node_tangent_override[nid]
		if table.has(eid):
			return table[eid]
	return _raw_outward(nid, eid)


# @AI:FN <=_raw_outward, _sample_edge ; explicit edge-level reload only
func _edge_override(nid: int, eid: int) -> Vector3:
	var edge := _snap_edge(eid)
	if edge == null:
		return Vector3.ZERO
	var ov := edge.get_tangent(nid)
	if ov.length() < RoadGeometry.EPS:
		return Vector3.ZERO
	return ov.normalized()


# @AI:FN <=_outward, _resolve_node_tangents ; edge override > manual ctrl > baseline
func _raw_outward(nid: int, eid: int) -> Vector3:
	var ov := _edge_override(nid, eid)
	if ov != Vector3.ZERO:
		return ov
	var edge := _snap_edge(eid)
	if edge == null:
		return Vector3.FORWARD
	if edge.manual_curve:
		var offset := edge.ctrl_a if nid == edge.a else edge.ctrl_b
		if offset.length() > RoadGeometry.EPS:
			return offset.normalized()
	var other := _snap_other(eid, nid)
	var chord := RoadGeometry.arm_outward_chord(_snap_node(other), _snap_node(nid))
	if chord == Vector3.ZERO:
		return Vector3.FORWARD
	return chord


# @AI:FN <=_sample_edge auto-curve lengths ; degree-2 scaled by neighbour span, clamped
func _handle_length(nid: int, eid: int, chord_len: float) -> float:
	# @AI:WHY banded and endpoint nodes size the handle locally: a neighbour move must not reshape this curve
	if _snap_degree(nid) != DEGREE_PASS_THROUGH or _seam_band_nodes.has(nid):
		return chord_len / HANDLE_LENGTH_DIVISOR
	var other_edge := -1
	for inc in _snap_incident(nid):
		if inc != eid:
			other_edge = inc
			break
	if other_edge == -1:
		return chord_len / HANDLE_LENGTH_DIVISOR
	var current_other := _snap_other(eid, nid)
	var previous := _snap_other(other_edge, nid)
	var span := _snap_node(current_other).distance_to(_snap_node(previous)) / HANDLE_CHORD_DIVISOR
	return clampf(span, chord_len * HANDLE_MIN_RATIO, chord_len * HANDLE_MAX_RATIO)



# @AI:BLOCK tags=sample,curve,control.point,curve.cache
# @AI:FN <=rebuild, get_edge_control_points, get_arm_face
# @AI:INVARIANT manual handles are endpoint-relative offsets
# @AI:WHY trim/insets copied from node info: arc hidden under junction asphalt
# @AI:WHY cache: a drag resamples only the edges it moved, the rest reuse polyline and arclength
# @AI:HAZARD use_cache = false on worker threads: _edge_geo is a main-thread table
func _sample_edge(eid: int, info: Dictionary[int, NodeInfo], use_cache := true) -> CurveSample:
	var edge := _snap_edge(eid)
	if edge == null:
		return null
	var a_id := edge.a
	var b_id := edge.b
	var a_pos := _snap_node(a_id)
	var b_pos := _snap_node(b_id)
	var chord := b_pos - a_pos
	var length := chord.length()
	if length < MIN_EDGE_LENGTH:
		return null
	var c1: Vector3
	var c2: Vector3
	# @AI:WHY resolved once per end: controls and end dirs read the same outward
	var start_out := _outward(a_id, eid)
	var end_out := _outward(b_id, eid)
	if edge.manual_curve:
		c1 = a_pos + edge.ctrl_a
		c2 = b_pos + edge.ctrl_b
	else:
		c1 = a_pos + start_out * _handle_length(a_id, eid, length)
		c2 = b_pos + end_out * _handle_length(b_id, eid, length)
	# @AI:WHY end_dir = b - c2 (incoming direction): sweep needs the travel-side lateral
	# @AI:WHY resolved via _outward: node reload must steer manual curves too
	var start_dir := start_out
	var end_dir := -end_out
	if start_dir.length() < RoadGeometry.EPS:
		start_dir = chord.normalized()
	else:
		start_dir = start_dir.normalized()
	if end_dir.length() < RoadGeometry.EPS:
		end_dir = chord.normalized()
	else:
		end_dir = end_dir.normalized()
	# @AI:WHY cache hit: the cubic inputs are identical, so the polyline cannot differ
	var geo: CurveGeo = null
	if use_cache:
		geo = _edge_geo.get(eid)
	if geo == null or not geo.matches_planar(a_pos, c1, c2, b_pos):
		# @AI:WHY sagitta driven: a 1m connector no longer pays 8 steps, a long bend keeps its arc
		# @AI:WHY endpoint band comes from sample_cubic: junction trim walks samples from the face
		var sampled := RoadSampler.sample_cubic(a_pos, c1, c2, b_pos, CURVE_SAGITTA)
		var samples := sampled.points
		geo = CurveGeo.new()
		geo.p0 = a_pos
		geo.ctrl_a = c1
		geo.ctrl_b = c2
		geo.p3 = b_pos
		geo.planar = samples
		# @AI:WHY cached with the polyline: both derive from the same planar cubic
		geo.params = sampled.params
		# @AI:WHY fused arclength: cum feeds clip_curve binary search, no second polyline pass
		geo.cum.resize(samples.size())
		geo.cum[0] = 0.0
		var acc := 0.0
		for i in range(1, samples.size()):
			acc += samples[i - 1].distance_to(samples[i])
			geo.cum[i] = acc
		geo.total = acc
		if use_cache:
			_edge_geo[eid] = geo
	# @AI:WHY separate elevation signature: a ramp edit rewrites y only, the planar polyline stays valid
	var span := maxf(geo.total, RoadGeometry.MIN_LENGTH)
	var h_a := _snap_height(a_id)
	var h_b := _snap_height(b_id)
	var m_a := _limit_tangent(_end_grade(eid, edge, a_id, false, span) * span, h_a, h_b)
	var m_b := _limit_tangent(_end_grade(eid, edge, b_id, true, span) * span, h_a, h_b)
	if geo.points.is_empty() or geo.h_a != h_a or geo.h_b != h_b or geo.m_a != m_a or geo.m_b != m_b:
		geo.points = _apply_elevation(geo.planar, geo.cum, span, h_a, h_b, m_a, m_b)
		geo.h_a = h_a
		geo.h_b = h_b
		geo.m_a = m_a
		geo.m_b = m_b
	var curve := CurveSample.new()
	curve.a = a_id
	curve.b = b_id
	curve.p0 = a_pos
	curve.p3 = b_pos
	curve.ctrl_a = c1
	curve.ctrl_b = c2
	curve.start_dir = start_dir
	curve.end_dir = end_dir
	curve.manual = edge.manual_curve
	curve.half_width = edge.width * 0.5
	curve.points = geo.points
	curve.cum = geo.cum
	curve.params = geo.params
	curve.total = geo.total
	# @AI:VAR corner insets keep arm sidewalk ribbons out of the junction pocket square
	var node_a: NodeInfo = info[a_id]
	var node_b: NodeInfo = info[b_id]
	curve.trim_a = node_a.get_trim(eid)
	curve.trim_b = node_b.get_trim(eid)
	curve.inset_left_a = node_a.get_inset_left(eid)
	curve.inset_right_a = node_a.get_inset_right(eid)
	curve.inset_left_b = node_b.get_inset_left(eid)
	curve.inset_right_b = node_b.get_inset_right(eid)
	curve.offset_a = edge.offset_a
	curve.offset_b = edge.offset_b
	return curve


# @AI:FN <=_sample_edge ; copy with y written on every sample so at_height lifts inherit the grade
# @AI:INVARIANT cum keeps the planar arc length: trims, clips and markings never shift
# @AI:WHY cubic Hermite: a ramp eases out of the node instead of kinking at the seam
# @AI:WHY returns a copy: the planar polyline stays cached and unmodified
func _apply_elevation(planar: PackedVector3Array, cum: PackedFloat32Array, span: float, h_a: float, h_b: float, m_a: float, m_b: float) -> PackedVector3Array:
	var points := planar
	for i in points.size():
		var t := clampf(cum[i] / span, 0.0, 1.0)
		var point := points[i]
		point.y = MeshChunkMath.hermite_scalar(h_a, h_b, m_a, m_b, t)
		points[i] = point
	return points


# @AI:FN <=_apply_elevation ; monotone limit: a tangent may not overshoot the end heights
# @AI:WHY without it a level edge next to a ramp inherits the through grade and dives below ground
func _limit_tangent(m: float, h_a: float, h_b: float) -> float:
	var delta := h_b - h_a
	if is_zero_approx(delta):
		return 0.0
	if delta > 0.0:
		return clampf(m, 0.0, 3.0 * delta)
	return clampf(m, 3.0 * delta, 0.0)


# @AI:FN <=_apply_elevation ; outward slope at one end, blended toward 0 by the ease length
# @AI:WHY deg-2 shares the through grade: both incident edges compute the same value, no kink
# @AI:INVARIANT vertical_curve / span = 1 makes the road leave the node perfectly level
func _end_grade(eid: int, edge: RoadEdge, nid: int, at_b: bool, span: float) -> float:
	var grade := 0.0
	if _snap_degree(nid) == DEGREE_PASS_THROUGH:
		var far := _snap_other(eid, nid)
		var neighbour := -1
		for inc in _snap_incident(nid):
			if inc != eid:
				neighbour = inc
				break
		var far_other := _snap_other(neighbour, nid) if neighbour != -1 else -1
		if far != -1 and far_other != -1:
			var reach := span + RoadGeometry.flat_distance(_snap_node(nid), _snap_node(far_other))
			if reach > RoadGeometry.MIN_LENGTH:
				grade = (_snap_height(far) - _snap_height(far_other)) / reach
	if at_b:
		grade = -grade
	var ease := clampf(edge.get_vertical_curve(at_b) / span, 0.0, 1.0)
	return lerpf(grade, 0.0, ease)


# @AI:FN <=main.gd curve markers, handle drag
# @AI:HAZARD recomputes node info: O(E) per call; click-rate usage only
func get_edge_control_points(eid: int) -> CurveSample:
	if graph == null or not graph.edges.has(eid):
		return null
	var info := _collect_node_info()
	return _sample_edge(eid, info)


# @AI:FN <=selection_presenter.gd:_build_junction_arms, _rebuild_arm_handles ; arm face frame for gizmos
# @AI:INVARIANT center == arm end node + outward*trim + left*lateral
# @AI:WHY group aware: a panel owns every member arm, a hull-less merge owns one arm per member info
# @AI:HAZARD recomputes node info: O(E) per call; selection/graph-change rate only
func get_arm_face(nid: int, eid: int) -> ArmFace:
	if graph == null or not graph.nodes.has(nid) or not graph.edges.has(eid):
		return null
	var info := _collect_node_info()
	var rep := graph.junction_rep(nid) if graph.is_junction_member(nid) else nid
	var node: NodeInfo = info.get(rep)
	var arm := _find_arm(node, eid)
	# @AI:WHY fallback: a hull-less merged group keeps every arm on its own member info
	if arm == null and graph.is_junction_member(nid):
		var memb_edge: RoadEdge = graph.edges[eid]
		for end_nid in PackedInt32Array([memb_edge.a, memb_edge.b]):
			if graph.junction_rep(end_nid) != rep:
				continue
			var end_node: NodeInfo = info.get(_render_owner(end_nid))
			var found := _find_arm(end_node, eid)
			if found == null:
				continue
			node = end_node
			arm = found
			break
	if node == null or arm == null:
		return null
	var curve := _sample_edge(eid, info)
	if curve == null:
		return null
	var at_a := arm.at_a
	# @AI:WHY the arm end, not the info key: a group face sits at its own member node
	var end := curve.a if at_a else curve.b
	if not graph.nodes.has(end):
		return null
	var edge := graph.edges[eid]
	var trim := node.get_trim(eid)
	var tangent := (curve.start_dir if at_a else curve.end_dir).normalized()
	var left := RoadGeometry.lateral(tangent)
	var outward := tangent if at_a else -tangent
	var lateral := curve.offset_a if at_a else curve.offset_b
	var face := ArmFace.new()
	face.center = graph.nodes[end] + outward * trim + left * lateral
	# @AI:WHY node elevation: the gizmo must grab the face where the ramp actually leaves it
	face.center.y = graph.get_node_height(end)
	face.outward = outward
	face.left = left
	face.half_width = edge.width * 0.5
	face.lateral = lateral
	face.slide = edge.get_slide(not at_a)
	return face


# @AI:FN <=get_arm_face ; first arm of this info entry that leaves through eid
func _find_arm(node: NodeInfo, eid: int) -> ArmInfo:
	if node == null:
		return null
	for candidate in node.arms:
		if candidate.edge_id == eid:
			return candidate
	return null


# @AI:FN <=selection_presenter.gd:_build_junction_markings ; seam pairs the transition node really paints
# @AI:WHY HUD must mirror _build_transition_markings: a row that paints nothing must not exist
# @AI:HAZARD recomputes node info: O(E) per call, selection/HUD refresh rate only
func get_transition_seams(nid: int) -> Array[Dictionary]:
	var seams: Array[Dictionary] = []
	if graph == null or not graph.nodes.has(nid):
		return seams
	var node: NodeInfo = _collect_node_info().get(nid)
	if node == null or node.arms.size() != DEGREE_PASS_THROUGH or node.transition_length <= 0.0:
		return seams
	var start_specs := _arm_marking_specs(node.arms[0], -1.0)
	var end_specs := _arm_marking_specs(node.arms[1], 1.0)
	if start_specs.is_empty() or end_specs.is_empty():
		return seams
	var seen: Dictionary[String, bool] = {}
	for pairing in _pair_specs(start_specs, end_specs):
		var from_spec: SeamSpec = pairing["from"]
		var to_spec: SeamSpec = pairing["to"]
		# @AI:WHY deleted seam: a NONE override paints nothing, so its HUD row must vanish
		if graph.get_transition_form(nid, from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot) == RoadEdge.MarkingForm.NONE:
			continue
		var id := "%d:%d|%d:%d" % [from_spec.edge, from_spec.slot, to_spec.edge, to_spec.slot]
		if seen.has(id):
			continue
		seen[id] = true
		seams.append({
			"edge_a": from_spec.edge,
			"slot_a": from_spec.slot,
			"edge_b": to_spec.edge,
			"slot_b": to_spec.slot,
		})
	return seams



# @AI:BLOCK tags=node.info,arm.face,node.info.scope
# @AI:FN <=rebuild, get_edge_control_points, get_arm_face ; derives arms, trim, loop and bands
# @AI:INVARIANT trim = max(own half width, every apex projection + CORNER_RADIUS), one pass
# @AI:WHY shared corners kill the road/junction seam: both meshes use identical points
# @AI:WHY three passes: the pair budget needs both raw trims before any face is placed
# @AI:INVARIANT a junction member owns no arms: its panel, bands and dead end belong to the group rep
# @AI:WHY incremental: only the panels of this job are derived, the rest keep hull and corner bands
func _collect_node_info() -> Dictionary[int, NodeInfo]:
	# @AI:WHY reuse the frozen info: recomputing would clear the tangent tables a worker is reading
	if snap != null:
		return snap.info
	if not _info_dirty:
		# @AI:WHY count guard: a node added after the last rebuild must not crash the trim lookup
		if _info_cache.size() == graph.nodes.size():
			return _info_cache
		_info_dirty = true
	_resolve_node_tangents()
	# @AI:VAR empty scope = full rebuild: first build, node add/remove, or a broken job view
	var scope := _info_scope_reps()
	if scope.is_empty():
		_info_cache.clear()
		scope = _info_all_reps()
	_info_rebuild_nodes(scope)
	var info := _info_cache
	_info_rebuild_arms(scope)
	# @AI:VAR one curve per rebuilt panel arm; an untouched edge keeps its cached sample
	var curves := _info_scope_curves(scope)
	# @AI:VAR pass 1: raw trims + hull corners; no face is placed yet
	var corners_by_node: Dictionary[int, PackedVector3Array] = {}
	var raw_trim: Dictionary[int, Vector2] = {}
	for nid in scope:
		var node: NodeInfo = info[nid]
		node.arms.sort_custom(_arm_angle_less)
		# @AI:VAR deg-2 mismatch splits the vertex: both faces + a transition band
		if node.arms.size() == DEGREE_PASS_THROUGH:
			node.transition_length = _transition_length(nid, node, curves)
		var corners: PackedVector3Array = []
		if node.is_junction():
			corners = _junction_corners(node)
			# @AI:WHY before the trim pass: a nose apex must not stretch the cut of its arms
			_drop_nose_corners(node, corners)
			corners_by_node[nid] = corners
		# @AI:VAR group cut budget: every apex reach plus half the widest arm, shared by all members
		# @AI:WHY d_clip = d_max + 0.5 * max_width: one ring cut keeps the group hull convex
		var clip := _group_clip(node, corners) if node.junction else INF
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			# @AI:VAR slide pulls the end face back; normalised to this arm end
			var slide := graph.edges[arm.edge_id].get_slide(not arm.at_a)
			var trim := 0.0
			if node.is_junction():
				# @AI:WHY own apexes: a group arm is cut to its two miters, not to the ring maximum
				var own := _own_corners(node, corners, arm) if node.junction else corners
				trim = minf(_junction_trim(node, own, arm, curve), clip)
			elif node.transition_length > 0.0:
				trim = node.transition_length * 0.5
			trim += slide
			var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
			if arm.at_a:
				pair.x = trim
			else:
				pair.y = trim
			raw_trim[arm.edge_id] = pair
	# @AI:VAR pass 1.5: too-short edge -> junction ends absorb, hull bridges the mouth
	# @AI:WHY clamping alone pulled the face inside the hull and notched every neighbor
	for nid in scope:
		var short_node: NodeInfo = info[nid]
		if not short_node.is_junction():
			continue
		for short_arm in short_node.arms:
			var short_curve: CurveSample = curves.get(short_arm.edge_id)
			if short_curve == null:
				continue
			var short_pair: Vector2 = raw_trim.get(short_arm.edge_id, Vector2.ZERO)
			if short_pair.x + short_pair.y > short_curve.total - MIN_MID_SEGMENT:
				short_arm.absorbed = true
	# @AI:VAR pass 2: drawable trims, clamped per end, then scaled to the pair budget
	for nid in scope:
		var node: NodeInfo = info[nid]
		# @AI:WHY junction ratio: a group face may reach further than a plain node end
		var ratio := JunctionConfig.max_trim_ratio if node.junction else TRIM_MAX_RATIO
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				node.trim[arm.edge_id] = 0.0
				continue
			var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
			var trim := pair.x if arm.at_a else pair.y
			node.trim[arm.edge_id] = minf(trim, curve.total * ratio)
	for eid in curves:
		var curve: CurveSample = curves[eid]
		if curve == null:
			continue
		var node_a := _trim_owner(info, curve.a)
		var node_b := _trim_owner(info, curve.b)
		if node_a == null or node_b == null:
			continue
		var sum := node_a.get_trim(eid) + node_b.get_trim(eid)
		var budget := maxf(curve.total - MIN_MID_SEGMENT, 0.0)
		if sum <= budget or sum <= 0.0:
			continue
		var scale := budget / sum
		node_a.trim[eid] = node_a.get_trim(eid) * scale
		node_b.trim[eid] = node_b.get_trim(eid) * scale
	# @AI:WHY mirror after the budget: _sample_edge reads the member entry, the panel reads the group
	for nid in scope:
		var group_node: NodeInfo = info[nid]
		if not group_node.junction:
			continue
		for arm in group_node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			var reach := group_node.get_trim(arm.edge_id)
			arm.face_reach = reach
			var member_node: NodeInfo = info.get(curve.a if arm.at_a else curve.b)
			if member_node != null and member_node != group_node:
				member_node.trim[arm.edge_id] = reach
	# @AI:VAR pass 3: end faces, ribbons and the junction loop from the final trims
	for nid in scope:
		var node: NodeInfo = info[nid]
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				arm.c_left = node.pos
				arm.c_right = node.pos
				continue
			# @AI:WHY the arm end, not the info key: a group face sits at its own member node
			var end_nid := curve.a if arm.at_a else curve.b
			var trim := node.get_trim(arm.edge_id)
			var end_corners := _end_corners(curve, end_nid, trim, arm.half_width)
			arm.c_left = end_corners[0]
			arm.c_right = end_corners[1]
			# @AI:VAR real face tangent drives the seam Hermite: linear arm.dir leaves gaps
			arm.tangent = _end_tangent(curve, end_nid, trim)
			if arm.tangent.length() < RoadGeometry.EPS:
				arm.tangent = arm.dir
		# @AI:WHY inset stays 0: corner bands begin exactly on the ribbon start faces
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			var end_nid := curve.a if arm.at_a else curve.b
			var trim := node.get_trim(arm.edge_id)
			var start_left := _sidewalk_start(curve, end_nid, trim, arm.half_width, arm.sidewalk_left, 0.0, 1.0)
			var start_right := _sidewalk_start(curve, end_nid, trim, arm.half_width, arm.sidewalk_right, 0.0, -1.0)
			if start_left.size() == 2:
				arm.set_start_left(start_left[0], start_left[1])
			if start_right.size() == 2:
				arm.set_start_right(start_right[0], start_right[1])
		# @AI:WHY degree<3 owns no loop: deg-2 mismatch is handled by _build_transition
		if not node.is_junction():
			continue
		node.hull = _build_junction_loop(node, corners_by_node.get(nid, PackedVector3Array()))
	_info_dirty = false
	return info


# @AI:FN <=_collect_node_info ; panels to rebuild this job, empty = full rebuild
# @AI:INVARIANT same scope as the mesh job: a panel whose part is not re-meshed keeps its old info
# @AI:WHY not global: one drag used to rebuild 64 panels and 36 junction hulls for 2..4 moved edges
func _info_scope_reps() -> PackedInt32Array:
	# @AI:WHY phase guard: a getter outside COLLECT holds the previous job scope, only a full pass is safe
	# @AI:WHY count guard: a node added or removed leaves a hole the patch cannot fill
	if _phase != RebuildPhase.COLLECT or _job_all or _info_cache.size() != graph.nodes.size():
		return PackedInt32Array()
	var seeds := PackedInt32Array()
	seeds.append_array(_job_nodes)
	seeds.append_array(_job_face_nodes)
	for eid in _job_edges:
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			return PackedInt32Array()
		seeds.append(edge.a)
		seeds.append(edge.b)
	if seeds.is_empty():
		return PackedInt32Array()
	var reps := PackedInt32Array()
	for nid in seeds:
		if not graph.nodes.has(nid):
			return PackedInt32Array()
		# @AI:WHY render owner: a hull-less member keeps its own entry, a panel member shares the rep
		var rep := _render_owner(nid)
		if reps.has(rep):
			continue
		# @AI:WHY miss: a panel without a cached entry cannot be patched, only rebuilt whole
		if not _info_cache.has(rep):
			return PackedInt32Array()
		reps.append(rep)
	return reps


# @AI:FN <=_collect_node_info full branch ; every node in one list
func _info_all_reps() -> PackedInt32Array:
	var scope := PackedInt32Array()
	for nid in graph.nodes:
		scope.append(nid)
	return scope


# @AI:FN <=_collect_node_info ; fresh entries for the scope, cached entries stay untouched
# @AI:WHY untouched entries carry hull, corner bands and face corners: rebuilding them is the cost
func _info_rebuild_nodes(scope: PackedInt32Array) -> void:
	for nid in scope:
		_info_cache[nid] = NodeInfo.new(graph.nodes[nid], graph.get_node_height(nid))
	for nid in scope:
		# @AI:WHY panel rep only: a hull-less group keeps every member entry as its own surface
		if graph.is_junction_member(nid) and graph.junction_rep(nid) == nid and _renders_panel(nid):
			_info_cache[nid] = _info_group_node(nid)


# @AI:FN <=_info_rebuild_nodes ; synthetic panel: one node per hull group, keyed by rep
# @AI:INVARIANT the panel replaces info[rep]: panel arms, hull and paint all read the group centre
# @AI:WHY has_panel gate: a merge-only group renders every member itself, the mesh must not change
func _info_group_node(rep: int) -> NodeInfo:
	var group: JunctionGroup = graph.junction_group(graph.junction_of(rep))
	if group == null or not group.has_panel() or not group.panel_members.has(rep):
		return _info_cache[rep]
	var total := 0.0
	var count := 0
	for member in group.panel_members:
		if not graph.nodes.has(member):
			continue
		total += graph.get_node_height(member)
		count += 1
	if count == 0:
		return _info_cache[rep]
	var node := NodeInfo.new(graph.junction_center(rep), total / float(count))
	node.group = rep
	node.junction = true
	return node


# @AI:FN <=_collect_node_info ; arms of every rebuilt hull panel and of every self rendering member
func _info_rebuild_arms(scope: PackedInt32Array) -> void:
	for nid in scope:
		# @AI:WHY panel members forward their arm to the rep, which is rebuilt in the same scope
		if _render_owner(nid) != nid:
			continue
		_info_append_arms(nid, _info_ring(nid))


# @AI:FN <=_info_rebuild_arms ; the members whose arms this info entry draws
func _info_ring(nid: int) -> PackedInt32Array:
	if graph.is_junction_member(nid) and graph.junction_rep(nid) == nid:
		var group := graph.junction_group(graph.junction_of(nid))
		if group != null and group.has_panel() and group.panel_members.has(nid):
			return group.panel_members
	return PackedInt32Array([nid])


# @AI:FN <=_info_rebuild_arms ; one arm per incident edge end owned by this ring
func _info_append_arms(key: int, ring: PackedInt32Array) -> void:
	var owner: NodeInfo = _info_cache[key]
	for eid in _ring_edges(ring):
		var edge: RoadEdge = graph.edges.get(eid)
		if edge == null:
			continue
		var a_id := edge.a
		var b_id := edge.b
		if graph.nodes[a_id].distance_to(graph.nodes[b_id]) < MIN_EDGE_LENGTH:
			continue
		# @AI:WHY group internal edge: the panel hull bridges it, a ribbon there would cut the junction
		if graph.junction_of(a_id) != -1 and graph.junction_of(a_id) == graph.junction_of(b_id):
			continue
		var half_width := edge.width * 0.5
		if ring.has(a_id):
			var arm_a := ArmInfo.new(eid, _outward(a_id, eid))
			arm_a.at_a = true
			arm_a.half_width = half_width
			arm_a.sidewalk_left = edge.sidewalk_left
			arm_a.sidewalk_right = edge.sidewalk_right
			arm_a.origin = graph.nodes[a_id]
			owner.arms.append(arm_a)
		# @AI:WHY mirrored at b: arm-left width acts on edge sidewalk_right
		if ring.has(b_id):
			var arm_b := ArmInfo.new(eid, _outward(b_id, eid))
			arm_b.at_a = false
			arm_b.half_width = half_width
			arm_b.sidewalk_left = edge.sidewalk_right
			arm_b.sidewalk_right = edge.sidewalk_left
			arm_b.origin = graph.nodes[b_id]
			owner.arms.append(arm_b)


# @AI:FN <=_info_append_arms ; every edge leaving one ring member, overlaps counted once
func _ring_edges(ring: PackedInt32Array) -> PackedInt32Array:
	if ring.size() == 1:
		return graph.incident_edges(ring[0])
	var result := PackedInt32Array()
	for member in ring:
		for eid in graph.incident_edges(member):
			if not result.has(eid):
				result.append(eid)
	result.sort()
	return result


# @AI:FN <=_collect_node_info ; one sample per rebuilt arm edge, shared by both of its ends
func _info_scope_curves(scope: PackedInt32Array) -> Dictionary[int, CurveSample]:
	var curves: Dictionary[int, CurveSample] = {}
	for nid in scope:
		for arm in _info_cache[nid].arms:
			if curves.has(arm.edge_id):
				continue
			curves[arm.edge_id] = _sample_edge(arm.edge_id, _info_cache)
	return curves


# @AI:FN <=_collect_node_info trim budget ; the info entry that carries this end's trim
func _trim_owner(info: Dictionary[int, NodeInfo], nid: int) -> NodeInfo:
	return info.get(_render_owner(nid))


# @AI:FN <=_group_clip ; the two apexes flanking one arm of a sorted group ring
# @AI:WHY a group cut is per arm: the ring maximum would skew the through road of a ramp
func _own_corners(node: NodeInfo, corners: PackedVector3Array, arm: ArmInfo) -> PackedVector3Array:
	var count := node.arms.size()
	var index := node.arms.find(arm)
	if index == -1 or corners.size() != count:
		return corners
	var result := PackedVector3Array()
	result.append(corners[(index + count - 1) % count])
	result.append(corners[index])
	return result


# @AI:FN <=_collect_node_info pass 1 ; one ring cut for the whole group
# @AI:WHY shared: a per arm cut turns the hull concave and reopens the seam at the narrow arm
func _group_clip(node: NodeInfo, corners: PackedVector3Array) -> float:
	var origin := Vector2(node.pos.x, node.pos.z)
	var reach := 0.0
	var max_width := 0.0
	for arm in node.arms:
		max_width = maxf(max_width, arm.half_width * 2.0)
		reach = maxf(reach, arm.half_width)
		var dir := Vector2(arm.dir.x, arm.dir.z)
		for corner in corners:
			if not corner.is_finite():
				continue
			reach = maxf(reach, (Vector2(corner.x, corner.z) - origin).dot(dir) + CORNER_RADIUS)
	return reach + 0.5 * max_width


# @AI:FN <=sort_custom ; arms ordered CCW by outward angle
func _arm_angle_less(a: ArmInfo, b: ArmInfo) -> bool:
	return a.angle < b.angle
