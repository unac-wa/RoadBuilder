class_name RoadMeshJunction
extends RoadMeshCustomPaint

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_junction|extends=road_mesh_custom_paint.gd|deps=road_mesh_custom_paint.gd,side_face.gd,arm_info.gd,node_info.gd,surface_builder.gd,junction_design.gd,junction_hull.gd,junction_config.gd,junction_group.gd,math_util.gd,point_util.gd,geometry/mesh_ribbon.gd|next=junction/road_mesh_junction_design.gd|risk=5
#@ai:tags=junction,transition.band,corners,fillet,curb,hermite,trim,arm.face,junction.prop,node.band,sidewalk.band,prop.band,junction.design,hull,nose,large.angle

# @AI:VAR node prop bands: flat pairs [inner0, outer0, inner1, outer1, ...] of every node
# @AI:SCHEMA _node_prop_band_map: nid:int -> Array[PackedVector3Array] ; inner = curb, outer = walk rim
# @AI:INVARIANT cleared in _begin_rebuild, refilled on the main thread by _finish_rebuild
# @AI:CONSTRAINT read from the main thread only: a worker must never touch this cache
var _node_prop_band_map: Dictionary[int, Array] = {}

# @AI:VAR nose opening: a merge or diverge group grows a nose from this face wedge angle
# @AI:WHY lower than the config threshold: a ramp mouth is a narrow wedge, its faces are wide open
const NOSE_SPLIT_WEDGE_DEG := 90.0



# @AI:BLOCK tags=junction,surface,curb
# @AI:FN <=rebuild per node ; deg>=3 one panel loop, deg-2 mismatch one curved seam band
# @AI:WHY deg<3 without mismatch returns early: arms already cover the node
# @AI:FN <=road_mesh_builder._task_node ; worker thread: writes only into sink and the passed builders
# @AI:INVARIANT pickup caches go to sink: a worker must not touch the builder's _paint_anchors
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
				_cache_junction_anchors(nid, node, sink)
			_build_junction_design(nid, node, asphalt, sidewalk, white, yellow, sink)
		return
	#@!begin critical (reason=hull_y_must_beat_arm_jitter)
	# @AI:INVARIANT one triangulate call covers asphalt + fillets: no sub-patch seams
	MeshRibbon.fill_loop(node.hull, ROAD_Y + HULL_LIFT + node.elev, asphalt, _hull_lift(node))
	#@!end critical
	_build_corner_bands(node, sidewalk)
	_cache_junction_anchors(nid, node, sink)
	# @AI:WHY last: design paint sits above the hull, corner bands and pick caches
	_build_junction_design(nid, node, asphalt, sidewalk, white, yellow, sink)


# @AI:FN <=_build_intersection_surface ; rep of a group that owns at least one self rendered member
# @AI:WHY snapshot only: a worker must not read the live group table
func _is_merged_rep(nid: int) -> bool:
	if snap == null:
		return false
	var group_row: JunctionGroup = snap.junction(nid)
	if group_row == null or group_row.rep != nid:
		return false
	return group_row.members.size() != group_row.panel_members.size()


# @AI:FN <=_build_intersection_surface ; true when this node renders itself beside a hull
func _is_merged_face(nid: int) -> bool:
	if snap == null:
		return false
	var group_row: JunctionGroup = snap.junction(nid)
	return group_row != null and not group_row.panel_members.has(nid)


# @AI:FN <=_build_intersection_surface ; rep task refills every member face pick cache
# @AI:WHY one task owns the caches: rep 单独重浇时只写回自己, 成员端面顶点会整批消失
# @AI:WHY no guide rows and no design paint here: 导向行由 builder 主线程刷新统一补齐,
# @AI:WHY 成员标线由它自己的任务绘制, rep 任务里重画会与成员网格叠面 (基类也调不到子类函数)
func _collect_merged_faces(rep: int, info: Dictionary[int, NodeInfo], sink: PaintSink) -> void:
	var group_row: JunctionGroup = snap.junction(rep)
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
			_cache_junction_anchors(member, member_node, sink)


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
	_build_transition_markings(nid, start_arm, end_arm, left_points, right_points, white, yellow, orange, sink)
	# @AI:WHY per node switch: the inspector toggle hides the joined medians of this seam
	_build_transition_median(nid, start_arm, end_arm, left_points, right_points, green, rail)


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
func get_node_prop_band_map() -> Dictionary[int, Array]:
	return _node_prop_band_map


# @AI:FN <=road_mesh_builder._finish_rebuild ; refill the cache from the settled node info
# @AI:WHY caller passes the info: _collect_node_info lives in road_mesh_builder.gd, never in this base
func _build_node_prop_band_cache(job_info: Dictionary[int, NodeInfo]) -> void:
	_node_prop_band_map.clear()
	if graph == null:
		return
	for nid in job_info:
		var bands := _node_band_pairs(job_info[nid])
		if bands.is_empty():
			continue
		_node_prop_band_map[int(nid)] = bands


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


