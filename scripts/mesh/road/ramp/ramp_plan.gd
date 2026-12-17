class_name RampPlan
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_plan|deps=context/mesh_context.gd,data/node_info.gd,data/arm_info.gd,junction/junction_panel.gd,geometry/road_mesh_geometry.gd|callers=paint/mesh_node_paint.gd,ramp/ramp_surface.gd,ramp/ramp_paint.gd|risk=5
#@ai:tags=ramp,merge,diverge,gore,port,trim,lane.map,plan
# @AI:INVARIANT pure data: built on the main thread at COLLECT, read by workers without touching the graph
# @AI:INVARIANT trims include the edge slide of the port end: edge faces stop exactly at the patch port
# @AI:INVARIANT column j of a strip is lane boundary j: trunk 0..N, branch 0..N, inner edges meet at the seam
# @AI:CONSTRAINT never read ctx, ctx.graph or live RoadEdge from this object after build returns

# @AI:VAR frozen config defaults when JunctionConfig has no ramp key yet
const DEFAULT_GORE_MIN_WIDTH := 0.5
const DEFAULT_GORE_LINE_WIDTH := 0.45
const DEFAULT_GORE_LINE_PITCH := 1.5
const MIN_PORT_TRIM := 0.5
const MIN_WIDTH := 0.05
const MIN_PATCH_LENGTH := 1.0
const MAX_DOUBLE_TRIM := 24.0
const MAX_SINGLE_TRIM := 16.0
const MAX_BRANCH_TRIM := 12.0
const GORE_PARALLEL_EPS := 0.0001
const GORE_FALLBACK_STEPS := 16
const PORT_SEARCH_STEPS := 24
const MIN_PORT_GAP := 0.15

# @AI:VAR reasons logged once per rep + reason so a broken ramp never spams the log
static var _warned: Dictionary[String, bool] = {}


# @AI:SCHEMA Port: edge_id:int ; at_a:bool ; trim:float ; center:Vector3 ; outward:Vector3 ; lateral:Vector3 ; face_offset:float ; half_width:float ; lane_offsets:PackedFloat32Array ; grade:float ; sidewalk_plus:float ; sidewalk_minus:float
# @AI:INVARIANT outward points away from the patch along the arm at the port face
class Port extends RefCounted:
	var edge_id := -1
	var at_a := true
	var trim := 0.0
	var center := Vector3.ZERO
	var outward := Vector3.ZERO
	var lateral := Vector3.ZERO
	var face_offset := 0.0
	var half_width := 0.0
	var lane_offsets := PackedFloat32Array()
	var grade := 0.0
	var sidewalk_plus := 0.0
	var sidewalk_minus := 0.0


# @AI:VAR identity and validation
var valid := false
var reason := ""
var surface: RampSurface
var linear_fallback := false
var rep := -1
var branch_member := -1
var kind := 0
var side := 1

# @AI:VAR frozen port data: three arm ports of the connection
var port_double: Port = null
var port_single: Port = null
var port_branch: Port = null
var double_edge := -1
var single_edge := -1
var branch_edge := -1
var trims: Dictionary[int, float] = {}

# @AI:VAR strip cross-section columns at double end (t=0) and single end (t=1)
# @AI:INVARIANT trunk columns run main non-branch outer -> main branch side ; branch columns run branch main side -> branch outer
var trunk_double_cols := PackedVector3Array()
var trunk_single_cols := PackedVector3Array()
var branch_double_cols := PackedVector3Array()
var branch_single_cols := PackedVector3Array()
var trunk_lane_count := 0
var branch_lane_count := 0
var single_branch_taper := false
var lane_count_mismatch := false

# @AI:VAR paint metadata frozen at collect: slot index of column j = j or count - j
var trunk_slot_reversed := false
var branch_slot_reversed := false

# @AI:VAR outer sidewalk sides in edge-lateral sign (+1 = edge sidewalk_left, -1 = edge sidewalk_right)
var double_outer_sign := -1.0
var single_main_sign := -1.0
var single_branch_sign := 1.0
var branch_outer_sign := -1.0
var double_outer_sw := 0.0
var single_main_sw := 0.0
var single_branch_sw := 0.0
var branch_outer_sw := 0.0

