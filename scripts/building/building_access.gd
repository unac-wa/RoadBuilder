extends RefCounted

const Roads = preload("res://scripts/building/building_roads.gd")
const Plan = preload("res://scripts/building/building_plan.gd")


# Roads can cut an existing path after placement. Keep the original layout in the
# document and split only its walkable graph when deriving the current connections.
static func solve(data: Dictionary, roads: Dictionary) -> Dictionary:
	var result := {"links": [], "connected": {}, "walks": []}
	var blocked: Array[PackedVector2Array] = []
	var occupants := {}
	for row: Dictionary in data.buildings.values():
		blocked.append(row.footprint)
		if row.block_id >= 0:
			var key := Vector2i(row.block_id, row.network)
			if not occupants.has(key):
				occupants[key] = {}
			occupants[key][row.entrance] = row.id
	for row: Dictionary in data.buildings.values():
		if row.block_id < 0:
			_connect(result, [row.entrance], [row.id], roads, blocked, Plan.DEFAULT_SETTINGS.path_width)
	for key: Vector2i in occupants:
		var block: Dictionary = data.blocks[key.x]
		var width: float = block.settings.path_width
		var graph := _walkable(block.networks[key.y], width, roads, result.walks)
		var visited := {}
		for entrance: Vector2 in occupants[key]:
			if visited.has(entrance) or not graph.has(entrance):
				continue
			var users: Array[int] = []
			var points: Array[Vector2] = [entrance]
			visited[entrance] = true
			var cursor := 0
			while cursor < points.size():
				var p := points[cursor]
				cursor += 1
				if occupants[key].has(p):
					users.append(occupants[key][p])
				for other: Vector2 in graph[p]:
					if not visited.has(other):
						visited[other] = true
						points.append(other)
			var junctions := points.filter(func(p: Vector2) -> bool: return not occupants[key].has(p))
			_connect(result, junctions, users, roads, blocked, width)
	return result


static func _walkable(network: Array, width: float, roads: Dictionary, walks: Array) -> Dictionary:
	var graph := {}
	var bounds: Array = roads.get("obstacle_bounds", [])
	for line: PackedVector2Array in network:
		var line_bounds := Rect2(line[0], Vector2.ZERO)
		for point in line:
			line_bounds = line_bounds.expand(point)
		var query := line_bounds.grow(width * 0.5)
		var candidates: Array[int] = []
		for j in roads.obstacles.size():
			if bounds.is_empty() or query.intersects(bounds[j], true):
				candidates.append(j)
		for i in range(1, line.size()):
			var a := line[i - 1]
			var b := line[i]
			if a.is_equal_approx(b):
				continue
			var nearby: Array = []
			var box := Rect2(a.min(b), (a - b).abs()).grow(width * 0.5)
			for j in candidates:
				if bounds.is_empty() or box.intersects(bounds[j], true):
					nearby.append(roads.obstacles[j])
			if not nearby.is_empty():
				var strip := Plan.corridor(PackedVector2Array([a, b]), width)
				if strip.is_empty() or not Plan.Layout.fits(strip[0], nearby, 0.0):
					continue
			if not graph.has(a):
				graph[a] = []
			if not graph.has(b):
				graph[b] = []
			graph[a].append(b)
			graph[b].append(a)
			walks.append({"a": a, "b": b, "width": width})
	return graph


static func _connect(result: Dictionary, points: Array, users: Array, roads: Dictionary, blocked: Array, width: float) -> void:
	if points.is_empty() or roads.sidewalks.is_empty():
		return
	# Try the nearest street-facing points first. Deep interior points cannot
	# contribute a short road link and need no corridor collision queries.
	var distances := {}
	var search := Rect2(points[0], Vector2.ZERO)
	for p: Vector2 in points:
		search = search.expand(p)
	search = search.grow(Roads.MAX_CONNECTION_DISTANCE)
	var spans: Array = []
	for span in roads.sidewalks:
		var a := Vector2(span.outer_a.x, span.outer_a.z)
		var b := Vector2(span.outer_b.x, span.outer_b.z)
		if search.intersects(Rect2(a.min(b), (a - b).abs()), true):
			spans.append(span)
	for p: Vector2 in points:
		var best := Roads.MAX_CONNECTION_DISTANCE * Roads.MAX_CONNECTION_DISTANCE
		for span in spans:
			var a := Vector2(span.outer_a.x, span.outer_a.z)
			var b := Vector2(span.outer_b.x, span.outer_b.z)
			var d := Geometry2D.get_closest_point_to_segment(p, a, b).distance_squared_to(p)
			if d <= best:
				best = d
				distances[p] = d
	var ordered := distances.keys()
	ordered.sort_custom(func(a: Vector2, b: Vector2) -> bool: return distances[a] < distances[b])
	for p: Vector2 in ordered:
		var link := Roads.connection(p, roads, blocked, width)
		if link.is_empty():
			continue
		link.users = users
		link.width = width
		result.links.append(link)
		for id in users:
			result.connected[id] = true
		return
