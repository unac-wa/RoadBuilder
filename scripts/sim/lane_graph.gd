class_name LaneGraph
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_topology|deps=lane.gd,lane_group.gd|callers=follow_system.gd,sim_world.gd,crossing_system.gd|risk=3
#@ai:tags=sim,lane,graph,lane_id,encode,next.lane,stop.line,speed.limit,topology
# @AI:IMPL flat lane table for the sim: one integer id per drivable lane, no Lane or RoadEdge reference held
# @AI:IMPL the road source is duck typed: it only needs edges, incident_edges and edge.get_tangent
# @AI:WHY duck typing: RoadGraph is a Node that logs through the Log autoload, which is missing under --script
# @AI:INVARIANT lane_id = (edge_id << SLOT_BITS) | slot; slot is the index inside LaneGroup.lanes
# @AI:INVARIANT one Packed*Array per attribute, indexed by lane_id; length 0 marks an unused id
# @AI:INVARIANT s is measured from the travel start: forward lanes use curve s, backward lanes use total - s
# @AI:INVARIANT only travel lanes exist here: median kinds are skipped, their slot stays unused
# @AI:INVARIANT next lane is a single downstream lane: one entry per lane, -1 means dead end
# @AI:CONSTRAINT no mesh, no Node, no file access, no Log dependency (must run under --script)
# @AI:SYNC docs/模拟架构.md:5.2

# @AI:VAR slot field width: 5 bits, so one edge carries at most MAX_SLOTS lanes
const SLOT_BITS := 5
const SLOT_MASK := (1 << SLOT_BITS) - 1
const MAX_SLOTS := 1 << SLOT_BITS

# @AI:VAR fallback when speed_limits[i] is 0 (unset): 50 km/h in m/s
const DEFAULT_SPEED := 13.9

# @AI:VAR stop line sentinel: -1 means this lane end carries no stop line
const NO_STOP_LINE := -1.0

# @AI:VAR downstream pick: reject only sharp reversals, a perpendicular turn stays allowed
const MIN_TURN_DOT := -0.2

# @AI:VAR table size: max lane id + 1, unused ids keep length 0
var total_lanes := 0

# @AI:VAR per lane: metres from the travel start, lane width, lateral cursor
# @AI:INVARIANT center keeps the road_mesh paint convention: it walks from -total_width * 0.5 upward
var length := PackedFloat32Array()
var width := PackedFloat32Array()
var center := PackedFloat32Array()

# @AI:VAR per lane: desired speed in m/s, 1 = forward (a->b), 0 = backward
var speed_limit := PackedFloat32Array()
var forward := PackedByteArray()

# @AI:VAR per lane: source edge, slot inside LaneGroup.lanes, downstream lane id
var edge_id_of := PackedInt32Array()
var slot_of := PackedInt32Array()
var next_lane := PackedInt32Array()

# @AI:VAR per lane: same direction neighbour on the smaller / larger slot, -1 when none
# @AI:VAR cross_left/right: 1 when that boundary is crossable, 0 for a solid line
var left_lane := PackedInt32Array()
var right_lane := PackedInt32Array()
var cross_left := PackedByteArray()
var cross_right := PackedByteArray()

# @AI:VAR per lane: node the car enters from, node it leaves toward, stop line distance
var entry_node := PackedInt32Array()
var exit_node := PackedInt32Array()
var stop_line := PackedFloat32Array()


# @AI:FN <=lane_at, build, callers ; pack an edge id and a lane slot into one int
static func encode(edge_id: int, slot: int) -> int:
	return (edge_id << SLOT_BITS) | (slot & SLOT_MASK)


# @AI:FN <=encode ; inverse of encode, edge part
static func edge_of(lane_id: int) -> int:
	return lane_id >> SLOT_BITS


# @AI:FN <=encode ; inverse of encode, slot part
static func slot_of_id(lane_id: int) -> int:
	return lane_id & SLOT_MASK


# @AI:FN <=build, junction guides ; lateral cursor of every slot, same walk as the paint layer
# @AI:INVARIANT same walk as road_mesh_junction_design._lane_centers, so paint and sim agree
static func lane_centers(group: LaneGroup) -> PackedFloat32Array:
	var centers := PackedFloat32Array()
	var total := group.lanes.size()
	if total == 0:
		return centers
	centers.resize(total)
	var cursor := -group.total_width() * 0.5 + group.offset
	for i in total:
		centers[i] = cursor + group.lanes[i].width * 0.5
		cursor += group.lanes[i].width
	return centers


