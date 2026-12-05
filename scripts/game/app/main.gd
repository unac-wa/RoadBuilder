extends RoadBuilderUI

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=scene_part6_fsm|extends=main_ui.gd|deps=main_ui.gd,signal_router.gd,paint_mark.gd,build_mode.gd,build_constraint.gd,road_replace.gd,road_preset.gd,point_util.gd,curve_util.gd|callers=none_root_node3d|risk=4
#@ai:split=part6/6|prev=main_ui.gd|parts=gizmo/marker_factory.gd,main_base.gd,view/selection_presenter.gd,view/marking_popup.gd,main_ui.gd
#@ai:tags=input,tool.fsm,build,select,preview,measure,history,radial.wheel,junction.design,guide.line,guide.edit,channelization,wait.area,signal,phase,timing,monitor,junction.drag,member.drag
# @AI:INVARIANT full interaction invariants + pick radii live in main_base.gd (part 2)

# @AI:VAR sim controller: owns the lane table and the fixed-step systems
var sim_world: SimWorld = null

# @AI:VAR sim view: one MultiMesh of placeholder boxes, read only over the store
var sim_view: SimView = null

# @AI:VAR signal UI throttle: monitor rows at 4 Hz, plan refill only when the selection changed
const SIGNAL_UI_INTERVAL := 0.25
# @AI:VAR perf readout throttle: FPS + live vehicle count, 4 Hz is stable enough to read
const PERF_UI_INTERVAL := 0.25

var _signal_ui_timer := 0.0
var _perf_ui_timer := 0.0
var _signal_last_node := -2
var _signal_last_phases := PackedVector3Array()

# @AI:VAR 帧耗时探针: 打开后每 2 秒打印一行分段耗时, 用来定位卡顿来源
const PERF_PROBE := false
const PERF_PROBE_INTERVAL_MS := 2000
const PERF_SPIKE_USEC := 3000
var _probe_main_usec := 0
var _probe_sim_usec := 0
var _probe_frames := 0
var _probe_last_ms := 0

# @AI:VAR lane link click: first click picks the source endpoint, the second one connects or deletes
# @AI:SCHEMA _guide_click_row: edge:int ; lane:int ; pos:Vector3 ; dir:Vector3 ; in:bool ; 状态在 SelectionPresenter 里, 与视图共用一份



# @AI:BLOCK tags=ready,bootstrap
# @AI:FN entry: build world -> graph -> builder -> hud -> markers -> demo -> initial sync
# @AI:WHY builder.setup before hud.connect: rebuild must exist before any slider emit
func _ready() -> void:
	Log.set_enabled(false)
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
	if not _try_load_default_slot():
		_create_demo_network()
	_push_default_params()
	_update_markers()
	_update_info()
	_sync_history_buttons()
	Log.info("app ready nodes=%d edges=%d" % [graph.nodes.size(), graph.edges.size()], "main", "_ready")


# @AI:BLOCK tags=hud.wiring,signal
# @AI:FN <=_ready ; one-to-one wiring: every hud.gd signal has exactly one handler here/in parts 2-5
# @AI:WHY lives in part6: a base class cannot reference handlers declared only in subclasses
# @AI:WHY table: the pairs come from signal_router.gd, the connect loop stays here so every
# @AI:WHY hud_base.gd @AI:SIG line keeps naming this function as the single connector
func _connect_hud() -> void:
	for binding in HudSignalRouter.bindings(hud, self):
		binding.sig.connect(binding.handler)


# @AI:FN <=hud_base.gd:tool_changed ; clears chain/drag/handle state on any tool switch
func _on_tool_changed(tool: int) -> void:
	Log.info("tool switch -> %s" % _tool_name(tool), "main", "_on_tool_changed")
	# @AI:WHY close the open transaction: a lost mouse release must not merge into the next tool
	_history.commit(graph, "mouse")
	_sync_history_buttons()
	_tool = tool
	_hover_dirty = true
	_cancel_guide_click()
	_chain_anchor = -1
	_chain_pending_edge = -1
	_transition_first = {}
	_curve_points.clear()
	_replace_rect_from = Vector3.INF
	_dragging = false
	_dragging_handle = HandleId.NONE
	_dragging_arm.clear()
	_cross_first_edge = -1
	_line_first = {}
	_popup_mark = null
	_drag_grab = Vector3.ZERO
	_drag_member = -1
	_dragging_member = -1
	_member_grab = Vector3.ZERO
	_drag_started = false
	_preview.visible = false
	_hide_curve_preview()
	# @AI:WHY replace lives inside the line tool: leaving it must disarm the sub-mode
	if _replace_active and tool != RoadHUD.Tool.LINE:
		_replace_active = false
		hud.set_replace_mode(false)
	# @AI:WHY drop the selection: absorb mode needs a clean pick, not a stale inspector
	if tool == RoadHUD.Tool.EYEDROPPER:
		_selected_node = -1
		_selected_edge = -1
		_selected_lane = -1
	hud.close_marking_popup()
	# @AI:WHY clear on every switch: a stale cyan band or vertex would outlive its tool
	if builder != null:
		builder.set_hover_lane(-1)
		builder.set_selected_lane(-1)
		builder.set_hover_marking(0)
		builder.set_hover_anchor({})
		builder.set_hover_paint(null)
		builder.set_pending_anchor({})
		builder.set_show_anchors(tool == RoadHUD.Tool.LINE)
	hud.highlight_marking_row(0)
	_update_info()
	_update_markers()


# @AI:FN <=_unhandled_input keyboard tool actions ; mirrors hud button state
func _set_tool(tool: int) -> void:
	hud.set_tool(tool)
	_on_tool_changed(tool)



# @AI:BLOCK tags=history,undo,redo
# @AI:FN <=_unhandled_input edit_undo, hud.undo_requested ; rolls the graph back one step
func _history_undo() -> void:
	if not _history.undo(graph):
		hud.set_info("没有可撤销的操作")
		_sync_history_buttons()
		return
	_after_history_jump("已撤销")


# @AI:FN <=_unhandled_input edit_redo, hud.redo_requested ; rolls the graph forward one step
func _history_redo() -> void:
	if not _history.redo(graph):
		hud.set_info("没有可重做的操作")
		_sync_history_buttons()
		return
	_after_history_jump("已重做")


# @AI:FN <=_history_undo, _history_redo ; a restored graph invalidates every cached id
func _after_history_jump(message: String) -> void:
	_cancel_chain()
	_clear_selection()
	_update_markers()
	_update_info()
	hud.set_info(message)
	_sync_history_buttons()



# @AI:BLOCK tags=camera,focus,jump
# @AI:FN <=_unhandled_input focus_selected ; centre the orbit on the selection or the network
func _focus_selected() -> void:
	if camera_rig == null:
		return
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		camera_rig.focus_on(graph.nodes[_selected_node], minf(camera_rig.distance, 120.0))
		hud.set_info("视角已聚焦节点 #%d" % _selected_node)
		return
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		var edge := graph.edges[_selected_edge]
		var mid := (graph.nodes[edge.a] + graph.nodes[edge.b]) * 0.5
		camera_rig.focus_on(mid, minf(camera_rig.distance, 140.0))
		hud.set_info("视角已聚焦路段 #%d" % _selected_edge)
		return
	_focus_network()


# @AI:FN <=_unhandled_input focus_network ; frame the whole road network
func _focus_network() -> void:
	if camera_rig == null:
		return
	if graph.nodes.is_empty():
		hud.set_info("路网为空,无内容可聚焦")
		return
	var points := PackedVector2Array()
	for nid in graph.nodes:
		points.append(PointUtil.point_to_xz(graph.nodes[nid]))
	var bounds := PointUtil.compute_aabb_2d(points)
	var flat_center := bounds.get_center()
	var centre := Vector3(flat_center.x, 0.0, flat_center.y)
	var radius := maxf(bounds.size.x, bounds.size.y) * 0.5
	var fit := clampf(radius * 2.4, 60.0, CameraRig.ZOOM_MAX)
	camera_rig.focus_on(centre, fit)
	hud.set_info("已全览路网 %.0f x %.0f m" % [bounds.size.x, bounds.size.y])



# @AI:FN <=engine loop ; probe wrapper: the frame body keeps its early returns
func _process(delta: float) -> void:
	var start := Time.get_ticks_usec()
	_process_frame(delta)
	if PERF_PROBE:
		var elapsed := Time.get_ticks_usec() - start
		_probe_main_usec += elapsed
		_probe_frames += 1
		if elapsed >= PERF_SPIKE_USEC:
			print("PERF SPIKE main %.2fms tool=%d orbit=%s" % [elapsed / 1000.0, _tool, str(camera_rig.is_orbiting())])
		_probe_flush()


