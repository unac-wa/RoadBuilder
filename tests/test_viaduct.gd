extends Node

const MAIN := preload("res://scenes/main.tscn")
var app: RoadBuilderInput
var graph: RoadGraph
var failed := 0


func _ready() -> void:
	app = MAIN.instantiate()
	app.spawn_demo_network = false
	app.log_enabled = false
	add_child(app)
	await get_tree().process_frame
	await get_tree().process_frame
	app._on_clear_requested()
	app._set_tool(RoadHUD.Tool.BUILD)
	graph = app.graph
	_check_footings()
	await _crossing()
	await _ramps()
	print("viaduct: ALL PASS" if failed == 0 else "viaduct: %d FAILURES" % failed)
	get_tree().quit(0 if failed == 0 else 1)


func _check(ok: bool, label: String) -> void:
	if not ok:
		failed += 1
		printerr("FAIL: ", label)


func _place(point: Vector3) -> void:
	app._begin_edit()
	app._confirm_build(point)
	app._end_edit("mouse")


func _line(a: Vector3, b: Vector3, one_way := false) -> int:
	var lanes := LaneGroup.make_default()
	if one_way:
		for lane in lanes.lanes:
			lane.forward = false
	var settings := RoadDefaults.new()
	settings.sidewalk_left = 0
	settings.sidewalk_right = 0
	return graph.add_edge(graph.add_node(a, a.y), graph.add_node(b, b.y), settings, lanes)


func _heights(a: float, b: float) -> void:
	HudBuildBus.build_height_changed.emit(false, a)
	HudBuildBus.build_height_changed.emit(true, b)


func _caption(point: Vector3) -> String:
	app.call(&"_refresh_build_ghost", PointHit.hit(point))
	return app.hud.get_node("HUDRoot/HUDStack/BuildReadout/Caption").text


func _check_footings() -> void:
	var roads := RoadGraph.new()
	var lower := roads.add_edge(roads.add_node(Vector3(0, 0, -40)), roads.add_node(Vector3(0, 0, 40)))
	var upper := roads.add_edge(roads.add_node(Vector3(-45, 0, 0), 7), roads.add_node(Vector3(45, 0, 0), 7))
	var street := roads.edges[lower]
	street.lane_group.insert_lane(2, Lane.new(3.0, Lane.Kind.MEDIAN_GREEN))
	street.sidewalk_left = 4.0
	street.sidewalk_right = 4.0
	var pins := PackedFloat32Array([45, 49, 53, 55])
	var plan := RoadBridgePlan.build(roads, upper, pins)
	_check(plan.stations.has(45) and plan.stations.has(55), "底座可落在宽分隔带和人行道外缘")
	_check(plan.invalid_manual_stations == PackedFloat32Array([49, 53]), "底座不可占车道或挤占连续步行带")
	_check(not RoadBridgePlan.build(roads, lower).has_bridge(), "平地不生成桥体")
	var short := roads.add_edge(roads.add_node(Vector3(4, 0, -12), 7), roads.add_node(Vector3(4, 0, 12), 7))
	var direct := RoadBridgePlan.build(roads, short)
	_check(direct.has_bridge() and direct.stations.is_empty() and direct.unsupported_spans.is_empty(), "短跨可直接跨过禁止落墩区")
	roads.remove_edge(short)
	roads.set_node_height(roads.edges[upper].a, 0.0)
	var grade := RoadBridgePlan.build(roads, upper)
	var parts: Array[PackedVector3Array] = [PackedVector3Array([Vector3(-45, 0, 0), Vector3(45, 7, 0)])]
	var draft := app.builder.bridges.preview(parts, roads.edges[upper])
	_check(grade.has_bridge() and grade.intervals[0].x > 0 and draft.size() == 1 and draft[0].intervals[0].is_equal_approx(grade.intervals[0]), "坡道按相同纵断面预览和起桥")
	roads.free()


