extends RefCounted

const WELD_STEP := 0.01
const MIN_SEGMENT := 0.05


# Writes generated walk polylines as main-program SIDEWALK edges, welded at shared points.
static func write(graph: RoadGraph, lines: Array, width: float) -> Dictionary:
	var created: Array[int] = []
	var line_edges: Array[int] = []
	if graph == null or not is_finite(width) or width <= 0.0:
		return {"edges": created, "line_edges": line_edges}
	var defaults := RoadDefaults.new()
	defaults.width = width
	var node_of := {}
	for line: PackedVector2Array in lines:
		var first_edge := -1
		if line.size() >= 2:
			var previous := -1
			for point in line:
				if not point.is_finite():
					previous = -1
					continue
				var key := _key(point)
				if not node_of.has(key):
					node_of[key] = graph.add_node(Vector3(point.x, 0.0, point.y), 0.0)
				var nid: int = node_of[key]
				if previous != -1 and previous != nid and _length(graph, previous, nid) >= MIN_SEGMENT:
					var eid := graph.add_edge(previous, nid, defaults, null, RoadEdge.Kind.SIDEWALK)
					if eid >= 0:
						created.append(eid)
						if first_edge < 0:
							first_edge = eid
				previous = nid
		line_edges.append(first_edge)
	graph.explode_pending_junctions()
	return {"edges": created, "line_edges": line_edges}


static func erase(graph: RoadGraph, edges: Array) -> void:
	if graph == null:
		return
	for eid in edges:
		var id := int(eid)
		if graph.edges.has(id):
			graph.remove_edge_cascade(id)


static func _key(point: Vector2) -> Vector2i:
	return Vector2i(roundi(point.x / WELD_STEP), roundi(point.y / WELD_STEP))


static func _length(graph: RoadGraph, a: int, b: int) -> float:
	return graph.nodes[a].distance_to(graph.nodes[b])
