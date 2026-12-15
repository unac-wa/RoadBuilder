class_name MeshNodePaint
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_node_paint|deps=context/mesh_context.gd,context/mesh_job.gd,cache/mesh_node_info_cache.gd,node_info.gd,arm_info.gd,curve_sample.gd,junction_design.gd,junction_hull.gd,junction_config.gd,junction_group.gd,geometry/road_mesh_geometry.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd|callers=job/mesh_dispatch.gd,job/mesh_pipeline.gd,road_mesh_builder.gd|risk=5
#@ai:tags=node.info,tangent,arm.face,trim,grade,junction,hull,fillet,curb,transition.band,junction.design,guide.line,node.band
# @AI:INVARIANT node info is the only producer of tangents, trims and face frames for the mesh
# @AI:INVARIANT a worker writes this part only through MeshPaintJob, never a context field
# @AI:CONSTRAINT read from the main thread only: a worker must never touch the prop band cache

# @AI:VAR injected context and the job record: the info scope follows the scope of the running job
var ctx: MeshContext
var job: MeshJob
# @AI:VAR seam paint and seam bands of one transition: marks owns the marking side
var marks: MeshMarks
# @AI:VAR constant aliases: every value is defined in context/mesh_context.gd only
const CURB_HEIGHT := MeshContext.CURB_HEIGHT
const MARK_Y := MeshContext.MARK_Y
const HULL_LIFT := MeshContext.HULL_LIFT
const BAND_BOTTOM := MeshContext.BAND_BOTTOM
const UP := MeshContext.UP
const MIN_EDGE_LENGTH := MeshContext.MIN_EDGE_LENGTH
const TRIM_MAX_RATIO := MeshContext.TRIM_MAX_RATIO
const MIN_MID_SEGMENT := MeshContext.MIN_MID_SEGMENT
const CURVE_SAGITTA := MeshContext.CURVE_SAGITTA
const HANDLE_LENGTH_DIVISOR := MeshContext.HANDLE_LENGTH_DIVISOR
const HANDLE_CHORD_DIVISOR := MeshContext.HANDLE_CHORD_DIVISOR
const HANDLE_MIN_RATIO := MeshContext.HANDLE_MIN_RATIO
const HANDLE_MAX_RATIO := MeshContext.HANDLE_MAX_RATIO
const MIN_SIDEWALK := MeshContext.MIN_SIDEWALK
const DEGREE_PASS_THROUGH := MeshContext.DEGREE_PASS_THROUGH
const LINE_WIDTH := MeshContext.LINE_WIDTH
const CORNER_RADIUS := MeshContext.CORNER_RADIUS
const CORNER_ARC_STEPS := MeshContext.CORNER_ARC_STEPS
const CORNER_MIN_GAP := MeshContext.CORNER_MIN_GAP
const STRAIGHT_PAIR_DOT := MeshContext.STRAIGHT_PAIR_DOT
const MIN_CORNER_SIDEWALK := MeshContext.MIN_CORNER_SIDEWALK
const MIN_CAP_LENGTH := MeshContext.MIN_CAP_LENGTH
const TRANSITION_MIN := MeshContext.TRANSITION_MIN
const TRANSITION_MAX := MeshContext.TRANSITION_MAX
const TRANSITION_WIDTH_K := MeshContext.TRANSITION_WIDTH_K
const TRANSITION_STEP_LENGTH := MeshContext.TRANSITION_STEP_LENGTH
const TRANSITION_EPS := MeshContext.TRANSITION_EPS
const TRANSITION_TANGENT_RATIO := MeshContext.TRANSITION_TANGENT_RATIO
const TRANSITION_ANGLE_K := MeshContext.TRANSITION_ANGLE_K
const TRANSITION_FOLD_DOT := MeshContext.TRANSITION_FOLD_DOT
const TRANSITION_FOLD_RATIO := MeshContext.TRANSITION_FOLD_RATIO
const TRANSITION_PARALLEL_EPS := MeshContext.TRANSITION_PARALLEL_EPS


# @AI:INVARIANT node info is the only producer of tangents, trims and face frames for the mesh
# @AI:FN <=_add_face_node, _trim_owner, _info_rebuild_arms ; the info entry that renders this node end
# @AI:WHY hull-less merge: its members keep their own face entry, the group only shares junction data
func render_owner(nid: int) -> int:
	if not renders_panel(nid):
		return nid
	return ctx.graph.junction_rep(nid)


# @AI:FN <=_render_owner ; true when this member feeds the synthetic hull
func renders_panel(nid: int) -> bool:
	if not ctx.graph.is_junction_member(nid):
		return false
	var group := ctx.graph.junction_group(ctx.graph.junction_of(nid))
	return group != null and group.panel_members.has(nid)


# @AI:BLOCK tags=tangent,node
# @AI:FN <=_collect_node_info first ; only fully-auto matching degree-2 nodes share one travel tangent
# @AI:WHY a shared tangent dragged the neighbour out of shape: manual and banded ends keep their own dir
# @AI:INVARIANT manual and banded seams are stitched by _build_transition instead of forced parallel
func _resolve_node_tangents() -> void:
	ctx.node_tangent_override.clear()
	ctx.seam_band_nodes.clear()
	for nid in ctx.graph.nodes:
		if ctx.graph.degree(nid) != DEGREE_PASS_THROUGH:
			continue
		var inc := ctx.graph.incident_edges(nid)
		var e1 := inc[0]
		var e2 := inc[1]
		if ctx.graph.edges[e1].manual_curve or ctx.graph.edges[e2].manual_curve:
			continue
		# @AI:WHY a band already bridges width, lane and form deltas: sharing the tangent only bent the far end
		if _seam_band_expected(nid, e1, e2):
			ctx.seam_band_nodes[nid] = true
			continue
		var travel := _shared_travel(nid, e1, e2)
		if travel.length() < RoadGeometry.EPS:
			continue
		var dirs: Dictionary[int, Vector3] = {}
		dirs[e1] = -travel
		dirs[e2] = travel
		ctx.node_tangent_override[nid] = dirs


# @AI:FN <=_resolve_node_tangents ; mirrors _arm_attributes_match from raw edge data only
# @AI:INVARIANT curve-free: runs before any ArmInfo or CurveSample exists
# @AI:WHY slides and face offsets also push the two faces apart, so they earn a band too
func _seam_band_expected(nid: int, e1: int, e2: int) -> bool:
	if not RoadMeshGeometry.arm_attributes_match(ctx, _raw_arm(nid, e1), _raw_arm(nid, e2)):
		return true
	var edge1 := ctx.snap_edge(e1)
	var edge2 := ctx.snap_edge(e2)
	if edge1 == null or edge2 == null:
		return true
	var at_b1 := edge1.b == nid
	var at_b2 := edge2.b == nid
	if absf(edge1.get_slide(at_b1) - edge2.get_slide(at_b2)) > TRANSITION_EPS:
		return true
	return absf(edge1.get_offset(at_b1) - edge2.get_offset(at_b2)) > TRANSITION_EPS


# @AI:FN <=_seam_band_expected ; minimal arm: own-chord dir plus the face parameters only
func _raw_arm(nid: int, eid: int) -> ArmInfo:
	var edge := ctx.snap_edge(eid)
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
	var other1 := ctx.snap_other(e1, nid)
	var other2 := ctx.snap_other(e2, nid)
	var chord := RoadGeometry.arm_outward_chord(ctx.snap_node(other2), ctx.snap_node(other1))
	if chord == Vector3.ZERO:
		return (-_raw_outward(nid, e1)).normalized()
	return chord


# @AI:FN <=_collect_node_info, _sample_edge ; single source of endpoint tangents
# @AI:SYNC road_graph.gd:set_edge_tangents
# @AI:WHY hull/trim and sweep must share one resolved dir, else ends rotate apart
# @AI:WHY no chord fallback: banded and manual ends keep their own dir instead of the shared one
func _outward(nid: int, eid: int) -> Vector3:
	if ctx.node_tangent_override.has(nid):
		var table := ctx.node_tangent_override[nid]
		if table.has(eid):
			return table[eid]
	return _raw_outward(nid, eid)


# @AI:FN <=_raw_outward, _sample_edge ; explicit edge-level reload only
func _edge_override(nid: int, eid: int) -> Vector3:
	var edge := ctx.snap_edge(eid)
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
	var edge := ctx.snap_edge(eid)
	if edge == null:
		return Vector3.FORWARD
	if edge.manual_curve:
		var offset := edge.ctrl_a if nid == edge.a else edge.ctrl_b
		if offset.length() > RoadGeometry.EPS:
			return offset.normalized()
	var other := ctx.snap_other(eid, nid)
	var chord := RoadGeometry.arm_outward_chord(ctx.snap_node(other), ctx.snap_node(nid))
	if chord == Vector3.ZERO:
		return Vector3.FORWARD
	return chord


