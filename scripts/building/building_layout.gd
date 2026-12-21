extends RefCounted

const Geometry = preload("res://scripts/core/util/geometry2d_util.gd")
const TOLERANCE := 0.001
const GRID_STEP := 2.5
const MAX_GRID_AXIS := 200
const CORRIDOR_PITCH := 22.0
const DIRECTIONS: Array[Vector2i] = [Vector2i.DOWN, Vector2i.RIGHT]


class Shape:
	var polygon: PackedVector2Array
	var bounds: Rect2

	func _init(points: PackedVector2Array) -> void:
		polygon = points
		bounds = Rect2(points[0], Vector2.ZERO)
		for point in points:
			bounds = bounds.expand(point)


static func validate_boundary(boundary: PackedVector2Array) -> String:
	var count := boundary.size()
	if count < 3:
		return "边界至少需要三个顶点。"
	for point in boundary:
		if not point.is_finite():
			return "边界顶点坐标无效。"
	var hit := Geometry.SegmentHit.new()
	for i in count:
		var a := boundary[i]
		var b := boundary[(i + 1) % count]
		if a.distance_to(b) <= TOLERANCE:
			return "边界包含重复或距离过近的顶点。"
		for j in range(i + 1, count):
			var c := boundary[j]
			var d := boundary[(j + 1) % count]
			if not Geometry.segment_intersection_into(a, b, c, d, hit, TOLERANCE):
				continue
			var adjacent := j == i + 1 or (i == 0 and j == count - 1)
			if not adjacent or hit.kind == Geometry.SegmentHit.Kind.OVERLAP:
				return "边界存在自交或重叠的边。"
	var local := _transform_polygon(boundary, boundary[0], Vector2.RIGHT, true)
	if absf(Geometry.polygon_signed_area(local)) <= TOLERANCE:
		return "边界面积为零。"
	return ""


static func fits(footprint: PackedVector2Array, obstacles: Array, clearance: float) -> bool:
	if not validate_boundary(footprint).is_empty() or not is_finite(clearance) or clearance < 0.0:
		return false
	var blockers: Array[Shape] = []
	for polygon: PackedVector2Array in obstacles:
		if polygon.size() >= 3:
			blockers.append(Shape.new(polygon))
	return _avoids(Shape.new(footprint), blockers, clearance)


