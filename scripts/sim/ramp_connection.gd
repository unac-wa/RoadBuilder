extends RefCounted

# 一个匝道口的两个主线臂共用代表节点，分支臂留在路缘。
# 同一车道可同时直行和驶出，按车辆路线选择，不能把全车道锁成出口。
var branch := -1
var _single := -1
var _double := -1
var targets: Dictionary[int, PackedInt32Array] = {}
var paths: Dictionary[Vector2i, Path] = {}
var feeders: Dictionary[int, PackedInt32Array] = {}
var plan_id := 0
var speed_lane := false
# 合流换道区相对单断面端面的最远距离；渐缩段内已与主线共道。
var merge_overlap_m := 0.0


class Path:
	var points := PackedVector3Array()
	var cum := PackedFloat32Array()
	var total := 0.0
	# 以该车选择的路径里程比例记录换道区。直行和直接接入没有独立换道区。
	var change_start := -1.0
	var change_end := -1.0

	func pose_at(progress: float) -> Transform3D:
		var station := clampf(progress, 0.0, 1.0) * total
		var i := RoadGeometry.station_index(cum, station)
		var t := (station - cum[i]) / (cum[i + 1] - cum[i])
		var dir := (points[i + 1] - points[i]).normalized()
		return Transform3D(Basis(dir, Vector3.UP, dir.cross(Vector3.UP).normalized()), points[i].lerp(points[i + 1], t))


func build(table: LaneGraph, graph, key: int, member: int, plan) -> void:
	var ids := table.ports[key]
	var dirs := table.port_dirs[key]
	var main := PackedInt32Array()
	for eid in ids:
		var edge = graph.edges[eid]
		if edge.a == member or edge.b == member:
			branch = eid
		else:
			main.append(eid)
		table.link_next[LaneGraph.state_for(eid, key)] = PackedInt64Array()
	if branch < 0 or main.size() != 2:
		return
	var out := dirs[ids.find(branch)]
	# 双断面臂与分支在同一端，和创建道路的点击顺序无关。
	if out.dot(dirs[ids.find(main[0])]) < out.dot(dirs[ids.find(main[1])]):
		main.reverse()
	_double = main[0]
	_single = main[1]
	var junction: JunctionGroup = graph.junction_group(graph.junction_of(key))
	var explicit_mode := junction.ramp_mode != JunctionGroup.RampMode.LEGACY
	if plan != null and plan.single_edge == _single and plan.double_edge == _double and plan.branch_edge == branch:
		plan_id = plan.get_instance_id()
		speed_lane = plan.speed_lane
	var side: Vector3 = graph.nodes[member] - graph.nodes[key]
	for merging in [true, false]:
		for bike in [false, true]:
			var trunk := _ordered(table, graph, key, _double, side, merging, bike)
			var shared := _ordered(table, graph, key, _single, side, not merging, bike)
			var spur := _ordered(table, graph, key, branch, side, merging, bike)
			if shared.is_empty():
				continue
			for i in trunk.size():
				_pair(trunk[i], shared[mini(i, shared.size() - 1)], merging)
			# 有专用增减车道时优先用它，否则按外侧顺序共用主线车道。
			var first := trunk.size() if shared.size() > trunk.size() else maxi(0, shared.size() - spur.size())
			if explicit_mode and not bike:
				first = shared.size() - 1
			var reverse := _reversed(table, key, _single, side)
			var group: LaneGroup = graph.edges[_single].lane_group
			var bidirectional := not spur.is_empty() and not _ordered(table, graph, key, branch, side, not merging, bike).is_empty()
			for i in spur.size():
				var through := shared[mini(first + i, shared.size() - 1)]
				if _reachable(group, table.slot_of[through], reverse, bidirectional):
					_pair(spur[i], through, merging)
			if not merging:
				for i in range(trunk.size() + spur.size(), shared.size()):
					if not spur.is_empty() and _reachable(group, table.slot_of[shared[i]], reverse, bidirectional):
						_pair(spur[-1], shared[i], false)
					elif not trunk.is_empty():
						_pair(trunk[-1], shared[i], false)
	for source: int in targets:
		var state := LaneGraph.state_for(table.edge_id_of[source], key)
		var successors := table.link_next[state]
		for target in targets[source]:
			var next := LaneGraph.state_for(table.edge_id_of[target], table.exit_node[target])
			if not successors.has(next):
				successors.append(next)
			if plan_id != 0:
				_sample_path(table, plan, source, target)
		table.link_next[state] = successors


