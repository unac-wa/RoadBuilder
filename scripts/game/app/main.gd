extends RoadBuilderUI

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=scene_part3_fsm|extends=main_ui.gd|deps=main_ui.gd,paint_mark.gd|callers=none_root_node3d|risk=4
#@ai:split=part3/3|parts=main_base.gd,main_ui.gd
#@ai:tags=input,tool.fsm,build,split,cross,line,select,delete,preview,undo,redo,history,measure,autosave,camera,focus,jump,radial.wheel,curve.build,curve.cross
# @AI:INVARIANT full interaction invariants + pick radii live in main_base.gd (part 1)



# @AI:BLOCK tags=ready,bootstrap
# @AI:FN entry: build world -> graph -> builder -> hud -> markers -> demo -> initial sync
# @AI:WHY builder.setup before hud.connect: rebuild must exist before any slider emit
func _ready() -> void:
	Log.info("app start", "main", "_ready")
	_setup_world()
	graph = RoadGraph.new()
	graph.name = "RoadGraph"
	add_child(graph)
	builder = RoadMeshBuilder.new()
	builder.name = "RoadMeshBuilder"
	add_child(builder)
	builder.setup(graph)
	# @AI:WHY after builder.setup: the first mesh_rebuilt fills the curve cache the footprint samples
	_area_builder = RoadAreaBuilder.new()
	_area_builder.name = "RoadAreaBuilder"
	add_child(_area_builder)
	_area_builder.setup(graph, builder)
	# @AI:WHY after the area builder: props sample the sidewalk footprint it publishes
	_prop_builder = SidewalkPropBuilder.new()
	_prop_builder.name = "SidewalkPropBuilder"
	add_child(_prop_builder)
	_prop_builder.setup(graph, builder)
	# @AI:WHY topology reads the builder curve cache: one split path for auto junction and tools
	_topology = RoadTopology.new(graph, Callable(builder, "get_edge_curve"), Callable(builder, "query_edges_near_segment"))
	# @AI:VAR eyedropper: road only registry today, other object types just register_target
	_eyedropper = EyedropperTool.new()
	_eyedropper.registry = PickRegistry.road_defaults()
	_eyedropper.setup(graph, builder)
	hud = RoadHUD.new()
	hud.name = "HUD"
	add_child(hud)
	_setup_markers()
	_connect_hud()
	graph.changed.connect(_on_graph_changed)
	# @AI:WHY boot slot first: a saved default scene must win over the demo network
	if not _try_load_default_slot():
		_create_demo_network()
	_push_default_params()
	_update_markers()
	_update_info()
	_sync_history_buttons()
	Log.info("app ready nodes=%d edges=%d" % [graph.nodes.size(), graph.edges.size()], "main", "_ready")


# @AI:BLOCK tags=hud.wiring,signal
# @AI:FN <=_ready ; one-to-one wiring: every hud.gd signal has exactly one handler here/in part2
# @AI:WHY lives in part3: a base class cannot reference handlers declared only in subclasses
func _connect_hud() -> void:
	hud.tool_changed.connect(_on_tool_changed)
	hud.width_changed.connect(_on_setting_changed.bind(RoadEdge.Param.WIDTH))
	hud.sidewalk_left_changed.connect(_on_setting_changed.bind(RoadEdge.Param.SIDEWALK_LEFT))
	hud.sidewalk_right_changed.connect(_on_setting_changed.bind(RoadEdge.Param.SIDEWALK_RIGHT))
	hud.stop_solid_changed.connect(_on_setting_changed.bind(RoadEdge.Param.STOP_SOLID))
	hud.node_height_changed.connect(_on_node_height_changed)
	hud.vertical_curve_changed.connect(_on_vertical_curve_changed)
	hud.junction_arm_offset_changed.connect(_on_junction_arm_offset_changed)
	hud.junction_arm_selection_changed.connect(_on_junction_arm_selection_changed)
	hud.crosswalks_toggled.connect(_on_crosswalks_toggled)
	hud.lights_toggled.connect(_on_lights_toggled)
	hud.transition_median_toggled.connect(_on_transition_median_toggled)
	hud.transition_median_pair_changed.connect(_on_transition_median_pair_changed)
	hud.auto_junction_toggled.connect(_on_auto_junction_toggled)
	hud.clear_requested.connect(_on_clear_requested)
	hud.curve_reset_requested.connect(_on_curve_reset_requested)
	hud.lane_selected.connect(_on_lane_selected)
	hud.lane_forward_changed.connect(_on_lane_forward_changed)
	hud.lane_width_changed.connect(_on_lane_width_changed)
	hud.lane_kind_changed.connect(_on_lane_kind_changed)
	hud.lane_setback_changed.connect(_on_lane_setback_changed)
	hud.lane_arrow_changed.connect(_on_lane_arrow_changed)
	hud.lane_arrow_size_changed.connect(_on_lane_arrow_size_changed)
	hud.bike_setback_changed.connect(_on_bike_setback_changed)
	hud.lane_group_reverse_requested.connect(_on_lane_group_reverse_requested)
	hud.lane_speed_changed.connect(_on_lane_speed_changed)
	hud.lane_speeds_changed.connect(_on_lane_speeds_changed)
	hud.lane_add_requested.connect(_on_lane_add_requested)
	hud.median_add_requested.connect(_on_median_add_requested)
	hud.lane_remove_requested.connect(_on_lane_remove_requested)
	hud.lane_offset_changed.connect(_on_lane_offset_changed)
	hud.lane_preset_apply_requested.connect(_on_lane_preset_apply_requested)
	hud.marking_form_changed.connect(_on_marking_form_changed)
	hud.marking_pattern_changed.connect(_on_marking_pattern_changed)
	hud.marking_color_changed.connect(_on_marking_color_changed)
	hud.lane_hovered.connect(_on_lane_hovered)
	hud.marking_hovered.connect(_on_marking_hovered)
	hud.line_form_changed.connect(_on_line_form_changed)
	hud.line_pattern_changed.connect(_on_line_pattern_changed)
	hud.line_color_changed.connect(_on_line_color_changed)
	hud.line_curve_changed.connect(_on_line_curve_changed)
	hud.marking_popup_form_changed.connect(_on_popup_form_changed)
	hud.marking_popup_pattern_changed.connect(_on_popup_pattern_changed)
	hud.marking_popup_color_changed.connect(_on_popup_color_changed)
	hud.marking_popup_curve_changed.connect(_on_popup_curve_changed)
	hud.marking_popup_length_changed.connect(_on_popup_length_changed)
	hud.marking_popup_delete_requested.connect(_on_popup_delete_requested)
	hud.junction_marking_form_changed.connect(_on_junction_marking_form_changed)
	hud.junction_marking_pattern_changed.connect(_on_junction_marking_pattern_changed)
	hud.junction_marking_color_changed.connect(_on_junction_marking_color_changed)
	hud.junction_marking_hovered.connect(_on_junction_marking_hovered)
	hud.junction_marking_remove_requested.connect(_on_junction_marking_remove_requested)
	hud.junction_markings_clear_requested.connect(_on_junction_markings_clear_requested)
	hud.crosswalk_length_changed.connect(_on_crosswalk_length_changed)
	hud.crosswalk_color_changed.connect(_on_crosswalk_color_changed)
	hud.save_requested.connect(_on_save_requested)
	hud.load_requested.connect(_on_load_requested)
	hud.slot_delete_requested.connect(_on_slot_delete_requested)
	hud.undo_requested.connect(_history_undo)
	hud.redo_requested.connect(_history_redo)
	hud.build_mode_changed.connect(_on_build_mode_changed)
	hud.build_constraint_toggled.connect(_on_build_constraint_toggled)
	hud.build_constraint_value_changed.connect(_on_build_constraint_value_changed)
	hud.road_preset_selected.connect(_on_road_preset_selected)
	hud.road_preset_save_requested.connect(_on_road_preset_save_requested)
	hud.preserve_curves_toggled.connect(_on_preserve_curves_toggled)
	hud.replace_mode_toggled.connect(_on_replace_mode_toggled)
	hud.replace_preset_selected.connect(_on_replace_preset_selected)
	hud.replace_keep_width_toggled.connect(_on_replace_keep_width_toggled)
	hud.prop_settings_changed.connect(_on_prop_settings_changed)
	hud.prop_override_clear_requested.connect(_on_prop_override_clear_requested)


