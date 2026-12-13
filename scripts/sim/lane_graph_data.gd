class_name LaneGraphData
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_graph_state|extends=none|deps=lane_group.gd|next=lane_graph_query.gd|risk=3
#@ai:tags=sim,lane,graph,state,lane_id,encode,table,port.key
# @AI:INVARIANT state lives in this part only: every later part inherits the consts, the columns and Port
# @AI:INVARIANT a later part never redeclares a column, so one table shape holds the whole chain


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

# @AI:VAR side test tolerance: a cross Y this small is a straight link, not a turn
const TURN_SIDE_EPS := 0.05

# @AI:VAR incremental guard: a dirty set larger than a quarter of the edges is cheaper as a full pass
const DIRTY_SHARE := 4

# @AI:VAR rebuild serial: monotonic across instances, so a consumer sees a fresh table even after a full pass
static var _serial := 0

# @AI:VAR table identity for the consumers: bumped on every full and every incremental rebuild
var version := 0

# @AI:VAR edges whose rows the last rebuild touched, empty after a full pass
# @AI:INVARIANT a superset of the dirty edge ids: the arms of a dirty node are listed too
var dirty_edges := PackedInt32Array()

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
var _edge_count := 0
var _node_count := -1
var _max_edge := 0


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
