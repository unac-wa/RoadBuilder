extends Node

# godot --headless --path . res://tests/test_ramp_paint.tscn
var _failures := 0


func _ready() -> void:
	var plan := _sloped_taper()
	for kind in [JunctionGroup.Kind.MERGE, JunctionGroup.Kind.DIVERGE]:
		plan.kind = kind
		_verify_chevrons(plan)
	_verify_separator(plan)
	_verify_shoulders(plan)
	_verify_road_phase()
	plan.gore_min_width = 4.1
	var empty := SurfaceBuilder.new()
	RampPaint._paint_gore_lines(plan, plan.surface, empty)
	_check(empty.is_empty(), "narrow gores omit chevrons")
	print("ramp paint: ", "PASS" if _failures == 0 else "%d FAILURES" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)


# X 从双断面指向单断面。导流区两半有不同横坡，鼻端以后的渐变段使用非等距采样。
func _sloped_taper() -> RampPlan:
	var plan := RampPlan.new()
	plan.trunk_lane_count = 1
	plan.branch_lane_count = 1
	plan.single_branch_taper = true
	plan.gore_tip = Vector3(10.0, 0.5, 0.0)
	plan.seam_end = Vector3(30.0, 0.5, 0.0)
	var surface := RampSurface.new()
	var left := Vector3(0.0, 0.2, -2.0)
	var right := Vector3(0.0, 0.2, 2.0)
	surface.gore_triangles = PackedVector3Array([left, plan.gore_tip, Vector3.ZERO, Vector3.ZERO, plan.gore_tip, right])
	surface.gore_row = 1
	surface.gore_width_max = 4.0
	surface.trunk.append(PackedVector3Array([Vector3(0.0, 0.2, -6.0), left]))
	surface.branch.append(PackedVector3Array([right, Vector3(0.0, 0.2, 6.0)]))
	for x: float in [10.0, 10.7, 12.9, 15.6, 18.2, 23.0, 30.0]:
		var seam := Vector3(x, 0.5, 0.0)
		var span := minf(4.0, (30.0 - x) * 0.4)
		surface.trunk.append(PackedVector3Array([seam + Vector3.FORWARD * 4.0, seam]))
		surface.branch.append(PackedVector3Array([seam, seam + Vector3.BACK * span]))
	surface.rows = surface.trunk.size() - 1
	plan.surface = surface
	return plan


func _verify_chevrons(plan: RampPlan) -> void:
	var white := SurfaceBuilder.new()
	RampPaint._paint_gore_lines(plan, plan.surface, white)
	_check(not white.is_empty() and white.quality_report().is_clean(), "chevron triangle quality")
	if white.is_empty():
		return
	var arrays := white.build(null).surface_get_arrays(0)
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var flow := 1.0 if plan.kind == JunctionGroup.Kind.MERGE else -1.0
	var contained := true
	var elevation := true
	var phase := true
	for i in vertices.size():
		var point := vertices[i]
		contained = contained and point.x >= -0.001 and absf(point.z) <= 2.001 - 0.2 * point.x
		elevation = elevation and absf(point.y - MeshContext.MARK_Y - 0.05 * point.x - 0.10 * absf(point.z)) < 0.001
		var normal_dist := (point.x - flow * absf(point.z)) / sqrt(2.0)
		var center := normal_dist - (uvs[i].x - 0.5) * 0.45
		phase = phase and absf(fposmod(center, plan.gore_line_pitch) - plan.gore_line_pitch * 0.5) < 0.001
	_check(contained, "no paint outside the gore")
	_check(elevation, "chevrons conform to both sloped triangles")
	_check(phase, "45 degree chevrons with 45 cm width and consistent pitch")
	var apex := plan.gore_line_pitch * 1.5 * sqrt(2.0)
	for side in [-0.55, 0.55]:
		_check(_painted(vertices, apex + flow * 0.55, side), "chevron arms extend downstream")
		_check(not _painted(vertices, apex - flow * 0.55, side), "chevron point faces arriving traffic")


func _verify_separator(plan: RampPlan) -> void:
	var ctx := MeshContext.new()
	ctx.graph = RoadGraph.new()
	var white := SurfaceBuilder.new()
	RampPaint._paint_markings(ctx, plan, plan.surface, white, SurfaceBuilder.new(), SurfaceBuilder.new())
	ctx.graph.free()
	var vertices: PackedVector3Array = white.build(null).surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	for x in [10.1, 11.99, 15.01, 17.99, 21.01, 23.99, 27.01]:
		_check(_painted(vertices, x, 0.22), "45 cm heavy line at %.2f" % x)
		_check(not _painted(vertices, x, 0.23), "heavy line width at %.2f" % x)
	for x in [12.01, 14.99, 18.01, 20.99, 24.01, 26.99, 29.0]:
		_check(not _painted(vertices, x, 0.0), "dash gap or collapsed taper at %.2f" % x)
	_check(_painted(vertices, 29.98, -MeshContext.EDGE_LINE_INSET), "outer edge joins the single road")
	_check(_painted(vertices, 0.1, -2.28) and _painted(vertices, 0.1, 2.28), "gore edges join both roads")


