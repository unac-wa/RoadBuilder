extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_batch_selection|deps=road_graph.gd,road_mesh_builder.gd,mixed_road_fields.gd|callers=main_input.gd,main_base.gd,main_ui.gd,selection_presenter.gd,input_select.gd|risk=2
#@ai:tags=selection,batch,rubber.band,box,mixed,road
# @AI:VAR batch selection: ids holds the group, box_start is the rubber-band origin
const MixedRoadFields := preload("res://scripts/game/app/model/mixed_road_fields.gd")

# A single selection stays in the editor. This list contains the whole group during a batch.
var ids := PackedInt32Array()
var box_start := Vector2.INF


func targets(primary: int) -> PackedInt32Array:
	if ids.has(primary):
		return ids
	return PackedInt32Array([primary])


func add(primary: int, edge_id: int) -> int:
	if primary >= 0 and not ids.has(primary):
		ids.append(primary)
	if ids.has(edge_id):
		ids.remove_at(ids.find(edge_id))
		return ids[-1] if not ids.is_empty() else -1
	ids.append(edge_id)
	return edge_id


# @AI:FN <=main_input.gd:_begin_batch_pick ; caller shows the returned rect through the HUD
func begin_box(start: Vector2) -> Rect2:
	box_start = start
	return update_box(start)


func update_box(point: Vector2) -> Rect2:
	return Rect2(box_start, point - box_start).abs()


func cancel_box() -> void:
	box_start = Vector2.INF


func finish_box(graph: RoadGraph, builder: RoadMeshBuilder, camera: Camera3D, point: Vector2) -> int:
	ids = edges_in_box(graph, builder, camera, point, ids)
	cancel_box()
	return ids[-1] if not ids.is_empty() else -1


func edges_in_box(graph: RoadGraph, builder: RoadMeshBuilder, camera: Camera3D, point: Vector2,
		existing := PackedInt32Array()) -> PackedInt32Array:
	var rect := update_box(point)
	var result := existing.duplicate()
	for eid in graph.edges:
		if existing.has(eid):
			continue
		var curve := builder.get_edge_curve(eid)
		if curve == null:
			continue
		var previous := Vector2.INF
		for p in curve.points:
			if camera.is_position_behind(p):
				previous = Vector2.INF
				continue
			var screen := camera.unproject_position(p)
			if rect.has_point(screen) or (previous.is_finite() and _crosses_rect(rect, previous, screen)):
				result.append(eid)
				break
			previous = screen
	return result


func mixed_fields(graph: RoadGraph, primary: int) -> MixedRoadFields:
	var mixed := MixedRoadFields.new()
	if ids.size() < 2 or not graph.edges.has(primary):
		return mixed
	var first := graph.edges[primary]
	var height_a := graph.get_node_height(first.a)
	var height_b := graph.get_node_height(first.b)
	var lanes := first.lane_group.lanes
	mixed.lane_widths.resize(lanes.size())
	mixed.lane_kinds.resize(lanes.size())
	for id in ids:
		if id == primary or not graph.edges.has(id):
			continue
		var other := graph.edges[id]
		mixed.width = mixed.width or not is_equal_approx(first.width, other.width)
		mixed.sidewalk_left = mixed.sidewalk_left or not is_equal_approx(first.sidewalk_left, other.sidewalk_left)
		mixed.sidewalk_right = mixed.sidewalk_right or not is_equal_approx(first.sidewalk_right, other.sidewalk_right)
		mixed.stop_solid = mixed.stop_solid or not is_equal_approx(first.stop_solid, other.stop_solid)
		mixed.height_a = mixed.height_a or not is_equal_approx(height_a, graph.get_node_height(other.a))
		mixed.height_b = mixed.height_b or not is_equal_approx(height_b, graph.get_node_height(other.b))
		mixed.ramp_a = mixed.ramp_a or not is_equal_approx(first.vertical_curve_a, other.vertical_curve_a)
		mixed.ramp_b = mixed.ramp_b or not is_equal_approx(first.vertical_curve_b, other.vertical_curve_b)
		mixed.lane_offset = mixed.lane_offset or not is_equal_approx(first.lane_group.offset, other.lane_group.offset)
		var other_lanes := other.lane_group.lanes
		for index in lanes.size():
			if index >= other_lanes.size():
				mixed.lane_widths[index] = 1
				mixed.lane_kinds[index] = 1
				continue
			if not is_equal_approx(lanes[index].width, other_lanes[index].width):
				mixed.lane_widths[index] = 1
			if lanes[index].kind != other_lanes[index].kind:
				mixed.lane_kinds[index] = 1
	return mixed


# Find the signed distance from the sampled centreline, including the junction blend.
static func lane_at(point: Vector3, curve: CurveSample, group: LaneGroup) -> int:
	if curve == null or curve.points.size() < 2:
		return -1
	var best := INF
	var lateral := 0.0
	for i in range(1, curve.points.size()):
		var a := curve.points[i - 1]
		var b := curve.points[i]
		var closest := Geometry3D.get_closest_point_to_segment(point, a, b)
		var distance := point.distance_squared_to(closest)
		if distance >= best:
			continue
		best = distance
		var station := curve.cum[i - 1] + a.distance_to(closest)
		var normal := RoadGeometry.lateral(RoadGeometry.flat_normalized(b - a))
		lateral = (point - closest).dot(normal) - curve.offset_at(station)
	var boundary := group.offset - group.total_width() * 0.5
	if lateral < boundary or absf(lateral) > curve.half_width:
		return -1
	for index in group.lanes.size():
		boundary += group.lanes[index].width
		if lateral <= boundary:
			return index
	return -1


static func _crosses_rect(rect: Rect2, a: Vector2, b: Vector2) -> bool:
	var corners := [rect.position, Vector2(rect.end.x, rect.position.y), rect.end, Vector2(rect.position.x, rect.end.y)]
	for i in 4:
		if Geometry2D.segment_intersects_segment(a, b, corners[i - 1], corners[i]) != null:
			return true
	return false
