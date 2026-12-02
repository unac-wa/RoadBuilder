class_name LaneGraph
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_topology|deps=lane.gd,lane_group.gd,road_geometry.gd|callers=follow_system.gd,sim_world.gd,crossing_system.gd,route_planner.gd,change_system.gd,sim_view.gd|risk=3
#@ai:tags=sim,lane,graph,lane_id,encode,next.lane,stop.line,solid.zone,stop.solid,speed.limit,arm,junction,turn,edge.link,routing
# @AI:IMPL flat lane table for the sim: one integer id per drivable lane, no Lane or RoadEdge reference held
# @AI:IMPL the road source is duck typed: it only needs edges and edge.get_tangent
# @AI:WHY duck typing: RoadGraph is a Node that logs through the Log autoload, which is missing under --script
# @AI:INVARIANT lane_id = (edge_id << SLOT_BITS) | slot; slot is the index inside LaneGroup.lanes
# @AI:INVARIANT one Packed*Array per attribute, indexed by lane_id; length 0 marks an unused id
# @AI:INVARIANT s is measured from the travel start: forward lanes use curve s, backward lanes use total - s
# @AI:INVARIANT only travel lanes exist here: median kinds are skipped, their slot stays unused
# @AI:INVARIANT smaller slot sits on the RIGHT of travel: the paint cursor grows toward the left
# @AI:INVARIANT boundary index i is the line between slot i-1 and slot i, so it is slot i's right boundary
# @AI:INVARIANT arm index follows the outward angle order, the same order the mesh junction uses
# @AI:INVARIANT directed edge state = (edge_id << 32) | exit_node, the only routing state here
# @AI:CONSTRAINT no mesh, no Node, no file access, no Log dependency (must run under --script)
# @AI:SYNC docs/模拟架构.md:5.2

# @AI:VAR slot field width: 5 bits, so one edge carries at most MAX_SLOTS lanes
const SLOT_BITS := 5
const SLOT_MASK := (1 << SLOT_BITS) - 1
const MAX_SLOTS := 1 << SLOT_BITS

# @AI:VAR fallback when speed_limits[i] is 0 (unset): 50 km/h in m/s
const DEFAULT_SPEED := 13.9

# @AI:VAR floor for a lane whose two trims already eat the whole curve
const MIN_LANE_LEN := 1.0

# @AI:VAR stop line sentinel: -1 means this lane end carries no stop line
const NO_STOP_LINE := -1.0

# @AI:VAR approach solid sentinel: -1 means this lane end carries no painted solid zone
const NO_SOLID := -1.0

# @AI:VAR downstream pick: reject only sharp reversals, a perpendicular turn stays allowed
const MIN_TURN_DOT := -0.2

# @AI:VAR geometric guard: a direction shorter than this counts as unresolved
const MIN_DIR := 0.000001

# @AI:VAR stop line furniture, mirrored from road_mesh_base so the sim stops on the painted band
# @AI:INVARIANT band sits at trim + STOP_PAD + crosswalk + STOP_GAP + setback, STOP_WIDTH wide
const STOP_PAD := 0.8
const STOP_GAP := 0.7
const STOP_WIDTH := 0.35

# @AI:VAR turn comfort: lateral accel ceiling and the travel dot above which a link counts as straight
# @AI:WHY lateral first: a turn is limited by comfort, not by the painted limit, so v = sqrt(a * R)
# @AI:WHY a floor: a narrow junction would otherwise crawl, the minimum is share * limit clamped to TURN_MIN_SPEED
const TURN_LAT_ACCEL := 4.0
const TURN_STRAIGHT_DOT := 0.94
const TURN_SPEED_SHARE := 0.55
const TURN_MIN_SPEED := 6.0

# @AI:VAR table size: max lane id + 1, unused ids keep length 0
var total_lanes := 0

# @AI:VAR per lane: metres from the travel start, lane width, lateral cursor
# @AI:INVARIANT center keeps the road_mesh paint convention: it walks from -total_width * 0.5 upward
var length := PackedFloat32Array()
var width := PackedFloat32Array()
var center := PackedFloat32Array()

# @AI:VAR per lane: junction face trim at the entry end, s = 0 sits exactly on that face
var trim_entry := PackedFloat32Array()

