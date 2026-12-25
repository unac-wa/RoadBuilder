extends RoadBuilderInput

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part7_bootstrap|extends=main_input.gd|deps=main_input.gd,sim_world.gd,sim_view.gd,signal_router.gd,point_util.gd,build_hint.gd,build_bus.gd|callers=none_root_node3d|risk=4
#@ai:split=part7/7|prev=main_input.gd|parts=gizmo/marker_factory.gd,main_base.gd,view/selection_presenter.gd,view/marking_popup.gd,main_ui.gd,main_input.gd
#@ai:tags=ready,scene.node,bootstrap,process,preview,preview.camera,measure,hover,signal,phase,timing,monitor,junction.design,probe
# @AI:INVARIANT interaction handlers live in parts 5-6; this part boots, ticks, and owns the sim panel
# @AI:INVARIANT _process order: autosave -> sim -> signal UI -> shadow range -> hover pick
# @AI:INVARIANT _ready renders one frame of ground and sky before any graph is built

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

# @AI:VAR sim controller from main.tscn: owns the lane table and the fixed-step systems
@onready var sim_world: SimWorld = %SimWorld

# @AI:VAR sim view from main.tscn: one MultiMesh of placeholder boxes, read only over the store
@onready var sim_view: SimView = %SimView

# @AI:VAR boot gate: false while _ready waits for the first rendered frame
var _boot_done := false
# Refresh editor data on selection or network changes, keep the live countdown separate.
var _signal_ui_timer := 0.0
var _perf_ui_timer := 0.0
var _signal_last_node := -2
var _signal_revision := -1
var _lamp_revision := -1
var _signal_lane_version := -1
var _signal_rows: Array[Dictionary] = []

# @AI:VAR frame probe accumulators: reset by _probe_flush on every report
const PERF_PROBE_INTERVAL_MS := 2000
const PERF_SPIKE_USEC := 3000
var _probe_main_usec := 0
var _probe_sim_usec := 0
var _probe_frames := 0

var _probe_last_ms := 0


# @AI:BLOCK tags=ready,bootstrap,scene.node
# @AI:FN entry: children self-init -> ground/topology/markers/hud -> one rendered frame -> graph build
# @AI:WHY hud.connect last: the children own their setup now, main only wires hud after they finished
func _ready() -> void:
	Log.set_enabled(log_enabled)
	Log.info("app start", "main", "_ready")
	# @AI:WHY before any save load: migration_enabled and the capture thresholds must exist first
	JunctionConfig.load_from_disk()
	_setup_ground()
	add_child(_buildings)
	_buildings.setup(hud.building_panel, builder, graph)
	_buildings.committed.connect(_on_buildings_committed)
	_buildings.sidewalk_requested.connect(_start_sidewalk)
	_history.buildings_restored.connect(_on_buildings_restored)
	# @AI:WHY topology reads the builder curve cache: one split path for auto junction and tools
	_topology = RoadTopology.new(graph, builder.get_edge_curve, builder.query_edges_near_segment)
	# @AI:VAR eyedropper: road only registry today, other object types just register_target
	_eyedropper = EyedropperTool.new()
	_eyedropper.registry = PickRegistry.road_defaults()
	_eyedropper.setup(graph, builder)
	_setup_markers()
	add_child(_bridge_preview)
	HudSurfaceBus.clearance_edited.connect(_on_clearance_edited)
	HudSurfaceBus.pier_edited.connect(_on_pier_edited)
	builder.mesh_rebuilt.connect(_sync_bridge_settings)
	builder.mesh_rebuilt.connect(func() -> void: _hover_dirty = true)
	add_child(_road_overlay)
	get_window().focus_exited.connect(_cancel_pointer_gestures)
	builder.mesh_rebuilt.connect(_sync_road_overlay)
	builder.mesh_rebuilt.connect(_sync_ramp_results)
	builder.set_signal_state_provider(sim_world.signal_state_for)
	builder.mesh_rebuild_rejected.connect(func(reason: String) -> void: hud.set_info(reason))
	_connect_hud()
	hud.wait_controls_changed.connect(_on_wait_controls_changed)
	hud.junction_editor_toggled.connect(_on_junction_editor_toggled)
	hud.junction_setback_changed.connect(_on_junction_setback_changed)
	_setup_build_assist()
	_road_presets = RoadPreset.load_all()
	_publish_road_presets()
	hud.set_save_slots(SaveSlot.list_all())
	graph.changed.connect(_on_graph_changed)
	# @AI:WHY yield: ground, sky and camera reach the screen one frame before the graph is built,
	# a black window would otherwise cover the whole boot
	await get_tree().process_frame
	# @AI:WHY boot slot first: a saved default scene must win over the demo network
	if not _try_load_default_slot() and spawn_demo_network:
		_create_demo_network()
	_push_default_params()
	_update_markers()
	_update_info()
	_sync_history_buttons()
	_boot_done = true
	Log.info("app ready nodes=%d edges=%d" % [graph.nodes.size(), graph.edges.size()], "main", "_ready")


