extends SceneTree

# --windowed --resolution 1920x1080 --disable-vsync --script <absolute path>/bench_tree.gd
const WARMUP := 40
const SAMPLES := 120
const SPECIES := PropSideSettings.Species.BROADLEAF
const CAMERA := Vector3(0, 9, 0)
var generator := TreePropGenerator.new()
var procedural := "--procedural" in OS.get_cmdline_user_args()


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if DisplayServer.get_name() == "headless":
		push_error("测试需要真实图形窗口")
		quit(1)
		return
	Engine.max_fps = 0
	OS.low_processor_usage_mode = false
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var camera := Camera3D.new()
	camera.position = CAMERA
	camera.rotation_degrees.x = -13.0
	camera.fov = 60.0
	root.add_child(camera)
	camera.make_current()
	var light := DirectionalLight3D.new()
	light.rotation_degrees = Vector3(-52, 38, 0)
	light.shadow_enabled = false
	root.add_child(light)
	print("TREE_BENCH procedural=", procedural, " renderer=", RenderingServer.get_current_rendering_method(),
		" gpu=", RenderingServer.get_video_adapter_name(), " viewport=", root.size,
		" vsync=", DisplayServer.window_get_vsync_mode(), " shadows=off warmup=", WARMUP,
		" samples=", SAMPLES, " camera=", CAMERA, " pitch=-13 fov=60 spacing=6m depth=12..480m")
	var counts := [0, 0, 0, 0]
	var groups := [PackedVector3Array(), PackedVector3Array(), PackedVector3Array(), PackedVector3Array()]
	# 平行街道，沿街每 6 米种一棵。按相机距离一次性分组，计时不含模型加载及实例上传。
	for depth in range(12, 481, 6):
		for street in range(-6, 7):
			for side: int in [-1, 1]:
				var x := street * 48 + side * 6
				if absi(x) > 0.72 * depth:
					continue
				var pos := Vector3(x, 0, -depth)
				var d := CAMERA.distance_to(pos)
				var level := SidewalkPropBuilder._lod_for_distance(d, -1, SPECIES, generator.instance_scale(SPECIES, 0, pos))
				groups[level].append(pos)
				counts[level] += 1
	var triangles := 0
	for level in 4:
		var per_tree := _batch(level, groups[level])
		if per_tree <= 0:
			push_error("LOD%d 无有效网格" % level)
			quit(1)
			return
		triangles += per_tree * int(counts[level])
	print("TREE_BENCH counts=", counts, " base_triangles=", triangles)
	for i in WARMUP:
		await RenderingServer.frame_post_draw
	var samples := PackedFloat64Array()
	var start := Time.get_ticks_usec()
	var last := start
	for i in SAMPLES:
		await RenderingServer.frame_post_draw
		var now := Time.get_ticks_usec()
		samples.append((now - last) / 1000.0)
		last = now
	samples.sort()
	var primitives := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_PRIMITIVES_IN_FRAME)
	var calls := RenderingServer.get_rendering_info(RenderingServer.RENDERING_INFO_TOTAL_DRAW_CALLS_IN_FRAME)
	print("TREE_BENCH mean_ms=%.3f median_ms=%.3f p95_ms=%.3f fps=%.1f primitives=%d calls=%d" % [
		(last - start) / (1000.0 * SAMPLES), samples[SAMPLES / 2], samples[ceili(SAMPLES * 0.95) - 1],
		SAMPLES * 1000000.0 / (last - start), primitives, calls])
	quit(0 if primitives > 0 and calls > 0 else 1)


func _batch(level: int, positions: PackedVector3Array) -> int:
	var mesh := generator.mesh_for(SPECIES, level)
	if procedural and level < 2:
		mesh = PropMeshFactory.ProceduralTreeMesh.build(SPECIES, level).mesh()
	if mesh == null or positions.is_empty():
		return 0
	var batch := MultiMesh.new()
	batch.transform_format = MultiMesh.TRANSFORM_3D
	batch.use_colors = true
	batch.mesh = mesh
	batch.instance_count = positions.size()
	var offset := generator.mesh_offset(SPECIES, level)
	var rng := RandomNumberGenerator.new()
	rng.seed = 111 + level
	for i in positions.size():
		var pos := positions[i]
		var size := generator.instance_scale(SPECIES, level, pos)
		var basis := Basis(Vector3.UP, rng.randf() * TAU).scaled(Vector3.ONE * size)
		batch.set_instance_transform(i, Transform3D(basis, pos - basis * offset))
		batch.set_instance_color(i, generator.instance_tint(SPECIES, pos))
	var node := MultiMeshInstance3D.new()
	node.multimesh = batch
	node.material_override = generator.material_for(SPECIES, 2 if procedural else level)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(node)
	var triangles := 0
	for surface in mesh.get_surface_count():
		var indices := mesh.surface_get_array_index_len(surface)
		triangles += (indices if indices > 0 else mesh.surface_get_array_len(surface)) / 3
	print("TREE_BENCH lod=", level, " mesh=", mesh.resource_path, " surfaces=", mesh.get_surface_count(),
		" tris_per_tree=", triangles, " bounds=", mesh.get_aabb().size)
	return triangles
