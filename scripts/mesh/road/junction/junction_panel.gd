class_name JunctionPanel
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_panel|deps=context/mesh_context.gd,data/node_info.gd,data/arm_info.gd,core/road/road_geometry.gd,core/road/junction_config.gd,core/util/point_util.gd,core/util/math_util.gd,geometry/mesh_ribbon.gd,kernel/road_fillet.gd,junction/junction_hull.gd,junction/junction_corner_curve.gd|callers=paint/mesh_node_paint.gd|risk=5
#@ai:tags=junction,panel,loop,corners,trim,fillet,nose,corner.band,corner.curve,hull.fallback
# @AI:INVARIANT every entry point is static and pure: no ctx, no job, no graph, no Node
# @AI:INVARIANT corners index i is the apex between arm i and arm i+1 in sorted arm order
# @AI:INVARIANT corner samples ARE band inner points: panel outline and curb band share one curve
# @AI:INVARIANT split is injected by the caller: the panel module never reads the graph
# @AI:HAZARD a crossing or too small loop falls back to the convex hull of the arm faces

# @AI:VAR constant aliases: every value is defined in context/mesh_context.gd only
const CORNER_RADIUS := MeshContext.CORNER_RADIUS
const CORNER_ARC_STEPS := MeshContext.CORNER_ARC_STEPS
const CORNER_MIN_GAP := MeshContext.CORNER_MIN_GAP
const STRAIGHT_PAIR_DOT := MeshContext.STRAIGHT_PAIR_DOT
const MIN_CORNER_SIDEWALK := MeshContext.MIN_CORNER_SIDEWALK
const MIN_CAP_LENGTH := MeshContext.MIN_CAP_LENGTH

# @AI:VAR nose opening: a merge or diverge group grows a nose from this face wedge angle
# @AI:WHY lower than the config threshold: a ramp mouth is a narrow wedge, its faces are wide open
const NOSE_SPLIT_WEDGE_DEG := 90.0


# @AI:BLOCK tags=junction.trim,corners,group.clip,arc.reach,nose.drop
# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info ; curb corner apex per adjacent arm pair, INF when parallel
# @AI:INVARIANT uses lane-edge lines only: independent of trim, offset and slide
static func corners(node: NodeInfo) -> PackedVector3Array:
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


# @AI:SPARE no current caller ; mesh_node_paint uses arm_trim_own instead
# @AI:WHY the two apexes flanking one arm of a sorted group ring
# @AI:WHY a group cut is per arm: the ring maximum would skew the through road of a ramp
static func own_corners(node: NodeInfo, corners: PackedVector3Array, arm: ArmInfo) -> PackedVector3Array:
	var count := node.arms.size()
	var index := node.arms.find(arm)
	if index == -1 or corners.size() != count:
		return corners
	var result := PackedVector3Array()
	result.append(corners[(index + count - 1) % count])
	result.append(corners[index])
	return result


# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info pass 1 ; one ring cut for the whole group
# @AI:WHY shared: a per arm cut turns the hull concave and reopens the seam at the narrow arm
static func group_clip(node: NodeInfo, corners: PackedVector3Array) -> float:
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


# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info ; trim covers own width + every apex + fillet radius
# @AI:WHY apex margin > 0 keeps the arc convex: without it the fillet inverts inward
# @AI:WHY arc length instead of chord: a curved arm needs extra length to reach the miter ring
# @AI:INVARIANT the arm end, not the info key, decides the curve side: a group arm leaves a member
static func arm_trim(node: NodeInfo, corners: PackedVector3Array, arm: ArmInfo, curve: CurveSample) -> float:
	var proj := arm.half_width
	var origin := PointUtil.point_to_xz(node.pos)
	var dir := PointUtil.point_to_xz(arm.dir)
	for corner in corners:
		if not corner.is_finite():
			continue
		var point := PointUtil.point_to_xz(corner)
		proj = maxf(proj, (point - origin).dot(dir) + CORNER_RADIUS)
	return arc_reach(curve, arm.at_a, node.pos, arm.dir, proj)


# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info pass 1 ; own-corner arm trim without the temp array
# @AI:WHY identical to arm_trim(own_corners(...)): prev then own apex, finite filter, same fallback
# @AI:WHY per arm avoids copying a two element PackedVector3Array per arm per rebuild
static func arm_trim_own(node: NodeInfo, corners: PackedVector3Array, arm: ArmInfo, curve: CurveSample) -> float:
	var count := node.arms.size()
	var index := node.arms.find(arm)
	if index == -1 or corners.size() != count:
		return arm_trim(node, corners, arm, curve)
	var proj := arm.half_width
	var origin := PointUtil.point_to_xz(node.pos)
	var dir := PointUtil.point_to_xz(arm.dir)
	var prev_corner := corners[(index + count - 1) % count]
	if prev_corner.is_finite():
		proj = maxf(proj, (PointUtil.point_to_xz(prev_corner) - origin).dot(dir) + CORNER_RADIUS)
	var own_corner := corners[index]
	if own_corner.is_finite():
		proj = maxf(proj, (PointUtil.point_to_xz(own_corner) - origin).dot(dir) + CORNER_RADIUS)
	return arc_reach(curve, arm.at_a, node.pos, arm.dir, proj)


