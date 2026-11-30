class_name RoadState
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=road_snapshot|deps=road_graph.gd,road_edge.gd|callers=session_snapshot.gd|risk=2
#@ai:tags=save,road.snapshot,serialize,deep.copy,node.props,prop.override,junction.prop,node.height
# @AI:INVARIANT capture and apply both deep-copy: the snapshot never shares objects with RoadGraph
# @AI:INVARIANT ids are preserved so paint seam keys and custom anchors keep resolving
# @AI:HAZARD apply never trusts the file: edges rebuild through RoadEdge.from_dict

# @AI:VAR frozen copy of the graph payload: topology, sparse paint, custom links
var nodes: Dictionary[int, Vector3] = {}
var edges: Dictionary[int, RoadEdge] = {}
# @AI:VAR nid -> elevation; sparse, a missing key means ground level
var node_heights: Dictionary[int, float] = {}
var custom_markings: Array[Dictionary] = []
var transition_markings: Dictionary[int, Dictionary] = {}
var transition_colors: Dictionary[int, Dictionary] = {}
var transition_patterns: Dictionary[int, Dictionary] = {}
# @AI:VAR per node transition median switch; a missing key means true (old save files)
var transition_medians: Dictionary[int, bool] = {}
# @AI:VAR per node manual median pairing; a missing key means fully auto
var transition_median_pairs: Dictionary[int, Array] = {}
# @AI:VAR per node sidewalk prop overrides: frozen copies, never shared with RoadGraph
var node_props: Dictionary[int, SidewalkPropSettings] = {}

# @AI:VAR [next_node, next_edge, next_custom]: restored ids never collide with saved ones
var counters: PackedInt32Array = PackedInt32Array([1, 1, 1])
var last_curve_edge := -1



# @AI:FN <=SessionSnapshot.capture ; deep copy of the live graph
static func capture(graph: RoadGraph) -> RoadState:
	var state := RoadState.new()
	if graph == null:
		return state
	for nid in graph.nodes:
		state.nodes[int(nid)] = graph.nodes[nid]
	for eid in graph.edges:
		state.edges[int(eid)] = graph.edges[eid].copy()
	state.node_heights = graph.node_heights.duplicate()
	for link in graph.custom_markings:
		state.custom_markings.append(link.duplicate(true))
	state.transition_markings = _copy_nested(graph.transition_markings)
	state.transition_colors = _copy_nested(graph.transition_colors)
	state.transition_patterns = _copy_nested(graph.transition_patterns)
	state.transition_medians = _copy_flag_map(graph.transition_medians)
	state.transition_median_pairs = _copy_link_map(graph.transition_median_pairs)
	state.node_props = _copy_prop_map(graph.node_prop_overrides, graph.nodes)
	state.counters = graph.id_counters()
	state.last_curve_edge = graph.last_curve_edge
	return state


# @AI:FN <=SessionSnapshot.apply_to ; installs fresh edge copies, then one rebuild
func apply_to(graph: RoadGraph) -> void:
	if graph == null:
		return
	graph.nodes.clear()
	graph.edges.clear()
	graph.node_heights.clear()
	for nid in nodes:
		graph.nodes[int(nid)] = nodes[nid]
	# @AI:WHY copy in again: a second apply must not hand the graph the snapshot's own objects
	for eid in edges:
		graph.edges[int(eid)] = edges[eid].copy()
	graph.node_heights = node_heights.duplicate()
	graph.custom_markings.clear()
	for link in custom_markings:
		graph.custom_markings.append(link.duplicate(true))
	graph.transition_markings = _copy_nested(transition_markings)
	graph.transition_colors = _copy_nested(transition_colors)
	graph.transition_patterns = _copy_nested(transition_patterns)
	graph.transition_medians = _copy_flag_map(transition_medians)
	graph.transition_median_pairs = _copy_link_map(transition_median_pairs)
	graph.node_prop_overrides = _copy_prop_map(node_props, graph.nodes)
	graph.last_curve_edge = last_curve_edge
	graph.restore_ids(counters)
	graph.rebuild()


# @AI:FN <=SaveSlot.read ; true when the snapshot carries at least one node
func has_content() -> bool:
	return not nodes.is_empty()


