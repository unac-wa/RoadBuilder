extends "res://scripts/mesh/road/sidewalk_frontage.gd"

const MAX_CONNECTION_DISTANCE := 24.0
const MAX_HEIGHT_DIFFERENCE := 0.45
const MAX_PATH_GRADE := 0.12
const CURB_STEP_ALLOWANCE := MeshContext.CURB_HEIGHT + 0.02
const MIN_FRONTAGE_WIDTH := 0.8
const DOOR_REACH := 2.25
const PREVIEW_EDGE := -2
const WELD_STEP := 0.01
const INV_WELD_STEP := 100.0


class PathCandidate:
	var target: Vector3
	var distance: float
	var corridor: PackedVector2Array
	var rim: PackedVector3Array
	var bounds: Rect2
	var order: int

	func _init(endpoint: Vector3, span: float, polygon: PackedVector2Array,
			opening: PackedVector3Array, box: Rect2, index: int) -> void:
		target = endpoint
		distance = span
		corridor = polygon
		rim = opening
		bounds = box
		order = index


# Per-solve broad phase. Keep original indices and iteration order for openings
# spanning several quads and for equal-distance tie breaks.
class FrontageIndex:
	const CELL := 24.0
	const LEN_SQ_EPS := 0.000001
	var spans: Array
	var cells := {}
	var boxes: Array[Rect2] = []
	var outer_a := PackedVector2Array()
	var outer_ab := PackedVector2Array()
	var outer_len_sq := PackedFloat64Array()
	var edges := PackedInt32Array()
	var marks := PackedInt32Array()
	var last_param := PackedFloat32Array()
	var near_cells := {}
	var near_ready := false
	var stamp := 0

	func _init(source: Array) -> void:
		spans = source
		marks.resize(source.size())
		last_param.resize(source.size())
		for i in source.size():
			var span: SidewalkSpan = source[i]
			var a := span.outer_a_xz
			var b := span.outer_b_xz
			var box := Rect2(a, b - a).abs()
			boxes.append(box)
			outer_a.append(a)
			var ab := b - a
			outer_ab.append(ab)
			outer_len_sq.append(ab.length_squared())
			edges.append(span.edge)
			var lo := Vector2i((box.position / CELL).floor())
			var hi := Vector2i((box.end / CELL).floor())
			for y in range(lo.y, hi.y + 1):
				for x in range(lo.x, hi.x + 1):
					var key := Vector2i(x, y)
					if not cells.has(key):
						cells[key] = []
					cells[key].append(i)

	# @AI:WHY filtered cells: block entry hides own edges without re-indexing geometry
	func with_excluded(excluded_edges: Dictionary) -> FrontageIndex:
		if excluded_edges.is_empty():
			return self
		var result := FrontageIndex.new([])
		result.spans = spans
		result.boxes = boxes
		result.outer_a = outer_a
		result.outer_ab = outer_ab
		result.outer_len_sq = outer_len_sq
		result.edges = edges
		result.marks.resize(edges.size())
		result.last_param.resize(edges.size())
		for key in cells:
			var source: Array = cells[key]
			var kept := []
			var changed := false
			for i: int in source:
				if excluded_edges.has(edges[i]):
					changed = true
				else:
					kept.append(i)
			if not changed:
				result.cells[key] = source
			elif not kept.is_empty():
				result.cells[key] = kept
		return result

	func _ensure_near_cells() -> void:
		if near_ready:
			return
		near_ready = true
		for key: Vector2i in cells:
			for y in range(key.y - 1, key.y + 2):
				for x in range(key.x - 1, key.x + 2):
					near_cells[Vector2i(x, y)] = true

	func _cell_has_near(point: Vector2) -> bool:
		_ensure_near_cells()
		return near_cells.has(Vector2i((point / CELL).floor()))

	# @AI:WHY packed geometry + squared distance: this loop runs for every building
	func nearby(point: Vector2, reach: float) -> Array:
		var result := []
		if not _cell_has_near(point):
			return result
		stamp += 1
		var query := Rect2(point, Vector2.ZERO).grow(reach + EPS)
		var lo := Vector2i((query.position / CELL).floor())
		var hi := Vector2i((query.end / CELL).floor())
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				for i: int in cells.get(Vector2i(x, y), []):
					if marks[i] == stamp:
						continue
					marks[i] = stamp
					if boxes[i].intersects(query, true):
						result.append(i)
		result.sort()
		return result

	func nearby_within(point: Vector2, reach: float) -> PackedInt32Array:
		var result := PackedInt32Array()
		if not _cell_has_near(point):
			return result
		stamp += 1
		var reach_sq := reach * reach
		var query := Rect2(point, Vector2.ZERO).grow(reach + EPS)
		var lo := Vector2i((query.position / CELL).floor())
		var hi := Vector2i((query.end / CELL).floor())
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				for i: int in cells.get(Vector2i(x, y), []):
					if marks[i] == stamp:
						continue
					marks[i] = stamp
					if not boxes[i].intersects(query, true):
						continue
					var len_sq := outer_len_sq[i]
					var a := outer_a[i]
					var ab := outer_ab[i]
					var t := clampf((point - a).dot(ab) / len_sq, 0.0, 1.0) if len_sq > LEN_SQ_EPS else 0.0
					if (point - a - ab * t).length_squared() <= reach_sq:
						last_param[i] = t
						result.append(i)
		result.sort()
		return result

	func nearest_outer(point: Vector2, reach: float) -> float:
		if not _cell_has_near(point):
			return INF
		stamp += 1
		var best_sq := INF
		var reach_sq := (reach + EPS) * (reach + EPS)
		var query := Rect2(point, Vector2.ZERO).grow(reach + EPS)
		var lo := Vector2i((query.position / CELL).floor())
		var hi := Vector2i((query.end / CELL).floor())
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				for i: int in cells.get(Vector2i(x, y), []):
					if marks[i] == stamp:
						continue
					marks[i] = stamp
					if not boxes[i].intersects(query, true):
						continue
					var len_sq := outer_len_sq[i]
					var a := outer_a[i]
					var ab := outer_ab[i]
					var t := clampf((point - a).dot(ab) / len_sq, 0.0, 1.0) if len_sq > LEN_SQ_EPS else 0.0
					var distance_sq := (point - a - ab * t).length_squared()
					if distance_sq < best_sq:
						best_sq = distance_sq
		return sqrt(best_sq) if best_sq <= reach_sq else INF


