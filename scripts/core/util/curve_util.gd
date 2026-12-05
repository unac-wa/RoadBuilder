class_name CurveUtil
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=curve_util|deps=point_util.gd,math_util.gd|callers=mesh/road/geometry/curve_frames.gd,core/road/road_topology.gd,mesh/road/junction/junction_hull.gd,game/app/main.gd|risk=2
#@ai:tags=curve,tangent,offset,arc,bezier,intersection,segment,nearest,split
# @AI:INVARIANT every entry point is static: the class is never instantiated
# @AI:INVARIANT sampled polylines keep index 0 / size-1 as the real endpoints
# @AI:HAZARD offset_curve edits the input; offsetted_curve duplicates first
# @AI:INVARIANT SPARE marks an entry point no project file calls yet

const PARALLEL_EPS := 1e-9


# @AI:BLOCK tags=curve,tangent,sidedir,offset
## per-sample tangent: forward difference at the ends, central difference inside
# @AI:FN =>mesh/road/geometry/curve_frames.gd:build_laterals
static func calc_tangents(curve: PackedVector3Array) -> PackedVector3Array:
	var point_count := curve.size()
	assert(point_count >= 2, "curve needs at least 2 samples")
	var tangents := PackedVector3Array()
	tangents.resize(point_count)
	tangents[0] = (curve[1] - curve[0]).normalized()
	tangents[point_count - 1] = (curve[point_count - 1] - curve[point_count - 2]).normalized()
	for i: int in range(1, point_count - 1):
		tangents[i] = (curve[i + 1] - curve[i - 1]).normalized()
	return tangents


## per-sample side dir; horizontal keeps it in xz, otherwise rotate about the tangent
# @AI:WHY horizontal == tangent x UP, rotated == tangent x LEFT mirrored: 2D ribbons need xz
# @AI:FN =>mesh/road/geometry/curve_frames.gd:build_laterals
static func calc_sidedirs(tangents: PackedVector3Array, horizontal := true) -> PackedVector3Array:
	var point_count := tangents.size()
	var sidedirs := PackedVector3Array()
	sidedirs.resize(point_count)
	for i: int in range(point_count):
		var sidedir := (
			tangents[i].cross(Vector3.UP)
			if horizontal else
			tangents[i].cross(Vector3.LEFT).abs()
		)
		sidedirs[i] = sidedir.normalized()
	return sidedirs


# @AI:SPARE
## side dir rotated by rad about the tangent; 2..5x slower than calc_sidedirs
static func calc_sidedirs_rotated(tangents: PackedVector3Array, rad := PI / 2.0) -> PackedVector3Array:
	var point_count := tangents.size()
	var sidedirs := PackedVector3Array()
	sidedirs.resize(point_count)
	for i: int in range(point_count):
		var sidedir := tangents[i].cross(Vector3.UP * Quaternion(tangents[i], rad))
		sidedirs[i] = sidedir.normalized()
	return sidedirs


# @AI:SPARE
## HAZARD mutates curve in place; dirs.size() is 1 (shared) or equal to curve.size()
static func offset_curve(
	curve: PackedVector3Array,
	dirs : PackedVector3Array,
	size : float
) -> PackedVector3Array:
	var point_count := curve.size()
	assert(
		dirs.size() == point_count or dirs.size() == 1,
		"dirs must match the sample count or hold a single direction"
	)
	if dirs.size() == 1:
		for i: int in range(point_count):
			curve[i] += dirs[0] * size
	else:
		for i: int in range(point_count):
			curve[i] += dirs[i] * size
	return curve


# @AI:SPARE
## copy version of offset_curve
static func offsetted_curve(
	curve: PackedVector3Array,
	dirs : PackedVector3Array,
	size : float
) -> PackedVector3Array:
	return offset_curve(curve.duplicate(), dirs, size)


# @AI:SPARE
## accumulated arclength / tile_size per sample; unit = tile count along the curve
static func calc_arc_length_uv(curve: PackedVector3Array, tile_size := 10.0) -> PackedFloat32Array:
	var point_count := curve.size()
	assert(point_count >= 2, "curve needs at least 2 samples")
	assert(not is_equal_approx(tile_size, 0.0), "tile_size must be non-zero")
	var uv_u := PackedFloat32Array()
	uv_u.resize(point_count)
	var accum := 0.0
	var t := 1.0 / tile_size
	for i: int in range(1, point_count):
		accum += curve[i].distance_to(curve[i - 1])
		uv_u[i] = accum * t
	return uv_u


