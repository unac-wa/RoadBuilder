extends RefCounted

# Planar triangles retain the elevations of the rendered road and bridge surfaces.
class Patch:
	var vertices: PackedVector2Array
	var heights: Vector3
	var bounds: Rect2
	var edge_id: int
	var area: float

	func _init(a: Vector3, b: Vector3, c: Vector3, eid: int = -1) -> void:
		vertices = [PointUtil.point_to_xz(a), PointUtil.point_to_xz(b), PointUtil.point_to_xz(c)]
		heights = Vector3(a.y, b.y, c.y)
		bounds = Rect2(vertices[0], Vector2.ZERO).expand(vertices[1]).expand(vertices[2])
		edge_id = eid
		area = (vertices[1] - vertices[0]).cross(vertices[2] - vertices[0])


	func height(point: Vector2) -> float:
		var first := vertices[0]
		var db := (point - first).cross(vertices[2] - first) / area
		var dc := (vertices[1] - first).cross(point - first) / area
		return heights.x + db * (heights.y - heights.x) + dc * (heights.z - heights.x)


	func meets_footing(center: Vector2, top: float, radius: float) -> bool:
		if not bounds.grow(radius).has_point(center):
			return false
		if minf(heights.x, minf(heights.y, heights.z)) > top or maxf(heights.x, maxf(heights.y, heights.z)) < -0.1:
			return false
		if Geometry2D.is_point_in_polygon(center, vertices):
			return true
		for index in 3:
			var closest := Geometry2D.get_closest_point_to_segment(center, vertices[index], vertices[(index + 1) % 3])
			if center.distance_squared_to(closest) < radius * radius:
				return true
		return false


class Ring:
	var center: Vector3
	var lateral: Vector3

	func _init(curve: CurveSample, station: float) -> void:
		lateral = RoadMeshGeometry.face_lateral(curve, station)
		center = RoadGeometry.point_at_station(curve, station) + lateral * curve.offset_at(station)


static func rings(curve: CurveSample, span: Vector2) -> Array[Ring]:
	var result: Array[Ring] = []
	if span.y - span.x < RoadGeometry.EPS:
		return result
	result.append(Ring.new(curve, span.x))
	for index in range(RoadGeometry.station_index(curve.cum, span.x) + 1, curve.cum.size()):
		var station := curve.cum[index]
		if station >= span.y - RoadGeometry.MIN_LENGTH:
			break
		if station > span.x + RoadGeometry.MIN_LENGTH:
			result.append(Ring.new(curve, station))
	result.append(Ring.new(curve, span.y))
	return result


static func band(rows: Array[Ring], bounds: Rect2, offsets: Vector2, lift: float, eid: int) -> Array[Patch]:
	var result: Array[Patch] = []
	if offsets.y - offsets.x < RoadGeometry.EPS:
		return result
	for index in range(rows.size() - 1):
		var from := rows[index]
		var to := rows[index + 1]
		var a := RoadGeometry.at_height(from.center + from.lateral * offsets.x, lift)
		var b := RoadGeometry.at_height(to.center + to.lateral * offsets.x, lift)
		var c := RoadGeometry.at_height(to.center + to.lateral * offsets.y, lift)
		var d := RoadGeometry.at_height(from.center + from.lateral * offsets.y, lift)
		append_patch(result, bounds, a, b, c, eid)
		append_patch(result, bounds, a, c, d, eid)
	return result


static func append_patch(result: Array[Patch], bounds: Rect2, a: Vector3, b: Vector3, c: Vector3, eid: int) -> void:
	var patch := Patch.new(a, b, c, eid)
	if absf(patch.area) > RoadGeometry.MIN_LENGTH and bounds.intersects(patch.bounds, true):
		result.append(patch)


# Vertices of the common footprint suffice because the vertical gap of two
# planar triangles is affine over their overlap.
static func common_points(upper: Patch, lower: Patch) -> PackedVector2Array:
	var points := PackedVector2Array()
	if not upper.bounds.intersects(lower.bounds):
		return points
	var a := upper.vertices
	var b := lower.vertices
	for i in 3:
		if Geometry2D.is_point_in_polygon(a[i], b):
			points.append(a[i])
		if Geometry2D.is_point_in_polygon(b[i], a):
			points.append(b[i])
		for j in 3:
			var hit: Variant = Geometry2D.segment_intersects_segment(a[i], a[(i + 1) % 3], b[j], b[(j + 1) % 3])
			if hit is Vector2:
				points.append(hit)
	if points.size() < 3:
		return PackedVector2Array()
	var hull := Geometry2D.convex_hull(points)
	return hull if absf(RoadGeometry.signed_area(hull)) > RoadGeometry.MIN_LENGTH else PackedVector2Array()
