class_name Geometry3DUtil

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=geometry.3d|deps=none|callers=none|risk=2
#@ai:tags=vec3,plane,polyline3d,frame,tangent,transport
# @AI:INVARIANT points=PackedVector3Array in world space ; no XZ remap
# @AI:INVARIANT all members static ; no instance state
# @AI:INVARIANT no business semantics ; engine independent
# @AI:CONSTRAINT degenerate input -> ZERO / INF / empty ; never NaN
# @AI:CONSTRAINT sweep primitives only ; rings , caps , uv stay in the sweep builder

# @AI:VAR eps: degeneracy tolerance shared by all geometry checks
const EPS := 1e-6


# @AI:BLOCK tags=vec3,plane,normal

# @AI:CONSTRAINT below EPS -> ZERO ; normalized() alone keeps noise directions
static func safe_normalized(v: Vector3) -> Vector3:
	if v.length_squared() <= EPS * EPS:
		return Vector3.ZERO
	return v.normalized()


# @AI:INVARIANT result in [0 ,PI] ; degenerate direction -> 0
static func angle_between_directions(a: Vector3, b: Vector3) -> float:
	var unit_a := safe_normalized(a)
	var unit_b := safe_normalized(b)

	if unit_a == Vector3.ZERO or unit_b == Vector3.ZERO:
		return 0.0

	return acos(clampf(unit_a.dot(unit_b), -1.0, 1.0))


# @AI:WHY frame fallback when the reference axis is parallel to the tangent
# @AI:INVARIANT tie order X ,Y ,Z ; zero direction -> RIGHT
static func least_parallel_world_axis(dir: Vector3) -> Vector3:
	var unit := safe_normalized(dir)
	if unit == Vector3.ZERO:
		return Vector3.RIGHT

	var best := Vector3.RIGHT
	var best_dot := absf(unit.x)

	if absf(unit.y) < best_dot:
		best = Vector3.UP
		best_dot = absf(unit.y)

	if absf(unit.z) < best_dot:
		best = Vector3.BACK

	return best


# @AI:INVARIANT normal normalized inside ; degenerate normal -> v returned
static func project_vector_on_plane(v: Vector3, normal: Vector3) -> Vector3:
	var unit := safe_normalized(normal)
	if unit == Vector3.ZERO:
		return v

	return v - unit * v.dot(unit)


# @AI:INVARIANT normal normalized inside ; degenerate normal -> p returned
static func project_point_on_plane(p: Vector3, plane_point: Vector3, normal: Vector3) -> Vector3:
	var unit := safe_normalized(normal)
	if unit == Vector3.ZERO:
		return p

	return p - unit * (p - plane_point).dot(unit)


# @AI:BLOCK tags=polyline3d,length,tangent,curvature

# @AI:INVARIANT size = points ; entry 0 = 0
static func polyline_cumulative_lengths(pts: PackedVector3Array) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	var count := pts.size()

	if count == 0:
		return result

	result.resize(count)
	result[0] = 0.0

	var accumulated := 0.0
	var previous := pts[0]

	for i in range(1, count):
		accumulated += pts[i].distance_to(previous)
		result[i] = accumulated
		previous = pts[i]

	return result


static func polyline_length(pts: PackedVector3Array) -> float:
	var total := 0.0
	for i in range(1, pts.size()):
		total += pts[i].distance_to(pts[i - 1])

	return total


# @AI:WHY interior central difference cancels sampling noise ; ends one-sided
# @AI:INVARIANT size = points ; fold back falls back to forward then backward ; unresolvable -> ZERO
static func polyline_tangents(pts: PackedVector3Array) -> PackedVector3Array:
	var result := PackedVector3Array()

	if pts.is_empty():
		return result

	result.resize(pts.size())

	if pts.size() == 1:
		result[0] = Vector3.ZERO
		return result

	var last := pts.size() - 1

	result[0] = safe_normalized(pts[1] - pts[0])
	result[last] = safe_normalized(pts[last] - pts[last - 1])

	for i in range(1, last):
		var tangent := safe_normalized(pts[i + 1] - pts[i - 1])

		if tangent == Vector3.ZERO:
			tangent = safe_normalized(pts[i + 1] - pts[i])

		if tangent == Vector3.ZERO:
			tangent = safe_normalized(pts[i] - pts[i - 1])

		result[i] = tangent

	return result


