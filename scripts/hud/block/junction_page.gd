class_name HudJunctionPage
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_junction_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,junction_bus.gd,junction_arm.gd,junction_arm_row.gd,median_pair_entry.gd,junction_design.gd,road_graph.gd|callers=hud.gd|risk=3
#@ai:tags=hud,junction,page,arm,arm.row,arm.check,junction.design,guide.line,channelization,wait.area,crosswalk,lights,median.pair
# @AI:INVARIANT the page never writes road_graph: every edit leaves through junction_bus
# @AI:INVARIANT arm row index stays parallel to _arm_rows / _arm_edges, signals bind by edge id
# @AI:WHY page owns arm + design rows only: junction paint rows and signal rows live in their own blocks

# @AI:VAR wait kind labels: index == JunctionDesign.WaitKind
const DESIGN_WAIT_LABELS: PackedStringArray = ["无", "直行", "左转"]

# @AI:VAR design metrics: the shared 0.25 m step of every design field
const DESIGN_SPIN_STEP := 0.25

# @AI:VAR arm hint texts: empty list gets its own wording
const ARM_HINT := "勾选道路显示偏移控制柄，可多选"
const ARM_EMPTY_HINT := "此路口没有连接道路"

# @AI:VAR arm rows mirror the selected junction; checked edge ids drive the 3D gizmos
var _junction_hint: Label
var _arm_all_button: Button
var _arm_none_button: Button
var _junction_arms_box: VBoxContainer
var _arm_rows: Dictionary[int, JunctionArmRow] = {}
var _arm_edges: PackedInt32Array = []
var _arm_checked: PackedInt32Array = []

# @AI:VAR junction flags + manual median pairing rows of a transition node
var _crosswalk_check: CheckBox
var _lights_check: CheckBox
var _transition_median_check: CheckBox
var _transition_pair_box: VBoxContainer
var _transition_pair_rows: Array[OptionButton] = []
var _transition_pair_entries: Array[MedianPairEntry] = []

# @AI:VAR junction design block: lane links + per-arm design rows, all hidden off a junction
var _junction_design_box: VBoxContainer
var _junction_guide_edit_button: Button
var _design_edges: PackedInt32Array = []

# @AI:VAR right-turn channelization rows: one int-keyed row per incident edge
var _channel_section: VBoxContainer
var _channel_box: VBoxContainer
var _channel_rows: Dictionary[int, Control] = {}
var _channel_checks: Dictionary[int, CheckBox] = {}
var _channel_lane_rows: Dictionary[int, SpinBox] = {}
var _channel_taper_rows: Dictionary[int, SpinBox] = {}
var _channel_island_rows: Dictionary[int, SpinBox] = {}

# @AI:VAR wait area rows: one int-keyed row per incident edge
var _wait_section: VBoxContainer
var _wait_box: VBoxContainer
var _wait_rows: Dictionary[int, Control] = {}
var _wait_options: Dictionary[int, OptionButton] = {}
var _wait_length_rows: Dictionary[int, SpinBox] = {}
var _wait_offset_rows: Dictionary[int, SpinBox] = {}


# @AI:BLOCK tags=build,page,arm,detail,junction.design
# @AI:FN <=attach ; arm offsets, junction detail toggles, then the design sections
func build() -> void:
	_build_arm_section()
	add_child(HSeparator.new())
	_build_detail_section()
	add_child(HSeparator.new())
	_build_design_section()
	_listen()


# @AI:FN <=build ; every row is pushed in by the shell through the junction bus
func _listen() -> void:
	hud.junction_bus.junction_design_changed.connect(set_junction_design)
	hud.junction_bus.junction_design_cleared.connect(clear_junction_design)
	hud.junction_bus.junction_arms_changed.connect(set_junction_arms)
	hud.junction_bus.junction_arms_cleared.connect(clear_junction_arms)
	hud.junction_bus.crosswalks_state_changed.connect(set_crosswalks)
	hud.junction_bus.lights_state_changed.connect(set_lights)
	hud.junction_bus.transition_median_state_changed.connect(set_transition_median)
	hud.junction_bus.transition_median_pairs_changed.connect(set_transition_median_pairs)


