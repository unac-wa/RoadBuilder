extends SceneTree

# godot --headless --path . --script res://tests/test_building_roads.gd
const BuildingRoads := preload("res://scripts/building/building_roads.gd")
const PATH_WIDTH := 1.5

var _failures := 0
var _published := 0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	Log.set_enabled(false)
	var graph := RoadGraph.new()
	var builder := RoadMeshBuilder.new()
	root.add_child(graph)
	root.add_child(builder)
	var straight := _add_road(graph, 0.0)
	_add_road(graph, 80.0, 5.0)
	_add_road(graph, 160.0, 0.0, 0.6, 0.6)
	_add_road(graph, 240.0, 0.0, 0.0, 3.0)
	graph.add_edge(graph.add_node(Vector3(-22, 0, 500), -0.2), graph.add_node(Vector3(22, 0, 500), 0.2))
	var curved := _add_road(graph, 400.0)
	graph.set_edge_curve(curved, Vector3(12, 0, 18), Vector3(-12, 0, 18))
	var hub := graph.add_node(Vector3(0, 0, 320))
	for tip: Vector3 in [Vector3(-50, 0, 320), Vector3(0, 0, 360), Vector3(50, 0, 320)]:
		graph.add_edge(hub, graph.add_node(tip))
	builder.mesh_rebuilt.connect(func() -> void: _published += 1)
	builder.setup(graph)
	await _settle(0)

	var roads := BuildingRoads.capture(builder)
	var sloped := BuildingRoads.connection(Vector2(0, 518), roads, [], PATH_WIDTH)
	_check(not sloped.is_empty() and absf(sloped.rim[0].y - sloped.rim[-1].y) > 0.005, "纵坡接入口两端沿实际路缘取高程")
	var front := BuildingRoads.connect_path(Vector2(0, 14), roads, [], PATH_WIDTH)
	var back := BuildingRoads.connect_path(Vector2(0, -14), roads, [], PATH_WIDTH)
	_check(front.size() == 2 and back.size() == 2, "同一路段两侧应分别接入各自的人行道")
	if front.size() == 2 and back.size() == 2:
		var edge: RoadEdge = graph.edges[straight]
		var rim := edge.width * 0.5 + edge.sidewalk_left
		_check(front[1].is_equal_approx(Vector3(0, MeshContext.CURB_HEIGHT, rim)), "接入应落在发布的外缘和顶部高度")
		_check(back[1].z < 0.0, "背侧接入不可穿越道路")
		_check(_occupied(Vector2(0, rim - 0.2), roads), "道路占地包含外侧人行道")
		_check(not _occupied(Vector2(0, rim + 0.2), roads), "道路占地只包含已发布的路面")
	_check(BuildingRoads.street_axis(_rectangle(-8, 14, 8, 20), roads).is_equal_approx(Vector2.RIGHT), "临街轴应沿最近人行道切线")
	var angled := BuildingRoads.connection(Vector2(25, 14), roads, [], PATH_WIDTH)
	_check(not angled.is_empty(), "靠近街段端点的斜接应保留路缘净宽")
	if not angled.is_empty():
		var corridor: PackedVector2Array = angled.corridor
		var path: PackedVector3Array = angled.path
		var start_mid := corridor[0].lerp(corridor[1], 0.5)
		var end_mid := corridor[2].lerp(corridor[3], 0.5)
		_check(start_mid.is_equal_approx(Vector2(path[0].x, path[0].z)) and end_mid.is_equal_approx(Vector2(path[1].x, path[1].z)), "斜接通道两端应以路径端点为中心")
		_check(corridor[2].distance_to(corridor[3]) >= PATH_WIDTH and is_equal_approx(corridor[2].y, corridor[3].y), "斜接尾端应沿路缘延长以维持通行宽度")
	var solid := [_rectangle(-25, 12, 25, 13)]
	_check(BuildingRoads.connect_path(Vector2(0, 14), roads, solid, PATH_WIDTH).is_empty(), "通道应避开建筑占地")
	var doorway := [_rectangle(-3, 14, 3, 17)]
	_check(not BuildingRoads.connect_path(Vector2(0, 14), roads, doorway, PATH_WIDTH).is_empty(), "门中点可贴合占地边缘向外接入")
	var pinched := [_rectangle(-25, 11, -0.65, 14), _rectangle(0.65, 11, 25, 14)]
	_check(BuildingRoads.connect_path(Vector2(0, 14), roads, pinched, PATH_WIDTH).is_empty(), "中心线可穿过时仍须满足通道净宽")
	_check(BuildingRoads.connect_path(Vector2(0, 94), roads, [], PATH_WIDTH).is_empty(), "不得连接高架人行道")
	_check(BuildingRoads.connect_path(Vector2(0, 174), roads, [], PATH_WIDTH).is_empty(), "不得接入过窄的人行道")
	_check(BuildingRoads.connect_path(Vector2(0, 254), roads, [], PATH_WIDTH).is_empty(), "缺少同侧人行道时不得跨路")
	_check(not BuildingRoads.connect_path(Vector2(0, 226), roads, [], PATH_WIDTH).is_empty(), "仅有一侧人行道时，该侧仍可使用")
	_check(_occupied(Vector2(1, 321), roads), "交口面板应计入道路占地")
	_check(BuildingRoads.connect_path(Vector2(1, 321), roads, [], PATH_WIDTH).is_empty(), "交口内应无建筑接入路径")
	for x in range(-9, 10, 3):
		var curved_link := BuildingRoads.connect_path(Vector2(x, 425), roads, [], PATH_WIDTH)
		_check(curved_link.size() == 2 and curved_link[1].z > 415.0, "曲道路沿应支持同侧接入 x=%d" % x)

	var revision := _published
	graph.set_edge_param(straight, RoadEdge.Param.SIDEWALK_LEFT, 5.0)
	var before := BuildingRoads.capture(builder)
	_check(BuildingRoads.connect_path(Vector2(0, 14), before, [], PATH_WIDTH) == front, "重建前应读取发布的路缘")
	await _settle(revision)
	var widened := BuildingRoads.connect_path(Vector2(0, 14), BuildingRoads.capture(builder), [], PATH_WIDTH)
	if front.size() == 2:
		_check(widened.size() == 2 and widened[1].z > front[1].z, "拓宽发布后应采用新的外缘")
	revision = _published
	graph.remove_edge(straight)
	await _settle(revision)
	_check(BuildingRoads.connect_path(Vector2(0, 14), BuildingRoads.capture(builder), [], PATH_WIDTH).is_empty(), "删除发布后应移除路缘")
	_check(BuildingRoads.connect_path(Vector2(0, 14), roads, [], PATH_WIDTH) == front, "旧快照可独立保留至提交")

	print("building roads: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


func _settle(previous: int) -> void:
	for frame in 1800:
		await process_frame
		if _published > previous:
			return
	_check(false, "等待道路网格发布超时")


func _add_road(graph: RoadGraph, z: float, altitude := 0.0, left := 3.0, right := 3.0) -> int:
	var defaults := RoadDefaults.new()
	defaults.sidewalk_left = left
	defaults.sidewalk_right = right
	return graph.add_edge(graph.add_node(Vector3(-22, 0, z), altitude), graph.add_node(Vector3(22, 0, z), altitude), defaults)


func _occupied(point: Vector2, roads: Dictionary) -> bool:
	for polygon: PackedVector2Array in roads.obstacles:
		if Geometry2D.is_point_in_polygon(point, polygon):
			return true
	return false


func _rectangle(left: float, top: float, right: float, bottom: float) -> PackedVector2Array:
	return PackedVector2Array([Vector2(left, top), Vector2(right, top), Vector2(right, bottom), Vector2(left, bottom)])


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error(message)