# @AI:VAR gore, seam and elevation anchors
var gore_tip := Vector3.ZERO
var seam_end := Vector3.ZERO
var gore_fraction := 0.5
var gore_height := 0.0
var gore_degraded := false
var patch_length := 1.0
var h_double := 0.0
var h_single := 0.0
var h_branch := 0.0
var grade_double := 0.0
var grade_single := 0.0
var grade_branch := 0.0
var length_double := 1.0
var length_branch := 1.0
var axis_double_to_single := Vector3.RIGHT

# @AI:VAR frozen paint config: gore guide lines never read static config on a worker
var gore_min_width := DEFAULT_GORE_MIN_WIDTH
var gore_line_width := DEFAULT_GORE_LINE_WIDTH
var gore_line_pitch := DEFAULT_GORE_LINE_PITCH


# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info pass 1 ; null = fallback, no patch and no trims
# @AI:INVARIANT runs on the main thread with live graph and sampled arm curves only
static func build(ctx: MeshContext, p_rep: int, node: NodeInfo, curves: Dictionary[int, CurveSample]) -> RampPlan:
	var plan := RampPlan.new()
	plan.rep = p_rep
	if not plan._populate(ctx, node, curves):
		node.geometry_valid = false
		node.degradation_reason = plan.reason
		_warn_once(p_rep, plan.reason)
		return null
	plan.valid = true
	plan.surface = RampSurface.build(plan)
	if not plan.surface.valid:
		var preferred_failure := plan.surface.reason
		plan.linear_fallback = true
		for fraction in [0.4, 0.25, 0.6]:
			plan._place_fallback_gore(fraction)
			plan.surface = RampSurface.build(plan)
			if plan.surface.valid:
				break
		if not plan.surface.valid:
			node.geometry_valid = false
			node.degradation_reason = plan.surface.reason
			_warn_once(p_rep, plan.surface.reason)
			return null
		plan.reason = "linear_fallback_%s" % preferred_failure
	elif plan.gore_degraded and plan.reason.is_empty():
		plan.reason = "gore_fallback"
	node.degradation_reason = plan.reason
	if not plan.reason.is_empty():
		_warn_once(p_rep, plan.reason)
	return plan


# @AI:FN <=build, get_trim ; port trim of one arm edge including its slide
func trim_for(edge_id: int) -> float:
	return trims.get(edge_id, 0.0)


func _place_fallback_gore(fraction: float) -> void:
	var base := (trunk_double_cols[-1] + branch_double_cols[0]) * 0.5
	gore_fraction = fraction
	gore_tip = base.lerp(seam_end, fraction)
	gore_height = gore_tip.y
	gore_degraded = true


