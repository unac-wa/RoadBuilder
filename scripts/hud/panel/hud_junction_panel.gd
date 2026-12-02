class_name RoadHUDJunctionPanel
extends RoadHUDMarkingPanel

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part3_junction|extends=hud_marking_panel.gd|deps=hud_marking_panel.gd,hud_base.gd,road_graph.gd,junction_arm.gd,junction_arm_row.gd,junction_marking_entry.gd,crosswalk_entry.gd,median_pair_entry.gd,ui_factory.gd|callers=main.gd,main_ui.gd|next=hud_editor.gd|risk=3
#@ai:split=part3/7|next=hud_editor.gd
#@ai:tags=hud,junction,junction.arm,junction.marking,crosswalk,median.pair,lights,arm.row,junction.design,guide.edit,lane.link,channelization,wait.area
# @AI:INVARIANT arm row index stays parallel to _arm_rows / _arm_edges; signals bind by edge id
# @AI:INVARIANT junction row key is "edge:slot" for paint and "x:edge:slot" for crosswalks
# @AI:WHY part 3 owns arms + junction paint + seam toggles, all keyed by the selected node
# @AI:BLOCK tags=junction,arm,junction.marking,crosswalk,median.pair

# @AI:VAR wait kind labels: index == JunctionDesign.WaitKind
const DESIGN_WAIT_LABELS: PackedStringArray = ["无", "直行", "左转"]

# @AI:VAR design metrics: the shared 0.25 m step of every design field
const DESIGN_SPIN_STEP := 0.25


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
	var same := HudUiFactory.keys_match(keys, _junction_marking_keys)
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
	_junction_marking_keys.clear()
	_junction_auto_specs.clear()
	_junction_marking_rows.clear()
	_junction_marking_pattern_rows.clear()
	_junction_marking_color_rows.clear()
	HudUiFactory.free_children(_junction_marking_box)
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
func _rebuild_junction_marking_rows(entries: Array[JunctionMarkingEntry]) -> void:
	_abort_junction_clear()
	HudUiFactory.free_children(_junction_marking_box)
	_junction_marking_rows.clear()
	_junction_marking_pattern_rows.clear()
	_junction_marking_color_rows.clear()
	for entry in entries:
		var key := entry.key
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
		_junction_marking_box.add_child(row)
		var pickers := _make_marking_pickers(row, entry.form, entry.pattern, entry.color)
		var option := pickers[0]
		option.item_selected.connect(_on_junction_marking_form_selected.bind(key))
		option.mouse_entered.connect(_on_junction_marking_hover.bind(key))
		option.mouse_exited.connect(_on_junction_marking_unhover.bind(key))
		row.mouse_entered.connect(_on_junction_marking_hover.bind(key))
		row.mouse_exited.connect(_on_junction_marking_unhover.bind(key))
		var pattern_option := pickers[1]
		pattern_option.item_selected.connect(_on_junction_marking_pattern_selected.bind(key))
		pattern_option.mouse_entered.connect(_on_junction_marking_hover.bind(key))
		pattern_option.mouse_exited.connect(_on_junction_marking_unhover.bind(key))
		var color_option := pickers[2]
		color_option.item_selected.connect(_on_junction_marking_color_selected.bind(key))
		color_option.mouse_entered.connect(_on_junction_marking_hover.bind(key))
		color_option.mouse_exited.connect(_on_junction_marking_unhover.bind(key))
		var remove := Button.new()
		remove.text = "×"
		# @AI:WHY crosswalk rows are structural: deleting them would erase the sidewalk passage
		var deletable := not key.begins_with("x:")
		remove.tooltip_text = "删除标线" if deletable else "人行道标线不可删除"
		remove.disabled = not deletable
		remove.theme_type_variation = &"DangerButton"
		remove.add_theme_font_size_override("font_size", FONT_SMALL)
		remove.custom_minimum_size = Vector2(MARKING_REMOVE_WIDTH, 0.0)
		remove.mouse_filter = Control.MOUSE_FILTER_PASS
		remove.pressed.connect(_on_junction_marking_remove_pressed.bind(key))
		row.add_child(remove)
		_junction_marking_rows[key] = option
		_junction_marking_pattern_rows[key] = pattern_option
		_junction_marking_color_rows[key] = color_option
	if _hover_junction_marking != "" and not _junction_marking_rows.has(_hover_junction_marking) and not _crosswalk_rows.has(_hover_junction_marking):
		_hover_junction_marking = ""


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


# @AI:FN <=junction marking dropdown ; index == RoadEdge.MarkingForm
func _on_junction_marking_form_selected(index: int, key: String) -> void:
	if _is_syncing:
		return
	junction_marking_form_changed.emit(key, index)


# @AI:FN <=junction pattern dropdown ; index == RoadEdge.MarkingPattern
func _on_junction_marking_pattern_selected(index: int, key: String) -> void:
	if _is_syncing:
		return
	junction_marking_pattern_changed.emit(key, index)


# @AI:FN <=junction colour dropdown ; index == RoadEdge.MarkingColor
func _on_junction_marking_color_selected(index: int, key: String) -> void:
	if _is_syncing:
		return
	junction_marking_color_changed.emit(key, index)


# @AI:FN <=junction row delete button ; main removes the custom link or resets the crosswalk
func _on_junction_marking_remove_pressed(key: String) -> void:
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
