class_name MeshNodePaint
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_node_paint|deps=context/mesh_context.gd,context/mesh_job.gd,cache/mesh_node_info_cache.gd,node_info.gd,arm_info.gd,curve_sample.gd,junction_design.gd,junction_hull.gd,junction_config.gd,junction_group.gd,junction/junction_setback.gd,junction/junction_panel.gd,kernel/road_fillet.gd,geometry/road_mesh_geometry.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd|callers=job/mesh_dispatch.gd,job/mesh_pipeline.gd,road_mesh_builder.gd|risk=5
#@ai:tags=node.info,tangent,arm.face,trim,grade,junction,hull,fillet,curb,transition.band,junction.design,guide.line,node.band,small.angle,corner.clip,setback,retreat,ramp,junction.panel
# @AI:INVARIANT node info is the only producer of tangents, trims and face frames for the mesh
# @AI:INVARIANT a worker writes this part only through MeshPaintJob, never a context field
# @AI:CONSTRAINT read from the main thread only: a worker must never touch the prop band cache

# @AI:VAR injected context and the job record: the info scope follows the scope of the running job
var ctx: MeshContext
var job: MeshJob
# @AI:VAR seam paint and seam bands of one transition: marks owns the marking side
var marks: MeshMarks
# @AI:VAR scope reps plus one-hop adjacency of the last collect; scoped band and traffic passes read it
# @AI:INVARIANT never read before a collect ran on this job: paint, decal and delete jobs leave it stale
var last_scope_nodes := PackedInt32Array()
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
	if group == null:
		return false
	# @AI:WHY ramp group: every member renders through the synthetic rep node, no hull panel
	if group.ramp:
		return true
	return group.panel_members.has(nid)


# @AI:BLOCK tags=tangent,node
# @AI:FN <=_collect_node_info first ; only fully-auto matching degree-2 nodes share one travel tangent
# @AI:WHY a shared tangent dragged the neighbour out of shape: manual and banded ends keep their own dir
# @AI:INVARIANT manual and banded seams are stitched by _build_transition instead of forced parallel
func _resolve_node_tangents(scope: PackedInt32Array, full: bool) -> void:
	if full:
		ctx.node_tangent_override.clear()
		ctx.seam_band_nodes.clear()
	for nid in scope:
		ctx.node_tangent_override.erase(nid)
		ctx.seam_band_nodes.erase(nid)
	for nid in scope:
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


# @AI:FN <=collect_node_info ; scope reps, their ring members and the far ends of every ring edge
# @AI:WHY one hop: a moved edge or node only changes the tangent cache of its own ends
# @AI:INVARIANT never walks ctx.graph.nodes: cost follows the junction ring degree, not the network size
func _tangent_scope(scope: PackedInt32Array) -> PackedInt32Array:
	var affected := PackedInt32Array()
	var seen: Dictionary[int, bool] = {}
	for nid in scope:
		if not ctx.graph.nodes.has(nid):
			continue
		if not seen.has(nid):
			seen[nid] = true
			affected.append(nid)
		var ring := _info_ring(nid)
		for member in ring:
			if ctx.graph.nodes.has(member) and not seen.has(member):
				seen[member] = true
				affected.append(member)
		for eid in _ring_edges(ring):
			var edge: RoadEdge = ctx.graph.edges.get(eid)
			if edge == null:
				continue
			if ctx.graph.nodes.has(edge.a) and not seen.has(edge.a):
				seen[edge.a] = true
				affected.append(edge.a)
			if ctx.graph.nodes.has(edge.b) and not seen.has(edge.b):
				seen[edge.b] = true
				affected.append(edge.b)
	return affected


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
	var other_node := ctx.snap_other(eid, nid)
	var chord := RoadGeometry.arm_outward_chord(ctx.snap_node(other_node), ctx.snap_node(nid))
	if chord == Vector3.ZERO:
		return Vector3.FORWARD
	return chord


