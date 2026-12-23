class_name RoadTopologyBase
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_topology_base|extends=none|deps=road_graph.gd,road_edge.gd,curve_sample.gd,road_geometry.gd,geometry2d_util.gd,point_util.gd,junction_config.gd|callers=road_topology_ops.gd,ramp_probe.gd|risk=4
#@ai:tags=topology,split,dissolve,merge,geom,curve.param,bezier.split,constants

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


# @AI:FN <=dissolve_node ; control offset of the sampled curve at node_id, relative to that end
func _end_ctrl(edge_id: int, node_id: int) -> Vector3:
	var curve: CurveSample = _curve_source.call(edge_id)
	if curve == null:
		return Vector3.ZERO
	if curve.a == node_id:
		return curve.ctrl_a - curve.p0
	return curve.ctrl_b - curve.p3


# @AI:FN <=absorb_short_arms ; arm length the junction body needs, mirrors junction/junction_panel.gd:arm_trim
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


# @AI:FN <=_arm_reach ; outward face dir of one arm at the node, delegated to RoadGeometry
func _arm_outward(node_id: int, edge_id: int) -> Vector3:
	var curve: CurveSample = _curve_source.call(edge_id)
	return RoadGeometry.arm_outward_curve(curve, node_id)


# @AI:BLOCK tags=junction.capture,group.reach,leg.attach,seam.pair,member.guard
# @AI:FN <=main_input.gd:_build_target, main_input.gd:_attach_fresh_node, chain_builder.gd:create_chain ; nearest group body holding the point
# @AI:INVARIANT reach counts the widest arm half width: capture_margin is the tolerance ring around it
# @AI:WHY O(G) is fine: a click runs the capture once, not per frame
func junction_at_point(point: Vector3, height := NAN) -> int:
	var best := -1
	var best_d := INF
	for jid in graph.spatial_groups(point, point, JunctionConfig.capture_margin):
		var group: JunctionGroup = graph.junction_group(int(jid))
		if group == null or group.ramp:
			continue
		if is_finite(height) and absf(graph.get_node_height(group.rep) - height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		var reach := _group_body_reach(int(jid)) + JunctionConfig.capture_margin
		var distance := RoadGeometry.flat_distance(point, group.center)
		if distance <= reach and distance < best_d:
			best_d = distance
			best = int(jid)
	return best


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
	target.marking_colors = source.marking_colors.duplicate()
	target.marking_patterns = source.marking_patterns.duplicate()
	target.bike_setback_left = source.bike_setback_left
	target.bike_setback_right = source.bike_setback_right
	target.prop_override = source.prop_override.copy() if source.prop_override != null else null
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
# @AI:VAR ignore_transition_trim: an auto crossing may split inside a deg-2 transition band and fold its seam after
func _split_params(edge_id: int, point: Vector3, reuse_node: int, guard: float = MIN_SPLIT_OFFSET, ignore_transition_trim := false) -> Dictionary:
	if not graph.edges.has(edge_id):
		return {}
	var edge: RoadEdge = graph.edges[edge_id]
	var curve: CurveSample = _curve_source.call(edge_id)
	if curve == null or curve.points.size() < 2:
		return {}
	if reuse_node != -1:
		if not graph.nodes.has(reuse_node) or edge.has_node(reuse_node) or not graph.node_accepts_kind(reuse_node, edge.kind):
			return {}
		var group := graph.junction_of(reuse_node)
		if group >= 0 and (group == graph.junction_of(edge.a) or group == graph.junction_of(edge.b)):
			return {}
		if graph.edge_between(edge.a, reuse_node) != -1 or graph.edge_between(reuse_node, edge.b) != -1:
			return {}
		point = graph.nodes[reuse_node]
	# @AI:WHY the reach shrinks with the drawn band: trim-heavy junctions leave a narrow strip, and a
	# @AI:WHY total-based reach pushed every crossing into the trim, so wide roads got no auto junction
	var trim_a := _split_trim(edge_id, edge.a, curve.trim_a, ignore_transition_trim)
	var trim_b := _split_trim(edge_id, edge.b, curve.trim_b, ignore_transition_trim)
	var drawn := maxf(curve.total - trim_a - trim_b, 0.0)
	if drawn <= MIN_SEGMENT_LENGTH:
		return {}
	var t := _curve_param(curve, point, ignore_transition_trim)
	if ignore_transition_trim:
		t = RoadGeometry.refine_planar_param(curve, point, t)
	var split_point := RoadGeometry.bezier_point(curve.p0, curve.ctrl_a, curve.ctrl_b, curve.p3, t)
	var reach := minf(guard, drawn * 0.25)
	var s := _arc_at_param(curve, t)
	if s < trim_a + reach or s > curve.total - trim_b - reach:
		return {}
	split_point.y = RoadGeometry.point_at_station(curve, s).y
	return {"curve": curve, "t": t, "point": split_point}


# @AI:FN <=_split_params ; trim that still blocks a split, a deg-2 transition band yields to auto crossings
# @AI:WHY a transition band hides its own centreline: refusing splits left new roads unable to join the seam
func _split_trim(edge_id: int, node_id: int, trim: float, ignore_transition_trim: bool) -> float:
	if not ignore_transition_trim or trim <= 0.001:
		return trim
	if not _is_transition_node(node_id):
		return trim
	var edge: RoadEdge = graph.edges[edge_id]
	return minf(edge.get_slide(node_id == edge.b), trim)


# @AI:FN <=_split_trim, node_hits_on_curve ; deg-2 seam that owns a visible transition band
# @AI:WHY ordinary deg-2 seams stay skipped: their faces meet and a split nearby already connects
func _is_transition_node(node_id: int) -> bool:
	if not graph.nodes.has(node_id) or graph.is_junction_member(node_id) or graph.degree(node_id) != 2:
		return false
	for eid in graph.incident_edges(node_id):
		if not graph.edges.has(eid):
			continue
		var curve: CurveSample = _curve_source.call(eid)
		if curve == null:
			continue
		var trim := curve.trim_a if curve.a == node_id else curve.trim_b
		var edge: RoadEdge = graph.edges[eid]
		var slide := edge.get_slide(node_id == edge.b)
		if trim - slide > 0.001:
			return true
	return false


# @AI:FN <=_split_params ; Bezier t of the nearest point on the sampled polyline
# @AI:WHY params map: samples are NOT uniform in t, so the index fraction alone is wrong
func _curve_param(curve: CurveSample, point: Vector3, planar := false) -> float:
	var count := curve.points.size()
	var best_t := 0.0
	var best_d := INF
	for i in range(count - 1):
		var a := curve.points[i]
		var b := curve.points[i + 1]
		var ab := b - a
		var offset := point - a
		if planar:
			ab.y = 0.0
			offset.y = 0.0
		var length_squared := maxf(ab.length_squared(), MIN_SEGMENT_LENGTH)
		var frac := clampf(offset.dot(ab) / length_squared, 0.0, 1.0)
		var distance := (offset - ab * frac).length_squared()
		if distance < best_d:
			best_d = distance
			best_t = RoadGeometry.param_between(curve, i, frac)
	return best_t


# @AI:FN <=_split_params ; arc length at Bezier t, trims and guards are metres
func _arc_at_param(curve: CurveSample, t: float) -> float:
	return RoadGeometry.station_at_param(curve, t)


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


# @AI:FN <=_collect_crossings ; true when any graph node lies within radius of the point
func _node_near(point: Vector3, radius: float) -> bool:
	for nid in graph.spatial_nodes(point, point, radius):
		if graph.nodes[nid].distance_to(point) <= radius:
			return true
	return false


# @AI:FN <=_inside_body, node_hits_on_leg, node_hits_on_curve ; radius of the junction body centred on a node
# @AI:WHY real trim: the mesh hides the whole arm band, so a leg crossing it must still find the junction
# @AI:INVARIANT the capture radius only counts from degree 3: a seam hides no junction
# @AI:INVARIANT a member reports its group hull: its own physical degree is 1, the body belongs to the group
func body_reach(node_id: int) -> float:
	if not graph.nodes.has(node_id):
		return AUTO_WELD_RADIUS
	var jid := graph.junction_of(node_id)
	if jid >= 0:
		return maxf(AUTO_WELD_RADIUS, _group_body_reach(jid))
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
		var trim := _end_trim(eid, node_id)
		if trim > 0.001:
			reach = maxf(reach, trim + MIN_STUB_SPLIT_OFFSET)
	return reach


# @AI:FN <=body_reach, junction_at_point ; deepest arm face around one group
# @AI:WHY the hull reaches further than the widest half width when roads are wide or skew
func _group_body_reach(jid: int) -> float:
	var group := graph.junction_group(jid)
	if group == null:
		return 0.0
	var reach := _group_arm_half(jid)
	for member in group.members:
		for eid in graph.incident_edges(member):
			if not graph.edges.has(eid):
				continue
			var edge: RoadEdge = graph.edges[eid]
			reach = maxf(reach, edge.width * 0.5)
			var trim := _end_trim(eid, member)
			if trim > 0.001:
				reach = maxf(reach, trim + MIN_STUB_SPLIT_OFFSET)
	return reach


# @AI:FN <=body_reach, _group_body_reach ; mesh trim at one edge end, 0 when the builder has no curve yet
func _end_trim(edge_id: int, node_id: int) -> float:
	var curve: CurveSample = _curve_source.call(edge_id)
	if curve == null:
		return 0.0
	if curve.a == node_id:
		return curve.trim_a
	if curve.b == node_id:
		return curve.trim_b
	return 0.0


# @AI:FN <=_collect_crossings, _collect_curve_crossings ; true when the point sits under a junction body
# @AI:WHY O(N) is fine: crossings run per click, not per frame
# @AI:WHY group check first: members are degree 1, so the per node loop alone would miss a whole junction
func _inside_body(point: Vector3) -> bool:
	if junction_at_point(point) >= 0:
		return true
	for nid in graph.spatial_nodes(point, point, AUTO_WELD_RADIUS):
		if graph.is_junction_member(int(nid)):
			continue
		# @AI:WHY ordinary seams and dead ends have no junction body to replace a crossing;
		# @AI:WHY only an actual junction or transition seam may suppress a split here
		if graph.degree(int(nid)) < 3 and not _is_transition_node(int(nid)):
			continue
		if graph.nodes[nid].distance_to(point) <= body_reach(int(nid)):
			return true
	return false


# @AI:FN <=_collect_crossings, edge_crossing ; XZ proper segment crossing, {} when none
# @AI:SCHEMA seg_hit: t:float (0..1 along a->b) ; u:float (0..1 along c->d)
func _segment_hit(a: Vector3, b: Vector3, c: Vector3, d: Vector3, include_start := false) -> Dictionary:
	var hit := Geometry2DUtil.segment_intersection(
		PointUtil.point_to_xz(a), PointUtil.point_to_xz(b),
		PointUtil.point_to_xz(c), PointUtil.point_to_xz(d),
		PARALLEL_EPS
	)
	if hit.kind != Geometry2DUtil.SegmentHit.Kind.POINT:
		return {}
	# 采样折线使用左闭右开的相邻段，顶点交点归下一段，避免漏报和重复。
	if hit.lambda >= 1.0 or hit.mu >= 1.0:
		return {}
	if not include_start and (hit.lambda <= 0.0 or hit.mu <= 0.0):
		return {}
	return {"t": hit.lambda, "u": hit.mu}


# @AI:FN <=segment_crossings, apply_crossings ; nearest to the leg start first
func _crossing_along_leg_less(x: Dictionary, y: Dictionary) -> bool:
	return float(x["ta"]) < float(y["ta"])


# @AI:FN <=apply_crossings ; ascending position along the crossed edge
func _crossing_along_edge_less(x: Dictionary, y: Dictionary) -> bool:
	return float(x["te"]) < float(y["te"])


# @AI:FN <=main.gd build auto split, split tool, join tool
# @AI:SCHEMA split_result: node:int ; lower:int ; upper:int ; empty on failure
# @AI:VAR reuse_node: caller already owns a node at the crossing (join tool second split)
# @AI:VAR lock_tangents: junction splits pin the seam; plain split keeps deg-2 pass-through
func split_edge(edge_id: int, point: Vector3, reuse_node: int = -1, lock_tangents: bool = true, guard: float = MIN_SPLIT_OFFSET, ignore_transition_trim := false) -> Dictionary:
	var params := _split_params(edge_id, point, reuse_node, guard, ignore_transition_trim)
	if params.is_empty():
		return {}
	return _split_resolved_edge(edge_id, params["curve"], float(params["t"]), params["point"],
		reuse_node, lock_tangents, ignore_transition_trim)


# The parameters come from stations on this curve. Using them directly keeps the cubic
# intact and avoids projecting a cut onto another part of a tight bend.
func subdivide_manual_curve(edge_id: int, params: PackedFloat32Array) -> int:
	var profile: CurveSample = _curve_source.call(edge_id)
	if profile == null:
		return -1
	var tail := edge_id
	var previous := 0.0
	for param in params:
		var edge: RoadEdge = graph.edges[tail]
		var cubic := CurveSample.new()
		cubic.p0 = graph.nodes[edge.a]
		cubic.p3 = graph.nodes[edge.b]
		cubic.ctrl_a = cubic.p0 + edge.ctrl_a
		cubic.ctrl_b = cubic.p3 + edge.ctrl_b
		var local_t := (param - previous) / (1.0 - previous)
		var point := RoadGeometry.bezier_point(cubic.p0, cubic.ctrl_a, cubic.ctrl_b, cubic.p3, local_t)
		point.y = RoadGeometry.point_at_station(profile, _arc_at_param(profile, param)).y
		var cut := _split_resolved_edge(tail, cubic, local_t, point, -1, true, false)
		if cut.is_empty():
			return -1
		tail = int(cut["upper"])
		previous = param
	return tail


func _split_resolved_edge(edge_id: int, curve: CurveSample, t: float, split_point: Vector3,
		reuse_node: int, lock_tangents: bool, ignore_transition_trim: bool) -> Dictionary:
	var edge: RoadEdge = graph.edges[edge_id]
	# @AI:WHY curve sample: a split on a ramp must place the new node on the deck, not the ground
	var elevation := split_point.y
	var node_id := reuse_node
	if node_id == -1:
		node_id = graph.add_node(split_point, elevation)
	else:
		graph.set_node_height(node_id, elevation)
	var lower_id := graph.add_edge(edge.a, node_id, null, edge.lane_group, edge.kind)
	var upper_id := graph.add_edge(node_id, edge.b, null, edge.lane_group, edge.kind)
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
	for pier in edge.bridge_piers:
		if pier <= station:
			lower.bridge_piers.append(pier)
		else:
			upper.bridge_piers.append(pier - station)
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
	if first.kind != second.kind:
		return -1
	var n1 := first.other_node(node_id)
	var n2 := second.other_node(node_id)
	if not graph.nodes.has(n1) or not graph.nodes.has(n2) or n1 == n2:
		return -1
	if graph.edge_between(n1, n2) != -1:
		return -1
	var new_id := graph.add_edge(n1, n2, null, first.lane_group, first.kind)
	if new_id == -1:
		return -1
	var merged: RoadEdge = graph.edges[new_id]
	_inherit(first, merged, true)
	merged.set_end_offset(false, first.get_offset(first.a != n1), first.get_slide(first.a != n1))
	merged.set_end_offset(true, second.get_offset(second.a != n2), second.get_slide(second.a != n2))
	merged.crosswalk_length_a = first.get_crosswalk_length(first.b == n1)
	merged.crosswalk_length_b = second.get_crosswalk_length(second.b == n2)
	merged.vertical_curve_a = first.get_vertical_curve(first.a != n1)
	merged.vertical_curve_b = second.get_vertical_curve(second.a != n2)
	if not first.bridge_piers.is_empty() or not second.bridge_piers.is_empty():
		var length := 0.0
		for id in [first_id, second_id]:
			var part := graph.edges[id]
			var curve: CurveSample = _curve_source.call(id)
			var span := curve.total if curve != null else graph.nodes[part.a].distance_to(graph.nodes[part.b])
			var reverse := part.a != (n1 if id == first_id else node_id)
			for pier in part.bridge_piers:
				merged.bridge_piers.append(length + (span - pier if reverse else pier))
			length += span
		merged.bridge_piers.sort()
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
