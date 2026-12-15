class_name Sweeper
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sweep.builder|deps=geometry3d_util|callers=none|risk=4
#@ai:tags=sweep,loft,ring,sidewall,cap,uv,frame
# @AI:INVARIANT section mapped by plane local coords ; world orientation dropped
# @AI:INVARIANT anchor maps to path point ; ring point at (u_H,v_H) equals P_i
# @AI:INVARIANT side wall normal agrees with section winding ; radial test decides
# @AI:CONSTRAINT caps only for closed section ; open section keeps free rails
# @AI:CONSTRAINT degenerate input -> is_valid=false ; never emit NaN
# @AI:HAZARD corner resampling stays with caller ; max_corner_angle only warns


const EPS_LENGTH := 1e-4
const EPS_SQUARED := 1e-12
const EPS_SCALE := 1e-4
const EPS_AREA := 1e-8

const DEFAULT_SMOOTHING_DEGREES := 45.0
const DEFAULT_CORNER_DEGREES := 90.0
const DEFAULT_TWIST_DEGREES := 180.0
const DEFAULT_RING_RATIO := 0.01


# @AI:VAR input: center polyline world ; section outline world ; anchor snap point
var path := PackedVector3Array()
var section := PackedVector3Array()
var anchor := Vector3.ZERO
var is_section_closed := true
var section_normal_hint := Vector3.ZERO

# @AI:VAR per ring: scale ; twist rad ; empty -> constant ; size = path size
var ring_scale := PackedFloat32Array()
var ring_twist := PackedFloat32Array()

# @AI:VAR policy: smoothing angle rad ; corner warn limit rad ; twist warn limit rad
var smoothing_angle := deg_to_rad(DEFAULT_SMOOTHING_DEGREES)
var max_corner_angle := deg_to_rad(DEFAULT_CORNER_DEGREES)
var twist_limit := deg_to_rad(DEFAULT_TWIST_DEGREES)

# @AI:VAR policy: duplicate segment filter m ; degenerate ring ratio
var min_segment_length := EPS_LENGTH
var ring_area_ratio := DEFAULT_RING_RATIO


# @AI:SCHEMA SweepResult: is_valid:bool ; message:String ; vertices:PackedVector3Array ; normals:PackedVector3Array ; uvs:PackedVector2Array ; indices:PackedInt32Array ; rings:Array[PackedVector3Array] ; ring_indices:PackedInt32Array ; warnings:PackedStringArray
class SweepResult:
	var is_valid := false
	var message := ""
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()
	var rings: Array[PackedVector3Array] = []
	var ring_indices := PackedInt32Array()
	var warnings := PackedStringArray()


# @AI:SCHEMA SectionData: is_closed:bool ; points:PackedVector3Array ; u:PackedFloat32Array ; v:PackedFloat32Array ; perimeter:PackedFloat32Array ; area:float ; normal:Vector3 ; axis:Vector3 ; anchor_u:float ; anchor_v:float ; anchor_plane_offset:float ; max_radius:float
class SectionData:
	var is_closed := true
	var points := PackedVector3Array()
	var u := PackedFloat32Array()
	var v := PackedFloat32Array()
	var perimeter := PackedFloat32Array()
	var area := 0.0
	var normal := Vector3.ZERO
	var axis := Vector3.ZERO
	var anchor_u := 0.0
	var anchor_v := 0.0
	var anchor_plane_offset := 0.0
	var max_radius := 0.0


	func count() -> int:
		return points.size()


# @AI:SCHEMA PathData: points:PackedVector3Array ; source_index:PackedInt32Array ; tangents:PackedVector3Array ; lengths:PackedFloat32Array ; total_length:float ; corner_angle:PackedFloat32Array ; curvature:PackedFloat32Array ; normals:PackedVector3Array ; binormals:PackedVector3Array
class PathData:
	var points := PackedVector3Array()
	var source_index := PackedInt32Array()
	var tangents := PackedVector3Array()
	var lengths := PackedFloat32Array()
	var total_length := 0.0
	var corner_angle := PackedFloat32Array()
	var curvature := PackedFloat32Array()
	var normals := PackedVector3Array()
	var binormals := PackedVector3Array()


# @AI:BLOCK tags=sweep,entry,pipeline

