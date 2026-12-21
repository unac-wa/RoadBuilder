extends RefCounted

const MAX_CONNECTION_DISTANCE := 24.0
const MAX_HEIGHT_DIFFERENCE := 0.45
const MAX_PATH_GRADE := 0.12
const CURB_STEP_ALLOWANCE := MeshContext.CURB_HEIGHT + 0.02
const MIN_FRONTAGE_WIDTH := 0.8
const MAX_STRIP_QUADS := 12
const EPS := 0.001
const AREA_EPS := 0.0005


class SidewalkSpan:
	var inner_a: Vector3
	var inner_b: Vector3
	var outer_a: Vector3
	var outer_b: Vector3
	var before := 0.0
	var after := 0.0
	var length := 0.0
	var run_first := 0
	var run_last := 0

	func _init(a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
		inner_a = a
		inner_b = b
		outer_a = d
		outer_b = c
		length = RoadGeometry.flat_distance(d, c)


class PathCandidate:
	var target: Vector3
	var distance: float
	var corridor: PackedVector2Array
	var order: int

	func _init(endpoint: Vector3, span: float, polygon: PackedVector2Array, index: int) -> void:
		target = endpoint
		distance = span
		corridor = polygon
		order = index


# Call at the end of a committed mesh publication, while all part rows agree.
static func capture(builder: RoadMeshBuilder) -> Dictionary:
	var obstacles: Array[PackedVector2Array] = []
	var sidewalks: Array[SidewalkSpan] = []
	if builder != null and builder.parts.ready:
		var edge_ids := builder.parts.edge_parts.keys()
		edge_ids.sort()
		for eid: int in edge_ids:
			var row: Dictionary = builder.parts.edge_parts[eid]
			_capture_edge(row.get(MeshContext.LAYER_ASPHALT), obstacles, sidewalks, false)
			_capture_edge(row.get(MeshContext.LAYER_SIDEWALK), obstacles, sidewalks, true)
		var node_ids := builder.parts.node_parts.keys()
		node_ids.sort()
		for nid: int in node_ids:
			var row: Dictionary = builder.parts.node_parts[nid]
			_capture_node(row.get(MeshContext.LAYER_ASPHALT), obstacles)
			_capture_node(row.get(MeshContext.LAYER_SIDEWALK), obstacles)
	var obstacle_bounds: Array[Rect2] = []
	for polygon in obstacles:
		obstacle_bounds.append(_bounds(polygon))
	return {"obstacles": obstacles, "sidewalks": sidewalks, "obstacle_bounds": obstacle_bounds}


# SurfaceBuilder retains the unindexed world vertices sent to the mesh publisher.
static func _capture_edge(surface: SurfaceBuilder, obstacles: Array[PackedVector2Array], sidewalks: Array[SidewalkSpan], walkable: bool) -> void:
	if surface == null:
		return
	var vertices := surface._verts
	var normals := surface._normals
	var run: Array[SidewalkSpan] = []
	var index := 0
	while index < vertices.size():
		if normals[index].y <= 0.5:
			index += 3
			continue
		var quad := _read_quad(vertices, normals, index)
		if quad == null:
			_finish_run(run, obstacles, sidewalks, walkable)
			_append_triangle(obstacles, vertices[index], vertices[index + 1], vertices[index + 2])
			index += 3
			continue
		if not run.is_empty() and (quad.inner_a != run[-1].inner_b or quad.outer_a != run[-1].outer_b):
			_finish_run(run, obstacles, sidewalks, walkable)
		run.append(quad)
		index += 6
	_finish_run(run, obstacles, sidewalks, walkable)


# An edge ribbon emits inner/inner/outer/outer quads. SurfaceBuilder may flip
# each triangle but keeps its first vertex and the shared diagonal.
static func _read_quad(vertices: PackedVector3Array, normals: PackedVector3Array, index: int) -> SidewalkSpan:
	if index + 5 >= vertices.size() or normals[index + 3].y <= 0.5 or vertices[index] != vertices[index + 3]:
		return null
	var a := vertices[index]
	var b := vertices[index + 1]
	var c := vertices[index + 2]
	var d := vertices[index + 4]
	var last := vertices[index + 5]
	if c != d and c != last:
		var swap := c
		c = b
		b = swap
	if c == d:
		d = last
	elif c != last:
		return null
	return SidewalkSpan.new(a, b, c, d)


static func _finish_run(run: Array[SidewalkSpan], obstacles: Array[PackedVector2Array], sidewalks: Array[SidewalkSpan], walkable: bool) -> void:
	var total := 0.0
	for quad in run:
		quad.before = total
		total += quad.length
	if walkable:
		var first_span := sidewalks.size()
		for quad in run:
			quad.after = total - quad.before - quad.length
			if quad.length > EPS:
				sidewalks.append(quad)
		for index in range(first_span, sidewalks.size()):
			sidewalks[index].run_first = first_span
			sidewalks[index].run_last = sidewalks.size() - 1
	for first in range(0, run.size(), MAX_STRIP_QUADS):
		var last := mini(first + MAX_STRIP_QUADS, run.size()) - 1
		var polygon := PackedVector2Array([_xz(run[first].inner_a)])
		for index in range(first, last + 1):
			polygon.append(_xz(run[index].inner_b))
		polygon.append(_xz(run[last].outer_b))
		for index in range(last, first - 1, -1):
			polygon.append(_xz(run[index].outer_a))
		if JunctionHull.is_simple(polygon) and _area(polygon) > AREA_EPS:
			obstacles.append(polygon)
			continue
		# Degenerate or folded quads still contribute their projected surface triangles.
		for index in range(first, last + 1):
			var quad := run[index]
			_append_triangle(obstacles, quad.inner_a, quad.inner_b, quad.outer_b)
			_append_triangle(obstacles, quad.inner_a, quad.outer_b, quad.outer_a)
	run.clear()


static func _capture_node(surface: SurfaceBuilder, obstacles: Array[PackedVector2Array]) -> void:
	if surface == null:
		return
	var vertices := surface._verts
	var normals := surface._normals
	for index in range(0, vertices.size(), 3):
		if normals[index].y > 0.5:
			_append_triangle(obstacles, vertices[index], vertices[index + 1], vertices[index + 2])


static func _append_triangle(obstacles: Array[PackedVector2Array], a: Vector3, b: Vector3, c: Vector3) -> void:
	var polygon := PackedVector2Array([_xz(a), _xz(b), _xz(c)])
	if _area(polygon) > AREA_EPS:
		obstacles.append(polygon)


static func connect_path(origin: Vector2, roads: Dictionary, blocked: Array, width: float) -> PackedVector3Array:
	return connection(origin, roads, blocked, width).get("path", PackedVector3Array())


static func connection(origin: Vector2, roads: Dictionary, blocked: Array, width: float) -> Dictionary:
	if not origin.is_finite() or not is_finite(width) or width <= EPS:
		return {}
	var sidewalks: Array = roads.get("sidewalks", [])
	var candidates: Array[PathCandidate] = []
	for index in sidewalks.size():
		var span: SidewalkSpan = sidewalks[index]
		var along := Geometry2DUtil.closest_param_on_segment(origin, _xz(span.outer_a), _xz(span.outer_b))
		var closest := _xz(span.outer_a.lerp(span.outer_b, along))
		if origin.distance_squared_to(closest) > MAX_CONNECTION_DISTANCE * MAX_CONNECTION_DISTANCE:
			continue
		var candidate := _path_candidate(origin, sidewalks, width, index, along, candidates.size())
		if candidate != null:
			candidates.append(candidate)
		# A sampled corner or an obstacle may leave space only farther along the same run.
		if absf(along - 0.5) * span.length > EPS:
			var middle := _path_candidate(origin, sidewalks, width, index, 0.5, candidates.size())
			if middle != null:
				candidates.append(middle)
	if candidates.is_empty():
		return {}
	candidates.sort_custom(func(a: PathCandidate, b: PathCandidate) -> bool:
		return a.order < b.order if a.distance == b.distance else a.distance < b.distance
	)
	var nearby: Array[PackedVector2Array] = []
	var nearby_bounds: Array[Rect2] = []
	var query := Rect2(origin, Vector2.ZERO).grow(MAX_CONNECTION_DISTANCE + width)
	_collect_obstacles(roads.get("obstacles", []), roads.get("obstacle_bounds", []), query, nearby, nearby_bounds)
	_collect_obstacles(blocked, [], query, nearby, nearby_bounds)
	for candidate in candidates:
		if _corridor_is_clear(candidate.corridor, nearby, nearby_bounds):
			return {
				"path": PackedVector3Array([Vector3(origin.x, 0.0, origin.y), candidate.target]),
				"corridor": candidate.corridor,
			}
	return {}


static func _path_candidate(origin: Vector2, sidewalks: Array, width: float, index: int, preferred: float, order: int) -> PathCandidate:
	var span: SidewalkSpan = sidewalks[index]
	var a := _xz(span.outer_a)
	var b := _xz(span.outer_b)
	var half_width := width * 0.5
	var start := maxf(0.0, (half_width - span.before) / span.length)
	var finish := minf(1.0, 1.0 - (half_width - span.after) / span.length)
	if finish < start:
		return null
	var t := clampf(preferred, start, finish)
	var target := span.outer_a.lerp(span.outer_b, t)
	var delta := _xz(target) - origin
	var distance := delta.length()
	if distance <= EPS or distance > MAX_CONNECTION_DISTANCE or not _height_is_reachable(target.y, distance):
		return null
	var axis := (b - a) / span.length
	var inward := _xz(span.inner_a.lerp(span.inner_b, t) - target)
	var lateral := axis.orthogonal()
	if lateral.dot(inward) < 0.0:
		lateral = -lateral
	var direction := delta / distance
	var alignment := direction.dot(lateral)
	if alignment <= EPS or lateral.dot(inward) + EPS < width:
		return null
	var end_half_width := half_width / alignment
	var station := span.length * t
	if end_half_width > minf(span.before + station, span.after + span.length - station) + EPS:
		return null
	if not _opening_is_walkable(sidewalks, index, span.before + station, end_half_width, width):
		return null
	var path_side := direction.orthogonal() * half_width
	var rim_side := axis * end_half_width * signf(axis.dot(path_side))
	if distance <= absf(direction.dot(rim_side)) + EPS:
		return null
	var endpoint := _xz(target)
	var corridor := PackedVector2Array([origin - path_side, origin + path_side, endpoint + rim_side, endpoint - rim_side])
	return PathCandidate.new(target, distance, corridor, order)


static func _opening_is_walkable(sidewalks: Array, index: int, station: float, half_opening: float, width: float) -> bool:
	var span: SidewalkSpan = sidewalks[index]
	var from := station - half_opening
	var to := station + half_opening
	var first := index
	while first > span.run_first and (sidewalks[first] as SidewalkSpan).before > from:
		first -= 1
	for cursor in range(first, span.run_last + 1):
		var part: SidewalkSpan = sidewalks[cursor]
		if part.before >= to:
			break
		var axis := _xz(part.outer_b - part.outer_a) / part.length
		var lateral := axis.orthogonal()
		var start_width := lateral.dot(_xz(part.inner_a - part.outer_a))
		var end_width := lateral.dot(_xz(part.inner_b - part.outer_b))
		var start := clampf((from - part.before) / part.length, 0.0, 1.0)
		var finish := clampf((to - part.before) / part.length, 0.0, 1.0)
		var narrowest := minf(absf(lerpf(start_width, end_width, start)), absf(lerpf(start_width, end_width, finish)))
		if narrowest + EPS < width:
			return false
	return true


static func _height_is_reachable(height: float, distance: float) -> bool:
	var difference := absf(height)
	return difference <= MAX_HEIGHT_DIFFERENCE and difference <= maxf(CURB_STEP_ALLOWANCE, distance * MAX_PATH_GRADE)


static func _collect_obstacles(polygons: Array, bounds: Array, query: Rect2, nearby: Array[PackedVector2Array], nearby_bounds: Array[Rect2]) -> void:
	for index in polygons.size():
		var polygon: PackedVector2Array = polygons[index]
		if polygon.size() < 3:
			continue
		var box: Rect2 = bounds[index] if index < bounds.size() else _bounds(polygon)
		if box.intersects(query):
			nearby.append(polygon)
			nearby_bounds.append(box)


static func _corridor_is_clear(corridor: PackedVector2Array, obstacles: Array[PackedVector2Array], bounds: Array[Rect2]) -> bool:
	var box := _bounds(corridor)
	for index in obstacles.size():
		if not box.intersects(bounds[index]):
			continue
		for overlap in Geometry2D.intersect_polygons(corridor, obstacles[index]):
			if _area(overlap) > AREA_EPS:
				return false
	return true


# Face the door toward the closest usable curb. Manual quarter turns are relative
# to this direction, so a template can also face an oblique street.
static func template_angle(center: Vector2, roads: Dictionary, width: float) -> float:
	var best := MAX_CONNECTION_DISTANCE
	var angle := 0.0
	for span: SidewalkSpan in roads.sidewalks:
		var a := _xz(span.outer_a)
		var b := _xz(span.outer_b)
		var t := Geometry2DUtil.closest_param_on_segment(center, a, b)
		var target := span.outer_a.lerp(span.outer_b, t)
		var delta := _xz(target) - center
		var distance := delta.length()
		if distance >= best or not _height_is_reachable(target.y, distance):
			continue
		var axis := (b - a).normalized()
		if axis.orthogonal().dot(delta) < 0.0:
			axis = -axis
		if axis.orthogonal().dot(_xz(span.inner_a.lerp(span.inner_b, t) - target)) < width - EPS:
			continue
		best = distance
		angle = axis.angle()
	return angle


static func street_axis(boundary: PackedVector2Array, roads: Dictionary) -> Vector2:
	if boundary.size() < 3:
		return Vector2.ZERO
	var query := _bounds(boundary).grow(MAX_CONNECTION_DISTANCE)
	var best := MAX_CONNECTION_DISTANCE
	var axis := Vector2.ZERO
	for span: SidewalkSpan in roads.get("sidewalks", []):
		var a := _xz(span.outer_a)
		var b := _xz(span.outer_b)
		if not Rect2(a.min(b), (b - a).abs()).grow(EPS).intersects(query):
			continue
		var tangent := (b - a) / span.length
		var side := tangent.orthogonal()
		for index in boundary.size():
			var from := boundary[index]
			var to := boundary[(index + 1) % boundary.size()]
			var params := Geometry2DUtil.segment_closest_params(a, b, from, to)
			var curb := span.outer_a.lerp(span.outer_b, params.x)
			var distance := _xz(curb).distance_to(from.lerp(to, params.y))
			if distance >= best or not _height_is_reachable(curb.y, distance):
				continue
			var inward := _xz(span.inner_a.lerp(span.inner_b, params.x) - curb)
			if absf(side.dot(inward)) < MIN_FRONTAGE_WIDTH:
				continue
			best = distance
			axis = tangent
	return -axis if axis.x < -EPS or (absf(axis.x) <= EPS and axis.y < 0.0) else axis


static func _bounds(polygon: PackedVector2Array) -> Rect2:
	var bounds := Rect2(polygon[0], Vector2.ZERO)
	for point in polygon:
		bounds = bounds.expand(point)
	return bounds


static func _area(polygon: PackedVector2Array) -> float:
	var double_area := 0.0
	for index in range(1, polygon.size() - 1):
		double_area += (polygon[index] - polygon[0]).cross(polygon[index + 1] - polygon[0])
	return absf(double_area) * 0.5


static func _xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)
