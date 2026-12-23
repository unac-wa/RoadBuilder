class_name JunctionHull
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_hull|deps=arm_info.gd,point_util.gd,geometry2d_util.gd,road_polygon.gd|callers=junction/junction_panel.gd|risk=3
#@ai:tags=junction.hull,convex.hull,nose,large.angle,simple.polygon,height.blend,arm.face
# @AI:INVARIANT pure functions only: no node, no graph, no mesh, no log access
# @AI:INVARIANT loop results are planar XZ; convex_hull is CCW and keeps no collinear point
# @AI:HAZARD a degenerate point set returns fewer than 3 points: the caller must fall back

# @AI:VAR geometry epsilon: two points or two direction pairs closer than this count as one
const EPS := 1e-4


# @AI:FN <=junction/junction_panel.gd:build_loop hull fallback ; four XZ points per arm face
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


# @AI:FN <=junction/junction_panel.gd:_fallback_hull ; <=road_polygon.gd:convex_hull
# @AI:INVARIANT the result is the outer bound of every input point: a convex hull, never a star
static func convex_hull(points: PackedVector2Array) -> PackedVector2Array:
	return RoadPolygon.convex_hull(points)


# @AI:FN <=junction/junction_panel.gd:_loop_valid ; false when two non adjacent edges cross
# @AI:WHY crossings are the fold signature of a reversed fillet: the panel would self shade
# @AI:WHY box reject plus reused hit: most of a 26 point strip has disjoint segment boxes
static func is_simple(loop: PackedVector2Array) -> bool:
	var count := loop.size()
	if count < 3:
		return false
	for i in count:
		var a0 := loop[i]
		var a1 := loop[(i + 1) % count]
		var a_lo_x := minf(a0.x, a1.x) - EPS
		var a_hi_x := maxf(a0.x, a1.x) + EPS
		var a_lo_y := minf(a0.y, a1.y) - EPS
		var a_hi_y := maxf(a0.y, a1.y) + EPS
		for j in range(i + 1, count):
			# @AI:WHY shared vertex: adjacent edges always touch, only far pairs may cross
			if j == (i + 1) % count or (j + 1) % count == i:
				continue
			var b0 := loop[j]
			var b1 := loop[(j + 1) % count]
			if a_lo_x > maxf(b0.x, b1.x) + EPS or minf(b0.x, b1.x) - EPS > a_hi_x:
				continue
			if a_lo_y > maxf(b0.y, b1.y) + EPS or minf(b0.y, b1.y) - EPS > a_hi_y:
				continue
			if Geometry2DUtil.segments_intersect(a0, a1, b0, b1, EPS):
				return false
	return true


# @AI:FN <=junction/junction_panel.gd:_append_nose ; pointed tip between two nearly parallel faces
# @AI:INVARIANT the tip never passes the miter apex and never exceeds extension
# @AI:WHY clamped: an unbounded ramp wedge would shoot a spike across the neighbouring road
static func nose_polygon(arm_a: ArmInfo, arm_b: ArmInfo, extension: float) -> PackedVector2Array:
	var a0 := PointUtil.point_to_xz(arm_a.c_left)
	var b0 := PointUtil.point_to_xz(arm_b.c_right)
	var mid := (a0 + b0) * 0.5
	var apex := Geometry2DUtil.line_intersection_2d(
		a0, PointUtil.point_to_xz(arm_a.dir),
		b0, PointUtil.point_to_xz(arm_b.dir),
		EPS
	)
	var reach := apex - mid
	if not reach.is_finite() or reach.length() < EPS:
		reach = PointUtil.point_to_xz(arm_a.dir).normalized() + PointUtil.point_to_xz(arm_b.dir).normalized()
	if reach.length() < EPS:
		return PackedVector2Array([a0, mid, b0])
	var limit := maxf(extension, 0.0)
	if apex.is_finite():
		limit = minf(limit, reach.length())
	return PackedVector2Array([a0, mid + reach.normalized() * limit, b0])


# @AI:FN <=junction/junction_panel.gd:_append_nose ; inverse distance weight of both arm heights
# @AI:INVARIANT w = 1 / (d + 1e-4): a tip on one face returns that face height exactly
static func blend_height(point: Vector3, center_a: Vector3, height_a: float, center_b: Vector3, height_b: float) -> float:
	var d_a := (PointUtil.point_to_xz(point) - PointUtil.point_to_xz(center_a)).length()
	var d_b := (PointUtil.point_to_xz(point) - PointUtil.point_to_xz(center_b)).length()
	var w_a := 1.0 / (d_a + 1e-4)
	var w_b := 1.0 / (d_b + 1e-4)
	return (w_a * height_a + w_b * height_b) / (w_a + w_b)
