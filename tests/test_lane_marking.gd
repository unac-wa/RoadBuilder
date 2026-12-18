extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=lane_marking_selftest|deps=road_mesh_builder.gd,road_graph.gd,surface_builder.gd|callers=none|risk=3
#@ai:tags=test,marking,lane.boundary,dash,solid,missing,render
# @AI:INVARIANT each edge with room for markings emits its boundary paint
# @AI:WHY calls _build_edge_markings directly: the chunked scene mesh loses the edge to slot mapping
# @AI:FN run: godot --headless --path <project> res://tests/test_lane_marking.tscn

const SETTLE_LIMIT := 900

var _rebuild_pulse := 0
var _straight_edge := -1
var _stub_edge := -1


# @AI:FN engine entry ; fixture set -> per edge paint count -> assert every interior boundary
func _ready() -> void:
	var graph := _make_graph()
	add_child(graph)
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	await _settle()
	var info: Dictionary[int, NodeInfo] = builder._collect_node_info()
	var failures := 0
	# 本场景含多个交叉转角。单测标线前先确认路口确实发布，避免读取未发布的临时曲线。
	var walk: SurfaceBuilder = builder.parts.node_parts.get(1, {}).get(RoadMeshBuilder.LAYER_SIDEWALK)
	if _rebuild_pulse == 0 or walk == null or walk.is_empty() or not walk.quality_report().is_clean():
		printerr("FAIL: multi-arm intersection did not publish a valid sidewalk")
		failures += 1
	for eid: int in graph.edges:
		var edge: RoadEdge = graph.edges[eid]
		var curve: CurveSample = builder.get_edge_curve(eid)
		if curve == null:
			print("edge=%d curve=null" % eid)
			failures += 1
			continue
		var white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		var yellow := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		var orange := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		var bus := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
		var bike := SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE)
		builder._build_edge_markings(eid, curve, info, white, yellow, orange, bus, bike)
		var lanes := edge.lane_group.lane_count()
		var interior := maxi(lanes - 1, 0)
		var tris := (white._verts.size() + yellow._verts.size()) / 3
		var paint_span := builder._ctx.marking_span(curve, edge)
		var span := paint_span.y - paint_span.x
		var is_stub := eid == _stub_edge
		var needed := 0 if is_stub else interior * 2
		var ok := span >= RoadMeshBuilder.MIN_MARKING_SPAN and tris >= needed
		if is_stub:
			ok = (span < RoadMeshBuilder.MIN_MARKING_SPAN
				and white.is_empty() and yellow.is_empty() and orange.is_empty()
				and bus.is_empty() and bike.is_empty())
		if not ok:
			failures += 1
		print("edge=%d lanes=%d interior=%d span=%.1f tri=%d needed=%d %s" % [
			eid, lanes, interior, span, tris, needed, "OK" if ok else "MISSING",
		])
	failures += _check_straight_dash(builder, info, _straight_edge)
	print("lane marking: %s" % ("ALL PASS" if failures == 0 else "FAIL %d" % failures))
	get_tree().quit(0 if failures == 0 else 1)


# @AI:FN <=_ready ; straight span clipped to exactly two samples must still emit its dash quads
# @AI:WHY regression: a straight road converges to one sample span, the dash line vanished there
func _check_straight_dash(builder: RoadMeshBuilder, info: Dictionary[int, NodeInfo], eid: int) -> int:
	var edge: RoadEdge = builder._snap_edge(eid)
	var curve: CurveSample = builder.get_edge_curve(eid)
	if edge == null or curve == null:
		print("straight=%d curve=null MISSING" % eid)
		return 1
	var white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	builder._build_edge_markings(eid, curve, info, white, SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE),
		SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE), SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE),
		SurfaceBuilder.new(SurfaceBuilder.ASPHALT_UV_SCALE))
	var form := edge.get_marking_form(1)
	var dash := MarkingCatalog.dash_shape(form)
	# @AI:WHY one span inside a single sample pair: clip_curve returns exactly two points there
	var window := _two_point_window(curve)
	var clipped := RoadGeometry.clip_curve(curve, window.x, window.y)
	var dash_white := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	builder._draw_offset_line(1.75, window.x, window.y, curve, dash_white, 0.15, true, dash.x, dash.x + dash.y)
	var edge_tris := white._verts.size() / 3
	var dash_tris := dash_white._verts.size() / 3
	# A collapsed span has no valid lateral direction and must not emit paint.
	var near := PackedVector3Array([curve.points[0], curve.points[0] + Vector3(0.00005, 0.0, 0.0)])
	var offsets := PackedFloat64Array([0.0, 0.0])
	var shifted := builder._offset_points(near, 1.75, Vector3.ZERO, Vector3.ZERO, curve, window.x, offsets)
	var collapsed := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	builder._draw_offset_line(1.75, window.x, window.y, curve, collapsed, 0.15, true, dash.x, dash.x + dash.y,
		near, offsets)
	var ok := (clipped.size() == 2 and form == RoadEdge.MarkingForm.DASH_2_4
		and edge_tris > 0 and dash_tris == 2 and shifted.is_empty() and collapsed.is_empty())
	print("straight=%d form=%d clip=%d edge_tri=%d dash_tri=%d collapsed_points=%d collapsed_empty=%s %s" % [
		eid, form, clipped.size(), edge_tris, dash_tris, shifted.size(), collapsed.is_empty(), "OK" if ok else "MISSING",
	])
	return 0 if ok else 1


