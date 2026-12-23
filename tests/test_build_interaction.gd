extends Node

const MAIN_SCENE := preload("res://tests/editor_fixture.tscn")
var _editor: RoadBuilderInput
var _failures := 0


func _ready() -> void:
	_editor = MAIN_SCENE.instantiate()
	add_child(_editor)
	await get_tree().process_frame
	await get_tree().process_frame
	_editor._on_clear_requested()
	_editor._set_tool(RoadHUD.Tool.BUILD)

	_place(Vector3.ZERO)
	_test_segment_preview()
	_test_caption_size()
	_check(_editor.graph.nodes.is_empty(), "first click keeps the graph unchanged")
	_check(not _editor._history.can_undo(), "draft leaves undo empty")
	_editor._on_tool_changed(RoadHUD.Tool.BUILD)
	_check(_editor._has_build_draft(), "clicking the active build tool preserves the draft")
	_editor._cancel_step(true)
	_check(not _editor._has_build_draft(), "right click drops the first point")

	HudBuildBus.continuous_toggled.emit(true)
	_place(Vector3.ZERO)
	_send_key(KEY_0)
	_send_key(KEY_TAB)
	_send_key(KEY_9)
	_send_key(KEY_0)
	_send_key(KEY_ENTER)
	_check(_editor.graph.nodes.is_empty() and _editor._has_build_draft(), "invalid numeric placement preserves the uncommitted draft")
	_send_key(KEY_ESCAPE)
	_send_key(KEY_7)
	_send_key(KEY_ESCAPE)
	_check(_editor._has_build_draft() and _editor._dimensions.active == -1, "Escape clears the entered dimensions before the draft")
	for code in [KEY_5, KEY_0, KEY_TAB, KEY_9, KEY_0, KEY_TAB, KEY_3]:
		_send_key(code)
	_send_key(KEY_ENTER)
	_check(_editor.graph.edges.size() == 1, "typed dimensions place the first road")
	_check(_editor._chain_origin().is_equal_approx(Vector3(50.0, 0.0, 0.0)), "typed distance and bearing locate the endpoint")
	_check(is_equal_approx(_editor.graph.get_node_height(_editor._chain_anchor), 3.0), "typed height difference is saved")
	_test_dimension_corrections()

	_editor._on_build_mode_changed(BuildMode.Kind.ARC)
	_check(_editor._curve_points.size() == 1 and _editor._curve_points[0].is_equal_approx(Vector3(50.0, 0.0, 0.0)), "switching to arc keeps the endpoint")
	HudBuildBus.tangent_toggled.emit(true)
	_place(Vector3(71.0, 0.0, 19.0))
	_check(_editor._curve_points.size() == 2, "curve control point is staged")
	if _editor._curve_points.size() >= 2:
		_check(absf(_editor._curve_points[1].z) < 0.01, "tangent keeps the control point aligned")
	_editor._cancel_step(true)
	_check(_editor._curve_points.size() == 1, "right click removes only the last control point")
	_place(Vector3(80.0, 0.0, 0.0))
	_place(Vector3(100.0, 0.0, 50.0))
	_check(_editor.graph.edges.size() == 2 and _editor.graph.nodes.size() == 3, "second segment reuses the first endpoint")
	_editor._cancel_step(true)
	_check(not _editor._has_build_draft(), "right click ends an idle continuous chain")
	_editor._history_undo()
	_check(_editor.graph.edges.size() == 1, "one undo removes only the last segment")
	_editor._history_undo()
	_check(_editor.graph.nodes.is_empty(), "undoing both segments leaves no orphan nodes")
	_test_world_alignment()
	# 等清空路网的任务结束，避免把上一轮发布信号当作旋转道路已就绪。
	await _editor.builder.mesh_rebuilt
	await _test_rotated_start()
	await _test_curve_alignment()
	await _test_curve_interior_alignment()
	await _test_shared_start()
	await _test_selected_road_in_overlap()
	_test_alignment_priority()

	_test_build_elevation()
	_test_build_curve_elevation()
	await _test_curve_subdivision()
	_test_transition_elevation()
	await _test_rise_from_road_interior()
	_test_build_elevation_rejections()
	await _test_junction_capture_preview()
	await _test_crossing_near_ordinary_node()
	await _test_curve_ramp_approach()
	await _test_one_way_ramps()
	await _test_curve_ramp_pair()
	await _test_failed_connections_rollback()
	await _test_collision_and_capture()
	await _test_transition_marking_selection()
	print("build interaction: ALL PASS" if _failures == 0 else "build interaction: %d FAILURES" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)


func _test_transition_marking_selection() -> void:
	_editor._on_clear_requested()
	_editor._set_tool(RoadHUD.Tool.SELECT)
	var graph := _editor.graph
	var a := graph.add_node(Vector3(-60, 0, 0))
	var seam := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(60, 0, 0))
	var lanes := LaneGroup.new()
	lanes.replace_lanes([Lane.new(3.5, Lane.Kind.MOTOR, true), Lane.new(3.5, Lane.Kind.MOTOR, false)])
	var settings := RoadDefaults.new()
	settings.width = 12.0
	graph.add_edge(a, seam, settings, lanes)
	settings.width = 16.0
	graph.add_edge(seam, b, settings, lanes)
	await _editor.builder.mesh_rebuilt
	var fixtures := _editor.builder.get_transition_seams(seam)
	_check(fixtures.any(func(row: Dictionary) -> bool: return row["slot_a"] == RoadEdge.SLOT_CURB_RIGHT),
		"transition fixture exposes the right curb slot")
	var rows: Array[JunctionMarkingEntry] = []
	var capture := func(entries: Array) -> void: rows.assign(entries)
	HudJunctionBus.junction_markings_changed.connect(capture)
	_editor._select_click(Vector3.ZERO)
	HudJunctionBus.junction_markings_changed.disconnect(capture)
	var curb := false
	var divider := false
	for row in rows:
		var key := _editor._parse_transition_key(row.key)
		if key.size() != 5:
			continue
		if key[2] == RoadEdge.SLOT_CURB_RIGHT:
			curb = row.auto_spec == Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
		elif key[2] == 1:
			divider = row.auto_spec == Vector3i(RoadEdge.MarkingForm.DASH_4_6, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.SINGLE)
	_check(curb and divider, "selecting the transition resolves both the right curb and the opposing-lane divider")


func _test_segment_preview() -> void:
	var caption := _build_preview_caption(Vector3(250, 0, 0))
	_check(caption.contains("预计切分 3 段") and caption.contains("路宽") and caption.contains("起点标高"),
		"long preview reports planned subdivision and road dimensions")
	var readout := _editor.hud.get_node("HUDRoot/HUDStack/BuildReadout") as Control
	var step_text := (readout.get_node("Caption") as Label).text
	var metrics: Dictionary[String, String] = readout.get("_metrics")
	_check(step_text.contains("预计切分 3 段") and not step_text.contains("起点标高")
		and not step_text.contains("长度") and not step_text.contains("路宽") and not step_text.contains("坡度"),
		"the step caption keeps the split count while engineering measurements have their own labels")
	_check(metrics.size() >= 4, "the preview separates measurements into at least four labels")
	var strips := _editor._preview_segments
	_check(strips.size() == 3 and not _editor._preview.visible, "only the three colored strips are visible")
	if strips.size() == 3:
		for i in 3:
			_check(strips[i].visible and is_equal_approx(strips[i].basis.z.length(), 250.0 / 3.0), "each strip spans one planned edge")
			if i > 0:
				var previous := strips[i - 1].material_override as ShaderMaterial
				var current := strips[i].material_override as ShaderMaterial
				_check(previous.get_shader_parameter(&"base_color") != current.get_shader_parameter(&"base_color"),
					"adjacent planned edges have distinct colors")
	caption = _build_preview_caption(Vector3(35, 0, 0))
	_check(not caption.contains("预计切分") and _editor._preview.visible, "short preview restores the single strip")
	for strip in strips:
		_check(not strip.visible, "shortening the preview retires all unused strips")
	_editor.call(&"_refresh_build_ghost", PointHit.miss())
	_check(not _editor._preview.visible and not readout.visible,
		"leaving the ground clears the preview and annotations")
	var hidden_metrics: Dictionary[String, String] = readout.get("_metrics")
	_check(hidden_metrics.is_empty(), "hiding the preview clears the previous engineering measurements")