static func generate(boundary: PackedVector2Array, settings: Dictionary, obstacles: Array, axis: Vector2) -> Dictionary:
	var buildings: Array[Dictionary] = []
	var networks: Array[Array] = []
	var result := {"error": validate_boundary(boundary), "buildings": buildings, "networks": networks}
	if not result.error.is_empty():
		return result
	var setback := float(settings.get("setback", 1.0))
	var spacing := float(settings.get("spacing", 2.0))
	var radius := float(settings.get("path_width", 2.0)) * 0.5
	if not (is_finite(setback) and is_finite(spacing) and is_finite(radius)) or setback < 0.0 or spacing < 0.0 or radius <= TOLERANCE:
		result.error = "退距和间距须为非负值，步道须有有效宽度。"
		return result

	var origin := boundary[0]
	if not axis.is_finite() or axis.is_zero_approx():
		axis = _longest_edge_direction(boundary)
	axis = axis.normalized()
	var site := Shape.new(_transform_polygon(boundary, origin, axis, true))
	var blockers: Array[Shape] = []
	for polygon: PackedVector2Array in obstacles:
		if polygon.size() < 3:
			continue
		var local := Shape.new(_transform_polygon(polygon, origin, axis, true))
		if site.bounds.grow(setback).intersects(local.bounds, true):
			blockers.append(local)

	var rng := RandomNumberGenerator.new()
	rng.seed = int(settings.get("seed", 0))
	var counts := Vector2i(
		clampi(ceili(site.bounds.size.x / GRID_STEP), 1, MAX_GRID_AXIS),
		clampi(ceili(site.bounds.size.y / GRID_STEP), 1, MAX_GRID_AXIS)
	)
	var step := site.bounds.size / Vector2(counts)
	var grid_origin := site.bounds.position + step * 0.5
	var graph := _walkable_graph(grid_origin, step, counts, site, blockers, radius, setback)
	var planned: Array[Array] = []
	var corridors: Array[Shape] = []
	for group: Array in _components(graph):
		var reserved := _reserve_paths(group, graph, step)
		var paths: Array[PackedVector2Array] = []
		for direction in DIRECTIONS:
			for run: Array in _straight_runs(group, reserved, direction, []):
				var path := PackedVector2Array()
				for cell: Vector2i in run:
					path.append(grid_origin + Vector2(cell) * step)
				paths.append(path)
				corridors.append(Shape.new(_rectangle(_segment_bounds(path[0], path[-1]).grow(radius))))
		planned.append(paths)

	var occupied: Array[Shape] = []
	for paths: Array in planned:
		var network: Array[PackedVector2Array] = []
		var before := buildings.size()
		for path: PackedVector2Array in paths:
			var junctions := path.duplicate()
			var tangent := path[0].direction_to(path[-1])
			var length := path[0].distance_to(path[-1])
			var count := maxi(1, ceili(length / 3.0))
			for slot in count:
				var fraction := (float(slot) + 0.5) / float(count)
				var anchor := path[0].lerp(path[-1], fraction)
				var grid_vertex := path[roundi(fraction * (path.size() - 1))]
				if anchor.distance_to(grid_vertex) <= TOLERANCE:
					anchor = grid_vertex
				for side: float in [-1.0, 1.0]:
					var outward := tangent.orthogonal() * side
					var building := _propose(anchor, tangent, outward, rng, radius, spacing)
					var footprint := _first_fitting(building.footprints, site, blockers, corridors, occupied, spacing, setback)
					if footprint.is_empty():
						continue
					var branch := PackedVector2Array([building.entrance, anchor])
					var transverse := tangent.abs() * radius
					var branch_area := Shape.new(_rectangle(_segment_bounds(branch[0], branch[1]).grow_individual(
						transverse.x, transverse.y, transverse.x, transverse.y
					)))
					if not _within(branch_area, site, setback) or not _avoids(branch_area, blockers, setback) or not _avoids(branch_area, occupied, 0.0):
						continue
					occupied.append(Shape.new(footprint))
					corridors.append(branch_area)
					var world_branch := _transform_polygon(branch, origin, axis)
					network.append(world_branch)
					junctions.append(anchor)
					buildings.append({
						"footprint": _transform_polygon(footprint, origin, axis),
						"entrance": world_branch[0],
						"floors": rng.randi_range(1, 3),
						"network": networks.size(),
					})
			network.append(_transform_polygon(_ordered_vertices(junctions, tangent), origin, axis))
		if buildings.size() > before:
			networks.append(network)
	return result


static func _longest_edge_direction(polygon: PackedVector2Array) -> Vector2:
	var longest := Vector2.ZERO
	for i in polygon.size():
		var edge := polygon[(i + 1) % polygon.size()] - polygon[i]
		if edge.length_squared() > longest.length_squared():
			longest = edge
	return longest


static func _transform_polygon(polygon: PackedVector2Array, origin: Vector2, tangent: Vector2, to_local := false) -> PackedVector2Array:
	var normal := Vector2(-tangent.y, tangent.x)
	var result := PackedVector2Array()
	for point in polygon:
		if to_local:
			var offset := point - origin
			result.append(Vector2(offset.dot(tangent), offset.dot(normal)))
		else:
			result.append(origin + point.x * tangent + point.y * normal)
	return result


static func _rectangle(bounds: Rect2) -> PackedVector2Array:
	return PackedVector2Array([
		bounds.position, Vector2(bounds.end.x, bounds.position.y),
		bounds.end, Vector2(bounds.position.x, bounds.end.y),
	])


static func _segment_bounds(a: Vector2, b: Vector2) -> Rect2:
	return Rect2(a.min(b), (b - a).abs())


static func _within(footprint: Shape, site: Shape, clearance: float) -> bool:
	return site.bounds.encloses(footprint.bounds) \
		and Geometry2D.is_point_in_polygon(footprint.polygon[0], site.polygon) \
		and not _edges_too_close(footprint.polygon, site.polygon, clearance)