# @AI:FN <=hud_base.gd:tool_changed ; clears chain/drag/handle state on any tool switch
func _on_tool_changed(tool: int) -> void:
	Log.info("tool switch -> %s" % _tool_name(tool), "main", "_on_tool_changed")
	# @AI:WHY close the open transaction: a lost mouse release must not merge into the next tool
	_history.commit(graph, "mouse")
	_sync_history_buttons()
	_tool = tool
	_hover_dirty = true
	_chain_anchor = -1
	_chain_pending_edge = -1
	_transition_first = {}
	_curve_points.clear()
	_replace_rect_from = Vector3.INF
	_dragging = false
	_dragging_handle = HandleId.NONE
	_dragging_arm.clear()
	_cross_first_edge = -1
	_line_first = {}
	_popup_mark = null
	_drag_grab = Vector3.ZERO
	_drag_started = false
	_preview.visible = false
	_hide_curve_preview()
	# @AI:WHY replace lives inside the line tool: leaving it must disarm the sub-mode
	if _replace_active and tool != RoadHUD.Tool.LINE:
		_replace_active = false
		hud.set_replace_mode(false)
	# @AI:WHY drop the selection: absorb mode needs a clean pick, not a stale inspector
	if tool == RoadHUD.Tool.EYEDROPPER:
		_selected_node = -1
		_selected_edge = -1
		_selected_lane = -1
	hud.close_marking_popup()
	# @AI:WHY clear on every switch: a stale cyan band or vertex would outlive its tool
	if builder != null:
		builder.set_hover_lane(-1)
		builder.set_selected_lane(-1)
		builder.set_hover_marking(0)
		builder.set_hover_anchor({})
		builder.set_hover_paint(null)
		builder.set_pending_anchor({})
		builder.set_show_anchors(tool == RoadHUD.Tool.LINE)
	hud.highlight_marking_row(0)
	_update_info()
	_update_markers()


# @AI:FN <=_unhandled_input keyboard tool actions ; mirrors hud button state
func _set_tool(tool: int) -> void:
	hud.set_tool(tool)
	_on_tool_changed(tool)



# @AI:BLOCK tags=history,undo,redo
# @AI:FN <=_unhandled_input edit_undo, hud.undo_requested ; rolls the graph back one step
func _history_undo() -> void:
	if not _history.undo(graph):
		hud.set_info("没有可撤销的操作")
		_sync_history_buttons()
		return
	_after_history_jump("已撤销")


# @AI:FN <=_unhandled_input edit_redo, hud.redo_requested ; rolls the graph forward one step
func _history_redo() -> void:
	if not _history.redo(graph):
		hud.set_info("没有可重做的操作")
		_sync_history_buttons()
		return
	_after_history_jump("已重做")


# @AI:FN <=_history_undo, _history_redo ; a restored graph invalidates every cached id
func _after_history_jump(message: String) -> void:
	_cancel_chain()
	_clear_selection()
	_update_markers()
	_update_info()
	hud.set_info(message)
	_sync_history_buttons()



# @AI:BLOCK tags=camera,focus,jump
# @AI:FN <=_unhandled_input focus_selected ; centre the orbit on the selection or the network
func _focus_selected() -> void:
	if camera_rig == null:
		return
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		camera_rig.focus_on(graph.nodes[_selected_node], minf(camera_rig.distance, 120.0))
		hud.set_info("视角已聚焦节点 #%d" % _selected_node)
		return
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		var edge := graph.edges[_selected_edge]
		var mid := (graph.nodes[edge.a] + graph.nodes[edge.b]) * 0.5
		camera_rig.focus_on(mid, minf(camera_rig.distance, 140.0))
		hud.set_info("视角已聚焦路段 #%d" % _selected_edge)
		return
	_focus_network()


# @AI:FN <=_unhandled_input focus_network ; frame the whole road network
func _focus_network() -> void:
	if camera_rig == null:
		return
	if graph.nodes.is_empty():
		hud.set_info("路网为空,无内容可聚焦")
		return
	var first: Vector3 = graph.nodes.values()[0]
	var bounds := Rect2(Vector2(first.x, first.z), Vector2.ZERO)
	for nid in graph.nodes:
		var point: Vector3 = graph.nodes[nid]
		bounds = bounds.expand(Vector2(point.x, point.z))
	var flat_center := bounds.get_center()
	var centre := Vector3(flat_center.x, 0.0, flat_center.y)
	var radius := maxf(bounds.size.x, bounds.size.y) * 0.5
	var fit := clampf(radius * 2.4, 60.0, CameraRig.ZOOM_MAX)
	camera_rig.focus_on(centre, fit)
	hud.set_info("已全览路网 %.0f x %.0f m" % [bounds.size.x, bounds.size.y])



# @AI:BLOCK tags=process,preview,hover,measure
# @AI:FN per-frame hover + build preview (no graph writes)
# @AI:WHY gui_get_hovered_control gates the ray: mouse over HUD must not move 3D preview
func _process(_delta: float) -> void:
	if hud == null or camera_rig == null:
		return
	# @AI:WHY first: autosave keeps ticking even while the cursor is over the HUD
	_tick_autosave()
	# @AI:WHY idle gate: a still cursor over a still camera must not sweep every polyline each frame
	if not _hover_stale():
		return
	var blocked := get_viewport().gui_get_hovered_control() != null
	var hit := PointHit.miss() if blocked else _mouse_ground_point()
	# @AI:VAR preview start: a committed anchor node or the pending split point on asphalt
	var preview_from := Vector3.INF
	if _tool == RoadHUD.Tool.BUILD:
		if _is_curve_mode() and not _curve_points.is_empty():
			preview_from = _curve_points[0]
		elif _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
			preview_from = graph.nodes[_chain_anchor]
		elif _chain_pending_edge != -1:
			preview_from = _chain_pending_point
		elif _build_mode == BuildMode.Kind.TRANSITION and not _transition_first.is_empty():
			var arm_node := int(_transition_first.get("node", -1))
			if arm_node != -1 and graph.nodes.has(arm_node):
				preview_from = graph.nodes[arm_node]
			else:
				preview_from = _transition_first.get("point", Vector3.INF)
	if hit.is_hit() and preview_from.is_finite():
		var target := _snap_target(hit.point)
		var destination := graph.nodes[target] if target != -1 else _snap_point(hit.point)
		# @AI:WHY shift lock and constraints travel through one helper: preview == landing
		if target == -1:
			destination = _resolve_build_point(destination)
		var ghost := _build_preview_points(preview_from, destination)
		if ghost.is_empty():
			_hide_curve_preview()
			_update_preview(preview_from, destination)
		else:
			# @AI:WHY curved ghost: an arc must not be previewed as a straight box
			_preview.visible = false
			_update_curve_preview(ghost, _build_width())
			# @AI:WHY curve modes measure the chord: the cursor is the running end point
			_update_measure(preview_from, destination)
	else:
		_preview.visible = false
		_hide_curve_preview()
		hud.set_measure("")
	if _tool == RoadHUD.Tool.LINE and builder != null and not blocked:
		# @AI:WHY every frame: the vertex under the cursor must follow the mouse like a handle
		var anchor: Dictionary = {}
		var paint: PaintMark = null
		if hit.is_hit():
			anchor = builder.pick_paint_anchor(hit.point, ANCHOR_PICK)
			if anchor.is_empty():
				paint = builder.pick_marking(hit.point, MARK_PICK)
		# @AI:WHY popup mark: the clicked paint keeps its cyan band while the editor is open
		if paint == null:
			paint = _popup_mark
		builder.set_hover_anchor(anchor)
		builder.set_hover_paint(paint)
		_sync_marking_hover_visual(paint)
	if hit.is_hit() and _tool != RoadHUD.Tool.LINE:
		# @AI:WHY delete snaps the ring onto the node it would erase: the dozer has no ribbon
		var hover_point := _snap_point(hit.point)
		if _tool == RoadHUD.Tool.DELETE:
			var dozer_node := graph.nearest_node(hit.point, NODE_PICK)
			if dozer_node != -1:
				hover_point = graph.nodes[dozer_node]
		_hover_marker.visible = true
		_hover_marker.position = hover_point + Vector3(0.0, HOVER_LIFT, 0.0)
	else:
		_hover_marker.visible = false
	_update_gizmo_hover(hit, blocked)
	# @AI:VAR eyedropper hover: ribbon highlight only, the graph stays untouched
	if _tool == RoadHUD.Tool.EYEDROPPER and builder != null:
		builder.set_selected_edge(_eyedropper.probe_edge(hit.point) if hit.is_hit() and _eyedropper != null else -1)


