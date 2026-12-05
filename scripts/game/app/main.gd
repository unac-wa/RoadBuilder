extends RoadBuilderInput

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=scene_part7_bootstrap|extends=main_input.gd|deps=main_input.gd,sim_world.gd,sim_view.gd,signal_router.gd,build_mode.gd,build_constraint.gd,road_replace.gd,road_preset.gd,point_util.gd|callers=none_root_node3d|risk=4
#@ai:split=part7/7|prev=main_input.gd|parts=gizmo/marker_factory.gd,main_base.gd,view/selection_presenter.gd,view/marking_popup.gd,main_ui.gd,main_input.gd
#@ai:tags=ready,bootstrap,process,preview,measure,hover,signal,phase,timing,monitor,junction.design,preset,replace,probe
# @AI:INVARIANT every interaction handler lives in main_input.gd (part 6); this part boots and ticks
# @AI:INVARIANT _process order: autosave -> sim -> signal UI -> shadow range -> hover pick

# @AI:VAR exported scene tuning; the main.tscn root is the only instance
@export_group("Debug")
# @AI:VAR log switch + frame probe: the probe prints one CPU/GPU split line every 2 s
@export var log_enabled := true
@export var perf_probe := false
# @AI:VAR boot content: the demo network fills a scene that has no default save
@export var spawn_demo_network := true

@export_group("UI")
# @AI:VAR readout throttles: monitor rows and FPS at 4 Hz, the plan refills only on a real change
@export var signal_ui_interval := 0.25
@export var perf_ui_interval := 0.25

# @AI:VAR sim controller: owns the lane table and the fixed-step systems
var sim_world: SimWorld = null

# @AI:VAR sim view: one MultiMesh of placeholder boxes, read only over the store
var sim_view: SimView = null

# @AI:VAR signal panel cache: last pushed node + timings, so an unchanged plan is never repushed
var _signal_ui_timer := 0.0
var _perf_ui_timer := 0.0
var _signal_last_node := -2
var _signal_last_phases := PackedVector3Array()

# @AI:VAR frame probe accumulators: reset by _probe_flush on every report
const PERF_PROBE_INTERVAL_MS := 2000
const PERF_SPIKE_USEC := 3000
var _probe_main_usec := 0
var _probe_sim_usec := 0
var _probe_frames := 0
var _probe_last_ms := 0

# @AI:VAR preset lookup cache: id -> card, rebuilt lazily and dropped when a card is added
var _preset_by_id: Dictionary[String, RoadPreset] = {}


# @AI:BLOCK tags=ready,bootstrap
# @AI:FN entry: build world -> graph -> builder -> hud -> markers -> demo -> initial sync
# @AI:WHY builder.setup before hud.connect: rebuild must exist before any slider emit
func _ready() -> void:
	Log.set_enabled(log_enabled)
	Log.info("app start", "main", "_ready")
	# @AI:WHY before any save load: migration_enabled and the capture thresholds must exist first
	JunctionConfig.load_from_disk()
	_setup_world()
	graph = RoadGraph.new()
	graph.name = "RoadGraph"
	add_child(graph)
	builder = RoadMeshBuilder.new()
	builder.name = "RoadMeshBuilder"
	add_child(builder)
	builder.setup(graph)
	# @AI:WHY after builder.setup: the first mesh_rebuilt fills the curve cache the footprint samples
	_area_builder = RoadAreaBuilder.new()
	_area_builder.name = "RoadAreaBuilder"
	add_child(_area_builder)
	_area_builder.setup(graph, builder)
	# @AI:WHY after the area builder: props sample the sidewalk footprint it publishes
	_prop_builder = SidewalkPropBuilder.new()
	_prop_builder.name = "SidewalkPropBuilder"
	add_child(_prop_builder)
	_prop_builder.setup(graph, builder)
	# @AI:WHY after builder.setup: the curve cache must exist before the lane table is built
	sim_world = SimWorld.new()
	sim_world.name = "SimWorld"
	add_child(sim_world)
	sim_world.setup(graph, Callable(builder, "get_edge_curve"))
	sim_view = SimView.new()
	sim_view.name = "SimView"
	add_child(sim_view)
	sim_view.setup(sim_world)
	# @AI:WHY topology reads the builder curve cache: one split path for auto junction and tools
	_topology = RoadTopology.new(graph, Callable(builder, "get_edge_curve"), Callable(builder, "query_edges_near_segment"))
	# @AI:VAR eyedropper: road only registry today, other object types just register_target
	_eyedropper = EyedropperTool.new()
	_eyedropper.registry = PickRegistry.road_defaults()
	_eyedropper.setup(graph, builder)
	hud = RoadHUD.new()
	hud.name = "HUD"
	add_child(hud)
	_setup_markers()
	_connect_hud()
	graph.changed.connect(_on_graph_changed)
	# @AI:WHY boot slot first: a saved default scene must win over the demo network
	if not _try_load_default_slot() and spawn_demo_network:
		_create_demo_network()
	_push_default_params()
	_update_markers()
	_update_info()
	_sync_history_buttons()
	Log.info("app ready nodes=%d edges=%d" % [graph.nodes.size(), graph.edges.size()], "main", "_ready")


