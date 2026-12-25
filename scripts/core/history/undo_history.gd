class_name UndoHistory
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=undo.history|deps=road_state.gd,road_graph.gd|callers=main.gd,main_ui.gd,main_base.gd|risk=3
#@ai:tags=undo,redo,history,transaction,merge.window,merge.whitelist,slider.drag,snapshot,undo.stack,redo.stack,junction.design
# History stores detached road snapshots or building edits in chronological order.
# @AI:INVARIANT begin is idempotent: a nested begin must not overwrite the transaction start
# @AI:INVARIANT undo/redo always leaves _before null: no half-open transaction survives a jump
# @AI:INVARIANT only MERGE_TAGS may collapse inside the window, every other commit pushes its own step
# @AI:HAZARD apply_to rebuilds the whole graph: callers must refresh markers/selection afterwards

# @AI:VAR depth cap: an unbounded stack would keep every past road network alive
const MAX_DEPTH := 60
const MERGE_WINDOW := 0.8
# @AI:VAR merge whitelist: continuous drags only, so a click never swallows the next click
# @AI:WHY tag alone is not enough: every mouse release commits "mouse", two quick builds used to merge
const MERGE_TAGS: PackedStringArray = [
	"arm.offset",
	"bike.setback",
	"crosswalk.length",
	"edge.props",
	"junction.design",
	"lane.offset",
	"lane.setback",
	"lane.speed",
	"lane.speeds",
	"lane.width",
	"node.props",
	"popup.curve",
	"popup.length",
]

signal buildings_restored(data: Dictionary)

class BuildingEdit:
	var before: Dictionary
	var after: Dictionary
	var road_before: RoadState = null
	var road_after: RoadState = null

# Building edits move between stacks; generated sidewalk edits carry road snapshots too.
var _undo: Array[RefCounted] = []
var _redo: Array[RefCounted] = []

# @AI:VAR open transaction seed; null = no begin in flight
var _before: RoadState = null

# @AI:VAR merge bookkeeping: same tag inside the window collapses into the previous step
var _merge_tag: String = ""
var _merge_at: float = 0.0



# @AI:BLOCK tags=transaction,begin,commit
# @AI:FN <=main.gd press branch, every graph handler ; opens the pre-state snapshot
# @AI:WHY ignore when _before exists: slider handlers may nest inside one mouse transaction
func begin(graph: RoadGraph) -> void:
	if _before != null or graph == null:
		return
	_before = RoadState.capture(graph)


# @AI:FN <=main.gd release branch, every graph handler ; closes the transaction, may merge
# @AI:WHY compare before pushing: a click that changed nothing must not fill the undo stack
func commit(graph: RoadGraph, tag: String = "") -> void:
	if _before == null:
		return
	if graph == null:
		_before = null
		return
	var current := RoadState.capture(graph)
	if _same_state(_before, current):
		_before = null
		return
	var now := float(Time.get_ticks_msec())
	var mergeable := not tag.is_empty() and tag == _merge_tag and MERGE_TAGS.has(tag) and now - _merge_at < float(MERGE_WINDOW) * 1000.0
	# @AI:WHY keep the existing top: it already holds the state from before this drag began
	# @AI:WHY a merged frame must not push: one slider drag has to read as one undo step
	# @AI:WHY a non whitelisted tag never merges: two road builds in a row stay two undo steps
	var merged := mergeable and not _undo.is_empty()
	if not merged:
		_undo.append(_before)
		if _undo.size() > MAX_DEPTH:
			_undo.pop_front()
	_before = null
	# @AI:WHY clear redo on any new step: a divergent future would resurrect stale roads
	_redo.clear()
	_merge_tag = tag
	_merge_at = now


# @AI:FN <=cancel or rejected build ; restore the transaction without adding a history entry
func rollback(graph: RoadGraph) -> void:
	if _before != null and graph != null:
		_after_jump(_before, graph)


# @AI:FN <=cancel paths ; drops the open transaction without touching the graph
func cancel() -> void:
	_before = null


func record_buildings(before: Dictionary, after: Dictionary, road_before: RoadState = null, road_after: RoadState = null) -> void:
	if before == after:
		return
	var edit := BuildingEdit.new()
	edit.before = before.duplicate(true)
	edit.after = after.duplicate(true)
	edit.road_before = road_before
	edit.road_after = road_after
	_undo.append(edit)
	if _undo.size() > MAX_DEPTH:
		_undo.pop_front()
	_redo.clear()
	_reset_merge()



