class_name ChainBuilder
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=chain_builder|deps=road_graph.gd,road_topology.gd,road_geometry.gd|callers=main_base.gd:_create_chain,main_base.gd:_cleanup_junction_ends,main_input.gd:_build_click|risk=4
#@ai:tags=build,chain,junction,weld,subdivide,stub,clearance,crossing,group.entry,seam.pair,near.cleanup
# @AI:INVARIANT edge creation stays in the owner: edge_writer is the only writer of new edges
# @AI:INVARIANT inputs only: main_base refreshes graph/topology/auto_junction/half_width per call, no state survives a call

# @AI:VAR inputs: the owner wires these right before a build
var graph: RoadGraph
var topology: RoadTopology
var auto_junction := true
var half_width := 0.0
# @AI:VAR owner callback: preset > template > defaults precedence lives in main_base.gd:_add_edge
var edge_writer: Callable = Callable()

# @AI:VAR build subdivision: a long leg becomes equal-length edges
const AUTO_SEGMENT_LENGTH := 100.0
const AUTO_SEGMENT_MAX := 64
const AUTO_SEGMENT_NODE_CLEAR := 0.1


# Plan the visible centerlines without creating split nodes or running junction cleanup.
func preview_segments(points: PackedVector3Array, skip_nodes: PackedInt32Array, height_a: float, height_b: float, mode: int, plan_cuts := true) -> Array[PackedVector3Array]:
	var result: Array[PackedVector3Array] = []
	if points.size() < 2:
		return result
	if not plan_cuts:
		return _preview_curve_segments(points, PackedFloat32Array(), height_a, height_b)
	var from_pos := points[0]
	var to_pos := points[-1]
	var can_connect := auto_junction and topology != null
	if mode != BuildMode.Kind.STRAIGHT:
		var cuts := PackedFloat32Array()
		if mode != BuildMode.Kind.TRANSITION:
			if can_connect:
				for hit in topology.curve_crossings(points, skip_nodes, height_a, height_b):
					cuts.append(float(hit["ta"]))
				var seen_nodes: Dictionary[int, bool] = {}
				for hit in topology.node_hits_on_curve(points, skip_nodes, height_a, height_b):
					var node := int(hit["node"])
					if not seen_nodes.has(node):
						cuts.append(float(hit["ta"]))
						seen_nodes[node] = true
			cuts.sort()
			var stations := CurveUtil.arc_length_table(points)
			cuts = _curve_cut_ratios(stations[-1], cuts)
		return _preview_curve_segments(points, cuts, height_a, height_b)

	var stops: Array[Dictionary] = [{"ta": 0.0, "point": from_pos, "height": height_a}]
	if can_connect:
		var crossings := topology.segment_crossings(from_pos, to_pos, skip_nodes, height_a, height_b)
		for hit in crossings:
			var point: Vector3 = hit["point"]
			stops.append({"ta": hit["ta"], "point": point, "height": point.y, "crossing": true})
		for hit in topology.node_hits_on_leg(from_pos, to_pos, skip_nodes, height_a, height_b):
			if _plain_node_is_near_crossing(hit, stops):
				continue
			var nid := int(hit["node"])
			var point := from_pos.lerp(to_pos, float(hit["ta"])) if hit.has("group") else graph.nodes[nid]
			stops.append({"ta": hit["ta"], "point": point, "height": graph.get_node_height(nid), "node": nid})
	stops.append({"ta": 1.0, "point": to_pos, "height": height_b})
	stops.sort_custom(_entry_less)
	# @AI:WHY one scratch copy: skip_nodes stays read only, the two stop nodes are overwritten per interval
	var skip := skip_nodes.duplicate()
	var tail := skip_nodes.size()
	skip.resize(tail + 2)
	for i in range(stops.size() - 1):
		var a: Vector3 = stops[i]["point"]
		var b: Vector3 = stops[i + 1]["point"]
		var ha := float(stops[i]["height"])
		var hb := float(stops[i + 1]["height"])
		a.y = 0.0
		b.y = 0.0
		if a.distance_to(b) <= RoadGeometry.EPS:
			continue
		skip[tail] = int(stops[i].get("node", -1))
		skip[tail + 1] = int(stops[i + 1].get("node", -1))
		if _has_node_on_leg(a, b, ha, hb, skip, true):
			continue
		var count := _subdivision_count(a.distance_to(b))
		a.y = ha
		b.y = hb
		for j in range(count):
			result.append(PackedVector3Array([a.lerp(b, float(j) / count), a.lerp(b, float(j + 1) / count)]))
	return result


