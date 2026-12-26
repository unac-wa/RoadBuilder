extends RefCounted

const Roads = preload("res://scripts/building/building_roads.gd")
const Plan = preload("res://scripts/building/building_plan.gd")


# Nearest-component broad phase over all spans of one block. Distances match
# _distance_to_outer, and equal distances keep the lower component index.
class SpanGrid:
	const CELL := 16.0
	var starts := PackedVector2Array()
	var ends := PackedVector2Array()
	var owners := PackedInt32Array()
	var boxes: Array[Rect2] = []
	var cells := {}
	var marks := PackedInt32Array()
	var stamp := 0
	var min_cell := Vector2i.ZERO
	var max_cell := Vector2i.ZERO

	func _init(components: Array) -> void:
		var first := true
		for index in components.size():
			for span in components[index].spans:
				var a: Vector2 = span.outer_a_xz
				var b: Vector2 = span.outer_b_xz
				var id := starts.size()
				starts.append(a)
				ends.append(b)
				owners.append(index)
				var box := Rect2(a, b - a).abs()
				boxes.append(box)
				var lo := Vector2i((box.position / CELL).floor())
				var hi := Vector2i((box.end / CELL).floor())
				for cy in range(lo.y, hi.y + 1):
					for cx in range(lo.x, hi.x + 1):
						var key := Vector2i(cx, cy)
						if not cells.has(key):
							cells[key] = []
						cells[key].append(id)
				if first:
					min_cell = lo
					max_cell = hi
					first = false
				else:
					min_cell = min_cell.min(lo)
					max_cell = max_cell.max(hi)
		marks.resize(starts.size())

	func nearest_component(point: Vector2) -> int:
		if starts.is_empty():
			return -1
		stamp += 1
		var best := INF
		var best_owner := -1
		var home := Vector2i((point / CELL).floor())
		var max_radius := maxi(
			maxi(home.x - min_cell.x, max_cell.x - home.x),
			maxi(home.y - min_cell.y, max_cell.y - home.y)
		) + 2
		for radius in range(0, max_radius + 1):
			if radius > 0:
				var inner_lo := Vector2((home.x - radius + 1) * CELL, (home.y - radius + 1) * CELL)
				var inner_hi := Vector2((home.x + radius) * CELL, (home.y + radius) * CELL)
				var gap := minf(minf(point.x - inner_lo.x, inner_hi.x - point.x),
					minf(point.y - inner_lo.y, inner_hi.y - point.y))
				if gap > best:
					break
			var x_first := home.x - radius
			var x_last := home.x + radius
			var y_first := home.y - radius
			var y_last := home.y + radius
			for cy in range(y_first, y_last + 1):
				for cx in range(x_first, x_last + 1):
					if radius > 0 and cx != x_first and cx != x_last and cy != y_first and cy != y_last:
						continue
					var cell_spans: Array = cells.get(Vector2i(cx, cy), [])
					if cell_spans.is_empty():
						continue
					if best < INF:
						var cell_lo_x := cx * CELL
						var cell_lo_y := cy * CELL
						var dx := maxf(maxf(cell_lo_x - point.x, point.x - (cell_lo_x + CELL)), 0.0)
						var dy := maxf(maxf(cell_lo_y - point.y, point.y - (cell_lo_y + CELL)), 0.0)
						if dx * dx + dy * dy > best * best:
							continue
					for id: int in cell_spans:
						if marks[id] == stamp:
							continue
						marks[id] = stamp
						var a := starts[id]
						var b := ends[id]
						var t := Geometry2DUtil.closest_param_on_segment(point, a, b)
						var distance := point.distance_to(a.lerp(b, t))
						var owner := owners[id]
						if distance < best or (distance == best and (best_owner < 0 or owner < best_owner)):
							best = distance
							best_owner = owner
		return best_owner


