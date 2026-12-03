class_name RoadHUDJunctionPanel
extends RoadHUDMarkingPanel

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part3_junction|extends=hud_marking_panel.gd|deps=hud_marking_panel.gd,hud_base.gd,road_graph.gd,junction_arm.gd,junction_arm_row.gd,junction_marking_entry.gd,crosswalk_entry.gd,median_pair_entry.gd,ui_factory.gd|callers=main.gd,main_ui.gd|next=hud_editor.gd|risk=3
#@ai:split=part3/7|next=hud_editor.gd
#@ai:tags=hud,junction,junction.arm,junction.marking,crosswalk,median.pair,lights,arm.row,junction.design,guide.edit,lane.link,channelization,wait.area,signal,phase,timing,monitor,clipboard
# @AI:INVARIANT arm row index stays parallel to _arm_rows / _arm_edges; signals bind by edge id
# @AI:INVARIANT junction row key is "edge:slot" for paint and "x:edge:slot" for crosswalks
# @AI:INVARIANT signal panel never writes road_graph: a save leaves through signal_phase_saved only
# @AI:WHY part 3 owns arms + junction paint + seam toggles, all keyed by the selected node
# @AI:BLOCK tags=junction,arm,junction.marking,crosswalk,median.pair,signal

# @AI:SCHEMA SignalPhaseRow: row:HBoxContainer ; red:DragNumber ; yellow:DragNumber ; green:DragNumber
# @AI:WHY nested typed record instead of a string-keyed Dictionary: field names stay checked
class SignalPhaseRow extends RefCounted:
	var row: HBoxContainer
	var red: DragNumber
	var yellow: DragNumber
	var green: DragNumber

	# @AI:FN <=_make_signal_phase_row ; one record per phase row
	func _init(bound_row: HBoxContainer, bound_red: DragNumber, bound_yellow: DragNumber, bound_green: DragNumber) -> void:
		row = bound_row
		red = bound_red
		yellow = bound_yellow
		green = bound_green


# @AI:SCHEMA SignalMonitorRow: title:Label ; status:Label ; cached colours
class SignalMonitorRow extends RefCounted:
	var title: Label
	var status: Label
	# @AI:VAR applied colour cache: a same-colour override still reshapes + redraws the label
	var title_color := Color(-1.0, -1.0, -1.0, -1.0)
	var status_color := Color(-1.0, -1.0, -1.0, -1.0)

	# @AI:FN <=_make_signal_monitor_row ; one record per configured signal node
	func _init(bound_title: Label, bound_status: Label) -> void:
		title = bound_title
		status = bound_status


# @AI:VAR wait kind labels: index == JunctionDesign.WaitKind
const DESIGN_WAIT_LABELS: PackedStringArray = ["无", "直行", "左转"]

# @AI:VAR design metrics: the shared 0.25 m step of every design field
const DESIGN_SPIN_STEP := 0.25

# @AI:VAR signal panel: mode tabs, lamp labels/colors follow SignalPlan.State order
const SIGNAL_MODE_LABELS: PackedStringArray = ["参数配置", "实时监控"]
const SIGNAL_STATE_LABELS: PackedStringArray = ["绿灯", "黄灯", "红灯"]
const SIGNAL_STATE_COLORS: Array[Color] = [Color(0.30, 0.85, 0.40), Color(1.0, 0.80, 0.16), Color(1.0, 0.32, 0.28)]
const SIGNAL_FIELD_WIDTH := 52.0
const SIGNAL_BUTTON_WIDTH := 26.0
const SIGNAL_CONFIG_HINT := "逐相位配置红灯(全红窗口)/黄灯/绿灯时长(0~600秒),单相位保存,支持复制粘贴"
const SIGNAL_EMPTY_HINT := "选择度数不小于 3 的路口后可配置信号机"

# @AI:VAR signal section: config box and monitor box are two views of one card section
var _signal_section: VBoxContainer
var _signal_config_box: VBoxContainer
var _signal_monitor_box: VBoxContainer

# @AI:VAR signal config rows: node id + one row per phase, rebuilt only when the phase count changes
var _signal_phase_box: VBoxContainer
var _signal_phase_rows: Dictionary[int, SignalPhaseRow] = {}
var _signal_node := -1
var _signal_hint: Label
var _signal_cycle_label: Label
var _signal_error_label: Label
var _signal_status_label: Label

# @AI:VAR signal monitor rows: node id -> reused row, a refresh only adds and removes differences
var _signal_monitor_list: VBoxContainer
var _signal_monitor_rows: Dictionary[int, SignalMonitorRow] = {}
var _signal_monitor_placeholder: Label

# @AI:VAR signal clipboard: x=red y=green z=yellow, x < 0 means empty
var _signal_clipboard := Vector3(-1.0, -1.0, -1.0)

# @AI:VAR junction paint rows: pooled by index, a rebuild only re-binds key + selection
# @AI:WHY pool: one row owns three OptionButtons with static item lists; recreating them cost ~150ms
var _junction_marking_pool: Array[HBoxContainer] = []
# @AI:VAR build token: a newer selection cancels the incremental build of the previous one
var _junction_build_token := 0
# @AI:VAR pending flag: rows are still landing, a refresh must re-bind instead of trusting keys
var _junction_build_pending := false

# @AI:VAR incremental row build budget per frame in microseconds
const JUNCTION_ROW_BUILD_BUDGET_US := 4000


func _build_junction_marking_panel(marking_page: VBoxContainer) -> void:
	# @AI:VAR junction paint rows: same page as road markings, swapped by selection mode
	_junction_marking_section = VBoxContainer.new()
	_junction_marking_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	marking_page.add_child(_junction_marking_section)
	# @AI:WHY per arm slots: junction paint is stored on each connected edge, like road paint
	var junction_marking_body := _collapsible_section(_junction_marking_section, "路口标线")
	var junction_marking_scroll := ScrollContainer.new()
	junction_marking_scroll.custom_minimum_size = Vector2(0.0, MARKING_SCROLL_HEIGHT)
	junction_marking_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	junction_marking_body.add_child(junction_marking_scroll)
	_junction_marking_box = VBoxContainer.new()
	_junction_marking_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_junction_marking_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	junction_marking_scroll.add_child(_junction_marking_box)
	# @AI:VAR clear-all row: outside the scroll so it never scrolls away with the paint rows
	_junction_markings_clear = SaveConfirmButton.new()
	_junction_markings_clear.set_action("清除所有", true)
	_junction_markings_clear.set_action_tooltip("清除本节点全部路口/过渡段标线,斑马线不受影响")
	_junction_markings_clear.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	_junction_markings_clear.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_junction_markings_clear.visible = false
	junction_marking_body.add_child(_junction_markings_clear)
	_junction_markings_clear.confirmed.connect(func(): junction_markings_clear_requested.emit())

	# @AI:VAR crosswalk rows: child menu of 路口标线, per arm band length + colour
	_crosswalk_section = VBoxContainer.new()
	_crosswalk_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	junction_marking_body.add_child(_crosswalk_section)
	var crosswalk_body := _collapsible_section(_crosswalk_section, "斑马线")
	_crosswalk_box = GridContainer.new()
	_crosswalk_box.columns = 2
	_crosswalk_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_crosswalk_box.add_theme_constant_override("h_separation", LANE_ROW_SEPARATION)
	_crosswalk_box.add_theme_constant_override("v_separation", LANE_ROW_SEPARATION)
	crosswalk_body.add_child(_crosswalk_box)