func _crossing() -> void:
	var lower := _line(Vector3(0, 0, -40), Vector3(0, 0, 40))
	await app.builder.mesh_rebuilt
	while not app.builder.geometry_settled():
		await get_tree().process_frame
	_heights(5, 5)
	_place(Vector3(-45, 5, 0))
	var end := Vector3(45, 5, 0)
	var preview := _caption(end)
	_check(preview.contains("最小净空 4.00 m") and preview.contains("差 1.00 m"), "净空预警 " + preview)
	_check(graph.edges.size() == 1 and app._bridge_preview.get_child_count() >= 2, "预览标记且不修改原图")
	_place(end)
	await app.builder.mesh_rebuilt
	_check(graph.nodes.size() == 4 and graph.edges.size() == 2 and graph.junctions.is_empty(), "净空不足不阻止独立跨越")
	var bridges := app.builder.bridges
	_check(bridges.plans.size() == 1, "发布桥体")
	if bridges.plans.is_empty():
		return
	var eid: int = bridges.plans.keys()[0]
	var plan: RoadBridgePlan = bridges.plans[eid]
	_check(is_equal_approx(plan.min_clearance, 4.0) and plan.unsupported_spans.is_empty(), "实际结构底面净空")
	for station in plan.stations:
		_check(absf(station - 45.0) >= 7.8, "墩位避开车行道")
	var mesh := bridges._bodies[eid].get_child(0).mesh as ArrayMesh
	var arrays := mesh.surface_get_arrays(0)
	var report := MeshQuality.analyze(arrays[Mesh.ARRAY_VERTEX], arrays[Mesh.ARRAY_NORMAL])
	_check(report.is_clean(), "桥体三角形、绕序与法线 " + report.summary())
	_drive_crossing(lower, eid)
	app._set_tool(RoadHUD.Tool.SELECT)
	app._selected_edge = eid
	app._update_info()
	var panel := app.hud._elevation_page
	_check(panel._pier_row.visible and panel._clearance.get_value() == graph.clearance_target, "首次选择就能查看墩位和全局净空目标")
	HudSurfaceBus.clearance_edited.emit(5.5)
	HudSurfaceBus.pier_edited.emit(0, 12.0)
	await app.builder.mesh_rebuilt
	_check(graph.edges[eid].bridge_piers.has(12.0), "手动固定墩位")
	var saved := RoadState.capture(graph).to_dict()
	var old := saved.duplicate(true)
	old.erase("clearance_target")
	for row in old.edges:
		row[1].erase("bridge_piers")
	RoadState.from_dict(old).apply_to(graph)
	await app.builder.mesh_rebuilt
	_check(bridges.plans.has(eid) and graph.edges[eid].bridge_piers.is_empty(), "旧标高自动补桥")
	RoadState.from_dict(saved).apply_to(graph)
	await app.builder.mesh_rebuilt
	_check(graph.clearance_target == 5.5 and bridges.plans[eid].stations.has(12.0), "净空目标和墩位存档")
	var other := _line(Vector3(150, 8, 100), Vector3(250, 8, 100))
	await app.builder.mesh_rebuilt
	var kept: RoadBridgePlan = bridges.plans[other]
	for id in [graph.edges[lower].a, graph.edges[lower].b]:
		var point := graph.nodes[id]
		point.x = -33.0
		graph.move_node(id, point)
	await app.builder.mesh_rebuilt
	_check(bridges.plans[other] == kept, "桥下编辑不重建远端高架")
	_check(bridges.plans[eid].invalid_manual_stations.has(12.0) and not bridges.plans[eid].stations.has(12.0), "失效墩位重排")
	app._set_tool(RoadHUD.Tool.BUILD)
	_heights(0, 0)
	_place(Vector3(-45, 0, 0))
	var blocked := _caption(Vector3(45, 0, 0))
	_check(blocked.contains("无法支撑"), "超跨预览 " + blocked)
	var count := graph.edges.size()
	_place(Vector3(45, 0, 0))
	_check(graph.edges.size() == count and app._has_build_draft(), "超跨回滚并保留草稿")
	app._reset_build_draft()


