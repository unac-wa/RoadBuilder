extends ColorRect

# The signal page owns the draft. This view adds direct lane selection and
# immediate geometry edits, so both entry points always edit the same plan.
const MapCanvas = preload("res://scripts/hud/widget/junction_canvas.gd")
const LIGHT_COLORS := [Color("#61dd9b"), Color("#ffd068"), Color("#ff7974")]
const MODE_NAMES := ["停车", "放行", "进入待行区"]
const WAIT_NAMES := ["关闭", "直行", "左转"]

signal controls_changed(node: int, edge: int, slot: int, controls: PackedVector2Array)
signal setback_changed(node: int, edge: int, slot: int, value: float)

var canvas := MapCanvas.new()
var _page: HudSignalPage
var _node := -1
var _rows: Array[Dictionary] = []
var _title: Label
var _cycle: Label
var _live: Label
var _hint: Label
var _legend: HBoxContainer
var _feedback: Label
var _phase_list: HBoxContainer
var _phase_scroll: ScrollContainer
var _add: Button
var _remove: Button
var _save: Button
var _back: Button
var _close_confirm: ConfirmationDialog
var _enable: CheckButton
var _crosswalks: CheckButton
var _route: Label
var _lane_live: Label
var _road_field: DragNumber
var _road_caption: Label
var _channel: VBoxContainer
var _channel_enabled: CheckButton
var _channel_fields: Array[DragNumber] = []
var _sync_channel := false
var _lane: OptionButton
var _modes: Array[Button] = []
var _kinds: Array[Button] = []
var _times: Array[DragNumber] = []
var _timing: VBoxContainer
var _commands: VBoxContainer
var _waiting: VBoxContainer
var _length_row: HBoxContainer
var _length: DragNumber
var _reset: Button
var _details: Label
var _shown_phase := -1


func _label(parent: Control, value: String, font_size := 15, tint := HudStyle.COLOR_BODY, wrap := false) -> Label:
	var label := HudUiFactory.label(value, font_size, tint)
	if wrap:
		label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	parent.add_child(label)
	return label


func _button(parent: Control, value: String, action: Callable, expand := false) -> Button:
	var btn := Button.new()
	btn.text = value
	btn.focus_mode = FOCUS_NONE
	btn.custom_minimum_size.y = 36
	btn.mouse_default_cursor_shape = CURSOR_POINTING_HAND
	btn.add_theme_font_size_override(&"font_size", 15)
	if expand:
		btn.size_flags_horizontal = SIZE_EXPAND_FILL
	btn.pressed.connect(action)
	parent.add_child(btn)
	return btn


func _highlight_choice(btn: Button, tint := HudStyle.COLOR_VALUE) -> void:
	btn.toggle_mode = true
	var style := StyleBoxFlat.new()
	style.set_corner_radius_all(5)
	style.set_border_width_all(1)
	style.border_color = tint
	style.bg_color = MapCanvas.INK.lerp(tint, 0.22)
	for state in [&"pressed", &"hover_pressed"]:
		btn.add_theme_stylebox_override(state, style)
		btn.add_theme_color_override("font_%s_color" % state, tint)


func _switch(parent: Control, caption: String, action: Callable) -> CheckButton:
	var toggle := CheckButton.new()
	toggle.text = caption
	toggle.focus_mode = FOCUS_NONE
	toggle.mouse_default_cursor_shape = CURSOR_POINTING_HAND
	toggle.toggled.connect(action)
	parent.add_child(toggle)
	return toggle


func _section(parent: Control, title: String) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override(&"separation", 7)
	parent.add_child(box)
	box.add_child(HSeparator.new())
	_label(box, title, 16, HudStyle.COLOR_TITLE)
	return box