# @AI:BLOCK tags=serialize,pairs,storage
# @AI:FN <=SessionSnapshot.to_dict ; every map becomes array pairs so ConfigFile round-trips
func to_dict() -> Dictionary:
	var node_rows: Array = []
	for nid in nodes:
		node_rows.append([int(nid), nodes[nid]])
	var edge_rows: Array = []
	for eid in edges:
		edge_rows.append([int(eid), edges[eid].to_dict()])
	return {
		"nodes": node_rows,
		"edges": edge_rows,
		"heights": _height_rows(node_heights),
		"custom": Array(custom_markings),
		"transitions": _nested_rows(transition_markings),
		"transition_colors": _nested_rows(transition_colors),
		"transition_patterns": _nested_rows(transition_patterns),
		"transition_medians": _flag_rows(transition_medians),
		"transition_median_pairs": _link_rows(transition_median_pairs),
		"node_props": _prop_rows(node_props),
		"counters": counters,
		"last_curve": last_curve_edge,
	}


# @AI:FN <=SaveSlot.read ; rebuilds nodes first so dangling edges can be rejected
static func from_dict(data: Dictionary) -> RoadState:
	var state := RoadState.new()
	var raw_nodes: Variant = data.get("nodes", [])
	if raw_nodes is Array:
		for row in raw_nodes:
			if not row is Array or row.size() != 2:
				continue
			var raw: Variant = row[1]
			if not raw is Vector3:
				continue
			var point: Vector3 = raw
			state.nodes[int(row[0])] = Vector3(point.x, 0.0, point.z)
	var raw_edges: Variant = data.get("edges", [])
	if raw_edges is Array:
		for row in raw_edges:
			if not row is Array or row.size() != 2 or not row[1] is Dictionary:
				continue
			var edge := RoadEdge.from_dict(row[1])
			if edge.a == edge.b or not state.nodes.has(edge.a) or not state.nodes.has(edge.b):
				continue
			state.edges[int(row[0])] = edge
	# @AI:WHY absent field: an old save file is entirely at ground level
	state.node_heights = _height_from(data.get("heights", []), state.nodes)
	var raw_custom: Variant = data.get("custom", [])
	if raw_custom is Array:
		for link in raw_custom:
			if link is Dictionary:
				state.custom_markings.append(link.duplicate(true))
	state.transition_markings = _nested_from(data.get("transitions", []))
	state.transition_colors = _nested_from(data.get("transition_colors", []))
	state.transition_patterns = _nested_from(data.get("transition_patterns", []))
	# @AI:WHY absent field: an old save file keeps every transition median on
	state.transition_medians = _flag_from(data.get("transition_medians", []))
	state.transition_median_pairs = _link_from(data.get("transition_median_pairs", []))
	# @AI:WHY absent field: an old save file simply has no node override
	state.node_props = _prop_from(data.get("node_props", []))
	state.counters = _read_counters(data.get("counters", PackedInt32Array()))
	state.last_curve_edge = int(data.get("last_curve", -1))
	return state


# @AI:FN <=to_dict ; nid -> [nid, elev] pairs so ConfigFile round-trips
static func _height_rows(source: Dictionary[int, float]) -> Array:
	var rows: Array = []
	for nid in source:
		rows.append([int(nid), float(source[nid])])
	return rows


# @AI:FN <=from_dict ; bad or orphan rows skipped, zero dropped, value clamped
static func _height_from(raw: Variant, alive: Dictionary[int, Vector3]) -> Dictionary[int, float]:
	var result: Dictionary[int, float] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2:
			continue
		var nid := int(row[0])
		if not alive.has(nid):
			continue
		var height := clampf(float(row[1]), RoadGraph.HEIGHT_MIN, RoadGraph.HEIGHT_MAX)
		if not is_zero_approx(height):
			result[nid] = height
	return result


# @AI:FN <=to_dict ; nid -> [[seam_key, value], ...]
static func _nested_rows(source: Dictionary[int, Dictionary]) -> Array:
	var rows: Array = []
	for nid in source:
		var inner: Dictionary = source[nid]
		var pairs: Array = []
		for key in inner:
			pairs.append([String(key), int(inner[key])])
		rows.append([int(nid), pairs])
	return rows


# @AI:FN <=from_dict ; bad rows skipped, empty inner maps dropped
static func _nested_from(raw: Variant) -> Dictionary[int, Dictionary]:
	var result: Dictionary[int, Dictionary] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2 or not row[1] is Array:
			continue
		var inner: Dictionary = {}
		for pair in row[1]:
			if pair is Array and pair.size() == 2:
				inner[String(pair[0])] = int(pair[1])
		if not inner.is_empty():
			result[int(row[0])] = inner
	return result


# @AI:FN <=capture, apply_to ; one-level duplicate keeps every node map isolated
static func _copy_nested(source: Dictionary[int, Dictionary]) -> Dictionary[int, Dictionary]:
	var result: Dictionary[int, Dictionary] = {}
	for nid in source:
		result[int(nid)] = source[nid].duplicate()
	return result