# @AI:FN <=_process ; 2 秒一行: 本脚本 / sim / 引擎 process / 绘制量, 判断 CPU 还是 GPU 受限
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
		if PERF_PROBE:
			var sim_usec := Time.get_ticks_usec() - sim_start
			_probe_sim_usec += sim_usec
			if sim_usec >= PERF_SPIKE_USEC:
				print("PERF SPIKE sim %.2fms cars=%d" % [sim_usec / 1000.0, sim_world.vehicles.count()])
	# @AI:WHY before the hover early return: the signal panel must refresh while the cursor rests
	_tick_signal_ui(_delta)
	# @AI:WHY before the hover gate: wheel zoom must refit the shadow range while the cursor stands still
	_sync_shadow_range()
	# @AI:WHY 中键旋转时光标是拖拽手柄, 每帧拾取是鼠标驱动相机移动的主要开销
	if camera_rig.is_orbiting():
		if _hover_marker.visible:
			_hover_marker.visible = false
		return
	# @AI:WHY idle gate: a still cursor over a still camera must not sweep every polyline each frame
	if not _hover_stale():
		return
	var blocked := get_viewport().gui_get_hovered_control() != null
	var hit := PointHit.miss() if blocked else _mouse_ground_point()
	# @AI:VAR preview start: a committed anchor node or the pending split point on asphalt
	var preview_from := Vector3.INF
	if _tool == RoadHUD.Tool.BUILD:
		if _is_curve_mode() and not _curve_points.is_empty():
			preview_from = _curve_points[0]
		elif _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
			preview_from = graph.nodes[_chain_anchor]
		elif _chain_pending_edge != -1:
			preview_from = _chain_pending_point
		elif _build_mode == BuildMode.Kind.TRANSITION and not _transition_first.is_empty():
			var arm_node := int(_transition_first.get("node", -1))
			if arm_node != -1 and graph.nodes.has(arm_node):
				preview_from = graph.nodes[arm_node]
			else:
				preview_from = _transition_first.get("point", Vector3.INF)
	if hit.is_hit() and preview_from.is_finite():
		var target := _snap_target(hit.point)
		var destination := graph.nodes[target] if target != -1 else _snap_point(hit.point)
		# @AI:WHY shift lock and constraints travel through one helper: preview == landing
		if target == -1:
			destination = _resolve_build_point(destination)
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
			anchor = builder.pick_paint_anchor(hit.point, ANCHOR_PICK)
			if anchor.is_empty():
				paint = builder.pick_marking(hit.point, MARK_PICK)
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
			var dozer_node := graph.nearest_node(hit.point, NODE_PICK)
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
	# @AI:BLOCK tags=orbit,throttle ; camera only: keep the last pick on the off frames, it is still in range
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
	var suffix := ("  ·  Shift 吸附 %d°" % int(ANGLE_SNAP_STEP_DEG)) if Input.is_key_pressed(KEY_SHIFT) else ""
	hud.set_measure("长度 %.1f m  ·  方位 %.1f°%s" % [length, bearing, suffix])



# @AI:BLOCK tags=input,keyboard,mouse
# @AI:FN input hub: mouse buttons -> clicks/drag; keys -> tool/selection commands
# @AI:WHY handle drag takes priority over node drag: handles sit on top of the edge
func _unhandled_input(event: InputEvent) -> void:
	# @AI:WHY orbit drags own the cursor: no hover repick is needed for them
	if not (event is InputEventMouseMotion and camera_rig != null and camera_rig.is_orbiting()):
		_hover_dirty = true
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				var hit := _ground_point_at(mb.position)
				if not hit.is_hit():
					return
				_press_px = mb.position
				# @AI:WHY remember the press corner: replace mode turns a drag into a box pick
				if _tool == RoadHUD.Tool.LINE and _replace_active:
					_replace_rect_from = _snap_point(hit.point)
				# @AI:WHY begin here and commit on release: press..drag..release is one history step
				_history.begin(graph)
				_handle_left_click(hit.point)
				# @AI:WHY 拓扑完成后统一播种: 自动交口已定形, 被切成交口的节点不会误写直行对接
				graph.seed_pending_transition_guides()
			else:
				# @AI:WHY guide click state dies before the drag state resets: release no longer commits a wire
				_dragging = false
				_dragging_handle = HandleId.NONE
				_dragging_arm.clear()
				_drag_grab = Vector3.ZERO
				_drag_member = -1
				_dragging_member = -1
				_member_grab = Vector3.ZERO
				_drag_started = false
				# @AI:WHY box pick runs before the commit: the whole drag lands in one undo step
				if _replace_rect_from.is_finite():
					var box_from := _replace_rect_from
					_replace_rect_from = Vector3.INF
					var release_hit := _ground_point_at(mb.position)
					if release_hit.is_hit() and builder != null:
						var box_to := _snap_point(release_hit.point)
						if box_from.distance_to(box_to) > RoadReplace.MIN_RECT_SIZE:
							var rect := RoadReplace.ground_rect(box_from, box_to)
							_apply_replace(RoadReplace.edges_in_rect(graph, Callable(builder, "get_edge_curve"), rect))
				_history.commit(graph, "mouse")
				_sync_history_buttons()
				_refresh_network_stats()
		elif mb.button_index == MOUSE_BUTTON_RIGHT:
			if mb.pressed:
				# @AI:WHY pending: a right click that never travels keeps its old cancel behaviour
				_radial_anchor = mb.position
				_radial_pending = true
				_radial_shown = false
			else:
				# @AI:WHY gate on press: a right release whose press belonged to the HUD is ignored
				if _radial_pending:
					_release_right_click(mb.position)
	elif event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		# @AI:WHY radial gate first: a right drag owns the motion until the button is released
		if _radial_pending:
			if not _radial_shown and motion.position.distance_to(_radial_anchor) > RADIAL_OPEN_THRESHOLD_PX:
				_radial_shown = true
				hud.radial_open(_radial_anchor)
			if _radial_shown:
				hud.radial_move(motion.position)
			return
		# @AI:VAR arm gizmo drag first: it outranks node drag while a junction is selected
		if _dragging_arm.is_active():
			var arm_hit := _ground_point_at(motion.position)
			if arm_hit.is_hit():
				_apply_arm_drag(arm_hit.point)
			return
		# @AI:WHY lane link click owns the motion: only the yellow hint curve follows, no node drag
		if not _guide_click_row.is_empty():
			var guide_hit := _ground_point_at(motion.position)
			if guide_hit.is_hit():
				set_guide_hover_point(guide_hit.point)
			return
		# @AI:VAR handle drag branch: emits set_edge_curve, returns before node drag
		if _dragging_handle != HandleId.NONE and _selected_edge != -1 and graph.edges.has(_selected_edge):
			var hit := _ground_point_at(motion.position)
			if hit.is_hit():
				var controls := builder.get_edge_control_points(_selected_edge)
				if controls != null:
					var offset_a := controls.ctrl_a - controls.p0
					var offset_b := controls.ctrl_b - controls.p3
					# @AI:WHY seed both handles from auto curve on first drag
					if _dragging_handle == HandleId.A:
						offset_a = hit.point - controls.p0
					else:
						offset_b = hit.point - controls.p3
					graph.set_edge_curve(_selected_edge, offset_a, offset_b)
			return
		# @AI:VAR member sphere drag: one arm of the selected junction follows the cursor
		# @AI:WHY before the node drag: the rep drag translates the whole group, a member drag never does
		if _dragging_member != -1 and _tool == RoadHUD.Tool.SELECT:
			if not _drag_started:
				if motion.position.distance_to(_press_px) < DRAG_THRESHOLD_PX:
					return
				_drag_started = true
			var member_hit := _ground_point_at(motion.position)
			if member_hit.is_hit():
				graph.move_node(_dragging_member, _snap_point(member_hit.point + _member_grab))
			return
		if _dragging and _selected_node != -1 and _tool == RoadHUD.Tool.SELECT:
			# @AI:WHY threshold: press-release selects; only a real drag moves the node
			if not _drag_started:
				if motion.position.distance_to(_press_px) < DRAG_THRESHOLD_PX:
					return
				_drag_started = true
			var hit := _ground_point_at(motion.position)
			if hit.is_hit():
				# @AI:WHY junction: one delta for every member keeps the grouped shape rigid
				if graph.junction_of(_selected_node) >= 0 and graph.nodes.has(_drag_member):
					var target := _snap_point(hit.point + _drag_grab)
					var delta := target - graph.nodes[_drag_member]
					if not delta.is_zero_approx():
						graph.move_junction(graph.junction_of(_selected_node), delta)
					return
				# @AI:WHY grab offset: the click point, not the node centre, must stay under the cursor
				graph.move_node(_selected_node, _snap_point(hit.point + _drag_grab))
	elif event is InputEventKey:
		var key := event as InputEventKey
		if not key.pressed or key.echo:
			return
		# @AI:WHY before tool keys: focus must work in every tool without a mode switch
		if event.is_action_pressed("focus_selected"):
			_focus_selected()
			return
		if event.is_action_pressed("focus_network"):
			_focus_network()
			return
		# @AI:WHY first: undo/redo must win over tool shortcuts sharing the same keys
		if event.is_action_pressed("edit_undo"):
			_history_undo()
			return
		if event.is_action_pressed("edit_redo"):
			_history_redo()
			return
		if event.is_action_pressed("cancel"):
			# @AI:WHY wheel first: Esc aborts the pick without touching chain or selection
			if _radial_shown:
				_radial_shown = false
				_radial_pending = false
				hud.radial_close()
				return
			# @AI:WHY before the popup: a half drawn guide wire is the most recent state to drop
			_cancel_guide_click()
			# @AI:WHY Esc first closes the paint popup, a second press clears the selection
			if _popup_mark != null:
				_popup_mark = null
				hud.close_marking_popup()
				hud.highlight_marking_row(0)
				hud.highlight_junction_marking_row("")
			_cancel_chain()
			_clear_selection()
			_update_markers()
			_update_info()
		elif event.is_action_pressed("delete_selected"):
			_delete_selection()
		elif event.is_action_pressed("tool_build"):
			_set_tool(RoadHUD.Tool.BUILD)
		elif event.is_action_pressed("tool_select"):
			_set_tool(RoadHUD.Tool.SELECT)
		elif event.is_action_pressed("tool_delete"):
			_set_tool(RoadHUD.Tool.DELETE)
		elif event.is_action_pressed("tool_split"):
			_set_tool(RoadHUD.Tool.SPLIT)
		elif event.is_action_pressed("tool_cross"):
			_set_tool(RoadHUD.Tool.CROSS)
		elif event.is_action_pressed("tool_line"):
			_set_tool(RoadHUD.Tool.LINE)
		elif event.is_action_pressed("tool_merge"):
			_set_tool(RoadHUD.Tool.MERGE)