# @AI:FN <=window close ; persist the live session so the next boot reopens it
func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST and _boot_done:
		_save_on_close()


func _start_sidewalk() -> void:
	_set_tool(RoadHUD.Tool.BUILD)
	_switch_build_mode(BuildMode.Kind.STRAIGHT)
	_on_road_preset_selected(RoadPreset.SIDEWALK_ID)


func _on_buildings_committed(before: Dictionary, after: Dictionary, road_before: Variant, road_after: Variant) -> void:
	_history.record_buildings(before, after, road_before as RoadState, road_after as RoadState)
	_mark_unsaved()
	_sync_history_buttons()
	_refresh_network_stats()


func _on_buildings_restored(snapshot: Dictionary) -> void:
	_buildings.restore(snapshot)
	_mark_unsaved()


# @AI:BLOCK tags=hud.wiring,signal
# @AI:FN <=_ready ; one-to-one wiring: every hud.gd signal has exactly one handler in parts 2-7
# @AI:WHY lives in the last part: a base class cannot reference handlers declared only in subclasses
# @AI:WHY table: the pairs come from signal_router.gd, the connect loop stays here so every
# @AI:WHY hud_base.gd @AI:SIG line keeps naming this function as the single connector
func _connect_hud() -> void:
	for binding in HudSignalRouter.bindings(hud, self):
		binding.sig.connect(binding.handler)
	HudBuildBus.road_preset_rename_requested.connect(_rename_road_preset)
	HudBuildBus.road_preset_delete_requested.connect(_delete_road_preset)
	HudSessionBus.speed_requested.connect(sim_world.set_speed_scale)
	HudSessionBus.auto_pause_changed.connect(func(on: bool) -> void: _auto_pause = on)
	HudSessionBus.handles_changed.connect(_set_handles_visible)
	HudSessionBus.inspector_tab_selected.connect(_on_inspector_tab_selected)
	HudLaneBus.lane_insert_position_changed.connect(func(pos: int) -> void: _insert_position = pos)
	HudSurfaceBus.lane_width_lock_changed.connect(_set_width_lock)
	HudLaneBus.lane_order_requested.connect(_reorder_lane)
	HudLaneBus.lane_markings_requested.connect(_open_lane_markings)
	HudLaneBus.presets_requested.connect(_load_lane_presets)
	HudLaneBus.preset_save_requested.connect(_save_lane_preset)
	HudLaneBus.preset_delete_requested.connect(_delete_lane_preset)
	HudLaneBus.preview_requested.connect(_preview_parameter)
	HudLaneBus.preview_ended.connect(_end_parameter_preview)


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
	# @AI:WHY gate: the first rendered frame runs before the graph exists, tools must not read it
	if not _boot_done:
		return
	# @AI:WHY first: autosave keeps ticking even while the cursor is over the HUD
	_flush_shape_preview()
	if not _shape_drag_active() and not hud.is_dragging_wait_curve():
		_buildings.refresh_roads()
	_tick_autosave()
	if _radial_pending and not _radial_shown and Time.get_ticks_msec() - _right_press_time >= 300:
		_open_context_wheel()
	# @AI:WHY before the hover gate: the sim clock must keep running while the cursor rests
	if sim_world != null:
		var sim_start := Time.get_ticks_usec()
		if not _auto_pause or not _editing_active():
			sim_world.advance(_delta)
		else:
			sim_world.refresh_paused_network()
		sim_view.sync(_delta)
		if _lamp_revision != sim_world.signals.lamp_revision:
			_lamp_revision = sim_world.signals.lamp_revision
			builder.refresh_signal_states()
		if perf_probe:
			var sim_usec := Time.get_ticks_usec() - sim_start
			_probe_sim_usec += sim_usec
			if sim_usec >= PERF_SPIKE_USEC:
				print("PERF SPIKE sim %.2fms cars=%d" % [sim_usec / 1000.0, sim_world.vehicles.count()])
	# @AI:WHY before the hover early return: the signal panel must refresh while the cursor rests
	_tick_signal_ui(_delta)
	if hud.is_junction_editor_open():
		return
	# @AI:WHY before the hover gate: wheel zoom must refit the shadow range while the cursor stands still
	_sync_shadow_range()
	# @AI:WHY camera motion and orbit both own the view: the hover readout is unreadable while the view
	# @AI:WHY glides, and the pick sweep is the only per-frame cost that mouse motion added to a pan
	var cam := camera_rig.get_camera()
	var cam_xf := cam.global_transform if cam != null else Transform3D()
	var cam_moving := cam_xf != _hover_cam_seen
	_hover_cam_seen = cam_xf
	if _tool == RoadHUD.Tool.BUILDING:
		_hover_marker.hide()
		if cam_moving or _hover_stale():
			var hit := GroundProbe.ground_point_at(cam, get_viewport().get_mouse_position())
			var free := get_viewport().gui_get_hovered_control() == null and not camera_rig.is_orbiting()
			_buildings.hover(PointUtil.point_to_xz(hit.point) if free and hit.is_hit() else Vector2.INF)
		return
	if camera_rig.is_orbiting() or cam_moving:
		# @AI:WHY dirty: the first frame the view settles must repick at the new pose
		_hover_dirty = true
		if _hover_marker.visible:
			_hover_marker.visible = false
		# @AI:WHY ghost follows the view: the same cursor lands on new ground while the camera glides
		if _tool == RoadHUD.Tool.BUILD:
			var moving_blocked := get_viewport().gui_get_hovered_control() != null
			_refresh_build_ghost(PointHit.miss() if moving_blocked else _aim_point())
		return
	# @AI:WHY idle gate: a still cursor over a settled view must not sweep every polyline each frame
	if not _hover_stale():
		return
	var blocked := get_viewport().gui_get_hovered_control() != null
	var hit := PointHit.miss() if blocked else _aim_point()
	# @AI:VAR preview start: staged curve head, chain anchor, pending split or the first transition arm
	_refresh_build_ghost(hit)
	if _tool == RoadHUD.Tool.SELECT and not blocked:
		var index := _lane_at(hit.point) if hit.is_hit() and not hud.is_markings_open() else -1
		if index != _hover_lane_index:
			_hover_lane_index = index
			_on_lane_hovered(index)
			HudLaneBus.lane_hover_changed.emit(index)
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
		var hover_lift := hit.point.y
		if _tool == RoadHUD.Tool.DELETE:
			var dozer_node := graph.nearest_node(hit.point, node_pick)
			if dozer_node != -1:
				hover_point = graph.nodes[dozer_node]
				hover_lift = graph.get_node_height(dozer_node)
		_hover_marker.visible = true
		# @AI:WHY 抬到命中层: 高架路面上的 hover 环必须贴着路面, 而不是被压在桥下
		_hover_marker.position = hover_point + Vector3(0.0, hover_lift + HOVER_LIFT, 0.0)
	else:
		_hover_marker.visible = false
	_update_gizmo_hover(hit, blocked)
	# @AI:VAR eyedropper hover: ribbon highlight only, the graph stays untouched
	if _tool == RoadHUD.Tool.EYEDROPPER and builder != null:
		builder.set_selected_edge(_eyedropper.probe_edge(hit.point) if hit.is_hit() and _eyedropper != null else -1)