# @AI:FN <=_sample_edge auto-curve lengths ; degree-2 scaled by neighbour span, clamped
func _handle_length(nid: int, eid: int, chord_len: float) -> float:
	# @AI:WHY banded and endpoint nodes size the handle locally: a neighbour move must not reshape this curve
	if ctx.snap_incident(nid).size() != DEGREE_PASS_THROUGH or ctx.seam_band_nodes.has(nid):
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
	var required_radius := 0.0
	if edge.manual_curve:
		required_radius = edge.width * 0.5 + maxf(edge.sidewalk_left, edge.sidewalk_right) + maxf(absf(edge.offset_a), absf(edge.offset_b))
	# @AI:WHY cache hit: the cubic inputs are identical, so the polyline cannot differ
	var geo: MeshNodeInfoCache.CurveGeo = null
	if use_cache:
		geo = ctx.info_cache.edge_geo.get(eid)
	if geo == null or not geo.matches_planar(a_pos, c1, c2, b_pos, required_radius):
		# @AI:WHY sagitta driven: a 1m connector no longer pays 8 steps, a long bend keeps its arc
		# @AI:WHY endpoint band comes from sample_cubic: junction trim walks samples from the face
		var sampled := RoadSampler.sample_cubic(a_pos, c1, c2, b_pos, CURVE_SAGITTA)
		var effective_a := c1
		var effective_b := c2
		if required_radius > 0.0 and not _manual_sweep_valid(a_pos, c1, c2, b_pos, sampled, required_radius):
			var straight_a := a_pos.lerp(b_pos, 1.0 / 3.0)
			var straight_b := a_pos.lerp(b_pos, 2.0 / 3.0)
			for weight in [0.5, 0.25, 0.0]:
				effective_a = straight_a.lerp(c1, weight)
				effective_b = straight_b.lerp(c2, weight)
				sampled = RoadSampler.sample_cubic(a_pos, effective_a, effective_b, b_pos, CURVE_SAGITTA)
				if _manual_sweep_valid(a_pos, effective_a, effective_b, b_pos, sampled, required_radius):
					break
			if use_cache:
				Log.warn("edge=%d reason=curve_sweep_fold" % eid, "road_mesh_builder", "sample_edge")
		var samples := sampled.points
		geo = MeshNodeInfoCache.CurveGeo.new()
		geo.p0 = a_pos
		geo.ctrl_a = c1
		geo.ctrl_b = c2
		geo.p3 = b_pos
		geo.sweep_radius = required_radius
		geo.effective_a = effective_a
		geo.effective_b = effective_b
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
	apply_profile(eid, edge, geo)
	var curve := CurveSample.new()
	curve.a = a_id
	curve.b = b_id
	curve.p0 = a_pos
	curve.p3 = b_pos
	curve.ctrl_a = geo.effective_a
	curve.ctrl_b = geo.effective_b
	curve.sweep_degraded = geo.effective_a != c1 or geo.effective_b != c2
	var start_dir := geo.effective_a - a_pos if curve.sweep_degraded else start_out
	var end_dir := b_pos - geo.effective_b if curve.sweep_degraded else -end_out
	curve.start_dir = start_dir.normalized() if start_dir.length() >= RoadGeometry.EPS else chord.normalized()
	curve.end_dir = end_dir.normalized() if end_dir.length() >= RoadGeometry.EPS else chord.normalized()
	curve.manual = edge.manual_curve
	curve.half_width = edge.width * 0.5
	curve.points = geo.points
	curve.cum = geo.cum
	curve.params = geo.params
	curve.total = geo.total
	# @AI:VAR corner insets keep arm sidewalk ribbons out of the junction pocket square
	# @AI:WHY guard: an incremental job may carry an edge whose far end was never scoped
	var node_a: NodeInfo = info.get(a_id)
	var node_b: NodeInfo = info.get(b_id)
	if node_a == null or node_b == null:
		return null
	curve.trim_a = node_a.get_trim(eid)
	curve.trim_b = node_b.get_trim(eid)
	curve.inset_left_a = node_a.get_inset_left(eid)
	curve.inset_right_a = node_a.get_inset_right(eid)
	curve.inset_left_b = node_b.get_inset_left(eid)
	curve.inset_right_b = node_b.get_inset_right(eid)
	curve.offset_a = edge.offset_a
	curve.offset_b = edge.offset_b
	return curve


# 试绘与正式网格共用纵断面，平面采样缓存不随标高改变。
func apply_profile(eid: int, edge: RoadEdge, geo: MeshNodeInfoCache.CurveGeo) -> void:
	var span := maxf(geo.total, RoadGeometry.MIN_LENGTH)
	var h_a := ctx.snap_height(edge.a)
	var h_b := ctx.snap_height(edge.b)
	var m_a := RoadMeshGeometry.limit_tangent(_end_grade(eid, edge, edge.a, false, span) * span, h_a, h_b)
	var m_b := RoadMeshGeometry.limit_tangent(_end_grade(eid, edge, edge.b, true, span) * span, h_a, h_b)
	if geo.points.is_empty() or geo.h_a != h_a or geo.h_b != h_b or geo.m_a != m_a or geo.m_b != m_b:
		geo.points = RoadMeshGeometry.apply_elevation(geo.planar, geo.cum, span, h_a, h_b, m_a, m_b)
		geo.h_a = h_a
		geo.h_b = h_b
		geo.m_a = m_a
		geo.m_b = m_b


static func _manual_sweep_valid(a: Vector3, c1: Vector3, c2: Vector3, b: Vector3, sampled: SampledCubic, required_radius: float) -> bool:
	var points := sampled.points
	if RoadSampler.min_radius(points) < required_radius or RoadSampler.has_cusp(a, c1, c2, b) or RoadPolygon.polyline_self_intersects(points):
		return false
	var lateral := RoadGeometry.lateral(RoadGeometry.flat_normalized(c1 - a))
	for i in range(points.size() - 1):
		var next_lateral := RoadGeometry.lateral(RoadGeometry.flat_normalized(a.bezier_derivative(c1, c2, b, sampled.params[i + 1])))
		var step := points[i + 1] - points[i]
		var offset_delta := (next_lateral - lateral) * required_radius
		if step.length_squared() <= absf(step.dot(offset_delta)):
			return false
		lateral = next_lateral
	return true


