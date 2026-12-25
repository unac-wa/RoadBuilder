class_name RoadState
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_snapshot|deps=road_graph.gd,road_edge.gd,graph_serializer.gd|callers=session_snapshot.gd|risk=2
#@ai:tags=save,road.snapshot,serialize,deep.copy,node.props,prop.override,junction.prop,node.height,roundtrip,transitions,junction.design,guide.line,channelization,wait.area,junction.group,migration,junction.switch,crosswalk,traffic.light,diff,incremental,undo.scope
# @AI:INVARIANT capture and apply both deep-copy: the snapshot never shares objects with RoadGraph
# @AI:INVARIANT ids are preserved so paint seam keys and custom anchors keep resolving
# @AI:INVARIANT junction ids survive apply_to: the groups are written back, never re-created
# @AI:INVARIANT apply_diff_to installs the same payload as apply_to and only marks the changed ids
# @AI:HAZARD apply never trusts the file: edges rebuild through RoadEdge.from_dict
# @AI:SYNC graph_serializer.gd:seam_rows,flag_rows,link_rows,custom_rows ; sparse paint rows are encoded there

# @AI:VAR diff fallback: a wider change rebuilds the whole graph like apply_to
const DIFF_EDGE_LIMIT := 256
const DIFF_NODE_LIMIT := 256

# @AI:VAR frozen copy of the graph payload: topology, sparse paint, custom links
var nodes: Dictionary[int, Vector3] = {}
var edges: Dictionary[int, RoadEdge] = {}
# @AI:VAR nid -> elevation; sparse, a missing key means ground level
var node_heights: Dictionary[int, float] = {}
var clearance_target := RoadGraph.DEFAULT_CLEARANCE
var custom_markings: Array[Dictionary] = []
var transition_markings: Dictionary[int, Dictionary] = {}
var transition_colors: Dictionary[int, Dictionary] = {}
var transition_patterns: Dictionary[int, Dictionary] = {}
# @AI:VAR per node transition median switch; a missing key means false, the medians stay unjoined
var transition_medians: Dictionary[int, bool] = {}
# @AI:VAR per node manual median pairing; a missing key means fully auto
var transition_median_pairs: Dictionary[int, Array] = {}
# @AI:VAR per junction crosswalk switch: frozen copy of RoadGraph.junction_crosswalks
# @AI:SCHEMA junction_crosswalks: key:int -> bool; key = -(jid+1) when grouped, node id otherwise
var junction_crosswalks: Dictionary[int, bool] = {}
# @AI:VAR per junction traffic light switch: same key convention as junction_crosswalks
# @AI:SCHEMA junction_lights: key:int -> bool; a missing key means auto (degree > 2)
var junction_lights: Dictionary[int, bool] = {}
# @AI:VAR per node sidewalk prop overrides: frozen copies, never shared with RoadGraph
var node_props: Dictionary[int, SidewalkPropSettings] = {}

# @AI:VAR per node junction design: guide lines, channelization and wait areas of one node
# @AI:SCHEMA node_designs: nid:int -> JunctionDesign ; a missing key draws the plain junction
var node_designs: Dictionary[int, JunctionDesign] = {}

# @AI:VAR frozen junction groups, sorted by group id: one shared centre over several arm nodes
var junctions: Array[JunctionGroup] = []

# @AI:VAR [next_node, next_edge, next_custom, next_junction]: restored ids never collide with saved ones
var counters: PackedInt32Array = PackedInt32Array([1, 1, 1, 1])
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
	state.clearance_target = graph.clearance_target
	state.custom_markings = GraphSerializer.custom_from(graph.custom_markings)
	state.transition_markings = GraphSerializer.seam_copy(graph.transition_markings)
	state.transition_colors = GraphSerializer.seam_copy(graph.transition_colors)
	state.transition_patterns = GraphSerializer.seam_copy(graph.transition_patterns)
	state.transition_medians = GraphSerializer.flag_copy(graph.transition_medians)
	state.transition_median_pairs = GraphSerializer.link_copy(graph.transition_median_pairs)
	state.junction_crosswalks = GraphSerializer.flag_copy(graph.junction_crosswalks)
	state.junction_lights = GraphSerializer.flag_copy(graph.junction_lights)
	state.node_props = _copy_prop_map(graph.node_prop_overrides, graph.nodes)
	state.node_designs = _copy_design_map(graph.node_designs, graph.nodes)
	state.junctions = _copy_junctions(graph.junctions)
	state.counters = graph.id_counters()
	state.last_curve_edge = graph.last_curve_edge
	return state


