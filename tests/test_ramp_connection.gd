extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_connection_selftest|deps=ramp_probe.gd,ramp_port.gd,road_topology.gd,road_graph.gd,road_state.gd,junction_group.gd|callers=none|risk=2
#@ai:tags=test,ramp,probe,mouth,attach,junction.group,save.roundtrip
# @AI:INVARIANT exits 0 only when every assertion passed
# @AI:FN run: godot --headless --path <project> res://tests/test_ramp_connection.tscn

const MAIN_LENGTH := 100.0
const SPLIT_X := 60.0
const RAMP_DEG := 15.0
const WIDTH := 14.0

var _failures := 0
var _graph: RoadGraph = null


# @AI:FN engine entry ; runs every case, then quits with the verdict
func _ready() -> void:
	_test_straight_ramp_attach_and_save()
	_test_mouth_tolerance()
	_test_steep_angle_rejected()
	_test_near_center_rejected()
	_test_height_gate()
	_test_ambiguous_rejected()
	_test_side_and_flow()
	if _failures == 0:
		print("ramp connection: ALL PASS")
		get_tree().quit(0)
		return
	print("ramp connection: %d FAILURES" % _failures)
	get_tree().quit(1)


# @AI:FN <=_ready ; assertion helper, empty message never passes silently
func _check(condition: bool, message: String) -> void:
	if condition:
		return
	_failures += 1
	printerr("FAIL: %s" % message)


# @AI:FN <=_test_straight_ramp_attach_and_save ; straight main road on +X with default width
func _setup_route() -> Dictionary:
	_graph = RoadGraph.new()
	add_child(_graph)
	var a := _graph.add_node(Vector3.ZERO)
	var b := _graph.add_node(Vector3(MAIN_LENGTH, 0.0, 0.0))
	var eid := _graph.add_edge(a, b)
	_graph.set_edge_param(eid, RoadEdge.Param.WIDTH, WIDTH)
	return {"a": a, "b": b, "edge": eid}


# @AI:FN <=_ready, RampProbe._evaluate_candidate ; sampled cubic mirror of the mesh builder curve
func _curve_of(edge_id: int) -> CurveSample:
	if _graph == null or not _graph.edges.has(edge_id):
		return null
	var edge: RoadEdge = _graph.edges[edge_id]
	var p0: Vector3 = _graph.nodes[edge.a]
	var p3: Vector3 = _graph.nodes[edge.b]
	var c1 := p0.lerp(p3, 1.0 / 3.0)
	var c2 := p0.lerp(p3, 2.0 / 3.0)
	if edge.manual_curve:
		c1 = p0 + edge.ctrl_a
		c2 = p3 + edge.ctrl_b
	var curve := CurveSample.new()
	curve.a = edge.a
	curve.b = edge.b
	curve.p0 = p0
	curve.p3 = p3
	curve.ctrl_a = c1
	curve.ctrl_b = c2
	var count := 16
	var points := PackedVector3Array()
	var params := PackedFloat32Array()
	var cum := PackedFloat32Array()
	for i in range(count + 1):
		var t := float(i) / float(count)
		points.append(RoadGeometry.bezier_point(p0, c1, c2, p3, t))
		params.append(t)
		cum.append(0.0)
	var acc := 0.0
	for i in range(1, points.size()):
		acc += points[i - 1].distance_to(points[i])
		cum[i] = acc
	curve.points = points
	curve.params = params
	curve.cum = cum
	curve.total = acc
	curve.half_width = edge.width * 0.5
	curve.offset_a = edge.offset_a
	curve.offset_b = edge.offset_b
	curve.start_dir = RoadGeometry.flat_normalized(c1 - p0)
	curve.end_dir = RoadGeometry.flat_normalized(p3 - c2)
	curve.manual = edge.manual_curve
	return curve


# @AI:FN <=_ready, RoadTopology.new ; candidate source returns every edge, deterministic ascending
func _candidates(_a: Vector3, _b: Vector3, _margin: float) -> PackedInt32Array:
	var ids := PackedInt32Array()
	if _graph == null:
		return ids
	for eid in _graph.edges:
		ids.append(int(eid))
	ids.sort()
	return ids


# @AI:FN <=RampProbe.probe_endpoint, RampTopology.attach_ramp_port ; shared probe call
func _probe(endpoint: Vector3, tangent: Vector3, height: float) -> RampProbe.Result:
	return RampProbe.probe_endpoint(_graph, Callable(self, "_candidates"), Callable(self, "_curve_of"), endpoint, tangent, height, RampPort.Kind.MERGE, WIDTH)


