class_name RoadBuilderInputSelect
extends RoadBuilderInputPaint

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_select|extends=input/input_paint.gd|deps=input/input_guide.gd,selection_presenter.gd,main_base.gd|next=input/input_delete.gd|risk=4
#@ai:tags=select,pick,node.drag,member.drag,arm.drag,curve.handle


# @AI:FN select tool: arm handle, control handle, member sphere, then node, then edge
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
	var arm := _try_pick_arm_handle(point)
	if arm != null:
		_begin_arm_drag(arm)
		return
	if _selected_edge != -1 and graph.edges.has(_selected_edge) and builder != null:
		var controls := builder.get_edge_control_points(_selected_edge)
		if controls != null:
			if RoadGeometry.flat_distance(point, controls.ctrl_a) < control_handle_pick:
				_dragging_handle = HandleId.A
				_dragging = false
				return
			if RoadGeometry.flat_distance(point, controls.ctrl_b) < control_handle_pick:
				_dragging_handle = HandleId.B
				_dragging = false
				return
	_dragging_handle = HandleId.NONE
	# @AI:WHY member sphere first: its click drags one junction arm, the rep drag would translate all
	var member_id := pick_member_handle(point)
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
	var node_id := graph.nearest_node(point, node_pick)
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
			var owner := _paint_owner_node(paint, point)
			if owner != -1:
				_select_node_for_paint(graph.junction_rep(owner))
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


# @AI:BLOCK tags=arm.drag,gizmo,guide.edit
# @AI:FN <=_unhandled_input motion ; absolute mapping from the captured anchor
# @AI:INVARIANT lateral offsets stay untouched: only the slide is user driven
func _apply_arm_drag(point: Vector3) -> void:
	var delta := point - _dragging_arm.anchor
	_dragging_arm.slide = clampf(delta.dot(_dragging_arm.outward) - ARM_SLIDE_GAP, 0.0, ARM_SLIDE_LIMIT)
	graph.set_edge_end_offset(_dragging_arm.edge_id, _dragging_arm.at_b, _dragging_arm.lateral, _dragging_arm.slide)
	if _selected_node != -1:
		hud.set_junction_arms(_build_junction_arms(_selected_node))