func bind(page: HudSignalPage) -> void:
	_page = page
	hide()
	set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	color = Color(0.025, 0.035, 0.05, 0.80)
	mouse_force_pass_scroll_events = false
	var card := PanelContainer.new()
	card.add_theme_stylebox_override(&"panel", HudStyle.card_style())
	add_child(card)
	card.set_anchors_and_offsets_preset(PRESET_FULL_RECT, PRESET_MODE_MINSIZE, 20)
	var stack := VBoxContainer.new()
	card.add_child(stack)
	stack.add_theme_constant_override(&"separation", 12)
	var header := HudUiFactory.tool_strip(stack, 16)
	_title = _label(header, "路口", 21, HudStyle.COLOR_TITLE)
	_cycle = _label(header, "", 15, HudStyle.COLOR_MUTED)
	_cycle.size_flags_horizontal = SIZE_EXPAND_FILL
	_live = _label(header, "", 15, HudStyle.COLOR_MUTED)
	_save = _button(header, "保存方案", _save_plan)
	_save.theme_type_variation = &"PrimaryButton"
	_back = _button(header, "返回路网", close)
	_back.tooltip_text = "Esc"
	_close_confirm = ConfirmationDialog.new()
	_close_confirm.title = "未保存的灯控修改"
	_close_confirm.dialog_text = "放弃修改并返回路网？"
	_close_confirm.ok_button_text = "放弃修改"
	_close_confirm.cancel_button_text = "继续编辑"
	add_child(_close_confirm)
	_close_confirm.confirmed.connect(_discard_and_close)
	var phases := HudUiFactory.tool_strip(stack, 8)
	_phase_scroll = ScrollContainer.new()
	_phase_scroll.size_flags_horizontal = SIZE_EXPAND_FILL
	_phase_scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	phases.add_child(_phase_scroll)
	_phase_list = HBoxContainer.new()
	_phase_list.add_theme_constant_override(&"separation", 6)
	_phase_scroll.add_child(_phase_list)
	_add = _button(phases, "新增相位", _change_phases.bind(true))
	_remove = _button(phases, "删除相位", _change_phases.bind(false))
	var work := HudUiFactory.tool_strip(stack, 14)
	work.size_flags_vertical = SIZE_EXPAND_FILL
	var map_box := VBoxContainer.new()
	map_box.size_flags_horizontal = SIZE_EXPAND_FILL
	work.add_child(map_box)
	var tools := HudUiFactory.tool_strip(map_box, 8)
	_enable = _switch(tools, "信号灯", _toggle_lights)
	_crosswalks = _switch(tools, "斑马线", _toggle_crosswalks)
	_crosswalks.tooltip_text = "所选道路的斑马线"
	_switch(tools, "车流路径", canvas.set_traces)
	var space := Control.new()
	space.mouse_filter = MOUSE_FILTER_IGNORE
	space.size_flags_horizontal = SIZE_EXPAND_FILL
	tools.add_child(space)
	_button(tools, "−", canvas.zoom.bind(false)).tooltip_text = "缩小"
	_button(tools, "＋", canvas.zoom.bind(true)).tooltip_text = "放大"
	_button(tools, "适应视图", canvas.fit).tooltip_text = "滚轮缩放，拖动空白处或按住中键平移"
	canvas.size_flags_vertical = SIZE_EXPAND_FILL
	map_box.add_child(canvas)
	var footer := HudUiFactory.tool_strip(map_box, 10)
	_hint = _label(footer, "", 14, HudStyle.COLOR_VALUE)
	_hint.size_flags_horizontal = SIZE_EXPAND_FILL
	_hint.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_hint.custom_minimum_size.y = 24
	_legend = HBoxContainer.new()
	_legend.add_theme_constant_override(&"separation", 10)
	footer.add_child(_legend)
	for i in [0, 2, 1]:
		_label(_legend, "● " + MODE_NAMES[i], 13, MapCanvas.MODES[i])
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.custom_minimum_size.x = 354
	work.add_child(scroll)
	var sidebar := VBoxContainer.new()
	sidebar.size_flags_horizontal = SIZE_EXPAND_FILL
	sidebar.add_theme_constant_override(&"separation", 10)
	scroll.add_child(sidebar)
	var lane_header := HudUiFactory.tool_strip(sidebar, 8)
	_label(lane_header, "所选车道", 16, HudStyle.COLOR_TITLE).size_flags_horizontal = SIZE_EXPAND_FILL
	_lane_live = _label(lane_header, "", 14, HudStyle.COLOR_MUTED)
	_lane = OptionButton.new()
	_lane.fit_to_longest_item = false
	_lane.custom_minimum_size.y = 39
	_lane.tooltip_text = "也可直接点选图中的车道或斑马线"
	sidebar.add_child(_lane)
	_lane.item_selected.connect(_pick)
	_route = _label(sidebar, "", 16, MapCanvas.BLUE, true)
	_commands = _section(sidebar, "相位指令")
	var command := HudUiFactory.tool_strip(_commands, 5)
	_modes.resize(3)
	for i in [0, 2, 1]:
		_modes[i] = _button(command, MODE_NAMES[i], _set_mode.bind(i), true)
		_highlight_choice(_modes[i], MapCanvas.MODES[i])
	_modes[SignalPlan.Mode.STOP].tooltip_text = "在入口停车线前等候"
	_modes[SignalPlan.Mode.GO].tooltip_text = "通过路口"
	_modes[SignalPlan.Mode.ENTER_WAIT].tooltip_text = "到橙线等候，由放行相位通过路口"
	_feedback = _label(sidebar, "", 15, HudStyle.COLOR_VALUE, true)
	_waiting = _section(sidebar, "待行区")
	var kind_row := HudUiFactory.tool_strip(_waiting, 5)
	for i in 3:
		var btn := _button(kind_row, WAIT_NAMES[i], _change_kind.bind(i), true)
		_highlight_choice(btn)
		_kinds.append(btn)
	_length_row = HudUiFactory.tool_strip(_waiting, 7)
	_label(_length_row, "长度（米）").size_flags_horizontal = SIZE_EXPAND_FILL
	_length = HudStyle.make_number_field(JunctionDesign.WAIT_LENGTH_MIN, JunctionDesign.WAIT_LENGTH_MAX, 0.25, 8.0, 2)
	_length_row.add_child(_length)
	_length.value_changed.connect(_set_length)
	_reset = _button(_length_row, "重置曲线", _apply_controls.bind(PackedVector2Array()))
	_details = _label(_waiting, "", 14, HudStyle.COLOR_BODY, true)
	_timing = _section(sidebar, "相位时长（秒）")
	sidebar.move_child(_timing, _waiting.get_index())
	var timing_row := HudUiFactory.tool_strip(_timing, 8)
	for i in 3:
		var col := VBoxContainer.new()
		col.size_flags_horizontal = SIZE_EXPAND_FILL
		timing_row.add_child(col)
		_label(col, ["绿灯", "黄灯", "全红"][i], 14, LIGHT_COLORS[i])
		var field := HudStyle.make_number_field(0, SignalPlan.MAX_TIMING, 1.0, 0.0, 1)
		field.custom_minimum_size.x = 72
		if i == 2:
			field.tooltip_text = "相位切换前保持全红，供已进入路口的车辆驶离"
		col.add_child(field)
		_times.append(field)
		field.value_changed.connect(_set_time)
	var markings := HudStyle.collapsible_section(sidebar, "道路设置", null, false)
	var road_row := HudUiFactory.tool_strip(markings, 8)
	_road_caption = _label(road_row, "")
	_road_caption.size_flags_horizontal = SIZE_EXPAND_FILL
	_road_field = HudStyle.make_number_field(0, Lane.SETBACK_MAX, 0.5, 0, 2)
	_road_field.snap_to_step = true
	road_row.add_child(_road_field)
	_road_field.value_changed.connect(_set_marking)
	_channel = VBoxContainer.new()
	markings.add_child(_channel)
	_channel_enabled = _switch(_channel, "右转专用道", _set_channel_enabled)
	var channel_row := HudUiFactory.tool_strip(_channel, 6)
	for i in 3:
		var col := VBoxContainer.new()
		col.size_flags_horizontal = SIZE_EXPAND_FILL
		channel_row.add_child(col)
		_label(col, ["宽度（米）", "渐变长度（米）", "安全岛（米）"][i], 13, HudStyle.COLOR_MUTED)
		var field := HudStyle.make_number_field([JunctionDesign.CHANNEL_LANE_MIN, JunctionDesign.TAPER_MIN, JunctionDesign.ISLAND_WIDTH_MIN][i], [JunctionDesign.CHANNEL_LANE_MAX, JunctionDesign.TAPER_MAX, JunctionDesign.ISLAND_WIDTH_MAX][i], 0.5, [3.5, 10.0, 0.5][i], 1)
		col.add_child(field)
		field.value_changed.connect(_set_channel_parameters)
		_channel_fields.append(field)
	canvas.picked.connect(_pick)
	canvas.edit_curve.connect(_apply_controls)
	canvas.edit_length.connect(_set_length)
	canvas.hint_changed.connect(_hint_text)
	_page.draft_changed.connect(_refresh)
	HudSignalBus.signal_monitor_changed.connect(_monitor)