# @AI:BLOCK tags=test,ramp,probe,mouth,attach,name.save
# @AI:FN case: shallow boundary endpoint creates a 2 member ramp group and survives save
func _test_straight_ramp_attach_and_save() -> void:
	var route := _setup_route()
	var hw := WIDTH * 0.5
	var tangent := Vector3(cos(deg_to_rad(RAMP_DEG)), 0.0, -sin(deg_to_rad(RAMP_DEG)))
	var endpoint := Vector3(SPLIT_X, 0.0, hw)
	var result := _probe(endpoint, tangent, 0.0)
	_check(result.ok, "shallow boundary endpoint probes ok, reason=%s" % result.reason)
	if not result.ok:
		return
	var port := result.port
	_check(port.main_edge == int(route["edge"]), "port main edge matches")
	_check(port.side == 1, "port side is left +1")
	_check(absf(port.split_station - SPLIT_X) < 0.3, "split station near endpoint x")
	_check(port.port_point.distance_to(Vector3(SPLIT_X, 0.0, hw)) < 0.05, "port point sits on asphalt boundary")
	_check(absf(port.angle_deg - RAMP_DEG) < 0.5, "port angle matches branch tangent")
	_check(port.ramp_kind == RampPort.Kind.MERGE, "port keeps requested ramp kind")
	var topology := RoadTopology.new(_graph, Callable(self, "_curve_of"), Callable(self, "_candidates"))
	var branch := _graph.add_node(port.port_point, port.port_point.y)
	var attached := topology.attach_ramp_port(port, branch)
	_check(not attached.is_empty(), "attach ramp port returns topology record")
	if attached.is_empty():
		return
	var split_node := int(attached["split_node"])
	var jid := int(attached["group"])
	var group := _graph.junction_group(jid)
	_check(group != null, "ramp group exists")
	if group == null:
		return
	_check(group.ramp, "ramp flag set")
	_check(group.kind == JunctionGroup.Kind.MERGE, "group kind is merge")
	_check(group.members.size() == 2, "ramp group keeps two members")
	_check(group.panel_members.is_empty(), "ramp group has no panel members")
	_check(group.rep == split_node, "ramp rep is the split node")
	_check(group.survival_floor() == JunctionGroup.RAMP_MIN_MEMBERS, "ramp survival floor is two")
	_check(_graph.junction_of(branch) == jid, "branch node belongs to ramp group")
	_check(_graph.degree(split_node) == 2, "split node stays degree two on main")
	_check(_graph.edge_between(int(route["a"]), split_node) != -1, "lower main half preserved")
	_check(_graph.edge_between(split_node, int(route["b"])) != -1, "upper main half preserved")
	_check(_graph.junction_of(split_node) == jid and _graph.junction_of(branch) == jid, "both members grouped")
	_check(RoadGeometry.flat_distance(_graph.nodes[branch], _graph.nodes[split_node]) > hw * 0.5, "branch stays on boundary, not welded")
	_graph.prune_junction(jid)
	_check(_graph.junction_group(jid) != null, "prune keeps two member ramp group")
	var capture := topology.junction_try_capture(endpoint + Vector3(0.0, 0.0, 1.0), jid, Vector3(1.0, 0.0, 0.0), hw)
	_check(not bool(capture["ok"]) and String(capture["reason"]) == "ramp", "legacy capture refuses ramp group")
	_check(_graph.merge_nodes(branch, int(route["a"])) == -1, "merge tool refuses ramp member")
	var state := RoadState.capture(_graph)
	var restored := RoadGraph.new()
	add_child(restored)
	state.apply_to(restored)
	var saved := restored.junction_group(jid)
	_check(saved != null and saved.ramp and saved.members.size() == 2, "save roundtrip keeps ramp group and members")
	var legacy := JunctionGroup.from_row(group.to_row().slice(0, 8))
	_check(legacy != null and legacy.ramp_run_m == 0.0 and legacy.ramp_gore_m == 0.0 and legacy.ramp_parallel_percent == 42.0, "old ramps default to automatic layout")
	_check(not _graph.set_ramp_setting(split_node, &"run_m", 12.0), "main node cannot edit the branch")
	_check(not _graph.set_ramp_setting(branch, &"run_m", NAN), "reject a non-finite run")
	_graph.set_ramp_setting(branch, &"run_m", 22.5)
	_graph.set_ramp_setting(branch, &"gore_m", 13.5)
	_graph.set_ramp_setting(branch, &"parallel_percent", 100.0)
	var tuned := RoadState.capture(_graph)
	_graph.set_ramp_setting(branch, &"reset", 0.0)
	RoadState.from_dict(tuned.to_dict()).apply_to(restored)
	saved = restored.ramp_at_branch(branch)
	_check(saved != null and saved.ramp_run_m == 22.5 and saved.ramp_gore_m == 13.5 and saved.ramp_parallel_percent == 80.0, "saved settings are independent, bounded and restored")


# @AI:FN case: endpoint within mouth tolerance snaps to the boundary
func _test_mouth_tolerance() -> void:
	_setup_route()
	var hw := WIDTH * 0.5
	var tangent := Vector3(cos(deg_to_rad(RAMP_DEG)), 0.0, -sin(deg_to_rad(RAMP_DEG)))
	var outside := _probe(Vector3(SPLIT_X, 0.0, hw + 0.5), tangent, 0.0)
	_check(outside.ok, "endpoint 0.5 m outside boundary triggers, reason=%s" % outside.reason)
	if outside.ok:
		_check(absf(outside.port.port_point.z - hw) < 0.05, "outside endpoint snaps onto boundary")
	var inside := _probe(Vector3(SPLIT_X, 0.0, hw - 2.0), tangent, 0.0)
	_check(inside.ok, "endpoint inside near edge triggers, reason=%s" % inside.reason)
	if inside.ok:
		_check(absf(inside.port.port_point.z - hw) < 0.05, "inside endpoint clamps back onto boundary")
	var far := _probe(Vector3(SPLIT_X, 0.0, hw + 2.0), tangent, 0.0)
	_check(not far.ok, "endpoint beyond mouth tolerance is rejected")