# @AI:BLOCK tags=click,fsm
# @AI:FN <=_unhandled_input left press ; tool dispatch table
func _handle_left_click(point: Vector3) -> void:
	Log.begin_trace("tool:%s" % _tool_name(_tool))
	Log.info("left click tool=%s point=(%.1f, %.1f)" % [_tool_name(_tool), point.x, point.z], "main", "_handle_left_click")
	match _tool:
		RoadHUD.Tool.BUILD:
			# @AI:WHY same snap as the preview: what the ghost shows is what gets built
			_build_click(_resolve_build_point(point))
		RoadHUD.Tool.SELECT:
			_select_click(point)
		RoadHUD.Tool.DELETE:
			_delete_click(point)
		RoadHUD.Tool.SPLIT:
			_split_click(point)
		RoadHUD.Tool.CROSS:
			_cross_click(point)
		RoadHUD.Tool.LINE:
			_line_click(point)
		RoadHUD.Tool.MERGE:
			_merge_click(point)
		RoadHUD.Tool.EYEDROPPER:
			_eyedropper_click(point)
	# @AI:WHY after the tool ran: the surgery of this click is complete, the groups are settled once
	_settle_junction_groups()



# @AI:BLOCK tags=input,radial.wheel
# @AI:FN <=_unhandled_input right release ; a shown wheel runs its slot, else the old cancel
func _release_right_click(point: Vector2) -> void:
	var shown := _radial_shown
	_radial_pending = false
	_radial_shown = false
	# @AI:WHY first: a right click always drops a half drawn guide wire, wheel or not
	var had_guide_source := not _guide_click_row.is_empty()
	_cancel_guide_click()
	# @AI:WHY 只退出小球选择: 右键不应连带清掉选中交口与属性检查器
	if had_guide_source and not shown:
		return
	if shown:
		# @AI:WHY replay the release point: the wheel FSM only answers to the last cursor sample
		hud.radial_move(point)
		var action := hud.radial_action()
		hud.radial_close()
		_apply_radial_action(action)
		return
	# @AI:WHY right-click first ends chain, second clears selection (two-stage cancel)
	if _chain_anchor != -1 or _chain_pending_edge != -1:
		_cancel_chain()
	else:
		_clear_selection()
		_update_markers()
		_update_info()


# @AI:FN <=_release_right_click ; LINE from level 0, SPLIT/MERGE from the node group ring
func _apply_radial_action(action: int) -> void:
	match action:
		RoadRadialMenu.Action.LINE:
			_set_tool(RoadHUD.Tool.LINE)
		RoadRadialMenu.Action.SPLIT:
			_set_tool(RoadHUD.Tool.SPLIT)
		RoadRadialMenu.Action.MERGE:
			_set_tool(RoadHUD.Tool.MERGE)
		_:
			return
	Log.info("radial action %d -> %s" % [action, _tool_name(_tool)], "main", "_apply_radial_action")



# @AI:BLOCK tags=build,extend.chain
# @AI:FN build tool: snap target then chain edge through every auto junction
# @AI:WHY chain never closes on _chain_anchor itself: duplicate edges are rejected silently
# @AI:WHY transition mode owns both clicks: no anchor and no chain while it is active
func _build_click(point: Vector3) -> void:
	Log.debug("build click point=(%.1f, %.1f) anchor=%d pending_edge=%d mode=%d" % [point.x, point.z, _chain_anchor, _chain_pending_edge, _build_mode], "main", "_build_click")
	if _build_mode == BuildMode.Kind.TRANSITION:
		_transition_click(point)
		return
	# @AI:WHY curve modes own every click: points are staged, nothing is built before the last
	if _is_curve_mode():
		_curve_click(point)
		return
	# @AI:WHY weld first: a junction beside an existing node leaves an untrimmable sliver
	# @AI:WHY skipped while preserving: collapsing nearby nodes bends the roads they anchor
	if _auto_junction and not _preserve_curves and _chain_anchor != -1:
		var keep: PackedInt32Array = []
		keep.append(_chain_anchor)
		# @AI:WHY 无锚点时全局焊接会误并无关路段的节点: only the chain anchor may pull nodes together
		graph.weld_nearby(RoadTopology.AUTO_WELD_RADIUS, keep, keep)
	# @AI:WHY deferred split: the confirming click performs the surgery the preview announced
	# @AI:WHY the confirming click already shows the leg: it feeds the junction arm reach test
	if _chain_pending_edge != -1:
		var start := _build_target(_chain_pending_point, point)
		_chain_pending_edge = -1
		if start == -1:
			return
		_chain_anchor = start
	if _chain_anchor == -1:
		_chain_anchor = _begin_anchor(point)
		Log.info("build anchor=%d" % _chain_anchor, "main", "_build_click")
		_update_info()
		return
	var target := _build_target(point)
	if target == -1:
		Log.warn("build target rejected at (%.1f, %.1f)" % [point.x, point.z], "main", "_build_click")
		return
	if target != _chain_anchor:
		var reach := _create_chain(_chain_anchor, target)
		Log.info("chain built -> node=%d" % reach, "main", "_build_click")
		# @AI:WHY drop the anchor: straight mode builds one road per click pair, never chains
		_chain_anchor = -1
	_update_info()


# @AI:FN <=_build_click first click ; node anchor, or a previewed split on existing asphalt
# @AI:WHY no graph surgery here: splitting on the first click deformed the road before confirm
# @AI:WHY a junction member is routed through _build_target: the group gains a leg, the member keeps one arm
func _begin_anchor(point: Vector3) -> int:
	var node_id := _snap_target(point)
	if node_id != -1 and graph.junction_of(node_id) < 0:
		return node_id
	if _auto_junction and builder != null:
		var edge_id := builder.pick_edge_at(point, EDGE_PICK)
		if edge_id != -1:
			_chain_pending_edge = edge_id
			_chain_pending_point = point
			return -1
	return _build_target(point)


# @AI:FN <=right click, Esc, tool switch ; drops the chain and any pending split preview
func _cancel_chain() -> void:
	_chain_anchor = -1
	_chain_pending_edge = -1
	_transition_first = {}
	_curve_points.clear()
	_preview.visible = false
	_hide_curve_preview()
	# @AI:WHY the capture anchor owns no arm yet: cancelling must not leave it inside the group
	graph.drop_bare_members()