func _test_caption_size() -> void:
	var readout := preload("res://scenes/hud/build_readout.tscn").instantiate() as Control
	readout.set_anchors_preset(Control.PRESET_TOP_LEFT)
	add_child(readout)
	readout.size = Vector2(1280, 720)
	var label := readout.get_node("Caption") as Label
	var prompt := "直线 · 选择终点 · 数字方位 · 数字距离\n距离 m 42   【方位 ° 90】   高差 m —\nTab 切换   Del 清本栏   Enter 落点   Esc 退出输入"
	for caption in [prompt, "选择起点", prompt]:
		readout.call(&"display", caption, Color.WHITE, Vector2(800, 400), PackedVector2Array())
		_check(is_equal_approx(label.size.y, label.get_minimum_size().y) and label.size.y < readout.size.y / 3,
			"first and resized prompts measure wrapping at the current width")
	readout.free()


func _test_collision_and_capture() -> void:
	_editor._on_clear_requested()
	var graph := _editor.graph
	var hub := graph.add_node(Vector3.ZERO)
	for direction: Vector3 in [Vector3.LEFT, Vector3.FORWARD, Vector3.BACK]:
		graph.add_edge(hub, graph.add_node(direction * 100.0))
	var jid := graph.explode_junction_node(hub)
	await _editor.builder.mesh_rebuilt
	var areas := _editor.get_node("%RoadAreaBuilder") as RoadAreaBuilder
	var toggle := _editor.hud.find_child("RelaxedBuild", true, false) as CheckButton
	areas.rebuild_areas()
	_check(not toggle.button_pressed and areas._bodies.size() == 3, "road collisions start enabled")
	var short_dir := Vector3.RIGHT * 16.0
	_check(not _editor._topology.junction_try_capture(Vector3.ZERO, jid, short_dir, 7.0, false).ok, "strict mode rejects a short approach")
	toggle.button_pressed = true
	await get_tree().process_frame
	_check(areas.get_child_count() == 0, "no collision removes both bodies and areas")
	var approach := Vector3(sin(deg_to_rad(20.0)), 0.0, cos(deg_to_rad(20.0)))
	for dir: Vector3 in [Vector3.RIGHT, approach]:
		var result := _editor._topology.junction_try_capture(Vector3.ZERO, jid, dir * 100.0, 7.0, false)
		_check(result.ok, "a long leg can separate beyond a standard junction mouth")
	var short_leg := _editor._topology.junction_try_capture(Vector3.ZERO, jid, short_dir, 7.0, false)
	_check(short_leg.ok and graph.relaxed_build, "relaxed mode accepts a short approach")
	var inside := _editor._topology.junction_try_capture(Vector3.ZERO, jid, Vector3.RIGHT * 5.0, 7.0, false)
	_check(inside.ok and inside.point == Vector3.ZERO, "relaxed mode keeps a short endpoint before the usual seam")
	var asphalt := SurfaceBuilder.new()
	var parts := {MeshContext.LAYER_ASPHALT: asphalt}
	_check(MeshDispatch.structural_surface_error("test", parts, true).is_empty(), "relaxed mode skips missing surface checks")
	asphalt.add_tri(Vector3.ZERO, Vector3.RIGHT, Vector3.RIGHT, Vector3.UP)
	_check(MeshDispatch.structural_surface_error("test", parts, true).is_empty(), "relaxed mode skips degenerate surface checks")
	for i in 2:
		asphalt.add_tri(Vector3.ZERO, Vector3.RIGHT, Vector3.BACK, Vector3.UP)
	_check(MeshDispatch.structural_surface_error("test", parts, graph.relaxed_build).is_empty(), "relaxed mode permits overlapping triangles")
	_editor._reset_build_draft()
	var minimum := JunctionConfig.min_hull_area
	JunctionConfig.min_hull_area = 1.0e6
	_place(approach * 100.0)
	_place(Vector3.ZERO)
	var added := graph.edges.size() == 4 and graph.junction_group(jid).member_count() == 4
	_check(added, "relaxed mode commits a junction beyond the strict mesh limits")
	if added:
		await _editor.builder.mesh_rebuilt
		var rep := graph.junction_group(jid).rep
		var panel: SurfaceBuilder = _editor.builder.parts.node_parts.get(rep, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
		_check(panel != null and not panel.is_empty(), "relaxed mode publishes the panel beyond the strict minimum area")
	JunctionConfig.min_hull_area = minimum
	areas.rebuild_areas()
	_check(areas.get_child_count() == 0, "new roads stay collision free")
	toggle.button_pressed = false
	areas.rebuild_areas()
	_check(not graph.relaxed_build and not MeshDispatch.structural_surface_error("test", parts, graph.relaxed_build).is_empty(), "strict validation returns when disabled")
	_check(areas._areas.size() == 4 and areas._bodies.size() == 4, "collision restoration includes new roads")


func _test_world_alignment() -> void:
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	var collinear := _editor.hud.find_child("ChkCollinear", true, false) as CheckButton
	var perpendicular := _editor.hud.find_child("ChkPerpendicular", true, false) as CheckButton
	_check(collinear.text == "共线对齐" and perpendicular.text == "垂直对齐", "build bar names both alignments from the baseline")
	collinear.button_pressed = true
	_place(Vector3.ZERO)
	_place(Vector3(35.0, 0.0, -50.0))
	_check(_editor._chain_origin().is_equal_approx(Vector3(0.0, 0.0, -50.0)), "collinear alignment follows world Z backwards on empty ground")
	perpendicular.button_pressed = true
	_check(not collinear.button_pressed, "enabling perpendicular alignment switches off collinear alignment")
	_editor._cancel_step(true)
	_place(Vector3(100.0, 0.0, 100.0))
	_place(Vector3(55.0, 0.0, 140.0))
	_check(_editor._chain_origin().is_equal_approx(Vector3(55.0, 0.0, 100.0)), "perpendicular alignment follows world X backwards on empty ground")
	perpendicular.button_pressed = false
	_editor._cancel_step(true)
	_editor._on_clear_requested()


func _test_rotated_start() -> void:
	HudBuildBus.build_height_changed.emit(false, 0.0)
	HudBuildBus.build_height_changed.emit(true, 0.0)
	var from := _editor.graph.add_node(Vector3(-70.0, 0.0, -70.0))
	var anchor := _editor.graph.add_node(Vector3.ZERO)
	_editor.graph.add_edge(from, anchor)
	await _editor.builder.mesh_rebuilt
	var camera := _editor.camera_rig.get_camera()
	var original_position := camera.global_position
	_place(Vector3.ZERO)
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, true)
	var cursor := Vector3(70.0, 0.0, 30.0)
	var forward := Vector3(50.0, 0.0, 50.0)
	_check(_straight_preview_end(cursor).is_equal_approx(forward), "collinear preview follows a rotated existing road forwards")
	_check(_straight_preview_end(-cursor).is_equal_approx(-forward), "collinear preview follows a rotated existing road backwards")
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.PERPENDICULAR, true)
	var side := Vector3(20.0, 0.0, -20.0)
	_check(_straight_preview_end(cursor).is_equal_approx(side), "perpendicular preview follows the rotated road's normal")
	_check(_straight_preview_end(-cursor).is_equal_approx(-side), "perpendicular preview follows the opposite normal")
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, true)
	camera.global_position += Vector3(9.0, 0.0, 12.0)
	_check(_straight_preview_end(cursor).is_equal_approx(forward), "moving the camera preserves the staged construction baseline")
	_place(cursor)
	_check(_editor._chain_origin().is_equal_approx(forward), "mouse placement commits the rotated preview endpoint")
	camera.global_position = original_position
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, false)
	_editor._cancel_step(true)
	_editor._on_clear_requested()


