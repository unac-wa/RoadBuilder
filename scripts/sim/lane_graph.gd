class_name LaneGraph
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_topology|extends=refcounted|deps=lane_group.gd,curve_sample.gd,road_geometry.gd,lane_graph_build.gd|callers=lane_graph_build.gd,lane_graph_fill.gd,follow_system.gd,sim_world.gd,crossing_system.gd,route_planner.gd,change_system.gd,sim_view.gd|risk=3
#@ai:tags=sim,lane,graph,lane_id,encode,next.lane,entry.lanes,stop.line,solid.zone,stop.solid,speed.limit,arm,junction,turn,edge.link,routing,incremental,dirty.edge,dirty.node,version,face.cache,port.key,junction.rep,port.bucket,key.index,query,route.state,turn.cap,face.pose
# @AI:IMPL flat lane table for the sim: one integer id per drivable lane, no Lane or RoadEdge reference held
# @AI:IMPL the road source is duck typed: it only needs edges and edge.get_tangent, see lane_graph_source.gd
# @AI:IMPL junction groups: a port bucket, an arm list and a signal plan all live on the group rep
# @AI:IMPL build() patches the previous table in place for a small dirty set, full pass otherwise
# @AI:IMPL read side of the table: route_planner, follow_system and sim_view need nothing else
# @AI:WHY duck typing: RoadGraph is a Node that logs through the Log autoload, which is missing under --script
# @AI:WHY no inheritance: this class owns the table, the three build files are static and take it in
# @AI:INVARIANT state lives in this file only: lane_graph_build/fill/source read it through their first parameter
# @AI:INVARIANT lane_id = (edge_id << SLOT_BITS) | slot; slot is the index inside LaneGroup.lanes
# @AI:INVARIANT one Packed*Array per attribute, indexed by lane_id; length 0 marks an unused id
# @AI:INVARIANT s is measured from the travel start: forward lanes use curve s, backward lanes use total - s
# @AI:INVARIANT only travel lanes exist here: median kinds are skipped, their slot stays unused
# @AI:INVARIANT smaller slot sits on the RIGHT of travel: the paint cursor grows toward the left
# @AI:INVARIANT boundary index i is the line between slot i-1 and slot i, so it is slot i's right boundary
# @AI:INVARIANT arm index follows the outward angle order, the same order the mesh junction uses
# @AI:INVARIANT port key = junction rep, all member arms share one port bucket
# @AI:INVARIANT edge_nodes holds port keys: a key is a real node id, its position is the group centre
# @AI:WHY key not physical id: one junction group must present a single junction to lights and arms
# @AI:INVARIANT directed edge state = (edge_id << 32) | exit_node, the only routing state here
# @AI:INVARIANT version grows on every rebuild and dirty_edges lists what the last patch touched
# @AI:INVARIANT dirty_keys lists the port keys the last patch rebuilt, empty after a full pass
# @AI:INVARIANT every id is range checked by the queries, so a consumer never indexes a stale row
# @AI:CONSTRAINT no mesh, no Node, no file access, no Log dependency (must run under --script)
# @AI:CONSTRAINT the incremental path never scans the whole lane table: only the guard is O(edges)
# @AI:WHY no live_lanes repair on the plain path: the guard rejects any lane count change, so a row never loses validity
# @AI:IMPL structural patch: a small edge add or delete grows or clears only the rows of the delta
# @AI:SYNC docs/01_architecture/模拟架构.md:5.2

# @AI:VAR slot field width: 5 bits, so one edge carries at most MAX_SLOTS lanes
const SLOT_BITS := 5
const SLOT_MASK := (1 << SLOT_BITS) - 1
const MAX_SLOTS := 1 << SLOT_BITS
const JunctionPath = preload("res://scripts/core/road/junction_lane_path.gd")
const RampConnection = preload("res://scripts/sim/ramp_connection.gd")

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

# @AI:VAR side test tolerance: a cross Y this small is a straight link, not a turn
const TURN_SIDE_EPS := 0.05

# @AI:VAR incremental guard: a dirty set larger than a quarter of the edges is cheaper as a full pass
const DIRTY_SHARE := 4