# @AI:FN <=_process ; repick gate: cursor, camera pose, view size, shift and graph edits invalidate
# @AI:WHY a full pick sweep per idle frame costs more than the whole hover readout is worth
func _hover_stale() -> bool:
	var camera := camera_rig.get_camera()
	var cam_xf := camera.global_transform if camera != null else Transform3D()
	var view := get_viewport().get_visible_rect().size
	var px := get_viewport().get_mouse_position()
	var shift := Input.is_key_pressed(KEY_SHIFT)
	if not _hover_dirty and px == _hover_px and shift == _hover_shift and view == _hover_view and cam_xf == _hover_cam:
		return false
	_hover_dirty = false
	_hover_px = px
	_hover_shift = shift
	_hover_view = view
	_hover_cam = cam_xf
	return true


# @AI:FN <=_process ; ghost box between chain anchor and cursor/nearest node
func _update_preview(from: Vector3, to: Vector3) -> void:
	var delta := to - from
	var length := delta.length()
	if length < PREVIEW_MIN_LENGTH:
		_preview.visible = false
		hud.set_measure("")
		return
	_preview.visible = true
	_preview.position = (from + to) * 0.5 + Vector3(0.0, PREVIEW_LIFT, 0.0)
	_preview.rotation.y = atan2(delta.x, delta.z)
	_preview.scale = Vector3(_build_width() * PREVIEW_WIDTH_RATIO, 1.0, length)
	_update_measure(from, to)


# @AI:FN <=_update_preview ; live length + bearing readout while a leg is previewed
func _update_measure(from: Vector3, to: Vector3) -> void:
	var delta := to - from
	var length := Vector2(delta.x, delta.z).length()
	var bearing := fposmod(rad_to_deg(atan2(delta.x, delta.z)), 360.0)
	var suffix := ("  ·  Shift 吸附 %d°" % int(ANGLE_SNAP_STEP_DEG)) if Input.is_key_pressed(KEY_SHIFT) else ""
	hud.set_measure("长度 %.1f m  ·  方位 %.1f°%s" % [length, bearing, suffix])



# @AI:BLOCK tags=input,keyboard,mouse
# @AI:FN input hub: mouse buttons -> clicks/drag; keys -> tool/selection commands
# @AI:WHY handle drag takes priority over node drag: handles sit on top of the edge
func _unhandled_input(event: InputEvent) -> void:
	_hover_dirty = true
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				var hit := _ground_point_at(mb.position)
				if not hit.is_hit():
					return
				_press_px = mb.position
				# @AI:WHY remember the press corner: replace mode turns a drag into a box pick
				if _tool == RoadHUD.Tool.LINE and _replace_active:
					_replace_rect_from = _snap_point(hit.point)
				# @AI:WHY begin here and commit on release: press..drag..release is one history step
				_history.begin(graph)
				_handle_left_click(hit.point)
			else:
				_dragging = false
				_dragging_handle = HandleId.NONE
				_dragging_arm.clear()
				_drag_grab = Vector3.ZERO
				_drag_started = false
				# @AI:WHY box pick runs before the commit: the whole drag lands in one undo step
				if _replace_rect_from.is_finite():
					var box_from := _replace_rect_from
					_replace_rect_from = Vector3.INF
					var release_hit := _ground_point_at(mb.position)
					if release_hit.is_hit() and builder != null:
						var box_to := _snap_point(release_hit.point)
						if box_from.distance_to(box_to) > RoadReplace.MIN_RECT_SIZE:
							var rect := RoadReplace.ground_rect(box_from, box_to)
							_apply_replace(RoadReplace.edges_in_rect(graph, Callable(builder, "get_edge_curve"), rect))
				_history.commit(graph, "mouse")
				_sync_history_buttons()
				_refresh_network_stats()
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				# @AI:WHY pending: a right click that never travels keeps its old cancel behaviour
				_radial_anchor = mb.position
				_radial_pending = true
				_radial_shown = false
			else:
				# @AI:WHY gate on press: a right release whose press belonged to the HUD is ignored
				if _radial_pending:
					_release_right_click(mb.position)
	elif event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		# @AI:WHY radial gate first: a right drag owns the motion until the button is released
		if _radial_pending:
			if not _radial_shown and motion.position.distance_to(_radial_anchor) > RADIAL_OPEN_THRESHOLD_PX:
				_radial_shown = true
				hud.radial_open(_radial_anchor)
			if _radial_shown:
				hud.radial_move(motion.position)
			return
		# @AI:VAR arm gizmo drag first: it outranks node drag while a junction is selected
		if _dragging_arm.is_active():
			var arm_hit := _ground_point_at(motion.position)
			if arm_hit.is_hit():
				_apply_arm_drag(arm_hit.point)
			return
		# @AI:VAR handle drag branch: emits set_edge_curve, returns before node drag
		if _dragging_handle != HandleId.NONE and _selected_edge != -1 and graph.edges.has(_selected_edge):
			var hit := _ground_point_at(motion.position)
			if hit.is_hit():
				var controls := builder.get_edge_control_points(_selected_edge)
				if controls != null:
					var offset_a := controls.ctrl_a - controls.p0
					var offset_b := controls.ctrl_b - controls.p3
					# @AI:WHY seed both handles from auto curve on first drag
					if _dragging_handle == HandleId.A:
						offset_a = hit.point - controls.p0
					else:
						offset_b = hit.point - controls.p3
					graph.set_edge_curve(_selected_edge, offset_a, offset_b)
			return
		if _dragging and _selected_node != -1 and _tool == RoadHUD.Tool.SELECT:
			# @AI:WHY threshold: press-release selects; only a real drag moves the node
			if not _drag_started:
				if motion.position.distance_to(_press_px) < DRAG_THRESHOLD_PX:
					return
				_drag_started = true
			var hit := _ground_point_at(motion.position)
			if hit.is_hit():
				# @AI:WHY grab offset: the click point, not the node centre, must stay under the cursor
				graph.move_node(_selected_node, _snap_point(hit.point + _drag_grab))
	elif event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo:
			return
		# @AI:WHY before tool keys: focus must work in every tool without a mode switch
		if event.is_action_pressed("focus_selected"):
			_focus_selected()
			return
		if event.is_action_pressed("focus_network"):
			_focus_network()
			return
		# @AI:WHY first: undo/redo must win over tool shortcuts sharing the same keys
		if event.is_action_pressed("edit_undo"):
			_history_undo()
			return
		if event.is_action_pressed("edit_redo"):
			_history_redo()
			return
		if event.is_action_pressed("cancel"):
			# @AI:WHY wheel first: Esc aborts the pick without touching chain or selection
			if _radial_shown:
				_radial_shown = false
				_radial_pending = false
				hud.radial_close()
				return
			# @AI:WHY Esc first closes the paint popup, a second press clears the selection
			if _popup_mark != null:
				_popup_mark = null
				hud.close_marking_popup()
				hud.highlight_marking_row(0)
				hud.highlight_junction_marking_row("")
			_cancel_chain()
			_clear_selection()
			_update_markers()
			_update_info()
		elif event.is_action_pressed("delete_selected"):
			_delete_selection()
		elif event.is_action_pressed("tool_build"):
			_set_tool(RoadHUD.Tool.BUILD)
		elif event.is_action_pressed("tool_select"):
			_set_tool(RoadHUD.Tool.SELECT)
		elif event.is_action_pressed("tool_delete"):
			_set_tool(RoadHUD.Tool.DELETE)
		elif event.is_action_pressed("tool_split"):
			_set_tool(RoadHUD.Tool.SPLIT)
		elif event.is_action_pressed("tool_cross"):
			_set_tool(RoadHUD.Tool.CROSS)
		elif event.is_action_pressed("tool_line"):
			_set_tool(RoadHUD.Tool.LINE)
		elif event.is_action_pressed("tool_merge"):
			_set_tool(RoadHUD.Tool.MERGE)



