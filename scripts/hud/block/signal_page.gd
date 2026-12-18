class_name HudSignalPage
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_page|extends=HudBlock|deps=hud_style.gd,ui_factory.gd,signal_bus.gd,signal_plan.gd,signal_phase_row.gd,signal_monitor_row.gd|callers=hud.gd|risk=3
#@ai:tags=hud,signal,phase,timing,monitor,lane,clipboard,wait.area
# @AI:INVARIANT the network only receives detached plans through signal_plan_saved

signal draft_changed

const SIGNAL_MONITOR_ROW_SCENE := preload("res://scenes/hud/rows/signal_monitor_row.tscn")
const SIGNAL_STATE_LABELS: PackedStringArray = ["绿灯", "黄灯", "红灯", "可进区"]
const SIGNAL_STATE_COLORS: Array[Color] = [
	Color(0.30, 0.85, 0.40),
	Color(1.0, 0.80, 0.16),
	Color(1.0, 0.39, 0.34),
	Color(0.40, 0.78, 1.0),
]
@onready var _hint: Label = %Hint
@onready var _editor: VBoxContainer = %Editor
@onready var _map_edit: Button = %MapEdit
@onready var _details_toggle: Button = %DetailsToggle
@onready var _cycle_label: Label = %CycleLabel
@onready var _live_phase: Label = %LivePhase
@onready var _conflict: Label = %Conflict
@onready var _phase_select: OptionButton = %PhaseSelect
@onready var _add_phase: Button = %AddPhase
@onready var _remove_phase: Button = %RemovePhase
@onready var _phase_row: SignalPhaseRowItem = %PhaseRow
@onready var _error_label: Label = %ErrorLabel
@onready var _status_label: Label = %StatusLabel
@onready var _lane_list: VBoxContainer = %LaneList

@onready var _monitor_box: VBoxContainer = %MonitorBox
@onready var _monitor_toggle: Button = %MonitorToggle
@onready var _monitor_list: VBoxContainer = %MonitorList
@onready var _monitor_placeholder: Label = %MonitorPlaceholder

var _node := -1
var _plan: SignalPlan
var _draft: SignalPlan
var _phase_index := 0
var _dirty_phases: Dictionary[int, bool] = {}
var _phase_structure_dirty := false
var _time_rejected := false

# @AI:VAR lane descriptors omit volatile lamp state to keep rows stable across polls
var _lanes: Array[Dictionary] = []
var _lane_modes: Dictionary[String, OptionButton] = {}
var _lane_lamps: Dictionary[String, Label] = {}
var _monitor_rows: Dictionary[int, SignalMonitorRowItem] = {}

# @AI:VAR clipboard x = red, y = yellow, z = green. Negative x means empty.
var _clipboard := Vector3(-1.0, 0.0, 0.0)


# @AI:FN <=hud.gd:_attach_blocks
func build() -> void:
	_details_toggle.toggled.connect(_set_fold.bind(_details_toggle, _editor, "详细配时与车道指令"))
	_monitor_toggle.toggled.connect(_set_fold.bind(_monitor_toggle, _monitor_box, "全部路口实时监控"))
	_map_edit.pressed.connect(_on_map_edit_requested)
	HudJunctionBus.junction_arms_changed.connect(_on_junction_arms_changed)
	HudJunctionBus.junction_arms_cleared.connect(set_map_available.bind(false))
	_phase_select.item_selected.connect(select_phase)
	_add_phase.pressed.connect(add_phase)
	_remove_phase.pressed.connect(remove_phase)
	_phase_row.copy.pressed.connect(_on_copy_pressed)
	_phase_row.paste.pressed.connect(_on_paste_pressed)
	_phase_row.save.pressed.connect(_on_save_pressed.bind(false))
	_phase_row.save_plan.pressed.connect(save_plan)
	for field in [_phase_row.red, _phase_row.yellow, _phase_row.green]:
		field.validator = _valid_signal_time
		field.value_changed.connect(_on_time_changed)
	_phase_row.red.input_rejected.connect(_on_time_rejected.bind("全红"))
	_phase_row.yellow.input_rejected.connect(_on_time_rejected.bind("黄灯"))
	_phase_row.green.input_rejected.connect(_on_time_rejected.bind("绿灯"))
	HudSignalBus.signal_editor_changed.connect(_on_editor_changed)
	HudSignalBus.signal_monitor_changed.connect(_on_monitor_changed)


