extends Node

var _failures := 0
var _app: RoadBuilderInput


func _ready() -> void:
	get_viewport().size = Vector2i(1280, 720)
	_app = preload("res://tests/editor_fixture.tscn").instantiate()
	_app.log_enabled = false
	_app.spawn_demo_network = false
	add_child(_app)
	await get_tree().process_frame
	await get_tree().process_frame
	_app._on_clear_requested()
	var graph := _app.graph
	var hud := _app.hud
	var chrome := hud._chrome
	_check(chrome.top_bar.is_ancestor_of(hud._perf_block), "performance readout belongs to top bar")
	_check(chrome.tool_rail.is_ancestor_of(chrome.tool_rail._eyedropper_button), "eyedropper follows tool panel")
	var clear: SaveConfirmButton = chrome.top_bar._clear_button
	_check(clear.requires_confirmation and not clear.action_text.is_empty(), "destructive button loads scene settings")
	clear.get_node("Action").pressed.emit()
	_check(clear.get_node("Countdown").visible, "clear waits for confirmation")
	clear.abort()
	_check(clear.get_node("Action").visible and not clear.get_node("Choice").visible, "abort restores clear button")
	var tab := InputEventKey.new()
	tab.keycode = KEY_TAB
	tab.pressed = true
	hud._input(tab)
	_check(not hud._stack.visible and hud._hide_button.is_visible_in_tree(), "Tab leaves restore button accessible")
	hud._hide_button.pressed.emit()
	_check(hud._stack.visible and hud._hide_button.get_parent() == chrome.hide_slot, "restore button returns to top bar")
	var first := graph.add_node(Vector3.ZERO)
	var second := graph.add_node(Vector3(80, 0, 0))
	var third := graph.add_node(Vector3(160, 0, 0))
	var a := graph.add_edge(first, second)
	var b := graph.add_edge(second, third)
	graph.set_edge_param(b, RoadEdge.Param.WIDTH, 16.0)
	for frame in 12:
		await get_tree().process_frame
	_app._selected_edge = a
	_app._selected_lane = 0
	_app._update_info()
	_app._update_markers()
	_test_view_config(hud)
	var road := graph.edges[a]
	var initial := road.lane_group.lanes[0].width
	HudLaneBus.preview_requested.emit(&"lane_width", 0, 4.0)
	_check(is_equal_approx(road.lane_group.lanes[0].width, initial), "preview leaves lane untouched")
	HudLaneBus.preview_ended.emit()
	_check(not _app._history.can_undo(), "cancelling a preview leaves no undo entry")

	_app._selected_edge = _app._batch.add(a, b)
	_app._show_batch()
	_check(_app._batch.mixed_fields(graph, b).width, "mixed width")
	var extra_lane := graph.add_lane(b)
	var mixed := _app._batch.mixed_fields(graph, b)
	_check(mixed.is_lane_width_mixed(extra_lane) and mixed.is_lane_kind_mixed(extra_lane),
		"a lane missing from another road has mixed width and kind")
	_check(not mixed.is_lane_width_mixed(0) and not mixed.is_lane_kind_mixed(0), "shared lane stays unchanged")
	graph.remove_lane(b, extra_lane)
	HudSurfaceBus.width_changed.emit(18.0)
	_check(graph.edges[a].width == 18 and graph.edges[b].width == 18, "apply width to both")
	_app._history_undo()
	_check(graph.edges[a].width == 14 and graph.edges[b].width == 16, "one undo restores both widths")
	_check(not _app._history.can_undo(), "no extra batch undo")
	_app._history_redo()
	_check(graph.edges[a].width == 18 and graph.edges[b].width == 18, "batch redo")

	_app._selected_edge = a
	_app._selected_lane = 0
	_app._update_info()
	HudSurfaceBus.lane_width_lock_changed.emit(true)
	HudLaneBus.lane_kind_changed.emit(0, Lane.Kind.MEDIAN_RAIL)
	_check(is_equal_approx(graph.edges[a].width, 18.0 + Lane.RAIL_WIDTH - initial), "width follows type in one edit")
	_app._history_undo()
	_check(graph.edges[a].width == 18 and graph.edges[a].lane_group.lanes[0].kind == Lane.Kind.MOTOR, "type and width undo together")

	_test_shape_drags(first, a)
	_app._selected_edge = a
	_app._selected_lane = 0
	_app._update_info()
	var wheel := _app.hud.radial_menu
	for selected_lane in [false, true]:
		wheel.configure(RoadHUD.SelectionMode.ROAD, selected_lane)
		var canvas := wheel.get_global_transform_with_canvas()
		var center := Vector2.ONE * HudRadialMenu.EDGE_MARGIN
		wheel.open(canvas * center)
		wheel.set_cursor(canvas * (center + Vector2.UP * HudRadialMenu.LABEL_RADIUS))
		_check(wheel.current_action() == HudRadialMenu.Action.MARKINGS, "road and lane share marking shortcut")
		_app._wheel_edge = a
		_app._lane_active = selected_lane
		_app._apply_radial_action(wheel.current_action())
		_check(_app.hud._markings_page.is_visible_in_tree(), "markings editor opens")
		_check(not _app._lane_active and _app._selected_lane == 0, "markings clears lane highlight but keeps lane index")
		_check(_app.builder._ctx.selected_lane_highlight == -1, "markings clears selected lane overlay")
		wheel.close()
	_app._on_lane_selected(0)
	_app.hud._tab_bar.show_tab(RoadHUD.Tab.MARKINGS)
	_check(not _app._lane_active and _app.builder._ctx.selected_lane_highlight == -1, "markings tab clears lane highlight")
	_app._on_lane_selected(0)
	HudLaneBus.lane_markings_requested.emit(0)
	_check(not _app._lane_active and _app.builder._ctx.selected_lane_highlight == -1, "lane menu clears lane highlight")
	_check(_app.hud.is_markings_open(), "markings tab suppresses lane hover")
	_test_radial_motion(a)
	_test_toolbar(a)
	await _test_replace_input(a, b)
	_app._clear_selection()
	var preset := RoadPreset.from_edge(graph.edges[a], "Test", RoadPreset.CATEGORY_CUSTOM)
	_app._set_build_preset(preset)
	HudSurfaceBus.width_changed.emit(21.0)
	_check(_app._build_width() == 21.0 and preset.width != 21.0, "editing preset copy updates next road only")
	_app._set_build_preset(null)
	HudSessionBus.speed_requested.emit(2.0)
	_check(_app.get_node("%SimWorld").speed_scale() == 2.0, "simulation speed")
	HudSessionBus.speed_requested.emit(0.0)
	_check(_app.get_node("%SimWorld").speed_scale() == 0.0, "pause")
	await _test_junction_buttons(graph)
	_test_drag_rebuild_interval()
	# Let the rebuild workers finish after the final undo before tearing down the scene.
	var job := _app.builder._pipeline.job
	var deadline := Time.get_ticks_msec() + 2000
	while job.phase != MeshJob.RebuildPhase.IDLE or job.pending_delay >= 0.0:
		if Time.get_ticks_msec() >= deadline:
			_check(false, "mesh rebuild settles before exit")
			break
		await get_tree().process_frame
	print("editor interaction: ALL PASS" if not _failures else "editor interaction: %d FAILURES" % _failures)
	get_tree().quit(1 if _failures else 0)


