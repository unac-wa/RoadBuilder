class_name LaneGraphBuild

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim_lane_graph_build|deps=lane_graph.gd,lane_graph_fill.gd,lane_graph_source.gd,lane_group.gd,curve_sample.gd|callers=lane_graph.gd|risk=3
#@ai:tags=sim,lane,graph,build,incremental,dirty.edge,dirty.node,can.patch,version,allocate,turn.cap,port.key,junction.rep,key.index
# @AI:IMPL all static: the first parameter table holds the LaneGraph rows this step reads and writes
# @AI:IMPL hard pass over the source graph: curves, column sizes, port buckets, then the routing rank
# @AI:WHY static: the build needs no inheritance, only the table the caller hands in
# @AI:INVARIANT no static state here: the version serial stays on LaneGraph.next_serial()
# @AI:CONSTRAINT a static function never reaches an implicit instance: every table access goes through the table parameter


# @AI:FN <=lane_graph.gd:build ; compile the road graph
# @AI:IMPL prev is patched in place when the dirty set is small, else a fresh table is returned
# @AI:WHY prev: the incremental path needs the previous rows, and the same object keeps the view caches
# @AI:WHY structural first: a topology delta must not run through the plain patch, its guard rejects a count change
static func build(graph, curve_of: Callable, dirty: Dictionary = {}, prev: LaneGraph = null) -> LaneGraph:
	if graph == null:
		return LaneGraph.new()
	if prev != null and not bool(dirty.get("all", false)):
		if bool(dirty.get("structural", false)):
			var delta := _structural_delta(graph, prev)
			var removed: PackedInt32Array = delta["removed"]
			var added: PackedInt32Array = delta["added"]
			if not removed.is_empty() or not added.is_empty():
				if can_patch_structural(graph, dirty, prev, delta) and apply_structural_patch(prev, graph, curve_of, dirty, delta):
					return prev
				return full(graph, curve_of)
		if can_patch(graph, dirty, prev) and apply_patch(prev, graph, curve_of, dirty):
			return prev
	return full(graph, curve_of)


# @AI:FN <=build ; the reference pipeline: every edge, every node, every lane
static func full(graph, curve_of: Callable) -> LaneGraph:
	var table := LaneGraph.new()
	var curves := _sample_curves(graph, curve_of)
	_allocate(table, graph)
	LaneGraphFill._ports(table, graph, curves)
	LaneGraphFill._fill_lanes(table, graph, curves)
	for key in table.ports:
		LaneGraphSource.refresh_ramp(table, graph, curve_of, key)
	LaneGraphFill._link_next(table, graph)
	LaneGraphFill._link_gaps(table)
	_compute_turn_caps(table)
	_snapshot(table, graph)
	table.version = LaneGraph.next_serial()
	return table


# @AI:FN <=full ; one curve sample per edge, edges without geometry are dropped
static func _sample_curves(graph, curve_of: Callable) -> Dictionary:
	var curves := {}
	for edge_id in graph.edges:
		if LaneGraphSource._is_sidewalk(graph.edges[edge_id]):
			continue
		var curve: CurveSample = curve_of.call(int(edge_id))
		if curve == null or curve.total <= 0.0:
			continue
		curves[int(edge_id)] = curve
	return curves


# @AI:BLOCK tags=incremental,dirty.edge,dirty.node,can.patch ; patch the previous table instead of a full pass
# @AI:FN <=build ; true when the dirty set can be patched without risking a stale row
# @AI:WHY can_patch first: correctness beats speed, any doubt falls back to the full pipeline
static func can_patch(graph, dirty: Dictionary, prev: LaneGraph) -> bool:
	if prev == null or prev.total_lanes <= 0 or dirty.is_empty():
		return false
	if bool(dirty.get("all", false)):
		return false
	var edges: PackedInt32Array = dirty.get("edges", PackedInt32Array())
	var nodes: PackedInt32Array = dirty.get("nodes", PackedInt32Array())
	if edges.is_empty() and nodes.is_empty():
		return false
	var edge_total: int = graph.edges.size()
	if edge_total != prev._edge_count:
		return false
	var node_count := LaneGraphSource._node_count_of(graph)
	if node_count >= 0 and prev._node_count >= 0 and node_count != prev._node_count:
		return false
	if edges.size() * LaneGraph.DIRTY_SHARE > edge_total:
		return false
	for edge_id in edges:
		if not graph.edges.has(edge_id):
			return false
		if not prev.edge_nodes.has(edge_id):
			return false
		if edge_id > prev._max_edge:
			return false
		# @AI:WHY the exact slot list: a moved median keeps the count but swaps two rows
		if LaneGraphSource._drivable_slots(graph.edges[edge_id]) != prev.edge_slots.get(edge_id, PackedInt32Array()):
			return false
	return true