# @AI:FN <=_sample_edge ; outward slope at one end, blended toward 0 by the ease length
# @AI:WHY deg-2 shares the through grade: both incident edges compute the same value, no kink
# @AI:INVARIANT vertical_curve / span = 1 makes the road leave the node perfectly level
func _end_grade(eid: int, edge: RoadEdge, nid: int, at_b: bool, span: float) -> float:
	var grade := 0.0
	if ctx.snap_incident(nid).size() == DEGREE_PASS_THROUGH:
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
# @AI:WHY shared corners kill the seam: passes 1/1.4/1.5/2 settle trims before any face lands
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
	# @AI:VAR empty scope = full rebuild: first build, node add/remove, or a broken job view
	var scope := _info_scope_reps()
	var full := scope.is_empty()
	if full:
		ctx.info_cache.info.clear()
		scope = _info_all_reps()
	if full:
		last_scope_nodes = scope
	else:
		last_scope_nodes = _tangent_scope(scope)
	_resolve_node_tangents(last_scope_nodes, full)
	_info_rebuild_nodes(scope)
	var info := ctx.info_cache.info
	_info_rebuild_arms(scope)
	# @AI:VAR one curve per rebuilt panel arm; an untouched edge keeps its cached sample
	var curves := _info_scope_curves(scope)
	# @AI:VAR pass 1: raw trims + hull corners; no face is placed yet
	var corners_by_node: Dictionary[int, PackedVector3Array] = {}
	var raw_trim: Dictionary[int, Vector2] = {}
	# @AI:WHY far trim seed: a swept arm keeps its far panel cached, setback reads its budget from the cached trim
	var scope_set: Dictionary[int, bool] = {}
	for nid in scope:
		scope_set[nid] = true
	for nid in scope:
		var seed_node: NodeInfo = info[nid]
		for arm in seed_node.arms:
			var seed_curve: CurveSample = curves.get(arm.edge_id)
			if seed_curve == null:
				continue
			var far_nid := seed_curve.b if arm.at_a else seed_curve.a
			var far_rep := render_owner(far_nid)
			if far_rep == nid or scope_set.has(far_rep):
				continue
			var far_owner: NodeInfo = info.get(far_rep)
			if far_owner == null:
				continue
			var far_trim := far_owner.get_trim(arm.edge_id)
			var seed_pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
			if arm.at_a:
				seed_pair.y = far_trim
			else:
				seed_pair.x = far_trim
			raw_trim[arm.edge_id] = seed_pair
	for nid in scope:
		var node: NodeInfo = info[nid]
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve != null and curve.sweep_degraded:
				arm.dir = curve.start_dir if arm.at_a else -curve.end_dir
		node.arms.sort_custom(RoadMeshGeometry.arm_angle_less)
		# @AI:VAR deg-2 mismatch splits the vertex: both faces + a transition band
		if node.arms.size() == DEGREE_PASS_THROUGH:
			node.transition_length = RoadMeshGeometry.transition_length(ctx, nid, node, curves)
		var corners: PackedVector3Array = []
		if node.ramp:
			continue
		if node.is_junction():
			corners = JunctionPanel.corners(node)
			var is_split := _junction_split(node)
			# @AI:WHY before the trim pass: a nose apex must not stretch the cut of its arms
			JunctionPanel.drop_nose_corners(node, corners, is_split)
			corners_by_node[nid] = corners
		# @AI:VAR group cut budget d_max + 0.5 * max_width: one ring cut keeps the group hull convex
		var clip := JunctionPanel.group_clip(node, corners) if node.junction else INF
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				continue
			# @AI:VAR slide pulls the end face back; normalised to this arm end
			var slide := ctx.graph.edges[arm.edge_id].get_slide(not arm.at_a)
			var trim := 0.0
			if node.is_junction():
				# @AI:WHY own apexes: a group arm is cut to its two miters, not to the ring maximum
				if node.junction:
					trim = minf(JunctionPanel.arm_trim_own(node, corners, arm, curve), clip)
				else:
					trim = minf(JunctionPanel.arm_trim(node, corners, arm, curve), clip)
			elif node.transition_length > 0.0:
				trim = node.transition_length * 0.5
			trim += slide
			var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
			if arm.at_a:
				pair.x = trim
			else:
				pair.y = trim
			raw_trim[arm.edge_id] = pair
	# @AI:VAR pass 1.4: adaptive setback, a narrow pair retreats before its faces cross
	for nid in scope:
		# @AI:WHY ramp ports come from RampPlan, never from adaptive setback
		if info[nid].ramp:
			continue
		JunctionSetback.apply(ctx.graph, info[nid], raw_trim, curves)
	# 先求相邻普通交口实际需要的退距，剩余长度才可分配给变速车道。
	for nid in scope:
		var node: NodeInfo = info[nid]
		if not node.ramp:
			continue
		node.ramp_plan = RampPlan.build(ctx, nid, node, curves, raw_trim)
		if node.ramp_plan != null:
			for arm in node.arms:
				var plan_trim := node.ramp_plan.trim_for(arm.edge_id)
				var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
				if arm.at_a:
					pair.x = plan_trim
				else:
					pair.y = plan_trim
				raw_trim[arm.edge_id] = pair
	# @AI:VAR pass 1.5: too-short edge -> junction ends absorb ; clamping alone notched every neighbor
	for nid in scope:
		var short_node: NodeInfo = info[nid]
		if short_node.ramp:
			continue
		if not short_node.is_junction():
			continue
		for short_arm in short_node.arms:
			var short_curve: CurveSample = curves.get(short_arm.edge_id)
			if short_curve == null:
				continue
			var short_pair: Vector2 = raw_trim.get(short_arm.edge_id, Vector2.ZERO)
			# @AI:WHY tolerance: x + (cap - x) can round one ulp past the budget and absorb the arm
			if short_pair.x + short_pair.y > short_curve.total - MIN_MID_SEGMENT + CORNER_MIN_GAP:
				short_arm.absorbed = true
	# @AI:VAR pass 2: drawable trims, clamped per end, then scaled to the pair budget
	for nid in scope:
		var node: NodeInfo = info[nid]
		# @AI:WHY junction ratio: pass 1.4 solves every deg>=3 node with JunctionConfig.max_trim_ratio
		var ratio := JunctionConfig.max_trim_ratio if (node.junction or node.is_junction()) else TRIM_MAX_RATIO
		for arm in node.arms:
			var curve: CurveSample = curves.get(arm.edge_id)
			if curve == null:
				node.trim[arm.edge_id] = 0.0
				continue
			var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
			var trim := pair.x if arm.at_a else pair.y
			# @AI:WHY ramp: plan trims are exact port stations, the junction ratio clamp must not shrink them
			if node.ramp:
				node.trim[arm.edge_id] = maxf(trim, 0.0)
			else:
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
		if sum <= budget + CORNER_MIN_GAP or sum <= 0.0:
			continue
		# @AI:WHY ramp port trim is fixed: shrink only the ordinary far end to fit the budget
		if node_a.ramp or node_b.ramp:
			var other_node := node_b if node_a.ramp else node_a
			var ramp_trim := node_a.get_trim(eid) if node_a.ramp else node_b.get_trim(eid)
			var allowance := maxf(budget - ramp_trim, 0.0)
			if other_node.get_trim(eid) > allowance:
				other_node.trim[eid] = allowance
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
		# @AI:WHY ramp: synthetic node paints a RampPlan grid, no hull loop
		if node.ramp:
			continue
		node.hull = JunctionPanel.build_loop(node, corners_by_node.get(nid, PackedVector3Array()), _junction_split(node), ctx.graph.relaxed_build)
	ctx.info_cache.dirty = false
	return info