# @AI:FN <=sim_world, tests ; compile the whole road graph, curve_of(edge_id) -> CurveSample
# @AI:WHY curve_of as a Callable: the sim layer must not import scripts/mesh
static func build(graph, curve_of: Callable) -> LaneGraph:
	var result := LaneGraph.new()
	if graph == null:
		return result
	result._allocate(graph)
	result._fill_lanes(graph, curve_of)
	result._link_next(graph)
	result._link_neighbors(graph)
	return result


# @AI:FN <=build ; size every column once, so lookups never resize
func _allocate(graph) -> void:
	var max_edge := 0
	for edge_id in graph.edges:
		max_edge = maxi(max_edge, int(edge_id))
	total_lanes = (max_edge << SLOT_BITS) | SLOT_MASK
	total_lanes += 1
	length.resize(total_lanes)
	width.resize(total_lanes)
	center.resize(total_lanes)
	speed_limit.resize(total_lanes)
	forward.resize(total_lanes)
	edge_id_of.resize(total_lanes)
	slot_of.resize(total_lanes)
	next_lane.resize(total_lanes)
	left_lane.resize(total_lanes)
	right_lane.resize(total_lanes)
	cross_left.resize(total_lanes)
	cross_right.resize(total_lanes)
	entry_node.resize(total_lanes)
	exit_node.resize(total_lanes)
	stop_line.resize(total_lanes)
	speed_limit.fill(DEFAULT_SPEED)
	forward.fill(1)
	edge_id_of.fill(-1)
	slot_of.fill(-1)
	next_lane.fill(-1)
	left_lane.fill(-1)
	right_lane.fill(-1)
	entry_node.fill(-1)
	exit_node.fill(-1)
	stop_line.fill(NO_STOP_LINE)


# @AI:FN <=build ; one row per travel lane, medians are skipped
func _fill_lanes(graph, curve_of: Callable) -> void:
	for edge_id in graph.edges:
		var edge = graph.edges[edge_id]
		var curve: CurveSample = curve_of.call(int(edge_id))
		if curve == null or curve.total <= 0.0:
			continue
		var group: LaneGroup = edge.lane_group
		var centers := lane_centers(group)
		for slot in group.lanes.size():
			var lane: Lane = group.lanes[slot]
			if Lane.is_median(lane.kind):
				continue
			var lane_id := encode(int(edge_id), slot)
			length[lane_id] = curve.total
			width[lane_id] = lane.width
			center[lane_id] = centers[slot]
			forward[lane_id] = 1 if lane.forward else 0
			edge_id_of[lane_id] = int(edge_id)
			slot_of[lane_id] = slot
			entry_node[lane_id] = edge.a if lane.forward else edge.b
			exit_node[lane_id] = edge.b if lane.forward else edge.a
			# @AI:WHY crosswalk plus setback: both push the stop line away from the junction face
			var inset: float = edge.crosswalk_length_b if lane.forward else edge.crosswalk_length_a
			stop_line[lane_id] = curve.total - inset - lane.setback if lane.forward else inset + lane.setback
			var raw_speed: int = group.speed_limits[slot] if slot < group.speed_limits.size() else 0
			speed_limit[lane_id] = float(raw_speed) / 3.6 if raw_speed > 0 else DEFAULT_SPEED


# @AI:FN <=build ; straightest downstream edge, then the nearest slot of the matching direction
func _link_next(graph) -> void:
	for lane_id in total_lanes:
		if length[lane_id] <= 0.0:
			continue
		var edge = graph.edges.get(edge_id_of[lane_id])
		if edge == null:
			continue
		var node := exit_node[lane_id]
		var in_dir: Vector3 = -edge.get_tangent(node)
		var best_edge := -1
		var best_dot := MIN_TURN_DOT
		for other_id in graph.incident_edges(node):
			if int(other_id) == edge_id_of[lane_id]:
				continue
			var other = graph.edges.get(other_id)
			if other == null:
				continue
			var dot: float = in_dir.dot(other.get_tangent(node))
			if dot > best_dot:
				best_dot = dot
				best_edge = int(other_id)
		if best_edge < 0:
			continue
		next_lane[lane_id] = encode(best_edge, _nearest_slot(graph.edges[best_edge], node, slot_of[lane_id]))