# @AI:FN <=build ; parse arms, build ports, lane mapping, gore and validate
func _populate(ctx: MeshContext, node: NodeInfo, curves: Dictionary[int, CurveSample]) -> bool:
	if ctx.graph == null or node.arms.size() != 3:
		reason = "arm_count"
		return false
	var group: JunctionGroup = ctx.graph.junction_group(ctx.graph.junction_of(rep))
	if group == null or not group.ramp or group.members.size() != 2:
		reason = "group"
		return false
	var main_arms: Array[ArmInfo] = []
	var branch_arm: ArmInfo = null
	var branch_end := -1
	for arm in node.arms:
		var curve: CurveSample = curves.get(arm.edge_id)
		if curve == null:
			reason = "curve_missing"
			return false
		var end_nid := curve.a if arm.at_a else curve.b
		if end_nid == rep:
			main_arms.append(arm)
		else:
			branch_arm = arm
			branch_end = end_nid
	if main_arms.size() != 2 or branch_arm == null or branch_end == -1:
		reason = "arm_roles"
		return false
	branch_member = branch_end
	var arm_a := main_arms[0]
	var arm_b := main_arms[1]
	var curve_a: CurveSample = curves[arm_a.edge_id]
	var curve_b: CurveSample = curves[arm_b.edge_id]
	var curve_br: CurveSample = curves[branch_arm.edge_id]
	var dir_a := RoadGeometry.flat_normalized(arm_a.dir)
	var dir_b := RoadGeometry.flat_normalized(arm_b.dir)
	var dir_br := RoadGeometry.flat_normalized(branch_arm.dir)
	if dir_a.length() < RoadGeometry.EPS or dir_b.length() < RoadGeometry.EPS or dir_br.length() < RoadGeometry.EPS:
		reason = "arm_dir"
		return false
	if dir_a.dot(dir_b) > -0.2:
		reason = "main_angle"
		return false
	var edge_a: RoadEdge = ctx.snap_edge(arm_a.edge_id)
	var edge_b: RoadEdge = ctx.snap_edge(arm_b.edge_id)
	var edge_br: RoadEdge = ctx.snap_edge(branch_arm.edge_id)
	if edge_a == null or edge_b == null or edge_br == null:
		reason = "edge_missing"
		return false
	# @AI:WHY lane flow decides merge/diverge; the group kind is the fallback when lanes are ambiguous
	var lane_kind := _branch_kind(edge_br, branch_end)
	kind = group.kind if group.kind == JunctionGroup.Kind.MERGE or group.kind == JunctionGroup.Kind.DIVERGE else lane_kind
	if kind != lane_kind:
		kind = lane_kind
	# @AI:WHY travel hint: merge traffic enters along -branch_out, diverge leaves along +branch_out
	var travel_hint := -dir_br if kind == JunctionGroup.Kind.MERGE else dir_br
	var arm_down := arm_a
	var arm_up := arm_b
	var edge_down := edge_a
	var edge_up := edge_b
	var curve_down := curve_a
	var curve_up := curve_b
	if dir_b.dot(travel_hint) > dir_a.dot(travel_hint):
		arm_down = arm_b
		arm_up = arm_a
		edge_down = edge_b
		edge_up = edge_a
		curve_down = curve_b
		curve_up = curve_a
	var travel := RoadGeometry.flat_normalized(arm_down.dir)
	if travel.length() < RoadGeometry.EPS:
		reason = "travel_dir"
		return false
	var lat_main := RoadGeometry.lateral(travel).normalized()
	var split_pos := ctx.snap_node(rep)
	var branch_pos := ctx.snap_node(branch_end)
	side = 1 if (branch_pos - split_pos).dot(lat_main) >= 0.0 else 0
	if side == 0:
		side = -1
	var double_arm := arm_up if kind == JunctionGroup.Kind.MERGE else arm_down
	var single_arm := arm_down if kind == JunctionGroup.Kind.MERGE else arm_up
	var double_edge_row := edge_up if kind == JunctionGroup.Kind.MERGE else edge_down
	var single_edge_row := edge_down if kind == JunctionGroup.Kind.MERGE else edge_up
	var curve_double := curve_up if kind == JunctionGroup.Kind.MERGE else curve_down
	var curve_single := curve_down if kind == JunctionGroup.Kind.MERGE else curve_up
	double_edge = double_arm.edge_id
	single_edge = single_arm.edge_id
	branch_edge = branch_arm.edge_id
	# @AI:WHY trim candidates scale with branch width; double port follows branch port longitudinal station
	var width_b := edge_br.width
	var width_m := single_edge_row.width
	var trim_br := clampf(maxf(width_b, 3.0) * 1.2, 3.0, MAX_BRANCH_TRIM)
	var double_end := rep
	var single_end := rep
	var branch_node_end := branch_end
	var branch_guess := branch_pos + dir_br * trim_br
	var double_out_dir := RoadGeometry.flat_normalized(double_arm.dir)
	var proj := (branch_guess - split_pos).dot(double_out_dir)
	var trim_dbl := clampf(maxf(proj, maxf(width_b * 1.2, 3.0)), 3.0, MAX_DOUBLE_TRIM)
	var trim_sgl := clampf(maxf(width_b * 1.5, width_m * 0.4), 4.0, MAX_SINGLE_TRIM)
	var slide_dbl := double_edge_row.get_slide(not double_arm.at_a)
	var slide_sgl := single_edge_row.get_slide(not single_arm.at_a)
	var slide_br := edge_br.get_slide(not branch_arm.at_a)
	var trim_double_final := trim_dbl + slide_dbl
	var trim_single_final := trim_sgl + slide_sgl
	var trim_branch_final := trim_br + slide_br
	if not _trim_ok(curve_double, trim_double_final, trim_dbl):
		reason = "short_main_double"
		return false
	if not _trim_ok(curve_single, trim_single_final, trim_sgl):
		reason = "short_main_single"
		return false
	if not _trim_ok(curve_br, trim_branch_final, trim_br):
		reason = "short_branch"
		return false
	var double_port := _make_port(double_arm.edge_id, double_edge_row, curve_double, double_end, trim_double_final)
	var single_port := _make_port(single_arm.edge_id, single_edge_row, curve_single, single_end, trim_single_final)
	var branch_port := _make_port(branch_arm.edge_id, edge_br, curve_br, branch_node_end, trim_branch_final)
	if double_port == null or single_port == null or branch_port == null:
		reason = "port"
		return false
	var branch_side := lat_main * float(side)
	if _port_gap(double_port, branch_port, branch_side) < MIN_PORT_GAP:
		var max_double := _port_budget(ctx, curve_double, double_end)
		var max_branch := _port_budget(ctx, curve_br, branch_node_end)
		var separated := false
		for i in range(1, PORT_SEARCH_STEPS + 1):
			var progress := float(i) / float(PORT_SEARCH_STEPS)
			var branch_trim := lerpf(trim_branch_final, max_branch, progress)
			var next_branch := _make_port(branch_edge, edge_br, curve_br, branch_node_end, branch_trim)
			if next_branch == null:
				continue
			var station := (next_branch.center - split_pos).dot(double_out_dir) + slide_dbl
			var double_trim := clampf(station, trim_double_final, max_double)
			var next_double := _make_port(double_edge, double_edge_row, curve_double, double_end, double_trim)
			if next_double != null and _port_gap(next_double, next_branch, branch_side) >= MIN_PORT_GAP:
				double_port = next_double
				branch_port = next_branch
				separated = true
				break
		if not separated:
			reason = "port_overlap"
			return false
		reason = "port_separation"
	port_double = double_port
	port_single = single_port
	port_branch = branch_port
	trims[double_edge] = double_port.trim
	trims[single_edge] = single_port.trim
	trims[branch_edge] = branch_port.trim
	h_double = double_port.center.y
	h_single = single_port.center.y
	h_branch = branch_port.center.y
	grade_double = double_port.grade
	grade_single = single_port.grade
	grade_branch = branch_port.grade
	axis_double_to_single = RoadGeometry.flat_normalized(single_port.center - double_port.center)
	if axis_double_to_single.length() < RoadGeometry.EPS:
		reason = "port_distance"
		return false
	length_double = double_port.center.distance_to(single_port.center)
	length_branch = branch_port.center.distance_to(single_port.center)
	patch_length = maxf(maxf(length_double, length_branch), MIN_PATCH_LENGTH)
	if not _map_lanes(edge_up if kind == JunctionGroup.Kind.MERGE else edge_down, edge_br, single_edge_row, double_port, single_port, branch_port, lat_main):
		return false
	return _build_gore(double_port, single_port, branch_port, lat_main, edge_br)