# @AI:FN <=collect_node_info pass 1, pass 3 ; true when the group joins or forks arms instead of crossing them
# @AI:WHY passed to JunctionPanel as split: the panel module holds no graph access
func _junction_split(node: NodeInfo) -> bool:
	if ctx.graph == null or node.group == -1:
		return false
	var group: JunctionGroup = ctx.graph.junction_group(ctx.graph.junction_of(node.group))
	return group != null and group.kind != JunctionGroup.Kind.INTERSECTION


# @AI:FN <=_collect_node_info ; panels to rebuild this job, empty = full rebuild
# @AI:INVARIANT same scope as the mesh job: a panel whose part is not re-meshed keeps its old info
# @AI:WHY not global: one drag used to rebuild 64 panels and 36 junction hulls for 2..4 moved edges
# @AI:WHY no count guard: a new node is created by _info_rebuild_nodes, a whole pass wasted the win
func _info_scope_reps() -> PackedInt32Array:
	# @AI:WHY phase guard: a getter outside COLLECT holds the previous job scope, only a full pass is safe
	if job.phase != MeshJob.RebuildPhase.COLLECT or job.all:
		return PackedInt32Array()
	var seeds := PackedInt32Array()
	seeds.append_array(job.nodes)
	seeds.append_array(job.face_nodes)
	# @AI:WHY no edge endpoint sweep: graph face marks own every reshaped panel, swept arms read cached far trims
	if seeds.is_empty() and not job.edges.is_empty():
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
		if not reps.has(rep):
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
	if group == null:
		return ctx.info_cache.info[rep]
	if group.ramp:
		# @AI:WHY ramp synthetic node: sits on the main split member (rep), arms span both members
		if not ctx.graph.nodes.has(rep):
			return ctx.info_cache.info[rep]
		var ramp_node := NodeInfo.new(ctx.graph.nodes[rep], ctx.graph.get_node_height(rep))
		ramp_node.group = rep
		ramp_node.junction = true
		ramp_node.ramp = true
		return ramp_node
	if not group.has_panel() or not group.panel_members.has(rep):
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
		if group != null:
			# @AI:WHY ramp: arms live on both group members and collapse into the synthetic rep
			if group.ramp:
				return group.members
			if group.has_panel() and group.panel_members.has(nid):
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
			# 单独验证编辑时没有已发布缓存。相邻匝道可共用一条臂，
			# 即使另一端在重建范围之外，采样仍需两端标高。
			var edge: RoadEdge = ctx.graph.edges.get(arm.edge_id)
			if edge == null:
				continue
			for end: int in [edge.a, edge.b]:
				if not ctx.info_cache.info.has(end):
					ctx.info_cache.info[end] = NodeInfo.new(ctx.graph.nodes[end], ctx.graph.get_node_height(end))
			curves[arm.edge_id] = sample_edge(arm.edge_id, ctx.info_cache.info)
	return curves