# @AI:VAR per lane: junction interior distance from this exit face to the next entry face
# @AI:INVARIANT length = run + next_gap, so the turn is covered at the car's own speed
var next_gap := PackedFloat32Array()

# @AI:VAR per lane: desired speed in m/s, 1 = forward (a->b), 0 = backward
var speed_limit := PackedFloat32Array()
var forward := PackedByteArray()

# @AI:VAR per lane: source edge, slot inside LaneGroup.lanes, downstream lane id
# @AI:VAR manual: 1 when the user drew a guide pair, so sim_world may skip the planned route
var edge_id_of := PackedInt32Array()
var slot_of := PackedInt32Array()
var next_lane := PackedInt32Array()
var manual := PackedByteArray()

# @AI:VAR per lane: same direction neighbour on the larger / smaller slot, -1 when none
# @AI:VAR smaller slot sits on the RIGHT of travel, so left_lane is the larger slot
# @AI:VAR cross_left/right: 1 when that boundary is crossable, 0 for a solid line
var left_lane := PackedInt32Array()
var right_lane := PackedInt32Array()
var cross_left := PackedByteArray()
var cross_right := PackedByteArray()

# @AI:VAR per lane: node the car enters from, node it leaves toward, stop line distance
# @AI:VAR solid_s: start of the painted approach solid zone in s, NO_SOLID when absent
var entry_node := PackedInt32Array()
var exit_node := PackedInt32Array()
var stop_line := PackedFloat32Array()
var solid_s := PackedFloat32Array()

# @AI:VAR per lane: arm index of this edge at the exit node, -1 when the node is unknown
var arm_index := PackedInt32Array()

# @AI:VAR per lane: speed ceiling for the turn ahead in m/s, 0 means the link is straight
# @AI:WHY stored, not recomputed: FollowSystem reads it every tick, acos per car per frame is waste
var turn_cap := PackedFloat32Array()

# @AI:VAR edge columns: curve length, conservative speed, end nodes, drivable slots
var edge_len: Dictionary[int, float] = {}
var edge_speed: Dictionary[int, float] = {}
var edge_nodes: Dictionary[int, Vector2i] = {}
var edge_slots: Dictionary[int, PackedInt32Array] = {}

# @AI:VAR junction ports: node -> arm ordered edge ids, matching angle, matching outward dir
var ports: Dictionary[int, PackedInt32Array] = {}
var port_angles: Dictionary[int, PackedFloat32Array] = {}
var port_dirs: Dictionary[int, PackedVector3Array] = {}
var node_pos: Dictionary[int, Vector3] = {}

# @AI:VAR routing: directed state -> downstream states, straightest first
# @AI:VAR link_dot: (from edge << 32) | to edge -> travel dot at the shared node
# @AI:WHY int64 values: a state packs an edge and a node, PackedInt32Array would drop the edge part
var link_next: Dictionary[int, PackedInt64Array] = {}
var link_dot: Dictionary[int, float] = {}

# @AI:VAR boundary overrides copied from the road edge: edge -> boundary index -> MarkingForm
# @AI:WHY copied at build time: LaneGraph never keeps a RoadEdge reference, the table is immutable
var boundary_forms: Dictionary[int, Dictionary] = {}


# @AI:INNER one junction arm, only used while ranking a node port list at build time
class Port extends RefCounted:
	var edge := -1
	var angle := 0.0
	var dir := Vector3.ZERO
	var dot := 0.0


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


# @AI:FN <=sim_world, route_planner, tests ; compile the whole road graph
# @AI:WHY curve_of as a Callable: the sim layer must not import scripts/mesh
static func build(graph, curve_of: Callable) -> LaneGraph:
	var result := LaneGraph.new()
	if graph == null:
		return result
	var curves := _sample_curves(graph, curve_of)
	result._allocate(graph)
	result._build_ports(graph, curves)
	result._fill_lanes(graph, curves)
	result._link_next(graph)
	result._link_gaps(curves)
	result._compute_turn_caps()
	result._link_neighbors()
	return result


# @AI:FN <=build ; one curve sample per edge, edges without geometry are dropped
static func _sample_curves(graph, curve_of: Callable) -> Dictionary:
	var curves := {}
	for edge_id in graph.edges:
		var curve: CurveSample = curve_of.call(int(edge_id))
		if curve == null or curve.total <= 0.0:
			continue
		curves[int(edge_id)] = curve
	return curves


