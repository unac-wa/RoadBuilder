class_name RoadFillet
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=corner_smoothing|deps=road_sampler.gd,road_geometry.gd|callers=paint/mesh_node_paint.gd,road_mesh_builder.gd|risk=4
#@ai:tags=fillet,corner,quintic,g2,curvature,miter,bevel,degrade,transition
# @AI:INVARIANT every entry point is static: the class is never instantiated
# @AI:INVARIANT blend endpoints ARE the caller faces: no point is shifted, no gap opens
# @AI:INVARIANT quintic ends carry curvature 0: the joint with a straight face is G2
# @AI:WHY quintic not quadratic: a control point on the apex is only G1, curvature jumps at both faces
# @AI:HAZARD strength above 0.45 overshoots into the junction: callers walk STRENGTH_LADDER down

# @AI:VAR blend handle as a fraction of the chord: 0.42 keeps the old miter look
const STRENGTH_DEFAULT := 0.42
# @AI:VAR degradation ladder: the caller retries with the next value when the band folds
const STRENGTH_LADDER: PackedFloat32Array = [0.42, 0.32, 0.22, 0.12, 0.0]
# @AI:VAR fillet radius limits, metres: a corner arc never eats the whole approach
const RADIUS_MIN := 0.5
const RADIUS_MAX := 60.0
# @AI:VAR miter guard: 1 / sin(theta / 2) above this must fall back to a bevel
const MITER_LIMIT := 2.0
const PARALLEL_EPS := 0.0001


# @AI:VAR one solved corner arc: ok false means the caller has to bevel or bridge
class Arc extends RefCounted:
	var ok := false
	var center := Vector3.ZERO
	var start_dir := Vector3.ZERO
	var tangent0 := Vector3.ZERO
	var tangent1 := Vector3.ZERO
	var radius := 0.0
	var sweep := 0.0


# @AI:SPARE legacy miter corner: the panel uses JunctionCornerCurve cubic instead
# @AI:FN ; smooth corner through both faces, G2 at the joints
# @AI:WHY tangents read q0->apex and apex->q2: the blend leaves each face along the old miter direction
static func sample_corner(q0: Vector3, apex: Vector3, q2: Vector3, strength := STRENGTH_DEFAULT, sagitta := RoadSampler.SAGITTA_DEFAULT) -> PackedVector3Array:
	var in_dir := apex - q0
	var out_dir := q2 - apex
	if in_dir.length() < PARALLEL_EPS or out_dir.length() < PARALLEL_EPS:
		return PackedVector3Array()
	return sample_blend(q0, in_dir.normalized(), q2, out_dir.normalized(), strength, sagitta)


# @AI:FN <=road_mesh_junction._transition_curve_points ; smooth band between two faces, G2 at the joints
# @AI:INVARIANT a folded pair (opposite tangents) shrinks the handle, the quarter strength keeps it finite
static func sample_blend(a: Vector3, tangent_a: Vector3, b: Vector3, tangent_b: Vector3, strength := STRENGTH_DEFAULT, sagitta := RoadSampler.SAGITTA_DEFAULT) -> PackedVector3Array:
	var chord := a.distance_to(b)
	if chord < PARALLEL_EPS:
		return PackedVector3Array()
	var ta := tangent_a.normalized()
	var tb := tangent_b.normalized()
	var ratio := clampf(strength, 0.0, 1.0)
	# @AI:WHY fold: opposite tangents make both handles overshoot the chord and knot the band
	if ta.dot(tb) < -0.5:
		ratio *= 0.5
	var handle := chord * ratio
	var ctrl := PackedVector3Array()
	ctrl.resize(6)
	ctrl[0] = a
	ctrl[1] = a + ta * (handle / 5.0)
	ctrl[2] = a + ta * (handle * 2.0 / 5.0)
	ctrl[5] = b
	ctrl[4] = b - tb * (handle / 5.0)
	ctrl[3] = b - tb * (handle * 2.0 / 5.0)
	return _sample_quintic(ctrl, sagitta)