# @AI:VAR rebuild serial: monotonic across instances, so a consumer sees a fresh table even after a full pass
# @AI:WHY owned here: LaneGraphBuild takes its number from next_serial, there is no second static state
static var _serial := 0

# @AI:VAR table identity for the consumers: bumped on every full and every incremental rebuild
var version := 0

# @AI:VAR edges whose rows the last rebuild touched, empty after a full pass
# @AI:INVARIANT a superset of the dirty edge ids: the arms of a dirty node and deleted edges are listed too
var dirty_edges := PackedInt32Array()

# @AI:VAR port keys whose bucket the last patch rebuilt, empty after a full pass
# @AI:WHY separate from dirty_edges: a signal plan and a spawn lane hang on a key, not on an edge
var dirty_keys := PackedInt32Array()

# @AI:VAR table size: max lane id + 1, unused ids keep length 0
var total_lanes := 0

# @AI:VAR compact list of the drivable lane ids, so the build loops skip the unused id gaps
# @AI:WHY id = (edge << 5) | slot: a table of a few thousand ids holds only a quarter as many lanes
var live_lanes := PackedInt32Array()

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
var wait_paths: Dictionary[int, JunctionPath.Wait] = {}
var ramps: Dictionary[int, RampConnection] = {}

# @AI:VAR per lane: desired speed in m/s, 1 = forward (b->a), 0 = backward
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

# @AI:VAR per lane: signed turn of the link ahead, -1 right, 0 straight, 1 left
# @AI:WHY signed: a right turn may proceed on red, a left one may not
var turn_side := PackedInt32Array()

# @AI:VAR per lane: face cache filled once with the row, so gap and view never resample the curve
# @AI:INVARIANT _in_p sits on s = 0, _out_p sits on s = run; the tangent is the travel direction
var _in_p := PackedVector3Array()
var _out_p := PackedVector3Array()
var _in_t := PackedVector3Array()
var _out_t := PackedVector3Array()

# @AI:VAR edge columns: curve length, conservative speed, port keys of both ends, drivable slots
# @AI:INVARIANT edge_nodes.x is the key of curve.a, edge_nodes.y the key of curve.b
var edge_len: Dictionary[int, float] = {}
var edge_speed: Dictionary[int, float] = {}
var edge_nodes: Dictionary[int, Vector2i] = {}
var edge_slots: Dictionary[int, PackedInt32Array] = {}

# @AI:VAR junction ports: key -> arm ordered edge ids, matching angle, matching outward dir
# @AI:INVARIANT port key = junction rep, so one group owns one list, one angle row and one dir row
var ports: Dictionary[int, PackedInt32Array] = {}
var port_angles: Dictionary[int, PackedFloat32Array] = {}
var port_dirs: Dictionary[int, PackedVector3Array] = {}
var node_pos: Dictionary[int, Vector3] = {}

# @AI:VAR key -> arm edge ids, the candidate list of an incremental port rebuild
# @AI:WHY index: _rebuild_node must not scan every edge, only the arms of the touched keys
var port_edges: Dictionary[int, PackedInt32Array] = {}

# @AI:VAR routing: directed state -> downstream states, straightest first
# @AI:VAR link_dot: (from edge << 32) | to edge -> travel dot at the shared node
# @AI:WHY int64 values: a state packs an edge and a node, PackedInt32Array would drop the edge part
var link_next: Dictionary[int, PackedInt64Array] = {}
var link_dot: Dictionary[int, float] = {}

# @AI:VAR boundary overrides copied from the road edge: edge -> boundary index -> MarkingForm
# @AI:WHY copied at build time: LaneGraph never keeps a RoadEdge reference, the table is immutable
var boundary_forms: Dictionary[int, Dictionary] = {}

# @AI:VAR structural snapshot of the last build, the only thing the incremental guard compares
# @AI:WHY edge_slots is the per edge lane snapshot: the guard compares the slot list against it
# @AI:WHY edge_ids: the structural diff baseline, an added or deleted edge is found by set difference
var _edge_count := 0
var _node_count := -1
var _max_edge := 0
var _edge_ids: Dictionary[int, bool] = {}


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