func _straight_preview_end(point: Vector3) -> Vector3:
	_editor.call(&"_refresh_build_ghost", PointHit.hit(point))
	return _strip_end(_editor._preview)


func _test_shared_start() -> void:
	var anchor := _editor.graph.add_node(Vector3.ZERO)
	var south := _editor.graph.add_node(Vector3(-60.0, 0.0, -60.0))
	var north := _editor.graph.add_node(Vector3(-60.0, 0.0, 60.0))
	var first := _editor.graph.add_edge(south, anchor)
	var selected := _editor.graph.add_edge(north, anchor)
	_editor.graph.set_edge_curve(first, Vector3(20.0, 0.0, 20.0), Vector3(-20.0, 0.0, -20.0))
	_editor.graph.set_edge_curve(selected, Vector3(20.0, 0.0, -20.0), Vector3(-20.0, 0.0, 20.0))
	await _editor.builder.mesh_rebuilt
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, true)
	var cursor := Vector3(70.0, 0.0, -30.0)
	_place(Vector3.ZERO)
	_check(_straight_preview_end(cursor).is_equal_approx(Vector3(0.0, 0.0, -30.0)), "a shared start with conflicting tangents falls back to world Z")
	_editor._cancel_step(true)
	_editor._selected_edge = selected
	_place(Vector3.ZERO)
	_check(_straight_preview_end(cursor).is_equal_approx(Vector3(50.0, 0.0, -50.0)), "the road selected at a shared start supplies the baseline")
	_editor._cancel_step(true)
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, false)
	_editor._on_clear_requested()


func _test_curve_alignment() -> void:
	var from := _editor.graph.add_node(Vector3(-80.0, 0.0, 0.0))
	var anchor := _editor.graph.add_node(Vector3.ZERO)
	var edge := _editor.graph.add_edge(from, anchor)
	_editor.graph.set_edge_curve(edge, Vector3(30.0, 0.0, 0.0), Vector3(-20.0, 0.0, -20.0))
	await _editor.builder.mesh_rebuilt
	_editor._on_build_mode_changed(BuildMode.Kind.ARC)
	HudBuildBus.tangent_toggled.emit(false)
	_place(Vector3.ZERO)
	_place(Vector3(30.0, 0.0, -30.0))
	var cursor := Vector3(70.0, 0.0, 30.0)
	var endpoint := Vector3(50.0, 0.0, 50.0)
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, true)
	_check(_curve_preview_end(cursor).is_equal_approx(endpoint), "curve endpoint follows the existing road's tangent through the draft start")
	_check(_curve_preview_end(-cursor).is_equal_approx(-endpoint), "curve endpoint can follow the tangent backwards")
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.PERPENDICULAR, true)
	var side := Vector3(20.0, 0.0, -20.0)
	_check(_curve_preview_end(cursor).is_equal_approx(side), "curve endpoint can follow the existing road's perpendicular")
	_check(_curve_preview_end(-cursor).is_equal_approx(-side), "curve endpoint can follow the opposite perpendicular")
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, true)
	_place(cursor)
	_check(_editor._chain_origin().is_equal_approx(endpoint), "the curve commits its aligned preview endpoint")
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	var next_cursor := Vector3(50.0, 0.0, 135.0)
	var next_endpoint := Vector3(70.0, 0.0, 130.0)
	_check(_straight_preview_end(next_cursor).is_equal_approx(next_endpoint), "continuous placement uses the previous curve's end tangent")
	_place(next_cursor)
	_check(_editor._chain_origin().is_equal_approx(next_endpoint), "the next road commits the continuation preview endpoint")
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, false)
	_editor._cancel_step(true)
	_editor._on_clear_requested()


func _curve_preview_end(point: Vector3) -> Vector3:
	_editor.call(&"_refresh_build_ghost", PointHit.hit(point))
	for i in range(_editor._preview_segments.size() - 1, -1, -1):
		var strip := _editor._preview_segments[i]
		if strip.visible:
			return _strip_end(strip)
	return Vector3.INF


func _test_curve_interior_alignment() -> void:
	var from := _editor.graph.add_node(Vector3(-80.0, 0.0, 0.0))
	var to := _editor.graph.add_node(Vector3.ZERO)
	var edge := _editor.graph.add_edge(from, to)
	_editor.graph.set_edge_curve(edge, Vector3(20.0, 0.0, 60.0), Vector3(-20.0, 0.0, 20.0))
	await _editor.builder.mesh_rebuilt
	_place(Vector3(-40.0, 0.0, 30.0))
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, true)
	var endpoint := _straight_preview_end(Vector3(20.0, 0.0, 30.0))
	_check(endpoint.is_equal_approx(Vector3(14.0, 0.0, 12.0)), "a start inside a curve uses the local Bezier derivative, got %s" % endpoint)
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, false)
	_editor._cancel_step(true)
	_editor._on_clear_requested()


func _test_selected_road_in_overlap() -> void:
	var graph := _editor.graph
	var east_west := graph.add_edge(graph.add_node(Vector3(-70.0, 0.0, 0.0)), graph.add_node(Vector3(70.0, 0.0, 0.0)))
	graph.add_edge(graph.add_node(Vector3(0.0, 0.0, -70.0)), graph.add_node(Vector3(0.0, 0.0, 70.0)))
	await _editor.builder.mesh_rebuilt
	_editor._selected_edge = east_west
	_place(Vector3(1.0, 0.0, 4.0))
	_check(_editor._chain_pending_edge == east_west and _editor._chain_origin().distance_to(Vector3(1.0, 0.0, 0.0)) < 0.01,
		"overlapping roads use the same selected edge for the alignment and the pending split")
	_editor._cancel_step(true)
	_editor._on_clear_requested()


