extends "res://scripts/game/app/main.gd"

const Plan = preload("res://scripts/building/building_plan.gd")
const Roads = preload("res://scripts/building/building_roads.gd")
var _failures := 0


func _try_load_default_slot() -> bool:
	return false


func _tick_autosave() -> void:
	pass


func _ready() -> void:
	await super._ready()
	await _settle()
	_set_tool(RoadHUD.Tool.BUILD)
	HudBuildBus.road_preset_selected.emit("builtin.four")
	_place(Vector3(-68, 0, 0))
	_place(Vector3(68, 0, 0))
	await _settle()
	var baseline := graph.edges.size()
	_check(baseline > 0, "普通道路建造")
	HudBuildBus.road_preset_selected.emit(RoadPreset.SIDEWALK_ID)
	_check(_build_kind() == RoadEdge.Kind.SIDEWALK and _build_width() == 3.0, "主工具选择人行道预设")
	_place(Vector3(20, 0, 64))
	var curb := _resolve_build_point(Vector3(20, 0, 9.2))
	_check(curb.curb and is_equal_approx(curb.position.z, 10.0), "吸附至同侧外缘")
	_place(Vector3(20, 0, 9.2))
	await _settle()
	_check(graph.edges.size() == baseline + 1, "接入路侧不拆分车行道")
	var walk := -1
	for eid: int in graph.edges:
		var edge := graph.edges[eid]
		if edge.is_sidewalk():
			walk = eid
			_check(is_equal_approx(graph.get_node_height(edge.b) + MeshContext.ROAD_Y, MeshContext.CURB_HEIGHT), "端面与路侧人行道等高")
	if walk < 0:
		_finish()
		return
	var roads := Roads.capture(builder)
	_set_tool(RoadHUD.Tool.BUILDING)
	for center in [Vector2(6, 45), Vector2(34, 45), Vector2(20, 75)]:
		var angle := Roads.template_angle(center, roads, 2.0)
		var house := Plan.place(_buildings.data, center, angle, roads, _buildings.access.links)
		_check(house.has("state"), "可在人行道两侧和端部放置模板")
		if house.has("state"):
			_buildings.restore(house.state)
	_check(_buildings.access.connected.size() == 3, "独立人行道两侧及端面均可接入")
	_check(Plan.place(Plan.empty(), Vector2(20, 42), 0, roads, []).has("error"), "模板不得压占人行道")
	var template: Dictionary = _buildings.data.buildings.values()[0]
	_buildings._selected = template.id
	_buildings.command("next_wall")
	_buildings.command("entrance")
	var moved: Dictionary = _buildings.data.buildings[template.id]
	_check(moved.entrance != template.entrance and moved.footprint == template.footprint, "改入口不移动整栋模板")
	_check(not _buildings.access.connected.has(template.id), "移至背离人行道的一面后不可从墙内穿过")
	_history_undo()
	_check(_buildings.access.connected.has(template.id), "撤销入口编辑恢复接入")
	var buildings := _buildings.data.duplicate(true)
	_buildings.command("sidewalk")
	_check(_tool == RoadHUD.Tool.BUILD and _build_kind() == RoadEdge.Kind.SIDEWALK, "建筑面板直接复用主道路建造工具")
	_begin_edit()
	graph.remove_edge(walk)
	_end_edit("remove")
	await _settle()
	_check(_buildings.access.connected.is_empty() and _buildings.data == buildings, "删除人行道后建筑保留，失去接入")
	_history_undo()
	await _settle()
	_check(graph.edges[walk].is_sidewalk() and _buildings.access.connected.size() == 3, "撤销恢复人行道类型和接入")
	_place(Vector3(6, 0, 30))
	_check(_build_error(_resolve_build_point(Vector3(6, 0, 58))).contains("建筑"), "新步行路段不能穿过既有建筑")
	_place(Vector3(6, 0, 58))
	_check(graph.edges.size() == baseline + 1 and _buildings.data == buildings, "拒绝穿楼不修改路网和建筑")
	_cancel_chain()
	_place(Vector3(-20, 0, 30))
	_place(Vector3(-20, 0, -30))
	_check(graph.edges.size() == baseline + 1 and _has_build_draft(), "禁止横穿同层车行道，保留草稿")
	HudBuildBus.road_preset_selected.emit("builtin.two")
	_check(not _has_build_draft() and _build_kind() == RoadEdge.Kind.ROAD, "切回车行道清除异类草稿")
	_place(Vector3(-15, 0, 31))
	_place(Vector3(45, 0, 31))
	_check(graph.edges.size() == baseline + 1, "普通道路不得误切已有步行路段")
	HudBuildBus.road_preset_selected.emit(RoadPreset.SIDEWALK_ID)
	_place(Vector3(-28, 0, 10.5))
	_place(Vector3(-28, 0, 67))
	await _settle()
	_check(graph.edges.size() == baseline + 2, "从路侧起笔向外延伸")
	_place(Vector3(-48, 0, 34))
	_place(Vector3(-8, 0, 34))
	await _settle()
	_check(graph.edges.size() == baseline + 5, "独立人行道相交自动切分并形成路口")
	for eid: int in graph.edges:
		var edge := graph.edges[eid]
		_check(graph.node_accepts_kind(edge.a, edge.kind) and graph.node_accepts_kind(edge.b, edge.kind), "路口保持同一通行类型")
	_set_tool(RoadHUD.Tool.BUILDING)
	_buildings.command("draw")
	for p in [Vector2(-55, 13), Vector2(0, 13), Vector2(0, 68), Vector2(-55, 68)]:
		_buildings.click(p, camera_rig.get_camera(), Vector2.ZERO)
	_buildings.command("preview")
	_check(_buildings.mode == "preview", "横跨步行路口的区块生成预览")
	_buildings.command("confirm")
	_check(_buildings.data.buildings.size() > 3 and _buildings.access.connected.size() > 3, "自动建筑可经内部步道接入人行道")
	await _settle()
	_check_door_edit()
	print("buildings=", _buildings.data.buildings.size(), " connected=", _buildings.access.connected.size(), " links=", _buildings.access.links.size())
	if "--walk-shot" in OS.get_cmdline_user_args():
		_buildings.command("select")
		camera_rig.set_pose(Vector3(-6, 0, 39), 128.0, deg_to_rad(12.0), deg_to_rad(-54.0))
		for i in 135:
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://.godot/sidewalk_buildings.png")
	_finish()


