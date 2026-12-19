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
const SIDEWALK_POINT_MERGE_DISTANCE := MeshQuality.WELD_TOL * 2.0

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
static func build_loop(node: NodeInfo, corners: PackedVector3Array, split: bool, relaxed := false) -> PackedVector2Array:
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
		elif step > 1 or _straight_pair(arm, next):
			# @AI:WHY collinear pair still needs a curb band: chord alone leaves the walk open
			_append_straight_band(node, arm, next)
		else:
			# @AI:WHY apex unusable: an outward cubic still bridges the faces, never a chord
			_append_corner_curve(loop, elevations, node, corner, false, arm, next)
		MeshRibbon.loop_append(loop, elevations, next.c_right)
		i += step
	MeshRibbon.close_ring(loop, elevations)
	var valid := _loop_valid(loop, relaxed)
	if not valid or not _elevations_valid(loop, elevations):
		node.degradation_reason = "loop_invalid" if not valid else "elevation_invalid"
		node.corner_inner.clear()
		node.corner_outer.clear()
		loop = _fallback_hull(node)
		elevations = _fallback_elevations(node, loop)
		_fallback_bands(node, loop, elevations)
		valid = _loop_valid(loop, relaxed)
		node.geometry_valid = valid and _elevations_valid(loop, elevations) and (relaxed or _faces_on_boundary(node, loop, elevations))
		if not node.geometry_valid:
			node.degradation_reason = "face_outside_hull" if valid else "hull_invalid"
			loop.clear()
			elevations.clear()
		Log.warn("group=%d at=(%.3f,%.3f) arms=%d reason=%s" % [node.group, node.pos.x, node.pos.z, node.arms.size(), node.degradation_reason], "junction", "build_loop")
	else:
		node.degradation_reason = ""
		node.geometry_valid = true
	if node.geometry_valid:
		_finish_sidewalk_bands(node)
	node.hull_y = elevations
	return loop


# 从裁剪端面恢复局部行驶方向，弯道在这里的方向可能已偏离节点切线。
static func _face_dir(arm: ArmInfo) -> Vector3:
	var across := arm.c_left - arm.c_right
	if across.is_zero_approx():
		return arm.dir
	return Vector3(across.z, 0.0, -across.x).normalized()


# 保持端面与内沿采样不动。过密的外沿共用顶点，保留配对索引供路缘墙和道具使用。
static func _finish_sidewalk_bands(node: NodeInfo) -> void:
	for i in node.corner_outer.size():
		var outer := node.corner_outer[i]
		for j in range(1, outer.size() - 1):
			if outer[j].distance_to(outer[j - 1]) < SIDEWALK_POINT_MERGE_DISTANCE:
				outer[j] = outer[j - 1]
			elif outer[j].distance_to(outer[-1]) < SIDEWALK_POINT_MERGE_DISTANCE:
				outer[j] = outer[-1]
		node.corner_outer[i] = outer


# @AI:FN <=build_loop, drop_nose_corners ; nose when the face wedge is wide, i.e. a ramp or channelized turn
# @AI:WHY wedge = 180 - angle between outward dirs: two nearly parallel arms open a wide wedge
# @AI:WHY split injected: the panel module holds no graph access
static func _nose_wanted(node: NodeInfo, arm: ArmInfo, next: ArmInfo, split: bool) -> bool:
	var wedge := 180.0 - rad_to_deg(arm.dir.angle_to(next.dir))
	# @AI:WHY a 120 degree corner in an ordinary skew crossing is still a curb fillet;
	# @AI:WHY an unsplit nose is reserved for very narrow ramp mouths
	if wedge >= maxf(JunctionConfig.large_angle_deg, 135.0):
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
	var out_a := RoadGeometry.lateral(_face_dir(arm))
	var out_b := -RoadGeometry.lateral(_face_dir(next))
	var start := arm.c_left + out_a * sw_a
	var finish := next.c_right + out_b * sw_b
	var offset := out_a * sw_a + out_b * sw_b
	# 两侧法向相消时，以外沿中点承接扇面，避免内外尖点共用一条竖边。
	var rim_tip := start.lerp(finish, 0.5) if offset.length() < MIN_CAP_LENGTH else tip + offset
	node.corner_inner.append(PackedVector3Array([arm.c_left, tip, next.c_right]))
	node.corner_outer.append(PackedVector3Array([start, rim_tip, finish]))