# @AI:FN <=_sample_edge auto-curve lengths ; degree-2 scaled by neighbour span, clamped
func _handle_length(nid: int, eid: int, chord_len: float) -> float:
	# @AI:WHY banded and endpoint nodes size the handle locally: a neighbour move must not reshape this curve
	if ctx.snap_degree(nid) != DEGREE_PASS_THROUGH or ctx.seam_band_nodes.has(nid):
		return chord_len / HANDLE_LENGTH_DIVISOR
	var other_edge := -1
	for inc in ctx.snap_incident(nid):
		if inc != eid:
			other_edge = inc
			break
	if other_edge == -1:
		return chord_len / HANDLE_LENGTH_DIVISOR
	var current_other := ctx.snap_other(eid, nid)
	var previous := ctx.snap_other(other_edge, nid)
	var span := ctx.snap_node(current_other).distance_to(ctx.snap_node(previous)) / HANDLE_CHORD_DIVISOR
	return clampf(span, chord_len * HANDLE_MIN_RATIO, chord_len * HANDLE_MAX_RATIO)



# @AI:BLOCK tags=sample,curve,control.point,curve.cache
# @AI:FN <=rebuild, get_edge_control_points, get_arm_face
# @AI:INVARIANT manual handles are endpoint-relative offsets
# @AI:WHY trim/insets copied from node info: arc hidden under junction asphalt
# @AI:WHY cache: a drag resamples only the edges it moved, the rest reuse polyline and arclength
# @AI:HAZARD use_cache = false on worker threads: ctx.info_cache.edge_geo is a main-thread table
func sample_edge(eid: int, info: Dictionary[int, NodeInfo], use_cache := true) -> CurveSample:
	var edge := ctx.snap_edge(eid)
	if edge == null:
		return null
	var a_id := edge.a
	var b_id := edge.b
	var a_pos := ctx.snap_node(a_id)
	var b_pos := ctx.snap_node(b_id)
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
	var geo: MeshNodeInfoCache.CurveGeo = null
	if use_cache:
		geo = ctx.info_cache.edge_geo.get(eid)
	if geo == null or not geo.matches_planar(a_pos, c1, c2, b_pos):
		# @AI:WHY sagitta driven: a 1m connector no longer pays 8 steps, a long bend keeps its arc
		# @AI:WHY endpoint band comes from sample_cubic: junction trim walks samples from the face
		var sampled := RoadSampler.sample_cubic(a_pos, c1, c2, b_pos, CURVE_SAGITTA)
		var samples := sampled.points
		geo = MeshNodeInfoCache.CurveGeo.new()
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
			ctx.info_cache.edge_geo[eid] = geo
	# @AI:WHY separate elevation signature: a ramp edit rewrites y only, the planar polyline stays valid
	var span := maxf(geo.total, RoadGeometry.MIN_LENGTH)
	var h_a := ctx.snap_height(a_id)
	var h_b := ctx.snap_height(b_id)
	var m_a := RoadMeshGeometry.limit_tangent(_end_grade(eid, edge, a_id, false, span) * span, h_a, h_b)
	var m_b := RoadMeshGeometry.limit_tangent(_end_grade(eid, edge, b_id, true, span) * span, h_a, h_b)
	if geo.points.is_empty() or geo.h_a != h_a or geo.h_b != h_b or geo.m_a != m_a or geo.m_b != m_b:
		geo.points = RoadMeshGeometry.apply_elevation(geo.planar, geo.cum, span, h_a, h_b, m_a, m_b)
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


# @AI:FN <=_sample_edge ; outward slope at one end, blended toward 0 by the ease length
# @AI:WHY deg-2 shares the through grade: both incident edges compute the same value, no kink
# @AI:INVARIANT vertical_curve / span = 1 makes the road leave the node perfectly level
func _end_grade(eid: int, edge: RoadEdge, nid: int, at_b: bool, span: float) -> float:
	var grade := 0.0
	if ctx.snap_degree(nid) == DEGREE_PASS_THROUGH:
		var far := ctx.snap_other(eid, nid)
		var neighbour := -1
		for inc in ctx.snap_incident(nid):
			if inc != eid:
				neighbour = inc
				break
		var far_other := ctx.snap_other(neighbour, nid) if neighbour != -1 else -1
		if far != -1 and far_other != -1:
			var reach := span + RoadGeometry.flat_distance(ctx.snap_node(nid), ctx.snap_node(far_other))
			if reach > RoadGeometry.MIN_LENGTH:
				grade = (ctx.snap_height(far) - ctx.snap_height(far_other)) / reach
	if at_b:
		grade = -grade
	var ease := clampf(edge.get_vertical_curve(at_b) / span, 0.0, 1.0)
	return lerpf(grade, 0.0, ease)


# @AI:BLOCK tags=node.info,arm.face,node.info.scope
# @AI:FN <=rebuild, get_edge_control_points, get_arm_face ; derives arms, trim, loop and bands
# @AI:INVARIANT trim = max(own half width, every apex projection + CORNER_RADIUS), one pass
# @AI:WHY shared corners kill the road/junction seam: both meshes use identical points
# @AI:WHY three passes: the pair budget needs both raw trims before any face is placed
# @AI:INVARIANT a junction member owns no arms: its panel, bands and dead end belong to the group rep
# @AI:WHY incremental: only the panels of this job are derived, the rest keep hull and corner bands
func collect_node_info() -> Dictionary[int, NodeInfo]:
	# @AI:WHY reuse the frozen info: recomputing would clear the tangent tables a worker is reading
	if ctx.snap != null:
		return ctx.snap.info
	if not ctx.info_cache.dirty:
		# @AI:WHY count guard: a node added after the last rebuild must not crash the trim lookup
		if ctx.info_cache.info.size() == ctx.graph.nodes.size():
			return ctx.info_cache.info
		ctx.info_cache.dirty = true
	_resolve_node_tangents()
	# @AI:VAR empty scope = full rebuild: first build, node add/remove, or a broken job view
	var scope := _info_scope_reps()
	if scope.is_empty():
		ctx.info_cache.info.clear()
		scope = _info_all_reps()
	_info_rebuild_nodes(scope)
	var info := ctx.info_cache.info
	_info_rebuild_arms(scope)
	# @AI:VAR one curve per rebuilt panel arm; an untouched edge keeps its cached sample
	var curves := _info_scope_curves(scope)
	# @AI:VAR pass 1: raw trims + hull corners; no face is placed yet
	var corners_by_node: Dictionary[int, PackedVector3Array] = {}
	var raw_trim: Dictionary[int, Vector2] = {}
	for nid in scope:
		var node: NodeInfo = info[nid]
		node.arms.sort_custom(RoadMeshGeometry.arm_angle_less)
		# @AI:VAR deg-2 mismatch splits the vertex: both faces + a transition band
		if node.arms.size() == DEGREE_PASS_THROUGH:
			node.transition_length = RoadMeshGeometry.transition_length(ctx, nid, node, curves)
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
			var slide := ctx.graph.edges[arm.edge_id].get_slide(not arm.at_a)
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
			var end_corners := RoadMeshGeometry.end_corners(curve, end_nid, trim, arm.half_width)
			arm.c_left = end_corners[0]
			arm.c_right = end_corners[1]
			# @AI:VAR real face tangent drives the seam Hermite: linear arm.dir leaves gaps
			arm.tangent = RoadMeshGeometry.end_tangent(curve, end_nid, trim)
			if arm.tangent.length() < RoadGeometry.EPS:
				arm.tangent = arm.dir
		# @AI:WHY inset stays 0: corner bands begin exactly on the ribbon start faces
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			var end_nid := curve.a if arm.at_a else curve.b
			var trim := node.get_trim(arm.edge_id)
			var start_left := RoadMeshGeometry.sidewalk_start(curve, end_nid, trim, arm.half_width, arm.sidewalk_left, 0.0, 1.0)
			var start_right := RoadMeshGeometry.sidewalk_start(curve, end_nid, trim, arm.half_width, arm.sidewalk_right, 0.0, -1.0)
			if start_left.size() == 2:
				arm.set_start_left(start_left[0], start_left[1])
			if start_right.size() == 2:
				arm.set_start_right(start_right[0], start_right[1])
		# @AI:WHY degree<3 owns no loop: deg-2 mismatch is handled by _build_transition
		if not node.is_junction():
			continue
		node.hull = _build_junction_loop(node, corners_by_node.get(nid, PackedVector3Array()))
	ctx.info_cache.dirty = false
	return info