# @AI:FN <=arm_trim ; arc length from this node end until the planar reach hits target
# @AI:INVARIANT a straight arm returns exactly target: projection grows with arc length
# @AI:HAZARD a curve bending away returns its full length; the caller clamps by TRIM_MAX_RATIO
static func arc_reach(curve: CurveSample, at_a: bool, origin: Vector3, dir: Vector3, target: float) -> float:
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


# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info pass 1 ; drop the apex of a nose pair before any trim is measured
# @AI:WHY the apex of a 15 deg ramp wedge sits ~50 m out: trimming there eats the whole approach
static func drop_nose_corners(node: NodeInfo, corners: PackedVector3Array, split: bool) -> void:
	var count := node.arms.size()
	if corners.size() != count:
		return
	for i in count:
		var arm := node.arms[i]
		if arm.absorbed:
			continue
		if _nose_wanted(node, arm, node.arms[(i + 1) % count], split):
			corners[i] = Vector3.INF


# @AI:BLOCK tags=junction.loop,corner.curve,corner.band,nose,hull.fallback
# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info pass 3 ; one CCW loop: end faces + cubic transitions, plus curb band outlines
# @AI:INVARIANT cubic transition samples ARE band inner points: panel and curb band share one curve
# @AI:WHY spec 5.4.2.3: usable apex takes a cubic fillet, unusable apex takes an outward cubic, never a chord
# @AI:WHY absorbed arms are bridged: their deep notch used to shift every neighbour face
# @AI:WHY large angle: a ramp wedge gets a nose instead of a reversed fillet
# @AI:HAZARD a crossing or too small loop falls back to the convex hull of the arm faces
static func build_loop(node: NodeInfo, corners: PackedVector3Array, split: bool) -> PackedVector2Array:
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
		if step == 1 and _corner_usable(node, corner, arm, next):
			_append_corner_curve(loop, elevations, node, corner, true, arm, next)
			i += step
			continue
		if step == 1 and _nose_wanted(node, arm, next, split):
			_append_nose(loop, elevations, node, arm, next)
		elif _straight_pair(arm, next):
			# @AI:WHY collinear pair still needs a curb band: chord alone leaves the walk open
			_append_straight_band(node, arm, next)
		elif step == 1:
			# @AI:WHY apex unusable: an outward cubic still bridges the faces, never a chord
			# @AI:CONSTRAINT step > 1 keeps the plain bridge: a bulge over absorbed arms folds the loop
			_append_corner_curve(loop, elevations, node, corner, false, arm, next)
		MeshRibbon.loop_append(loop, elevations, next.c_right)
		i += step
	MeshRibbon.close_ring(loop, elevations)
	if not _loop_valid(loop):
		Log.warn("group=%d rep=%d members=%d arm=-1 angle=0.0 gap=0.0 reason=hull_fallback" % [node.group, node.group, node.arms.size()], "junction", "build_loop")
		node.corner_inner.clear()
		node.corner_outer.clear()
		loop = _fallback_hull(node)
		elevations = PackedFloat32Array()
	node.hull_y = elevations
	return loop


# @AI:FN <=build_loop, drop_nose_corners ; nose when the face wedge is wide, i.e. a ramp or channelized turn
# @AI:WHY wedge = 180 - angle between outward dirs: two nearly parallel arms open a wide wedge
# @AI:WHY split injected: the panel module holds no graph access
static func _nose_wanted(node: NodeInfo, arm: ArmInfo, next: ArmInfo, split: bool) -> bool:
	var wedge := 180.0 - rad_to_deg(arm.dir.angle_to(next.dir))
	if wedge >= JunctionConfig.large_angle_deg:
		return true
	return node.junction and wedge >= NOSE_SPLIT_WEDGE_DEG and split


# @AI:FN <=build_loop ; pointed tip between two faces, elevation blended from both
# @AI:INVARIANT the tip stays inside the miter apex: nose_polygon clamps the extension
static func _append_nose(loop: PackedVector2Array, elevations: PackedFloat32Array, node: NodeInfo, arm: ArmInfo, next: ArmInfo) -> void:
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
static func _append_nose_band(node: NodeInfo, arm: ArmInfo, next: ArmInfo, tip: Vector3) -> void:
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


