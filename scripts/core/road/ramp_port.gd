class_name RampPort
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_port_record|deps=none|callers=ramp_probe.gd,input_build.gd,road_topology.gd,mesh/road/ramp/ramp_plan.gd|risk=3
#@ai:tags=ramp,port,junction,merge,diverge,bidir,mouth,lane.map
# @AI:INVARIANT split_point sits on the old centreline; port_point sits on the old asphalt boundary
# @AI:INVARIANT port_point.y equals split_point.y: branch node keeps the old deck height
# @AI:INVARIANT side is the lateral sign of the endpoint relative to the old centreline

# @AI:VAR ramp direction at the port: traffic enters main, leaves main or both
enum Kind {
	MERGE,
	DIVERGE,
	BIDIR,
}

# @AI:VAR old main road identity: edge id + split station along its a->b curve
var main_edge := -1
var split_station := 0.0
# @AI:VAR old centreline point at split station (y = old deck height)
var split_point := Vector3.ZERO
# @AI:VAR old asphalt boundary point where the branch endpoint snaps (y = old deck height)
var port_point := Vector3.ZERO
# @AI:VAR -1 right, +1 left of old a->b travel
var side := 0
var angle_deg := 0.0
# @AI:VAR ramp kind: MERGE enters main, DIVERGE leaves main, BIDIR lane refined in mesh
var ramp_kind := Kind.MERGE
# 双向口按主路近侧车流记录主方向，连接组仍沿用 MERGE / DIVERGE 两种取值。
var primary_kind := Kind.MERGE

# 长度从主路切分点沿车流方向量取（分流反向量取），包含全宽段和渐缩段。
const MIN_PARALLEL_M := 18.0
const MIN_TAPER_M := 10.0
const MIN_RUN_M := MIN_PARALLEL_M + MIN_TAPER_M
const AUTO_MERGE_M := 60.0
const AUTO_DIVERGE_M := 48.0
const END_RESERVE_M := 0.5
const SHARED_ARM_RATIO := 0.45
var mode_selected := false
var speed_lane := false:
	set(value):
		speed_lane = value
		mode_selected = true
var run_m := 0.0
var target_m := 0.0
var actual_m := 0.0
var reason := ""

# @AI:VAR endpoint index of the branch edge; -1 = new edge not created yet
var branch_edge_end := -1

# @AI:VAR lane mapping: branch lane -> main lane, direction = Kind
# @AI:SCHEMA lane_map: branch_lane:int ; main_lane:int ; direction:int ; main_lane -1 = new gradient lane
var lane_map: Array[Dictionary] = []

# @AI:VAR geometry helpers read by the mesh layer: old half width, lateral offset, old a->b tangent
var half_width := 0.0
var offset := 0.0
var port_tangent := Vector3.FORWARD


func fit_speed_lane(graph: RoadGraph, curve: CurveSample, other_station := -1.0) -> bool:
	reason = ""
	if not speed_lane:
		target_m = 0.0
		actual_m = 0.0
		return true
	if graph == null or curve == null or not graph.edges.has(main_edge):
		reason = "未找到变速车道所在的主路"
		return false
	var edge: RoadEdge = graph.edges[main_edge]
	var flow := primary_kind if ramp_kind == Kind.BIDIR else ramp_kind
	var travel := 0
	for i in edge.lane_group.lanes.size():
		var lane := edge.lane_group.lanes[i if side < 0 else -1 - i]
		if Lane.is_median(lane.kind):
			break
		if lane.kind in [Lane.Kind.MOTOR, Lane.Kind.BUS]:
			travel = -1 if lane.forward else 1
			break
	if travel == 0:
		reason = "主路近侧没有可接入的机动车道"
		return false
	var toward_b := (travel > 0) == (flow == Kind.MERGE)
	var length := curve.total - split_station if toward_b else split_station
	var far := edge.b if toward_b else edge.a
	var far_trim := curve.trim_b if toward_b else curve.trim_a
	var room := speed_budget(graph, far, length, far_trim)
	if other_station >= 0.0 and (other_station > split_station) == toward_b:
		room = minf(room, absf(other_station - split_station) * SHARED_ARM_RATIO)
	return fit_length(flow == Kind.MERGE, room)


static func speed_budget(graph: RoadGraph, far: int, length: float, far_trim: float) -> float:
	var group := graph.junction_group(graph.junction_of(far))
	if group != null and group.ramp:
		# 两个匝道口各自解算，互不借用对端可能随编辑变化的裁剪区。
		return length * SHARED_ARM_RATIO
	return maxf(0.0, length - far_trim - END_RESERVE_M)


func fit_length(merge: bool, room: float) -> bool:
	reason = ""
	run_m = clampf(run_m, 0.0, JunctionGroup.MAX_RUN_M) if is_finite(run_m) else 0.0
	target_m = run_m if run_m > 0.0 else (AUTO_MERGE_M if merge else AUTO_DIVERGE_M)
	actual_m = minf(target_m, maxf(room, 0.0))
	if actual_m < MIN_RUN_M:
		reason = "变速车道目标 %.1f m，可用 %.1f m，至少需要 %.0f m。请调整长度、移动匝道口或改为直接接入" % [target_m, actual_m, MIN_RUN_M]
		return false
	return true
