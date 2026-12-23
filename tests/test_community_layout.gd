extends Node

const Community = preload("res://scripts/building/community_layout.gd")
const Spec = preload("res://scripts/building/community_spec.gd")
const Layout = preload("res://scripts/building/building_layout.gd")
const EPSILON := 0.01
const FLOOR_RANGES := {"garden": Vector2i(6, 15), "tower": Vector2i(18, 26), "chinese": Vector2i(4, 9)}

var _failures := 0


func _ready() -> void:
	for profile: String in FLOOR_RANGES:
		_test_rectangular_site(profile)
		_test_seed_variation(profile)
	_test_small_site()
	_test_concave_and_preserved()
	_test_road_split()
	_test_budget()
	print("community layout: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	get_tree().quit(0 if _failures == 0 else 1)


func _test_rectangular_site(profile: String) -> void:
	var settings := _settings(profile)
	var site := _rectangle(-100, -90, 200, 180)
	var result := Community.generate(site, settings, [])
	_check(result == Community.generate(site, settings, []), "%s：同输入可重复生成" % profile)
	_check(result.buildings.size() >= 6 and result.networks.size() == 1, "%s：常规模块形成多排和连通步道" % profile)
	_check_layout(result, site, settings, [])
	var southern := 0
	var northern := 0
	var floor_area := 0.0
	var row_fronts := {}
	for building: Dictionary in result.buildings:
		var bounds := Layout.Shape.new(building.footprint).bounds
		floor_area += bounds.get_area() * int(building.floors)
		_check(bounds.position.x >= 5.0 or bounds.end.x <= -5.0, "%s：中央留出景观轴" % profile)
		if profile == "chinese":
			var has_mirror := false
			for other: Dictionary in result.buildings:
				var reflected := Vector2(-building.entrance.x, building.entrance.y)
				if reflected.is_equal_approx(other.entrance) and building.units == other.units and building.floors == other.floors:
					has_mirror = true
					break
			_check(has_mirror, "新中式：中轴两侧楼栋镜像一致")
		elif building.entrance.y > 20.0:
			southern = maxi(southern, building.floors)
		elif building.entrance.y < -20.0:
			northern = maxi(northern, building.floors)
		row_fronts[building.entrance.y] = true
	_check(row_fronts.size() >= 2, "%s：形成南北分行" % profile)
	if profile == "tower":
		_check(row_fronts.size() == 3, "高层板楼：200 米 × 180 米地块容纳三排")
		_check(floor_area / Spec.area(site) >= 2.7, "高层板楼：常见地块的计容面积接近预设目标")
	if profile == "chinese":
		_check(row_fronts.size() == 5 and floor_area / Spec.area(site) >= 1.35, "新中式：常见地块兼顾中轴、宅间距和用地效率")
	if profile == "garden":
		_check(northern > southern and southern > 0, "改善洋房：北高南低")
		var fronts := row_fronts.keys()
		fronts.sort()
		var staggered := false
		for side: float in [-1.0, 1.0]:
			var entrances: Array[float] = []
			for row in [fronts[-1], fronts[-2]]:
				var inner := INF
				for building: Dictionary in result.buildings:
					if building.entrance.y == row and building.entrance.x * side > 0.0:
						inner = minf(inner, absf(building.entrance.x))
				entrances.append(inner)
			if is_finite(entrances[0]) and is_finite(entrances[1]):
				staggered = staggered or absf(entrances[0] - entrances[1]) > 2.0
		_check(staggered, "改善洋房：至少一翼的相邻排存在错列")


func _test_seed_variation(profile: String) -> void:
	var site := _rectangle(-100, -90, 200, 180)
	var settings := _settings(profile)
	var initial := Community.generate(site, settings, [])
	var varied := false
	for seed_value in range(5):
		settings.seed = seed_value
		var changed := Community.generate(site, settings, [])
		if changed != initial:
			varied = true
			_check_layout(changed, site, settings, [])
			break
	_check(varied, "%s：换种子可改变错列方向或北排层高" % profile)


func _test_small_site() -> void:
	var site := _rectangle(110, -80, 50, 45)
	for profile: String in FLOOR_RANGES:
		var settings := _settings(profile)
		var result := Community.generate(site, settings, [])
		_check(not result.buildings.is_empty(), "%s：50 米 × 45 米地块可生成" % profile)
		_check_layout(result, site, settings, [])
		if profile == "tower":
			_check(result.buildings.size() == 1 and result.buildings[0].units == 1, "高层板楼：紧凑地块可使用单单元")


func _test_concave_and_preserved() -> void:
	var settings := _settings("chinese")
	var site := PackedVector2Array([
		Vector2(0, 0), Vector2(150, 0), Vector2(150, 54),
		Vector2(61, 54), Vector2(61, 138), Vector2(0, 138),
	])
	var obstacles := [_rectangle(19, 85, 15, 12), _rectangle(24, 97, 3, 29)]
	settings.used_base = 180.0
	settings.used_floor = 1080.0
	var result := Community.generate(site, settings, obstacles)
	var east_wing := false
	var south_wing := false
	for building: Dictionary in result.buildings:
		east_wing = east_wing or building.entrance.x > 70.0
		south_wing = south_wing or building.entrance.y > 62.0
	_check(east_wing and south_wing, "L 形边界两翼都可利用保留楼栋及步道之外的空间")
	_check_layout(result, site, settings, obstacles)


func _test_road_split() -> void:
	var site := _rectangle(-46, -52, 92, 104)
	var road := _rectangle(-7, -58, 14, 116)
	var settings := _settings("garden")
	var result := Community.generate(site, settings, [road])
	_check(result.networks.size() == 2, "道路截断区块时保持两侧各自的步道网络")
	var sides := {}
	for building: Dictionary in result.buildings:
		sides[signf(building.entrance.x)] = building.network
	_check(sides.size() == 2 and sides.get(-1.0) != sides.get(1.0), "道路两侧均可排布")
	for network: Array in result.networks:
		var closest := INF
		for line: PackedVector2Array in network:
			for vertex in line:
				closest = minf(closest, absf(vertex.x) - 7.0)
		_check(closest < 12.0, "每侧步道都延伸至道路附近")
	_check_layout(result, site, settings, [road])


func _test_budget() -> void:
	var site := _rectangle(0, 0, 200, 180)
	var settings := _settings("garden")
	settings.used_base = 9200.0
	settings.used_floor = 61000.0
	var result := Community.generate(site, settings, [])
	_check(not result.buildings.is_empty(), "保留建筑占用指标后的剩余容量可继续布局")
	_check_layout(result, site, settings, [])
	settings.used_floor = 69000.0
	result = Community.generate(site, settings, [])
	_check(result.error.is_empty() and result.buildings.is_empty() and result.networks.is_empty(), "用尽指标后保持空布局")


func _check_layout(result: Dictionary, site: PackedVector2Array, settings: Dictionary, obstacles: Array) -> void:
	_check(result.error.is_empty(), "有效输入生成成功")
	var site_shape := Layout.Shape.new(site)
	var site_area := absf(Layout.Geometry.polygon_signed_area(site))
	var bounds: Array[Rect2] = []
	var floor_counts: Array[int] = []
	var footprints: Array[PackedVector2Array] = []
	var base := float(settings.get("used_base", 0.0))
	var floor_area := float(settings.get("used_floor", 0.0))
	for building: Dictionary in result.buildings:
		var footprint: PackedVector2Array = building.footprint
		var shape := Layout.Shape.new(footprint)
		var floors: int = building.floors
		var height := floors * float(settings.floor_height) + float(settings.roof_extra)
		_check(floors >= settings.floor_range.x and floors <= settings.floor_range.y and height <= settings.max_height + EPSILON, "楼型层数与限高受控")
		_check(building.units in [1, 2, 3] and shape.bounds.size.x > shape.bounds.size.y, "楼栋由东西向住宅单元拼接")
		_check(building.entrance.is_equal_approx(Vector2(shape.bounds.get_center().x, shape.bounds.end.y)), "楼栋入口向南且位于长边中点")
		_check(Layout._within(shape, site_shape, settings.setback), "楼栋退线且位于边界内")
		_check(Layout.fits(footprint, obstacles, settings.setback), "楼栋避让障碍")
		_check(Layout.fits(footprint, footprints, settings.spacing), "楼栋满足山墙间距")
		for i in bounds.size():
			if absf(bounds[i].end.y - shape.bounds.end.y) < EPSILON:
				continue
			var south := bounds[i] if bounds[i].end.y > shape.bounds.end.y else shape.bounds
			var north := shape.bounds if bounds[i].end.y > shape.bounds.end.y else bounds[i]
			var south_floors := floor_counts[i] if bounds[i].end.y > shape.bounds.end.y else floors
			var sunlight := (south_floors * float(settings.floor_height) + float(settings.roof_extra)) * float(settings.sun_coeff)
			_check(south.position.y - north.end.y + EPSILON >= sunlight, "跨行净距遵守南侧楼高日照系数")
		bounds.append(shape.bounds)
		floor_counts.append(floors)
		footprints.append(footprint)
		var area := shape.bounds.get_area()
		base += area
		floor_area += area * floors
		var has_door := false
		for line: PackedVector2Array in result.networks[building.network]:
			has_door = has_door or line[0] == building.entrance
		_check(has_door, "楼栋入口作为所属网络的支路起点")
	_check(base <= site_area * float(settings.max_density) / 100.0 + EPSILON, "建筑密度不超过上限")
	_check(floor_area <= site_area * float(settings.target_far) + EPSILON, "容积率不超过上限")
	for network: Array in result.networks:
		_check_network(network, site_shape, settings, obstacles)


func _check_network(network: Array, site: Layout.Shape, settings: Dictionary, obstacles: Array) -> void:
	var seen := {0: true}
	var queue: Array[int] = [0]
	var cursor := 0
	while cursor < queue.size():
		var line: PackedVector2Array = network[queue[cursor]]
		cursor += 1
		for i in range(1, line.size()):
			var a := line[i - 1]
			var b := line[i]
			var shift := a.direction_to(b).orthogonal() * float(settings.path_width) * 0.5
			var strip := PackedVector2Array([a - shift, b - shift, b + shift, a + shift])
			_check(Layout.fits(strip, obstacles, settings.setback) and Layout._within(Layout.Shape.new(strip), site, settings.setback), "步道全宽位于可通行范围")
		for i in network.size():
			if seen.has(i):
				continue
			for point in line:
				if network[i].has(point):
					seen[i] = true
					queue.append(i)
					break
	_check(seen.size() == network.size(), "共用步道在每个交叉点共享顶点并连通")


func _settings(profile: String) -> Dictionary:
	var result := Spec.settings(profile, {})
	result.seed = 32
	result.floor_range = FLOOR_RANGES[profile]
	return result


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error(message)


func _rectangle(x: float, y: float, width: float, depth: float) -> PackedVector2Array:
	return Layout._rectangle(Rect2(x, y, width, depth))