# Per-solve obstacle broad phase. Query keeps the same bounds test as _collect_obstacles.
class ObstacleIndex:
	const CELL := 24.0
	var polygons: Array
	var boxes: Array[Rect2] = []
	var owners := PackedInt32Array()
	var cells := {}
	var marks := PackedInt32Array()
	var stamp := 0

	func _init(source: Array, source_bounds: Array = [],
			source_owners: PackedInt32Array = PackedInt32Array()) -> void:
		polygons = source
		marks.resize(source.size())
		for i in source.size():
			var polygon: PackedVector2Array = source[i]
			owners.append(source_owners[i] if i < source_owners.size() else -1)
			if polygon.size() < 3:
				boxes.append(Rect2())
				continue
			var box: Rect2 = source_bounds[i] if i < source_bounds.size() else _polygon_bounds(polygon)
			boxes.append(box)
			var lo := Vector2i((box.position / CELL).floor())
			var hi := Vector2i((box.end / CELL).floor())
			for y in range(lo.y, hi.y + 1):
				for x in range(lo.x, hi.x + 1):
					var key := Vector2i(x, y)
					if not cells.has(key):
						cells[key] = []
					cells[key].append(i)

	# @AI:WHY filtered cells: block entry hides own obstacles without copying polygons
	func with_excluded(excluded_edges: Dictionary) -> ObstacleIndex:
		if excluded_edges.is_empty():
			return self
		var result := ObstacleIndex.new([])
		result.polygons = polygons
		result.boxes = boxes
		result.owners = owners
		result.marks.resize(owners.size())
		for key in cells:
			var source: Array = cells[key]
			var kept := []
			var changed := false
			for i: int in source:
				if excluded_edges.has(owners[i]):
					changed = true
				else:
					kept.append(i)
			if not changed:
				result.cells[key] = source
			elif not kept.is_empty():
				result.cells[key] = kept
		return result

	func collect(query: Rect2, nearby: Array[PackedVector2Array], nearby_bounds: Array[Rect2]) -> void:
		stamp += 1
		var lo := Vector2i((query.position / CELL).floor())
		var hi := Vector2i((query.end / CELL).floor())
		for y in range(lo.y, hi.y + 1):
			for x in range(lo.x, hi.x + 1):
				for i: int in cells.get(Vector2i(x, y), []):
					if marks[i] == stamp:
						continue
					marks[i] = stamp
					if not boxes[i].intersects(query):
						continue
					var polygon: PackedVector2Array = polygons[i]
					nearby.append(polygon)
					nearby_bounds.append(boxes[i])

	static func _polygon_bounds(polygon: PackedVector2Array) -> Rect2:
		var bounds := Rect2(polygon[0], Vector2.ZERO)
		for point in polygon:
			bounds = bounds.expand(point)
		return bounds