# @AI:FN <=_build_click ; existing node > capture into a junction group > split road under cursor > fresh node
# @AI:WHY clicking asphalt turns into a T junction: the capture or the split node becomes the chain end
# @AI:WHY the group capture runs before the split: cutting an arm inside the body would free a member
# @AI:VAR leg_hint: the confirming click of a chain, the only direction known before the leg exists
func _build_target(point: Vector3, leg_hint: Vector3 = Vector3.ZERO) -> int:
	var node_id := _snap_target(point)
	if node_id != -1:
		var snapped_group := graph.junction_of(node_id)
		if snapped_group < 0:
			return node_id
		# @AI:WHY a member owns one arm: a click on a junction turns the click point into a new leg
		var leg := _topology.junction_add_leg_node(point, snapped_group, _junction_leg_dir(point, leg_hint), _build_width() * 0.5)
		if leg == -1:
			hud.set_info("距离路口过近,角度或间距不足")
			return -1
		return leg
	if _auto_junction and builder != null:
		var edge_id := builder.pick_edge_at(point, EDGE_PICK)
		if edge_id != -1:
			var jid := _topology.junction_at_point(point)
			if jid >= 0:
				var member := _topology.junction_add_leg_node(point, jid, _junction_leg_dir(point, leg_hint), _build_width() * 0.5)
				if member == -1:
					hud.set_info("距离路口过近,角度或间距不足")
					return -1
				return member
			var split := _topology.split_for_junction(edge_id, point)
			if not split.is_empty():
				var split_node := int(split["node"])
				# @AI:WHY a split next to a dead end leaves a spur: lets the junction take that end
				# @AI:WHY not gated by _preserve_curves: the split node owns no curve of its own, it
				# @AI:WHY only sheds a sliver the new junction created, so nothing can be bent here
				_topology.prune_short_stubs(split_node)
				var keep: PackedInt32Array = []
				if _chain_anchor != -1:
					keep.append(_chain_anchor)
				# @AI:WHY split_node sits on the crossed road: only the opposed chain arm trims it
				var planned: Array[Vector3] = []
				if _chain_anchor != -1 and graph.nodes.has(_chain_anchor) and graph.nodes.has(split_node):
					var arm := graph.nodes[_chain_anchor] - graph.nodes[split_node]
					if arm.length() > RoadGeometry.EPS:
						planned.append(arm.normalized())
				elif _chain_anchor == -1 and graph.nodes.has(split_node):
					var hint := leg_hint - graph.nodes[split_node]
					if hint.length() > RoadGeometry.EPS:
						planned.append(hint.normalized())
				_topology.absorb_short_arms(split_node, keep, planned, _build_width() * 0.5)
				if not graph.nodes.has(split_node):
					return _chain_anchor
				return split_node
	var fresh := graph.add_node(_snap_point(point))
	if _auto_junction and builder != null:
		fresh = _attach_fresh_node(fresh)
	return fresh


# @AI:FN <=_build_target ; weld into a nearby node, else capture into a group, else pull onto the road it touches
# @AI:WHY pick radius already covers the half width: touching the asphalt is enough for a T
# @AI:INVARIANT the fresh node never splits a group: on refusal it stays a plain dead end
func _attach_fresh_node(node_id: int) -> int:
	if graph.degree(node_id) > 0:
		return node_id
	var placed := graph.nodes[node_id]
	# @AI:WHY skipped while preserving: the fresh node is kept, only the cursor position snaps
	if not _preserve_curves:
		var neighbour := _nearest_other_node(node_id, placed, RoadTopology.AUTO_WELD_RADIUS)
		# @AI:WHY only a completed weld returns the neighbour: a refused weld keeps the fresh node alive
		if neighbour != -1 and graph.weld_node(node_id, neighbour):
			return neighbour
	var jid := _topology.junction_at_point(placed)
	if jid >= 0:
		var member := _topology.junction_add_leg_node(placed, jid, _junction_leg_dir(placed, Vector3.ZERO), _build_width() * 0.5)
		if member != -1:
			return member
		# @AI:WHY refusal keeps the fresh node: a capture may not split or weld a member of that group
		return node_id
	var edge_id := builder.pick_edge_at(placed, EDGE_PICK)
	if edge_id == -1 or not graph.edges.has(edge_id):
		return node_id
	# @AI:WHY skip the leg just built: splitting it would fold the chain back on itself
	if _chain_anchor != -1 and graph.edges[edge_id].has_node(_chain_anchor):
		return node_id
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null or curve.points.size() < 2:
		return node_id
	var target := _nearest_centerline_point(curve, placed)
	graph.move_node(node_id, target)
	var split := _topology.split_for_junction(edge_id, target, node_id)
	if split.is_empty():
		graph.move_node(node_id, placed)
		return node_id
	# @AI:WHY not gated by _preserve_curves: only arms shorter than the junction body fold in,
	# @AI:WHY that degenerate sliver carries no curve worth protecting, it would just leave a spur
	_topology.prune_short_stubs(node_id)
	# @AI:WHY keep the chain anchor: welding it into this junction would kill the next leg
	var keep: PackedInt32Array = []
	if _chain_anchor != -1:
		keep.append(_chain_anchor)
	var planned: Array[Vector3] = []
	if _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
		var arm := graph.nodes[_chain_anchor] - graph.nodes[node_id]
		if arm.length() > RoadGeometry.EPS:
			planned.append(arm.normalized())
	_topology.absorb_short_arms(node_id, keep, planned, _build_width() * 0.5)
	if not graph.nodes.has(node_id):
		return _chain_anchor
	return node_id


# @AI:FN <=_attach_fresh_node ; nearest node other than the given one
func _nearest_other_node(node_id: int, placed: Vector3, radius: float) -> int:
	var best := -1
	var best_distance := radius
	for nid in graph.nodes:
		if nid == node_id:
			continue
		var distance := placed.distance_to(graph.nodes[nid])
		if distance < best_distance:
			best_distance = distance
			best = nid
	return best


# @AI:FN <=_attach_fresh_node ; XZ nearest point on the sampled centreline
func _nearest_centerline_point(curve: CurveSample, point: Vector3) -> Vector3:
	if curve.points.size() < 2:
		return point
	return CurveUtil.nearest_point_on_polyline_3d(curve.points, point)


# @AI:FN <=_build_target, _attach_fresh_node ; direction the coming leg uses at the capture point
# @AI:WHY the capture rule reads this as a line only: travel side and outward side are both valid
func _junction_leg_dir(point: Vector3, leg_hint: Vector3) -> Vector3:
	if _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
		return graph.nodes[_chain_anchor] - point
	if leg_hint != Vector3.ZERO:
		return leg_hint - point
	return Vector3.ZERO


# @AI:BLOCK tags=junction.settle,group.explode
# @AI:FN <=_handle_left_click ; turn every plain degree >= 3 node of one click into a junction group
# @AI:INVARIANT an existing group is skipped, so a build never re-splits a protected junction
# @AI:WHY one rebuild: the explosion runs after the surgery, the mesh then sees the final grouping
func _settle_junction_groups() -> void:
	if graph.explode_pending_junctions() > 0:
		graph.rebuild()



# @AI:BLOCK tags=split,topology
# @AI:FN <=_handle_left_click ; split tool: insert one node at the clicked road point
func _split_click(point: Vector3) -> void:
	if builder == null:
		return
	var edge_id := builder.pick_edge_at(point, EDGE_PICK)
	if edge_id == -1:
		Log.warn("split rejected: no edge at (%.1f, %.1f)" % [point.x, point.z], "main", "_split_click")
		hud.set_info("增节点: 点击道路在点击处插入节点")
		return
	# @AI:WHY lock_tangents off: a plain split node must stay draggable with pass-through smoothing
	var split := _topology.split_edge(edge_id, point, -1, false)
	if split.is_empty():
		Log.warn("split failed edge=%d point=(%.1f, %.1f)" % [edge_id, point.x, point.z], "main", "_split_click")
		hud.set_info("此处太靠近路口或道路端点,无法切分")
		return
	Log.info("split edge=%d -> node=%d" % [edge_id, int(split["node"])], "main", "_split_click")
	# @AI:WHY rep: one arm per member, the group is what the panel and gizmos select
	_selected_node = graph.junction_rep(int(split["node"]))
	_selected_edge = -1
	_selected_lane = -1
	_update_markers()
	_update_info()



# @AI:BLOCK tags=merge,topology
# @AI:FN <=_handle_left_click ; fuse the two roads joined by the clicked node, dropping the node
# @AI:WHY dissolve not weld: the user merges adjacent segments, geometry of both ends stays put
func _merge_click(point: Vector3) -> void:
	if builder == null:
		return
	var node_id := graph.nearest_node(point, MERGE_PICK_RADIUS)
	if node_id == -1:
		Log.warn("merge rejected: no node near (%.1f, %.1f)" % [point.x, point.z], "main", "_merge_click")
		hud.set_info("删节点: 点击两段道路之间的节点,合为一段并删除该节点")
		return
	if graph.degree(node_id) != 2:
		Log.warn("merge rejected: node=%d degree=%d" % [node_id, graph.degree(node_id)], "main", "_merge_click")
		hud.set_info("该节点不是两段道路的连接点,无法合并")
		return
	if _topology.dissolve_node(node_id) == -1:
		Log.warn("merge failed node=%d" % node_id, "main", "_merge_click")
		hud.set_info("合并失败:两端之间已存在道路或几何非法")
		return
	Log.info("merge node=%d dissolved" % node_id, "main", "_merge_click")
	_chain_anchor = -1
	_clear_selection()
	_update_markers()
	_update_info()