# @AI:FN <=build_loop ; simple polygon with enough area, else the hull fallback wins
static func _loop_valid(loop: PackedVector2Array, relaxed := false) -> bool:
	if loop.size() < 3:
		return false
	for point in loop:
		if not is_finite(point.x) or not is_finite(point.y):
			return false
	if not relaxed and RoadGeometry.signed_area(loop) < JunctionConfig.min_hull_area:
		return false
	if not relaxed and not JunctionHull.is_simple(loop):
		return false
	return not RoadPolygon.triangulate(loop).is_empty()


# @AI:FN <=build_loop ; heights must cover every outline vertex without NaN or INF
static func _elevations_valid(loop: PackedVector2Array, elevations: PackedFloat32Array) -> bool:
	if elevations.size() != loop.size():
		return false
	for height in elevations:
		if not is_finite(height):
			return false
	return true


# @AI:FN <=build_loop ; convex hull of every arm face, the outer bound of the panel
# @AI:INVARIANT elevations are dropped: the hull reorders vertices, so it fills flat at node.elev
static func _fallback_hull(node: NodeInfo) -> PackedVector2Array:
	var faces := JunctionHull.arm_face_points(node.arms)
	var flat := PackedVector2Array()
	flat.resize(faces.size())
	for i in faces.size():
		flat[i] = Vector2(faces[i].x, faces[i].z)
	return JunctionHull.convex_hull(flat)


# @AI:FN <=build_loop ; keep face endpoints that the convex hull would discard as collinear
# @AI:FN <=build_loop ; every retained end face must form a segment in the planar panel boundary
static func _faces_on_boundary(node: NodeInfo, loop: PackedVector2Array, elevations: PackedFloat32Array) -> bool:
	for arm in node.arms:
		if arm.absorbed:
			continue
		if not _face_path_matches(loop, elevations, arm.c_right, arm.c_left, 1):
			if not _face_path_matches(loop, elevations, arm.c_right, arm.c_left, -1):
				return false
	return true


# @AI:FN <=_faces_on_boundary ; endpoints alone are insufficient: every intervening boundary point must follow this face
static func _face_path_matches(loop: PackedVector2Array, elevations: PackedFloat32Array, from: Vector3, to: Vector3, step: int) -> bool:
	var start := _face_vertex(loop, elevations, from)
	var finish := _face_vertex(loop, elevations, to)
	if start == -1 or finish == -1 or start == finish:
		return false
	var span := Vector2(to.x - from.x, to.z - from.z)
	var length_sq := span.length_squared()
	if length_sq <= 1e-8:
		return false
	if posmod(start + step, loop.size()) != finish:
		return false
	var t_start := (loop[start] - Vector2(from.x, from.z)).dot(span) / length_sq
	var t_finish := (loop[finish] - Vector2(from.x, from.z)).dot(span) / length_sq
	return (
		loop[start].distance_to(Vector2(from.x, from.z)) <= 0.001
		and loop[finish].distance_to(Vector2(to.x, to.z)) <= 0.001
		and t_start >= -0.001 and t_start <= 0.001
		and t_finish >= 0.999 and t_finish <= 1.001
		and absf(elevations[start] - from.y) <= 0.001
		and absf(elevations[finish] - to.y) <= 0.001
	)


# @AI:FN <=_face_path_matches ; first exact position and elevation index of an endpoint
static func _face_vertex(loop: PackedVector2Array, elevations: PackedFloat32Array, face: Vector3) -> int:
	for i in loop.size():
		if loop[i].distance_to(Vector2(face.x, face.z)) <= 0.001 and absf(elevations[i] - face.y) <= 0.001:
			return i
	return -1


# @AI:FN <=build_loop ; restore the graded end-face heights after the planar hull reorders vertices
static func _fallback_elevations(node: NodeInfo, loop: PackedVector2Array) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	for point in loop:
		var best_distance := INF
		var best_height := node.elev
		for arm in node.arms:
			if arm.absorbed:
				continue
			var a := Vector2(arm.c_right.x, arm.c_right.z)
			var b := Vector2(arm.c_left.x, arm.c_left.z)
			var span := b - a
			var t := clampf((point - a).dot(span) / maxf(span.length_squared(), 1e-8), 0.0, 1.0)
			var distance := point.distance_to(a.lerp(b, t))
			if distance < best_distance:
				best_distance = distance
				best_height = lerpf(arm.c_right.y, arm.c_left.y, t)
		result.append(best_height)
	return result


