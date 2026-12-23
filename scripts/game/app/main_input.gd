class_name RoadBuilderInput
extends RoadBuilderInputBuild

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part6_input|extends=input/input_build.gd|deps=input/input_select.gd,input/input_build.gd,main_ui.gd,ground_probe.gd,arm_pick.gd,chain_builder.gd,road_topology.gd,build_mode.gd,build_constraint.gd,road_replace.gd,road_preset.gd,point_util.gd,curve_util.gd,paint_mark.gd|callers=main.gd|risk=4
#@ai:split=part6/7|prev=main_ui.gd|next=main.gd
#@ai:chain=input/input_select.gd,input/input_build.gd,main_input.gd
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
	_cancel_pointer_gestures()
	_cancel_chain()
	_batch.ids.clear()
	_road_overlay.clear()
	_lane_active = false
	Log.info("tool switch -> %s" % _tool_name(tool), "main", "_on_tool_changed")
	# @AI:WHY single writer: toolbar buttons emit the intent, only this handler mirrors the HUD state
	hud.set_tool(tool)
	# @AI:WHY close the open transaction: a lost mouse release must not merge into the next tool
	_end_edit("mouse")
	_sync_history_buttons()
	if _tool == RoadHUD.Tool.BUILDING or tool == RoadHUD.Tool.BUILDING:
		_clear_selection()
		_buildings.activate(tool == RoadHUD.Tool.BUILDING)
	_tool = tool
	if _topology != null:
		_topology.build_kind = _build_kind() if tool == RoadHUD.Tool.BUILD else -1
	if tool == RoadHUD.Tool.BUILD:
		if (graph.edges.has(_selected_edge) and graph.edges[_selected_edge].kind != _build_kind()) \
				or (graph.nodes.has(_selected_node) and not graph.node_accepts_kind(_selected_node, _build_kind())):
			_clear_selection()
	_hover_dirty = true
	_cancel_guide_click()
	_chain_anchor = -1
	_chain_pending_edge = -1
	_transition_first = {}
	_curve_points.clear()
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
	if _buildings.has_draft():
		_buildings.command("cancel")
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
	if hud.is_junction_editor_open():
		return
	if event is InputEventKey and hud.is_editing_text():
		return
	if _tool == RoadHUD.Tool.BUILDING and _building_input(event):
		get_viewport().set_input_as_handled()
		return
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
				var hit := _build_hit_at(mb.position) if _tool == RoadHUD.Tool.BUILD else _ground_point_at(mb.position)
				if not hit.is_hit():
					return
				if _tool == RoadHUD.Tool.SELECT and (mb.shift_pressed or mb.ctrl_pressed) and not _guide_edit:
					_begin_batch_pick(mb.position, hit.point)
					return
				if _tool == RoadHUD.Tool.SELECT:
					_select_click(hit.point)
					return
				# Defer replacement until release so a drag cannot apply the first road twice.
				if _tool == RoadHUD.Tool.LINE and _replace_active:
					_replace_rect_from = hit.point
					_batch.begin_box(mb.position)
					return
				# Single-click tools must finish even when the mouse is later released over the HUD.
				_begin_edit()
				_handle_left_click(hit.point)
				graph.seed_pending_transition_guides()
				_end_edit("mouse")
				_refresh_network_stats()
			elif _shape_drag_active():
				_preview_shape(mb.position)
				_finish_shape_drag(true)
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
		# @AI:WHY first: undo/redo must win over tool shortcuts sharing the same keys
		# @AI:WHY exact_match: a ctrl-only undo action would otherwise also match the ctrl+shift redo chord
		if event.is_action_pressed(&"edit_redo", false, true):
			_history_redo()
			return
		if event.is_action_pressed(&"edit_undo", false, true):
			_history_undo()
			return
		if key.ctrl_pressed or key.alt_pressed or key.meta_pressed:
			return
		if event.is_action_pressed(&"focus_selected"):
			_focus_selected()
		elif event.is_action_pressed(&"focus_network"):
			_focus_network()
		elif event.is_action_pressed(&"cancel"):
			_cancel_step(false)
		elif event.is_action_pressed(&"delete_selected"):
			_delete_selection()
		elif event.is_action_pressed(&"tool_build"):
			_set_tool(RoadHUD.Tool.BUILD)
		elif event.is_action_pressed(&"tool_building"):
			_set_tool(RoadHUD.Tool.BUILDING)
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


func _building_input(event: InputEvent) -> bool:
	if event is InputEventMouseButton:
		if event.button_index == MOUSE_BUTTON_RIGHT:
			if event.pressed:
				_buildings.command("back")
			return true
		if event.button_index == MOUSE_BUTTON_LEFT:
			if event.pressed:
				var camera := camera_rig.get_camera()
				var hit := GroundProbe.ground_point_at(camera, event.position)
				if hit.is_hit():
					_buildings.click(PointUtil.point_to_xz(hit.point), camera, event.position)
			return true
	if event is InputEventKey and event.pressed and not event.echo:
		if event.ctrl_pressed or event.alt_pressed or event.meta_pressed:
			return false
		match event.keycode:
			KEY_ENTER, KEY_KP_ENTER:
				if _buildings.mode == "draw":
					_buildings.command("preview")
				elif _buildings.mode == "preview":
					_buildings.command("confirm")
			KEY_R:
				if _buildings.mode == "template":
					_buildings.command("rotate")
			KEY_ESCAPE:
				_buildings.command("cancel")
			KEY_DELETE:
				if _buildings.mode == "select":
					_buildings.command("remove")
			_:
				return false
		return true
	return false


