extends SceneTree

# godot --headless --path <project> --script res://tests/test_prop_placement.gd
const Species = PropSideSettings.Species

var _generator := TreePropGenerator.new()
var _failures := 0


func _initialize() -> void:
	_test_edge()
	_test_clearances()
	_test_bands()
	print("prop placement: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		push_error(message)


func _edge(length := 30.0, rise := 0.0) -> PropContext:
	var context := PropContext.new()
	context.edge_id = 42
	context.edge = RoadEdge.new(1, 2)
	context.settings = SidewalkPropSettings.new()
	var curve := CurveSample.new()
	curve.half_width = context.edge.width * 0.5
	curve.points = [Vector3.ZERO, Vector3(length, rise, 0.0)]
	curve.total = length
	curve.cum = [0.0, curve.total]
	curve.start_dir = curve.points[1].normalized()
	curve.end_dir = curve.start_dir
	context.curve = curve
	return context


func _test_edge() -> void:
	var context := _edge()
	var props := _generator.generate(context)
	_check(props.size() == 10, "30 米道路默认每侧 5 棵")
	var left := 0
	for prop in props:
		var pos := prop.transform.origin
		_check(prop.species == Species.BROADLEAF and is_equal_approx(absf(pos.z), context.curve.half_width + 0.75), "默认树种与横向位置")
		if pos.z > 0:
			left += 1
	_check(left == 5, "两侧数量应相同")
	context.settings.enabled = false
	_check(_generator.generate(context).is_empty(), "禁用摆件")
	context.settings.enabled = true
	context.settings.left.species = Species.NONE
	context.settings.right.species = Species.SHRUB
	context.settings.lateral_range_m = 1.0
	props = _generator.generate(context)
	var repeated := _generator.generate(context)
	_check(props.size() == 5 and repeated.size() == 5, "只种右侧灌木")
	for i in mini(props.size(), repeated.size()):
		_check(props[i].species == Species.SHRUB and props[i].transform.origin.z < 0, "右侧树种与方向")
		_check(props[i].transform == repeated[i].transform, "重复生成后偏移与朝向应保持一致")
	context.edge.sidewalk_right = 0.25
	_check(_generator.generate(context).is_empty(), "人行道不足双侧净距时跳过")
	context = _edge(5000.0)
	props = _generator.generate(context)
	left = 0
	for prop in props:
		if prop.transform.origin.z > 0.0:
			left += 1
	var limit := TreePropGenerator.MAX_TREES_PER_EDGE
	_check(left == limit and props.size() == 2 * limit, "长路两侧分别限量")


func _test_clearances() -> void:
	var context := _edge()
	context.settings.right.species = Species.NONE
	context.curve.trim_a = 2.0
	context.curve.trim_b = 1.0
	context.curve.inset_left_a = 1.0
	context.curve.inset_left_b = 2.0
	context.settings.margin_start_m = 2.0
	context.settings.margin_end_m = 2.0
	var props := _generator.generate(context)
	# 两端各留出 5 米，可用区间 [5, 25]，首棵从半个间距开始。
	_check(props.size() == 3, "裁剪、内缩和两端留白应叠加")
	for i in props.size():
		_check(is_equal_approx(props[i].transform.origin.x, 8.0 + i * 6.0), "沿程间距")
	context = _edge(30.0, 3.0)
	props = _generator.generate(context)
	_check(props.size() == 10, "坡道数量")
	for prop in props:
		var pos := prop.transform.origin
		_check(is_equal_approx(pos.y, pos.x * 0.1 + 0.16), "树根应贴合坡道人行道顶面")
		_check(is_equal_approx(absf(pos.z), context.curve.half_width + 0.75), "坡度不应压缩横向偏移")


func _test_bands() -> void:
	var context := PropContext.new()
	context.node_id = 7
	context.settings = SidewalkPropSettings.new()
	context.settings.left.species = Species.NONE
	context.settings.right.species = Species.CONIFER
	for z: float in [4.0, -4.0]:
		context.bands.append(PackedVector3Array([Vector3(0, 0, z), Vector3(12, 0, z)]))
		var rim := z + signf(z) * 2.0
		context.bands.append(PackedVector3Array([Vector3(0, 0, rim), Vector3(12, 0, rim)]))
	var props := _generator.generate(context)
	_check(props.size() == 4, "普通交口即使只有两组拐角也应使用备用树种")
	for prop in props:
		_check(prop.species == Species.CONIFER, "拐角备用树种")
	context.has_transition = true
	props = _generator.generate(context)
	_check(props.size() == 2, "过渡段左侧关闭时只生成右侧")
	for prop in props:
		_check(prop.transform.origin.z < 0.0 and prop.species == Species.CONIFER, "过渡段右侧方向与树种")