static func connect_path(origin: Vector2, roads: Dictionary, blocked: Array, width: float) -> PackedVector3Array:
	return connection(origin, roads, blocked, width).get("path", PackedVector3Array())


static func connection(origin: Vector2, roads: Dictionary, blocked: Array, width: float,
		spatial: FrontageIndex = null, road_obstacles: ObstacleIndex = null,
		blocked_obstacles: ObstacleIndex = null,
		origin_footprint: PackedVector2Array = PackedVector2Array()) -> Dictionary:
	if not origin.is_finite() or not is_finite(width) or width <= EPS:
		return {}
	var sidewalks: Array = roads.get("sidewalks", [])
	var candidates: Array[PathCandidate] = []
	var indices: Variant = spatial.nearby_within(origin, MAX_CONNECTION_DISTANCE) \
		if spatial != null else range(sidewalks.size())
	for index: int in indices:
		var span: SidewalkSpan = sidewalks[index]
		var along := spatial.last_param[index] if spatial != null \
			else Geometry2DUtil.closest_param_on_segment(origin, span.outer_a_xz, span.outer_b_xz)
		if spatial == null:
			var closest := span.outer_a_xz.lerp(span.outer_b_xz, along)
			if origin.distance_squared_to(closest) > MAX_CONNECTION_DISTANCE * MAX_CONNECTION_DISTANCE:
				continue
		var candidate := _path_candidate(origin, sidewalks, width, index, along,
			candidates.size(), origin_footprint)
		if candidate != null:
			candidates.append(candidate)
		# A sampled corner or an obstacle may leave space only farther along the same run.
		if absf(along - 0.5) * span.length > EPS:
			var middle := _path_candidate(origin, sidewalks, width, index, 0.5,
				candidates.size(), origin_footprint)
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
	var road_index := road_obstacles if road_obstacles != null \
		else ObstacleIndex.new(roads.get("obstacles", []), roads.get("obstacle_bounds", []))
	var blocked_index := blocked_obstacles if blocked_obstacles != null else ObstacleIndex.new(blocked)
	blocked_index.collect(query, nearby, nearby_bounds)
	road_index.collect(query, nearby, nearby_bounds)
	for candidate in candidates:
		if _corridor_is_clear(candidate.corridor, candidate.bounds, nearby, nearby_bounds):
			return {
				"path": PackedVector3Array([Vector3(origin.x, 0.0, origin.y), candidate.target]),
				"corridor": candidate.corridor,
				"rim": candidate.rim,
			}
	return {}


