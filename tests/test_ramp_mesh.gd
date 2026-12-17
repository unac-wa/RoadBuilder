extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_mesh_selftest|deps=road_mesh_builder.gd,ramp_probe.gd,road_topology.gd,ramp_plan.gd,ramp_paint.gd|callers=none|risk=3
#@ai:tags=test,ramp,mesh,taper,gore,trim,worker
# @AI:INVARIANT exits 0 only when the ramp patch builds and fills its node part
# @AI:FN run: godot --headless --path <project> res://tests/test_ramp_mesh.tscn

const SETTLE_LIMIT := 900
const MAIN_LENGTH := 100.0
const SPLIT_X := 60.0
const RAMP_LENGTH := 55.0
const RAMP_DEG := 15.0
const MAIN_WIDTH := 14.0
const RAMP_WIDTH := 8.0

var _rebuild_pulse := 0
var _graph: RoadGraph = null
var _failures := 0
var _rep := -1


# @AI:FN engine entry ; builds a shallow merge, rebuilds the mesh, inspects the ramp part
func _ready() -> void:
	await _verify_ramp(_make_ramp_graph(), JunctionGroup.Kind.MERGE, true)
	await _verify_ramp(_make_ramp_graph(RampPort.Kind.DIVERGE, 10.0, true), JunctionGroup.Kind.DIVERGE)
	var bidirectional := _make_ramp_graph(RampPort.Kind.BIDIR, 7.0, true)
	if bidirectional != null:
		var ordinary := bidirectional.nearest_node(Vector3(MAIN_LENGTH, 0.0, 0.0), 0.1)
		bidirectional.add_edge(ordinary, bidirectional.add_node(Vector3(MAIN_LENGTH + 45.0, 0.0, 0.0), 9.0))
		bidirectional.add_edge(ordinary, bidirectional.add_node(Vector3(MAIN_LENGTH, 0.0, -45.0), 6.0))
		var restored := RoadGraph.new()
		RoadState.from_dict(RoadState.capture(bidirectional).to_dict()).apply_to(restored)
		await _verify_ramp(restored, JunctionGroup.Kind.MERGE, false, ordinary)
	_report()