# @AI:BLOCK tags=hud.wiring,signal
# @AI:FN <=_ready ; one-to-one wiring: every hud.gd signal has exactly one handler in parts 2-7
# @AI:WHY lives in the last part: a base class cannot reference handlers declared only in subclasses
# @AI:WHY table: the pairs come from signal_router.gd, the connect loop stays here so every
# @AI:WHY hud_base.gd @AI:SIG line keeps naming this function as the single connector
func _connect_hud() -> void:
	for binding in HudSignalRouter.bindings(hud, self):
		binding.sig.connect(binding.handler)


# @AI:FN <=engine loop ; probe wrapper: the frame body keeps its early returns
func _process(delta: float) -> void:
	var start := Time.get_ticks_usec()
	_process_frame(delta)
	if perf_probe:
		var elapsed := Time.get_ticks_usec() - start
		_probe_main_usec += elapsed
		_probe_frames += 1
		if elapsed >= PERF_SPIKE_USEC:
			print("PERF SPIKE main %.2fms tool=%d orbit=%s" % [elapsed / 1000.0, _tool, str(camera_rig.is_orbiting())])
		_probe_flush()


# @AI:FN <=_process ; one line per 2 s: this script / sim / engine process / draw load
func _probe_flush() -> void:
	var now := Time.get_ticks_msec()
	if now - _probe_last_ms < PERF_PROBE_INTERVAL_MS:
		return
	var frames := maxi(_probe_frames, 1)
	var main_ms := float(_probe_main_usec) / float(frames) / 1000.0
	var sim_ms := float(_probe_sim_usec) / float(frames) / 1000.0
	print("PERF fps=%d main=%.2fms sim=%.2fms process=%.2fms draws=%d prims=%d" % [
		Engine.get_frames_per_second(),
		main_ms,
		sim_ms,
		Performance.get_monitor(Performance.TIME_PROCESS) * 1000.0,
		int(Performance.get_monitor(Performance.RENDER_TOTAL_DRAW_CALLS_IN_FRAME)),
		int(Performance.get_monitor(Performance.RENDER_TOTAL_PRIMITIVES_IN_FRAME))])
	_probe_last_ms = now
	_probe_main_usec = 0
	_probe_sim_usec = 0
	_probe_frames = 0