# @AI:FN <=build ; size every column once, so lookups never resize
func _allocate(graph) -> void:
	var max_edge := 0
	for edge_id in graph.edges:
		max_edge = maxi(max_edge, int(edge_id))
	total_lanes = (max_edge << SLOT_BITS) | SLOT_MASK
	total_lanes += 1
	length.resize(total_lanes)
	trim_entry.resize(total_lanes)
	next_gap.resize(total_lanes)
	width.resize(total_lanes)
	center.resize(total_lanes)
	speed_limit.resize(total_lanes)
	forward.resize(total_lanes)
	edge_id_of.resize(total_lanes)
	slot_of.resize(total_lanes)
	next_lane.resize(total_lanes)
	manual.resize(total_lanes)
	left_lane.resize(total_lanes)
	right_lane.resize(total_lanes)
	cross_left.resize(total_lanes)
	cross_right.resize(total_lanes)
	entry_node.resize(total_lanes)
	exit_node.resize(total_lanes)
	stop_line.resize(total_lanes)
	solid_s.resize(total_lanes)
	arm_index.resize(total_lanes)
	turn_cap.resize(total_lanes)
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
	solid_s.fill(NO_SOLID)
	arm_index.fill(-1)


# @AI:BLOCK tags=junction,arm,port,angle,turn.link ; one port list per node, ordered by outward angle
# @AI:FN <=build ; arm order must match road_mesh_builder NodeInfo.arms, which sorts by angle
func _build_ports(graph, curves: Dictionary) -> void:
	var buckets: Dictionary[int, Array] = {}
	for edge_id in curves:
		var curve: CurveSample = curves[edge_id]
		var edge = graph.edges.get(edge_id)
		node_pos[int(curve.a)] = curve.p0
		node_pos[int(curve.b)] = curve.p3
		edge_nodes[edge_id] = Vector2i(int(curve.a), int(curve.b))
		edge_len[edge_id] = curve.total
		edge_speed[edge_id] = DEFAULT_SPEED
		_add_port(buckets, int(curve.a), edge_id, _outward(curve, edge, int(curve.a)))
		_add_port(buckets, int(curve.b), edge_id, _outward(curve, edge, int(curve.b)))
	for node in buckets:
		var list: Array = buckets[node]
		list.sort_custom(_port_less)
		var ids := PackedInt32Array()
		var angles := PackedFloat32Array()
		var dirs := PackedVector3Array()
		for port in list:
			ids.append(port.edge)
			angles.append(port.angle)
			dirs.append(port.dir)
		ports[node] = ids
		port_angles[node] = angles
		port_dirs[node] = dirs
	_build_links()


# @AI:FN <=_build_ports ; append one arm to its node bucket
func _add_port(buckets: Dictionary[int, Array], node: int, edge_id: int, dir: Vector3) -> void:
	var port := Port.new()
	port.edge = edge_id
	port.dir = dir
	port.angle = atan2(dir.z, dir.x)
	var bucket: Array = buckets.get(node, [])
	bucket.append(port)
	buckets[node] = bucket


# @AI:FN <=_build_ports ; outward direction with three fallbacks: edge override, curve dir, chord
func _outward(curve: CurveSample, edge, node: int) -> Vector3:
	var dir := Vector3.ZERO
	if node == curve.a:
		dir = curve.start_dir
	elif node == curve.b:
		dir = -curve.end_dir
	if dir.length_squared() < MIN_DIR and edge != null:
		dir = edge.get_tangent(node)
	if dir.length_squared() < MIN_DIR:
		var here := curve.p0 if node == curve.a else curve.p3
		var other := curve.p3 if node == curve.a else curve.p0
		dir = other - here
	if dir.length_squared() < MIN_DIR:
		return Vector3.ZERO
	return dir.normalized()