static func _avoids(footprint: Shape, blockers: Array[Shape], clearance: float) -> bool:
	var search := footprint.bounds.grow(clearance + TOLERANCE)
	for blocker in blockers:
		if not search.intersects(blocker.bounds, true):
			continue
		if Geometry2D.is_point_in_polygon(footprint.polygon[0], blocker.polygon) \
				or Geometry2D.is_point_in_polygon(blocker.polygon[0], footprint.polygon) \
				or _edges_too_close(footprint.polygon, blocker.polygon, clearance):
			return false
	return true


static func _edges_too_close(a: PackedVector2Array, b: PackedVector2Array, clearance: float) -> bool:
	var limit := maxf(TOLERANCE, clearance - TOLERANCE)
	for i in a.size():
		var a_end := a[(i + 1) % a.size()]
		var search := _segment_bounds(a[i], a_end).grow(limit)
		for j in b.size():
			var b_end := b[(j + 1) % b.size()]
			if search.intersects(_segment_bounds(b[j], b_end), true) \
					and Geometry.distance_segment_segment(a[i], a_end, b[j], b_end) < limit:
				return true
	return false


static func _walkable_graph(origin: Vector2, step: Vector2, counts: Vector2i, site: Shape, blockers: Array[Shape], radius: float, setback: float) -> Dictionary:
	var graph := {}
	for y in counts.y:
		for x in counts.x:
			var cell := Vector2i(x, y)
			var point := origin + Vector2(cell) * step
			for direction in DIRECTIONS:
				var next := cell + direction
				if next.x >= counts.x or next.y >= counts.y:
					continue
				var sweep := _segment_bounds(point, origin + Vector2(next) * step).grow(radius)
				var corridor := Shape.new(_rectangle(sweep))
				if _within(corridor, site, setback) and _avoids(corridor, blockers, setback):
					_connect(graph, cell, next)
	return graph


static func _connect(graph: Dictionary, a: Vector2i, b: Vector2i) -> void:
	if not graph.has(a):
		graph[a] = []
	if not graph.has(b):
		graph[b] = []
	graph[a].append(b)
	graph[b].append(a)


static func _components(graph: Dictionary) -> Array[Array]:
	var groups: Array[Array] = []
	var visited := {}
	for cell: Vector2i in graph:
		if visited.has(cell):
			continue
		var group: Array[Vector2i] = [cell]
		visited[cell] = true
		var cursor := 0
		while cursor < group.size():
			for neighbor: Vector2i in graph[group[cursor]]:
				if not visited.has(neighbor):
					visited[neighbor] = true
					group.append(neighbor)
			cursor += 1
		groups.append(group)
	return groups


static func _reserve_paths(group: Array, graph: Dictionary, step: Vector2) -> Dictionary:
	var minimum: Vector2i = group[0]
	var maximum := minimum
	for cell: Vector2i in group:
		minimum = minimum.min(cell)
		maximum = maximum.max(cell)

	var runs := _straight_runs(group, graph, Vector2i.DOWN, _lane_indices(minimum.x, maximum.x, step.x))
	if float(maximum.y - minimum.y) * step.y >= CORRIDOR_PITCH:
		runs.append_array(_straight_runs(group, graph, Vector2i.RIGHT, _lane_indices(minimum.y, maximum.y, step.y)))
	if runs.is_empty():
		var longest: Array = []
		for direction in DIRECTIONS:
			for run: Array in _straight_runs(group, graph, direction, []):
				if longest.is_empty() or run.size() > longest.size():
					longest = run
		runs.append(longest)

	# Connect the corridor runs through the full walkable graph, including around concave corners.
	var root: Vector2i = runs[0][0]
	var parent := {root: root}
	var order := {root: 0}
	var queue: Array[Vector2i] = [root]
	var cursor := 0
	while cursor < queue.size():
		var cell := queue[cursor]
		for neighbor: Vector2i in graph[cell]:
			if not parent.has(neighbor):
				parent[neighbor] = cell
				order[neighbor] = queue.size()
				queue.append(neighbor)
		cursor += 1

	var reserved := {}
	for run: Array in runs:
		var nearest: Vector2i = run[0]
		var joined := false
		for i in run.size():
			var cell: Vector2i = run[i]
			joined = joined or reserved.has(cell)
			if order[cell] < order[nearest]:
				nearest = cell
			if i > 0:
				_connect(reserved, run[i - 1], cell)
		if not joined and nearest != root:
			var next: Vector2i = parent[nearest]
			while not reserved.has(next):
				_connect(reserved, nearest, next)
				nearest = next
				next = parent[nearest]
			_connect(reserved, nearest, next)
	return reserved