# @AI:BLOCK tags=process,preview,hover,measure
# @AI:FN <=_process ; per-frame hover + build preview (no graph writes)
# @AI:WHY gui_get_hovered_control gates the ray: mouse over HUD must not move 3D preview
func _process_frame(_delta: float) -> void:
	if hud == null or camera_rig == null:
		return
	# @AI:WHY first: autosave keeps ticking even while the cursor is over the HUD
	_tick_autosave()
	# @AI:WHY before the hover gate: the sim clock must keep running while the cursor rests
	if sim_world != null:
		var sim_start := Time.get_ticks_usec()
		sim_world.advance(_delta)
		sim_view.sync(_delta)
		if perf_probe:
			var sim_usec := Time.get_ticks_usec() - sim_start
			_probe_sim_usec += sim_usec
			if sim_usec >= PERF_SPIKE_USEC:
				print("PERF SPIKE sim %.2fms cars=%d" % [sim_usec / 1000.0, sim_world.vehicles.count()])
	# @AI:WHY before the hover early return: the signal panel must refresh while the cursor rests
	_tick_signal_ui(_delta)
	# @AI:WHY before the hover gate: wheel zoom must refit the shadow range while the cursor stands still
	_sync_shadow_range()
	# @AI:WHY middle-drag turns the cursor into a drag handle: a pick sweep per frame is the main cost
	if camera_rig.is_orbiting():
		if _hover_marker.visible:
			_hover_marker.visible = false
		return
	# @AI:WHY idle gate: a still cursor over a still camera must not sweep every polyline each frame
	if not _hover_stale():
		return
	var blocked := get_viewport().gui_get_hovered_control() != null
	var hit := PointHit.miss() if blocked else _mouse_ground_point()
	# @AI:VAR preview start: staged curve head, chain anchor, pending split or the first transition arm
	var preview_from := _preview_origin() if _tool == RoadHUD.Tool.BUILD else Vector3.INF
	if hit.is_hit() and preview_from.is_finite():
		var target := _snap_target(hit.point)
		# @AI:WHY one resolver: the ghost and the landed click share the same snap and constraints
		var destination := graph.nodes[target] if target != -1 else _settle_build_point(hit.point, target)
		var ghost := _build_preview_points(preview_from, destination)
		if ghost.is_empty():
			_hide_curve_preview()
			_update_preview(preview_from, destination)
		else:
			# @AI:WHY curved ghost: an arc must not be previewed as a straight box
			_preview.visible = false
			_update_curve_preview(ghost, _build_width())
			# @AI:WHY curve modes measure the chord: the cursor is the running end point
			_update_measure(preview_from, destination)
	else:
		_preview.visible = false
		_hide_curve_preview()
		hud.set_measure("")
	if _tool == RoadHUD.Tool.LINE and builder != null and not blocked:
		# @AI:WHY every frame: the vertex under the cursor must follow the mouse like a handle
		var anchor: Dictionary = {}
		var paint: PaintMark = null
		if hit.is_hit():
			anchor = builder.pick_paint_anchor(hit.point, anchor_pick)
			if anchor.is_empty():
				paint = builder.pick_marking(hit.point, mark_pick)
		# @AI:WHY popup mark: the clicked paint keeps its cyan band while the editor is open
		if paint == null:
			paint = _popup_mark
		builder.set_hover_anchor(anchor)
		builder.set_hover_paint(paint)
		_sync_marking_hover_visual(paint)
	if hit.is_hit() and _tool != RoadHUD.Tool.LINE:
		# @AI:WHY delete snaps the ring onto the node it would erase: the dozer has no ribbon
		var hover_point := _snap_point(hit.point)
		if _tool == RoadHUD.Tool.DELETE:
			var dozer_node := graph.nearest_node(hit.point, node_pick)
			if dozer_node != -1:
				hover_point = graph.nodes[dozer_node]
		_hover_marker.visible = true
		_hover_marker.position = hover_point + Vector3(0.0, HOVER_LIFT, 0.0)
	else:
		_hover_marker.visible = false
	_update_gizmo_hover(hit, blocked)
	# @AI:VAR eyedropper hover: ribbon highlight only, the graph stays untouched
	if _tool == RoadHUD.Tool.EYEDROPPER and builder != null:
		builder.set_selected_edge(_eyedropper.probe_edge(hit.point) if hit.is_hit() and _eyedropper != null else -1)