# @AI:FN <=_build_links ; rank every outgoing arm by how straight it continues the incoming travel
# @AI:WHY one slot per incoming state: a car keeps exactly one continuation, routing picks the rest
func _build_links() -> void:
	for node in ports:
		var ids := ports[node]
		var dirs := port_dirs[node]
		for i in ids.size():
			var from_edge := ids[i]
			var in_dir := -dirs[i]
			var ranked: Array[Port] = []
			for j in ids.size():
				if j == i:
					continue
				var dot := in_dir.dot(dirs[j])
				if dot <= MIN_TURN_DOT:
					continue
				var port := Port.new()
				port.edge = ids[j]
				port.dot = dot
				ranked.append(port)
			ranked.sort_custom(_port_dot_less)
			var states := PackedInt64Array()
			for port in ranked:
				var next_exit := _other_node(port.edge, node)
				if next_exit < 0:
					continue
				states.append(state_for(port.edge, next_exit))
				link_dot[(from_edge << 32) | port.edge] = port.dot
			link_next[state_for(from_edge, node)] = states


# @AI:FN <=_fill_lanes ; one row per travel lane, medians are skipped
func _fill_lanes(graph, curves: Dictionary) -> void:
	for edge_id in curves:
		var edge = graph.edges.get(edge_id)
		if edge == null:
			continue
		var curve: CurveSample = curves[edge_id]
		var group: LaneGroup = edge.lane_group
		var centers := lane_centers(group)
		var solid_len := _stop_solid_of(edge)
		var slots := PackedInt32Array()
		var edge_min := INF
		for slot in group.lanes.size():
			var lane: Lane = group.lanes[slot]
			if Lane.is_median(lane.kind):
				continue
			slots.append(slot)
			var lane_id := encode(edge_id, slot)
			# @AI:INVARIANT forward means b->a: the paint layer puts a forward stop line and arrow at the a end
			var trip_exit := int(curve.a) if lane.forward else int(curve.b)
			width[lane_id] = lane.width
			center[lane_id] = centers[slot]
			forward[lane_id] = 1 if lane.forward else 0
			edge_id_of[lane_id] = edge_id
			slot_of[lane_id] = slot
			entry_node[lane_id] = int(curve.b) if lane.forward else int(curve.a)
			exit_node[lane_id] = trip_exit
			arm_index[lane_id] = _arm_of(trip_exit, edge_id)
			# @AI:WHY both faces: the turn must run across the junction, so s starts and ends on the trim
			var trim_in: float = curve.trim_b if lane.forward else curve.trim_a
			var trim_exit: float = curve.trim_a if lane.forward else curve.trim_b
			trim_entry[lane_id] = trim_in
			length[lane_id] = maxf(curve.total - trim_in - trim_exit, MIN_LANE_LEN)
			var band: float = edge.crosswalk_length_a if lane.forward else edge.crosswalk_length_b
			var reach := STOP_PAD + band + STOP_GAP + lane.setback
			if arm_count(trip_exit) >= 3:
				# @AI:INVARIANT measured from the entry face, so the nose still lands on the painted band
				stop_line[lane_id] = length[lane_id] - reach - STOP_WIDTH
				# @AI:INVARIANT the solid zone ends on the stop line, same length the paint layer uses
				var solid_start: float = stop_line[lane_id] - (lane.setback + solid_len)
				solid_s[lane_id] = maxf(solid_start, 0.0)
			else:
				stop_line[lane_id] = NO_STOP_LINE
				solid_s[lane_id] = NO_SOLID
			var raw_speed: int = group.speed_limits[slot] if slot < group.speed_limits.size() else 0
			var metres := float(raw_speed) / 3.6 if raw_speed > 0 else DEFAULT_SPEED
			speed_limit[lane_id] = metres
			edge_min = minf(edge_min, metres)
		edge_slots[edge_id] = slots
		edge_speed[edge_id] = edge_min if edge_min < INF else DEFAULT_SPEED
		boundary_forms[edge_id] = _read_boundaries(edge, group.lanes.size())


# @AI:FN <=_fill_lanes ; painted approach solid length of the edge, 0 when the source carries none
# @AI:WHY duck typed: the sim layer never imports RoadEdge, and a test fixture may omit the field
func _stop_solid_of(edge) -> float:
	var value: Variant = edge.get("stop_solid")
	if value == null:
		return 0.0
	return float(value)


# @AI:FN <=_fill_lanes ; snapshot of the sparse boundary overrides, AUTO resolves to crossable
func _read_boundaries(edge, lane_total: int) -> Dictionary:
	var forms := {}
	if not edge.has_method("get_marking_form"):
		return forms
	for boundary in lane_total + 1:
		forms[boundary] = int(edge.get_marking_form(boundary))
	return forms


