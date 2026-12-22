extends Node

const WALK := MeshContext.LAYER_SIDEWALK


func _ready() -> void:
	var graph := RoadGraph.new()
	add_child(graph)
	var hub := graph.add_node(Vector3.ZERO, 2.0)
	var ends := [
		graph.add_node(Vector3(40.0, 0.0, 0.0), 2.0),
		graph.add_node(Vector3(-40.0, 0.0, 0.0), 2.0),
		graph.add_node(Vector3(0.0, 0.0, 40.0), 2.0),
	]
	var walk_edges := PackedInt32Array()
	for endpoint: int in ends:
		walk_edges.append(graph.add_edge(hub, endpoint, null, null, RoadEdge.Kind.SIDEWALK))
	var seam := graph.add_node(Vector3(-100.0, 0.0, 0.0), 2.0)
	graph.add_edge(graph.add_node(Vector3(-140.0, 0.0, 0.0), 2.0), seam, null, null, RoadEdge.Kind.SIDEWALK)
	var wider_edge := graph.add_edge(seam, graph.add_node(Vector3(-70.0, 0.0, 30.0), 2.0), null, null, RoadEdge.Kind.SIDEWALK)
	var wider := RoadPreset.sidewalk()
	wider.width = 4.0
	graph.apply_road_presets(PackedInt32Array([wider_edge]), wider)
	var road_edge := graph.add_edge(
		graph.add_node(Vector3(100.0, 0.0, 100.0)),
		graph.add_node(Vector3(140.0, 0.0, 100.0)))
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.setup(graph)
	var complete := false
	builder.mesh_rebuilt.connect(func() -> void: set_meta("rebuilt", true))
	for frame in 900:
		await get_tree().process_frame
		if has_meta("rebuilt"):
			complete = true
			break
	var passed := complete
	var junction_layers: Dictionary = builder._node_parts.get(hub, {})
	var junction: SurfaceBuilder = junction_layers.get(WALK)
	for eid in walk_edges:
		var layers: Dictionary = builder._ctx.parts.edge_parts.get(eid, {})
		passed = _check_walk_surface(layers, "edge %d" % eid) and passed
		passed = _check_end_faces(builder, eid, layers.get(WALK), junction) and passed
		passed = (builder.is_sidewalk_edge(eid) and builder.is_sidewalk_dead_end(eid, true)
			and not builder.is_sidewalk_dead_end(eid, false)) and passed
	passed = _check_walk_surface(junction_layers, "junction") and passed
	passed = _check_walk_surface(builder._node_parts.get(seam, {}), "transition") and passed
	var road: Dictionary = builder._ctx.parts.edge_parts.get(road_edge, {})
	passed = road.has(MeshContext.LAYER_ASPHALT) and passed
	passed = builder.get_node("TrafficLights").get_child_count() == 0 and passed
	print("standalone sidewalk mesh: ", "PASS" if passed else "FAIL")
	get_tree().quit(0 if passed else 1)


func _check_walk_surface(layers: Dictionary, owner: String) -> bool:
	var surface: SurfaceBuilder = layers.get(WALK)
	if layers.size() != 1 or surface == null or surface.is_empty():
		printerr(owner, " should only have a nonempty sidewalk surface")
		return false
	if not surface.quality_report().is_clean():
		printerr(owner, " sidewalk mesh quality: ", surface.quality_report().summary())
		return false
	for vertex in surface.triangles():
		if not is_equal_approx(vertex.y, 2.0 + MeshContext.ROAD_Y):
			printerr(owner, " has an unexpected vertex height ", vertex.y)
			return false
	return true


func _check_end_faces(builder: RoadMeshBuilder, eid: int, surface: SurfaceBuilder, junction: SurfaceBuilder) -> bool:
	if surface == null or junction == null:
		return false
	var curve := builder.get_edge_curve(eid)
	var road_vertices := surface.triangles()
	var junction_vertices := junction.triangles()
	for station: float in [curve.trim_a, curve.total - curve.trim_b]:
		var center := RoadGeometry.point_at_station(curve, station) + Vector3.UP * MeshContext.ROAD_Y
		var lateral := RoadMeshGeometry.face_lateral(curve, station)
		for side: float in [-1.0, 1.0]:
			var corner := center + lateral * side * RoadEdge.DEFAULT_SIDEWALK_WIDTH * 0.5
			if not _contains_vertex(road_vertices, corner):
				printerr("edge ", eid, " is missing a full-width end-face corner")
				return false
			if station == curve.trim_a and not _contains_vertex(junction_vertices, corner):
				printerr("junction does not meet edge ", eid, " at its end face")
				return false
	return true


func _contains_vertex(vertices: PackedVector3Array, point: Vector3) -> bool:
	for vertex in vertices:
		if vertex.is_equal_approx(point):
			return true
	return false