func set_rows(node: int, rows: Array[Dictionary], arms: Dictionary[int, Dictionary]) -> void:
	var changed := _node != node
	if changed or rows.is_empty():
		close(true)
	var keep := "" if changed or _rows.is_empty() else str(_rows[canvas.selected].key)
	_node = node
	_rows = rows
	var index := 0
	_lane.clear()
	for i in rows.size():
		var row := rows[i]
		_lane.add_item("%s   ·   %s" % [row.edge_label, row.label])
		if row.key == keep:
			index = i
	canvas.set_rows(rows, index, changed, arms)
	_refresh()


func open(edge := -1, slot := -1) -> void:
	if _rows.is_empty():
		return
	if edge >= 0:
		for i in _rows.size():
			if _rows[i].edge == edge and _rows[i].slot == slot:
				canvas.selected = i
				break
	_title.text = "路口 #%d" % _node
	_live.text = ""
	_shown_phase = -1
	show()
	canvas.fit()
	_refresh()


func close(force := false) -> void:
	if visible:
		_finish_input()
	if _page != null and _page.is_dirty():
		if not force:
			_close_confirm.popup_centered()
			return
	if visible:
		canvas.cancel_drag()
		hide()


func close_confirmation_open() -> bool:
	return _close_confirm != null and _close_confirm.visible


