class_name JunctionCornerCurve
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_corner_curve|deps=context/mesh_context.gd,core/road/road_geometry.gd,core/util/geometry2d_util.gd,core/util/point_util.gd,core/util/math_util.gd|callers=junction/junction_panel.gd:_append_corner_curve|risk=4
#@ai:tags=junction,corner.curve,cubic,bezier,transition,fillet,curb.band,offset,sidewalk
# @AI:INVARIANT every entry point is static and pure: no ctx, no graph, no Node
# @AI:INVARIANT endpoints never move: controls[0] == q0 and controls[3] == q2
# @AI:INVARIANT handles stay inside triangle q0-apex-q2: ratio <= 2/3 never overshoots its leg
# @AI:WHY spec 5.4.2.3: cubic Hermite handles approximate the fillet arc at tangent length T
# @AI:HAZARD never replace a failed corner with a chord: transition edge and walk must curve

# @AI:VAR handle clamp and retry ladder: a folded band shrinks the handle but never flattens
const HANDLE_RATIO_MAX := 2.0 / 3.0
const BAND_RETRY_SCALES: PackedFloat32Array = [1.0, 0.75, 0.5, 0.25]
# @AI:VAR guards: apex must be ahead of a face corner, flat lengths below this are degenerate
const CORNER_MIN_GAP := MeshContext.CORNER_MIN_GAP
const FLAT_EPS := 0.000001


# @AI:SYNC junction/junction_panel.gd:_append_corner_curve
# @AI:FN <=junction_panel._append_corner_curve ; control polygon of the cubic transition edge
# @AI:WHY spec 5.4.2.3: u0/u1 point into the connection region = -arm.dir, ratio k = (2/3)(1 - tan^2(dtheta/4))
# @AI:WHY apex unusable: inward face tangents plus a chord-scaled leg still give a curved edge
# @AI:SCHEMA returns [q0 ,c0 ,c1 ,q2] ; elevation planar-neutral, sampling writes the final y
static func solve_controls(q0: Vector3, apex: Vector3, q2: Vector3, dir_a: Vector3, dir_b: Vector3, trim_a: float, trim_b: float, reach: float, min_bulge: float, handle_scale := 1.0) -> PackedVector3Array:
	var p0 := PointUtil.point_to_xz(q0)
	var p1 := PointUtil.point_to_xz(q2)
	var u0 := -Geometry2DUtil.safe_normalized(PointUtil.point_to_xz(dir_a))
	var u1 := -Geometry2DUtil.safe_normalized(PointUtil.point_to_xz(dir_b))
	var chord := p0.distance_to(p1)
	var fallback_leg := minf(maxf(reach * 0.5, min_bulge * 2.0), chord * 0.5)
	var leg0 := fallback_leg
	var leg1 := fallback_leg
	if apex.is_finite():
		var d0 := PointUtil.point_to_xz(apex) - p0
		var d1 := PointUtil.point_to_xz(apex) - p1
		if d0.dot(u0) > CORNER_MIN_GAP and d1.dot(u1) > CORNER_MIN_GAP:
			u0 = d0.normalized()
			u1 = d1.normalized()
			leg0 = d0.length()
			leg1 = d1.length()
			# @AI:WHY trim is the hard wall: the handle never reaches past the face plane
			if trim_a > CORNER_MIN_GAP:
				leg0 = minf(leg0, trim_a)
			if trim_b > CORNER_MIN_GAP:
				leg1 = minf(leg1, trim_b)
	var delta := acos(clampf(u0.dot(-u1), -1.0, 1.0))
	var tan_quarter := tan(delta * 0.25)
	var ratio := clampf(HANDLE_RATIO_MAX * (1.0 - tan_quarter * tan_quarter), 0.0, HANDLE_RATIO_MAX)
	ratio *= clampf(handle_scale, 0.0, 1.0)
	var floor0 := minf(maxf(min_bulge, 0.0), leg0 * HANDLE_RATIO_MAX)
	var floor1 := minf(maxf(min_bulge, 0.0), leg1 * HANDLE_RATIO_MAX)
	var h0 := clampf(ratio * leg0, floor0, leg0 * HANDLE_RATIO_MAX)
	var h1 := clampf(ratio * leg1, floor1, leg1 * HANDLE_RATIO_MAX)
	var c0 := p0 + u0 * h0
	var c1 := p1 + u1 * h1
	return PackedVector3Array([
		Vector3(p0.x, q0.y, p0.y),
		Vector3(c0.x, q0.y, c0.y),
		Vector3(c1.x, q2.y, c1.y),
		Vector3(p1.x, q2.y, p1.y),
	])