func _test_alignment_priority() -> void:
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, true)
	_place(Vector3.ZERO)
	var cursor := Vector3(30.0, 0.0, 40.0)
	var caption := _editor.hud.get_node("HUDRoot/HUDStack/BuildReadout/Caption") as Label
	_shift(true)
	_check(_straight_preview_end(cursor).is_equal_approx(Vector3(0.0, 0.0, 40.0)), "Shift leaves the selected alignment in effect")
	_check(caption.text.contains("共线对齐") and not caption.text.contains("Shift"), "the readout reports the applied alignment while Shift is held")
	_shift(false)
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.FIXED_DISTANCE, true)
	HudBuildBus.build_constraint_value_changed.emit(BuildConstraint.Kind.FIXED_DISTANCE, 50.0)
	_check(_straight_preview_end(cursor).is_equal_approx(Vector3(0.0, 0.0, 50.0)), "fixed distance combines with the selected alignment")
	for code in [KEY_3, KEY_0]:
		_send_key(code)
	_check(_straight_preview_end(cursor).is_equal_approx(Vector3(0.0, 0.0, 30.0)), "entered distance overrides fixed distance")
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.FIXED_ANGLE, true)
	HudBuildBus.build_constraint_value_changed.emit(BuildConstraint.Kind.FIXED_ANGLE, 90.0)
	_check(_straight_preview_end(cursor).is_equal_approx(Vector3(30.0, 0.0, 0.0)), "fixed bearing overrides alignment and keeps the entered distance")
	for code in [KEY_TAB, KEY_1, KEY_8, KEY_0]:
		_send_key(code)
	var endpoint := Vector3(0.0, 0.0, -30.0)
	_check(_straight_preview_end(cursor).is_equal_approx(endpoint), "entered bearing overrides fixed bearing")
	_check(caption.text.contains("数字方位") and caption.text.contains("数字距离"), "the readout reports the applied numeric values")
	_send_key(KEY_ENTER)
	_check(_editor._chain_origin().is_equal_approx(endpoint), "Enter commits the numeric preview endpoint")
	_editor._cancel_step(true)
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.FIXED_ANGLE, false)
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.FIXED_DISTANCE, false)
	_place(Vector3(100.0, 0.0, 100.0))
	for code in [KEY_0, KEY_BACKSPACE, KEY_TAB, KEY_1, KEY_8, KEY_0]:
		_send_key(code)
	_check(_straight_preview_end(Vector3(130.0, 0.0, 140.0)).is_equal_approx(Vector3(100.0, 0.0, 50.0)), "an entered bearing keeps the free length while overriding alignment")
	HudBuildBus.build_constraint_toggled.emit(BuildConstraint.Kind.COLLINEAR, false)
	_editor._cancel_step(true)
	_editor._on_clear_requested()


func _shift(pressed: bool) -> void:
	var event := InputEventKey.new()
	event.pressed = pressed
	event.keycode = KEY_SHIFT
	Input.parse_input_event(event)
	Input.flush_buffered_events()


func _strip_end(strip: MeshInstance3D) -> Vector3:
	if not strip.visible:
		return Vector3.INF
	var endpoint := strip.position + strip.basis.z * 0.5
	return Vector3(endpoint.x, 0.0, endpoint.z)


func _place(point: Vector3) -> void:
	_editor._begin_edit()
	_editor._confirm_build(point)
	_editor._end_edit("mouse")


func _send_key(code: Key, ctrl := false, shift := false) -> void:
	var event := InputEventKey.new()
	event.pressed = true
	event.keycode = code
	event.ctrl_pressed = ctrl
	event.shift_pressed = shift
	get_viewport().push_input(event, true)


func _test_dimension_corrections() -> void:
	if _editor.graph.edges.is_empty():
		return
	var dimensions := _editor._dimensions
	var previous_selection := _editor._selected_edge
	var selected: int = _editor.graph.edges.keys()[0]
	_editor._selected_edge = selected
	for code in [KEY_3, KEY_5, KEY_TAB, KEY_9, KEY_0, KEY_TAB, KEY_MINUS, KEY_2]:
		_send_key(code)
	_send_key(KEY_ENTER, true)
	_check(_editor.graph.edges.size() == 1 and dimensions.is_position_fixed(), "Ctrl+Enter cannot accidentally place a segment")
	_send_key(KEY_TAB, false, true)
	_send_key(KEY_DELETE)
	_check(dimensions.fields == PackedStringArray(["35", "", "-2"]), "Delete clears only the active dimension")
	_check(_editor.graph.edges.has(selected), "Delete leaves the selected road intact during dimension entry")
	_send_key(KEY_BACKSPACE)
	_check(dimensions.active == 0 and dimensions.entered_distance() == 35.0, "Backspace in an empty field revisits the previous field without erasing it")
	_send_key(KEY_BACKSPACE, true)
	_check(dimensions.fields == PackedStringArray(["", "", "-2"]), "Ctrl+Backspace clears one dimension")
	for code in [KEY_KP_2, KEY_KP_0, KEY_TAB, KEY_9, KEY_0, KEY_TAB, KEY_BACKSPACE]:
		_send_key(code)
	var text := TextEdit.new()
	add_child(text)
	text.grab_focus()
	_send_key(KEY_ESCAPE)
	_check(dimensions.fields == PackedStringArray(["20", "90", "-"]), "text input retains Escape while dimensions are active")
	text.free()
	HudBuildBus.relaxed_build_toggled.emit(true)
	_send_key(KEY_KP_ENTER)
	_check(_editor.graph.edges.size() == 1 and dimensions.active == 2, "incomplete entry preserves the draft even with relaxed geometry checks")
	HudBuildBus.relaxed_build_toggled.emit(false)
	_send_key(KEY_ESCAPE)
	_editor._selected_edge = previous_selection


func _test_build_elevation() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	HudBuildBus.tangent_toggled.emit(false)
	HudBuildBus.continuous_toggled.emit(true)
	HudBuildBus.build_height_changed.emit(false, 5.0)
	HudBuildBus.build_height_changed.emit(true, 18.0)
	var graph := _editor.graph
	var start := graph.add_node(Vector3.ZERO, 7.0)
	var lower := graph.add_node(Vector3(41.0, 0.0, 0.0), 13.0)
	var upper := graph.add_node(Vector3(41.0, 0.0, 0.0), 35.0)
	_click_build_elevation(Vector3(0.0, 5.0, 0.0))
	for code in [KEY_4, KEY_0, KEY_TAB, KEY_9, KEY_0, KEY_TAB, KEY_5]:
		_send_key(code)
	var text := _build_preview_caption(Vector3(40.0, 12.0, 0.0))
	_check(text.contains("长度 41.00 m") and text.contains("终点标高 13.00 m"),
		"preview reports the snapped endpoint and distance on the aimed deck")
	_check(text.contains("高差 +6.00 m") and text.contains("平均坡度 +14.63%"),
		"preview uses both snapped elevations for rise and grade")
	_check(text.contains("距离 +1.00 m") and text.contains("标高 +1.00 m"),
		"the readout identifies how the snap changed the entered dimensions")
	_click_build_elevation(Vector3(40.0, 12.0, 0.0))
	_check(graph.edge_between(start, lower) >= 0 and graph.degree(upper) == 0,
		"mouse commits the previewed endpoint and leaves the distant deck separate")
	_check(graph.get_node_height(start) == 7.0 and graph.get_node_height(lower) == 13.0,
		"a snapped start and endpoint retain their existing elevations")
	for code in [KEY_5, KEY_0, KEY_TAB, KEY_9, KEY_0, KEY_TAB, KEY_MINUS, KEY_4]:
		_send_key(code)
	text = _build_preview_caption(Vector3(91.0, 9.0, 0.0))
	_check(text.contains("终点标高 9.00 m") and text.contains("高差 -4.00 m")
		and text.contains("平均坡度 -8.00%"), "a continuous segment measures negative rise from the snapped elevation")
	_send_key(KEY_ENTER)
	var descending := graph.nearest_node(Vector3(91.0, 0.0, 0.0), 0.02)
	_check(descending >= 0 and graph.edge_between(lower, descending) >= 0
		and graph.get_node_height(descending) == 9.0, "Enter lands the previewed negative-rise segment")
	text = _build_preview_caption(Vector3(131.0, 18.0, 0.0))
	_check(text.contains("终点标高 18.00 m") and text.contains("高差 +9.00 m"),
		"the next segment uses the configured absolute endpoint elevation")
	_click_build_elevation(Vector3(131.0, 18.0, 0.0))
	var absolute := graph.nearest_node(Vector3(131.0, 0.0, 0.0), 0.02)
	_check(absolute >= 0 and graph.edge_between(descending, absolute) >= 0
		and graph.get_node_height(absolute) == 18.0, "mouse commits the configured absolute endpoint elevation")