# @AI:WHY sine rule R = |ac| / (2 sin b) ; b = interior angle at the middle vertex
# @AI:INVARIANT collinear or coincident vertex -> INF
static func triangle_circumradius(a: Vector3, b: Vector3, c: Vector3) -> float:
	var ba := a - b
	var bc := c - b

	var cross_length := ba.cross(bc).length()
	if cross_length <= EPS:
		return INF

	var sin_angle := clampf(cross_length / (ba.length() * bc.length()), EPS, 1.0)
	return a.distance_to(c) / (2.0 * sin_angle)


# @AI:BLOCK tags=plane3d,newell,centroid,pca

# @AI:INVARIANT empty -> ZERO
static func points_centroid(points: PackedVector3Array) -> Vector3:
	if points.is_empty():
		return Vector3.ZERO

	var sum := Vector3.ZERO
	for point in points:
		sum += point

	return sum / float(points.size())


# @AI:WHY centroid relative accumulation ; translation invariant ; rolling edge avoids modulo
# @AI:BOUNDARY closed polygon assumed ; open chain gets an implicit closing edge
# @AI:INVARIANT under 3 points or zero area relative to radius -> ZERO ; caller may fall back to points_pca_normal
static func polygon_normal_newell(points: PackedVector3Array) -> Vector3:
	var count := points.size()
	if count < 3:
		return Vector3.ZERO

	var centroid := points_centroid(points)

	var sum := Vector3.ZERO
	var previous := points[count - 1] - centroid

	var max_radius_sq := 0.0

	for i in range(count):
		var current := points[i] - centroid
		var radius_sq := current.length_squared()

		if radius_sq > max_radius_sq:
			max_radius_sq = radius_sq

		sum += previous.cross(current)
		previous = current

	var strength := sum.length()
	if strength <= EPS * max_radius_sq:
		return Vector3.ZERO

	return sum / strength


# @AI:INVARIANT empty -> 0 ; degenerate normal -> INF ; caller must reject
static func plane_max_deviation(points: PackedVector3Array, plane_point: Vector3, normal: Vector3) -> float:
	var unit := safe_normalized(normal)
	if unit == Vector3.ZERO:
		return INF

	var deviation := 0.0
	for point in points:
		var current := absf((point - plane_point).dot(unit))
		if current > deviation:
			deviation = current

	return deviation


# @AI:WHY collinear or folded outline has no Newell normal ; least variance direction of the point set
# @AI:INVARIANT unit direction with canonical sign ; under 3 points or isotropic spread -> ZERO
static func points_pca_normal(points: PackedVector3Array) -> Vector3:
	if points.size() < 3:
		return Vector3.ZERO

	var centroid := points_centroid(points)

	var xx := 0.0
	var yy := 0.0
	var zz := 0.0
	var xy := 0.0
	var xz := 0.0
	var yz := 0.0

	for point in points:
		var offset := point - centroid
		xx += offset.x * offset.x
		yy += offset.y * offset.y
		zz += offset.z * offset.z
		xy += offset.x * offset.y
		xz += offset.x * offset.z
		yz += offset.y * offset.z

	var inverse := 1.0 / float(points.size())
	return _symmetric_3x3_smallest_eigenvector(xx * inverse, xy * inverse, xz * inverse, yy * inverse, yz * inverse, zz * inverse)


# @AI:BLOCK tags=frame3d,transport,rodrigues

# @AI:WHY reference axis seeds the start roll ; degenerate reference falls back to a world axis
# @AI:SCHEMA returns [tangent ,normal ,binormal] ; empty when tangent degenerate
# @AI:INVARIANT right handed ; normal dot tangent = 0
static func orthonormal_frame(tangent: Vector3, reference: Vector3) -> PackedVector3Array:
	var result := PackedVector3Array()

	var unit_tangent := safe_normalized(tangent)
	if unit_tangent == Vector3.ZERO:
		return result

	var normal := safe_normalized(reference - unit_tangent * reference.dot(unit_tangent))

	if normal == Vector3.ZERO:
		var fallback := least_parallel_world_axis(unit_tangent)
		normal = safe_normalized(fallback - unit_tangent * fallback.dot(unit_tangent))

	result.resize(3)
	result[0] = unit_tangent
	result[1] = normal
	result[2] = unit_tangent.cross(normal)
	return result


