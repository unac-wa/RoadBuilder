extends "res://scripts/game/app/main.gd"

const Plan = preload("res://scripts/building/building_plan.gd")
const Spec = Plan.Community
const SITE := [Vector2(-100, -90), Vector2(100, -90), Vector2(100, 90), Vector2(-100, 90)]
var _failed := 0


func _try_load_default_slot() -> bool:
	return false


func _tick_autosave() -> void:
	pass


func _ready() -> void:
	await super._ready()
	graph.add_edge(graph.add_node(Vector3(-150, 0, 105)), graph.add_node(Vector3(150, 0, 105)))
	for frame in 500:
		await get_tree().process_frame
		if builder.geometry_settled():
			break
	_set_tool(RoadHUD.Tool.BUILDING)
	_buildings.refresh_roads()
	var panel := hud.building_panel
	for profile: String in ["garden", "tower", "chinese"]:
		_buildings.command("draw")
		if profile != "garden":
			panel.set_options({"profile": profile})
		for p: Vector2 in SITE:
			_buildings.click(p, camera_rig.get_camera(), Vector2.ZERO)
		var start := Time.get_ticks_msec()
		_buildings.command("preview")
		_expect(_buildings.mode == "preview" and _buildings.is_empty(), "预览独立 " + profile)
		if _buildings.mode != "preview":
			continue
		print("preview ms=", Time.get_ticks_msec() - start)
		_buildings.command("confirm")
		var data := _buildings.data
		var block: Dictionary = data.blocks.values()[0]
		var config: Dictionary = block.settings
		_expect(config.get("profile") == profile and panel.options().profile == profile, "确认预设")
		var metrics := Spec.measure(block.boundary, data.buildings)
		print(profile, " ", Spec.describe(block, data.buildings), " connected=", _buildings.access.connected.size())
		_expect(metrics.count >= 6 and metrics.peak <= config.max_height + 0.001, "规模与高度")
		_expect(metrics.far <= config.target_far + 0.001 and metrics.density <= config.max_density + 0.001, "密度与容积率")
		_expect(_buildings.access.connected.size() == metrics.count and _buildings.access.links.size() == 1, "共用临街入口")
		if not _buildings.access.links.is_empty():
			_expect(absf(_buildings.access.links[0].path[0].x) < 0.01, "临街主入口在小区中轴")
		_expect(Plan.from_save(data) == data, "设置和单元记录往返")
		_expect(_buildings._view._gardens.get_child_count() > 0, "生成宅间绿化")
		var garden := _buildings._view._gardens.get_child(-1)
		_expect(garden.has_node("Courts"), "宅间草坪按步道和建筑边界生成")
		_expect(garden.get_node("Frontage").get_meta("gates") == 1, "入口门楼随实际接入点生成")
		var first: Dictionary = data.buildings.values()[0]
		var center: Vector2 = first.footprint[0].lerp(first.footprint[2], 0.5)
		var hit := _buildings._view.pick(Vector3(center.x, 150, center.y), Vector3.DOWN)
		_expect(hit == first.id, "按真实网格拾取屋面")
		if "--community-shot" in OS.get_cmdline_user_args():
			await _shot(profile)
		_buildings._selected = first.id
		_buildings._block = block.id
		_buildings.command("roof")
		_buildings.command("floors_up")
		var edited: Dictionary = _buildings.data.buildings[first.id].duplicate(true)
		_buildings.command("regenerate")
		_expect(_buildings.mode == "preview", "保留单栋后可重排 " + profile)
		if _buildings.mode == "preview":
			_buildings.command("confirm")
			print("regenerated ", profile, " buildings=", _buildings.data.buildings.size(),
				" connected=", _buildings.access.connected.size())
			_expect(_buildings.access.connected.size() == _buildings.data.buildings.size(), "重生成后仍连通 " + profile)
			_expect(_buildings.data.buildings[first.id] == edited, "重排保留单栋")
			_history_undo()
		_history_undo()
		_history_undo()
		_expect(_buildings.data == data, "撤销恢复方案")
		_history_undo()
		_expect(_buildings.is_empty(), "撤销移除整个小区")
		_history_redo()
		_expect(_buildings.data == data, "重做恢复方案")
		_history_undo()
		for frame in 600:
			await get_tree().process_frame
			if builder.geometry_settled():
				await get_tree().process_frame
				break
	_test_budget()
	print("community system: ", "ALL PASS" if _failed == 0 else "FAIL %d" % _failed)
	get_tree().quit(int(_failed > 0))


func _test_budget() -> void:
	var roads := Plan.Roads.capture(null)
	var house := Plan.place(Plan.empty(), Vector2(100, 0), 0.0, roads, [])
	var initial := Spec.measure(PackedVector2Array(SITE), house.state.buildings)
	_expect(is_equal_approx(initial.base, 54.0) and is_equal_approx(initial.floor_area, 108.0), "跨界模板只计界内面积")
	var options := {"profile": "garden", "target_far": 0.85, "sun_coeff": 1.35}
	var plan := Plan.generate(house.state, PackedVector2Array(SITE), 4, roads, [], -1, options)
	_expect(plan.has("state"), "可调整容积率与间距系数")
	if plan.has("state"):
		var block: Dictionary = plan.state.blocks[plan.block_id]
		_expect(Spec.measure(block.boundary, plan.state.buildings).far <= 0.851, "计入模板占用")
		_expect(Plan.from_save(plan.state) == plan.state and block.settings.sun_coeff == 1.35, "保留自定义参数")


func _shot(profile: String) -> void:
	var pitch := -40.0 if profile == "tower" else -48.0
	camera_rig.set_pose(Vector3(0, 21 if profile == "tower" else 14, 12), 310.0 if profile == "tower" else 280.0, deg_to_rad(18.0), deg_to_rad(pitch))
	if profile == "garden":
		for frame in 12:
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://.godot/community_panel.png")
	_set_tool(RoadHUD.Tool.SELECT)
	for frame in 45:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw
	get_viewport().get_texture().get_image().save_png("res://.godot/community_%s.png" % profile)
	if profile == "chinese":
		camera_rig.set_pose(Vector3(0, 7, 78), 66.0, deg_to_rad(-18.0), deg_to_rad(-19.0))
		for frame in 24:
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		get_viewport().get_texture().get_image().save_png("res://.godot/community_gate.png")
	_set_tool(RoadHUD.Tool.BUILDING)


func _expect(ok: bool, label: String) -> void:
	if not ok:
		_failed += 1
		push_error(label)