# @AI:BLOCK tags=curve,intersection,segment,aabb
## infinite-line hit in 2D: p + d * t; Vector2.INF when the directions are parallel
# @AI:WHY eps is a parameter: callers treat near-parallel differently (spike guard vs pure parallel)
# @AI:FN =>mesh/road/junction/junction_hull.gd:nose_polygon
static func line_hit_2d(p: Vector2, dir_p: Vector2, q: Vector2, dir_q: Vector2, eps := PARALLEL_EPS) -> Vector2:
	var denom := dir_p.x * dir_q.y - dir_p.y * dir_q.x
	if absf(denom) < eps:
		return Vector2.INF
	var diff := q - p
	return p + dir_p * ((diff.x * dir_q.y - diff.y * dir_q.x) / denom)


## segment a->b vs c->d: returns (t, u) params, Vector2.INF when parallel
# @AI:WHY eps is a parameter: crossing detection rejects near-parallel pairs with a wider band
# @AI:FN =>core/road/road_topology.gd:_segment_hit ; =>find_intersections_2d
static func segment_params_2d(a: Vector2, b: Vector2, c: Vector2, d: Vector2, eps := PARALLEL_EPS) -> Vector2:
	var r := b - a
	var s := d - c
	var denom := r.x * s.y - r.y * s.x
	if absf(denom) < eps:
		return Vector2.INF
	var q := c - a
	return Vector2(
		(q.x * s.y - q.y * s.x) / denom,
		(q.x * r.y - q.y * r.x) / denom
	)


# @AI:SPARE
## intersection points of two 2D polylines; global AABB + blocked AABB prune first
static func find_intersections_2d(
	curve_a        : PackedVector2Array,
	curve_b        : PackedVector2Array,
	stop_at_any_hit := false
) -> PackedVector2Array:
	var result := PackedVector2Array()
	if curve_a.size() < 2 or curve_b.size() < 2:
		return result
	if not PointUtil.compute_aabb_2d(curve_a).intersects(PointUtil.compute_aabb_2d(curve_b)):
		return result
	var block_size := clampi(
		int(log(float(curve_a.size())) * MathUtil.INVERSE_LN2 + 0.5), 2, 16
	)
	var blocks_a := _blocked_aabb_2d(curve_a, block_size)
	var blocks_b := _blocked_aabb_2d(curve_b, block_size)
	var aabbs_a: Array[Rect2] = blocks_a["aabbs"]
	var starts_a: PackedInt32Array = blocks_a["starts"]
	var ends_a: PackedInt32Array = blocks_a["ends"]
	var aabbs_b: Array[Rect2] = blocks_b["aabbs"]
	var starts_b: PackedInt32Array = blocks_b["starts"]
	var ends_b: PackedInt32Array = blocks_b["ends"]
	for bi: int in range(aabbs_a.size()):
		var s1 := starts_a[bi]
		var e1 := ends_a[bi]
		if e1 - s1 < 2:
			continue
		for bj: int in range(aabbs_b.size()):
			if not aabbs_a[bi].intersects(aabbs_b[bj]):
				continue
			var s2 := starts_b[bj]
			var e2 := ends_b[bj]
			if e2 - s2 < 2:
				continue
			for i: int in range(s1, e1 - 1):
				for j: int in range(s2, e2 - 1):
					var hit := segment_params_2d(curve_a[i], curve_a[i + 1], curve_b[j], curve_b[j + 1])
					if not hit.is_finite():
						continue
					if hit.x < 0.0 or hit.x > 1.0 or hit.y < 0.0 or hit.y > 1.0:
						continue
					result.append(curve_a[i].lerp(curve_a[i + 1], hit.x))
					if stop_at_any_hit:
						return result
	return result


## @AI:SCHEMA blocks: aabbs:Array[Rect2] ; starts:PackedInt32Array ; ends:PackedInt32Array
static func _blocked_aabb_2d(points: PackedVector2Array, block_size := 16) -> Dictionary:
	var point_count := points.size()
	var step := maxi(block_size - 1, 1)
	var block_count := mini(point_count, int(point_count / float(step))) + 1
	var aabbs := [] as Array[Rect2]
	var starts := PackedInt32Array()
	var ends := PackedInt32Array()
	aabbs.resize(block_count)
	starts.resize(block_count)
	ends.resize(block_count)
	var i := 0
	for idx: int in range(0, point_count - 1, step):
		var end_idx := mini(idx + block_size, point_count)
		aabbs[i] = PointUtil.compute_aabb_2d(points.slice(idx, end_idx))
		starts[i] = idx
		ends[i] = end_idx
		i += 1
	return {"aabbs": aabbs, "starts": starts, "ends": ends}


