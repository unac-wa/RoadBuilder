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
const RAMP_REACH := 90.0

var _rebuild_pulse := 0
var _local_compare_edge := -1


# @AI:FN engine entry ; wide angle and ramp fixtures -> band data + walk ring defect scan
func _ready() -> void:
	var graph := _make_graph()
	var builder := RoadMeshBuilder.new()
	builder.validate_parts = true
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	var rebuilt := await _settle(builder, 0)
	var info: Dictionary = builder._collect_node_info()
	var failures := 0 if rebuilt else 1
	var nodes := 0
	for nid: int in info:
		var node: NodeInfo = info[nid]
		if not node.is_junction() or node.hull.size() < 3:
			continue
		nodes += 1
		var arms := node.arms.size()
		var kept := (node.corner_inner.size() >= arms and node.corner_outer.size() == node.corner_inner.size()) or (not node.degradation_reason.is_empty() and node.corner_inner.size() == 1 and node.corner_outer.size() == 1)
		var faces_closed := _faces_match_hull(node) and _faces_match_published_parts(builder, nid, node)
		var report := _sidewalk_report(builder, nid)
		var watertight := report.non_manifold == 0 and report.flipped == 0 and report.inconsistent == 0
		var ok := kept and watertight and node.geometry_valid and faces_closed
		if not ok:
			failures += 1
		print("node=%d arms=%d corner_inner=%d hull=%d degraded=%s faces=%s %s verdict=%s" % [
			nid, arms, node.corner_inner.size(), node.hull.size(), node.degradation_reason,
			faces_closed, report.summary(),
			"OK" if ok else "FAIL",
		])
	var published_ok := _published_structural_meshes_clean(builder)
	if not published_ok:
		failures += 1
	var old_width: float = graph.edges[_local_compare_edge].width
	var local_before := _rebuild_pulse
	graph.set_edge_param(_local_compare_edge, RoadEdge.Param.WIDTH, old_width + 1.0)
	var local_rebuilt := await _settle(builder, local_before)
	var local_digest := _hash_published_meshes(builder)
	var full_before := _rebuild_pulse
	graph.rebuild()
	var full_rebuilt := await _settle(builder, full_before)
	var full_digest := _hash_published_meshes(builder)
	var consistent := local_rebuilt and full_rebuilt and local_digest == full_digest
	if not consistent:
		failures += 1
	print("junction ribbon: nodes=%d published=%s local_full=%s %s" % [nodes, published_ok, consistent, "ALL PASS" if failures == 0 else "FAIL %d" % failures])
	get_tree().quit(0 if failures == 0 else 1)


# @AI:FN <=_ready ; defect scan of the walk layer of one node part
# @AI:WHY the whole part: the ring is one continuous strip, a per band scan would hide a seam
func _sidewalk_report(builder: RoadMeshBuilder, nid: int) -> MeshQuality.Report:
	var parts: Dictionary = builder._node_parts.get(nid, {})
	var sidewalk: SurfaceBuilder = parts.get(RoadMeshBuilder.LAYER_SIDEWALK)
	if sidewalk == null or sidewalk.is_empty():
		return MeshQuality.Report.new()
	return sidewalk.quality_report()


# @AI:FN <=_ready ; every published asphalt and sidewalk chunk remains a valid structure mesh
func _published_structural_meshes_clean(builder: RoadMeshBuilder) -> bool:
	var found := {"Asphalt": false, "Sidewalk": false}
	var clean := true
	var stack: Array[Node] = [builder]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		for child in current.get_children():
			stack.append(child)
		if not current is MeshInstance3D or current.mesh == null:
			continue
		var layer_name := ""
		for prefix in found:
			if current.name.begins_with(prefix):
				layer_name = prefix
				found[prefix] = true
				break
		if layer_name.is_empty():
			continue
		var mesh := current.mesh as ArrayMesh
		if mesh == null:
			clean = false
			continue
		for surface in mesh.get_surface_count():
			var arrays: Array = mesh.surface_get_arrays(surface)
			var report := MeshQuality.analyze(arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_NORMAL])
			if report.invalid > 0 or report.degenerate > 0 or report.flipped > 0 or report.duplicate > 0 or report.non_manifold > 0:
				clean = false
				print("published %s %s" % [layer_name, report.summary()])
	return clean and bool(found["Asphalt"]) and bool(found["Sidewalk"])


# @AI:FN <=_ready ; sorted structural triangles compare road geometry independently of chunk order
func _hash_published_meshes(builder: RoadMeshBuilder) -> String:
	var triangles := PackedStringArray()
	var stack: Array[Node] = [builder]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		for child in current.get_children():
			stack.append(child)
		if not current is MeshInstance3D or not current.mesh is ArrayMesh:
			continue
		var layer := ""
		for prefix in ["Asphalt", "Sidewalk"]:
			if current.name.begins_with(prefix):
				layer = prefix
				break
		if layer.is_empty():
			continue
		var mesh := current.mesh as ArrayMesh
		for surface in mesh.get_surface_count():
			var arrays: Array = mesh.surface_get_arrays(surface)
			var positions: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX] if arrays[Mesh.ARRAY_INDEX] != null else PackedInt32Array()
			var count := indices.size() if not indices.is_empty() else positions.size()
			for base in range(0, count, 3):
				var points := PackedStringArray()
				for offset in 3:
					var index := base + offset
					var point: Vector3 = positions[indices[index] if not indices.is_empty() else index]
					points.append(var_to_bytes(point).hex_encode())
				points.sort()
				triangles.append(layer + "/".join(points))
	triangles.sort()
	return "\n".join(triangles).sha256_text()