func _port_budget(ctx: MeshContext, curve: CurveSample, connected_end: int) -> float:
	var far_end := curve.b if connected_end == curve.a else curve.a
	if ctx.is_ramp_node(far_end):
		return curve.total * 0.45
	return curve.total - MeshContext.MIN_MID_SEGMENT


func _port_gap(main_port: Port, branch_port: Port, branch_side: Vector3) -> float:
	var main_lateral := main_port.lateral if main_port.lateral.dot(branch_side) > 0.0 else -main_port.lateral
	var branch_lateral := branch_port.lateral if branch_port.lateral.dot(main_lateral) > 0.0 else -branch_port.lateral
	var main_inner := main_port.center + main_port.lateral * main_port.face_offset + main_lateral * main_port.half_width
	var branch_inner := branch_port.center + branch_port.lateral * branch_port.face_offset - branch_lateral * branch_port.half_width
	return (branch_inner - main_inner).dot(main_lateral)


# @AI:FN <=_populate ; gate a trim candidate: geometric distance and slid distance both leave a drawable edge
func _trim_ok(curve: CurveSample, final_trim: float, geometric_trim: float) -> bool:
	if curve == null:
		return false
	if geometric_trim <= MIN_PORT_TRIM or final_trim <= MIN_PORT_TRIM:
		return false
	if geometric_trim > curve.total * 0.45 or final_trim > curve.total * 0.45:
		return false
	return final_trim < curve.total - 0.25