# @AI:VAR orbit cadence: while the camera moves the cursor stands still, so the pick sweep runs every second frame
const HOVER_ORBIT_STRIDE := 2


# @AI:FN <=_process ; repick gate: cursor, camera pose, view size, shift and graph edits invalidate
# @AI:WHY a full pick sweep per idle frame costs more than the whole hover readout is worth
func _hover_stale() -> bool:
	var camera := camera_rig.get_camera()
	var cam_xf := camera.global_transform if camera != null else Transform3D()
	var view := get_viewport().get_visible_rect().size
	var px := get_viewport().get_mouse_position()
	var shift := Input.is_key_pressed(KEY_SHIFT)
	var still := not _hover_dirty and px == _hover_px and shift == _hover_shift and view == _hover_view
	if still and cam_xf == _hover_cam:
		_hover_orbit_skip = 0
		return false
	# @AI:WHY camera only: on a skipped frame the last pick is still in range, so reuse it
	if still:
		_hover_orbit_skip += 1
		_hover_cam = cam_xf
		if _hover_orbit_skip % HOVER_ORBIT_STRIDE != 0:
			return false
	_hover_orbit_skip = 0
	_hover_dirty = false
	_hover_px = px
	_hover_shift = shift
	_hover_view = view
	_hover_cam = cam_xf
	return true


# @AI:FN <=_process ; ghost box between chain anchor and cursor/nearest node
func _update_preview(from: Vector3, to: Vector3) -> void:
	var delta := to - from
	var length := delta.length()
	if length < PREVIEW_MIN_LENGTH:
		_preview.visible = false
		hud.set_measure("")
		return
	_preview.visible = true
	_preview.position = (from + to) * 0.5 + Vector3(0.0, PREVIEW_LIFT, 0.0)
	_preview.rotation.y = atan2(delta.x, delta.z)
	_preview.scale = Vector3(_build_width() * PREVIEW_WIDTH_RATIO, 1.0, length)
	_update_measure(from, to)


# @AI:FN <=_update_preview ; live length + bearing readout while a leg is previewed
func _update_measure(from: Vector3, to: Vector3) -> void:
	var delta := to - from
	var length := Vector2(delta.x, delta.z).length()
	var bearing := fposmod(rad_to_deg(atan2(delta.x, delta.z)), 360.0)
	var suffix := ("  ·  Shift 吸附 %d°" % int(angle_snap_step_deg)) if Input.is_key_pressed(KEY_SHIFT) else ""
	hud.set_measure("长度 %.1f m  ·  方位 %.1f°%s" % [length, bearing, suffix])


# @AI:FN <=hud.build_mode_changed ; switching mode drops the pending transition pick
func _on_build_mode_changed(mode: int) -> void:
	_build_mode = clampi(mode, 0, BuildMode.COUNT - 1)
	_hover_dirty = true
	_transition_first = {}
	_cancel_chain()
	_update_info()
	hud.set_info("建造模式: %s\n%s" % [BuildMode.LABELS[_build_mode], BuildMode.TIPS[_build_mode]])


# @AI:FN <=hud.build_constraint_toggled ; live toggle, the next preview already honours it
func _on_build_constraint_toggled(kind: int, on: bool) -> void:
	_hover_dirty = true
	_build_constraints.set_on(kind, on)
	var hint := _build_constraints.hint()
	hud.set_info(hint if not hint.is_empty() else "约束已全部关闭,落点自由")


# @AI:FN <=hud.build_constraint_value_changed ; angle and spacing live values
func _on_build_constraint_value_changed(kind: int, value: float) -> void:
	_hover_dirty = true
	if kind == BuildConstraint.Kind.FIXED_ANGLE:
		_build_constraints.set_angle(value)
	else:
		_build_constraints.set_distance(value)


