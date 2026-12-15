class_name RoadBuilderInputTopology
extends RoadBuilderInputBuild

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_topology|extends=input/input_build.gd|deps=input/input_paint.gd,road_topology.gd,road_graph.gd|next=main_input.gd|risk=4
#@ai:tags=split,merge,node.merge,line.tool,cross,paint.anchor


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
	# @AI:WHY replace owns every click while it is armed: no vertex pick, no popup
	if _replace_active:
		_replace_click(point)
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
