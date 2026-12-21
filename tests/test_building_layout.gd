extends SceneTree

const Layout = preload("res://scripts/building/building_layout.gd")
const Geometry = preload("res://scripts/core/util/geometry2d_util.gd")
const SETTINGS := {"seed": 83, "setback": 1.0, "spacing": 2.0, "path_width": 2.0}
const EPSILON := 0.002

var _failures := 0


func _initialize() -> void:
	_test_boundaries()
	_test_concave_layout()
	_test_road_split()
	_test_preserved_obstacles()
	_test_rotation_and_narrow_site()
	print("building layout: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		push_error(message)


func _test_boundaries() -> void:
	var square := _rectangle(Vector2.ZERO, Vector2(20, 20))
	_check(Layout.validate_boundary(square).is_empty(), "矩形边界有效")
	square.reverse()
	_check(Layout.validate_boundary(square).is_empty(), "反向绘制的边界有效")
	var invalid_boundaries: Array[PackedVector2Array] = [
		PackedVector2Array([Vector2(0, 0), Vector2(8, 8), Vector2(7, 0), Vector2(0, 6)]),
		PackedVector2Array([Vector2(0, 0), Vector2(8, 0), Vector2(4, 0), Vector2(0, 8)]),
		PackedVector2Array([Vector2(0, 0), Vector2(8, 0), Vector2(4, 0)]),
		PackedVector2Array([Vector2(0, 0), Vector2(8, 0), Vector2(8, 8), Vector2(0, 0)]),
		PackedVector2Array([Vector2(0, 0), Vector2(INF, 0), Vector2(8, 8)]),
	]
	for polygon in invalid_boundaries:
		var result := Layout.generate(polygon, SETTINGS, [], Vector2.ZERO)
		_check(not result.error.is_empty() and result.buildings.is_empty() and result.networks.is_empty(), "无效边界拒绝生成")
	var blocker := _rectangle(Vector2(4, 4), Vector2(6, 6))
	_check(not Layout.fits(square, [blocker], 0.0), "手放占地包住障碍时拒绝")
	_check(not Layout.fits(blocker, [square], 0.0), "手放占地落在障碍内时拒绝")
	_check(not Layout.fits(blocker, [_rectangle(Vector2(6.5, 4), Vector2(8, 6))], 1.0), "手放占地遵守间距")
	_check(Layout.fits(blocker, [_rectangle(Vector2(7, 4), Vector2(8, 6))], 1.0), "满足最小间距时允许手放")


func _test_concave_layout() -> void:
	var site := PackedVector2Array([
		Vector2(0, 0), Vector2(46, 0), Vector2(46, 16),
		Vector2(18, 16), Vector2(18, 50), Vector2(0, 50),
	])
	var result := Layout.generate(site, SETTINGS, [], Vector2.RIGHT)
	var repeated := Layout.generate(site, SETTINGS, [], Vector2.RIGHT)
	_check(result == repeated, "相同输入复现步道、入口、占地和楼层")
	_check(result.networks.size() == 1, "L 形区块共用一个内部步道网络")
	var deep := false
	var far_side := false
	var has_notch := false
	for building: Dictionary in result.buildings:
		deep = deep or building.entrance.y > 34.0
		far_side = far_side or building.entrance.x > 30.0
		has_notch = has_notch or building.footprint.size() == 6
	_check(deep and far_side, "L 形区块两翼均有建筑")
	_check(has_notch, "布局支持简单直角形建筑")
	_check_layout(result, site, [])


func _test_road_split() -> void:
	var site := _rectangle(Vector2.ZERO, Vector2(60, 46))
	var road := _rectangle(Vector2(26, -2), Vector2(34, 48))
	var result := Layout.generate(site, SETTINGS, [road], Vector2.DOWN)
	_check(result.networks.size() == 2, "道路切开的两侧各有独立网络")
	var side_per_network := {}
	for building: Dictionary in result.buildings:
		var side := -1 if building.entrance.x < 26.0 else 1
		var network_id: int = building.network
		_check(side_per_network.get(network_id, side) == side, "建筑仅属于道路本侧的步道网络")
		side_per_network[network_id] = side
	_check(side_per_network.values().has(-1) and side_per_network.values().has(1), "道路两侧都有建筑")
	_check_layout(result, site, [road])


func _test_preserved_obstacles() -> void:
	var site := _rectangle(Vector2.ZERO, Vector2(48, 44))
	var house := _rectangle(Vector2(13, 10), Vector2(25, 25))
	var path := _rectangle(Vector2(19, 0), Vector2(21, 11))
	var result := Layout.generate(site, SETTINGS, [house, path], Vector2.RIGHT)
	_check(result.buildings.size() > 1, "保留建筑和入口通道后，其余空地仍能布局")
	_check(result.networks.size() == 1, "主通道受阻时可经支路绕开")
	_check_layout(result, site, [house, path])


func _test_rotation_and_narrow_site() -> void:
	var site := _rectangle(Vector2.ZERO, Vector2(24, 38))
	var angle := 0.72
	for i in site.size():
		site[i] = Vector2(71, -320) + site[i].rotated(angle)
	var axis := Vector2.RIGHT.rotated(angle)
	var result := Layout.generate(site, SETTINGS, [], axis)
	_check(result.buildings.size() > 1, "倾斜区块仍可布局")
	var faces_spine := false
	for building: Dictionary in result.buildings:
		var footprint: PackedVector2Array = building.footprint
		var front := footprint[0].direction_to(footprint[1])
		var normal_front := absf(front.dot(axis.orthogonal())) > 0.999
		faces_spine = faces_spine or normal_front
		_check(normal_front or absf(front.dot(axis)) > 0.999, "建筑临步道墙跟随旋转后的主通道或横向支路")
	_check(faces_spine, "旋转区块中有建筑沿垂直临街方向的主通道布置")
	_check_layout(result, site, [])

	var narrow := _rectangle(Vector2.ZERO, Vector2(3, 40))
	result = Layout.generate(narrow, SETTINGS, [], Vector2.RIGHT)
	_check(result.error.is_empty() and result.buildings.is_empty() and result.networks.is_empty(), "净宽不足处留空")


func _check_layout(result: Dictionary, site: PackedVector2Array, obstacles: Array) -> void:
	_check(result.error.is_empty(), "有效区块可完成布局")
	var footprints: Array[PackedVector2Array] = []
	var networks: Array = result.networks
	for building: Dictionary in result.buildings:
		var footprint: PackedVector2Array = building.footprint
		for point in footprint:
			_check(Geometry2D.is_point_in_polygon(point, site), "建筑完全位于区块内")
		_check(Layout.fits(footprint, obstacles, SETTINGS.setback), "建筑避让障碍并遵守退距")
		_check(Layout.fits(footprint, footprints, SETTINGS.spacing), "建筑占地彼此留有间距")
		footprints.append(footprint)
		var entrance: Vector2 = building.entrance
		var front_mid := (footprint[0] + footprint[1]) * 0.5
		_check(entrance.distance_to(front_mid) <= EPSILON, "入口位于临步道墙的中点")
		var has_branch := false
		for path: PackedVector2Array in networks[building.network]:
			has_branch = has_branch or path[0] == entrance
		_check(has_branch, "独立入口支路从建筑入口起步")
	for network: Array in networks:
		var visited: Array[PackedVector2Array] = [network[0]]
		var cursor := 0
		while cursor < visited.size():
			for path: PackedVector2Array in network:
				if not visited.has(path) and _shares_vertex(path, visited[cursor]):
					visited.append(path)
			cursor += 1
		_check(visited.size() == network.size(), "每个步道网络内的路径通过顶点连通")
		for path: PackedVector2Array in network:
			for i in range(path.size() - 1):
				var a := path[i]
				var b := path[i + 1]
				var half_width := a.direction_to(b).orthogonal() * SETTINGS.path_width * 0.5
				var strip := PackedVector2Array([a - half_width, b - half_width, b + half_width, a + half_width])
				_check(Layout.fits(strip, obstacles, SETTINGS.setback), "步道全宽避让障碍并遵守退距")
				for point in strip:
					_check(Geometry2D.is_point_in_polygon(point, site), "步道全宽位于区块内")


func _shares_vertex(a: PackedVector2Array, b: PackedVector2Array) -> bool:
	for point in a:
		if b.has(point):
			return true
	return false


func _rectangle(minimum: Vector2, maximum: Vector2) -> PackedVector2Array:
	return PackedVector2Array([minimum, Vector2(maximum.x, minimum.y), maximum, Vector2(minimum.x, maximum.y)])
