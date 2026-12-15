extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_sidewalk_selftest|deps=road_mesh_builder.gd,road_graph.gd,node_info.gd|callers=none|risk=3
#@ai:tags=test,junction,sidewalk,large.angle,ramp,corner.band,chamfer,nose
# @AI:INVARIANT exits 0 only when every junction corner owns a curb band
# @AI:WHY reads NodeInfo: the band arrays are the source of every junction sidewalk quad
# @AI:FN run: godot --headless --path <project> res://tests/test_junction_sidewalk.tscn

const SETTLE_LIMIT := 900
const WIDE_ARMS := 3
const RAMP_ARMS := 4
const ARM_LENGTH := 45.0

var _rebuild_pulse := 0


# @AI:FN engine entry ; wide angle and ramp fixtures -> one curb band per corner
func _ready() -> void:
	var graph := _make_graph()
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	await _settle()
	var info: Dictionary = builder._collect_node_info()
	var failures := 0
	for nid: int in info:
		var node: NodeInfo = info[nid]
		if not node.is_junction():
			continue
		var corners := node.arms.size()
		var bands := node.corner_inner.size()
		var paired := node.corner_outer.size() == bands
		var shaped := true
		for i in bands:
			var inner: PackedVector3Array = node.corner_inner[i]
			var outer: PackedVector3Array = node.corner_outer[i]
			if inner.size() < 2 or outer.size() != inner.size():
				shaped = false
		var ok := bands >= corners and paired and shaped
		if not ok:
			failures += 1
		print("node=%d arms=%d bands=%d paired=%s shaped=%s %s" % [
			nid, corners, bands, paired, shaped, "OK" if ok else "MISSING",
		])
	print("junction sidewalk: %s" % ("ALL PASS" if failures == 0 else "FAIL %d" % failures))
	get_tree().quit(0 if failures == 0 else 1)


# @AI:FN <=RoadMeshBuilder.mesh_rebuilt ; pulse lets the settle loop observe a finished job
func _on_mesh_rebuilt() -> void:
	_rebuild_pulse += 1


# @AI:FN <=_ready ; wait until no rebuild arrived for a few frames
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


# @AI:FN <=_ready ; arms on a circle: 120 degree corners plus a 15 degree ramp mouth
# @AI:INVARIANT no random call: the fixture repeats exactly
func _make_graph() -> RoadGraph:
	var graph := RoadGraph.new()
	var wide_hub := graph.add_node(Vector3(0.0, 0.0, 0.0))
	for i in WIDE_ARMS:
		var angle := TAU * float(i) / float(WIDE_ARMS)
		var tip := Vector3(cos(angle) * ARM_LENGTH, 0.0, sin(angle) * ARM_LENGTH)
		graph.add_edge(wide_hub, graph.add_node(tip))
	# @AI:WHY ramp mouth: 15 degrees between two arms is the small angle case
	var ramp_hub := graph.add_node(Vector3(200.0, 0.0, 0.0))
	var ramp_angles := [0.0, 15.0, 90.0, 180.0]
	for degrees: float in ramp_angles:
		var angle := deg_to_rad(degrees)
		var tip := Vector3(200.0 + cos(angle) * ARM_LENGTH, 0.0, sin(angle) * ARM_LENGTH)
		graph.add_edge(ramp_hub, graph.add_node(tip))
	return graph