# @AI:FN <=capture, apply_to ; flag maps are value types, a plain copy is enough
static func _copy_flag_map(source: Dictionary[int, bool]) -> Dictionary[int, bool]:
	var result: Dictionary[int, bool] = {}
	for nid in source:
		result[int(nid)] = bool(source[nid])
	return result


# @AI:FN <=to_dict ; nid -> [nid, bool] pairs so ConfigFile round-trips
static func _flag_rows(source: Dictionary[int, bool]) -> Array:
	var rows: Array = []
	for nid in source:
		rows.append([int(nid), bool(source[nid])])
	return rows


# @AI:FN <=from_dict ; bad rows skipped, missing field yields an empty map (= all on)
static func _flag_from(raw: Variant) -> Dictionary[int, bool]:
	var result: Dictionary[int, bool] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2:
			continue
		if not (row[1] is bool or row[1] is int):
			continue
		result[int(row[0])] = bool(row[1])
	return result


# @AI:FN <=capture, apply_to ; link rows are arrays of small int arrays, duplicate two levels
static func _copy_link_map(source: Dictionary[int, Array]) -> Dictionary[int, Array]:
	var result: Dictionary[int, Array] = {}
	for nid in source:
		var rows: Array = []
		for row in source[nid]:
			rows.append(PackedInt32Array(row))
		result[int(nid)] = rows
	return result


# @AI:FN <=to_dict ; nid -> [nid, [[edge_a, lane_a, edge_b, lane_b], ...]]
static func _link_rows(source: Dictionary[int, Array]) -> Array:
	var rows: Array = []
	for nid in source:
		var pairs: Array = []
		for row in source[nid]:
			pairs.append(Array(row))
		rows.append([int(nid), pairs])
	return rows


# @AI:FN <=from_dict ; bad rows skipped, missing field yields an empty map (= all auto)
static func _link_from(raw: Variant) -> Dictionary[int, Array]:
	var result: Dictionary[int, Array] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2 or not row[1] is Array:
			continue
		var pairs: Array = []
		for pair in row[1]:
			if not (pair is Array or pair is PackedInt32Array) or pair.size() != 4:
				continue
			pairs.append(PackedInt32Array(pair))
		if not pairs.is_empty():
			result[int(row[0])] = pairs
	return result


# @AI:BLOCK tags=node.props,prop.override,serialize
# @AI:FN <=capture, apply_to ; deep copies keyed by node id, overrides of missing nodes dropped
# @AI:INVARIANT runtime values are SidewalkPropSettings, string keys exist only in to_dict
static func _copy_prop_map(source: Dictionary[int, SidewalkPropSettings], alive: Dictionary[int, Vector3]) -> Dictionary[int, SidewalkPropSettings]:
	var result: Dictionary[int, SidewalkPropSettings] = {}
	for nid in source:
		if not alive.has(nid):
			continue
		var row: SidewalkPropSettings = source[nid]
		if row == null:
			continue
		result[int(nid)] = row.copy()
	return result


# @AI:FN <=to_dict ; nid -> [nid, sidewalk_props dictionary] pairs so ConfigFile round-trips
# @AI:SCHEMA node_props: [[nid:int, sidewalk_props:Dictionary], ...]
static func _prop_rows(source: Dictionary[int, SidewalkPropSettings]) -> Array:
	var rows: Array = []
	for nid in source:
		var row: SidewalkPropSettings = source[nid]
		if row == null:
			continue
		rows.append([int(nid), row.to_dict()])
	return rows


# @AI:FN <=from_dict ; malformed rows skipped, unknown fields fall back inside SidewalkPropSettings
static func _prop_from(raw: Variant) -> Dictionary[int, SidewalkPropSettings]:
	var result: Dictionary[int, SidewalkPropSettings] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2 or not row[1] is Dictionary:
			continue
		var data: Dictionary = row[1]
		result[int(row[0])] = SidewalkPropSettings.from_dict(data)
	return result


# @AI:FN <=from_dict ; always three entries, floors at 1
static func _read_counters(raw: Variant) -> PackedInt32Array:
	var result: PackedInt32Array = PackedInt32Array([1, 1, 1])
	if not (raw is PackedInt32Array or raw is Array):
		return result
	var rows: Array = Array(raw) if raw is PackedInt32Array else raw
	for i in mini(rows.size(), 3):
		result[i] = maxi(int(rows[i]), 1)
	return result