# @AI:FN <=detail and monitor buttons
func _set_fold(expanded: bool, button: Button, body: VBoxContainer, title: String) -> void:
	button.text = "%s %s" % ["▾" if expanded else "▸", title]
	body.visible = expanded


# @AI:FN <=HudJunctionBus.junction_arms_changed
func _on_junction_arms_changed(arms: Array) -> void:
	set_map_available(arms.size() >= 3)


# @AI:FN <=hud.gd ; junction editing remains available with the signal disabled
func set_map_available(available: bool) -> void:
	_map_edit.disabled = not available
	_refresh_availability_hint()


# @AI:FN <=signal plan and junction availability updates
func _refresh_availability_hint() -> void:
	_hint.visible = _draft == null
	_hint.text = "此路口信号灯未启用，可在路口图上启用。" if not _map_edit.disabled else "选择三岔及以上的路口。"


# @AI:FN <=map edit button ; complete pending inspector text before entering the map
func _on_map_edit_requested() -> void:
	_phase_row.finish_input()
	HudSignalBus.map_edit_requested.emit()


# @AI:FN =>map editor ; the page owns the returned plan and all plan mutations
func get_draft() -> SignalPlan:
	return _draft


# @AI:FN =>map editor
func current_phase() -> int:
	return -1 if _draft == null or _draft.phases.is_empty() else _phase_index


# @AI:FN =>map editor
func is_dirty() -> bool:
	return _draft != null and (_phase_structure_dirty or not _dirty_phases.is_empty())


# @AI:FN =>map editor ; priority mirrors the inspection panel
func feedback() -> String:
	if _draft == null:
		return ""
	if not _error_label.text.is_empty():
		return _error_label.text
	if not _conflict.text.is_empty():
		return _conflict.text
	return _status_label.text


func discard_draft() -> void:
	if _plan == null:
		return
	_draft = _plan.duplicate_plan()
	_phase_index = mini(_phase_index, maxi(_draft.phases.size() - 1, 0))
	_phase_structure_dirty = false
	_dirty_phases.clear()
	_error_label.text = ""
	_status_label.text = "已放弃未保存修改"
	_refresh_phase_select()
	_fill_phase()
	draft_changed.emit()


# @AI:FN <=HudSignalBus.signal_editor_changed
# @AI:WHY incoming updates of the same plan preserve unsaved phase drafts
func _on_editor_changed(node_id: int, plan: SignalPlan, lanes: Array[Dictionary]) -> void:
	var has_plan := node_id >= 0 and plan != null
	var changed_node := node_id != _node
	var reset := changed_node or (plan == null) != (_plan == null)
	var wait_modes_changed := false
	if not reset and has_plan:
		var incoming := plan.to_dict()
		if _plan.to_dict() != incoming:
			var previous := _plan.duplicate_plan()
			_clear_unavailable_wait_modes(previous, lanes)
			# @AI:WHY wait availability can update the committed plan without replacing local edits
			wait_modes_changed = previous.to_dict() == incoming
			reset = not wait_modes_changed
			if wait_modes_changed:
				_plan = plan
	_node = node_id
	if reset:
		_live_phase.text = ""
		_plan = plan
		_draft = plan.duplicate_plan() if has_plan else null
		_phase_index = 0 if changed_node or not has_plan else mini(_phase_index, maxi(_draft.phases.size() - 1, 0))
		_phase_structure_dirty = false
		_dirty_phases.clear()
		_error_label.text = ""
		_status_label.text = ""
	_details_toggle.visible = has_plan
	_editor.visible = has_plan and _details_toggle.button_pressed
	_live_phase.visible = has_plan
	_refresh_availability_hint()
	var descriptors: Array[Dictionary] = []
	for lane in lanes:
		var descriptor := lane.duplicate()
		descriptor.erase("state")
		descriptors.append(descriptor)
	var rebuild_lanes := descriptors != _lanes
	if rebuild_lanes:
		_lanes = descriptors
		_rebuild_lane_rows()
	if reset and has_plan:
		_refresh_phase_select()
		_fill_phase()
	elif has_plan and (rebuild_lanes or wait_modes_changed):
		_clear_unavailable_wait_modes(_draft, _lanes)
		if not _phase_structure_dirty:
			for i in _draft.phases.size():
				_sync_dirty_phase(i)
		_fill_lane_modes()
		_refresh_draft_actions()
	for lane in lanes:
		_set_lane_lamp(str(lane.get("key", "")), int(lane.get("state", -1)))
	if reset or rebuild_lanes or wait_modes_changed:
		draft_changed.emit()