# @AI:INVARIANT side wall first ; caps appended after ; indices are global
# @AI:HAZARD ring_scale / ring_twist index original path order ; dedup remaps by source_index
func build() -> SweepResult:
	var result := SweepResult.new()

	if path.size() < 2:
		result.message = "path needs at least 2 points"
		return result

	if section.size() < 2:
		result.message = "section needs at least 2 points"
		return result

	if not ring_scale.is_empty() and ring_scale.size() != path.size():
		result.message = "ring_scale size mismatch"
		return result

	if not ring_twist.is_empty() and ring_twist.size() != path.size():
		result.message = "ring_twist size mismatch"
		return result

	var path_data := _prepare_path()
	if path_data == null:
		result.message = "path degenerate"
		return result

	var section_data := _prepare_section(result)
	if section_data == null:
		result.message = "section degenerate"
		return result

	_build_frames(path_data, section_data)
	if path_data.normals[0] == Vector3.ZERO:
		result.message = "initial frame degenerate"
		return result

	_collect_warnings(path_data, section_data, result)

	var kept := _build_rings(path_data, section_data, result)

	if kept.size() < 2:
		result.message = "all rings removed"
		return result

	_append_side_wall(path_data, section_data, result, kept)

	if section_data.is_closed:
		_append_cap(path_data, result, result.rings[0], kept[0], -path_data.tangents[kept[0]])
		_append_cap(path_data, result, result.rings[result.rings.size() - 1], kept[kept.size() - 1], path_data.tangents[kept[kept.size() - 1]])

	result.ring_indices = kept
	result.is_valid = result.indices.size() >= 3

	if not result.is_valid:
		result.message = "no triangle emitted"

	return result


# @AI:BLOCK tags=path,dedup,tangent,curvature

# @AI:INVARIANT source_index maps deduped point -> original path index
# @AI:INVARIANT tangent = central difference interior ; one sided ends
func _prepare_path() -> PathData:
	if path.size() < 2:
		return null

	var data := PathData.new()
	data.points.append(path[0])
	data.source_index.append(0)

	for i in range(1, path.size()):
		var candidate := path[i]
		var previous := data.points[data.points.size() - 1]

		if previous.distance_to(candidate) < min_segment_length:
			continue

		data.points.append(candidate)
		data.source_index.append(i)

	if data.points.size() < 2:
		return null

	data.lengths = Geometry3DUtil.polyline_cumulative_lengths(data.points)
	data.total_length = data.lengths[data.lengths.size() - 1]

	if data.total_length < min_segment_length:
		return null

	data.tangents = Geometry3DUtil.polyline_tangents(data.points)

	var count := data.points.size()

	# @AI:INVARIANT corner_angle[0] = 0 ; curvature ends INF
	data.corner_angle.resize(count)
	data.corner_angle[0] = 0.0

	for i in range(1, count):
		data.corner_angle[i] = Geometry3DUtil.angle_between_directions(data.tangents[i], data.tangents[i - 1])

	data.curvature.resize(count)
	data.curvature[0] = INF
	data.curvature[count - 1] = INF

	for i in range(1, count - 1):
		data.curvature[i] = Geometry3DUtil.triangle_circumradius(data.points[i - 1], data.points[i], data.points[i + 1])

	return data


# @AI:BLOCK tags=section,newell,plane,anchor

