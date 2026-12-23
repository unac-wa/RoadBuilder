class_name Geometry2DUtil

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=geometry.2d|deps=none|callers=junction_geometry_util.gd,curve_util.gd,road_polygon.gd,road_geometry.gd,junction_hull.gd,junction_setback.gd|risk=2
#@ai:tags=geometry,polyline,intersect,distance,offset,bezier,polygon
# @AI:INVARIANT plane=Vector2(x=world.x ,y=world.z) ; y untouched
# @AI:INVARIANT all members static ; no instance state
# @AI:INVARIANT no business semantics ; engine independent
# @AI:CONSTRAINT degenerate input -> ZERO / INF / empty ; never NaN

# @AI:VAR eps: degeneracy tolerance shared by all geometry checks
const EPS := 1e-6


# @AI:SCHEMA SegmentHit: kind:Kind ; point:Vector2 ; other:Vector2 ; lambda:float ; mu:float
# @AI:INVARIANT POINT -> point ; OVERLAP -> interval point..other ; lambda ,mu belong to point
class SegmentHit:
	enum Kind { NONE, POINT, OVERLAP }

	var kind: Kind = Kind.NONE

	var point := Vector2.ZERO
	var other := Vector2.ZERO

	var lambda := 0.0
	var mu := 0.0


# @AI:SCHEMA PolylineSample: segment:int ; lambda:float ; param:float ; point:Vector2
# @AI:INVARIANT param = cumulative arc / total ; lambda = ratio inside segment
class PolylineSample:
	var segment := 0

	var lambda := 0.0
	var param := 0.0

	var point := Vector2.ZERO


# @AI:BLOCK tags=cross,normal,vec2

# @AI:WHY orthogonal() = (y,-x) ; XZ left side ; EPS gate rejects noise directions
static func left_normal(dir: Vector2) -> Vector2:
	return safe_normalized(dir.orthogonal())


# @AI:CONSTRAINT below EPS -> ZERO ; normalized() alone keeps noise directions
static func safe_normalized(v: Vector2) -> Vector2:
	if v.length_squared() <= EPS * EPS:
		return Vector2.ZERO
	return v.normalized()


# @AI:BLOCK tags=distance,project,witness

