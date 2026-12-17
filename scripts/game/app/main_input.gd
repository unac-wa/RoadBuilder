class_name RoadBuilderInput
extends RoadBuilderInputTopology

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part6_input|extends=input/input_topology.gd|deps=input/input_guide.gd,input/input_paint.gd,input/input_select.gd,input/input_delete.gd,input/input_build.gd,input/input_topology.gd,main_ui.gd,ground_probe.gd,arm_pick.gd,chain_builder.gd,road_topology.gd,build_mode.gd,build_constraint.gd,road_replace.gd,road_preset.gd,point_util.gd,curve_util.gd,paint_mark.gd|callers=main.gd|risk=4
#@ai:split=part6/7|prev=main_ui.gd|next=main.gd
#@ai:chain=input/input_guide.gd,input/input_paint.gd,input/input_select.gd,input/input_delete.gd,input/input_build.gd,input/input_topology.gd,main_input.gd
#@ai:tags=input,tool.fsm,input.radial,junction.drag,member.drag,guide.edit,guide.edit.radial,guide.line,lane.arrow,split,merge,cross,line.tool,delete,eyedropper,curve.build,transition,replace,measure,focus,build.height,height.gate,tool.hud.sync
# @AI:INVARIANT full interaction invariants + pick radii live in main_base.gd (part 2)
# @AI:INVARIANT selection is read-only until drag release, guide links commit on click
# @AI:INVARIANT arm gizmo drag outranks member drag, member drag outranks node drag
# @AI:HAZARD every handler assumes the selection ids were validated by graph.changed


# @AI:FN <=hud_base.gd:tool_changed ; clears chain/drag/handle state on any tool switch
var _right_press_time := 0
var _hover_lane_index := -1
var _wheel_point := Vector3.INF
var _wheel_edge := -1
var _wheel_node := -1


func _on_tool_changed(tool: int) -> void:
	if tool == _tool:
		hud.set_tool(tool)
		return
	if _shape_drag_active():
		_finish_shape_drag(false)
	_cancel_chain()
	_batch.cancel_box()
	_batch.ids.clear()
	_road_overlay.clear()
	_lane_active = false
	Log.info("tool switch -> %s" % _tool_name(tool), "main", "_on_tool_changed")
	# @AI:WHY single writer: toolbar buttons emit the intent, only this handler mirrors the HUD state
	hud.set_tool(tool)
	# @AI:WHY close the open transaction: a lost mouse release must not merge into the next tool
	_end_edit("mouse")
	_sync_history_buttons()
	_tool = tool
	_hover_dirty = true
	_cancel_guide_click()
	_chain_anchor = -1
	_chain_pending_edge = -1
	_transition_first = {}
	_curve_points.clear()
	_replace_rect_from = Vector3.INF
	_dragging = false
	_dragging_handle = HandleId.NONE
	_dragging_arm.clear()
	_node_merge_first = -1
	_line_first = {}
	_popup_mark = null
	_drag_grab = Vector3.ZERO
	_drag_member = -1
	_dragging_member = -1
	_member_grab = Vector3.ZERO
	_drag_started = false
	_preview.visible = false
	_hide_curve_preview()
	# @AI:WHY replace lives inside the line tool: leaving it must disarm the sub-mode
	if _replace_active and tool != RoadHUD.Tool.LINE:
		_replace_active = false
		hud.set_replace_mode(false)
	# @AI:WHY drop the selection: absorb and node merge need a clean pick, not a stale inspector
	if tool == RoadHUD.Tool.EYEDROPPER or tool == RoadHUD.Tool.NODE_MERGE:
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
	var points := PackedVector2Array()
	for nid in graph.nodes:
		points.append(PointUtil.point_to_xz(graph.nodes[nid]))
	var bounds := PointUtil.compute_aabb_2d(points)
	var flat_center := bounds.get_center()
	var centre := Vector3(flat_center.x, 0.0, flat_center.y)
	var radius := maxf(bounds.size.x, bounds.size.y) * 0.5
	var fit := clampf(radius * 2.4, 60.0, CameraRig.ZOOM_MAX)
	camera_rig.focus_on(centre, fit)
	hud.set_info("已全览路网 %.0f x %.0f m" % [bounds.size.x, bounds.size.y])