# @AI:FN <=_process ; build aims at the build bar height, every other tool at the deck under the cursor
# @AI:WHY 建造高度独立于地形: 光标先投到目标标高, 预览与落点才一致
func _aim_point() -> PointHit:
	if _tool == RoadHUD.Tool.BUILD:
		return _build_hit_at(get_viewport().get_mouse_position())
	return _mouse_ground_point()


# @AI:FN <=_process ; repick gate: a still cursor with a clean dirty flag reuses the last pick
# @AI:WHY a full pick sweep per idle frame costs more than the whole hover readout is worth
# @AI:WHY camera motion is not tested here: the caller stands the whole hover pass down while the view moves
func _hover_stale() -> bool:
	var view := get_viewport().get_visible_rect().size
	var px := get_viewport().get_mouse_position()
	var shift := Input.is_key_pressed(KEY_SHIFT)
	if not _hover_dirty and px == _hover_px and shift == _hover_shift and view == _hover_view:
		return false
	_hover_dirty = false
	_hover_px = px
	_hover_shift = shift
	_hover_view = view
	return true


# @AI:FN <=_process_frame ; straight or curved build ghost from the staged origin to the cursor
# @AI:WHY shared: the ghost must update both while the view glides and after it settles
func _refresh_build_ghost(hit: PointHit) -> void:
	if _tool != RoadHUD.Tool.BUILD or not hit.is_hit():
		_preview.visible = false
		_hide_curve_preview()
		if _readout_visible:
			HudBuildBus.readout_hidden.emit()
			_readout_visible = false
			hud.set_measure("")
		return
	var origin := _preview_origin()
	var placement := _resolve_build_point(hit.point)
	if placement.start != null:
		origin = placement.start.position
	var destination := _snap_point(placement.position)
	_preview_height_a = origin.y if placement.start != null else _draft_start_height()
	_preview_height_b = placement.position.y
	var reason := _build_error(placement)
	var hint := ""
	var level := BuildHint.Level.NORMAL
	if placement.curb:
		hint = "吸附路侧人行道"
		level = BuildHint.Level.SNAP
	elif placement.junction >= 0:
		hint = "吸附交口 #%d" % placement.junction
		level = BuildHint.Level.SNAP
	elif placement.node >= 0:
		hint = "吸附节点 #%d" % placement.node
		level = BuildHint.Level.SNAP
	elif placement.edge >= 0:
		hint = "吸附路段 #%d" % placement.edge
		level = BuildHint.Level.SNAP
	elif auto_junction and builder != null:
		var edge := builder.pick_edge_at(destination, edge_pick, _preview_height_b)
		if edge >= 0:
			hint = "路段 #%d · 落点时检查连接" % edge
			level = BuildHint.Level.WARNING
	if placement.ramp != null:
		hint = _ramp_hint(placement, true)
		level = BuildHint.Level.SNAP
	if placement.start != null and placement.start.ramp != null:
		var start_hint := _ramp_hint(placement.start, false)
		hint = start_hint if hint.is_empty() else start_hint + " · " + hint
		level = BuildHint.Level.SNAP
	if not reason.is_empty():
		var ramp_details := hint if placement.ramp != null or (placement.start != null and placement.start.ramp != null) else ""
		hint = "禁止建造 · " + reason
		if not ramp_details.is_empty():
			hint += " · " + ramp_details
		level = BuildHint.Level.ERROR
	var tint := BuildHint.tint(level)
	var material := _preview.material_override as ShaderMaterial
	material.set_shader_parameter(&"base_color", Color(tint, 0.28))
	material.set_shader_parameter(&"rim_color", Color(tint, 0.9))
	var snapped := placement.curb or placement.junction >= 0 or placement.node >= 0 or placement.edge >= 0
	var caption := _build_step_caption(hit.point, snapped)
	if not hint.is_empty():
		caption += "  ·  " + hint
	var camera := camera_rig.get_camera()
	var labels: Array[Dictionary] = []
	var centerline := PackedVector2Array()
	var metrics: Dictionary[String, String] = {}
	var start_marker := Vector2.INF
	if origin.is_finite():
		var start := _snap_point(origin)
		var ghost := _build_preview_points(start, destination, placement.arm)
		# @AI:WHY scratch buffers: preview_segments reads path and skip only, the call allocates its own output
		var path := ghost
		if path.is_empty():
			_preview_path.resize(2)
			_preview_path[0] = start
			_preview_path[1] = destination
			path = _preview_path
		_preview_skip.clear()
		if _chain_anchor >= 0:
			_preview_skip.append(_chain_anchor)
		if _draft_start_node >= 0:
			_preview_skip.append(_draft_start_node)
		if placement.node >= 0:
			_preview_skip.append(placement.node)
		var plan_cuts := reason.is_empty() and not _is_curve_control_step()
		var parts := _chain_tool().preview_segments(path, _preview_skip, _preview_height_a, _preview_height_b, _build_mode, plan_cuts)
		if plan_cuts:
			var template := _preset_edge if _preset_edge != null else _road_template
			if template == null:
				template = _preview_default_template()
			var first_port := placement.start.ramp if placement.start != null else null
			var decks := builder.bridges.preview(parts, template, first_port, placement.ramp)
			var note := _bridge_preview.show_plans(decks, graph)
			if not note.is_empty():
				caption += "\n" + note
				level = maxi(level, _bridge_preview.level)
				tint = BuildHint.tint(level)
				material.set_shader_parameter(&"base_color", Color(tint, 0.28))
				material.set_shader_parameter(&"rim_color", Color(tint, 0.9))
		else:
			_bridge_preview.clear()
		labels = _show_preview_segments(parts, camera)
		centerline = BuildPreview.project_centerline(camera, parts)
		if parts.size() > 1:
			caption += "   ·   预计切分 %d 段" % parts.size()
		metrics = _update_measure(origin, destination, ghost)
		start.y = _preview_height_a
		if not camera.is_position_behind(start):
			start_marker = camera.unproject_position(start)
		if snapped:
			caption += _snap_adjustment(_constraint_origin(), placement)
		if _build_mode != BuildMode.Kind.TRANSITION and _dimensions.active >= 0:
			caption += "\n" + _dimensions.caption()
	else:
		_preview.hide()
		_hide_curve_preview()
		hud.set_measure("")
	var end := destination
	end.y = _preview_height_b
	var guides := _build_guides(camera, origin, end)
	var marker := Vector2.INF if camera.is_position_behind(end) else camera.unproject_position(end)
	HudBuildBus.readout_changed.emit(level, caption, marker, {
		"editing_dimensions": _dimensions.active >= 0,
		"points": guides, "segments": labels, "centerline": centerline,
		"metrics": metrics, "start": start_marker,
	})
	_readout_visible = true