func _preview_curve_segments(points: PackedVector3Array, cuts: PackedFloat32Array, height_a: float, height_b: float) -> Array[PackedVector3Array]:
	var result: Array[PackedVector3Array] = []
	var total := 0.0
	for i in range(1, points.size()):
		total += points[i - 1].distance_to(points[i])
	if total <= RoadGeometry.EPS:
		return result
	var piece := PackedVector3Array([Vector3(points[0].x, height_a, points[0].z)])
	var ahead := 0.0
	var cut_index := 0
	var last_cut := 0.0
	for i in range(1, points.size()):
		var length := points[i - 1].distance_to(points[i])
		if length <= RoadGeometry.EPS:
			continue
		var end_station := ahead + length
		while cut_index < cuts.size() and cuts[cut_index] * total <= end_station:
			var station := cuts[cut_index] * total
			cut_index += 1
			if station - last_cut <= RoadGeometry.EPS or total - station <= RoadGeometry.EPS:
				continue
			var point := points[i - 1].lerp(points[i], clampf((station - ahead) / length, 0.0, 1.0))
			point.y = lerpf(height_a, height_b, station / total)
			piece.append(point)
			result.append(piece)
			piece = PackedVector3Array([point])
			last_cut = station
		var end := points[i]
		end.y = lerpf(height_a, height_b, end_station / total)
		if piece[-1].distance_squared_to(end) > 0.0:
			piece.append(end)
		ahead = end_station
	if piece.size() >= 2:
		result.append(piece)
	return result


# Junctions bound the intervals before adding length-based cuts.
static func _curve_cut_ratios(length: float, junctions: PackedFloat32Array) -> PackedFloat32Array:
	var cuts := PackedFloat32Array()
	if length <= RoadGeometry.EPS:
		return cuts
	var start := 0.0
	for i in range(junctions.size() + 1):
		var end := junctions[i] if i < junctions.size() else 1.0
		if i < junctions.size() and ((end - start) * length <= RoadGeometry.EPS or (1.0 - end) * length <= RoadGeometry.EPS):
			continue
		var count := _subdivision_count((end - start) * length)
		for j in range(1, count):
			cuts.append(lerpf(start, end, float(j) / count))
		if i < junctions.size():
			cuts.append(end)
		start = end
	return cuts


# The junction pass has already resolved the real end nodes and preserved the cubic shape.
func subdivide_curve(edge_id: int) -> int:
	var edge: RoadEdge = graph.edges.get(edge_id)
	if edge == null or not edge.manual_curve:
		return edge_id
	var start: Vector3 = graph.nodes[edge.a]
	var end: Vector3 = graph.nodes[edge.b]
	var samples := BuildMode.sample_curve(start, start + edge.ctrl_a, end + edge.ctrl_b, end)
	var stations := CurveUtil.arc_length_table(samples)
	var length := stations[-1]
	var params := PackedFloat32Array()
	for ratio in _curve_cut_ratios(length, PackedFloat32Array()):
		var station := ratio * length
		var i := RoadGeometry.station_index(stations, station)
		var span := stations[i + 1] - stations[i]
		var fraction := (station - stations[i]) / span if span > 0.0 else 0.0
		params.append((i + fraction) / (samples.size() - 1))
	return topology.subdivide_manual_curve(edge_id, params) if not params.is_empty() else edge_id


static func _subdivision_count(length: float) -> int:
	return clampi(ceili(length / AUTO_SEGMENT_LENGTH), 1, AUTO_SEGMENT_MAX)