# @AI:FN <=build ; arm offsets with bulk check buttons
func _build_arm_section() -> void:
	# @AI:WHY cast: the scene node is a VBoxContainer, HudBlock only promises Control
	HudStyle.section(self, "交口手臂偏移")
	_junction_hint = HudUiFactory.label(ARM_HINT, HudStyle.FONT_SECTION, HudStyle.COLOR_MUTED)
	add_child(_junction_hint)
	var tools := HBoxContainer.new()
	tools.add_theme_constant_override("separation", HudStyle.LANE_BUTTON_SEPARATION)
	add_child(tools)
	_arm_all_button = _make_tool_button(tools, "全选", "显示全部连接道路的偏移控制柄", _on_arm_select_all.bind(true))
	_arm_none_button = _make_tool_button(tools, "清空", "隐藏全部偏移控制柄", _on_arm_select_all.bind(false))
	_junction_arms_box = VBoxContainer.new()
	_junction_arms_box.add_theme_constant_override("separation", HudStyle.LANE_BUTTON_SEPARATION)
	add_child(_junction_arms_box)


# @AI:FN <=_build_arm_section ; compact ghost button, handler already bound
func _make_tool_button(parent: HBoxContainer, text: String, tip: String, handler: Callable) -> Button:
	var button := Button.new()
	button.text = text
	button.theme_type_variation = &"GhostButton"
	button.focus_mode = Control.FOCUS_NONE
	button.tooltip_text = tip
	button.custom_minimum_size = Vector2(HudStyle.PRESET_BUTTON_WIDTH, 0.0)
	parent.add_child(button)
	button.pressed.connect(handler)
	return button


# @AI:FN <=build ; the three auto flags + the manual median pairing rows
func _build_detail_section() -> void:
	HudStyle.section(self, "路口细节")
	_crosswalk_check = _make_flag_check("自动生成斑马线", "", _on_crosswalks_toggled)
	_lights_check = _make_flag_check("自动生成红绿灯", "", _on_lights_toggled)
	_transition_median_check = _make_flag_check("自动生成过渡隔离带", "过渡段自动连接两侧道路的绿化带与护栏", _on_transition_median_toggled)
	# @AI:VAR manual pairing rows: shown only for a deg-2 node whose arms carry medians
	_transition_pair_box = VBoxContainer.new()
	_transition_pair_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_transition_pair_box.visible = false
	add_child(_transition_pair_box)


# @AI:FN <=_build_detail_section ; checked-by-default flag checkbox wired to a bus emit
func _make_flag_check(text: String, tip: String, handler: Callable) -> CheckBox:
	var check := CheckBox.new()
	check.text = text
	check.button_pressed = true
	if tip != "":
		check.tooltip_text = tip
	add_child(check)
	check.toggled.connect(handler)
	return check


# @AI:FN <=build ; lane links + channelization + wait areas, all hidden while no junction
func _build_design_section() -> void:
	_junction_design_box = VBoxContainer.new()
	_junction_design_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_junction_design_box.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_junction_design_box.visible = false
	add_child(_junction_design_box)
	_build_guide_rows()
	_build_channel_container()
	_build_wait_container()


