class_name HudSignalMapEditor
extends ColorRect

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_map_editor|extends=ColorRect|deps=signal_map_editor.tscn,junction_canvas.gd,signal_phase_tab.tscn,hud_style.gd,signal_bus.gd,junction_bus.gd,signal_plan.gd,signal_page.gd,junction_design.gd,road_edge.gd,lane.gd|callers=hud.gd|risk=4
#@ai:tags=signal.map,map.editor,junction,canvas,phase,lane.mode,wait.area,sidebar
# @AI:INVARIANT static layout lives in signal_map_editor.tscn; only phase tabs instantiate at runtime
# @AI:INVARIANT the signal page owns the draft; this view only edits the same plan

# The signal page owns the draft. This view adds direct lane selection and
# immediate geometry edits, so both entry points always edit the same plan.
const PHASE_TAB_SCENE := preload("res://scenes/hud/rows/signal_phase_tab.tscn")
const LIGHT_COLORS := [Color("#61dd9b"), Color("#ffd068"), Color("#ff7974")]
const MODE_NAMES := ["停车", "放行", "进入待行区"]

signal controls_changed(node: int, edge: int, slot: int, controls: PackedVector2Array)  # @AI:SIG emit=_apply_controls ; connect=hud.gd:set_junction_map
signal setback_changed(node: int, edge: int, slot: int, value: float)  # @AI:SIG emit=_set_marking ; connect=hud.gd:set_junction_map

# @AI:VAR static scene bindings: every control is declared in signal_map_editor.tscn
@onready var canvas: HudJunctionCanvas = %MapCanvas
@onready var _title: Label = %Title
@onready var _cycle: Label = %Cycle
@onready var _live: Label = %Live
@onready var _hint: Label = %Hint
@onready var _legend: HBoxContainer = %Legend
@onready var _feedback: Label = %Feedback
@onready var _phase_list: HBoxContainer = %PhaseList
@onready var _phase_scroll: ScrollContainer = %PhaseScroll
@onready var _add: Button = %AddPhase
@onready var _remove: Button = %RemovePhase
@onready var _save: Button = %SaveButton
@onready var _back: Button = %BackButton
@onready var _close_confirm: ConfirmationDialog = %CloseConfirm
@onready var _enable: CheckButton = %EnableSwitch
@onready var _crosswalks: CheckButton = %CrosswalksSwitch
@onready var _route: Label = %Route
@onready var _lane_live: Label = %LaneLive
@onready var _road_field: DragNumber = %RoadField
@onready var _road_caption: Label = %RoadCaption
@onready var _channel: VBoxContainer = %Channel
@onready var _channel_enabled: CheckButton = %ChannelEnabled
@onready var _lane: OptionButton = %LaneSelect
@onready var _timing: VBoxContainer = %Timing
@onready var _commands: VBoxContainer = %Commands
@onready var _waiting: VBoxContainer = %Waiting
@onready var _length_row: HBoxContainer = %LengthRow
@onready var _length: DragNumber = %LengthField
@onready var _reset: Button = %ResetButton
@onready var _details: Label = %Details

# @AI:VAR runtime state: node rows, selected row index and channel echo guard
var _page: HudSignalPage
var _node := -1
var _rows: Array[Dictionary] = []
var _sync_channel := false
var _shown_phase := -1

# @AI:VAR indexed button groups: index matches mode/kind/column id
var _modes: Array[Button] = []
var _kinds: Array[Button] = []
var _times: Array[DragNumber] = []
var _channel_fields: Array[DragNumber] = []


# @AI:BLOCK tags=bind,wiring,scene
# @AI:FN <=hud.gd:set_junction_map ; attach the page and wire the static scene controls
func bind(page: HudSignalPage) -> void:
	_page = page
	hide()
	_modes = [%ModeStop, %ModeGo, %ModeEnterWait]
	_kinds = [%KindOff, %KindStraight, %KindLeft]
	_times = [%GreenField, %YellowField, %AllRedField]
	_channel_fields = [%ChannelWidth, %ChannelTaper, %ChannelIsland]
	HudStyle.adopt_collapsible(%RoadHeader, %RoadBody, %RoadArrow, false)
	_length.set_value(8.0)
	_times[0].set_value(0.0)
	_times[1].set_value(0.0)
	_times[2].set_value(0.0)
	_road_field.set_value(0.0)
	_channel_fields[0].set_value(3.5)
	_channel_fields[1].set_value(10.0)
	_channel_fields[2].set_value(0.5)
	_save.pressed.connect(_save_plan)
	_back.pressed.connect(close)
	_close_confirm.confirmed.connect(_discard_and_close)
	_enable.toggled.connect(_toggle_lights)
	_crosswalks.toggled.connect(_toggle_crosswalks)
	%TracesSwitch.toggled.connect(canvas.set_traces)
	%ZoomOutButton.pressed.connect(canvas.zoom.bind(false))
	%ZoomInButton.pressed.connect(canvas.zoom.bind(true))
	%FitButton.pressed.connect(canvas.fit)
	_add.pressed.connect(_change_phases.bind(true))
	_remove.pressed.connect(_change_phases.bind(false))
	_lane.item_selected.connect(_pick)
	_modes[0].pressed.connect(_set_mode.bind(SignalPlan.Mode.STOP))
	_modes[1].pressed.connect(_set_mode.bind(SignalPlan.Mode.GO))
	_modes[2].pressed.connect(_set_mode.bind(SignalPlan.Mode.ENTER_WAIT))
	for i in 3:
		_kinds[i].pressed.connect(_change_kind.bind(i))
		_times[i].value_changed.connect(_set_time)
		_channel_fields[i].value_changed.connect(_set_channel_parameters)
	_length.value_changed.connect(_set_length)
	_reset.pressed.connect(_apply_controls.bind(PackedVector2Array()))
	_road_field.value_changed.connect(_set_marking)
	_channel_enabled.toggled.connect(_set_channel_enabled)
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
	if force and is_close_confirmation_open():
		dismiss_close_confirmation()
	if _page != null and _page.is_dirty():
		if not force:
			_close_confirm.popup_centered()
			return
	if visible:
		canvas.cancel_drag()
		hide()


func is_close_confirmation_open() -> bool:
	return _close_confirm != null and _close_confirm.visible


func dismiss_close_confirmation() -> void:
	if is_close_confirmation_open():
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


# @AI:BLOCK tags=refresh,timing,wait.area,channel,phase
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
		for child in _phase_list.get_children():
			_phase_list.remove_child(child)
			child.queue_free()
		for i in plan.phases.size():
			var tab := PHASE_TAB_SCENE.instantiate() as Button
			tab.pressed.connect(_choose_phase.bind(i))
			_phase_list.add_child(tab)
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