# @AI:BLOCK tags=cross,topology
# @AI:FN <=_handle_left_click ; first click arms, second click joins at the crossing
func _cross_click(point: Vector3) -> void:
	if builder == null:
		return
	var edge_id := builder.pick_edge_at(point, EDGE_PICK)
	if edge_id == -1:
		Log.warn("cross rejected: no edge at (%.1f, %.1f)" % [point.x, point.z], "main", "_cross_click")
		return
	if _cross_first_edge == -1:
		_selected_node = -1
		_selected_edge = -1
		_selected_lane = -1
		_update_markers()
		_cross_first_edge = edge_id
		builder.set_selected_edge(edge_id)
		Log.info("cross armed edge=%d" % edge_id, "main", "_cross_click")
		hud.set_info("已选道路 #%d,再点击另一条道路在交叉处生成路口" % edge_id)
		return
	if edge_id == _cross_first_edge:
		Log.warn("cross rejected: same edge %d" % edge_id, "main", "_cross_click")
		hud.set_info("请选择另一条道路")
		return
	var first_edge := _cross_first_edge
	var node_id := _topology.join_edges(first_edge, edge_id, point)
	Log.info("cross join edges=%d,%d -> node=%d" % [first_edge, edge_id, node_id], "main", "_cross_click")
	_cross_first_edge = -1
	builder.set_selected_edge(-1)
	if node_id == -1:
		Log.warn("cross failed: no intersection between %d and %d" % [first_edge, edge_id], "main", "_cross_click")
		hud.set_info("两条道路没有可用的交叉点,无法生成路口")
		return
	_selected_node = graph.junction_rep(node_id)
	_selected_edge = -1
	_selected_lane = -1
	_update_markers()
	_update_info()



# @AI:BLOCK tags=line.tool,paint
# @AI:FN <=_handle_left_click ; two vertex picks become one custom paint link
# @AI:INVARIANT vertices come from transition faces and junction arm faces alike
func _line_click(point: Vector3) -> void:
	if builder == null:
		return
	# @AI:WHY replace owns every click while it is armed: no vertex pick, no popup
	if _replace_active:
		_replace_click(point)
		return
	var anchor := builder.pick_paint_anchor(point, ANCHOR_PICK)
	if anchor.is_empty():
		if _line_first.is_empty():
			var paint := builder.pick_marking(point, MARK_PICK)
			if paint != null:
				_open_marking_popup(paint, point)
				return
			# @AI:WHY empty ground: a click away from paint dismisses the quick editor
			_popup_mark = null
			hud.close_marking_popup()
			hud.highlight_marking_row(0)
			hud.highlight_junction_marking_row("")
			hud.set_info("设置标线: 点击青色顶点选起点,再点另一个顶点连线\n顶点涵盖过渡段与路口端面,类型与弧度在顶部可选\n悬停标线高亮,点击可快捷改类型\n右键或 Esc 取消")
		else:
			hud.set_info("已选起点顶点,再点击另一个青色顶点完成连线\n右键或 Esc 取消")
		return
	if _line_first.is_empty():
		_popup_mark = null
		hud.close_marking_popup()
		_line_first = anchor
		builder.set_pending_anchor(anchor)
		_update_info(false)
		return
	var first := _line_first
	_line_first = {}
	builder.set_pending_anchor({})
	if int(first["node"]) == int(anchor["node"]) and int(first["group"]) == int(anchor["group"]) and int(first["index"]) == int(anchor["index"]):
		hud.set_info("起点与终点是同一个顶点,请点击另一个顶点")
		return
	var created := builder.add_custom_line(first, anchor, _line_form, _line_color, _line_pattern)
	Log.info("custom line created=%s form=%d pattern=%d color=%d" % [str(created), _line_form, _line_pattern, _line_color], "main", "_line_click")
	_update_info(false)
	if created:
		hud.set_info("连线已创建,再次点击同一对顶点即可删除\n类型与弧度在顶部可选")
	else:
		hud.set_info("已删除该连线")


# @AI:FN <=_line_click replace branch ; one click swaps the road under the cursor
func _replace_click(point: Vector3) -> void:
	var edge_id := builder.pick_edge_at(point, EDGE_PICK)
	if edge_id == -1:
		hud.set_info("道路替换: 点击道路直接替换,或按住左键拖出选框批量替换")
		return
	_apply_replace(PackedInt32Array([edge_id]))


# @AI:FN select tool: arm handle, control handle, member sphere, then node, then edge
# @AI:WHY handle radius 2.4m in XZ: forgiving pick without stealing node clicks far away
func _select_click(point: Vector3) -> void:
	# @AI:WHY guide edit owns the press first: a ball hit never falls through to node/edge picking
	if _guide_edit:
		var picked := pick_guide_point(point, GUIDE_PICK)
		if not picked.is_empty():
			_guide_pick_click(picked)
			return
		# @AI:WHY 源已选中时点到空处只取消源, 不改当前选中
		if not _guide_click_row.is_empty():
			_cancel_guide_click()
			return
	# @AI:WHY a fresh press always drops the old pick: a lost release must not keep it alive
	_cancel_guide_click()
	var arm := _try_pick_arm_handle(point)
	if arm != null:
		_begin_arm_drag(arm)
		return
	if _selected_edge != -1 and graph.edges.has(_selected_edge) and builder != null:
		var controls := builder.get_edge_control_points(_selected_edge)
		if controls != null:
			if RoadGeometry.flat_distance(point, controls.ctrl_a) < CONTROL_HANDLE_PICK:
				_dragging_handle = HandleId.A
				_dragging = false
				return
			if RoadGeometry.flat_distance(point, controls.ctrl_b) < CONTROL_HANDLE_PICK:
				_dragging_handle = HandleId.B
				_dragging = false
				return
	_dragging_handle = HandleId.NONE
	# @AI:WHY member sphere first: its click drags one junction arm, the rep drag would translate all
	var member_id := pick_member_handle(point)
	if member_id >= 0:
		_selected_node = graph.junction_rep(member_id)
		_selected_edge = -1
		_selected_lane = -1
		_dragging = false
		_drag_started = false
		_dragging_member = member_id
		_member_grab = graph.nodes[member_id] - point
		_update_markers()
		_update_info()
		return
	var node_id := graph.nearest_node(point, NODE_PICK)
	if node_id != -1:
		# @AI:WHY rep: a member select owns the whole junction panel and gizmos
		_selected_node = graph.junction_rep(node_id)
		_selected_edge = -1
		_selected_lane = -1
		_dragging = true
		_drag_started = false
		_dragging_member = -1
		# @AI:WHY store the offset on press: the node must not jump to the cursor
		_drag_member = node_id
		_drag_grab = graph.nodes[node_id] - point
	else:
		if builder != null:
			var paint := builder.pick_marking(point, MARK_PICK)
			var owner := _paint_owner_node(paint, point)
			if owner != -1:
				_select_node_for_paint(graph.junction_rep(owner))
				return
		_selected_node = -1
		_selected_edge = graph.nearest_edge(point, EDGE_PICK)
		_selected_lane = 0
		_dragging = false
		_drag_grab = Vector3.ZERO
		_drag_member = -1
		_dragging_member = -1
		_member_grab = Vector3.ZERO
	_update_markers()
	_update_info()



# @AI:BLOCK tags=arm.drag,gizmo,guide.edit
# @AI:FN <=_unhandled_input motion ; absolute mapping from the captured anchor
# @AI:INVARIANT lateral offsets stay untouched: only the slide is user driven
func _apply_arm_drag(point: Vector3) -> void:
	var delta := point - _dragging_arm.anchor
	_dragging_arm.slide = clampf(delta.dot(_dragging_arm.outward) - ARM_SLIDE_GAP, 0.0, ARM_SLIDE_LIMIT)
	graph.set_edge_end_offset(_dragging_arm.edge_id, _dragging_arm.at_b, _dragging_arm.lateral, _dragging_arm.slide)
	if _selected_node != -1:
		hud.set_junction_arms(_build_junction_arms(_selected_node))


# @AI:FN <=Esc, 切工具, 切选中节点, 删除节点, 点到空处 ; 只清点击源, 不写图
func _cancel_guide_click() -> void:
	if _guide_click_row.is_empty():
		return
	_guide_click_row = {}
	set_guide_click_source({})


