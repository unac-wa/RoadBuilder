class_name GroundProbe
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=input_probe|deps=point_hit.gd,road_graph.gd|callers=main_base.gd:_ground_point_at,main_base.gd:_snap_point,main_base.gd:_angle_snap,main_base.gd:_snap_target|risk=3
#@ai:tags=input,ray,ground,projection,snap,cursor,pick,height.gate
# @AI:INVARIANT every helper is stateless: camera, graph and thresholds are passed in
# @AI:WHY static: main_base.gd owns the scene state, the probe only converts coordinates

# @AI:VAR ray slope below this counts as parallel to the ground plane
const MIN_RAY_SLOPE := 0.0001


# @AI:FN <=main_base.gd:_ground_point_at ; screen ray -> y=0 plane, miss when parallel/behind
static func ground_point_at(camera: Camera3D, screen_pos: Vector2) -> PointHit:
	if camera == null:
		return PointHit.miss()
	var origin := camera.project_ray_origin(screen_pos)
	var direction := camera.project_ray_normal(screen_pos)
	if absf(direction.y) < MIN_RAY_SLOPE:
		return PointHit.miss()
	var t := -origin.y / direction.y
	if t <= 0.0:
		return PointHit.miss()
	return PointHit.hit(origin + direction * t)


# @AI:FN <=main_base.gd:_snap_point ; free placement; y forced 0 so all nodes stay planar
static func snap_point(point: Vector3) -> Vector3:
	return Vector3(point.x, 0.0, point.z)


# @AI:FN <=main_base.gd:_angle_snap ; keeps distance, snaps the bearing to the step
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
	for nid in graph.nodes:
		# @AI:WHY height gate: a node on a far deck must not capture the cursor
		if absf(graph.get_node_height(int(nid)) - target_height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		var distance := point.distance_to(graph.nodes[nid])
		if distance < best_distance:
			best_distance = distance
			best = int(nid)
	return best