# @AI:BLOCK tags=click,fsm
# @AI:FN <=_unhandled_input left press ; tool dispatch table
func _handle_left_click(point: Vector3) -> void:
	Log.begin_trace("tool:%s" % _tool_name(_tool))
	Log.info("left click tool=%s point=(%.1f, %.1f)" % [_tool_name(_tool), point.x, point.z], "main", "_handle_left_click")
	match _tool:
		RoadHUD.Tool.BUILD:
			# @AI:WHY same snap as the preview: what the ghost shows is what gets built
			_build_click(_resolve_build_point(point))
		RoadHUD.Tool.SELECT:
			_select_click(point)
		RoadHUD.Tool.DELETE:
			_delete_click(point)
		RoadHUD.Tool.SPLIT:
			_split_click(point)
		RoadHUD.Tool.CROSS:
			_cross_click(point)
		RoadHUD.Tool.LINE:
			_line_click(point)
		RoadHUD.Tool.MERGE:
			_merge_click(point)
		RoadHUD.Tool.EYEDROPPER:
			_eyedropper_click(point)



# @AI:BLOCK tags=input,radial.wheel
# @AI:FN <=_unhandled_input right release ; a shown wheel runs its slot, else the old cancel
func _release_right_click(point: Vector2) -> void:
	var shown := _radial_shown
	_radial_pending = false
	_radial_shown = false
	if shown:
		# @AI:WHY replay the release point: the wheel FSM only answers to the last cursor sample
		hud.radial_move(point)
		var action := hud.radial_action()
		hud.radial_close()
		_apply_radial_action(action)
		return
	# @AI:WHY right-click first ends chain, second clears selection (two-stage cancel)
	if _chain_anchor != -1 or _chain_pending_edge != -1:
		_cancel_chain()
	else:
		_clear_selection()
		_update_markers()
		_update_info()


# @AI:FN <=_release_right_click ; LINE from level 0, SPLIT/MERGE from the node group ring
func _apply_radial_action(action: int) -> void:
	match action:
		RoadRadialMenu.Action.LINE:
			_set_tool(RoadHUD.Tool.LINE)
		RoadRadialMenu.Action.SPLIT:
			_set_tool(RoadHUD.Tool.SPLIT)
		RoadRadialMenu.Action.MERGE:
			_set_tool(RoadHUD.Tool.MERGE)
		_:
			return
	Log.info("radial action %d -> %s" % [action, _tool_name(_tool)], "main", "_apply_radial_action")



# @AI:BLOCK tags=build,extend.chain
# @AI:FN build tool: snap target then chain edge through every auto junction
# @AI:WHY chain never closes on _chain_anchor itself: duplicate edges are rejected silently
# @AI:WHY transition mode owns both clicks: no anchor and no chain while it is active
func _build_click(point: Vector3) -> void:
	Log.debug("build click point=(%.1f, %.1f) anchor=%d pending_edge=%d mode=%d" % [point.x, point.z, _chain_anchor, _chain_pending_edge, _build_mode], "main", "_build_click")
	if _build_mode == BuildMode.Kind.TRANSITION:
		_transition_click(point)
		return
	# @AI:WHY curve modes own every click: points are staged, nothing is built before the last
	if _is_curve_mode():
		_curve_click(point)
		return
	# @AI:WHY weld first: a junction beside an existing node leaves an untrimmable sliver
	# @AI:WHY skipped while preserving: collapsing nearby nodes bends the roads they anchor
	if _auto_junction and not _preserve_curves:
		var keep: PackedInt32Array = []
		if _chain_anchor != -1:
			keep.append(_chain_anchor)
		graph.weld_nearby(RoadTopology.AUTO_WELD_RADIUS, keep)
	# @AI:WHY deferred split: the confirming click performs the surgery the preview announced
	# @AI:WHY the confirming click already shows the leg: it feeds the junction arm reach test
	if _chain_pending_edge != -1:
		var start := _build_target(_chain_pending_point, point)
		_chain_pending_edge = -1
		if start == -1:
			return
		_chain_anchor = start
	if _chain_anchor == -1:
		_chain_anchor = _begin_anchor(point)
		Log.info("build anchor=%d" % _chain_anchor, "main", "_build_click")
		_update_info()
		return
	var target := _build_target(point)
	if target == -1:
		Log.warn("build target rejected at (%.1f, %.1f)" % [point.x, point.z], "main", "_build_click")
		return
	if target != _chain_anchor:
		var reach := _create_chain(_chain_anchor, target)
		Log.info("chain built -> node=%d" % reach, "main", "_build_click")
		# @AI:WHY drop the anchor: straight mode builds one road per click pair, never chains
		_chain_anchor = -1
	_update_info()


# @AI:FN <=_build_click first click ; node anchor, or a previewed split on existing asphalt
# @AI:WHY no graph surgery here: splitting on the first click deformed the road before confirm
func _begin_anchor(point: Vector3) -> int:
	var node_id := _snap_target(point)
	if node_id != -1:
		return node_id
	if _auto_junction and builder != null:
		var edge_id := builder.pick_edge_at(point, EDGE_PICK)
		if edge_id != -1:
			_chain_pending_edge = edge_id
			_chain_pending_point = point
			return -1
	return _build_target(point)


# @AI:FN <=right click, Esc, tool switch ; drops the chain and any pending split preview
func _cancel_chain() -> void:
	_chain_anchor = -1
	_chain_pending_edge = -1
	_transition_first = {}
	_curve_points.clear()
	_preview.visible = false
	_hide_curve_preview()