# @AI:FN <=_fill_lanes ; position of an edge inside its node port list, -1 when absent
func _arm_of(node: int, edge_id: int) -> int:
	var list: PackedInt32Array = ports.get(node, PackedInt32Array())
	return list.find(edge_id)


# @AI:FN <=_link_next ; manual guide override first, straightest downstream second
# @AI:WHY the guide wire is the owner of the turn: a user drawn pair must win over the geometry
func _link_next(graph) -> void:
	for lane_id in total_lanes:
		if length[lane_id] <= 0.0:
			continue
		var manual_id := _manual_next(graph, lane_id)
		if manual_id >= 0:
			next_lane[lane_id] = manual_id
			manual[lane_id] = 1
			continue
		var states := next_states(state_for(edge_id_of[lane_id], exit_node[lane_id]))
		if states.is_empty():
			continue
		var next_edge := state_edge(states[0])
		var target := entry_lane(exit_node[lane_id], next_edge, slot_of[lane_id])
		if target >= 0:
			next_lane[lane_id] = target


# @AI:FN <=_link_next ; lane of the stored guide pair of this entry lane, -1 when the user drew none
func _manual_next(graph, lane_id: int) -> int:
	if graph == null or not graph.has_method("get_junction_design"):
		return -1
	var design = graph.get_junction_design(exit_node[lane_id])
	if design == null:
		return -1
	for row in design.guide_overrides:
		if int(row.x) != edge_id_of[lane_id] or int(row.y) != slot_of[lane_id]:
			continue
		var target := encode(int(row.z), int(row.w))
		if is_valid(target):
			return target
	return -1


# @AI:FN <=_link_next ; nearest same-direction lane of an outgoing edge at a node
func entry_lane(node: int, edge_id: int, from_slot: int) -> int:
	if not edge_slots.has(edge_id) or not edge_nodes.has(edge_id):
		return -1
	var want_forward: bool = edge_nodes[edge_id].x == node
	var best := -1
	var best_delta := MAX_SLOTS
	for slot in edge_slots[edge_id]:
		var lane_id := encode(edge_id, slot)
		if not is_valid(lane_id):
			continue
		# @AI:WHY compare the a->b flag: forward == 1 already means b->a, the inverse of want_forward
		if (forward[lane_id] == 1) == want_forward:
			continue
		var delta := absi(slot - from_slot)
		if delta < best_delta:
			best_delta = delta
			best = lane_id
	return best


# @AI:FN <=_fill_lanes ; other end of an edge, -1 when the edge is unknown
func _other_node(edge_id: int, node: int) -> int:
	var ends: Vector2i = edge_nodes.get(edge_id, Vector2i(-1, -1))
	if ends.x == node:
		return ends.y
	if ends.y == node:
		return ends.x
	return -1


# @AI:FN <=_build_links, route_planner ; directed edge state, one per (edge, exit node)
static func state_for(edge_id: int, exit_node_id: int) -> int:
	return (edge_id << 32) | (exit_node_id & 0xFFFFFFFF)


# @AI:FN <=route_planner ; edge part of a directed state
static func state_edge(state: int) -> int:
	return state >> 32


# @AI:FN <=route_planner ; exit node part of a directed state
static func state_exit(state: int) -> int:
	return state & 0xFFFFFFFF


# @AI:FN <=link_next, route_planner ; downstream states, straightest first, empty at a dead end
func next_states(state: int) -> PackedInt64Array:
	var states: PackedInt64Array = link_next.get(state, PackedInt64Array())
	return states


# @AI:FN <=route_planner ; travel dot between two edges at their shared node, 1.0 when unlinked
func turn_dot(from_edge: int, to_edge: int) -> float:
	var dot: float = link_dot.get((from_edge << 32) | to_edge, 1.0)
	return dot


# @AI:FN <=route_planner ; metres of an edge curve, 0 when unknown
func edge_length(edge_id: int) -> float:
	var metres: float = edge_len.get(edge_id, 0.0)
	return metres


