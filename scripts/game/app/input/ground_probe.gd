class_name GroundProbe
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_probe|deps=point_hit.gd,road_graph.gd,road_mesh_builder.gd,road_geometry.gd,curve_util.gd,curve_sample.gd|callers=main_base.gd:_ground_point_at,main_base.gd:_snap_point,main_base.gd:_snap_target,build_snap.gd:settle|risk=3
#@ai:tags=input,ray,ground,projection,snap,cursor,pick,height,gate,deck,layer,elevation
# @AI:INVARIANT every helper is stateless: camera, graph and thresholds are passed in
# @AI:WHY static: main_base.gd owns the scene state, the probe only converts coordinates

# @AI:VAR ray slope below this counts as parallel to the ground plane
const MIN_RAY_SLOPE := 0.0001
# @AI:VAR deck layers closer than this are the same layer; mirrors the junction height gate
const LAYER_TOLERANCE := RoadGraph.JUNCTION_HEIGHT_THRESHOLD


# @AI:FN <=main_base.gd:_ground_point_at ; screen ray -> point on the plane at `height`, miss when parallel/behind
static func ground_point_at(camera: Camera3D, screen_pos: Vector2, height := 0.0) -> PointHit:
	if camera == null:
		return PointHit.miss()
	return _intersect_plane(camera.project_ray_origin(screen_pos), camera.project_ray_normal(screen_pos), height)


static func _intersect_plane(origin: Vector3, direction: Vector3, height: float) -> PointHit:
	if absf(direction.y) < MIN_RAY_SLOPE:
		return PointHit.miss()
	var t := (height - origin.y) / direction.y
	if t <= 0.0:
		return PointHit.miss()
	return PointHit.hit(origin + direction * t)


# @AI:FN <=main_base.gd:_snap_point ; free placement; y forced 0 so all nodes stay planar
static func snap_point(point: Vector3) -> Vector3:
	return Vector3(point.x, 0.0, point.z)


# @AI:FN <=build_snap.gd:settle ; keeps distance, snaps the bearing to the step
static func angle_snap(origin: Vector3, point: Vector3, step_deg: float, min_length: float) -> Vector3:
	var delta := point - origin
	delta.y = 0.0
	var distance := delta.length()
	if distance < min_length:
		return point
	var bearing := atan2(delta.x, delta.z)
	var step := deg_to_rad(step_deg)
	var snapped := roundf(bearing / step) * step
	return origin + Vector3(sin(snapped), 0.0, cos(snapped)) * distance


# @AI:FN <=main_base.gd:_snap_target ; nearest node, disabled while auto junction is off
static func snap_node(graph: RoadGraph, point: Vector3, pick_radius: float, enabled: bool, target_height := 0.0) -> int:
	if not enabled:
		return -1
	var best := -1
	var best_distance := pick_radius
	for nid in graph.spatial_nodes(point, point, pick_radius):
		# @AI:WHY height gate: a node on a far deck must not capture the cursor
		if absf(graph.get_node_height(int(nid)) - target_height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		# @AI:WHY flat: the cursor is already on the aimed deck, its y must not eat the pick radius
		var distance := RoadGeometry.flat_distance(point, graph.nodes[nid])
		if distance < best_distance:
			best_distance = distance
			best = int(nid)
	return best


# @AI:FN <=main_base.gd:_ground_point_at ; deck height the cursor aims at, 0 on the plan plane
# @AI:WHY layered: a raised deck lands on a different XZ than the plan plane, so the plan hit alone always misses it
# @AI:WHY topmost first: an overpass and the road below share one XZ, the layer the user sees must win
static func surface_height(camera: Camera3D, screen_pos: Vector2, graph: RoadGraph, builder: RoadMeshBuilder, node_pick: float, edge_pick: float) -> float:
	if camera == null or graph == null:
		return 0.0
	var origin := camera.project_ray_origin(screen_pos)
	var direction := camera.project_ray_normal(screen_pos)
	if absf(direction.y) < MIN_RAY_SLOPE:
		return 0.0
	var layers := _layer_heights(graph)
	for i in range(layers.size() - 1, -1, -1):
		var layer := layers[i]
		var hit := _intersect_plane(origin, direction, layer)
		if not hit.is_hit():
			continue
		var deck := _deck_at(hit.point, layer, graph, builder, node_pick, edge_pick)
		if not is_nan(deck):
			return deck
	# @AI:WHY 兜底: 坡度中段不在任何节点层上, 先按地面找路面再抬到该处的真实坡度
	return _graded_deck(origin, direction, graph, builder, node_pick, edge_pick)


# @AI:FN <=surface_height ; distinct node heights plus the plan plane, ascending
static func _layer_heights(graph: RoadGraph) -> PackedFloat32Array:
	var heights := PackedFloat32Array([0.0])
	for nid in graph.node_heights:
		var height := graph.get_node_height(int(nid))
		var known := false
		for existing in heights:
			if is_equal_approx(existing, height):
				known = true
				break
		if not known:
			heights.append(height)
	heights.sort()
	return heights


# @AI:FN <=surface_height, _graded_deck ; deck of the probed layer under the point, NAN when no deck is on it
static func _deck_at(point: Vector3, layer: float, graph: RoadGraph, builder: RoadMeshBuilder, node_pick: float, edge_pick: float) -> float:
	var best := INF
	var deck := NAN
	for nid in graph.spatial_nodes(point, point, node_pick):
		var node_height := graph.get_node_height(nid)
		# @AI:WHY layer gate: only a node on the aimed deck may own this cursor position
		if absf(node_height - layer) > LAYER_TOLERANCE:
			continue
		var distance := RoadGeometry.flat_distance(point, graph.nodes[nid])
		if distance <= node_pick and distance < best:
			best = distance
			deck = node_height
	if not is_nan(deck):
		return deck
	if builder == null:
		return NAN
	# @AI:WHY layer gate: only a road on the probed deck may answer, a deck above must not steal it
	var edge_id := builder.pick_edge_at(point, edge_pick, layer)
	if edge_id == -1:
		return NAN
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null or curve.points.is_empty():
		return NAN
	var nearest := CurveUtil.nearest_point_on_polyline_3d(curve.points, point)
	if absf(nearest.y - layer) > LAYER_TOLERANCE:
		return NAN
	return nearest.y


# @AI:FN <=surface_height ; last resort for a ramp whose deck sits between two node layers
static func _graded_deck(origin: Vector3, direction: Vector3, graph: RoadGraph, builder: RoadMeshBuilder, node_pick: float, edge_pick: float) -> float:
	if builder == null:
		return 0.0
	var base := _intersect_plane(origin, direction, 0.0)
	if not base.is_hit():
		return 0.0
	var edge_id := builder.pick_edge_at(base.point, edge_pick)
	if edge_id == -1:
		return 0.0
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null or curve.points.is_empty():
		return 0.0
	var deck := CurveUtil.nearest_point_on_polyline_3d(curve.points, base.point).y
	# @AI:WHY 低坡就地取坡度: 偏差不到一层时直接返回, 省掉第二次投影
	if absf(deck) <= LAYER_TOLERANCE:
		return deck
	# @AI:WHY 再投一次: 抬到坡度高度后光标下的 XZ 才是路面真正的位置
	var lifted := _intersect_plane(origin, direction, deck)
	if not lifted.is_hit():
		return deck
	# @AI:WHY NAN 保留粗值: 抬升后落到路外时, 坡度高度仍比地面更接近用户看到的位置
	var again := _deck_at(lifted.point, deck, graph, builder, node_pick, edge_pick)
	if is_nan(again):
		return deck
	return again