# @AI:FN <=SessionSnapshot.apply_to ; installs fresh edge copies, then one rebuild
func apply_to(graph: RoadGraph, migrate_legacy := true) -> void:
	if graph == null:
		return
	_install_into(graph)
	graph.restore_ids(counters)
	if migrate_legacy and junctions.is_empty() and JunctionConfig.migration_enabled:
		graph.migrate_legacy_junctions()
	graph.reset_spatial_index()
	# @AI:WHY reset: a load replaces every object, an old delete record must not evict a restored id
	graph.clear_deleted_queue()
	graph.rebuild()


# @AI:BLOCK tags=diff,incremental,undo.scope
# @AI:FN <=undo_history.gd:_jump,_after_jump,rollback ; incremental install: only the changed ids are marked dirty
# @AI:WHY scoped: undo/redo used to mark_all and rebuild every edge, node and panel of the network
# @AI:INVARIANT the delete queue is kept: removed ids must reach the mesh cache eviction, a restored id is skipped
func apply_diff_to(graph: RoadGraph, migrate_legacy := false) -> void:
	if graph == null:
		return
	var scope := _diff_scope(graph)
	if bool(scope["all"]) or (migrate_legacy and junctions.is_empty() and JunctionConfig.migration_enabled):
		apply_to(graph, migrate_legacy)
		return
	_install_into(graph)
	graph.restore_ids(counters, false)
	graph.reset_spatial_index()
	graph.commit_diff(scope)


# @AI:FN <=apply_to, apply_diff_to ; copies the snapshot payload into the live graph
# @AI:INVARIANT ids are written as is; counters and the dirty commit stay with the caller
func _install_into(graph: RoadGraph) -> void:
	graph.nodes.clear()
	graph.edges.clear()
	graph.node_heights.clear()
	for nid in nodes:
		graph.nodes[int(nid)] = nodes[nid]
	# @AI:WHY copy in again: a second apply must not hand the graph the snapshot's own objects
	for eid in edges:
		graph.edges[int(eid)] = edges[eid].copy()
	graph.node_heights = node_heights.duplicate()
	graph.clearance_target = clearance_target
	graph.custom_markings.clear()
	for link in custom_markings:
		graph.custom_markings.append(link.duplicate(true))
	graph.transition_markings = GraphSerializer.seam_copy(transition_markings)
	graph.transition_colors = GraphSerializer.seam_copy(transition_colors)
	graph.transition_patterns = GraphSerializer.seam_copy(transition_patterns)
	graph.transition_medians = GraphSerializer.flag_copy(transition_medians)
	graph.transition_median_pairs = GraphSerializer.link_copy(transition_median_pairs)
	graph.junction_crosswalks = GraphSerializer.flag_copy(junction_crosswalks)
	graph.junction_lights = GraphSerializer.flag_copy(junction_lights)
	graph.node_prop_overrides = _copy_prop_map(node_props, graph.nodes)
	graph.node_designs = _copy_design_map(node_designs, graph.nodes)
	graph.last_curve_edge = last_curve_edge
	_install_junctions(graph)


