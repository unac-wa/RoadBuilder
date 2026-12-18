extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_sidewalk_selftest|deps=road_mesh_builder.gd,road_graph.gd,node_info.gd|callers=none|risk=3
#@ai:tags=test,junction,sidewalk,large.angle,ramp,corner.band,chamfer,nose
# @AI:INVARIANT exits 0 only when every junction corner owns a curb band
# @AI:WHY reads NodeInfo: the band arrays are the source of every junction sidewalk quad
# @AI:FN run: godot --headless --path <project> res://tests/test_junction_sidewalk.tscn

const SETTLE_LIMIT := 900
const WIDE_ARMS := 3
const RAMP_ARMS := 4
const ARM_LENGTH := 45.0

var _rebuild_pulse := 0


# @AI:FN engine entry ; wide angle and ramp fixtures -> one curb band per corner
func _ready() -> void:
	var graph := _make_graph()
	add_child(graph)
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	await _settle()
	var info: Dictionary = builder._collect_node_info()
	var failures := 0
	failures += _probe_close_corner_bands()
	failures += _check_far_signals(builder, info)
	for nid: int in info:
		var node: NodeInfo = info[nid]
		if not node.is_junction():
			continue
		var corners := node.arms.size()
		var bands := node.corner_inner.size()
		var paired := node.corner_outer.size() == bands
		var shaped := true
		for i in bands:
			var inner: PackedVector3Array = node.corner_inner[i]
			var outer: PackedVector3Array = node.corner_outer[i]
			if inner.size() < 2 or outer.size() != inner.size():
				shaped = false
		var fallback_safe := not node.degradation_reason.is_empty() and bands > 0 and _fallback_bands_avoid_faces(node) and _fallback_band_endpoints_match_faces(node)
		var band_geometry := _corner_bands_are_simple(node)
		var min_band_area := _minimum_band_triangle_area(node)
		var max_band_turn := _maximum_band_turn(node)
		var surface_report := _junction_sidewalk_report(builder, nid)
		var surface_clean := surface_report.invalid == 0 and surface_report.degenerate == 0 and surface_report.flipped == 0 and surface_report.non_manifold == 0
		var oblique_complete := absf(node.pos.x - 400.0) > 1.0 or _oblique_corner_coverage(node)
		var turn_smooth := max_band_turn <= 150.0
		var ok := (node.geometry_valid and bands >= corners or not node.geometry_valid and fallback_safe) and paired and shaped and band_geometry and surface_clean and oblique_complete and turn_smooth
		if not ok:
			failures += 1
			print("node=%d arms=%d bands=%d paired=%s shaped=%s band_simple=%s oblique_complete=%s turn_smooth=%s min_band_area=%.6f max_band_turn=%.1f %s %s" % [
				nid, corners, bands, paired, shaped, band_geometry, oblique_complete, turn_smooth, min_band_area, max_band_turn, surface_report.summary(), "OK" if ok else "MISSING",
		])
		if node.pos.x > 300.0:
			for band in bands:
				_dump_band(node.corner_inner[band], node.corner_outer[band], band)
	print("junction sidewalk: %s" % ("ALL PASS" if failures == 0 else "FAIL %d" % failures))
	get_tree().quit(0 if failures == 0 else 1)


func _check_far_signals(builder: RoadMeshBuilder, info: Dictionary) -> int:
	var count := 0
	var failures := 0
	var lights := builder.get_node("TrafficLights")
	for nid: int in info:
		var node: NodeInfo = info[nid]
		if not node.is_junction() or node.ramp:
			continue
		for arm in node.arms:
			if arm.absorbed:
				continue
			count += 1
			var root := lights.get_node_or_null("Approach_%d_%d" % [nid, arm.edge_id]) as Node3D
			var mast := root.get_node_or_null("VehicleSignals") as Node3D if root != null else null
			var pedestrian := root.get_node_or_null("CrosswalkRight") as Node3D if root != null else null
			var ok := mast != null and pedestrian != null
			if ok:
				var outward := mast.global_basis.z
				ok = (outward.dot(arm.tangent) > 0.9
					and (mast.global_position - node.pos).dot(outward) < 0.0
					and (pedestrian.global_position - node.pos).dot(outward) > 0.0)
			if not ok:
				failures += 1
				printerr("signal placement: node %d edge %d" % [nid, arm.edge_id])
	print("far-side signals: %d/%d pass" % [count - failures, count])
	return failures if count > 0 else 1



