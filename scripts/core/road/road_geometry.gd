class_name RoadGeometry
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=xz_geometry_utils|deps=point_hit.gd,point_util.gd|callers=road_graph.gd,road_mesh_builder.gd,traffic_light_system.gd,main.gd|risk=3
#@ai:tags=geometry,intersection,polyline,angle,distance
# @AI:INVARIANT helpers ignore y except at_height/bezier; node positions stay planar (y = 0)
# @AI:INVARIANT sampled curve points carry elevation in y; at_height ADDS the layer lift
# @AI:INVARIANT lateral = +90 deg left of travel in XZ; left side of a->b is +lateral

const EPS := 0.001
const MIN_LENGTH := 0.0001
const PARALLEL_EPS := 0.00001


# @AI:FN <=all sweep/marking code ; left of travel dir
static func lateral(dir: Vector3) -> Vector3:
	return Vector3(-dir.z, 0.0, dir.x)


# @AI:FN <=dead-end wall normals ; inverse of lateral
static func travel_from_lateral(lat: Vector3) -> Vector3:
	return Vector3(lat.z, 0.0, -lat.x)


# @AI:FN <=all layer writers ; lift a point that already carries its road elevation
static func at_height(p: Vector3, y: float) -> Vector3:
	return Vector3(p.x, p.y + y, p.z)