# @AI:FN <=_collect_node_info trim budget ; the info entry that carries this end's trim
func _trim_owner(info: Dictionary[int, NodeInfo], nid: int) -> NodeInfo:
	return info.get(render_owner(nid))


# @AI:VAR node prop bands: flat pairs [inner0, outer0, inner1, outer1, ...] of every node
# @AI:SCHEMA node_prop_band_map: nid:int -> Array[PackedVector3Array] ; inner = curb, outer = walk rim
# @AI:INVARIANT full build clears in _begin_rebuild; scoped jobs rewrite only last_scope_nodes on finish
# @AI:CONSTRAINT read from the main thread only: a worker must never touch this cache
var node_prop_band_map: Dictionary[int, Array] = {}


# @AI:BLOCK tags=junction,surface,curb
# @AI:FN <=rebuild per node ; deg>=3 one panel loop, deg-2 mismatch one curved seam band
# @AI:WHY deg<3 without mismatch returns early: arms already cover the node
# @AI:FN <=road_mesh_builder._task_node ; worker thread: writes only into sink and the passed builders
# @AI:INVARIANT pickup caches go to sink: a worker must not touch the builder's ctx.paint_anchors
func _build_intersection_surface(nid: int, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, green: SurfaceBuilder, rail: SurfaceBuilder, paint: MeshPaintJob) -> void:
	var node: NodeInfo = paint.info[nid]
	var sink := paint.sink
	if is_sidewalk_node(node):
		if node.transition_length > 0.0:
			_build_transition(nid, node, asphalt, sidewalk, white, yellow, orange, green, rail, sink, true)
		elif node.is_junction():
			MeshRibbon.fill_loop(node.hull, ROAD_Y + node.elev, sidewalk, _hull_lift(node))
		return
	# @AI:WHY ramp: patch replaces hull, corner bands, transition, junction design and anchor caches
	if node.ramp:
		if node.ramp_plan != null:
			RampPaint.build(ctx, node.ramp_plan, asphalt, sidewalk, white, yellow, orange, green, rail, marks.edge_paint)
		return
	# @AI:WHY merged rep: 重建 rep 时补齐全部成员端面的顶点与导向端点, 否则成员交互器会随 rep 重浇丢失
	if _is_merged_rep(nid):
		_collect_merged_faces(nid, paint.info, sink)
	if node.transition_length > 0.0:
		_build_transition(nid, node, asphalt, sidewalk, white, yellow, orange, green, rail, sink)
		# @AI:WHY 过渡段也采集导向端点: 车道变更连线靠 guide_points 拿到小球
		_build_junction_design(nid, node, asphalt, sidewalk, white, paint)
		return
	if not node.is_junction():
		# @AI:WHY 普通 deg-2 接缝没有过渡带, 但仍需导向端点, 否则默认/手动对接无法画线
		# @AI:WHY deg-1: a dead end merged onto a junction still needs its guide endpoints, plain ones return
		if node.arms.size() <= DEGREE_PASS_THROUGH:
			# @AI:WHY 并入成员: 没有 hull 也要有端面标线顶点, 否则设置标线拿不到交互器
			if _is_merged_face(nid):
				marks.cache_junction_anchors(nid, node, sink)
			_build_junction_design(nid, node, asphalt, sidewalk, white, paint)
		return
	# @AI:INVARIANT one triangulate call covers asphalt + fillets: no sub-patch seams
	MeshRibbon.fill_loop(node.hull, ROAD_Y + node.elev, asphalt, _hull_lift(node))
	_build_corner_bands(node, sidewalk)
	marks.cache_junction_anchors(nid, node, sink)
	# @AI:WHY last: design paint sits above the hull, corner bands and pick caches
	_build_junction_design(nid, node, asphalt, sidewalk, white, paint)


# @AI:FN <=_build_intersection_surface ; rep of a group that owns at least one self rendered member
# @AI:WHY snapshot only: a worker must not read the live group table
func is_sidewalk_node(node: NodeInfo) -> bool:
	if node.arms.is_empty():
		return false
	var edge := ctx.snap_edge(node.arms[0].edge_id)
	return edge != null and edge.is_sidewalk()


func _is_merged_rep(nid: int) -> bool:
	if ctx.snap == null:
		return false
	var group_row: JunctionGroup = ctx.snap.junction(nid)
	if group_row == null or group_row.rep != nid or group_row.ramp:
		return false
	return group_row.members.size() != group_row.panel_members.size()


# @AI:FN <=_build_intersection_surface ; true when this node renders itself beside a hull
func _is_merged_face(nid: int) -> bool:
	if ctx.snap == null:
		return false
	var group_row: JunctionGroup = ctx.snap.junction(nid)
	return group_row != null and not group_row.ramp and not group_row.panel_members.has(nid)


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
	result.resize(node.hull_y.size())
	for i in node.hull_y.size():
		result[i] = node.hull_y[i] + ROAD_Y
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
		_build_corner_band(sidewalk, inner, outer)