# @AI:FN <=route_planner ; slowest travel lane of an edge, DEFAULT_SPEED when unknown
func edge_speed_of(edge_id: int) -> float:
	var metres: float = edge_speed.get(edge_id, DEFAULT_SPEED)
	return maxf(metres, 1.0)


# @AI:FN <=route_planner ; world position of a node, zero when the geometry is missing
func node_position(node: int) -> Vector3:
	var pos: Vector3 = node_pos.get(node, Vector3.ZERO)
	return pos


# @AI:FN <=_build_ports ; arm count of a junction, 0 when the node is not a port
func arm_count(node: int) -> int:
	var list: PackedInt32Array = ports.get(node, PackedInt32Array())
	return list.size()


# @AI:FN <=sim_world signal plans ; outward arm angles in degrees, empty when unknown
func arm_angles(node: int) -> PackedFloat32Array:
	var angles: PackedFloat32Array = port_angles.get(node, PackedFloat32Array())
	return angles


# @AI:FN <=_link_neighbors ; same direction neighbours across a non median lane, plus the boundary style
func _link_neighbors() -> void:
	for lane_id in total_lanes:
		if length[lane_id] <= 0.0:
			continue
		var edge_id: int = edge_id_of[lane_id]
		var slot := slot_of[lane_id]
		var want_forward: bool = forward[lane_id] == 1
		var lower := _neighbor_slot(edge_id, slot, -1, want_forward)
		if lower >= 0:
			right_lane[lane_id] = encode(edge_id, lower)
			cross_right[lane_id] = 1 if _crossable(edge_id, slot) else 0
		var upper := _neighbor_slot(edge_id, slot, 1, want_forward)
		if upper >= 0:
			left_lane[lane_id] = encode(edge_id, upper)
			cross_left[lane_id] = 1 if _crossable(edge_id, slot + 1) else 0


# @AI:FN <=_link_neighbors ; nearest drivable slot step with the same travel heading
func _neighbor_slot(edge_id: int, slot: int, step: int, want_forward: bool) -> int:
	var probe := slot + step
	while probe >= 0 and probe < MAX_SLOTS:
		var lane_id := encode(edge_id, probe)
		if not is_valid(lane_id):
			return -1
		if (forward[lane_id] == 1) == want_forward:
			return probe
		probe += step
	return -1


# @AI:FN <=_link_neighbors ; a SOLID override blocks, AUTO and every dash stay crossable
func _crossable(edge_id: int, boundary: int) -> bool:
	var forms: Dictionary = boundary_forms.get(edge_id, {})
	return int(forms.get(boundary, 0)) != 2


# @AI:FN <=sim_world, tests ; one of the two neighbours, -1 when neither fits
func change_target(lane_id: int) -> int:
	if not is_valid(lane_id):
		return -1
	var right := right_lane[lane_id]
	if cross_right[lane_id] == 1 and is_valid(right) and next_of(right) >= 0:
		return right
	var left := left_lane[lane_id]
	if cross_left[lane_id] == 1 and is_valid(left) and next_of(left) >= 0:
		return left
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


# @AI:FN <=sim_view ; station of the entry face, the view maps s from there
func trim_entry_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return trim_entry[lane_id]


# @AI:FN <=sim_world._next_lane ; true when the next lane came from a drawn guide pair
func manual_next_of(lane_id: int) -> bool:
	if lane_id < 0 or lane_id >= total_lanes:
		return false
	return manual[lane_id] == 1


# @AI:BLOCK tags=junction,gap,face ; the junction interior is charged to the incoming lane
# @AI:FN <=build ; every lane with a continuation grows by the distance between the two faces
# @AI:WHY fold the gap into length: the car then crosses the junction at its own speed, no view rush
func _link_gaps(curves: Dictionary) -> void:
	for lane_id in total_lanes:
		if length[lane_id] <= 0.0:
			continue
		var next := next_lane[lane_id]
		if next < 0:
			continue
		var here: CurveSample = curves.get(edge_id_of[lane_id], null)
		var there: CurveSample = curves.get(edge_id_of[next], null)
		if here == null or there == null:
			continue
		var gap := face_pose(lane_id, true, here).origin.distance_to(face_pose(next, false, there).origin)
		next_gap[lane_id] = gap
		length[lane_id] += gap