func _test_build_curve_elevation() -> void:
	for mode: int in [BuildMode.Kind.ARC, BuildMode.Kind.COMPLEX]:
		_editor._on_clear_requested()
		_editor._on_build_mode_changed(mode)
		HudBuildBus.continuous_toggled.emit(false)
		HudBuildBus.build_height_changed.emit(false, 8.0)
		HudBuildBus.build_height_changed.emit(true, 22.0)
		_click_build_elevation(Vector3(0.0, 8.0, 0.0))
		for code in [KEY_1, KEY_BACKSPACE, KEY_TAB, KEY_TAB]:
			_send_key(code)
		var height := 14.0
		if mode == BuildMode.Kind.ARC:
			_send_key(KEY_6)
		else:
			_send_key(KEY_MINUS)
			_send_key(KEY_5)
			height = 3.0
		_click_build_elevation(Vector3(30.0, 22.0, 25.0))
		if mode == BuildMode.Kind.COMPLEX:
			_click_build_elevation(Vector3(55.0, 22.0, -22.0))
		var graph := _editor.graph
		_check(graph.nodes.is_empty() and not _editor._history.can_undo(), "curve controls create no graph or history changes")
		var destination := Vector3(80.0, height, 0.0)
		var caption := _build_preview_caption(destination)
		_check(caption.contains("最小平曲线半径") and caption.contains("累计转角") and not caption.contains("预计切分"),
			"curve samples inform curvature without counting as road edges")
		_check(caption.contains("终点标高 %.2f m" % height), "the curve endpoint preview retains the entered rise")
		_click_build_elevation(destination)
		var end := graph.nearest_node(Vector3(80.0, 0.0, 0.0), 0.02)
		_check(graph.edges.size() == 1 and end >= 0 and graph.get_node_height(end) == height,
			"a staged curve commits the previewed horizontal endpoint and elevation")
		_click_build_elevation(Vector3(-60.0, 8.0, 0.0))
		for code in [KEY_1, KEY_BACKSPACE, KEY_TAB, KEY_TAB, KEY_7, KEY_ESCAPE, KEY_ESCAPE]:
			_send_key(code)
		_check(graph.edges.size() == 1 and not _editor._has_build_draft(), "cancel leaves the committed curve untouched")
		_click_build_elevation(Vector3(-60.0, 8.0, 0.0))
		_click_build_elevation(Vector3(-80.0, 22.0, 25.0))
		if mode == BuildMode.Kind.COMPLEX:
			_click_build_elevation(Vector3(-100.0, 22.0, 20.0))
		caption = _build_preview_caption(Vector3(-120.0, 22.0, 0.0))
		_check(caption.contains("终点标高 22.00 m"), "curve confirmation and cancellation preserve the absolute height setting")


func _test_curve_subdivision() -> void:
	for mode in [BuildMode.Kind.ARC, BuildMode.Kind.COMPLEX]:
		_editor._on_clear_requested()
		_editor._on_build_mode_changed(mode)
		var with_crossing: bool = mode == BuildMode.Kind.ARC
		_editor.auto_junction = with_crossing
		HudBuildBus.tangent_toggled.emit(false)
		HudBuildBus.continuous_toggled.emit(false)
		HudBuildBus.build_height_changed.emit(false, 0.0)
		HudBuildBus.build_height_changed.emit(true, 0.0)
		var graph := _editor.graph
		if with_crossing:
			var north := graph.add_node(Vector3(-95.0, 0.0, -73.0))
			var south := graph.add_node(Vector3(-95.0, 0.0, 81.0))
			graph.add_edge(north, south)
			await _editor.builder.mesh_rebuilt
		if not with_crossing:
			_editor._road_template = RoadEdge.new()
			_editor._road_template.lane_group = LaneGroup.make_default()
			_editor._road_template.marking_colors[1] = 2
			_editor._road_template.bike_setback_left = 3.0
		var start := Vector3(-130.0, 0.0, 0.0)
		var end := Vector3(141.0, 0.0, 0.0)
		_place(start)
		_place(Vector3(-47.0, 0.0, 64.0))
		if mode == BuildMode.Kind.COMPLEX:
			_place(Vector3(66.0, 0.0, -64.0))
		var count := 4 if with_crossing else 3
		var caption := _build_preview_caption(end)
		_check(caption.contains("预计切分 %d 段" % count), "curve preview reports length subdivisions within each junction interval")
		_check(graph.edges.size() == (1 if with_crossing else 0), "curve subdivision preview leaves the graph untouched")
		_place(end)
		var road_count := 0
		var lengths: Array[float] = []
		for edge: RoadEdge in graph.edges.values():
			if not edge.manual_curve:
				continue
			road_count += 1
			if not with_crossing:
				_check(edge.marking_colors.get(1) == 2 and edge.bike_setback_left == 3.0,
					"subdivision keeps markings and bicycle setbacks from the road template")
			var a: Vector3 = graph.nodes[edge.a]
			var b: Vector3 = graph.nodes[edge.b]
			var points := BuildMode.sample_curve(a, a + edge.ctrl_a, b + edge.ctrl_b, b)
			var length := BuildPreview.horizontal_length(points)
			_check(length <= ChainBuilder.AUTO_SEGMENT_LENGTH + 0.1, "committed curve arm stays within the length limit")
			if not with_crossing or a.x >= -95.1:
				lengths.append(length)
		_check(road_count == count, "committed cubic pieces match the preview")
		_check(lengths.size() == 3 and lengths.max() - lengths.min() < 0.5, "each long interval is divided into equal arc lengths")
		_check(not with_crossing or graph.junctions.size() == 1, "length subdivisions create no extra junctions")
		var selected: RoadEdge = graph.edges.get(_editor._selected_edge)
		_check(selected != null and graph.nodes[selected.b].is_equal_approx(end), "selection follows the final subdivided edge")
	_editor.auto_junction = true


func _test_transition_elevation() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.TRANSITION)
	HudBuildBus.build_height_changed.emit(false, 33.0)
	HudBuildBus.build_height_changed.emit(true, 60.0)
	var graph := _editor.graph
	var from := graph.add_node(Vector3.ZERO, 8.0)
	var to := graph.add_node(Vector3(80.0, 0.0, 0.0), 14.0)
	var lead := graph.add_node(Vector3(-60.0, 0.0, 0.0), 8.0)
	var exit := graph.add_node(Vector3(140.0, 0.0, 0.0), 14.0)
	graph.add_edge(lead, from)
	graph.add_edge(to, exit)
	_click_build_elevation(Vector3(0.0, 8.0, 0.0))
	_check(_build_preview_caption(Vector3(0.0, 8.0, 0.0)).contains("起点与终点重合"),
		"transition preview rejects the first endpoint as a second pick")
	_check(_build_preview_caption(Vector3(-60.0, 8.0, 0.0)).contains("端点之间已有道路"),
		"transition preview rejects two endpoints already connected by a road")
	_click_build_elevation(Vector3(-60.0, 8.0, 0.0))
	_check(_editor._has_build_draft() and graph.edges.size() == 2 and not _editor._history.can_undo(),
		"duplicate transition confirmation preserves the first endpoint and leaves history empty")
	var caption := _build_preview_caption(Vector3(80.0, 14.0, 0.0))
	_check(caption.contains("终点标高 14.00 m") and caption.contains("高差 +6.00 m"),
		"a transition previews the selected road elevations regardless of build bar settings")
	_click_build_elevation(Vector3(80.0, 14.0, 0.0))
	_check(graph.edge_between(from, to) >= 0 and graph.get_node_height(from) == 8.0
		and graph.get_node_height(to) == 14.0, "a transition connects the previewed road endpoints at their existing elevations")