func _build_corner_band(sidewalk: SurfaceBuilder, inner: PackedVector3Array, outer: PackedVector3Array) -> void:
	var outline := MeshRibbon.sidewalk_outline(inner, outer)
	if outline.size() < 3:
		return
	var polygon := PackedVector2Array()
	for point in outline:
		polygon.append(PointUtil.point_to_xz(point))
	var indices := RoadPolygon.triangulate(polygon)
	if indices.is_empty():
		# 标记沿轮廓的出边，两个道路端面保持开放。
		var walls := PackedByteArray()
		walls.resize(outline.size())
		walls.fill(1)
		if inner[-1].distance_to(outer[-1]) > RoadGeometry.EPS:
			walls[inner.size() - 1] = 0
		if inner[0].distance_to(outer[0]) > RoadGeometry.EPS:
			walls[-1] = 0
		_fill_crossed_band(sidewalk, outline, polygon, walls, {})
		return
	_fill_band_faces(sidewalk, outline, indices)
	var winding := signf(RoadPolygon.signed_area(polygon))
	if is_zero_approx(winding):
		winding = -1.0
	for i in range(inner.size() - 1):
		var inner_dir := RoadGeometry.flat_normalized(inner[i + 1] - inner[i])
		var outer_dir := RoadGeometry.flat_normalized(outer[i + 1] - outer[i])
		if not inner_dir.is_zero_approx():
			sidewalk.add_wall(inner[i], inner[i + 1], CURB_HEIGHT, RoadGeometry.lateral(inner_dir) * -winding)
		if not outer_dir.is_zero_approx():
			sidewalk.add_wall(outer[i], outer[i + 1], CURB_HEIGHT, RoadGeometry.lateral(outer_dir) * winding)


func _fill_band_faces(sidewalk: SurfaceBuilder, outline: PackedVector3Array, indices: PackedInt32Array, base := PackedVector3Array()) -> void:
	if base.is_empty():
		base = outline
	for i in range(0, indices.size(), 3):
		var a := outline[indices[i]]
		var b := outline[indices[i + 1]]
		var c := outline[indices[i + 2]]
		sidewalk.add_tri(RoadGeometry.at_height(a, CURB_HEIGHT), RoadGeometry.at_height(b, CURB_HEIGHT), RoadGeometry.at_height(c, CURB_HEIGHT), UP)
		sidewalk.add_tri(RoadGeometry.at_height(base[indices[i]], BAND_BOTTOM),
			RoadGeometry.at_height(base[indices[i + 1]], BAND_BOTTOM),
			RoadGeometry.at_height(base[indices[i + 2]], BAND_BOTTOM), Vector3.DOWN)


# 在交点拆成独立扇面。每次两条子环都更短，保留交点两侧的面积和原端面。
func _fill_crossed_band(sidewalk: SurfaceBuilder, outline: PackedVector3Array, polygon: PackedVector2Array, walls: PackedByteArray, crossings: Dictionary) -> void:
	var count := polygon.size()
	var hit := Geometry2DUtil.SegmentHit.new()
	for i in count:
		for j in range(i + 2, count):
			var after := (j + 1) % count
			if after == i or not Geometry2DUtil.segment_intersection_into(polygon[i], polygon[i + 1], polygon[j], polygon[after], hit):
				continue
			var y_a := lerpf(outline[i].y, outline[i + 1].y, hit.lambda)
			var y_b := lerpf(outline[j].y, outline[after].y, hit.mu)
			var crossing := Vector3(hit.point.x, (y_a + y_b) * 0.5, hit.point.y)
			crossings[crossing] = true
			for span: Vector2i in [Vector2i(i + 1, j), Vector2i(j + 1, i + count)]:
				var part := PackedVector3Array([crossing])
				var flat := PackedVector2Array([hit.point])
				var sides := PackedByteArray([walls[span.x - 1]])
				for k in range(span.x, span.y + 1):
					if polygon[k % count].distance_to(hit.point) > MeshQuality.WELD_TOL:
						part.append(outline[k % count])
						flat.append(polygon[k % count])
						sides.append(walls[k % count])
					elif part.size() == 1:
						sides[0] = walls[k % count]
				if part.size() < 3:
					continue
				var triangles := RoadPolygon.triangulate(flat)
				if triangles.is_empty():
					_fill_crossed_band(sidewalk, part, flat, sides, crossings)
				else:
					_build_split_sector(sidewalk, part, flat, triangles, sides, crossings)
			return


# 每瓣按自己的绕序铺墙。交点处顶面精确相接，墙脚沿各瓣角平分线内收，避免四面共用一条竖边。
func _build_split_sector(sidewalk: SurfaceBuilder, part: PackedVector3Array, flat: PackedVector2Array, triangles: PackedInt32Array, walls: PackedByteArray, crossings: Dictionary) -> void:
	var base := part.duplicate()
	var count := part.size()
	var winding := signf(RoadPolygon.signed_area(flat))
	for i in count:
		if not crossings.has(part[i]):
			continue
		var before := flat[i - 1] - flat[i]
		var after := flat[(i + 1) % count] - flat[i]
		var bisector := (before.normalized() + after.normalized()).normalized()
		var inset := minf(2.0 * MeshQuality.WELD_TOL, 0.25 * minf(before.length(), after.length()))
		base[i] += Vector3(bisector.x, 0.0, bisector.y) * inset
	_fill_band_faces(sidewalk, part, triangles, base)
	for i in count:
		if walls[i] == 0:
			continue
		var j := (i + 1) % count
		var normal := RoadGeometry.lateral(RoadGeometry.flat_normalized(part[j] - part[i])) * -winding
		var u := part[i].distance_to(part[j]) / sidewalk.uv_scale
		var v := (CURB_HEIGHT - BAND_BOTTOM) / sidewalk.uv_scale
		sidewalk.add_band_quad(RoadGeometry.at_height(base[i], BAND_BOTTOM), RoadGeometry.at_height(base[j], BAND_BOTTOM),
			RoadGeometry.at_height(part[j], CURB_HEIGHT), RoadGeometry.at_height(part[i], CURB_HEIGHT), normal,
			Vector2.ZERO, Vector2(u, 0), Vector2(u, v), Vector2(0, v))


