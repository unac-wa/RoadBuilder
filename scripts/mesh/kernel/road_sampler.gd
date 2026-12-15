class_name RoadSampler
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=adaptive_curve_sampler|deps=road_geometry.gd,sampled_cubic.gd|callers=road_fillet.gd,road_mesh_builder.gd,tests/test_mesh_kernel.gd|risk=3
#@ai:tags=curve,sample,sagitta,curvature,adaptive,arc.length,bezier,bezier.param,fillet
# @AI:INVARIANT every entry point is static: the class is never instantiated
# @AI:INVARIANT output keeps the exact endpoints: result.points[0] == p0 and result.points[last] == p3
# @AI:INVARIANT sample_cubic returns the bezier t of every point: t is NOT an index fraction
# @AI:INVARIANT sampling is planar: y is copied from the bezier, no layer lift is applied here
# @AI:WHY sagitta not a fixed metre step: a 1 m step under-samples a 6 m corner and over-samples a straight
# @AI:HAZARD end densification is mandatory: junction trim resolves by walking samples from the face

# @AI:VAR allowed chord deviation of one segment, metres; smaller = denser
const SAGITTA_DEFAULT := 0.02
const SAGITTA_MIN := 0.002
const SAGITTA_MAX := 0.5
# @AI:VAR hard step bounds: protect against a degenerate radius and against a needle of samples
const STEP_MIN := 0.25
const STEP_MAX := 4.0
# @AI:VAR sample count bounds: a straight span returns 2, a folded curve stops at the cap
const SEGMENTS_MAX := 256
# @AI:VAR curvature below this counts as straight: 1 / CURVATURE_EPS = 1e6 m radius
const CURVATURE_EPS := 1e-6
# @AI:VAR density scale bounds: importance, lane count and road class multiply the target error
const DENSITY_MIN := 0.25
const DENSITY_MAX := 8.0
# @AI:VAR end band: the faces keep a fine step so trim, inset and lane frames stay exact
const END_STEP := 0.35
const END_SPLIT_MAX := 16
# @AI:VAR chord share: a blend must keep at least six segments, local curvature alone skips the bend
const STEP_CHORD_RATIO := 1.0 / 6.0
# @AI:VAR cusp guard: a minimum speed under this share of the mean means the curve doubles back
const CUSP_RATIO := 0.02
const CUSP_SAMPLES := 24


# @AI:FN <=road_mesh_builder._sample_edge, road_fillet.sample_blend ; arclength step for a chord error under sagitta
# @AI:INVARIANT circle chord L = 2 sqrt(2 R eps - eps^2); a huge radius falls back to STEP_MAX
static func required_step(radius: float, sagitta: float) -> float:
	var error := clampf(sagitta, SAGITTA_MIN, SAGITTA_MAX)
	if not is_finite(radius) or radius <= 0.0:
		return STEP_MAX
	var step := 2.0 * sqrt(maxf(error * (2.0 * radius - error), 0.0))
	return clampf(step, STEP_MIN, STEP_MAX)