# @AI:FN <=_on_editor_changed ; reconcile saved and pending lane commands independently
func _clear_unavailable_wait_modes(plan: SignalPlan, lanes: Array[Dictionary]) -> void:
	for lane in lanes:
		if bool(lane.get("wait_valid", true)):
			continue
		for i in plan.phases.size():
			if plan.lane_mode(i, lane.key, lane.arm) == SignalPlan.Mode.ENTER_WAIT:
				plan.set_lane_mode(i, lane.key, SignalPlan.Mode.STOP)


# @AI:FN <=_on_editor_changed ; build roads once per lane layout
func _rebuild_lane_rows() -> void:
	HudUiFactory.free_children(_lane_list)
	_lane_modes.clear()
	_lane_lamps.clear()
	var groups: Dictionary[int, VBoxContainer] = {}
	for lane in _lanes:
		var edge_id := int(lane["edge"])
		var group: VBoxContainer = groups.get(edge_id)
		if group == null:
			group = VBoxContainer.new()
			group.add_theme_constant_override(&"separation", 4)
			var road := HudUiFactory.label(str(lane.get("edge_label", "道路 #%d" % edge_id)), HudStyle.FONT_SUBTITLE, HudStyle.COLOR_SUBTITLE)
			road.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
			_lane_list.add_child(group)
			group.add_child(road)
			groups[edge_id] = group
		_add_lane_row(group, lane)
	if _lanes.is_empty():
		_lane_list.add_child(HudUiFactory.label("此路口没有可配置车道", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))