# @AI:WHY minimal rotation keeps the normal from twisting around the tangent
# @AI:WHY axis cross already carries sin ; no normalize divide needed
# @AI:HAZARD U turn ( sin ~ 0 , dot < 0 ) must flip ; merging it with the keep branch folds the tube
# @AI:INVARIANT unit normal perpendicular to next_tangent ; degenerate tangent keeps normalized prev_normal
static func parallel_transport_normal(prev_normal: Vector3, prev_tangent: Vector3, next_tangent: Vector3) -> Vector3:
	var unit_prev := safe_normalized(prev_tangent)
	var unit_next := safe_normalized(next_tangent)

	if unit_prev == Vector3.ZERO or unit_next == Vector3.ZERO:
		return safe_normalized(prev_normal)

	var axis := unit_prev.cross(unit_next)
	var cos_angle := clampf(unit_prev.dot(unit_next), -1.0, 1.0)

	var transported := prev_normal
	if axis.length_squared() <= EPS * EPS:
		if cos_angle < 0.0:
			transported = -prev_normal
	else:
		transported = prev_normal * cos_angle + axis.cross(prev_normal)

	var unit_normal := safe_normalized(transported - unit_next * transported.dot(unit_next))
	if unit_normal == Vector3.ZERO:
		return safe_normalized(prev_normal)

	return unit_normal


# @AI:BLOCK tags=triangle3d,face

# @AI:INVARIANT degenerate triangle -> ZERO
static func triangle_normal(a: Vector3, b: Vector3, c: Vector3) -> Vector3:
	return safe_normalized((b - a).cross(c - a))


# @AI:BLOCK tags=helper,internal

# @AI:WHY closed form symmetric eigenvalues ; rows of the normalized B - lambda I give the eigenvector
# @AI:INVARIANT canonical unit direction ; zero or isotropic covariance -> ZERO
# @AI:HAZARD collinear set has a 2D least variance eigenspace ; row cross is empty , use a perpendicular
static func _symmetric_3x3_smallest_eigenvector(xx: float, xy: float, xz: float, yy: float, yz: float, zz: float) -> Vector3:
	var diagonal_sq := xx * xx + yy * yy + zz * zz
	var off_diagonal_sq := xy * xy + xz * xz + yz * yz

	if diagonal_sq <= EPS * EPS:
		return Vector3.ZERO

	if off_diagonal_sq <= EPS * EPS * diagonal_sq:
		var largest_diagonal := maxf(xx, maxf(yy, zz))
		if absf(xx - yy) <= EPS * largest_diagonal and absf(yy - zz) <= EPS * largest_diagonal:
			return Vector3.ZERO
		if xx <= yy and xx <= zz:
			return Vector3.RIGHT
		if yy <= zz:
			return Vector3.UP
		return Vector3.BACK

	var mean := (xx + yy + zz) / 3.0
	var spread_sq := (xx - mean) * (xx - mean) + (yy - mean) * (yy - mean) + (zz - mean) * (zz - mean) + 2.0 * off_diagonal_sq
	var scale := sqrt(spread_sq / 6.0)

	if scale <= EPS * absf(mean):
		return Vector3.ZERO

	var inverse := 1.0 / scale
	var b00 := (xx - mean) * inverse
	var b11 := (yy - mean) * inverse
	var b22 := (zz - mean) * inverse
	var b01 := xy * inverse
	var b02 := xz * inverse
	var b12 := yz * inverse

	var determinant := b00 * (b11 * b22 - b12 * b12) - b01 * (b01 * b22 - b12 * b02) + b02 * (b01 * b12 - b11 * b02)
	var angle := acos(clampf(determinant * 0.5, -1.0, 1.0)) / 3.0
	var smallest := 2.0 * cos(angle + TAU / 3.0)

	var row_0 := Vector3(b00 - smallest, b01, b02)
	var row_1 := Vector3(b01, b11 - smallest, b12)
	var row_2 := Vector3(b02, b12, b22 - smallest)

	var best := row_0.cross(row_1)
	var candidate := row_0.cross(row_2)
	if candidate.length_squared() > best.length_squared():
		best = candidate

	candidate = row_1.cross(row_2)
	if candidate.length_squared() > best.length_squared():
		best = candidate

	if best.length_squared() > EPS * EPS:
		return _canonical_direction(best)

	var dominant := row_0
	if row_1.length_squared() > dominant.length_squared():
		dominant = row_1
	if row_2.length_squared() > dominant.length_squared():
		dominant = row_2

	if dominant.length_squared() <= EPS * EPS:
		return Vector3.ZERO

	return _canonical_direction(least_parallel_world_axis(dominant).cross(dominant))


# @AI:INVARIANT dominant absolute component positive ; zero -> ZERO
static func _canonical_direction(v: Vector3) -> Vector3:
	var unit := safe_normalized(v)
	if unit == Vector3.ZERO:
		return unit

	if absf(unit.x) >= absf(unit.y) and absf(unit.x) >= absf(unit.z):
		return unit if unit.x > 0.0 else -unit
	if absf(unit.y) >= absf(unit.z):
		return unit if unit.y > 0.0 else -unit
	return unit if unit.z > 0.0 else -unit