# @AI:FN <=_build_design_section ; only the 3D drag wires remain, no road paint setting
func _build_guide_rows() -> void:
	var body := HudStyle.collapsible_section(_junction_design_box, "车道导向")
	# @AI:WHY hint row: 车道导向是纯数据对接, 只在编辑模式画辅助提示线
	var hint := HudUiFactory.label("点击端点小球选中进口车道,可连接目标变绿、已连接目标变橙;再点一次建立或删除对接;交口与过渡段均可用,仅供车流模拟使用", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(hint)
	# @AI:VAR guide edit toggle: pressed state arms the drag-to-connect endpoint gizmos in 3D
	_junction_guide_edit_button = Button.new()
	_junction_guide_edit_button.text = "编辑导向连线"
	_junction_guide_edit_button.toggle_mode = true
	_junction_guide_edit_button.focus_mode = Control.FOCUS_NONE
	_junction_guide_edit_button.tooltip_text = "按下进口车道端点小球,高亮的目标为方向相反的出口车道,松开即建立对接"
	_junction_guide_edit_button.custom_minimum_size = Vector2(0.0, HudStyle.CLEAR_BUTTON_HEIGHT)
	body.add_child(_junction_guide_edit_button)
	_junction_guide_edit_button.toggled.connect(_on_junction_guide_edit_toggled)
	# @AI:VAR clear guide links: one click wipes every lane link of this junction
	var clear_button := Button.new()
	clear_button.text = "清除导向连线"
	clear_button.theme_type_variation = &"GhostButton"
	clear_button.focus_mode = Control.FOCUS_NONE
	clear_button.tooltip_text = "删除本交口全部车道对接,并把相关车道箭头恢复为自动"
	clear_button.custom_minimum_size = Vector2(0.0, HudStyle.CLEAR_BUTTON_HEIGHT)
	body.add_child(clear_button)
	clear_button.pressed.connect(_on_junction_guide_clear_requested)


# @AI:FN <=_build_design_section ; right-turn channelization, one row per incident edge
# @AI:WHY 外层容器保存: 过渡段没有手臂行时整块(标题+内容)一起隐藏
func _build_channel_container() -> void:
	_channel_section = VBoxContainer.new()
	_channel_section.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_junction_design_box.add_child(_channel_section)
	var body := HudStyle.collapsible_section(_channel_section, "右转渠化")
	var hint := HudUiFactory.label("启用后展宽一条右转专用道,渐变段在路口前收拢", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(hint)
	_channel_box = VBoxContainer.new()
	_channel_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	body.add_child(_channel_box)


# @AI:FN <=_build_design_section ; wait areas, one row per incident edge
func _build_wait_container() -> void:
	_wait_section = VBoxContainer.new()
	_wait_section.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_junction_design_box.add_child(_wait_section)
	var body := HudStyle.collapsible_section(_wait_section, "待行区")
	var hint := HudUiFactory.label("直行或左转待行区,退让量以停止线为基准", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body.add_child(hint)
	_wait_box = VBoxContainer.new()
	_wait_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	body.add_child(_wait_box)


# @AI:BLOCK tags=junction.arm,api
# @AI:FN <=junction_bus.junction_arms_changed ; rebuild rows only when the edge set changed
# @AI:INVARIANT unchanged edge set updates values in place to keep spinbox focus
func set_junction_arms(arms: Array) -> void:
	var ids: PackedInt32Array = []
	for item in arms:
		var arm := item as JunctionArm
		if arm != null:
			ids.append(arm.edge_id)
	var same := ids.size() == _arm_edges.size()
	if same:
		for i in ids.size():
			if ids[i] != _arm_edges[i]:
				same = false
				break
	_is_syncing = true
	if same:
		for item in arms:
			var arm := item as JunctionArm
			if arm == null:
				continue
			var row: JunctionArmRow = _arm_rows.get(arm.edge_id)
			if row != null:
				row.lateral.value = arm.lateral
				row.slide.value = arm.slide
	else:
		_clear_arm_rows()
		# @AI:WHY default all arms checked: every end face is editable right after selecting a junction
		_arm_checked = ids.duplicate()
		_arm_edges = ids
		for item in arms:
			var arm := item as JunctionArm
			if arm != null:
				_arm_rows[arm.edge_id] = _make_arm_row(arm)
	_is_syncing = false
	_junction_hint.text = ARM_HINT if not _arm_rows.is_empty() else ARM_EMPTY_HINT
	_arm_all_button.disabled = _arm_rows.is_empty()
	_arm_none_button.disabled = _arm_rows.is_empty()
	if not same:
		# @AI:SIG emit=hud.junction_bus.junction_arm_selection_changed ; connect=main.gd:_connect_hud
		hud.junction_bus.junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=junction_bus.junction_arms_cleared ; drop rows and checks
func clear_junction_arms() -> void:
	_is_syncing = true
	_clear_arm_rows()
	_arm_edges.clear()
	_arm_checked.clear()
	_is_syncing = false
	_junction_hint.text = ARM_HINT
	_arm_all_button.disabled = true
	_arm_none_button.disabled = true


# @AI:FN <=set_junction_arms, clear_junction_arms ; frees every arm row
func _clear_arm_rows() -> void:
	for child in _junction_arms_box.get_children():
		_junction_arms_box.remove_child(child)
		child.queue_free()
	_arm_rows.clear()


# @AI:FN <=junction_bus.crosswalks_state_changed ; checkbox sync for external toggles
func set_crosswalks(on: bool) -> void:
	_is_syncing = true
	_crosswalk_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=junction_bus.lights_state_changed ; checkbox sync for external toggles
func set_lights(on: bool) -> void:
	_is_syncing = true
	_lights_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=junction_bus.transition_median_state_changed ; per node switch read back, echo guarded
func set_transition_median(on: bool) -> void:
	_is_syncing = true
	_transition_median_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=junction_bus.transition_median_pairs_changed ; one dropdown per median run of the seam
# @AI:INVARIANT row indexes stay parallel to _transition_pair_entries: signals bind by int
func set_transition_median_pairs(entries: Array) -> void:
	_is_syncing = true
	var typed: Array[MedianPairEntry] = []
	for item in entries:
		var entry := item as MedianPairEntry
		if entry != null:
			typed.append(entry)
	_transition_pair_entries = typed
	_ensure_transition_pair_rows(typed.size())
	for i in typed.size():
		_fill_transition_pair_row(_transition_pair_rows[i], typed[i])
	_transition_pair_box.visible = not typed.is_empty()
	_is_syncing = false


# @AI:FN <=set_transition_median_pairs ; reuse row widgets so a sync keeps the panel layout
func _ensure_transition_pair_rows(count: int) -> void:
	while _transition_pair_rows.size() > count:
		var extra: OptionButton = _transition_pair_rows.pop_back()
		extra.get_parent().queue_free()
	while _transition_pair_rows.size() < count:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
		_transition_pair_box.add_child(row)
		var label := HudUiFactory.label("", HudStyle.FONT_SECTION, HudStyle.COLOR_MUTED)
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


# @AI:BLOCK tags=junction.design,api
# @AI:FN <=junction_bus.junction_design_changed ; refill in place, rebuild only when edges changed
# @AI:WHY ids come from _arm_edges: 设计行跟随 set_junction_arms 已写入的臂集合
func set_junction_design(design: JunctionDesign) -> void:
	var ids: PackedInt32Array = _arm_edges.duplicate()
	var safe: JunctionDesign = design if design != null else JunctionDesign.new()
	_is_syncing = true
	_junction_design_box.visible = true
	# @AI:WHY 过渡段(deg-2 只有 2 条手臂)没有渠化与待行区网格: 只保留车道导向
	var has_arms := ids.size() >= 3
	_channel_section.visible = has_arms
	_wait_section.visible = has_arms
	if not _design_edges_match(ids):
		_design_edges = ids
		_rebuild_design_rows()
	_fill_design_controls(ids, safe)
	_is_syncing = false


# @AI:FN <=junction_bus.junction_design_cleared ; drop rows, hide the block
func clear_junction_design() -> void:
	_is_syncing = true
	_design_edges.clear()
	_clear_design_rows()
	# @AI:WHY 恢复两区显示: 上一次选中的过渡段不应影响下一个交口
	_channel_section.visible = true
	_wait_section.visible = true
	# @AI:WHY reset edit mode with the block: a hidden panel must not keep the 3D wire armed
	_junction_guide_edit_button.set_pressed_no_signal(false)
	_junction_design_box.visible = false
	_is_syncing = false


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
	row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_channel_box.add_child(row)
	var check := CheckBox.new()
	check.custom_minimum_size = Vector2(HudStyle.ARM_CHECK_WIDTH, 0.0)
	check.tooltip_text = "启用道路 #%d 的右转渠化" % edge_id
	row.add_child(check)
	var title := HudUiFactory.label("道路 #%d" % edge_id, HudStyle.FONT_SMALL, HudStyle.COLOR_ROW_LABEL)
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
	row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_wait_box.add_child(row)
	var title := HudUiFactory.label("道路 #%d" % edge_id, HudStyle.FONT_SMALL, HudStyle.COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	var option := OptionButton.new()
	for text in DESIGN_WAIT_LABELS:
		option.add_item(text)
	option.custom_minimum_size = Vector2(HudStyle.LANE_KIND_WIDTH, 0.0)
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


# @AI:BLOCK tags=arm.row,slider,arm.check
# @AI:FN <=set_junction_arms ; one row per incident edge: check + name + lateral/slide
func _make_arm_row(arm: JunctionArm) -> JunctionArmRow:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", HudStyle.LANE_BUTTON_SEPARATION)
	_junction_arms_box.add_child(row)
	var check := CheckBox.new()
	check.custom_minimum_size = Vector2(HudStyle.ARM_CHECK_WIDTH, 0.0)
	check.button_pressed = _arm_checked.has(arm.edge_id)
	row.add_child(check)
	var title := HudUiFactory.label(arm.label, HudStyle.FONT_SECTION, HudStyle.COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	row.add_child(HudUiFactory.label("横", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	var lateral := _mini_spin(row, -HudStyle.ARM_LATERAL_LIMIT, HudStyle.ARM_LATERAL_LIMIT, arm.lateral, HudStyle.ARM_SPIN_STEP)
	row.add_child(HudUiFactory.label("退", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	var slide := _mini_spin(row, 0.0, HudStyle.ARM_SLIDE_LIMIT, arm.slide, HudStyle.ARM_SPIN_STEP)
	check.toggled.connect(_on_arm_toggled.bind(arm.edge_id))
	lateral.value_changed.connect(_on_arm_spin.bind(arm.edge_id))
	slide.value_changed.connect(_on_arm_spin.bind(arm.edge_id))
	return JunctionArmRow.new(check, lateral, slide, arm.at_b)


# @AI:FN <=_make_arm_row, _make_channel_row ; compact spinbox for offset edits
func _mini_spin(parent: HBoxContainer, min_v: float, max_v: float, value: float, step_v: float) -> SpinBox:
	var spin := SpinBox.new()
	spin.min_value = min_v
	spin.max_value = max_v
	spin.step = step_v
	spin.value = value
	spin.suffix = "m"
	spin.custom_minimum_size = Vector2(HudStyle.ARM_SPIN_WIDTH, 0.0)
	parent.add_child(spin)
	return spin


# @AI:BLOCK tags=arm.action,crosswalk,lights,median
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
	# @AI:SIG emit=hud.junction_bus.junction_arm_selection_changed ; connect=main.gd:_connect_hud
	hud.junction_bus.junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=arm CheckBox toggled ; multi-select drives which arms own a 3D gizmo
func _on_arm_toggled(on: bool, edge_id: int) -> void:
	if _is_syncing:
		return
	if on:
		if not _arm_checked.has(edge_id):
			_arm_checked.append(edge_id)
	else:
		_arm_checked.erase(edge_id)
	# @AI:SIG emit=hud.junction_bus.junction_arm_selection_changed ; connect=main.gd:_connect_hud
	hud.junction_bus.junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=arm SpinBox value_changed ; emits the row pair so main writes one edge end
func _on_arm_spin(_value: float, edge_id: int) -> void:
	if _is_syncing or not _arm_rows.has(edge_id):
		return
	var row := _arm_rows[edge_id]
	# @AI:SIG emit=hud.junction_bus.junction_arm_offset_changed ; connect=main.gd:_connect_hud
	hud.junction_bus.junction_arm_offset_changed.emit(edge_id, row.at_b, row.lateral.value, row.slide.value)


# @AI:FN <=crosswalk checkbox ; gated emit
func _on_crosswalks_toggled(on: bool) -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=hud.junction_bus.crosswalks_toggled ; connect=main.gd:_connect_hud
	hud.junction_bus.crosswalks_toggled.emit(on)


# @AI:FN <=lights checkbox ; gated emit
func _on_lights_toggled(on: bool) -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=hud.junction_bus.lights_toggled ; connect=main.gd:_connect_hud
	hud.junction_bus.lights_toggled.emit(on)


# @AI:FN <=transition median checkbox ; gated emit
func _on_transition_median_toggled(on: bool) -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=hud.junction_bus.transition_median_toggled ; connect=main.gd:_connect_hud
	hud.junction_bus.transition_median_toggled.emit(on)


# @AI:FN <=median pairing dropdowns ; gated emit, mode values follow RoadGraph.MedianLink
# @AI:WHY 已连接则删除: 下拉不会自己复位, 同一项再次点选必须由回调比较当前行状态
func _on_transition_pair_selected(index: int, row: int) -> void:
	if _is_syncing or row < 0 or row >= _transition_pair_entries.size():
		return
	var entry := _transition_pair_entries[row]
	# @AI:SIG emit=hud.junction_bus.transition_median_pair_changed ; connect=main.gd:_connect_hud
	if index == 0:
		hud.junction_bus.transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.AUTO, -1, -1)
		return
	if index == 1:
		hud.junction_bus.transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.NONE, -1, -1)
		return
	var peer_index := index - 2
	if peer_index < 0 or peer_index >= entry.peers.size():
		return
	var peer := entry.peers[peer_index]
	if entry.mode == RoadGraph.MedianLink.PAIR and peer.x == entry.peer_edge and peer.y == entry.peer_lane:
		hud.junction_bus.transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.NONE, -1, -1)
		return
	hud.junction_bus.transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.PAIR, peer.x, peer.y)


# @AI:BLOCK tags=junction.design,guide.line,channelization,wait.area
# @AI:FN <=guide 编辑导向连线 button ; gated emit, pressed state drives the 3D endpoint gizmos
func _on_junction_guide_edit_toggled(on: bool) -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=hud.junction_bus.junction_guide_edit_toggled ; connect=main.gd:_connect_hud
	hud.junction_bus.junction_guide_edit_toggled.emit(on)


# @AI:FN <=清除导向连线 button ; gated emit, main drops every row of this node
func _on_junction_guide_clear_requested() -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=hud.junction_bus.junction_guide_clear_requested ; connect=main.gd:_connect_hud
	hud.junction_bus.junction_guide_clear_requested.emit()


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
	# @AI:SIG emit=hud.junction_bus.junction_channel_changed ; connect=main.gd:_connect_hud
	hud.junction_bus.junction_channel_changed.emit(edge_id, check.button_pressed,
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
	# @AI:SIG emit=hud.junction_bus.junction_wait_changed ; connect=main.gd:_connect_hud
	hud.junction_bus.junction_wait_changed.emit(edge_id, JunctionDesign.clamp_wait_kind(option.selected),
		JunctionDesign.clamp_wait_length(length.value),
		JunctionDesign.clamp_wait_offset(offset.value))