# @AI:INVARIANT lambda in [0,1] ; 0 on degenerate segment
static func closest_param_on_segment(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var length_sq := ab.length_squared()
	if length_sq <= EPS * EPS:
		return 0.0
	return clampf((p - a).dot(ab) / length_sq, 0.0, 1.0)


static func closest_point_on_segment(p: Vector2, a: Vector2, b: Vector2) -> Vector2:
	return a + (b - a) * closest_param_on_segment(p, a, b)


static func distance_point_segment(p: Vector2, a: Vector2, b: Vector2) -> float:
	return p.distance_to(closest_point_on_segment(p, a, b))


# @AI:WHY unclamped ; foot may fall outside the segment
static func closest_point_on_line(p: Vector2, a: Vector2, b: Vector2) -> Vector2:
	var ab := b - a
	var length_sq := ab.length_squared()
	if length_sq <= EPS * EPS:
		return a
	return a + ab * ((p - a).dot(ab) / length_sq)


# @AI:WHY parallel pairs fall back to endpoint clamp ; no division by zero
# @AI:SCHEMA returns Vector2(lambda_a ,mu_b) ; both in [0,1]
static func segment_closest_params(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2) -> Vector2:
	var da := a1 - a0
	var db := b1 - b0

	var len_a_sq := da.length_squared()
	var len_b_sq := db.length_squared()

	if len_a_sq <= EPS * EPS and len_b_sq <= EPS * EPS:
		return Vector2.ZERO

	if len_a_sq <= EPS * EPS:
		return Vector2(0.0, closest_param_on_segment(a0, b0, b1))

	if len_b_sq <= EPS * EPS:
		return Vector2(closest_param_on_segment(b0, a0, a1), 0.0)

	var offset := a0 - b0
	var proj := da.dot(db)
	var proj_a := da.dot(offset)
	var proj_b := db.dot(offset)
	var denom := len_a_sq * len_b_sq - proj * proj

	var lambda := 0.0
	var mu := 0.0

	if denom > EPS * EPS * len_a_sq * len_b_sq:
		lambda = clampf((proj * proj_b - proj_a * len_b_sq) / denom, 0.0, 1.0)

	mu = (proj * lambda + proj_b) / len_b_sq

	if mu < 0.0:
		mu = 0.0
		lambda = clampf(-proj_a / len_a_sq, 0.0, 1.0)
	elif mu > 1.0:
		mu = 1.0
		lambda = clampf((proj - proj_a) / len_a_sq, 0.0, 1.0)

	return Vector2(lambda, mu)


static func distance_segment_segment(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2) -> float:
	var params := segment_closest_params(a0, a1, b0, b1)
	var point_a := a0 + (a1 - a0) * params.x
	var point_b := b0 + (b1 - b0) * params.y
	return point_a.distance_to(point_b)


# @AI:INVARIANT empty -> INF ; single vertex -> point distance
static func distance_point_polyline(p: Vector2, pts: PackedVector2Array) -> float:
	if pts.is_empty():
		return INF
	if pts.size() == 1:
		return p.distance_to(pts[0])

	var best := INF
	for i in range(pts.size() - 1):
		var current := distance_point_segment(p, pts[i], pts[i + 1])
		if current < best:
			best = current
	return best


# @AI:INVARIANT brute force segment pairs ; exits at EPS ; empty -> INF
static func distance_polyline_polyline(a: PackedVector2Array, b: PackedVector2Array) -> float:
	if a.is_empty() or b.is_empty():
		return INF

	if a.size() == 1 and b.size() == 1:
		return a[0].distance_to(b[0])
	if a.size() == 1:
		return distance_point_polyline(a[0], b)
	if b.size() == 1:
		return distance_point_polyline(b[0], a)

	var best := INF
	for i in range(a.size() - 1):
		for j in range(b.size() - 1):
			var current := distance_segment_segment(a[i], a[i + 1], b[j], b[j + 1])
			if current < best:
				best = current
				if best <= EPS:
					return best
	return best


# @AI:BLOCK tags=intersect,overlap,ray

# @AI:FN <=curve_util 旧 line_hit_2d, road_geometry.line_intersection, junction_hull.nose_polygon ; infinite-line hit, Vector2.INF when parallel
# @AI:WHY eps is a parameter: callers treat near-parallel differently
static func line_intersection_2d(p: Vector2, dir_p: Vector2, q: Vector2, dir_q: Vector2, eps := EPS) -> Vector2:
	var denom := dir_p.x * dir_q.y - dir_p.y * dir_q.x
	if absf(denom) < eps:
		return Vector2.INF
	var diff := q - p
	return p + dir_p * ((diff.x * dir_q.y - diff.y * dir_q.x) / denom)


# @AI:WHY near-parallel non-collinear -> NONE ; collinear -> OVERLAP
# @AI:HAZARD OVERLAP mu belongs to point ; not to other
static func segment_intersection(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2, eps := 1e-6) -> SegmentHit:
	var hit := SegmentHit.new()
	segment_intersection_into(a0, a1, b0, b1, hit, eps)
	return hit


# @AI:FN <=junction_hull.is_simple ; boolean twin of segment_intersection_into, no hit record
static func segments_intersect(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2, eps := 1e-6) -> bool:
	var da := a1 - a0
	var db := b1 - b0
	var length_a := da.length()
	var length_b := db.length()
	if length_a <= eps or length_b <= eps:
		return false
	var denom := da.cross(db)
	var offset := b0 - a0
	if absf(denom) > eps * length_a * length_b:
		var lambda := offset.cross(db) / denom
		var mu := offset.cross(da) / denom
		var lambda_slack := eps / length_a
		var mu_slack := eps / length_b
		if lambda < -lambda_slack or lambda > 1.0 + lambda_slack:
			return false
		if mu < -mu_slack or mu > 1.0 + mu_slack:
			return false
		return true
	if absf(da.cross(offset)) / length_a > eps:
		return false
	var tail := b1 - a0
	if absf(da.cross(tail)) / length_a > eps:
		return false
	var inv_len_a_sq := 1.0 / (length_a * length_a)
	var param_0 := offset.dot(da) * inv_len_a_sq
	var param_1 := tail.dot(da) * inv_len_a_sq
	return maxf(param_0, param_1) >= 0.0 and minf(param_0, param_1) <= 1.0


# @AI:FN <=junction_setback._polyline_hit, _polylines_cross_after ; allocation free variant reusing hit
# @AI:INVARIANT writes hit exactly like segment_intersection ; returns hit.kind != NONE
# @AI:INVARIANT near collinear distance keeps the EPS dead-line branch and cached da/offset
static func segment_intersection_into(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2, hit: SegmentHit, eps := 1e-6) -> bool:
	hit.kind = SegmentHit.Kind.NONE
	hit.point = Vector2.ZERO
	hit.other = Vector2.ZERO
	hit.lambda = 0.0
	hit.mu = 0.0

	var da := a1 - a0
	var db := b1 - b0

	var length_a := da.length()
	var length_b := db.length()

	if length_a <= eps or length_b <= eps:
		return false

	var denom := da.cross(db)
	var offset := b0 - a0

	if absf(denom) > eps * length_a * length_b:
		var lambda := offset.cross(db) / denom
		var mu := offset.cross(da) / denom

		var lambda_slack := eps / length_a
		var mu_slack := eps / length_b

		if lambda < -lambda_slack or lambda > 1.0 + lambda_slack:
			return false
		if mu < -mu_slack or mu > 1.0 + mu_slack:
			return false

		hit.kind = SegmentHit.Kind.POINT
		hit.lambda = clampf(lambda, 0.0, 1.0)
		hit.mu = clampf(mu, 0.0, 1.0)
		hit.point = a0 + da * hit.lambda
		return true

	# @AI:WHY near-parallel ; only a collinear pair can share points
	# @AI:WHY inline _distance_point_line with cached da/length_a/offset ; b1 - a0 kept direct
	var dist_0 := 0.0
	if length_a <= EPS:
		dist_0 = b0.distance_to(a0)
	else:
		dist_0 = absf(da.cross(offset)) / length_a
	if dist_0 > eps:
		return false
	var dist_1 := 0.0
	if length_a <= EPS:
		dist_1 = b1.distance_to(a0)
	else:
		dist_1 = absf(da.cross(b1 - a0)) / length_a
	if dist_1 > eps:
		return false

	var inv_len_a_sq := 1.0 / (length_a * length_a)
	var param_0 := offset.dot(da) * inv_len_a_sq
	var param_1 := (b1 - a0).dot(da) * inv_len_a_sq

	var low := maxf(minf(param_0, param_1), 0.0)
	var high := minf(maxf(param_0, param_1), 1.0)

	if high < low:
		return false

	if (high - low) * length_a <= eps:
		var point := a0 + da * low
		hit.kind = SegmentHit.Kind.POINT
		hit.lambda = low
		hit.mu = closest_param_on_segment(point, b0, b1)
		hit.point = point
		return true

	var start := a0 + da * low
	hit.kind = SegmentHit.Kind.OVERLAP
	hit.lambda = low
	hit.mu = closest_param_on_segment(start, b0, b1)
	hit.point = start
	hit.other = a0 + da * high
	return true


# @AI:SCHEMA returns Vector2(t ,u) ; t on dir ,u in [0,1] ; miss -> (INF ,INF)
# @AI:CONSTRAINT t >= 0 required ; parallel or collinear -> miss
static func ray_segment_intersection(origin: Vector2, dir: Vector2, a: Vector2, b: Vector2, eps := 1e-6) -> Vector2:
	var segment := b - a

	var dir_length := dir.length()
	var segment_length := segment.length()

	if dir_length <= eps or segment_length <= eps:
		return Vector2(INF, INF)

	var denom := dir.cross(segment)
	if absf(denom) <= eps * dir_length * segment_length:
		return Vector2(INF, INF)

	var offset := a - origin
	var t := offset.cross(segment) / denom
	var u := offset.cross(dir) / denom

	if t < -eps / dir_length:
		return Vector2(INF, INF)
	if u < -eps / segment_length or u > 1.0 + eps / segment_length:
		return Vector2(INF, INF)

	return Vector2(t, u)


# @AI:INVARIANT hit points deduped at eps ; polyline order preserved
static func segment_polyline_intersections(pts: PackedVector2Array, a: Vector2, b: Vector2, eps := 1e-6) -> PackedVector2Array:
	var result := PackedVector2Array()

	if pts.size() < 2:
		return result

	for i in range(pts.size() - 1):
		var hit := segment_intersection(a, b, pts[i], pts[i + 1], eps)
		if hit.kind == SegmentHit.Kind.NONE:
			continue
		if not _contains_point_within(result, hit.point, eps):
			result.append(hit.point)
		if hit.kind == SegmentHit.Kind.OVERLAP and not _contains_point_within(result, hit.other, eps):
			result.append(hit.other)

	return result


# @AI:BLOCK tags=arc,param,slice

# @AI:INVARIANT size = vertices ; entry 0 = 0
static func polyline_cumulative_lengths(pts: PackedVector2Array) -> PackedFloat32Array:
	var result := PackedFloat32Array()

	if pts.is_empty():
		return result

	result.resize(pts.size())
	result[0] = 0.0

	for i in range(1, pts.size()):
		result[i] = result[i - 1] + pts[i].distance_to(pts[i - 1])

	return result


static func polyline_length(pts: PackedVector2Array) -> float:
	if pts.size() < 2:
		return 0.0

	var cumulative := polyline_cumulative_lengths(pts)
	return cumulative[cumulative.size() - 1]


# @AI:WHY caller owns the table ; many queries reuse one build
# @AI:CONSTRAINT cumulative size = vertices ; mismatched table falls back
static func polyline_locate_with(pts: PackedVector2Array, cumulative: PackedFloat32Array, t: float) -> PolylineSample:
	var sample := PolylineSample.new()

	if pts.is_empty():
		return sample

	if pts.size() == 1:
		sample.point = pts[0]
		return sample

	if cumulative.size() != pts.size():
		return polyline_locate(pts, t)

	var total := cumulative[cumulative.size() - 1]
	var clamped_t := clampf(t, 0.0, 1.0)
	var segment_count := pts.size() - 1

	sample.param = clamped_t

	if total <= EPS:
		sample.point = pts[0]
		return sample

	var target := total * clamped_t
	var segment := segment_count - 1
	for i in range(segment_count):
		if target < cumulative[i + 1] - EPS:
			segment = i
			break

	var segment_length := cumulative[segment + 1] - cumulative[segment]

	sample.segment = segment

	if segment_length <= EPS:
		sample.point = pts[segment]
		return sample

	sample.lambda = clampf((target - cumulative[segment]) / segment_length, 0.0, 1.0)
	sample.point = pts[segment].lerp(pts[segment + 1], sample.lambda)
	return sample


# @AI:WHY exact vertex param goes to following segment ; split stays unambiguous
static func polyline_locate(pts: PackedVector2Array, t: float) -> PolylineSample:
	return polyline_locate_with(pts, polyline_cumulative_lengths(pts), t)


static func polyline_point_at(pts: PackedVector2Array, t: float) -> Vector2:
	return polyline_locate(pts, t).point


# @AI:WHY total comes from the caller table ; no rebuild per query
static func polyline_arc_at_with(pts: PackedVector2Array, cumulative: PackedFloat32Array, t: float) -> float:
	if cumulative.size() != pts.size() or cumulative.is_empty():
		return polyline_length(pts) * clampf(t, 0.0, 1.0)

	return cumulative[cumulative.size() - 1] * clampf(t, 0.0, 1.0)


static func polyline_arc_at(pts: PackedVector2Array, t: float) -> float:
	return polyline_length(pts) * clampf(t, 0.0, 1.0)


# @AI:WHY closed form ; total length 0 -> 0
static func polyline_param_at_arc_with(pts: PackedVector2Array, cumulative: PackedFloat32Array, arc: float) -> float:
	var total := 0.0

	if cumulative.size() == pts.size() and not cumulative.is_empty():
		total = cumulative[cumulative.size() - 1]
	else:
		total = polyline_length(pts)

	if total <= EPS:
		return 0.0

	return clampf(arc / total, 0.0, 1.0)


static func polyline_param_at_arc(pts: PackedVector2Array, arc: float) -> float:
	return polyline_param_at_arc_with(pts, polyline_cumulative_lengths(pts), arc)


# @AI:INVARIANT nearest segment sample ; param stays 0 when total = 0
# @AI:CONSTRAINT cumulative size = vertices ; mismatched table falls back
static func polyline_locate_nearest_with(pts: PackedVector2Array, cumulative: PackedFloat32Array, p: Vector2) -> PolylineSample:
	var sample := PolylineSample.new()

	if pts.is_empty():
		return sample

	if pts.size() == 1:
		sample.point = pts[0]
		return sample

	if cumulative.size() != pts.size():
		return polyline_locate_nearest(pts, p)

	var total := cumulative[cumulative.size() - 1]
	var best_distance_sq := INF

	for i in range(pts.size() - 1):
		var lambda := closest_param_on_segment(p, pts[i], pts[i + 1])
		var candidate := pts[i].lerp(pts[i + 1], lambda)
		var distance_sq := p.distance_squared_to(candidate)
		if distance_sq >= best_distance_sq:
			continue
		best_distance_sq = distance_sq

		sample.segment = i
		sample.lambda = lambda
		sample.point = candidate

		if total > EPS:
			var segment_length := cumulative[i + 1] - cumulative[i]
			sample.param = clampf((cumulative[i] + lambda * segment_length) / total, 0.0, 1.0)

	return sample


static func polyline_locate_nearest(pts: PackedVector2Array, p: Vector2) -> PolylineSample:
	return polyline_locate_nearest_with(pts, polyline_cumulative_lengths(pts), p)


# @AI:WHY direction of the located segment ; vertex tangents leave along next segment
static func polyline_tangent_at(pts: PackedVector2Array, t: float) -> Vector2:
	if pts.size() < 2:
		return Vector2.ZERO

	var sample := polyline_locate(pts, t)
	return safe_normalized(pts[sample.segment + 1] - pts[sample.segment])


# @AI:HAZARD duplicate endpoints suppressed when a sample lands on a vertex
# @AI:CONSTRAINT cumulative size = vertices ; mismatched table falls back
static func polyline_slice_with(pts: PackedVector2Array, cumulative: PackedFloat32Array, t0: float, t1: float) -> PackedVector2Array:
	var result := PackedVector2Array()

	if pts.size() < 2:
		return result

	var start_param := minf(t0, t1)
	var end_param := maxf(t0, t1)

	var start_sample := polyline_locate_with(pts, cumulative, start_param)
	var end_sample := polyline_locate_with(pts, cumulative, end_param)

	result.append(start_sample.point)

	for i in range(start_sample.segment + 1, end_sample.segment + 1):
		var vertex := pts[i]
		if vertex.distance_squared_to(result[result.size() - 1]) > EPS * EPS:
			result.append(vertex)

	if end_sample.point.distance_squared_to(result[result.size() - 1]) > EPS * EPS:
		result.append(end_sample.point)

	return result


static func polyline_slice(pts: PackedVector2Array, t0: float, t1: float) -> PackedVector2Array:
	return polyline_slice_with(pts, polyline_cumulative_lengths(pts), t0, t1)


# @AI:INVARIANT two pieces ; [0,t] then [t,1]
static func polyline_split(pts: PackedVector2Array, t: float) -> Array[PackedVector2Array]:
	var pieces: Array[PackedVector2Array] = []
	pieces.append(polyline_slice(pts, 0.0, t))
	pieces.append(polyline_slice(pts, t, 1.0))
	return pieces


# @AI:INVARIANT input untouched ; new packed array returned
static func polyline_reversed(pts: PackedVector2Array) -> PackedVector2Array:
	var result := PackedVector2Array()
	result.resize(pts.size())

	for i in range(pts.size()):
		result[i] = pts[pts.size() - 1 - i]

	return result


# @AI:BLOCK tags=miter,offset,curvature

# @AI:WHY U-turn sum below sigma -> outgoing direction ; avoids NaN
static func vertex_bisector(dir_prev: Vector2, dir_next: Vector2, sigma := 1e-4) -> Vector2:
	var prev_dir := safe_normalized(dir_prev)
	var next_dir := safe_normalized(dir_next)
	var sum := prev_dir + next_dir

	if sum.length() < sigma:
		return next_dir

	return sum.normalized()


# @AI:WHY miter dir = normalized sum of left normals ; cos(half) from dot
# @AI:CONSTRAINT miter over limit or folded corner -> two bevel points
static func offset_corner_points(vertex: Vector2, dir_prev: Vector2, dir_next: Vector2, signed_offset: float, miter_limit: float) -> PackedVector2Array:
	var result := PackedVector2Array()

	if absf(signed_offset) <= EPS:
		result.append(vertex)
		return result

	var prev_normal := left_normal(dir_prev)
	var next_normal := left_normal(dir_next)

	var bevel_prev := vertex + prev_normal * signed_offset
	var bevel_next := vertex + next_normal * signed_offset
	var miter_dir := prev_normal + next_normal

	if miter_dir.length() <= EPS:
		result.append(bevel_prev)
		result.append(bevel_next)
		return result

	miter_dir = miter_dir.normalized()

	var cos_half := miter_dir.dot(prev_normal)
	if cos_half <= EPS:
		result.append(bevel_prev)
		result.append(bevel_next)
		return result

	var miter_length := absf(signed_offset) / cos_half
	if miter_length > absf(miter_limit):
		result.append(bevel_prev)
		result.append(bevel_next)
		return result

	result.append(vertex + miter_dir * (signed_offset / cos_half))
	return result


# @AI:BOUNDARY open polylines only ; one offset corner per interior vertex
static func polyline_offset(pts: PackedVector2Array, signed_offset: float, miter_limit: float) -> PackedVector2Array:
	var result := PackedVector2Array()

	if pts.size() < 2:
		return result

	var segment_count := pts.size() - 1

	var first_dir := pts[1] - pts[0]
	result.append(pts[0] + left_normal(first_dir) * signed_offset)

	for i in range(1, segment_count):
		var dir_prev := pts[i] - pts[i - 1]
		var dir_next := pts[i + 1] - pts[i]
		result.append_array(offset_corner_points(pts[i], dir_prev, dir_next, signed_offset, miter_limit))

	var last_dir := pts[segment_count] - pts[segment_count - 1]
	result.append(pts[segment_count] + left_normal(last_dir) * signed_offset)

	return result


# @AI:INVARIANT collinear -> INF ; radius from |ab||bc||ca|/(4*area)
static func circumradius(a: Vector2, b: Vector2, c: Vector2) -> float:
	var area2 := absf((b - a).cross(c - a))
	if area2 <= EPS:
		return INF

	return a.distance_to(b) * b.distance_to(c) * c.distance_to(a) / (2.0 * area2)


# @AI:WHY e = l^2/(8R) ; longer adjacent segment ; collinear vertex -> 0
static func polyline_max_chord_height(pts: PackedVector2Array) -> float:
	var max_height := 0.0

	if pts.size() < 3:
		return max_height

	for i in range(1, pts.size() - 1):
		var radius := circumradius(pts[i - 1], pts[i], pts[i + 1])
		if radius == INF:
			continue

		var length_prev := pts[i - 1].distance_to(pts[i])
		var length_next := pts[i].distance_to(pts[i + 1])
		var segment_length := maxf(length_prev, length_next)
		var height := segment_length * segment_length / (8.0 * radius)

		if height > max_height:
			max_height = height

	return max_height


# @AI:BLOCK tags=centroid,pca,cluster,polar

# @AI:INVARIANT empty -> ZERO
static func points_centroid(points: PackedVector2Array) -> Vector2:
	if points.is_empty():
		return Vector2.ZERO

	var sum := Vector2.ZERO
	for point in points:
		sum += point

	return sum / float(points.size())


# @AI:INVARIANT lambda1 >= lambda2 ; unused axes return 0
static func pca_eigenvalues(points: PackedVector2Array) -> Vector2:
	if points.is_empty():
		return Vector2.ZERO

	var mean := points_centroid(points)
	var var_x := 0.0
	var var_y := 0.0
	var covariance := 0.0

	for point in points:
		var offset := point - mean
		var_x += offset.x * offset.x
		var_y += offset.y * offset.y
		covariance += offset.x * offset.y

	var count := float(points.size())
	var_x /= count
	var_y /= count
	covariance /= count

	var half_trace := (var_x + var_y) * 0.5
	var determinant := var_x * var_y - covariance * covariance
	var discriminant := sqrt(maxf(half_trace * half_trace - determinant, 0.0))

	return Vector2(half_trace + discriminant, maxf(half_trace - discriminant, 0.0))


# @AI:WHY transitive closure via union-find ; root = smallest index
# @AI:INVARIANT groups ordered by smallest index ; indices ascending
static func group_by_proximity(points: PackedVector2Array, rho: float) -> Array[PackedInt32Array]:
	var groups: Array[PackedInt32Array] = []
	var count := points.size()

	if count == 0:
		return groups

	var parent := PackedInt32Array()
	parent.resize(count)
	for i in range(count):
		parent[i] = i

	var radius_sq := rho * rho

	for i in range(count):
		for j in range(i + 1, count):
			if points[i].distance_squared_to(points[j]) > radius_sq:
				continue
			var root_i := _union_find_root(parent, i)
			var root_j := _union_find_root(parent, j)
			if root_i == root_j:
				continue
			if root_i < root_j:
				parent[root_j] = root_i
			else:
				parent[root_i] = root_j

	var roots := PackedInt32Array()
	roots.resize(count)
	for i in range(count):
		roots[i] = _union_find_root(parent, i)

	for i in range(count):
		if roots[i] != i:
			continue
		var group := PackedInt32Array()
		for j in range(count):
			if roots[j] == i:
				group.append(j)
		groups.append(group)

	return groups


# @AI:INVARIANT keys angle ,distance ,index ; deterministic order
static func polar_sort_indices(points: PackedVector2Array, center: Vector2) -> PackedInt32Array:
	var count := points.size()

	var indices := PackedInt32Array()
	indices.resize(count)

	var angles := PackedFloat32Array()
	var distances := PackedFloat32Array()
	angles.resize(count)
	distances.resize(count)

	for i in range(count):
		var offset := points[i] - center
		indices[i] = i
		angles[i] = atan2(offset.y, offset.x)
		distances[i] = offset.length_squared()

	# @AI:WHY insertion sort ; multi-key order and zero allocation
	for i in range(1, count):
		var current := indices[i]
		var j := i - 1
		while j >= 0 and _compare_polar_less(angles, distances, current, indices[j]):
			indices[j + 1] = indices[j]
			j -= 1
		indices[j + 1] = current

	return indices


static func polar_sorted_points(points: PackedVector2Array, center: Vector2) -> PackedVector2Array:
	var result := PackedVector2Array()
	var indices := polar_sort_indices(points, center)
	result.resize(indices.size())

	for i in range(indices.size()):
		result[i] = points[indices[i]]

	return result


# @AI:BLOCK tags=bezier,handle,g1

# @AI:INVARIANT zero derivative -> ZERO
static func cubic_bezier_tangent(p0: Vector2, c0: Vector2, c1: Vector2, p1: Vector2, s: float) -> Vector2:
	var t := clampf(s, 0.0, 1.0)
	var inv := 1.0 - t

	var derivative := (c0 - p0) * (3.0 * inv * inv) + (c1 - c0) * (6.0 * inv * t) + (p1 - c1) * (3.0 * t * t)
	return safe_normalized(derivative)


# @AI:WHY H = 4/3*d*tan(th/4)/tan(th/2) ; th 0 or PI -> 0
static func bezier_handle_length(cut_length: float, delta_theta: float) -> float:
	var theta := clampf(absf(delta_theta), 0.0, PI)
	var half_tan := tan(theta * 0.5)

	if half_tan <= EPS:
		return 0.0

	return (4.0 / 3.0) * absf(cut_length) * tan(theta * 0.25) / half_tan


# @AI:SCHEMA returns [p0 ,c0 ,c1 ,p1]
# @AI:CONSTRAINT handles capped at half chord ; prevents self-intersection
static func bezier_control_points(p0: Vector2, dir0: Vector2, p1: Vector2, dir1: Vector2, cut0: float, cut1: float) -> PackedVector2Array:
	var result := PackedVector2Array()

	var unit_0 := safe_normalized(dir0)
	var unit_1 := safe_normalized(dir1)
	var delta_theta := absf(unit_0.angle_to(-unit_1))

	var half_chord := p0.distance_to(p1) * 0.5
	var handle_0 := minf(bezier_handle_length(cut0, delta_theta), half_chord)
	var handle_1 := minf(bezier_handle_length(cut1, delta_theta), half_chord)

	result.append(p0)
	result.append(p0 + unit_0 * handle_0)
	result.append(p1 + unit_1 * handle_1)
	result.append(p1)
	return result


# @AI:INVARIANT sample_count + 1 points ; at least one segment
static func cubic_bezier_polyline(p0: Vector2, c0: Vector2, c1: Vector2, p1: Vector2, sample_count: int) -> PackedVector2Array:
	var result := PackedVector2Array()

	var count := maxi(sample_count, 1)
	for i in range(count + 1):
		result.append(p0.bezier_interpolate(c0, c1, p1, float(i) / float(count)))

	return result


# @AI:BLOCK tags=polygon,winding

# @AI:INVARIANT positive = CCW in XZ ; input not closed
static func polygon_signed_area(points: PackedVector2Array) -> float:
	if points.size() < 3:
		return 0.0

	var area := 0.0
	var count := points.size()

	for i in range(count):
		var current := points[i]
		var next := points[(i + 1) % count]
		area += current.x * next.y - next.x * current.y

	return area * 0.5


# @AI:INVARIANT input untouched ; new packed array returned
static func polygon_reversed(points: PackedVector2Array) -> PackedVector2Array:
	return polyline_reversed(points)


# @AI:FN <=road_polygon.normalize ; adjacent duplicates at delta dropped, then the closing duplicate
# @AI:INVARIANT first occurrence kept ; input order preserved
static func dedupe_ring_2d(points: PackedVector2Array, delta: float) -> PackedVector2Array:
	var limit := maxf(delta, EPS)
	var limit_sq := limit * limit
	var merged := PackedVector2Array()
	for point in points:
		if not merged.is_empty() and merged[merged.size() - 1].distance_squared_to(point) <= limit_sq:
			continue
		merged.append(point)
	if merged.size() >= 2 and merged[0].distance_squared_to(merged[merged.size() - 1]) <= limit_sq:
		merged.remove_at(merged.size() - 1)
	return merged


# @AI:BLOCK tags=helper,internal

# @AI:INVARIANT degenerate line -> point distance
static func _distance_point_line(p: Vector2, a: Vector2, b: Vector2) -> float:
	var ab := b - a
	var length := ab.length()
	if length <= EPS:
		return p.distance_to(a)
	return absf(ab.cross(p - a)) / length


static func _contains_point_within(points: PackedVector2Array, p: Vector2, eps: float) -> bool:
	for point in points:
		if point.distance_squared_to(p) <= eps * eps:
			return true
	return false


# @AI:CONSTRAINT read only ; no path compression
static func _union_find_root(parent: PackedInt32Array, index: int) -> int:
	var root := index
	while parent[root] != root:
		root = parent[root]
	return root


static func _compare_polar_less(angles: PackedFloat32Array, distances: PackedFloat32Array, left: int, right: int) -> bool:
	if angles[left] < angles[right]:
		return true
	if angles[left] > angles[right]:
		return false
	if distances[left] < distances[right]:
		return true
	if distances[left] > distances[right]:
		return false
	return left < right
