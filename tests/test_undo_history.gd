extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=undo_history_selftest|deps=undo_history.gd,road_state.gd,road_graph.gd|callers=none|risk=2
#@ai:tags=test,undo,redo,history,merge,snapshot,depth.cap
# @AI:INVARIANT exits 0 only when every assertion passed
# @AI:WHY scene, not --script: RoadGraph needs the Log autoload, which --script mode skips
# @AI:FN run: godot --headless --path <project> res://tests/test_undo_history.tscn

var _failures := 0



# @AI:FN engine entry ; runs every case, then quits with the verdict
func _ready() -> void:
	_test_undo_redo()
	_test_no_change()
	_test_merge_window()
	_test_param_rollback()
	_test_rollback_preserves_live_junction()
	_test_rollback_discards_queued_guides()
	_test_batch_elevation()
	_test_reorder_references()
	_test_reorder_equal_medians()
	_test_insert_and_remove_references()
	_test_locked_type_change()
	_test_depth_cap()
	if _failures == 0:
		print("undo history: ALL PASS")
		get_tree().quit(0)
		return
	print("undo history: %d FAILURES" % _failures)
	get_tree().quit(1)



# @AI:FN fixture ; two nodes and one default edge, no mesh builder involved
func _make_graph() -> RoadGraph:
	var graph := RoadGraph.new()
	var a := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(20.0, 0.0, 0.0))
	graph.add_edge(a, b)
	return graph


# @AI:FN <=_initialize ; assertion helper, empty message never passes silently
func _check(condition: bool, message: String) -> void:
	if condition:
		return
	_failures += 1
	printerr("FAIL: %s" % message)



# @AI:FN case: one add_node transaction must roll back and forward exactly
func _test_undo_redo() -> void:
	var graph := _make_graph()
	var history := UndoHistory.new()
	var before := graph.nodes.size()
	history.begin(graph)
	graph.add_node(Vector3(10.0, 0.0, 10.0))
	history.commit(graph, "add.node")
	_check(history.can_undo(), "undo available after commit")
	_check(history.undo(graph), "undo returns true")
	_check(graph.nodes.size() == before, "undo restores node count")
	_check(history.can_redo(), "redo available after undo")
	_check(history.redo(graph), "redo returns true")
	_check(graph.nodes.size() == before + 1, "redo restores added node")
	graph.free()


# @AI:FN case: a commit without edits must not grow the stack
func _test_no_change() -> void:
	var graph := _make_graph()
	var history := UndoHistory.new()
	history.begin(graph)
	history.commit(graph, "noop")
	_check(not history.can_undo(), "noop commit leaves the stack empty")
	history.begin(graph)
	history.commit(graph, "")
	_check(not history.can_undo(), "untagged noop commit leaves the stack empty")
	graph.free()


# @AI:FN case: two same-tag edits inside the merge window collapse into one step
func _test_merge_window() -> void:
	var graph := _make_graph()
	var history := UndoHistory.new()
	var edge_id := int(graph.edges.keys()[0])
	history.begin(graph)
	graph.set_edge_param(edge_id, RoadEdge.Param.WIDTH, 16.0)
	history.commit(graph, "lane.width")
	history.begin(graph)
	graph.set_edge_param(edge_id, RoadEdge.Param.WIDTH, 18.0)
	history.commit(graph, "lane.width")
	history.undo(graph)
	_check(is_equal_approx(graph.edges[edge_id].width, RoadEdge.DEFAULT_WIDTH), "merged drag undoes to the pre-drag width")
	_check(not history.can_undo(), "merged drag leaves exactly one step")
	graph.free()


# @AI:FN case: a buried parameter edit is restored by one undo
func _test_param_rollback() -> void:
	var graph := _make_graph()
	var history := UndoHistory.new()
	var edge_id := int(graph.edges.keys()[0])
	history.begin(graph)
	graph.set_edge_param(edge_id, RoadEdge.Param.SIDEWALK_LEFT, 5.0)
	history.commit(graph, "setting.sidewalk")
	_check(is_equal_approx(graph.edges[edge_id].sidewalk_left, 5.0), "edit applied before undo")
	history.undo(graph)
	_check(is_equal_approx(graph.edges[edge_id].sidewalk_left, RoadEdge.DEFAULT_SIDEWALK), "undo restores sidewalk width")
	graph.free()


