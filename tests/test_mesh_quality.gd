extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_quality_selftest|deps=road_mesh_builder.gd,road_graph.gd,mesh_quality.gd|callers=none|risk=3
#@ai:tags=test,quality,non.manifold,flipped,degenerate,junction,transition,ramp,oblique
# @AI:INVARIANT exits 0 only when every part passes the defect scan
# @AI:WHY a real builder fixture: the kernel is already unit tested, this proves the pipeline output
# @AI:FN run: godot --headless --path <project> res://tests/test_mesh_quality.tscn

const SETTLE_LIMIT := 900

var _rebuild_pulse := 0
var _failure_reason := ""


# @AI:FN engine entry ; hard fixture -> staged rebuild -> per part defect scan
func _ready() -> void:
	var graph := _make_graph()
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.mesh_rebuild_rejected.connect(func(reason: String) -> void: _failure_reason = reason)
	builder.setup(graph)
	var ok := await _wait_for_rebuild(0) and _check_structure(builder, "quality")
	ok = ok and _check_five_arm_sidewalks(builder)
	ok = await _test_failed_rebuild(graph, builder) and ok
	ok = await _test_deletion_during_rebuild(graph, builder) and ok
	ok = await _test_lifecycle(graph, builder) and ok
	ok = _test_short_residual_absorption() and ok
	ok = await _test_short_junction_link() and ok
	ok = _test_drag_scope_stays_local() and ok
	ok = await _test_auto_bend_grid() and ok
	ok = _test_nose_sidewalk_sector_is_kept() and ok
	ok = await _test_degraded() and ok
	print("mesh quality: ALL PASS" if ok else "mesh quality: FAIL")
	get_tree().quit(0 if ok else 1)


func _check_structure(builder: RoadMeshBuilder, fixture: String) -> bool:
	var checked := 0
	var ok := true
	for kind: String in ["edge", "node"]:
		var parts := builder.parts.edge_parts if kind == "edge" else builder.parts.node_parts
		for owner: int in parts:
			for layer: String in [RoadMeshBuilder.LAYER_ASPHALT, RoadMeshBuilder.LAYER_SIDEWALK]:
				var surface: SurfaceBuilder = parts[owner].get(layer)
				if surface == null or surface.is_empty():
					continue
				checked += 1
				var report := surface.quality_report()
				if not report.is_clean():
					ok = false
					print("%s %s=%d layer=%s %s" % [fixture, kind, owner, layer, report.summary()])
	print("%s: checked %d structural surfaces" % [fixture, checked])
	return checked > 0 and ok


func _check_five_arm_sidewalks(builder: RoadMeshBuilder) -> bool:
	var node: NodeInfo = builder._collect_node_info()[1]
	var surface: SurfaceBuilder = builder.parts.node_parts[1].get(RoadMeshBuilder.LAYER_SIDEWALK)
	if surface == null or node.corner_inner.size() != 5 or node.corner_outer.size() != 5:
		print("five-arm sidewalk: bands=%d" % node.corner_inner.size())
		return false
	var joined := 0
	for i in node.arms.size():
		var arm := node.arms[i]
		var next := node.arms[(i + 1) % node.arms.size()]
		for j in node.corner_inner.size():
			var inner := node.corner_inner[j]
			var outer := node.corner_outer[j]
			if not inner[0].is_equal_approx(arm.c_left) or not inner[-1].is_equal_approx(next.c_right):
				continue
			# 两个端面都必须属于已发布的顶面，不能只剩路缘墙。
			for end: int in [0, -1]:
				var a := RoadGeometry.at_height(inner[end], MeshContext.CURB_HEIGHT)
				var b := RoadGeometry.at_height(outer[end], MeshContext.CURB_HEIGHT)
				if _mesh_face_count(surface, a, b) != 1:
					return false
			joined += 1
			break
	print("five-arm sidewalk: joined=%d" % joined)
	return joined == 5