# @AI:FN <=_populate ; lane flow of the branch: true lanes approach the branch member = merge
func _branch_kind(edge: RoadEdge, branch_end: int) -> int:
	var toward := 0
	var away := 0
	for lane in edge.lane_group.lanes:
		if Lane.is_median(lane.kind):
			continue
		var moves_to_end := lane.forward if branch_end == edge.b else not lane.forward
		if moves_to_end:
			toward += 1
		else:
			away += 1
	return JunctionGroup.Kind.MERGE if toward >= away else JunctionGroup.Kind.DIVERGE


# @AI:FN <=_populate ; port frame and lane boundary offsets frozen from the edge curve at trim
func _make_port(edge_id: int, edge: RoadEdge, curve: CurveSample, end_nid: int, trim: float) -> Port:
	var at_a := end_nid == edge.a
	var station := trim if at_a else curve.total - trim
	if station <= 0.0 or station >= curve.total:
		return null
	var port := Port.new()
	port.edge_id = edge_id
	port.at_a = at_a
	port.trim = trim
	port.center = RoadGeometry.point_at_station(curve, station)
	var travel := RoadGeometry.flat_normalized(RoadCurveFrames.dir_at(curve, station))
	if travel.length() < RoadGeometry.EPS:
		travel = RoadGeometry.flat_normalized(curve.end_dir)
	if travel.length() < RoadGeometry.EPS:
		travel = RoadGeometry.flat_normalized(curve.start_dir)
	port.lateral = RoadMeshGeometry.face_lateral(curve, station)
	# COLLECT samples the arm before its port trim is applied.
	port.face_offset = edge.get_offset(not at_a)
	port.half_width = maxf(edge.width * 0.5, 0.1)
	port.sidewalk_plus = maxf(edge.sidewalk_left, 0.0)
	port.sidewalk_minus = maxf(edge.sidewalk_right, 0.0)
	var outward := RoadGeometry.flat_normalized(RoadMeshGeometry.end_tangent(curve, end_nid, trim))
	if outward.length() < RoadGeometry.EPS:
		outward = travel if at_a else -travel
	port.outward = outward
	var lane_group := edge.lane_group
	var count := lane_group.lanes.size()
	if count < 1:
		return null
	var offsets := PackedFloat32Array()
	offsets.resize(count + 1)
	offsets[0] = -port.half_width
	offsets[count] = port.half_width
	var total := lane_group.total_width()
	var cursor := -total * 0.5
	for i in count:
		cursor += lane_group.lanes[i].width
		if i < count - 1:
			var boundary := cursor + lane_group.offset
			offsets[i + 1] = clampf(boundary, -port.half_width, port.half_width)
	port.lane_offsets = offsets
	port.grade = _port_grade(curve, end_nid, trim)
	return port



# @AI:FN <=_populate ; outward grade of the arm at the port face over one metre
func _port_grade(curve: CurveSample, end_nid: int, trim: float) -> float:
	var at_a := end_nid == curve.a
	var station := trim if at_a else curve.total - trim
	var h_face := RoadGeometry.point_at_station(curve, station).y
	var d := 1.0
	if at_a:
		d = minf(d, curve.total - station)
		if d < 0.05:
			return 0.0
		return (RoadGeometry.point_at_station(curve, station + d).y - h_face) / d
	d = minf(d, station)
	if d < 0.05:
		return 0.0
	return (RoadGeometry.point_at_station(curve, station - d).y - h_face) / d


