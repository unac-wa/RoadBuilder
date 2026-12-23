extends RefCounted

const MAX_STRIP_QUADS := 12
const EPS := 0.001
const AREA_EPS := 0.0005
const SURFACE_CACHE_LIMIT := 1024
static var _edge_surface_cache := {}
static var _node_surface_cache := {}


class SidewalkSpan:
	var inner_a: Vector3
	var inner_b: Vector3
	var outer_a: Vector3
	var outer_b: Vector3
	var inner_a_xz: Vector2
	var inner_b_xz: Vector2
	var outer_a_xz: Vector2
	var outer_b_xz: Vector2
	var outer_ab_xz: Vector2
	var outer_len_sq := 0.0
	var axis_xz: Vector2
	var lateral_xz: Vector2
	var start_width := 0.0
	var end_width := 0.0
	var before := 0.0
	var after := 0.0
	var length := 0.0
	var run_first := 0
	var run_last := 0
	var edge := -1

	func _init(a: Vector3, b: Vector3, c: Vector3, d: Vector3) -> void:
		inner_a = a
		inner_b = b
		outer_a = d
		outer_b = c
		inner_a_xz = Vector2(a.x, a.z)
		inner_b_xz = Vector2(b.x, b.z)
		outer_a_xz = Vector2(d.x, d.z)
		outer_b_xz = Vector2(c.x, c.z)
		length = RoadGeometry.flat_distance(d, c)
		outer_ab_xz = outer_b_xz - outer_a_xz
		outer_len_sq = outer_ab_xz.length_squared()
		if length > 0.0:
			axis_xz = outer_ab_xz / length
			lateral_xz = axis_xz.orthogonal()
			start_width = lateral_xz.dot(inner_a_xz - outer_a_xz)
			end_width = lateral_xz.dot(inner_b_xz - outer_b_xz)


# Call at the end of a committed mesh publication, while all part rows agree.
static func capture(builder: RoadMeshBuilder) -> Dictionary:
	var obstacles: Array[PackedVector2Array] = []
	var obstacle_edges := PackedInt32Array()
	var sidewalks: Array[SidewalkSpan] = []
	if builder != null and builder.parts.ready:
		var edge_ids := builder.parts.edge_parts.keys()
		edge_ids.sort()
		for eid: int in edge_ids:
			var row: Dictionary = builder.parts.edge_parts[eid]
			var obstacle_first := obstacles.size()
			var asphalt := _captured_edge_surface(row.get(MeshContext.LAYER_ASPHALT), false)
			for polygon: PackedVector2Array in asphalt.obstacles:
				obstacles.append(polygon)
			var first := sidewalks.size()
			var sidewalk := _captured_edge_surface(row.get(MeshContext.LAYER_SIDEWALK), true)
			for index in sidewalk.spans.size():
				var span: SidewalkSpan = sidewalk.spans[index]
				span.run_first = first + sidewalk.first[index]
				span.run_last = first + sidewalk.last[index]
				sidewalks.append(span)
			for polygon: PackedVector2Array in sidewalk.obstacles:
				obstacles.append(polygon)
			for index in range(first, sidewalks.size()):
				sidewalks[index].edge = eid
			if builder.is_sidewalk_edge(eid) and first < sidewalks.size():
				var open_first := sidewalks.size()
				_add_open_sides(builder, eid, sidewalks, first)
				for index in range(open_first, sidewalks.size()):
					sidewalks[index].edge = eid
			for index in range(obstacle_first, obstacles.size()):
				obstacle_edges.append(eid)
		var node_ids := builder.parts.node_parts.keys()
		node_ids.sort()
		for nid: int in node_ids:
			var row: Dictionary = builder.parts.node_parts[nid]
			var obstacle_first := obstacles.size()
			var node_asphalt := _captured_node_surface(row.get(MeshContext.LAYER_ASPHALT))
			for polygon: PackedVector2Array in node_asphalt:
				obstacles.append(polygon)
			var node_sidewalk := _captured_node_surface(row.get(MeshContext.LAYER_SIDEWALK))
			for polygon: PackedVector2Array in node_sidewalk:
				obstacles.append(polygon)
			for index in range(obstacle_first, obstacles.size()):
				obstacle_edges.append(-1)
	var obstacle_bounds: Array[Rect2] = []
	for polygon in obstacles:
		obstacle_bounds.append(_bounds(polygon))
	return {
		"obstacles": obstacles,
		"obstacle_bounds": obstacle_bounds,
		"obstacle_edges": obstacle_edges,
		"sidewalks": sidewalks,
	}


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


# SurfaceBuilder instances stay alive across refreshes when their road part did not rebuild.
static func _captured_edge_surface(surface: SurfaceBuilder, walkable: bool) -> Dictionary:
	if surface == null:
		return {"obstacles": [], "spans": [], "first": PackedInt32Array(), "last": PackedInt32Array()}
	var id := surface.get_instance_id()
	var cached: Variant = _edge_surface_cache.get(id)
	if cached != null and cached.ref.get_ref() == surface and cached.walkable == walkable:
		return cached
	var obstacles: Array[PackedVector2Array] = []
	var spans: Array[SidewalkSpan] = []
	_capture_edge(surface, obstacles, spans, walkable, true)
	var first := PackedInt32Array()
	var last := PackedInt32Array()
	first.resize(spans.size())
	last.resize(spans.size())
	for index in spans.size():
		first[index] = spans[index].run_first
		last[index] = spans[index].run_last
	var record := {"ref": weakref(surface), "walkable": walkable, "obstacles": obstacles,
		"spans": spans, "first": first, "last": last}
	_edge_surface_cache[id] = record
	if _edge_surface_cache.size() > SURFACE_CACHE_LIMIT:
		_edge_surface_cache.erase(_edge_surface_cache.keys()[0])
	return record


static func _captured_node_surface(surface: SurfaceBuilder) -> Array:
	if surface == null:
		return []
	var id := surface.get_instance_id()
	var cached: Variant = _node_surface_cache.get(id)
	if cached != null and cached.ref.get_ref() == surface:
		return cached.obstacles
	var obstacles: Array[PackedVector2Array] = []
	_capture_node(surface, obstacles)
	var record := {"ref": weakref(surface), "obstacles": obstacles}
	_node_surface_cache[id] = record
	if _node_surface_cache.size() > SURFACE_CACHE_LIMIT:
		_node_surface_cache.erase(_node_surface_cache.keys()[0])
	return obstacles


# SurfaceBuilder retains the unindexed world vertices sent to the mesh publisher.
static func _capture_edge(surface: SurfaceBuilder, obstacles: Array[PackedVector2Array], sidewalks: Array[SidewalkSpan], walkable: bool, include_obstacles := true) -> void:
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
			_finish_run(run, obstacles, sidewalks, walkable, include_obstacles)
			if include_obstacles:
				_append_triangle(obstacles, vertices[index], vertices[index + 1], vertices[index + 2])
			index += 3
			continue
		if not run.is_empty() and (quad.inner_a != run[-1].inner_b or quad.outer_a != run[-1].outer_b):
			_finish_run(run, obstacles, sidewalks, walkable, include_obstacles)
		run.append(quad)
		index += 6
	_finish_run(run, obstacles, sidewalks, walkable, include_obstacles)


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


static func _finish_run(run: Array[SidewalkSpan], obstacles: Array[PackedVector2Array], sidewalks: Array[SidewalkSpan], walkable: bool, include_obstacles: bool) -> void:
	if walkable:
		_index_run(run, sidewalks)
	if not include_obstacles:
		run.clear()
		return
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