# @AI:FN <=_select_click, _unhandled_input motion ; 选源后连续点击: 每条目标建立或删除一条对接
# @AI:INVARIANT 源只在右键/Esc/点同一个球/切节点时清空: 同一进口车道要能连续接多条出口
func _guide_pick_click(row: Dictionary) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	# @AI:WHY 第一次点击只选源: 源球变蓝, 可连接变绿, 已连接变橙
	if _guide_click_row.is_empty():
		_guide_click_row = row.duplicate()
		set_guide_click_source(_guide_click_row)
		hud.set_info("已选车道端点: 点击绿色目标建立对接, 点击橙色目标删除对接\n仅供车流模拟使用,不绘制路面标线;右键或 Esc 取消")
		return
	# @AI:WHY 再点同一个球 = 取消源
	if _guide_endpoint_key(row) == _guide_endpoint_key(_guide_click_row):
		_cancel_guide_click()
		return
	var pair := _guide_pair(_guide_click_row, row)
	# @AI:WHY 同向或同臂不可对接: 该球直接改当新源, 保留高亮
	if pair.x < 0:
		_guide_click_row = row.duplicate()
		set_guide_click_source(_guide_click_row)
		return
	# @AI:WHY 只写对接表: 车道导向不再绘制路面标线, 车流模拟读 design.guide_overrides
	var created := graph.toggle_junction_guide_override(_selected_node, pair.x, pair.y, pair.z, pair.w)
	_refresh_guide_lane_arrow(_selected_node, pair.x, pair.y)
	# @AI:WHY 链式刷新: A -> 过渡段 -> B 时 B 的箭头变化必须回到 A
	_propagate_guide_arrows_upstream([Vector2i(pair.x, pair.y)])
	# @AI:WHY 保持源选中: 同一进口车道要能连续接多条出口
	set_guide_click_source(_guide_click_row)
	# @AI:WHY 前后各设一次: _update_info 可能触发标记重建, 重建后仍需恢复源高亮
	_update_info()
	set_guide_click_source(_guide_click_row)
	hud.set_info("已%s对接: 可继续点击其他目标\n右键或 Esc 取消当前源" % ["建立" if created else "删除"])


# @AI:FN <=_guide_arrow ; arm face outward, graph fallback for a deg-2 transition node
# @AI:WHY 过渡段没有 hull 手臂面时, 用边的另一端节点方向代替 outward
func _arm_outward(nid: int, edge_id: int) -> Vector3:
	if builder != null:
		var face := builder.get_arm_face(nid, edge_id)
		if face != null:
			return face.outward
	if graph == null or not graph.nodes.has(nid) or not graph.edges.has(edge_id):
		return Vector3.ZERO
	var edge: RoadEdge = graph.edges[edge_id]
	var other := edge.b if edge.a == nid else edge.a
	if not graph.nodes.has(other):
		return Vector3.ZERO
	var dir := graph.nodes[nid] - graph.nodes[other]
	dir.y = 0.0
	if dir.length_squared() < 0.0001:
		return Vector3.ZERO
	return dir.normalized()


# @AI:FN <=_guide_pick_click ; turn class of both arm faces, same 45/135 deg windows as the mesh
# @AI:INVARIANT travel points into the node, out points out of it: cross.y > 0 means left
func _guide_arrow(nid: int, from_edge: int, to_edge: int) -> int:
	if builder == null:
		return Lane.Arrow.STRAIGHT
	var outward_in := _arm_outward(nid, from_edge)
	var outward_out := _arm_outward(nid, to_edge)
	if outward_in == Vector3.ZERO or outward_out == Vector3.ZERO:
		return Lane.Arrow.STRAIGHT
	var travel := -outward_in
	var out_dir := outward_out
	var angle := absf(travel.angle_to(out_dir))
	if angle < PI * 0.25:
		return Lane.Arrow.STRAIGHT
	if angle > PI * 0.75:
		return Lane.Arrow.U_TURN
	return Lane.Arrow.LEFT if travel.cross(out_dir).y > 0.0 else Lane.Arrow.RIGHT


# @AI:VAR 箭头位掩码: 一条进口车道可同时对接多个出口, 方向按位聚合
const ARROW_MASK_STRAIGHT := 1
const ARROW_MASK_LEFT := 2
const ARROW_MASK_RIGHT := 4
const ARROW_MASK_U_TURN := 8


# @AI:FN <=_guide_pick_click ; 一条进口车道的箭头 = 它所有对接方向的聚合
# @AI:WHY 删除对接后剩余行为空, 掩码回到 0 即恢复 AUTO
func _refresh_guide_lane_arrow(nid: int, in_edge: int, in_lane: int) -> void:
	graph.set_lane_arrow(in_edge, in_lane, _arrow_for_mask(_guide_arrow_mask(nid, in_edge, in_lane)))


# @AI:FN <=_refresh_guide_lane_arrow ; 该进口车道每一行的出口方向都并入掩码
func _guide_arrow_mask(nid: int, in_edge: int, in_lane: int) -> int:
	var design: JunctionDesign = graph.get_junction_design(nid)
	if design == null:
		return 0
	var mask := 0
	var transition := graph.junction_degree(nid) == 2
	for row in design.guide_overrides:
		if int(row.x) != in_edge or int(row.y) != in_lane:
			continue
		# @AI:WHY 过渡段按目标车道箭头聚合: A->过渡段->B 的几何夹角恒为直行, 只有 B 的箭头带语义
		if transition:
			mask |= _lane_arrow_mask(int(row.z), int(row.w))
			continue
		var direction := _guide_arrow(nid, in_edge, int(row.z))
		if direction == Lane.Arrow.STRAIGHT:
			mask |= ARROW_MASK_STRAIGHT
		elif direction == Lane.Arrow.LEFT:
			mask |= ARROW_MASK_LEFT
		elif direction == Lane.Arrow.RIGHT:
			mask |= ARROW_MASK_RIGHT
		elif direction == Lane.Arrow.U_TURN:
			mask |= ARROW_MASK_U_TURN
	return mask


# @AI:FN <=_guide_arrow_mask ; 出口车道的箭头 -> 方向位, 仅供过渡段使用
func _lane_arrow_mask(edge_id: int, lane_index: int) -> int:
	if not graph.edges.has(edge_id):
		return 0
	var edge: RoadEdge = graph.edges[edge_id]
	if lane_index < 0 or lane_index >= edge.lane_group.lanes.size():
		return 0
	return _arrow_to_mask(Lane.resolve_arrow(edge.lane_group.lanes[lane_index]))


# @AI:FN <=_lane_arrow_mask ; one arrow enum -> direction bits, 0 = no direction
func _arrow_to_mask(arrow: int) -> int:
	match arrow:
		Lane.Arrow.STRAIGHT:
			return ARROW_MASK_STRAIGHT
		Lane.Arrow.LEFT, Lane.Arrow.SLIGHT_LEFT:
			return ARROW_MASK_LEFT
		Lane.Arrow.RIGHT, Lane.Arrow.SLIGHT_RIGHT:
			return ARROW_MASK_RIGHT
		Lane.Arrow.U_TURN:
			return ARROW_MASK_U_TURN
		Lane.Arrow.LEFT_RIGHT:
			return ARROW_MASK_LEFT | ARROW_MASK_RIGHT
		Lane.Arrow.LEFT_STRAIGHT:
			return ARROW_MASK_LEFT | ARROW_MASK_STRAIGHT
		Lane.Arrow.RIGHT_STRAIGHT:
			return ARROW_MASK_RIGHT | ARROW_MASK_STRAIGHT
		Lane.Arrow.LEFT_U_TURN:
			return ARROW_MASK_LEFT | ARROW_MASK_U_TURN
		Lane.Arrow.RIGHT_U_TURN:
			return ARROW_MASK_RIGHT | ARROW_MASK_U_TURN
		Lane.Arrow.STRAIGHT_U_TURN:
			return ARROW_MASK_STRAIGHT | ARROW_MASK_U_TURN
		_:
			return 0


# @AI:FN <=_refresh_guide_lane_arrow ; 位掩码 -> Lane.Arrow
# @AI:WHY 三向及以上没有对应图标, 按主流向近似: 先用两向图标表达, 不丢方向语义
func _arrow_for_mask(mask: int) -> int:
	if mask == 0:
		return Lane.Arrow.AUTO
	if mask == ARROW_MASK_STRAIGHT:
		return Lane.Arrow.STRAIGHT
	if mask == ARROW_MASK_LEFT:
		return Lane.Arrow.LEFT
	if mask == ARROW_MASK_RIGHT:
		return Lane.Arrow.RIGHT
	if mask == ARROW_MASK_U_TURN:
		return Lane.Arrow.U_TURN
	var straight := (mask & ARROW_MASK_STRAIGHT) != 0
	var left := (mask & ARROW_MASK_LEFT) != 0
	var right := (mask & ARROW_MASK_RIGHT) != 0
	var u_turn := (mask & ARROW_MASK_U_TURN) != 0
	if left and right:
		return Lane.Arrow.LEFT_RIGHT
	if left and u_turn:
		return Lane.Arrow.LEFT_U_TURN
	if right and u_turn:
		return Lane.Arrow.RIGHT_U_TURN
	if straight and u_turn:
		return Lane.Arrow.STRAIGHT_U_TURN
	if straight and left:
		return Lane.Arrow.LEFT_STRAIGHT
	if straight and right:
		return Lane.Arrow.RIGHT_STRAIGHT
	return Lane.Arrow.AUTO