# @AI:FN <=hud.preserve_curves_toggled ; off restores the legacy nearby-node weld only
# @AI:WHY short arm absorb is no longer gated: this switch only protects a road from being bent
func _on_preserve_curves_toggled(on: bool) -> void:
	preserve_curves = on
	if on:
		hud.set_info("已开启曲线保护: 新建道路只做精确切分,不改动现有道路走向")
	else:
		hud.set_info("已关闭曲线保护: 路口会把相近节点焊接在一起")


# @AI:FN <=hud.road_preset_selected ; the chosen card becomes the next road template
func _on_road_preset_selected(preset_id: String) -> void:
	var preset := _find_preset(preset_id)
	if preset == null:
		return
	_set_build_preset(preset)
	_hover_dirty = true
	hud.set_values(preset.width, preset.sidewalk_left, preset.sidewalk_right)
	_update_info()
	hud.set_info("已选用 %s · %s\n左键放置同参数道路" % [preset.name, preset.summary()])


# @AI:FN <=_on_road_preset_selected, _on_replace_preset_selected ; id lookup over a lazy cache
# @AI:WHY cache: the bar list is stable between card edits, a rescan per dropdown pick is wasted work
func _find_preset(preset_id: String) -> RoadPreset:
	if _preset_by_id.is_empty():
		for preset in hud.build_presets():
			_preset_by_id[preset.id] = preset
	return _preset_by_id.get(preset_id, null)


# @AI:FN <=hud.road_preset_save_requested ; current selection or defaults become a card
func _on_road_preset_save_requested() -> void:
	var stamp := "自定义 %d" % (Time.get_ticks_msec() % 1000)
	var preset: RoadPreset
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		preset = RoadPreset.from_edge(graph.edges[_selected_edge], stamp, RoadPreset.CATEGORY_CUSTOM)
	else:
		preset = RoadPreset.from_defaults(_road_defaults, null, stamp, RoadPreset.CATEGORY_CUSTOM)
	hud.add_build_preset(preset)
	# @AI:WHY invalidate: the new card must be visible to the next dropdown pick
	_preset_by_id.clear()
	_set_build_preset(preset)
	hud.set_info("已保存预设 %s,并设为当前道路类型" % preset.name)


# @AI:FN <=hud.replace_mode_toggled ; arms click and box replacement, drops line picks
func _on_replace_mode_toggled(on: bool) -> void:
	_replace_active = on
	_line_first = {}
	_popup_mark = null
	hud.close_marking_popup()
	# @AI:WHY seed the first card: arming the mode must not require a dropdown pick first
	if on and _replace_preset == null:
		var presets := hud.build_presets()
		if not presets.is_empty():
			_replace_preset = presets[0]
	if builder != null:
		builder.set_pending_anchor({})
		builder.set_hover_anchor({})
	_update_info()


# @AI:FN <=hud.replace_preset_selected ; target type applied by every replacement
func _on_replace_preset_selected(preset_id: String) -> void:
	var preset := _find_preset(preset_id)
	if preset == null:
		return
	_replace_preset = preset
	hud.set_info("替换目标: %s · %s" % [preset.name, preset.summary()])


# @AI:FN <=hud.replace_keep_width_toggled ; width policy of the replacement
func _on_replace_keep_width_toggled(on: bool) -> void:
	_replace_keep_width = on
	hud.set_info("替换时保留原道路宽度" if on else "替换时按目标类型改写宽度")


# @AI:BLOCK tags=junction.design,guide.line,channelization,wait.area
# @AI:FN <=hud.junction_guide_edit_toggled ; arms the 3D lane endpoint dots of this junction
func _on_junction_guide_edit_toggled(on: bool) -> void:
	_cancel_guide_click()
	set_guide_edit(on)
	if on:
		hud.set_info("编辑导向连线: 点击进口车道端点小球选中源,再点绿色目标建立对接、点橙色目标删除对接\n仅供车流模拟使用,不绘制路面标线;右键或 Esc 取消")
	else:
		_update_info()