# @AI:FN <=_link_gaps, sim_view ; drivable metres of the lane itself, junction gap excluded
func run_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return maxf(length[lane_id] - next_gap[lane_id], 0.0)


# @AI:FN <=sim_view ; junction interior metres from this exit face to the next entry face
func gap_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return next_gap[lane_id]


# @AI:FN <=build, FollowSystem ; comfort speed ceiling of the turn this lane feeds, 0 = straight
# @AI:WHY radius = gap / angle: a wide junction lets the same turn be taken faster
# @AI:WHY floor: a short junction gap must not drag the whole turn down to a crawl
func _compute_turn_caps() -> void:
	for lane_id in total_lanes:
		turn_cap[lane_id] = 0.0
		if length[lane_id] <= 0.0:
			continue
		var next := next_lane[lane_id]
		if next < 0:
			continue
		var dot := turn_dot(edge_id_of[lane_id], edge_id_of[next])
		if dot >= TURN_STRAIGHT_DOT:
			continue
		var angle := acos(clampf(dot, -1.0, 1.0))
		var radius := maxf(next_gap[lane_id], MIN_LANE_LEN) / maxf(angle, MIN_LANE_LEN)
		var floor := maxf(speed_limit[lane_id] * TURN_SPEED_SHARE, TURN_MIN_SPEED)
		turn_cap[lane_id] = minf(speed_limit[lane_id], maxf(sqrt(TURN_LAT_ACCEL * radius), floor))


# @AI:FN <=change_system ; turn ceiling in m/s, 0 when the lane continues straight
func turn_cap_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return turn_cap[lane_id]


# @AI:FN <=_link_gaps, sim_view ; curve station of the entry face, s = 0 sits on it
func _entry_station(lane_id: int, curve: CurveSample) -> float:
	var entry := trim_entry[lane_id]
	return curve.total - entry if forward[lane_id] == 1 else entry


# @AI:FN <=_link_gaps, sim_view ; curve station of the exit face, s = run sits on it
func _exit_station(lane_id: int, curve: CurveSample) -> float:
	var entry := _entry_station(lane_id, curve)
	return entry - run_of(lane_id) if forward[lane_id] == 1 else entry + run_of(lane_id)


# @AI:FN <=_link_gaps, sim_view ; face pose: origin on the lane centre, basis.x along travel
func face_pose(lane_id: int, at_exit: bool, curve: CurveSample) -> Transform3D:
	var station := _exit_station(lane_id, curve) if at_exit else _entry_station(lane_id, curve)
	var head := RoadGeometry.point_at_station(curve, station)
	var dir := _station_dir(curve, station)
	var travel := -dir if forward[lane_id] == 1 else dir
	var z := travel.cross(Vector3.UP)
	if z.length_squared() < MIN_DIR:
		z = Vector3.RIGHT
	return Transform3D(Basis(travel, Vector3.UP, z.normalized()), head + RoadGeometry.lateral(dir) * center[lane_id])


# @AI:FN <=face_pose ; a to b tangent at a station, forward difference then backward fallback
static func _station_dir(curve: CurveSample, station: float) -> Vector3:
	var head := RoadGeometry.point_at_station(curve, station)
	var ahead := RoadGeometry.point_at_station(curve, minf(station + 0.5, curve.total))
	var dir := ahead - head
	if dir.length_squared() < MIN_DIR:
		var back := RoadGeometry.point_at_station(curve, maxf(station - 0.5, 0.0))
		dir = head - back
	if dir.length_squared() < MIN_DIR:
		return Vector3.FORWARD
	return dir.normalized()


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


# @AI:FN <=change_system ; start of the painted approach solid zone in s, NO_SOLID when absent
func solid_from(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return NO_SOLID
	return solid_s[lane_id]


# @AI:FN <=sim_world signal plans ; arm index of a lane at its exit node, -1 when unknown
func arm_of(lane_id: int) -> int:
	if lane_id < 0 or lane_id >= total_lanes:
		return -1
	return arm_index[lane_id]


# @AI:FN <=_build_ports ; ascending angle, the mesh junction uses the same order
static func _port_less(a: Port, b: Port) -> bool:
	return a.angle < b.angle


# @AI:FN <=_build_links ; straightest continuation first
static func _port_dot_less(a: Port, b: Port) -> bool:
	return a.dot > b.dot
