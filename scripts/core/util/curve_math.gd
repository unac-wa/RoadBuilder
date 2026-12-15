class_name CurveMath
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=curve_math|deps=road_geometry.gd|callers=build_mode.gd|risk=2
#@ai:tags=curve,bezier,sample,tangent,arc,transition,g2,curvature,fold,pure.math
# @AI:INVARIANT every entry point is static: the class is never instantiated
# @AI:INVARIANT flat XZ math: y is discarded before any length or cross product

# @AI:VAR transition: heuristic arm length; a road transition reads best at ~0.45 chord
const TRANSITION_LEAD_RATIO := 0.45
const TRANSITION_LEAD_MIN := 12.0
const TRANSITION_LEAD_MAX := 160.0

# @AI:VAR transition: G2 solver limits, doc section 6 on positive lambda and folding
const CURVATURE_EPS := 0.002
const LAMBDA_ITERATIONS := 10
const LAMBDA_MIN := 4.0
const LAMBDA_MAX_RATIO := 0.92
const FOLD_STEPS := 5
const FOLD_SHRINK := 0.75
const FOLD_FLOOR_RATIO := 0.45
const FOLD_SAMPLE := 16
const TRANSITION_SAMPLE := 24
const MIN_LENGTH := 0.01

# @AI:VAR transition shape from the doc: C keeps one curvature extremum, S crosses zero
# @AI:SYNC build_mode.gd:Shape  values must stay identical, callers compare against either
enum Shape {
	C,
	S,
}


# @AI:BLOCK tags=bezier,arc,complex
# @AI:FN <=build_mode.gd:quadratic_to_cubic ; quadratic -> cubic in endpoint-relative offsets
# @AI:SCHEMA quadratic_to_cubic: [ctrl_a - p0, ctrl_b - p3]
# @AI:WHY 2/3: a quadratic bezier is the cubic with both control points pulled to 2/3
static func quadratic_to_cubic(p0: Vector3, ctrl: Vector3, p3: Vector3) -> PackedVector3Array:
	return PackedVector3Array([(ctrl - p0) * (2.0 / 3.0), (ctrl - p3) * (2.0 / 3.0)])


# @AI:FN <=build_mode.gd:cubic_offsets ; cubic control offsets straight from the two picked points
static func cubic_offsets(p0: Vector3, ctrl_a: Vector3, ctrl_b: Vector3, p3: Vector3) -> PackedVector3Array:
	return PackedVector3Array([ctrl_a - p0, ctrl_b - p3])


# @AI:FN <=build_mode.gd:sample_curve ; sampled cubic in world space
static func sample_curve(p0: Vector3, ctrl_a: Vector3, ctrl_b: Vector3, p3: Vector3, count: int = TRANSITION_SAMPLE) -> PackedVector3Array:
	var result := PackedVector3Array()
	var steps := maxi(count, 2)
	for i in range(steps + 1):
		result.append(RoadGeometry.bezier_point(p0, ctrl_a, ctrl_b, p3, float(i) / float(steps)))
	return result


# @AI:BLOCK tags=transition,g2,curvature
# @AI:FN <=transition_g2 ; heuristic tangent length when the curvature data is useless
# @AI:WHY clamp by 62% of the chord: a longer arm folds the cubic back on itself
static func transition_lead(chord_length: float) -> float:
	var desired := clampf(chord_length * TRANSITION_LEAD_RATIO, TRANSITION_LEAD_MIN, TRANSITION_LEAD_MAX)
	return minf(desired, chord_length * 0.62)


# @AI:FN <=build_mode.gd:transition_g2 ; normalized arms, mirrored fallback on a zero chord
static func transition_offsets(p0: Vector3, p3: Vector3, out_a: Vector3, out_b: Vector3) -> PackedVector3Array:
	var chord := p3 - p0
	chord.y = 0.0
	var length := chord.length()
	var dir_a := out_a
	dir_a.y = 0.0
	var dir_b := out_b
	dir_b.y = 0.0
	if length < MIN_LENGTH:
		dir_a = dir_a.normalized() if dir_a.length() > MIN_LENGTH else Vector3(0.0, 0.0, 1.0)
		dir_b = -dir_a
		var short_lead := maxf(transition_lead(length), TRANSITION_LEAD_MIN * 0.5)
		return PackedVector3Array([dir_a * short_lead, dir_b * short_lead])
	dir_a = dir_a.normalized() if dir_a.length() > MIN_LENGTH else chord.normalized()
	dir_b = dir_b.normalized() if dir_b.length() > MIN_LENGTH else -chord.normalized()
	var lead := transition_lead(length)
	return PackedVector3Array([dir_a * lead, dir_b * lead])