func _test_failed_rebuild(graph: RoadGraph, builder: RoadMeshBuilder) -> bool:
	var edge_before: SurfaceBuilder = builder.parts.edge_parts.get(1, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
	var panel_before: SurfaceBuilder = builder.parts.node_parts.get(1, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
	var revision := _rebuild_pulse
	var original_minimum := JunctionConfig.min_hull_area
	# Force a rejected outline without substituting the graph, mesh builder or validation path.
	JunctionConfig.min_hull_area = 1.0e6
	graph.set_node_height(2, 3.0)
	for frame in SETTLE_LIMIT:
		if not _failure_reason.is_empty():
			break
		await get_tree().process_frame
	JunctionConfig.min_hull_area = original_minimum
	var same_publication := not _failure_reason.is_empty() and _rebuild_pulse == revision
	same_publication = same_publication and edge_before != null and panel_before != null
	same_publication = same_publication and builder.parts.edge_parts.get(1, {}).get(RoadMeshBuilder.LAYER_ASPHALT) == edge_before
	same_publication = same_publication and builder.parts.node_parts.get(1, {}).get(RoadMeshBuilder.LAYER_ASPHALT) == panel_before
	graph.set_node_height(2, 0.0)
	var recovered := await _wait_for_rebuild(revision)
	print("failed rebuild: retained=%s recovered=%s" % [same_publication, recovered])
	return same_publication and recovered


func _test_deletion_during_rebuild(graph: RoadGraph, builder: RoadMeshBuilder) -> bool:
	var initial := RoadState.capture(graph)
	var revision := _rebuild_pulse
	graph.set_node_height(2, 4.0)
	for frame in SETTLE_LIMIT:
		if builder._job.phase == MeshJob.RebuildPhase.MESH and builder._job.mesh_dispatched:
			break
		await get_tree().process_frame
	if builder._job.phase != MeshJob.RebuildPhase.MESH or not builder._job.mesh_dispatched:
		return false
	var original_minimum := JunctionConfig.min_hull_area
	JunctionConfig.min_hull_area = 1.0e6
	_failure_reason = ""
	graph.remove_edge(5)
	var earlier_snapshot_published := await _wait_for_rebuild(revision) and builder.parts.edge_parts.has(5)
	for frame in SETTLE_LIMIT:
		if not _failure_reason.is_empty():
			break
		await get_tree().process_frame
	var complete_retained := earlier_snapshot_published and not _failure_reason.is_empty()
	complete_retained = complete_retained and builder.parts.edge_parts.has(5) and builder.parts.node_parts.has(1)
	JunctionConfig.min_hull_area = original_minimum
	revision = _rebuild_pulse
	initial.apply_to(graph, false)
	var recovered := await _wait_for_rebuild(revision)
	print("deletion during rebuild: retained=%s recovered=%s" % [complete_retained, recovered])
	return complete_retained and recovered


func _test_lifecycle(graph: RoadGraph, builder: RoadMeshBuilder) -> bool:
	var history := UndoHistory.new()
	var initial := SessionSnapshot.capture(graph, null, null, false)
	var edge_id := int(graph.edges.keys().back())
	var revision := _rebuild_pulse
	history.begin(graph)
	graph.remove_edge(edge_id)
	history.commit(graph, "delete")
	var deleted := await _wait_for_rebuild(revision) and not builder.parts.edge_parts.has(edge_id)
	revision = _rebuild_pulse
	var restored := history.undo(graph) and await _wait_for_rebuild(revision) and builder.parts.edge_parts.has(edge_id)
	revision = _rebuild_pulse
	var redone := history.redo(graph) and await _wait_for_rebuild(revision) and not builder.parts.edge_parts.has(edge_id)
	revision = _rebuild_pulse
	var saved := ConfigFile.new()
	saved.set_value("slot_1", "data", initial.to_dict())
	var disk_format := saved.encode_to_text()
	var reopened := ConfigFile.new()
	if reopened.parse(disk_format) != OK:
		return false
	SessionSnapshot.from_dict(reopened.get_value("slot_1", "data")).apply_to(graph, null, null)
	var loaded := await _wait_for_rebuild(revision) and builder.parts.edge_parts.has(edge_id)
	print("mesh lifecycle: deleted=%s undone=%s redone=%s loaded=%s" % [deleted, restored, redone, loaded])
	return deleted and restored and redone and loaded and _check_structure(builder, "reloaded")


# @AI:FN <=_ready ; a self folding handle must degrade with a log, never emit a broken surface
# @AI:INVARIANT the builder survives the fold: no crash, no non manifold edge, no flipped face
func _test_degraded() -> bool:
	var graph := RoadGraph.new()
	var a := graph.add_node(Vector3(0.0, 0.0, 0.0))
	var b := graph.add_node(Vector3(-45.0, 0.0, 0.0))
	var edge := graph.add_edge(a, b)
	# @AI:WHY zigzag handles: the control polygon doubles back, so the centreline folds over itself
	var zig := graph.add_edge(b, graph.add_node(Vector3(-90.0, 0.0, 0.0)))
	graph.set_edge_curve(edge, Vector3(18.0, 0.0, -12.0), Vector3(30.0, 0.0, -16.0))
	graph.set_edge_curve(zig, Vector3(-30.0, 0.0, 16.0), Vector3(18.0, 0.0, 12.0))
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	var base := _rebuild_pulse
	builder.setup(graph)
	var ok := await _wait_for_rebuild(base) and _check_structure(builder, "degraded")
	if ok:
		var folded := builder.get_edge_curve(edge)
		var neighbor := builder.get_edge_curve(zig)
		var handles := builder.get_edge_control_points(edge)
		ok = folded != null and folded.sweep_degraded and handles != null and handles.ctrl_a.is_equal_approx(Vector3(18.0, 0.0, -12.0))
		ok = ok and neighbor != null and not neighbor.sweep_degraded
		ok = ok and _degraded_face_matches(builder, edge, folded, false, b) and _degraded_face_matches(builder, zig, neighbor, true, b)
		print("degraded: original handles and both published transition faces retained=%s" % ok)
	builder.queue_free()
	return ok


func _test_short_residual_absorption() -> bool:
	var node := NodeInfo.new(Vector3.ZERO, 0.0)
	for edge_id in 3:
		node.arms.append(ArmInfo.new(edge_id, Vector3.RIGHT))
	var short_arm := JunctionSetback.ArmSlot.new()
	short_arm.index = 0
	short_arm.edge = 0
	short_arm.total = 20.0
	short_arm.trim = 5.0
	short_arm.other_end = 8.0
	var through_arm := JunctionSetback.ArmSlot.new()
	through_arm.index = 1
	through_arm.edge = 1
	through_arm.total = 100.0
	through_arm.through = true
	var slots: Array[JunctionSetback.ArmSlot] = [short_arm, through_arm]
	var absorbed := JunctionSetback._absorb_short_residuals(node, slots, PackedInt32Array([0]))
	var ok := absorbed == 1 and node.arms[0].absorbed and not node.arms[1].absorbed
	print("short setback residual: absorbed the non-through connector=%s" % ok)
	return ok


func _test_short_junction_link() -> bool:
	var graph := RoadGraph.new()
	var left := graph.add_node(Vector3(-5.0, 0.0, 0.0))
	var right := graph.add_node(Vector3(5.0, 0.0, 0.0))
	var link := graph.add_edge(left, right)
	for row: Dictionary in [
		{"origin": Vector3(-5.0, 0.0, 0.0), "dirs": [Vector3.LEFT, Vector3(0.0, 0.0, 1.0)]},
		{"origin": Vector3(5.0, 0.0, 0.0), "dirs": [Vector3.RIGHT, Vector3(0.0, 0.0, -1.0)]},
	]:
		for dir: Vector3 in row.dirs:
			var origin: Vector3 = row.origin
			graph.add_edge(int(left if origin.x < 0.0 else right), graph.add_node(origin + dir * 50.0))
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	var revision := _rebuild_pulse
	builder.setup(graph)
	var built := await _wait_for_rebuild(revision)
	var info: Dictionary = builder._collect_node_info()
	var a: NodeInfo = info.get(left)
	var b: NodeInfo = info.get(right)
	var curve := builder.get_edge_curve(link)
	var edge_surface: SurfaceBuilder = builder.parts.edge_parts.get(link, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
	var panels_ok := a != null and b != null and a.geometry_valid and b.geometry_valid and not a.hull.is_empty() and not b.hull.is_empty()
	var budget_ok := curve != null and curve.trim_a + curve.trim_b <= curve.total - MeshContext.MIN_MID_SEGMENT + MeshContext.CORNER_MIN_GAP
	var edge_ok := edge_surface != null and edge_surface.quality_report().is_clean()
	var ok := built and panels_ok and budget_ok and edge_ok
	print("short junction link: built=%s panels=%s budget=%s edge=%s trims=(%.2f,%.2f) length=%.2f" % [built, panels_ok, budget_ok, edge_ok, curve.trim_a if curve != null else -1.0, curve.trim_b if curve != null else -1.0, curve.total if curve != null else -1.0])
	builder.queue_free()
	return ok


func _test_drag_scope_stays_local() -> bool:
	var graph := RoadGraph.new()
	var a := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(40.0, 0.0, 0.0))
	var c := graph.add_node(Vector3(80.0, 0.0, 0.0))
	var a_link := graph.add_edge(a, b)
	var b_link := graph.add_edge(b, c)
	var a_side := graph.add_edge(a, graph.add_node(Vector3(-40.0, 0.0, 30.0)))
	graph.add_edge(a, graph.add_node(Vector3(-40.0, 0.0, -30.0)))
	graph.add_edge(b, graph.add_node(Vector3(40.0, 0.0, 30.0)))
	graph.add_edge(b, graph.add_node(Vector3(40.0, 0.0, -30.0)))
	var c_side := graph.add_edge(c, graph.add_node(Vector3(120.0, 0.0, 30.0)))
	graph.add_edge(c, graph.add_node(Vector3(120.0, 0.0, -30.0)))
	graph.take_dirty()
	graph.move_node(a, Vector3(-2.0, 0.0, 0.0))
	var dirty: Dictionary = graph.take_dirty()
	var dirty_edges: PackedInt32Array = dirty.edges
	var local_complete := dirty_edges.has(a_link) and dirty_edges.has(a_side) and dirty_edges.has(b_link)
	var remote_excluded := not dirty_edges.has(c_side) and dirty_edges.size() == 6
	var ok := local_complete and remote_excluded
	print("drag scope: local=%s remote_excluded=%s dirty_edges=%d" % [local_complete, remote_excluded, dirty_edges.size()])
	return ok


# 直角弯道的裁剪口可能紧贴采样点，横截面须沿曲线连续转动。
func _test_auto_bend_grid() -> bool:
	var graph := RoadGraph.new()
	var ids: Array[int] = []
	for z in 3:
		for x in 3:
			var id := graph.add_node(Vector3(x * 60, 0, z * 60))
			if x > 0:
				graph.add_edge(ids[-1], id)
			if z > 0:
				graph.add_edge(ids[-3], id)
			ids.append(id)
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	var revision := _rebuild_pulse
	builder.setup(graph)
	var ok := await _wait_for_rebuild(revision) and _check_structure(builder, "auto bend grid")
	builder.queue_free()
	return ok


func _test_nose_sidewalk_sector_is_kept() -> bool:
	var node := NodeInfo.new(Vector3.ZERO, 0.0)
	var a := ArmInfo.new(1, Vector3.RIGHT)
	a.sidewalk_left = 3.0
	a.c_left = Vector3(8, 0, -4)
	a.c_right = Vector3(8, 0, -18)
	var b := ArmInfo.new(2, Vector3(1.0, 0.0, 0.001).normalized())
	b.c_right = Vector3(8, 0, 4)
	b.c_left = b.c_right + RoadGeometry.lateral(b.dir) * 14.0
	b.sidewalk_right = 3.0
	var parallel := ArmInfo.new(3, a.dir)
	parallel.c_right = b.c_right
	if not JunctionHull.nose_polygon(a, parallel, 4.0)[1].is_finite():
		return false
	var tip := Vector3(4, 0, 0)
	JunctionPanel._append_nose_band(node, a, b, tip)
	JunctionPanel._finish_sidewalk_bands(node)
	if node.corner_inner.size() != 1 or node.corner_outer.size() != 1:
		return false
	var sidewalk := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	MeshNodePaint.new()._build_corner_band(sidewalk, node.corner_inner[0], node.corner_outer[0])
	var report := sidewalk.quality_report()
	var kept := node.corner_inner[0].size() == 3 and node.corner_outer[0].size() == 3
	var rim := node.corner_outer[0]
	var drawn := kept and rim[1].is_equal_approx(rim[0].lerp(rim[2], 0.5)) and report.is_clean() and _top_area(sidewalk) > 0.0
	var crossed := SurfaceBuilder.new()
	MeshNodePaint.new()._build_corner_band(crossed,
		PackedVector3Array([Vector3.ZERO, Vector3(4, 0, 2)]),
		PackedVector3Array([Vector3(0, 0, 2), Vector3(4, 0, 0)]))
	var dense := NodeInfo.new(Vector3.ZERO, 0.0)
	dense.corner_inner.append(PackedVector3Array([Vector3.ZERO, Vector3.RIGHT, Vector3.RIGHT * 2.0]))
	dense.corner_outer.append(PackedVector3Array([Vector3.BACK, Vector3(0.001, 0, 1), Vector3(2, 0, 1)]))
	JunctionPanel._finish_sidewalk_bands(dense)
	var merged := SurfaceBuilder.new()
	MeshNodePaint.new()._build_corner_band(merged, dense.corner_inner[0], dense.corner_outer[0])
	var merge_ok := dense.corner_outer[0][0] == dense.corner_outer[0][1] and merged.quality_report().is_clean() and is_equal_approx(_top_area(merged), 2.0)
	var ok := drawn and merge_ok and crossed.quality_report().is_clean() and is_equal_approx(_top_area(crossed), 4.0)
	print("nose sidewalk sector: kept=%s drawn=%s crossed_area=%.3f %s" % [kept, drawn, _top_area(crossed), report.summary()])
	return ok


func _top_area(surface: SurfaceBuilder) -> float:
	var area := 0.0
	for i in range(0, surface._verts.size(), 3):
		if surface._normals[i] != Vector3.UP:
			continue
		var a := surface._verts[i]
		area += absf((surface._verts[i + 1] - a).cross(surface._verts[i + 2] - a).y) * 0.5
	return area


func _degraded_face_matches(builder: RoadMeshBuilder, edge_id: int, curve: CurveSample, at_a: bool, node_id: int) -> bool:
	var ribbon: SurfaceBuilder = builder.parts.edge_parts.get(edge_id, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
	var panel: SurfaceBuilder = builder.parts.node_parts.get(node_id, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
	if ribbon == null or panel == null:
		return false
	var corners := RoadMeshGeometry.end_corners(curve, node_id, curve.trim_a if at_a else curve.trim_b, curve.half_width)
	var a := RoadGeometry.at_height(corners[0], MeshContext.ROAD_Y)
	var b := RoadGeometry.at_height(corners[1], MeshContext.ROAD_Y)
	return _mesh_face_count(ribbon, a, b) == 1 and _mesh_face_count(panel, a, b) == 1


func _mesh_face_count(part: SurfaceBuilder, a: Vector3, b: Vector3) -> int:
	var count := 0
	for base in range(0, part._verts.size(), 3):
		for i in 3:
			var first := part._verts[base + i]
			var second := part._verts[base + (i + 1) % 3]
			if (first.distance_to(a) < 0.0001 and second.distance_to(b) < 0.0001) or (first.distance_to(b) < 0.0001 and second.distance_to(a) < 0.0001):
				count += 1
	return count


# @AI:FN <=RoadMeshBuilder.mesh_rebuilt ; pulse lets the settle loop observe a finished job
func _on_mesh_rebuilt() -> void:
	_rebuild_pulse += 1


func _wait_for_rebuild(base: int) -> bool:
	for frame in SETTLE_LIMIT:
		await get_tree().process_frame
		if _rebuild_pulse > base:
			return true
	push_error("mesh quality fixture did not finish rebuilding")
	return false


# @AI:FN <=_ready ; cross, oblique mouth, graded arm and a width mismatch seam in one graph
# @AI:INVARIANT no random call: the fixture repeats exactly
func _make_graph() -> RoadGraph:
	var graph := RoadGraph.new()
	var hub := graph.add_node(Vector3(0.0, 0.0, 0.0))
	var north := graph.add_node(Vector3(0.0, 0.0, -45.0))
	var south := graph.add_node(Vector3(0.0, 0.0, 45.0))
	var east := graph.add_node(Vector3(45.0, 0.0, 0.0))
	var west := graph.add_node(Vector3(-45.0, 0.0, 0.0))
	var diagonal := graph.add_node(Vector3(38.0, 0.0, 38.0))
	graph.add_edge(hub, north)
	graph.add_edge(hub, south)
	var east_edge := graph.add_edge(hub, east)
	graph.add_edge(hub, west)
	var ramp := graph.add_edge(hub, diagonal)
	graph.set_node_height(diagonal, 2.5)
	# @AI:WHY narrow lanes on the ramp: a big width delta forces a real transition band on every face
	graph.set_lane_width(ramp, 0, 2.5)
	graph.set_lane_width(ramp, 1, 2.5)
	# @AI:WHY deg-2 seam: two plain roads of different lane widths meet without a junction panel
	var seam := graph.add_node(Vector3(0.0, 0.0, 90.0))
	var tail := graph.add_node(Vector3(0.0, 0.0, 140.0))
	var trunk := graph.add_edge(south, seam)
	var exit := graph.add_edge(seam, tail)
	graph.set_lane_width(trunk, 0, 4.5)
	graph.set_lane_width(trunk, 1, 4.5)
	graph.set_lane_width(exit, 0, 2.75)
	graph.set_lane_width(exit, 1, 2.75)
	# @AI:WHY curved arm: a bend next to the panel is where a fillet used to invert
	graph.set_edge_curve(east_edge, Vector3(12.0, 0.0, -6.0), Vector3(-12.0, 0.0, -4.0))
	return graph
