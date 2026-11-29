extends Node

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=build_modes_selftest|deps=build_mode.gd,build_constraint.gd,road_preset.gd,road_replace.gd,road_graph.gd|callers=none|risk=2
#@ai:tags=test,build,mode,constraint,preset,replace,preserve.geometry
# @AI:INVARIANT exits 0 only when every assertion passed
# @AI:WHY scene not --script: RoadGraph needs the Log autoload, which --script mode skips
# @AI:FN run: godot --headless --path <project> res://tests/test_build_modes.tscn

var _failures := 0


# @AI:FN engine entry ; runs every case, then quits with the verdict
func _ready() -> void:
	_test_constraints()
	_test_arc_offsets()
	_test_preset_round_trip()
	_test_preset_seeds()
	_test_replace_keeps_curve()
	_test_box_select()
	if _failures == 0:
		print("build modes: ALL PASS")
		get_tree().quit(0)
		return
	print("build modes: %d FAILURES" % _failures)
	get_tree().quit(1)


# @AI:FN <=_ready ; assertion helper, empty message never passes silently
func _check(condition: bool, message: String) -> void:
	if condition:
		return
	_failures += 1
	printerr("FAIL: %s" % message)


# @AI:BLOCK tags=test,constraint,mode
# @AI:FN case: every constraint rewrites the free point around the anchor
func _test_constraints() -> void:
	var constraint := BuildConstraint.new()
	var anchor := Vector3(10.0, 0.0, 10.0)
	constraint.set_on(BuildConstraint.Kind.VERTICAL, true)
	var vertical := constraint.settle(anchor, Vector3(30.0, 0.0, 40.0))
	_check(is_equal_approx(vertical.x, anchor.x), "vertical keeps the anchor X")
	_check(is_equal_approx(vertical.z, 40.0), "vertical keeps the free Z")
	constraint.set_on(BuildConstraint.Kind.VERTICAL, false)
	constraint.set_on(BuildConstraint.Kind.HORIZONTAL, true)
	var horizontal := constraint.settle(anchor, Vector3(30.0, 0.0, 40.0))
	_check(is_equal_approx(horizontal.z, anchor.z), "horizontal keeps the anchor Z")
	constraint.set_on(BuildConstraint.Kind.HORIZONTAL, false)
	constraint.set_on(BuildConstraint.Kind.FIXED_ANGLE, true)
	constraint.set_angle(90.0)
	var angled := constraint.settle(anchor, Vector3(30.0, 0.0, 40.0))
	_check(angled.x > anchor.x and is_equal_approx(angled.z, anchor.z), "fixed angle 90 points at +X")
	constraint.set_on(BuildConstraint.Kind.FIXED_ANGLE, false)
	constraint.set_on(BuildConstraint.Kind.FIXED_DISTANCE, true)
	constraint.set_distance(50.0)
	var spaced := constraint.settle(anchor, Vector3(30.0, 0.0, 40.0))
	_check(is_equal_approx(anchor.distance_to(spaced), 50.0), "fixed distance clamps the length")
	constraint.set_on(BuildConstraint.Kind.FIXED_DISTANCE, false)
	_check(constraint.hint().is_empty(), "no constraint means no hint")


# @AI:FN case: arc control points stay lateral and symmetric
func _test_arc_offsets() -> void:
	var p0 := Vector3.ZERO
	var p3 := Vector3(100.0, 0.0, 0.0)
	var offsets := BuildMode.arc_offsets(p0, p3, 0.2)
	_check(offsets.size() == 2, "arc returns two control offsets")
	var ctrl_a := p0 + offsets[0]
	var ctrl_b := p3 + offsets[1]
	_check(absf(ctrl_a.z) > 1.0, "arc control A leaves the chord")
	_check(is_equal_approx(ctrl_a.z, ctrl_b.z), "arc is symmetric around the chord")
	var middle := RoadGeometry.bezier_point(p0, ctrl_a, ctrl_b, p3, 0.5)
	_check(absf(middle.z) > 1.0, "arc midpoint bulges away from the chord")
	_check(BuildMode.sample_curve(p0, ctrl_a, ctrl_b, p3, 8).size() == 9, "sample count follows the step count")