func _probe_close_corner_bands() -> int:
	var failures := 0
	var cases := 0
	for bend_deg in [2.0, 5.0, 10.0, 15.0, 20.0, 30.0, 40.0]:
		for widths: Vector2 in [Vector2(3.0, 3.0), Vector2(3.0, 0.0), Vector2(0.0, 3.0), Vector2(1.0, 5.0), Vector2(5.0, 1.0)]:
			var node := NodeInfo.new(Vector3.ZERO, 0.0)
			var dir_a := Vector3.RIGHT
			var dir_b := Vector3(cos(PI - deg_to_rad(bend_deg)), 0.0, sin(PI - deg_to_rad(bend_deg)))
			var arm := ArmInfo.new(1, dir_a)
			arm.half_width = 7.0
			arm.sidewalk_left = widths.x
			arm.sidewalk_right = widths.x
			arm.c_left = RoadGeometry.lateral(dir_a) * arm.half_width
			arm.c_right = -RoadGeometry.lateral(dir_a) * arm.half_width
			var next := ArmInfo.new(2, dir_b)
			next.half_width = 7.0
			next.sidewalk_left = widths.y
			next.sidewalk_right = widths.y
			next.c_left = RoadGeometry.lateral(dir_b) * next.half_width
			next.c_right = -RoadGeometry.lateral(dir_b) * next.half_width
			var loop := PackedVector2Array()
			var elevations := PackedFloat32Array()
			JunctionPanel._append_corner_curve(loop, elevations, node, Vector3.INF, false, arm, next)
			var inner: PackedVector3Array = node.corner_inner[0]
			var outer: PackedVector3Array = node.corner_outer[0]
			var outline := MeshRibbon.sidewalk_outline(inner, outer)
			var polygon := PackedVector2Array()
			for point in outline:
				polygon.append(Vector2(point.x, point.z))
			var triangles := RoadPolygon.triangulate(polygon)
			cases += 1
			var band_valid := not triangles.is_empty() and JunctionHull.is_simple(polygon)
			if not band_valid:
				failures += 1
				print("close_band_missing bend=%.1f widths=(%.1f,%.1f) outer_end_gap=%.3f simple=%s triangles=%d" % [bend_deg, widths.x, widths.y, outer[0].distance_to(outer[outer.size() - 1]), JunctionHull.is_simple(polygon), triangles.size()])
	print("close endpoint corner bands: %s (%d cases)" % ["PASS" if failures == 0 else "FAIL %d" % failures, cases])
	return failures


# @AI:FN <=RoadMeshBuilder.mesh_rebuilt ; pulse lets the settle loop observe a finished job
func _on_mesh_rebuilt() -> void:
	_rebuild_pulse += 1


# @AI:FN <=_ready ; wait until no rebuild arrived for a few frames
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