func _check_door_edit() -> void:
	var data := _buildings.data
	var roads := Roads.capture(builder)
	var found := false
	for row: Dictionary in data.buildings.values():
		if row.block_id < 0:
			continue
		for wall in range(1, row.footprint.size()):
			var result := Plan.move_entrance(data, row.id, wall, roads)
			if not result.has("state"):
				continue
			var saved := Plan.from_save(result.state)
			var changed: Dictionary = saved.buildings[row.id]
			_check(changed.preserved and changed.entrance != row.entrance, "已编辑自动建筑入口可保存并保留")
			_check(_buildings.Access.solve(saved, roads).connected.has(row.id), "改入口后重算区块通道或临街短接")
			var back := Plan.move_entrance(saved, row.id, 0, roads)
			_check(back.has("state") and back.state.buildings[row.id].entrance.is_equal_approx(row.entrance), "可切回原始区块入口")
			found = true
			break
		if found:
			break
	_check(found, "可改到有通道的另一面墙")


func _place(point: Vector3) -> void:
	_begin_edit()
	_confirm_build(point)
	_end_edit("mouse")


func _settle() -> void:
	for frame in 600:
		await get_tree().process_frame
		if builder.geometry_settled():
			await get_tree().process_frame
			return
	_check(false, "等待道路发布超时")


func _check(ok: bool, label: String) -> void:
	if not ok:
		_failures += 1
		push_error(label)


func _finish() -> void:
	print("sidewalk buildings: ", "ALL PASS" if _failures == 0 else "FAIL %d" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)