func _ramp_hint(placement: BuildPlacement, at_b: bool) -> String:
	var port := placement.ramp
	var merge := port.primary_kind == RampPort.Kind.MERGE
	var method := "直入" if merge else "直出"
	if port.speed_lane:
		method = "加速车道" if merge else "减速车道"
	method = ("匝道合流 · " if merge else "匝道分流 · ") + method
	if port.ramp_kind == RampPort.Kind.BIDIR:
		method = "双向 · 近侧" + method
	var end_name := "终点" if at_b else "起点"
	var locked := "（已锁定）" if placement.ramp_locked else ""
	var hint := "%s%s %s #%d · %.1f°" % [end_name, locked, method, port.main_edge, port.angle_deg]
	if port.speed_lane:
		hint += " · 目标 %.1f m / 可用 %.1f m" % [port.target_m, port.actual_m]
	return hint


func _update_measure(from: Vector3, to: Vector3, ghost: PackedVector3Array) -> Dictionary[String, String]:
	var delta := to - from
	var chord := RoadGeometry.flat_distance(from, to)
	var length := BuildPreview.horizontal_length(ghost) if ghost.size() > 1 else chord
	var bearing := fposmod(rad_to_deg(atan2(delta.x, delta.z)), 360.0)
	var rise := _preview_height_b - _preview_height_a
	var grade := "—" if length < RoadGeometry.EPS else "%+.2f%%" % (100.0 * rise / length)
	var span := "长度 %.2f m" % length
	if ghost.size() > 1:
		span = "弧长 ≈ %.2f m   弦长 %.2f m" % [length, chord]
	var metrics: Dictionary[String, String] = {
		"length": span,
		"bearing": "方位 %.2f°" % bearing,
		"width": "路宽 %.2f m" % _build_width(),
		"start": "起点标高 %.2f m" % _preview_height_a,
		"end": "终点标高 %.2f m" % _preview_height_b,
		"grade": "平均坡度 %s   高差 %+.2f m" % [grade, rise],
	}
	if ghost.size() > 2:
		metrics["curve"] = BuildPreview.curve_caption(ghost)
	hud.set_measure("%s · %.2f°" % [span, bearing])
	return metrics