# @AI:FN <=build ; rebuild the rows of the dirty edges and of the lanes feeding their keys
# @AI:WHY false before any write: a degenerate fresh curve must not leave a half patched table
static func apply_patch(table: LaneGraph, graph, curve_of: Callable, dirty: Dictionary) -> bool:
	var patch: PackedInt32Array = dirty.get("edges", PackedInt32Array())
	var nodes: PackedInt32Array = dirty.get("nodes", PackedInt32Array())
	var curves := {}
	for edge_id in patch:
		var curve: CurveSample = curve_of.call(edge_id)
		if curve == null or curve.total <= 0.0:
			return false
		curves[edge_id] = curve
	# @AI:BLOCK tags=port.key,junction.rep ; every touched bucket, old key of a patched arm included
	var dirty_keys := {}
	for node in nodes:
		dirty_keys[LaneGraphSource._key_of(graph, node)] = true
		for edge_id in LaneGraphSource._incident_of(graph, node):
			_add_old_keys(table, dirty_keys, edge_id)
	for edge_id in patch:
		_add_old_keys(table, dirty_keys, edge_id)
	for edge_id: int in curves:
		var curve: CurveSample = curves[edge_id]
		var keys := LaneGraphSource._keys_of(graph, curve)
		table.node_pos[keys.x] = LaneGraphSource._key_pos(graph, keys.x, curve.p0)
		table.node_pos[keys.y] = LaneGraphSource._key_pos(graph, keys.y, curve.p3)
		table.edge_nodes[edge_id] = keys
		table.edge_len[edge_id] = curve.total
		dirty_keys[keys.x] = true
		dirty_keys[keys.y] = true
	for key: int in dirty_keys:
		if not _arms_covered(table, graph, curves, key):
			return false
	for key: int in dirty_keys:
		# @AI:WHY again: a moved member shifts the group centre without any curve patch
		var old_pos: Vector3 = table.node_pos.get(key, Vector3.ZERO)
		table.node_pos[key] = LaneGraphSource._key_pos(graph, key, old_pos)
		_rebuild_node(table, graph, curves, key)
	for edge_id: int in curves:
		LaneGraphFill._fill_edge(table, graph, curves[edge_id], edge_id)
	var refresh := _refresh_set(table, curves, dirty_keys)
	_reset_rows(table, graph, curves, refresh)
	for key: int in dirty_keys:
		LaneGraphSource.refresh_ramp(table, graph, curve_of, key)
	for lane_id in refresh:
		LaneGraphFill._link_next_lane(table, graph, lane_id)
	for lane_id in refresh:
		LaneGraphFill._link_gap_lane(table, lane_id)
	for lane_id in refresh:
		_turn_cap_lane(table, lane_id)
	table.dirty_edges = _dirty_reach(table, curves, dirty_keys)
	table.dirty_keys = _key_list(dirty_keys)
	_snapshot(table, graph)
	table.version = LaneGraph.next_serial()
	return true


# @AI:FN <=apply_patch ; lanes whose row depends on the patch: the dirty edges and every lane of a dirty key arm
# @AI:WHY no exit filter: a stored exit_node may still hold the old physical id after a key change
static func _refresh_set(table: LaneGraph, curves: Dictionary, dirty_keys: Dictionary) -> PackedInt32Array:
	var refresh := PackedInt32Array()
	var seen := {}
	for edge_id: int in curves:
		for slot in table.edge_slots[edge_id]:
			var lane_id := LaneGraph.encode(edge_id, slot)
			seen[lane_id] = true
			refresh.append(lane_id)
	for key: int in dirty_keys:
		for edge_id in table.port_edges.get(key, PackedInt32Array()):
			for slot in table.edge_slots.get(edge_id, PackedInt32Array()):
				var lane_id := LaneGraph.encode(edge_id, slot)
				if seen.has(lane_id):
					continue
				seen[lane_id] = true
				refresh.append(lane_id)
	return refresh