# @AI:HAZARD open section uses consecutive edges only ; no closing edge
# @AI:INVARIANT anchor normal component dropped ; planarity warned
func _prepare_section(result: SweepResult) -> SectionData:
	var data := SectionData.new()
	data.is_closed = is_section_closed

	var points := PackedVector3Array(section)

	if points.size() < 3:
		return null

	if data.is_closed and points[0].distance_to(points[points.size() - 1]) <= min_segment_length:
		points.remove_at(points.size() - 1)

	if points.size() < 3:
		return null

	var centroid := Geometry3DUtil.points_centroid(points)
	var normal := _section_normal(points, centroid, data.is_closed)

	if normal == Vector3.ZERO:
		return null

	if section_normal_hint != Vector3.ZERO and normal.dot(section_normal_hint) < 0.0:
		points.reverse()
		normal = -normal

	var deviation := Geometry3DUtil.plane_max_deviation(points, centroid, normal)

	if deviation > EPS_LENGTH:
		result.warnings.append("section is not planar ; projected")
		for i in range(points.size()):
			points[i] = Geometry3DUtil.project_point_on_plane(points[i], centroid, normal)

	var axis := _section_axis(points)

	if axis == Vector3.ZERO:
		return null

	var axis_secondary := normal.cross(axis)

	data.points = points
	data.normal = normal
	data.axis = axis
	data.u.resize(points.size())
	data.v.resize(points.size())

	for k in range(points.size()):
		var offset := points[k] - centroid
		data.u[k] = offset.dot(axis)
		data.v[k] = offset.dot(axis_secondary)

	var edge_count := points.size() if data.is_closed else points.size() - 1
	data.area = absf(_section_signed_area(data.u, data.v, edge_count, data.is_closed))

	if data.is_closed and data.area <= EPS_AREA:
		return null

	data.perimeter = _cumulative_perimeter(points, data.is_closed)

	var anchor_offset := anchor - centroid
	data.anchor_u = anchor_offset.dot(axis)
	data.anchor_v = anchor_offset.dot(axis_secondary)
	data.anchor_plane_offset = absf(anchor_offset.dot(normal))

	if data.anchor_plane_offset > EPS_LENGTH:
		result.warnings.append("anchor off section plane ; normal component dropped")

	data.max_radius = _section_max_radius(data)
	return data


# @AI:BLOCK tags=frame,transport,twist

# @AI:WHY reference axis seeds roll ; U turn flip lives in parallel_transport_normal
func _build_frames(path_data: PathData, section_data: SectionData) -> void:
	var count := path_data.points.size()
	path_data.normals.resize(count)
	path_data.binormals.resize(count)

	var frame := Geometry3DUtil.orthonormal_frame(path_data.tangents[0], section_data.axis)

	if frame.size() >= 3:
		path_data.normals[0] = frame[1]
		path_data.binormals[0] = frame[2]

	for i in range(count - 1):
		path_data.normals[i + 1] = Geometry3DUtil.parallel_transport_normal(path_data.normals[i], path_data.tangents[i], path_data.tangents[i + 1])
		path_data.binormals[i + 1] = Geometry3DUtil.safe_normalized(path_data.tangents[i + 1].cross(path_data.normals[i + 1]))


# @AI:BLOCK tags=ring,scale,twist,degenerate

# @AI:INVARIANT result.rings holds only kept rings ; kept maps row -> path index
func _build_rings(path_data: PathData, section_data: SectionData, result: SweepResult) -> PackedInt32Array:
	var kept := PackedInt32Array()
	var ring_count := path_data.points.size()

	for i in range(ring_count):
		var scale := _ring_scale_at(path_data, i)
		var twist := _ring_twist_at(path_data, i)
		var ring := _pack_ring(path_data, section_data, i, scale, twist)

		if not _ring_is_valid(ring, scale, path_data, section_data, i):
			continue

		kept.append(i)
		result.rings.append(ring)

	var removed := ring_count - kept.size()
	if removed > 0:
		result.warnings.append("removed %d degenerate rings" % removed)

	return kept


func _pack_ring(path_data: PathData, section_data: SectionData, ring_index: int, scale: float, twist: float) -> PackedVector3Array:
	var point_count := section_data.count()
	var ring := PackedVector3Array()
	ring.resize(point_count)

	var normal := path_data.normals[ring_index]
	var binormal := path_data.binormals[ring_index]
	var cos_twist := cos(twist)
	var sin_twist := sin(twist)
	var center := path_data.points[ring_index]
	var twist_normal := normal * cos_twist + binormal * sin_twist
	var twist_binormal := binormal * cos_twist - normal * sin_twist

	for k in range(point_count):
		var du := section_data.u[k] - section_data.anchor_u
		var dv := section_data.v[k] - section_data.anchor_v
		ring[k] = center + twist_normal * (du * scale) + twist_binormal * (dv * scale)

	return ring


# @AI:BLOCK tags=sidewall,winding,index,normal

