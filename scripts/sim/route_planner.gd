class_name RoutePlanner
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.route_planner|deps=lane_graph.gd|callers=sim_world.gd,change_system.gd|risk=3
#@ai:tags=sim,route,planner,dijkstra,edge.route,congestion,turn.cost,heap,cache
# @AI:IMPL edge level Dijkstra over LaneGraph.next_states, one cached route per directed start and destination
# @AI:IMPL own binary heap on Packed*Array: sort_custom would build a Variant array on every push
# @AI:INVARIANT a route is the edge sequence from the start edge to the target edge, both included
# @AI:INVARIANT congestion only biases the cost, the cache key ignores it, so a pair keeps one route
# @AI:WHY the turn term needs turn_dot: two paths of equal length are ranked by how straight they go
# @AI:CONSTRAINT no Node, no mesh, no Log dependency (must run under --script)

# @AI:VAR sentinel for every failure: bad lane, unreachable target, expansion overflow
const NO_ROUTE := -1

# @AI:VAR cache guard: past this many routes the whole route table is dropped
const MAX_ROUTES := 2048

# @AI:VAR single search guard: a pop budget, so a broken graph cannot stall the frame
const MAX_EXPANSIONS := 4096

# @AI:VAR seconds of one full reversal: a straight link adds 0, a U turn adds TURN_TIME
const TURN_TIME := 4.0

# @AI:VAR congestion multiplier: a jammed edge costs at most (1 + this) times its free flow time
const CONGESTION_WEIGHT := 1.5

# @AI:VAR per second decay exponent of the congestion table
const CONGESTION_DECAY := 0.05

# @AI:VAR EMA gain applied by observe: 0 keeps the old value, 1 jumps to the sample
const CONGESTION_GAIN := 0.2

# @AI:VAR congestion below this is dropped from the table, so idle edges cost no memory
const MIN_CONGESTION := 0.001

# @AI:VAR route table: route id -> edge sequence, ids never get reused after clear
var _routes: Array[PackedInt32Array] = []

# @AI:VAR cache: (from edge, exit node, to edge) -> route id
var _keys: Dictionary[Vector3i, int] = {}

# @AI:VAR congestion: edge id -> 0..1 density, missing means free flow
var _congestion: Dictionary[int, float] = {}

# @AI:VAR binary heap: parallel state / cost columns, root is the cheapest state
# @AI:INVARIANT the state column is 64 bit: a state is (edge << 32) | exit node
var _heap_state: PackedInt64Array = PackedInt64Array()
# Dijkstra compares popped costs to float64 best costs. Float32 heap rounding can
# increase a valid path cost enough to make the stale-entry check discard it.
var _heap_cost := PackedFloat64Array()

# @AI:VAR cost of the state returned by the last _heap_pop
var _top_cost := 0.0


# @AI:FN <=sim_world, change_system ; edge route of a lane toward a target edge, NO_ROUTE when unsolved
# @AI:INVARIANT the start state is the from lane's own directed edge, so element 0 is the start edge
func plan(lanes: LaneGraph, from_lane: int, to_edge: int) -> int:
	if lanes == null or from_lane < 0 or to_edge < 0:
		return NO_ROUTE
	if not lanes.is_valid(from_lane):
		return NO_ROUTE
	var from_edge: int = lanes.edge_id_of[from_lane]
	# 双向主线上，只有驶向分流口的那一端可以进入匝道。
	var key := Vector3i(from_edge, lanes.exit_node[from_lane], to_edge)
	var cached: int = _keys.get(key, NO_ROUTE)
	if cached != NO_ROUTE and cached < _routes.size():
		return cached
	var start := LaneGraph.state_for(from_edge, lanes.exit_node[from_lane])
	var route := _search(lanes, start, to_edge)
	if route.is_empty():
		return NO_ROUTE
	return _store(key, route)


# @AI:FN <=sim_world, change_system ; copy of a cached edge sequence, empty for a bad id
func edges(route_id: int) -> PackedInt32Array:
	if not is_valid(route_id):
		return PackedInt32Array()
	return _routes[route_id]


# @AI:FN <=edges, clear ; true while the id still points into the route table
func is_valid(route_id: int) -> bool:
	return route_id >= 0 and route_id < _routes.size()


# @AI:FN <=sim_world rebuild ; drop the route cache, the congestion table survives
func clear() -> void:
	_routes.clear()
	_keys.clear()


# @AI:FN <=sim_world sampling ; fold one density sample into the edge congestion
# @AI:INVARIANT density is clamped to 0..1, so a bad caller cannot invert the cost
func observe(edge_id: int, density: float) -> void:
	var sample := clampf(density, 0.0, 1.0)
	var prev: float = _congestion.get(edge_id, 0.0)
	_congestion[edge_id] = lerpf(prev, sample, CONGESTION_GAIN)


# @AI:FN <=sim_world tick ; decay every edge, a value near zero leaves the table
func decay(dt: float) -> void:
	if dt <= 0.0 or _congestion.is_empty():
		return
	var factor := exp(-CONGESTION_DECAY * dt)
	var stale: Array[int] = []
	for edge_id in _congestion:
		var value: float = _congestion[edge_id] * factor
		if value < MIN_CONGESTION:
			stale.append(edge_id)
		else:
			_congestion[edge_id] = value
	for edge_id in stale:
		_congestion.erase(edge_id)