func _snap_adjustment(origin: Vector3, placement: BuildPlacement) -> String:
	var requested := placement.requested - origin
	var snapped := placement.position - origin
	var requested_length := Vector2(requested.x, requested.z).length()
	var snapped_length := Vector2(snapped.x, snapped.z).length()
	var changes := PackedStringArray()
	var distance := snapped_length - requested_length
	if absf(distance) >= 0.005:
		changes.append("距离 %+.2f m" % distance)
	if requested_length >= RoadGeometry.EPS and snapped_length >= RoadGeometry.EPS:
		var turn := wrapf(atan2(snapped.x, snapped.z) - atan2(requested.x, requested.z), -PI, PI)
		if absf(rad_to_deg(turn)) >= 0.005:
			changes.append("方位 %+.2f°" % rad_to_deg(turn))
	var height := placement.position.y - placement.requested.y
	if absf(height) >= 0.005:
		changes.append("标高 %+.2f m" % height)
	return "" if changes.is_empty() else "\n吸附调整 · " + "   ".join(changes)


# @AI:BLOCK tags=junction.design,guide.line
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


# @AI:BLOCK tags=signal,phase,timing,monitor
func _on_junction_editor_toggled(open: bool) -> void:
	camera_rig.set_process(not open)
	if open:
		var right := camera_rig.get_camera().global_basis.x
		hud.orient_junction_map(-PointUtil.point_to_xz(right).angle())