# @AI:FN <=build_loop ; retain a continuous curb band when the rounded loop falls back to its hull
static func _fallback_bands(node: NodeInfo, loop: PackedVector2Array, elevations: PackedFloat32Array) -> void:
	if loop.size() < 3 or elevations.size() != loop.size():
		return
	var face_edges := PackedByteArray()
	face_edges.resize(loop.size())
	var first_face_edge := -1
	for i in loop.size():
		var next := (i + 1) % loop.size()
		for arm in node.arms:
			if arm.absorbed:
				continue
			if _point_on_face(loop[i], elevations[i], arm.c_right, arm.c_left) and _point_on_face(loop[next], elevations[next], arm.c_right, arm.c_left):
				face_edges[i] = 1
				first_face_edge = i if first_face_edge == -1 else first_face_edge
				break
	if first_face_edge == -1:
		return
	var inner := PackedVector3Array()
	var outer := PackedVector3Array()
	for offset in loop.size():
		var edge := (first_face_edge + 1 + offset) % loop.size()
		if face_edges[edge] != 0:
			_append_fallback_band(node, inner, outer)
			inner.clear()
			outer.clear()
			continue
		var a_index := edge
		var b_index := (edge + 1) % loop.size()
		if inner.is_empty():
			inner.append(Vector3(loop[a_index].x, elevations[a_index], loop[a_index].y))
			outer.append(_fallback_outer(node, loop, elevations, a_index))
		inner.append(Vector3(loop[b_index].x, elevations[b_index], loop[b_index].y))
		outer.append(_fallback_outer(node, loop, elevations, b_index))
	_append_fallback_band(node, inner, outer)


# @AI:FN <=_fallback_bands ; append only a curb strip between face ends, never across a road mouth
static func _append_fallback_band(node: NodeInfo, inner: PackedVector3Array, outer: PackedVector3Array) -> void:
	if inner.size() >= 2 and outer.size() == inner.size():
		node.corner_inner.append(inner.duplicate())
		node.corner_outer.append(outer.duplicate())


# @AI:FN <=_fallback_bands ; outward offset at one corner ring vertex with the nearest arm's walk width
static func _fallback_outer(node: NodeInfo, loop: PackedVector2Array, elevations: PackedFloat32Array, index: int) -> Vector3:
	var point := Vector3(loop[index].x, elevations[index], loop[index].y)
	for arm in node.arms:
		if arm.absorbed:
			continue
		var lateral := RoadGeometry.lateral(_face_dir(arm))
		if point.distance_to(arm.c_left) <= 0.001:
			return arm.c_left + lateral * maxf(arm.sidewalk_left, 0.0)
		if point.distance_to(arm.c_right) <= 0.001:
			return arm.c_right - lateral * maxf(arm.sidewalk_right, 0.0)
	var previous := (loop[index] - loop[(index - 1 + loop.size()) % loop.size()]).normalized()
	var following := (loop[(index + 1) % loop.size()] - loop[index]).normalized()
	var outward := Vector2(previous.y, -previous.x) + Vector2(following.y, -following.x)
	if outward.length_squared() < 1e-8:
		outward = Vector2(following.y, -following.x)
	outward = outward.normalized()
	var width := 0.0
	var nearest := INF
	for arm in node.arms:
		if arm.absorbed:
			continue
		var face_center := Vector2((arm.c_left.x + arm.c_right.x) * 0.5, (arm.c_left.z + arm.c_right.z) * 0.5)
		var distance := loop[index].distance_to(face_center)
		if distance < nearest:
			nearest = distance
			var left := RoadGeometry.lateral(arm.dir)
			var side_dot := Vector3(outward.x, 0.0, outward.y).dot(left)
			width = arm.sidewalk_left if side_dot >= 0.0 else arm.sidewalk_right
	return point + Vector3(outward.x, 0.0, outward.y) * maxf(width, 0.0)


