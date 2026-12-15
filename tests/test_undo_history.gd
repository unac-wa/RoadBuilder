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
