class_name CurveSample
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=edge_curve_sample|deps=math_util.gd,curve_util.gd|callers=road_mesh_builder.gd|risk=4
#@ai:tags=curve,sample,offset,dash,length,lateral.table,cache,bezier.param,bounds,pick
# @AI:INVARIANT trim_* = arc hidden under junction hull; total includes both trims
# @AI:INVARIANT offset_* stay constant at the face and ramp to 0 over OFFSET_BLEND

const OFFSET_BLEND := 8.0
const MIN_SPAN := 0.001
# @AI:VAR mirrors RoadGeometry.MIN_LENGTH: keeps this file free of a cyclic class dep
const MIN_DIR_LENGTH := 0.0001

# @AI:VAR sampled polyline + arclength
var points: PackedVector3Array = []
var total := 0.0
# @AI:VAR prefix arclength: cum[i] == arclength at points[i]; lets clip_curve binary search
var cum: PackedFloat32Array = []
# @AI:VAR bezier t of every sample: adaptive sampling is NOT uniform in t, so index != parameter
var params: PackedFloat32Array = []

# @AI:VAR endpoint identity + bezier frame
var a := 0
var b := 0
var p0 := Vector3.ZERO
var p3 := Vector3.ZERO
var ctrl_a := Vector3.ZERO
var ctrl_b := Vector3.ZERO
var start_dir := Vector3.ZERO
var end_dir := Vector3.ZERO
var manual := false
var sweep_degraded := false

# @AI:VAR face data: half road width, junction trims, face offsets
var half_width := 0.0
var trim_a := 0.0
var trim_b := 0.0
var offset_a := 0.0
var offset_b := 0.0

# @AI:VAR sidewalk insets: keep ribbons out of the junction pocket square
var inset_left_a := 0.0
var inset_right_a := 0.0
var inset_left_b := 0.0
var inset_right_b := 0.0

# @AI:VAR lazy whole-curve tables: one entry per sample point, built on first use
var _laterals := PackedVector3Array()
var _stations := PackedFloat64Array()
var _offsets := PackedFloat64Array()
# @AI:VAR lazy flat XZ bounds: pick prefilters only, points stay final once published
var _bounds := Rect2()
var _bounds_valid := false


# @AI:FN <=all sweep/marking callers ; drawn span between trims
func drawn_length() -> float:
	return maxf(total - trim_a - trim_b, MIN_SPAN)


# @AI:FN <=road_mesh_builder._point_offsets ; lateral shift at arclength s
func offset_at(s: float) -> float:
	var blend := minf(OFFSET_BLEND, drawn_length() * 0.5)
	var off := offset_a * _ramp(s - trim_a, blend)
	off += offset_b * _ramp((total - trim_b) - s, blend)
	return off


# @AI:FN <=offset_at ; smoothstep 1->0 across [0, blend]; non-positive d stays 1
func _ramp(d: float, blend: float) -> float:
	if d <= 0.0:
		return 1.0
	if blend < MIN_SPAN or d >= blend:
		return 0.0
	return 1.0 - MathUtil.smoothstep01(d / blend)


# @AI:FN <=RoadCurveFrames.build_laterals ; per-sample side dirs over the whole curve
func lateral_table() -> PackedVector3Array:
	if _laterals.size() != points.size():
		_laterals = _build_laterals()
	return _laterals


# 自动和手动曲线均按同一参数表计算采样环与裁剪端面的方向。
func has_cubic_frames() -> bool:
	return points.size() >= 2 and params.size() == points.size() and cum.size() == points.size()


# @AI:FN <=lateral_table ; calc_tangents + face snap + sidedirs, mirrors build_laterals ends
func _build_laterals() -> PackedVector3Array:
	var count := points.size()
	if count < 2:
		return PackedVector3Array()
	var tangents := CurveUtil.calc_tangents(points)
	if has_cubic_frames():
		for i in range(1, count - 1):
			var derivative := p0.bezier_derivative(ctrl_a, ctrl_b, p3, params[i])
			if not derivative.is_zero_approx():
				tangents[i] = derivative
	tangents[0] = start_dir
	tangents[count - 1] = end_dir
	for i in count:
		if tangents[i].length() < MIN_DIR_LENGTH:
			tangents[i] = Vector3.FORWARD
	return CurveUtil.calc_sidedirs(tangents)


# @AI:FN <=RoadCurveFrames.point_offsets ; lateral shift at every sample station
func offset_table() -> PackedFloat64Array:
	if _offsets.size() != points.size():
		_build_offsets()
	return _offsets


# @AI:FN <=RoadCurveFrames.point_offsets ; float64 arclength at every sample index
func station_table() -> PackedFloat64Array:
	if _stations.size() != points.size():
		_build_offsets()
	return _stations


# @AI:FN <=context/mesh_context.gd:pick_edge_at, paint/mesh_marks.gd:_pick_edge_marking ; flat XZ AABB of points
# @AI:INVARIANT points are final before the curve is published: bounds are cached once
func flat_bounds() -> Rect2:
	if not _bounds_valid:
		_bounds = flat_bounds_of(points)
		_bounds_valid = true
	return _bounds


# @AI:FN <=flat_bounds, paint/mesh_marks.gd:_draw_transition_mark, _build_custom_lines ; flat XZ AABB of a polyline
static func flat_bounds_of(points: PackedVector3Array) -> Rect2:
	if points.is_empty():
		return Rect2()
	var lo := Vector2(points[0].x, points[0].z)
	var hi := lo
	for i in range(1, points.size()):
		var point := points[i]
		lo.x = minf(lo.x, point.x)
		lo.y = minf(lo.y, point.z)
		hi.x = maxf(hi.x, point.x)
		hi.y = maxf(hi.y, point.z)
	return Rect2(lo, hi - lo)


# @AI:FN <=offset_table, station_table ; one accumulation pass from s = 0
func _build_offsets() -> void:
	var count := points.size()
	_stations.resize(count)
	_offsets.resize(count)
	var s := 0.0
	for i in count:
		if i > 0:
			s += points[i - 1].distance_to(points[i])
		_stations[i] = s
		_offsets[i] = offset_at(s)
