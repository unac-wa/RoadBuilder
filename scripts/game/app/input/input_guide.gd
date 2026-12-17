class_name RoadBuilderInputGuide
extends RoadBuilderUI

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_guide|extends=main_ui.gd|deps=main_ui.gd,selection_presenter.gd,road_graph.gd,lane.gd|next=input/input_paint.gd|risk=4
#@ai:tags=guide.click,guide.line,lane.arrow,arrow.mask,transition,arrow.aggregate


# @AI:VAR arrow bit masks: one entry lane may link many exits, directions are OR-ed together
const ARROW_MASK_STRAIGHT := 1
const ARROW_MASK_LEFT := 2
const ARROW_MASK_RIGHT := 4
const ARROW_MASK_U_TURN := 8


# @AI:BLOCK tags=guide.pick,lane.arrow,arrow.mask
# @AI:FN <=Esc, tool switch, node switch, node delete, click on empty ground ; drops the pick only, never writes the graph
func _cancel_guide_click() -> void:
	if _guide_click_row.is_empty():
		return
	_guide_click_row = {}
	set_guide_click_source({})


# @AI:FN <=_select_click, _unhandled_input motion ; after a source is picked each click adds or removes one link
# @AI:INVARIANT the source survives until right click/Esc/same dot/node switch: one lane must fan out to many targets
func _guide_pick_click(row: Dictionary) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	# @AI:WHY first click only picks the source: blue source, green connectable, orange already linked
	if _guide_click_row.is_empty():
		_guide_click_row = row.duplicate()
		set_guide_click_source(_guide_click_row)
		hud.set_info("已选车道端点: 点击绿色目标建立对接, 点击橙色目标删除对接\n仅供车流模拟使用,不绘制路面标线;右键或 Esc 取消")
		return
	# @AI:WHY same dot again = cancel the source
	if _guide_endpoint_key(row) == _guide_endpoint_key(_guide_click_row):
		_cancel_guide_click()
		return
	var pair := _guide_pair(_guide_click_row, row)
	# @AI:WHY same arm or same travel direction cannot link: that dot becomes the new source and keeps its highlight
	if pair.x < 0:
		_guide_click_row = row.duplicate()
		set_guide_click_source(_guide_click_row)
		return
	# @AI:WHY the link table only: lane guidance is no longer painted, the sim reads design.guide_overrides
	_begin_edit()
	var created := graph.toggle_junction_guide_override(_selected_node, pair.x, pair.y, pair.z, pair.w)
	_refresh_guide_lane_arrow(_selected_node, pair.x, pair.y)
	# @AI:WHY chain refresh: for A -> transition -> B a change on B must walk back to A
	_propagate_guide_arrows_upstream([Vector2i(pair.x, pair.y)])
	_end_edit("guide.link")
	# @AI:WHY keep the source: one entry lane must fan out to many exits
	set_guide_click_source(_guide_click_row)
	# @AI:WHY set it before and after: _update_info may rebuild the markers, the highlight must survive that
	_update_info()
	set_guide_click_source(_guide_click_row)
	hud.set_info("已%s对接: 可继续点击其他目标\n右键或 Esc 取消当前源" % ["建立" if created else "删除"])


# @AI:FN <=_guide_arrow ; arm face outward, graph fallback for a deg-2 transition node
# @AI:WHY a transition has no hull arm face: fall back to the direction away from the other end node
func _arm_outward(nid: int, edge_id: int) -> Vector3:
	if builder != null:
		var face := builder.get_arm_face(nid, edge_id)
		if face != null:
			return face.outward
	if graph == null or not graph.nodes.has(nid) or not graph.edges.has(edge_id):
		return Vector3.ZERO
	var edge: RoadEdge = graph.edges[edge_id]
	var other := edge.b if edge.a == nid else edge.a
	if not graph.nodes.has(other):
		return Vector3.ZERO
	return RoadGeometry.arm_outward_chord(graph.nodes[nid], graph.nodes[other])


# @AI:FN <=_guide_pick_click ; turn class of both arm faces, same 45/135 deg windows as the mesh
# @AI:INVARIANT travel points into the node, out points out of it: cross.y > 0 means left
func _guide_arrow(nid: int, from_edge: int, to_edge: int) -> int:
	if builder == null:
		return Lane.Arrow.STRAIGHT
	var outward_in := _arm_outward(nid, from_edge)
	var outward_out := _arm_outward(nid, to_edge)
	if outward_in == Vector3.ZERO or outward_out == Vector3.ZERO:
		return Lane.Arrow.STRAIGHT
	var travel := -outward_in
	var out_dir := outward_out
	var angle := absf(travel.angle_to(out_dir))
	if angle < PI * 0.25:
		return Lane.Arrow.STRAIGHT
	if angle > PI * 0.75:
		return Lane.Arrow.U_TURN
	return Lane.Arrow.LEFT if travel.cross(out_dir).y > 0.0 else Lane.Arrow.RIGHT