# @AI:FN <=sample_arc, road_mesh_junction ; circular fillet tangent to both faces of one corner
# @AI:INVARIANT T = R tan(delta / 2) and the arc sweep equals the deflection delta
# @AI:BOUNDARY an unusable apex, a parallel pair or an overlong tangent returns ok = false
static func solve_arc(q0: Vector3, apex: Vector3, q2: Vector3, radius: float) -> Arc:
	var arc := Arc.new()
	var flat_u := PointUtil.point_to_xz(apex - q0)
	var flat_v := PointUtil.point_to_xz(q2 - apex)
	if flat_u.length() < PARALLEL_EPS or flat_v.length() < PARALLEL_EPS:
		return arc
	flat_u = flat_u.normalized()
	flat_v = flat_v.normalized()
	var u := Vector3(flat_u.x, 0.0, flat_u.y)
	var v := Vector3(flat_v.x, 0.0, flat_v.y)
	var delta := acos(clampf(flat_u.dot(flat_v), -1.0, 1.0))
	if delta < 0.001:
		return arc
	var fit := fit_radius(q0, apex, q2, radius)
	var tangent_len := fit * tan(delta * 0.5)
	if tangent_len >= q0.distance_to(apex) or tangent_len >= apex.distance_to(q2):
		return arc
	var tangent0 := apex - u * tangent_len
	var tangent1 := apex + v * tangent_len
	var bisector := (v - u).normalized()
	arc.ok = true
	arc.radius = fit
	# @AI:WHY negative: rotated() follows the right hand rule, a left miter turns the other way
	arc.sweep = -delta * signf(flat_u.x * flat_v.y - flat_u.y * flat_v.x)
	arc.tangent0 = tangent0
	arc.tangent1 = tangent1
	arc.center = apex + bisector * (fit / maxf(cos(delta * 0.5), 0.001))
	arc.start_dir = (tangent0 - arc.center).normalized()
	return arc


# @AI:FN <=solve_arc ; largest radius whose tangent length still fits both faces
# @AI:WHY clamp by the shorter face: a big radius otherwise places the tangent behind the road end
static func fit_radius(q0: Vector3, apex: Vector3, q2: Vector3, radius: float) -> float:
	var u := PointUtil.point_to_xz(apex - q0)
	var v := PointUtil.point_to_xz(q2 - apex)
	if u.length() < PARALLEL_EPS or v.length() < PARALLEL_EPS:
		return RADIUS_MIN
	var delta := acos(clampf(u.normalized().dot(v.normalized()), -1.0, 1.0))
	var half := tan(delta * 0.5)
	if half < 0.001:
		return RADIUS_MAX
	var budget := minf(u.length(), v.length())
	return clampf(minf(radius, budget / half), RADIUS_MIN, RADIUS_MAX)


# @AI:FN <=junction/junction_panel.gd:_corner_usable ; SVG rule: 1 / sin(theta / 2) above the limit becomes a bevel
static func miter_fits(wedge_deg: float, limit := MITER_LIMIT) -> bool:
	var half := deg_to_rad(maxf(wedge_deg, 0.001)) * 0.5
	var ratio := 1.0 / maxf(sin(half), 0.0001)
	return ratio <= limit


# @AI:FN <=road_mesh_junction._transition_band, _build_corner_bands ; reject a band that folded over itself
# @AI:INVARIANT widths must stay positive and every quad must keep the same winding as the first
static func is_band_sane(inner: PackedVector3Array, outer: PackedVector3Array, min_width := 0.0) -> bool:
	var count := mini(inner.size(), outer.size())
	if count < 2:
		return count == inner.size() and count == outer.size()
	var sign_ref := 0.0
	for i in range(count - 1):
		var w0 := PointUtil.point_to_xz(outer[i] - inner[i])
		var w1 := PointUtil.point_to_xz(outer[i + 1] - inner[i + 1])
		if w0.length() <= min_width or w1.length() <= min_width:
			return false
		var span := PointUtil.point_to_xz(inner[i + 1] - inner[i])
		var cross := span.x * w0.y - span.y * w0.x
		if absf(cross) < 0.000001:
			return false
		if i == 0:
			sign_ref = signf(cross)
			continue
		if signf(cross) != sign_ref:
			return false
	return true