# @AI:FN <=_fallback_bands ; a complete polygon edge belongs to a road face only with matching linear height
static func _point_on_face(point: Vector2, height: float, from: Vector3, to: Vector3) -> bool:
	var a := Vector2(from.x, from.z)
	var b := Vector2(to.x, to.z)
	var t := Geometry2DUtil.closest_param_on_segment(point, a, b)
	return point.distance_to(a.lerp(b, t)) <= 0.001 and absf(height - lerpf(from.y, to.y, t)) <= 0.001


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
		q0 + RoadGeometry.lateral(_face_dir(arm)) * sw_a,
		q2 - RoadGeometry.lateral(_face_dir(next)) * sw_b,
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
	var dir_a := _face_dir(arm)
	var dir_b := _face_dir(next)
	if use_apex:
		var hit := RoadGeometry.line_intersection(arm.c_left, dir_a, next.c_right, dir_b)
		apex = hit.point if hit.is_hit() else Vector3.INF
	var controls := JunctionCornerCurve.solve_controls(arm.c_left, apex, next.c_right, dir_a, dir_b, trim_a, trim_b, reach, JunctionConfig.corner_min_bulge)
	var points := JunctionCornerCurve.sample_cubic(controls, CORNER_ARC_STEPS)
	var outer := PackedVector3Array()
	if has_band:
		var band_sane := false
		for index in JunctionCornerCurve.BAND_RETRY_SCALES.size():
			var scale: float = JunctionCornerCurve.BAND_RETRY_SCALES[index]
			if index > 0:
				controls = JunctionCornerCurve.solve_controls(arm.c_left, apex, next.c_right, dir_a, dir_b, trim_a, trim_b, reach, JunctionConfig.corner_min_bulge, scale)
				points = JunctionCornerCurve.sample_cubic(controls, CORNER_ARC_STEPS)
			outer = JunctionCornerCurve.band_outer(points, controls, dir_a, dir_b, sw_a, sw_b)
			if RoadFillet.is_band_sane(points, outer) and _outer_advances(points, outer):
				band_sane = true
				break
		if not band_sane:
			# 窄弯偏移会折返。用两端的实际切线和整段外沿共同确定内弧，避免跨过端面。
			var chord := arm.c_left.distance_to(next.c_right)
			for ratio: float in [0.4, 0.6, 0.8]:
				var reach_a := minf(chord * ratio, trim_a)
				var reach_b := minf(chord * ratio, trim_b)
				var candidate := JunctionCornerCurve.sample_cubic(PackedVector3Array([
					arm.c_left, arm.c_left - dir_a * reach_a, next.c_right - dir_b * reach_b, next.c_right,
				]), CORNER_ARC_STEPS)
				var rim := _corner_band_chord(candidate, arm, next, sw_a, sw_b)
				if _band_simple(candidate, rim):
					points = candidate
					outer = rim
					band_sane = true
					break
			if not band_sane:
				outer = _corner_band_chord(points, arm, next, sw_a, sw_b)
	for step in range(1, points.size()):
		MeshRibbon.loop_append(loop, elevations, points[step])
	if has_band:
		node.corner_inner.append(points)
		node.corner_outer.append(outer)
	if JunctionConfig.is_debug_on():
		Log.debug("group=%d rep=%d members=%d arm=edge:%d angle=%.1f gap=%.2f reason=corner_cubic" % [node.group, node.group, node.arms.size(), arm.edge_id, rad_to_deg(arm.dir.angle_to(next.dir)), absf(points[int(points.size() * 0.5)].distance_to(arm.c_left.lerp(next.c_right, 0.5)))], "junction", "_append_corner_curve")


static func _band_simple(inner: PackedVector3Array, outer: PackedVector3Array) -> bool:
	var ring := PackedVector2Array()
	for point in MeshRibbon.sidewalk_outline(inner, outer):
		ring.append(PointUtil.point_to_xz(point))
	return RoadPolygon.is_simple(ring)


static func _outer_advances(inner: PackedVector3Array, outer: PackedVector3Array) -> bool:
	for i in range(1, inner.size()):
		var span := PointUtil.point_to_xz(inner[i] - inner[i - 1])
		if span.dot(PointUtil.point_to_xz(outer[i] - outer[i - 1])) <= 0.0:
			return false
	return true


static func _corner_band_chord(points: PackedVector3Array, arm: ArmInfo, next: ArmInfo, width_a: float, width_b: float) -> PackedVector3Array:
	var result := PackedVector3Array()
	if points.size() < 2:
		return result
	var start := points[0] + RoadGeometry.lateral(_face_dir(arm)) * width_a
	var finish := points[points.size() - 1] - RoadGeometry.lateral(_face_dir(next)) * width_b
	var lengths := PackedFloat32Array()
	lengths.resize(points.size())
	for i in range(1, points.size()):
		lengths[i] = lengths[i - 1] + points[i - 1].distance_to(points[i])
	var total := lengths[points.size() - 1]
	for i in points.size():
		var fraction := lengths[i] / total if total > RoadGeometry.EPS else float(i) / float(points.size() - 1)
		result.append(start.lerp(finish, fraction))
	return result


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