# @AI:SCHEMA transition_plan: offsets:PackedVector3Array ; shape:int ; lambda_a:float ; lambda_b:float
# @AI:FN <=build_mode.gd:transition_g2 ; G2 connector plan between two road ends
# @AI:INVARIANT out_a/out_b both point from their end into the connector
# @AI:WHY doc section 2-3: lambda solves kappa0 = 2/3 |T0 x (P2-P1)| / l0^2 and its mirror at P3
static func transition_g2(p0: Vector3, p3: Vector3, out_a: Vector3, out_b: Vector3, kappa_a: float, kappa_b: float) -> Dictionary:
	var base := transition_offsets(p0, p3, out_a, out_b)
	var chord := p3 - p0
	chord.y = 0.0
	var length := chord.length()
	if length < MIN_LENGTH:
		return {"offsets": base, "shape": Shape.S, "lambda_a": base[0].length(), "lambda_b": base[1].length()}
	var dir_a := base[0].normalized()
	var dir_b := base[1].normalized()
	var lead := transition_lead(length)
	var lambda_a := lead
	var lambda_b := lead
	var k_a := absf(kappa_a)
	var k_b := absf(kappa_b)
	if k_a > CURVATURE_EPS or k_b > CURVATURE_EPS:
		for _step in LAMBDA_ITERATIONS:
			var span := chord + dir_b * lambda_b - dir_a * lambda_a
			if k_a > CURVATURE_EPS:
				lambda_a = sqrt(maxf((2.0 / 3.0) * absf(_cross2(dir_a, span)) / k_a, 0.0))
			if k_b > CURVATURE_EPS:
				lambda_b = sqrt(maxf((2.0 / 3.0) * absf(_cross2(dir_b, -span)) / k_b, 0.0))
			lambda_a = clampf(lambda_a, LAMBDA_MIN, length * LAMBDA_MAX_RATIO)
			lambda_b = clampf(lambda_b, LAMBDA_MIN, length * LAMBDA_MAX_RATIO)
	# @AI:WHY fold guard: doc section 6 warns that a bad lambda mirrors the control points
	# @AI:WHY floor at 45% of the lead: shrinking to zero turned every connector into a kink
	var floor_len := lead * FOLD_FLOOR_RATIO
	for _step in FOLD_STEPS:
		var trial := PackedVector3Array([dir_a * lambda_a, dir_b * lambda_b])
		if not _folds(p0, p0 + trial[0], p3 + trial[1], p3):
			break
		lambda_a = maxf(lambda_a * FOLD_SHRINK, floor_len)
		lambda_b = maxf(lambda_b * FOLD_SHRINK, floor_len)
	var shape := Shape.C if kappa_a * kappa_b > 0.0 else Shape.S
	return {
		"offsets": PackedVector3Array([dir_a * lambda_a, dir_b * lambda_b]),
		"shape": shape,
		"lambda_a": lambda_a,
		"lambda_b": lambda_b,
	}


# @AI:FN <=transition_g2 ; true when the sampled cubic doubles back on itself
static func _folds(p0: Vector3, ctrl_a: Vector3, ctrl_b: Vector3, p3: Vector3) -> bool:
	var points := sample_curve(p0, ctrl_a, ctrl_b, p3, FOLD_SAMPLE)
	var previous := Vector3.ZERO
	for i in range(points.size() - 1):
		var segment := points[i + 1] - points[i]
		segment.y = 0.0
		if segment.length() < MIN_LENGTH:
			continue
		segment = segment.normalized()
		# @AI:WHY a reversal means the control point crossed the endpoint: reject that lambda
		if previous != Vector3.ZERO and previous.dot(segment) < -0.2:
			return true
		previous = segment
	return false


# @AI:FN <=transition_g2 ; signed 2D cross in the XZ plane
static func _cross2(a: Vector3, b: Vector3) -> float:
	return a.x * b.z - a.z * b.x