func _build_junction_panel(junction_page: VBoxContainer) -> void:
	# @AI:VAR junction page: arm offsets with bulk check buttons, then the detail toggles
	_section(junction_page, "交口手臂偏移")
	_junction_hint = HudUiFactory.label("勾选道路显示偏移控制柄，可多选", FONT_SECTION, COLOR_MUTED)
	junction_page.add_child(_junction_hint)
	var arm_tools := HBoxContainer.new()
	arm_tools.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	junction_page.add_child(arm_tools)
	_arm_all_button = Button.new()
	_arm_all_button.text = "全选"
	_arm_all_button.theme_type_variation = &"GhostButton"
	_arm_all_button.focus_mode = Control.FOCUS_NONE
	_arm_all_button.tooltip_text = "显示全部连接道路的偏移控制柄"
	_arm_all_button.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	arm_tools.add_child(_arm_all_button)
	_arm_all_button.pressed.connect(_on_arm_select_all.bind(true))
	_arm_none_button = Button.new()
	_arm_none_button.text = "清空"
	_arm_none_button.theme_type_variation = &"GhostButton"
	_arm_none_button.focus_mode = Control.FOCUS_NONE
	_arm_none_button.tooltip_text = "隐藏全部偏移控制柄"
	_arm_none_button.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	arm_tools.add_child(_arm_none_button)
	_arm_none_button.pressed.connect(_on_arm_select_all.bind(false))
	_junction_arms_box = VBoxContainer.new()
	_junction_arms_box.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	junction_page.add_child(_junction_arms_box)
	junction_page.add_child(HSeparator.new())
	_section(junction_page, "路口细节")
	_crosswalk_check = CheckBox.new()
	_crosswalk_check.text = "自动生成斑马线"
	_crosswalk_check.button_pressed = true
	junction_page.add_child(_crosswalk_check)
	_crosswalk_check.toggled.connect(_on_crosswalks_toggled)
	_lights_check = CheckBox.new()
	_lights_check.text = "自动生成红绿灯"
	_lights_check.button_pressed = true
	junction_page.add_child(_lights_check)
	_lights_check.toggled.connect(_on_lights_toggled)
	_transition_median_check = CheckBox.new()
	_transition_median_check.text = "自动生成过渡隔离带"
	_transition_median_check.button_pressed = true
	_transition_median_check.tooltip_text = "过渡段自动连接两侧道路的绿化带与护栏"
	junction_page.add_child(_transition_median_check)
	_transition_median_check.toggled.connect(_on_transition_median_toggled)
	# @AI:VAR manual pairing rows: shown only for a deg-2 node whose arms carry medians
	_transition_pair_box = VBoxContainer.new()
	_transition_pair_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_transition_pair_box.visible = false
	junction_page.add_child(_transition_pair_box)
	junction_page.add_child(HSeparator.new())
	_build_junction_design_panel(junction_page)
	_prop_card.panel.visible = false


# @AI:FN <=hud.gd:_build_inspector ; phase timing editor + live monitor of every configured node
# @AI:INVARIANT the section is the whole 红绿灯 tab page, it never writes road_graph
func _build_signal_panel(junction_page: VBoxContainer) -> void:
	_signal_section = VBoxContainer.new()
	_signal_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	junction_page.add_child(_signal_section)
	var body := _collapsible_section(_signal_section, "红绿灯")

	# @AI:VAR mode tabs: two exclusive toggle buttons, one view each
	var modes := HBoxContainer.new()
	modes.add_theme_constant_override("separation", TAB_SEPARATION)
	body.add_child(modes)
	var group := ButtonGroup.new()
	for i in SIGNAL_MODE_LABELS.size():
		var mode_button := Button.new()
		mode_button.text = SIGNAL_MODE_LABELS[i]
		mode_button.toggle_mode = true
		mode_button.button_group = group
		mode_button.focus_mode = Control.FOCUS_NONE
		mode_button.theme_type_variation = &"TabButton"
		mode_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mode_button.custom_minimum_size = Vector2(0.0, TAB_HEIGHT)
		mode_button.add_theme_font_size_override("font_size", FONT_SMALL)
		modes.add_child(mode_button)
		mode_button.toggled.connect(_on_signal_mode_toggled.bind(i))
		if i == 0:
			mode_button.set_pressed_no_signal(true)

	_signal_config_box = VBoxContainer.new()
	_signal_config_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	body.add_child(_signal_config_box)
	_signal_hint = HudUiFactory.label(SIGNAL_CONFIG_HINT, FONT_SMALL, COLOR_MUTED)
	_signal_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_signal_config_box.add_child(_signal_hint)
	_signal_cycle_label = HudUiFactory.label("周期 0.0 s / 0 个相位", FONT_ROW, COLOR_ROW_LABEL)
	_signal_config_box.add_child(_signal_cycle_label)
	_signal_phase_box = VBoxContainer.new()
	_signal_phase_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_signal_config_box.add_child(_signal_phase_box)
	_signal_error_label = HudUiFactory.label("", FONT_SMALL, COLOR_TOTAL_WARN)
	_signal_error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_signal_config_box.add_child(_signal_error_label)
	_signal_status_label = HudUiFactory.label("", FONT_SMALL, COLOR_MUTED)
	_signal_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_signal_config_box.add_child(_signal_status_label)

	_signal_monitor_box = VBoxContainer.new()
	_signal_monitor_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_signal_monitor_box.visible = false
	body.add_child(_signal_monitor_box)
	var monitor_hint := HudUiFactory.label("实时显示全部已配置路口的信号机状态", FONT_SMALL, COLOR_MUTED)
	monitor_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_signal_monitor_box.add_child(monitor_hint)
	_signal_monitor_list = VBoxContainer.new()
	_signal_monitor_list.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_signal_monitor_box.add_child(_signal_monitor_list)
	_signal_monitor_placeholder = HudUiFactory.label("暂无已配置信号机的路口", FONT_SMALL, COLOR_MUTED)
	_signal_monitor_box.add_child(_signal_monitor_placeholder)


# @AI:FN <=mode tab buttons ; 0 = config, 1 = monitor
func _on_signal_mode_toggled(on: bool, mode: int) -> void:
	if not on:
		return
	if _signal_config_box != null:
		_signal_config_box.visible = mode == 0
	if _signal_monitor_box != null:
		_signal_monitor_box.visible = mode == 1


# @AI:FN <=_build_junction_panel ; lane link section on top of the three shared design sections
# @AI:INVARIANT the whole block hides while no junction is selected, clear_junction_design does it
func _build_junction_design_panel(junction_page: VBoxContainer) -> void:
	_junction_design_box = VBoxContainer.new()
	_junction_design_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_junction_design_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_junction_design_box.visible = false
	junction_page.add_child(_junction_design_box)

	# @AI:VAR lane links: only the 3D drag wires remain, no road paint setting and no dropdown
	var guide_body := _collapsible_section(_junction_design_box, "车道导向")
	# @AI:WHY hint row: 车道导向是纯数据对接, 只在编辑模式画辅助提示线
	var guide_hint := HudUiFactory.label("点击端点小球选中进口车道,可连接目标变绿、已连接目标变橙;再点一次建立或删除对接;交口与过渡段均可用,仅供车流模拟使用", FONT_SMALL, COLOR_MUTED)
	guide_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	guide_body.add_child(guide_hint)
	# @AI:VAR guide edit toggle: pressed state arms the drag-to-connect endpoint gizmos in 3D
	_junction_guide_edit_button = Button.new()
	_junction_guide_edit_button.text = "编辑导向连线"
	_junction_guide_edit_button.toggle_mode = true
	_junction_guide_edit_button.focus_mode = Control.FOCUS_NONE
	_junction_guide_edit_button.tooltip_text = "按下进口车道端点小球,高亮的目标为方向相反的出口车道,松开即建立对接"
	_junction_guide_edit_button.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	guide_body.add_child(_junction_guide_edit_button)
	_junction_guide_edit_button.toggled.connect(_on_junction_guide_edit_toggled)
	# @AI:VAR clear guide links: one click wipes every lane link of this junction
	var clear_guide_button := Button.new()
	clear_guide_button.text = "清除导向连线"
	clear_guide_button.theme_type_variation = &"GhostButton"
	clear_guide_button.focus_mode = Control.FOCUS_NONE
	clear_guide_button.tooltip_text = "删除本交口全部车道对接,并把相关车道箭头恢复为自动"
	clear_guide_button.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	guide_body.add_child(clear_guide_button)
	clear_guide_button.pressed.connect(_on_junction_guide_clear_requested)

	# @AI:VAR right-turn channelization: one row per incident edge
	# @AI:WHY 外层容器保存: 过渡段没有手臂行时整块(标题+内容)一起隐藏
	_channel_section = VBoxContainer.new()
	_channel_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_junction_design_box.add_child(_channel_section)
	var channel_body := _collapsible_section(_channel_section, "右转渠化")
	var channel_hint := HudUiFactory.label("启用后展宽一条右转专用道,渐变段在路口前收拢", FONT_SMALL, COLOR_MUTED)
	channel_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	channel_body.add_child(channel_hint)
	_channel_box = VBoxContainer.new()
	_channel_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	channel_body.add_child(_channel_box)

	# @AI:VAR wait areas: one row per incident edge
	_wait_section = VBoxContainer.new()
	_wait_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_junction_design_box.add_child(_wait_section)
	var wait_body := _collapsible_section(_wait_section, "待行区")
	var wait_hint := HudUiFactory.label("直行或左转待行区,退让量以停止线为基准", FONT_SMALL, COLOR_MUTED)
	wait_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	wait_body.add_child(wait_hint)
	_wait_box = VBoxContainer.new()
	_wait_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	wait_body.add_child(_wait_box)