# @AI:FN <=sample_blend ; walk the quintic, one segment per curvature budget
# @AI:WHY degree 5 derivatives: a sample budget needs the local curvature, not a fixed parameter step
static func _sample_quintic(ctrl: PackedVector3Array, sagitta: float) -> PackedVector3Array:
	var points := PackedVector3Array()
	var params := PackedFloat32Array()
	points.append(ctrl[0])
	params.append(0.0)
	var chord_cap := ctrl[0].distance_to(ctrl[5]) * RoadSampler.STEP_CHORD_RATIO
	var t := 0.0
	var guard := 0
	while guard < RoadSampler.SEGMENTS_MAX:
		guard += 1
		var d1 := _quintic_d1(ctrl, t)
		var speed := d1.length()
		if speed < RoadSampler.CURVATURE_EPS:
			break
		var d2 := _quintic_d2(ctrl, t)
		var curvature := d1.cross(d2).length() / (speed * speed * speed)
		var radius := INF if curvature < RoadSampler.CURVATURE_EPS else 1.0 / curvature
		var step := minf(RoadSampler.required_step(radius, sagitta), chord_cap)
		var dt := clampf(step / speed, 1.0 / float(RoadSampler.SEGMENTS_MAX), 0.5)
		if t + dt >= 1.0:
			break
		t += dt
		points.append(_quintic_point(ctrl, t))
		params.append(t)
	if points[points.size() - 1].distance_squared_to(ctrl[5]) > 0.0:
		points.append(ctrl[5])
		params.append(1.0)
	# @AI:WHY midpoint test: zero curvature at a G2 end fools the local probe into a long first step
	_silver_split(ctrl, points, params, sagitta)
	return points


# @AI:FN <=_sample_quintic ; split a segment whose curve midpoint leaves the chord by more than the error
static func _silver_split(ctrl: PackedVector3Array, points: PackedVector3Array, params: PackedFloat32Array, sagitta: float) -> void:
	var slot := 0
	var guard := 0
	while slot < points.size() - 1 and guard < RoadSampler.SEGMENTS_MAX:
		guard += 1
		if points.size() >= RoadSampler.SEGMENTS_MAX:
			return
		var t_mid := (params[slot] + params[slot + 1]) * 0.5
		var point_mid := _quintic_point(ctrl, t_mid)
		var chord_mid := (points[slot] + points[slot + 1]) * 0.5
		if point_mid.distance_squared_to(chord_mid) <= sagitta * sagitta:
			slot += 1
			continue
		points.insert(slot + 1, point_mid)
		params.insert(slot + 1, t_mid)


# @AI:FN <=sample_blend ; Bernstein form of the degree 5 curve, no temporary allocation
static func _quintic_point(ctrl: PackedVector3Array, t: float) -> Vector3:
	var u := 1.0 - t
	var u2 := u * u
	var u3 := u2 * u
	var u4 := u3 * u
	var u5 := u4 * u
	var t2 := t * t
	var t3 := t2 * t
	var t4 := t3 * t
	var t5 := t4 * t
	return (
		ctrl[0] * u5
		+ ctrl[1] * (5.0 * u4 * t)
		+ ctrl[2] * (10.0 * u3 * t2)
		+ ctrl[3] * (10.0 * u2 * t3)
		+ ctrl[4] * (5.0 * u * t4)
		+ ctrl[5] * t5
	)


# @AI:FN <=_sample_quintic ; B'(t) = 5 sum C(4,i) (1-t)^(4-i) t^i (P[i+1] - P[i])
static func _quintic_d1(ctrl: PackedVector3Array, t: float) -> Vector3:
	var u := 1.0 - t
	var u2 := u * u
	var u3 := u2 * u
	var u4 := u3 * u
	var t2 := t * t
	var t3 := t2 * t
	var t4 := t3 * t
	return (
		(ctrl[1] - ctrl[0]) * (5.0 * u4)
		+ (ctrl[2] - ctrl[1]) * (20.0 * u3 * t)
		+ (ctrl[3] - ctrl[2]) * (30.0 * u2 * t2)
		+ (ctrl[4] - ctrl[3]) * (20.0 * u * t3)
		+ (ctrl[5] - ctrl[4]) * (5.0 * t4)
	)


# @AI:FN <=_sample_quintic ; B''(t) = 20 sum C(3,i) (1-t)^(3-i) t^i (P[i+2] - 2 P[i+1] + P[i])
static func _quintic_d2(ctrl: PackedVector3Array, t: float) -> Vector3:
	var u := 1.0 - t
	var u2 := u * u
	var u3 := u2 * u
	var t2 := t * t
	var t3 := t2 * t
	return (
		(ctrl[2] - ctrl[1] * 2.0 + ctrl[0]) * (20.0 * u3)
		+ (ctrl[3] - ctrl[2] * 2.0 + ctrl[1]) * (60.0 * u2 * t)
		+ (ctrl[4] - ctrl[3] * 2.0 + ctrl[2]) * (60.0 * u * t2)
		+ (ctrl[5] - ctrl[4] * 2.0 + ctrl[3]) * (20.0 * t3)
	)
