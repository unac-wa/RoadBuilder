class_name RoadBuilderInputDelete
extends RoadBuilderInputSelect

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_delete|extends=input/input_select.gd|deps=input/input_guide.gd,road_graph.gd|next=input/input_build.gd|risk=4
#@ai:tags=delete,node.delete,edge.delete,junction.delete,selection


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