# @AI:BLOCK tags=junction.design,api
# @AI:FN <=selection_presenter.gd:_update_info ; refill in place, rebuild only when edges changed
# @AI:WHY ids come from _arm_edges: 设计行跟随 set_junction_arms 已写入的臂集合
func set_junction_design(design: JunctionDesign) -> void:
	if _junction_design_box == null:
		return
	var ids: PackedInt32Array = _arm_edges.duplicate()
	var safe: JunctionDesign = design if design != null else JunctionDesign.new()
	_is_syncing = true
	_junction_design_box.visible = true
	# @AI:WHY 过渡段(deg-2 只有 2 条手臂)没有渠化与待行区网格: 只保留车道导向
	var has_arms := ids.size() >= 3
	if _channel_section != null:
		_channel_section.visible = has_arms
	if _wait_section != null:
		_wait_section.visible = has_arms
	if not _design_edges_match(ids):
		_design_edges = ids
		_rebuild_design_rows()
	_fill_design_controls(ids, safe)
	_is_syncing = false
	# @AI:WHY refresh after the rows exist: the card scroll height is cached per tab switch
	_update_card_scrolls()


# @AI:FN <=selection_presenter.gd:_update_info road/none branch ; drop rows, hide the block
func clear_junction_design() -> void:
	if _junction_design_box == null:
		return
	_is_syncing = true
	_design_edges.clear()
	_clear_design_rows()
	# @AI:WHY 恢复两区显示: 上一次选中的过渡段不应影响下一个交口
	if _channel_section != null:
		_channel_section.visible = true
	if _wait_section != null:
		_wait_section.visible = true
	# @AI:WHY reset edit mode with the block: a hidden panel must not keep the 3D wire armed
	if _junction_guide_edit_button != null:
		_junction_guide_edit_button.set_pressed_no_signal(false)
	_junction_design_box.visible = false
	_is_syncing = false
	_update_card_scrolls()


# @AI:FN <=set_junction_design ; true when the incident edge set matches the row set
func _design_edges_match(ids: PackedInt32Array) -> bool:
	if ids.size() != _design_edges.size():
		return false
	for i in ids.size():
		if ids[i] != _design_edges[i]:
			return false
	return true


# @AI:FN <=set_junction_design ; refill every per-arm row value without an echo
func _fill_design_controls(ids: PackedInt32Array, design: JunctionDesign) -> void:
	for edge_id in ids:
		var channel: Vector4 = design.channelization.get(edge_id, Vector4.ZERO)
		var check := _channel_checks.get(edge_id) as CheckBox
		if check != null:
			check.set_pressed_no_signal(channel.x > 0.5)
		_set_spin(_channel_lane_rows, edge_id, channel.y if channel.y > 0.0 else JunctionDesign.CHANNEL_LANE_MIN)
		_set_spin(_channel_taper_rows, edge_id, channel.z)
		_set_spin(_channel_island_rows, edge_id, channel.w if channel.w > 0.0 else JunctionDesign.ISLAND_WIDTH_MIN)
		var wait: Vector3 = design.wait_areas.get(edge_id, Vector3.ZERO)
		var option := _wait_options.get(edge_id) as OptionButton
		if option != null:
			option.select(clampi(int(wait.x), 0, DESIGN_WAIT_LABELS.size() - 1))
		_set_spin(_wait_length_rows, edge_id, wait.y)
		_set_spin(_wait_offset_rows, edge_id, wait.z)


# @AI:FN <=_fill_design_controls ; one row field, untouched when the row is gone
func _set_spin(rows: Dictionary[int, SpinBox], edge_id: int, value: float) -> void:
	var spin := rows.get(edge_id) as SpinBox
	if spin != null:
		spin.value = value


# @AI:FN <=set_junction_design, clear_junction_design ; free every per-arm row
func _clear_design_rows() -> void:
	HudUiFactory.free_children(_channel_box)
	HudUiFactory.free_children(_wait_box)
	_channel_rows.clear()
	_channel_checks.clear()
	_channel_lane_rows.clear()
	_channel_taper_rows.clear()
	_channel_island_rows.clear()
	_wait_rows.clear()
	_wait_options.clear()
	_wait_length_rows.clear()
	_wait_offset_rows.clear()


# @AI:FN <=set_junction_design ; one channelization row + one wait row per incident edge
func _rebuild_design_rows() -> void:
	_clear_design_rows()
	for edge_id in _design_edges:
		_make_channel_row(edge_id)
		_make_wait_row(edge_id)


