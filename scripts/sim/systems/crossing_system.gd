class_name CrossingSystem
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.crossing_system|deps=lane_graph.gd,signal_controller.gd,signal_plan.gd|callers=sim_world.gd,follow_system.gd|risk=3
#@ai:tags=sim,crossing,stop.line,signal,barrier,red.light,yellow.light,pedestrian,yield,request,right.on.red,incremental,refresh,dirty.edge,index
# @AI:IMPL stop line barrier provider for FollowSystem: one row per lane id, rebuilt only when a lamp changes
# @AI:IMPL red = hard stop, yellow = soft stop, green and no plan = no barrier
# @AI:IMPL right-on-red applies only to legacy arm plans. Explicit lane commands always win.
# @AI:IMPL a blocked lane parks its nose HOLD_MIN .. HOLD_MIN + HOLD_SPAN behind the painted line
# @AI:INVARIANT barrier_for and is_hard accept any int: an unknown id reads as no barrier
# @AI:INVARIANT tick runs before FollowSystem.tick, so a car sees the light state of this frame
# @AI:INVARIANT lane columns only resize when the lane table size changes
# @AI:WHY signature cache: a lamp holds for seconds, so rebuilding 8000 rows on every fixed step is pure waste
# @AI:SPARE pedestrian request/yield arbitration is not implemented in this stage
# @AI:CONSTRAINT no Node, no mesh, no Log; must run headless under --script

# @AI:VAR sentinel: this lane end carries no stop line barrier
const NO_BARRIER := -1.0

# @AI:VAR fallback for an unknown lane: yellow is a soft stop, so an unknown id stays drivable
const DEFAULT_YELLOW_HARD := false

# @AI:VAR nose parking band behind the painted line, metres, drawn once per lane and kept fixed
const HOLD_MIN := 0.5
const HOLD_SPAN := 0.7

# @AI:VAR signature cache sentinel: this node has never been applied, so its lanes must be written once
const SIG_UNSET := -1

# @AI:VAR per lane id: stop line in metres, NO_BARRIER when the lane is released
var stop_s := PackedFloat32Array()
## Vehicles queued beyond the original stop line still need full release.
var inner_stop_s := PackedFloat32Array()
## Current lamp state for lanes with a wait area. Other lanes use STATE_NONE.
var wait_signal := PackedInt32Array()

# @AI:VAR per lane id: 1 = hard primary line, 0 = soft or open primary line
var hard := PackedByteArray()

# @AI:VAR per lane id: random nose gap behind the line, so a queue never parks in a perfect row
var hold := PackedFloat32Array()

# @AI:VAR per node: lanes whose barrier depends on that junction light, built once per lane table
var _node_lanes: Dictionary[int, PackedInt32Array] = {}

# @AI:VAR per lane id: junction whose barrier list holds this lane, -1 when not indexed
# @AI:WHY reverse index: a dirty edge unindexes its old lanes in O(slots), never scans every junction
var _lane_node := PackedInt32Array()

# @AI:VAR per node: lamp signature currently applied, missing or stale means the node must be rebuilt
var _node_sig: Dictionary[int, int] = {}

# @AI:VAR lane table size the index was built for, -1 forces a rebuild
var _index_total := -1

# @AI:VAR lane table version the index was built for: an incremental patch keeps the size but moves stop lines
var _index_version := -1
var _plan_revision := -1

# @AI:VAR master switch: false releases every lane, the columns keep their size
var enabled := true


# @AI:FN <=sim_world when the lane table is rebuilt ; size both columns once, then release all
func setup(lanes: LaneGraph) -> void:
	var total := lanes.total_lanes if lanes != null else 0
	_ensure(total)
	clear()
	_index_total = -1
	_index_version = -1
	_node_lanes.clear()


# @AI:FN <=sim_world rebuild ; cheap barrier update after a lane table patch
# @AI:WHY incremental index: a parameter edit or a small edge delta unindexes and reindexes only its own
# @AI:WHY lanes, so a grown table never pays a full lane sweep, the next tick rewrites just those junctions
# @AI:WHY fallback: a missing index or a shrunk table still goes through setup, a fresh table has no dirty edges
func refresh(lanes: LaneGraph) -> void:
	if lanes == null:
		_release_all()
		return
	if lanes.dirty_edges.is_empty() or lanes.total_lanes < _index_total or _index_total < 0:
		setup(lanes)
		return
	_ensure(lanes.total_lanes)
	_index_total = lanes.total_lanes
	for edge_id in lanes.dirty_edges:
		_unindex_edge(edge_id)
	for edge_id in lanes.dirty_edges:
		var ends: Vector2i = lanes.edge_nodes.get(edge_id, Vector2i(-1, -1))
		_invalidate(ends.x)
		_invalidate(ends.y)
		_index_edge(lanes, edge_id)
	_index_version = lanes.version