# @AI:FN case: steep endpoint rejects with angle_too_large for legacy fallback
func _test_steep_angle_rejected() -> void:
	_setup_route()
	var hw := WIDTH * 0.5
	var steep := _probe(Vector3(SPLIT_X, 0.0, hw), Vector3(0.0, 0.0, -1.0), 0.0)
	_check(not steep.ok, "steep endpoint rejected")
	_check(steep.reason == "angle_too_large", "steep reason angle_too_large, got %s" % steep.reason)


# @AI:FN case: centreline endpoint rejects with near_center for legacy T junction
func _test_near_center_rejected() -> void:
	_setup_route()
	var tangent := Vector3(cos(deg_to_rad(RAMP_DEG)), 0.0, -sin(deg_to_rad(RAMP_DEG)))
	var center := _probe(Vector3(SPLIT_X, 0.0, 0.0), tangent, 0.0)
	_check(not center.ok, "centreline endpoint rejected")
	_check(center.reason == "near_center", "centreline reason near_center, got %s" % center.reason)


# @AI:FN case: far deck rejects with height
func _test_height_gate() -> void:
	_setup_route()
	var hw := WIDTH * 0.5
	var tangent := Vector3(cos(deg_to_rad(RAMP_DEG)), 0.0, -sin(deg_to_rad(RAMP_DEG)))
	var high := _probe(Vector3(SPLIT_X, 0.0, hw), tangent, 12.0)
	_check(not high.ok, "height gate rejects far deck")
	_check(high.reason == "height", "height reason, got %s" % high.reason)


# @AI:FN case: two near-tied parallel roads reject with ambiguous
func _test_ambiguous_rejected() -> void:
	var route := _setup_route()
	var c := _graph.add_node(Vector3(0.0, 0.0, 0.3))
	var d := _graph.add_node(Vector3(MAIN_LENGTH, 0.0, 0.3))
	var second := _graph.add_edge(c, d)
	_graph.set_edge_param(second, RoadEdge.Param.WIDTH, WIDTH)
	var hw := WIDTH * 0.5
	var tangent := Vector3(cos(deg_to_rad(RAMP_DEG)), 0.0, -sin(deg_to_rad(RAMP_DEG)))
	var tied := _probe(Vector3(SPLIT_X, 0.0, hw + 0.15), tangent, 0.0)
	_check(not tied.ok, "near-tied candidates rejected")
	_check(tied.reason == "ambiguous", "ambiguous reason, got %s" % tied.reason)
	_check(int(route["edge"]) != second, "fixture keeps two distinct edges")


func _test_side_and_flow() -> void:
	var route := _setup_route()
	var left := Vector3(SPLIT_X, 0.0, WIDTH * 0.5)
	var right := Vector3(SPLIT_X, 0.0, -WIDTH * 0.5)
	var flow := Vector3(1.0, 0.0, -0.2)
	_check(_probe(right, -flow, 0.0).ok, "the opposite shoulder follows the opposite traffic direction")
	_check(_probe(left, Vector3(-1.0, 0.0, -0.2), 0.0).reason == "side_conflict", "a one-way ramp cannot reach across opposing traffic")
	_check(_probe(left, Vector3(1.0, 0.0, 0.2), 0.0).reason == "inward", "a branch crossing the trunk is not a ramp")
	var diverge := RampProbe.probe_endpoint(_graph, _candidates, _curve_of, left, Vector3.RIGHT, 0.0, RampPort.Kind.DIVERGE, WIDTH)
	_check(diverge.ok, "a curve can leave tangent to the main road")
	var bidir := RampProbe.probe_endpoint(_graph, _candidates, _curve_of, left, Vector3(-1.0, 0.0, -0.2), 0.0, RampPort.Kind.BIDIR, WIDTH)
	_check(bidir.ok and bidir.port.primary_kind == RampPort.Kind.DIVERGE, "two-way branch uses the near lane to choose primary flow")
	var main := _graph.edges[int(route["edge"])]
	main.lane_group.insert_lane(2, Lane.new(1.0, Lane.Kind.MEDIAN_GREEN))
	bidir = RampProbe.probe_endpoint(_graph, _candidates, _curve_of, left, flow, 0.0, RampPort.Kind.BIDIR, WIDTH)
	_check(not bidir.ok, "a two-way branch cannot cross the trunk's median")
	main.lane_group.replace_lanes([Lane.new(3.5, Lane.Kind.MOTOR, true)])
	_check(not _probe(left, flow, 0.0).ok, "custom one-way trunk takes precedence over the default side")
	_check(_probe(left, Vector3(-1.0, 0.0, -0.2), 0.0).ok, "a compatible left-hand ramp is valid on a one-way trunk")
