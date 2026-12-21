extends SceneTree

# godot --headless --path <project> --script res://tests/test_prop_builder.gd
const Species = PropSideSettings.Species
var _failures := 0


func _initialize() -> void:
	_run.call_deferred()


func _check(ok: bool, message: String) -> void:
	if not ok:
		_failures += 1
		push_error(message)


func _run() -> void:
	Log.set_enabled(false)
	var graph := RoadGraph.new()
	var road := RoadMeshBuilder.new()
	var props := SidewalkPropBuilder.new()
	root.add_child(graph)
	root.add_child(road)
	root.add_child(props)
	var eid := graph.add_edge(graph.add_node(Vector3(30, 0, 30)), graph.add_node(Vector3(60, 0, 30)))
	road.setup(graph)
	props.setup(graph, road)
	await _settle(props, 10)
	_check(props.prop_count() == 10, "默认阔叶树应在道路建好后上传")
	var camera := Camera3D.new()
	root.add_child(camera)
	camera.position = Vector3(45, 15, 43)
	camera.look_at(Vector3(45, 0, 30))
	var settings := SidewalkPropSettings.new()
	settings.left.species = Species.CONIFER
	settings.right.species = Species.SHRUB
	graph.set_edge_prop_override(eid, settings)
	await road.mesh_rebuilt
	await _settle(props, 10)
	_check(props.prop_count() == 10 and props._active.size() == 2, "针叶树与灌木应按树种分批")
	_check(props._shadow_active.size() == 2, "阴影批次应与可见批次匹配")
	settings.enabled = false
	graph.set_edge_prop_override(eid, settings)
	await road.mesh_rebuilt
	await _settle(props, 0)
	_check(props.prop_count() == 0 and props._shadow_active.is_empty(), "关闭摆件时同时回收阴影")
	graph.set_edge_prop_override(eid, null)
	await road.mesh_rebuilt
	await _settle(props, 10)
	_check(props.prop_count() == 10, "清除覆盖后应恢复默认植被")
	camera.position = Vector3(45, 300, 40)
	camera.look_at(Vector3(45, 0, 30))
	props._refresh_visibility()
	_check(props._shadow_active.is_empty() and props.prop_count() == 10, "远景复用可见网格投影")
	for i in SidewalkPropBuilder.LOD_DISTANCES.size():
		var threshold := SidewalkPropBuilder.LOD_DISTANCES[i]
		_check(SidewalkPropBuilder._lod_for_distance(threshold * 1.05, i) == i, "远离时应保持当前精度")
		_check(SidewalkPropBuilder._lod_for_distance(threshold * 0.95, i + 1) == i + 1, "靠近时应保持当前精度")
		_check(SidewalkPropBuilder._lod_for_distance(threshold * 1.15, i) == i + 1, "跨过滞回区间应降级")
		_check(SidewalkPropBuilder._lod_for_distance(threshold * 0.85, i + 1) == i, "跨过滞回区间应升级")
	_check(SidewalkPropBuilder._lod_for_distance(100, -1) == 1, "百米处阔叶树仍保留叶片")
	_check(SidewalkPropBuilder._lod_for_distance(100, -1, Species.SHRUB) == 3, "小型灌木提前简化")
	_check(SidewalkPropBuilder._lod_for_distance(116, -1, Species.BROADLEAF, 1.05) == 1, "大树延后简化")
	_test_meshes()
	props.clear()
	_check(props.prop_count() == 0 and props._pending_cells.is_empty(), "清空后应无残留上传")
	print("prop builder: %s" % ("ALL PASS" if _failures == 0 else "FAIL(%d)" % _failures))
	quit(0 if _failures == 0 else 1)


func _settle(props: SidewalkPropBuilder, expected: int) -> void:
	for frame in 600:
		await process_frame
		if props._road_ready and not props._dirty and props._pending_cells.is_empty() and props.prop_count() == expected:
			return
	_check(false, "等待摆件上传超时，期望 %d，实际 %d" % [expected, props.prop_count()])


func _test_meshes() -> void:
	for species: int in [Species.CONIFER, Species.SHRUB, Species.BROADLEAF]:
		var previous := 100000
		var reference := PropMeshFactory.tree_mesh(species, 0).get_aabb().size
		for level in PropMeshFactory.LOD_COUNT:
			var mesh := PropMeshFactory.tree_mesh(species, level)
			_check(mesh == PropMeshFactory.tree_mesh(species, level), "同种同级应复用网格")
			var size := mesh.get_aabb().size
			_check(absf(size.y - reference.y) < reference.y * 0.1, "切换 LOD 时保持树高")
			_check(size.x > reference.x * 0.75 and size.z > reference.z * 0.70, "俯视时保持冠幅")
			_check(mesh.get_surface_count() == 1, "每级仅使用一个表面")
			var material := PropMeshFactory.tree_material(species, level)
			var arrays := mesh.surface_get_arrays(0)
			var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
			var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
			if level < 2:
				_check(arrays[Mesh.ARRAY_TEX_UV].size() == vertices.size(), "近景每个顶点需要叶簇或树皮 UV")
				var cards := material as ShaderMaterial
				_check(cards.shader == PropMeshFactory.FOLIAGE_SHADER, "近景使用双面叶片着色器")
				_check(cards.get_shader_parameter(&"shoots") == PropMeshFactory.SHOOTS, "近景共用枝叶图集")
				_check(vertices.size() / 3 <= (4500 if level == 0 else 1750), "近中景面数预算")
			else:
				_check((material as ShaderMaterial).shader == PropMeshFactory.SOLID_SHADER, "远景使用背面剔除的实体树冠")
			_check(vertices.size() < previous and vertices.size() > 0, "每级网格顶点数应递减")
			if species == Species.BROADLEAF:
				var budgets := [4500, 1750, 600, 240]
				_check(vertices.size() / 3 <= budgets[level], "阔叶树三角形预算")
			previous = vertices.size()
			_check(is_zero_approx(mesh.get_aabb().position.y), "根部必须位于局部地面")
			_check(arrays[Mesh.ARRAY_COLOR].size() == vertices.size(), "所有顶点均需颜色")
			for i in range(0, vertices.size(), 3):
				var normal := (vertices[i + 2] - vertices[i]).cross(vertices[i + 1] - vertices[i]).normalized()
				var shading := (normals[i] + normals[i + 1] + normals[i + 2]).normalized()
				if not normal.is_finite() or not shading.is_finite() or normal.dot(shading) <= 0.0:
					_check(false, "三角形退化或绕序与法线不符 species=%d lod=%d i=%d" % [species, level, i])
					break