# @AI:BLOCK tags=jump,undo,redo
# @AI:FN <=main_input.gd:_history_undo, hud.undo_requested ; restores the newest undo state
# @AI:WHY capture first: the current state becomes the redo entry for a later redo
func undo(graph: RoadGraph) -> bool:
	return _jump(_undo, _redo, graph)


# @AI:FN <=main_input.gd:_history_redo, hud.redo_requested ; restores the newest redo state
func redo(graph: RoadGraph) -> bool:
	return _jump(_redo, _undo, graph)


# @AI:FN <=undo, redo ; capture live graph into the other stack, then install the popped state
func _jump(from_stack: Array[RefCounted], to_stack: Array[RefCounted], graph: RoadGraph) -> bool:
	if graph == null or from_stack.is_empty():
		return false
	var state: RefCounted = from_stack.pop_back()
	if state is BuildingEdit:
		to_stack.append(state)
		_reset_merge()
		var undoing := is_same(from_stack, _undo)
		var roads: RoadState = state.road_before if undoing else state.road_after
		if roads != null:
			roads.apply_to(graph, false)
		buildings_restored.emit((state.before if undoing else state.after).duplicate(true))
		return true
	to_stack.append(RoadState.capture(graph))
	_after_jump(state as RoadState, graph)
	return true


# @AI:FN <=_jump ; shared install path so both directions reset the merge bookkeeping
func _after_jump(state: RoadState, graph: RoadGraph) -> void:
	state.apply_to(graph, false)
	_reset_merge()


# @AI:FN <=_after_jump, reset ; drop the open transaction and the merge window
func _reset_merge() -> void:
	_before = null
	_merge_tag = ""
	_merge_at = 0.0


# @AI:FN <=main_base.gd:_sync_history_buttons ; true while a state is waiting on the undo stack
func can_undo() -> bool:
	return not _undo.is_empty()


# @AI:FN <=main_base.gd:_sync_history_buttons ; true while a state is waiting on the redo stack
func can_redo() -> bool:
	return not _redo.is_empty()


# @AI:FN <=main_ui.gd:_on_clear_requested, _on_load_requested ; a new document starts clean
func reset() -> void:
	_undo.clear()
	_redo.clear()
	_reset_merge()



# @AI:BLOCK tags=compare,diff,snapshot
# @AI:FN <=commit ; true when both snapshots describe the same road network
# @AI:WHY id-keyed compare: node and edge ids are part of the state, a re-id is a real change
static func _same_state(a: RoadState, b: RoadState) -> bool:
	if a == null or b == null:
		return a == b
	if a.nodes.size() != b.nodes.size() or a.edges.size() != b.edges.size():
		return false
	if a.node_heights != b.node_heights or a.clearance_target != b.clearance_target:
		return false
	if a.custom_markings.size() != b.custom_markings.size():
		return false
	if a.counters != b.counters or a.last_curve_edge != b.last_curve_edge:
		return false
	for nid in a.nodes:
		if not b.nodes.has(nid) or a.nodes[nid] != b.nodes[nid]:
			return false
	for eid in a.edges:
		if not b.edges.has(eid) or not _same_edge(a.edges[eid], b.edges[eid]):
			return false
	for i in a.custom_markings.size():
		if a.custom_markings[i] != b.custom_markings[i]:
			return false
	if a.transition_markings != b.transition_markings:
		return false
	if a.transition_colors != b.transition_colors:
		return false
	if a.transition_patterns != b.transition_patterns:
		return false
	if a.transition_medians != b.transition_medians or a.transition_median_pairs != b.transition_median_pairs:
		return false
	if a.junction_crosswalks != b.junction_crosswalks or a.junction_lights != b.junction_lights:
		return false
	if a.junctions.size() != b.junctions.size():
		return false
	for i in a.junctions.size():
		if a.junctions[i].to_row() != b.junctions[i].to_row():
			return false
	if a.node_props.size() != b.node_props.size():
		return false
	for nid in a.node_props:
		if not b.node_props.has(nid):
			return false
		var left_settings: SidewalkPropSettings = a.node_props[nid]
		var right_settings: SidewalkPropSettings = b.node_props[nid]
		if left_settings == null or right_settings == null:
			if left_settings != right_settings:
				return false
			continue
		if left_settings.to_dict() != right_settings.to_dict():
			return false
	if a.node_designs.size() != b.node_designs.size():
		return false
	for nid in a.node_designs:
		if not b.node_designs.has(nid):
			return false
		var left_design: JunctionDesign = a.node_designs[nid]
		var right_design: JunctionDesign = b.node_designs[nid]
		if left_design == null or right_design == null:
			if left_design != right_design:
				return false
			continue
		# @AI:WHY field compare: == walks dictionaries and arrays by value, no deep copy needed
		if left_design.channelization != right_design.channelization:
			return false
		if left_design.wait_areas != right_design.wait_areas or left_design.wait_controls != right_design.wait_controls:
			return false
		var left_plan := left_design.signal_plan
		var right_plan := right_design.signal_plan
		if left_plan == null or right_plan == null:
			if left_plan != right_plan:
				return false
		elif left_plan.to_dict() != right_plan.to_dict():
			return false
		if left_design.guide_overrides != right_design.guide_overrides:
			return false
	return true