func _test_rise_from_road_interior() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	HudBuildBus.build_height_changed.emit(false, 9.0)
	HudBuildBus.build_height_changed.emit(true, 22.0)
	var graph := _editor.graph
	var near := graph.add_node(Vector3(0.0, 0.0, -60.0), 10.0)
	var far := graph.add_node(Vector3(0.0, 0.0, 60.0), 10.0)
	var source := graph.add_edge(near, far)
	for frame in 16:
		await get_tree().process_frame
	_click_build_elevation(Vector3(1.0, 9.0, 0.0))
	_check(graph.edges.has(source) and graph.nodes.size() == 2, "picking a road interior defers splitting until confirmation")
	for code in [KEY_5, KEY_5, KEY_TAB, KEY_9, KEY_0, KEY_TAB, KEY_6]:
		_send_key(code)
	var caption := _build_preview_caption(Vector3(55.0, 16.0, 0.0))
	_check(caption.contains("终点标高 16.00 m") and caption.contains("高差 +6.00 m"),
		"rise at a pending road split uses the existing deck elevation")
	_send_key(KEY_ENTER)
	var end := graph.nearest_node(Vector3(55.0, 0.0, 0.0), 0.02)
	_check(end >= 0 and graph.get_node_height(end) == 16.0 and graph.degree(end) == 1,
		"a rise from a road interior commits the previewed endpoint and preserves the existing deck")
	await _editor.builder.mesh_rebuilt
	HudBuildBus.build_height_changed.emit(false, 4.0)
	HudBuildBus.build_height_changed.emit(true, 9.0)
	_click_build_elevation(Vector3(55.0, 4.0, 35.0))
	caption = _build_preview_caption(Vector3(1.0, 9.0, 35.0))
	_check(caption.contains("长度 55.00 m") and caption.contains("终点标高 10.00 m")
		and caption.contains("高差 +6.00 m"), "preview resolves an eligible endpoint onto the road interior and deck")
	_click_build_elevation(Vector3(1.0, 9.0, 35.0))
	var split := graph.nearest_node(Vector3(0.0, 0.0, 35.0), 0.02)
	_check(split >= 0 and graph.get_node_height(split) == 10.0, "mouse matches the previewed centerline split and elevation")


func _test_build_elevation_rejections() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	HudBuildBus.build_height_changed.emit(false, 8.0)
	HudBuildBus.build_height_changed.emit(true, 16.0)
	_click_build_elevation(Vector3(0.0, 8.0, 0.0))
	for code in [KEY_4, KEY_0, KEY_TAB, KEY_9, KEY_0, KEY_TAB, KEY_3, KEY_0, KEY_0]:
		_send_key(code)
	var caption := _build_preview_caption(Vector3(40.0, 8.0, 0.0))
	_check(caption.contains("终点标高范围"), "an out-of-range endpoint shows why it cannot be committed")
	_send_key(KEY_ENTER)
	_check(_editor.graph.nodes.is_empty() and _editor._has_build_draft() and not _editor._history.can_undo(),
		"out-of-range confirmation preserves the editable draft and creates no undo entry")
	_send_key(KEY_ESCAPE)
	caption = _build_preview_caption(Vector3(0.0, 16.0, 0.0))
	_check(caption.contains("起点与终点重合"), "an elevation change at zero horizontal distance shows the rejection reason")
	_click_build_elevation(Vector3(0.0, 16.0, 0.0))
	_check(_editor.graph.nodes.is_empty() and _editor._has_build_draft() and not _editor._history.can_undo(),
		"mouse rejects a zero-length road and preserves the staged start")
	_click_build_elevation(Vector3(40.0, 16.0, 0.0))
	_check(_editor.graph.edges.size() == 1, "correcting an invalid road can commit the existing draft")


func _click_build_elevation(point: Vector3) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = _editor.camera_rig.get_camera().unproject_position(point)
	event.pressed = true
	_editor._unhandled_input(event)
	event.pressed = false
	_editor._unhandled_input(event)


func _build_preview_caption(point: Vector3) -> String:
	_editor.call(&"_refresh_build_ghost", PointHit.hit(point))
	var readout := _editor.hud.get_node("HUDRoot/HUDStack/BuildReadout")
	var messages := PackedStringArray([(readout.get_node("Caption") as Label).text])
	var metrics: Dictionary[String, String] = readout.get("_metrics")
	for line: String in metrics.values():
		messages.append(line)
	return "\n".join(messages)


func _test_junction_capture_preview() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	HudBuildBus.continuous_toggled.emit(false)
	HudBuildBus.build_height_changed.emit(false, 7.0)
	HudBuildBus.build_height_changed.emit(true, 11.0)
	var graph := _editor.graph
	var middle := graph.add_node(Vector3.ZERO, 10.0)
	for point: Vector3 in [Vector3(0.0, 0.0, 80.0), Vector3(0.0, 0.0, -80.0), Vector3(-80.0, 0.0, 80.0)]:
		var tip := graph.add_node(point, 10.0)
		var edge := graph.add_edge(middle, tip)
		graph.set_edge_param(edge, RoadEdge.Param.WIDTH, 28.0)
	var junction := graph.explode_junction_node(middle)
	await _editor.builder.mesh_rebuilt
	var start := Vector3(60.0, 7.0, 0.0)
	var end := Vector3(0.0, 11.0, 0.0)
	HudBuildBus.build_height_changed.emit(false, 11.0)
	HudBuildBus.build_height_changed.emit(true, 7.0)
	_click_build_elevation(end)
	var start_caption := _build_preview_caption(start)
	_check(start_caption.contains("长度 46.00 m") and start_caption.contains("高差 -3.00 m"),
		"starting from a junction previews the departing member at the same boundary")
	_click_build_elevation(start)
	var departing := graph.nearest_node(Vector3(14.0, 0.0, 0.0), 0.02)
	_check(departing >= 0 and graph.junction_of(departing) == junction and graph.get_node_height(departing) == 10.0,
		"the junction departure commits on the previewed boundary and representative elevation")
	_editor._history_undo()
	await _editor.builder.mesh_rebuilt

	HudBuildBus.build_height_changed.emit(false, 7.0)
	HudBuildBus.build_height_changed.emit(true, 11.0)
	_click_build_elevation(start)
	var caption := _build_preview_caption(end)
	_check(caption.contains("长度 46.00 m") and caption.contains("终点标高 10.00 m"),
		"capture preview uses the junction boundary and representative elevation")
	_click_build_elevation(end)
	var member := graph.nearest_node(Vector3(14.0, 0.0, 0.0), 0.02)
	_check(member >= 0 and graph.junction_of(member) == junction and graph.get_node_height(member) == 10.0,
		"mouse commits the previewed junction member at the boundary")

	var before := RoadState.capture(graph).to_dict()
	_click_build_elevation(Vector3(0.0, 7.0, -110.0))
	caption = _build_preview_caption(end)
	_check(caption.contains("禁止建造") and caption.contains("角度"), "preview explains a rejected capture angle")
	_click_build_elevation(end)
	_check(RoadState.capture(graph).to_dict() == before and _editor._has_build_draft(),
		"a rejected capture preserves the draft and the existing junction")
	_send_key(KEY_ESCAPE)

	HudBuildBus.build_height_changed.emit(false, 30.0)
	HudBuildBus.build_height_changed.emit(true, 30.0)
	_click_build_elevation(Vector3(60.0, 30.0, 0.0))
	var elevated_end := Vector3(0.0, 30.0, 0.0)
	caption = _build_preview_caption(elevated_end)
	_check(caption.contains("长度 60.00 m") and caption.contains("终点标高 30.00 m"),
		"the junction does not capture a preview on another deck")
	# 前一步形成的东臂正好占满整条拟建桥的投影。先检查跨距拒绝，
	# 再撤掉东臂，保留原三岔交口验证上下路网独立。
	_check(caption.contains("无法支撑"), "the occupied east arm leaves no legal support")
	_click_build_elevation(elevated_end)
	_check(_editor._has_build_draft() and graph.edges.size() == before.edges.size(), "an unsupported crossing preserves the pending road")
	_editor._reset_build_draft()
	_editor._history_undo()
	await _editor.builder.mesh_rebuilt
	_click_build_elevation(Vector3(60.0, 30.0, 0.0))
	_click_build_elevation(elevated_end)
	var elevated := false
	for id: int in graph.spatial_nodes(Vector3.ZERO, Vector3.ZERO, 0.02):
		if graph.get_node_height(id) == 30.0 and graph.junction_of(id) == -1 and graph.degree(id) == 1:
			elevated = true
	_check(elevated, "a road centered above the junction remains independent")


