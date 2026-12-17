class_name RampSurface
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_surface|deps=ramp/ramp_plan.gd,geometry/road_mesh_geometry.gd,geometry/mesh_chunk_math.gd|callers=ramp/ramp_paint.gd|risk=4
#@ai:tags=ramp,mesh,grid,hermite,seam,gore,elevation,strip
# @AI:INVARIANT trunk and branch share the same seam sample set from row gore_row to row rows
# @AI:INVARIANT each row has one elevation per strip; post-gore rows share one elevation across the seam
# @AI:CONSTRAINT pure worker-safe: only reads RampPlan and math helpers

const STEP_LENGTH := 0.8
const MIN_ROWS := 4
const MAX_ROWS := 64
const HANDLE_RATIO := 0.4
const FOLD_DOT := -0.5

# @AI:VAR source plan and grid shape
var plan: RampPlan = null
var valid := false
var rows := 0
var gore_row := 0

# @AI:VAR trunk rows [row][column]: column 0 = main outer edge, last = seam or gore main side
var trunk: Array[PackedVector3Array] = []
# @AI:VAR branch rows [row][column]: column 0 = gore branch side or seam, last = branch outer edge
var branch: Array[PackedVector3Array] = []

# @AI:VAR gore wedge boundary in world points, closed loop without duplicated tip, and its XZ projection
var gore_points := PackedVector3Array()
var gore_polygon := PackedVector2Array()
var gore_width_max := 0.0


# @AI:FN <=paint/ramp_paint.gd:build ; solve all rows or return an invalid surface on bad plan data
static func build(p: RampPlan) -> RampSurface:
	var surface := RampSurface.new()
	if p == null or not p.valid:
		return surface
	surface.plan = p
	surface._solve()
	return surface


# @AI:FN <=build ; rows, elevation series, column Hermite curves and seam samples
func _solve() -> void:
	var p := plan
	var n_t := p.trunk_lane_count
	var n_b := p.branch_lane_count
	if n_t < 1 or n_b < 1:
		return
	rows = clampi(int(ceil(p.patch_length / STEP_LENGTH)), MIN_ROWS, MAX_ROWS)
	gore_row = clampi(int(round(p.gore_fraction * float(rows))), 1, rows - 1)
	var heights: Array = _height_series(p.h_double, p.h_branch, p.h_single, p.gore_height, p.grade_double, p.grade_branch, p.grade_single, p.length_double, p.length_branch)
	var trunk_y: PackedFloat32Array = heights[0]
	var branch_y: PackedFloat32Array = heights[1]
	var trunk_start_dir := RoadGeometry.flat_normalized(-p.port_double.outward)
	var trunk_end_dir := RoadGeometry.flat_normalized(p.port_single.outward)
	var branch_start_dir := RoadGeometry.flat_normalized(-p.port_branch.outward)
	var branch_end_dir := trunk_end_dir
	var axis := p.axis_double_to_single
	var seam_dir := RoadGeometry.flat_normalized(p.seam_end - p.gore_tip)
	if seam_dir.length() < RoadGeometry.EPS:
		seam_dir = axis
	# @AI:VAR shared seam samples G -> S_d ; both strips read the exact same points after the gore tip
	var seam_pts: Array[Vector3] = []
	seam_pts.resize(rows - gore_row + 1)
	for i in range(gore_row, rows + 1):
		var u := float(i - gore_row) / float(maxi(rows - gore_row, 1))
		var point := _hermite_xz(p.gore_tip, p.seam_end, axis, trunk_end_dir, HANDLE_RATIO, u)
		point.y = trunk_y[i]
		seam_pts[i - gore_row] = point
	# @AI:VAR pre-gore gore-side boundaries R_u -> G and L_b -> G, meeting exactly at G on gore_row
	var a_pts: Array[Vector3] = []
	var b_pts: Array[Vector3] = []
	a_pts.resize(gore_row + 1)
	b_pts.resize(gore_row + 1)
	var r_u := p.trunk_double_cols[n_t]
	var l_b := p.branch_double_cols[0]
	for i in range(0, gore_row + 1):
		var u := float(i) / float(maxi(gore_row, 1))
		var pa := _hermite_xz(r_u, p.gore_tip, trunk_start_dir, axis, HANDLE_RATIO, u)
		pa.y = trunk_y[i]
		var pb := _hermite_xz(l_b, p.gore_tip, branch_start_dir, seam_dir, HANDLE_RATIO, u)
		pb.y = branch_y[i]
		a_pts[i] = pa
		b_pts[i] = pb
	a_pts[gore_row] = Vector3(p.gore_tip.x, p.gore_height, p.gore_tip.z)
	b_pts[gore_row] = Vector3(p.gore_tip.x, p.gore_height, p.gore_tip.z)
	trunk.resize(rows + 1)
	branch.resize(rows + 1)
	for i in range(rows + 1):
		var u_row := float(i) / float(rows)
		var trunk_row := PackedVector3Array()
		trunk_row.resize(n_t + 1)
		for j in range(n_t):
			var pt := _hermite_xz(p.trunk_double_cols[j], p.trunk_single_cols[j], trunk_start_dir, trunk_end_dir, HANDLE_RATIO, u_row)
			pt.y = trunk_y[i]
			trunk_row[j] = pt
		if i <= gore_row:
			trunk_row[n_t] = a_pts[i]
		else:
			trunk_row[n_t] = seam_pts[i - gore_row]
		trunk[i] = trunk_row
		var branch_row := PackedVector3Array()
		branch_row.resize(n_b + 1)
		if i <= gore_row:
			branch_row[0] = b_pts[i]
		else:
			branch_row[0] = seam_pts[i - gore_row]
		for j in range(1, n_b + 1):
			var pt_b := _hermite_xz(p.branch_double_cols[j], p.branch_single_cols[j], branch_start_dir, branch_end_dir, HANDLE_RATIO, u_row)
			pt_b.y = branch_y[i]
			branch_row[j] = pt_b
		branch[i] = branch_row
	_build_gore_loop(a_pts, b_pts)
	if not _all_finite():
		valid = false
		trunk.clear()
		branch.clear()
		return
	valid = true