# @AI:FN <=apply_diff_to ; compares the live graph against this snapshot, returns the dirty scope
# @AI:SCHEMA scope: all:bool ; structural:bool ; custom:bool ; deleted_edges:PackedInt32Array ; deleted_nodes:PackedInt32Array ; seed_nodes:PackedInt32Array ; seed_edges:PackedInt32Array ; face_nodes:PackedInt32Array ; paint_edges:PackedInt32Array ; decal_edges:PackedInt32Array ; node_marks:PackedInt32Array ; switch_keys:PackedInt32Array
# @AI:WHY field classes: paint-only rows mark the marking layers, decal-only arrows mark the stickers, anything else rebuilds the edge
# @AI:HAZARD a wide diff falls back to all: a missing mark would leave stale geometry on screen
func _diff_scope(graph: RoadGraph) -> Dictionary:
	var structural := false
	var custom := false
	var deleted_edges: Dictionary[int, bool] = {}
	var deleted_nodes: Dictionary[int, bool] = {}
	var seed_nodes: Dictionary[int, bool] = {}
	var seed_edges: Dictionary[int, bool] = {}
	var face_nodes: Dictionary[int, bool] = {}
	var paint_edges: Dictionary[int, bool] = {}
	var decal_edges: Dictionary[int, bool] = {}
	var node_marks: Dictionary[int, bool] = {}
	var switch_keys: Dictionary[int, bool] = {}
	for nid in graph.nodes:
		if not nodes.has(nid):
			deleted_nodes[nid] = true
			structural = true
	for nid in nodes:
		var live_pos: Variant = graph.nodes.get(nid)
		if live_pos == null:
			seed_nodes[nid] = true
			structural = true
			continue
		if live_pos != nodes[nid] or graph.get_node_height(nid) != float(node_heights.get(nid, 0.0)):
			seed_nodes[nid] = true
	for eid in graph.edges:
		if edges.has(eid):
			continue
		deleted_edges[eid] = true
		structural = true
		var dead: RoadEdge = graph.edges[eid]
		seed_nodes[dead.a] = true
		seed_nodes[dead.b] = true
	for eid in edges:
		var target: RoadEdge = edges[eid]
		var live: RoadEdge = graph.edges.get(eid)
		if live == null:
			seed_edges[eid] = true
			seed_nodes[target.a] = true
			seed_nodes[target.b] = true
			structural = true
			continue
		if same_edge(live, target):
			continue
		if same_edge_paint(live, target):
			paint_edges[eid] = true
		elif same_edge_decal(live, target):
			decal_edges[eid] = true
		else:
			seed_edges[eid] = true
			if live.a != target.a or live.b != target.b:
				seed_nodes[live.a] = true
				seed_nodes[live.b] = true
				seed_nodes[target.a] = true
				seed_nodes[target.b] = true
	var target_groups: Dictionary[int, JunctionGroup] = {}
	for group in junctions:
		if group != null:
			target_groups[group.id] = group
	for jid in graph.junctions:
		var old_group: JunctionGroup = graph.junctions[jid]
		if old_group == null:
			continue
		var new_group: JunctionGroup = target_groups.get(jid)
		if new_group == null:
			structural = true
			for member in old_group.members:
				seed_nodes[member] = true
			continue
		if old_group.to_row() != new_group.to_row():
			structural = true
			for member in old_group.members:
				seed_nodes[member] = true
			for member in new_group.members:
				seed_nodes[member] = true
	for jid in target_groups:
		if graph.junctions.has(jid):
			continue
		structural = true
		for member in target_groups[jid].members:
			seed_nodes[member] = true
	var design_keys: Dictionary[int, bool] = {}
	for nid in graph.node_designs:
		design_keys[nid] = true
	for nid in node_designs:
		design_keys[nid] = true
	var target_designs := _copy_design_map(node_designs, nodes)
	for nid in design_keys:
		if not same_design(graph.node_designs.get(nid), target_designs.get(nid)):
			node_marks[nid] = true
	var prop_keys: Dictionary[int, bool] = {}
	for nid in graph.node_prop_overrides:
		prop_keys[nid] = true
	for nid in node_props:
		prop_keys[nid] = true
	var target_props := _copy_prop_map(node_props, nodes)
	for nid in prop_keys:
		if not same_props(graph.node_prop_overrides.get(nid), target_props.get(nid)):
			node_marks[nid] = true
	_diff_map(graph.transition_markings, transition_markings, face_nodes)
	_diff_map(graph.transition_colors, transition_colors, face_nodes)
	_diff_map(graph.transition_patterns, transition_patterns, face_nodes)
	_diff_map(graph.transition_medians, transition_medians, face_nodes)
	_diff_map(graph.transition_median_pairs, transition_median_pairs, face_nodes)
	_diff_map(graph.junction_crosswalks, junction_crosswalks, switch_keys)
	_diff_map(graph.junction_lights, junction_lights, switch_keys)
	if custom_markings.size() != graph.custom_markings.size():
		custom = true
	else:
		for i in custom_markings.size():
			if custom_markings[i] != graph.custom_markings[i]:
				custom = true
				break
	var edge_count := deleted_edges.size() + seed_edges.size() + paint_edges.size() + decal_edges.size()
	var node_count := deleted_nodes.size() + seed_nodes.size() + face_nodes.size() + node_marks.size()
	var all := edge_count > DIFF_EDGE_LIMIT or node_count > DIFF_NODE_LIMIT
	return {
		"all": all,
		"structural": structural,
		"custom": custom,
		"deleted_edges": _packed_keys(deleted_edges),
		"deleted_nodes": _packed_keys(deleted_nodes),
		"seed_nodes": _packed_keys(seed_nodes),
		"seed_edges": _packed_keys(seed_edges),
		"face_nodes": _packed_keys(face_nodes),
		"paint_edges": _packed_keys(paint_edges),
		"decal_edges": _packed_keys(decal_edges),
		"node_marks": _packed_keys(node_marks),
		"switch_keys": _packed_keys(switch_keys),
	}