func dismiss_close_confirmation() -> void:
	if close_confirmation_open():
		_close_confirm.hide()


func _discard_and_close() -> void:
	_page.discard_draft()
	close(true)


func _finish_input() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus is LineEdit and is_ancestor_of(focus):
		focus.release_focus()


func _pick(index: int) -> void:
	_finish_input()
	canvas.cancel_drag()
	canvas.selected = index
	_refresh()


func _change_kind(kind: int) -> void:
	_finish_input()
	var row := _rows[canvas.selected]
	if kind == int(row.wait.x):
		_kinds[kind].set_pressed_no_signal(true)
		return
	HudJunctionBus.junction_wait_changed.emit(row.edge, row.slot, kind, row.wait.y if row.wait.y > 0 else 8.0)


func _set_length(value: float) -> void:
	var row := _rows[canvas.selected]
	HudJunctionBus.junction_wait_changed.emit(row.edge, row.slot, int(row.wait.x), value)


func _apply_controls(controls: PackedVector2Array) -> void:
	var row := _rows[canvas.selected]
	controls_changed.emit(_node, row.edge, row.slot, controls)


func _set_mode(mode: int) -> void:
	_finish_input()
	_page.set_lane_mode(_rows[canvas.selected].key, mode)


func _set_time(_value: float) -> void:
	_page.set_timing(_times[0].get_value(), _times[1].get_value(), _times[2].get_value())


