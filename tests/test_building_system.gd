extends "res://scripts/game/app/main.gd"

const Plan = preload("res://scripts/building/building_plan.gd")
const Access = preload("res://scripts/building/building_access.gd")
const Roads = preload("res://scripts/building/building_roads.gd")
var _failures := 0


# No access to the user's boot slot or automatic writes during a test run.
func _try_load_default_slot() -> bool:
	return false


func _tick_autosave() -> void:
	pass


func _ready() -> void:
	await super._ready()
	builder.mesh_rebuild_rejected.connect(func(reason: String) -> void: print("REJECT ", reason))
	await _settle()
	camera_rig.set_pose(Vector3(0, 0, 25), 135.0, 0.0, deg_to_rad(-82.0))
	_key(KEY_8)
	_check(_buildings.active and hud.building_panel.visible, "快捷键激活建筑工具")
	_buildings.command("template")
	_click(Vector3(-22, 0, 21))
	_check(_buildings.mode == "preview" and _buildings.is_empty(), "模板预览不落库")
	_key(KEY_ESCAPE)
	_check(_buildings.is_empty() and not _history.can_undo(), "取消预览无历史记录")
	_buildings.command("template")
	_click(Vector3(-22, 0, 21))
	_key(KEY_ENTER)
	_check(_buildings.data.buildings.size() == 1 and graph.nodes.is_empty(), "无道路也可放置模板")
	if _buildings.is_empty():
		_finish()
		return
	var template_id: int = _buildings.data.buildings.keys()[0]
	_buildings.command("floors_up")
	var template: Dictionary = _buildings.data.buildings[template_id].duplicate(true)
	_check(template.floors == 3, "模板楼层可编辑")
	_buildings.command("draw")
	for point: Vector3 in [Vector3(-44, 0, 12), Vector3(44, 0, 12), Vector3(44, 0, 40), Vector3(5, 0, 40), Vector3(5, 0, 75), Vector3(-44, 0, 75)]:
		_click(point)
	_key(KEY_ENTER)
	_check(_buildings.mode == "preview" and _buildings.data.buildings.size() == 1, "区块独立预览")
	_key(KEY_ENTER)
	if graph.nodes.has(6):
		print("DBG node6=", graph.nodes[6], " junction=", graph.node_junction.get(6, -1), " arms=", graph.incident_edges(6))
		for eid in graph.incident_edges(6):
			var e: RoadEdge = graph.edges[eid]
			print("DBG arm ", eid, " ", graph.nodes[e.a], " -> ", graph.nodes[e.b], " w=", e.width, " sw=", e.sidewalk_left, "/", e.sidewalk_right)
	var count: int = _buildings.data.buildings.size()
	_check(count > 2 and _buildings.access.connected.size() >= count - 1, "无路先生成凹形区块")
	if count < 3:
		_finish()
		return
	_history_undo()
	_check(_buildings.data.buildings.size() == 1, "区块一次撤销")
	_check(graph.edges.is_empty(), "撤销区块同时移除生成步道")
	_history_redo()
	if _buildings.data.buildings.size() < 2:
		_check(false, "重做时区块或建筑记录丢失")
		_finish()
		return
	_check(_buildings.data.buildings.size() == count, "重做恢复全部建筑")
	_test_generated_sidewalks()
	var row: Dictionary = _buildings.data.buildings.values()[1]
	var center: Vector2 = (row.footprint[0] + row.footprint[1]) * 0.5
	center += row.footprint[0].direction_to(row.footprint[-1]) * 1.0
	_click(Vector3(center.x, row.floor_height * row.floors, center.y))
	_buildings.command("roof")
	_buildings.command("wall")
	var edited: Dictionary = _buildings.data.buildings[row.id].duplicate(true)
	_check(edited.roof == "parapet" and edited.preserved and edited.overrides.has("0:0"), "点击屋顶选中并保留单栋编辑")
	var saved := _capture_snapshot()
	_check(not saved.road.edges.is_empty() and saved.buildings.buildings.size() == count, "生成步道随会话快照保存")
	if OS.get_user_data_dir().begins_with(ProjectSettings.globalize_path("res://.godot/building_checks/")):
		var slot := SaveSlot.next_index()
		_on_save_requested(slot, "建筑测试")
		var disk := SaveSlot.read(slot)
		_check(disk != null and disk.buildings.buildings.size() == count, "无路存档可通过档位写入和读取")
		_on_load_requested(slot)
		await _settle()
		print("building-only slot loaded: ", slot)
	var config := ConfigFile.new()
	config.set_value("sample", "data", saved.to_dict())
	var restored := ConfigFile.new()
	_check(restored.parse(config.encode_to_text()) == OK, "存档文本可读回")
	var snapshot := SessionSnapshot.from_dict(restored.get_value("sample", "data"))
	_buildings.restore(snapshot.buildings, true)
	await _settle()
	print("DBG after restore spans=", _buildings._roads.get("sidewalks", []).size(), " graph_edges=", graph.edges.size(), " ready=", builder.parts.ready, " parts=", builder.parts.edge_parts.size(), " settled=", builder.geometry_settled())
	_check(_buildings.data.buildings[row.id].overrides == edited.overrides and _buildings.data.buildings[template_id].floors == 3, "存档保留两类建筑的编辑")
	_check(Plan.from_save(SessionSnapshot.from_dict(SessionSnapshot.migrate({"version": 1}, 1)).buildings) == Plan.empty(), "旧存档载入空建筑集合")
	var before := _buildings.data.duplicate(true)
	_begin_edit()
	var edge := graph.add_edge(graph.add_node(Vector3(-80, 0, 0)), graph.add_node(Vector3(80, 0, 0)))
	_end_edit("mouse")
	await _settle()
	print("DBG after road spans=", _buildings._roads.get("sidewalks", []).size(), " graph_edges=", graph.edges.size(), " connected=", _buildings.access.connected.size())
	_check(_buildings.data == before and _buildings.access.connected.has(template_id), "补建道路后模板原位接入")
	_check(_buildings.access.links.size() == 2 and _buildings.access.connected.size() == count, "L 形区块多栋共用一个临街接入点")
	print("buildings=", count, " links=", _buildings.access.links.size(), " connected=", _buildings.access.connected.size())
	if "--building-shot" in OS.get_cmdline_user_args():
		_click(Vector3(-22, template.floor_height * template.floors, 21))
		camera_rig.set_pose(Vector3(0, 0, 31), 106.0, deg_to_rad(22.0), deg_to_rad(-48.0))
		for frame in 45:
			await get_tree().process_frame
		_check(hud.building_panel.size.y < 430.0, "单栋编辑面板随内容收起")
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://.godot/building_scene.png")
		camera_rig.set_pose(Vector3(0, 0, 25), 135.0, 0.0, deg_to_rad(-82.0))
	var across := PackedVector2Array([Vector2(-46, -52), Vector2(46, -52), Vector2(46, 52), Vector2(-46, 52)])
	var roads := Roads.capture(builder)
	print("DBG builder roads spans=", roads.get("sidewalks", []).size(), " graph_edges=", graph.edges.size())
	for z in [-20.0, 20.0]:
		var center_xz := Vector2(32, z)
		var angle := Roads.template_angle(center_xz, roads, 2.0)
		var house := Plan.place(Plan.empty(), center_xz, angle, roads, [])
		_check(house.has("state") and Access.solve(house.state, roads).links.size() == 1, "两侧模板自动朝向同侧人行道")
	var split := Plan.generate(Plan.empty(), across, 27, roads, [])
	_check(split.has("state"), "道路切开的区块生成成功")
	if split.has("state"):
		var split_width: float = split.state.blocks[split.block_id].settings.path_width
		var split_roads := Roads.with_networks(roads, split.sidewalks, split_width, Roads.PREVIEW_EDGE)
		var split_state: Dictionary = split.state.duplicate(true)
		split_state.blocks[split.block_id].sidewalk_edges = [Roads.PREVIEW_EDGE]
		var matches := Access.solve(split_state, split_roads)
		_check(matches.links.size() == 2 and matches.connected.size() == split.state.buildings.size(), "两侧步道各自接入")
		for link in matches.links:
			_check(link.path[0].z * link.path[1].z > 0, "不会跨越车行道")
	var initial_links: Array = _buildings.access.links.duplicate(true)
	var shifted := PackedVector2Array([Vector2(90, 0), Vector2(135, 0), Vector2(135, 44), Vector2(90, 44)])
	var redraw := Plan.generate(before, shifted, 42, roads, initial_links, row.block_id)
	_check(redraw.has("state") and redraw.outside == 1 and redraw.state.buildings.has(row.id), "边界缩小或移开时提示并保留区块外已编辑建筑")
	_check(Plan.place(before, Vector2(-22, 21), 0.0, roads, initial_links).has("error"), "手放模板不可和已有建筑重叠")
	builder.set_dragging(true)
	graph.set_edge_param(edge, RoadEdge.Param.SIDEWALK_LEFT, 5.0)
	await builder.mesh_rebuilt
	await get_tree().process_frame
	_check(_buildings.access.links == initial_links, "已发布的拖动预览不改变接入")
	builder.set_dragging(false)
	await _settle()
	_check(_buildings.access.links != initial_links and _buildings.data == before, "拓宽后刷新路径，建筑与步道不移动")
	_history_undo()
	await _settle()
	_check(not graph.edges.has(edge) and _buildings.access.links.is_empty() and _buildings.data == before, "撤销道路不影响建筑")
	_history_redo()
	await _settle()
	_click(Vector3(center.x, edited.floor_height * edited.floors, center.y))
	hud.building_panel.seed_value = 37
	var old_edges: Array = _buildings.data.blocks[row.block_id].sidewalk_edges.duplicate()
	_buildings.command("regenerate")
	_check(_buildings.mode == "preview", "读档后可重生成")
	_buildings.command("confirm")
	_check(_buildings.data.buildings.has(row.id) and _buildings.data.buildings[row.id].overrides == edited.overrides, "重生成保留已编辑建筑")
	var new_edges: Array = _buildings.data.blocks[row.block_id].sidewalk_edges
	_check(not new_edges.is_empty() and new_edges != old_edges, "重生成替换区块步道边")
	var old_removed := true
	for eid in old_edges:
		old_removed = old_removed and not graph.edges.has(eid)
	_check(old_removed, "旧步道边已从主路网移除")
	_check(_buildings.data.buildings[template_id] == before.buildings[template_id], "区块内模板保留")
	_check(_buildings.data.blocks[row.block_id].settings.seed == 37, "重生成保存种子")
	var regenerated := _buildings.data.duplicate(true)
	for building: Dictionary in regenerated.buildings.values():
		if building.id >= before.next_id:
			_check(Plan.Layout.fits(building.footprint, [template.footprint, edited.footprint], 1.5), "新楼避让保留占地")
	_buildings.command("remove")
	_check(_buildings.data.buildings.size() == 1 and _buildings.data.buildings.has(template_id), "删除区块保留手放模板")
	_history_undo()
	_check(_buildings.data == regenerated, "撤销删除恢复已编辑区块")
	_click(Vector3(-22, 9.6, 21))
	_buildings.command("remove")
	_check(not _buildings.data.buildings.has(template_id), "删除单栋模板")
	_history_undo()
	_check(_buildings.data == regenerated, "撤销恢复单栋模板")
	_buildings.command("draw")
	_click(Vector3(0, 0, 20))
	_key(KEY_1)
	_check(not _buildings.active and not hud.building_panel.visible and not _buildings.has_draft(), "切回道路选择工具并丢弃草稿")
	_finish()