# @AI:FN <=_collect_node_info ; panels to rebuild this job, empty = full rebuild
# @AI:INVARIANT same scope as the mesh job: a panel whose part is not re-meshed keeps its old info
# @AI:WHY not global: one drag used to rebuild 64 panels and 36 junction hulls for 2..4 moved edges
func _info_scope_reps() -> PackedInt32Array:
	# @AI:WHY phase guard: a getter outside COLLECT holds the previous job scope, only a full pass is safe
	# @AI:WHY count guard: a node added or removed leaves a hole the patch cannot fill
	if job.phase != MeshJob.RebuildPhase.COLLECT or job.all or ctx.info_cache.info.size() != ctx.graph.nodes.size():
		return PackedInt32Array()
	var seeds := PackedInt32Array()
	seeds.append_array(job.nodes)
	seeds.append_array(job.face_nodes)
	for eid in job.edges:
		var edge: RoadEdge = ctx.graph.edges.get(eid)
		if edge == null:
			return PackedInt32Array()
		seeds.append(edge.a)
		seeds.append(edge.b)
	if seeds.is_empty():
		return PackedInt32Array()
	var reps := PackedInt32Array()
	for nid in seeds:
		if not ctx.graph.nodes.has(nid):
			return PackedInt32Array()
		# @AI:WHY render owner: a hull-less member keeps its own entry, a panel member shares the rep
		var rep := render_owner(nid)
		if reps.has(rep):
			continue
		# @AI:WHY miss: a panel without a cached entry cannot be patched, only rebuilt whole
		if not ctx.info_cache.info.has(rep):
			return PackedInt32Array()
		reps.append(rep)
	return reps


# @AI:FN <=_collect_node_info full branch ; every node in one list
func _info_all_reps() -> PackedInt32Array:
	var scope := PackedInt32Array()
	for nid in ctx.graph.nodes:
		scope.append(nid)
	return scope


# @AI:FN <=_collect_node_info ; fresh entries for the scope, cached entries stay untouched
# @AI:WHY untouched entries carry hull, corner bands and face corners: rebuilding them is the cost
func _info_rebuild_nodes(scope: PackedInt32Array) -> void:
	for nid in scope:
		ctx.info_cache.info[nid] = NodeInfo.new(ctx.graph.nodes[nid], ctx.graph.get_node_height(nid))
	for nid in scope:
		# @AI:WHY panel rep only: a hull-less group keeps every member entry as its own surface
		if ctx.graph.is_junction_member(nid) and ctx.graph.junction_rep(nid) == nid and renders_panel(nid):
			ctx.info_cache.info[nid] = _info_group_node(nid)


# @AI:FN <=_info_rebuild_nodes ; synthetic panel: one node per hull group, keyed by rep
# @AI:INVARIANT the panel replaces info[rep]: panel arms, hull and paint all read the group centre
# @AI:WHY has_panel gate: a merge-only group renders every member itself, the mesh must not change
func _info_group_node(rep: int) -> NodeInfo:
	var group: JunctionGroup = ctx.graph.junction_group(ctx.graph.junction_of(rep))
	if group == null or not group.has_panel() or not group.panel_members.has(rep):
		return ctx.info_cache.info[rep]
	var total := 0.0
	var count := 0
	for member in group.panel_members:
		if not ctx.graph.nodes.has(member):
			continue
		total += ctx.graph.get_node_height(member)
		count += 1
	if count == 0:
		return ctx.info_cache.info[rep]
	var node := NodeInfo.new(ctx.graph.junction_center(rep), total / float(count))
	node.group = rep
	node.junction = true
	return node


# @AI:FN <=_collect_node_info ; arms of every rebuilt hull panel and of every self rendering member
func _info_rebuild_arms(scope: PackedInt32Array) -> void:
	for nid in scope:
		# @AI:WHY panel members forward their arm to the rep, which is rebuilt in the same scope
		if render_owner(nid) != nid:
			continue
		_info_append_arms(nid, _info_ring(nid))


# @AI:FN <=_info_rebuild_arms ; the members whose arms this info entry draws
func _info_ring(nid: int) -> PackedInt32Array:
	if ctx.graph.is_junction_member(nid) and ctx.graph.junction_rep(nid) == nid:
		var group := ctx.graph.junction_group(ctx.graph.junction_of(nid))
		if group != null and group.has_panel() and group.panel_members.has(nid):
			return group.panel_members
	return PackedInt32Array([nid])


# @AI:FN <=_info_rebuild_arms ; one arm per incident edge end owned by this ring
func _info_append_arms(key: int, ring: PackedInt32Array) -> void:
	var owner: NodeInfo = ctx.info_cache.info[key]
	for eid in _ring_edges(ring):
		var edge: RoadEdge = ctx.graph.edges.get(eid)
		if edge == null:
			continue
		var a_id := edge.a
		var b_id := edge.b
		if ctx.graph.nodes[a_id].distance_to(ctx.graph.nodes[b_id]) < MIN_EDGE_LENGTH:
			continue
		# @AI:WHY group internal edge: the panel hull bridges it, a ribbon there would cut the junction
		if ctx.graph.junction_of(a_id) != -1 and ctx.graph.junction_of(a_id) == ctx.graph.junction_of(b_id):
			continue
		var half_width := edge.width * 0.5
		if ring.has(a_id):
			var arm_a := ArmInfo.new(eid, _outward(a_id, eid))
			arm_a.at_a = true
			arm_a.half_width = half_width
			arm_a.sidewalk_left = edge.sidewalk_left
			arm_a.sidewalk_right = edge.sidewalk_right
			arm_a.origin = ctx.graph.nodes[a_id]
			owner.arms.append(arm_a)
		# @AI:WHY mirrored at b: arm-left width acts on edge sidewalk_right
		if ring.has(b_id):
			var arm_b := ArmInfo.new(eid, _outward(b_id, eid))
			arm_b.at_a = false
			arm_b.half_width = half_width
			arm_b.sidewalk_left = edge.sidewalk_right
			arm_b.sidewalk_right = edge.sidewalk_left
			arm_b.origin = ctx.graph.nodes[b_id]
			owner.arms.append(arm_b)


# @AI:FN <=_info_append_arms ; every edge leaving one ring member, overlaps counted once
func _ring_edges(ring: PackedInt32Array) -> PackedInt32Array:
	if ring.size() == 1:
		return ctx.graph.incident_edges(ring[0])
	var result := PackedInt32Array()
	for member in ring:
		for eid in ctx.graph.incident_edges(member):
			if not result.has(eid):
				result.append(eid)
	result.sort()
	return result


# @AI:FN <=_collect_node_info ; one sample per rebuilt arm edge, shared by both of its ends
func _info_scope_curves(scope: PackedInt32Array) -> Dictionary[int, CurveSample]:
	var curves: Dictionary[int, CurveSample] = {}
	for nid in scope:
		for arm in ctx.info_cache.info[nid].arms:
			if curves.has(arm.edge_id):
				continue
			curves[arm.edge_id] = sample_edge(arm.edge_id, ctx.info_cache.info)
	return curves


# @AI:FN <=_collect_node_info trim budget ; the info entry that carries this end's trim
func _trim_owner(info: Dictionary[int, NodeInfo], nid: int) -> NodeInfo:
	return info.get(render_owner(nid))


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




# @AI:VAR node prop bands: flat pairs [inner0, outer0, inner1, outer1, ...] of every node
# @AI:SCHEMA node_prop_band_map: nid:int -> Array[PackedVector3Array] ; inner = curb, outer = walk rim
# @AI:INVARIANT cleared in _begin_rebuild, refilled on the main thread by _finish_rebuild
# @AI:CONSTRAINT read from the main thread only: a worker must never touch this cache
var node_prop_band_map: Dictionary[int, Array] = {}

# @AI:VAR nose opening: a merge or diverge group grows a nose from this face wedge angle
# @AI:WHY lower than the config threshold: a ramp mouth is a narrow wedge, its faces are wide open
const NOSE_SPLIT_WEDGE_DEG := 90.0