func _test_crossing_near_ordinary_node() -> void:
	_editor._cancel_step(true)
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	_editor.auto_junction = true
	_editor.preserve_curves = false
	HudBuildBus.continuous_toggled.emit(true)
	HudBuildBus.build_height_changed.emit(false, 0.0)
	HudBuildBus.build_height_changed.emit(true, 0.0)
	var graph := _editor.graph
	var west := graph.add_node(Vector3(-50.0, 0.0, 0.0))
	var nearby := graph.add_node(Vector3(1.0, 0.0, 0.0))
	var east := graph.add_node(Vector3(50.0, 0.0, 0.0))
	graph.add_edge(west, nearby)
	graph.add_edge(nearby, east)
	await _editor.builder.mesh_rebuilt
	_place(Vector3(0.0, 0.0, -50.0))
	var caption := _build_preview_caption(Vector3(0.0, 0.0, 50.0))
	_check(caption.contains("预计切分 2 段") and graph.nodes.size() == 3 and graph.edges.size() == 2,
		"preview counts the exact crossing once and never mutates the nearby road")
	_place(Vector3(0.0, 0.0, 50.0))
	var crossing: JunctionGroup
	for group: JunctionGroup in graph.junctions.values():
		if group.center.length() <= 0.01:
			crossing = group
			break
	_check(crossing != null, "a crossing one metre from an ordinary road node keeps its exact center")
	_check(not graph.nodes.has(nearby), "the nearby degree two seam is dissolved into the crossing")
	if crossing != null:
		_check(crossing.member_count() == 4, "the exact crossing owns both old-road arms and both new-road arms")
	_check(graph.edges.size() == 4, "dissolving the short seam leaves only the four full junction arms")
	_editor._cancel_step(true)
	_editor._on_clear_requested()


func _test_curve_ramp_approach() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.ARC)
	_editor.auto_junction = true
	HudBuildBus.tangent_toggled.emit(false)
	HudBuildBus.continuous_toggled.emit(false)
	HudBuildBus.build_height_changed.emit(false, 0.0)
	HudBuildBus.build_height_changed.emit(true, 0.0)
	var graph := _editor.graph
	graph.add_edge(graph.add_node(Vector3.ZERO), graph.add_node(Vector3(125.0, 0.0, 0.0)))
	await _editor.builder.mesh_rebuilt
	_place(Vector3(95.0, 0.0, 90.0))
	_place(Vector3(110.0, 0.0, 20.5))
	var target := Vector3(60.0, 0.0, 7.0)
	var preview := _editor._resolve_build_point(target)
	_check(preview.ramp != null and preview.position.distance_to(target) < 0.01,
		"the curve's final control point determines the ramp approach preview")
	var notices: Array[String] = []
	var record_notice := func(message: String) -> void: notices.append(message)
	HudSessionBus.info_changed.connect(record_notice)
	_place(target)
	HudSessionBus.info_changed.disconnect(record_notice)
	var ramp_found := false
	for group: JunctionGroup in graph.junctions.values():
		if not group.ramp:
			continue
		for nid in group.members:
			if nid != group.rep:
				var branch_port: Vector3 = graph.nodes[nid]
				branch_port.y = graph.get_node_height(nid)
				ramp_found = ramp_found or branch_port.distance_to(preview.position) < 0.01
	_check(ramp_found, "curve confirmation creates the same ramp port shown in the preview, status %s" % str(notices))


func _select_ramp() -> void:
	for preset in RoadPreset.seeds():
		if preset.id == "builtin.ramp":
			_editor._set_build_preset(preset)
			return
	_check(false, "the built-in highway ramp exists")


func _test_one_way_ramps() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	_select_ramp()
	var graph := _editor.graph
	var main := RoadEdge.new()
	RoadPreset.seeds()[0].write_to(main)
	var trunk := graph.add_edge_from_template(graph.add_node(Vector3(-105.0, 0.0, 0.0)), graph.add_node(Vector3(105.0, 0.0, 0.0)), main)
	await _editor.builder.mesh_rebuilt
	var port := Vector3(0.0, 0.0, main.width * 0.5)
	var requested := port + Vector3.BACK * 0.5
	var outside := port + Vector3(68.0, 0.0, 18.0)
	HudBuildBus.continuous_toggled.emit(true)
	_place(requested)
	var caption := _build_preview_caption(outside)
	var start := _editor._preview.position - _editor._preview.basis.z * 0.5
	_check(caption.contains("匝道分流") and RoadGeometry.flat_distance(start, port) < 0.01,
		"a departure preview begins on the asphalt boundary and identifies a diverge")
	_check(graph.edges.has(trunk) and graph.nodes.size() == 2, "ramp preview leaves the trunk intact")
	var reverse := port + Vector3(-68.0, 0.0, 18.0)
	_check(_build_preview_caption(reverse).contains("方向不符"), "a ramp cannot cross a median to reach oncoming lanes")
	_place(reverse)
	_check(graph.edges.has(trunk) and graph.nodes.size() == 2 and _editor._has_build_draft(), "a wrong-way ramp cannot split the trunk")
	_place(outside)
	var nid := graph.nearest_node(port, 0.01)
	var group := graph.junction_group(graph.junction_of(nid))
	_check(group != null and group.ramp and group.kind == JunctionGroup.Kind.DIVERGE and graph.edges.size() == 3,
		"a straight ramp commits one split and one departing lane")
	if group == null:
		_editor._reset_build_draft()
		_editor._set_build_preset(null)
		return
	_check(_editor._chain_origin().is_equal_approx(outside), "continuous build can extend the free end of a departure")
	_editor._reset_build_draft()
	_editor._history_undo()
	_check(graph.edges.has(trunk) and graph.edges.size() == 1 and graph.junctions.is_empty(), "undo removes the ramp and heals the trunk")
	_editor._history_redo()
	_check(graph.edges.size() == 3 and graph.junctions.size() == 1, "redo restores one ramp")
	_editor._history_undo()
	await _editor.builder.mesh_rebuilt
	_place(reverse)
	caption = _build_preview_caption(requested)
	_check(caption.contains("匝道合流") and _strip_end(_editor._preview).distance_to(port) < 0.01,
		"the same preset approaches the trunk on the near traffic side")
	_place(requested)
	nid = graph.nearest_node(port, 0.01)
	group = graph.junction_group(graph.junction_of(nid))
	_check(group != null and group.ramp and group.kind == JunctionGroup.Kind.MERGE and graph.edges.size() == 3,
		"the incoming lane joins the main road at the previewed position")
	_check(not _editor._has_build_draft(), "continuous build stops at the protected ramp port")
	HudBuildBus.continuous_toggled.emit(false)
	_editor._history_undo()
	await _editor.builder.mesh_rebuilt
	var previous := RoadPreset.from_dict(_editor._build_preset.to_dict().duplicate(true))
	previous.lane_group["lanes"][0]["forward"] = true
	_editor._set_build_preset(previous)
	_check(_build_preview_caption(outside).contains("逆车流绘制"), "saved reverse presets announce the required click order")
	_place(outside)
	_check(_build_preview_caption(port).contains("匝道分流"), "the stored reverse lane leaves the trunk at the drawn end")
	_place(port)
	nid = graph.nearest_node(port, 0.01)
	group = graph.junction_group(graph.junction_of(nid))
	_check(group != null and group.ramp and group.kind == JunctionGroup.Kind.DIVERGE,
		"backward drawing with a saved preset commits a diverge")
	_editor._reset_build_draft()
	_editor._set_build_preset(null)