func _save_plan() -> void:
	_finish_input()
	if _page.is_dirty():
		_page.save_plan()


func _change_phases(add: bool) -> void:
	_finish_input()
	if add:
		_page.add_phase()
	else:
		_page.remove_phase()


func _toggle_lights(on: bool) -> void:
	_finish_input()
	if not on and _page.is_dirty():
		_enable.set_pressed_no_signal(true)
		_feedback.text = "关闭信号灯前请保存灯控。"
		_feedback.show()
		return
	HudJunctionBus.lights_toggled.emit(on)
	HudJunctionBus.lights_state_changed.emit(on)


func _toggle_crosswalks(on: bool) -> void:
	_finish_input()
	HudJunctionBus.crosswalks_toggled.emit(on)
	HudJunctionBus.crosswalks_state_changed.emit(on)


func _set_marking(value: float) -> void:
	var row := _rows[canvas.selected]
	if row.kind == "walk":
		HudJunctionBus.crosswalk_length_changed.emit(canvas.arms[row.edge].crossing_key, value)
	else:
		setback_changed.emit(_node, row.edge, row.slot, value)


func _set_channel_enabled(enabled: bool) -> void:
	if _sync_channel:
		return
	_emit_channel(enabled)


func _set_channel_parameters(_value: float) -> void:
	if not _sync_channel:
		_emit_channel(_channel_enabled.button_pressed)


func _emit_channel(enabled: bool) -> void:
	var edge := int(_rows[canvas.selected]["edge"])
	HudJunctionBus.junction_channel_changed.emit(
		edge, enabled, _channel_fields[0].get_value(),
		_channel_fields[1].get_value(), _channel_fields[2].get_value())