static func _path_candidate(origin: Vector2, sidewalks: Array, width: float, index: int,
		preferred: float, order: int,
		origin_footprint: PackedVector2Array = PackedVector2Array()) -> PathCandidate:
	var span: SidewalkSpan = sidewalks[index]
	var a := span.outer_a_xz
	var b := span.outer_b_xz
	var half_width := width * 0.5
	var start := maxf(0.0, (half_width - span.before) / span.length)
	var finish := minf(1.0, 1.0 - (half_width - span.after) / span.length)
	if finish < start:
		return null
	var t := clampf(preferred, start, finish)
	var target := span.outer_a.lerp(span.outer_b, t)
	var target_xz := a.lerp(b, t)
	var delta := target_xz - origin
	var distance := delta.length()
	if distance <= EPS or distance > MAX_CONNECTION_DISTANCE:
		return null
	var target_drop := absf(target.y)
	if target_drop > MAX_HEIGHT_DIFFERENCE \
			or target_drop > maxf(CURB_STEP_ALLOWANCE, distance * MAX_PATH_GRADE):
		return null
	var axis := span.axis_xz
	var inward := span.inner_a_xz.lerp(span.inner_b_xz, t) - target_xz
	var lateral := span.lateral_xz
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
	var path_side := direction.orthogonal() * half_width
	# @AI:WHY own-wall probe: a door edge angled into the own footprint is always blocked later
	if origin_footprint.size() >= 3:
		var probe := direction * 0.05
		if Geometry2D.is_point_in_polygon(origin - path_side + probe, origin_footprint) \
				or Geometry2D.is_point_in_polygon(origin + path_side + probe, origin_footprint):
			return null
	var rim := _opening(sidewalks, index, span.before + station, end_half_width, width)
	if rim.size() < 2:
		return null
	if axis.dot(path_side) > 0.0:
		rim.reverse()
	var corridor := PackedVector2Array([origin - path_side, origin + path_side])
	var box := Rect2(corridor[0], Vector2.ZERO).expand(corridor[1])
	for vertex in rim:
		var xz := Vector2(vertex.x, vertex.z)
		var reach := direction.dot(xz - origin)
		if reach <= EPS:
			return null
		var drop := absf(vertex.y)
		if drop > MAX_HEIGHT_DIFFERENCE or drop > maxf(CURB_STEP_ALLOWANCE, reach * MAX_PATH_GRADE):
			return null
		corridor.append(xz)
		box = box.expand(xz)
	if not JunctionHull.is_simple(corridor):
		return null
	return PathCandidate.new(target, distance, corridor, rim, box, order)


# Keep every bend and grade break across the opening, including those on
# neighbouring quads. A single height at the centre leaves corners floating.
static func _opening(sidewalks: Array, index: int, station: float, half_opening: float,
		width: float) -> PackedVector3Array:
	var rim := PackedVector3Array()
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
		var start_width := part.start_width
		var end_width := part.end_width
		var start := clampf((from - part.before) / part.length, 0.0, 1.0)
		var finish := clampf((to - part.before) / part.length, 0.0, 1.0)
		var narrowest := minf(absf(lerpf(start_width, end_width, start)),
			absf(lerpf(start_width, end_width, finish)))
		if narrowest + EPS < width:
			return PackedVector3Array()
		if rim.is_empty():
			rim.append(part.outer_a.lerp(part.outer_b, start))
		var end := part.outer_a.lerp(part.outer_b, finish)
		if rim[-1].distance_to(end) <= EPS:
			continue
		if rim.size() > 1:
			var prev := rim[-2]
			var last := rim[-1]
			var chord := end - prev
			var chord_sq := chord.length_squared()
			if chord_sq > EPS * EPS:
				var closest := prev + chord * clampf((last - prev).dot(chord) / chord_sq, 0.0, 1.0)
				if last.distance_squared_to(closest) < 0.00000001:
					rim[-1] = end
					continue
		rim.append(end)
	return rim


static func _height_is_reachable(height: float, distance: float) -> bool:
	var difference := absf(height)
	return difference <= MAX_HEIGHT_DIFFERENCE \
		and difference <= maxf(CURB_STEP_ALLOWANCE, distance * MAX_PATH_GRADE)


static func _corridor_is_clear(corridor: PackedVector2Array, box: Rect2,
		obstacles: Array[PackedVector2Array], bounds: Array[Rect2]) -> bool:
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
		var a := span.outer_a_xz
		var b := span.outer_b_xz
		var t := Geometry2DUtil.closest_param_on_segment(center, a, b)
		var target := span.outer_a.lerp(span.outer_b, t)
		var delta := a.lerp(b, t) - center
		var distance := delta.length()
		if distance >= best or not _height_is_reachable(target.y, distance):
			continue
		var axis := (b - a).normalized()
		if axis.orthogonal().dot(delta) < 0.0:
			axis = -axis
		if axis.orthogonal().dot(span.inner_a_xz.lerp(span.inner_b_xz, t) - a.lerp(b, t)) < width - EPS:
			continue
		best = distance
		angle = axis.angle()
	return angle