# @AI:BLOCK tags=input,keyboard,mouse
# @AI:FN input hub: mouse buttons -> clicks/drag; keys -> tool/selection commands
# @AI:WHY handle drag takes priority over node drag: handles sit on top of the edge
func _unhandled_input(event: InputEvent) -> void:
	# @AI:WHY orbit drags own the cursor: no hover repick is needed for them
	if not (event is InputEventMouseMotion and camera_rig != null and camera_rig.is_orbiting()):
		_hover_dirty = true
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				_press_px = mb.position
				if _tool == RoadHUD.Tool.SELECT and not _guide_edit and not (mb.shift_pressed or mb.ctrl_pressed) and graph.edges.has(_selected_edge):
					var camera := camera_rig.get_camera()
					var node_handle := _road_overlay.node_handle_at(camera, mb.position)
					if node_handle >= 0:
						var selected_road := graph.edges[_selected_edge]
						var node_id := selected_road.a if node_handle == 0 else selected_road.b
						_select_click(graph.nodes[node_id])
						_hover_dirty = true
						return
					var curve_handle := _road_overlay.curve_handle_at(camera, mb.position)
					if curve_handle >= 0 and _begin_curve_handle_drag(curve_handle):
						return
					if _road_overlay.begin(camera, mb.position, graph.edges[_selected_edge], graph):
						return
				# @AI:WHY 建造落点用建造高度: 新节点的高程由建造栏决定, 光标必须投在同一层
				var aim_height := _build_aim_height() if _tool == RoadHUD.Tool.BUILD else NAN
				var hit := _ground_point_at(mb.position, aim_height)
				if not hit.is_hit():
					return
				if _tool == RoadHUD.Tool.SELECT and (mb.shift_pressed or mb.ctrl_pressed) and not _guide_edit:
					_begin_batch_pick(mb.position, hit.point)
					return
				if _tool == RoadHUD.Tool.SELECT:
					_select_click(hit.point)
					return
				# @AI:WHY remember the press corner: replace mode turns a drag into a box pick
				if _tool == RoadHUD.Tool.LINE and _replace_active:
					_replace_rect_from = _snap_point(hit.point)
				# @AI:WHY begin here and commit on release: press..drag..release is one history step
				_begin_edit()
				_handle_left_click(hit.point)
				# @AI:WHY after the surgery: a node just turned into a junction must not keep a straight pipe
				graph.seed_pending_transition_guides()
			else:
				if _shape_drag_active():
					_preview_shape(mb.position)
					_finish_shape_drag(true)
					return
				if _tool == RoadHUD.Tool.SELECT:
					return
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
				# @AI:WHY release-side surgery: replace and box pick build roads after the press seed
				graph.seed_pending_transition_guides()
				_end_edit("mouse")
				_sync_history_buttons()
				_refresh_network_stats()
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				_right_press_time = Time.get_ticks_msec()
				_radial_anchor = mb.position
				_radial_pending = true
				_radial_shown = false
	elif event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		# @AI:WHY radial gate first: a right drag owns the motion until the button is released
		if _radial_pending:
			if not _radial_shown and motion.position.distance_to(_radial_anchor) > radial_open_threshold_px:
				_open_context_wheel()
			if _radial_shown:
				hud.radial_move(motion.position)
			return
		if _shape_drag_active():
			_preview_shape(motion.position)
			return
		# @AI:WHY lane link click owns the motion: only the yellow hint curve follows, no node drag
		if not _guide_click_row.is_empty():
			var guide_hit := _ground_point_at(motion.position)
			if guide_hit.is_hit():
				set_guide_hover_point(guide_hit.point)
			return
	elif event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo:
			return
		if _build_key(key):
			get_viewport().set_input_as_handled()
			return
		# @AI:WHY before tool keys: focus must work in every tool without a mode switch
		if event.is_action_pressed(&"focus_selected"):
			_focus_selected()
			return
		if event.is_action_pressed(&"focus_network"):
			_focus_network()
			return
		# @AI:WHY first: undo/redo must win over tool shortcuts sharing the same keys
		# @AI:WHY exact_match: a ctrl-only undo action would otherwise also match the ctrl+shift redo chord
		if event.is_action_pressed(&"edit_redo", false, true):
			_history_redo()
			return
		if event.is_action_pressed(&"edit_undo", false, true):
			_history_undo()
			return
		if event.is_action_pressed(&"cancel"):
			_cancel_step(false)
		elif event.is_action_pressed(&"delete_selected"):
			_delete_selection()
		elif event.is_action_pressed(&"tool_build"):
			_set_tool(RoadHUD.Tool.BUILD)
		elif event.is_action_pressed(&"tool_select"):
			_set_tool(RoadHUD.Tool.SELECT)
		elif event.is_action_pressed(&"tool_delete"):
			_set_tool(RoadHUD.Tool.DELETE)
		elif event.is_action_pressed(&"tool_split"):
			_set_tool(RoadHUD.Tool.SPLIT)
		elif event.is_action_pressed(&"tool_node_merge"):
			_set_tool(RoadHUD.Tool.NODE_MERGE)
		elif event.is_action_pressed(&"tool_line"):
			_set_tool(RoadHUD.Tool.LINE)
		elif event.is_action_pressed(&"tool_merge"):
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
		RoadHUD.Tool.NODE_MERGE:
			_node_merge_click(point)
		RoadHUD.Tool.LINE:
			_line_click(point)
		RoadHUD.Tool.MERGE:
			_merge_click(point)
		RoadHUD.Tool.EYEDROPPER:
			_eyedropper_click(point)
	# @AI:WHY after the tool ran: the surgery of this click is complete, the groups are settled once
	_settle_junction_groups()