# @AI:BLOCK tags=junction,surface,curb
# @AI:FN <=rebuild per node ; deg>=3 one panel loop, deg-2 mismatch one curved seam band
# @AI:WHY deg<3 without mismatch returns early: arms already cover the node
# @AI:FN <=road_mesh_builder._task_node ; worker thread: writes only into sink and the passed builders
# @AI:INVARIANT pickup caches go to sink: a worker must not touch the builder's ctx.paint_anchors
func _build_intersection_surface(nid: int, info: Dictionary[int, NodeInfo], asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, green: SurfaceBuilder, rail: SurfaceBuilder, sink: PaintSink) -> void:
	var node: NodeInfo = info[nid]
	# @AI:WHY merged rep: 重建 rep 时补齐全部成员端面的顶点与导向端点, 否则成员交互器会随 rep 重浇丢失
	if _is_merged_rep(nid):
		_collect_merged_faces(nid, info, sink)
	if node.transition_length > 0.0:
		_build_transition(nid, node, asphalt, sidewalk, white, yellow, orange, green, rail, sink)
		# @AI:WHY 过渡段也采集导向端点: 车道变更连线靠 guide_points 拿到小球
		_build_junction_design(nid, node, asphalt, sidewalk, white, yellow, sink)
		return
	if not node.is_junction():
		# @AI:WHY 普通 deg-2 接缝没有过渡带, 但仍需导向端点, 否则默认/手动对接无法画线
		# @AI:WHY deg-1: a dead end merged onto a junction still needs its guide endpoints, plain ones return
		if node.arms.size() <= DEGREE_PASS_THROUGH:
			# @AI:WHY 并入成员: 没有 hull 也要有端面标线顶点, 否则设置标线拿不到交互器
			if _is_merged_face(nid):
				marks.cache_junction_anchors(nid, node, sink)
			_build_junction_design(nid, node, asphalt, sidewalk, white, yellow, sink)
		return
	#@!begin critical (reason=hull_y_must_beat_arm_jitter)
	# @AI:INVARIANT one triangulate call covers asphalt + fillets: no sub-patch seams
	MeshRibbon.fill_loop(node.hull, ROAD_Y + HULL_LIFT + node.elev, asphalt, _hull_lift(node))
	#@!end critical
	_build_corner_bands(node, sidewalk)
	marks.cache_junction_anchors(nid, node, sink)
	# @AI:WHY last: design paint sits above the hull, corner bands and pick caches
	_build_junction_design(nid, node, asphalt, sidewalk, white, yellow, sink)


# @AI:FN <=_build_intersection_surface ; rep of a group that owns at least one self rendered member
# @AI:WHY snapshot only: a worker must not read the live group table
func _is_merged_rep(nid: int) -> bool:
	if ctx.snap == null:
		return false
	var group_row: JunctionGroup = ctx.snap.junction(nid)
	if group_row == null or group_row.rep != nid:
		return false
	return group_row.members.size() != group_row.panel_members.size()


# @AI:FN <=_build_intersection_surface ; true when this node renders itself beside a hull
func _is_merged_face(nid: int) -> bool:
	if ctx.snap == null:
		return false
	var group_row: JunctionGroup = ctx.snap.junction(nid)
	return group_row != null and not group_row.panel_members.has(nid)


# @AI:FN <=_build_intersection_surface ; rep task refills every member face pick cache
# @AI:WHY one task owns the caches: rep 单独重浇时只写回自己, 成员端面顶点会整批消失
# @AI:WHY no guide rows and no design paint here: 导向行由 builder 主线程刷新统一补齐,
# @AI:WHY 成员标线由它自己的任务绘制, rep 任务里重画会与成员网格叠面 (基类也调不到子类函数)
func _collect_merged_faces(rep: int, info: Dictionary[int, NodeInfo], sink: PaintSink) -> void:
	var group_row: JunctionGroup = ctx.snap.junction(rep)
	if group_row == null:
		return
	for member in group_row.members:
		if member == rep:
			continue
		var member_node: NodeInfo = info.get(member)
		if member_node == null or member_node.arms.is_empty():
			continue
		# @AI:WHY transition owns its own anchors: 过渡段已有自己的顶点缓存, 不重复写
		if member_node.transition_length <= 0.0:
			marks.cache_junction_anchors(member, member_node, sink)


# @AI:FN <=_build_intersection_surface ; hull elevations lifted to the asphalt layer
# @AI:WHY per-vertex: a graded junction must land exactly on its arm faces, else a step opens
# @AI:BOUNDARY a missing or stale track falls back to the flat node level
func _hull_lift(node: NodeInfo) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	if node.hull_y.size() != node.hull.size():
		return result
	var lift := ROAD_Y + HULL_LIFT
	result.resize(node.hull_y.size())
	for i in node.hull_y.size():
		result[i] = node.hull_y[i] + lift
	return result


# @AI:FN <=_build_intersection_surface ; lofts curb bands over the loop fillet arcs
# @AI:INVARIANT band inner points ARE loop arc points: panel and band share one curve
func _build_corner_bands(node: NodeInfo, sidewalk: SurfaceBuilder) -> void:
	for band_index in node.corner_inner.size():
		var inner := node.corner_inner[band_index]
		var outer := node.corner_outer[band_index]
		var count := inner.size()
		if count < 2 or outer.size() != count:
			continue
		for i in range(count - 1):
			# @AI:WHY solid bottom: a dead-end corner band is a closed curb block
			_loft_curb_segment(node.pos, sidewalk, inner[i], inner[i + 1], outer[i], outer[i + 1], true)



# @AI:BLOCK tags=transition,hermite,band
# @AI:FN <=_build_intersection_surface deg-2 path ; curved seam between mismatched arm faces
# @AI:INVARIANT boundary endpoints == arm face points ; asphalt/sidewalk stay seamless
# @AI:WHY Hermite + real face tangents: a linear smoothstep band kinks at both faces
# @AI:WHY band sides mirror: start left = arm right, end left = arm left
# @AI:HAZARD every face/attribute mismatch now draws a band: widths alone no longer skip
func _build_transition(nid: int, node: NodeInfo, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, green: SurfaceBuilder, rail: SurfaceBuilder, sink: PaintSink) -> void:
	var start_arm := node.arms[0]
	var end_arm := node.arms[1]
	var start_sides := _transition_sides(start_arm)
	var end_sides := _transition_sides(end_arm)
	# @AI:VAR mirrored pairing: the seam crosses the node, so arm left/right swap between faces
	var start_left := _side_face(start_sides, -1.0, start_arm.c_right)
	var start_right := _side_face(start_sides, 1.0, start_arm.c_left)
	var end_left := _side_face(end_sides, 1.0, end_arm.c_left)
	var end_right := _side_face(end_sides, -1.0, end_arm.c_right)
	var start_dir := -start_arm.tangent
	var end_dir := end_arm.tangent
	var segments := clampi(int(ceil(node.transition_length / TRANSITION_STEP_LENGTH)), 4, 64)
	var left_points := _transition_curve_points(start_left.inner, end_left.inner, start_dir, end_dir, segments)
	var right_points := _transition_curve_points(start_right.inner, end_right.inner, start_dir, end_dir, segments)
	var y := ROAD_Y + HULL_LIFT
	for i in segments:
		asphalt.add_quad(
			RoadGeometry.at_height(left_points[i], y), RoadGeometry.at_height(left_points[i + 1], y),
			RoadGeometry.at_height(right_points[i + 1], y), RoadGeometry.at_height(right_points[i], y), UP)
	if maxf(_face_width(start_left), _face_width(end_left)) >= MIN_SIDEWALK:
		var left_outer := _transition_curve_points(start_left.outer, end_left.outer, start_dir, end_dir, segments)
		_transition_band(node.pos, sidewalk, left_points, left_outer)
	if maxf(_face_width(start_right), _face_width(end_right)) >= MIN_SIDEWALK:
		var right_outer := _transition_curve_points(start_right.outer, end_right.outer, start_dir, end_dir, segments)
		_transition_band(node.pos, sidewalk, right_points, right_outer)
	marks.build_transition_markings(nid, start_arm, end_arm, left_points, right_points, white, yellow, orange, sink)
	# @AI:WHY per node switch: the inspector toggle hides the joined medians of this seam
	marks.build_transition_median(nid, start_arm, end_arm, left_points, right_points, green, rail)


# @AI:FN <=_build_transition ; loft one curb band between the asphalt edge and its outer offset
# @AI:INVARIANT inner IS the asphalt boundary sample list: zero asphalt/curb gap
func _transition_band(pos: Vector3, sidewalk: SurfaceBuilder, inner: PackedVector3Array, outer: PackedVector3Array) -> void:
	var count := mini(inner.size(), outer.size())
	for i in range(count - 1):
		_loft_curb_segment(pos, sidewalk, inner[i], inner[i + 1], outer[i], outer[i + 1], false)


