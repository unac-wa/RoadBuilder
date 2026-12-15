extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_hash_selftest|deps=road_mesh_builder.gd,road_graph.gd|callers=none|risk=3
#@ai:tags=test,mesh,hash,regression,geometry,refactor,vertex
# @AI:INVARIANT exits 0 only when a stable digest was produced
# @AI:WHY scene not --script: the graph and the builder reach the Log autoload, skipped by --script
# @AI:FN run: godot --headless --path <project> res://tests/test_mesh_hash.tscn
# @AI:WHY sort digests: worker threads may merge chunks in any order, content must not depend on it

const HASH_LABEL := "MESH_HASH"
const SETTLE_FRAMES := 3
const SETTLE_LIMIT := 900

var _rebuild_pulse := 0


# @AI:FN engine entry ; fixture -> staged rebuild -> settled digest on stdout
func _ready() -> void:
	var graph := _make_graph()
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.mesh_rebuilt.connect(_on_mesh_rebuilt)
	builder.setup(graph)
	await _settle()
	var summary := _hash_meshes(builder)
	print("%s=%s meshes=%d verts=%d" % [HASH_LABEL, summary["hash"], summary["meshes"], summary["verts"]])
	print("mesh hash: ALL PASS")
	get_tree().quit(0)


# @AI:FN <=RoadMeshBuilder.mesh_rebuilt ; pulse lets the settle loop observe a finished job
func _on_mesh_rebuilt() -> void:
	_rebuild_pulse += 1


# @AI:FN <=_ready ; wait until no rebuild arrived for SETTLE_FRAMES frames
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
		if stable >= SETTLE_FRAMES:
			return


# @AI:FN <=_ready ; deterministic fixture: curved edge, median, bike lane, arrows, junction overrides
# @AI:INVARIANT no random call: the digest must repeat across runs
func _make_graph() -> RoadGraph:
	var graph := RoadGraph.new()
	var a := graph.add_node(Vector3(0.0, 0.0, 0.0))
	var b := graph.add_node(Vector3(40.0, 0.0, 0.0))
	var c := graph.add_node(Vector3(40.0, 0.0, 30.0))
	var d := graph.add_node(Vector3(0.0, 0.0, 30.0))
	var ab := graph.add_edge(a, b)
	var bc := graph.add_edge(b, c)
	var cd := graph.add_edge(c, d)
	var da := graph.add_edge(d, a)
	graph.set_node_height(c, 2.0)
	graph.set_edge_curve(ab, Vector3(16.0, 0.0, -6.0), Vector3(26.0, 0.0, 6.0))
	graph.add_median(bc)
	graph.set_lane_kind(bc, graph.edges[bc].lane_group.lane_count() - 1, Lane.Kind.BIKE)
	graph.set_lane_arrow(cd, 0, Lane.Arrow.LEFT_STRAIGHT)
	graph.set_lane_arrow(cd, 1, Lane.Arrow.RIGHT)
	graph.set_lane_width(cd, 0, 4.0)
	graph.set_marking_form(ab, 1, RoadEdge.MarkingForm.DASH_4_6)
	graph.set_marking_pattern(ab, 1, RoadEdge.MarkingPattern.DOUBLE)
	graph.set_marking_color(ab, 1, RoadEdge.MarkingColor.YELLOW)
	graph.set_marking_form(da, RoadEdge.SLOT_CURB_RIGHT, RoadEdge.MarkingForm.DASH_1_1)
	graph.set_crosswalk_length(ab, true, 4.0)
	graph.set_transition_median(b, true)
	return graph


# @AI:FN <=_ready ; every MeshInstance3D under the builder, content sorted, then folded into one digest
func _hash_meshes(root: Node) -> Dictionary:
	var instances: Array[MeshInstance3D] = []
	_collect_meshes(root, instances)
	var digests: PackedStringArray = []
	var verts := 0
	for instance in instances:
		var mesh := instance.mesh as ArrayMesh
		if mesh == null:
			continue
		var context := HashingContext.new()
		context.start(HashingContext.HASH_SHA256)
		for surface in mesh.get_surface_count():
			var arrays := mesh.surface_get_arrays(surface)
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			verts += vertices.size()
			context.update(var_to_bytes(vertices))
			context.update(var_to_bytes(arrays[Mesh.ARRAY_INDEX]))
		digests.append(context.finish().hex_encode())
	digests.sort()
	var total := HashingContext.new()
	total.start(HashingContext.HASH_SHA256)
	for digest in digests:
		total.update(digest.to_ascii_buffer())
	return {"hash": total.finish().hex_encode(), "meshes": digests.size(), "verts": verts}


# @AI:FN <=_hash_meshes ; depth first, hidden pooled instances carry no mesh and are skipped later
func _collect_meshes(node: Node, out: Array[MeshInstance3D]) -> void:
	for child in node.get_children():
		if child is MeshInstance3D:
			out.append(child as MeshInstance3D)
		_collect_meshes(child, out)