# @AI:FN delete tool: node or whole junction first (cascades its edges), then edge
func _delete_click(point: Vector3) -> void:
	_cancel_guide_click()
	var node_id := graph.nearest_node(point, NODE_PICK)
	if node_id != -1:
		# @AI:WHY junction: deleting one member alone would leave an armless hull and orphan arms
		if graph.is_junction_member(node_id):
			Log.info("delete junction jid=%d member=%d" % [graph.junction_of(node_id), node_id], "main", "_delete_click")
			graph.remove_junction(graph.junction_of(node_id))
		else:
			Log.info("delete node=%d" % node_id, "main", "_delete_click")
			graph.remove_node(node_id)
		_clear_selection()
		_update_markers()
		_update_info()
		return
	var edge_id := graph.nearest_edge(point, EDGE_PICK)
	if edge_id != -1:
		Log.info("delete edge=%d" % edge_id, "main", "_delete_click")
		graph.remove_edge_cascade(edge_id)
		_clear_selection()
		_update_markers()
		_update_info()
	else:
		Log.debug("delete miss at (%.1f, %.1f)" % [point.x, point.z], "main", "_delete_click")


# @AI:FN <=delete_selected action ; node branch wins over edge branch
func _delete_selection() -> void:
	# @AI:WHY before the removal: a wire pointing at a deleted lane must not survive
	_cancel_guide_click()
	_history.begin(graph)
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		# @AI:WHY junction: the selection holds the rep, the whole group must go with it
		if graph.is_junction_member(_selected_node):
			Log.info("delete selection junction jid=%d rep=%d" % [graph.junction_of(_selected_node), _selected_node], "main", "_delete_selection")
			graph.remove_junction(graph.junction_of(_selected_node))
		else:
			Log.info("delete selection node=%d" % _selected_node, "main", "_delete_selection")
			graph.remove_node(_selected_node)
		_clear_selection()
		_update_markers()
		_update_info()
	elif _selected_edge != -1 and graph.edges.has(_selected_edge):
		Log.info("delete selection edge=%d" % _selected_edge, "main", "_delete_selection")
		graph.remove_edge_cascade(_selected_edge)
		_selected_edge = -1
		_selected_lane = -1
		_update_markers()
		_update_info()
	_history.commit(graph, "delete")
	_sync_history_buttons()


# @AI:FN <=hud.curve_reset_requested ; drops manual offsets, auto tangents take over
func _on_curve_reset_requested() -> void:
	_history.begin(graph)
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		graph.reset_edge_curve(_selected_edge)
		_update_markers()
	_history.commit(graph, "curve.reset")
	_sync_history_buttons()


# @AI:BLOCK tags=pick,eyedropper,template
# @AI:FN <=_handle_left_click ; absorb one object, then build with its deep copy
# @AI:WHY auto switch to build: the absorbed template is only useful while placing roads
func _eyedropper_click(point: Vector3) -> void:
	if _eyedropper == null:
		return
	if not _eyedropper.pick_at(point):
		hud.set_info("吸管: 此处没有可吸取的物体\n点击一条道路吸收它的全部参数")
		return
	_road_template = _eyedropper.road_template()
	Log.info("eyedropper picked: %s" % _eyedropper.snapshot_label(), "main", "_eyedropper_click")
	_selected_node = -1
	_selected_edge = -1
	_selected_lane = -1
	_set_tool(RoadHUD.Tool.BUILD)
	hud.set_info("%s\n已载入建造参数,左键放置同参数道路" % _eyedropper.snapshot_label())


# @AI:BLOCK tags=build.bar,handlers,replace,curve.build,curve.cross
# @AI:FN <=_build_click curve branch ; staged clicks of the arc and complex curve modes
# @AI:SCHEMA curve stages: ARC start + quadratic ctrl + end ; COMPLEX start + 2 ctrl + end
# @AI:INVARIANT no graph write until the last click: cancel leaves the network untouched
# @AI:SYNC road_topology.gd:curve_crossings
func _curve_click(point: Vector3) -> void:
	var need: int = BuildMode.CLICKS[_build_mode]
	_curve_points.append(point)
	if _curve_points.size() < need:
		_update_info()
		return
	var start := _curve_points[0]
	var end := _curve_points[need - 1]
	var offsets: PackedVector3Array
	if _build_mode == BuildMode.Kind.ARC:
		offsets = BuildMode.quadratic_to_cubic(start, _curve_points[1], end)
	else:
		offsets = BuildMode.cubic_offsets(start, _curve_points[1], _curve_points[2], end)
	_curve_points.clear()
	_hide_curve_preview()
	# @AI:WHY _build_target on both ends: it splits exactly, _begin_anchor would defer a split
	_chain_pending_edge = -1
	var from_node := _build_target(start)
	var to_node := _build_target(end)
	if from_node == -1 or to_node == -1 or from_node == to_node:
		hud.set_info("%s: 起点与终点无效,请重新点击" % BuildMode.LABELS[_build_mode])
		_update_info()
		return
	var ends := _cleanup_junction_ends(from_node, to_node)
	if ends.size() < 2:
		hud.set_info("%s: 端点被路口吸收,请换一个位置" % BuildMode.LABELS[_build_mode])
		_update_info()
		return
	# @AI:WHY sample from the welded ends: a cleanup weld may move a face, and only the drawn curve counts
	# @AI:WHY gated by _auto_junction: with the toggle off the build must never split the roads it flies over
	var skip: PackedInt32Array = [int(ends[0]), int(ends[1])]
	# @AI:VAR split targets along the new curve: crossed-road splits plus reused junction nodes
	var targets: Array[Dictionary] = []
	if _auto_junction:
		var from_pos := graph.nodes[int(ends[0])]
		var to_pos := graph.nodes[int(ends[1])]
		var samples := BuildMode.sample_curve(from_pos, from_pos + offsets[0], to_pos + offsets[1], to_pos, BuildMode.TRANSITION_SAMPLE)
		var crossings := _topology.curve_crossings(samples, skip)
		# @AI:WHY apply_crossings writes node into every surviving record: both sources merge into one list
		_topology.apply_crossings(crossings, skip)
		for record in crossings:
			if record.has("node") and graph.nodes.has(int(record["node"])):
				targets.append({"ta": float(record["ta"]), "node": int(record["node"])})
		targets.append_array(_topology.node_hits_on_curve(samples, skip))
		_topology.sort_targets_by_ta(targets)
	var edge_id := _add_edge(int(ends[0]), int(ends[1]))
	if edge_id == -1:
		return
	graph.set_edge_curve(edge_id, offsets[0], offsets[1])
	# @AI:WHY pieces stay ordered along the curve: each split only re-cuts the piece holding its node,
	# @AI:WHY and de Casteljau keeps the shape, so the curve is never re-derived
	var pieces: Array[int] = [edge_id]
	for target in targets:
		var node_id := int(target["node"])
		if not graph.nodes.has(node_id):
			continue
		var in_group := target.has("group")
		var pos: Vector3 = graph.junction_center(node_id) if in_group else graph.nodes[node_id]
		for i in pieces.size():
			# @AI:WHY a group is never reused as a split node: its rep already owns one arm
			var split := _topology.split_for_junction(pieces[i], pos, -1 if in_group else node_id)
			if split.is_empty():
				continue
			var seam := int(split["node"])
			pieces[i] = int(split["lower"])
			pieces.insert(i + 1, int(split["upper"]))
			if in_group:
				# @AI:WHY the seam becomes a member pair: the curve keeps one arm per member
				_topology.junction_pair_from_seam(seam, int(target["group"]))
			break
	for target in targets:
		var nid := int(target["node"])
		if graph.nodes.has(nid):
			_topology.absorb_inside_trim(nid, skip)
	var current := edge_id
	if not pieces.is_empty():
		current = pieces[pieces.size() - 1]
	_selected_edge = current if graph.edges.has(current) else -1
	_selected_node = -1
	_selected_lane = 0
	_update_markers()
	_update_info()
	# @AI:WHY report the surviving upper half: crossing splits drop the original edge id
	var shown := _selected_edge if _selected_edge != -1 else edge_id
	hud.set_info("%s #%d 已生成" % [BuildMode.LABELS[_build_mode], shown])


