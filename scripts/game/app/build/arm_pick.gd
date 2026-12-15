class_name ArmPick
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=arm_pick|deps=road_graph.gd,road_mesh_builder.gd,road_topology.gd,arm_handle_data.gd,curve_sample.gd,road_geometry.gd|callers=main_base.gd:_try_pick_arm_handle,main_base.gd:_pick_road_arm,main_base.gd:_resolve_arm_node,main_base.gd:_dragging_arm|risk=4
#@ai:tags=arm.pick,junction,gizmo,curvature,curve.nearest,transition,arm.drag
# @AI:INVARIANT helpers are stateless: graph, builder, topology and radii are passed in
# @AI:WHY ArmDrag lives here: only the junction arm gizmo owns a drag session record


# @AI:FN drag session state; empty edge_id == not dragging
# @AI:INVARIANT anchor is captured at press time: slide never drifts while lateral changes
class ArmDrag extends RefCounted:
	# @AI:FN <=main_base.gd:_begin_arm_drag ; session open/close must reach the mesh builder
	var on_change: Callable = Callable()
	var edge_id: int = -1:
		set(value):
			edge_id = value
			if on_change.is_valid():
				on_change.call()
	var at_b := false
	var anchor := Vector3.ZERO
	var outward := Vector3.ZERO
	var lateral := 0.0
	var slide := 0.0

	# @AI:FN <=main_input.gd:_set_tool, _unhandled_input ; <=main_ui.gd:_on_graph_changed, _reset_before_load ; <=main_base.gd:_clear_selection ; back to idle
	func clear() -> void:
		edge_id = -1

	# @AI:FN <=main.gd:_process, _drag_arm gate ; true while a drag session is live
	func is_active() -> bool:
		return edge_id != -1



# @AI:BLOCK tags=arm.pick,curvature,curve.nearest,transition
# @AI:FN <=main_base.gd:_try_pick_arm_handle ; nearest arm gizmo within radius, else null
static func try_pick_arm_handle(handles: Array[ArmHandleData], point: Vector3, radius: float) -> ArmHandleData:
	var best: ArmHandleData
	var best_distance := radius
	for data in handles:
		var distance := RoadGeometry.flat_distance(point, data.position)
		if distance < best_distance:
			best_distance = distance
			best = data
	return best


# @AI:SCHEMA build_arm: node:int ; edge:int ; point:Vector3 ; dir:Vector3 ; free:bool
# @AI:FN <=main_input.gd:_transition_click ; node under cursor, else the road waiting for a split
# @AI:WHY commit=false on the first pick: a cancelled transition must not touch the graph
# @AI:WHY free=true on a mid road pick: either travel side is valid, so it may be mirrored
static func pick_road_arm(graph: RoadGraph, builder: RoadMeshBuilder, topology: RoadTopology, point: Vector3, commit: bool, node_pick: float, edge_pick: float) -> Dictionary:
	if builder == null:
		return {}
	var node_id := graph.nearest_node(point, node_pick)
	if node_id != -1 and graph.degree(node_id) > 0:
		var leave := node_leave_arm(graph, builder, node_id, point)
		var leave_edge := int(leave.get("edge", -1))
		return {
			"node": node_id,
			"edge": leave_edge,
			"point": graph.nodes[node_id],
			"dir": leave.get("dir", Vector3.ZERO),
			"free": false,
			"kappa": arm_curvature(builder, node_id, leave_edge, true),
		}
	var edge_id := builder.pick_edge_at(point, edge_pick, point.y)
	if edge_id == -1:
		return {}
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null:
		return {}
	var near := curve_nearest(curve, point)
	var travel: Vector3 = near["dir"]
	var on_curve: Vector3 = near["point"]
	if not commit:
		return {"node": -1, "edge": edge_id, "point": on_curve, "dir": travel, "free": true, "kappa": 0.0}
	var split := topology.split_for_junction(edge_id, on_curve)
	if split.is_empty():
		return {}
	return {"node": int(split["node"]), "edge": int(split["lower"]), "point": on_curve, "dir": travel, "free": true, "kappa": 0.0}