# @AI:FN <=apply_patch ; strip the old junction gap and the old routing, so the three passes can refill them
# @AI:WHY key rewrite: entry/exit are port keys, a group join moves both without touching the geometry
# @AI:WHY base length: the row outside a dirty edge is unchanged, only its gap must be re-measured
static func _reset_rows(table: LaneGraph, graph, curves: Dictionary, refresh: PackedInt32Array) -> void:
	for lane_id in refresh:
		var edge_id: int = table.edge_id_of[lane_id]
		var ends: Vector2i = table.edge_nodes.get(edge_id, Vector2i(-1, -1))
		if ends.x < 0:
			continue
		table.entry_node[lane_id] = ends.y if table.forward[lane_id] == 1 else ends.x
		table.exit_node[lane_id] = ends.x if table.forward[lane_id] == 1 else ends.y
		table.arm_index[lane_id] = table._arm_of(table.exit_node[lane_id], edge_id)
		if not curves.has(edge_id):
			var edge = graph.edges.get(edge_id)
			if edge == null:
				continue
			var base := maxf(table.length[lane_id] - table.next_gap[lane_id], LaneGraph.MIN_LANE_LEN)
			table.length[lane_id] = base
			table.next_gap[lane_id] = 0.0
			LaneGraphFill._write_stop_line(table, edge, edge.lane_group.lanes[table.slot_of[lane_id]], lane_id, base, LaneGraphFill._stop_solid_of(edge))
		table.next_lane[lane_id] = -1
		table.manual[lane_id] = 0
		table.turn_cap[lane_id] = 0.0
		table.turn_side[lane_id] = 0


# @AI:FN <=apply_patch ; edge ids the view must forget: the patch plus every arm of a dirty key
static func _dirty_reach(table: LaneGraph, curves: Dictionary, dirty_keys: Dictionary) -> PackedInt32Array:
	var reach := PackedInt32Array()
	var seen := {}
	for edge_id: int in curves:
		seen[edge_id] = true
		reach.append(edge_id)
	for key: int in dirty_keys:
		for edge_id in table.port_edges.get(key, PackedInt32Array()):
			if seen.has(edge_id):
				continue
			seen[edge_id] = true
			reach.append(edge_id)
	return reach


# @AI:FN <=apply_patch, LaneGraphFill._links ; replace the port list and the routing rows of one port key
# @AI:WHY filter: a node that joins or leaves a group moves its arm to another key, the stale copy must go
# @AI:WHY cached dirs: a non dirty arm keeps its outward direction, so no curve resample is paid
static func _rebuild_node(table: LaneGraph, graph, curves: Dictionary, key: int) -> void:
	var old_ids: PackedInt32Array = table.ports.get(key, PackedInt32Array())
	var old_dirs: PackedVector3Array = table.port_dirs.get(key, PackedVector3Array())
	var ids := PackedInt32Array()
	var dirs := PackedVector3Array()
	for i in old_ids.size():
		var edge_id := old_ids[i]
		if not _arm_at(table, edge_id, key):
			continue
		if curves.has(edge_id):
			dirs.append(LaneGraphFill._outward_at_key(graph, curves[edge_id], graph.edges.get(edge_id), key))
		elif i < old_dirs.size():
			# @AI:WHY i not ids.size(): a dropped arm must not shift the cached dir of the next arm
			dirs.append(old_dirs[i])
		else:
			dirs.append(Vector3.ZERO)
		ids.append(edge_id)
	for edge_id: int in curves:
		if old_ids.has(edge_id) or not _arm_at(table, edge_id, key):
			continue
		ids.append(edge_id)
		dirs.append(LaneGraphFill._outward_at_key(graph, curves[edge_id], graph.edges.get(edge_id), key))
	if ids.is_empty():
		table.ports.erase(key)
		table.port_angles.erase(key)
		table.port_dirs.erase(key)
		table.port_edges.erase(key)
		LaneGraphFill._rebuild_node_links(table, key, old_ids)
		return
	table.port_edges[key] = ids.duplicate()
	var list: Array = []
	for i in ids.size():
		var port := LaneGraph.Port.new()
		port.edge = ids[i]
		port.dir = dirs[i]
		port.angle = atan2(dirs[i].z, dirs[i].x)
		list.append(port)
	list.sort_custom(LaneGraphFill._port_less)
	var port_ids := PackedInt32Array()
	var angles := PackedFloat32Array()
	var out_dirs := PackedVector3Array()
	for port in list:
		port_ids.append(port.edge)
		angles.append(port.angle)
		out_dirs.append(port.dir)
	table.ports[key] = port_ids
	table.port_angles[key] = angles
	table.port_dirs[key] = out_dirs
	LaneGraphFill._rebuild_node_links(table, key, old_ids)