static func without_edges(roads: Dictionary, excluded: Array) -> Dictionary:
	var result := roads.duplicate()
	if excluded.is_empty():
		return result
	var drop := {}
	for eid in excluded:
		drop[int(eid)] = true
	var obstacles: Array[PackedVector2Array] = []
	var bounds: Array[Rect2] = []
	var owners := PackedInt32Array()
	var src_obstacles: Array = roads.get("obstacles", [])
	var src_bounds: Array = roads.get("obstacle_bounds", [])
	var src_owners: PackedInt32Array = roads.get("obstacle_edges", PackedInt32Array())
	for index in src_obstacles.size():
		var owner := src_owners[index] if index < src_owners.size() else -1
		if drop.has(owner):
			continue
		obstacles.append(src_obstacles[index])
		bounds.append(src_bounds[index] if index < src_bounds.size() else _bounds(src_obstacles[index]))
		owners.append(owner)
	var sidewalks: Array[SidewalkSpan] = []
	for span: SidewalkSpan in roads.get("sidewalks", []):
		if not drop.has(span.edge):
			sidewalks.append(span)
	result["obstacles"] = obstacles
	result["obstacle_bounds"] = bounds
	result["obstacle_edges"] = owners
	result["sidewalks"] = sidewalks
	result.erase("_edge_spans")
	result.erase("_access_cache")
	return result


# Virtual sidewalk spans for generated walk lines. Owners are an edge id or one per line.
static func with_networks(roads: Dictionary, lines: Array, width: float, owner: Variant) -> Dictionary:
	var result := roads.duplicate()
	var obstacles: Array[PackedVector2Array] = []
	obstacles.assign(roads.get("obstacles", []))
	var bounds: Array[Rect2] = []
	bounds.assign(roads.get("obstacle_bounds", []))
	var owners := PackedInt32Array()
	owners.append_array(roads.get("obstacle_edges", PackedInt32Array()))
	var sidewalks: Array[SidewalkSpan] = []
	sidewalks.assign(roads.get("sidewalks", []))
	var half := width * 0.5
	for line_index in lines.size():
		var line: PackedVector2Array = lines[line_index]
		if line.size() < 2:
			continue
		var line_owner := -1
		if owner is Array:
			var owner_list: Array = owner
			line_owner = int(owner_list[line_index]) if line_index < owner_list.size() else -1
		else:
			line_owner = int(owner)
		if line_owner == -1:
			continue
		for index in range(line.size() - 1):
			var a := line[index]
			var b := line[index + 1]
			var delta := b - a
			if delta.length() <= EPS:
				continue
			var side := delta.normalized().orthogonal() * half
			var a1 := Vector3(a.x - side.x, 0.0, a.y - side.y)
			var b1 := Vector3(b.x - side.x, 0.0, b.y - side.y)
			var a2 := Vector3(a.x + side.x, 0.0, a.y + side.y)
			var b2 := Vector3(b.x + side.x, 0.0, b.y + side.y)
			var left := SidewalkSpan.new(a1, b1, b2, a2)
			left.edge = line_owner
			sidewalks.append(left)
			var right := SidewalkSpan.new(a2, b2, b1, a1)
			right.edge = line_owner
			sidewalks.append(right)
			for polygon in Geometry2D.offset_polyline(PackedVector2Array([a, b]), half, Geometry2D.JOIN_MITER, Geometry2D.END_BUTT):
				if polygon.size() >= 3 and _area(polygon) > AREA_EPS:
					obstacles.append(polygon)
					bounds.append(_bounds(polygon))
					owners.append(line_owner)
		_add_preview_cap(sidewalks, line[0], line[0] - line[1], width, line_owner)
		_add_preview_cap(sidewalks, line[line.size() - 1], line[line.size() - 1] - line[line.size() - 2], width, line_owner)
	result["obstacles"] = obstacles
	result["obstacle_bounds"] = bounds
	result["obstacle_edges"] = owners
	result["sidewalks"] = sidewalks
	result.erase("_edge_spans")
	result.erase("_access_cache")
	return result


static func _add_preview_cap(spans: Array[SidewalkSpan], point: Vector2, outward: Vector2, width: float, owner: int) -> void:
	if outward.length() <= EPS:
		return
	var direction := outward.normalized()
	var half := width * 0.5
	var across := direction.orthogonal() * half
	var c1 := point - across
	var c2 := point + across
	var inward := -direction * half
	var cap := SidewalkSpan.new(
		Vector3(c1.x + inward.x, 0.0, c1.y + inward.y),
		Vector3(c2.x + inward.x, 0.0, c2.y + inward.y),
		Vector3(c2.x, 0.0, c2.y),
		Vector3(c1.x, 0.0, c1.y)
	)
	cap.edge = owner
	spans.append(cap)


