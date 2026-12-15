extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_quality_selftest|deps=road_mesh_builder.gd,road_graph.gd,mesh_quality.gd|callers=none|risk=3
#@ai:tags=test,quality,non.manifold,flipped,degenerate,junction,transition,ramp,oblique
# @AI:INVARIANT exits 0 only when every part passes the defect scan
# @AI:WHY a real builder fixture: the kernel is already unit tested, this proves the pipeline output
# @AI:FN run: godot --headless --path <project> res://tests/test_mesh_quality.tscn

const SETTLE_LIMIT := 900

var _rebuild_pulse := 0


# @AI:FN engine entry ; hard fixture -> staged rebuild -> per part defect scan
func _ready() -> void:
	var graph := _make_graph()
	var builder := RoadMeshBuilder.new()
	builder.validate_parts = true
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	await _settle()
	for eid: int in graph.edges:
		var edge: RoadEdge = graph.edges[eid]
		print("edge=%d %d->%d width=%.2f manual=%s" % [eid, edge.a, edge.b, edge.width, edge.manual_curve])
	var reports := builder.get_quality_reports()
	var non_manifold := 0
	var flipped := 0
	var degenerate := 0
	var structural_bad := 0
	var seam_edges := 0
	for report: MeshQuality.Report in reports:
		non_manifold += report.non_manifold
		flipped += report.flipped
		degenerate += report.degenerate
		# @AI:WHY structural only: paint butts a dash against a stub by design, the road surface must not
		if not _is_paint(report.layer):
			seam_edges += report.inconsistent
		if report.non_manifold > 0 or report.flipped > 0:
			structural_bad += 1
		print("part=%d layer=%s %s" % [report.handle, report.layer, report.summary()])
	print("quality: parts=%d nonmanifold=%d flipped=%d degenerate=%d seam_edges=%d" % [
		reports.size(), non_manifold, flipped, degenerate, seam_edges,
	])
	# @AI:WHY inconsistent is reported not fatal: a curb band edge can coincide with a ribbon end edge
	var ok := non_manifold == 0 and flipped == 0 and structural_bad == 0
	print("quality: ALL PASS" if ok else "quality: FAIL")
	ok = await _test_features(builder) and ok
	ok = await _test_degraded() and ok
	print("degrade: ALL PASS" if ok else "degrade: FAIL")
	get_tree().quit(0 if ok else 1)


# @AI:FN <=_ready ; attributes and caller payload must survive a rebuild
# @AI:INVARIANT the count is stable: one record per live part, no orphan after the rebuild
func _test_features(builder: RoadMeshBuilder) -> bool:
	var handle := MeshChunkMath.part_handle(RoadMeshBuilder.PART_EDGE, 1)
	builder.set_feature_user_data(handle, {"district": "A", "sim_link": 42})
	var before := builder.export_features()
	var base := _rebuild_pulse
	builder.rebuild()
	await _settle_after(base)
	var after := builder.export_features()
	var survived := false
	var lane_total := -1
	for row: Dictionary in after["features"]:
		if int(row["handle"]) != handle:
			continue
		survived = int(row["user"].get("sim_link", 0)) == 42 and String(row["user"].get("district", "")) == "A"
		lane_total = row["lanes"]["width"].size()
	var stable := int(after["count"]) == int(before["count"]) and int(after["count"]) > 0
	print("feature: count=%d stable=%s user_survived=%s lanes=%d json=%d" % [
		int(after["count"]), stable, survived, lane_total, builder.export_features_json().length(),
	])
	return stable and survived and lane_total > 0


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
	builder.validate_parts = true
	add_child(builder)
	builder.setup(graph)
	await _settle()
	var reports := builder.get_quality_reports()
	var bad := 0
	var paint := 0
	for report: MeshQuality.Report in reports:
		var defects := report.non_manifold + report.flipped
		if _is_paint(report.layer):
			paint += defects
		else:
			bad += defects
		print("degrade part=%d kind=%d layer=%s %s" % [
			report.handle & ((1 << RoadMeshBuilder.PART_KIND_SHIFT) - 1),
			report.handle >> RoadMeshBuilder.PART_KIND_SHIFT, report.layer, report.summary(),
		])
	print("degrade: parts=%d structural_defects=%d paint_defects=%d folded_quads=%d" % [
		reports.size(), bad, paint, builder.get_fold_count(),
	])
	builder.queue_free()
	return bad == 0


# @AI:FN <=_ready ; true for the decorative marking layers
func _is_paint(layer: String) -> bool:
	return layer == RoadMeshBuilder.LAYER_WHITE or layer == RoadMeshBuilder.LAYER_YELLOW \
		or layer == RoadMeshBuilder.LAYER_ORANGE or layer == RoadMeshBuilder.LAYER_BUS \
		or layer == RoadMeshBuilder.LAYER_BIKE


# @AI:FN <=RoadMeshBuilder.mesh_rebuilt ; pulse lets the settle loop observe a finished job
func _on_mesh_rebuilt() -> void:
	_rebuild_pulse += 1


# @AI:FN <=_test_features ; wait for a rebuild that starts after this call, then three quiet frames
# @AI:WHY pulse base: a plain settle returns before a staged job has even started
func _settle_after(base: int) -> void:
	for frame in SETTLE_LIMIT:
		await get_tree().process_frame
		if _rebuild_pulse > base:
			break
	await _settle()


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