# @AI:FN <=_populate ; cross-sections, lane counts, single-side split and branch taper mapping
func _map_lanes(edge_double: RoadEdge, edge_br: RoadEdge, edge_single: RoadEdge, double_port: Port, single_port: Port, branch_port: Port, lat_main: Vector3) -> bool:
	trunk_lane_count = edge_double.lane_group.lanes.size()
	branch_lane_count = edge_br.lane_group.lanes.size()
	var single_count := edge_single.lane_group.lanes.size()
	if trunk_lane_count < 1 or branch_lane_count < 1 or single_count < 1:
		reason = "lane_empty"
		return false
	if single_count < trunk_lane_count:
		reason = "lane_count"
		return false
	var double_aligned := double_port.lateral.dot(lat_main) * float(side) > 0.0
	trunk_slot_reversed = not double_aligned
	var single_aligned := single_port.lateral.dot(lat_main) * float(side) > 0.0
	var double_pts := _section_points(double_port, not double_aligned)
	var single_pts := _section_points(single_port, not single_aligned)
	var branch_to_main := RoadGeometry.flat_normalized(port_split_point(double_port, single_port) - branch_port.center)
	if branch_to_main.length() < RoadGeometry.EPS:
		branch_to_main = -branch_port.outward
	var branch_inner_positive := branch_port.lateral.dot(branch_to_main) > 0.0
	branch_slot_reversed = branch_inner_positive
	var branch_pts := _section_points(branch_port, branch_inner_positive)
	if double_pts.size() != trunk_lane_count + 1 or single_pts.size() != single_count + 1 or branch_pts.size() != branch_lane_count + 1:
		reason = "section_size"
		return false
	trunk_double_cols = double_pts
	branch_double_cols = branch_pts
	var remaining := single_count - trunk_lane_count
	var taper_zero := remaining == 0 or branch_lane_count > remaining
	single_branch_taper = taper_zero
	lane_count_mismatch = remaining > 0 and branch_lane_count > remaining
	double_outer_sign = -1.0 if double_aligned else 1.0
	single_main_sign = -1.0 if single_aligned else 1.0
	single_branch_sign = -single_main_sign
	branch_outer_sign = -1.0 if branch_inner_positive else 1.0
	double_outer_sw = edge_double.sidewalk_right if double_outer_sign < 0.0 else edge_double.sidewalk_left
	single_main_sw = edge_single.sidewalk_right if single_main_sign < 0.0 else edge_single.sidewalk_left
	single_branch_sw = edge_single.sidewalk_right if single_branch_sign < 0.0 else edge_single.sidewalk_left
	branch_outer_sw = edge_br.sidewalk_right if branch_outer_sign < 0.0 else edge_br.sidewalk_left
	var trunk_single := PackedVector3Array()
	var branch_single := PackedVector3Array()
	if taper_zero:
		seam_end = single_pts[single_count]
		if single_count == trunk_lane_count:
			trunk_single = single_pts
		else:
			# @AI:WHY branch lanes vanish: trunk widens across the whole single cross-section by lane fraction
			var widths := _ordered_lane_widths(edge_double.lane_group, double_aligned, trunk_lane_count)
			var total := 0.0
			for w in widths:
				total += w
			var acc := 0.0
			trunk_single.resize(trunk_lane_count + 1)
			for j in trunk_lane_count + 1:
				if j == 0:
					trunk_single[0] = single_pts[0]
				elif j == trunk_lane_count:
					trunk_single[j] = single_pts[single_count]
				else:
					acc += widths[j - 1]
					var frac := acc / maxf(total, 0.001)
					trunk_single[j] = single_pts[0].lerp(single_pts[single_count], frac)
		branch_single.resize(branch_lane_count + 1)
		for j in branch_lane_count + 1:
			branch_single[j] = seam_end
	else:
		seam_end = single_pts[trunk_lane_count]
		trunk_single.resize(trunk_lane_count + 1)
		for j in trunk_lane_count + 1:
			trunk_single[j] = single_pts[j]
		branch_single.resize(branch_lane_count + 1)
		if branch_lane_count == remaining:
			for j in branch_lane_count + 1:
				branch_single[j] = single_pts[trunk_lane_count + j]
		else:
			# @AI:WHY lane add: branch lanes scale proportionally across the remaining single-side lanes
			var widths_b := _ordered_lane_widths(edge_br.lane_group, not branch_inner_positive, branch_lane_count)
			var total_b := 0.0
			for w in widths_b:
				total_b += w
			var acc_b := 0.0
			branch_single[0] = seam_end
			branch_single[branch_lane_count] = single_pts[single_count]
			for j in range(1, branch_lane_count):
				acc_b += widths_b[j - 1]
				var frac_b := acc_b / maxf(total_b, 0.001)
				branch_single[j] = seam_end.lerp(single_pts[single_count], frac_b)
	trunk_single_cols = trunk_single
	branch_single_cols = branch_single
	for p in trunk_double_cols:
		if not _finite3(p):
			reason = "column_nan"
			return false
	for p in trunk_single_cols:
		if not _finite3(p):
			reason = "column_nan"
			return false
	for p in branch_double_cols:
		if not _finite3(p):
			reason = "column_nan"
			return false
	for p in branch_single_cols:
		if not _finite3(p):
			reason = "column_nan"
			return false
	if _flat_width(trunk_double_cols[0], trunk_double_cols[trunk_lane_count]) < MIN_WIDTH:
		reason = "trunk_width"
		return false
	if _flat_width(branch_double_cols[0], branch_double_cols[branch_lane_count]) < MIN_WIDTH:
		reason = "branch_width"
		return false
	return true