# @AI:FN <=_same_state ; field compare equals to_dict() != to_dict() without building the record
# @AI:INVARIANT every key RoadEdge.to_dict writes is compared here
static func _same_edge(a: RoadEdge, b: RoadEdge) -> bool:
	if a.a != b.a or a.b != b.b or a.kind != b.kind:
		return false
	if a.width != b.width or a.sidewalk_left != b.sidewalk_left or a.sidewalk_right != b.sidewalk_right or a.stop_solid != b.stop_solid:
		return false
	if not _same_lane_group(a.lane_group, b.lane_group):
		return false
	if a.ctrl_a != b.ctrl_a or a.ctrl_b != b.ctrl_b or a.manual_curve != b.manual_curve:
		return false
	if a.tangent_start != b.tangent_start or a.tangent_end != b.tangent_end:
		return false
	if a.offset_a != b.offset_a or a.offset_b != b.offset_b or a.slide_a != b.slide_a or a.slide_b != b.slide_b:
		return false
	if a.crosswalk_length_a != b.crosswalk_length_a or a.crosswalk_length_b != b.crosswalk_length_b:
		return false
	if a.vertical_curve_a != b.vertical_curve_a or a.vertical_curve_b != b.vertical_curve_b:
		return false
	if a.bridge_piers != b.bridge_piers:
		return false
	if a.bike_setback_left != b.bike_setback_left or a.bike_setback_right != b.bike_setback_right:
		return false
	if not _same_sparse(a.marking_forms, b.marking_forms):
		return false
	if not _same_sparse(a.marking_colors, b.marking_colors):
		return false
	if not _same_sparse(a.marking_patterns, b.marking_patterns):
		return false
	# @AI:WHY optional props key: absent on both is equal, present on one side only is a change
	if a.prop_override == null or b.prop_override == null:
		return a.prop_override == b.prop_override
	return a.prop_override.to_dict() == b.prop_override.to_dict()


# @AI:FN <=_same_edge ; equals LaneGroup.to_dict() compare without building lane rows
static func _same_lane_group(a: LaneGroup, b: LaneGroup) -> bool:
	if a.offset != b.offset or a.speed_limits != b.speed_limits:
		return false
	if a.lanes.size() != b.lanes.size():
		return false
	for i in a.lanes.size():
		var left := a.lanes[i]
		var right := b.lanes[i]
		if left.width != right.width or left.kind != right.kind or left.forward != right.forward:
			return false
		if left.setback != right.setback or left.arrow != right.arrow or left.arrow_size != right.arrow_size:
			return false
	return true


# @AI:FN <=_same_edge ; flat-pair equality: same iteration order and same values
# @AI:WHY order matters: RoadEdge._flat_pairs writes in dictionary order, an erase+re-add reorders the row
static func _same_sparse(a: Dictionary[int, int], b: Dictionary[int, int]) -> bool:
	if a.size() != b.size():
		return false
	if a.is_empty():
		return true
	var left_keys := a.keys()
	if left_keys != b.keys():
		return false
	for slot in left_keys:
		if a[slot] != b[slot]:
			return false
	return true