# @AI:FN <=_build_corner_bands, _transition_band ; one curb segment: top band, walls, optional solid bottom
# @AI:INVARIANT vertex order top -> bottom -> inner wall -> outer wall: winding must not change
func _loft_curb_segment(pos: Vector3, sidewalk: SurfaceBuilder, p0: Vector3, p1: Vector3, q0: Vector3, q1: Vector3, solid_bottom: bool) -> void:
	var inner_span := p0.distance_to(p1)
	var outer_span := q0.distance_to(q1)
	if inner_span < MIN_CAP_LENGTH and outer_span < MIN_CAP_LENGTH:
		return
	sidewalk.add_quad(
		RoadGeometry.at_height(p0, CURB_HEIGHT), RoadGeometry.at_height(p1, CURB_HEIGHT),
		RoadGeometry.at_height(q1, CURB_HEIGHT), RoadGeometry.at_height(q0, CURB_HEIGHT), UP)
	if solid_bottom:
		sidewalk.add_quad(
			RoadGeometry.at_height(p0, BAND_BOTTOM), RoadGeometry.at_height(q0, BAND_BOTTOM),
			RoadGeometry.at_height(q1, BAND_BOTTOM), RoadGeometry.at_height(p1, BAND_BOTTOM), Vector3.DOWN)
	if inner_span > MIN_CAP_LENGTH:
		sidewalk.add_wall(
			RoadGeometry.at_height(p0, 0.0), RoadGeometry.at_height(p1, 0.0),
			CURB_HEIGHT, MeshRibbon.wall_normal(p0, p1, pos, true))
	if outer_span > MIN_CAP_LENGTH:
		sidewalk.add_wall(
			RoadGeometry.at_height(q0, 0.0), RoadGeometry.at_height(q1, 0.0),
			CURB_HEIGHT, MeshRibbon.wall_normal(q0, q1, pos, false))


# @AI:FN <=_build_transition ; boundary samples from one face point to the other
# @AI:WHY handles scale with the chord: short seams tight, long seams smooth
# @AI:WHY folded dirs shorten the handles: both overshoot past each other and knot the band
func _transition_curve_points(from: Vector3, to: Vector3, start_dir: Vector3, end_dir: Vector3, segments: int) -> PackedVector3Array:
	var points: PackedVector3Array = []
	var ratio := TRANSITION_TANGENT_RATIO
	if start_dir.dot(end_dir) < TRANSITION_FOLD_DOT:
		ratio = TRANSITION_FOLD_RATIO
	var reach := from.distance_to(to) * ratio
	var m0 := start_dir * reach
	var m1 := end_dir * reach
	for i in range(segments + 1):
		points.append(_hermite_point(from, to, m0, m1, float(i) / float(segments)))
	return points


# @AI:FN <=_transition_curve_points ; cubic Hermite basis
func _hermite_point(p0: Vector3, p1: Vector3, m0: Vector3, m1: Vector3, u: float) -> Vector3:
	var u2 := u * u
	var u3 := u2 * u
	var h00 := 2.0 * u3 - 3.0 * u2 + 1.0
	var h10 := u3 - 2.0 * u2 + u
	var h01 := -2.0 * u3 + 3.0 * u2
	var h11 := u3 - u2
	return p0 * h00 + m0 * h10 + p1 * h01 + m1 * h11


# @AI:FN <=_build_transition ; arm-space sidewalk faces, +1 = arm left, -1 = arm right
func _transition_sides(arm: ArmInfo) -> Dictionary[float, SideFace]:
	var result: Dictionary[float, SideFace] = {}
	if arm.has_start_left:
		result[1.0] = SideFace.new(arm.start_left_inner, arm.start_left_outer)
	if arm.has_start_right:
		result[-1.0] = SideFace.new(arm.start_right_inner, arm.start_right_outer)
	return result


# @AI:FN <=_build_transition ; one side face, degenerate at the asphalt corner when absent
func _side_face(sides: Dictionary[float, SideFace], side: float, corner: Vector3) -> SideFace:
	var face: SideFace = sides.get(side)
	if face == null:
		return SideFace.new(corner, corner)
	return face


# @AI:FN <=_build_transition ; sidewalk width of one stored face
func _face_width(face: SideFace) -> float:
	return face.inner.distance_to(face.outer)


# @AI:BLOCK tags=junction.prop,node.band,sidewalk.band,prop.band,cache
# @AI:FN <=sidewalk_prop_builder.rebuild node pass ; cached sidewalk bands per node, main thread only
# @AI:INVARIANT read only accessor: the map is rebuilt by _finish_rebuild, never recomputed here
func getnode_prop_band_map() -> Dictionary[int, Array]:
	return node_prop_band_map


# @AI:FN <=road_mesh_builder._finish_rebuild ; refill the cache from the settled node info
# @AI:WHY caller passes the info: _collect_node_info lives in road_mesh_builder.gd, never in this base
func build_node_prop_band_cache(job_info: Dictionary[int, NodeInfo]) -> void:
	node_prop_band_map.clear()
	if ctx.graph == null:
		return
	for nid in job_info:
		var bands := _node_band_pairs(job_info[nid])
		if bands.is_empty():
			continue
		node_prop_band_map[int(nid)] = bands


# @AI:FN <=_build_node_prop_band_cache ; flat pair list of one node: corner bands, then seam bands
# @AI:INVARIANT pair sizes and lengths must match: a generator walks inner and outer in lockstep
func _node_band_pairs(node: NodeInfo) -> Array[PackedVector3Array]:
	var bands: Array[PackedVector3Array] = []
	for i in mini(node.corner_inner.size(), node.corner_outer.size()):
		var inner: PackedVector3Array = node.corner_inner[i]
		var outer: PackedVector3Array = node.corner_outer[i]
		if inner.size() < 2 or outer.size() != inner.size():
			continue
		bands.append(inner)
		bands.append(outer)
	if node.transition_length > 0.0:
		_append_transition_band_pairs(node, bands)
	return bands


# @AI:FN <=_node_band_pairs ; deg-2 seam bands, mirroring _build_transition exactly
# @AI:INVARIANT same sides, face mirroring, dirs and segment count as the drawn transition band
func _append_transition_band_pairs(node: NodeInfo, bands: Array[PackedVector3Array]) -> void:
	if node.arms.size() != DEGREE_PASS_THROUGH:
		return
	var start_arm := node.arms[0]
	var end_arm := node.arms[1]
	var start_sides := _transition_sides(start_arm)
	var end_sides := _transition_sides(end_arm)
	var start_left := _side_face(start_sides, -1.0, start_arm.c_right)
	var start_right := _side_face(start_sides, 1.0, start_arm.c_left)
	var end_left := _side_face(end_sides, 1.0, end_arm.c_left)
	var end_right := _side_face(end_sides, -1.0, end_arm.c_right)
	var start_dir := -start_arm.tangent
	var end_dir := end_arm.tangent
	var segments := clampi(int(ceil(node.transition_length / TRANSITION_STEP_LENGTH)), 4, 64)
	# @AI:BOUNDARY a face narrower than MIN_SIDEWALK draws no band: emit an empty placeholder
	# @AI:INVARIANT always four entries left-pair-then-right-pair: the prop side mapping relies on it
	var left_inner := PackedVector3Array()
	var left_outer := PackedVector3Array()
	var right_inner := PackedVector3Array()
	var right_outer := PackedVector3Array()
	if maxf(_face_width(start_left), _face_width(end_left)) >= MIN_SIDEWALK:
		left_inner = _transition_curve_points(start_left.inner, end_left.inner, start_dir, end_dir, segments)
		left_outer = _transition_curve_points(start_left.outer, end_left.outer, start_dir, end_dir, segments)
	if maxf(_face_width(start_right), _face_width(end_right)) >= MIN_SIDEWALK:
		right_inner = _transition_curve_points(start_right.inner, end_right.inner, start_dir, end_dir, segments)
		right_outer = _transition_curve_points(start_right.outer, end_right.outer, start_dir, end_dir, segments)
	bands.append(left_inner)
	bands.append(left_outer)
	bands.append(right_inner)
	bands.append(right_outer)


