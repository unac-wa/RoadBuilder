extends Node

var _rig := CameraRig.new()
var _camera := Camera3D.new()
var _failures := 0
var _clicks := 0


func _ready() -> void:
	_camera.name = "Camera3D"
	_camera.fov = 50.0
	_rig.add_child(_camera)
	add_child(_rig)
	var center := get_viewport().get_visible_rect().get_center()
	var panel := Panel.new()
	panel.position = center + Vector2(80, 20)
	panel.size = Vector2(120, 80)
	add_child(panel)
	await get_tree().process_frame
	_test_focus()
	_test_drag(center, panel.get_rect().get_center())
	_test_limits(center)
	_test_release(center)
	_test_view_commands()
	await _test_view_menu()
	print("Camera navigation: ALL PASS" if _failures == 0 else "Camera navigation: %d FAILURES" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)


func _test_focus() -> void:
	var poses: Array[CameraPose] = []
	for rate: int in [30, 144]:
		_rig.set_pose(Vector3.ZERO, 65.0, 0.7, -0.9)
		_rig.focus_on(Vector3(100, 0, -50), 165.0)
		for frame in range(rate / 2):
			_rig._process(1.0 / rate)
		poses.append(CameraPose.capture(_rig))
		print("Focus after 0.5 s at %d Hz: x=%.5f, distance=%.5f" % [rate, _rig.target.x, _rig.distance])
		_check(_rig.target.x > 90.0 and _rig.target.x < 100.0, "focus approaches without snapping")
	_check(poses[0].target.distance_to(poses[1].target) < 0.001
		and absf(poses[0].distance - poses[1].distance) < 0.001, "focus is independent of frame rate")


func _test_drag(start: Vector2, over_panel: Vector2) -> void:
	_rig.set_pose(Vector3.ZERO, 220.0, 0.7, -0.9)
	_motion(start, start, false)
	_button(start, MOUSE_BUTTON_MIDDLE, true, true)
	_motion(start, over_panel, true)
	_button(over_panel, MOUSE_BUTTON_MIDDLE, false)
	_check(_camera.unproject_position(Vector3.ZERO).distance_to(over_panel) < 0.1,
		"Shift+middle keeps the grabbed ground point under the cursor across the HUD")
	_check(_rig.yaw == 0.7 and _rig.pitch == -0.9 and not _rig.is_orbiting(),
		"releasing Shift mid-pan preserves angles and release over a panel stops dragging")
	_motion(over_panel, over_panel, false)
	_button(over_panel, MOUSE_BUTTON_MIDDLE, true, true)
	_check(not _rig.is_orbiting(), "a HUD press cannot start camera movement")
	_button(over_panel, MOUSE_BUTTON_MIDDLE, false)
	_motion(over_panel, start, false)
	_button(start, MOUSE_BUTTON_MIDDLE, true)
	var end := start - Vector2(70, 40)
	var target := _rig.target
	_motion(start, end, true)
	_button(end, MOUSE_BUTTON_MIDDLE, false)
	_check(_rig.yaw != 0.7 and _rig.pitch != -0.9 and _rig.target == target, "middle alone orbits")
	var ground := GroundProbe.ground_point_at(_camera, end)
	_button(end, MOUSE_BUTTON_WHEEL_UP, true)
	_button(end, MOUSE_BUTTON_WHEEL_UP, false)
	_check(_rig.distance < 220.0 and _camera.unproject_position(ground.point).distance_to(end) < 0.1,
		"wheel zoom still anchors at the cursor")