# @AI:FN <=_rebuild_design_rows ; 启用 + 道路标签 + 渠化车道宽 + 渐变长 + 导流岛宽
func _make_channel_row(edge_id: int) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_channel_box.add_child(row)
	var check := CheckBox.new()
	check.custom_minimum_size = Vector2(ARM_CHECK_WIDTH, 0.0)
	check.tooltip_text = "启用道路 #%d 的右转渠化" % edge_id
	row.add_child(check)
	var title := HudUiFactory.label("道路 #%d" % edge_id, FONT_SMALL, COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	var lane := _mini_spin(row, JunctionDesign.CHANNEL_LANE_MIN, JunctionDesign.CHANNEL_LANE_MAX, JunctionDesign.CHANNEL_LANE_MIN, DESIGN_SPIN_STEP)
	lane.tooltip_text = "渠化车道宽 3~6 m"
	var taper := _mini_spin(row, JunctionDesign.TAPER_MIN, JunctionDesign.TAPER_MAX, JunctionDesign.TAPER_MIN, DESIGN_SPIN_STEP)
	taper.tooltip_text = "渐变段长 5~40 m"
	var island := _mini_spin(row, JunctionDesign.ISLAND_WIDTH_MIN, JunctionDesign.ISLAND_WIDTH_MAX, JunctionDesign.ISLAND_WIDTH_MIN, DESIGN_SPIN_STEP)
	island.tooltip_text = "导流岛宽 0.5~2 m"
	check.toggled.connect(_on_channel_toggled.bind(edge_id))
	lane.value_changed.connect(_on_channel_spin.bind(edge_id))
	taper.value_changed.connect(_on_channel_spin.bind(edge_id))
	island.value_changed.connect(_on_channel_spin.bind(edge_id))
	_channel_rows[edge_id] = row
	_channel_checks[edge_id] = check
	_channel_lane_rows[edge_id] = lane
	_channel_taper_rows[edge_id] = taper
	_channel_island_rows[edge_id] = island


# @AI:FN <=_rebuild_design_rows ; 无/直行/左转 + 待行深度 + 退让量
func _make_wait_row(edge_id: int) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_wait_box.add_child(row)
	var title := HudUiFactory.label("道路 #%d" % edge_id, FONT_SMALL, COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	var option := OptionButton.new()
	for text in DESIGN_WAIT_LABELS:
		option.add_item(text)
	option.custom_minimum_size = Vector2(LANE_KIND_WIDTH, 0.0)
	row.add_child(option)
	var length := _mini_spin(row, JunctionDesign.WAIT_LENGTH_MIN, JunctionDesign.WAIT_LENGTH_MAX, JunctionDesign.WAIT_LENGTH_MIN, DESIGN_SPIN_STEP)
	length.tooltip_text = "待行区深度 3~15 m"
	var offset := _mini_spin(row, JunctionDesign.WAIT_OFFSET_MIN, JunctionDesign.WAIT_OFFSET_MAX, JunctionDesign.WAIT_OFFSET_MIN, DESIGN_SPIN_STEP)
	offset.tooltip_text = "距停止线退让 0~6 m"
	option.item_selected.connect(_on_wait_kind_selected.bind(edge_id))
	length.value_changed.connect(_on_wait_spin.bind(edge_id))
	offset.value_changed.connect(_on_wait_spin.bind(edge_id))
	_wait_rows[edge_id] = row
	_wait_options[edge_id] = option
	_wait_length_rows[edge_id] = length
	_wait_offset_rows[edge_id] = offset


# @AI:BLOCK tags=junction.arm,api
# @AI:FN <=selection_presenter.gd:_update_info ; rebuild rows only when the edge set changed
# @AI:INVARIANT unchanged edge set updates values in place to keep spinbox focus
func set_junction_arms(arms: Array[JunctionArm]) -> void:
	var ids: PackedInt32Array = []
	for arm in arms:
		ids.append(arm.edge_id)
	var same := ids.size() == _arm_edges.size()
	if same:
		for i in ids.size():
			if ids[i] != _arm_edges[i]:
				same = false
				break
	_is_syncing = true
	if same:
		for arm in arms:
			var row := _arm_rows[arm.edge_id]
			row.lateral.value = arm.lateral
			row.slide.value = arm.slide
	else:
		_clear_arm_rows()
		# @AI:WHY default all arms checked: every end face is editable right after selecting a junction
		_arm_checked = ids.duplicate()
		_arm_edges = ids
		for arm in arms:
			_arm_rows[arm.edge_id] = _make_arm_row(arm)
	_is_syncing = false
	_junction_hint.text = "勾选道路显示偏移控制柄，可多选" if not _arm_rows.is_empty() else "此路口没有连接道路"
	_arm_all_button.disabled = _arm_rows.is_empty()
	_arm_none_button.disabled = _arm_rows.is_empty()
	if not same:
		junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=selection_presenter.gd:_update_info road/none branch ; drop rows and checks
func clear_junction_arms() -> void:
	_is_syncing = true
	_clear_arm_rows()
	_arm_edges.clear()
	_arm_checked.clear()
	_is_syncing = false
	_junction_hint.text = "勾选道路显示偏移控制柄，可多选"
	_arm_all_button.disabled = true
	_arm_none_button.disabled = true


# @AI:FN <=set_junction_arms, clear_junction_arms ; frees every arm row
func _clear_arm_rows() -> void:
	for child in _junction_arms_box.get_children():
		_junction_arms_box.remove_child(child)
		child.queue_free()
	_arm_rows.clear()


# @AI:FN <=selection_presenter.gd:_update_info ; only edges with auto/manual curve context can reset
func set_curve_reset_enabled(enabled: bool) -> void:
	_curve_reset.disabled = not enabled


# @AI:FN @SPARE no current caller; checkbox sync for external toggles
func set_crosswalks(on: bool) -> void:
	_is_syncing = true
	_crosswalk_check.button_pressed = on
	_is_syncing = false


# @AI:FN @SPARE no current caller; checkbox sync for external toggles
func set_lights(on: bool) -> void:
	_is_syncing = true
	_lights_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=selection_presenter.gd:_update_info junction branch ; per node switch read back, echo guarded
func set_transition_median(on: bool) -> void:
	_is_syncing = true
	_transition_median_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=selection_presenter.gd:_update_info junction branch ; one dropdown per median run of the seam
# @AI:INVARIANT row indexes stay parallel to _transition_pair_entries: signals bind by int
func set_transition_median_pairs(entries: Array[MedianPairEntry]) -> void:
	_is_syncing = true
	_transition_pair_entries = entries
	_ensure_transition_pair_rows(entries.size())
	for i in entries.size():
		_fill_transition_pair_row(_transition_pair_rows[i], entries[i])
	_transition_pair_box.visible = not entries.is_empty()
	_is_syncing = false
	# @AI:WHY refresh after the rows exist: the card scroll height is cached per tab switch
	_update_card_scrolls()


# @AI:FN <=set_transition_median_pairs ; reuse row widgets so a sync keeps the panel layout
func _ensure_transition_pair_rows(count: int) -> void:
	while _transition_pair_rows.size() > count:
		var extra: OptionButton = _transition_pair_rows.pop_back()
		extra.get_parent().queue_free()
	while _transition_pair_rows.size() < count:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
		_transition_pair_box.add_child(row)
		var label := HudUiFactory.label("", FONT_SECTION, COLOR_MUTED)
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.clip_text = true
		row.add_child(label)
		var option := OptionButton.new()
		option.fit_to_longest_item = false
		option.clip_text = true
		option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(option)
		# @AI:WHY get_popup().id_pressed: OptionButton has no id_pressed signal; item_selected never fires on re-selecting the same item, so "unlink when already joined" would break
		option.get_popup().id_pressed.connect(_on_transition_pair_selected.bind(_transition_pair_rows.size()))
		_transition_pair_rows.append(option)


# @AI:FN <=set_transition_median_pairs ; label + items: auto, unjoined, same-kind partners
func _fill_transition_pair_row(option: OptionButton, entry: MedianPairEntry) -> void:
	var label := option.get_parent().get_child(0) as Label
	if label != null:
		label.text = entry.label
	option.clear()
	option.add_item("自动(就近)")
	option.add_item("不连接")
	var selected := 1 if entry.mode == RoadGraph.MedianLink.NONE else 0
	for i in entry.peers.size():
		var peer := entry.peers[i]
		option.add_item(entry.peer_labels[i] if i < entry.peer_labels.size() else "同类隔离带")
		if entry.mode == RoadGraph.MedianLink.PAIR and peer.x == entry.peer_edge and peer.y == entry.peer_lane:
			selected = i + 2
	option.select(selected)


# @AI:BLOCK tags=junction.marking,row
# @AI:FN <=selection_presenter.gd:_update_info junction branch ; rows are custom links + crosswalks of this node
# @AI:INVARIANT road slot paint never enters this list: it is not removable here
func set_junction_markings(entries: Array[JunctionMarkingEntry]) -> void:
	var keys: PackedStringArray = []
	for entry in entries:
		keys.append(entry.key)
	var same := HudUiFactory.keys_match(keys, _junction_marking_keys) and not _junction_build_pending
	_abort_junction_clear()
	_is_syncing = true
	_junction_marking_keys = keys
	_junction_auto_specs.clear()
	for entry in entries:
		_junction_auto_specs[entry.key] = entry.auto_spec
	if same:
		for entry in entries:
			var option := _junction_marking_rows.get(entry.key) as OptionButton
			if option != null:
				option.select(clampi(entry.form, 0, RoadEdge.MARKING_FORM_COUNT - 1))
			var pattern_option := _junction_marking_pattern_rows.get(entry.key) as OptionButton
			if pattern_option != null:
				pattern_option.select(clampi(entry.pattern, 0, RoadEdge.MARKING_PATTERN_COUNT - 1))
			var color_option := _junction_marking_color_rows.get(entry.key) as OptionButton
			if color_option != null:
				color_option.select(clampi(entry.color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	else:
		_rebuild_junction_marking_rows(entries)
	_apply_junction_auto_labels()
	_is_syncing = false
	_apply_junction_marking_hover()
	_refresh_junction_clear_button()


# @AI:FN <=set_junction_markings ; AUTO items show the resolved spec like the road rows
func _apply_junction_auto_labels() -> void:
	for key in _junction_marking_rows:
		var spec: Vector3i = _junction_auto_specs.get(key, Vector3i(-1, -1, -1))
		if spec.x < 0:
			continue
		_junction_marking_rows[key].set_item_text(0, "自动(%s)" % MARKING_FORM_SHORT[spec.x])
		var pattern_option := _junction_marking_pattern_rows.get(key) as OptionButton
		if pattern_option != null:
			pattern_option.set_item_text(0, "自动(%s)" % MARKING_PATTERN_SHORT[spec.z])
		var color_option := _junction_marking_color_rows.get(key) as OptionButton
		if color_option != null:
			color_option.set_item_text(0, "自动(%s)" % MARKING_COLOR_SHORT[spec.y])


# @AI:FN <=selection_presenter.gd:_update_info road/none branch ; drop per-arm rows
func clear_junction_markings() -> void:
	_junction_build_token += 1
	_junction_build_pending = false
	_junction_marking_keys.clear()
	_junction_auto_specs.clear()
	_junction_marking_rows.clear()
	_junction_marking_pattern_rows.clear()
	_junction_marking_color_rows.clear()
	for row in _junction_marking_pool:
		row.visible = false
	_hover_junction_marking = ""
	_refresh_junction_clear_button()


# @AI:FN <=set_junction_markings, clear_junction_markings ; button follows the clearable row count
func _refresh_junction_clear_button() -> void:
	if _junction_markings_clear == null:
		return
	var has_rows := not _junction_marking_keys.is_empty()
	_junction_markings_clear.visible = has_rows
	_junction_markings_clear.set_enabled(has_rows)
	if not has_rows:
		_junction_markings_clear.abort()


# @AI:FN <=set_junction_markings, _rebuild_junction_marking_rows ; a pending confirm dies with its rows
func _abort_junction_clear() -> void:
	if _junction_markings_clear != null:
		_junction_markings_clear.abort()


# @AI:FN <=selection_presenter.gd:_update_info junction branch ; crosswalk rows: band length + colour
func set_crosswalk_rows(entries: Array[CrosswalkEntry]) -> void:
	if _crosswalk_box == null:
		return
	var keys: PackedStringArray = []
	for entry in entries:
		keys.append(entry.key)
	var same := HudUiFactory.keys_match(keys, _crosswalk_keys)
	_is_syncing = true
	_crosswalk_keys = keys
	if same:
		for entry in entries:
			var field := _crosswalk_length_rows.get(entry.key) as DragNumber
			if field != null:
				field.set_value(entry.length, false)
			var color_option := _crosswalk_color_rows.get(entry.key) as OptionButton
			if color_option != null:
				color_option.select(clampi(entry.color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	else:
		_rebuild_crosswalk_rows(entries)
	_is_syncing = false


# @AI:FN <=selection_presenter.gd:_update_info road/none branch ; drop crosswalk rows
func clear_crosswalk_rows() -> void:
	if _crosswalk_box == null:
		return
	_crosswalk_keys.clear()
	_crosswalk_length_rows.clear()
	_crosswalk_color_rows.clear()
	_crosswalk_rows.clear()
	HudUiFactory.free_children(_crosswalk_box)


# @AI:FN <=set_crosswalk_rows ; length field + unit + colour dropdown, two arms per grid row
func _rebuild_crosswalk_rows(entries: Array[CrosswalkEntry]) -> void:
	HudUiFactory.free_children(_crosswalk_box)
	_crosswalk_length_rows.clear()
	_crosswalk_color_rows.clear()
	_crosswalk_rows.clear()
	for entry in entries:
		var key := entry.key
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
		_crosswalk_box.add_child(row)
		var field := _make_number_field(RoadEdge.CROSSWALK_LENGTH_MIN, RoadEdge.CROSSWALK_LENGTH_MAX, 0.25, entry.length, 2)
		field.tooltip_text = "斑马线条带长度(行人左右方向)"
		field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		field.value_changed.connect(_on_crosswalk_length_field_changed.bind(key))
		row.add_child(field)
		var unit := HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED)
		unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		row.add_child(unit)
		var color_option := OptionButton.new()
		_fill_marking_color_option(color_option)
		color_option.custom_minimum_size = Vector2(CROSSWALK_COLOR_WIDTH, 0.0)
		color_option.select(clampi(entry.color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
		color_option.mouse_filter = Control.MOUSE_FILTER_PASS
		color_option.item_selected.connect(_on_crosswalk_color_selected.bind(key))
		color_option.mouse_entered.connect(_on_junction_marking_hover.bind(key))
		color_option.mouse_exited.connect(_on_junction_marking_unhover.bind(key))
		row.add_child(color_option)
		row.mouse_entered.connect(_on_junction_marking_hover.bind(key))
		row.mouse_exited.connect(_on_junction_marking_unhover.bind(key))
		_crosswalk_length_rows[key] = field
		_crosswalk_color_rows[key] = color_option
		_crosswalk_rows[key] = row
	if _hover_junction_marking != "" and not _crosswalk_rows.has(_hover_junction_marking) and not _junction_marking_rows.has(_hover_junction_marking):
		_hover_junction_marking = ""


# @AI:FN <=crosswalk length field ; gated emit, one graph write per change
func _on_crosswalk_length_field_changed(value: float, key: String) -> void:
	if _is_syncing:
		return
	crosswalk_length_changed.emit(key, value)


# @AI:FN <=crosswalk colour dropdown ; gated emit
func _on_crosswalk_color_selected(index: int, key: String) -> void:
	if _is_syncing:
		return
	crosswalk_color_changed.emit(key, index)


# @AI:FN <=set_junction_markings ; one row per custom link or crosswalk, key comes from main
# @AI:WHY pooled + budgeted: creating dozens of rows in one frame froze the HUD for ~150ms
func _rebuild_junction_marking_rows(entries: Array[JunctionMarkingEntry]) -> void:
	_abort_junction_clear()
	_junction_build_token += 1
	_junction_marking_rows.clear()
	_junction_marking_pattern_rows.clear()
	_junction_marking_color_rows.clear()
	for i in range(entries.size(), _junction_marking_pool.size()):
		_junction_marking_pool[i].visible = false
	var built := _build_junction_rows_budgeted(entries, 0)
	_junction_build_pending = built < entries.size()
	if _junction_build_pending:
		_build_junction_rows_deferred(entries, built, _junction_build_token)
	if _hover_junction_marking != "" and not _junction_marking_rows.has(_hover_junction_marking) and not _crosswalk_rows.has(_hover_junction_marking):
		_hover_junction_marking = ""


# @AI:FN <=_rebuild_junction_marking_rows, _build_junction_rows_deferred ; bind rows until the frame budget dies
func _build_junction_rows_budgeted(entries: Array[JunctionMarkingEntry], from: int) -> int:
	var deadline := Time.get_ticks_usec() + JUNCTION_ROW_BUILD_BUDGET_US
	var i := from
	while i < entries.size():
		_bind_junction_marking_row(entries[i], i)
		i += 1
		if Time.get_ticks_usec() >= deadline:
			break
	return i


# @AI:FN <=_rebuild_junction_marking_rows ; remaining rows land one small batch per frame
# @AI:INVARIANT token check: a newer selection must never be overwritten by this build
func _build_junction_rows_deferred(entries: Array[JunctionMarkingEntry], from: int, token: int) -> void:
	var i := from
	while i < entries.size():
		if not is_inside_tree():
			return
		await get_tree().process_frame
		if token != _junction_build_token:
			return
		i = _build_junction_rows_budgeted(entries, i)
	_junction_build_pending = false


# @AI:FN <=_build_junction_rows_budgeted ; reuse the pooled row at this index or create it once
# @AI:INVARIANT row children: 0 form, 1 pattern, 2 colour, 3 remove
func _bind_junction_marking_row(entry: JunctionMarkingEntry, index: int) -> void:
	var row: HBoxContainer = null
	if index < _junction_marking_pool.size():
		row = _junction_marking_pool[index]
	else:
		row = _create_junction_marking_row(index)
		_junction_marking_pool.append(row)
	var option := row.get_child(0) as OptionButton
	var pattern_option := row.get_child(1) as OptionButton
	var color_option := row.get_child(2) as OptionButton
	var remove := row.get_child(3) as Button
	option.select(clampi(entry.form, 0, RoadEdge.MARKING_FORM_COUNT - 1))
	pattern_option.select(clampi(entry.pattern, 0, RoadEdge.MARKING_PATTERN_COUNT - 1))
	color_option.select(clampi(entry.color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	var spec: Vector3i = _junction_auto_specs.get(entry.key, Vector3i(-1, -1, -1))
	if spec.x >= 0:
		option.set_item_text(0, "自动(%s)" % MARKING_FORM_SHORT[spec.x])
		pattern_option.set_item_text(0, "自动(%s)" % MARKING_PATTERN_SHORT[spec.z])
		color_option.set_item_text(0, "自动(%s)" % MARKING_COLOR_SHORT[spec.y])
	# @AI:WHY crosswalk rows are structural: deleting them would erase the sidewalk passage
	var deletable := not entry.key.begins_with("x:")
	remove.disabled = not deletable
	remove.tooltip_text = "删除标线" if deletable else "人行道标线不可删除"
	row.visible = true
	_junction_marking_box.move_child(row, index)
	_junction_marking_rows[entry.key] = option
	_junction_marking_pattern_rows[entry.key] = pattern_option
	_junction_marking_color_rows[entry.key] = color_option


# @AI:FN <=_bind_junction_marking_row first use of an index ; pickers + row + remove button
# @AI:WHY add the row last: children built outside the tree never trigger a layout sort
func _create_junction_marking_row(index: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	var pickers := _make_marking_pickers(row,
		RoadEdge.MarkingForm.AUTO, RoadEdge.MarkingPattern.AUTO, RoadEdge.MarkingColor.AUTO)
	# @AI:WHY per-picker signals: index == form/pattern/colour slot of the same row
	pickers[0].item_selected.connect(_on_junction_marking_form_selected.bind(index))
	pickers[1].item_selected.connect(_on_junction_marking_pattern_selected.bind(index))
	pickers[2].item_selected.connect(_on_junction_marking_color_selected.bind(index))
	for picker in pickers:
		picker.mouse_entered.connect(_on_junction_row_hover.bind(index))
		picker.mouse_exited.connect(_on_junction_row_unhover.bind(index))
	row.mouse_entered.connect(_on_junction_row_hover.bind(index))
	row.mouse_exited.connect(_on_junction_row_unhover.bind(index))
	var remove := Button.new()
	remove.text = "×"
	remove.theme_type_variation = &"DangerButton"
	remove.add_theme_font_size_override("font_size", FONT_SMALL)
	remove.custom_minimum_size = Vector2(MARKING_REMOVE_WIDTH, 0.0)
	remove.mouse_filter = Control.MOUSE_FILTER_PASS
	remove.pressed.connect(_on_junction_marking_remove_pressed.bind(index))
	row.add_child(remove)
	_junction_marking_box.add_child(row)
	return row


# @AI:FN <=main.gd paint hover ; 3D -> HUD direction for the junction rows
func highlight_junction_marking_row(key: String) -> void:
	if _hover_junction_marking == key:
		return
	_hover_junction_marking = key
	_apply_junction_marking_hover()


# @AI:FN <=junction rows ; HUD -> 3D direction, forwards the row key to main
func _on_junction_marking_hover(key: String) -> void:
	if _hover_junction_marking == key:
		return
	_hover_junction_marking = key
	_apply_junction_marking_hover()
	junction_marking_hovered.emit(key)


# @AI:FN <=junction rows ; deferred clear survives the row -> dropdown hand-off
func _on_junction_marking_unhover(key: String) -> void:
	call_deferred("_drop_junction_marking_hover", key)


# @AI:WHY rect test: entering the OptionButton fires the row exit first
func _drop_junction_marking_hover(key: String) -> void:
	if _hover_junction_marking != key:
		return
	var option := _junction_marking_rows.get(key) as OptionButton
	var row: Control = _crosswalk_rows.get(key) as Control
	if option != null:
		row = option.get_parent() as Control
	if row != null and row.get_global_rect().has_point(row.get_global_mouse_position()):
		return
	_hover_junction_marking = ""
	_apply_junction_marking_hover()
	junction_marking_hovered.emit("")


# @AI:FN <=junction hover helpers ; restyle every junction row and crosswalk row
func _apply_junction_marking_hover() -> void:
	for key in _junction_marking_rows:
		_style_junction_marking_row(key, key == _hover_junction_marking)
	for key in _crosswalk_rows:
		_style_crosswalk_row(key, key == _hover_junction_marking)


# @AI:FN <=_apply_junction_marking_hover ; crosswalk rows only own a length field + colour
func _style_crosswalk_row(key: String, active: bool) -> void:
	var row := _crosswalk_rows.get(key) as Control
	if row == null:
		return
	row.modulate = COLOR_ROW_ACTIVE_TINT if active else Color.WHITE


# @AI:FN <=_apply_junction_marking_hover ; same label colour + tint as the road rows
func _style_junction_marking_row(key: String, active: bool) -> void:
	var option := _junction_marking_rows.get(key) as OptionButton
	if option == null:
		return
	var row := option.get_parent() as Control
	if row != null and row.get_child_count() > 0:
		var name_label := row.get_child(0) as Label
		if name_label != null:
			name_label.add_theme_color_override("font_color", COLOR_ROW_ACTIVE if active else COLOR_ROW_LABEL)
	_tint_option(option, active)
	_tint_option(_junction_marking_pattern_rows.get(key) as OptionButton, active)
	_tint_option(_junction_marking_color_rows.get(key) as OptionButton, active)


# @AI:FN <=pooled junction rows ; row index -> key, empty when the index is stale
func _junction_marking_key_at(row_index: int) -> String:
	if row_index < 0 or row_index >= _junction_marking_keys.size():
		return ""
	return _junction_marking_keys[row_index]


# @AI:FN <=pooled junction rows ; row index -> key hand-off to the key-based hover path
func _on_junction_row_hover(row_index: int) -> void:
	var key := _junction_marking_key_at(row_index)
	if key != "":
		_on_junction_marking_hover(key)


# @AI:FN <=pooled junction rows ; row index -> key hand-off to the deferred hover clear
func _on_junction_row_unhover(row_index: int) -> void:
	var key := _junction_marking_key_at(row_index)
	if key != "":
		_on_junction_marking_unhover(key)


# @AI:FN <=junction marking dropdown ; index == RoadEdge.MarkingForm
func _on_junction_marking_form_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _junction_marking_key_at(row_index)
	if key == "":
		return
	junction_marking_form_changed.emit(key, index)


# @AI:FN <=junction pattern dropdown ; index == RoadEdge.MarkingPattern
func _on_junction_marking_pattern_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _junction_marking_key_at(row_index)
	if key == "":
		return
	junction_marking_pattern_changed.emit(key, index)


# @AI:FN <=junction colour dropdown ; index == RoadEdge.MarkingColor
func _on_junction_marking_color_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _junction_marking_key_at(row_index)
	if key == "":
		return
	junction_marking_color_changed.emit(key, index)


# @AI:FN <=junction row delete button ; main removes the custom link or resets the crosswalk
func _on_junction_marking_remove_pressed(row_index: int) -> void:
	var key := _junction_marking_key_at(row_index)
	if key == "":
		return
	junction_marking_remove_requested.emit(key)


# @AI:FN <=arm 全选/清空 buttons ; one emit for the whole arm set
func _on_arm_select_all(on: bool) -> void:
	if _is_syncing:
		return
	_arm_checked.clear()
	for edge_id in _arm_edges:
		var row: JunctionArmRow = _arm_rows.get(edge_id)
		if row == null:
			continue
		row.check.set_pressed_no_signal(on)
		if on:
			_arm_checked.append(edge_id)
	junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=_make_arm_row ; compact spinbox for arm lateral/slide edits
func _mini_spin(parent: HBoxContainer, min_v: float, max_v: float, value: float, step_v: float = ARM_SPIN_STEP) -> SpinBox:
	var spin := SpinBox.new()
	spin.min_value = min_v
	spin.max_value = max_v
	spin.step = step_v
	spin.value = value
	spin.suffix = "m"
	spin.custom_minimum_size = Vector2(ARM_SPIN_WIDTH, 0.0)
	parent.add_child(spin)
	return spin


# @AI:BLOCK tags=arm.row,slider,arm.check
# @AI:FN <=set_junction_arms ; one row per incident edge: check + name + lateral/slide
func _make_arm_row(arm: JunctionArm) -> JunctionArmRow:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	_junction_arms_box.add_child(row)
	var check := CheckBox.new()
	check.custom_minimum_size = Vector2(ARM_CHECK_WIDTH, 0.0)
	check.button_pressed = _arm_checked.has(arm.edge_id)
	row.add_child(check)
	var title := HudUiFactory.label(arm.label, FONT_SECTION, COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	row.add_child(HudUiFactory.label("横", FONT_SMALL, COLOR_MUTED))
	var lateral := _mini_spin(row, -ARM_LATERAL_LIMIT, ARM_LATERAL_LIMIT, arm.lateral)
	row.add_child(HudUiFactory.label("退", FONT_SMALL, COLOR_MUTED))
	var slide := _mini_spin(row, 0.0, ARM_SLIDE_LIMIT, arm.slide)
	check.toggled.connect(_on_arm_toggled.bind(arm.edge_id))
	lateral.value_changed.connect(_on_arm_spin.bind(arm.edge_id))
	slide.value_changed.connect(_on_arm_spin.bind(arm.edge_id))
	return JunctionArmRow.new(check, lateral, slide, arm.at_b)


# @AI:FN <=arm CheckBox toggled ; multi-select drives which arms own a 3D gizmo
func _on_arm_toggled(on: bool, edge_id: int) -> void:
	if _is_syncing:
		return
	if on:
		if not _arm_checked.has(edge_id):
			_arm_checked.append(edge_id)
	else:
		_arm_checked.erase(edge_id)
	junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=arm SpinBox value_changed ; emits the row pair so main writes one edge end
func _on_arm_spin(_value: float, edge_id: int) -> void:
	if _is_syncing or not _arm_rows.has(edge_id):
		return
	var row := _arm_rows[edge_id]
	junction_arm_offset_changed.emit(edge_id, row.at_b, row.lateral.value, row.slide.value)


# @AI:FN <=crosswalk checkbox ; gated emit
func _on_crosswalks_toggled(on: bool) -> void:
	if _is_syncing:
		return
	crosswalks_toggled.emit(on)


# @AI:FN <=lights checkbox ; gated emit
func _on_lights_toggled(on: bool) -> void:
	if _is_syncing:
		return
	lights_toggled.emit(on)


# @AI:FN <=transition median checkbox ; gated emit
func _on_transition_median_toggled(on: bool) -> void:
	if _is_syncing:
		return
	transition_median_toggled.emit(on)


# @AI:FN <=median pairing dropdowns ; gated emit, mode values follow RoadGraph.MedianLink
# @AI:WHY 已连接则删除: 下拉不会自己复位, 同一项再次点选必须由回调比较当前行状态
func _on_transition_pair_selected(index: int, row: int) -> void:
	if _is_syncing or row < 0 or row >= _transition_pair_entries.size():
		return
	var entry := _transition_pair_entries[row]
	if index == 0:
		transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.AUTO, -1, -1)
		return
	if index == 1:
		transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.NONE, -1, -1)
		return
	var peer_index := index - 2
	if peer_index < 0 or peer_index >= entry.peers.size():
		return
	var peer := entry.peers[peer_index]
	if entry.mode == RoadGraph.MedianLink.PAIR and peer.x == entry.peer_edge and peer.y == entry.peer_lane:
		transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.NONE, -1, -1)
		return
	transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.PAIR, peer.x, peer.y)


# @AI:FN <=auto junction checkbox ; gated emit
func _on_auto_junction_toggled(on: bool) -> void:
	if _is_syncing:
		return
	auto_junction_toggled.emit(on)


# @AI:BLOCK tags=junction.design,guide.line,channelization,wait.area
# @AI:FN <=guide 编辑导向连线 button ; gated emit, pressed state drives the 3D endpoint gizmos
func _on_junction_guide_edit_toggled(on: bool) -> void:
	if _is_syncing:
		return
	junction_guide_edit_toggled.emit(on)


# @AI:FN <=清除导向连线 button ; gated emit, main drops every row of this node
func _on_junction_guide_clear_requested() -> void:
	if _is_syncing:
		return
	junction_guide_clear_requested.emit()


# @AI:FN <=channel checkbox ; gated emit through the row snapshot
func _on_channel_toggled(_on: bool, edge_id: int) -> void:
	_emit_channel(edge_id)


# @AI:FN <=channel spinboxes ; gated emit through the row snapshot
func _on_channel_spin(_value: float, edge_id: int) -> void:
	_emit_channel(edge_id)


# @AI:FN <=_on_channel_toggled, _on_channel_spin ; clamped on the UI side before the emit
func _emit_channel(edge_id: int) -> void:
	if _is_syncing:
		return
	var check := _channel_checks.get(edge_id) as CheckBox
	var lane := _channel_lane_rows.get(edge_id) as SpinBox
	var taper := _channel_taper_rows.get(edge_id) as SpinBox
	var island := _channel_island_rows.get(edge_id) as SpinBox
	if check == null or lane == null or taper == null or island == null:
		return
	junction_channel_changed.emit(edge_id, check.button_pressed,
		JunctionDesign.clamp_lane_width(lane.value),
		JunctionDesign.clamp_taper(taper.value),
		JunctionDesign.clamp_island_width(island.value))


# @AI:FN <=wait kind dropdown ; gated emit through the row snapshot
func _on_wait_kind_selected(_index: int, edge_id: int) -> void:
	_emit_wait(edge_id)


# @AI:FN <=wait spinboxes ; gated emit through the row snapshot
func _on_wait_spin(_value: float, edge_id: int) -> void:
	_emit_wait(edge_id)


# @AI:FN <=_on_wait_kind_selected, _on_wait_spin ; clamped on the UI side before the emit
func _emit_wait(edge_id: int) -> void:
	if _is_syncing:
		return
	var option := _wait_options.get(edge_id) as OptionButton
	var length := _wait_length_rows.get(edge_id) as SpinBox
	var offset := _wait_offset_rows.get(edge_id) as SpinBox
	if option == null or length == null or offset == null:
		return
	junction_wait_changed.emit(edge_id, JunctionDesign.clamp_wait_kind(option.selected),
		JunctionDesign.clamp_wait_length(length.value),
		JunctionDesign.clamp_wait_offset(offset.value))


# @AI:BLOCK tags=signal,phase,timing,monitor,clipboard
# @AI:FN <=main.gd:_tick_signal_ui ; refill the phase rows, rebuild only when the phase count changed
# @AI:INVARIANT no graph write here: the only exit is signal_phase_saved from a 存 press
func set_signal_plan(node_id: int, timings: PackedVector3Array) -> void:
	if _signal_section == null:
		return
	_is_syncing = true
	if node_id < 0 or timings.is_empty():
		_signal_node = -1
		_clear_signal_phase_rows()
		_signal_hint.text = SIGNAL_EMPTY_HINT
		_signal_error_label.text = ""
		_signal_status_label.text = ""
		_update_signal_cycle_label(0, PackedVector3Array())
		_is_syncing = false
		_update_card_scrolls()
		return
	_signal_node = node_id
	if _signal_phase_rows.size() != timings.size():
		_clear_signal_phase_rows()
		for i in timings.size():
			_signal_phase_rows[i] = _make_signal_phase_row(i)
	for i in timings.size():
		var row: SignalPhaseRow = _signal_phase_rows.get(i)
		var timing := timings[i]
		# @AI:WHY 打包行顺序是 (green, yellow, all_red): 红灯字段对应 all_red, 不能按 UI 列序直取
		row.red.set_value(timing.z, false)
		row.yellow.set_value(timing.y, false)
		row.green.set_value(timing.x, false)
	_signal_hint.text = SIGNAL_CONFIG_HINT
	_update_signal_cycle_label(timings.size(), timings)
	_is_syncing = false
	_update_card_scrolls()


# @AI:FN <=main.gd:_tick_signal_ui ; reuse one row per node id, only the difference is added or freed
func set_signal_monitor(rows: Array[Dictionary]) -> void:
	if _signal_monitor_list == null:
		return
	# @AI:WHY hidden monitor: the 4 Hz refresh must not reshape labels nobody sees
	if not _signal_monitor_box.is_visible_in_tree():
		return
	var row_count := _signal_monitor_rows.size()
	var seen: Dictionary[int, bool] = {}
	for entry in rows:
		var node := int(entry.get("node", -1))
		if node < 0 or seen.has(node):
			continue
		seen[node] = true
		var row: SignalMonitorRow = _signal_monitor_rows.get(node)
		if row == null:
			row = _make_signal_monitor_row(node)
			_signal_monitor_rows[node] = row
		_fill_signal_monitor_row(row, entry)
	var stale: Array[int] = []
	for row_id in _signal_monitor_rows:
		if not seen.has(row_id):
			stale.append(row_id)
	for row_id in stale:
		var row: SignalMonitorRow = _signal_monitor_rows.get(row_id)
		_signal_monitor_rows.erase(row_id)
		if row != null and is_instance_valid(row.title):
			row.title.get_parent().queue_free()
	_signal_monitor_placeholder.visible = _signal_monitor_rows.is_empty()
	# @AI:WHY only on a real count change: the card scroll height is cached, 4 Hz relayout would be waste
	if row_count != _signal_monitor_rows.size():
		_update_card_scrolls()


# @AI:FN <=set_signal_monitor ; title + lamp text, the whole row turns muted when offline
# @AI:WHY cache text + colour per row: an unchanged write still reshapes and queues a redraw
func _fill_signal_monitor_row(row: SignalMonitorRow, entry: Dictionary) -> void:
	var node := int(entry.get("node", -1))
	var online := bool(entry.get("online", false))
	var phase_count := int(entry.get("phase_count", 0))
	var title_text := "路口 #%d · %s" % [node, "在线" if online else "离线"]
	var title_color := COLOR_ROW_LABEL
	var status_text := "未配置信号机 / 已停止"
	var status_color := COLOR_MUTED
	if online and phase_count > 0:
		var state := clampi(int(entry.get("state", SignalPlan.State.RED)), 0, SIGNAL_STATE_LABELS.size() - 1)
		var index := clampi(int(entry.get("index", 0)), 0, phase_count - 1)
		var remaining := float(entry.get("remaining", 0.0))
		status_text = "相位 %d/%d · %s · 剩余 %.1f s" % [index + 1, phase_count, SIGNAL_STATE_LABELS[state], remaining]
		status_color = SIGNAL_STATE_COLORS[state]
	if row.title.text != title_text:
		row.title.text = title_text
	if row.status.text != status_text:
		row.status.text = status_text
	if row.title_color != title_color:
		row.title_color = title_color
		row.title.add_theme_color_override("font_color", title_color)
	if row.status_color != status_color:
		row.status_color = status_color
		row.status.add_theme_color_override("font_color", status_color)


# @AI:FN <=set_signal_monitor ; one row: node title on the left, lamp state on the right
func _make_signal_monitor_row(node_id: int) -> SignalMonitorRow:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	_signal_monitor_list.add_child(row)
	var title := HudUiFactory.label("路口 #%d" % node_id, FONT_SMALL, COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	var status := HudUiFactory.label("", FONT_SMALL, COLOR_MUTED)
	status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	status.clip_text = true
	row.add_child(status)
	return SignalMonitorRow.new(title, status)


# @AI:FN <=set_signal_plan ; 相位 n + red/yellow/green fields + 复/粘/存 buttons
func _make_signal_phase_row(index: int) -> SignalPhaseRow:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	_signal_phase_box.add_child(row)
	var title := HudUiFactory.label("相位 %d" % (index + 1), FONT_SMALL, COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	var red := _make_signal_field(row, "红灯时长(s) 0~600 · 本相位全红窗口", "红灯")
	var yellow := _make_signal_field(row, "黄灯时长(s) 0~600", "黄灯")
	var green := _make_signal_field(row, "绿灯时长(s) 0~600", "绿灯")
	_signal_small_button(row, "复", "复制本相位时长", _on_signal_copy_pressed.bind(index))
	_signal_small_button(row, "粘", "粘贴到本相位(需再保存)", _on_signal_paste_pressed.bind(index))
	_signal_small_button(row, "存", "保存本相位时长", _on_signal_phase_save.bind(index))
	return SignalPhaseRow.new(row, red, yellow, green)


# @AI:FN <=_make_signal_phase_row ; narrow field, a rejected commit names its own lamp
func _make_signal_field(parent: HBoxContainer, tip: String, label_name: String) -> DragNumber:
	var field := _make_number_field(SignalPlan.MIN_TIMING, SignalPlan.MAX_TIMING, 1.0, SignalPlan.MIN_TIMING, 1)
	field.custom_minimum_size = Vector2(SIGNAL_FIELD_WIDTH, CONTROL_HEIGHT - 8.0)
	field.tooltip_text = tip
	field.validator = Callable(self, "_valid_signal_time")
	field.input_rejected.connect(_on_signal_time_rejected.bind(label_name))
	parent.add_child(field)
	return field


# @AI:FN <=_make_signal_phase_row ; compact 26 px ghost button, handler already bound
func _signal_small_button(parent: HBoxContainer, text: String, tip: String, handler: Callable) -> void:
	var button := Button.new()
	button.text = text
	button.theme_type_variation = &"GhostButton"
	button.focus_mode = Control.FOCUS_NONE
	button.tooltip_text = tip
	button.add_theme_font_size_override("font_size", FONT_SMALL)
	button.custom_minimum_size = Vector2(SIGNAL_BUTTON_WIDTH, 0.0)
	parent.add_child(button)
	button.pressed.connect(handler)


# @AI:FN <=复 button ; UI only, clipboard = Vector3(red, green, yellow)
func _on_signal_copy_pressed(phase_index: int) -> void:
	var row: SignalPhaseRow = _signal_phase_rows.get(phase_index)
	if row == null:
		return
	_signal_clipboard = Vector3(row.red.get_value(), row.green.get_value(), row.yellow.get_value())
	_signal_status_label.text = "已复制相位 %d 时长" % (phase_index + 1)


# @AI:FN <=粘 button ; writes the three fields only, a 存 press is still required
func _on_signal_paste_pressed(phase_index: int) -> void:
	var row: SignalPhaseRow = _signal_phase_rows.get(phase_index)
	if row == null:
		return
	if _signal_clipboard.x < 0.0:
		_signal_error_label.text = "剪贴板为空,请先复制一个相位"
		return
	_is_syncing = true
	row.red.set_value(_signal_clipboard.x, false)
	row.yellow.set_value(_signal_clipboard.z, false)
	row.green.set_value(_signal_clipboard.y, false)
	_is_syncing = false
	_signal_error_label.text = ""
	_signal_status_label.text = "已粘贴,点击'存'保存"


# @AI:FN <=存 button ; range guard here, the graph write happens in main.gd
func _on_signal_phase_save(phase_index: int) -> void:
	var row: SignalPhaseRow = _signal_phase_rows.get(phase_index)
	if row == null:
		return
	var red := row.red.get_value()
	var yellow := row.yellow.get_value()
	var green := row.green.get_value()
	if not (_valid_signal_time(red) and _valid_signal_time(yellow) and _valid_signal_time(green)):
		_signal_error_label.text = "红灯/黄灯/绿灯时长需在 0~600 秒之间"
		return
	if _is_syncing or _signal_node < 0:
		return
	_signal_error_label.text = ""
	_signal_status_label.text = ""
	signal_phase_saved.emit(_signal_node, phase_index, green, yellow, red)


# @AI:FN <=DragNumber.input_rejected ; per-field wording, nothing is written or clamped
func _on_signal_time_rejected(_value: float, label_name: String) -> void:
	_signal_error_label.text = "%s时长需在 0~600 秒之间" % label_name


# @AI:FN <=_make_signal_field validator, _on_signal_phase_save ; shared timing window
func _valid_signal_time(value: float) -> bool:
	return value >= SignalPlan.MIN_TIMING and value <= SignalPlan.MAX_TIMING


# @AI:FN <=set_signal_plan ; cycle = sum of red + yellow + green over every phase
func _update_signal_cycle_label(count: int, timings: PackedVector3Array) -> void:
	var total := 0.0
	for i in count:
		var timing := timings[i]
		total += timing.x + timing.y + timing.z
	_signal_cycle_label.text = "周期 %.1f s / %d 个相位" % [total, count]


# @AI:FN <=set_signal_plan ; frees every phase row
func _clear_signal_phase_rows() -> void:
	HudUiFactory.free_children(_signal_phase_box)
	_signal_phase_rows.clear()