# @AI:FN <=LaneGraphFill._fill_edge, junction guides ; lateral cursor of every slot, same walk as the paint layer
# @AI:INVARIANT same walk as JunctionDesignRules.lane_centers, so paint and sim agree
static func lane_centers(group: LaneGroup) -> PackedFloat32Array:
	return JunctionPath.lane_centers(group)


# @AI:FN <=LaneGraphBuild.full, LaneGraphBuild.apply_patch ; one version stamp per rebuild, never repeated by a later table
static func next_serial() -> int:
	_serial += 1
	return _serial


# @AI:FN <=sim_world, route_planner, tests ; compile the road graph
# @AI:IMPL one line forward: the pipeline itself is static, see lane_graph_build.gd
# @AI:IMPL prev is patched in place when the dirty set is small, else a fresh table is returned
# @AI:WHY prev: the incremental path needs the previous rows, and the same object keeps the view caches
static func build(graph, curve_of: Callable, dirty: Dictionary = {}, prev: LaneGraph = null) -> LaneGraph:
	return LaneGraphBuild.build(graph, curve_of, dirty, prev)


# @AI:FN <=LaneGraphFill._link_next_lane ; nearest same-direction lane of an outgoing edge at a port key
func entry_lane(key: int, edge_id: int, from_slot: int) -> int:
	if not edge_slots.has(edge_id) or not edge_nodes.has(edge_id):
		return -1
	var want_forward: bool = edge_nodes[edge_id].x == key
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


# @AI:FN <=sim_world._prefer_clear ; every drivable lane of an edge at a port key that travels the same way
# @AI:SYNC entry_lane: same direction test, but the whole slot list instead of the nearest slot
func entry_lanes(key: int, edge_id: int) -> PackedInt32Array:
	var result := PackedInt32Array()
	if not edge_slots.has(edge_id) or not edge_nodes.has(edge_id):
		return result
	var want_forward: bool = edge_nodes[edge_id].x == key
	for slot in edge_slots[edge_id]:
		var lane_id := encode(edge_id, slot)
		if not is_valid(lane_id):
			continue
		if (forward[lane_id] == 1) == want_forward:
			continue
		result.append(lane_id)
	return result


# @AI:FN <=LaneGraphFill._rebuild_node_links ; other port key of an edge, -1 when the edge is unknown
func _other_node(edge_id: int, key: int) -> int:
	var ends: Vector2i = edge_nodes.get(edge_id, Vector2i(-1, -1))
	if ends.x == key:
		return ends.y
	if ends.y == key:
		return ends.x
	return -1


# @AI:FN <=LaneGraphBuild._reset_rows, LaneGraphFill._fill_lane_row ; position of an edge inside the port list of a key, -1 when absent
func _arm_of(key: int, edge_id: int) -> int:
	var list: PackedInt32Array = ports.get(key, PackedInt32Array())
	return list.find(edge_id)


# @AI:FN <=LaneGraphFill._rebuild_node_links, route_planner ; directed edge state, one per (edge, exit port key)
static func state_for(edge_id: int, exit_node_id: int) -> int:
	return (edge_id << 32) | (exit_node_id & 0xFFFFFFFF)


# @AI:FN <=route_planner ; edge part of a directed state
static func state_edge(state: int) -> int:
	return state >> 32


# @AI:FN <=route_planner, LaneGraphFill._link_next_lane ; exit node part of a directed state
static func state_exit(state: int) -> int:
	return state & 0xFFFFFFFF


# @AI:FN <=LaneGraphFill._link_next_lane, route_planner ; downstream states, straightest first, empty at a dead end
func next_states(state: int) -> PackedInt64Array:
	var states: PackedInt64Array = link_next.get(state, PackedInt64Array())
	return states


# @AI:FN <=LaneGraphBuild._turn_cap_lane, route_planner ; travel dot between two edges at their shared node, 1.0 when unlinked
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


# @AI:FN <=route_planner ; world position of a port key, the group centre for a junction, zero when missing
func node_position(key: int) -> Vector3:
	var pos: Vector3 = node_pos.get(key, Vector3.ZERO)
	return pos