func _cancel_pointer_gestures() -> void:
	if _shape_drag_active():
		_finish_shape_drag(false)
	_finish_parameter_drag(false)
	_batch.cancel_box()
	if _radial_pending:
		_radial_pending = false
		_radial_shown = false
		hud.radial_close()


# A gesture that began on the road must also finish over a docked panel.
func _input(event: InputEvent) -> void:
	if _shape_drag_active():
		if event is InputEventKey and event.pressed and (event.is_action_pressed(&"edit_undo") or event.is_action_pressed(&"edit_redo") or event.is_action_pressed(&"delete_selected")):
			_finish_shape_drag(false)
			return
		if event.is_action_pressed(&"cancel"):
			_finish_shape_drag(false)
			get_viewport().set_input_as_handled()
			return
		if event is InputEventMouseMotion or (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed):
			_unhandled_input(event)
			get_viewport().set_input_as_handled()
			return
	if _radial_pending and event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and not event.pressed:
		_release_right_click(event.position)
		get_viewport().set_input_as_handled()
		return
	if not _batch.box_start.is_finite() and not _road_overlay.dragging():
		return
	if event.is_action_pressed(&"cancel"):
		_batch.cancel_box()
		_finish_parameter_drag(false)
	elif event is InputEventMouseMotion:
		if _batch.box_start.is_finite():
			_batch.update_box(event.position)
		else:
			_road_overlay.move(event.position)
			_road_overlay.preview(builder.get_edge_curve(_selected_edge), graph.edges[_selected_edge],
				_road_overlay.field(), -1, _road_overlay.value, _lock_width)
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		if _batch.box_start.is_finite():
			_selected_edge = _batch.finish_box(graph, builder, camera_rig.get_camera(), event.position)
			_show_batch()
		else:
			_road_overlay.move(event.position)
			_finish_parameter_drag(true)
	get_viewport().set_input_as_handled()


func _finish_parameter_drag(commit: bool) -> void:
	if not _road_overlay.dragging():
		return
	var key := _road_overlay.field()
	var value := _road_overlay.value
	var changed := _road_overlay.changed_value()
	_road_overlay.clear()
	if commit and changed:
		if key == &"width":
			_on_setting_changed(value, RoadEdge.Param.WIDTH)
		else:
			_on_node_height_changed(key == &"height_b", value)
	_sync_road_overlay()