func _test_toolbar(edge: int) -> void:
	var chrome := _app.hud._chrome
	var view := chrome.view_bar
	var rig := _app.camera_rig
	var original := CameraPose.capture(rig)
	view._zoom_in.pressed.emit()
	_check(rig.distance < original.distance, "zoom button reaches camera")
	view._zoom_out.pressed.emit()
	_check(is_equal_approx(rig.distance, original.distance), "zoom buttons reverse each other")
	view._view_menu.id_pressed.emit(HudViewBar.ViewAction.TOP_DOWN)
	_check(is_equal_approx(rig.pitch, deg_to_rad(CameraRig.PITCH_MIN)), "top view reaches camera")
	view._view_menu.id_pressed.emit(HudViewBar.ViewAction.PERSPECTIVE)
	_check(is_equal_approx(rig.pitch, deg_to_rad(CameraRig.PITCH_DEFAULT)), "perspective reaches camera")
	view._fit.pressed.emit()
	_check(rig._focus_active and rig._focus_point.is_equal_approx(Vector3(80, 0, 0)), "fit frames both roads")
	_app._selected_edge = edge
	view._view_menu.id_pressed.emit(HudViewBar.ViewAction.FOCUS_SELECTED)
	_check(rig._focus_point.is_equal_approx(Vector3(40, 0, 0)), "focus uses the selected road")
	original.apply_to(rig)
	var key := InputEventKey.new()
	key.keycode = KEY_3
	key.pressed = true
	key.ctrl_pressed = true
	get_viewport().push_input(key, true)
	_check(_app._tool == RoadHUD.Tool.SELECT, "modified number does not switch to deletion")
	chrome.action_bar._copy_button.pressed.emit()
	var source := _app.graph.edges[edge]
	_check(_app._tool == RoadHUD.Tool.BUILD and _app._road_template != null
		and _app._road_template.width == source.width and _app._road_template.lane_group != source.lane_group,
		"copy starts building from an independent template")
	chrome.action_bar._copy_button.pressed.emit()
	_check(_app._tool == RoadHUD.Tool.EYEDROPPER, "copy without a selection arms the eyedropper")