# @AI:FN <=_map_lanes ; center anchor of the connection used to pick the branch main-side direction
func port_split_point(double_port: Port, single_port: Port) -> Vector3:
	return (double_port.center + single_port.center) * 0.5


# @AI:FN <=_map_lanes ; lane widths in strip column order from main non-branch to branch side
func _ordered_lane_widths(lane_group: LaneGroup, aligned: bool, count: int) -> PackedFloat32Array:
	var widths := PackedFloat32Array()
	widths.resize(count)
	for i in count:
		var index := i if aligned else count - 1 - i
		widths[i] = lane_group.lanes[index].width
	return widths


# @AI:FN <=_map_lanes ; world boundary points of one port in the requested column direction
func _section_points(port: Port, reverse: bool) -> PackedVector3Array:
	var result := PackedVector3Array()
	var count := port.lane_offsets.size()
	result.resize(count)
	for i in count:
		var k := count - 1 - i if reverse else i
		var offset := port.lane_offsets[k]
		result[i] = port.center + port.lateral * (port.face_offset + offset)
	return result


# @AI:FN <=_populate ; gore tip from inner boundary lines, seam end, elevation anchors and sweep config
func _build_gore(double_port: Port, single_port: Port, branch_port: Port, lat_main: Vector3, _edge_br: RoadEdge) -> bool:
	var r_u := trunk_double_cols[trunk_double_cols.size() - 1]
	var l_b := branch_double_cols[0]
	var dir_main := -double_port.outward
	var dir_branch := -branch_port.outward
	var patch_span := double_port.center.distance_to(single_port.center)
	var budget := maxf(patch_span * 1.2 + 1.0, 4.0)
	var tip := Vector3.ZERO
	var degraded := false
	var found := false
	var d1 := Vector2(dir_main.x, dir_main.z)
	var d2 := Vector2(dir_branch.x, dir_branch.z)
	var denom := _cross2(d1, d2)
	if absf(denom) > GORE_PARALLEL_EPS:
		var delta := Vector2(l_b.x - r_u.x, l_b.z - r_u.z)
		var t1 := _cross2(delta, d2) / denom
		var t2 := _cross2(delta, d1) / denom
		if t1 >= -0.5 and t1 <= budget and t2 >= -0.5 and t2 <= budget * 1.5:
			tip = r_u + dir_main * t1
			found = true
	if not found:
		degraded = true
		var step_len := maxf(patch_span * 0.5, 1.0)
		var best := INF
		var best_mid := (r_u + l_b) * 0.5
		for i in GORE_FALLBACK_STEPS + 1:
			var p1 := r_u + dir_main * (step_len * float(i) / float(GORE_FALLBACK_STEPS))
			for j in GORE_FALLBACK_STEPS + 1:
				var p2 := l_b + dir_branch * (step_len * float(j) / float(GORE_FALLBACK_STEPS))
				var dist := flat_distance(p1, p2)
				if dist < best:
					best = dist
					best_mid = (p1 + p2) * 0.5
		tip = best_mid
		var base_mid := (r_u + l_b) * 0.5
		if (tip - base_mid).dot(axis_double_to_single) < patch_span * 0.05:
			tip += axis_double_to_single * patch_span * 0.3
	tip.y = 0.0
	if not _finite3(tip):
		reason = "gore_nan"
		return false
	var gore_len := (tip - double_port.center).dot(axis_double_to_single)
	var frac := gore_len / maxf(length_double, MIN_PATCH_LENGTH)
	if frac < -0.25 or frac > 1.15:
		degraded = true
		frac = clampf(frac, 0.1, 0.9)
	gore_fraction = clampf(frac, 0.05, 0.95)
	gore_degraded = degraded
	gore_height = 0.5 * (lerpf(h_double, h_single, gore_fraction) + lerpf(h_branch, h_single, gore_fraction))
	gore_tip = Vector3(tip.x, gore_height, tip.z)
	var s_end := seam_end
	seam_end = Vector3(s_end.x, h_single, s_end.z)
	gore_min_width = _config_value("ramp_gore_min_width", DEFAULT_GORE_MIN_WIDTH)
	gore_line_width = _config_value("ramp_gore_line_width", DEFAULT_GORE_LINE_WIDTH)
	gore_line_pitch = _config_value("ramp_gore_line_pitch", DEFAULT_GORE_LINE_PITCH)
	if gore_degraded:
		Log.debug("ramp gore degraded rep=%d reason=gore_fallback" % rep, "ramp", "_build_gore")
	return _validate_gore(lat_main)