# @AI:FN <=_build_click ; existing node > split road under cursor > fresh node
# @AI:WHY clicking asphalt turns into a T junction: the split node becomes the chain end
# @AI:VAR leg_hint: the confirming click of a chain, the only direction known before the leg exists
func _build_target(point: Vector3, leg_hint: Vector3 = Vector3.ZERO) -> int:
	var node_id := _snap_target(point)
	if node_id != -1:
		return node_id
	if _auto_junction and builder != null:
		var edge_id := builder.pick_edge_at(point, EDGE_PICK)
		if edge_id != -1:
			var split := _topology.split_for_junction(edge_id, point)
			if not split.is_empty():
				var split_node := int(split["node"])
				# @AI:WHY a split next to a dead end leaves a spur: lets the junction take that end
				# @AI:WHY not gated by _preserve_curves: the split node owns no curve of its own, it
				# @AI:WHY only sheds a sliver the new junction created, so nothing can be bent here
				_topology.prune_short_stubs(split_node)
				var keep: PackedInt32Array = []
				if _chain_anchor != -1:
					keep.append(_chain_anchor)
				# @AI:WHY split_node sits on the crossed road: only the opposed chain arm trims it
				var planned: Array[Vector3] = []
				if _chain_anchor != -1 and graph.nodes.has(_chain_anchor) and graph.nodes.has(split_node):
					var arm := graph.nodes[_chain_anchor] - graph.nodes[split_node]
					if arm.length() > RoadGeometry.EPS:
						planned.append(arm.normalized())
				elif _chain_anchor == -1 and graph.nodes.has(split_node):
					var hint := leg_hint - graph.nodes[split_node]
					if hint.length() > RoadGeometry.EPS:
						planned.append(hint.normalized())
				_topology.absorb_short_arms(split_node, keep, planned, _build_width() * 0.5)
				if not graph.nodes.has(split_node):
					return _chain_anchor
				return split_node
	var fresh := graph.add_node(_snap_point(point))
	if _auto_junction and builder != null:
		fresh = _attach_fresh_node(fresh)
	return fresh


# @AI:FN <=_build_target ; weld into a nearby node, else pull onto the road it touches
# @AI:WHY pick radius already covers the half width: touching the asphalt is enough for a T
func _attach_fresh_node(node_id: int) -> int:
	if graph.degree(node_id) > 0:
		return node_id
	var placed := graph.nodes[node_id]
	# @AI:WHY skipped while preserving: the fresh node is kept, only the cursor position snaps
	if not _preserve_curves:
		var neighbour := _nearest_other_node(node_id, placed, RoadTopology.AUTO_WELD_RADIUS)
		if neighbour != -1:
			graph.weld_node(node_id, neighbour)
			return neighbour
	var edge_id := builder.pick_edge_at(placed, EDGE_PICK)
	if edge_id == -1 or not graph.edges.has(edge_id):
		return node_id
	# @AI:WHY skip the leg just built: splitting it would fold the chain back on itself
	if _chain_anchor != -1 and graph.edges[edge_id].has_node(_chain_anchor):
		return node_id
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null or curve.points.size() < 2:
		return node_id
	var target := _nearest_centerline_point(curve, placed)
	graph.move_node(node_id, target)
	var split := _topology.split_for_junction(edge_id, target, node_id)
	if split.is_empty():
		graph.move_node(node_id, placed)
		return node_id
	# @AI:WHY not gated by _preserve_curves: only arms shorter than the junction body fold in,
	# @AI:WHY that degenerate sliver carries no curve worth protecting, it would just leave a spur
	_topology.prune_short_stubs(node_id)
	# @AI:WHY keep the chain anchor: welding it into this junction would kill the next leg
	var keep: PackedInt32Array = []
	if _chain_anchor != -1:
		keep.append(_chain_anchor)
	var planned: Array[Vector3] = []
	if _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
		var arm := graph.nodes[_chain_anchor] - graph.nodes[node_id]
		if arm.length() > RoadGeometry.EPS:
			planned.append(arm.normalized())
	_topology.absorb_short_arms(node_id, keep, planned, _build_width() * 0.5)
	if not graph.nodes.has(node_id):
		return _chain_anchor
	return node_id


# @AI:FN <=_attach_fresh_node ; nearest node other than the given one
func _nearest_other_node(node_id: int, placed: Vector3, radius: float) -> int:
	var best := -1
	var best_distance := radius
	for nid in graph.nodes:
		if nid == node_id:
			continue
		var distance := placed.distance_to(graph.nodes[nid])
		if distance < best_distance:
			best_distance = distance
			best = nid
	return best


# @AI:FN <=_attach_fresh_node ; XZ nearest point on the sampled centreline
func _nearest_centerline_point(curve: CurveSample, point: Vector3) -> Vector3:
	var best := point
	var best_distance := INF
	for i in range(curve.points.size() - 1):
		var a := curve.points[i]
		var ab := curve.points[i + 1] - a
		var frac := clampf((point - a).dot(ab) / maxf(ab.length_squared(), 0.000001), 0.0, 1.0)
		var candidate := a + ab * frac
		var distance := point.distance_to(candidate)
		if distance < best_distance:
			best_distance = distance
			best = candidate
	return best



# @AI:BLOCK tags=split,topology
# @AI:FN <=_handle_left_click ; split tool: insert one node at the clicked road point
func _split_click(point: Vector3) -> void:
	if builder == null:
		return
	var edge_id := builder.pick_edge_at(point, EDGE_PICK)
	if edge_id == -1:
		Log.warn("split rejected: no edge at (%.1f, %.1f)" % [point.x, point.z], "main", "_split_click")
		hud.set_info("增节点: 点击道路在点击处插入节点")
		return
	# @AI:WHY lock_tangents off: a plain split node must stay draggable with pass-through smoothing
	var split := _topology.split_edge(edge_id, point, -1, false)
	if split.is_empty():
		Log.warn("split failed edge=%d point=(%.1f, %.1f)" % [edge_id, point.x, point.z], "main", "_split_click")
		hud.set_info("此处太靠近路口或道路端点,无法切分")
		return
	Log.info("split edge=%d -> node=%d" % [edge_id, int(split["node"])], "main", "_split_click")
	_selected_node = int(split["node"])
	_selected_edge = -1
	_selected_lane = -1
	_update_markers()
	_update_info()



# @AI:BLOCK tags=merge,topology
# @AI:FN <=_handle_left_click ; fuse the two roads joined by the clicked node, dropping the node
# @AI:WHY dissolve not weld: the user merges adjacent segments, geometry of both ends stays put
func _merge_click(point: Vector3) -> void:
	if builder == null:
		return
	var node_id := graph.nearest_node(point, MERGE_PICK_RADIUS)
	if node_id == -1:
		Log.warn("merge rejected: no node near (%.1f, %.1f)" % [point.x, point.z], "main", "_merge_click")
		hud.set_info("删节点: 点击两段道路之间的节点,合为一段并删除该节点")
		return
	if graph.degree(node_id) != 2:
		Log.warn("merge rejected: node=%d degree=%d" % [node_id, graph.degree(node_id)], "main", "_merge_click")
		hud.set_info("该节点不是两段道路的连接点,无法合并")
		return
	if _topology.dissolve_node(node_id) == -1:
		Log.warn("merge failed node=%d" % node_id, "main", "_merge_click")
		hud.set_info("合并失败:两端之间已存在道路或几何非法")
		return
	Log.info("merge node=%d dissolved" % node_id, "main", "_merge_click")
	_chain_anchor = -1
	_clear_selection()
	_update_markers()
	_update_info()