func _test_batch_elevation() -> void:
	var graph := _make_graph()
	var edge: RoadEdge = graph.edges.values()[0]
	var history := UndoHistory.new()
	history.begin(graph)
	graph.set_node_height(edge.a, 4.0)
	graph.set_node_height(edge.b, 7.0)
	history.commit(graph, "node.height")
	_check(history.undo(graph), "one undo step restores batch elevation")
	_check(graph.get_node_height(edge.a) == 0.0 and graph.get_node_height(edge.b) == 0.0, "undo restores both elevations")
	_check(not history.can_undo(), "batch elevation leaves one history step")
	_check(history.redo(graph), "batch elevation can be redone")
	_check(graph.get_node_height(edge.a) == 4.0 and graph.get_node_height(edge.b) == 7.0, "redo restores both elevations")
	graph.free()


func _test_rollback_preserves_live_junction() -> void:
	var graph := _make_graph()
	var join := 1
	graph.add_edge(join, graph.add_node(Vector3(0, 0, 30)))
	graph.add_edge(join, graph.add_node(Vector3(-30, 0, 0)))
	var history := UndoHistory.new()
	history.begin(graph)
	graph.set_node_height(join, 5.0)
	history.rollback(graph)
	_check(graph.get_node_height(join) == 0.0, "rollback restores the original height")
	_check(graph.junctions.is_empty() and graph.degree(join) == 3, "rollback preserves an ungrouped junction")
	_check(not history.can_undo() and not history.can_redo(), "rollback adds no history step")
	graph.free()


func _test_rollback_discards_queued_guides() -> void:
	var graph := _make_graph()
	var join := 2
	var end := graph.add_node(Vector3(40, 0, 0))
	var edge := graph.add_edge(join, end)
	graph.seed_pending_transition_guides()
	graph.get_junction_design(join).guide_overrides.clear()
	var history := UndoHistory.new()
	history.begin(graph)
	graph.remove_edge(edge)
	graph.add_edge(join, end)
	history.rollback(graph)
	graph.seed_pending_transition_guides()
	_check(graph.get_junction_design(join).guide_overrides.is_empty(), "rollback discards queued guides from the cancelled edit")
	graph.free()


func _test_reorder_references() -> void:
	var graph := _make_graph()
	var left: RoadEdge = graph.edges.values()[0]
	var left_id := int(graph.edges.keys()[0])
	var join := left.b
	var right_id := graph.add_edge(join, graph.add_node(Vector3(40.0, 0.0, 0.0)))
	graph.set_lane_speeds(left_id, PackedInt32Array([20, 30, 50, 70]))
	graph.set_lane_speeds(right_id, PackedInt32Array([25, 40, 60, 80]))
	graph.set_lane_kind(left_id, 2, Lane.Kind.MEDIAN_GREEN)
	graph.set_lane_kind(right_id, 0, Lane.Kind.MEDIAN_GREEN)
	graph.toggle_junction_guide_override(join, left_id, 0, right_id, 2)
	graph.toggle_junction_guide_override(join, right_id, 1, left_id, 3)
	graph.set_transition_median_link(join, left_id, 2, RoadGraph.MedianLink.PAIR, right_id, 0)
	var original := RoadState.capture(graph)
	var history := UndoHistory.new()
	history.begin(graph)
	graph.reorder_lane(left_id, 0, 3)
	graph.reorder_lane(right_id, 0, 3)
	history.commit(graph, "lane.order")
	_check(left.lane_group.speed_limits == PackedInt32Array([30, 50, 70, 20]), "moving a lane keeps its speed limit")
	_check(graph.edges[right_id].lane_group.speed_limits == PackedInt32Array([40, 60, 80, 25]), "batch reorder moves both speed limits")
	var design := graph.get_junction_design(join)
	_check(design.has_guide_override(left_id, 3, right_id, 1), "guide follows the moved lane")
	_check(design.has_guide_override(right_id, 0, left_id, 2), "guide follows neighboring lanes on both arms")
	_check(graph.get_transition_median_pairs(join) == [PackedInt32Array([left_id, 1, right_id, 3])], "median indices follow both moves")
	var reordered := RoadState.capture(graph)
	_check(history.undo(graph) and not history.can_undo(), "batch reorder creates one undo step")
	_check(RoadState.capture(graph).to_dict() == original.to_dict(), "undo restores lane, guide and median data")
	_check(history.redo(graph), "batch reorder can be redone")
	_check(RoadState.capture(graph).to_dict() == reordered.to_dict(), "redo restores lane, guide and median data")

	var record := SessionSnapshot.new()
	record.road = reordered
	var config := ConfigFile.new()
	config.set_value("slot", "snapshot", record.to_dict())
	var loaded := ConfigFile.new()
	_check(loaded.parse(config.encode_to_text()) == OK, "ConfigFile parses a saved snapshot")
	var decoded := SessionSnapshot.from_dict(loaded.get_value("slot", "snapshot", {}))
	decoded.road.apply_to(graph)
	_check(RoadState.capture(graph).to_dict() == reordered.to_dict(), "save and load preserve reordered guide and median data")
	graph.free()