# @AI:FN <=_check_straight_dash ; window fully inside the longest sample span
func _two_point_window(curve: CurveSample) -> Vector2:
	var best := 0
	var best_run := 0.0
	for i in range(curve.cum.size() - 1):
		var run := curve.cum[i + 1] - curve.cum[i]
		if run > best_run:
			best_run = run
			best = i
	var mid := (curve.cum[best] + curve.cum[best + 1]) * 0.5
	var half := minf(0.6, best_run * 0.25)
	return Vector2(mid - half, mid + half)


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


# @AI:FN <=_ready ; every lane layout the editor can produce, one edge each
# @AI:INVARIANT no random call: the fixture repeats exactly
func _make_graph() -> RoadGraph:
	var graph := RoadGraph.new()
	var hub := graph.add_node(Vector3(0.0, 0.0, 0.0))
	var plain := graph.add_edge(hub, graph.add_node(Vector3(0.0, 0.0, -40.0)))
	var wide := graph.add_edge(hub, graph.add_node(Vector3(40.0, 0.0, 0.0)))
	var shifted := graph.add_edge(hub, graph.add_node(Vector3(0.0, 0.0, 40.0)))
	var median := graph.add_edge(hub, graph.add_node(Vector3(-40.0, 0.0, 0.0)))
	# @AI:WHY uneven: a 2.5 m lane next to a 4.5 m lane shifts every interior boundary
	graph.set_lane_width(wide, 0, 2.5)
	graph.set_lane_width(wide, 1, 4.5)
	graph.set_lane_offset(shifted, 1.25)
	graph.add_median(median, 2)
	# @AI:WHY a second hub: a 2 lane road with one interior boundary only
	var tail := graph.add_node(Vector3(0.0, 0.0, 80.0))
	var narrow := graph.add_edge(graph.add_node(Vector3(0.0, 0.0, 60.0)), tail)
	# @AI:WHY lanes wider than the road: the boundary test must not drop an interior line
	var over := graph.add_edge(hub, graph.add_node(Vector3(60.0, 0.0, 60.0)))
	graph.set_lane_width(over, 0, 4.0)
	graph.set_lane_width(over, 1, 4.0)
	graph.set_lane_width(over, 2, 4.0)
	# @AI:WHY a short stub on a four arm hub: a large trim can eat the whole paint span
	_stub_edge = graph.add_edge(hub, graph.add_node(Vector3(0.0, 0.0, 9.0)))
	# @AI:WHY a manual curve: clipped spans start mid segment, not on a sample
	var bend := graph.add_edge(hub, graph.add_node(Vector3(-60.0, 0.0, -60.0)))
	graph.set_edge_curve(bend, Vector3(-14.0, 0.0, -6.0), Vector3(14.0, 0.0, -8.0))
	# @AI:WHY isolated straight pair: a straight arm converges to a single sample span
	var straight_a := graph.add_node(Vector3(120.0, 0.0, 0.0))
	var straight_b := graph.add_node(Vector3(120.0, 0.0, -32.0))
	_straight_edge = graph.add_edge(straight_a, straight_b)
	graph.set_marking_form(_straight_edge, 1, RoadEdge.MarkingForm.DASH_2_4)
	return graph