# @AI:BLOCK tags=click,fsm
# @AI:FN <=_unhandled_input left press ; tool dispatch table
func _handle_left_click(point: Vector3) -> void:
	Log.begin_trace("tool:%s" % _tool_name(_tool))
	Log.info("left click tool=%s point=(%.1f, %.1f)" % [_tool_name(_tool), point.x, point.z], "main", "_handle_left_click")
	match _tool:
		RoadHUD.Tool.BUILD:
			_confirm_build(point)
			return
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
	_replace_rect_from = Vector3.INF
	_batch.cancel_box()
	hud.hide_selection_box()
	if _radial_pending:
		_radial_pending = false
		_radial_shown = false
		hud.radial_close()


# A gesture that began on the road must also finish over a docked panel.
func _input(event: InputEvent) -> void:
	var dragging := _shape_drag_active() or _batch.box_start.is_finite() or _road_overlay.dragging()
	var cancel_drag: bool = event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_RIGHT
	if dragging and (cancel_drag or event.is_action_pressed(&"cancel")):
		_cancel_pointer_gestures()
		get_viewport().set_input_as_handled()
		return
	if _shape_drag_active():
		if event is InputEventKey and event.pressed and (event.is_action_pressed(&"edit_undo") or event.is_action_pressed(&"edit_redo") or event.is_action_pressed(&"delete_selected")):
			_finish_shape_drag(false)
			return
		if event is InputEventMouseMotion or (event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed):
			_unhandled_input(event)
			get_viewport().set_input_as_handled()
		return
	if _radial_pending and event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_RIGHT and not event.pressed:
		_release_right_click(event.position)
		get_viewport().set_input_as_handled()
		return
	if not dragging:
		return
	if event is InputEventMouseMotion:
		if _batch.box_start.is_finite():
			if _replace_rect_from.is_finite() and _batch.box_start.distance_to(event.position) < drag_threshold_px:
				hud.hide_selection_box()
			else:
				hud.show_selection_box(_batch.update_box(event.position))
		else:
			_road_overlay.move(event.position)
			_road_overlay.preview(builder.get_edge_curve(_selected_edge), graph.edges[_selected_edge],
				_road_overlay.field(), -1, _road_overlay.value, _lock_width)
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		if _replace_rect_from.is_finite():
			_finish_replace(event.position)
		elif _batch.box_start.is_finite():
			_selected_edge = _batch.finish_box(graph, builder, camera_rig.get_camera(), event.position)
			hud.hide_selection_box()
			_show_batch()
		else:
			_road_overlay.move(event.position)
			_finish_parameter_drag(true)
	get_viewport().set_input_as_handled()


func _finish_replace(screen: Vector2) -> void:
	var start := _replace_rect_from
	_replace_rect_from = Vector3.INF
	hud.hide_selection_box()
	_begin_edit()
	if _batch.box_start.distance_to(screen) < drag_threshold_px:
		_batch.cancel_box()
		_replace_click(start)
	else:
		# Use the same projected centreline test as Shift-selection, including rotated views.
		var roads := _batch.edges_in_box(graph, builder, camera_rig.get_camera(), screen)
		_batch.cancel_box()
		_apply_replace(roads)
	_settle_junction_groups()
	graph.seed_pending_transition_guides()
	_end_edit("mouse")
	_refresh_network_stats()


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
		hud.show_selection_box(_batch.begin_box(screen))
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
	var confirmed := action != HudRadialMenu.Action.NONE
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
		HudRadialMenu.Action.MARKINGS:
			hud.open_section(RoadHUD.Tab.MARKINGS)
		HudRadialMenu.Action.LINE:
			_set_tool(RoadHUD.Tool.LINE)
			if _replace_active:
				_on_replace_mode_toggled(false)
				hud.set_replace_mode(false)
		HudRadialMenu.Action.SPLIT:
			_set_tool(RoadHUD.Tool.SPLIT)
		HudRadialMenu.Action.MERGE:
			_set_tool(RoadHUD.Tool.MERGE)
		HudRadialMenu.Action.GUIDE:
			_toggle_guide_edit()
		HudRadialMenu.Action.LANES:
			hud.open_section(RoadHUD.Tab.LANES)
		HudRadialMenu.Action.KIND:
			hud.open_lane_kind()
		HudRadialMenu.Action.ELEVATION:
			hud.open_section(RoadHUD.Tab.ELEVATION)
		HudRadialMenu.Action.SIGNALS:
			hud.open_section(RoadHUD.Tab.SIGNAL)
		HudRadialMenu.Action.SHAPE:
			hud.open_section(RoadHUD.Tab.JUNCTION)
		HudRadialMenu.Action.REPLACE:
			_set_tool(RoadHUD.Tool.LINE)
			_on_replace_mode_toggled(true)
			hud.set_replace_mode(true)
		HudRadialMenu.Action.COPY:
			_eyedropper_click(_wheel_point)
		HudRadialMenu.Action.DELETE:
			_delete_selection()
		HudRadialMenu.Action.DIRECTION:
			if graph.edges.has(_selected_edge) and _selected_lane >= 0:
				var current := graph.edges[_selected_edge].lane_group.lanes[_selected_lane]
				_on_lane_forward_changed(_selected_lane, not current.forward)
		HudRadialMenu.Action.INSERT:
			_on_lane_add_requested()
		HudRadialMenu.Action.REMOVE:
			_on_lane_remove_requested()
		HudRadialMenu.Action.BUILD:
			_set_tool(RoadHUD.Tool.BUILD)
		HudRadialMenu.Action.SELECT:
			_set_tool(RoadHUD.Tool.SELECT)
		HudRadialMenu.Action.PICK:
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
func _copy_road_params() -> void:
	if not _eyedropper.pick_road(_selected_edge):
		_set_tool(RoadHUD.Tool.EYEDROPPER)
		return
	_build_from_snapshot()