# @AI:FN <=_diff_scope ; record every key whose stored value differs on either side
static func _diff_map(live: Dictionary, target: Dictionary, dirty: Dictionary[int, bool]) -> void:
	for nid in live:
		if not target.has(nid) or live[nid] != target[nid]:
			dirty[int(nid)] = true
	for nid in target:
		if not live.has(nid) or live[nid] != target[nid]:
			dirty[int(nid)] = true


# @AI:FN <=_diff_scope ; set keys -> packed id list
static func _packed_keys(source: Dictionary) -> PackedInt32Array:
	var result := PackedInt32Array()
	for key in source:
		result.append(int(key))
	return result


# @AI:FN <=apply_to ; writes the saved groups and their node map back, ids untouched
# @AI:WHY migration lives here: from_dict is static and has no graph to split the old nodes on
# @AI:SYNC road_graph.gd:_validate_junctions ; rebuild repairs a member list that outlived its nodes
func _install_junctions(graph: RoadGraph) -> void:
	graph.junctions.clear()
	graph.node_junction.clear()
	for group in junctions:
		if group == null:
			continue
		var install := group.copy()
		graph.junctions[install.id] = install
		for nid in install.members:
			graph.node_junction[nid] = install.id


# @AI:FN <=SaveSlot.read ; true when the snapshot carries at least one node
func has_content() -> bool:
	return not nodes.is_empty()