# @AI:WHY radial reference vector ; tangent test is zero on straight paths
# @AI:HAZARD diagonal swap cannot flip a quad ; reverse corner order instead
func _append_side_wall(path_data: PathData, section_data: SectionData, result: SweepResult, kept: PackedInt32Array) -> void:
	var point_count := section_data.count()
	var column_count := point_count
	if section_data.is_closed:
		column_count += 1

	var row_count := kept.size()
	var side_count := row_count * column_count
	var total_length := path_data.total_length
	var total_perimeter := section_data.perimeter[section_data.perimeter.size() - 1]

	var positions := PackedVector3Array()
	var uvs := PackedVector2Array()
	var groups := PackedInt32Array()
	positions.resize(side_count)
	uvs.resize(side_count)
	groups.resize(side_count)

	for row in range(row_count):
		var ring_index := kept[row]
		var ring := result.rings[row]
		var v_coord := path_data.lengths[ring_index] / total_length

		for column in range(column_count):
			var side := row * column_count + column
			var k := column % point_count
			positions[side] = ring[k]
			uvs[side] = Vector2(section_data.perimeter[column] / total_perimeter, v_coord)
			groups[side] = row * point_count + k

	var faces := PackedInt32Array()
	var face_normals := PackedVector3Array()

	for row in range(row_count - 1):
		var ring_a := path_data.points[kept[row]]
		var ring_b := path_data.points[kept[row + 1]]
		var path_middle := (ring_a + ring_b) * 0.5

		for column in range(column_count - 1):
			var a := row * column_count + column
			var b := row * column_count + column + 1
			var c := (row + 1) * column_count + column + 1
			var d := (row + 1) * column_count + column
			var normal := (positions[b] - positions[a]).cross(positions[d] - positions[a])

			if normal.length_squared() <= EPS_SQUARED:
				continue

			var quad_middle := (positions[a] + positions[b] + positions[c] + positions[d]) * 0.25

			if normal.dot(quad_middle - path_middle) < 0.0:
				_append_face(faces, face_normals, positions, a, d, b)
				_append_face(faces, face_normals, positions, d, c, b)
			else:
				_append_face(faces, face_normals, positions, a, b, d)
				_append_face(faces, face_normals, positions, b, c, d)

	var group_normals := PackedVector3Array()
	group_normals.resize(row_count * point_count)

	for f in range(face_normals.size()):
		var normal := face_normals[f]
		var i0 := faces[f * 3]
		var i1 := faces[f * 3 + 1]
		var i2 := faces[f * 3 + 2]
		_accumulate_corner(group_normals, groups, positions, normal, i0, i1, i2)
		_accumulate_corner(group_normals, groups, positions, normal, i1, i2, i0)
		_accumulate_corner(group_normals, groups, positions, normal, i2, i0, i1)

	for g in range(group_normals.size()):
		group_normals[g] = Geometry3DUtil.safe_normalized(group_normals[g])

	var smooth_limit := cos(smoothing_angle)
	var render_of_side := PackedInt32Array()
	render_of_side.resize(side_count)

	for s in range(side_count):
		render_of_side[s] = -1

	for f in range(face_normals.size()):
		var normal := face_normals[f]

		for corner in range(3):
			var side := faces[f * 3 + corner]
			var smooth := group_normals[groups[side]]

			if smooth != Vector3.ZERO and normal.dot(smooth) >= smooth_limit:
				if render_of_side[side] < 0:
					render_of_side[side] = result.vertices.size()
					result.vertices.append(positions[side])
					result.normals.append(smooth)
					result.uvs.append(uvs[side])

				result.indices.append(render_of_side[side])
			else:
				result.vertices.append(positions[side])
				result.normals.append(normal)
				result.uvs.append(uvs[side])
				result.indices.append(result.vertices.size() - 1)


# @AI:BLOCK tags=cap,earcut,uv,closed