func _test_replace_input(a: int, b: int) -> void:
	var graph := _app.graph
	var rig := _app.camera_rig
	var pose := CameraPose.capture(rig)
	var hud := _app.hud
	hud._chrome.action_bar._replace_button.pressed.emit()
	_app._replace_keep_width = false
	_app._replace_preset = RoadPreset.from_edge(graph.edges[a], "Box", RoadPreset.CATEGORY_CUSTOM)
	_app._replace_preset.width = 24.0
	rig.set_pose(Vector3(80, 0, 0), 160.0, 0.35, -1.1)
	for frame in 4:
		await get_tree().process_frame
	var camera := rig.get_camera()
	var start := camera.unproject_position(Vector3(64, 0, -2))
	var end := camera.unproject_position(Vector3(96, 0, 10))
	var initial := Vector2(graph.edges[a].width, graph.edges[b].width)
	var motion := InputEventMouseMotion.new()
	motion.position = end
	motion.button_mask = MOUSE_BUTTON_MASK_LEFT
	for cancel in ["escape", "right", "focus", "commit"]:
		_mouse(start, MOUSE_BUTTON_LEFT, true)
		get_viewport().push_input(motion, true)
		_check(hud._selection_box.visible and graph.edges[a].width == initial.x,
			"box drag previews without applying the pressed road")
		match cancel:
			"escape":
				var escape := InputEventKey.new()
				escape.keycode = KEY_ESCAPE
				escape.pressed = true
				get_viewport().push_input(escape, true)
			"right":
				_mouse(end, MOUSE_BUTTON_RIGHT, true)
				_mouse(end, MOUSE_BUTTON_RIGHT, false)
			"focus":
				get_window().focus_exited.emit()
		_mouse(end, MOUSE_BUTTON_LEFT, false)
		_check(not hud._selection_box.visible and not _app._batch.box_start.is_finite(), "box gesture ends cleanly")
		if cancel != "commit":
			_check(graph.edges[a].width == initial.x and graph.edges[b].width == initial.y, "cancel leaves both roads intact")
	_check(graph.edges[a].width == 24.0 and graph.edges[b].width == 24.0, "rotated box replaces both roads")
	_app._history_undo()
	_check(graph.edges[a].width == initial.x and graph.edges[b].width == initial.y, "one undo restores both roads")
	_mouse(start, MOUSE_BUTTON_LEFT, true)
	_mouse(start + Vector2.ONE, MOUSE_BUTTON_LEFT, false)
	_check(graph.edges[a].width == 24.0 and graph.edges[b].width == initial.y, "small hand movement stays a single click")
	_app._history_undo()
	_app._set_tool(RoadHUD.Tool.SELECT)
	pose.apply_to(rig)