# @AI:FN <=_handle_left_click ; absorb one object, then build with its deep copy
# @AI:WHY auto switch to build: the absorbed template is only useful while placing roads
func _eyedropper_click(point: Vector3) -> void:
	if _eyedropper == null:
		return
	if not _eyedropper.pick_at(point):
		hud.set_info("吸管: 此处没有可吸取的物体\n点击一条道路吸收它的全部参数")
		return
	_build_from_snapshot()


func _build_from_snapshot() -> void:
	_set_build_preset(null)
	_road_template = _eyedropper.road_template()
	Log.info("eyedropper picked: %s" % _eyedropper.snapshot_label(), "main", "_eyedropper_click")
	_clear_selection()
	if _tool == RoadHUD.Tool.BUILD:
		_cancel_chain()
		_topology.build_kind = _build_kind()
		_update_markers()
		_update_info()
	else:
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
		RoadHUD.Tool.BUILDING:
			return "building"
	return "unknown(%d)" % tool


# @AI:BLOCK tags=split,topology
# @AI:FN <=_handle_left_click ; split tool: insert one node at the clicked road point
func _split_click(point: Vector3) -> void:
	if builder == null:
		return
	var edge_id := builder.pick_edge_at(point, edge_pick, point.y)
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
	# @AI:WHY rep: one arm per member, the group is what the panel and gizmos select
	_selected_node = graph.junction_rep(int(split["node"]))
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
	var node_id := graph.nearest_node(point, merge_pick_radius)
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


# @AI:BLOCK tags=node.merge,junction.build
# @AI:FN <=_handle_left_click ; first click arms, second click fuses both nodes into one junction
# @AI:WHY no edge surgery: merge_nodes only groups the nodes, every road keeps its curve
func _node_merge_click(point: Vector3) -> void:
	if builder == null:
		return
	var node_id := graph.nearest_node(point, merge_pick_radius)
	if node_id == -1:
		Log.warn("node merge rejected: no node near (%.1f, %.1f)" % [point.x, point.z], "main", "_node_merge_click")
		hud.set_info("合并节点: 点击道路节点,先后点两个节点合成一个路口")
		return
	if _node_merge_first == -1:
		_node_merge_first = node_id
		_selected_node = graph.junction_rep(node_id)
		_selected_edge = -1
		_selected_lane = -1
		_update_markers()
		_update_info()
		Log.info("node merge armed node=%d" % node_id, "main", "_node_merge_click")
		return
	if node_id == _node_merge_first:
		hud.set_info("请选择另一个节点")
		return
	var first := _node_merge_first
	_node_merge_first = -1
	var rep := graph.merge_nodes(first, node_id)
	if rep == -1:
		Log.warn("node merge failed: %d+%d" % [first, node_id], "main", "_node_merge_click")
		hud.set_info("无法合并:已属路口、分属两个路口、存在直连道路、道路不足三条或高差过大")
		return
	Log.info("node merge nodes=%d,%d -> rep=%d" % [first, node_id, rep], "main", "_node_merge_click")
	_selected_node = rep
	_selected_edge = -1
	_selected_lane = -1
	_update_markers()
	_update_info()
	hud.set_info("节点 #%d 与 #%d 已合并为路口 #%d" % [first, node_id, rep])


# @AI:BLOCK tags=line.tool,paint
# @AI:FN <=_handle_left_click ; two vertex picks become one custom paint link
# @AI:INVARIANT vertices come from transition faces and junction arm faces alike
func _line_click(point: Vector3) -> void:
	if builder == null:
		return
	var anchor := builder.pick_paint_anchor(point, anchor_pick)
	if anchor.is_empty():
		if _line_first.is_empty():
			var paint := builder.pick_marking(point, mark_pick)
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