# @AI:FN <=main_input.gd:_transition_click ; split a pending arm at confirm time, -1 on failure
static func resolve_arm_node(topology: RoadTopology, arm: Dictionary) -> int:
	var node_id := int(arm.get("node", -1))
	if node_id != -1:
		return node_id
	var edge_id := int(arm.get("edge", -1))
	if edge_id == -1:
		return -1
	var split := topology.split_for_junction(edge_id, arm.get("point", Vector3.ZERO))
	if split.is_empty():
		return -1
	return int(split["node"])


# @AI:FN <=pick_road_arm ; leaving direction + source edge at this node
# @AI:WHY nearest incident road: a junction has several arms, the click aims at one of them
static func node_leave_arm(graph: RoadGraph, builder: RoadMeshBuilder, node_id: int, near: Vector3) -> Dictionary:
	var best := {"dir": Vector3.ZERO, "edge": -1}
	var best_distance := INF
	for eid in graph.incident_edges(node_id):
		var curve: CurveSample = builder.get_edge_curve(eid)
		if curve == null:
			continue
		var hit := curve_nearest(curve, near)
		var distance := float(hit["distance"])
		if distance >= best_distance:
			continue
		best_distance = distance
		best["edge"] = eid
		if curve.a == node_id:
			best["dir"] = -curve.start_dir
		elif curve.b == node_id:
			best["dir"] = curve.end_dir
	return best


# @AI:FN <=main_input.gd:_connect_transition ; signed curvature of one road end
# @AI:WHY arriving flips the stored traversal: the road may run a->b while we travel b->a
static func arm_curvature(builder: RoadMeshBuilder, node_id: int, edge_id: int, arriving: bool) -> float:
	if builder == null or edge_id == -1:
		return 0.0
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null or curve.points.size() < 3:
		return 0.0
	var points := curve.points
	var last := points.size() - 1
	if arriving:
		if curve.a == node_id:
			return curvature_of(points[2], points[1], points[0])
		return curvature_of(points[last - 2], points[last - 1], points[last])
	if curve.a == node_id:
		return curvature_of(points[0], points[1], points[2])
	return curvature_of(points[last], points[last - 1], points[last - 2])


# @AI:FN <=arm_curvature ; signed curvature of three points, positive when turning left
static func curvature_of(prev: Vector3, mid: Vector3, next: Vector3) -> float:
	var d1 := mid - prev
	var d2 := next - mid
	d1.y = 0.0
	d2.y = 0.0
	var l1 := d1.length()
	var l2 := d2.length()
	var span := (d1 + d2).length()
	if l1 < RoadGeometry.EPS or l2 < RoadGeometry.EPS or span < RoadGeometry.EPS:
		return 0.0
	return 2.0 * (d1.x * d2.z - d1.z * d2.x) / (l1 * l2 * span)


# @AI:SCHEMA curve_near: point:Vector3 ; dir:Vector3 ; distance:float
# @AI:FN <=pick_road_arm, node_leave_arm ; closest centreline point and its travel direction
static func curve_nearest(curve: CurveSample, point: Vector3) -> Dictionary:
	var best_point := curve.points[0]
	var best_dir := Vector3.ZERO
	var best_distance := INF
	for i in range(curve.points.size() - 1):
		var a := curve.points[i]
		var b := curve.points[i + 1]
		var ab := b - a
		var length_squared := maxf(ab.length_squared(), 0.000001)
		var frac := clampf((point - a).dot(ab) / length_squared, 0.0, 1.0)
		var candidate := a + ab * frac
		var distance := point.distance_to(candidate)
		if distance < best_distance:
			best_distance = distance
			best_point = candidate
			best_dir = ab.normalized()
	return {"point": best_point, "dir": best_dir, "distance": best_distance}
