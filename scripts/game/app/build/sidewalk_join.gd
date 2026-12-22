extends RefCounted

const Frontage = preload("res://scripts/mesh/road/sidewalk_frontage.gd")
const SNAP_DISTANCE := 2.0
const SNAP_HEIGHT := 0.45


# Snap to the published outer rim. The road retains its own centreline and lanes.
static func curb(builder: RoadMeshBuilder, point: Vector3, width: float, approach: Vector3) -> Vector3:
	if not builder.parts.ready:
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
		var spans: Array[Frontage.SidewalkSpan] = []
		var unused: Array[PackedVector2Array] = []
		Frontage._capture_edge(surface, unused, spans, true)
		for span in spans:
			var a := Frontage._xz(span.outer_a)
			var b := Frontage._xz(span.outer_b)
			var t := Geometry2DUtil.closest_param_on_segment(p, a, b)
			if approach.is_finite():
				# A square end needs to arrive normal to the curb.
				t = Geometry2DUtil.closest_param_on_segment(Frontage._xz(approach), a, b)
			var d := p.distance_squared_to(a.lerp(b, t))
			if d > limit or span.before + span.length * t < width * 0.5 or span.after + span.length * (1.0 - t) < width * 0.5:
				continue
			var target := span.outer_a.lerp(span.outer_b, t)
			target.y -= MeshContext.ROAD_Y
			if absf(target.y - point.y) <= SNAP_HEIGHT:
				best = target
				limit = d
	return best


# An at-grade footway must stop at a curb. Intersect actual published triangles
# so a high deck or a trimmed-away part of an approach is not a false obstacle.
static func conflicts(graph: RoadGraph, builder: RoadMeshBuilder, path: PackedVector3Array, kind: RoadEdge.Kind, left: float, right: float, ha: float, hb: float) -> bool:
	if not builder.parts.ready or path.size() < 2:
		return false
	var stations := CurveUtil.arc_length_table(path)
	if stations[-1] <= RoadGeometry.EPS:
		return false
	var margin := maxf(left, right)
	for i in range(1, path.size()):
		var a := Frontage._xz(path[i - 1])
		var b := Frontage._xz(path[i])
		if a.is_equal_approx(b):
			continue
		var side := -(b - a).normalized().orthogonal()
		var strip := PackedVector2Array([a + side * left, b + side * left, b - side * right, a - side * right])
		var box := Frontage._bounds(strip)
		var y0 := lerpf(ha, hb, stations[i - 1] / stations[-1])
		var y1 := lerpf(ha, hb, stations[i] / stations[-1])
		var nodes := {}
		for eid in builder.query_edges_near_segment(path[i - 1], path[i], margin + 20.0):
			var edge: RoadEdge = graph.edges.get(eid)
			if edge == null or edge.kind == kind:
				continue
			if _overlaps(builder.parts.edge_parts.get(eid, {}), strip, box, a, b, y0, y1):
				return true
			for nid in [edge.a, edge.b]:
				var rep := graph.junction_rep(nid)
				if not nodes.has(rep):
					nodes[rep] = true
					if _overlaps(builder.parts.node_parts.get(rep, {}), strip, box, a, b, y0, y1):
						return true
	return false


static func _overlaps(row: Dictionary, strip: PackedVector2Array, box: Rect2, a: Vector2, b: Vector2, y0: float, y1: float) -> bool:
	for layer in [MeshContext.LAYER_ASPHALT, MeshContext.LAYER_SIDEWALK]:
		var surface: SurfaceBuilder = row.get(layer)
		if surface == null:
			continue
		var vertices := surface._verts
		for j in range(0, vertices.size(), 3):
			if surface._normals[j].y <= 0.5:
				continue
			var p := vertices[j]
			var q := vertices[j + 1]
			var r := vertices[j + 2]
			var triangle := PackedVector2Array([Frontage._xz(p), Frontage._xz(q), Frontage._xz(r)])
			if not box.intersects(Frontage._bounds(triangle)):
				continue
			for overlap in Geometry2D.intersect_polygons(strip, triangle):
				if Frontage._area(overlap) <= Frontage.AREA_EPS:
					continue
				var low := INF
				var high := -INF
				for point in overlap:
					var t := Geometry2DUtil.closest_param_on_segment(point, a, b)
					var normal := (q - p).cross(r - p)
					var ground_y := p.y - (point - triangle[0]).dot(Frontage._xz(normal)) / normal.y
					var dy := lerpf(y0, y1, t) - ground_y
					low = minf(low, dy)
					high = maxf(high, dy)
				if low < RoadGraph.JUNCTION_HEIGHT_THRESHOLD and high > -RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
					return true
	return false