func _begin_batch_pick(screen: Vector2, point: Vector3) -> void:
	var id := builder.pick_edge_at(point, edge_pick, point.y)
	if id == -1:
		if _selected_edge >= 0 and not _batch.ids.has(_selected_edge):
			_batch.ids.append(_selected_edge)
		_batch.begin_box(hud, screen)
		return
	_selected_edge = _batch.add(_selected_edge, id)
	_show_batch()


func _show_batch() -> void:
	_selected_node = -1
	_lane_active = false
	_selected_lane = 0
	if _batch.ids.size() < 2:
		_batch.ids.clear()
	_update_markers()
	_update_info()


func _cancel_step(single_step: bool) -> void:
	if _radial_shown or _radial_pending:
		_radial_pending = false
		_radial_shown = false
		hud.radial_close()
		return
	if _shape_drag_active():
		_finish_shape_drag(false)
	elif not _guide_click_row.is_empty():
		_cancel_guide_click()
	elif _popup_mark != null:
		_popup_mark = null
		hud.close_marking_popup()
		hud.highlight_marking_row(0)
		hud.highlight_junction_marking_row("")
	elif _has_build_draft():
		if not single_step or not _back_build_step():
			_cancel_chain()
	elif not _line_first.is_empty():
		_line_first = {}
		builder.set_pending_anchor({})
	elif _node_merge_first != -1:
		_node_merge_first = -1
	elif _guide_edit:
		set_guide_edit(false)
		hud.set_junction_guide_edit(false)
	elif _lane_active:
		_lane_active = false
		_sync_lane_highlight()
	else:
		_clear_selection()
	_update_markers()
	_update_info()


func _open_context_wheel() -> void:
	_radial_shown = true
	_wheel_edge = -1
	_wheel_node = -1
	var hit := _ground_point_at(_radial_anchor)
	var mode := RoadHUD.SelectionMode.NONE
	if hit.is_hit():
		_wheel_point = hit.point
		_wheel_node = graph.nearest_node(hit.point, node_pick)
		if _wheel_node != -1:
			mode = RoadHUD.SelectionMode.JUNCTION
		else:
			_wheel_edge = builder.pick_edge_at(hit.point, edge_pick, hit.point.y)
			if _wheel_edge != -1:
				mode = RoadHUD.SelectionMode.ROAD
	hud.radial_menu.configure(mode, _lane_active and _wheel_edge == _selected_edge)
	hud.radial_open(_radial_anchor)


func _release_right_click(point: Vector2) -> void:
	_radial_pending = false
	if not _radial_shown:
		_cancel_step(true)
		return
	_radial_shown = false
	if point.distance_to(_radial_anchor) < drag_threshold_px:
		hud.radial_close()
		return
	hud.radial_move(point)
	var action := hud.radial_action()
	var confirmed := action != RoadRadialMenu.Action.NONE
	hud.radial_close(confirmed)
	if confirmed:
		_apply_radial_action(action)