func _test_reorder_equal_medians() -> void:
	var graph := _make_graph()
	var id := int(graph.edges.keys()[0])
	var edge: RoadEdge = graph.edges[id]
	graph.set_lane_kind(id, 0, Lane.Kind.MEDIAN_GREEN)
	graph.set_lane_kind(id, 1, Lane.Kind.MEDIAN_GREEN)
	_check(edge.lane_group.lanes[0].forward == edge.lane_group.lanes[1].forward, "fixture has identical medians")
	graph.set_transition_median_link(edge.b, id, 0, RoadGraph.MedianLink.NONE, -1, -1)
	var history := UndoHistory.new()
	history.begin(graph)
	graph.reorder_lane(id, 0, 1)
	history.commit(graph, "lane.order")
	_check(history.undo(graph), "reordering equal medians with a manual link can be undone")
	_check(graph.get_transition_median_pairs(edge.b) == [PackedInt32Array([id, 0, -1, -1])], "undo restores the original median slot")
	graph.free()


func _test_insert_and_remove_references() -> void:
	var graph := _make_graph()
	var left: RoadEdge = graph.edges.values()[0]
	var left_id := int(graph.edges.keys()[0])
	var join := left.b
	var right_id := graph.add_edge(join, graph.add_node(Vector3(40.0, 0.0, 0.0)))
	graph.set_lane_kind(left_id, 2, Lane.Kind.MEDIAN_GREEN)
	graph.toggle_junction_guide_override(join, left_id, 1, right_id, 2)
	graph.set_transition_median_link(join, left_id, 2, RoadGraph.MedianLink.NONE, -1, -1)
	graph.add_lane(left_id, 0)
	_check(graph.get_junction_design(join).has_guide_override(left_id, 2, right_id, 2), "inserting a lane shifts the existing guide index")
	_check(graph.get_transition_median_pairs(join) == [PackedInt32Array([left_id, 3, -1, -1])], "inserting a lane shifts the existing median index")
	graph.remove_lane(left_id, 2)
	_check(graph.get_junction_design(join).guide_overrides.is_empty(), "removing a lane clears its guide link")
	_check(graph.get_transition_median_pairs(join) == [PackedInt32Array([left_id, 2, -1, -1])], "removing a neighboring lane shifts the median index")
	graph.remove_lane(left_id, 2)
	_check(graph.get_transition_median_pairs(join).is_empty(), "removing a median clears its pairing")
	graph.free()


func _test_locked_type_change() -> void:
	var graph := _make_graph()
	var id := int(graph.edges.keys()[0])
	var edge: RoadEdge = graph.edges[id]
	var margin := edge.width - edge.lane_group.total_width()
	graph.edit_lane_shape(id, 0, Lane.Kind.MEDIAN_RAIL, 5.0, true)
	_check(edge.lane_group.lanes[0].width == Lane.RAIL_WIDTH, "rail width is fixed after changing lane type")
	_check(is_equal_approx(edge.width - edge.lane_group.total_width(), margin), "road width follows the actual lane width delta")
	graph.edit_lane_shape(id, 0, Lane.Kind.MOTOR, Lane.RAIL_WIDTH, true)
	_check(edge.lane_group.lanes[0].width == Lane.ROAD_WIDTH_MIN, "turning a rail into a travel lane restores a legal width")
	_check(is_equal_approx(edge.width - edge.lane_group.total_width(), margin), "changing back also preserves the road margin")
	graph.free()


# @AI:FN case: the stack keeps at most MAX_DEPTH steps
func _test_depth_cap() -> void:
	var graph := _make_graph()
	var history := UndoHistory.new()
	for i in UndoHistory.MAX_DEPTH + 5:
		history.begin(graph)
		graph.add_node(Vector3(float(i), 0.0, 30.0))
		history.commit(graph, "cap.%d" % i)
	var steps := 0
	while history.undo(graph) and steps <= UndoHistory.MAX_DEPTH:
		steps += 1
	_check(steps == UndoHistory.MAX_DEPTH, "depth cap keeps exactly MAX_DEPTH steps")
	graph.free()