# @AI:FN <=_build_click transition branch ; two end picks become one connector
# @AI:WHY confirm only on the second pick: the first click never mutates the graph
func _transition_click(point: Vector3) -> void:
	if _transition_first.is_empty():
		var arm := _pick_road_arm(point, false)
		if arm.is_empty():
			hud.set_info("过渡曲线: 点击一条道路的端点附近\n先选第一条道路,再选第二条道路")
			return
		_transition_first = arm
		_update_info()
		return
	var first := _transition_first
	var second := _pick_road_arm(point, true)
	_transition_first = {}
	_hide_curve_preview()
	if second.is_empty():
		hud.set_info("过渡曲线: 第二个端点无效,请重新选择")
		_update_info()
		return
	var from_node := _resolve_arm_node(first)
	if from_node == -1:
		hud.set_info("过渡曲线: 第一个端点无法落点,请重新选择")
		_update_info()
		return
	var resolved := first.duplicate()
	resolved["node"] = from_node
	_connect_transition(resolved, second)


# @AI:FN <=_transition_click ; tangent aligned cubic between both chosen ends
# @AI:INVARIANT existing roads keep their control points: only a new edge is added
# @AI:WHY no automatic junction here by design: a transition only joins its two picked ends, so it
# @AI:WHY never splits roads it happens to fly over (unlike the arc/complex build in _curve_click)
func _connect_transition(first: Dictionary, second: Dictionary) -> void:
	var from_node := int(first["node"])
	var to_node := int(second["node"])
	if not graph.nodes.has(from_node) or not graph.nodes.has(to_node) or from_node == to_node:
		hud.set_info("过渡曲线: 两个端点无效或重合,请重新选择")
		return
	if graph.edge_between(from_node, to_node) != -1:
		hud.set_info("这两个端点之间已有道路,无需过渡段")
		return
	# @AI:WHY before the connector lands: both split ends are junctions now and short stubs must fold
	var ends := _cleanup_junction_ends(from_node, to_node)
	if ends.is_empty():
		hud.set_info("过渡曲线: 端点已被路口吸收,请重新选择")
		return
	from_node = int(ends[0])
	to_node = int(ends[1])
	var edge_id := _add_edge(from_node, to_node)
	if edge_id == -1:
		return
	var p0 := graph.nodes[from_node]
	var p3 := graph.nodes[to_node]
	var chord := p3 - p0
	var leave_a: Vector3 = first.get("dir", Vector3.ZERO)
	var leave_b: Vector3 = second.get("dir", Vector3.ZERO)
	# @AI:WHY mirror a free arm: either travel side works, the one facing the peer avoids a loop
	if first.get("free", false) and leave_a.dot(chord) < 0.0:
		leave_a = -leave_a
	if second.get("free", false) and leave_b.dot(-chord) < 0.0:
		leave_b = -leave_b
	# @AI:WHY G2 solve: doc section 2-3 shapes C or S from the endpoint curvatures
	var plan := BuildMode.transition_g2(p0, p3, leave_a, leave_b, float(first.get("kappa", 0.0)), float(second.get("kappa", 0.0)))
	var offsets: PackedVector3Array = plan["offsets"]
	graph.set_edge_curve(edge_id, offsets[0], offsets[1])
	# @AI:WHY tangents from the same offsets: a split of this connector must keep its shape
	var tangent_a := offsets[0].normalized() if offsets[0].length() > RoadGeometry.EPS else chord.normalized()
	var tangent_b := offsets[1].normalized() if offsets[1].length() > RoadGeometry.EPS else -chord.normalized()
	graph.set_edge_tangents(edge_id, tangent_a, tangent_b)
	_selected_edge = edge_id
	_selected_node = -1
	_selected_lane = 0
	_update_markers()
	_update_info()
	var shape_name := "C 型" if int(plan["shape"]) == BuildMode.Shape.C else "S 型"
	hud.set_info("过渡段 #%d 已生成 · %s · 原道路曲线未改动" % [edge_id, shape_name])


# @AI:FN <=_replace_click, box release ; belongs to the caller mouse transaction
func _apply_replace(edge_ids: PackedInt32Array) -> void:
	if _replace_preset == null:
		hud.set_info("道路替换: 先在顶部选择目标道路类型")
		return
	if edge_ids.is_empty():
		hud.set_info("道路替换: 这个范围内没有道路")
		return
	var applied := RoadReplace.apply_many(graph, edge_ids, _replace_preset, _replace_keep_width)
	_update_info()
	hud.set_info("已替换 %d 条道路为 %s,走向与曲线保持不变" % [applied, _replace_preset.name])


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
	_preserve_curves = on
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


# @AI:FN <=_on_road_preset_selected, _on_replace_preset_selected ; id lookup
func _find_preset(preset_id: String) -> RoadPreset:
	for preset in hud.build_presets():
		if preset.id == preset_id:
			return preset
	return null


# @AI:FN <=hud.road_preset_save_requested ; current selection or defaults become a card
func _on_road_preset_save_requested() -> void:
	var stamp := "自定义 %d" % (Time.get_ticks_msec() % 1000)
	var preset: RoadPreset
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		preset = RoadPreset.from_edge(graph.edges[_selected_edge], stamp, RoadPreset.CATEGORY_CUSTOM)
	else:
		preset = RoadPreset.from_defaults(_road_defaults, null, stamp, RoadPreset.CATEGORY_CUSTOM)
	hud.add_build_preset(preset)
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
# @AI:WHY 一并恢复箭头: 对接删除后箭头必须回到自动, 否则残留上一轮的组合图标
func _on_junction_guide_clear_requested() -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	var design := graph.get_junction_design(_selected_node)
	if design == null or design.guide_overrides.is_empty():
		return
	_history.begin(graph)
	var lanes: Array[Vector2i] = []
	for row in design.guide_overrides:
		var lane := Vector2i(int(row.x), int(row.y))
		if not lanes.has(lane):
			lanes.append(lane)
	design.guide_overrides.clear()
	graph.set_junction_design(_selected_node, design)
	for lane in lanes:
		graph.set_lane_arrow(lane.x, lane.y, Lane.Arrow.AUTO)
	# @AI:WHY 清空同样要回传: 下游已无对接, 上游必须回到 AUTO
	_propagate_guide_arrows_upstream(lanes)
	_history.commit(graph, "junction.guide.clear")
	_cancel_guide_click()
	_update_info()
	hud.set_info("已清除本交口全部导向连线")


# @AI:FN <=hud.junction_channel_changed ; right-turn channelization of one arm
func _on_junction_channel_changed(edge: int, enabled: bool, lane_width: float, taper: float, island_width: float) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_history.begin(graph)
	var design := graph.get_or_create_junction_design(_selected_node)
	if design == null:
		_history.commit(graph, "junction.design")
		return
	design.set_channelization(edge, enabled, lane_width, taper, island_width)
	graph.set_junction_design(_selected_node, design)
	_history.commit(graph, "junction.design")
	_update_info()


# @AI:FN <=hud.junction_wait_changed ; wait area kind + depth + offset of one arm
func _on_junction_wait_changed(edge: int, kind: int, length: float, offset: float) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_history.begin(graph)
	var design := graph.get_or_create_junction_design(_selected_node)
	if design == null:
		_history.commit(graph, "junction.design")
		return
	design.set_wait_area(edge, kind, length, offset)
	graph.set_junction_design(_selected_node, design)
	_history.commit(graph, "junction.design")
	_update_info()


# @AI:BLOCK tags=signal,phase,timing,monitor
# @AI:FN <=_process ; throttled monitor refresh, then a plan refill only on a real change
# @AI:WHY compare node + timings: a 0.25 s push would overwrite an unsaved row draft
func _tick_signal_ui(delta: float) -> void:
	if sim_world == null or hud == null:
		return
	_signal_ui_timer += delta
	if _signal_ui_timer >= SIGNAL_UI_INTERVAL:
		_signal_ui_timer = 0.0
		hud.set_signal_monitor(sim_world.signal_statuses())
	_perf_ui_timer += delta
	if _perf_ui_timer >= PERF_UI_INTERVAL:
		_perf_ui_timer = 0.0
		hud.set_perf_stats(Engine.get_frames_per_second(), sim_world.vehicles.count())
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


# @AI:FN <=_on_tool_changed, _handle_left_click ; stable tool label for log rows
func _tool_name(tool: int) -> String:
	match tool:
		RoadHUD.Tool.BUILD:
			return "build"
		RoadHUD.Tool.SELECT:
			return "select"
		RoadHUD.Tool.DELETE:
			return "delete"
		RoadHUD.Tool.SPLIT:
			return "split"
		RoadHUD.Tool.CROSS:
			return "cross"
		RoadHUD.Tool.LINE:
			return "line"
		RoadHUD.Tool.MERGE:
			return "merge"
		RoadHUD.Tool.EYEDROPPER:
			return "eyedropper"
	return "unknown(%d)" % tool