# @AI:BLOCK tags=junction,trim,corners,loop,fillet
# @AI:FN <=_collect_node_info ; curb corner apex per adjacent arm pair, INF when parallel
# @AI:INVARIANT uses lane-edge lines only: independent of trim, offset and slide
func _junction_corners(node: NodeInfo) -> PackedVector3Array:
	var result: PackedVector3Array = []
	var count := node.arms.size()
	for i in count:
		var arm := node.arms[i]
		var next := node.arms[(i + 1) % count]
		var p_a := node.pos + RoadGeometry.lateral(arm.dir) * arm.half_width
		var p_b := node.pos - RoadGeometry.lateral(next.dir) * next.half_width
		var hit := RoadGeometry.line_intersection(p_a, arm.dir, p_b, next.dir)
		result.append(hit.point if hit.is_hit() else Vector3.INF)
	return result


# @AI:FN <=_collect_node_info ; trim covers own width + every apex + fillet radius
# @AI:WHY apex margin > 0 keeps the arc convex: without it the fillet inverts inward
# @AI:WHY arc length instead of chord: a curved arm needs extra length to reach the miter ring
# @AI:INVARIANT the arm end, not the info key, decides the curve side: a group arm leaves a member
func _junction_trim(node: NodeInfo, corners: PackedVector3Array, arm: ArmInfo, curve: CurveSample) -> float:
	var proj := arm.half_width
	var origin := PointUtil.point_to_xz(node.pos)
	var dir := PointUtil.point_to_xz(arm.dir)
	for corner in corners:
		if not corner.is_finite():
			continue
		var point := PointUtil.point_to_xz(corner)
		proj = maxf(proj, (point - origin).dot(dir) + CORNER_RADIUS)
	return _arc_reach(curve, arm.at_a, node.pos, arm.dir, proj)


# @AI:FN <=_junction_trim ; arc length from this node end until the planar reach hits target
# @AI:INVARIANT a straight arm returns exactly target: projection grows with arc length
# @AI:HAZARD a curve bending away returns its full length; the caller clamps by TRIM_MAX_RATIO
func _arc_reach(curve: CurveSample, at_a: bool, origin: Vector3, dir: Vector3, target: float) -> float:
	var points := curve.points
	var count := points.size()
	if count < 2 or target <= 0.0:
		return maxf(target, 0.0)
	var previous: Vector3 = points[0] if at_a else points[count - 1]
	var travelled := 0.0
	var previous_reach := maxf((previous - origin).dot(dir), 0.0)
	for step in range(1, count):
		var point: Vector3 = points[step] if at_a else points[count - 1 - step]
		var span := previous.distance_to(point)
		var reach := (point - origin).dot(dir)
		if reach >= target and reach > previous_reach:
			var frac := clampf((target - previous_reach) / (reach - previous_reach), 0.0, 1.0)
			return travelled + span * frac
		travelled += span
		previous_reach = reach
		previous = point
	return travelled


# @AI:FN <=_collect_node_info ; one CCW loop: end faces + fillet arcs, plus curb band outlines
# @AI:INVARIANT arc samples ARE band inner points: panel and curb band share one curve
# @AI:WHY unusable apex(parallel/reflex) falls back to a chord: loop stays simple
# @AI:WHY absorbed arms are bridged: their deep notch used to shift every neighbour face
# @AI:WHY large angle: a ramp wedge gets a nose instead of a reversed fillet
# @AI:HAZARD a crossing or too small loop falls back to the convex hull of the arm faces
func _build_junction_loop(node: NodeInfo, corners: PackedVector3Array) -> PackedVector2Array:
	var loop := PackedVector2Array()
	# @AI:VAR absolute y per loop vertex: the panel follows the graded arm faces
	var elevations := PackedFloat32Array()
	var count := node.arms.size()
	var i := 0
	while i < count:
		var arm := node.arms[i]
		if arm.absorbed:
			i += 1
			continue
		# @AI:VAR skip absorbed mouths: the chord spans straight to the next real face
		var step := 1
		while step < count and node.arms[(i + step) % count].absorbed:
			step += 1
		var next := node.arms[(i + step) % count]
		MeshRibbon.loop_append(loop, elevations, arm.c_right)
		MeshRibbon.loop_append(loop, elevations, arm.c_left)
		var corner := Vector3.INF
		if step == 1 and i < corners.size():
			corner = corners[i]
		if step >= count:
			MeshRibbon.loop_append(loop, elevations, next.c_right)
			i += step
			continue
		if _fillet_fits(node, corner, arm, next):
			_append_corner_arc(loop, elevations, node, corner, arm, next)
			i += step
			continue
		if step == 1 and _nose_wanted(node, arm, next):
			_append_nose(loop, elevations, node, arm, next)
		elif _straight_pair(arm, next):
			# @AI:WHY collinear pair still needs a curb band: chord alone leaves the walk open
			_append_straight_band(node, arm, next)
		MeshRibbon.loop_append(loop, elevations, next.c_right)
		i += step
	MeshRibbon.close_ring(loop, elevations)
	if not _loop_valid(loop):
		Log.warn("group=%d rep=%d members=%d arm=-1 angle=0.0 gap=0.0 reason=hull_fallback" % [node.group, node.group, node.arms.size()], "junction", "_build_junction_loop")
		node.corner_inner.clear()
		node.corner_outer.clear()
		loop = _fallback_hull(node)
		elevations = PackedFloat32Array()
	node.hull_y = elevations
	return loop


# @AI:FN <=_build_junction_loop ; fillet only when the apex is usable and the arc fits the trim
# @AI:INVARIANT both tests reject a large angle: the arc would swing past the face and invert
func _fillet_fits(node: NodeInfo, corner: Vector3, arm: ArmInfo, next: ArmInfo) -> bool:
	if not _corner_usable(node, corner, arm, next):
		return false
	var budget := minf(node.get_trim(arm.edge_id), node.get_trim(next.edge_id))
	return _corner_arc_length(arm.c_left, corner, next.c_right) <= budget


# @AI:FN <=_fillet_fits ; sampled arc length of the quadratic corner fillet
func _corner_arc_length(q0: Vector3, apex: Vector3, q2: Vector3) -> float:
	var total := 0.0
	var previous := q0
	for step in range(1, CORNER_ARC_STEPS + 1):
		var point := MeshRibbon.quadratic_point(q0, apex, q2, float(step) / float(CORNER_ARC_STEPS))
		total += previous.distance_to(point)
		previous = point
	return total


# @AI:FN <=_collect_node_info pass 1 ; drop the apex of a nose pair before any trim is measured
# @AI:WHY the apex of a 15 deg ramp wedge sits ~50 m out: trimming there eats the whole approach
func _drop_nose_corners(node: NodeInfo, corners: PackedVector3Array) -> void:
	var count := node.arms.size()
	if corners.size() != count:
		return
	for i in count:
		var arm := node.arms[i]
		if arm.absorbed:
			continue
		if _nose_wanted(node, arm, node.arms[(i + 1) % count]):
			corners[i] = Vector3.INF


# @AI:FN <=_build_junction_loop ; nose when the face wedge is wide, i.e. a ramp or channelized turn
# @AI:WHY wedge = 180 - angle between outward dirs: two nearly parallel arms open a wide wedge
func _nose_wanted(node: NodeInfo, arm: ArmInfo, next: ArmInfo) -> bool:
	var wedge := 180.0 - rad_to_deg(arm.dir.angle_to(next.dir))
	if wedge >= JunctionConfig.large_angle_deg:
		return true
	return node.junction and wedge >= NOSE_SPLIT_WEDGE_DEG and _junction_split(node)


# @AI:FN <=_nose_wanted ; true when the group joins or forks arms instead of crossing them
func _junction_split(node: NodeInfo) -> bool:
	if ctx.graph == null or node.group == -1:
		return false
	var group: JunctionGroup = ctx.graph.junction_group(ctx.graph.junction_of(node.group))
	return group != null and group.kind != JunctionGroup.Kind.INTERSECTION


# @AI:FN <=_build_junction_loop ; pointed tip between two faces, elevation blended from both
# @AI:INVARIANT the tip stays inside the miter apex: nose_polygon clamps the extension
func _append_nose(loop: PackedVector2Array, elevations: PackedFloat32Array, node: NodeInfo, arm: ArmInfo, next: ArmInfo) -> void:
	var extension := JunctionConfig.nose_extension_ratio * 2.0 * maxf(arm.half_width, next.half_width)
	var polygon := JunctionHull.nose_polygon(arm, next, extension)
	if polygon.size() < 3:
		return
	var tip := Vector3(polygon[1].x, 0.0, polygon[1].y)
	tip.y = JunctionHull.blend_height(tip, arm.c_left, arm.c_left.y, next.c_right, next.c_right.y)
	MeshRibbon.loop_append(loop, elevations, tip)
	_append_nose_band(node, arm, next, tip)