func _refresh() -> void:
	if not visible or _rows.is_empty():
		return
	var row := _rows[canvas.selected]
	canvas.draft = _page.get_draft()
	canvas.phase = _page.current_phase()
	canvas.queue_redraw()
	_lane.select(canvas.selected)
	_route.text = row.route
	_route.visible = not _route.text.is_empty()
	_crosswalks.set_pressed_no_signal(canvas.arms[row.edge].crosswalks)
	var walk: bool = row.kind == "walk"
	_road_caption.text = "斑马线宽度（米）" if walk else "停车线后退（米）"
	_road_field.min_value = RoadEdge.CROSSWALK_LENGTH_MIN if walk else 0.0
	_road_field.max_value = RoadEdge.CROSSWALK_LENGTH_MAX if walk else Lane.SETBACK_MAX
	_road_field.step = 0.25 if walk else 0.5
	_road_field.set_value(row.crossing_width if walk else row.setback)
	_channel.visible = row.kind == "motor"
	if _channel.visible:
		var channel: Vector4 = canvas.arms[row.edge].get("channel", Vector4.ZERO)
		_sync_channel = true
		_channel_enabled.set_pressed_no_signal(channel.x > 0.5)
		_channel_fields[0].set_value(channel.y if channel.y > 0 else JunctionDesign.CHANNEL_LANE_MIN)
		_channel_fields[1].set_value(channel.z if channel.z > 0 else 10.0)
		_channel_fields[2].set_value(channel.w if channel.w > 0 else JunctionDesign.ISLAND_WIDTH_MIN)
		for field in _channel_fields:
			field.editable = channel.x > 0.5
		_sync_channel = false
	_waiting.visible = row.slot >= 0
	if _waiting.visible:
		var kind := int(row.wait.x)
		for i in _kinds.size():
			_kinds[i].set_pressed_no_signal(i == kind)
		_length_row.visible = kind != JunctionDesign.WaitKind.NONE
		_length.set_value(row.wait.y if kind > 0 else 8.0)
		_reset.disabled = row.controls.is_empty()
		if kind == JunctionDesign.WaitKind.NONE:
			_details.text = ""
		elif not row.wait_valid:
			_details.text = "缺少可用轨迹，请检查出口或重置曲线。"
		elif row.actual_length + 0.05 < row.wait.y:
			_details.text = "实际长度 %.1f 米" % row.actual_length
		else:
			_details.text = ""
		_details.visible = not _details.text.is_empty()
	var on := canvas.draft != null
	for control: Control in [_commands, _timing, _save, _add, _remove, _phase_scroll, _legend]:
		control.visible = on
	_enable.set_pressed_no_signal(on)
	_lane_live.visible = on
	_show_lane_state(row.state)
	_cycle.text = ""
	_feedback.text = _page.feedback()
	_feedback.visible = not _feedback.text.is_empty()
	if not on:
		_live.text = ""
		return
	var plan := canvas.draft
	var current := canvas.phase
	_cycle.text = "周期 %.1f 秒" % plan.cycle_length()
	_save.text = "保存方案 *" if _page.is_dirty() else "保存方案"
	_remove.disabled = plan.phases.size() <= 1
	var tabs_changed := _phase_list.get_child_count() != plan.phases.size()
	if tabs_changed:
		HudUiFactory.free_children(_phase_list)
		for i in plan.phases.size():
			var btn := _button(_phase_list, "", _choose_phase.bind(i))
			_highlight_choice(btn)
	for i in plan.phases.size():
		var btn := _phase_list.get_child(i) as Button
		var phase := plan.phases[i]
		btn.text = "相位 %d · %.1f 秒" % [i + 1, phase.green + phase.yellow + phase.all_red]
		btn.set_pressed_no_signal(current == i)
	if tabs_changed or _shown_phase != current:
		_shown_phase = current
		_show_phase.call_deferred()
	var times := plan.phases[current]
	_times[0].set_value(times.green)
	_times[1].set_value(times.yellow)
	_times[2].set_value(times.all_red)
	var mode := plan.lane_mode(current, row.key, row.arm)
	_modes[SignalPlan.Mode.ENTER_WAIT].visible = row.wait_valid
	for i in _modes.size():
		_modes[i].set_pressed_no_signal(i == mode)
	if row.kind == "walk":
		_modes[0].text = "等待"
		_modes[0].tooltip_text = "在斑马线前等候"
		_modes[1].text = "过街"
		_modes[1].tooltip_text = "允许行人过街"
	else:
		_modes[0].text = MODE_NAMES[0]
		_modes[0].tooltip_text = "在入口停车线前等候"
		_modes[1].text = MODE_NAMES[1]
		_modes[1].tooltip_text = "通过路口"


func _show_phase() -> void:
	var index := _page.current_phase()
	if visible and index >= 0 and index < _phase_list.get_child_count():
		_phase_scroll.ensure_control_visible(_phase_list.get_child(index))


func _choose_phase(index: int) -> void:
	_finish_input()
	if index == _page.current_phase():
		(_phase_list.get_child(index) as Button).set_pressed_no_signal(true)
	else:
		_page.select_phase(index)


func _monitor(statuses: Array) -> void:
	if not visible or canvas.draft == null or _rows.is_empty():
		return
	for status: Dictionary in statuses:
		if status.node == _node:
			var states: Dictionary = status.get("states", {})
			for row in _rows:
				row.state = states.get(row.key, -1)
			_show_lane_state(_rows[canvas.selected].state)
			_live.text = "运行中 · 相位 %d · %s %.1f 秒" % [status.index + 1, ["绿灯", "黄灯", "全红"][status.state], status.remaining]
			_live.add_theme_color_override(&"font_color", LIGHT_COLORS[status.state])
			break


func _show_lane_state(state: int) -> void:
	if state < 0 or state >= HudSignalPage.SIGNAL_STATE_LABELS.size():
		_lane_live.text = ""
		return
	_lane_live.text = "实时 ● " + HudSignalPage.SIGNAL_STATE_LABELS[state]
	_lane_live.add_theme_color_override(&"font_color", HudSignalPage.SIGNAL_STATE_COLORS[state])


func _hint_text(value: String) -> void:
	_hint.text = value