# @AI:FN <=_rebuild_node ; true when the current port keys of this edge include key
static func _arm_at(table: LaneGraph, edge_id: int, key: int) -> bool:
	var ends: Vector2i = table.edge_nodes.get(edge_id, Vector2i(-1, -1))
	return ends.x == key or ends.y == key


# @AI:FN <=apply_patch ; add both stored port keys of one edge, so a bucket that lost this arm is visited
# @AI:WHY old keys: when a node joins a group its arm moves to the rep bucket, the old bucket keeps a copy
static func _add_old_keys(table: LaneGraph, dirty_keys: Dictionary, edge_id: int) -> void:
	var ends: Vector2i = table.edge_nodes.get(edge_id, Vector2i(-1, -1))
	if ends.x < 0:
		return
	dirty_keys[ends.x] = true
	dirty_keys[ends.y] = true


# @AI:FN <=apply_patch, apply_structural_patch ; true when every arm of a key is reachable from its old list or from the patch
# @AI:WHY net: a node that joins a group brings an arm no source here knows, so the full pass is safer
# @AI:WHY sidewalk skipped: full drops a sidewalk edge from the port buckets, so it is never a missing arm
# @AI:INVARIANT an edge with no curve row is ignored: it was never a port arm of any bucket
static func _arms_covered(table: LaneGraph, graph, curves: Dictionary, key: int) -> bool:
	for edge_id in LaneGraphSource._arms_of(graph, key):
		if table.edge_nodes.has(edge_id) or curves.has(edge_id) or _arm_at(table, edge_id, key):
			continue
		var edge = graph.edges.get(edge_id)
		if edge == null or LaneGraphSource._is_sidewalk(edge):
			continue
		return false
	return true


# @AI:FN <=full, apply_patch, apply_structural_patch ; remember the structure the next can_patch compares against
# @AI:WHY size check: the plain patch keeps the edge set, only a full pass or a structural patch rewrites the baseline
static func _snapshot(table: LaneGraph, graph) -> void:
	table._edge_count = graph.edges.size()
	table._node_count = LaneGraphSource._node_count_of(graph)
	if table._edge_ids.size() != table._edge_count:
		table._edge_ids = _edge_ids_of(graph)


# @AI:FN <=_snapshot, apply_structural_patch ; edge id set of the source graph, the structural diff baseline
static func _edge_ids_of(graph) -> Dictionary[int, bool]:
	var ids: Dictionary[int, bool] = {}
	for edge_id in graph.edges:
		ids[int(edge_id)] = true
	return ids


