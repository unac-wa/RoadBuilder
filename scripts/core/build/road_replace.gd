class_name RoadReplace
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_replace_plan|deps=road_graph.gd,road_preset.gd,curve_sample.gd|callers=main.gd,main_ui.gd|risk=2
#@ai:tags=replace,batch,box.select,preserve.geometry
# @AI:INVARIANT replacement never writes ctrl points, tangents, offsets or node positions
# @AI:WHY one graph call for the whole selection: N roads must rebuild once, not N times

const MIN_RECT_SIZE := 0.5


# @AI:BLOCK tags=replace.apply,box.select
# @AI:FN <=input_select.gd:_replace_click ; swap surface + lane config on one road
static func apply_one(graph: RoadGraph, edge_id: int, preset: RoadPreset, keep_width := false) -> bool:
	return apply_many(graph, PackedInt32Array([edge_id]), preset, keep_width) > 0


# @AI:FN <=main.gd box release ; one transaction for every selected road
static func apply_many(graph: RoadGraph, edge_ids: PackedInt32Array, preset: RoadPreset, keep_width := false) -> int:
	if graph == null or preset == null or edge_ids.is_empty():
		return 0
	return graph.apply_road_presets(edge_ids, preset, keep_width)


# @AI:FN <=main.gd box release ; roads whose sampled centreline crosses the ground rect
# @AI:WHY curve sample not node chord: a curved road must be caught by its drawn shape
static func edges_in_rect(graph: RoadGraph, curve_source: Callable, rect: Rect2) -> PackedInt32Array:
	var result := PackedInt32Array()
	if graph == null or rect.size.x < MIN_RECT_SIZE and rect.size.y < MIN_RECT_SIZE:
		return result
	var ids: Array = graph.edges.keys()
	ids.sort()
	for eid in ids:
		var curve: CurveSample = curve_source.call(int(eid)) if curve_source.is_valid() else null
		if curve == null:
			var edge: RoadEdge = graph.edges[int(eid)]
			if rect.has_point(Vector2(graph.nodes[edge.a].x, graph.nodes[edge.a].z)):
				result.append(int(eid))
			continue
		for point in curve.points:
			if rect.has_point(Vector2(point.x, point.z)):
				result.append(int(eid))
				break
	return result


# @AI:FN <=main.gd box release ; axis aligned XZ rect from two ground corners
static func ground_rect(from: Vector3, to: Vector3) -> Rect2:
	var top_left := Vector2(minf(from.x, to.x), minf(from.z, to.z))
	return Rect2(top_left, Vector2(absf(to.x - from.x), absf(to.z - from.z)))
