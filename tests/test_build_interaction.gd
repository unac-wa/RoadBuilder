extends Node

const MAIN_SCENE := preload("res://scenes/main.tscn")
var _editor: RoadBuilderInput
var _failures := 0


func _ready() -> void:
	_editor = MAIN_SCENE.instantiate()
	_editor.spawn_demo_network = false
	_editor.log_enabled = false
	add_child(_editor)
	await get_tree().process_frame
	await get_tree().process_frame
	_editor._on_clear_requested()
	_editor._set_tool(RoadHUD.Tool.BUILD)

	_place(Vector3.ZERO)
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

	print("build interaction: ALL PASS" if _failures == 0 else "build interaction: %d FAILURES" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)


func _place(point: Vector3) -> void:
	_editor._begin_edit()
	_editor._build_click(_editor._resolve_build_point(point))
	_editor._settle_junction_groups()
	_editor.graph.seed_pending_transition_guides()
	_editor._end_edit("mouse")


func _send_key(code: Key) -> void:
	var event := InputEventKey.new()
	event.pressed = true
	event.keycode = code
	get_viewport().push_input(event, true)


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		printerr("FAIL: ", message)