# @AI:FN <=full ; size every column once, so lookups never resize
static func _allocate(table: LaneGraph, graph) -> void:
	var max_edge := 0
	for edge_id in graph.edges:
		max_edge = maxi(max_edge, int(edge_id))
	table._max_edge = max_edge
	table.total_lanes = (max_edge << LaneGraph.SLOT_BITS) | LaneGraph.SLOT_MASK
	table.total_lanes += 1
	table.length.resize(table.total_lanes)
	table.trim_entry.resize(table.total_lanes)
	table.next_gap.resize(table.total_lanes)
	table.width.resize(table.total_lanes)
	table.center.resize(table.total_lanes)
	table.speed_limit.resize(table.total_lanes)
	table.forward.resize(table.total_lanes)
	table.edge_id_of.resize(table.total_lanes)
	table.slot_of.resize(table.total_lanes)
	table.next_lane.resize(table.total_lanes)
	table.manual.resize(table.total_lanes)
	table.left_lane.resize(table.total_lanes)
	table.right_lane.resize(table.total_lanes)
	table.cross_left.resize(table.total_lanes)
	table.cross_right.resize(table.total_lanes)
	table.entry_node.resize(table.total_lanes)
	table.exit_node.resize(table.total_lanes)
	table.stop_line.resize(table.total_lanes)
	table.solid_s.resize(table.total_lanes)
	table.arm_index.resize(table.total_lanes)
	table.turn_cap.resize(table.total_lanes)
	table.turn_side.resize(table.total_lanes)
	table._in_p.resize(table.total_lanes)
	table._out_p.resize(table.total_lanes)
	table._in_t.resize(table.total_lanes)
	table._out_t.resize(table.total_lanes)
	table.speed_limit.fill(LaneGraph.DEFAULT_SPEED)
	table.forward.fill(1)
	table.edge_id_of.fill(-1)
	table.slot_of.fill(-1)
	table.next_lane.fill(-1)
	table.left_lane.fill(-1)
	table.right_lane.fill(-1)
	table.entry_node.fill(-1)
	table.exit_node.fill(-1)
	table.stop_line.fill(LaneGraph.NO_STOP_LINE)
	table.solid_s.fill(LaneGraph.NO_SOLID)
	table.arm_index.fill(-1)


# @AI:FN <=full ; comfort speed ceiling of every lane, the turn this lane feeds
# @AI:WHY radius = gap / angle: a wide junction lets the same turn be taken faster
# @AI:WHY floor: a short junction gap must not drag the whole turn down to a crawl
static func _compute_turn_caps(table: LaneGraph) -> void:
	for lane_id in table.live_lanes:
		_turn_cap_lane(table, lane_id)


# @AI:FN <=_compute_turn_caps, apply_patch ; one row of turn_cap and turn_side
static func _turn_cap_lane(table: LaneGraph, lane_id: int) -> void:
	table.turn_cap[lane_id] = 0.0
	table.turn_side[lane_id] = 0
	var next := table.next_lane[lane_id]
	if next < 0:
		return
	table.turn_side[lane_id] = _side_of(table, table.exit_node[lane_id], table.edge_id_of[lane_id], table.edge_id_of[next])
	var dot := table.turn_dot(table.edge_id_of[lane_id], table.edge_id_of[next])
	if table.wait_paths.has(lane_id):
		table.turn_side[lane_id] = 1 if table.wait_paths[lane_id].kind == JunctionDesign.WaitKind.LEFT else 0
		dot = table._out_t[lane_id].dot(table._in_t[next])
	if dot >= LaneGraph.TURN_STRAIGHT_DOT:
		return
	var angle := acos(clampf(dot, -1.0, 1.0))
	var radius := maxf(table.next_gap[lane_id], LaneGraph.MIN_LANE_LEN) / maxf(angle, LaneGraph.MIN_LANE_LEN)
	var floor := maxf(table.speed_limit[lane_id] * LaneGraph.TURN_SPEED_SHARE, LaneGraph.TURN_MIN_SPEED)
	table.turn_cap[lane_id] = minf(table.speed_limit[lane_id], maxf(sqrt(LaneGraph.TURN_LAT_ACCEL * radius), floor))


# @AI:FN <=_turn_cap_lane ; signed side of the link, from the crossing of arm in and arm out
# @AI:WHY cross.y: with Y up, a negative Y component means the exit arm sits clockwise, i.e. right
static func _side_of(table: LaneGraph, key: int, from_edge: int, to_edge: int) -> int:
	var ids: PackedInt32Array = table.ports.get(key, PackedInt32Array())
	var dirs: PackedVector3Array = table.port_dirs.get(key, PackedVector3Array())
	if ids.is_empty() or dirs.size() != ids.size():
		return 0
	var i := ids.find(from_edge)
	var j := ids.find(to_edge)
	if i < 0 or j < 0:
		return 0
	var cross := (-dirs[i]).cross(dirs[j])
	if absf(cross.y) <= LaneGraph.TURN_SIDE_EPS:
		return 0
	return 1 if cross.y > 0.0 else -1


