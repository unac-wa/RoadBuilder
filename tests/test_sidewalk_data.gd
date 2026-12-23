extends Node

var _failures := 0


func _ready() -> void:
	Log.set_enabled(false)
	var preset := RoadPreset.sidewalk()
	var template := RoadEdge.new()
	preset.write_to(template)
	var restored := RoadEdge.from_dict(template.to_dict())
	_check(restored.is_sidewalk() and restored.width == 3.0, "sidewalk round trip")
	_check(restored.lane_group.lanes.is_empty() and restored.sidewalk_left == 0.0 and restored.sidewalk_right == 0.0, "full-width pedestrian surface")
	_check(template.copy().is_sidewalk(), "deep copy")
	_check(not RoadEdge.from_dict({}).is_sidewalk(), "legacy edge")
	_check(RoadPreset.from_dict(preset.to_dict()).id == "builtin:sidewalk", "preset round trip")

	var graph := RoadGraph.new()
	add_child(graph)
	var a := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(40.0, 0.0, 0.0))
	var c := graph.add_node(Vector3(80.0, 0.0, 0.0))
	var d := graph.add_node(Vector3(120.0, 0.0, 0.0))
	var sidewalk := graph.add_edge_from_template(a, b, template)
	var road := graph.add_edge(c, d)
	_check(sidewalk >= 0 and road >= 0, "build both types")
	_check(graph.add_edge(b, c) < 0, "mixed node rejected")
	_check(not graph.weld_node(b, c), "mixed weld rejected")
	_check(graph.create_junction(PackedInt32Array([b, c])) < 0, "mixed junction rejected")

	var topo := RoadTopology.new(graph, _curve.bind(graph), func(_a, _b, _margin): return graph.edges.keys())
	var leg_start := Vector3(20.0, 0.0, -20.0)
	var leg_end := Vector3(20.0, 0.0, 20.0)
	topo.build_kind = RoadEdge.Kind.ROAD
	_check(topo.segment_crossings(leg_start, leg_end, []).is_empty(), "different type crossing ignored")
	topo.build_kind = RoadEdge.Kind.SIDEWALK
	_check(topo.segment_crossings(leg_start, leg_end, []).size() == 1, "straight leg crosses an existing sample vertex once")
	var leg_samples := PackedVector3Array([leg_start, leg_start.lerp(leg_end, 0.5), leg_end])
	_check(topo.curve_crossings(leg_samples, []).size() == 1, "sampled leg crosses an existing sample vertex once")
	var table := LaneGraph.build(graph, _curve.bind(graph))
	_check(not table.edge_nodes.has(sidewalk) and table.edge_nodes.has(road), "vehicle graph excludes sidewalk")
	var snapshot := RoadState.from_dict(RoadState.capture(graph).to_dict())
	var loaded := RoadGraph.new()
	add_child(loaded)
	snapshot.apply_to(loaded)
	_check(loaded.edges[sidewalk].is_sidewalk(), "network save round trip")
	var halves := topo.split_edge(sidewalk, Vector3(20.0, 0.0, 0.0))
	_check(not halves.is_empty(), "sidewalk split succeeds")
	if not halves.is_empty():
		var lower: RoadEdge = graph.edges[halves["lower"]]
		var upper: RoadEdge = graph.edges[halves["upper"]]
		_check(lower.is_sidewalk() and upper.is_sidewalk() and lower.width == upper.width, "split preserves sidewalk")
		_check(not graph.can_apply_road_preset(halves["lower"], RoadPreset.new()), "connected edge conversion rejected")
	print("sidewalk data: %d failures" % _failures)
	get_tree().quit(1 if _failures else 0)


func _curve(eid: int, graph: RoadGraph) -> CurveSample:
	var edge: RoadEdge = graph.edges[eid]
	var sample := CurveSample.new()
	sample.a = edge.a
	sample.b = edge.b
	sample.p0 = graph.nodes[edge.a]
	sample.p3 = graph.nodes[edge.b]
	var delta := sample.p3 - sample.p0
	sample.ctrl_a = delta / 3.0
	sample.ctrl_b = -delta / 3.0
	sample.start_dir = delta.normalized()
	sample.end_dir = -sample.start_dir
	sample.total = delta.length()
	sample.points = PackedVector3Array([sample.p0, sample.p0.lerp(sample.p3, 0.5), sample.p3])
	sample.params = PackedFloat32Array([0.0, 0.5, 1.0])
	sample.cum = PackedFloat32Array([0.0, sample.total * 0.5, sample.total])
	return sample


func _check(condition: bool, label: String) -> void:
	if not condition:
		_failures += 1
		push_error(label)