# @AI:BLOCK tags=access.solve,frontage,obstacle,index
# Generated walkways are road edges now: doors connect by proximity, and each
# connected sidewalk component gets one street entry link.
# @AI:WHY excluded set: block entry queries skip own walk edges without copying the road network
static func solve(data: Dictionary, roads: Dictionary) -> Dictionary:
	var result := {"links": [], "connected": {}}
	var cache: Dictionary = roads.get("_access_cache", {})
	if not cache.has("spatial"):
		cache["spatial"] = Roads.FrontageIndex.new(roads.get("sidewalks", []))
		cache["road_index"] = Roads.ObstacleIndex.new(roads.get("obstacles", []),
			roads.get("obstacle_bounds", []), roads.get("obstacle_edges", PackedInt32Array()))
		cache["blocks"] = {}
		roads["_access_cache"] = cache
	var spatial: Roads.FrontageIndex = cache["spatial"]
	var road_index: Roads.ObstacleIndex = cache["road_index"]
	var block_cache: Dictionary = cache["blocks"]
	var blocked: Array[PackedVector2Array] = []
	var blocked_bounds: Array[Rect2] = []
	for row: Dictionary in data.buildings.values():
		var footprint: PackedVector2Array = row.footprint
		blocked.append(footprint)
		blocked_bounds.append(_bounds(footprint) if footprint.size() >= 3 else Rect2())
	var blocked_index := Roads.ObstacleIndex.new(blocked, blocked_bounds)
	for row: Dictionary in data.buildings.values():
		if row.block_id >= 0 and Roads.near_sidewalk(row.entrance, roads, Roads.DOOR_REACH, spatial):
			result.connected[row.id] = true
	for row: Dictionary in data.buildings.values():
		if result.connected.has(row.id):
			continue
		var width := _width(data, row)
		var link := Roads.connection(row.entrance, roads, blocked, width, spatial, road_index,
			blocked_index, row.footprint)
		if link.is_empty():
			continue
		result.connected[row.id] = true
		if row.block_id < 0:
			link.users = [row.id]
			link.width = width
			link.kind = "door"
			result.links.append(link)
	var block_rows := {}
	for row: Dictionary in data.buildings.values():
		if row.block_id >= 0 and result.connected.has(row.id):
			if not block_rows.has(row.block_id):
				block_rows[row.block_id] = []
			block_rows[row.block_id].append(row)
	for block: Dictionary in data.blocks.values():
		var edges: Array = block.get("sidewalk_edges", [])
		if edges.is_empty():
			continue
		var width: float = block.settings.path_width
		var key := hash(edges) ^ hash(width)
		var entry_cache: Dictionary = block_cache.get(block.id, {})
		if entry_cache.get("key", 0) != key:
			var excluded := {}
			for eid in edges:
				excluded[int(eid)] = true
			entry_cache = {
				"key": key,
				"spatial": spatial.with_excluded(excluded),
				"road_index": road_index.with_excluded(excluded),
				"components": Roads.sidewalk_components(roads, edges, width),
			}
			block_cache[block.id] = entry_cache
		var components: Array = entry_cache["components"]
		if components.is_empty():
			continue
		var users_by_component := _users_by_component(block_rows.get(block.id, []), components)
		var block_spatial: Roads.FrontageIndex = entry_cache["spatial"]
		var block_road: Roads.ObstacleIndex = entry_cache["road_index"]
		for index in components.size():
			var users: Array = users_by_component.get(index, [])
			if users.is_empty():
				continue
			var entry := _entry_link(block, components[index], roads, blocked, width,
				block_spatial, block_road, blocked_index)
			if entry.is_empty():
				continue
			entry.users = users
			entry.width = width
			entry.kind = "entry"
			result.links.append(entry)
	return result


static func _width(data: Dictionary, row: Dictionary) -> float:
	if row.block_id >= 0 and data.blocks.has(row.block_id):
		return data.blocks[row.block_id].settings.path_width
	return Plan.DEFAULT_SETTINGS.path_width


static func _users_by_component(rows: Array, components: Array) -> Dictionary:
	var assigned := {}
	var grid := SpanGrid.new(components)
	for row: Dictionary in rows:
		var best_index := grid.nearest_component(row.entrance)
		if best_index >= 0:
			if not assigned.has(best_index):
				assigned[best_index] = []
			assigned[best_index].append(row.id)
	return assigned


static func _entry_link(block: Dictionary, component: Dictionary, street: Dictionary,
		blocked: Array, width: float, spatial: Roads.FrontageIndex,
		street_obstacles: Roads.ObstacleIndex, blocked_obstacles: Roads.ObstacleIndex) -> Dictionary:
	if street.get("sidewalks", []).is_empty():
		return {}
	var center := _bounds(block.boundary).get_center()
	var distances := {}
	for point: Vector2 in component.candidates:
		var best := spatial.nearest_outer(point, Roads.MAX_CONNECTION_DISTANCE)
		if best <= Roads.MAX_CONNECTION_DISTANCE + Roads.EPS:
			distances[point] = best
	var ordered := distances.keys()
	ordered.sort_custom(func(a: Vector2, b: Vector2) -> bool:
		if is_equal_approx(distances[a], distances[b]):
			return a.distance_squared_to(center) < b.distance_squared_to(center)
		return distances[a] < distances[b]
	)
	for point: Vector2 in ordered:
		var link := Roads.connection(point, street, blocked, width, spatial,
			street_obstacles, blocked_obstacles)
		if not link.is_empty():
			return link
	return {}


static func _bounds(polygon: PackedVector2Array) -> Rect2:
	var bounds := Rect2(polygon[0], Vector2.ZERO)
	for point in polygon:
		bounds = bounds.expand(point)
	return bounds
