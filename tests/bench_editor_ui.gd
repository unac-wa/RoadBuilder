# PowerShell，在项目目录中启动独立终端，替换 godot 为 Godot 4.7 可执行文件。
# $env:APPDATA = Join-Path $env:TEMP ('roadbuilder-ui-bench-' + [guid]::NewGuid())
# godot --path . --windowed --disable-vsync --resolution 1920x1080 --script res://tests/bench_editor_ui.gd
extends SceneTree

const SAMPLE_COUNT := 300
const APPDATA_PREFIX := "roadbuilder-ui-bench-"


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if not _uses_isolated_appdata():
		push_error("请按脚本开头的命令为本次测试设置独立的 APPDATA。")
		quit(1)
		return
	if DisplayServer.get_name() == "headless":
		push_error("UI 性能测试需要图形窗口和实际渲染帧。")
		quit(1)
		return

	var scene = load("res://scenes/main.tscn").instantiate()
	scene.log_enabled = false
	scene.autosave_idle_msec = 100000000
	root.add_child(scene)
	await _warm_up(100)

	scene._selected_edge = scene.graph.edges.keys()[0]
	scene._selected_lane = 0
	scene._update_markers()
	scene._update_info()
	await _warm_up(8)
	await RenderingServer.frame_post_draw

	var samples := PackedFloat64Array()
	var started := Time.get_ticks_usec()
	var last := started
	for frame in SAMPLE_COUNT:
		if frame % 25 == 0:
			scene._on_lane_selected((frame / 25) % 2)
		await process_frame
		last = _record_frame(samples, last)
	_print_stats("BENCH", samples, last - started, " viewport=%s" % root.size)

	samples.clear()
	started = Time.get_ticks_usec()
	last = started
	for frame in SAMPLE_COUNT:
		scene._preview_parameter(&"lane_width", 0, 3.0 + sin(frame * 0.1))
		await process_frame
		last = _record_frame(samples, last)
	_print_stats("DRAG", samples, last - started)
	scene._end_parameter_preview()

	scene._set_tool(scene.hud.Tool.SELECT)
	scene._on_clear_requested()
	var graph = scene.graph
	var ids := []
	for y in 15:
		for x in 18:
			var intersection = graph.add_node(Vector3(x * 36 - 300, 0, y * 36 - 250))
			ids.append(intersection)
			if x > 0:
				graph.add_edge(ids[-2], intersection)
			if y > 0:
				graph.add_edge(ids[-19], intersection)
	await _warm_up(400)
	print("GRID edges=", graph.edges.size(), " cars=", scene.sim_world.vehicles.count(),
		" resolution=", root.size)

	scene._selected_edge = graph.edges.keys()[200]
	scene._selected_lane = 0
	scene._update_info()
	scene._update_markers()
	await _warm_up(35)

	var counts := [0, 0]
	scene.builder.mesh_rebuilt.connect(func(): counts[0] += 1)
	graph.changed.connect(func(): counts[1] += 1)
	var latency := PackedFloat64Array()
	samples.clear()
	started = Time.get_ticks_usec()
	last = started
	for frame in SAMPLE_COUNT:
		var sent := Time.get_ticks_usec()
		scene._preview_parameter(&"lane_width", 0, 3.0 + sin(frame * 0.1))
		await RenderingServer.frame_post_draw
		last = _record_frame(samples, last)
		latency.append((last - sent) / 1000.0)
		await process_frame
	latency.sort()
	_print_stats("GRID drag avg", samples, last - started,
		" rebuilds=%d graph=%d request-to-frame p95=%s" % [counts[0], counts[1], latency[285]])
	scene._end_parameter_preview()
	scene._on_lane_width_changed(0, 4.25)
	await _warm_up(180)
	print("GRID commit rebuilds=", counts[0], " graph=", counts[1])
	quit()


func _uses_isolated_appdata() -> bool:
	var appdata := OS.get_environment("APPDATA").replace("\\", "/").simplify_path().to_lower()
	var temp := OS.get_environment("TEMP").replace("\\", "/").simplify_path().to_lower()
	var user_data := ProjectSettings.globalize_path("user://").simplify_path().to_lower()
	return (not temp.is_empty() and appdata.get_base_dir() == temp
		and appdata.get_file().begins_with(APPDATA_PREFIX) and user_data.begins_with(appdata + "/"))


func _warm_up(frames: int) -> void:
	for frame in frames:
		await process_frame


func _record_frame(samples: PackedFloat64Array, last: int) -> int:
	var now := Time.get_ticks_usec()
	samples.append((now - last) / 1000.0)
	return now


func _print_stats(label: String, samples: PackedFloat64Array, elapsed: int, details := "") -> void:
	samples.sort()
	print(label, " fps=", SAMPLE_COUNT * 1000000.0 / elapsed,
		" p50=", samples[150], " p95=", samples[285], details)