# @AI:FN <=_ready ; arms on a circle: 120 degree corners plus a 15 degree ramp mouth
# @AI:INVARIANT no random call: the fixture repeats exactly
func _make_graph() -> RoadGraph:
	var graph := RoadGraph.new()
	var wide_hub := graph.add_node(Vector3(0.0, 0.0, 0.0))
	for i in WIDE_ARMS:
		var angle := TAU * float(i) / float(WIDE_ARMS)
		var tip := Vector3(cos(angle) * ARM_LENGTH, 0.0, sin(angle) * ARM_LENGTH)
		graph.add_edge(wide_hub, graph.add_node(tip))
	var t_pos := Vector3(200.0, 0.0, 0.0)
	var t_hub := graph.add_node(t_pos)
	for dir: Vector3 in [Vector3.LEFT, Vector3.RIGHT, Vector3.FORWARD]:
		graph.add_edge(t_hub, graph.add_node(t_pos + dir * ARM_LENGTH))
	# @AI:WHY screenshot repro: crossing axes are 60 degrees apart, alternating 60/120 degree corners
	var x_hub := graph.add_node(Vector3(400.0, 0.0, 0.0))
	for offset: Vector2 in [Vector2(-55.0, -28.0), Vector2(55.0, -28.0), Vector2(55.0, 28.0), Vector2(-55.0, 28.0)]:
		var tip := Vector3(400.0 + offset.x, 0.0, offset.y)
		graph.add_edge(x_hub, graph.add_node(tip))
	return graph


func _oblique_corner_coverage(node: NodeInfo) -> bool:
	if node.arms.size() != 4 or node.corner_inner.size() != 4:
		return false
	for inner: PackedVector3Array in node.corner_inner:
		if inner.size() < 3:
			return false
		var max_turn := 0.0
		for i in range(1, inner.size() - 1):
			var before := Vector2(inner[i].x - inner[i - 1].x, inner[i].z - inner[i - 1].z).normalized()
			var after := Vector2(inner[i + 1].x - inner[i].x, inner[i + 1].z - inner[i].z).normalized()
			max_turn = maxf(max_turn, rad_to_deg(acos(clampf(-before.dot(after), -1.0, 1.0))))
		if max_turn < 45.0:
			return false
	return true


# @AI:FN <=_ready ; corner walk band must be a simple strip without an inward cusp or self crossing
func _corner_bands_are_simple(node: NodeInfo) -> bool:
	for i in node.corner_inner.size():
		var inner: PackedVector3Array = node.corner_inner[i]
		var outer: PackedVector3Array = node.corner_outer[i]
		if inner.size() < 2 or inner.size() != outer.size():
			return false
		if not RoadFillet.is_band_sane(inner, outer):
			return false
		var ring := PackedVector2Array()
		for point in inner:
			ring.append(Vector2(point.x, point.z))
		for j in range(outer.size() - 1, -1, -1):
			ring.append(Vector2(outer[j].x, outer[j].z))
		if not JunctionHull.is_simple(ring):
			return false
	return true


# @AI:FN <=_ready ; smallest triangle generated by the indexed samples of any corner walk strip
func _minimum_band_triangle_area(node: NodeInfo) -> float:
	var minimum := INF
	for i in node.corner_inner.size():
		var inner: PackedVector3Array = node.corner_inner[i]
		var outer: PackedVector3Array = node.corner_outer[i]
		for j in range(inner.size() - 1):
			minimum = minf(minimum, _triangle_area(inner[j], inner[j + 1], outer[j + 1]))
			minimum = minf(minimum, _triangle_area(inner[j], outer[j + 1], outer[j]))
	return minimum


# @AI:FN <=_ready ; reject a curb outer edge that nearly doubles back into a sharp point
func _maximum_band_turn(node: NodeInfo) -> float:
	var maximum := 0.0
	for band_index in node.corner_outer.size():
		var outer: PackedVector3Array = node.corner_outer[band_index]
		for i in range(1, outer.size() - 1):
			var incoming := Vector2(outer[i].x - outer[i - 1].x, outer[i].z - outer[i - 1].z).normalized()
			var outgoing := Vector2(outer[i + 1].x - outer[i].x, outer[i + 1].z - outer[i].z).normalized()
			maximum = maxf(maximum, rad_to_deg(acos(clampf(incoming.dot(outgoing), -1.0, 1.0))))
	return maximum


func _triangle_area(a: Vector3, b: Vector3, c: Vector3) -> float:
	return absf((Vector2(b.x - a.x, b.z - a.z)).cross(Vector2(c.x - a.x, c.z - a.z))) * 0.5