# @AI:BLOCK tags=curve,bezier,build,split
# @AI:SPARE
## Curve3D through points; in/out derived by Catmull-Rom -> cubic bezier conversion
static func build_curve3d(
	points        : PackedVector3Array,
	bake_interval : float = 0.05,
	tension       : float = 1.0
) -> Curve3D:
	var point_count := points.size()
	assert(point_count >= 2, "curve needs at least 2 samples")
	assert(tension >= 0.0, "tension must be non-negative")
	var curve := Curve3D.new()
	curve.bake_interval = bake_interval
	# @AI:WHY Catmull-Rom m_i = (p[i+1] - p[i-1]) / 2 maps to bezier with m_i / 3
	const CR_TO_BEZIER := 1.0 / 6.0
	const END_SCALE := 1.0 / 3.0
	var last := point_count - 1
	for i: int in range(point_count):
		var point := points[i]
		var in_dir := Vector3.ZERO
		var out_dir := Vector3.ZERO
		if i == 0:
			out_dir = (points[1] - points[0]) * (tension * END_SCALE)
		elif i == last:
			in_dir = (points[last - 1] - points[last]) * (tension * END_SCALE)
		else:
			var tangent := (points[i + 1] - points[i - 1]) * (tension * CR_TO_BEZIER)
			out_dir = tangent
			in_dir = -tangent
		curve.add_point(point, in_dir, out_dir)
	return curve


# @AI:SPARE
## de Casteljau split of a single-segment cubic curve at t
static func split_curve3d(curve: Curve3D, t: float) -> Array[Curve3D]:
	assert(curve.get_point_count() == 2, "split needs a 2-point cubic curve")
	assert(0.0 <= t and t <= 1.0, "t must be in [0, 1]")
	var p0 := curve.get_point_position(0)
	var p1 := p0 + curve.get_point_out(0)
	var p3 := curve.get_point_position(1)
	var p2 := p3 + curve.get_point_in(1)
	var q0 := p0.lerp(p1, t)
	var q1 := p1.lerp(p2, t)
	var q2 := p2.lerp(p3, t)
	var r0 := q0.lerp(q1, t)
	var r1 := q1.lerp(q2, t)
	var s0 := r0.lerp(r1, t)
	var left := Curve3D.new()
	left.bake_interval = curve.bake_interval
	left.add_point(p0, Vector3.ZERO, q0 - p0)
	left.add_point(s0, r0 - s0, Vector3.ZERO)
	var right := Curve3D.new()
	right.bake_interval = curve.bake_interval
	right.add_point(s0, Vector3.ZERO, r1 - s0)
	right.add_point(p3, q2 - p3, Vector3.ZERO)
	var result := [] as Array[Curve3D]
	result.append(left)
	result.append(right)
	return result


# @AI:SPARE
## sub-curve between two normalized parameters
static func slice_curve3d(curve: Curve3D, from: float, to: float) -> Curve3D:
	assert(from < to, "from must be smaller than to")
	var first := split_curve3d(curve, from)
	return split_curve3d(first[1], to - from)[0]


# @AI:SPARE
## sampled cubic bezier; point_count >= 2 (points == segments + 1)
static func generate_cubic_bezier(
	p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3,
	point_count: int = 40
) -> PackedVector3Array:
	assert(point_count >= 2, "point_count must be >= 2")
	var curve_points := PackedVector3Array()
	curve_points.resize(point_count)
	var step := 1.0 / (point_count - 1)
	for i: int in range(point_count):
		var t := i * step
		var q0 := p0.lerp(p1, t)
		var q1 := p1.lerp(p2, t)
		var q2 := p2.lerp(p3, t)
		var r0 := q0.lerp(q1, t)
		var r1 := q1.lerp(q2, t)
		curve_points[i] = r0.lerp(r1, t)
	return curve_points


# @AI:SPARE
## sampled quadratic bezier in 2D: endpoints a/b, control point apex
static func generate_quadratic_bezier_2d(
	a          : Vector2,
	apex       : Vector2,
	b          : Vector2,
	point_count: int = 16
) -> PackedVector2Array:
	assert(point_count >= 2, "point_count must be >= 2")
	var points := PackedVector2Array()
	points.resize(point_count)
	for i: int in range(point_count):
		var t := i / float(point_count - 1)
		var it := 1.0 - t
		points[i] = it * it * a + 2.0 * it * t * apex + t * t * b
	return points


# @AI:BLOCK tags=curve,arc,nearest,query
# @AI:SPARE
## prefix arclength table: table[i] == arclength from the first sample to points[i]
static func arc_length_table(points: PackedVector3Array) -> PackedFloat32Array:
	assert(points.size() >= 2, "curve needs at least 2 samples")
	var table := PackedFloat32Array()
	table.resize(points.size())
	table[0] = 0.0
	for i: int in range(1, points.size()):
		table[i] = table[i - 1] + points[i].distance_to(points[i - 1])
	return table