# @AI:BLOCK tags=build,chain,weld,subdivide,group.entry,seam.pair
# @AI:FN <=main_base.gd:_create_chain ; one edge, or a chain that stops at every auto junction
# @AI:SCHEMA chain_entry: ta:float ; node:int ; group:int + pair=true for an existing junction group
# @AI:INVARIANT a group entry never reuses its rep: the new leg gets its own member nodes
func create_chain(from_node: int, to_node: int) -> int:
	if not graph.nodes.has(from_node):
		Log.warn("chain rejected: from_node=%d missing" % from_node, "main_base", "_create_chain")
		return to_node if graph.nodes.has(to_node) else -1
	if not graph.nodes.has(to_node):
		Log.warn("chain rejected: to_node=%d missing" % to_node, "main_base", "_create_chain")
		return from_node
	if graph.edge_between(from_node, to_node) != -1:
		Log.debug("chain skipped: edge %d-%d exists" % [from_node, to_node], "main_base", "_create_chain")
		return to_node
	Log.debug("chain start %d -> %d" % [from_node, to_node], "main_base", "_create_chain")
	if not auto_junction:
		add_subdivided_edge(from_node, to_node)
		return to_node
	var from_pos := graph.nodes[from_node]
	var to_pos := graph.nodes[to_node]
	var skip: PackedInt32Array = [from_node, to_node]
	var crossings := topology.segment_crossings(from_pos, to_pos, skip, graph.get_node_height(from_node), graph.get_node_height(to_node))
	# @AI:VAR chain stops: split nodes + existing nodes and junction groups the leg runs through
	var entries: Array[Dictionary] = []
	var span := to_pos - from_pos
	var span_squared := maxf(span.length_squared(), 0.000001)
	var leg_dir := span.normalized()
	for nid in topology.apply_crossings(crossings, skip):
		if not graph.nodes.has(nid):
			continue
		entries.append({"ta": (graph.nodes[nid] - from_pos).dot(span) / span_squared, "node": nid, "crossing": true})
	for hit in topology.node_hits_on_leg(from_pos, to_pos, skip, graph.get_node_height(from_node), graph.get_node_height(to_node)):
		if _plain_node_is_near_crossing(hit, entries):
			continue
		entries.append(hit)
	# @AI:VAR planned arm: the new road itself trims the junction, so it joins the reach test
	var planned: Array[Vector3] = []
	if leg_dir.length() > RoadGeometry.EPS:
		planned.append(leg_dir)
		planned.append(-leg_dir)
	# @AI:WHY existing nodes beside the junction get welded before the new legs land
	# @AI:WHY not gated by the preserve switch: an arm below the junction reach is degenerate, and
	# @AI:WHY the planned leg already announced where the junction body will sit
	for entry in entries:
		topology.absorb_short_arms(int(entry["node"]), skip, planned, half_width)
	entries.sort_custom(_entry_less)
	var chain: PackedInt32Array = [from_node]
	# @AI:VAR seams: group entries the pair API refused, converted once their two edges exist
	var seams: Array[Dictionary] = []
	for entry in entries:
		var nid := int(entry["node"])
		if entry.has("group"):
			# @AI:WHY hit point on the leg: an off-centre crossing must keep the drawn line straight
			var hit_point := from_pos.lerp(to_pos, clampf(float(entry["ta"]), 0.0, 1.0))
			var pair := topology.junction_add_leg_pair(hit_point, int(entry["group"]), leg_dir, half_width)
			if pair.size() == 2:
				chain.append(pair[0])
				chain.append(pair[1])
				continue
			var seam := graph.add_node(hit_point, graph.get_node_height(nid))
			seams.append({"node": seam, "group": int(entry["group"])})
			chain.append(seam)
			continue
		if not graph.nodes.has(nid):
			continue
		if chain[chain.size() - 1] != nid:
			chain.append(nid)
	if chain[chain.size() - 1] != to_node:
		chain.append(to_node)
	for i in range(chain.size() - 1):
		if graph.edge_between(chain[i], chain[i + 1]) == -1:
			add_subdivided_edge(chain[i], chain[i + 1])
	# @AI:WHY only now the seams own two arms: junction_pair_from_seam needs a degree 2 seam
	for seam in seams:
		if topology.junction_pair_from_seam(int(seam["node"]), int(seam["group"])).size() != 2:
			Log.warn("chain seam pair failed group=%d seam=%d" % [int(seam["group"]), int(seam["node"])], "main_base", "_create_chain")
	# @AI:WHY only now the junctions exist: the real trim is known and drives the final weld
	# @AI:WHY not gated by the preserve switch: an arm fully hidden by the junction body is invisible
	# @AI:WHY geometry, dropping it cannot bend any road the user can see
	for nid in chain:
		topology.absorb_inside_trim(nid, skip)
	# @AI:WHY after the grouping: a fresh junction left a too close tip or seam behind, drop it now
	for nid in chain:
		if graph.nodes.has(nid) and graph.degree(nid) >= 3:
			topology.cleanup_near_junction(nid, chain)
	if not graph.nodes.has(to_node):
		return from_node if graph.nodes.has(from_node) else -1
	return to_node


# @AI:FN <=create_chain ; prefer the exact crossed-road split over a nearby pass-through seam
# @AI:WHY retaining both entries creates a short edge and protects that seam from junction cleanup
func _plain_node_is_near_crossing(hit: Dictionary, entries: Array[Dictionary]) -> bool:
	if hit.has("group"):
		return false
	var nid := int(hit.get("node", -1))
	if not graph.nodes.has(nid) or graph.degree(nid) >= 3 or topology._is_transition_node(nid):
		return false
	for entry in entries:
		if not entry.get("crossing", false):
			continue
		var crossing_node := int(entry.get("node", -1))
		var point: Vector3 = entry.get("point", graph.nodes.get(crossing_node, Vector3.INF))
		if RoadGeometry.flat_distance(graph.nodes[nid], point) <= RoadTopology.AUTO_WELD_RADIUS:
			return true
	return false