# @AI:FN <=_transition_length ; true when both trim-0 faces share centre + opposite tangents
# @AI:WHY angle-only joints used to skip: equal widths still leave a sidewalk wedge gap
func _faces_coincident(nid: int, start_arm: ArmInfo, end_arm: ArmInfo, curves: Dictionary[int, CurveSample]) -> bool:
	var start_curve: CurveSample = curves.get(start_arm.edge_id)
	var end_curve: CurveSample = curves.get(end_arm.edge_id)
	if start_curve == null or end_curve == null:
		return false
	var start_row := _snap_edge(start_arm.edge_id)
	var end_row := _snap_edge(end_arm.edge_id)
	if start_row == null or end_row == null:
		return false
	var start_s := start_row.get_slide(nid == start_curve.b)
	var end_s := end_row.get_slide(nid == end_curve.b)
	var start_corners := _end_corners(start_curve, nid, start_s, start_arm.half_width)
	var end_corners := _end_corners(end_curve, nid, end_s, end_arm.half_width)
	var start_mid := (start_corners[0] + start_corners[1]) * 0.5
	var end_mid := (end_corners[0] + end_corners[1]) * 0.5
	if start_mid.distance_to(end_mid) > TRANSITION_EPS:
		return false
	# @AI:INVARIANT both arms point outward: a straight through road gives dot = -1
	return _face_tangent_dot(nid, start_arm, end_arm, curves) <= -1.0 + TRANSITION_PARALLEL_EPS


# @AI:FN <=_faces_coincident, _transition_length ; dot of both outward face tangents, 2.0 = unusable
# @AI:INVARIANT reads trim-0 face dirs: pass 1 runs before arm.tangent exists
func _face_tangent_dot(nid: int, start_arm: ArmInfo, end_arm: ArmInfo, curves: Dictionary[int, CurveSample]) -> float:
	var start_curve: CurveSample = curves.get(start_arm.edge_id)
	var end_curve: CurveSample = curves.get(end_arm.edge_id)
	if start_curve == null or end_curve == null:
		return 2.0
	var start_row := _snap_edge(start_arm.edge_id)
	var end_row := _snap_edge(end_arm.edge_id)
	if start_row == null or end_row == null:
		return 2.0
	var start_s := start_row.get_slide(nid == start_curve.b)
	var end_s := end_row.get_slide(nid == end_curve.b)
	var start_tan := _end_tangent(start_curve, nid, start_s)
	var end_tan := _end_tangent(end_curve, nid, end_s)
	if start_tan.length() < RoadGeometry.EPS or end_tan.length() < RoadGeometry.EPS:
		return 2.0
	return start_tan.normalized().dot(end_tan.normalized())


# @AI:FN <=_transition_length ; widths, sidewalks, lane layout and marking forms
# @AI:WHY lane count/width/offset/form all bend the paint: any delta needs a seam
func _arm_attributes_match(start_arm: ArmInfo, end_arm: ArmInfo) -> bool:
	if absf(start_arm.half_width - end_arm.half_width) > TRANSITION_EPS:
		return false
	if absf(start_arm.sidewalk_left - end_arm.sidewalk_right) > TRANSITION_EPS:
		return false
	if absf(start_arm.sidewalk_right - end_arm.sidewalk_left) > TRANSITION_EPS:
		return false
	var start_edge: RoadEdge = _snap_edge(start_arm.edge_id)
	var end_edge: RoadEdge = _snap_edge(end_arm.edge_id)
	if start_edge == null or end_edge == null:
		return false
	var start_group := start_edge.lane_group
	var end_group := end_edge.lane_group
	if absf(start_group.offset - end_group.offset) > TRANSITION_EPS:
		return false
	if start_group.lanes.size() != end_group.lanes.size():
		return false
	for i in start_group.lanes.size():
		var start_lane := start_group.lanes[i]
		var end_lane := end_group.lanes[i]
		if absf(start_lane.width - end_lane.width) > TRANSITION_EPS:
			return false
		if start_lane.kind != end_lane.kind:
			return false
		if start_lane.forward != end_lane.forward:
			return false
	return start_edge.marking_forms == end_edge.marking_forms and start_edge.marking_patterns == end_edge.marking_patterns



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


# @AI:FN <=_collect_node_info ; 0 = faces coincide and every attribute agrees
# @AI:WHY widths alone skipped equal-width seams: lane layout, forms and angles differ too
# @AI:INVARIANT any non-zero result is >= TRANSITION_MIN so paint has room to glide
func _transition_length(nid: int, node: NodeInfo, curves: Dictionary[int, CurveSample]) -> float:
	var start_arm := node.arms[0]
	var end_arm := node.arms[1]
	if _arm_attributes_match(start_arm, end_arm) and _faces_coincident(nid, start_arm, end_arm, curves):
		return 0.0
	var delta := absf(start_arm.half_width - end_arm.half_width)
	delta = maxf(delta, absf(start_arm.sidewalk_left - end_arm.sidewalk_right))
	delta = maxf(delta, absf(start_arm.sidewalk_right - end_arm.sidewalk_left))
	# @AI:WHY manual seams get extra length: one handle swing can need a long graceful band
	var start_edge: RoadEdge = _snap_edge(start_arm.edge_id)
	var end_edge: RoadEdge = _snap_edge(end_arm.edge_id)
	if start_edge != null and end_edge != null and (start_edge.manual_curve or end_edge.manual_curve):
		var dot := _face_tangent_dot(nid, start_arm, end_arm, curves)
		if dot <= 1.0:
			delta = maxf(delta, clampf((1.0 + dot) * 0.5, 0.0, 1.0) * TRANSITION_ANGLE_K)
	return clampf(maxf(delta * TRANSITION_WIDTH_K, TRANSITION_MIN), TRANSITION_MIN, TRANSITION_MAX)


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
	if graph == null or node.group == -1:
		return false
	var group: JunctionGroup = graph.junction_group(graph.junction_of(node.group))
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


# @AI:BLOCK tags=junction.design,guide.line,channelization,wait.area
# @AI:FN <=_build_intersection_surface ; base hook, the design subclass draws over the hull
# @AI:WHY declared here: a child override needs the name to resolve at parse time
func _build_junction_design(nid: int, node: NodeInfo, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, sink: PaintSink) -> void:
	pass