# @AI:FN <=_rebuild_lane_rows
func _add_lane_row(group: VBoxContainer, lane: Dictionary) -> void:
	var key := str(lane["key"])
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 8)
	group.add_child(row)

	var info := VBoxContainer.new()
	info.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	info.add_theme_constant_override(&"separation", 0)
	row.add_child(info)

	var lane_label := str(lane["label"])
	var kind := "机动车道"
	match str(lane["kind"]):
		"bike":
			kind = "非机动车道"
		"walk":
			kind = "人行道"
	if not lane_label.contains(kind) and not lane_label.contains("公交专用道") and not lane_label.contains("行人过街"):
		lane_label += " · " + kind
	var title := HudUiFactory.label(lane_label, HudStyle.FONT_SMALL, HudStyle.COLOR_ROW_LABEL)
	title.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	info.add_child(title)

	var wait: Vector2 = lane.get("wait", Vector2.ZERO)
	var wait_valid := bool(lane.get("wait_valid", true))
	if wait.x > JunctionDesign.WaitKind.NONE:
		var wait_label := "直行待行区" if int(wait.x) == JunctionDesign.WaitKind.STRAIGHT else "左转待行区"
		if not wait_valid:
			wait_label += "（无有效路径）"
		var details := HudUiFactory.label(wait_label, HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
		details.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		info.add_child(details)

	var lamp := HudUiFactory.label("—", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	lamp.custom_minimum_size.x = 56.0
	lamp.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	row.add_child(lamp)
	_lane_lamps[key] = lamp

	var mode := OptionButton.new()
	mode.custom_minimum_size = Vector2(88.0, 28.0)
	mode.add_theme_font_size_override(&"font_size", HudStyle.FONT_SMALL)
	mode.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	mode.tooltip_text = "此相位的车道指令"
	mode.add_item("停车", SignalPlan.Mode.STOP)
	mode.add_item("放行", SignalPlan.Mode.GO)
	if wait.x > JunctionDesign.WaitKind.NONE and wait_valid and str(lane["kind"]) != "walk":
		mode.add_item("只进区", SignalPlan.Mode.ENTER_WAIT)
		mode.tooltip_text = "只进区允许车辆驶入待行区，并在第二道停车线等候放行"
	elif wait.x > JunctionDesign.WaitKind.NONE:
		mode.tooltip_text = "待行区无有效路径，请检查车道导向或交口空间"
	row.add_child(mode)
	# @AI:WHY selecting an already displayed fallback still records an explicit command
	mode.get_popup().id_pressed.connect(_on_lane_mode_selected.bind(key))
	_lane_modes[key] = mode


# @AI:FN <=_on_editor_changed ; phase selector rows are indexed directly by plan phases
func _refresh_phase_select() -> void:
	_phase_select.clear()
	for i in _draft.phases.size():
		_phase_select.add_item("相位 %d" % (i + 1))
	_phase_select.select(_phase_index)
	_refresh_draft_actions()


# @AI:FN <=phase selector,map editor ; finish former phase before reusing fields
func select_phase(index: int) -> void:
	if _draft == null or index < 0 or index >= _draft.phases.size():
		return
	_phase_row.finish_input()
	_phase_select.select(index)
	if index == _phase_index:
		return
	_phase_index = index
	_error_label.text = ""
	_status_label.text = ""
	_fill_phase()
	draft_changed.emit()


# @AI:FN <=_on_editor_changed
func _fill_phase() -> void:
	if _draft.phases.is_empty():
		return
	var phase := _draft.phases[_phase_index]
	_phase_row.red.set_value(float(phase.get("all_red", SignalPlan.DEFAULT_ALL_RED)))
	_phase_row.yellow.set_value(float(phase.get("yellow", SignalPlan.DEFAULT_YELLOW)))
	_phase_row.green.set_value(float(phase.get("green", SignalPlan.DEFAULT_GREEN)))
	_fill_lane_modes()
	_refresh_draft_actions()


# @AI:FN <=_fill_phase ; a stale wait command is displayed as red
func _fill_lane_modes() -> void:
	for lane in _lanes:
		var key := str(lane["key"])
		var mode: OptionButton = _lane_modes[key]
		var id := _draft.lane_mode(_phase_index, key, int(lane["arm"]))
		var index := mode.get_item_index(id)
		mode.select(maxi(index, 0))


# @AI:FN <=lane mode dropdown
func _on_lane_mode_selected(mode_id: int, key: String) -> void:
	set_lane_mode(key, mode_id)


# @AI:FN <=lane mode dropdown,map editor ; share the same commands as the inspector
func set_lane_mode(key: String, mode: int) -> void:
	if current_phase() < 0 or not _lane_modes.has(key):
		return
	var option := _lane_modes[key]
	var index := option.get_item_index(mode)
	if index < 0:
		_error_label.text = "此车道无法使用该指令"
		draft_changed.emit()
		return
	_draft.set_lane_mode(_phase_index, key, mode)
	option.select(index)
	_mark_phase_changed()


# @AI:FN <=new phase button,map editor
func add_phase() -> void:
	if _draft == null:
		return
	_phase_row.finish_input()
	_draft.add_phase()
	_phase_index = _draft.phases.size() - 1
	for lane in _lanes:
		_draft.set_lane_mode(_phase_index, lane.key, SignalPlan.Mode.STOP)
	_phase_structure_dirty = true
	_error_label.text = ""
	_status_label.text = "已新增相位，点击保存方案提交"
	_refresh_phase_select()
	_fill_phase()
	draft_changed.emit()


# @AI:FN <=delete phase button,map editor ; require at least one phase
func remove_phase() -> void:
	if _draft == null:
		return
	if _draft.phases.size() <= 1:
		_error_label.text = "请至少保留一个相位"
		draft_changed.emit()
		return
	_phase_row.finish_input()
	_draft.phases.remove_at(_phase_index)
	var remaining: Dictionary[int, bool] = {}
	for index in _dirty_phases:
		if index != _phase_index:
			remaining[index if index < _phase_index else index - 1] = true
	_dirty_phases = remaining
	_phase_index = mini(_phase_index, _draft.phases.size() - 1)
	_phase_structure_dirty = true
	_error_label.text = ""
	_status_label.text = "已删除相位，点击保存方案提交"
	_refresh_phase_select()
	_fill_phase()
	draft_changed.emit()


# @AI:FN <=copy timings button
func _on_copy_pressed() -> void:
	_phase_row.finish_input()
	_clipboard = Vector3(_phase_row.red.get_value(), _phase_row.yellow.get_value(), _phase_row.green.get_value())
	_status_label.text = "已复制相位 %d 时长" % (_phase_index + 1)


# @AI:FN <=paste timings button
func _on_paste_pressed() -> void:
	if _clipboard.x < 0.0:
		_error_label.text = "请先复制一个相位的时长"
		draft_changed.emit()
		return
	_phase_row.finish_input()
	set_timing(_clipboard.z, _clipboard.y, _clipboard.x)


# @AI:FN <=DragNumber.value_changed
func _on_time_changed(_value: float) -> void:
	set_timing(_phase_row.green.get_value(), _phase_row.yellow.get_value(), _phase_row.red.get_value())


# @AI:FN <=number fields,map editor ; apply the same timing precision on both surfaces
func set_timing(green: float, yellow: float, red: float) -> void:
	if current_phase() < 0:
		return
	if not (_valid_signal_time(green) and _valid_signal_time(yellow) and _valid_signal_time(red)):
		_error_label.text = "绿灯、黄灯和全红时长须在 0–600 秒之间"
		draft_changed.emit()
		return
	_phase_row.green.set_value(green)
	_phase_row.yellow.set_value(yellow)
	_phase_row.red.set_value(red)
	var phase := _draft.phases[_phase_index]
	phase["all_red"] = _phase_row.red.get_value()
	phase["yellow"] = _phase_row.yellow.get_value()
	phase["green"] = _phase_row.green.get_value()
	_mark_phase_changed()


# @AI:FN <=_on_time_changed,_on_lane_mode_selected
func _mark_phase_changed() -> void:
	_sync_dirty_phase(_phase_index)
	_error_label.text = ""
	_status_label.text = ""
	_refresh_draft_actions()
	draft_changed.emit()


# @AI:FN <=draft edits, lane layout updates
func _sync_dirty_phase(index: int) -> void:
	if not _phase_structure_dirty and _draft.phases[index] == _plan.phases[index]:
		_dirty_phases.erase(index)
	else:
		_dirty_phases[index] = true


# @AI:FN <=draft edits and save ; labels reflect the draft even when the running plan differs
func _refresh_draft_actions() -> void:
	_conflict.text = _crosswalk_warning()
	_conflict.visible = not _conflict.text.is_empty()
	_cycle_label.text = "周期 %.1f 秒 · %d 个相位%s" % [
		_draft.cycle_length(), _draft.phases.size(), " · 有未保存修改" if is_dirty() else "",
	]
	for index in _draft.phases.size():
		var title := "相位 %d%s" % [index + 1, " *" if _dirty_phases.has(index) else ""]
		if _phase_select.get_item_text(index) != title:
			_phase_select.set_item_text(index, title)
	_remove_phase.disabled = _draft.phases.size() <= 1
	_phase_row.save.disabled = _phase_structure_dirty
	_phase_row.save.tooltip_text = "相位数量已变更，请保存方案" if _phase_structure_dirty else "提交本相位的配时和车道指令"


func _crosswalk_warning() -> String:
	var walking := {}
	for lane in _lanes:
		if lane.kind == "walk" and _draft.lane_mode(_phase_index, lane.key, lane.arm) == SignalPlan.Mode.GO:
			walking[lane.edge] = true
	for lane in _lanes:
		if lane.kind != "walk" and walking.has(lane.edge) and _draft.lane_mode(_phase_index, lane.key, lane.arm) != SignalPlan.Mode.STOP:
			return "道路 #%d 的行人和来车会同时通过斑马线，建议分相位放行。" % lane.edge
	return ""


# @AI:FN <=save plan button,map editor
func save_plan() -> void:
	_on_save_pressed(true)


# @AI:FN <=save buttons ; validate the same full plan for both save scopes
func _on_save_pressed(all_phases: bool) -> void:
	if _draft == null or (not all_phases and _phase_structure_dirty):
		return
	_time_rejected = false
	_phase_row.finish_input()
	if _time_rejected:
		return
	var submitted := _draft.duplicate_plan() if all_phases else _plan.duplicate_plan()
	if not all_phases:
		submitted.phases[_phase_index] = _draft.phases[_phase_index].duplicate(true)
	var error := submitted.validation_error()
	if not error.is_empty():
		_error_label.text = error
		if not all_phases and _dirty_phases.size() > 1:
			_error_label.text += "。涉及多个相位时，可一并保存方案"
		draft_changed.emit()
		return
	if all_phases:
		_phase_structure_dirty = false
		_dirty_phases.clear()
	else:
		_dirty_phases.erase(_phase_index)
	_plan = submitted
	_error_label.text = ""
	HudSignalBus.signal_plan_saved.emit(_node, submitted.duplicate_plan())
	_status_label.text = "已保存信号方案" if all_phases else "已保存相位 %d" % (_phase_index + 1)
	if _draft != null:
		_refresh_draft_actions()
	draft_changed.emit()


# @AI:FN <=DragNumber.input_rejected
func _on_time_rejected(_value: float, label_name: String) -> void:
	_time_rejected = true
	_error_label.text = "%s时长须在 0–600 秒之间" % label_name
	draft_changed.emit()


# @AI:FN <=DragNumber.validator
func _valid_signal_time(value: float) -> bool:
	return value >= SignalPlan.MIN_TIMING and value <= SignalPlan.MAX_TIMING


# @AI:FN <=HudSignalBus.signal_monitor_changed
func _on_monitor_changed(rows: Array) -> void:
	if _live_phase.is_visible_in_tree():
		var states: Dictionary = {}
		for entry: Dictionary in rows:
			if int(entry.get("node", -1)) == _node:
				if bool(entry.get("online", false)):
					states = entry.get("states", {})
					var window := int(entry.get("state", SignalPlan.State.RED))
					var name_text := "全红" if window == SignalPlan.State.RED else SIGNAL_STATE_LABELS[window]
					_live_phase.text = "运行相位 %d · %s剩余 %.1f 秒" % [int(entry.get("index", 0)) + 1, name_text, float(entry.get("remaining", 0.0))]
					_live_phase.add_theme_color_override(&"font_color", SIGNAL_STATE_COLORS[window])
				else:
					_live_phase.text = "信号机已停止"
				break
		if _editor.is_visible_in_tree():
			for key in _lane_lamps:
				_set_lane_lamp(key, int(states.get(key, -1)))
	if not _monitor_box.is_visible_in_tree():
		return
	var seen: Dictionary[int, bool] = {}
	for entry: Dictionary in rows:
		var node := int(entry.get("node", -1))
		if node < 0 or seen.has(node):
			continue
		seen[node] = true
		var row: SignalMonitorRowItem = _monitor_rows.get(node)
		if row == null:
			row = SIGNAL_MONITOR_ROW_SCENE.instantiate() as SignalMonitorRowItem
			_monitor_list.add_child(row)
			_monitor_rows[node] = row
		_fill_monitor_row(row, entry)
	for node in _monitor_rows.keys():
		if not seen.has(node):
			var row: SignalMonitorRowItem = _monitor_rows[node]
			_monitor_list.remove_child(row)
			row.queue_free()
			_monitor_rows.erase(node)
	_monitor_placeholder.visible = _monitor_rows.is_empty()


# @AI:FN <=_on_monitor_changed ; update only lamp text and color during each poll
func _set_lane_lamp(key: String, state: int) -> void:
	var lamp: Label = _lane_lamps.get(key)
	if lamp == null:
		return
	var available := state >= 0 and state < SIGNAL_STATE_LABELS.size()
	var label := SIGNAL_STATE_LABELS[state] if available else "—"
	if lamp.text != label:
		lamp.text = label
		lamp.add_theme_color_override(&"font_color", SIGNAL_STATE_COLORS[state] if available else HudStyle.COLOR_MUTED)


# @AI:FN <=_on_monitor_changed ; cached colors avoid shaping unchanged status labels
func _fill_monitor_row(row: SignalMonitorRowItem, entry: Dictionary) -> void:
	var node := int(entry.get("node", -1))
	var online := bool(entry.get("online", false))
	var phase_count := int(entry.get("phase_count", 0))
	var title_text := "路口 #%d · %s" % [node, "在线" if online else "离线"]
	var status_text := "未配置信号机 / 已停止"
	var status_color := HudStyle.COLOR_MUTED
	if online and phase_count > 0:
		var state := clampi(int(entry.get("state", SignalPlan.State.RED)), 0, SIGNAL_STATE_LABELS.size() - 1)
		var index := clampi(int(entry.get("index", 0)), 0, phase_count - 1)
		var remaining := float(entry.get("remaining", 0.0))
		status_text = "相位 %d/%d · %s · 剩余 %.1f 秒" % [index + 1, phase_count, SIGNAL_STATE_LABELS[state], remaining]
		status_color = SIGNAL_STATE_COLORS[state]
	if row.title.text != title_text:
		row.title.text = title_text
	if row.status.text != status_text:
		row.status.text = status_text
	if row.status_color != status_color:
		row.status_color = status_color
		row.status.add_theme_color_override(&"font_color", status_color)