# @AI:BLOCK tags=structural.patch,add.edge,remove.edge,grow.table ; patch the previous table for an edge set change
# @AI:SCHEMA delta: removed:PackedInt32Array ; added:PackedInt32Array ; max_edge:int
# @AI:FN <=build, can_patch_structural, apply_structural_patch ; edge set difference against the last snapshot
# @AI:WHY _edge_ids: edge_nodes skips sidewalks and degenerate curves, so it cannot tell a new edge from an old skip
static func _structural_delta(graph, prev: LaneGraph) -> Dictionary:
	var removed := PackedInt32Array()
	for edge_id in prev._edge_ids:
		if not graph.edges.has(edge_id):
			removed.append(edge_id)
	var added := PackedInt32Array()
	var max_edge := 0
	for edge_id in graph.edges:
		var id := int(edge_id)
		max_edge = maxi(max_edge, id)
		if not prev._edge_ids.has(id):
			added.append(id)
	return {"removed": removed, "added": added, "max_edge": max_edge}


# @AI:FN <=build ; true when a small edge set delta can be patched into the previous table
# @AI:WHY budget: a large delta is cheaper as a full pass and keeps this path's surface small
# @AI:WHY slot compare: a dirty edge whose lane count moved is not patchable here, full must reallocate it
static func can_patch_structural(graph, dirty: Dictionary, prev: LaneGraph, delta: Dictionary) -> bool:
	if prev == null or prev.total_lanes <= 0 or dirty.is_empty():
		return false
	if bool(dirty.get("all", false)):
		return false
	if prev._edge_ids.size() != prev._edge_count:
		return false
	var removed: PackedInt32Array = delta["removed"]
	var added: PackedInt32Array = delta["added"]
	var budget := maxi(8, graph.edges.size() / 4)
	if removed.size() + added.size() > budget:
		return false
	var patch: PackedInt32Array = dirty.get("edges", PackedInt32Array())
	for edge_id in patch:
		if not graph.edges.has(edge_id) or not prev._edge_ids.has(edge_id):
			continue
		if LaneGraphSource._is_sidewalk(graph.edges[edge_id]):
			# @AI:WHY full: a road turned into a sidewalk must drop its rows, a sidewalk never had any
			if prev.edge_nodes.has(edge_id):
				return false
			continue
		if not prev.edge_nodes.has(edge_id):
			return false
		if LaneGraphSource._drivable_slots(graph.edges[edge_id]) != prev.edge_slots.get(edge_id, PackedInt32Array()):
			return false
	for edge_id in removed:
		if graph.edges.has(edge_id):
			return false
	return true