# @AI:FN <=_solve ; monotone-limited height series: [trunk rows, branch rows]
func _height_series(h_double: float, h_branch: float, h_single: float, h_gore: float, grade_double: float, grade_branch: float, grade_single: float, len_double: float, len_branch: float) -> Array:
	var p := plan
	var trunk_y := PackedFloat32Array()
	var branch_y := PackedFloat32Array()
	trunk_y.resize(rows + 1)
	branch_y.resize(rows + 1)
	var pre_main := maxf(len_double * p.gore_fraction, 0.1)
	var pre_branch := maxf(len_branch * p.gore_fraction, 0.1)
	var post_len := maxf(len_double * (1.0 - p.gore_fraction), 0.1)
	var m_trunk0 := RoadMeshGeometry.limit_tangent(-grade_double * pre_main, h_double, h_gore)
	var m_branch0 := RoadMeshGeometry.limit_tangent(-grade_branch * pre_branch, h_branch, h_gore)
	var m_post1 := RoadMeshGeometry.limit_tangent(grade_single * post_len, h_gore, h_single)
	for i in range(rows + 1):
		if i <= gore_row:
			var u := float(i) / float(maxi(gore_row, 1))
			trunk_y[i] = MeshChunkMath.hermite_scalar(h_double, h_gore, m_trunk0, 0.0, u)
			branch_y[i] = MeshChunkMath.hermite_scalar(h_branch, h_gore, m_branch0, 0.0, u)
		else:
			var u_post := float(i - gore_row) / float(maxi(rows - gore_row, 1))
			var h := MeshChunkMath.hermite_scalar(h_gore, h_single, 0.0, m_post1, u_post)
			trunk_y[i] = h
			branch_y[i] = h
	trunk_y[0] = h_double
	branch_y[0] = h_branch
	trunk_y[gore_row] = h_gore
	branch_y[gore_row] = h_gore
	trunk_y[rows] = h_single
	branch_y[rows] = h_single
	var result: Array = [trunk_y, branch_y]
	return result


# @AI:FN <=_solve ; closed wedge loop without duplicating the gore tip
func _build_gore_loop(a_pts: Array[Vector3], b_pts: Array[Vector3]) -> void:
	gore_points = PackedVector3Array()
	gore_width_max = 0.0
	for i in range(0, gore_row + 1):
		gore_points.append(a_pts[i])
		gore_width_max = maxf(gore_width_max, RampPlan.flat_distance(a_pts[i], b_pts[i]))
	for i in range(gore_row - 1, -1, -1):
		gore_points.append(b_pts[i])
	gore_polygon = PackedVector2Array()
	for point in gore_points:
		gore_polygon.append(Vector2(point.x, point.z))


# @AI:FN <=_solve ; reject any non-finite grid vertex before paint runs on a worker
func _all_finite() -> bool:
	for row in trunk:
		for point in row:
			if not RampPlan._finite3(point):
				return false
	for row in branch:
		for point in row:
			if not RampPlan._finite3(point):
				return false
	return true


# @AI:FN <=_solve ; planar cubic Hermite between two port columns along flat tangents
static func _hermite_xz(p0: Vector3, p1: Vector3, dir0: Vector3, dir1: Vector3, ratio: float, t: float) -> Vector3:
	var chord := RampPlan.flat_distance(p0, p1)
	var reach := chord * ratio
	if dir0.dot(dir1) < FOLD_DOT:
		reach *= 0.5
	var m0x := dir0.x * reach
	var m0z := dir0.z * reach
	var m1x := dir1.x * reach
	var m1z := dir1.z * reach
	var t2 := t * t
	var t3 := t2 * t
	var h00 := 2.0 * t3 - 3.0 * t2 + 1.0
	var h10 := t3 - 2.0 * t2 + t
	var h01 := -2.0 * t3 + 3.0 * t2
	var h11 := t3 - t2
	return Vector3(
		h00 * p0.x + h10 * m0x + h01 * p1.x + h11 * m1x,
		0.0,
		h00 * p0.z + h10 * m0z + h01 * p1.z + h11 * m1z
	)