# @AI:INVARIANT cap plane basis (e_a,e_b,n_c) right handed ; CCW = outward
# @AI:HAZARD triangulate_polygon winding is input dependent ; orient each triangle
func _append_cap(path_data: PathData, result: SweepResult, ring: PackedVector3Array, ring_index: int, cap_normal: Vector3) -> void:
	var point_count := ring.size()

	if point_count < 3:
		return

	var center := path_data.points[ring_index]
	var axis_a := path_data.normals[ring_index]

	if axis_a.length_squared() <= EPS_SQUARED:
		axis_a = Geometry3DUtil.safe_normalized(Geometry3DUtil.project_vector_on_plane(Geometry3DUtil.least_parallel_world_axis(cap_normal), cap_normal))

	var axis_b := cap_normal.cross(axis_a)

	if axis_b.length_squared() <= EPS_SQUARED:
		axis_b = path_data.binormals[ring_index]

	var coordinates := PackedVector2Array()
	coordinates.resize(point_count)

	var minimum := Vector2(INF, INF)
	var maximum := Vector2(-INF, -INF)

	for k in range(point_count):
		var offset := ring[k] - center
		var coordinate := Vector2(offset.dot(axis_a), offset.dot(axis_b))
		coordinates[k] = coordinate
		minimum = Vector2(minf(minimum.x, coordinate.x), minf(minimum.y, coordinate.y))
		maximum = Vector2(maxf(maximum.x, coordinate.x), maxf(maximum.y, coordinate.y))

	var span := maximum - minimum

	if span.x <= EPS_LENGTH or span.y <= EPS_LENGTH:
		result.warnings.append("cap degenerate")
		return

	var order := PackedInt32Array()
	order.resize(point_count)

	for k in range(point_count):
		order[k] = k

	if _polygon_signed_area(coordinates) < 0.0:
		order.reverse()
		coordinates.reverse()

	var triangles := Geometry2D.triangulate_polygon(coordinates)

	if triangles.is_empty():
		result.warnings.append("cap triangulation failed")
		return

	var base := result.vertices.size()

	for k in range(point_count):
		var coordinate := coordinates[k]
		result.vertices.append(ring[order[k]])
		result.normals.append(cap_normal)
		result.uvs.append((coordinate - minimum) / span)

	for t in range(0, triangles.size(), 3):
		var i0 := base + triangles[t]
		var i1 := base + triangles[t + 1]
		var i2 := base + triangles[t + 2]
		var normal := Geometry3DUtil.triangle_normal(result.vertices[i0], result.vertices[i1], result.vertices[i2])

		if normal == Vector3.ZERO:
			continue

		if normal.dot(cap_normal) < 0.0:
			var swap := i1
			i1 = i2
			i2 = swap

		result.indices.append(i0)
		result.indices.append(i1)
		result.indices.append(i2)


# @AI:BLOCK tags=helper,internal

# @AI:INVARIANT closed -> Newell over distinct points ; open -> consecutive edges only
static func _section_normal(points: PackedVector3Array, centroid: Vector3, is_closed: bool) -> Vector3:
	if is_closed:
		var closed_normal := Geometry3DUtil.polygon_normal_newell(points)
		if closed_normal != Vector3.ZERO:
			return closed_normal
	else:
		var sum := Vector3.ZERO
		for k in range(points.size() - 1):
			sum += (points[k] - centroid).cross(points[k + 1] - centroid)

		var open_normal := Geometry3DUtil.safe_normalized(sum)
		if open_normal != Vector3.ZERO:
			return open_normal

	return Geometry3DUtil.points_pca_normal(points)


# @AI:HAZARD first edge shorter than filter -> longest edge keeps e1 non zero
static func _section_axis(points: PackedVector3Array) -> Vector3:
	if points[0].distance_to(points[1]) >= EPS_LENGTH:
		return Geometry3DUtil.safe_normalized(points[1] - points[0])

	var best := Vector3.ZERO
	var best_length := 0.0

	for k in range(points.size() - 1):
		var delta := points[k + 1] - points[k]
		var length := delta.length()

		if length > best_length:
			best_length = length
			best = Geometry3DUtil.safe_normalized(delta)

	return best


# @AI:INVARIANT closed last edge wraps to 0 ; open edge count = count - 1
static func _section_signed_area(u: PackedFloat32Array, v: PackedFloat32Array, edge_count: int, is_closed: bool) -> float:
	var count := u.size()
	var sum := 0.0

	for k in range(edge_count):
		var next := k + 1
		if is_closed:
			next = (k + 1) % count

		if next >= count:
			break

		sum += u[k] * v[next] - u[next] * v[k]

	return 0.5 * sum


static func _polygon_signed_area(points: PackedVector2Array) -> float:
	var count := points.size()
	var sum := 0.0

	for k in range(count):
		var next := (k + 1) % count
		sum += points[k].x * points[next].y - points[next].x * points[k].y

	return 0.5 * sum