# @AI:FN <=build ; rebuild only the rows touched by a small add or delete delta
# @AI:WHY false before any row write: a sample failure must not leave a half patched table
# @AI:WHY removed first: a deleted edge must leave edge_nodes before the port buckets are rebuilt
static func apply_structural_patch(table: LaneGraph, graph, curve_of: Callable, dirty: Dictionary, delta: Dictionary) -> bool:
	var removed: PackedInt32Array = delta["removed"]
	var added: PackedInt32Array = delta["added"]
	var patch: PackedInt32Array = dirty.get("edges", PackedInt32Array())
	var nodes: PackedInt32Array = dirty.get("nodes", PackedInt32Array())
	var curves := {}
	for edge_id in added:
		var edge = graph.edges.get(edge_id)
		if edge == null or LaneGraphSource._is_sidewalk(edge):
			continue
		var curve: CurveSample = curve_of.call(edge_id)
		# @AI:WHY skip: full drops an edge with no usable curve too, so both paths agree
		if curve == null or curve.total <= 0.0:
			continue
		curves[edge_id] = curve
	for edge_id in patch:
		if curves.has(edge_id) or not graph.edges.has(edge_id) or not table._edge_ids.has(edge_id):
			continue
		var edge = graph.edges[edge_id]
		if LaneGraphSource._is_sidewalk(edge):
			continue
		var curve: CurveSample = curve_of.call(edge_id)
		if curve == null or curve.total <= 0.0:
			return false
		curves[edge_id] = curve
	_grow(table, int(delta["max_edge"]))
	var dirty_keys := {}
	for node in nodes:
		dirty_keys[LaneGraphSource._key_of(graph, node)] = true
		for edge_id in LaneGraphSource._incident_of(graph, node):
			_add_old_keys(table, dirty_keys, edge_id)
	for edge_id in patch:
		_add_old_keys(table, dirty_keys, edge_id)
	for edge_id in removed:
		_add_old_keys(table, dirty_keys, edge_id)
	for edge_id in removed:
		_clear_edge(table, edge_id, dirty_keys)
	_drop_dead_live(table)
	for edge_id: int in curves:
		var curve: CurveSample = curves[edge_id]
		var keys := LaneGraphSource._keys_of(graph, curve)
		table.node_pos[keys.x] = LaneGraphSource._key_pos(graph, keys.x, curve.p0)
		table.node_pos[keys.y] = LaneGraphSource._key_pos(graph, keys.y, curve.p3)
		table.edge_nodes[edge_id] = keys
		table.edge_len[edge_id] = curve.total
		dirty_keys[keys.x] = true
		dirty_keys[keys.y] = true
	for key: int in dirty_keys:
		if not _arms_covered(table, graph, curves, key):
			return false
	for key: int in dirty_keys:
		var old_pos: Vector3 = table.node_pos.get(key, Vector3.ZERO)
		table.node_pos[key] = LaneGraphSource._key_pos(graph, key, old_pos)
		_rebuild_node(table, graph, curves, key)
	for edge_id: int in curves:
		LaneGraphFill._fill_edge(table, graph, curves[edge_id], edge_id)
	var refresh := _refresh_set(table, curves, dirty_keys)
	_reset_rows(table, graph, curves, refresh)
	for key: int in dirty_keys:
		LaneGraphSource.refresh_ramp(table, graph, curve_of, key)
	for lane_id in refresh:
		LaneGraphFill._link_next_lane(table, graph, lane_id)
	for lane_id in refresh:
		LaneGraphFill._link_gap_lane(table, lane_id)
	for lane_id in refresh:
		_turn_cap_lane(table, lane_id)
	var reach := _dirty_reach(table, curves, dirty_keys)
	for edge_id in removed:
		if not reach.has(edge_id):
			reach.append(edge_id)
	for edge_id in added:
		if not reach.has(edge_id):
			reach.append(edge_id)
	table.dirty_edges = reach
	table.dirty_keys = _key_list(dirty_keys)
	for key: int in dirty_keys:
		if not table.ports.has(key):
			table.node_pos.erase(key)
	table._edge_ids = _edge_ids_of(graph)
	_snapshot(table, graph)
	table.version = LaneGraph.next_serial()
	return true


# @AI:FN <=apply_structural_patch ; extend every lane column for a higher edge id, new rows get the _allocate defaults
# @AI:WHY no shrink: an id freed by a delete keeps its cleared rows, so a restored edge reuses them
static func _grow(table: LaneGraph, max_edge: int) -> void:
	if max_edge <= table._max_edge:
		return
	var old_total := table.total_lanes
	table._max_edge = max_edge
	table.total_lanes = ((max_edge << LaneGraph.SLOT_BITS) | LaneGraph.SLOT_MASK) + 1
	table.length.resize(table.total_lanes)
	table.trim_entry.resize(table.total_lanes)
	table.next_gap.resize(table.total_lanes)
	table.width.resize(table.total_lanes)
	table.center.resize(table.total_lanes)
	table.speed_limit.resize(table.total_lanes)
	table.forward.resize(table.total_lanes)
	table.edge_id_of.resize(table.total_lanes)
	table.slot_of.resize(table.total_lanes)
	table.next_lane.resize(table.total_lanes)
	table.manual.resize(table.total_lanes)
	table.left_lane.resize(table.total_lanes)
	table.right_lane.resize(table.total_lanes)
	table.cross_left.resize(table.total_lanes)
	table.cross_right.resize(table.total_lanes)
	table.entry_node.resize(table.total_lanes)
	table.exit_node.resize(table.total_lanes)
	table.stop_line.resize(table.total_lanes)
	table.solid_s.resize(table.total_lanes)
	table.arm_index.resize(table.total_lanes)
	table.turn_cap.resize(table.total_lanes)
	table.turn_side.resize(table.total_lanes)
	table._in_p.resize(table.total_lanes)
	table._out_p.resize(table.total_lanes)
	table._in_t.resize(table.total_lanes)
	table._out_t.resize(table.total_lanes)
	for lane_id in range(old_total, table.total_lanes):
		table.speed_limit[lane_id] = LaneGraph.DEFAULT_SPEED
		table.forward[lane_id] = 1
		table.edge_id_of[lane_id] = -1
		table.slot_of[lane_id] = -1
		table.next_lane[lane_id] = -1
		table.left_lane[lane_id] = -1
		table.right_lane[lane_id] = -1
		table.entry_node[lane_id] = -1
		table.exit_node[lane_id] = -1
		table.stop_line[lane_id] = LaneGraph.NO_STOP_LINE
		table.solid_s[lane_id] = LaneGraph.NO_SOLID
		table.arm_index[lane_id] = -1