func _tick_signal_ui(delta: float) -> void:
	if sim_world == null or hud == null:
		return
	_perf_ui_timer += delta
	if _perf_ui_timer >= perf_ui_interval:
		_perf_ui_timer = 0.0
		hud.set_perf_stats(Engine.get_frames_per_second(), sim_world.vehicles.count())
	_refresh_signal_editor()
	if _signal_last_node >= 0 and not _signal_rows.is_empty():
		var camera := camera_rig.get_camera()
		var point := graph.junction_center(_signal_last_node)
		point.y = graph.get_node_height(_signal_last_node)
		var show_button := _tool == RoadHUD.Tool.SELECT and not _guide_edit and not _shape_drag_active() \
			and not camera.is_position_behind(point) and not camera_rig.is_orbiting() and _popup_mark == null
		hud.place_junction_button(camera.unproject_position(point) if show_button else Vector2.INF)
	_signal_ui_timer += delta
	if _signal_ui_timer < signal_ui_interval:
		return
	_signal_ui_timer = 0.0
	var statuses := sim_world.signal_statuses()
	for status in statuses:
		if status["node"] != _signal_last_node:
			continue
		var states: Dictionary[String, int] = {}
		for row in _signal_rows:
			states[row.key] = sim_world.signal_state_for(_signal_last_node, row.edge, row.slot)
		status["states"] = states
		break
	hud.set_signal_monitor(statuses)


func _refresh_signal_editor() -> void:
	var node := _selected_node if _selected_edge == -1 and graph.nodes.has(_selected_node) else -1
	var lanes := sim_world.lanes
	var version := lanes.version if lanes != null else -1
	if node == _signal_last_node and version == _signal_lane_version and _signal_revision == sim_world.signals.revision:
		return
	_signal_last_node = node
	_signal_lane_version = version
	_signal_revision = sim_world.signals.revision
	_signal_rows = _signal_lane_rows(node)
	var waiting: Array[Dictionary] = []
	for row in _signal_rows:
		if row.slot >= 0:
			waiting.append(row)
	HudJunctionBus.wait_lanes_changed.emit(waiting)
	var arms := _map_arms(node)
	var design := graph.get_junction_design(node)
	for edge_id in arms:
		arms[edge_id].channel = design.channelization.get(edge_id, Vector4.ZERO) if design != null else Vector4.ZERO
	hud.set_junction_map(node, _map_rows(node, arms), arms)
	var plan := sim_world.signals.plan_for(node)
	if plan == null:
		var empty: Array[Dictionary] = []
		HudSignalBus.signal_editor_changed.emit(-1, null, empty)
		return
	var draft := plan.duplicate_plan()
	# Resolve legacy arm defaults once, so a saved plan follows stable lane identities.
	for row in _signal_rows:
		for i in draft.phases.size():
			var mode := draft.lane_mode(i, row.key, row.arm)
			if mode == SignalPlan.Mode.ENTER_WAIT and not row.wait_valid:
				mode = SignalPlan.Mode.STOP
			draft.set_lane_mode(i, row.key, mode)
	HudSignalBus.signal_editor_changed.emit(node, draft, _signal_rows)