# @AI:FN <=build_loop ; simple polygon with enough area, else the hull fallback wins
static func _loop_valid(loop: PackedVector2Array) -> bool:
	if loop.size() < 3:
		return false
	if RoadGeometry.signed_area(loop) < JunctionConfig.min_hull_area:
		return false
	return JunctionHull.is_simple(loop)


# @AI:FN <=build_loop ; convex hull of every arm face, the outer bound of the panel
# @AI:INVARIANT elevations are dropped: the hull reorders vertices, so it fills flat at node.elev
static func _fallback_hull(node: NodeInfo) -> PackedVector2Array:
	var faces := JunctionHull.arm_face_points(node.arms)
	var flat := PackedVector2Array()
	flat.resize(faces.size())
	for i in faces.size():
		flat[i] = Vector2(faces[i].x, faces[i].z)
	return JunctionHull.convex_hull(flat)


# @AI:FN <=build_loop ; straight-through pair: the chord between faces IS the curb line
static func _straight_pair(arm: ArmInfo, next: ArmInfo) -> bool:
	return arm.dir.dot(next.dir) <= -STRAIGHT_PAIR_DOT


# @AI:FN <=build_loop, _append_corner_curve ; flat curb band bridging two collinear faces, no fillet
static func _append_straight_band(node: NodeInfo, arm: ArmInfo, next: ArmInfo) -> void:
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


# @AI:FN <=build_loop ; cubic transition edge plus its equidistant offset curb band
# @AI:WHY spec 5.4.2.3: usable apex builds a fillet cubic, unusable apex builds an outward cubic
# @AI:WHY retry ladder: a folded offset band shrinks the handle; the curve never degrades to a chord
# @AI:INVARIANT band inner points ARE the loop samples: panel and walk share one curve
# @AI:SYNC junction/junction_corner_curve.gd:solve_controls
static func _append_corner_curve(loop: PackedVector2Array, elevations: PackedFloat32Array, node: NodeInfo, corner: Vector3, use_apex: bool, arm: ArmInfo, next: ArmInfo) -> void:
	var trim_a := node.get_trim(arm.edge_id)
	var trim_b := node.get_trim(next.edge_id)
	var budget := minf(trim_a, trim_b)
	var reach := budget * JunctionConfig.corner_reach_ratio if budget > 0.0 else CORNER_RADIUS
	var apex := corner if use_apex else Vector3.INF
	var sw_a := maxf(arm.sidewalk_left, 0.0)
	var sw_b := maxf(next.sidewalk_right, 0.0)
	var has_band := maxf(sw_a, sw_b) > MIN_CORNER_SIDEWALK
	var controls := JunctionCornerCurve.solve_controls(arm.c_left, apex, next.c_right, arm.dir, next.dir, trim_a, trim_b, reach, JunctionConfig.corner_min_bulge)
	var points := JunctionCornerCurve.sample_cubic(controls, CORNER_ARC_STEPS)
	var outer := PackedVector3Array()
	if has_band:
		for index in JunctionCornerCurve.BAND_RETRY_SCALES.size():
			var scale: float = JunctionCornerCurve.BAND_RETRY_SCALES[index]
			if index > 0:
				controls = JunctionCornerCurve.solve_controls(arm.c_left, apex, next.c_right, arm.dir, next.dir, trim_a, trim_b, reach, JunctionConfig.corner_min_bulge, scale)
				points = JunctionCornerCurve.sample_cubic(controls, CORNER_ARC_STEPS)
			outer = JunctionCornerCurve.band_outer(points, controls, arm.dir, next.dir, sw_a, sw_b)
			if RoadFillet.is_band_sane(points, outer):
				break
	for step in range(1, points.size()):
		MeshRibbon.loop_append(loop, elevations, points[step])
	if has_band:
		node.corner_inner.append(points)
		node.corner_outer.append(outer)
	if JunctionConfig.debug_on():
		Log.debug("group=%d rep=%d members=%d arm=edge:%d angle=%.1f gap=%.2f reason=corner_cubic" % [node.group, node.group, node.arms.size(), arm.edge_id, rad_to_deg(arm.dir.angle_to(next.dir)), absf(points[int(points.size() * 0.5)].distance_to(arm.c_left.lerp(next.c_right, 0.5)))], "junction", "_append_corner_curve")


# @AI:FN <=build_loop ; apex must sit outside both end faces, else the fillet inverts
static func _corner_usable(node: NodeInfo, corner: Vector3, arm: ArmInfo, next: ArmInfo) -> bool:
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