func _verify_ramp(graph: RoadGraph, expected_kind: int, expect_degradation := false, ordinary_nid := -1) -> void:
	if graph == null:
		_fail("ramp fixture failed")
		return
	_graph = graph
	_rebuild_pulse = 0
	var builder := RoadMeshBuilder.new()
	builder.validate_parts = true
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	await _settle()
	var info: Dictionary[int, NodeInfo] = builder._collect_node_info()
	var node: NodeInfo = info.get(_rep, null)
	_check(node != null, "ramp rep node info exists")
	if node != null:
		_check(node.ramp, "node flagged ramp")
		_check(node.is_junction(), "synthetic ramp node carries three arms")
		_check(node.arms.size() == 3, "three arms, got %d" % node.arms.size())
		_check(node.hull.is_empty(), "ramp node has no hull loop")
		var plan: RampPlan = node.ramp_plan
		_check(plan != null, "ramp plan built")
		if plan != null:
			_check(plan.valid, "ramp plan valid, reason=%s" % plan.reason)
			_check(plan.kind == expected_kind, "ramp patch follows branch flow %d" % expected_kind)
			_check(plan.trunk_lane_count != plan.branch_lane_count, "main and branch have distinct lane counts")
			_check(plan.single_branch_taper, "the two branch lanes taper on the four-lane full main face")
			var surface := plan.surface
			_check(surface.valid and JunctionHull.is_simple(surface.gore_polygon), "the final gore loop has no contacts or crossings")
			if surface.valid:
				for row in range(surface.gore_row, surface.rows + 1):
					_check(surface.trunk[row][-1] == surface.branch[row][0], "both strips share seam row %d in 3D" % row)
			if plan.gore_degraded or expect_degradation:
				_check(not node.degradation_reason.is_empty(), "a recoverable gore fallback is recorded")
			_check(plan.trims.size() == 3, "plan has trims for three edges, got %d" % plan.trims.size())
			var branch_trim := plan.trim_for(plan.branch_edge)
			_check(branch_trim > 0.5, "branch edge trimmed into patch, got %.3f" % branch_trim)
		_check(node.trim.size() == 3, "ramp node stores trims for three arms, got %d" % node.trim.size())
		for eid in node.trim:
			var arm_trim: float = node.trim[eid]
			_check(arm_trim > 0.1, "ramp arm %d trimmed into patch, got %.3f" % [eid, arm_trim])
		var parts: Dictionary = builder._node_parts.get(_rep, {})
		_check(not parts.is_empty(), "ramp node part was published")
		var asphalt: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_ASPHALT)
		_check(asphalt != null and not asphalt.is_empty(), "ramp asphalt emitted")
		if asphalt != null and not asphalt.is_empty():
			var report := asphalt.quality_report()
			_check(report.is_clean(), "ramp asphalt is structurally clean: %s" % report.summary())
			_check_port_edges(builder, node, asphalt, "ramp")
			_check_internal_seams(plan.surface, asphalt)
		var sidewalk: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_SIDEWALK)
		_check(sidewalk != null and not sidewalk.is_empty(), "ramp outer sidewalks emitted")
		if sidewalk != null and not sidewalk.is_empty():
			var report := sidewalk.quality_report()
			_check(report.is_clean(), "ramp sidewalks are structurally clean: %s" % report.summary())
			_check_sidewalk_face(builder, plan.port_double, plan.double_outer_sign, plan.double_outer_sw, sidewalk)
			_check_sidewalk_face(builder, plan.port_branch, plan.branch_outer_sign, plan.branch_outer_sw, sidewalk)
			_check_sidewalk_face(builder, plan.port_single, plan.single_main_sign, plan.single_main_sw, sidewalk)
			_check_sidewalk_face(builder, plan.port_single, plan.single_branch_sign, plan.single_branch_sw, sidewalk)
		var white: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_WHITE)
		_check(white != null and not white.is_empty(), "ramp white markings emitted")
		if expect_degradation and plan != null and asphalt != null:
			await _verify_failed_ramp_rebuild(builder, graph, plan, asphalt)
	if ordinary_nid >= 0:
		var ordinary_panel: SurfaceBuilder = builder.parts.node_parts.get(ordinary_nid, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
		_check(ordinary_panel != null and not ordinary_panel.is_empty() and info[ordinary_nid].geometry_valid, "ordinary panel at the other end of the ramp road is published")
		if ordinary_panel != null and not ordinary_panel.is_empty():
			_check_port_edges(builder, info[ordinary_nid], ordinary_panel, "ordinary panel beside a ramp")
	builder.queue_free()
	await get_tree().process_frame


func _verify_failed_ramp_rebuild(builder: RoadMeshBuilder, graph: RoadGraph, plan: RampPlan, previous_patch: SurfaceBuilder) -> void:
	var rejections: Array[String] = []
	builder.mesh_rebuild_rejected.connect(func(reason: String) -> void: rejections.append(reason))
	var road_parts: Dictionary = builder.parts.edge_parts.get(plan.branch_edge, {})
	var previous_road: SurfaceBuilder = road_parts.get(RoadMeshBuilder.LAYER_ASPHALT)
	var outside := graph.other_node(plan.branch_edge, plan.branch_member)
	var mouth := graph.nodes[plan.branch_member]
	graph.move_node(outside, mouth.lerp(graph.nodes[outside], 0.05))
	for frame in SETTLE_LIMIT:
		await get_tree().process_frame
		if not rejections.is_empty():
			break
	_check(not rejections.is_empty() and rejections[0].contains("short_branch"), "an unrecoverable ramp trim reports the short branch")
	_check(builder.parts.node_parts.get(_rep, {}).get(RoadMeshBuilder.LAYER_ASPHALT) == previous_patch, "the failed ramp rebuild retains the last valid patch")
	_check(builder.parts.edge_parts.get(plan.branch_edge, {}).get(RoadMeshBuilder.LAYER_ASPHALT) == previous_road, "the failed ramp rebuild retains the matching road face")


# @AI:FN <=_ready ; main line on +X plus a 15 degree branch ending on the asphalt boundary
func _make_ramp_graph(kind := RampPort.Kind.MERGE, angle := RAMP_DEG, curved := false) -> RoadGraph:
	var graph := RoadGraph.new()
	var a := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(MAIN_LENGTH, 0.0, 0.0), 8.0 if curved else 0.0)
	var main_eid := graph.add_edge(a, b)
	graph.set_edge_param(main_eid, RoadEdge.Param.WIDTH, MAIN_WIDTH)
	if curved:
		graph.set_edge_curve(main_eid, Vector3(32.0, 0.0, 6.0), Vector3(-32.0, 0.0, 6.0))
	_graph = graph
	var curve := _curve_of(main_eid)
	var center := RoadGeometry.point_at_station(curve, SPLIT_X)
	var main_travel := RoadGeometry.flat_normalized(RoadCurveFrames.dir_at(curve, SPLIT_X))
	var endpoint := center + RoadGeometry.lateral(main_travel) * (MAIN_WIDTH * 0.5)
	var diverge := kind == RampPort.Kind.DIVERGE
	var out_dir := -main_travel.rotated(Vector3.UP, deg_to_rad(angle)) if diverge else main_travel.rotated(Vector3.UP, -deg_to_rad(angle))
	var direction := out_dir if diverge else -out_dir
	var result := RampProbe.probe_endpoint(graph, Callable(self, "_candidates"), Callable(self, "_curve_of"), endpoint, direction, center.y, kind, RAMP_WIDTH)
	_check(result.ok, "probe accepts shallow boundary endpoint, reason=%s" % result.reason)
	if not result.ok:
		return null
	var topology := RoadTopology.new(graph, Callable(self, "_curve_of"), Callable(self, "_candidates"))
	var branch_node := graph.add_node(result.port.port_point, result.port.port_point.y)
	var attached := topology.attach_ramp_port(result.port, branch_node)
	_check(not attached.is_empty(), "attach returns ramp topology")
	if attached.is_empty():
		return null
	_rep = int(attached["rep"])
	var outer := result.port.port_point + out_dir * RAMP_LENGTH
	var outer_node := graph.add_node(outer, outer.y + (4.0 if curved else 0.0))
	var lanes := LaneGroup.new()
	lanes.replace_lanes([Lane.new(4.0, Lane.Kind.MOTOR, true), Lane.new(4.0, Lane.Kind.MOTOR, kind != RampPort.Kind.BIDIR)])
	var branch_defaults := RoadDefaults.new()
	branch_defaults.width = RAMP_WIDTH
	var branch_eid := graph.add_edge(branch_node if diverge else outer_node, outer_node if diverge else branch_node, branch_defaults, lanes)
	graph.set_edge_end_offset(branch_eid, not diverge, 0.25, 0.5)
	if curved:
		var travel := out_dir if diverge else -out_dir
		graph.set_edge_curve(branch_eid, travel * 16.0, -travel * 18.0 + RoadGeometry.lateral(travel) * 4.0)
	return graph