# @AI:FN <=_link_next ; slot of the outgoing direction closest to the incoming slot, -1 when none
func _nearest_slot(edge, node: int, slot: int) -> int:
	var group: LaneGroup = edge.lane_group
	var want_forward: bool = edge.a == node
	var best := -1
	var best_delta := MAX_SLOTS
	for i in group.lanes.size():
		var lane: Lane = group.lanes[i]
		if Lane.is_median(lane.kind) or lane.forward != want_forward:
			continue
		var delta := absi(i - slot)
		if delta < best_delta:
			best_delta = delta
			best = i
	return best


# @AI:FN <=build ; same direction neighbours across a non median lane, plus the boundary style
func _link_neighbors(graph) -> void:
	for lane_id in total_lanes:
		if length[lane_id] <= 0.0:
			continue
		var edge = graph.edges.get(edge_id_of[lane_id])
		if edge == null:
			continue
		var group: LaneGroup = edge.lane_group
		var slot := slot_of[lane_id]
		var want_forward: bool = forward[lane_id] == 1
		var lower := _neighbor_slot(group, slot, -1, want_forward)
		if lower >= 0:
			left_lane[lane_id] = encode(edge_id_of[lane_id], lower)
			cross_left[lane_id] = 1 if _crossable(edge, lower) else 0
		var upper := _neighbor_slot(group, slot, 1, want_forward)
		if upper >= 0:
			right_lane[lane_id] = encode(edge_id_of[lane_id], upper)
			cross_right[lane_id] = 1 if _crossable(edge, upper) else 0


# @AI:FN <=_link_neighbors ; nearest slot step in one direction with the same travel heading
func _neighbor_slot(group: LaneGroup, slot: int, step: int, want_forward: bool) -> int:
	var i := slot + step
	while i >= 0 and i < group.lanes.size():
		var lane: Lane = group.lanes[i]
		if Lane.is_median(lane.kind):
			i += step
			continue
		return i if lane.forward == want_forward else -1
	return -1


# @AI:FN <=_link_neighbors ; the boundary before slot is painted as slot in the marking layer
# @AI:WHY literal 2: RoadEdge.MarkingForm.SOLID, kept literal so the sim never imports road_edge
func _crossable(edge, slot: int) -> bool:
	return int(edge.get_marking_form(slot)) != 2


# @AI:FN <=sim_world:_try_lane_changes ; one of the two neighbours, -1 when neither fits
func change_target(lane_id: int) -> int:
	if not is_valid(lane_id):
		return -1
	if cross_left[lane_id] == 1 and is_valid(left_lane[lane_id]) and next_of(left_lane[lane_id]) >= 0:
		return left_lane[lane_id]
	if cross_right[lane_id] == 1 and is_valid(right_lane[lane_id]) and next_of(right_lane[lane_id]) >= 0:
		return right_lane[lane_id]
	return -1


# @AI:FN <=follow_system, crossing_system ; false for a median slot or an id past the table
func is_valid(lane_id: int) -> bool:
	return lane_id >= 0 and lane_id < total_lanes and length[lane_id] > 0.0


# @AI:FN <=FollowSystem._clamp_to_lane ; metres of drivable lane, 0 when the id is unused
func lane_length(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return length[lane_id]


# @AI:FN <=sim_world spawn ; lane id of one edge slot, -1 when that slot is not drivable
func lane_at(edge_id: int, slot: int) -> int:
	var lane_id := encode(edge_id, slot)
	return lane_id if is_valid(lane_id) else -1


# @AI:FN <=sim_world, crossing_system ; downstream lane id, -1 at a dead end
func next_of(lane_id: int) -> int:
	if lane_id < 0 or lane_id >= total_lanes:
		return -1
	return next_lane[lane_id]


# @AI:FN <=sim_world, crossing_system ; stop line distance in metres, NO_STOP_LINE when absent
func stop_line_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return NO_STOP_LINE
	return stop_line[lane_id]
