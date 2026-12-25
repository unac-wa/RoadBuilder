class_name RoadBuilderInputSelect
extends RoadBuilderUI

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_select|extends=main_ui.gd|deps=main_ui.gd,selection_presenter.gd,main_base.gd,road_replace.gd,road_preset.gd,road_graph.gd,road_geometry.gd|next=input/input_build.gd|risk=4
#@ai:tags=select,pick,node.drag,member.drag,arm.drag,curve.handle,junction.ring,replace,replace.rect,box.pick,road.preset,delete,node.delete,edge.delete,junction.delete

# @AI:VAR junction ring pick: the drawn ring is the pick area, radius must cover its outer edge plus margin
const NODE_RING_PICK_MARGIN := 0.5

var _drag_target := Vector3.INF
var _drag_curve: CurveSample
var _last_shape_frame := -1
var _pending_shape_screen := Vector2.INF
var _bridge_drag_error := ""


func _begin_curve_handle_drag(index: int) -> bool:
	if index < 0 or index > 1 or not graph.edges.has(_selected_edge) or builder == null:
		return false
	_drag_curve = builder.get_edge_control_points(_selected_edge)
	if _drag_curve == null:
		return false
	_dragging_handle = HandleId.A if index == 0 else HandleId.B
	_dragging = false
	_dragging_member = -1
	_drag_started = false
	return true

# @AI:FN select tool: member button, arm handle, then node or road
# @AI:WHY handle radius 2.4m in XZ: forgiving pick without stealing node clicks far away
func _select_click(point: Vector3) -> void:
	# @AI:WHY guide edit owns the press first: a ball hit never falls through to node/edge picking
	if _guide_edit:
		var picked := pick_guide_point(point, guide_pick)
		if not picked.is_empty():
			_guide_pick_click(picked)
			return
		# @AI:WHY a click on empty ground only drops the source, the current selection stays
		if not _guide_click_row.is_empty():
			_cancel_guide_click()
			return
	# @AI:WHY a fresh press always drops the old pick: a lost release must not keep it alive
	_cancel_guide_click()
	_batch.ids.clear()
	_lane_active = false
	if _popup_mark != null:
		_popup_mark = null
		hud.close_marking_popup()
	var member_id := pick_member_handle_at(camera_rig.get_camera(), _press_px)
	if member_id >= 0:
		_selected_node = graph.junction_rep(member_id)
		_selected_edge = -1
		_selected_lane = -1
		_dragging = false
		_drag_started = false
		_dragging_member = member_id
		_member_grab = graph.nodes[member_id] - point
		_update_markers()
		_update_info()
		return
	var arm := _try_pick_arm_handle(point)
	if arm != null:
		_begin_arm_drag(arm)
		return
	_dragging_handle = HandleId.NONE
	var node_id := _pick_select_node(point)
	if node_id != -1:
		# @AI:WHY rep: a member select owns the whole junction panel and gizmos
		_selected_node = graph.junction_rep(node_id)
		_selected_edge = -1
		_selected_lane = -1
		_dragging = true
		_drag_started = false
		_dragging_member = -1
		# @AI:WHY store the offset on press: the node must not jump to the cursor
		_drag_member = node_id
		_drag_grab = graph.nodes[node_id] - point
	else:
		if builder != null:
			var paint := builder.pick_marking(point, mark_pick)
			if paint != null and (_paint_owner_node(paint, point) != -1 or paint.edge == _selected_edge):
				_open_marking_popup(paint, point)
				return
			var lane := _lane_at(point)
			if lane >= 0:
				_on_lane_selected(lane)
				_push_lanes()
				hud.open_section(RoadHUD.Tab.LANES)
				return
		_selected_node = -1
		# @AI:WHY curve pick: the straight node-to-node rectangle missed bent roads and their ends
		# @AI:WHY deck gate: a road above keeps its own layer, the object below stays clickable
		_selected_edge = -1 if builder == null else builder.pick_edge_at(point, edge_pick, point.y)
		_selected_lane = 0
		_dragging = false
		_drag_grab = Vector3.ZERO
		_drag_member = -1
		_dragging_member = -1
		_member_grab = Vector3.ZERO
	_update_markers()
	_update_info()


