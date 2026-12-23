extends RefCounted

const Frontage = preload("res://scripts/mesh/road/sidewalk_frontage.gd")
const CommunitySpec = preload("res://scripts/building/community_spec.gd")
const SNAP_DISTANCE := 2.0
const SNAP_HEIGHT := 0.45
const FIT_TOLERANCE := 0.002
const CACHE_KEY := &"_sidewalk_join_surfaces"
const CACHE_LIMIT := 256


class FootprintTriangle:
	var polygon: PackedVector2Array
	var bounds: Rect2
	var height: float
	var grade: Vector2

	func _init(a: Vector3, b: Vector3, c: Vector3) -> void:
		polygon = PackedVector2Array([Frontage._xz(a), Frontage._xz(b), Frontage._xz(c)])
		bounds = Frontage._bounds(polygon)
		height = a.y
		var normal := (b - a).cross(c - a)
		grade = -Frontage._xz(normal) / normal.y if absf(normal.y) > 0.000001 else Vector2.ZERO

	func height_at(point: Vector2) -> float:
		return height + (point - polygon[0]).dot(grade)


class PublishedSurface:
	var source: WeakRef
	var spans: Array[Frontage.SidewalkSpan] = []
	var triangles: Array[FootprintTriangle] = []
	var bounds: Rect2
	var spans_ready := false
	var triangles_ready := false

	func _init(surface: SurfaceBuilder) -> void:
		source = weakref(surface)
		var extent := surface.bounds()
		bounds = Rect2(Frontage._xz(extent.position), Frontage._xz(extent.size))


# Cache by immutable published geometry. A replacement surface gets a new row,
# and the bounded cache never retains obsolete SurfaceBuilders.
static func _cached_surface(builder: RoadMeshBuilder, surface: SurfaceBuilder) -> PublishedSurface:
	if not builder.has_meta(CACHE_KEY):
		builder.set_meta(CACHE_KEY, {})
	var cache: Dictionary = builder.get_meta(CACHE_KEY)
	var id := surface.get_instance_id()
	var row: PublishedSurface = cache.get(id)
	if row != null and row.source.get_ref() == surface:
		return row
	if cache.size() >= CACHE_LIMIT:
		cache.erase(cache.keys()[0])
	row = PublishedSurface.new(surface)
	cache[id] = row
	return row


static func _rim(builder: RoadMeshBuilder, surface: SurfaceBuilder) -> Array[Frontage.SidewalkSpan]:
	var row := _cached_surface(builder, surface)
	if row.spans_ready:
		return row.spans
	Frontage._capture_edge(surface, [], row.spans, true, false)
	row.spans_ready = true
	return row.spans


# Snap only when the whole horizontal end face can meet the published rim.
static func curb(builder: RoadMeshBuilder, point: Vector3, width: float, approach: Vector3) -> Vector3:
	if not builder.parts.ready or not is_finite(width) or width <= 0.0:
		return Vector3.INF
	var best := Vector3.INF
	var limit := SNAP_DISTANCE * SNAP_DISTANCE
	var p := Frontage._xz(point)
	for eid in builder.query_edges_near_segment(point, point, SNAP_DISTANCE + 20.0):
		if builder.is_sidewalk_edge(eid):
			continue
		var row: Dictionary = builder.parts.edge_parts.get(eid, {})
		var surface: SurfaceBuilder = row.get(MeshContext.LAYER_SIDEWALK)
		if surface == null:
			continue
		var spans := _rim(builder, surface)
		for index in spans.size():
			var span := spans[index]
			var a := Frontage._xz(span.outer_a)
			var b := Frontage._xz(span.outer_b)
			var axis := (b - a) / span.length
			var projection := Frontage._xz(approach) if approach.is_finite() else p
			var distance_along := (projection - a).dot(axis)
			if approach.is_finite() and (distance_along < -FIT_TOLERANCE or distance_along > span.length + FIT_TOLERANCE):
				continue
			var t := clampf(distance_along / span.length, 0.0, 1.0)
			var target := span.outer_a.lerp(span.outer_b, t)
			var delta := projection - Frontage._xz(target)
			if approach.is_finite() and delta.dot(Frontage._xz(span.inner_a.lerp(span.inner_b, t) - target)) >= 0.0:
				continue
			var d := p.distance_squared_to(Frontage._xz(target))
			if d > limit or absf(target.y - MeshContext.ROAD_Y - point.y) > SNAP_HEIGHT:
				continue
			if not _fits_end_face(spans, index, target, axis, span.before + span.length * t, width * 0.5):
				continue
			best = target - Vector3.UP * MeshContext.ROAD_Y
			limit = d
	return best


