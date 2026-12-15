extends RoadBuilderInput

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part7_bootstrap|extends=main_input.gd|deps=main_input.gd,sim_world.gd,sim_view.gd,signal_router.gd,point_util.gd|callers=none_root_node3d|risk=4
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


# @AI:BLOCK tags=ready,bootstrap,scene.node
# @AI:FN entry: children self-init -> ground/topology/markers/hud -> one rendered frame -> graph build
# @AI:WHY hud.connect last: the children own their setup now, main only wires hud after they finished
func _ready() -> void:
	Log.set_enabled(log_enabled)
	Log.info("app start", "main", "_ready")
	# @AI:WHY before any save load: migration_enabled and the capture thresholds must exist first
	JunctionConfig.load_from_disk()
	_setup_ground()
	# @AI:WHY topology reads the builder curve cache: one split path for auto junction and tools
	_topology = RoadTopology.new(graph, builder.get_edge_curve, builder.query_edges_near_segment)
	# @AI:VAR eyedropper: road only registry today, other object types just register_target
	_eyedropper = EyedropperTool.new()
	_eyedropper.registry = PickRegistry.road_defaults()
	_eyedropper.setup(graph, builder)
	_setup_markers()
	_connect_hud()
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
	# @AI:WHY gate: the first rendered frame runs before the graph exists, tools must not read it
	if not _boot_done:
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
	# @AI:WHY camera motion and orbit both own the view: the hover readout is unreadable while the view
	# @AI:WHY glides, and the pick sweep is the only per-frame cost that mouse motion added to a pan
	var cam := camera_rig.get_camera()
	var cam_xf := cam.global_transform if cam != null else Transform3D()
	var cam_moving := cam_xf != _hover_cam_seen
	_hover_cam_seen = cam_xf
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
		return _ground_point_at(get_viewport().get_mouse_position(), _build_height_b)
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
	var preview_from := _preview_origin() if _tool == RoadHUD.Tool.BUILD else Vector3.INF
	if hit.is_hit() and preview_from.is_finite():
		var target := _snap_target(hit.point, _build_height_b)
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


# @AI:FN <=_process ; ghost box between chain anchor and cursor/nearest node
func _update_preview(from: Vector3, to: Vector3) -> void:
	var delta := to - from
	var length := delta.length()
	if length < PREVIEW_MIN_LENGTH:
		_preview.visible = false
		hud.set_measure("")
		return
	_preview.visible = true
	_preview.position = (from + to) * 0.5 + Vector3(0.0, PREVIEW_LIFT + _build_height_mid(), 0.0)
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
