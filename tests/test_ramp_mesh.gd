extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_mesh_selftest|deps=road_mesh_builder.gd,ramp_probe.gd,road_topology.gd,ramp_plan.gd,ramp_paint.gd|callers=none|risk=3
#@ai:tags=test,ramp,mesh,taper,gore,trim,worker
# @AI:INVARIANT exits 0 only when the ramp patch builds and fills its node part
# @AI:FN run: godot --headless --path <project> res://tests/test_ramp_mesh.tscn

const SETTLE_LIMIT := 900
const MAIN_LENGTH := 100.0
const SPLIT_X := 60.0
const RAMP_LENGTH := 55.0
const RAMP_DEG := 15.0
const MAIN_WIDTH := 14.0
const RAMP_WIDTH := 8.0

var _rebuild_pulse := 0
var _graph: RoadGraph = null
var _failures := 0
var _rep := -1


# @AI:FN engine entry ; builds a shallow merge, rebuilds the mesh, inspects the ramp part
func _ready() -> void:
	var graph := _make_ramp_graph()
	if graph == null:
		_fail("ramp fixture failed")
		_report()
		return
	_graph = graph
	var builder := RoadMeshBuilder.new()
	builder.validate_parts = true
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	await _settle()
	var info: Dictionary[int, NodeInfo] = builder._collect_node_info()
	var node: NodeInfo = info.get(_rep, null)
	_check(node != null, "ramp rep node info exists")
	if node != null:
		_check(node.ramp, "node flagged ramp")
		_check(node.is_junction(), "synthetic ramp node carries three arms")
		_check(node.arms.size() == 3, "three arms, got %d" % node.arms.size())
		_check(node.hull.is_empty(), "ramp node has no hull loop")
		var plan: RampPlan = node.ramp_plan
		_check(plan != null, "ramp plan built")
		if plan != null:
			_check(plan.valid, "ramp plan valid, reason=%s" % plan.reason)
			_check(plan.trims.size() == 3, "plan has trims for three edges, got %d" % plan.trims.size())
			var branch_trim := plan.trim_for(plan.branch_edge)
			_check(branch_trim > 0.5, "branch edge trimmed into patch, got %.3f" % branch_trim)
		_check(node.trim.size() == 3, "ramp node stores trims for three arms, got %d" % node.trim.size())
		for eid in node.trim:
			var arm_trim: float = node.trim[eid]
			_check(arm_trim > 0.1, "ramp arm %d trimmed into patch, got %.3f" % [eid, arm_trim])
		var parts: Dictionary = builder._node_parts.get(_rep, {})
		_check(not parts.is_empty(), "ramp node part was published")
		var asphalt: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_ASPHALT)
		_check(asphalt != null and not asphalt.is_empty(), "ramp asphalt emitted")
		if asphalt != null and not asphalt.is_empty():
			_check(_finite_vertices(asphalt._verts), "ramp asphalt vertices finite")
		var white: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_WHITE)
		_check(white != null and not white.is_empty(), "ramp white markings emitted")
	_report()


# @AI:FN <=_ready ; main line on +X plus a 15 degree branch ending on the asphalt boundary
func _make_ramp_graph() -> RoadGraph:
	var graph := RoadGraph.new()
	var a := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(MAIN_LENGTH, 0.0, 0.0))
	var main_eid := graph.add_edge(a, b)
	graph.set_edge_param(main_eid, RoadEdge.Param.WIDTH, MAIN_WIDTH)
	_graph = graph
	var hw := MAIN_WIDTH * 0.5
	var endpoint := Vector3(SPLIT_X, 0.0, hw)
	var tangent := Vector3(-cos(deg_to_rad(RAMP_DEG)), 0.0, -sin(deg_to_rad(RAMP_DEG)))
	var result := RampProbe.probe_endpoint(graph, Callable(self, "_candidates"), Callable(self, "_curve_of"), endpoint, tangent, 0.0, RampPort.Kind.MERGE, RAMP_WIDTH)
	_check(result.ok, "probe accepts shallow boundary endpoint, reason=%s" % result.reason)
	if not result.ok:
		return null
	var topology := RoadTopology.new(graph, Callable(self, "_curve_of"), Callable(self, "_candidates"))
	var branch_node := graph.add_node(result.port.port_point, result.port.port_point.y)
	var attached := topology.attach_ramp_port(result.port, branch_node)
	_check(not attached.is_empty(), "attach returns ramp topology")
	if attached.is_empty():
		return null
	_rep = int(attached["rep"])
	var start := result.port.port_point - tangent * RAMP_LENGTH
	var start_node := graph.add_node(start)
	var branch_eid := graph.add_edge(start_node, branch_node)
	graph.set_edge_param(branch_eid, RoadEdge.Param.WIDTH, RAMP_WIDTH)
	return graph


# @AI:FN <=_make_ramp_graph ; candidate query over every edge
func _candidates(_a: Vector3, _b: Vector3, _margin: float) -> PackedInt32Array:
	var ids := PackedInt32Array()
	if _graph == null:
		return ids
	for eid in _graph.edges:
		ids.append(int(eid))
	ids.sort()
	return ids


# @AI:FN <=_make_ramp_graph ; sampled cubic mirror of the edge curve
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
	var count := 24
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


# @AI:FN <=_ready ; mesh rebuild pulse
func _on_mesh_rebuilt() -> void:
	_rebuild_pulse += 1


# @AI:FN <=_ready ; wait until no rebuild arrives for a few frames
func _settle() -> void:
	var last := -1
	var stable := 0
	for frame in SETTLE_LIMIT:
		await get_tree().process_frame
		if _rebuild_pulse != last:
			last = _rebuild_pulse
			stable = 0
			continue
		if _rebuild_pulse == 0:
			continue
		stable += 1
		if stable >= 3:
			return


# @AI:FN <=_ready ; finite vertex scan
func _finite_vertices(verts: PackedVector3Array) -> bool:
	for v in verts:
		if not (is_finite(v.x) and is_finite(v.y) and is_finite(v.z)):
			return false
	return true


# @AI:FN <=_ready ; assertion helper
func _check(condition: bool, message: String) -> void:
	if condition:
		return
	_fail(message)


# @AI:FN <=_check ; failure recorder
func _fail(message: String) -> void:
	_failures += 1
	printerr("FAIL: %s" % message)


# @AI:FN <=_ready ; verdict and quit
func _report() -> void:
	if _failures == 0:
		print("ramp mesh: ALL PASS")
		get_tree().quit(0)
		return
	print("ramp mesh: %d FAILURES" % _failures)
	get_tree().quit(1)