func _mouse(point: Vector2, index: MouseButton, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.position = point
	event.button_index = index
	event.pressed = pressed
	get_viewport().push_input(event, true)


func _test_radial_motion(edge: int) -> void:
	var wheel := _app.hud.radial_menu
	var canvas := wheel.get_global_transform_with_canvas()
	var center := Vector2.ONE * HudRadialMenu.EDGE_MARGIN
	var anchor := canvas * center
	var first_slot := canvas * (center + Vector2.UP * HudRadialMenu.LABEL_RADIUS)
	wheel.configure(RoadHUD.SelectionMode.ROAD, false)
	wheel.open(anchor)
	wheel._motion.custom_step(0.1)
	wheel.set_cursor(first_slot)
	wheel._hover_motion.custom_step(0.06)
	_check(wheel._ring_push > 0.0 and wheel._sector_lifts[0] > wheel._ring_push
		and wheel._sector_lifts[1] == 0.0, "all sectors move out and the selected sector moves farther")
	var spread := wheel._spread
	var lift := wheel._sector_lifts[0]
	_app._wheel_edge = edge
	_app._wheel_node = -1
	_app._radial_anchor = anchor
	_app._radial_shown = true
	_app._release_right_click(first_slot)
	wheel._motion.custom_step(0.20)
	_check(wheel.visible and wheel.modulate.a > 0.0 and wheel.modulate.a < 1.0, "confirmed wheel fades")
	_check(is_equal_approx(wheel._spread, spread) and is_equal_approx(wheel._sector_lifts[0], lift),
		"confirmation freezes geometry during fade")
	wheel._motion.custom_step(HudRadialMenu.FADE_TIME)
	_check(not wheel.visible, "fade completes by hiding the wheel")
	wheel.open(anchor)
	wheel.set_cursor(first_slot)
	_app._radial_shown = true
	_app._release_right_click(anchor)
	_check(not wheel.visible, "release at center hides the wheel immediately")


func _test_view_config(hud: RoadHUD) -> void:
	var tabs := hud._tab_bar
	var config := ConfigFile.new()
	config.set_value("inspector_groups", "view", RoadHUD.Tab.ELEVATION)
	tabs.restore(config)
	_check(hud._elevation_page.visible and tabs.current_tab() == RoadHUD.Tab.SURFACE, "elevation restores under the road tab")
	tabs.show_tab(RoadHUD.Tab.SURFACE)
	tabs.store(config)
	_check(config.get_value("inspector_groups", "view") == RoadHUD.Tab.SURFACE, "active inspector view persists")


func _test_junction_buttons(graph: RoadGraph) -> void:
	graph.clear()
	var members := PackedInt32Array()
	var directions: Array[Vector3] = [
		Vector3.FORWARD, Vector3.RIGHT, Vector3.BACK, Vector3.LEFT,
	]
	for direction in directions:
		var member := graph.add_node(Vector3.ZERO)
		var outer := graph.add_node(direction * 24.0)
		graph.add_edge(member, outer)
		members.append(member)
	graph.create_junction(members, JunctionGroup.Kind.INTERSECTION, members[0])
	_app._selected_node = members[0]
	_app._selected_edge = -1
	_app._selected_lane = -1
	_app._selected_arms = graph.junction_incident_edges(members[0])
	_app._set_tool(RoadHUD.Tool.SELECT)
	_app._update_markers()
	_app.camera_rig.focus_on(Vector3.ZERO, 65.0)
	for frame in 90:
		await get_tree().process_frame
	_app._update_markers()
	_check(_app._member_handles.size() == members.size(), "junction renders one button per member node")
	var capture_dir := OS.get_environment("ROAD_UI_TEST")
	if DisplayServer.get_name() != "headless" and not capture_dir.is_empty():
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png(capture_dir.path_join("junction-controls.png"))
	var camera := _app.camera_rig.get_camera()
	var picked_ids := {}
	for index in _app._member_handles.size():
		var handle: Node3D = _app._member_handles[index]
		var member_id: int = _app._member_handle_ids[index]
		var incident := graph.incident_edges(member_id)
		incident.sort()
		var direction_to_road := graph.nodes[graph.other_node(incident[0], member_id)] - graph.nodes[member_id]
		direction_to_road.y = 0.0
		var handle_offset := handle.position - graph.nodes[member_id]
		handle_offset.y = 0.0
		_check(handle_offset.length() >= 4.0 and handle_offset.normalized().dot(direction_to_road.normalized()) > 0.98,
			"member button is offset along its corresponding road arm")
		var projected := camera.unproject_position(handle.global_position)
		_check(_app.pick_member_handle_at(camera, projected) == member_id,
			"member button picks its matching road end")
		var spoke := handle.get_node("JunctionSpoke") as MeshInstance3D
		var spoke_vertices := spoke.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array
		var junction_center := graph.junction_center(members[0])
		junction_center.y += _app.NODE_MARKER_LIFT + graph.get_node_height(members[0]) + 0.12
		_check(handle.to_global(spoke_vertices[0]).distance_to(junction_center) < 0.01,
			"orange spoke terminates at the junction center")
		picked_ids[member_id] = true
		_app._press_px = projected
		_app._select_click(graph.nodes[member_id])
		_check(_app._dragging_member == member_id, "member button starts the matching node drag")
		_app._finish_shape_drag(false)
	_check(picked_ids.size() == members.size(), "coincident junction members remain individually accessible")
	var moved_member: int = members[0]
	graph.move_node(moved_member, Vector3(5.0, 0.0, 0.0))
	await get_tree().process_frame
	_app._update_markers()
	var moved_index := _app._member_handle_ids.find(moved_member)
	var moved_handle: Node3D = _app._member_handles[moved_index]
	var moved_spoke := moved_handle.get_node("JunctionSpoke") as MeshInstance3D
	var moved_vertices := moved_spoke.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var moved_center := graph.junction_center(members[0])
	moved_center.y += _app.NODE_MARKER_LIFT + graph.get_node_height(members[0]) + 0.12
	_check(moved_handle.to_global(moved_vertices[0]).distance_to(moved_center) < 0.01,
		"orange spoke reconnects to the updated junction center after moving a control")
	for i in _app._member_handles.size():
		for j in range(i + 1, _app._member_handles.size()):
			_check(_app._member_handles[i].position.distance_to(_app._member_handles[j].position) >= 2.6,
				"member buttons never overlap at the junction center")
	if not _app._arm_handles.is_empty():
		var grip := _app._arm_handles[0].get_node_or_null("SlideGrip") as MeshInstance3D
		var inset := _app._arm_handles[0].get_node_or_null("SlideButtonInset") as MeshInstance3D
		_check(grip != null and grip.mesh is BoxMesh and inset != null, "slide arrow has a distinct button grip")


func _test_shape_drags(node: int, edge: int) -> void:
	var graph := _app.graph
	var camera := _app.camera_rig.get_camera()
	_app._set_tool(RoadHUD.Tool.SELECT)
	_app._clear_selection()
	_app._set_handles_visible(true)
	var changes := [0]
	var count := func(): changes[0] += 1
	graph.changed.connect(count)
	var origin := graph.nodes[node]
	var undo_before_cancel := _app._history.can_undo()
	var screen := camera.unproject_position(origin) + Vector2(21, 12)
	for commit in [false, true]:
		_app._press_px = camera.unproject_position(origin)
		_app._select_click(origin)
		_app._preview_shape(screen)
		_app._preview_shape(screen + Vector2(4, 1))
		_check(_app._road_overlay.previewing and changes[0] == 1, "node drag applies its first live geometry update")
		_app._finish_shape_drag(commit)
		if not commit:
			_check(graph.nodes[node] == origin and changes[0] == 2, "cancel rolls live preview back")
			_check(_app._history.can_undo() == undo_before_cancel, "cancelled live preview leaves history unchanged")
			changes[0] = 0
	_check(graph.nodes[node] != origin and changes[0] == 2, "node drag commits at its throttled updates")
	_app._history_undo()
	_check(graph.nodes[node] == origin, "node drag undoes in one step")
	_app._selected_edge = edge
	_app._selected_lane = 0
	_app._update_markers()
	var curve := _app.builder.get_edge_control_points(edge)
	_check(curve != null, "curve handles available")
	if curve != null:
		changes[0] = 0
		_app._road_overlay.sync(curve, graph.edges[edge])
		_app._road_overlay._project_handles(camera)
		var curve_button := _app._road_overlay._handle_positions[4]
		var node_button := _app._road_overlay._handle_positions[6]
		_check(_app._road_overlay._handle_rect(4).size != _app._road_overlay._handle_rect(2).size,
			"curve and elevation controls have distinct sizes")
		_check(not _app._road_overlay._handle_rect(6).intersects(_app._road_overlay._handle_rect(2).grow(4.0)),
			"node and elevation controls do not overlap")
		_check(not _app._road_overlay._handle_rect(7).intersects(_app._road_overlay._handle_rect(3).grow(4.0)),
			"opposite node and elevation controls do not overlap")
		_check(not _app._road_overlay._handle_rect(7).intersects(_app._road_overlay._handle_rect(6)),
			"endpoint node controls do not overlap")
		_check(_app._road_overlay.curve_handle_at(camera, curve_button) == 0,
			"curve control button is pickable")
		_check(_app._road_overlay.node_handle_at(camera, node_button) == 0,
			"node control button is pickable")
		_app._press_px = curve_button
		_app._begin_curve_handle_drag(0)
		_app._preview_shape(_app._press_px + Vector2(16, 11))
		_check(graph.edges[edge].manual_curve and changes[0] == 1, "curve drag rebuilds live geometry")
		_app._dragging_arm.edge_id = edge
		_app._road_overlay.preview_arm(Vector3.ZERO, Vector3.RIGHT, 14.0, 1.25)
		_app._dragging_arm.clear()
		_app._finish_shape_drag(true)
		_check(graph.edges[edge].manual_curve and changes[0] == 1, "curve drag commits one live geometry update")
		_app._history_undo()
		_check(not graph.edges[edge].manual_curve, "curve undo restores auto tangents")
	var face := ArmFace.new()
	face.outward = Vector3.RIGHT
	face.left = RoadGeometry.lateral(face.outward)
	face.center = graph.nodes[node]
	_app._selected_node = node
	_app._begin_arm_drag(ArmHandleData.new(edge, false, face.center, face))
	_app._press_px = camera.unproject_position(face.center)
	changes[0] = 0
	var arm_target := face.center + face.outward * (_app.ARM_SLIDE_GAP + 24.0)
	_app._preview_shape(camera.unproject_position(arm_target))
	_check(changes[0] == 1 and graph.edges[edge].slide_a > 0.0, "arm drag rebuilds live geometry")
	_app._finish_shape_drag(true)
	_check(changes[0] == 1 and graph.edges[edge].slide_a > 0.0, "arm release keeps the live geometry commit")
	_app._history_undo()
	_check(graph.edges[edge].slide_a == 0.0, "arm offset undo")
	graph.changed.disconnect(count)


func _test_drag_rebuild_interval() -> void:
	var pipeline: MeshPipeline = _app.builder._pipeline
	var job: MeshJob = pipeline.job
	_check(job.phase == MeshJob.RebuildPhase.IDLE, "drag rebuild interval test starts with an idle pipeline")
	_app.builder.set_dragging(true)
	_app.builder.set_geometry_dragging(true)
	pipeline._schedule_rebuild(false)
	_check(job.pending_delay >= 0.015 and job.pending_delay <= 0.017,
		"drag mesh rebuild waits for the 60 Hz interval")
	job.pending_delay = -1.0
	_app.builder.set_dragging(false)
	_app.builder.set_geometry_dragging(false)
	pipeline.set_geometry_dragging(false)


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)
