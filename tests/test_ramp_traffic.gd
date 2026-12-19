extends Node

# godot --headless --path . res://tests/test_ramp_traffic.tscn
var failures := 0


func _ready() -> void:
	await _case(true, false)
	await _case(false, false)
	await _case(true, false, false, true)
	await _case(false, false, false, true)
	await _case(false, true)
	await _case(false, true, true)
	print("ramp traffic: %s" % ("ALL PASS" if failures == 0 else "%d failures" % failures))
	get_tree().quit(0 if failures == 0 else 1)


func _case(merge: bool, bidir: bool, median := false, mirror := false) -> void:
	var graph := RoadGraph.new()
	add_child(graph)
	var rep := graph.add_node(Vector3.ZERO, 2.0)
	var side := -1.0 if mirror else 1.0
	var member := graph.add_node(Vector3(0.0, 0.0, 7.0 * side), 2.0)
	var main := LaneGroup.make_default()
	if median:
		main.insert_lane(2, Lane.new(0.25, Lane.Kind.MEDIAN_RAIL))
	var start := graph.add_node(Vector3(-130 * side, 0, 0))
	var finish := graph.add_node(Vector3(130 * side, 0, 0), 4.0)
	var first := graph.add_edge(rep if mirror else start, start if mirror else rep, null, main)
	var second := graph.add_edge(finish if mirror else rep, rep if mirror else finish, null, main)
	var jid := graph.create_junction(PackedInt32Array([rep, member]), JunctionGroup.Kind.MERGE if merge else JunctionGroup.Kind.DIVERGE, rep)
	graph.junction_group(jid).ramp = true
	graph.refresh_junction(jid)
	var lanes := LaneGroup.new()
	lanes.replace_lanes([Lane.new(3.5, Lane.Kind.MOTOR, merge or bidir), Lane.new(3.5, Lane.Kind.MOTOR, merge)])
	if not merge and not bidir:
		lanes.remove_lane_at(1)
	var defaults := RoadDefaults.new()
	defaults.width = lanes.total_width()
	var end := graph.add_node(Vector3((-90 if merge else 90) * side, 0, 30 * side), 3.0)
	var branch := graph.add_edge(member, end, defaults, lanes)
	graph.add_edge(graph.add_node(Vector3(0, 0, 100)), graph.add_node(Vector3(100, 0, 100)))
	var builder := RoadMeshBuilder.new()
	add_child(builder)
	builder.setup(graph)
	var sim := SimWorld.new()
	add_child(sim)
	sim.setup(graph, builder.get_edge_curve)
	sim.max_vehicles = 0
	sim.rebuild()
	graph.take_sim_dirty()
	await builder.mesh_rebuilt
	await get_tree().process_frame
	sim.refresh_paused_network()
	var view := SimView.new()
	add_child(view)
	view.setup(sim)
	var table := sim.lanes
	var outer_slot := 0 if mirror else main.lane_count() - 1
	var inner_slot := 1 if mirror else main.lane_count() - 2
	var outer := table.lane_at(first, outer_slot)
	var through := table.lane_at(second, outer_slot)
	var spur := table.lane_at(branch, 0 if merge else lanes.lane_count() - 1)
	var plan := builder.get_ramp_plan(rep)
	_check(plan != null and table.ramps.has(rep), "补片和车流共用同一匝道口")
	if plan != null and table.ramps.has(rep):
		_check(table.ramps[rep].plan_id == plan.get_instance_id(), "网格异步发布后刷新车流轨迹")
	_check(not sim.signals.has_plan(rep) and table.stop_line_of(outer) < 0.0 and table.solid_from(outer) < 0.0, "匝道无虚假信号、停车线或进口实线")
	_check(table.next_of(outer) == through, "主路同向贯通")
	if merge:
		var other := table.lane_at(branch, 1)
		_check(table.next_of(spur) == through and table.next_of(other) == table.lane_at(second, inner_slot), "双车道合流按物理横序接入")
		_check(sim.routes.plan(table, outer, branch) == -1, "合流支路禁止逆向驶出")
		_check_path(view, plan, spur, through, false)
		var car := _vehicle(sim, spur, table.lane_length(spur) - 0.1)
		var priority := _vehicle(sim, outer, table.lane_length(outer) - 0.1)
		sim.step(0.05)
		_check(sim.vehicles.lane[priority] == through and sim.vehicles.lane[car] == spur, "同帧合流主线优先且不叠车")
		for i in 120:
			sim.step(0.05)
			if sim.vehicles.lane[car] == through:
				break
		_check(sim.vehicles.lane[car] == through, "主车通过后支路能继续合流")
		for lane in graph.edges[branch].lane_group.lanes:
			lane.forward = false
		sim.rebuild({"edges": PackedInt32Array([branch])})
		var far := table.lane_at(second, main.lane_count() - 1 - outer_slot)
		_check(sim.routes.plan(table, far, branch) == -1, "反转单向入口后不允许远侧主路跨对向车道驶出")
		_check(table.next_of(outer) == through, "禁用反向支路时主路仍贯通")
	else:
		var route := sim.routes.plan(table, outer, branch)
		_check(route >= 0, "分流出口寻路")
		_check(sim.routes.plan(table, table.lane_at(first, 3 if mirror else 0), branch) == -1, "反向行驶不复用同一条分流路线")
		var inner := table.lane_at(first, inner_slot)
		_check(table.ramps[rep].to_edge(inner, branch) < 0, "内侧车道不能直接横穿主路驶出")
		if bidir:
			var back := table.next_of(table.lane_at(branch, 0))
			_check(back == (-1 if median else table.lane_at(first, 1)), "反向支路只在无隔离带时合流")
		_check_path(view, plan, outer, spur, true)
		var car := _vehicle(sim, inner, table.run_of(inner) - 28.0)
		sim.vehicles.route[car] = route
		sim.vehicles.route_pos[car] = 0
		ChangeSystem.tick(sim.vehicles, table, sim.routes, 0.6)
		_check(sim.vehicles.lane[car] == outer, "按路线在出口前换入外侧车道")
		var refreshed := false
		for i in 300:
			sim.step(0.05)
			if sim.vehicles.lane[car] != outer:
				break
			if not refreshed and sim.vehicles.s[car] >= table.run_of(outer) + table.gap_of(outer) * 0.55:
				var pose := view._transform_for(car, outer, sim.vehicles.s[car], 0.05)
				var path := table.ramp_path(outer, spur)
				var progress := (sim.vehicles.s[car] - table.run_of(outer)) / table.gap_of(outer)
				_check(path != null and RoadGeometry.flat_distance(pose.origin, path.pose_at(progress).origin) < 0.01, "车辆显示沿已选分流轨迹")
				sim.rebuild({"nodes": PackedInt32Array([rep])})
				refreshed = true
		_check(refreshed and sim.vehicles.lane[car] == spur, "补片内重建时保持已选路线驶出")
		var straight := _vehicle(sim, outer, table.lane_length(outer) - 0.1)
		sim.step(0.05)
		_check(sim.vehicles.lane[straight] == through, "同车道也允许保持直行")
		if not bidir and not mirror:
			for id in sim.vehicles.lane.size():
				sim.vehicles.release(id)
			sim.max_vehicles = 60
			var exited := false
			var continued := false
			for frame in 800:
				sim.step(0.05)
				exited = exited or sim.vehicles.lane.has(spur)
				continued = continued or sim.vehicles.lane.has(through)
				if exited and continued:
					break
			_check(exited and continued, "自然生成车流同时包含驶出和直行车辆")
		graph.edges[branch].lane_group.lanes[-1].forward = true
		sim.rebuild({"edges": PackedInt32Array([branch])})
		_check(sim.lanes == table and sim.routes.plan(sim.lanes, outer, branch) == -1, "增量反转支路清除旧出口")
		_check(table.next_of(spur) == -1 and sim.routes.plan(table, spur, first) == -1, "反转单向出口后不允许横穿近侧车流汇入远侧")
		_check(table.next_of(outer) == through, "移除不兼容的出口时保留主路连接")
	view.free()
	sim.free()
	builder.free()
	graph.free()