func _drive_crossing(lower: int, upper: int) -> void:
	var sim := app.get_node("%SimWorld") as SimWorld
	sim.max_vehicles = 0
	graph.take_sim_dirty()
	sim.rebuild()
	var cars := PackedInt32Array()
	for eid in [lower, upper]:
		var lane := sim.lanes.edge_id_of.find(eid)
		_check(lane >= 0, "上下层均生成可通行车道")
		if lane < 0:
			return
		var id := sim.vehicles.alloc()
		cars.append(id)
		sim.vehicles.lane[id] = lane
		sim.vehicles.s[id] = sim.lanes.run_of(lane) * 0.5 - 12.0
		sim.vehicles.speed[id] = 10.0
		sim.vehicles.desired_speed[id] = 10.0
	for tick in 50:
		sim.step(0.05)
	for i in cars.size():
		var id := cars[i]
		var lane := sim.vehicles.lane[id]
		_check(lane >= 0 and sim.lanes.edge_id_of[lane] == [lower, upper][i] and sim.vehicles.s[id] > sim.lanes.run_of(lane) * 0.5 + 6.0, "车辆同时通过高架交叉处，保持各自道路")
		sim.vehicles.release(id)


func _ramps() -> void:
	app._on_clear_requested()
	_line(Vector3(-250, 7, 0), Vector3(250, 7, 0))
	_line(Vector3(-250, 0, 32), Vector3(250, 0, 32), true)
	_line(Vector3(0, 0, -60), Vector3(0, 0, 16))
	await app.builder.mesh_rebuilt
	for preset in RoadPreset.seeds():
		if preset.id == "builtin.ramp":
			app._set_build_preset(preset)
	for entry in [true, false]:
		var a := Vector3(-160, 0, 25) if entry else Vector3(80, 7, 7)
		var b := Vector3(-80, 7, 7) if entry else Vector3(160, 0, 25)
		_heights(a.y, b.y)
		for at_b in [false, true]:
			HudBuildBus.ramp_draft_edited.emit(at_b, &"required", 1.0)
		HudBuildBus.ramp_draft_edited.emit(entry, &"speed_lane", 1.0)
		_place(a)
		if entry:
			var before := graph.edges.size()
			var miss := Vector3(-76, 7, -40)
			_check(_caption(miss).contains("禁止建造"), "锁定匝道后禁止错误落点")
			_place(miss)
			_check(app._has_build_draft() and graph.edges.size() == before, "错误落点保留匝道草稿")
			HudBuildBus.ramp_draft_edited.emit(true, &"run_m", 15)
			var short := _caption(b)
			_check(short.contains("目标") and short.contains("可用") and short.contains("禁止建造"), "变速车道不足时提示目标和可用长度")
			_place(b)
			_check(app._has_build_draft() and graph.edges.size() == before, "变速段不足时不拆主路")
			HudBuildBus.ramp_draft_edited.emit(true, &"run_m", 0)
		var caption := _caption(b)
		_check(not caption.contains("最小净空"), "匝道端口不与自身主路产生净空干涉 " + caption)
		_check(caption.contains("目标") and caption.contains("可用") and caption.contains("已锁定"), "双端预览")
		_place(b)
		_check(not app._has_build_draft(), "入口或出口应提交")
		if app._has_build_draft():
			app._reset_build_draft()
			return
		await app.builder.mesh_rebuilt
	_check(graph.junctions.size() == 4, "两条匝道四个接入口")
	var sim := app.get_node("%SimWorld") as SimWorld
	sim.max_vehicles = 0
	graph.take_sim_dirty()
	sim.rebuild()
	var speed_count := 0
	var entry: RampPlan
	var exit: RampPlan
	for group in graph.junctions.values():
		var plan := app.builder.get_ramp_plan(group.rep)
		_check(plan != null and plan.valid and plan.surface.valid, "匝道补片有效")
		if plan == null:
			continue
		var ramp = sim.lanes.ramps.get(group.rep)
		_check(ramp != null and ramp.plan_id == plan.get_instance_id(), "仿真与网格共用接入口")
		if ramp == null:
			continue
		if group.ramp_speed_lane:
			speed_count += 1
			_check(plan.actual_m >= RampPort.MIN_RUN_M and plan.actual_m <= plan.target_m, "变速车道可用长度")
			var changes := 0
			for path in ramp.paths.values():
				if path.change_start >= 0 and path.change_end > path.change_start:
					changes += 1
			_check(changes > 0, "变速段内有换道轨迹")
			_check(app.builder.bridges._panels.has(group.rep), "高架匝道下方生成底板")
		else:
			_check(plan.direct and is_zero_approx(plan.parallel_share), "地面端直接接入")
			if group.kind == JunctionGroup.Kind.DIVERGE:
				entry = plan
			else:
				exit = plan
	_check(speed_count == 2, "两端接法独立")
	if entry != null and exit != null:
		_drive(sim, entry, exit)
		_check_modes(entry)