func _dump_band(inner: PackedVector3Array, outer: PackedVector3Array, index: int) -> void:
	var min_area := INF
	var min_area_at := -1
	var min_width := INF
	var max_turn := 0.0
	for i in range(inner.size() - 1):
		var area := minf(_triangle_area(inner[i], inner[i + 1], outer[i + 1]), _triangle_area(inner[i], outer[i + 1], outer[i]))
		if area < min_area:
			min_area = area
			min_area_at = i
		min_width = minf(min_width, outer[i].distance_to(inner[i]))
	for i in range(1, outer.size() - 1):
		var a := Vector2(outer[i].x - outer[i - 1].x, outer[i].z - outer[i - 1].z).normalized()
		var b := Vector2(outer[i + 1].x - outer[i].x, outer[i + 1].z - outer[i].z).normalized()
		max_turn = maxf(max_turn, rad_to_deg(acos(clampf(a.dot(b), -1.0, 1.0))))
	print("xband=%d points=%d min_area=%.6f at=%d min_width=%.3f max_turn=%.1f start=%s->%s end=%s->%s" % [index, inner.size(), min_area, min_area_at, min_width, max_turn, inner[0], outer[0], inner[inner.size()-1], outer[outer.size()-1]])


# @AI:FN <=_ready ; actual node part quality includes generated curb vertices and triangle winding
func _junction_sidewalk_report(builder: RoadMeshBuilder, nid: int) -> MeshQuality.Report:
	var parts: Dictionary = builder._node_parts.get(nid, {})
	var sidewalk: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_SIDEWALK)
	if sidewalk == null or sidewalk.is_empty():
		return MeshQuality.Report.new()
	return sidewalk.quality_report()


# @AI:FN <=_ready ; fallback walk bands end at road faces and never loft across the road mouth
func _fallback_bands_avoid_faces(node: NodeInfo) -> bool:
	for band_index in node.corner_inner.size():
		var inner: PackedVector3Array = node.corner_inner[band_index]
		for i in range(inner.size() - 1):
			for arm in node.arms:
				if arm.absorbed:
					continue
				var a := Vector2(arm.c_right.x, arm.c_right.z)
				var b := Vector2(arm.c_left.x, arm.c_left.z)
				var p := Vector2(inner[i].x, inner[i].z)
				var q := Vector2(inner[i + 1].x, inner[i + 1].z)
				if _point_on_face_segment(p, inner[i].y, a, b, arm.c_right.y, arm.c_left.y) and _point_on_face_segment(q, inner[i + 1].y, a, b, arm.c_right.y, arm.c_left.y):
					return false
	return true


# @AI:FN <=_ready ; fallback outer endpoints use the actual sidewalk width and side of each road face
func _fallback_band_endpoints_match_faces(node: NodeInfo) -> bool:
	for band_index in node.corner_inner.size():
		var inner: PackedVector3Array = node.corner_inner[band_index]
		var outer: PackedVector3Array = node.corner_outer[band_index]
		for i in inner.size():
			for arm in node.arms:
				if arm.absorbed:
					continue
				var lateral := RoadGeometry.lateral(arm.dir)
				var expected_left := arm.c_left + lateral * maxf(arm.sidewalk_left, 0.0)
				var expected_right := arm.c_right - lateral * maxf(arm.sidewalk_right, 0.0)
				if inner[i].distance_to(arm.c_left) <= 0.001 and outer[i].distance_to(expected_left) > 0.001:
					return false
				if inner[i].distance_to(arm.c_right) <= 0.001 and outer[i].distance_to(expected_right) > 0.001:
					return false
	return true


# @AI:FN <=_fallback_bands_avoid_faces ; exact 3D point-on-segment test against one road end face
func _point_on_face_segment(point: Vector2, height: float, a: Vector2, b: Vector2, height_a: float, height_b: float) -> bool:
	var t := Geometry2DUtil.closest_param_on_segment(point, a, b)
	return point.distance_to(a.lerp(b, t)) <= 0.001 and absf(height - lerpf(height_a, height_b, t)) <= 0.001