static func near_sidewalk(point: Vector2, roads: Dictionary, reach := DOOR_REACH, spatial: FrontageIndex = null) -> bool:
	var spans: Array = roads.get("sidewalks", [])
	for i in (spatial.nearby(point, reach) if spatial != null and reach <= MAX_CONNECTION_DISTANCE else range(spans.size())):
		var span: SidewalkSpan = spans[i]
		var a := span.outer_a_xz
		var b := span.outer_b_xz
		var t := Geometry2DUtil.closest_param_on_segment(point, a, b)
		if point.distance_to(a.lerp(b, t)) <= reach:
			return true
	return false


static func reachable(point: Vector2, roads: Dictionary, blocked: Array, width: float, reach := DOOR_REACH) -> bool:
	if near_sidewalk(point, roads, reach):
		return true
	return not connection(point, roads, blocked, width).is_empty()


# Sidewalk spans grouped by owning edge in first-occurrence order. Shared by
# components, paths and street copies; copies erase the cache when they rewrite spans.
static func _edge_groups(roads: Dictionary) -> Dictionary:
	if roads.has("_edge_spans"):
		return roads["_edge_spans"]
	var spans := {}
	var order: Array[int] = []
	var rank := {}
	for span: SidewalkSpan in roads.get("sidewalks", []):
		if not spans.has(span.edge):
			spans[span.edge] = []
			rank[span.edge] = order.size()
			order.append(span.edge)
		spans[span.edge].append(span)
	var cache := {"order": order, "spans": spans, "rank": rank}
	roads["_edge_spans"] = cache
	return cache


# @AI:WHY owned-only order: block scans must not walk every edge on the map
static func _owned_edges(edge_groups: Dictionary, owned: Dictionary) -> Array[int]:
	var result: Array[int] = []
	for eid: int in owned:
		if edge_groups.spans.has(eid):
			result.append(eid)
	var rank: Dictionary = edge_groups.rank
	result.sort_custom(func(a: int, b: int) -> bool:
		return rank[a] < rank[b]
	)
	return result


# Connected components of block-owned sidewalk edges, keyed by welded centreline points.
static func sidewalk_components(roads: Dictionary, edges: Array, width: float) -> Array:
	var owned := {}
	for eid in edges:
		owned[int(eid)] = true
	var key_index := {}
	var parent := PackedInt32Array()
	var spans_by_edge := {}
	var edge_groups := _edge_groups(roads)
	var min_side_width := width * 0.75
	for eid: int in _owned_edges(edge_groups, owned):
		var owned_spans: Array = edge_groups.spans[eid]
		spans_by_edge[eid] = owned_spans
		for span: SidewalkSpan in owned_spans:
			if (span.inner_a_xz - span.outer_a_xz).length() <= min_side_width:
				continue
			var key_a := _weld_key((span.inner_a_xz + span.outer_a_xz) * 0.5)
			var key_b := _weld_key((span.inner_b_xz + span.outer_b_xz) * 0.5)
			var index_a: int = key_index.get(key_a, -1)
			if index_a < 0:
				index_a = parent.size()
				key_index[key_a] = index_a
				parent.append(index_a)
			var index_b: int = key_index.get(key_b, -1)
			if index_b < 0:
				index_b = parent.size()
				key_index[key_b] = index_b
				parent.append(index_b)
			var root_a := index_a
			while parent[root_a] != root_a:
				parent[root_a] = parent[parent[root_a]]
				root_a = parent[root_a]
			var root_b := index_b
			while parent[root_b] != root_b:
				parent[root_b] = parent[parent[root_b]]
				root_b = parent[root_b]
			if root_a != root_b:
				parent[root_b] = root_a
	if spans_by_edge.is_empty():
		return []
	var groups := {}
	var seen_candidates := {}
	for eid in spans_by_edge.keys():
		var root := _edge_root(parent, key_index, spans_by_edge[eid], min_side_width)
		if not groups.has(root):
			groups[root] = {"edges": [], "spans": [], "candidates": []}
			seen_candidates[root] = {}
		groups[root].edges.append(eid)
		var seen: Dictionary = seen_candidates[root]
		for span: SidewalkSpan in spans_by_edge[eid]:
			groups[root].spans.append(span)
			var middle := _outer_midpoint(span)
			if not seen.has(middle):
				seen[middle] = true
				groups[root].candidates.append(middle)
	return groups.values()


