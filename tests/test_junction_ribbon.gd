extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_ribbon_selftest|deps=road_mesh_builder.gd,road_graph.gd,node_info.gd,mesh_quality.gd|callers=none|risk=3
#@ai:tags=test,junction,ribbon,ring.closed,sidewalk,walk.width,ramp,large.angle,non.manifold,flipped
# @AI:INVARIANT exits 0 only when every junction keeps its band data and its walk ring stays watertight
# @AI:WHY reads NodeInfo: corner_inner/corner_outer are what sidewalk_prop_builder plants trees on
# @AI:FN run: godot --headless --path <project> res://tests/test_junction_ribbon.tscn

const SETTLE_LIMIT := 900
const WIDE_ARMS := 3
const RAMP_ARMS := 4
const ARM_LENGTH := 45.0

var _rebuild_pulse := 0


# @AI:FN engine entry ; wide angle and ramp fixtures -> band data + walk ring defect scan
func _ready() -> void:
	var graph := _make_graph()
	var builder := RoadMeshBuilder.new()
	builder.validate_parts = true
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	await _settle()
	var info: Dictionary = builder._collect_node_info()
	var failures := 0
	var nodes := 0
	for nid: int in info:
		var node: NodeInfo = info[nid]
		if not node.is_junction() or node.hull.size() < 3:
			continue
		nodes += 1
		var arms := node.arms.size()
		var kept := node.corner_inner.size() >= arms and node.corner_outer.size() == node.corner_inner.size()
		var report := _sidewalk_report(builder, nid)
		var watertight := report.non_manifold == 0 and report.flipped == 0
		var ok := kept and watertight
		if not ok:
			failures += 1
		if report.inconsistent > 0:
			_dump_ring(builder, node, nid)
		print("node=%d arms=%d corner_inner=%d hull=%d %s verdict=%s" % [
			nid, arms, node.corner_inner.size(), node.hull.size(), report.summary(),
			"OK" if ok else "FAIL",
		])
	print("junction ribbon: nodes=%d %s" % [nodes, "ALL PASS" if failures == 0 else "FAIL %d" % failures])
	get_tree().quit(0 if failures == 0 else 1)


# @AI:FN <=_ready ; defect scan of the walk layer of one node part
# @AI:WHY the whole part: the ring is one continuous strip, a per band scan would hide a seam
func _sidewalk_report(builder: RoadMeshBuilder, nid: int) -> MeshQuality.Report:
	var parts: Dictionary = builder._node_parts.get(nid, {})
	var sidewalk: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_SIDEWALK)
	if sidewalk == null or sidewalk.is_empty():
		return MeshQuality.Report.new()
	return MeshQuality.analyze(sidewalk.vertices(), sidewalk.normals())


# @AI:FN <=_ready ; diagnostic dump of the ring vertices, widths and inverted top quads
func _dump_ring(builder: RoadMeshBuilder, node: NodeInfo, nid: int) -> void:
	var widths := builder._ribbon_widths(node)
	var count := node.hull.size()
	var inverted := 0
	for i in count:
		var p := Vector3(node.hull[i].x, 0.0, node.hull[i].y)
		var q := p + builder._ribbon_outward(node.hull, i) * widths[i]
		var next := (i + 1) % count
		var p1 := Vector3(node.hull[next].x, 0.0, node.hull[next].y)
		var q1 := p1 + builder._ribbon_outward(node.hull, next) * widths[next]
		var cross := (p1 - p).cross(q1 - p).y
		if cross > 0.0:
			inverted += 1
	print("  ring inverted=%d of %d" % [inverted, count])
	_dump_bad_edges(builder, nid)


# @AI:FN <=_dump_ring ; same direction edge pairs of the walk layer, with their end points
func _dump_bad_edges(builder: RoadMeshBuilder, nid: int) -> void:
	var parts: Dictionary = builder._node_parts.get(nid, {})
	var sidewalk: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_SIDEWALK)
	var verts := sidewalk.vertices()
	var ids := {}
	var pos := {}
	var edges := {}
	for tri in verts.size() / 3:
		var base := tri * 3
		var ia := _weld(ids, pos, verts[base])
		var ib := _weld(ids, pos, verts[base + 1])
		var ic := _weld(ids, pos, verts[base + 2])
		_edge(edges, ia, ib)
		_edge(edges, ib, ic)
		_edge(edges, ic, ia)
	var bad := 0
	for edge: Vector2i in edges:
		var record: int = edges[edge]
		var count := record & 0xFFFF
		var same := (record >> 16) & 0xFFFF
		if count != 2 or same == 1:
			continue
		bad += 1
		var a: Vector3 = pos[edge.x]
		var b: Vector3 = pos[edge.y]
		print("  bad (%.2f,%.2f,%.2f)-(%.2f,%.2f,%.2f) count=%d same=%d" % [
			a.x, a.y, a.z, b.x, b.y, b.z, count, same,
		])
	print("  bad total=%d" % bad)


func _weld(ids: Dictionary, pos: Dictionary, point: Vector3) -> int:
	var key := Vector3i(roundi(point.x * 1000.0), roundi(point.y * 1000.0), roundi(point.z * 1000.0))
	if ids.has(key):
		return ids[key]
	var id := ids.size()
	ids[key] = id
	pos[id] = point
	return id


func _edge(edges: Dictionary, a: int, b: int) -> void:
	var key := Vector2i(mini(a, b), maxi(a, b))
	var record: int = edges.get(key, 0)
	var count := (record & 0xFFFF) + 1
	var same := (record >> 16) & 0xFFFF
	if a > b:
		same += 1
	edges[key] = (same << 16) | count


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
	# @AI:WHY ramp mouth: 15 degrees between two arms forces a nose on the walk ring
	var ramp_hub := graph.add_node(Vector3(200.0, 0.0, 0.0))
	var ramp_angles := [0.0, 15.0, 90.0, 180.0]
	for degrees: float in ramp_angles:
		var angle := deg_to_rad(degrees)
		var tip := Vector3(200.0 + cos(angle) * ARM_LENGTH, 0.0, sin(angle) * ARM_LENGTH)
		graph.add_edge(ramp_hub, graph.add_node(tip))
	return graph