func _verify_shoulders(plan: RampPlan) -> void:
	var ctx := MeshContext.new()
	ctx.graph = RoadGraph.new()
	var edge := RoadEdge.new()
	edge.lane_group.replace_lanes([Lane.new(2.0, Lane.Kind.MOTOR, false)])
	edge.set_marking_color(RoadEdge.SLOT_LANE_RIGHT, RoadEdge.MarkingColor.YELLOW)
	ctx.graph.edges[1] = edge
	plan.branch_edge = 1
	plan.port_branch = RampPlan.Port.new()
	plan.port_branch.half_width = 2.0
	plan.branch_outer_sign = 1.0
	plan.port_single = RampPlan.Port.new()
	plan.port_single.half_width = 2.0
	plan.port_double = RampPlan.Port.new()
	plan.port_double.half_width = 2.0
	plan.double_edge = 2
	plan.single_edge = 3
	var main := RoadEdge.new()
	main.lane_group.replace_lanes([Lane.new(2.0, Lane.Kind.MOTOR, false)])
	main.set_marking_color(RoadEdge.SLOT_LANE_RIGHT, RoadEdge.MarkingColor.ORANGE)
	ctx.graph.edges[2] = main
	ctx.graph.edges[3] = main
	var white := SurfaceBuilder.new()
	var yellow := SurfaceBuilder.new()
	var orange := SurfaceBuilder.new()
	RampPaint._paint_markings(ctx, plan, plan.surface, white, yellow, orange)
	ctx.graph.free()
	var outer: PackedVector3Array = white.build(null).surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	var inner: PackedVector3Array = yellow.build(null).surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
	_check(_painted(outer, 0.1, 5.0) and _painted(outer, 9.9, 3.57), "outer shoulder line reaches the curb")
	_check(_painted(inner, 0.1, 3.0) and _painted(inner, 9.9, 0.30), "inner shoulder line reaches the gore")
	_check(not orange.is_empty(), "main shoulder keeps marking style")
	if not orange.is_empty():
		var far: PackedVector3Array = orange.build(null).surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		_check(_painted(far, 0.1, -4.98) and _painted(far, 17.5, -3.0) and _painted(far, 29.9, -3.0), "far shoulder crosses both faces")
	_check(_painted(outer, 0.1, -3.0) and _painted(outer, 9.9, -0.3), "main shoulder reaches the gore")
	_check(not _painted(outer, 20.5, -1.0) and _painted(outer, 29.95, -1.0), "single shoulder leaves the lane change area open")


func _verify_road_phase() -> void:
	var ctx := MeshContext.new()
	ctx.graph = RoadGraph.new()
	var curve := CurveSample.new()
	curve.a = ctx.graph.add_node(Vector3.ZERO)
	curve.b = ctx.graph.add_node(Vector3(24.0, 0.0, 0.0))
	var branch := ctx.graph.add_node(Vector3(24.0, 0.0, 4.0))
	var eid := ctx.graph.add_edge(curve.a, curve.b)
	var group := ctx.graph.create_junction(PackedInt32Array([curve.b, branch]), JunctionGroup.Kind.MERGE)
	ctx.graph.junction_group(group).ramp = true
	curve.points = PackedVector3Array([Vector3.ZERO, Vector3(24.0, 10.0, 0.0)])
	curve.cum = PackedFloat32Array([0.0, 24.0])
	curve.total = 24.0
	curve.trim_b = 3.0
	curve.offset_b = 0.4
	ctx.edge_curves[eid] = curve
	var port := RampPlan.Port.new()
	port.at_a = false
	port.edge_id = eid
	port.lane_offsets = PackedFloat32Array([-7, -3.5, 0, 3.5, 7])
	var edge := ctx.graph.edges[eid]
	var line := ctx.marking_points(-3.5, MeshMarkingRules.DEAD_END_PAD, 21.0, curve)
	_check(line[-1].distance_to(Vector3(21.0, 8.75, -3.1)) < 0.001, "road markings end on the inclined ramp face")
	var advance := RampPaint._incoming_dash_phase(ctx, port, 1, 0.0)
	_check(is_equal_approx(advance, line[0].distance_to(line[-1])), "phase follows actual paint arc length")
	var next := RampPlan.Port.new()
	next.at_a = true
	var seam := PackedVector3Array([Vector3.ZERO, Vector3.RIGHT * 43.0])
	edge.set_marking_form(1, RoadEdge.MarkingForm.DASH_4_6)
	for reverse in [false, true]:
		var white := SurfaceBuilder.new()
		var start := next if reverse else port
		var end := port if reverse else next
		RampPaint._draw_boundary_column(ctx, edge, start, 1, seam.duplicate(), white, SurfaceBuilder.new(), SurfaceBuilder.new(), end)
		var vertices: PackedVector3Array = white.build(null).surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
		_check(_painted(vertices, 42.9 if reverse else 0.1, 0.0), "finish the upstream dash")
		_check(not _painted(vertices, 0.1 if reverse else 42.9, 0.0), "gap before the downstream road's first dash")
	ctx.graph.free()


func _painted(vertices: PackedVector3Array, x: float, z: float) -> bool:
	for i in range(0, vertices.size(), 3):
		if Geometry2D.point_is_inside_triangle(Vector2(x, z), PointUtil.point_to_xz(vertices[i]),
				PointUtil.point_to_xz(vertices[i + 1]), PointUtil.point_to_xz(vertices[i + 2])):
			return true
	return false


func _check(ok: bool, message: String) -> void:
	if not ok:
		printerr("FAIL: ", message)
		_failures += 1