func _check_path(view: SimView, plan: RampPlan, source: int, target: int, backward: bool) -> void:
	if plan == null:
		return
	var points := view.junction_trace(source, target)
	var table := view.sim.lanes
	var surface := plan.surface
	_check(points.size() == surface.rows + 1, "轨迹沿补片采样")
	if points.size() != surface.rows + 1:
		return
	_check(points[0].is_equal_approx(table.face_pose_of(source, true).origin) and points[-1].is_equal_approx(table.face_pose_of(target, false).origin), "行驶轨迹两端与实际端面吻合")
	for i in surface.gore_row:
		var point := points[surface.rows - i if backward else i]
		var row := surface.branch[i]
		_check(point.distance_to(Geometry3D.get_closest_point_to_segment(point, row[0], row[-1])) < 0.02, "车流穿过导流区时保持在分支带上")


func _vehicle(sim: SimWorld, lane: int, s: float) -> int:
	var id := sim.vehicles.alloc()
	sim.vehicles.lane[id] = lane
	sim.vehicles.s[id] = s
	sim.vehicles.speed[id] = 10.0
	sim.vehicles.desired_speed[id] = 13.0
	return id


func _check(ok: bool, label: String) -> void:
	if not ok:
		printerr("FAIL: %s" % label)
		failures += 1