# @AI:FN <=apply_structural_patch ; drop every row of a deleted edge, its old keys are queued for a port rebuild
# @AI:WHY cleared to the _allocate defaults: is_valid turns false, so _retire_orphans releases its cars
static func _clear_edge(table: LaneGraph, edge_id: int, dirty_keys: Dictionary) -> void:
	var ends: Vector2i = table.edge_nodes.get(edge_id, Vector2i(-1, -1))
	if ends.x >= 0:
		dirty_keys[ends.x] = true
		dirty_keys[ends.y] = true
	for slot in table.edge_slots.get(edge_id, PackedInt32Array()):
		_clear_lane(table, LaneGraph.encode(edge_id, slot))
	table.edge_slots.erase(edge_id)
	table.edge_nodes.erase(edge_id)
	table.edge_len.erase(edge_id)
	table.edge_speed.erase(edge_id)
	table.boundary_forms.erase(edge_id)


# @AI:FN <=_clear_edge ; one lane row back to the unused defaults of _allocate
static func _clear_lane(table: LaneGraph, lane_id: int) -> void:
	table.length[lane_id] = 0.0
	table.trim_entry[lane_id] = 0.0
	table.next_gap[lane_id] = 0.0
	table.width[lane_id] = 0.0
	table.center[lane_id] = 0.0
	table.speed_limit[lane_id] = LaneGraph.DEFAULT_SPEED
	table.forward[lane_id] = 1
	table.edge_id_of[lane_id] = -1
	table.slot_of[lane_id] = -1
	table.next_lane[lane_id] = -1
	table.manual[lane_id] = 0
	table.left_lane[lane_id] = -1
	table.right_lane[lane_id] = -1
	table.cross_left[lane_id] = 0
	table.cross_right[lane_id] = 0
	table.entry_node[lane_id] = -1
	table.exit_node[lane_id] = -1
	table.stop_line[lane_id] = LaneGraph.NO_STOP_LINE
	table.solid_s[lane_id] = LaneGraph.NO_SOLID
	table.arm_index[lane_id] = -1
	table.turn_cap[lane_id] = 0.0
	table.turn_side[lane_id] = 0
	table._in_p[lane_id] = Vector3.ZERO
	table._out_p[lane_id] = Vector3.ZERO
	table._in_t[lane_id] = Vector3.ZERO
	table._out_t[lane_id] = Vector3.ZERO
	table.wait_paths.erase(lane_id)


# @AI:FN <=apply_structural_patch ; keep only rows that still hold a lane, so the compact list never feeds a dead id
static func _drop_dead_live(table: LaneGraph) -> void:
	var live := PackedInt32Array()
	for lane_id in table.live_lanes:
		if table.length[lane_id] > 0.0:
			live.append(lane_id)
	table.live_lanes = live


# @AI:FN <=apply_patch, apply_structural_patch ; port keys of one patch as a compact list for the consumers
static func _key_list(keys: Dictionary) -> PackedInt32Array:
	var list := PackedInt32Array()
	for key: int in keys:
		list.append(key)
	return list