static func _lane_indices(first: int, last: int, step: float) -> Array[int]:
	var width := last - first + 1
	var count := clampi(roundi(width * step / CORRIDOR_PITCH), 1, width)
	var indices: Array[int] = []
	for i in count:
		indices.append(first + floori((float(i) + 0.5) * float(width) / float(count)))
	return indices


static func _straight_runs(group: Array, graph: Dictionary, direction: Vector2i, lanes: Array[int]) -> Array[Array]:
	var runs: Array[Array] = []
	for cell: Vector2i in group:
		if not lanes.is_empty() and not lanes.has(cell.x if direction == Vector2i.DOWN else cell.y):
			continue
		var neighbors: Array = graph.get(cell, [])
		if not neighbors.has(cell + direction) or neighbors.has(cell - direction):
			continue
		var run: Array[Vector2i] = [cell]
		var end := cell
		while graph[end].has(end + direction):
			end += direction
			run.append(end)
		runs.append(run)
	return runs


static func _propose(anchor: Vector2, tangent: Vector2, outward: Vector2, rng: RandomNumberGenerator, radius: float, spacing: float) -> Dictionary:
	var entrance := anchor + outward * (radius + clampf(spacing, 0.75, 2.0))
	var width := rng.randf_range(6.0, 10.0)
	var depth := rng.randf_range(6.0, 10.0)
	var footprints: Array[PackedVector2Array] = []
	if rng.randf() < 0.33:
		footprints.append(_footprint(entrance, tangent, outward, width, depth, true))
	footprints.append(_footprint(entrance, tangent, outward, width, depth, false))
	footprints.append(_footprint(entrance, tangent, outward, 6.0, 5.0, false))
	footprints.append(_footprint(entrance, tangent, outward, 4.0, 4.0, false))
	return {"entrance": entrance, "footprints": footprints}


static func _footprint(entrance: Vector2, tangent: Vector2, outward: Vector2, width: float, depth: float, notch: bool) -> PackedVector2Array:
	var half_span := tangent * width * 0.5
	var back := outward * depth
	var footprint := PackedVector2Array([entrance - half_span, entrance + half_span])
	if notch:
		var inset := outward * maxf(4.0, depth * 0.55)
		footprint.append_array(PackedVector2Array([
			entrance + half_span + inset, entrance + inset, entrance + back,
		]))
	else:
		footprint.append(entrance + half_span + back)
	footprint.append(entrance - half_span + back)
	return footprint


static func _first_fitting(candidates: Array[PackedVector2Array], site: Shape, blockers: Array[Shape], corridors: Array[Shape], occupied: Array[Shape], spacing: float, setback: float) -> PackedVector2Array:
	for polygon in candidates:
		var footprint := Shape.new(polygon)
		if _within(footprint, site, setback) and _avoids(footprint, blockers, setback) \
				and _avoids(footprint, corridors, 0.0) and _avoids(footprint, occupied, spacing):
			return polygon
	return PackedVector2Array()


static func _ordered_vertices(points: PackedVector2Array, tangent: Vector2) -> PackedVector2Array:
	var sorted := Array(points)
	sorted.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.dot(tangent) < b.dot(tangent))
	var result := PackedVector2Array()
	for point: Vector2 in sorted:
		if result.is_empty() or point.distance_to(result[-1]) > TOLERANCE:
			result.append(point)
	return result