# @AI:FN <=curve sampling, corner fillets ; cubic bezier at t
static func bezier_point(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return p0 * (u * u * u) + p1 * (3.0 * u * u * t) + p2 * (3.0 * u * t * t) + p3 * (t * t * t)


# @AI:FN <=hull winding normalization ; +area == CCW
static func signed_area(poly: PackedVector2Array) -> float:
	var count := poly.size()
	var area := 0.0
	for i in count:
		var a := poly[i]
		var b := poly[(i + 1) % count]
		area += a.x * b.y - b.x * a.y
	return area * 0.5


# @AI:FN <=corner metrics ; XZ infinite-line intersection, miss when parallel
static func line_intersection(p1: Vector3, d1: Vector3, p2: Vector3, d2: Vector3) -> PointHit:
	var point := Geometry2DUtil.line_intersection_2d(
		Vector2(p1.x, p1.z), Vector2(d1.x, d1.z),
		Vector2(p2.x, p2.z), Vector2(d2.x, d2.z),
		PARALLEL_EPS
	)
	if not point.is_finite():
		return PointHit.miss()
	return PointHit.hit(Vector3(point.x, 0.0, point.y))


# @AI:BLOCK tags=station,arc.clip,bezier.param,param.between
# @AI:FN <=clip_curve, road_mesh_base._curve_dir_at ; segment index whose span holds s
# @AI:INVARIANT returns i in [0, cum.size()-2]: cum[i] <= s < cum[i+1] unless clamped
static func station_index(cum: PackedFloat32Array, s: float) -> int:
	var lo := 0
	var hi := maxi(cum.size() - 2, 0)
	while lo < hi:
		var mid := (lo + hi) / 2
		if cum[mid + 1] <= s:
			lo = mid + 1
		else:
			hi = mid
	return lo


# @AI:FN <=clip_curve, road_mesh_base end frames ; point at arclength s on a sampled curve
static func point_at_station(curve: CurveSample, s: float) -> Vector3:
	var points := curve.points
	if points.is_empty():
		return Vector3.ZERO
	if curve.cum.size() != points.size():
		var fallback := clip_polyline(points, maxf(s, 0.0), curve.total)
		return fallback[0] if not fallback.is_empty() else points[0]
	if s <= 0.0:
		return points[0]
	var last := points.size() - 1
	if s >= curve.cum[last]:
		return points[last]
	return _lerp_station(points, curve.cum, station_index(curve.cum, s), s)


# @AI:FN <=tree scatter and other monotonic samplers ; binary search bounded by a hint
static func station_index_from(cum: PackedFloat32Array, s: float, hint: int) -> int:
	var last := maxi(cum.size() - 2, 0)
	if last <= 0:
		return 0
	var i := clampi(hint, 0, last)
	while i > 0 and cum[i] > s:
		i -= 1
	while i < last and cum[i + 1] <= s:
		i += 1
	return i


# @AI:FN <=TreePropGenerator._collect ; point at s using a caller kept segment hint
# @AI:INVARIANT identical result to point_at_station, the hint only narrows the search
static func point_at_station_from(curve: CurveSample, s: float, hint: int) -> Vector3:
	var points := curve.points
	var cum := curve.cum
	if points.is_empty() or cum.size() != points.size():
		return point_at_station(curve, s)
	if s <= 0.0:
		return points[0]
	var last := points.size() - 1
	if s >= cum[last]:
		return points[last]
	return _lerp_station(points, cum, station_index_from(cum, s, hint), s)


# @AI:FN <=point_at_station, clip_curve ; linear interpolation inside one station span
static func _lerp_station(points: PackedVector3Array, cum: PackedFloat32Array, i: int, s: float) -> Vector3:
	var span := cum[i + 1] - cum[i]
	if span < MIN_LENGTH:
		return points[i]
	return points[i].lerp(points[i + 1], clampf((s - cum[i]) / span, 0.0, 1.0))


# @AI:FN <=road_topology._curve_param, _collect_crossings, _collect_curve_crossings
# @AI:WHY adaptive sampling is not uniform in t: the index fraction must be mapped through params
# @AI:BOUNDARY a curve without params falls back to the uniform index fraction
static func param_between(curve: CurveSample, i: int, frac: float) -> float:
	var params := curve.params
	if params.size() != curve.points.size() or i < 0 or i + 1 >= params.size():
		return (float(i) + frac) / maxf(float(curve.points.size() - 1), 1.0)
	return lerpf(params[i], params[i + 1], frac)


static func refine_planar_param(curve: CurveSample, point: Vector3, t: float) -> float:
	var start_acceleration := (curve.p0 - 2.0 * curve.ctrl_a + curve.ctrl_b) * 6.0
	var end_acceleration := (curve.ctrl_a - 2.0 * curve.ctrl_b + curve.p3) * 6.0
	# The sampled segment supplies the starting parameter for the closest point on the cubic.
	for iteration in 3:
		var offset := curve.p0.bezier_interpolate(curve.ctrl_a, curve.ctrl_b, curve.p3, t) - point
		var velocity := curve.p0.bezier_derivative(curve.ctrl_a, curve.ctrl_b, curve.p3, t)
		var acceleration := start_acceleration.lerp(end_acceleration, t)
		offset.y = 0.0
		velocity.y = 0.0
		acceleration.y = 0.0
		var curvature := velocity.length_squared() + offset.dot(acceleration)
		if curvature <= EPS:
			break
		t = clampf(t - offset.dot(velocity) / curvature, 0.0, 1.0)
	return t


# @AI:FN <=road_topology._arc_at_param, split_edge elevation ; arclength at bezier t
# @AI:WHY the inverse of param_between: trims and guards are metres, a t of a sample is not
# @AI:BOUNDARY a curve without params or cum falls back to the uniform index mapping
static func station_at_param(curve: CurveSample, t: float) -> float:
	var params := curve.params
	var cum := curve.cum
	if params.size() != curve.points.size() or cum.size() != params.size() or params.size() < 2:
		return clampf(t, 0.0, 1.0) * curve.total
	var last := params.size() - 1
	if t <= params[0]:
		return 0.0
	if t >= params[last]:
		return cum[last]
	var lo := 0
	var hi := last
	while lo + 1 < hi:
		var mid := (lo + hi) >> 1
		if params[mid] <= t:
			lo = mid
		else:
			hi = mid
	var span := params[lo + 1] - params[lo]
	if span < MIN_LENGTH:
		return cum[lo]
	return lerpf(cum[lo], cum[lo + 1], (t - params[lo]) / span)


# @AI:FN <=sweep/markings/selection ; arclength clip using the cached prefix lengths
# @AI:INVARIANT output equals clip_polyline(points, from_s, to_s) for sampled curves
static func clip_curve(curve: CurveSample, from_s: float, to_s: float) -> PackedVector3Array:
	var points := curve.points
	if points.size() < 2 or curve.cum.size() != points.size():
		return clip_polyline(points, maxf(from_s, 0.0), to_s)
	var result: PackedVector3Array = []
	if to_s <= from_s:
		return result
	var lo := station_index(curve.cum, from_s)
	var hi := station_index(curve.cum, to_s)
	result.append(point_at_station(curve, from_s))
	for i in range(lo + 1, hi + 1):
		if points[i].distance_to(result[result.size() - 1]) >= MIN_LENGTH:
			result.append(points[i])
	if to_s > curve.cum[hi] + MIN_LENGTH:
		var end_point := point_at_station(curve, to_s)
		if end_point.distance_to(result[result.size() - 1]) >= MIN_LENGTH:
			result.append(end_point)
	return result


# @AI:FN <=sweep/markings/selection ; arclength clip, interpolates both ends exactly
static func clip_polyline(points: PackedVector3Array, from_s: float, to_s: float) -> PackedVector3Array:
	var result: PackedVector3Array = []
	var acc := 0.0
	var started := false

	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var seg_len := a.distance_to(b)
		if seg_len < MIN_LENGTH:
			continue
		var seg_start := acc
		var seg_end := acc + seg_len
		acc = seg_end
		if seg_end <= from_s:
			continue
		if seg_start >= to_s:
			break
		if not started:
			if from_s <= seg_start:
				result.append(a)
			else:
				result.append(a.lerp(b, clampf((from_s - seg_start) / seg_len, 0.0, 1.0)))
			started = true
		if to_s <= seg_end:
			result.append(a.lerp(b, clampf((to_s - seg_start) / seg_len, 0.0, 1.0)))
			return result
		result.append(b)

	return result


# @AI:FN <=road_topology.gd weld/absorb gates, chain_builder.gd clearance ; 3D point-segment distance
static func distance_to_segment(p: Vector3, a: Vector3, b: Vector3) -> float:
	var ab := b - a
	var length_sq := maxf(ab.length_squared(), MIN_LENGTH)
	var t := clampf((p - a).dot(ab) / length_sq, 0.0, 1.0)
	return p.distance_to(a + ab * t)


# @AI:FN <=main.gd picks ; XZ distance, ignores marker lift
static func flat_distance(a: Vector3, b: Vector3) -> float:
	return PointUtil.point_to_xz(a).distance_to(PointUtil.point_to_xz(b))


# @AI:FN <=tangent setters ; y forced 0, near-zero stays ZERO
static func flat_normalized(v: Vector3) -> Vector3:
	var flat := Vector3(v.x, 0.0, v.z)
	if flat.length() < EPS:
		return Vector3.ZERO
	return flat.normalized()


# @AI:BLOCK tags=arm.outward,tangent
# @AI:FN <=road_topology._arm_outward, lane_graph._outward ; curve tangent leaving node_id
# @AI:INVARIANT ZERO when curve is null or node_id is neither end
static func arm_outward_curve(curve: CurveSample, node_id: int) -> Vector3:
	if curve == null:
		return Vector3.ZERO
	if node_id == curve.a:
		return curve.start_dir
	if node_id == curve.b:
		return -curve.end_dir
	return Vector3.ZERO


# @AI:FN <=main_ui.gd:_arm_outward, road_topology_base.gd:_arm_outward, road_mesh_builder.gd:_raw_outward ; flat unit chord tip minus base, ZERO when degenerate
static func arm_outward_chord(tip: Vector3, base: Vector3) -> Vector3:
	var dir := Vector3(tip.x - base.x, 0.0, tip.z - base.z)
	if dir.length() < EPS:
		return Vector3.ZERO
	return dir.normalized()
