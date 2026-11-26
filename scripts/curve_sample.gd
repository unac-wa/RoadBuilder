class_name CurveSample
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=edge_curve_sample|deps=none|callers=road_mesh_builder.gd|risk=4
#@ai:tags=curve,sample,offset,dash,length
# @AI:INVARIANT trim_* = arc hidden under junction hull; total includes both trims
# @AI:INVARIANT offset_* stay constant at the face and ramp to 0 over OFFSET_BLEND

const OFFSET_BLEND := 8.0
const MIN_SPAN := 0.001

# @AI:VAR sampled polyline + arclength
var points: PackedVector3Array = []
var total := 0.0
# @AI:VAR prefix arclength: cum[i] == arclength at points[i]; lets clip_curve binary search
var cum: PackedFloat32Array = []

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
	var t := d / blend
	return 1.0 - t * t * (3.0 - 2.0 * t)