func _test_limits(center: Vector2) -> void:
	_rig.set_pose(Vector3(CameraRig.PAN_LIMIT, 0, 0), 100.0, 0.0, -0.9)
	_button(center, MOUSE_BUTTON_MIDDLE, true, true)
	var left := center - Vector2(80, 0)
	_motion(center, left, true)
	_check(_rig.target.x == CameraRig.PAN_LIMIT, "a pan cannot leave the map")
	_motion(left, left + Vector2(2, 0), true)
	_check(_rig.target.x < CameraRig.PAN_LIMIT, "reversing at the map edge responds immediately")
	_button(left + Vector2(2, 0), MOUSE_BUTTON_MIDDLE, false)

	_rig.set_pose(Vector3.ZERO, 100.0, 0.0, deg_to_rad(CameraRig.PITCH_MAX))
	var sky := Vector2(center.x, 0)
	var horizon := center - Vector2(0, 0.21 * center.y)
	_button(sky, MOUSE_BUTTON_MIDDLE, true, true)
	_motion(sky, horizon, true)
	_check(_rig.target == Vector3.ZERO, "a drag out of the sky cannot jump across the map")
	_motion(horizon, horizon + Vector2.DOWN, true)
	_check(_rig.target.length() > 0 and _rig.target.length() < 2.0,
		"a one-pixel drag near the horizon remains bounded")
	_button(horizon + Vector2.DOWN, MOUSE_BUTTON_MIDDLE, false)


func _test_release(start: Vector2) -> void:
	_button(start, MOUSE_BUTTON_MIDDLE, true, true)
	_button(start, MOUSE_BUTTON_LEFT, true)
	_button(start, MOUSE_BUTTON_MIDDLE, false)
	_button(start, MOUSE_BUTTON_LEFT, false)
	_check(_clicks == 0, "a click begun during a pan cannot edit the scene on release")
	_button(start, MOUSE_BUTTON_MIDDLE, true, true)
	get_window().focus_exited.emit()
	_check(not _rig.is_orbiting(), "focus loss clears the drag")
	_button(start, MOUSE_BUTTON_MIDDLE, true, true)
	_motion(start, start, false)
	_check(not _rig.is_orbiting(), "missing middle release is recovered on motion")
	_button(start, MOUSE_BUTTON_LEFT, true)
	_button(start, MOUSE_BUTTON_LEFT, false)
	_check(_clicks == 2, "the next normal click reaches the scene")


func _test_view_commands() -> void:
	var target := Vector3(7, 0, 25)
	_rig.set_pose(target, 50.0, 0.7, -0.9)
	_rig.focus_on(Vector3.ZERO, 300.0)
	_rig.zoom_centered(true)
	_rig._process(0.5)
	_check(_rig.distance < 50.0 and _rig.target == target, "button zoom interrupts focus without drifting")
	_rig.zoom_centered(false)
	_check(is_equal_approx(_rig.distance, 50.0), "opposite zoom buttons restore framing")
	_rig.set_view_angle(true)
	_check(_rig.pitch == deg_to_rad(CameraRig.PITCH_MIN), "top-down uses the steepest supported pitch")
	_rig.set_view_angle(false)
	_check(_rig.pitch == deg_to_rad(CameraRig.PITCH_DEFAULT) and _rig.yaw == 0.7 and _rig.target == target,
		"perspective restores the default pitch without rotating the map")


func _test_view_menu() -> void:
	var bar := preload("res://scenes/hud/chrome/hud_view_bar.tscn").instantiate() as HudViewBar
	add_child(bar)
	await get_tree().process_frame
	var arrow := bar._view_chevron.get_global_rect().get_center()
	_motion(arrow, arrow, false)
	_button(arrow, MOUSE_BUTTON_LEFT, true)
	_button(arrow, MOUSE_BUTTON_LEFT, false)
	await get_tree().process_frame
	_check(bar._view_menu.visible, "the view chevron is part of the clickable menu button")
	_check(bar._view_menu.position.y >= bar._view_panel.get_global_rect().end.y,
		"the menu opens below the view button")
	bar._view_menu.hide()


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_clicks += 1


func _button(point: Vector2, index: MouseButton, pressed: bool, shift := false) -> void:
	var event := InputEventMouseButton.new()
	event.position = point
	event.global_position = point
	event.button_index = index
	event.pressed = pressed
	event.shift_pressed = shift
	event.button_mask = (1 << (index - 1)) if pressed else 0
	get_viewport().push_input(event, true)


func _motion(start: Vector2, end: Vector2, middle: bool) -> void:
	var event := InputEventMouseMotion.new()
	event.position = end
	event.global_position = end
	event.relative = end - start
	event.button_mask = MOUSE_BUTTON_MASK_MIDDLE if middle else 0
	get_viewport().push_input(event, true)


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		printerr("FAIL: ", message)