func _signal_lane_rows(node: int) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var lanes := sim_world.lanes
	if node < 0 or lanes == null or lanes.arm_count(node) < SimWorld.SIGNAL_MIN_ARMS:
		return rows
	var design := graph.get_junction_design(node)
	var roads := lanes.ports[node]
	for arm in roads.size():
		var eid := roads[arm]
		if not graph.edges.has(eid):
			continue
		var road_label := "道路 #%d" % eid
		var edge := graph.edges[eid]
		var at_a := graph.junction_rep(edge.a) == node
		var group := edge.lane_group
		for slot in group.lanes.size():
			var lane := group.lanes[slot]
			if Lane.is_median(lane.kind) or lane.forward != at_a:
				continue
			var wait := design.wait_for(eid, slot) if design != null else Vector2.ZERO
			var lane_id := lanes.lane_at(eid, slot)
			var stop := lanes.wait_stop_of(lane_id)
			rows.append({
				"key": SignalPlan.lane_key(eid, slot), "arm": arm, "edge": eid, "slot": slot,
				"edge_label": road_label,
				"kind": "bike" if lane.kind == Lane.Kind.BIKE else "motor",
				"label": "%d 号车道 · %s" % [slot + 1, Lane.kind_label(lane.kind)],
				"wait": wait, "wait_valid": wait.x != JunctionDesign.WaitKind.NONE and stop >= 0.0,
				"actual_length": maxf(0.0, stop - lanes.run_of(lane_id)),
				"state": sim_world.signal_state_for(node, eid, slot),
			})
		for strip in edge.inbound_bike_strips(at_a):
			rows.append({
				"key": SignalPlan.lane_key(eid, strip), "arm": arm, "edge": eid, "slot": strip,
				"edge_label": road_label, "kind": "bike",
				"label": "左侧非机动车道" if strip == SignalPlan.BIKE_LEFT_SLOT else "右侧非机动车道",
				"wait": Vector2.ZERO, "wait_valid": false,
				"state": sim_world.signal_state_for(node, eid, strip),
			})
		var crossing := RoadEdge.SLOT_CROSSWALK_A if at_a else RoadEdge.SLOT_CROSSWALK_B
		if graph.get_junction_crosswalk(node) and edge.get_marking_form(crossing) != RoadEdge.MarkingForm.NONE:
			rows.append({
				"key": SignalPlan.lane_key(eid, SignalPlan.WALK_SLOT), "arm": arm, "edge": eid,
				"edge_label": road_label,
				"slot": SignalPlan.WALK_SLOT, "kind": "walk", "label": "行人过街",
				"wait": Vector2.ZERO, "wait_valid": false,
				"state": sim_world.signal_state_for(node, eid, SignalPlan.WALK_SLOT),
			})
	return rows


# Include exit-only arms even though they have no editable inbound signal.
func _map_arms(node: int) -> Dictionary[int, Dictionary]:
	var result: Dictionary[int, Dictionary] = {}
	var lanes := sim_world.lanes
	if _signal_rows.is_empty():
		return result
	for eid in lanes.ports[node]:
		if not graph.edges.has(eid):
			continue
		var curve := builder.get_edge_curve(eid)
		if curve == null:
			continue
		var edge := graph.edges[eid]
		var at_a := graph.junction_rep(edge.a) == node
		var face := LaneGraph.JunctionPath.face_pose(curve, at_a, at_a, 0.0)
		var exits: Array[Dictionary] = []
		for id in lanes.entry_lanes(node, eid):
			exits.append({
				"entry": PointUtil.point_to_xz(lanes.face_pose_of(id, false).origin),
				"width": lanes.width[id], "id": id, "slot": lanes.slot_of[id],
			})
		var crossing := RoadEdge.SLOT_CROSSWALK_A if at_a else RoadEdge.SLOT_CROSSWALK_B
		result[eid] = {
			"edge": eid, "edge_label": "道路 #%d" % eid, "road_width": edge.width,
			"mouth": PointUtil.point_to_xz(face.origin),
			"outward": PointUtil.point_to_xz(-face.basis.x).normalized(),
			"across": PointUtil.point_to_xz(face.basis.z) * (-1.0 if at_a else 1.0),
			"strips": edge.inbound_bike_strips(at_a), "exits": exits,
			"crosswalks": graph.get_junction_crosswalk(node),
			"crossing_width": edge.get_crosswalk_length(not at_a),
			"crossing_key": _junction_crosswalk_key(eid, crossing),
		}
	return result