# @AI:FN <=_ready ; every retained road face is present in the panel at the same 3D elevation
func _faces_match_hull(node: NodeInfo) -> bool:
	if node.hull_y.size() != node.hull.size():
		return false
	for arm in node.arms:
		if arm.absorbed:
			continue
		for face in [arm.c_left, arm.c_right]:
			var found := false
			for i in node.hull.size():
				if Vector2(face.x, face.z).distance_to(node.hull[i]) <= 0.001 and absf(face.y - node.hull_y[i]) <= 0.001:
					found = true
					break
			if not found:
				return false
	return true


func _faces_match_published_parts(builder: RoadMeshBuilder, nid: int, node: NodeInfo) -> bool:
	var panel: SurfaceBuilder = builder.parts.node_parts.get(nid, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
	if panel == null:
		return false
	for arm in node.arms:
		if arm.absorbed:
			continue
		var ribbon: SurfaceBuilder = builder.parts.edge_parts.get(arm.edge_id, {}).get(RoadMeshBuilder.LAYER_ASPHALT)
		var a := RoadGeometry.at_height(arm.c_left, MeshContext.ROAD_Y)
		var b := RoadGeometry.at_height(arm.c_right, MeshContext.ROAD_Y)
		if ribbon == null or _face_count(panel, a, b) != 1 or _face_count(ribbon, a, b) != 1:
			print("node=%d road=%d lacks a shared published face" % [nid, arm.edge_id])
			return false
	return true


func _face_count(part: SurfaceBuilder, a: Vector3, b: Vector3) -> int:
	var count := 0
	for base in range(0, part._verts.size(), 3):
		for i in 3:
			var first := part._verts[base + i]
			var second := part._verts[base + (i + 1) % 3]
			if (first.distance_to(a) < 0.0001 and second.distance_to(b) < 0.0001) or (first.distance_to(b) < 0.0001 and second.distance_to(a) < 0.0001):
				count += 1
	return count


# @AI:FN <=RoadMeshBuilder.mesh_rebuilt ; pulse lets the settle loop observe a finished job
func _on_mesh_rebuilt() -> void:
	_rebuild_pulse += 1


# @AI:FN <=_ready ; wait for the requested graph revision and its composed visible chunks
func _settle(builder: RoadMeshBuilder, previous: int) -> bool:
	var stable := 0
	for frame in SETTLE_LIMIT:
		await get_tree().process_frame
		if _rebuild_pulse <= previous or not builder.has_visible_plan() or builder.planner.compose_pending() > 0:
			stable = 0
			continue
		stable += 1
		if stable >= 3:
			return true
	return false


# @AI:FN <=_ready ; arms on a circle: 120 degree corners plus a 15 degree ramp mouth
# @AI:INVARIANT no random call: the fixture repeats exactly
func _make_graph() -> RoadGraph:
	var graph := RoadGraph.new()
	var wide_hub := graph.add_node(Vector3(0.0, 0.0, 0.0))
	var wide_widths := [14.0, 16.0, 14.0]
	var wide_heights := [1.5, -1.0, 3.0]
	for i in WIDE_ARMS:
		var angle := TAU * float(i) / float(WIDE_ARMS)
		var tip := Vector3(cos(angle) * ARM_LENGTH, wide_heights[i], sin(angle) * ARM_LENGTH)
		var edge_id := _add_arm(graph, wide_hub, tip, wide_widths[i])
		if i == 0:
			_local_compare_edge = edge_id
			graph.set_edge_curve(edge_id, Vector3(12.0, 0.0, 2.0), Vector3(-12.0, 0.0, 0.0))
			graph.set_edge_end_offset(edge_id, false, 0.4, 0.3)
	# @AI:WHY ramp mouth: 15 degrees between two arms forces a nose on the walk ring
	var ramp_hub := graph.add_node(Vector3(200.0, 0.0, 0.0))
	var ramp_angles := [0.0, 15.0, 90.0, 180.0]
	var ramp_heights := [-2.0, 0.0, 2.5, 4.0]
	for i in ramp_angles.size():
		var degrees: float = ramp_angles[i]
		var angle := deg_to_rad(degrees)
		var tip := Vector3(200.0 + cos(angle) * RAMP_REACH, ramp_heights[i], sin(angle) * RAMP_REACH)
		_add_arm(graph, ramp_hub, tip, [14.0, 14.0, 16.0, 14.0][i])
	# @AI:WHY shared short link: each end is a degree-three ordinary junction with limited trim room
	var short_a := graph.add_node(Vector3(400.0, 0.0, 0.0))
	var short_b := graph.add_node(Vector3(430.0, 1.0, 0.0))
	graph.add_edge(short_a, short_b)
	_add_arm(graph, short_a, Vector3(370.0, -1.0, 0.0), 14.0)
	_add_arm(graph, short_a, Vector3(400.0, 0.0, 34.0), 16.0)
	_add_arm(graph, short_b, Vector3(460.0, 2.0, 0.0), 14.0)
	_add_arm(graph, short_b, Vector3(430.0, 1.0, -34.0), 14.0)
	return graph


# @AI:FN <=_make_graph ; add one graded road with explicit width to vary junction face geometry
func _add_arm(graph: RoadGraph, start: int, end: Vector3, width: float) -> int:
	var edge_id := graph.add_edge(start, graph.add_node(end))
	graph.set_edge_param(edge_id, RoadEdge.Param.WIDTH, width)
	return edge_id