# @AI:FN <=_append_nose ; curb band over the nose, inner points ARE the loop points
# @AI:WHY same outer offset as _append_straight_band: the walk keeps one width over the tip
func _append_nose_band(node: NodeInfo, arm: ArmInfo, next: ArmInfo, tip: Vector3) -> void:
	var sw_a := maxf(arm.sidewalk_left, 0.0)
	var sw_b := maxf(next.sidewalk_right, 0.0)
	if maxf(sw_a, sw_b) <= MIN_CORNER_SIDEWALK:
		return
	var out_a := RoadGeometry.lateral(arm.dir)
	var out_b := -RoadGeometry.lateral(next.dir)
	var tip_out := out_a * sw_a + out_b * sw_b
	if tip_out.length() < MIN_CAP_LENGTH:
		tip_out = out_a * sw_a
	node.corner_inner.append(PackedVector3Array([arm.c_left, tip, next.c_right]))
	node.corner_outer.append(PackedVector3Array([
		arm.c_left + out_a * sw_a,
		tip + tip_out,
		next.c_right + out_b * sw_b,
	]))


# @AI:FN <=_build_junction_loop ; simple polygon with enough area, else the hull fallback wins
func _loop_valid(loop: PackedVector2Array) -> bool:
	if loop.size() < 3:
		return false
	if RoadGeometry.signed_area(loop) < JunctionConfig.min_hull_area:
		return false
	return JunctionHull.is_simple(loop)


# @AI:FN <=_build_junction_loop ; convex hull of every arm face, the outer bound of the panel
# @AI:INVARIANT elevations are dropped: the hull reorders vertices, so it fills flat at node.elev
func _fallback_hull(node: NodeInfo) -> PackedVector2Array:
	var faces := JunctionHull.arm_face_points(node.arms)
	var flat := PackedVector2Array()
	flat.resize(faces.size())
	for i in faces.size():
		flat[i] = Vector2(faces[i].x, faces[i].z)
	return JunctionHull.convex_hull(flat)


# @AI:FN <=_build_junction_loop ; quadratic fillet + matching curb band outline
func _append_corner_arc(loop: PackedVector2Array, elevations: PackedFloat32Array, node: NodeInfo, corner: Vector3, arm: ArmInfo, next: ArmInfo) -> void:
	var q0 := arm.c_left
	var q2 := next.c_right
	var sw_a := maxf(arm.sidewalk_left, 0.0)
	var sw_b := maxf(next.sidewalk_right, 0.0)
	var has_band := maxf(sw_a, sw_b) > MIN_CORNER_SIDEWALK
	var inner := PackedVector3Array()
	var outer := PackedVector3Array()
	if has_band:
		inner.append(q0)
		outer.append(q0 + RoadGeometry.lateral(arm.dir) * sw_a)
	for step in range(1, CORNER_ARC_STEPS + 1):
		var t := float(step) / float(CORNER_ARC_STEPS)
		var p := MeshRibbon.quadratic_point(q0, corner, q2, t)
		MeshRibbon.loop_append(loop, elevations, p)
		if not has_band or step == CORNER_ARC_STEPS:
			continue
		var outward := MeshRibbon.arc_outward(p, q0, corner, q2, t, node.pos)
		var width := lerpf(sw_a, sw_b, MathUtil.smoothstep01(t))
		inner.append(p)
		outer.append(p + outward * width)
	if has_band:
		inner.append(q2)
		outer.append(q2 - RoadGeometry.lateral(next.dir) * sw_b)
		node.corner_inner.append(inner)
		node.corner_outer.append(outer)


# @AI:FN <=_build_junction_loop ; straight-through pair: the chord between faces IS the curb line
func _straight_pair(arm: ArmInfo, next: ArmInfo) -> bool:
	return arm.dir.dot(next.dir) <= -STRAIGHT_PAIR_DOT


# @AI:FN <=_build_junction_loop ; flat curb band bridging two collinear faces, no fillet
func _append_straight_band(node: NodeInfo, arm: ArmInfo, next: ArmInfo) -> void:
	var q0 := arm.c_left
	var q2 := next.c_right
	var sw_a := maxf(arm.sidewalk_left, 0.0)
	var sw_b := maxf(next.sidewalk_right, 0.0)
	if maxf(sw_a, sw_b) <= MIN_CORNER_SIDEWALK:
		return
	var inner := PackedVector3Array([q0, q2])
	var outer := PackedVector3Array([
		q0 + RoadGeometry.lateral(arm.dir) * sw_a,
		q2 - RoadGeometry.lateral(next.dir) * sw_b,
	])
	node.corner_inner.append(inner)
	node.corner_outer.append(outer)


# @AI:FN <=_build_junction_loop ; apex must sit outside both end faces, else the arc inverts
func _corner_usable(node: NodeInfo, corner: Vector3, arm: ArmInfo, next: ArmInfo) -> bool:
	if not corner.is_finite():
		return false
	var point := PointUtil.point_to_xz(corner)
	var origin := PointUtil.point_to_xz(node.pos)
	var dir_a := PointUtil.point_to_xz(arm.dir)
	var dir_b := PointUtil.point_to_xz(next.dir)
	# @AI:WHY apex behind a face (or inside the pocket) bends the fillet across the asphalt
	if (point - origin).dot(dir_a) <= CORNER_MIN_GAP:
		return false
	if (point - origin).dot(dir_b) <= CORNER_MIN_GAP:
		return false
	if (point - origin).dot(dir_a) >= node.get_trim(arm.edge_id) - CORNER_MIN_GAP:
		return false
	if (point - origin).dot(dir_b) >= node.get_trim(next.edge_id) - CORNER_MIN_GAP:
		return false
	return true





# @AI:INVARIANT worker path: design rows come from ctx.snap, pick rows leave through sink.guide_points
# @AI:INVARIANT every quad hangs off the arm face frame: trim, arm.dir, half_width; no hull re-derivation
# @AI:WHY right positive: the arm frame measures r to the right of the entering travel, lanes included

# @AI:VAR lane link endpoints: 1 m clearance past the stop line
const DESIGN_FACE_MARGIN := 1.0

# @AI:VAR channelization: 6 m tail clearance, 4 m minimum run, 1 m sampling
const CHANNEL_TAIL_MARGIN := 6.0
const CHANNEL_MIN_AVAIL := 4.0
const CHANNEL_MIN_TAPER := 4.0
const CHANNEL_STEP := 1.0
const CHANNEL_MIN_WIDTH := 0.05
const CHANNEL_MIN_ISLAND := 0.3

# @AI:VAR wait area: remaining depth, inner end clamp
const WAIT_MIN_DEPTH := 1.5
const WAIT_END_MIN := 0.4


# @AI:FN <=road_mesh_junction._build_intersection_surface ; design paint after hull, bands and anchors
func _build_junction_design(nid: int, node: NodeInfo, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, sink: PaintSink) -> void:
	# @AI:WHY junction key: a hull-less merged group collects every member arm under one rep
	var key := _junction_key(nid)
	# @AI:WHY 只排除死胡同: deg-2 过渡段同样需要导向端点做车道变更
	# @AI:WHY grouped dead end: a member merged onto a junction still needs its guide endpoints
	if node.arms.is_empty() or (node.arms.size() < 2 and key == nid):
		return
	var safe: JunctionDesign = _junction_design(key)
	if safe == null:
		safe = JunctionDesign.new()
	collect_guide_points(key, node, sink)
	# @AI:WHY 渠化与待行区只属于真交口: 过渡段只采集端点
	if node.is_junction():
		_build_channelization(node, safe, asphalt, sidewalk, white)
		_build_wait_areas(node, safe, white)


# @AI:FN <=_build_junction_design ; rep of the group this node renders for, plain node keeps its id
# @AI:WHY snapshot first: the worker must not read the live group table mid job
func _junction_key(nid: int) -> int:
	if ctx.snap != null:
		var group_row: JunctionGroup = ctx.snap.junction(nid)
		if group_row != null:
			return group_row.rep
	return nid


# @AI:FN <=_build_junction_design ; frozen row on a worker, live row on the main thread
# @AI:INVARIANT a running job never falls back to the live ctx.graph: the HUD may rewrite it mid-job
func _junction_design(nid: int) -> JunctionDesign:
	if ctx.snap != null:
		return ctx.snap.design(nid)
	if ctx.graph == null:
		return null
	return ctx.graph.get_junction_design(nid)