# @AI:FN <=LaneGraphFill._write_stop_line ; arm count of a junction key, 0 when the key is not a port
# @AI:INVARIANT a group key counts every member arm, so a welded junction reads as a full crossing
func arm_count(key: int) -> int:
	var list: PackedInt32Array = ports.get(key, PackedInt32Array())
	return list.size()


# @AI:FN <=sim_world signal plans ; outward arm angles in radians, empty when unknown
func arm_angles(key: int) -> PackedFloat32Array:
	var angles: PackedFloat32Array = port_angles.get(key, PackedFloat32Array())
	return angles


# @AI:FN <=change_system, collision_system, sim_world, tests ; one of the two neighbours, -1 when neither fits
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


# @AI:FN <=FollowSystem.tick ; metres of drivable lane, 0 when the id is unused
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


# @AI:FN <=LaneGraphFill._link_gaps, sim_view ; drivable metres of the lane itself, junction gap excluded
func run_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return maxf(length[lane_id] - next_gap[lane_id], 0.0)


# @AI:FN <=sim_view ; junction interior metres from this exit face to the next entry face
func gap_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return next_gap[lane_id]


# 与 stop_line_of 一样从车道起点量起，第二停车线在交口内部。
func wait_stop_of(lane_id: int) -> float:
	var path: JunctionPath.Wait = wait_paths.get(lane_id)
	return run_of(lane_id) + path.stop if path != null else NO_STOP_LINE


# @AI:FN <=change_system ; turn ceiling in m/s, 0 when the lane continues straight
func turn_cap_of(lane_id: int) -> float:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0.0
	return turn_cap[lane_id]


# @AI:FN <=crossing_system ; -1 right, 0 straight or unknown, 1 left
func turn_side_of(lane_id: int) -> int:
	if lane_id < 0 or lane_id >= total_lanes:
		return 0
	return turn_side[lane_id]


# Trims, tangent and lateral offsets are common to every lane of this edge.
func matches_curve(eid: int, curve: CurveSample) -> bool:
	if not edge_slots.has(eid):
		return false
	var slots := edge_slots[eid]
	if slots.is_empty():
		return true
	var id := encode(eid, slots[0])
	var run := maxf(curve.total - curve.trim_a - curve.trim_b, MIN_LANE_LEN)
	var trim := curve.trim_b if forward[id] == 1 else curve.trim_a
	return is_equal_approx(trim_entry[id], trim) and is_equal_approx(run_of(id), run) \
		and face_pose_of(id, true).is_equal_approx(face_pose(id, true, curve)) \
		and face_pose_of(id, false).is_equal_approx(face_pose(id, false, curve))


# @AI:FN <=sim_view ; face pose: origin on the lane centre, basis.x along travel
# @AI:WHY cached twin: face_pose_of reads the fill time cache, this one accepts any curve
func face_pose(lane_id: int, at_exit: bool, curve: CurveSample) -> Transform3D:
	var at_a := (forward[lane_id] == 1) == at_exit
	return JunctionPath.face_pose(curve, at_a, forward[lane_id] == 1, center[lane_id])


# @AI:FN <=sim_view ; face pose straight from the row cache, no curve resample
# @AI:INVARIANT same result as face_pose on the curve the row was filled from
func face_pose_of(lane_id: int, at_exit: bool) -> Transform3D:
	if lane_id < 0 or lane_id >= total_lanes:
		return Transform3D.IDENTITY
	var travel := _out_t[lane_id] if at_exit else _in_t[lane_id]
	var origin := _out_p[lane_id] if at_exit else _in_p[lane_id]
	var z := travel.cross(Vector3.UP)
	if z.length_squared() < MIN_DIR:
		z = Vector3.RIGHT
	return Transform3D(Basis(travel, Vector3.UP, z.normalized()), origin)


# @AI:FN <=sim_world, crossing_system ; downstream lane id, -1 at a dead end
func next_of(lane_id: int) -> int:
	if lane_id < 0 or lane_id >= total_lanes:
		return -1
	return next_lane[lane_id]


func ramp_path(lane_id: int, target: int) -> RampConnection.Path:
	if not is_valid(lane_id):
		return null
	var ramp := ramps.get(exit_node[lane_id]) as RampConnection
	return ramp.paths.get(Vector2i(lane_id, target)) if ramp != null else null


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
