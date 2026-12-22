extends RefCounted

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
			var first := sidewalks.size()
			_capture_edge(row.get(MeshContext.LAYER_SIDEWALK), obstacles, sidewalks, true)
			if builder.is_sidewalk_edge(eid) and first < sidewalks.size():
				_add_open_sides(builder, eid, sidewalks, first)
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


# 独立人行道是整幅步行面。另一侧和开放端面可接入，占地只记录一次。
static func _add_open_sides(builder: RoadMeshBuilder, eid: int, spans: Array[SidewalkSpan], first: int) -> void:
	var last := spans.size() - 1
	var opposite: Array[SidewalkSpan] = []
	for i in range(first, last + 1):
		var q := spans[i]
		opposite.append(SidewalkSpan.new(q.outer_a, q.outer_b, q.inner_b, q.inner_a))
		if i == q.run_last:
			_index_run(opposite, spans)
			opposite.clear()
	var start := spans[first]
	var end := spans[last]
	if builder.is_sidewalk_dead_end(eid, false):
		_add_cap(spans, start.inner_a, start.outer_a, start.inner_b, start.outer_b)
	if builder.is_sidewalk_dead_end(eid, true):
		_add_cap(spans, end.inner_b, end.outer_b, end.inner_a, end.outer_a)


static func _add_cap(spans: Array[SidewalkSpan], a: Vector3, b: Vector3, next_a: Vector3, next_b: Vector3) -> void:
	# The first tessellation interval is arbitrary. Use the inward normal and
	# the usable width of the end face, independent of the sampling density.
	var along := _xz(b - a)
	if along.length() <= EPS:
		return
	var inward := along.orthogonal()
	if inward.dot(_xz(next_a + next_b - a - b)) < 0.0:
		inward = -inward
	var depth := Vector3(inward.x, 0, inward.y)
	var cap := SidewalkSpan.new(a + depth, b + depth, b, a)
	cap.run_first = spans.size()
	cap.run_last = spans.size()
	spans.append(cap)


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


static func _index_run(run: Array[SidewalkSpan], sidewalks: Array[SidewalkSpan]) -> void:
	var total := 0.0
	for quad in run:
		quad.before = total
		total += quad.length
	var first_span := sidewalks.size()
	for quad in run:
		quad.after = total - quad.before - quad.length
		if quad.length > EPS:
			sidewalks.append(quad)
	for index in range(first_span, sidewalks.size()):
		sidewalks[index].run_first = first_span
		sidewalks[index].run_last = sidewalks.size() - 1


static func _finish_run(run: Array[SidewalkSpan], obstacles: Array[PackedVector2Array], sidewalks: Array[SidewalkSpan], walkable: bool) -> void:
	if walkable:
		_index_run(run, sidewalks)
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