# @AI:BLOCK tags=cross,topology
# @AI:FN <=_handle_left_click ; first click arms, second click joins at the crossing
func _cross_click(point: Vector3) -> void:
	if builder == null:
		return
	var edge_id := builder.pick_edge_at(point, EDGE_PICK)
	if edge_id == -1:
		Log.warn("cross rejected: no edge at (%.1f, %.1f)" % [point.x, point.z], "main", "_cross_click")
		return
	if _cross_first_edge == -1:
		_selected_node = -1
		_selected_edge = -1
		_selected_lane = -1
		_update_markers()
		_cross_first_edge = edge_id
		builder.set_selected_edge(edge_id)
		Log.info("cross armed edge=%d" % edge_id, "main", "_cross_click")
		hud.set_info("已选道路 #%d,再点击另一条道路在交叉处生成路口" % edge_id)
		return
	if edge_id == _cross_first_edge:
		Log.warn("cross rejected: same edge %d" % edge_id, "main", "_cross_click")
		hud.set_info("请选择另一条道路")
		return
	var first_edge := _cross_first_edge
	var node_id := _topology.join_edges(first_edge, edge_id, point)
	Log.info("cross join edges=%d,%d -> node=%d" % [first_edge, edge_id, node_id], "main", "_cross_click")
	_cross_first_edge = -1
	builder.set_selected_edge(-1)
	if node_id == -1:
		Log.warn("cross failed: no intersection between %d and %d" % [first_edge, edge_id], "main", "_cross_click")
		hud.set_info("两条道路没有可用的交叉点,无法生成路口")
		return
	_selected_node = node_id
	_selected_edge = -1
	_selected_lane = -1
	_update_markers()
	_update_info()



# @AI:BLOCK tags=line.tool,paint
# @AI:FN <=_handle_left_click ; two vertex picks become one custom paint link
# @AI:INVARIANT vertices come from transition faces and junction arm faces alike
func _line_click(point: Vector3) -> void:
	if builder == null:
		return
	# @AI:WHY replace owns every click while it is armed: no vertex pick, no popup
	if _replace_active:
		_replace_click(point)
		return
	var anchor := builder.pick_paint_anchor(point, ANCHOR_PICK)
	if anchor.is_empty():
		if _line_first.is_empty():
			var paint := builder.pick_marking(point, MARK_PICK)
			if paint != null:
				_open_marking_popup(paint, point)
				return
			# @AI:WHY empty ground: a click away from paint dismisses the quick editor
			_popup_mark = null
			hud.close_marking_popup()
			hud.highlight_marking_row(0)
			hud.highlight_junction_marking_row("")
			hud.set_info("设置标线: 点击青色顶点选起点,再点另一个顶点连线\n顶点涵盖过渡段与路口端面,类型与弧度在顶部可选\n悬停标线高亮,点击可快捷改类型\n右键或 Esc 取消")
		else:
			hud.set_info("已选起点顶点,再点击另一个青色顶点完成连线\n右键或 Esc 取消")
		return
	if _line_first.is_empty():
		_popup_mark = null
		hud.close_marking_popup()
		_line_first = anchor
		builder.set_pending_anchor(anchor)
		_update_info(false)
		return
	var first := _line_first
	_line_first = {}
	builder.set_pending_anchor({})
	if int(first["node"]) == int(anchor["node"]) and int(first["group"]) == int(anchor["group"]) and int(first["index"]) == int(anchor["index"]):
		hud.set_info("起点与终点是同一个顶点,请点击另一个顶点")
		return
	var created := builder.add_custom_line(first, anchor, _line_form, _line_color, _line_pattern)
	Log.info("custom line created=%s form=%d pattern=%d color=%d" % [str(created), _line_form, _line_pattern, _line_color], "main", "_line_click")
	_update_info(false)
	if created:
		hud.set_info("连线已创建,再次点击同一对顶点即可删除\n类型与弧度在顶部可选")
	else:
		hud.set_info("已删除该连线")


# @AI:FN <=_line_click replace branch ; one click swaps the road under the cursor
func _replace_click(point: Vector3) -> void:
	var edge_id := builder.pick_edge_at(point, EDGE_PICK)
	if edge_id == -1:
		hud.set_info("道路替换: 点击道路直接替换,或按住左键拖出选框批量替换")
		return
	_apply_replace(PackedInt32Array([edge_id]))


# @AI:FN select tool: handle hit first, then node, then edge
# @AI:WHY handle radius 2.4m in XZ: forgiving pick without stealing node clicks far away
func _select_click(point: Vector3) -> void:
	var arm := _try_pick_arm_handle(point)
	if arm != null:
		_begin_arm_drag(arm)
		return
	if _selected_edge != -1 and graph.edges.has(_selected_edge) and builder != null:
		var controls := builder.get_edge_control_points(_selected_edge)
		if controls != null:
			if RoadGeometry.flat_distance(point, controls.ctrl_a) < CONTROL_HANDLE_PICK:
				_dragging_handle = HandleId.A
				_dragging = false
				return
			if RoadGeometry.flat_distance(point, controls.ctrl_b) < CONTROL_HANDLE_PICK:
				_dragging_handle = HandleId.B
				_dragging = false
				return
	_dragging_handle = HandleId.NONE
	var node_id := graph.nearest_node(point, NODE_PICK)
	if node_id != -1:
		_selected_node = node_id
		_selected_edge = -1
		_selected_lane = -1
		_dragging = true
		_drag_started = false
		# @AI:WHY store the offset on press: the node must not jump to the cursor
		_drag_grab = graph.nodes[node_id] - point
	else:
		if builder != null:
			var paint := builder.pick_marking(point, MARK_PICK)
			var owner := _paint_owner_node(paint, point)
			if owner != -1:
				_select_node_for_paint(owner)
				return
		_selected_node = -1
		_selected_edge = graph.nearest_edge(point, EDGE_PICK)
		_selected_lane = 0
		_dragging = false
		_drag_grab = Vector3.ZERO
	_update_markers()
	_update_info()



# @AI:BLOCK tags=arm.drag,gizmo
# @AI:FN <=_unhandled_input motion ; absolute mapping from the captured anchor
# @AI:INVARIANT lateral offsets stay untouched: only the slide is user driven
func _apply_arm_drag(point: Vector3) -> void:
	var delta := point - _dragging_arm.anchor
	_dragging_arm.slide = clampf(delta.dot(_dragging_arm.outward) - ARM_SLIDE_GAP, 0.0, ARM_SLIDE_LIMIT)
	graph.set_edge_end_offset(_dragging_arm.edge_id, _dragging_arm.at_b, _dragging_arm.lateral, _dragging_arm.slide)
	if _selected_node != -1:
		hud.set_junction_arms(_build_junction_arms(_selected_node))


# @AI:FN delete tool: node first (cascades its edges), then edge
func _delete_click(point: Vector3) -> void:
	var node_id := graph.nearest_node(point, NODE_PICK)
	if node_id != -1:
		Log.info("delete node=%d" % node_id, "main", "_delete_click")
		graph.remove_node(node_id)
		_clear_selection()
		_update_markers()
		_update_info()
		return
	var edge_id := graph.nearest_edge(point, EDGE_PICK)
	if edge_id != -1:
		Log.info("delete edge=%d" % edge_id, "main", "_delete_click")
		graph.remove_edge_cascade(edge_id)
		_clear_selection()
		_update_markers()
		_update_info()
	else:
		Log.debug("delete miss at (%.1f, %.1f)" % [point.x, point.z], "main", "_delete_click")


# @AI:FN <=delete_selected action ; node branch wins over edge branch
func _delete_selection() -> void:
	_history.begin(graph)
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		Log.info("delete selection node=%d" % _selected_node, "main", "_delete_selection")
		graph.remove_node(_selected_node)
		_clear_selection()
		_update_markers()
		_update_info()
	elif _selected_edge != -1 and graph.edges.has(_selected_edge):
		Log.info("delete selection edge=%d" % _selected_edge, "main", "_delete_selection")
		graph.remove_edge_cascade(_selected_edge)
		_selected_edge = -1
		_selected_lane = -1
		_update_markers()
		_update_info()
	_history.commit(graph, "delete")
	_sync_history_buttons()