# @AI:FN <=_select_click ; nearest node or junction centre inside the ring pick radius, -1 when none
# @AI:WHY junction centre: the selected ring sits on the group centroid, not on any member node
# @AI:WHY spatial candidates: a click must not sweep every node and every junction of a large network
# @AI:INVARIANT same strict distance test and node-before-group order as nearest_node plus the group loop
func _pick_select_node(point: Vector3) -> int:
	var radius := maxf(node_pick, NODE_RING_OUTER + NODE_RING_PICK_MARGIN)
	var best := -1
	var best_distance := radius
	for nid in graph.spatial_nodes(point, point, radius):
		var id := int(nid)
		if not graph.nodes.has(id):
			continue
		var distance := RoadGeometry.flat_distance(point, graph.nodes[id])
		if distance < best_distance:
			best_distance = distance
			best = id
	for jid in graph.spatial_groups(point, point, radius):
		var group := graph.junction_group(int(jid))
		if group == null or not graph.nodes.has(group.rep):
			continue
		var group_distance := RoadGeometry.flat_distance(point, group.center)
		if group_distance < best_distance:
			best_distance = group_distance
			best = group.rep
	return best


# Live shape edits rebuild at the road mesh pipeline's configured drag interval.
func _shape_drag_active() -> bool:
	return _dragging or _dragging_handle != HandleId.NONE or _dragging_arm.is_active() or _dragging_member != -1


func _cancel_active_shape_edit() -> void:
	if _shape_drag_active():
		_finish_shape_drag(false)


func _preview_shape(screen: Vector2) -> void:
	if not _drag_started and screen.distance_to(_press_px) < drag_threshold_px:
		return
	_pending_shape_screen = screen
	_flush_shape_preview()


# 首次移动立即生效。同帧的后续事件只保留最新位置，松手时强制提交最后一个采样。
func _flush_shape_preview(force := false) -> void:
	if not _pending_shape_screen.is_finite():
		return
	var frame := Engine.get_process_frames()
	if not force and _last_shape_frame == frame:
		return
	var screen := _pending_shape_screen
	_pending_shape_screen = Vector2.INF
	_last_shape_frame = frame
	var height := 0.0
	var member := _dragging_member if _dragging_member >= 0 else _drag_member
	if _dragging_arm.is_active():
		height = _dragging_arm.anchor.y
	elif _dragging_handle != HandleId.NONE and _drag_curve != null:
		height = _drag_curve.points[0 if _dragging_handle == HandleId.A else -1].y
	elif graph.nodes.has(member):
		height = graph.get_node_height(member)
	else:
		return
	var hit := _ground_point_at(screen, height)
	if not hit.is_hit():
		return
	_drag_started = true
	if _dragging_arm.is_active():
		var arm := _dragging_arm
		arm.slide = clampf((hit.point - arm.anchor).dot(arm.outward) - ARM_SLIDE_GAP, 0.0, ARM_SLIDE_LIMIT)
		var side := RoadGeometry.lateral(arm.outward)
		var center := arm.anchor + side * arm.lateral + arm.outward * arm.slide
		_begin_shape_history()
		graph.set_edge_end_offset(arm.edge_id, arm.at_b, arm.lateral, arm.slide)
		_road_overlay.preview_arm(center, side, graph.edges[arm.edge_id].width, arm.slide)
	elif _dragging_handle != HandleId.NONE:
		_drag_target = hit.point
		_begin_shape_history()
		var a := _drag_target if _dragging_handle == HandleId.A else _drag_curve.ctrl_a
		var b := _drag_target if _dragging_handle == HandleId.B else _drag_curve.ctrl_b
		graph.set_edge_curve(_selected_edge, a - _drag_curve.p0, b - _drag_curve.p3)
		_road_overlay.preview_curve(_drag_curve, _drag_target, _dragging_handle == HandleId.A)
	else:
		_drag_target = _snap_point(hit.point + (_member_grab if _dragging_member >= 0 else _drag_grab))
		_drag_target.y = 0.0
		_begin_shape_history()
		if _dragging_member >= 0:
			if graph.nodes.has(_dragging_member):
				graph.move_node(_dragging_member, _drag_target)
		elif _dragging and graph.nodes.has(_drag_member):
			var group := graph.junction_of(_drag_member)
			if group >= 0:
				var delta := _drag_target - graph.nodes[_drag_member]
				if not delta.is_zero_approx():
					graph.move_junction(group, delta)
			else:
				graph.move_node(_drag_member, _drag_target)
		_road_overlay.preview_node(graph, member, _drag_target, _dragging_member < 0)
	if not graph.node_heights.is_empty():
		var plans := builder.bridges.preview_edit()
		var note := _bridge_preview.show_plans(plans, graph, true)
		_bridge_drag_error = note if _bridge_preview.level == BuildHint.Level.ERROR else ""
		if not note.is_empty():
			hud.set_info(note)