func _test_curve_ramp_pair() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.COMPLEX)
	_select_ramp()
	var graph := _editor.graph
	var trunk := graph.add_edge(graph.add_node(Vector3(-160.0, 0.0, 0.0)), graph.add_node(Vector3(160.0, 0.0, 0.0)))
	await _editor.builder.mesh_rebuilt
	var start := Vector3(-75.0, 0.0, 7.0)
	var end := Vector3(75.0, 0.0, 7.0)
	_place(start)
	_place(Vector3(-25.0, 0.0, 32.0))
	_place(Vector3(25.0, 0.0, 32.0))
	var caption := _build_preview_caption(end)
	_check(graph.edges.has(trunk) and caption.contains("匝道分流") and caption.contains("匝道合流"),
		"a cubic can preview a departure and a return on the same trunk before either split")
	_place(end)
	_check(caption.contains("预计切分 2 段") and graph.junctions.size() == 2 and graph.edges.size() == 5,
		"the subdivided curve creates exactly two ramp ports on one trunk")
	for point: Vector3 in [start, end]:
		var group := graph.junction_group(graph.junction_of(graph.nearest_node(point, 0.01)))
		var kind := JunctionGroup.Kind.DIVERGE if point == start else JunctionGroup.Kind.MERGE
		_check(group != null and group.ramp and group.kind == kind, "the curve keeps the previewed role at each end")
	_editor._reset_build_draft()
	_editor._set_build_preset(null)
	await _editor.builder.mesh_rebuilt
	var a := graph.nearest_node(start, 0.01)
	var b := graph.nearest_node(end, 0.01)
	var start_edges := graph.incident_edges(a)
	var end_edges := graph.incident_edges(b)
	if start_edges.size() != 1 or end_edges.size() != 1:
		_check(false, "both ramp endpoints retain a selectable branch")
		return
	_check(start_edges[0] != end_edges[0], "the ramp ports sit on different subdivided edges")
	_editor._set_tool(RoadHUD.Tool.SELECT)
	_editor._selected_edge = start_edges[0]
	_editor._update_info()
	var first := _editor.hud.find_child("RampStart", true, false) as Control
	var last := _editor.hud.find_child("RampEnd", true, false) as Control
	_check(first.visible and not last.visible, "the first subdivided edge exposes the departure controls")
	HudSurfaceBus.ramp_setting_edited.emit(false, &"run_m", 21.0)
	await _editor.builder.mesh_rebuilt
	_check(first.get_node("Result").text.contains("21.0"), "the inspector shows the rebuilt departure result")
	_editor._selected_edge = end_edges[0]
	_editor._update_info()
	_check(last.visible and not first.visible, "the last subdivided edge exposes the arrival controls")
	HudSurfaceBus.ramp_setting_edited.emit(true, &"gore_m", 14.0)
	await _editor.builder.mesh_rebuilt
	var left := a
	var right := b
	_check(graph.ramp_at_branch(left).ramp_run_m == 21.0 and graph.ramp_at_branch(left).ramp_gore_m == 0.0, "the first port keeps its own run")
	_check(graph.ramp_at_branch(right).ramp_gore_m == 14.0 and graph.ramp_at_branch(right).ramp_run_m == 0.0, "only the last port gets the new gore")
	_check(last.get_node("Result").text.contains("14.0"), "the inspector shows the rebuilt arrival result")
	_editor._history_undo()
	_check(graph.ramp_at_branch(left).ramp_run_m == 21.0 and graph.ramp_at_branch(right).ramp_gore_m == 0.0, "undo changes only the last edit")
	_check(not first.visible and not last.visible, "clearing selection hides ramp controls")
	_editor._history_redo()
	_check(graph.ramp_at_branch(right).ramp_gore_m == 14.0, "redo restores the adjusted end")
	_editor._set_tool(RoadHUD.Tool.BUILD)


func _test_failed_connections_rollback() -> void:
	_editor._on_clear_requested()
	_editor._on_build_mode_changed(BuildMode.Kind.STRAIGHT)
	_editor.auto_junction = true
	HudBuildBus.tangent_toggled.emit(false)
	HudBuildBus.continuous_toggled.emit(false)
	HudBuildBus.build_height_changed.emit(false, 0.0)
	HudBuildBus.build_height_changed.emit(true, 0.0)
	var graph := _editor.graph
	var west := graph.add_node(Vector3.ZERO)
	var east := graph.add_node(Vector3(100.0, 0.0, 0.0))
	graph.add_edge(west, east)
	await _editor.builder.mesh_rebuilt
	var before := RoadState.capture(graph).to_dict()
	var notices: Array[String] = []
	var record_notice := func(message: String) -> void: notices.append(message)
	HudSessionBus.info_changed.connect(record_notice)

	var original_minimum := JunctionConfig.min_hull_area
	JunctionConfig.min_hull_area = 1.0e6
	_place(Vector3(50.0, 0.0, 50.0))
	_place(Vector3(50.0, 0.0, 0.0))
	JunctionConfig.min_hull_area = original_minimum
	_check(RoadState.capture(graph).to_dict() == before, "a rejected intersection restores the original road, nodes and junction groups")
	_check(not _editor._history.can_undo(), "a rejected intersection creates no undo step")
	_check(notices.any(func(message: String) -> bool: return message.contains("连接无法闭合")), "a rejected intersection explains the geometry failure")
	_check(_editor._preview_origin() == Vector3(50.0, 0.0, 50.0), "geometry rejection preserves the staged start")
	_place(Vector3(50.0, 0.0, 120.0))
	_check(graph.edges.size() == 2 and _editor._history.can_undo(), "the same start can be built to a different endpoint")
	_editor._history_undo()

	notices.clear()
	var port := Vector3(60.0, 0.0, 7.0)
	var angle := deg_to_rad(25.0)
	var branch_start := port + Vector3(cos(angle), 0.0, sin(angle)) * 12.0
	_place(branch_start)
	_place(port)
	_check(RoadState.capture(graph).to_dict() == before, "an unrecoverably short ramp restores the trunk and removes all port records")
	_check(not _editor._history.can_undo(), "a rejected ramp creates no undo step")
	_check(notices.any(func(message: String) -> bool: return message.contains("short_branch") or message.contains("没有路面")), "a rejected ramp explains the patch failure")
	HudSessionBus.info_changed.disconnect(record_notice)


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		printerr("FAIL: ", message)