# @AI:FN <=hud.curve_reset_requested ; drops manual offsets, auto tangents take over
func _on_curve_reset_requested() -> void:
	_history.begin(graph)
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		graph.reset_edge_curve(_selected_edge)
		_update_markers()
	_history.commit(graph, "curve.reset")
	_sync_history_buttons()


# @AI:BLOCK tags=pick,eyedropper,template
# @AI:FN <=_handle_left_click ; absorb one object, then build with its deep copy
# @AI:WHY auto switch to build: the absorbed template is only useful while placing roads
func _eyedropper_click(point: Vector3) -> void:
	if _eyedropper == null:
		return
	if not _eyedropper.pick_at(point):
		hud.set_info("吸管: 此处没有可吸取的物体\n点击一条道路吸收它的全部参数")
		return
	_road_template = _eyedropper.road_template()
	Log.info("eyedropper picked: %s" % _eyedropper.snapshot_label(), "main", "_eyedropper_click")
	_selected_node = -1
	_selected_edge = -1
	_selected_lane = -1
	_set_tool(RoadHUD.Tool.BUILD)
	hud.set_info("%s\n已载入建造参数,左键放置同参数道路" % _eyedropper.snapshot_label())


# @AI:BLOCK tags=build.bar,handlers,replace,curve.build,curve.cross
# @AI:FN <=_build_click curve branch ; staged clicks of the arc and complex curve modes
# @AI:SCHEMA curve stages: ARC start + quadratic ctrl + end ; COMPLEX start + 2 ctrl + end
# @AI:INVARIANT no graph write until the last click: cancel leaves the network untouched
# @AI:SYNC road_topology.gd:curve_crossings
func _curve_click(point: Vector3) -> void:
	var need: int = BuildMode.CLICKS[_build_mode]
	_curve_points.append(point)
	if _curve_points.size() < need:
		_update_info()
		return
	var start := _curve_points[0]
	var end := _curve_points[need - 1]
	var offsets: PackedVector3Array
	if _build_mode == BuildMode.Kind.ARC:
		offsets = BuildMode.quadratic_to_cubic(start, _curve_points[1], end)
	else:
		offsets = BuildMode.cubic_offsets(start, _curve_points[1], _curve_points[2], end)
	_curve_points.clear()
	_hide_curve_preview()
	# @AI:WHY _build_target on both ends: it splits exactly, _begin_anchor would defer a split
	_chain_pending_edge = -1
	var from_node := _build_target(start)
	var to_node := _build_target(end)
	if from_node == -1 or to_node == -1 or from_node == to_node:
		hud.set_info("%s: 起点与终点无效,请重新点击" % BuildMode.LABELS[_build_mode])
		_update_info()
		return
	var ends := _cleanup_junction_ends(from_node, to_node)
	if ends.size() < 2:
		hud.set_info("%s: 端点被路口吸收,请换一个位置" % BuildMode.LABELS[_build_mode])
		_update_info()
		return
	# @AI:WHY sample from the welded ends: a cleanup weld may move a face, and only the drawn curve counts
	# @AI:WHY gated by _auto_junction: with the toggle off the build must never split the roads it flies over
	var skip: PackedInt32Array = [int(ends[0]), int(ends[1])]
	# @AI:VAR split targets along the new curve: crossed-road splits plus reused junction nodes
	var targets: Array[Dictionary] = []
	if _auto_junction:
		var from_pos := graph.nodes[int(ends[0])]
		var to_pos := graph.nodes[int(ends[1])]
		var samples := BuildMode.sample_curve(from_pos, from_pos + offsets[0], to_pos + offsets[1], to_pos, BuildMode.TRANSITION_SAMPLE)
		var crossings := _topology.curve_crossings(samples, skip)
		# @AI:WHY apply_crossings writes node into every surviving record: both sources merge into one list
		_topology.apply_crossings(crossings, skip)
		for record in crossings:
			if record.has("node") and graph.nodes.has(int(record["node"])):
				targets.append({"ta": float(record["ta"]), "node": int(record["node"])})
		targets.append_array(_topology.node_hits_on_curve(samples, skip))
		_topology.sort_targets_by_ta(targets)
	var edge_id := _add_edge(int(ends[0]), int(ends[1]))
	if edge_id == -1:
		return
	graph.set_edge_curve(edge_id, offsets[0], offsets[1])
	# @AI:WHY pieces stay ordered along the curve: each split only re-cuts the piece holding its node,
	# @AI:WHY and de Casteljau keeps the shape, so the curve is never re-derived
	var pieces: Array[int] = [edge_id]
	for target in targets:
		var node_id := int(target["node"])
		if not graph.nodes.has(node_id):
			continue
		var pos: Vector3 = graph.nodes[node_id]
		for i in pieces.size():
			var split := _topology.split_for_junction(pieces[i], pos, node_id)
			if split.is_empty():
				continue
			pieces[i] = int(split["lower"])
			pieces.insert(i + 1, int(split["upper"]))
			break
	for target in targets:
		var nid := int(target["node"])
		if graph.nodes.has(nid):
			_topology.absorb_inside_trim(nid, skip)
	var current := edge_id
	if not pieces.is_empty():
		current = pieces[pieces.size() - 1]
	_selected_edge = current if graph.edges.has(current) else -1
	_selected_node = -1
	_selected_lane = 0
	_update_markers()
	_update_info()
	# @AI:WHY report the surviving upper half: crossing splits drop the original edge id
	var shown := _selected_edge if _selected_edge != -1 else edge_id
	hud.set_info("%s #%d 已生成" % [BuildMode.LABELS[_build_mode], shown])


# @AI:FN <=_build_click transition branch ; two end picks become one connector
# @AI:WHY confirm only on the second pick: the first click never mutates the graph
func _transition_click(point: Vector3) -> void:
	if _transition_first.is_empty():
		var arm := _pick_road_arm(point, false)
		if arm.is_empty():
			hud.set_info("过渡曲线: 点击一条道路的端点附近\n先选第一条道路,再选第二条道路")
			return
		_transition_first = arm
		_update_info()
		return
	var first := _transition_first
	var second := _pick_road_arm(point, true)
	_transition_first = {}
	_hide_curve_preview()
	if second.is_empty():
		hud.set_info("过渡曲线: 第二个端点无效,请重新选择")
		_update_info()
		return
	var from_node := _resolve_arm_node(first)
	if from_node == -1:
		hud.set_info("过渡曲线: 第一个端点无法落点,请重新选择")
		_update_info()
		return
	var resolved := first.duplicate()
	resolved["node"] = from_node
	_connect_transition(resolved, second)


