extends SceneTree


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	Log.set_enabled(false)
	var graph := RoadGraph.new()
	root.add_child(graph)
	var tool := ChainBuilder.new()
	tool.graph = graph
	tool.topology = RoadTopology.new(graph, func(_edge: int) -> CurveSample: return null, Callable())
	tool.edge_writer = graph.add_edge
	var start := Vector3.ZERO
	var end := Vector3(250, 0, 0)
	var line := PackedVector3Array([start, end])
	var sections := tool.preview_segments(line, [], 1.0, 7.0, BuildMode.Kind.STRAIGHT)
	var valid := sections.size() == 3 and graph.nodes.is_empty()
	if sections.size() == 3:
		valid = valid and sections[0][-1].is_equal_approx(Vector3(250.0 / 3.0, 3.0, 0.0))
		valid = valid and sections[-1][-1].is_equal_approx(Vector3(250.0, 7.0, 0.0))
	var a := graph.add_node(start, 1.0)
	var b := graph.add_node(end, 7.0)
	tool.create_chain(a, b)
	valid = valid and graph.edges.size() == sections.size()

	var mid := Vector3(106.0, 0.0, 30.0)
	var reused := graph.add_node(mid * 0.75, 3.0)
	for offset: Vector3 in [Vector3(0.0, 0.0, 20.0), Vector3(20.0, 0.0, 20.0), Vector3(-20.0, 0.0, 20.0)]:
		graph.add_edge(reused, graph.add_node(mid + offset, 3.0))
	var curve := PackedVector3Array([start, mid, end])
	sections = tool.preview_segments(curve, [a, b], 1.0, 7.0, BuildMode.Kind.ARC)
	valid = valid and sections.size() == 3
	if sections.size() == 3:
		valid = valid and is_equal_approx(sections[0][-1].x, mid.x * 0.75)
		valid = valid and sections[0][-1].is_equal_approx(sections[1][0])
		valid = valid and is_equal_approx(BuildPreview.horizontal_length(sections[1]), BuildPreview.horizontal_length(sections[2]))
	sections = tool.preview_segments(curve, [a, b, reused], 1.0, 7.0, BuildMode.Kind.TRANSITION)
	valid = valid and sections.size() == 1
	valid = valid and graph.edges.size() == 6
	tool.auto_junction = false
	var short_chord := BuildMode.sample_curve(start, Vector3(0.0, 0.0, 100.0),
		Vector3(80.0, 0.0, 100.0), Vector3(80.0, 0.0, 0.0))
	sections = tool.preview_segments(short_chord, [], 0.0, 0.0, BuildMode.Kind.COMPLEX)
	valid = valid and sections.size() == 2
	if sections.size() == 2:
		valid = valid and is_equal_approx(BuildPreview.horizontal_length(sections[0]), BuildPreview.horizontal_length(sections[1]))
	print("build preview segments: ALL PASS" if valid else "build preview segments: FAILED")
	quit(0 if valid else 1)