# @AI:FN <=junction_panel._append_corner_curve ; sample the cubic, y follows planar arc length ratio
# @AI:INVARIANT spec 6.3: elevation = lerp(y0, y1, cumulative_planar_arc / total_arc)
# @AI:INVARIANT result size = steps + 1 ; first and last ARE q0 and q2
static func sample_cubic(controls: PackedVector3Array, steps: int) -> PackedVector3Array:
	var count := maxi(steps, 1)
	var flat := PackedVector2Array()
	flat.resize(count + 1)
	var lengths := PackedFloat32Array()
	lengths.resize(count + 1)
	var p0 := PointUtil.point_to_xz(controls[0])
	var c0 := PointUtil.point_to_xz(controls[1])
	var c1 := PointUtil.point_to_xz(controls[2])
	var p1 := PointUtil.point_to_xz(controls[3])
	var y0 := controls[0].y
	var y1 := controls[3].y
	var total := 0.0
	lengths[0] = 0.0
	for i in range(count + 1):
		var point := p0.bezier_interpolate(c0, c1, p1, float(i) / float(count))
		flat[i] = point
		if i > 0:
			total += flat[i - 1].distance_to(point)
			lengths[i] = total
	var result := PackedVector3Array()
	result.resize(count + 1)
	for i in range(count + 1):
		var frac := lengths[i] / total if total > FLAT_EPS else float(i) / float(count)
		result[i] = Vector3(flat[i].x, lerpf(y0, y1, frac), flat[i].y)
	return result


# @AI:FN <=junction_panel._append_corner_curve ; equidistant offset band built on the same samples
# @AI:INVARIANT outer width interpolated by planar arc ratio ; normals follow the cubic derivative
# @AI:WHY side from the leaving tangent vs out_a: CCW loop exterior is right of travel = -lateral(tangent)
# @AI:INVARIANT endpoints keep the face laterals: +lateral(dir_a) and -lateral(dir_b)
# @AI:HAZARD zero derivative falls back to the neighbour chord, never to a zero normal
static func band_outer(points: PackedVector3Array, controls: PackedVector3Array, dir_a: Vector3, dir_b: Vector3, width_a: float, width_b: float) -> PackedVector3Array:
	var count := points.size()
	var outer := PackedVector3Array()
	outer.resize(count)
	if count < 2:
		return outer
	var lengths := PackedFloat32Array()
	lengths.resize(count)
	lengths[0] = 0.0
	for i in range(1, count):
		lengths[i] = lengths[i - 1] + points[i - 1].distance_to(points[i])
	var total := lengths[count - 1]
	var out_a := RoadGeometry.lateral(dir_a)
	var out_b := -RoadGeometry.lateral(dir_b)
	var leave := PointUtil.point_to_xz(controls[1] - controls[0])
	if leave.length_squared() <= FLAT_EPS * FLAT_EPS:
		leave = PointUtil.point_to_xz(points[1] - points[0])
	var leave_u := Geometry2DUtil.safe_normalized(leave)
	var leave_lat := Vector3(-leave_u.y, 0.0, leave_u.x)
	# @AI:WHY dot sign picks the same side as the face lateral: loop exterior stays consistent
	var side := 1.0 if leave_lat.dot(out_a) >= 0.0 else -1.0
	var c0 := PointUtil.point_to_xz(controls[1] - controls[0])
	var c1 := PointUtil.point_to_xz(controls[2] - controls[1])
	var c2 := PointUtil.point_to_xz(controls[3] - controls[2])
	for i in count:
		var frac := lengths[i] / total if total > FLAT_EPS else float(i) / float(count - 1)
		var width := lerpf(width_a, width_b, MathUtil.smoothstep01(frac))
		var outward: Vector3
		if i == 0:
			outward = out_a
		elif i == count - 1:
			outward = out_b
		else:
			var t := float(i) / float(count - 1)
			var inv := 1.0 - t
			var derivative := c0 * (inv * inv) + c1 * (2.0 * inv * t) + c2 * (t * t)
			if derivative.length_squared() <= FLAT_EPS * FLAT_EPS:
				derivative = PointUtil.point_to_xz(points[i + 1] - points[i - 1])
			var tangent := derivative.normalized()
			outward = Vector3(-tangent.y, 0.0, tangent.x) * side
		outer[i] = points[i] + outward * width
	return outer