static func _edge_root(parent: PackedInt32Array, key_index: Dictionary, spans: Array,
		min_side_width: float) -> int:
	for span: SidewalkSpan in spans:
		if (span.inner_a_xz - span.outer_a_xz).length() <= min_side_width:
			continue
		var key := _weld_key((span.inner_a_xz + span.outer_a_xz) * 0.5)
		var index: int = key_index[key]
		var root := index
		while parent[root] != root:
			root = parent[root]
		return root
	return 0


static func _weld(point: Vector2) -> Vector2i:
	return Vector2i(roundi(point.x * INV_WELD_STEP), roundi(point.y * INV_WELD_STEP))


static func _weld_key(point: Vector2) -> int:
	return (roundi(point.x * INV_WELD_STEP) << 32) ^ (roundi(point.y * INV_WELD_STEP) & 0xFFFFFFFF)


static func _is_side_span(span: SidewalkSpan, width: float) -> bool:
	return (span.inner_a_xz - span.outer_a_xz).length() > width * 0.75


static func _center_a(span: SidewalkSpan) -> Vector2:
	return (span.inner_a_xz + span.outer_a_xz) * 0.5


static func _center_b(span: SidewalkSpan) -> Vector2:
	return (span.inner_b_xz + span.outer_b_xz) * 0.5


static func _outer_midpoint(span: SidewalkSpan) -> Vector2:
	return (span.outer_a_xz + span.outer_b_xz) * 0.5


# Centreline polylines of block-owned sidewalk edges, merged from published spans.
static func block_paths(roads: Dictionary, edges: Array, width: float) -> Array[PackedVector2Array]:
	var owned := {}
	for eid in edges:
		owned[int(eid)] = true
	var seen := {}
	var chains: Array[PackedVector2Array] = []
	var edge_groups := _edge_groups(roads)
	for eid: int in _owned_edges(edge_groups, owned):
		for span: SidewalkSpan in edge_groups.spans[eid]:
			if not _is_side_span(span, width):
				continue
			var a := _center_a(span)
			var b := _center_b(span)
			if a.distance_to(b) <= EPS:
				continue
			var key := _segment_key(a, b)
			if seen.has(key):
				continue
			seen[key] = true
			var merged := false
			for index in chains.size():
				var chain := chains[index]
				if chain[chain.size() - 1].distance_to(a) <= 0.05:
					chain.append(b)
					chains[index] = chain
					merged = true
					break
				if chain[chain.size() - 1].distance_to(b) <= 0.05:
					chain.append(a)
					chains[index] = chain
					merged = true
					break
				if chain[0].distance_to(b) <= 0.05:
					var grown_back := PackedVector2Array([a])
					grown_back.append_array(chain)
					chains[index] = grown_back
					merged = true
					break
				if chain[0].distance_to(a) <= 0.05:
					var grown_front := PackedVector2Array([b])
					grown_front.append_array(chain)
					chains[index] = grown_front
					merged = true
					break
			if not merged:
				chains.append(PackedVector2Array([a, b]))
	return chains


static func _segment_key(a: Vector2, b: Vector2) -> Vector4i:
	var ka := _weld(a)
	var kb := _weld(b)
	if ka.x > kb.x or (ka.x == kb.x and ka.y > kb.y):
		return Vector4i(kb.x, kb.y, ka.x, ka.y)
	return Vector4i(ka.x, ka.y, kb.x, kb.y)


static func street_axis(boundary: PackedVector2Array, roads: Dictionary) -> Vector2:
	if boundary.size() < 3:
		return Vector2.ZERO
	var query := _bounds(boundary).grow(MAX_CONNECTION_DISTANCE)
	var best := MAX_CONNECTION_DISTANCE
	var axis := Vector2.ZERO
	for span: SidewalkSpan in roads.get("sidewalks", []):
		var a := span.outer_a_xz
		var b := span.outer_b_xz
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