# @AI:FN <=sim_world step, before FollowSystem.tick ; rebuild the barriers of the junctions whose lamp moved
# @AI:WHY signature per node: state_for is a phase walk, so asking it 8000 times a step dwarfs the barrier write
# @AI:WHY per node rebuild: only the arms of the switched junction change, the rest of the table keeps its rows
func tick(lanes: LaneGraph, signals: SignalController) -> void:
	if lanes == null or signals == null or not enabled:
		_release_all()
		return
	if lanes.total_lanes != _index_total or lanes.version != _index_version:
		_build_index(lanes)
	if _plan_revision != signals.revision:
		_node_sig.clear()
		_plan_revision = signals.revision
	# @AI:WHY the loop is over junctions, not lanes: a city has tens of signals and thousands of lanes
	for node: int in _node_lanes:
		var signature := signals.phase_signature(node)
		if int(_node_sig.get(node, SIG_UNSET)) == signature:
			continue
		_node_sig[node] = signature
		_apply_node(lanes, signals, node, signature)


# @AI:FN <=FollowSystem._apply_barrier ; stop line metres, NO_BARRIER when free or unknown
func barrier_for(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= stop_s.size():
		return NO_BARRIER
	return stop_s[lane_id]


# @AI:FN <=FollowSystem._apply_barrier ; nose gap the car must keep behind that line, metres
func hold_gap(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= hold.size():
		return HOLD_MIN
	return hold[lane_id]


# @AI:FN <=FollowSystem._apply_barrier ; red and wait entry enforce their primary line
func is_hard(lane_id: int) -> bool:
	if lane_id < 0 or lane_id >= hard.size():
		return DEFAULT_YELLOW_HARD
	return hard[lane_id] == 1


# @AI:FN <=setup, tick, sim_world signal off ; release every lane, the table size is kept
func clear() -> void:
	stop_s.fill(NO_BARRIER)
	inner_stop_s.fill(NO_BARRIER)
	wait_signal.fill(SignalController.STATE_NONE)
	hard.fill(0)
	_node_sig.clear()


# @AI:BLOCK tags=index,node.lanes,signal.signature ; per junction lane list for the barrier cache
# @AI:FN <=tick ; size the columns and group the stop line lanes by their exit junction
# @AI:WHY only lanes with a painted line and a known arm can receive a barrier, the rest never change
# @AI:WHY version too: an incremental patch keeps the size but moves lanes between junctions
func _build_index(lanes: LaneGraph) -> void:
	_index_total = lanes.total_lanes
	_index_version = lanes.version
	_ensure(_index_total)
	clear()
	_node_lanes.clear()
	_lane_node.fill(-1)
	for lane_id in _index_total:
		if not lanes.is_valid(lane_id):
			continue
		if lanes.stop_line_of(lane_id) < 0.0:
			continue
		if lanes.arm_index[lane_id] < 0:
			continue
		var node := lanes.exit_node[lane_id]
		var node_lanes: PackedInt32Array = _node_lanes.get(node, PackedInt32Array())
		node_lanes.append(lane_id)
		_node_lanes[node] = node_lanes
		_lane_node[lane_id] = node


# @AI:BLOCK tags=index,lane.node,incremental ; move one edge in and out of the junction lane lists
# @AI:FN <=refresh ; drop every indexed lane of one edge and release its barrier row
# @AI:WHY release: the lane id may be reused by a restored edge, a stale stop line would leak into it
func _unindex_edge(edge_id: int) -> void:
	for slot in LaneGraph.MAX_SLOTS:
		var lane_id := LaneGraph.encode(edge_id, slot)
		if lane_id < 0 or lane_id >= _lane_node.size():
			continue
		var node := _lane_node[lane_id]
		if node < 0:
			continue
		_lane_node[lane_id] = -1
		var list: PackedInt32Array = _node_lanes.get(node, PackedInt32Array())
		var at := list.find(lane_id)
		if at >= 0:
			list.remove_at(at)
		if list.is_empty():
			_node_lanes.erase(node)
		else:
			_node_lanes[node] = list
		stop_s[lane_id] = NO_BARRIER
		inner_stop_s[lane_id] = NO_BARRIER
		wait_signal[lane_id] = SignalController.STATE_NONE
		hard[lane_id] = 0
		_invalidate(node)


# @AI:FN <=refresh ; add the stop line lanes of one edge to their exit junction
# @AI:WHY skip: a lane without a line or an arm is never indexed, the next tick writes it as free
func _index_edge(lanes: LaneGraph, edge_id: int) -> void:
	for slot in lanes.edge_slots.get(edge_id, PackedInt32Array()):
		var lane_id := LaneGraph.encode(edge_id, slot)
		if not lanes.is_valid(lane_id):
			continue
		if lanes.stop_line_of(lane_id) < 0.0 or lanes.arm_index[lane_id] < 0:
			continue
		var node := lanes.exit_node[lane_id]
		if node < 0 or _lane_node[lane_id] == node:
			continue
		var node_lanes: PackedInt32Array = _node_lanes.get(node, PackedInt32Array())
		node_lanes.append(lane_id)
		_node_lanes[node] = node_lanes
		_lane_node[lane_id] = node
		_invalidate(node)


# @AI:FN <=refresh, _unindex_edge, _index_edge ; force the next tick to rewrite this junction's rows
func _invalidate(node: int) -> void:
	if node >= 0:
		_node_sig.erase(node)


# @AI:FN <=tick ; one junction worth of rows, called only when its lamp signature moved
func _apply_node(lanes: LaneGraph, signals: SignalController, node: int, signature: int) -> void:
	var node_lanes: PackedInt32Array = _node_lanes[node]
	var plan := signals.plan_for(node)
	for lane_id in node_lanes:
		stop_s[lane_id] = NO_BARRIER
		inner_stop_s[lane_id] = NO_BARRIER
		wait_signal[lane_id] = SignalController.STATE_NONE
		hard[lane_id] = 0
		if signature == SignalController.SIG_NO_PLAN or lanes.stop_line[lane_id] < 0.0 or lanes.arm_index[lane_id] < 0:
			continue
		var key := SignalPlan.lane_key(lanes.edge_id_of[lane_id], lanes.slot_of[lane_id])
		var inner := lanes.wait_stop_of(lane_id)
		var state := signals.lane_state(node, lanes.arm_index[lane_id], key, inner >= 0.0)
		if inner >= 0.0:
			wait_signal[lane_id] = state
		if state == SignalPlan.State.GREEN or state == SignalController.STATE_NONE:
			continue
		if state == SignalPlan.State.ENTER_WAIT:
			stop_s[lane_id] = inner
			hard[lane_id] = 1
			continue
		if lanes.turn_side[lane_id] < 0 and not plan.controls_lane(key):
			continue
		inner_stop_s[lane_id] = inner
		stop_s[lane_id] = lanes.stop_line[lane_id]
		hard[lane_id] = 0 if state == SignalPlan.State.YELLOW else 1


# @AI:FN <=tick ; master switch off: release once, then stay idle until a lane or lamp appears again
func _release_all() -> void:
	if _node_sig.is_empty():
		return
	clear()


# @AI:FN <=setup, _build_index, refresh ; extend the columns for a grown lane table, old rows stay untouched
# @AI:WHY range: hold is a pure function of the lane id, so only the new tail needs a fill
func _ensure(total: int) -> void:
	var have := stop_s.size()
	if have == total and inner_stop_s.size() == total and wait_signal.size() == total and hard.size() == total and hold.size() == total and _lane_node.size() == total:
		return
	stop_s.resize(total)
	inner_stop_s.resize(total)
	wait_signal.resize(total)
	hard.resize(total)
	hold.resize(total)
	_lane_node.resize(total)
	if total < have:
		_lane_node.fill(-1)
		return
	for lane_id in range(have, total):
		stop_s[lane_id] = NO_BARRIER
		inner_stop_s[lane_id] = NO_BARRIER
		wait_signal[lane_id] = SignalController.STATE_NONE
		hard[lane_id] = 0
		hold[lane_id] = _hold_for(lane_id)
		_lane_node[lane_id] = -1


# @AI:FN <=_ensure ; stable pseudo random park gap, the same lane keeps the same gap every rebuild
static func _hold_for(lane_id: int) -> float:
	var h := (lane_id * 374761393 + 668265263 + 1442695041) & 0xFFFFFFFF
	h = (h ^ (h >> 13)) & 0xFFFFFFFF
	h = (h * 1274126177) & 0xFFFFFFFF
	h = (h ^ (h >> 16)) & 0xFFFFFFFF
	return HOLD_MIN + HOLD_SPAN * (float((h >> 8) & 0xFFFF) / 65536.0)