# @AI:BLOCK tags=test,preset,replace
# @AI:FN case: preset survives a dictionary round trip
func _test_preset_round_trip() -> void:
	var preset := RoadPreset.seeds()[0]
	var restored := RoadPreset.from_dict(preset.to_dict())
	_check(restored.id == preset.id, "preset id survives")
	_check(is_equal_approx(restored.width, preset.width), "preset width survives")
	_check(restored.lane_count() == preset.lane_count(), "preset lane count survives")
	_check(restored.summary() == preset.summary(), "preset summary survives")


# @AI:FN case: built-in cards exist and carry a category
func _test_preset_seeds() -> void:
	var seeds := RoadPreset.seeds()
	_check(seeds.size() >= 4, "at least four built-in presets")
	for preset in seeds:
		_check(not preset.id.is_empty(), "seed carries an id")
		_check(not preset.category.is_empty(), "seed carries a category")
		_check(preset.lane_count() > 0, "seed carries lanes")


# @AI:FN case: replacement swaps type and markings but never the curve
func _test_replace_keeps_curve() -> void:
	var graph := RoadGraph.new()
	var a := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(60.0, 0.0, 0.0))
	var edge_id := graph.add_edge(a, b)
	var ctrl_a := Vector3(18.0, 0.0, 9.0)
	var ctrl_b := Vector3(-18.0, 0.0, 9.0)
	graph.set_edge_curve(edge_id, ctrl_a, ctrl_b)
	graph.set_edge_tangents(edge_id, Vector3(1.0, 0.0, 0.0), Vector3(-1.0, 0.0, 0.0))
	var before := graph.edges[edge_id]
	var width_before := before.width
	var preset := RoadPreset.seeds()[0]
	var applied := RoadReplace.apply_many(graph, PackedInt32Array([edge_id]), preset, true)
	var after := graph.edges[edge_id]
	_check(applied == 1, "one road replaced")
	_check(after.ctrl_a.is_equal_approx(ctrl_a), "replacement keeps control A")
	_check(after.ctrl_b.is_equal_approx(ctrl_b), "replacement keeps control B")
	_check(after.tangent_start.is_equal_approx(Vector3(1.0, 0.0, 0.0)), "replacement keeps the start tangent")
	_check(after.manual_curve, "replacement keeps the manual curve flag")
	_check(is_equal_approx(after.width, width_before), "keep_width keeps the old width")
	_check(after.lane_group.lane_count() == preset.lane_count(), "replacement writes the preset lanes")


# @AI:FN case: box select catches roads by their drawn centreline
func _test_box_select() -> void:
	var graph := RoadGraph.new()
	var a := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(40.0, 0.0, 0.0))
	var curve_edge := graph.add_edge(a, b)
	var source := func(edge_id: int) -> CurveSample:
		if not graph.edges.has(edge_id):
			return null
		var edge: RoadEdge = graph.edges[edge_id]
		var curve := CurveSample.new()
		curve.a = edge.a
		curve.b = edge.b
		curve.points = PackedVector3Array([graph.nodes[edge.a], graph.nodes[edge.b]])
		curve.total = graph.nodes[edge.a].distance_to(graph.nodes[edge.b])
		return curve
	var hit := RoadReplace.edges_in_rect(graph, source, Rect2(Vector2(-5.0, -5.0), Vector2(20.0, 10.0)))
	_check(hit.has(curve_edge), "box catches the road inside it")
	var miss := RoadReplace.edges_in_rect(graph, source, Rect2(Vector2(200.0, 200.0), Vector2(10.0, 10.0)))
	_check(miss.is_empty(), "box far away catches nothing")