# @AI:FN <=create_chain ; ascending position along the new leg
func _entry_less(a: Dictionary, b: Dictionary) -> bool:
	return float(a["ta"]) < float(b["ta"])


# @AI:FN <=create_chain ; cut a long leg into n equal collinear edges
# @AI:WHY interior nodes sit on the straight lerp: deg-2 seams skip their band, paint stays continuous
# @AI:INVARIANT two members of one group never get an edge: the lane graph joins their arms by rep
func add_subdivided_edge(a: int, b: int) -> void:
	if not graph.nodes.has(a) or not graph.nodes.has(b):
		return
	var jid := graph.junction_of(a)
	if jid >= 0 and jid == graph.junction_of(b):
		return
	var from_pos := graph.nodes[a]
	var to_pos := graph.nodes[b]
	if _has_node_on_leg(from_pos, to_pos, graph.get_node_height(a), graph.get_node_height(b), PackedInt32Array([a, b])):
		Log.debug("subdivide skipped: leg %d-%d already carries a node" % [a, b], "main_base", "_add_subdivided_edge")
		return
	var count := _subdivision_count(from_pos.distance_to(to_pos))
	Log.debug("subdivide leg %d-%d segments=%d" % [a, b, count], "main_base", "_add_subdivided_edge")
	var previous := a
	for i in range(1, count):
		var ratio := float(i) / float(count)
		# @AI:WHY lerped height: a ramp keeps one straight grade through every interior seam
		var node_id := graph.add_node(from_pos.lerp(to_pos, ratio), lerpf(graph.get_node_height(a), graph.get_node_height(b), ratio))
		if int(edge_writer.call(previous, node_id)) == -1:
			Log.error("subdivide failed: add edge %d-%d" % [previous, node_id], "", "main_base", "_add_subdivided_edge")
			return
		previous = node_id
	edge_writer.call(previous, b)


# @AI:FN <=add_subdivided_edge ; true when the leg already carries an interior node
# @AI:WHY a rebuilt road must not stack a second subdivided copy on the same line
# @AI:WHY members are skipped: a group keeps several nodes on one point, so the test would always fire
func _has_node_on_leg(from_pos: Vector3, to_pos: Vector3, start_height: float, end_height: float, skip: PackedInt32Array, ignore_endpoints := false) -> bool:
	var span := to_pos - from_pos
	var span_squared := maxf(span.length_squared(), RoadGeometry.EPS * RoadGeometry.EPS)
	for nid in graph.spatial_nodes(from_pos, to_pos, AUTO_SEGMENT_NODE_CLEAR):
		if skip.has(nid) or graph.is_junction_member(int(nid)):
			continue
		var position: Vector3 = graph.nodes[nid]
		var station := clampf((position - from_pos).dot(span) / span_squared, 0.0, 1.0)
		if ignore_endpoints and (station <= 0.0 or station >= 1.0):
			continue
		var height := lerpf(start_height, end_height, station)
		if absf(graph.get_node_height(nid) - height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		if RoadGeometry.distance_to_segment(position, from_pos, to_pos) < AUTO_SEGMENT_NODE_CLEAR:
			return true
	return false


# @AI:FN <=main_input.gd:_curve_click, main_input.gd:_connect_transition ; fold short arms into both split ends
# @AI:WHY before the new edge lands: a stub must weld into the junction, never into the new road
# @AI:SCHEMA ends: from:int ; to:int ; empty when a weld swallowed one end
static func cleanup_junction_ends(graph: RoadGraph, topology: RoadTopology, from_node: int, to_node: int, half_width: float) -> PackedInt32Array:
	var ends: PackedInt32Array = [from_node, to_node]
	# @AI:WHY not gated by preserve curves: only arms shorter than the junction body fold here,
	# @AI:WHY that sliver has no curve to protect and would otherwise break the trim
	if topology == null:
		return ends
	if not graph.nodes.has(from_node) or not graph.nodes.has(to_node):
		return PackedInt32Array()
	var keep: PackedInt32Array = ends.duplicate()
	var planned: Array[Vector3] = []
	var span := graph.nodes[to_node] - graph.nodes[from_node]
	if span.length() > RoadGeometry.EPS:
		planned.append(span.normalized())
		planned.append(-span.normalized())
	for nid in ends:
		if not graph.nodes.has(nid):
			continue
		topology.prune_short_stubs(nid)
		topology.absorb_short_arms(nid, keep, planned, half_width)
	if not graph.nodes.has(from_node) or not graph.nodes.has(to_node):
		return PackedInt32Array()
	return ends