# @AI:FN <=_transition_click ; tangent aligned cubic between both chosen ends
# @AI:INVARIANT existing roads keep their control points: only a new edge is added
# @AI:WHY no automatic junction here by design: a transition only joins its two picked ends, so it
# @AI:WHY never splits roads it happens to fly over (unlike the arc/complex build in _curve_click)
func _connect_transition(first: Dictionary, second: Dictionary) -> void:
	var from_node := int(first["node"])
	var to_node := int(second["node"])
	if not graph.nodes.has(from_node) or not graph.nodes.has(to_node) or from_node == to_node:
		hud.set_info("过渡曲线: 两个端点无效或重合,请重新选择")
		return
	if graph.edge_between(from_node, to_node) != -1:
		hud.set_info("这两个端点之间已有道路,无需过渡段")
		return
	# @AI:WHY before the connector lands: both split ends are junctions now and short stubs must fold
	var ends := _cleanup_junction_ends(from_node, to_node)
	if ends.is_empty():
		hud.set_info("过渡曲线: 端点已被路口吸收,请重新选择")
		return
	from_node = int(ends[0])
	to_node = int(ends[1])
	var edge_id := _add_edge(from_node, to_node)
	if edge_id == -1:
		return
	var p0 := graph.nodes[from_node]
	var p3 := graph.nodes[to_node]
	var chord := p3 - p0
	var leave_a: Vector3 = first.get("dir", Vector3.ZERO)
	var leave_b: Vector3 = second.get("dir", Vector3.ZERO)
	# @AI:WHY mirror a free arm: either travel side works, the one facing the peer avoids a loop
	if first.get("free", false) and leave_a.dot(chord) < 0.0:
		leave_a = -leave_a
	if second.get("free", false) and leave_b.dot(-chord) < 0.0:
		leave_b = -leave_b
	# @AI:WHY G2 solve: doc section 2-3 shapes C or S from the endpoint curvatures
	var plan := BuildMode.transition_g2(p0, p3, leave_a, leave_b, float(first.get("kappa", 0.0)), float(second.get("kappa", 0.0)))
	var offsets: PackedVector3Array = plan["offsets"]
	graph.set_edge_curve(edge_id, offsets[0], offsets[1])
	# @AI:WHY tangents from the same offsets: a split of this connector must keep its shape
	var tangent_a := offsets[0].normalized() if offsets[0].length() > RoadGeometry.EPS else chord.normalized()
	var tangent_b := offsets[1].normalized() if offsets[1].length() > RoadGeometry.EPS else -chord.normalized()
	graph.set_edge_tangents(edge_id, tangent_a, tangent_b)
	_selected_edge = edge_id
	_selected_node = -1
	_selected_lane = 0
	_update_markers()
	_update_info()
	var shape_name := "C 型" if int(plan["shape"]) == BuildMode.Shape.C else "S 型"
	hud.set_info("过渡段 #%d 已生成 · %s · 原道路曲线未改动" % [edge_id, shape_name])


# @AI:FN <=_replace_click, box release ; belongs to the caller mouse transaction
func _apply_replace(edge_ids: PackedInt32Array) -> void:
	if _replace_preset == null:
		hud.set_info("道路替换: 先在顶部选择目标道路类型")
		return
	if edge_ids.is_empty():
		hud.set_info("道路替换: 这个范围内没有道路")
		return
	var applied := RoadReplace.apply_many(graph, edge_ids, _replace_preset, _replace_keep_width)
	_update_info()
	hud.set_info("已替换 %d 条道路为 %s,走向与曲线保持不变" % [applied, _replace_preset.name])


# @AI:FN <=hud.build_mode_changed ; switching mode drops the pending transition pick
func _on_build_mode_changed(mode: int) -> void:
	_build_mode = clampi(mode, 0, BuildMode.COUNT - 1)
	_hover_dirty = true
	_transition_first = {}
	_cancel_chain()
	_update_info()
	hud.set_info("建造模式: %s\n%s" % [BuildMode.LABELS[_build_mode], BuildMode.TIPS[_build_mode]])


# @AI:FN <=hud.build_constraint_toggled ; live toggle, the next preview already honours it
func _on_build_constraint_toggled(kind: int, on: bool) -> void:
	_hover_dirty = true
	_build_constraints.set_on(kind, on)
	var hint := _build_constraints.hint()
	hud.set_info(hint if not hint.is_empty() else "约束已全部关闭,落点自由")


# @AI:FN <=hud.build_constraint_value_changed ; angle and spacing live values
func _on_build_constraint_value_changed(kind: int, value: float) -> void:
	_hover_dirty = true
	if kind == BuildConstraint.Kind.FIXED_ANGLE:
		_build_constraints.set_angle(value)
	else:
		_build_constraints.set_distance(value)


# @AI:FN <=hud.preserve_curves_toggled ; off restores the legacy nearby-node weld only
# @AI:WHY short arm absorb is no longer gated: this switch only protects a road from being bent
func _on_preserve_curves_toggled(on: bool) -> void:
	_preserve_curves = on
	if on:
		hud.set_info("已开启曲线保护: 新建道路只做精确切分,不改动现有道路走向")
	else:
		hud.set_info("已关闭曲线保护: 路口会把相近节点焊接在一起")


# @AI:FN <=hud.road_preset_selected ; the chosen card becomes the next road template
func _on_road_preset_selected(preset_id: String) -> void:
	var preset := _find_preset(preset_id)
	if preset == null:
		return
	_set_build_preset(preset)
	_hover_dirty = true
	hud.set_values(preset.width, preset.sidewalk_left, preset.sidewalk_right)
	_update_info()
	hud.set_info("已选用 %s · %s\n左键放置同参数道路" % [preset.name, preset.summary()])


# @AI:FN <=_on_road_preset_selected, _on_replace_preset_selected ; id lookup
func _find_preset(preset_id: String) -> RoadPreset:
	for preset in hud.build_presets():
		if preset.id == preset_id:
			return preset
	return null


# @AI:FN <=hud.road_preset_save_requested ; current selection or defaults become a card
func _on_road_preset_save_requested() -> void:
	var stamp := "自定义 %d" % (Time.get_ticks_msec() % 1000)
	var preset: RoadPreset
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		preset = RoadPreset.from_edge(graph.edges[_selected_edge], stamp, RoadPreset.CATEGORY_CUSTOM)
	else:
		preset = RoadPreset.from_defaults(_road_defaults, null, stamp, RoadPreset.CATEGORY_CUSTOM)
	hud.add_build_preset(preset)
	_set_build_preset(preset)
	hud.set_info("已保存预设 %s,并设为当前道路类型" % preset.name)


# @AI:FN <=hud.replace_mode_toggled ; arms click and box replacement, drops line picks
func _on_replace_mode_toggled(on: bool) -> void:
	_replace_active = on
	_line_first = {}
	_popup_mark = null
	hud.close_marking_popup()
	# @AI:WHY seed the first card: arming the mode must not require a dropdown pick first
	if on and _replace_preset == null:
		var presets := hud.build_presets()
		if not presets.is_empty():
			_replace_preset = presets[0]
	if builder != null:
		builder.set_pending_anchor({})
		builder.set_hover_anchor({})
	_update_info()


# @AI:FN <=hud.replace_preset_selected ; target type applied by every replacement
func _on_replace_preset_selected(preset_id: String) -> void:
	var preset := _find_preset(preset_id)
	if preset == null:
		return
	_replace_preset = preset
	hud.set_info("替换目标: %s · %s" % [preset.name, preset.summary()])


# @AI:FN <=hud.replace_keep_width_toggled ; width policy of the replacement
func _on_replace_keep_width_toggled(on: bool) -> void:
	_replace_keep_width = on
	hud.set_info("替换时保留原道路宽度" if on else "替换时按目标类型改写宽度")


# @AI:FN <=_on_tool_changed, _handle_left_click ; stable tool label for log rows
func _tool_name(tool: int) -> String:
	match tool:
		RoadHUD.Tool.BUILD:
			return "build"
		RoadHUD.Tool.SELECT:
			return "select"
		RoadHUD.Tool.DELETE:
			return "delete"
		RoadHUD.Tool.SPLIT:
			return "split"
		RoadHUD.Tool.CROSS:
			return "cross"
		RoadHUD.Tool.LINE:
			return "line"
		RoadHUD.Tool.MERGE:
			return "merge"
		RoadHUD.Tool.EYEDROPPER:
			return "eyedropper"
	return "unknown(%d)" % tool