func _begin_shape_history() -> void:
	if not _shape_history_open:
		_begin_edit()
		_shape_history_open = true


func _finish_shape_drag(commit: bool) -> void:
	if commit:
		_flush_shape_preview(true)
	_pending_shape_screen = Vector2.INF
	_last_shape_frame = -1
	var changed := _drag_started or _shape_history_open
	if commit and not _bridge_drag_error.is_empty():
		commit = false
		hud.set_info(_bridge_drag_error + "，已恢复原道路")
	_bridge_drag_error = ""
	_bridge_preview.clear()
	if _shape_history_open:
		if commit:
			_end_edit("mouse")
		else:
			_history.rollback(graph)
			_sync_history_buttons()
	_shape_history_open = false
	_dragging = false
	_dragging_handle = HandleId.NONE
	_dragging_arm.clear()
	_drag_member = -1
	_dragging_member = -1
	_drag_started = false
	_drag_curve = null
	_drag_target = Vector3.INF
	if changed:
		_road_overlay.clear()
		_update_markers()
		if commit:
			_update_info(false)


# @AI:FN <=_line_click replace branch ; one click swaps the road under the cursor
func _replace_click(point: Vector3) -> void:
	var edge_id := builder.pick_edge_at(point, edge_pick, point.y)
	if edge_id == -1:
		hud.set_info("道路替换: 点击道路直接替换,或按住左键拖出选框批量替换")
		return
	_apply_replace(PackedInt32Array([edge_id]))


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
	if applied < edge_ids.size():
		hud.set_info("已替换 %d 条，跳过 %d 条。相连路段不能单独切换车行与步行类型" % [applied, edge_ids.size() - applied])
		return
	hud.set_info("已替换 %d 条道路为 %s,走向与曲线保持不变" % [applied, _replace_preset.name])


# @AI:FN delete tool: node or whole junction first (cascades its edges), then edge
func _delete_click(point: Vector3) -> void:
	_cancel_guide_click()
	var node_id := graph.nearest_node(point, node_pick)
	if node_id != -1:
		# @AI:WHY junction: deleting one member alone would leave an armless hull and orphan arms
		if graph.is_junction_member(node_id):
			Log.info("delete junction jid=%d member=%d" % [graph.junction_of(node_id), node_id], "main", "_delete_click")
			graph.remove_junction(graph.junction_of(node_id))
		else:
			Log.info("delete node=%d" % node_id, "main", "_delete_click")
			graph.remove_node(node_id)
		_clear_selection()
		_update_markers()
		_update_info()
		return
	# @AI:WHY curve pick: the straight node-to-node rectangle missed bent roads and their ends
	var edge_id := -1 if builder == null else builder.pick_edge_at(point, edge_pick, point.y)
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
	# @AI:WHY before the removal: a wire pointing at a deleted lane must not survive
	_cancel_guide_click()
	_begin_edit()
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		# @AI:WHY junction: the selection holds the rep, the whole group must go with it
		if graph.is_junction_member(_selected_node):
			Log.info("delete selection junction jid=%d rep=%d" % [graph.junction_of(_selected_node), _selected_node], "main", "_delete_selection")
			graph.remove_junction(graph.junction_of(_selected_node))
		else:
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
	_end_edit("delete")
	_sync_history_buttons()