func _pair(arm: int, shared: int, merging: bool) -> void:
	var source := arm if merging else shared
	var target := shared if merging else arm
	var exits: PackedInt32Array = targets.get(source, PackedInt32Array())
	exits.append(target)
	targets[source] = exits
	var entries: PackedInt32Array = feeders.get(target, PackedInt32Array())
	entries.append(source)
	feeders[target] = entries


# 将不同绘制方向的槽编号统一为从主线远侧向分支外侧递增。
func _reversed(table: LaneGraph, key: int, eid: int, side: Vector3) -> bool:
	var dir := table.port_dirs[key][table.ports[key].find(eid)]
	if table.edge_nodes[eid].y == key:
		dir = -dir
	return RoadGeometry.lateral(dir).dot(side) < 0.0


func _ordered(table: LaneGraph, graph, key: int, eid: int, side: Vector3, incoming: bool, bike: bool) -> PackedInt32Array:
	var rows := PackedInt32Array()
	var group: LaneGroup = graph.edges[eid].lane_group
	for slot in table.edge_slots[eid]:
		var lane := LaneGraph.encode(eid, slot)
		if (table.exit_node[lane] == key) == incoming and (group.lanes[slot].kind == Lane.Kind.BIKE) == bike:
			rows.append(lane)
	if _reversed(table, key, eid, side):
		rows.reverse()
	return rows


# 编辑可能把双向分支改成单向。与 RampProbe 一致，单向分支仅接近侧同向车流。
func _reachable(group: LaneGroup, slot: int, reversed: bool, bidirectional: bool) -> bool:
	var target := group.lanes[slot]
	for i in range(slot, -1 if reversed else group.lanes.size(), -1 if reversed else 1):
		var lane := group.lanes[i]
		if Lane.is_median(lane.kind):
			return false
		if not bidirectional and (lane.kind == Lane.Kind.BIKE) == (target.kind == Lane.Kind.BIKE) and lane.forward != target.forward:
			return false
	return true


func to_edge(source: int, edge: int) -> int:
	if targets.has(source):
		for target in targets[source]:
			if LaneGraph.edge_of(target) == edge:
				return target
	return -1


# 从双断面往单断面采样，车道横向位置由两端实际裁剪面决定。
# 导流区内仅跟随所属带，通过鼻端后才允许在同高的共用路面上并线。
func _sample_path(table: LaneGraph, plan, source: int, target: int) -> void:
	var surface = plan.surface
	if surface == null or not surface.valid:
		return
	var backward := table.edge_id_of[source] == _single
	var from := table._in_p[target] if backward else table._out_p[source]
	var to := table._out_p[source] if backward else table._in_p[target]
	var on_spur := table.edge_id_of[target if backward else source] == branch
	var strip: Array = surface.branch if on_spur else surface.trunk
	var across := _fraction(strip[0], from)
	var into_main: bool = (to - surface.trunk[-1][-1]).dot(surface.trunk[-1][0] - surface.trunk[-1][-1]) >= 0.0
	var receiving: Array = surface.trunk if into_main else surface.branch
	var dest := _fraction(receiving[-1], to)
	var path := Path.new()
	var rows: int = surface.rows
	var change_from: int = surface.gore_row
	var change_to := rows
	var auxiliary := speed_lane and on_spur and into_main
	if auxiliary:
		# 先沿加速车道行驶，再在全宽区内并线。分流反向采样，渐缩区仅直行。
		var full_rows := maxi(1, floori((rows - change_from) * plan.parallel_share))
		change_to = change_from + full_rows
		change_from += floori(full_rows * 0.2)
	for i in rows + 1:
		var p: Vector3 = strip[i][0].lerp(strip[i][-1], across)
		if i > change_from:
			var q: Vector3 = receiving[i][0].lerp(receiving[i][-1], dest)
			p = p.lerp(q, smoothstep(float(change_from), float(change_to), float(i)))
		path.points.append(p)
	path.points[0] = from
	path.points[rows] = to
	if backward:
		path.points.reverse()
	path.cum.append(0.0)
	for i in rows:
		var length := path.points[i].distance_to(path.points[i + 1])
		if not is_finite(length) or length <= RoadGeometry.EPS:
			return
		path.total += length
		path.cum.append(path.total)
	if auxiliary:
		path.change_start = path.cum[rows - change_to if backward else change_from] / path.total
		path.change_end = path.cum[rows - change_from if backward else change_to] / path.total
		if not backward:
			merge_overlap_m = maxf(merge_overlap_m, path.total - path.cum[change_from])
	paths[Vector2i(source, target)] = path


func _fraction(row: PackedVector3Array, point: Vector3) -> float:
	var across := row[-1] - row[0]
	return clampf((point - row[0]).dot(across) / maxf(across.length_squared(), RoadGeometry.EPS), 0.0, 1.0)