# @AI:FN <=sample_cubic ; curvature magnitude of a cubic bezier, 1 / metres
# @AI:INVARIANT k = |B' x B''| / |B'|^3 ; a zero speed returns 0 instead of a division by zero
static func curvature_at(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> float:
	var d1 := _first_derivative(p0, p1, p2, p3, t)
	var speed := d1.length()
	if speed < CURVATURE_EPS:
		return 0.0
	var d2 := _second_derivative(p0, p1, p2, p3, t)
	return d1.cross(d2).length() / (speed * speed * speed)


# @AI:FN <=road_mesh_builder._sample_edge ; smallest turning radius of a sampled polyline, metres
# @AI:WHY offset inversion: a ribbon folded to the inside needs radius > half width, below that it overlaps
# @AI:BOUNDARY a straight span or fewer than three points returns INF
static func min_radius(points: PackedVector3Array) -> float:
	var count := points.size()
	if count < 3:
		return INF
	var lowest := INF
	for i in range(1, count - 1):
		var incoming := PointUtil.point_to_xz(points[i] - points[i - 1])
		var outgoing := PointUtil.point_to_xz(points[i + 1] - points[i])
		var span_in := incoming.length()
		var span_out := outgoing.length()
		if span_in < CURVATURE_EPS or span_out < CURVATURE_EPS:
			continue
		var turn := absf(incoming.normalized().angle_to(outgoing.normalized()))
		if turn < CURVATURE_EPS:
			continue
		var radius := ((span_in + span_out) * 0.5) / turn
		lowest = minf(lowest, radius)
	return lowest


# @AI:FN <=sample_cubic ; |B'(t)| in metres per parameter unit
static func speed_at(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> float:
	return _first_derivative(p0, p1, p2, p3, t).length()


# @AI:FN <=road_mesh_builder._sample_edge ; true when the handle turns the centreline into a cusp
# @AI:WHY a cusp means the tangent collapses: the swept ribbon crosses itself, no offset is valid there
# @AI:BOUNDARY a flat or gently curved cubic keeps min speed close to the mean, so it returns false
static func has_cusp(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3) -> bool:
	var total := 0.0
	var lowest := INF
	var highest := 0.0
	for i in CUSP_SAMPLES + 1:
		var speed := speed_at(p0, p1, p2, p3, float(i) / float(CUSP_SAMPLES))
		total += speed
		lowest = minf(lowest, speed)
		highest = maxf(highest, speed)
	if highest < CURVATURE_EPS:
		return true
	return lowest < (total / float(CUSP_SAMPLES + 1)) * CUSP_RATIO


# @AI:FN <=road_mesh_builder._sample_edge ; adaptive polyline of one cubic bezier
# @AI:WHY dt = step / speed: marching in arc length, not in parameter, keeps the chord error uniform
# @AI:WHY params travel with the points: a dense end band would break any index -> t guess
# @AI:BOUNDARY a flat span still returns its two faces plus the end band, never an empty array
static func sample_cubic(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, sagitta := SAGITTA_DEFAULT, density := 1.0) -> SampledCubic:
	var error := clampf(sagitta, SAGITTA_MIN, SAGITTA_MAX) / clampf(density, DENSITY_MIN, DENSITY_MAX)
	var chord_cap := p0.distance_to(p3) * STEP_CHORD_RATIO
	var points := PackedVector3Array()
	var params := PackedFloat32Array()
	points.append(p0)
	params.append(0.0)
	var t := 0.0
	var guard := 0
	while guard < SEGMENTS_MAX:
		guard += 1
		var speed := speed_at(p0, p1, p2, p3, t)
		if speed < CURVATURE_EPS:
			break
		var curvature := curvature_at(p0, p1, p2, p3, t)
		var radius := INF if curvature < CURVATURE_EPS else 1.0 / curvature
		var step := minf(required_step(radius, error), chord_cap)
		var dt := clampf(step / speed, 1.0 / float(SEGMENTS_MAX), 0.5)
		if t + dt >= 1.0:
			break
		t += dt
		points.append(RoadGeometry.bezier_point(p0, p1, p2, p3, t))
		params.append(t)
	# @AI:INVARIANT the far face is appended once: the walk stops before t reaches 1
	if points[points.size() - 1].distance_squared_to(p3) > 0.0:
		points.append(p3)
		params.append(1.0)
	_split_by_error(p0, p1, p2, p3, points, params, error)
	_refine_ends(p0, p1, p2, p3, points, params)
	var result := SampledCubic.new()
	result.points = points
	result.params = params
	return result


# @AI:FN <=sample_cubic ; split any segment whose curve midpoint leaves the chord by more than the error
# @AI:WHY a curvature probe at the tail only sees the start of a bend: the midpoint test is the real guard
# @AI:INVARIANT the walk re-checks the left half after a split: a deep bend needs repeated splitting
static func _split_by_error(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, points: PackedVector3Array, params: PackedFloat32Array, error: float) -> void:
	if points.size() < 2:
		return
	var slot := 0
	var guard := 0
	while slot < points.size() - 1 and guard < SEGMENTS_MAX:
		guard += 1
		if points.size() >= SEGMENTS_MAX:
			return
		var t_mid := (params[slot] + params[slot + 1]) * 0.5
		var point_mid := RoadGeometry.bezier_point(p0, p1, p2, p3, t_mid)
		var chord_mid := (points[slot] + points[slot + 1]) * 0.5
		if point_mid.distance_squared_to(chord_mid) <= error * error:
			slot += 1
			continue
		points.insert(slot + 1, point_mid)
		params.insert(slot + 1, t_mid)


# @AI:FN <=sample_cubic ; split the first and last segment until each is under END_STEP
# @AI:WHY packed arrays are passed by value: the refined pair is rebuilt and copied back in place
# @AI:HAZARD end segments feed junction/junction_panel.gd:arc_reach and _end_corners, a coarse one shifts the arm face
static func _refine_ends(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, points: PackedVector3Array, params: PackedFloat32Array) -> void:
	if points.size() < 2:
		return
	var head_span := points[0].distance_to(points[1])
	var head_extra := clampi(int(ceil(head_span / END_STEP)) - 1, 0, END_SPLIT_MAX)
	if head_extra > 0:
		var head := PackedVector3Array()
		var head_t := PackedFloat32Array()
		for i in range(1, head_extra + 1):
			var t := lerpf(params[0], params[1], float(i) / float(head_extra + 1))
			head.append(RoadGeometry.bezier_point(p0, p1, p2, p3, t))
			head_t.append(t)
		var merged := PackedVector3Array()
		var merged_t := PackedFloat32Array()
		merged.append(points[0])
		merged_t.append(params[0])
		merged.append_array(head)
		merged_t.append_array(head_t)
		for i in range(1, points.size()):
			merged.append(points[i])
			merged_t.append(params[i])
		points.clear()
		points.append_array(merged)
		params.clear()
		params.append_array(merged_t)
	var last := points.size() - 1
	var tail_span := points[last - 1].distance_to(points[last])
	var tail_extra := clampi(int(ceil(tail_span / END_STEP)) - 1, 0, END_SPLIT_MAX)
	if tail_extra <= 0:
		return
	var tail := PackedVector3Array()
	var tail_t := PackedFloat32Array()
	for i in range(1, tail_extra + 1):
		var t := lerpf(params[last - 1], params[last], float(i) / float(tail_extra + 1))
		tail.append(RoadGeometry.bezier_point(p0, p1, p2, p3, t))
		tail_t.append(t)
	var merged_tail := PackedVector3Array()
	var merged_tail_t := PackedFloat32Array()
	for i in last:
		merged_tail.append(points[i])
		merged_tail_t.append(params[i])
	merged_tail.append_array(tail)
	merged_tail_t.append_array(tail_t)
	merged_tail.append(points[last])
	merged_tail_t.append(params[last])
	points.clear()
	points.append_array(merged_tail)
	params.clear()
	params.append_array(merged_tail_t)


# @AI:FN <=road_fillet.sample_arc ; one circular arc in XZ, sagitta driven
# @AI:INVARIANT sweep is signed: a negative sweep turns the other way
static func sample_arc(center: Vector3, start_dir: Vector3, radius: float, sweep: float, sagitta := SAGITTA_DEFAULT) -> PackedVector3Array:
	var points := PackedVector3Array()
	if radius <= 0.0 or absf(sweep) < 0.0001:
		return points
	var step := required_step(radius, sagitta)
	var segments := clampi(int(ceil(absf(sweep) * radius / step)), 2, 128)
	var dir := start_dir.normalized()
	for i in range(segments + 1):
		var rotated := dir.rotated(Vector3.UP, sweep * float(i) / float(segments))
		points.append(center + rotated * radius)
	return points


# @AI:FN <=sample_cubic, curvature_at ; |B'(t)|
static func _first_derivative(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return (p1 - p0) * (3.0 * u * u) + (p2 - p1) * (6.0 * u * t) + (p3 - p2) * (3.0 * t * t)


# @AI:FN <=curvature_at ; |B''(t)|
static func _second_derivative(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return (p2 - p1 * 2.0 + p0) * (6.0 * u) + (p3 - p2 * 2.0 + p1) * (6.0 * t)