# @AI:FN <=_make_ramp_graph ; candidate query over every edge
func _candidates(_a: Vector3, _b: Vector3, _margin: float) -> PackedInt32Array:
	var ids := PackedInt32Array()
	if _graph == null:
		return ids
	for eid in _graph.edges:
		ids.append(int(eid))
	ids.sort()
	return ids


# @AI:FN <=_make_ramp_graph ; sampled cubic mirror of the edge curve
func _curve_of(edge_id: int) -> CurveSample:
	if _graph == null or not _graph.edges.has(edge_id):
		return null
	var edge: RoadEdge = _graph.edges[edge_id]
	var p0: Vector3 = _graph.nodes[edge.a]
	var p3: Vector3 = _graph.nodes[edge.b]
	var c1 := p0.lerp(p3, 1.0 / 3.0)
	var c2 := p0.lerp(p3, 2.0 / 3.0)
	if edge.manual_curve:
		c1 = p0 + edge.ctrl_a
		c2 = p3 + edge.ctrl_b
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.p0 = p0
	curve.p3 = p3
	curve.ctrl_a = c1
	curve.ctrl_b = c2
	var count := 24
	var points := PackedVector3Array()
	var params := PackedFloat32Array()
	var cum := PackedFloat32Array()
	for i in range(count + 1):
		var t := float(i) / float(count)
		var point := RoadGeometry.bezier_point(p0, c1, c2, p3, t)
		point.y = lerpf(_graph.get_node_height(edge.a), _graph.get_node_height(edge.b), t)
		points.append(point)
		params.append(t)
		cum.append(0.0)
	var acc := 0.0
	for i in range(1, points.size()):
		acc += points[i - 1].distance_to(points[i])
		cum[i] = acc
	curve.points = points
	curve.params = params
	curve.cum = cum
	curve.total = acc
	curve.half_width = edge.width * 0.5
	curve.offset_a = edge.offset_a
	curve.offset_b = edge.offset_b
	curve.start_dir = RoadGeometry.flat_normalized(c1 - p0)
	curve.end_dir = RoadGeometry.flat_normalized(p3 - c2)
	curve.manual = edge.manual_curve
	return curve


# @AI:FN <=_ready ; mesh rebuild pulse
func _on_mesh_rebuilt() -> void:
	_rebuild_pulse += 1