func _map_rows(node: int, arms: Dictionary[int, Dictionary]) -> Array[Dictionary]:
	var rows: Array[Dictionary] = []
	var lanes := sim_world.lanes
	var design := graph.get_junction_design(node)
	for row in _signal_rows:
		if not arms.has(row.edge):
			continue
		var edge := graph.edges[row.edge]
		var arm := arms[row.edge]
		var item := row.duplicate()
		item.outward = arm.outward
		item.road_width = arm.road_width
		item.crossing_width = arm.crossing_width
		item.setback = 0.0
		item.arrow = Lane.Arrow.STRAIGHT
		item.target = -1
		item.route = ""
		item.trace = PackedVector3Array()
		if row.slot >= 0:
			var id := lanes.lane_at(row.edge, row.slot)
			if id < 0:
				continue
			var lane := edge.lane_group.lanes[row.slot]
			item.entry = PointUtil.point_to_xz(lanes.face_pose_of(id, true).origin)
			item.setback = lane.setback
			item.width = lane.width
			item.path = lanes.wait_paths.get(id)
			item.controls = design.controls_for(row.edge, row.slot) if design != null else PackedVector2Array()
			item.target = lanes.next_of(id)
			item.arrow = Lane.resolve_arrow(lane)
			if item.target >= 0:
				var dest := lanes.edge_id_of[item.target]
				var turn := _guide_arrow(node, row.edge, dest)
				if lane.arrow == Lane.Arrow.AUTO or item.path != null:
					item.arrow = turn
				item.route = "%s → 道路 #%d · %d 号车道" % [Lane.arrow_label(turn), dest, lanes.slot_of[item.target] + 1]
				item.trace = sim_view.junction_trace(id)
			else:
				item.route = "未连接出口车道"
		elif row.slot == SignalPlan.WALK_SLOT:
			item.entry = arm.mouth + arm.outward * (LaneGraph.STOP_PAD + item.crossing_width * 0.5)
			item.width = edge.width
		else:
			var offset: float = arm.strips[row.slot]
			item.setback = edge.bike_setback_left if row.slot == SignalPlan.BIKE_LEFT_SLOT else edge.bike_setback_right
			item.entry = arm.mouth + arm.across * offset
			item.width = edge.width - 2.0 * absf(offset)
		item.stop_offset = LaneGraph.STOP_PAD + item.crossing_width + LaneGraph.STOP_GAP + LaneGraph.STOP_WIDTH + item.setback
		rows.append(item)
	return rows


func _on_signal_plan_saved(node_id: int, plan: SignalPlan) -> void:
	if node_id != _selected_node or plan == null or not graph.nodes.has(node_id):
		return
	var error := plan.validation_error()
	if not error.is_empty():
		hud.set_info(error)
		return
	_begin_edit()
	if not sim_world.save_signal_plan(node_id, plan):
		_history.cancel()
		hud.set_info("该路口没有可编辑的信号机")
		return
	_end_edit("junction.signal.%d" % node_id)
	_mark_unsaved()
	_refresh_signal_editor()
	hud.set_info("已保存路口 #%d 的 %d 个相位，周期 %.1f 秒" % [node_id, plan.phases.size(), plan.cycle_length()])

func _on_inspector_tab_selected(tab: int) -> void:
	_hover_dirty = true
	if tab != RoadHUD.Tab.MARKINGS:
		return
	_lane_active = false
	_sync_lane_highlight()
	_hover_lane_index = -1
	_on_lane_hovered(-1)
	HudLaneBus.lane_hover_changed.emit(-1)


func _editing_active() -> bool:
	return hud.is_dragging_wait_curve() or _has_build_draft() or _buildings.has_draft() or _dragging or _dragging_arm.is_active() or _drag_started \
		or _dragging_handle != HandleId.NONE or _road_overlay.previewing or _road_overlay.dragging() \
		or not _line_first.is_empty() or not _guide_click_row.is_empty()


func _set_width_lock(on: bool) -> void:
	_lock_width = on
	_sync_road_overlay()


func _preview_parameter(field: StringName, index: int, value: float) -> void:
	if graph.edges.has(_selected_edge):
		_road_overlay.preview(builder.get_edge_curve(_selected_edge), graph.edges[_selected_edge], field, index, value, _lock_width)


func _end_parameter_preview() -> void:
	_road_overlay.clear()
	_sync_road_overlay()