# @AI:FN <=hud.junction_guide_clear_requested ; drops every lane link of this junction
# @AI:WHY restore the arrows too: without a link the lane arrow must fall back to AUTO, not keep the old icon
func _on_junction_guide_clear_requested() -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	var design := graph.get_junction_design(_selected_node)
	if design == null or design.guide_overrides.is_empty():
		return
	_begin_edit()
	var lanes: Array[Vector2i] = []
	for row in design.guide_overrides:
		var lane := Vector2i(int(row.x), int(row.y))
		if not lanes.has(lane):
			lanes.append(lane)
	design.guide_overrides.clear()
	graph.set_junction_design(_selected_node, design)
	for lane in lanes:
		graph.set_lane_arrow(lane.x, lane.y, Lane.Arrow.AUTO)
	# @AI:WHY clearing propagates too: a downstream lane without links must reset its upstream arrow
	_propagate_guide_arrows_upstream(lanes)
	_end_edit("junction.guide.clear")
	_cancel_guide_click()
	_update_info()
	hud.set_info("已清除本交口全部导向连线")


# @AI:FN <=hud.junction_channel_changed ; right-turn channelization of one arm
func _on_junction_channel_changed(edge: int, enabled: bool, lane_width: float, taper: float, island_width: float) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_begin_edit()
	var design := graph.get_or_create_junction_design(_selected_node)
	if design == null:
		_end_edit("junction.design")
		return
	design.set_channelization(edge, enabled, lane_width, taper, island_width)
	graph.set_junction_design(_selected_node, design)
	_end_edit("junction.design")
	_update_info()


# @AI:FN <=hud.junction_wait_changed ; wait area kind + depth + offset of one arm
func _on_junction_wait_changed(edge: int, kind: int, length: float, offset: float) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_begin_edit()
	var design := graph.get_or_create_junction_design(_selected_node)
	if design == null:
		_end_edit("junction.design")
		return
	design.set_wait_area(edge, kind, length, offset)
	graph.set_junction_design(_selected_node, design)
	_end_edit("junction.design")
	_update_info()


# @AI:BLOCK tags=signal,phase,timing,monitor
# @AI:FN <=_process ; throttled monitor rows, then a plan refill only on a real change
# @AI:WHY compare node + timings: pushing the plan every tick would overwrite an unsaved row draft
# @AI:WHY throttle the poll: the plan lookup allocates a row array, 4 Hz is below human notice
func _tick_signal_ui(delta: float) -> void:
	if sim_world == null or hud == null:
		return
	_perf_ui_timer += delta
	if _perf_ui_timer >= perf_ui_interval:
		_perf_ui_timer = 0.0
		hud.set_perf_stats(Engine.get_frames_per_second(), sim_world.vehicles.count())
	_signal_ui_timer += delta
	if _signal_ui_timer < signal_ui_interval:
		return
	_signal_ui_timer = 0.0
	hud.set_signal_monitor(sim_world.signal_statuses())
	var node := -1
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		node = _selected_node
	var timings := PackedVector3Array()
	if node >= 0:
		timings = sim_world.signal_phase_timings(node)
	if node == _signal_last_node and timings == _signal_last_phases:
		return
	_signal_last_node = node
	_signal_last_phases = timings
	hud.set_signal_plan(node, timings)


# @AI:FN <=hud.signal_phase_saved ; writes the core timing table, then repushes this node
func _on_signal_phase_saved(node_id: int, phase_index: int, green: float, yellow: float, red: float) -> void:
	if sim_world == null:
		return
	if not sim_world.set_signal_phase_timing(node_id, phase_index, green, yellow, red):
		hud.set_info("该路口没有可编辑的信号机")
		return
	hud.set_info("已保存路口 #%d 相位 %d 配时" % [node_id, phase_index + 1])
	var timings := sim_world.signal_phase_timings(node_id)
	_signal_last_node = node_id
	_signal_last_phases = timings
	hud.set_signal_plan(node_id, timings)
