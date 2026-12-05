class_name JunctionHull
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=junction_hull|deps=arm_info.gd,curve_util.gd,point_util.gd|callers=road_mesh_junction.gd|risk=3
#@ai:tags=junction.hull,convex.hull,nose,large.angle,simple.polygon,height.blend,arm.face
# @AI:INVARIANT pure functions only: no node, no graph, no mesh, no log access
# @AI:INVARIANT loop results are planar XZ; convex_hull is CCW and keeps no collinear point
# @AI:HAZARD a degenerate point set returns fewer than 3 points: the caller must fall back

# @AI:VAR geometry epsilon: two points or two direction pairs closer than this count as one
const EPS := 1e-4


# @AI:FN <=road_mesh_junction._build_junction_loop hull fallback ; four XZ points per arm face
# @AI:WHY four: both face corners plus both mouth corners keep an absorbed arm inside the hull
static func arm_face_points(arms: Array[ArmInfo]) -> PackedVector3Array:
	var result := PackedVector3Array()
	for arm in arms:
		if arm.absorbed:
			continue
		result.append(arm.c_left)
		result.append(arm.c_right)
		var lat := Vector3(-arm.dir.z, 0.0, arm.dir.x) * arm.half_width
		result.append(arm.origin + lat)
		result.append(arm.origin - lat)
	return result


# @AI:FN <=_fallback_hull ; monotone chain, CCW, collinear points dropped
# @AI:INVARIANT the result is the outer bound of every input point: a convex hull, never a star
static func convex_hull(points: PackedVector2Array) -> PackedVector2Array:
	if points.size() < 3:
		return points.duplicate()
	# @AI:WHY Array: PackedVector2Array has no sort_custom, the hull walk needs sorted input
	var sorted: Array[Vector2] = []
	sorted.assign(points)
	sorted.sort_custom(_point_less)
	var lower := PackedVector2Array()
	for point in sorted:
		while lower.size() >= 2 and _cross(lower[lower.size() - 2], lower[lower.size() - 1], point) <= EPS:
			lower.remove_at(lower.size() - 1)
		lower.append(point)
	var upper := PackedVector2Array()
	for index in range(sorted.size() - 1, -1, -1):
		var point := sorted[index]
		while upper.size() >= 2 and _cross(upper[upper.size() - 2], upper[upper.size() - 1], point) <= EPS:
			upper.remove_at(upper.size() - 1)
		upper.append(point)
	lower.remove_at(lower.size() - 1)
	upper.remove_at(upper.size() - 1)
	lower.append_array(upper)
	return lower


# @AI:FN <=road_mesh_junction._loop_valid ; false when two non adjacent edges cross
# @AI:WHY crossings are the fold signature of a reversed fillet: the panel would self shade
static func is_simple(loop: PackedVector2Array) -> bool:
	var count := loop.size()
	if count < 3:
		return false
	for i in count:
		var a0 := loop[i]
		var a1 := loop[(i + 1) % count]
		for j in range(i + 1, count):
			# @AI:WHY shared vertex: adjacent edges always touch, only far pairs may cross
			if j == (i + 1) % count or (j + 1) % count == i:
				continue
			if _segments_cross(a0, a1, loop[j], loop[(j + 1) % count]):
				return false
	return true


# @AI:FN <=road_mesh_junction._append_nose ; pointed tip between two nearly parallel faces
# @AI:INVARIANT the tip never passes the miter apex and never exceeds extension
# @AI:WHY clamped: an unbounded ramp wedge would shoot a spike across the neighbouring road
static func nose_polygon(arm_a: ArmInfo, arm_b: ArmInfo, extension: float) -> PackedVector2Array:
	var a0 := PointUtil.point_to_xz(arm_a.c_left)
	var b0 := PointUtil.point_to_xz(arm_b.c_right)
	var mid := (a0 + b0) * 0.5
	var apex := CurveUtil.line_hit_2d(
		a0, PointUtil.point_to_xz(arm_a.dir),
		b0, PointUtil.point_to_xz(arm_b.dir),
		EPS
	)
	var reach := apex - mid
	if reach.length() < EPS:
		reach = PointUtil.point_to_xz(arm_a.dir).normalized() + PointUtil.point_to_xz(arm_b.dir).normalized()
	if reach.length() < EPS:
		return PackedVector2Array([a0, mid, b0])
	var limit := maxf(extension, 0.0)
	if apex.is_finite():
		limit = minf(limit, reach.length())
	return PackedVector2Array([a0, mid + reach.normalized() * limit, b0])


# @AI:FN <=road_mesh_junction._append_nose ; inverse distance weight of both arm heights
# @AI:INVARIANT w = 1 / (d + 1e-4): a tip on one face returns that face height exactly
static func blend_height(point: Vector3, center_a: Vector3, height_a: float, center_b: Vector3, height_b: float) -> float:
	var d_a := (PointUtil.point_to_xz(point) - PointUtil.point_to_xz(center_a)).length()
	var d_b := (PointUtil.point_to_xz(point) - PointUtil.point_to_xz(center_b)).length()
	var w_a := 1.0 / (d_a + 1e-4)
	var w_b := 1.0 / (d_b + 1e-4)
	return (w_a * height_a + w_b * height_b) / (w_a + w_b)


# @AI:FN <=_segments_cross ; 2D cross product of o->a and o->b
static func _cross(o: Vector2, a: Vector2, b: Vector2) -> float:
	return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)


# @AI:FN <=convex_hull ; lexicographic order: x first, then y
static func _point_less(a: Vector2, b: Vector2) -> bool:
	if is_equal_approx(a.x, b.x):
		return a.y < b.y
	return a.x < b.x


# @AI:FN <=is_simple ; proper crossing only: a touching or collinear pair stays simple
static func _segments_cross(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2) -> bool:
	var d1 := _cross(a0, a1, b0)
	var d2 := _cross(a0, a1, b1)
	var d3 := _cross(b0, b1, a0)
	var d4 := _cross(b0, b1, a1)
	var split_a := (d1 > EPS and d2 < -EPS) or (d1 < -EPS and d2 > EPS)
	var split_b := (d3 > EPS and d4 < -EPS) or (d3 < -EPS and d4 > EPS)
	return split_a and split_b