# @AI:BLOCK tags=transition,hermite,band
# @AI:FN <=_build_intersection_surface deg-2 path ; curved seam between mismatched arm faces
# @AI:INVARIANT boundary endpoints == arm face points ; asphalt/sidewalk stay seamless
# @AI:WHY Hermite + real face tangents: a linear smoothstep band kinks at both faces
# @AI:WHY band sides mirror: start left = arm right, end left = arm left
# @AI:HAZARD every face/attribute mismatch now draws a band: widths alone no longer skip
func _build_transition(nid: int, node: NodeInfo, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, green: SurfaceBuilder, rail: SurfaceBuilder, sink: PaintSink, sidewalk_only := false) -> void:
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
	var y := ROAD_Y
	var surface := sidewalk if sidewalk_only else asphalt
	for i in segments:
		surface.add_quad(
			RoadGeometry.at_height(left_points[i], y), RoadGeometry.at_height(left_points[i + 1], y),
			RoadGeometry.at_height(right_points[i + 1], y), RoadGeometry.at_height(right_points[i], y), UP)
	if sidewalk_only:
		return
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
		_loft_curb_segment(pos, sidewalk, inner[i], inner[i + 1], outer[i], outer[i + 1])


# @AI:FN <=_transition_band ; one curb segment: top band and walls
func _loft_curb_segment(pos: Vector3, sidewalk: SurfaceBuilder, p0: Vector3, p1: Vector3, q0: Vector3, q1: Vector3) -> void:
	var inner_span := p0.distance_to(p1)
	var outer_span := q0.distance_to(q1)
	if inner_span < MIN_CAP_LENGTH and outer_span < MIN_CAP_LENGTH:
		return
	sidewalk.add_quad(
		RoadGeometry.at_height(p0, CURB_HEIGHT), RoadGeometry.at_height(p1, CURB_HEIGHT),
		RoadGeometry.at_height(q1, CURB_HEIGHT), RoadGeometry.at_height(q0, CURB_HEIGHT), UP)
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
func build_node_prop_band_cache(job_info: Dictionary[int, NodeInfo], full: bool) -> void:
	if ctx.graph == null:
		return
	if full:
		node_prop_band_map.clear()
		for nid in job_info:
			_cache_node_band(job_info, int(nid))
		return
	for nid in last_scope_nodes:
		_cache_node_band(job_info, nid)


# @AI:FN <=build_node_prop_band_cache ; rewrite one node entry, drop it when no band remains
func _cache_node_band(job_info: Dictionary[int, NodeInfo], nid: int) -> void:
	var node: NodeInfo = job_info.get(nid)
	if node == null:
		node_prop_band_map.erase(nid)
		return
	var bands := _node_band_pairs(node)
	if bands.is_empty():
		node_prop_band_map.erase(nid)
		return
	node_prop_band_map[nid] = bands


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

const JunctionPath = preload("res://scripts/core/road/junction_lane_path.gd")


# @AI:FN <=road_mesh_junction._build_intersection_surface ; design paint after hull, bands and anchors
func _build_junction_design(nid: int, node: NodeInfo, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, paint: MeshPaintJob) -> void:
	# @AI:WHY junction key: a hull-less merged group collects every member arm under one rep
	var key := _junction_key(nid)
	# @AI:WHY 只排除死胡同: deg-2 过渡段同样需要导向端点做车道变更
	# @AI:WHY grouped dead end: a member merged onto a junction still needs its guide endpoints
	if node.arms.is_empty() or (node.arms.size() < 2 and key == nid):
		return
	var safe: JunctionDesign = _junction_design(key)
	if safe == null:
		safe = JunctionDesign.new()
	collect_guide_points(key, node, paint.sink)
	# @AI:WHY 渠化与待行区只属于真交口: 过渡段只采集端点
	if node.is_junction():
		_build_channelization(node, safe, asphalt, sidewalk, white)
		_build_wait_areas(node, safe, white, paint)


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
				_loft_curb_segment(node.pos, sidewalk, band_pts[i], band_pts[i + 1], island_pts[i], island_pts[i + 1])
		# @AI:WHY island rail: with no island the band inner edge is the visible border
		MeshRibbon.draw_solid_polyline(white, island_pts, LINE_WIDTH, MARK_Y)