# @AI:SPARE
## binary search the arclength table; reuse one table for many queries
static func point_at_arc(
	points    : PackedVector3Array,
	arc_table : PackedFloat32Array,
	target_len: float
) -> Vector3:
	if target_len <= 0.0:
		return points[0]
	var total := arc_table[arc_table.size() - 1]
	if target_len >= total:
		return points[points.size() - 1]
	var lo := 0
	var hi := arc_table.size() - 1
	while lo + 1 < hi:
		var mid := (lo + hi) >> 1
		if arc_table[mid] <= target_len:
			lo = mid
		else:
			hi = mid
	var seg_len := arc_table[hi] - arc_table[lo]
	var f := (target_len - arc_table[lo]) / seg_len if seg_len > 0.0 else 0.0
	return points[lo].lerp(points[hi], f)


# @AI:SPARE
## position at arclength ratio t in [0, 1]; sparse samples still interpolate exactly
static func point_at_ratio(points: PackedVector3Array, t: float) -> Vector3:
	assert(points.size() >= 2, "curve needs at least 2 samples")
	if t <= 0.0:
		return points[0]
	if t >= 1.0:
		return points[points.size() - 1]
	var table := arc_length_table(points)
	var total := table[table.size() - 1]
	if total <= 0.001:
		return points[0]
	return point_at_arc(points, table, total * t)


# @AI:SPARE
## advance from_t by offset arclength (may be negative), result clamped to [0, 1]
static func ratio_after_arc_offset(arc_table: PackedFloat32Array, from_t: float, offset: float) -> float:
	var total_len := arc_table[arc_table.size() - 1]
	if total_len <= 0.0:
		return from_t
	return clampf((total_len * from_t + offset) / total_len, 0.0, 1.0)


# @AI:SPARE
## sampled index closest to arclength ratio t
static func nearest_sample_index(points: PackedVector3Array, t: float) -> int:
	var point_count := points.size()
	assert(point_count >= 2, "curve needs at least 2 samples")
	assert(0.0 <= t and t <= 1.0, "t must be in [0, 1]")
	if t <= 0.0:
		return 0
	if t >= 1.0:
		return point_count - 1
	var total_len := 0.0
	for i: int in range(1, point_count):
		total_len += points[i].distance_to(points[i - 1])
	var target_len := total_len * t
	var accum := 0.0
	for i: int in range(1, point_count):
		var seg_len := points[i].distance_to(points[i - 1])
		accum += seg_len
		if accum >= target_len:
			if accum - target_len <= target_len - (accum - seg_len):
				return i
			return i - 1
	return point_count - 1


## closest point on a 3D polyline (y included)
# @AI:FN =>game/app/main_input.gd:_nearest_centerline_point
static func nearest_point_on_polyline_3d(points: PackedVector3Array, p: Vector3) -> Vector3:
	if points.is_empty():
		return p
	var best := points[0]
	var best_dist := INF
	for i: int in range(points.size() - 1):
		var a := points[i]
		var ab := points[i + 1] - a
		var frac := clampf((p - a).dot(ab) / maxf(ab.length_squared(), 1e-6), 0.0, 1.0)
		var candidate := a + ab * frac
		var dist := p.distance_squared_to(candidate)
		if dist < best_dist:
			best_dist = dist
			best = candidate
	return best


# @AI:SPARE
## closest point on a 2D polyline, plus its arclength ratio
# @AI:SCHEMA nearest: t:float ; point:Vector2
static func nearest_point_on_polyline_2d(points: PackedVector2Array, p: Vector2) -> Dictionary:
	assert(points.size() >= 2, "polyline needs at least 2 samples")
	var point_count := points.size()
	var seg_lens := PackedFloat32Array()
	seg_lens.resize(point_count - 1)
	var total_len := 0.0
	for i: int in range(1, point_count):
		var seg_len := points[i].distance_to(points[i - 1])
		seg_lens[i - 1] = seg_len
		total_len += seg_len
	if total_len <= 0.01:
		return {"t": 0.0, "point": points[0]}
	var min_dist := +INF
	var min_seg_idx := -1
	var min_seg_ratio := 0.0
	var min_point := points[0]
	for i: int in range(point_count - 1):
		var closest := Geometry2D.get_closest_point_to_segment(p, points[i], points[i + 1])
		var dist := p.distance_squared_to(closest)
		if dist < min_dist:
			min_dist = dist
			min_seg_idx = i
			min_seg_ratio = (
				points[i].distance_to(closest) / seg_lens[i]
				if seg_lens[i] > 0.0 else 0.0
			)
			min_point = closest
	if min_seg_idx < 0:
		return {"t": 0.0, "point": min_point}
	var accum := 0.0
	for i: int in range(min_seg_idx):
		accum += seg_lens[i]
	return {
		"t": (accum + seg_lens[min_seg_idx] * min_seg_ratio) / total_len,
		"point": min_point,
	}


# @AI:SPARE
## arclength ratio of the closest point on a 2D polyline
static func nearest_param_on_polyline_2d(points: PackedVector2Array, p: Vector2) -> float:
	return nearest_point_on_polyline_2d(points, p)["t"]