# @AI:FN <=_ready ; wait until no rebuild arrives for a few frames
func _settle() -> void:
	var last := -1
	var stable := 0
	for frame in SETTLE_LIMIT:
		await get_tree().process_frame
		if _rebuild_pulse != last:
			last = _rebuild_pulse
			stable = 0
			continue
		if _rebuild_pulse == 0:
			continue
		stable += 1
		if stable >= 3:
			return


func _check_port_edges(builder: RoadMeshBuilder, node: NodeInfo, patch: SurfaceBuilder, label: String) -> void:
	for arm in node.arms:
		if arm.absorbed:
			continue
		var curve := builder.get_edge_curve(arm.edge_id)
		var end_node := curve.a if arm.at_a else curve.b
		var corners := RoadMeshGeometry.end_corners(curve, end_node, node.get_trim(arm.edge_id), arm.half_width)
		var a := RoadGeometry.at_height(corners[0], MeshContext.ROAD_Y)
		var b := RoadGeometry.at_height(corners[1], MeshContext.ROAD_Y)
		var edge_parts: Dictionary = builder.parts.edge_parts.get(arm.edge_id, {})
		var road: SurfaceBuilder = edge_parts.get(RoadMeshBuilder.LAYER_ASPHALT)
		_check(_boundary_segment_count(patch, a, b) == 1, "%s owns the full 3D face on edge %d" % [label, arm.edge_id])
		_check(road != null and _boundary_segment_count(road, a, b) == 1, "road sweep owns the matching 3D face on edge %d" % arm.edge_id)


func _check_internal_seams(surface: RampSurface, patch: SurfaceBuilder) -> void:
	for i in surface.gore_row:
		_check_shared_edge(patch, surface.trunk[i][-1], surface.trunk[i + 1][-1], "gore to main strip")
		_check_shared_edge(patch, surface.branch[i][0], surface.branch[i + 1][0], "gore to branch strip")
	for i in range(surface.gore_row, surface.rows - 1):
		_check_shared_edge(patch, surface.trunk[i][-1], surface.trunk[i + 1][-1], "main strip to branch strip")


func _check_shared_edge(part: SurfaceBuilder, a: Vector3, b: Vector3, label: String) -> void:
	var count := _boundary_segment_count(part, RoadGeometry.at_height(a, MeshContext.ROAD_Y), RoadGeometry.at_height(b, MeshContext.ROAD_Y))
	_check(count == 2, "%s shares both vertices of its 3D edge" % label)


func _check_sidewalk_face(builder: RoadMeshBuilder, port: RampPlan.Port, side: float, width: float, patch: SurfaceBuilder) -> void:
	var curve := builder.get_edge_curve(port.edge_id)
	var station := curve.trim_a if port.at_a else curve.total - curve.trim_b
	var center := RoadGeometry.point_at_station(curve, station)
	var lateral := RoadMeshGeometry.face_lateral(curve, station)
	var offset := curve.offset_a if port.at_a else curve.offset_b
	var inner := RoadGeometry.at_height(center + lateral * (offset + curve.half_width * side), MeshContext.CURB_HEIGHT)
	var outer := inner + lateral * (width * side)
	var edge_parts: Dictionary = builder.parts.edge_parts.get(port.edge_id, {})
	var road: SurfaceBuilder = edge_parts.get(RoadMeshBuilder.LAYER_SIDEWALK)
	_check(_boundary_segment_count(patch, inner, outer) == 1, "sidewalk patch matches the port on edge %d" % port.edge_id)
	_check(road != null and _boundary_segment_count(road, inner, outer) == 1, "sidewalk sweep matches the port on edge %d" % port.edge_id)


func _boundary_segment_count(part: SurfaceBuilder, a: Vector3, b: Vector3) -> int:
	var count := 0
	for triangle in range(0, part._verts.size(), 3):
		for i in 3:
			var p := part._verts[triangle + i]
			var q := part._verts[triangle + (i + 1) % 3]
			if (p.distance_to(a) < 0.0001 and q.distance_to(b) < 0.0001) or (p.distance_to(b) < 0.0001 and q.distance_to(a) < 0.0001):
				count += 1
	return count


# @AI:FN <=_ready ; assertion helper
func _check(condition: bool, message: String) -> void:
	if condition:
		return
	_fail(message)


# @AI:FN <=_check ; failure recorder
func _fail(message: String) -> void:
	_failures += 1
	printerr("FAIL: %s" % message)


# @AI:FN <=_ready ; verdict and quit
func _report() -> void:
	if _failures == 0:
		print("ramp mesh: ALL PASS")
		get_tree().quit(0)
		return
	print("ramp mesh: %d FAILURES" % _failures)
	get_tree().quit(1)