# @AI:FN <=_guide_pick_click ; arrow of one entry lane = aggregate of every linked direction
# @AI:WHY no link left -> mask 0 -> back to AUTO
func _refresh_guide_lane_arrow(nid: int, in_edge: int, in_lane: int) -> void:
	graph.set_lane_arrow(in_edge, in_lane, _arrow_for_mask(_guide_arrow_mask(nid, in_edge, in_lane)))


# @AI:FN <=_refresh_guide_lane_arrow ; every link row of this entry lane folds into the mask
func _guide_arrow_mask(nid: int, in_edge: int, in_lane: int) -> int:
	var design: JunctionDesign = graph.get_junction_design(nid)
	if design == null:
		return 0
	var mask := 0
	var transition := graph.junction_degree(nid) == 2
	for row in design.guide_overrides:
		if int(row.x) != in_edge or int(row.y) != in_lane:
			continue
		# @AI:WHY transition aggregates the target lane arrow: A -> transition -> B is always straight, only B carries meaning
		if transition:
			mask |= _lane_arrow_mask(int(row.z), int(row.w))
			continue
		var direction := _guide_arrow(nid, in_edge, int(row.z))
		if direction == Lane.Arrow.STRAIGHT:
			mask |= ARROW_MASK_STRAIGHT
		elif direction == Lane.Arrow.LEFT:
			mask |= ARROW_MASK_LEFT
		elif direction == Lane.Arrow.RIGHT:
			mask |= ARROW_MASK_RIGHT
		elif direction == Lane.Arrow.U_TURN:
			mask |= ARROW_MASK_U_TURN
	return mask


# @AI:FN <=_guide_arrow_mask ; exit lane arrow -> direction bits, transition only
func _lane_arrow_mask(edge_id: int, lane_index: int) -> int:
	if not graph.edges.has(edge_id):
		return 0
	var edge: RoadEdge = graph.edges[edge_id]
	if lane_index < 0 or lane_index >= edge.lane_group.lanes.size():
		return 0
	return _arrow_to_mask(Lane.resolve_arrow(edge.lane_group.lanes[lane_index]))


# @AI:FN <=_lane_arrow_mask ; one arrow enum -> direction bits, 0 = no direction
func _arrow_to_mask(arrow: int) -> int:
	match arrow:
		Lane.Arrow.STRAIGHT:
			return ARROW_MASK_STRAIGHT
		Lane.Arrow.LEFT, Lane.Arrow.SLIGHT_LEFT:
			return ARROW_MASK_LEFT
		Lane.Arrow.RIGHT, Lane.Arrow.SLIGHT_RIGHT:
			return ARROW_MASK_RIGHT
		Lane.Arrow.U_TURN:
			return ARROW_MASK_U_TURN
		Lane.Arrow.LEFT_RIGHT:
			return ARROW_MASK_LEFT | ARROW_MASK_RIGHT
		Lane.Arrow.LEFT_STRAIGHT:
			return ARROW_MASK_LEFT | ARROW_MASK_STRAIGHT
		Lane.Arrow.RIGHT_STRAIGHT:
			return ARROW_MASK_RIGHT | ARROW_MASK_STRAIGHT
		Lane.Arrow.LEFT_U_TURN:
			return ARROW_MASK_LEFT | ARROW_MASK_U_TURN
		Lane.Arrow.RIGHT_U_TURN:
			return ARROW_MASK_RIGHT | ARROW_MASK_U_TURN
		Lane.Arrow.STRAIGHT_U_TURN:
			return ARROW_MASK_STRAIGHT | ARROW_MASK_U_TURN
		_:
			return 0


# @AI:FN <=_refresh_guide_lane_arrow ; bit mask -> Lane.Arrow
# @AI:WHY three or more directions have no icon: approximate with the two-way icons instead of dropping meaning
func _arrow_for_mask(mask: int) -> int:
	if mask == 0:
		return Lane.Arrow.AUTO
	if mask == ARROW_MASK_STRAIGHT:
		return Lane.Arrow.STRAIGHT
	if mask == ARROW_MASK_LEFT:
		return Lane.Arrow.LEFT
	if mask == ARROW_MASK_RIGHT:
		return Lane.Arrow.RIGHT
	if mask == ARROW_MASK_U_TURN:
		return Lane.Arrow.U_TURN
	var straight := (mask & ARROW_MASK_STRAIGHT) != 0
	var left := (mask & ARROW_MASK_LEFT) != 0
	var right := (mask & ARROW_MASK_RIGHT) != 0
	var u_turn := (mask & ARROW_MASK_U_TURN) != 0
	if left and right:
		return Lane.Arrow.LEFT_RIGHT
	if left and u_turn:
		return Lane.Arrow.LEFT_U_TURN
	if right and u_turn:
		return Lane.Arrow.RIGHT_U_TURN
	if straight and u_turn:
		return Lane.Arrow.STRAIGHT_U_TURN
	if straight and left:
		return Lane.Arrow.LEFT_STRAIGHT
	if straight and right:
		return Lane.Arrow.RIGHT_STRAIGHT
	return Lane.Arrow.AUTO