# @AI:INVARIANT size = count + 1 ; last entry = perimeter
static func _cumulative_perimeter(points: PackedVector3Array, is_closed: bool) -> PackedFloat32Array:
	var result := PackedFloat32Array()
	var count := points.size()
	result.resize(count + 1)
	result[0] = 0.0

	var accumulated := 0.0
	var edge_count := count if is_closed else count - 1

	for k in range(edge_count):
		var next := (k + 1) % count
		accumulated += points[k].distance_to(points[next])
		result[k + 1] = accumulated

	result[count] = accumulated
	return result


static func _section_max_radius(data: SectionData) -> float:
	var maximum := 0.0

	for k in range(data.u.size()):
		var du := data.u[k] - data.anchor_u
		var dv := data.v[k] - data.anchor_v
		maximum = maxf(maximum, sqrt(du * du + dv * dv))

	return maximum


# @AI:INVARIANT scale > filter ; closed uses area ratio ; open uses width ratio
func _ring_is_valid(ring: PackedVector3Array, scale: float, path_data: PathData, section_data: SectionData, ring_index: int) -> bool:
	if scale <= EPS_SCALE:
		return false

	if section_data.is_closed:
		var area := _ring_projected_area(ring, path_data.points[ring_index], path_data.tangents[ring_index])
		return area / section_data.area > ring_area_ratio * ring_area_ratio

	var width := _ring_max_offset(ring, path_data.points[ring_index])
	return width > section_data.max_radius * ring_area_ratio


static func _ring_projected_area(ring: PackedVector3Array, center: Vector3, tangent: Vector3) -> float:
	var sum := Vector3.ZERO
	var count := ring.size()

	for k in range(count):
		var current := ring[k] - center
		var next := ring[(k + 1) % count] - center
		sum += current.cross(next)

	return absf(sum.dot(tangent)) * 0.5


static func _ring_max_offset(ring: PackedVector3Array, center: Vector3) -> float:
	var maximum := 0.0

	for point in ring:
		maximum = maxf(maximum, point.distance_to(center))

	return maximum


func _ring_scale_at(path_data: PathData, ring_index: int) -> float:
	if ring_scale.is_empty():
		return 1.0

	return ring_scale[path_data.source_index[ring_index]]


func _ring_twist_at(path_data: PathData, ring_index: int) -> float:
	if ring_twist.is_empty():
		return 0.0

	return ring_twist[path_data.source_index[ring_index]]


static func _append_face(faces: PackedInt32Array, normals: PackedVector3Array, positions: PackedVector3Array, i0: int, i1: int, i2: int) -> void:
	var normal := Geometry3DUtil.triangle_normal(positions[i0], positions[i1], positions[i2])

	if normal == Vector3.ZERO:
		return

	faces.append(i0)
	faces.append(i1)
	faces.append(i2)
	normals.append(normal)


static func _accumulate_corner(group_normals: PackedVector3Array, groups: PackedInt32Array, positions: PackedVector3Array, normal: Vector3, corner: int, other_a: int, other_b: int) -> void:
	var angle := _corner_angle(positions[corner], positions[other_a], positions[other_b])
	var group := groups[corner]
	group_normals[group] = group_normals[group] + normal * angle


static func _corner_angle(center: Vector3, a: Vector3, b: Vector3) -> float:
	var da := a - center
	var db := b - center
	var product := da.length() * db.length()

	if product <= EPS_SQUARED:
		return 0.0

	return acos(clampf(da.dot(db) / product, -1.0, 1.0))


# @AI:BLOCK tags=validity,warning,threshold

func _collect_warnings(path_data: PathData, section_data: SectionData, result: SweepResult) -> void:
	var count := path_data.points.size()

	if section_data.max_radius > 0.0:
		for i in range(1, count - 1):
			if path_data.curvature[i] < section_data.max_radius:
				result.warnings.append("inner self-intersection risk at ring %d" % i)
				break

	var max_corner := 0.0

	for i in range(1, count):
		max_corner = maxf(max_corner, path_data.corner_angle[i])

	if max_corner > max_corner_angle:
		result.warnings.append("corner angle exceeds limit ; resample path")

	var initial := path_data.normals[0]
	var max_twist := 0.0

	for i in range(1, count):
		var projected := initial - path_data.tangents[i] * initial.dot(path_data.tangents[i])

		if projected.length_squared() <= EPS_SQUARED:
			continue

		max_twist = maxf(max_twist, Geometry3DUtil.angle_between_directions(path_data.normals[i], projected))

	if max_twist > twist_limit:
		result.warnings.append("accumulated twist exceeds limit")