static func _fits_end_face(spans: Array[Frontage.SidewalkSpan], index: int, center: Vector3, axis: Vector2, station: float, half: float) -> bool:
	var span := spans[index]
	var from := station - half
	var to := station + half
	if from < 0.0 or to > span.before + span.length + span.after:
		return false
	var first := index
	while first > span.run_first and spans[first].before > from:
		first -= 1
	var center_xz := Frontage._xz(center)
	for i in range(first, span.run_last + 1):
		var part := spans[i]
		if part.before >= to:
			break
		for sample: float in [maxf(from, part.before), minf(to, part.before + part.length)]:
			var actual := part.outer_a.lerp(part.outer_b, (sample - part.before) / part.length)
			var expected := center_xz + axis * (sample - station)
			if absf(actual.y - center.y) > FIT_TOLERANCE or Frontage._xz(actual).distance_squared_to(expected) > FIT_TOLERANCE * FIT_TOLERANCE:
				return false
	return true


# Adjacent spans share the same cross section, as in the road mesh sweep.
static func placement_error(graph: RoadGraph, builder: RoadMeshBuilder, path: PackedVector3Array, kind: RoadEdge.Kind, left: float, right: float, ha: float, hb: float, buildings: Array[Dictionary]) -> String:
	if path.size() < 2:
		return ""
	var points := PackedVector3Array()
	for p in path:
		var flat := Vector3(p.x, 0.0, p.z)
		if points.is_empty() or not points[-1].is_equal_approx(flat):
			points.append(flat)
	if points.size() < 2:
		return ""
	var stations := CurveUtil.arc_length_table(points)
	if stations[-1] <= RoadGeometry.EPS:
		return ""
	var laterals := CurveUtil.calc_sidedirs(CurveUtil.calc_tangents(points))
	var plus := PackedVector3Array()
	var minus := PackedVector3Array()
	for i in points.size():
		var center := points[i] + Vector3.UP * (lerpf(ha, hb, stations[i] / stations[-1]) + MeshContext.ROAD_Y)
		plus.append(center + laterals[i] * left)
		minus.append(center - laterals[i] * right)
	var margin := maxf(left, right) + 20.0
	const OVERLAP := "人行道与车行道路面重叠，请垂直接到路侧人行道外缘"
	for i in range(1, points.size()):
		var a := FootprintTriangle.new(plus[i - 1], plus[i], minus[i])
		var b := FootprintTriangle.new(plus[i - 1], minus[i], minus[i - 1])
		for row in buildings:
			if _hits_building(a, row) or _hits_building(b, row):
				return "路面穿过建筑 #%d，请调整路线" % row.id
		if not builder.parts.ready:
			continue
		var nodes := {}
		for eid in builder.query_edges_near_segment(points[i - 1], points[i], margin):
			var edge: RoadEdge = graph.edges.get(eid)
			if edge == null or edge.kind == kind:
				continue
			if _overlaps(builder, builder.parts.edge_parts.get(eid, {}), a, b):
				return OVERLAP
			for nid in [edge.a, edge.b]:
				var rep := graph.junction_rep(nid)
				if not nodes.has(rep):
					nodes[rep] = true
					if _overlaps(builder, builder.parts.node_parts.get(rep, {}), a, b):
						return OVERLAP
	return ""


static func _hits_building(face: FootprintTriangle, row: Dictionary) -> bool:
	var roof := CommunitySpec.height(row)
	for overlap in Geometry2D.intersect_polygons(face.polygon, row.footprint):
		if Frontage._area(overlap) <= Frontage.AREA_EPS:
			continue
		var low := INF
		var high := -INF
		for point in overlap:
			var y := face.height_at(point)
			low = minf(low, y)
			high = maxf(high, y)
		if high >= 0.0 and low <= roof:
			return true
	return false


static func _overlaps(builder: RoadMeshBuilder, row: Dictionary, a: FootprintTriangle, b: FootprintTriangle) -> bool:
	var region := a.bounds.merge(b.bounds)
	for layer in [MeshContext.LAYER_ASPHALT, MeshContext.LAYER_SIDEWALK]:
		var surface: SurfaceBuilder = row.get(layer)
		if surface == null:
			continue
		var cached := _cached_surface(builder, surface)
		if not region.intersects(cached.bounds):
			continue
		if not cached.triangles_ready:
			_capture_triangles(surface, cached)
		for triangle in cached.triangles:
			if _intersects(a, triangle) or _intersects(b, triangle):
				return true
	return false


static func _capture_triangles(surface: SurfaceBuilder, cached: PublishedSurface) -> void:
	for i in range(0, surface._verts.size(), 3):
		if surface._normals[i].y <= 0.5:
			continue
		var triangle := FootprintTriangle.new(surface._verts[i], surface._verts[i + 1], surface._verts[i + 2])
		if Frontage._area(triangle.polygon) > Frontage.AREA_EPS:
			cached.triangles.append(triangle)
	cached.triangles_ready = true


static func _intersects(a: FootprintTriangle, b: FootprintTriangle) -> bool:
	if not a.bounds.intersects(b.bounds):
		return false
	for overlap in Geometry2D.intersect_polygons(a.polygon, b.polygon):
		if Frontage._area(overlap) <= Frontage.AREA_EPS:
			continue
		var low := INF
		var high := -INF
		for point in overlap:
			var dy := a.height_at(point) - b.height_at(point)
			low = minf(low, dy)
			high = maxf(high, dy)
		if low < RoadGraph.JUNCTION_HEIGHT_THRESHOLD and high > -RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			return true
	return false