# @AI:BLOCK tags=junction.design,guide.line,lane.link,manual.override
# @AI:FN <=_build_junction_design ; 登记所有机动车道端点, 不画线: 对接关系只写进 design.guide_overrides
# @AI:WHY margin 1 m: the endpoint starts past the stop line, clear of the zebra band edge
func collect_guide_points(nid: int, node: NodeInfo, sink: PaintSink) -> void:
	var rows: Array = sink.guide_points.get(nid, [])
	for arm in node.arms:
		if arm.absorbed:
			continue
		var edge := ctx.snap_edge(arm.edge_id)
		if edge == null:
			continue
		var centers := JunctionDesignRules.lane_centers(edge)
		if centers.is_empty():
			continue
		var travel := -arm.dir
		for lane_index in edge.lane_group.lanes.size():
			var lane := edge.lane_group.lanes[lane_index]
			if Lane.is_median(lane.kind):
				continue
			var p0 := JunctionDesignRules.arm_point(node, arm, node.get_trim(arm.edge_id) + DESIGN_FACE_MARGIN, JunctionDesignRules.right_offset(arm, centers[lane_index]))
			# @AI:WHY 端点无条件登记: 编辑模式靠这一行拿到小球, in 区分进口(true)与出口(false)
			rows.append({"edge": arm.edge_id, "lane": lane_index, "pos": p0, "dir": travel, "in": JunctionDesignRules.lane_enters(arm, lane)})
	if not rows.is_empty():
		sink.guide_points[nid] = rows


# @AI:BLOCK tags=junction.design,channelization
# @AI:FN <=_build_junction_design ; one right-turn taper, its raised divider and its edge line
# @AI:WHY inside the roadway: everything past the kerb line is already sidewalk, a band there is buried
func _build_channelization(node: NodeInfo, design: JunctionDesign, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder) -> void:
	for arm in node.arms:
		if arm.absorbed or not design.channelization.has(arm.edge_id):
			continue
		var row: Vector4 = design.channelization[arm.edge_id]
		if row.x < 0.5 or row.y <= 0.0:
			continue
		var edge := ctx.snap_edge(arm.edge_id)
		if edge == null:
			continue
		var trim := node.get_trim(arm.edge_id)
		# @AI:WHY chord instead of curve.total: the chord is frozen in ctx.snap, the arc is not
		var avail := ctx.snap_node(edge.a).distance_to(ctx.snap_node(edge.b)) - trim - CHANNEL_TAIL_MARGIN
		if avail < CHANNEL_MIN_AVAIL:
			continue
		var taper := clampf(row.z, CHANNEL_MIN_TAPER, avail)
		var lane_w := row.y
		var island_w := row.w
		var kerb := arm.half_width
		var steps := maxi(int(ceil(taper / CHANNEL_STEP)), 1)
		# @AI:VAR three parallel rails: kerb edge, band inner edge, island inner edge
		var kerb_pts := PackedVector3Array()
		var band_pts := PackedVector3Array()
		var island_pts := PackedVector3Array()
		for step in range(steps + 1):
			var d := taper * float(step) / float(steps)
			var w := 1.0 - d / taper
			var station := trim + d
			kerb_pts.append(JunctionDesignRules.arm_point(node, arm, station, kerb))
			band_pts.append(JunctionDesignRules.arm_point(node, arm, station, kerb - lane_w * w))
			island_pts.append(JunctionDesignRules.arm_point(node, arm, station, kerb - (lane_w + island_w) * w))
		var road_y := ROAD_Y + HULL_LIFT
		for i in range(steps):
			if JunctionDesignRules.rail_gap(kerb_pts, band_pts, i) < CHANNEL_MIN_WIDTH:
				continue
			asphalt.add_quad(
				RoadGeometry.at_height(kerb_pts[i], road_y), RoadGeometry.at_height(kerb_pts[i + 1], road_y),
				RoadGeometry.at_height(band_pts[i + 1], road_y), RoadGeometry.at_height(band_pts[i], road_y), UP)
		if island_w > 0.0:
			for i in range(steps):
				if JunctionDesignRules.rail_gap(band_pts, island_pts, i) < CHANNEL_MIN_ISLAND:
					continue
				_loft_curb_segment(node.pos, sidewalk, band_pts[i], band_pts[i + 1], island_pts[i], island_pts[i + 1], false)
		# @AI:WHY island rail: with no island the band inner edge is the visible border
		MeshRibbon.draw_solid_polyline(white, island_pts, LINE_WIDTH, MARK_Y)


# @AI:BLOCK tags=junction.design,wait.area
# @AI:FN <=_build_junction_design ; one dashed box per enabled arm, inside the junction panel
# @AI:WHY near/far: the box grows from the stop line toward the panel centre, never crosses it
func _build_wait_areas(node: NodeInfo, design: JunctionDesign, white: SurfaceBuilder) -> void:
	for arm in node.arms:
		if arm.absorbed or not design.wait_areas.has(arm.edge_id):
			continue
		var row: Vector3 = design.wait_areas[arm.edge_id]
		var kind := int(round(row.x))
		if kind != JunctionDesign.WaitKind.STRAIGHT and kind != JunctionDesign.WaitKind.LEFT:
			continue
		var edge := ctx.snap_edge(arm.edge_id)
		if edge == null:
			continue
		var span := JunctionDesignRules.wait_span(arm, edge, kind)
		if span.y - span.x <= RoadGeometry.MIN_LENGTH:
			continue
		var trim := node.get_trim(arm.edge_id)
		var near := trim - row.z
		var far := maxf(near - row.y, WAIT_END_MIN)
		if near <= 0.0 or near - far < WAIT_MIN_DEPTH:
			continue
		var shape := MeshMarkingRules.dash_shape(RoadEdge.MarkingForm.DASH_4_6)
		var dash := shape.x
		var period := shape.x + shape.y
		var end_row := PackedVector3Array([
			JunctionDesignRules.arm_point(node, arm, far, span.x), JunctionDesignRules.arm_point(node, arm, far, span.y)])
		MeshRibbon.draw_dashed_polyline(white, end_row, LINE_WIDTH, dash, period, MARK_Y)
		for r in [span.x, span.y]:
			var side := PackedVector3Array([
				JunctionDesignRules.arm_point(node, arm, far, r), JunctionDesignRules.arm_point(node, arm, near, r)])
			MeshRibbon.draw_dashed_polyline(white, side, LINE_WIDTH, dash, period, MARK_Y)


# @AI:VAR layer names of the MeshPaintJob tables: values defined in context/mesh_context.gd only
const LAYER_ASPHALT := MeshContext.LAYER_ASPHALT
const LAYER_SIDEWALK := MeshContext.LAYER_SIDEWALK
const LAYER_WHITE := MeshContext.LAYER_WHITE
const LAYER_YELLOW := MeshContext.LAYER_YELLOW
const LAYER_ORANGE := MeshContext.LAYER_ORANGE
const LAYER_BUS := MeshContext.LAYER_BUS
const LAYER_BIKE := MeshContext.LAYER_BIKE
const LAYER_MEDIAN_GREEN := MeshContext.LAYER_MEDIAN_GREEN
const LAYER_MEDIAN_RAIL := MeshContext.LAYER_MEDIAN_RAIL

# @AI:FN <=job/mesh_dispatch.gd:_run_mesh_task ; one node of a task: hull, curb bands and seam paint
# @AI:INVARIANT writes job.layers and job.sink only: the worker never sees a SectorLayer
func build_node(job: MeshPaintJob, nid: int) -> void:
	var asphalt := job.layer(LAYER_ASPHALT, SurfaceBuilder.ASPHALT_UV_SCALE)
	var sidewalk := job.layer(LAYER_SIDEWALK, SurfaceBuilder.SIDEWALK_UV_SCALE)
	var white := job.layer(LAYER_WHITE, SurfaceBuilder.MARKING_UV_SCALE)
	var yellow := job.layer(LAYER_YELLOW, SurfaceBuilder.MARKING_UV_SCALE)
	var orange := job.layer(LAYER_ORANGE, SurfaceBuilder.MARKING_UV_SCALE)
	# @AI:WHY sidewalk uv scale: joined medians must match the edge strip builders
	var green := job.layer(LAYER_MEDIAN_GREEN, SurfaceBuilder.SIDEWALK_UV_SCALE)
	var rail := job.layer(LAYER_MEDIAN_RAIL, SurfaceBuilder.SIDEWALK_UV_SCALE)
	_build_intersection_surface(nid, job.info, asphalt, sidewalk, white, yellow, orange, green, rail, job.sink)


# @AI:VAR constant aliases: values are defined in the mesh context only
const ROAD_Y := MeshContext.ROAD_Y