func _drive(sim: SimWorld, entry: RampPlan, exit: RampPlan) -> void:
	var table := sim.lanes
	var ramps := table.ramps[entry.rep]
	var lane := -1
	for source in ramps.targets:
		if ramps.to_edge(source, entry.branch_edge) >= 0:
			lane = source
			break
	_check(lane >= 0, "地面外侧车道有匝道出口")
	if lane < 0:
		return
	var route := sim.routes.plan(table, lane, exit.branch_edge)
	_check(route >= 0, "可从地面经入口和高架到出口")
	if route < 0:
		return
	var car := sim.vehicles.alloc()
	sim.vehicles.lane[car] = lane
	sim.vehicles.s[car] = maxf(0, table.run_of(lane) - 12.0)
	sim.vehicles.speed[car] = 10.0
	sim.vehicles.desired_speed[car] = 15.0
	sim.vehicles.route[car] = route
	sim.vehicles.route_pos[car] = 0
	var visited := PackedInt32Array()
	for i in 1600:
		sim.step(0.05)
		var current := sim.vehicles.lane[car]
		if current < 0:
			break
		var eid := table.edge_id_of[current]
		if not visited.has(eid):
			visited.append(eid)
		if eid == exit.single_edge:
			break
	_check(visited.has(entry.branch_edge) and visited.has(exit.branch_edge) and visited.has(exit.single_edge), "车辆经入口、高架和出口回到地面 " + str(visited))


func _check_modes(entry: RampPlan) -> void:
	var through := graph.edges[entry.branch_edge]
	var group := graph.ramp_at_branch(through.a)
	var far := graph.ramp_at_branch(through.b)
	_check(group != null and far != null and far.ramp_speed_lane, "同一条手绘匝道的独立参数")
	if group == null or far == null:
		return
	app._set_tool(RoadHUD.Tool.SELECT)
	app._selected_edge = entry.branch_edge
	app._update_info()
	HudSurfaceBus.ramp_setting_edited.emit(false, &"speed_lane", 1.0)
	HudSurfaceBus.ramp_setting_edited.emit(true, &"speed_lane", 0.0)
	var saved := RoadState.capture(graph).to_dict()
	var restored := RoadState.from_dict(saved)
	var legacy := saved.duplicate(true)
	for row in legacy.junctions:
		if row.size() == 12:
			row.resize(11)
			row[8] = 42.0
	var old := RoadState.from_dict(legacy)
	_check(old.junctions.size() == restored.junctions.size(), "旧存档保持匝道连接数量")
	for g in old.junctions:
		if g.ramp:
			_check(g.ramp_mode == JunctionGroup.RampMode.LEGACY and g.ramp_run_m == 42.0, "旧版接入方式和已调长度保留")
	var speed := 0
	for g in restored.junctions:
		if g.ramp_speed_lane:
			speed += 1
	_check(speed == 2 and graph.ramp_at_branch(through.a).ramp_speed_lane and not graph.ramp_at_branch(through.b).ramp_speed_lane, "切换接法并保存")
	HudSurfaceBus.ramp_setting_edited.emit(false, &"run_m", 15.0)
	_check(graph.ramp_at_branch(through.a).ramp_run_m == 0, "变速段过短时回退参数")
	var fit := RampPort.new()
	fit.run_m = 60
	_check(fit.fit_length(true, 35) and fit.actual_m == 35 and fit.target_m == 60, "空间有限时缩短变速段")
	_check(not fit.fit_length(true, 22) and not fit.reason.is_empty(), "并行和渐缩段不足时拒绝")