# @AI:FN <=_enter_cost, sim_world ; current congestion bias of an edge, 0 when free flowing
func congestion(edge_id: int) -> float:
	var value: float = _congestion.get(edge_id, 0.0)
	return value


# @AI:BLOCK tags=dijkstra,search,backtrack ; one bounded search, the heap is reused between calls
# @AI:FN <=plan ; cheapest edge sequence from a start state to any state on to_edge
# @AI:WHY the start state never counts as arrival: a target on the start edge needs a real loop
func _search(lanes: LaneGraph, start: int, to_edge: int) -> PackedInt32Array:
	var empty := PackedInt32Array()
	var parents: Dictionary[int, int] = {}
	var best: Dictionary[int, float] = {}
	_heap_clear()
	best[start] = 0.0
	_heap_push(start, 0.0)
	var expansions := 0
	while _heap_state.size() > 0:
		var state := _heap_pop()
		var cost := _top_cost
		var known: float = best.get(state, INF)
		if cost > known:
			continue
		expansions += 1
		if expansions > MAX_EXPANSIONS:
			return empty
		var edge_id := LaneGraph.state_edge(state)
		if state != start and edge_id == to_edge:
			return _backtrack(parents, state)
		for next_state in _next_states(lanes, state):
			var next_edge := LaneGraph.state_edge(next_state)
			var next_cost := cost + _enter_cost(lanes, edge_id, next_edge)
			var seen: float = best.get(next_state, INF)
			if next_cost >= seen:
				continue
			best[next_state] = next_cost
			parents[next_state] = state
			_heap_push(next_state, next_cost)
	return empty


# @AI:FN <=_search ; downstream states of one state, already 64 bit and straightest first
# @AI:INVARIANT the LaneGraph column is PackedInt64Array, so both halves of a state survive
func _next_states(lanes: LaneGraph, state: int) -> PackedInt64Array:
	return lanes.next_states(state)


# @AI:FN <=_search ; free flow time of one edge plus the congestion bias and the turn penalty
# @AI:INVARIANT prev_edge = -1 for the start edge: turn_dot answers 1.0 there, so the turn costs 0
func _enter_cost(lanes: LaneGraph, prev_edge: int, edge_id: int) -> float:
	var metres := lanes.edge_length(edge_id)
	var speed := lanes.edge_speed_of(edge_id)
	var free_flow := metres / speed
	var biased := free_flow * (1.0 + CONGESTION_WEIGHT * congestion(edge_id))
	var turn := TURN_TIME * (1.0 - lanes.turn_dot(prev_edge, edge_id)) * 0.5
	return biased + turn


# @AI:FN <=_search ; walk the parent chain back to the start state, oldest edge first
func _backtrack(parents: Dictionary[int, int], goal: int) -> PackedInt32Array:
	var route := PackedInt32Array()
	var cursor := goal
	while true:
		route.append(LaneGraph.state_edge(cursor))
		if not parents.has(cursor):
			break
		cursor = parents[cursor]
	route.reverse()
	return route


# @AI:FN <=plan ; append a solved route, clearing the table first when it is full
func _store(key: Vector3i, route: PackedInt32Array) -> int:
	if _routes.size() >= MAX_ROUTES:
		clear()
	_routes.append(route)
	var route_id := _routes.size() - 1
	_keys[key] = route_id
	return route_id


# @AI:BLOCK tags=heap,binary,push,pop ; min heap over parallel Packed columns, no Variant sorting
# @AI:FN <=_search ; reset the heap, the columns keep their capacity
func _heap_clear() -> void:
	_heap_state.clear()
	_heap_cost.clear()


# @AI:FN <=_search ; append one entry and sift it up to its cost rank
func _heap_push(state: int, cost: float) -> void:
	_heap_state.append(state)
	_heap_cost.append(cost)
	var index := _heap_state.size() - 1
	while index > 0:
		var parent := (index - 1) >> 1
		if _heap_cost[parent] <= _heap_cost[index]:
			break
		_heap_swap(parent, index)
		index = parent


# @AI:FN <=_search ; remove the root, _top_cost carries its cost to the caller
func _heap_pop() -> int:
	var top := _heap_state[0]
	_top_cost = _heap_cost[0]
	var last := _heap_state.size() - 1
	if last > 0:
		_heap_state[0] = _heap_state[last]
		_heap_cost[0] = _heap_cost[last]
	_heap_state.resize(last)
	_heap_cost.resize(last)
	var index := 0
	while true:
		var left := index * 2 + 1
		if left >= last:
			break
		var child := left
		var right := left + 1
		if right < last and _heap_cost[right] < _heap_cost[left]:
			child = right
		if _heap_cost[index] <= _heap_cost[child]:
			break
		_heap_swap(index, child)
		index = child
	return top


# @AI:FN <=_heap_push, _heap_pop ; swap both columns at once, so state and cost stay aligned
func _heap_swap(i: int, j: int) -> void:
	var state := _heap_state[i]
	_heap_state[i] = _heap_state[j]
	_heap_state[j] = state
	var cost := _heap_cost[i]
	_heap_cost[i] = _heap_cost[j]
	_heap_cost[j] = cost