# @AI:FN <=_build_gore ; post checks: seam end on single face and gore tip distinct from ports
func _validate_gore(_lat_main: Vector3) -> bool:
	if not _finite3(seam_end) or not _finite3(gore_tip):
		reason = "gore_nan"
		return false
	if gore_tip.distance_to(seam_end) < MIN_WIDTH:
		reason = "seam_short"
		return false
	if trunk_single_cols.is_empty() or branch_single_cols.is_empty():
		reason = "columns_empty"
		return false
	return true


# @AI:FN <=_build_gore ; config read frozen here so workers never touch static tuning
static func _config_value(key: String, fallback: float) -> float:
	var key_name := StringName(key)
	if JunctionConfig.RANGES.has(key_name):
		return JunctionConfig.get_value(key)
	return fallback


# @AI:FN <=build ; one log line per rep + reason
static func _warn_once(p_rep: int, reason_text: String) -> void:
	var reason_final := reason_text if not reason_text.is_empty() else "unknown"
	var key := "%d:%s" % [p_rep, reason_final]
	if _warned.has(key):
		return
	_warned[key] = true
	Log.warn("ramp plan fallback rep=%d reason=%s" % [p_rep, reason_final], "ramp", "build")


# @AI:FN <=_build_gore ; 2D cross product in XZ
static func _cross2(a: Vector2, b: Vector2) -> float:
	return a.x * b.y - a.y * b.x


# @AI:FN <=_build_gore, _map_lanes ; flat XZ distance
static func flat_distance(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


# @AI:FN <=_map_lanes ; width of a section between outer and inner first / last columns
static func _flat_width(a: Vector3, b: Vector3) -> float:
	return flat_distance(a, b)


# @AI:FN <=_map_lanes, _build_gore ; reject NaN or infinite geometry before freezing
static func _finite3(p: Vector3) -> bool:
	return is_finite(p.x) and is_finite(p.y) and is_finite(p.z)