func _test_generated_sidewalks() -> void:
	var block_id := -1
	for row: Dictionary in _buildings.data.buildings.values():
		if row.block_id >= 0:
			block_id = row.block_id
			break
	_check(block_id >= 0, "自动区块存在")
	if block_id < 0:
		return
	var edges: Array = _buildings.data.blocks[block_id].sidewalk_edges
	_check(not edges.is_empty(), "区块步道写入主路网")
	var all_sidewalk := true
	for eid in edges:
		all_sidewalk = all_sidewalk and graph.edges.has(eid) and graph.edges[eid].is_sidewalk()
	_check(all_sidewalk, "生成步道是主程序 SIDEWALK 边")
	_check(Plan.from_save(_buildings.data) == _buildings.data, "步道边列表可经存档还原")
	var block_connected := true
	for row: Dictionary in _buildings.data.buildings.values():
		if row.block_id == block_id:
			block_connected = block_connected and _buildings.access.connected.has(row.id)
	_check(block_connected, "生成楼栋接入区块步道")


func _click(point: Vector3) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.position = camera_rig.get_camera().unproject_position(point)
	event.pressed = true
	_unhandled_input(event)
	event.pressed = false
	_unhandled_input(event)


func _key(code: Key) -> void:
	var event := InputEventKey.new()
	event.keycode = code
	event.pressed = true
	_unhandled_input(event)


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
	print("building system: ", "ALL PASS" if _failures == 0 else "FAIL %d" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)