# @AI:BLOCK tags=junction.design,wait.area
func _build_wait_areas(node: NodeInfo, design: JunctionDesign, white: SurfaceBuilder, paint: MeshPaintJob) -> void:
	if design.wait_areas.is_empty():
		return
	var entries: Array[JunctionPath.End] = []
	var exits: Array[JunctionPath.End] = []
	for arm in node.arms:
		if arm.absorbed:
			continue
		var edge := ctx.snap_edge(arm.edge_id)
		var curve := ctx.snap_curve(arm.edge_id)
		if edge != null and curve != null:
			JunctionDesignRules.collect_wait_ends(arm, edge, curve, design, entries, exits)
	for source in entries:
		var path := JunctionPath.build(source, exits, design)
		if path != null:
			_draw_wait_area(path, source.width, white, paint)


# 标线与车辆都在相同的弧长处取点，横向停车线垂直于局部行驶方向。
func _draw_wait_area(path: JunctionPath.Wait, width: float, white: SurfaceBuilder, paint: MeshPaintJob) -> void:
	var half := width * 0.5 - LINE_WIDTH
	var stop := path.pose_at(path.stop)
	var right := stop.basis.z * half
	MeshRibbon.marking_quad(white, stop.origin - right, stop.origin + right, MeshContext.STOP_LINE_WIDTH, MARK_Y)
	var shape := MeshMarkingRules.dash_shape(RoadEdge.MarkingForm.DASH_1_1)
	var rail_end := path.stop - MeshContext.STOP_LINE_WIDTH * 0.5
	for side in [-half, half]:
		var points := PackedVector3Array()
		for i in path.points.size():
			if path.cum[i] >= rail_end:
				break
			points.append(path.points[i] + RoadGeometry.lateral(path.headings[i]).normalized() * side)
		var end := path.pose_at(rail_end)
		points.append(end.origin + end.basis.z * side)
		MeshRibbon.draw_dashed_polyline(white, points, LINE_WIDTH, shape.x, shape.x + shape.y, MARK_Y)
	_draw_wait_arrow(path, half - LINE_WIDTH * 0.5, paint)


func _draw_wait_arrow(path: JunctionPath.Wait, available_half_width: float, paint: MeshPaintJob) -> void:
	var layer := MeshContext.LAYER_WAIT_ARROW_LEFT if path.kind == JunctionDesign.WaitKind.LEFT else MeshContext.LAYER_WAIT_ARROW_STRAIGHT
	var aspect: float = ctx.wait_arrow_aspects.get(layer, 0.0)
	if aspect <= 0.0 or available_half_width <= RoadGeometry.EPS:
		return
	var length := minf(MeshContext.WAIT_ARROW_MAX_LENGTH, path.stop * 0.5)
	length = minf(length, available_half_width * 2.0 / aspect)
	var half_span := length * aspect * 0.5
	var start := (path.stop - length) * 0.5
	var surface: SurfaceBuilder = paint.layers.get(layer)
	if surface == null:
		surface = paint.layer(layer, SurfaceBuilder.MARKING_UV_SCALE)
	var segments := ceili(length / JunctionPath.SAMPLE_STEP)
	var lift := MARK_Y + MeshContext.ARROW_STICKER_LIFT
	var tail := path.pose_at(start)
	var v0 := 1.0
	for segment in range(1, segments + 1):
		var along := float(segment) / segments
		var tip := path.pose_at(start + length * along)
		var v1 := 1.0 - along
		var tail_center := RoadGeometry.at_height(tail.origin, lift)
		var tip_center := RoadGeometry.at_height(tip.origin, lift)
		var tail_right := tail.basis.z * half_span
		var tip_right := tip.basis.z * half_span
		surface.add_band_quad(
			tail_center - tail_right, tip_center - tip_right, tip_center + tip_right, tail_center + tail_right, UP,
			Vector2(0.0, v0), Vector2(0.0, v1), Vector2(1.0, v1), Vector2(1.0, v0))
		tail = tip
		v0 = v1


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
func build_node(paint: MeshPaintJob, nid: int) -> void:
	var asphalt := paint.layer(LAYER_ASPHALT, SurfaceBuilder.ASPHALT_UV_SCALE)
	var sidewalk := paint.layer(LAYER_SIDEWALK, SurfaceBuilder.SIDEWALK_UV_SCALE)
	var white := paint.layer(LAYER_WHITE, SurfaceBuilder.MARKING_UV_SCALE)
	var yellow := paint.layer(LAYER_YELLOW, SurfaceBuilder.MARKING_UV_SCALE)
	var orange := paint.layer(LAYER_ORANGE, SurfaceBuilder.MARKING_UV_SCALE)
	# @AI:WHY sidewalk uv scale: joined medians must match the edge strip builders
	var green := paint.layer(LAYER_MEDIAN_GREEN, SurfaceBuilder.SIDEWALK_UV_SCALE)
	var rail := paint.layer(LAYER_MEDIAN_RAIL, SurfaceBuilder.SIDEWALK_UV_SCALE)
	_build_intersection_surface(nid, asphalt, sidewalk, white, yellow, orange, green, rail, paint)


# @AI:VAR constant aliases: values are defined in the mesh context only
const ROAD_Y := MeshContext.ROAD_Y