func _apply_radial_action(action: int) -> void:
	if graph.edges.has(_wheel_edge) or graph.nodes.has(_wheel_node):
		var keep_lane := _lane_active and _wheel_edge == _selected_edge
		var lane := _selected_lane
		_set_tool(RoadHUD.Tool.SELECT)
		_clear_selection()
		if graph.nodes.has(_wheel_node):
			_selected_node = graph.junction_rep(_wheel_node)
		else:
			_selected_edge = _wheel_edge
			_lane_active = keep_lane
			_selected_lane = lane if keep_lane else 0
		_update_markers()
		_update_info()
	match action:
		RoadRadialMenu.Action.MARKINGS:
			hud.open_section(RoadHUD.Tab.MARKINGS)
		RoadRadialMenu.Action.LINE:
			_set_tool(RoadHUD.Tool.LINE)
			if _replace_active:
				_on_replace_mode_toggled(false)
				hud.set_replace_mode(false)
		RoadRadialMenu.Action.SPLIT:
			_set_tool(RoadHUD.Tool.SPLIT)
		RoadRadialMenu.Action.MERGE:
			_set_tool(RoadHUD.Tool.MERGE)
		RoadRadialMenu.Action.GUIDE:
			_toggle_guide_edit()
		RoadRadialMenu.Action.LANES:
			hud.open_section(RoadHUD.Tab.LANES)
		RoadRadialMenu.Action.KIND:
			hud.open_lane_kind()
		RoadRadialMenu.Action.ELEVATION:
			hud.open_section(RoadHUD.Tab.ELEVATION)
		RoadRadialMenu.Action.SIGNALS:
			hud.open_section(RoadHUD.Tab.SIGNAL)
		RoadRadialMenu.Action.SHAPE:
			hud.open_section(RoadHUD.Tab.JUNCTION)
		RoadRadialMenu.Action.REPLACE:
			_set_tool(RoadHUD.Tool.LINE)
			_on_replace_mode_toggled(true)
			hud.set_replace_mode(true)
		RoadRadialMenu.Action.COPY:
			_eyedropper_click(_wheel_point)
		RoadRadialMenu.Action.DELETE:
			_delete_selection()
		RoadRadialMenu.Action.DIRECTION:
			if graph.edges.has(_selected_edge) and _selected_lane >= 0:
				var current := graph.edges[_selected_edge].lane_group.lanes[_selected_lane]
				_on_lane_forward_changed(_selected_lane, not current.forward)
		RoadRadialMenu.Action.INSERT:
			_on_lane_add_requested()
		RoadRadialMenu.Action.REMOVE:
			_on_lane_remove_requested()
		RoadRadialMenu.Action.BUILD:
			_set_tool(RoadHUD.Tool.BUILD)
		RoadRadialMenu.Action.SELECT:
			_set_tool(RoadHUD.Tool.SELECT)
		RoadRadialMenu.Action.PICK:
			_set_tool(RoadHUD.Tool.EYEDROPPER)


# @AI:FN <=_apply_radial_action radial GUIDE ; arm or drop the lane link edit of the selected junction
# @AI:SIG emit=hud.gd:set_junction_guide_edit -> HudJunctionBus.junction_guide_edit_state_changed
func _toggle_guide_edit() -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node) or graph.junction_degree(_selected_node) < 2:
		hud.set_info("设置导向连线: 请先选中一个交口")
		return
	if _tool != RoadHUD.Tool.SELECT:
		_set_tool(RoadHUD.Tool.SELECT)
	var on := not _guide_edit
	_cancel_guide_click()
	set_guide_edit(on)
	hud.set_junction_guide_edit(on)
	if on:
		hud.set_info("编辑导向连线: 点击进口车道端点小球选中源,再点绿色目标建立对接、点橙色目标删除对接\n仅供车流模拟使用,不绘制路面标线;右键或 Esc 取消")
	else:
		_update_info()


# @AI:BLOCK tags=pick,eyedropper,template
# @AI:FN <=_handle_left_click ; absorb one object, then build with its deep copy
# @AI:WHY auto switch to build: the absorbed template is only useful while placing roads
func _eyedropper_click(point: Vector3) -> void:
	if _eyedropper == null:
		return
	if not _eyedropper.pick_at(point):
		hud.set_info("吸管: 此处没有可吸取的物体\n点击一条道路吸收它的全部参数")
		return
	_set_build_preset(null)
	_road_template = _eyedropper.road_template()
	Log.info("eyedropper picked: %s" % _eyedropper.snapshot_label(), "main", "_eyedropper_click")
	_selected_node = -1
	_selected_edge = -1
	_selected_lane = -1
	_set_tool(RoadHUD.Tool.BUILD)
	hud.set_info("%s\n已载入建造参数,左键放置同参数道路" % _eyedropper.snapshot_label())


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
		RoadHUD.Tool.NODE_MERGE:
			return "node_merge"
		RoadHUD.Tool.LINE:
			return "line"
		RoadHUD.Tool.MERGE:
			return "merge"
		RoadHUD.Tool.EYEDROPPER:
			return "eyedropper"
	return "unknown(%d)" % tool