# @AI:BLOCK tags=serialize,pairs,storage
# @AI:FN <=SessionSnapshot.to_dict ; every map becomes array pairs so ConfigFile round-trips
func to_dict() -> Dictionary:
	var node_rows: Array[Array] = []
	for nid in nodes:
		node_rows.append([int(nid), nodes[nid]])
	var edge_rows: Array[Array] = []
	for eid in edges:
		edge_rows.append([int(eid), edges[eid].to_dict()])
	return {
		"nodes": node_rows,
		"edges": edge_rows,
		"heights": _height_rows(node_heights),
		"clearance_target": clearance_target,
		"custom": GraphSerializer.custom_rows(custom_markings),
		"transitions": GraphSerializer.seam_rows(transition_markings),
		"transition_colors": GraphSerializer.seam_rows(transition_colors),
		"transition_patterns": GraphSerializer.seam_rows(transition_patterns),
		"transition_medians": GraphSerializer.flag_rows(transition_medians),
		"transition_median_pairs": GraphSerializer.link_rows(transition_median_pairs),
		"junction_crosswalks": GraphSerializer.flag_rows(junction_crosswalks),
		"junction_lights": GraphSerializer.flag_rows(junction_lights),
		"node_props": _prop_rows(node_props),
		"node_designs": _design_rows(node_designs),
		"junctions": _junction_rows(junctions),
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
	var target: Variant = data.get("clearance_target")
	if (target is float or target is int) and is_finite(float(target)):
		state.clearance_target = clampf(float(target), 0.1, RoadGraph.HEIGHT_MAX)
	state.custom_markings = GraphSerializer.custom_from(data.get("custom", []))
	state.transition_markings = GraphSerializer.seam_from(data.get("transitions", []))
	state.transition_colors = GraphSerializer.seam_from(data.get("transition_colors", []))
	state.transition_patterns = GraphSerializer.seam_from(data.get("transition_patterns", []))
	# @AI:WHY absent field: an old save file keeps every transition median off
	state.transition_medians = GraphSerializer.flag_from(data.get("transition_medians", []))
	state.transition_median_pairs = GraphSerializer.link_from(data.get("transition_median_pairs", []))
	# @AI:WHY no node check: a stale junction key is harmless, the getter falls back to auto
	state.junction_crosswalks = GraphSerializer.flag_from(data.get("junction_crosswalks", []))
	state.junction_lights = GraphSerializer.flag_from(data.get("junction_lights", []))
	# @AI:WHY absent field: an old save file simply has no node override
	state.node_props = _prop_from(data.get("node_props", []))
	# @AI:WHY absent field: an old save file predates grouped junctions, apply_to migrates it
	state.junctions = _junction_from(data.get("junctions", []), state.nodes)
	state.node_designs = state._design_from(data.get("node_designs", []))
	state.counters = _read_counters(data.get("counters", PackedInt32Array()))
	state.last_curve_edge = int(data.get("last_curve", -1))
	return state


# @AI:FN <=to_dict ; nid -> [nid, elev] pairs so ConfigFile round-trips
static func _height_rows(source: Dictionary[int, float]) -> Array[Array]:
	var rows: Array[Array] = []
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
static func _prop_rows(source: Dictionary[int, SidewalkPropSettings]) -> Array[Array]:
	var rows: Array[Array] = []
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


# @AI:BLOCK tags=junction.design,guide.line,channelization,wait.area,serialize
# @AI:FN <=capture, apply_to ; deep copies keyed by node id, designs of missing nodes dropped
# @AI:INVARIANT runtime values are JunctionDesign, string keys exist only in to_dict
static func _copy_design_map(source: Dictionary[int, JunctionDesign], alive: Dictionary[int, Vector3]) -> Dictionary[int, JunctionDesign]:
	var result: Dictionary[int, JunctionDesign] = {}
	for nid in source:
		if not alive.has(nid):
			continue
		var row: JunctionDesign = source[nid]
		if row == null:
			continue
		result[int(nid)] = row.copy()
	return result


# @AI:FN <=to_dict ; nid -> [nid, design dictionary] pairs so ConfigFile round-trips
# @AI:SCHEMA design: {channelization, wait_areas, guide_overrides, signal_plan}
static func _design_rows(source: Dictionary[int, JunctionDesign]) -> Array[Array]:
	var rows: Array[Array] = []
	for nid in source:
		var design: JunctionDesign = source[nid]
		if design == null:
			continue
		rows.append([int(nid), _design_to_dict(design)])
	return rows


# @AI:FN <=_design_rows ; every field written, per-arm rows become fixed-shape arrays
# @AI:SCHEMA channelization: [[eid, enabled, lane_width, taper, island_width], ...]
# @AI:SCHEMA wait_areas: [[eid, slot, kind, length, [] or [x1, y1, x2, y2]], ...]
# @AI:SCHEMA guide_overrides: [[in_edge, in_lane, out_edge, out_lane], ...]
static func _design_to_dict(design: JunctionDesign) -> Dictionary:
	var channel_rows: Array[Array] = []
	for eid in design.channelization:
		var channel: Vector4 = design.channelization[eid]
		channel_rows.append([int(eid), channel.x > 0.5, channel.y, channel.z, channel.w])
	var wait_rows: Array[Array] = []
	for key in design.wait_areas:
		var wait: Vector2 = design.wait_areas[key]
		var pair := design.controls_for(key.x, key.y)
		var controls := [pair[0].x, pair[0].y, pair[1].x, pair[1].y] if pair.size() == 2 else []
		wait_rows.append([key.x, key.y, int(wait.x), wait.y, controls])
	var override_rows: Array[Array] = []
	for row in design.guide_overrides:
		override_rows.append([row.x, row.y, row.z, row.w])
	return {
		"channelization": channel_rows,
		"wait_areas": wait_rows,
		"signal_plan": design.signal_plan.to_dict() if design.signal_plan != null else {},
		"guide_overrides": override_rows,
	}


# @AI:FN <=from_dict ; malformed rows and orphan nodes skipped, missing fields fall back
func _design_from(raw: Variant) -> Dictionary[int, JunctionDesign]:
	var result: Dictionary[int, JunctionDesign] = {}
	if not raw is Array:
		return result
	for row in raw:
		if not row is Array or row.size() != 2 or not row[1] is Dictionary:
			continue
		var nid := int(row[0])
		if not nodes.has(nid):
			continue
		result[nid] = _design_decode(nid, row[1])
	return result


# @AI:FN <=_design_from ; rebuilds through the model setters so every value is clamped
func _design_decode(nid: int, data: Dictionary) -> JunctionDesign:
	var design := JunctionDesign.new()
	var plan_data: Variant = data.get("signal_plan", {})
	if plan_data is Dictionary and not plan_data.is_empty():
		var plan := SignalPlan.from_dict(nid, plan_data)
		if plan.validation_error().is_empty():
			design.signal_plan = plan
	var channel: Variant = data.get("channelization", [])
	if channel is Array:
		for row in channel:
			if not row is Array or row.size() != 5:
				continue
			design.set_channelization(int(row[0]), bool(row[1]), float(row[2]), float(row[3]), float(row[4]))
	var waits: Variant = data.get("wait_areas", [])
	if waits is Array:
		for row in waits:
			if not row is Array or row.size() not in [4, 5]:
				continue
			var eid := int(row[0])
			if not edges.has(eid):
				continue
			if row.size() == 4:
				_migrate_arm_wait(nid, design, eid, int(row[1]), float(row[2]))
			elif int(row[1]) < edges[eid].lane_group.lane_count():
				var slot := int(row[1])
				design.set_wait_area(eid, slot, int(row[2]), float(row[3]))
				# 旧版第 5 项是标量弯度，不能恢复为唯一的两点，沿用默认车流轨迹。
				var coords: Variant = row[4]
				if coords is Array and coords.size() == 4 and coords.all(func(value): return value is int or value is float):
					design.set_wait_controls(eid, slot, PackedVector2Array([
						Vector2(coords[0], coords[1]), Vector2(coords[2], coords[3])]))
	var overrides: Variant = data.get("guide_overrides", [])
	if overrides is Array:
		for row in overrides:
			if not row is Array or row.size() != 4:
				continue
			design.add_guide_override(int(row[0]), int(row[1]), int(row[2]), int(row[3]))
	return design


# Legacy rows painted the entire approach (or the leftmost two lanes).
func _migrate_arm_wait(nid: int, design: JunctionDesign, eid: int, kind: int, length: float) -> void:
	if kind == JunctionDesign.WaitKind.NONE:
		return
	var edge := edges[eid]
	var at_a := edge.a == nid
	if not at_a and edge.b != nid:
		var found := false
		for group in junctions:
			if group.rep == nid and (group.members.has(edge.a) or group.members.has(edge.b)):
				at_a = group.members.has(edge.a)
				found = true
				break
		if not found:
			return
	var lanes := edge.lane_group.lanes
	var added := 0
	for i in lanes.size():
		var slot := lanes.size() - 1 - i if at_a else i
		if Lane.is_median(lanes[slot].kind) or lanes[slot].forward != at_a:
			continue
		design.set_wait_area(eid, slot, kind, length)
		added += 1
		if kind == JunctionDesign.WaitKind.LEFT and added == 2:
			break


# @AI:BLOCK tags=junction.group,group.save,migration
# @AI:FN <=capture ; deep copies sorted by group id, so a round trip never reorders
static func _copy_junctions(source: Dictionary[int, JunctionGroup]) -> Array[JunctionGroup]:
	var result: Array[JunctionGroup] = []
	for jid in source:
		var group: JunctionGroup = source[jid]
		if group == null:
			continue
		result.append(group.copy())
	result.sort_custom(_by_junction_id)
	return result


# @AI:FN <=to_dict ; [jid, rep, kind, [members...], legacy, merged, [panel...], ramp] rows that ConfigFile can hold
static func _junction_rows(source: Array[JunctionGroup]) -> Array[Array]:
	var rows: Array[Array] = []
	for group in source:
		if group == null:
			continue
		rows.append(group.to_row())
	return rows


# @AI:FN <=from_dict ; drops a group with a missing node, a stale rep or a node owned twice
static func _junction_from(raw: Variant, alive: Dictionary[int, Vector3]) -> Array[JunctionGroup]:
	var result: Array[JunctionGroup] = []
	if not raw is Array:
		return result
	var owned: Dictionary[int, bool] = {}
	for row in raw:
		var group := JunctionGroup.from_row(row)
		if group == null:
			continue
		var valid := group.members.has(group.rep)
		for nid in group.members:
			if not alive.has(nid) or owned.has(nid):
				valid = false
				break
		if not valid:
			continue
		for nid in group.members:
			owned[nid] = true
		result.append(group)
	result.sort_custom(_by_junction_id)
	return result


# @AI:FN <=_copy_junctions, _junction_from ; deterministic order, oldest group id first
static func _by_junction_id(a: JunctionGroup, b: JunctionGroup) -> bool:
	return a.id < b.id


# @AI:FN <=from_dict ; always four entries, floors at 1, a 3 entry legacy save keeps the junction floor
static func _read_counters(raw: Variant) -> PackedInt32Array:
	var result: PackedInt32Array = PackedInt32Array([1, 1, 1, 1])
	if not (raw is PackedInt32Array or raw is Array):
		return result
	var rows: Array = Array(raw) if raw is PackedInt32Array else raw
	for i in mini(rows.size(), 4):
		result[i] = maxi(int(rows[i]), 1)
	return result


# @AI:BLOCK tags=compare,diff,edge.fields
# @AI:FN <=_diff_scope, undo_history.gd:_same_edge ; field compare equals to_dict() != to_dict() without building the record
# @AI:INVARIANT every key RoadEdge.to_dict writes is compared here
static func same_edge(a: RoadEdge, b: RoadEdge) -> bool:
	return _same_edge_fields(a, b, true, true)


# @AI:FN <=_diff_scope ; true when only the marking form, colour or pattern rows differ
static func same_edge_paint(a: RoadEdge, b: RoadEdge) -> bool:
	return _same_edge_fields(a, b, false, true)


# @AI:FN <=_diff_scope ; true when only the lane arrow or arrow size differs
static func same_edge_decal(a: RoadEdge, b: RoadEdge) -> bool:
	return _same_edge_fields(a, b, true, false)


# @AI:FN <=same_edge, same_edge_paint, same_edge_decal ; shared field walk with optional marking and arrow groups
static func _same_edge_fields(a: RoadEdge, b: RoadEdge, compare_markings: bool, compare_arrows: bool) -> bool:
	if a.a != b.a or a.b != b.b or a.kind != b.kind:
		return false
	if a.width != b.width or a.sidewalk_left != b.sidewalk_left or a.sidewalk_right != b.sidewalk_right or a.stop_solid != b.stop_solid:
		return false
	if not _same_lane_group(a.lane_group, b.lane_group, compare_arrows):
		return false
	if a.ctrl_a != b.ctrl_a or a.ctrl_b != b.ctrl_b or a.manual_curve != b.manual_curve:
		return false
	if a.tangent_start != b.tangent_start or a.tangent_end != b.tangent_end:
		return false
	if a.offset_a != b.offset_a or a.offset_b != b.offset_b or a.slide_a != b.slide_a or a.slide_b != b.slide_b:
		return false
	if a.crosswalk_length_a != b.crosswalk_length_a or a.crosswalk_length_b != b.crosswalk_length_b:
		return false
	if a.vertical_curve_a != b.vertical_curve_a or a.vertical_curve_b != b.vertical_curve_b:
		return false
	if a.bridge_piers != b.bridge_piers:
		return false
	if a.bike_setback_left != b.bike_setback_left or a.bike_setback_right != b.bike_setback_right:
		return false
	if compare_markings:
		if not _same_sparse(a.marking_forms, b.marking_forms):
			return false
		if not _same_sparse(a.marking_colors, b.marking_colors):
			return false
		if not _same_sparse(a.marking_patterns, b.marking_patterns):
			return false
	# @AI:WHY optional props key: absent on both is equal, present on one side only is a change
	if a.prop_override == null or b.prop_override == null:
		return a.prop_override == b.prop_override
	return a.prop_override.to_dict() == b.prop_override.to_dict()


# @AI:FN <=_same_edge_fields ; equals LaneGroup.to_dict() compare without building lane rows
static func _same_lane_group(a: LaneGroup, b: LaneGroup, compare_arrows: bool) -> bool:
	if a.offset != b.offset or a.speed_limits != b.speed_limits:
		return false
	if a.lanes.size() != b.lanes.size():
		return false
	for i in a.lanes.size():
		var left := a.lanes[i]
		var right := b.lanes[i]
		if left.width != right.width or left.kind != right.kind or left.forward != right.forward:
			return false
		if left.setback != right.setback:
			return false
		if compare_arrows and (left.arrow != right.arrow or left.arrow_size != right.arrow_size):
			return false
	return true


# @AI:FN <=_same_edge_fields ; flat-pair equality: same iteration order and same values
# @AI:WHY order matters: RoadEdge._flat_pairs writes in dictionary order, an erase+re-add reorders the row
static func _same_sparse(a: Dictionary[int, int], b: Dictionary[int, int]) -> bool:
	if a.size() != b.size():
		return false
	if a.is_empty():
		return true
	var left_keys := a.keys()
	if left_keys != b.keys():
		return false
	for slot in left_keys:
		if a[slot] != b[slot]:
			return false
	return true


# @AI:FN <=_diff_scope, undo_history.gd:_same_state ; null on both is equal, field walk otherwise
static func same_design(a: JunctionDesign, b: JunctionDesign) -> bool:
	if a == null or b == null:
		return a == b
	if a.channelization != b.channelization:
		return false
	if a.wait_areas != b.wait_areas or a.wait_controls != b.wait_controls:
		return false
	var left_plan := a.signal_plan
	var right_plan := b.signal_plan
	if left_plan == null or right_plan == null:
		if left_plan != right_plan:
			return false
	elif left_plan.to_dict() != right_plan.to_dict():
		return false
	return a.guide_overrides == b.guide_overrides


# @AI:FN <=_diff_scope, undo_history.gd:_same_state ; null on both is equal, settings walk otherwise
static func same_props(a: SidewalkPropSettings, b: SidewalkPropSettings) -> bool:
	if a == null or b == null:
		return a == b
	return a.to_dict() == b.to_dict()
