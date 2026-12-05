class_name HudSignalPage
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,signal_bus.gd,signal_plan.gd|callers=hud.gd|risk=3
#@ai:tags=hud,signal,traffic.light,phase,timing,monitor,mode.tab,clipboard
# @AI:INVARIANT the page never writes the graph: a save leaves through signal_phase_saved only
# @AI:INVARIANT phase row index == timings index, lamp fields map (green, yellow, all_red) -> (x, y, z)
# @AI:BUS emit=signal_bus.signal_phase_saved
# @AI:BUS listen=signal_bus.signal_plan_changed,signal_bus.signal_monitor_changed
# @AI:WHY the whole 红绿灯 tab is one collapsible section: config and monitor are two views of it

# @AI:SCHEMA SignalPhaseRow: row ; red ; yellow ; green
# @AI:WHY nested typed record instead of a string-keyed Dictionary: field names stay checked
class SignalPhaseRow extends RefCounted:
	var row: HBoxContainer
	var red: DragNumber
	var yellow: DragNumber
	var green: DragNumber

	# @AI:FN <=_make_phase_row ; one record per phase row
	func _init(bound_row: HBoxContainer, bound_red: DragNumber, bound_yellow: DragNumber, bound_green: DragNumber) -> void:
		row = bound_row
		red = bound_red
		yellow = bound_yellow
		green = bound_green


# @AI:SCHEMA SignalMonitorRow: title ; status ; cached colours
class SignalMonitorRow extends RefCounted:
	var title: Label
	var status: Label

	# @AI:VAR applied colour cache: a same-colour override still reshapes and redraws the label
	var title_color := Color(-1.0, -1.0, -1.0, -1.0)
	var status_color := Color(-1.0, -1.0, -1.0, -1.0)

	# @AI:FN <=_make_monitor_row ; one record per configured signal node
	func _init(bound_title: Label, bound_status: Label) -> void:
		title = bound_title
		status = bound_status


# @AI:VAR signal panel: mode tabs, lamp labels and colours follow SignalPlan.State order
const SIGNAL_MODE_LABELS: PackedStringArray = ["参数配置", "实时监控"]
const SIGNAL_STATE_LABELS: PackedStringArray = ["绿灯", "黄灯", "红灯"]
const SIGNAL_STATE_COLORS: Array[Color] = [Color(0.30, 0.85, 0.40), Color(1.0, 0.80, 0.16), Color(1.0, 0.32, 0.28)]
const SIGNAL_FIELD_WIDTH := 52.0
const SIGNAL_BUTTON_WIDTH := 26.0
const SIGNAL_CONFIG_HINT := "逐相位配置红灯(全红窗口)/黄灯/绿灯时长(0~600秒),单相位保存,支持复制粘贴"
const SIGNAL_EMPTY_HINT := "选择度数不小于 3 的路口后可配置信号机"
const SIGNAL_MODE_CONFIG := 0
const SIGNAL_MODE_MONITOR := 1

# @AI:VAR section body: the whole 红绿灯 card section lives here
var _section: VBoxContainer

# @AI:VAR config and monitor boxes: one visible at a time, swapped by the mode tabs
var _config_box: VBoxContainer
var _monitor_box: VBoxContainer

# @AI:VAR phase rows: regenerated only when the phase count changes, keyed by phase index
var _phase_box: VBoxContainer
var _phase_rows: Dictionary[int, SignalPhaseRow] = {}
var _node := -1
var _hint: Label
var _cycle_label: Label
var _error_label: Label
var _status_label: Label

# @AI:VAR monitor rows: node id -> reused row, a refresh only adds and removes differences
var _monitor_list: VBoxContainer
var _monitor_rows: Dictionary[int, SignalMonitorRow] = {}
var _monitor_placeholder: Label

# @AI:VAR clipboard: x = red, y = green, z = yellow, x < 0 means empty
var _clipboard := Vector3(-1.0, -1.0, -1.0)


# @AI:BLOCK tags=build,section,mode.tab
# @AI:FN <=hud.gd:_attach_blocks ; phase timing editor + live monitor of every configured node
func build() -> void:
	_section = VBoxContainer.new()
	_section.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	add_child(_section)
	var body := HudStyle.collapsible_section(_section, "红绿灯")
	# @AI:VAR mode tabs: two exclusive toggle buttons, one view each
	var modes := HBoxContainer.new()
	modes.add_theme_constant_override("separation", HudStyle.TAB_SEPARATION)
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
		mode_button.custom_minimum_size = Vector2(0.0, HudStyle.TAB_HEIGHT)
		mode_button.add_theme_font_size_override("font_size", HudStyle.FONT_SMALL)
		modes.add_child(mode_button)
		mode_button.toggled.connect(_on_mode_toggled.bind(i))
		if i == SIGNAL_MODE_CONFIG:
			mode_button.set_pressed_no_signal(true)
	_config_box = VBoxContainer.new()
	_config_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	body.add_child(_config_box)
	_hint = HudUiFactory.label(SIGNAL_CONFIG_HINT, HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_config_box.add_child(_hint)
	_cycle_label = HudUiFactory.label("周期 0.0 s / 0 个相位", HudStyle.FONT_ROW, HudStyle.COLOR_ROW_LABEL)
	_config_box.add_child(_cycle_label)
	_phase_box = VBoxContainer.new()
	_phase_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_config_box.add_child(_phase_box)
	_error_label = HudUiFactory.label("", HudStyle.FONT_SMALL, HudStyle.COLOR_TOTAL_WARN)
	_error_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_config_box.add_child(_error_label)
	_status_label = HudUiFactory.label("", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_config_box.add_child(_status_label)
	_monitor_box = VBoxContainer.new()
	_monitor_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_monitor_box.visible = false
	body.add_child(_monitor_box)
	var monitor_hint := HudUiFactory.label("实时显示全部已配置路口的信号机状态", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	monitor_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_monitor_box.add_child(monitor_hint)
	_monitor_list = VBoxContainer.new()
	_monitor_list.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	_monitor_box.add_child(_monitor_list)
	_monitor_placeholder = HudUiFactory.label("暂无已配置信号机的路口", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	_monitor_box.add_child(_monitor_placeholder)
	hud.signal_bus.signal_plan_changed.connect(_on_plan_changed)
	hud.signal_bus.signal_monitor_changed.connect(_on_monitor_changed)


# @AI:FN <=mode tab buttons ; config and monitor are exclusive views
func _on_mode_toggled(on: bool, mode: int) -> void:
	if not on:
		return
	_config_box.visible = mode == SIGNAL_MODE_CONFIG
	_monitor_box.visible = mode == SIGNAL_MODE_MONITOR


# @AI:BLOCK tags=signal,phase,timing
# @AI:FN <=signal_bus.signal_plan_changed ; refill the phase rows, rebuild only when the count changed
# @AI:INVARIANT no graph write here: the only exit is signal_phase_saved from a 存 press
func _on_plan_changed(node_id: int, timings: PackedVector3Array) -> void:
	_is_syncing = true
	if node_id < 0 or timings.is_empty():
		_node = -1
		_clear_phase_rows()
		_hint.text = SIGNAL_EMPTY_HINT
		_error_label.text = ""
		_status_label.text = ""
		_update_cycle_label(0, PackedVector3Array())
		_is_syncing = false
		return
	_node = node_id
	if _phase_rows.size() != timings.size():
		_clear_phase_rows()
		for i in timings.size():
			_phase_rows[i] = _make_phase_row(i)
	for i in timings.size():
		var row: SignalPhaseRow = _phase_rows.get(i)
		var timing := timings[i]
		# @AI:WHY 打包行顺序是 (green, yellow, all_red): 红灯字段对应 all_red, 不能按 UI 列序直取
		row.red.set_value(timing.z, false)
		row.yellow.set_value(timing.y, false)
		row.green.set_value(timing.x, false)
	_hint.text = SIGNAL_CONFIG_HINT
	_update_cycle_label(timings.size(), timings)
	_is_syncing = false


# @AI:FN <=_on_plan_changed ; 相位 n + red/yellow/green fields + 复/粘/存 buttons
func _make_phase_row(index: int) -> SignalPhaseRow:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", HudStyle.LANE_BUTTON_SEPARATION)
	_phase_box.add_child(row)
	var title := HudUiFactory.label("相位 %d" % (index + 1), HudStyle.FONT_SMALL, HudStyle.COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	var red := _make_field(row, "红灯时长(s) 0~600 · 本相位全红窗口", "红灯")
	var yellow := _make_field(row, "黄灯时长(s) 0~600", "黄灯")
	var green := _make_field(row, "绿灯时长(s) 0~600", "绿灯")
	_small_button(row, "复", "复制本相位时长", _on_copy_pressed.bind(index))
	_small_button(row, "粘", "粘贴到本相位(需再保存)", _on_paste_pressed.bind(index))
	_small_button(row, "存", "保存本相位时长", _on_phase_save.bind(index))
	return SignalPhaseRow.new(row, red, yellow, green)


# @AI:FN <=_make_phase_row ; narrow field, a rejected commit names its own lamp
func _make_field(parent: HBoxContainer, tip: String, label_name: String) -> DragNumber:
	var field := HudStyle.make_number_field(
		SignalPlan.MIN_TIMING, SignalPlan.MAX_TIMING, 1.0, SignalPlan.MIN_TIMING, 1)
	field.custom_minimum_size = Vector2(SIGNAL_FIELD_WIDTH, HudStyle.CONTROL_HEIGHT - 8.0)
	field.tooltip_text = tip
	field.validator = Callable(self, "_valid_signal_time")
	field.input_rejected.connect(_on_time_rejected.bind(label_name))
	parent.add_child(field)
	return field


# @AI:FN <=_make_phase_row ; compact 26 px ghost button, handler already bound
func _small_button(parent: HBoxContainer, text: String, tip: String, handler: Callable) -> void:
	var button := Button.new()
	button.text = text
	button.theme_type_variation = &"GhostButton"
	button.focus_mode = Control.FOCUS_NONE
	button.tooltip_text = tip
	button.add_theme_font_size_override("font_size", HudStyle.FONT_SMALL)
	button.custom_minimum_size = Vector2(SIGNAL_BUTTON_WIDTH, 0.0)
	parent.add_child(button)
	button.pressed.connect(handler)


# @AI:FN <=_on_plan_changed ; cycle = sum of red + yellow + green over every phase
func _update_cycle_label(count: int, timings: PackedVector3Array) -> void:
	var total := 0.0
	for i in count:
		var timing := timings[i]
		total += timing.x + timing.y + timing.z
	_cycle_label.text = "周期 %.1f s / %d 个相位" % [total, count]


# @AI:FN <=_on_plan_changed ; frees every phase row
func _clear_phase_rows() -> void:
	HudUiFactory.free_children(_phase_box)
	_phase_rows.clear()


# @AI:BLOCK tags=phase.clipboard
# @AI:FN <=复 button ; UI only, clipboard = Vector3(red, green, yellow)
func _on_copy_pressed(phase_index: int) -> void:
	var row: SignalPhaseRow = _phase_rows.get(phase_index)
	if row == null:
		return
	_clipboard = Vector3(row.red.get_value(), row.green.get_value(), row.yellow.get_value())
	_status_label.text = "已复制相位 %d 时长" % (phase_index + 1)


# @AI:FN <=粘 button ; writes the three fields only, a 存 press is still required
func _on_paste_pressed(phase_index: int) -> void:
	var row: SignalPhaseRow = _phase_rows.get(phase_index)
	if row == null:
		return
	if _clipboard.x < 0.0:
		_error_label.text = "剪贴板为空,请先复制一个相位"
		return
	_is_syncing = true
	row.red.set_value(_clipboard.x, false)
	row.yellow.set_value(_clipboard.z, false)
	row.green.set_value(_clipboard.y, false)
	_is_syncing = false
	_error_label.text = ""
	_status_label.text = "已粘贴,点击'存'保存"


# @AI:FN <=存 button ; range guard here, the graph write happens in main.gd
func _on_phase_save(phase_index: int) -> void:
	var row: SignalPhaseRow = _phase_rows.get(phase_index)
	if row == null:
		return
	var red := row.red.get_value()
	var yellow := row.yellow.get_value()
	var green := row.green.get_value()
	if not (_valid_signal_time(red) and _valid_signal_time(yellow) and _valid_signal_time(green)):
		_error_label.text = "红灯/黄灯/绿灯时长需在 0~600 秒之间"
		return
	if _is_syncing or _node < 0:
		return
	_error_label.text = ""
	_status_label.text = ""
	hud.signal_bus.signal_phase_saved.emit(_node, phase_index, green, yellow, red)


# @AI:FN <=DragNumber.input_rejected ; per-field wording, nothing is written or clamped
func _on_time_rejected(_value: float, label_name: String) -> void:
	_error_label.text = "%s时长需在 0~600 秒之间" % label_name


# @AI:FN <=_make_field validator, _on_phase_save ; shared timing window
func _valid_signal_time(value: float) -> bool:
	return value >= SignalPlan.MIN_TIMING and value <= SignalPlan.MAX_TIMING


# @AI:BLOCK tags=signal,monitor
# @AI:FN <=signal_bus.signal_monitor_changed ; reuse one row per node id, only the difference is touched
func _on_monitor_changed(rows: Array) -> void:
	# @AI:WHY hidden monitor: the 4 Hz refresh must not reshape labels nobody sees
	if not _monitor_box.is_visible_in_tree():
		return
	var seen: Dictionary[int, bool] = {}
	for entry in rows:
		var data := entry as Dictionary
		var node := int(data.get("node", -1))
		if node < 0 or seen.has(node):
			continue
		seen[node] = true
		var row: SignalMonitorRow = _monitor_rows.get(node)
		if row == null:
			row = _make_monitor_row(node)
			_monitor_rows[node] = row
		_fill_monitor_row(row, data)
	var stale: Array[int] = []
	for row_id in _monitor_rows:
		if not seen.has(row_id):
			stale.append(row_id)
	for row_id in stale:
		var row: SignalMonitorRow = _monitor_rows.get(row_id)
		_monitor_rows.erase(row_id)
		if row != null and is_instance_valid(row.title):
			row.title.get_parent().queue_free()
	_monitor_placeholder.visible = _monitor_rows.is_empty()


# @AI:FN <=_on_monitor_changed ; title + lamp text, the whole row turns muted when offline
# @AI:WHY cache text + colour per row: an unchanged write still reshapes and queues a redraw
func _fill_monitor_row(row: SignalMonitorRow, entry: Dictionary) -> void:
	var node := int(entry.get("node", -1))
	var online := bool(entry.get("online", false))
	var phase_count := int(entry.get("phase_count", 0))
	var title_text := "路口 #%d · %s" % [node, "在线" if online else "离线"]
	var title_color := HudStyle.COLOR_ROW_LABEL
	var status_text := "未配置信号机 / 已停止"
	var status_color := HudStyle.COLOR_MUTED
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


# @AI:FN <=_on_monitor_changed ; one row: node title on the left, lamp state on the right
func _make_monitor_row(node_id: int) -> SignalMonitorRow:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", HudStyle.LANE_BUTTON_SEPARATION)
	_monitor_list.add_child(row)
	var title := HudUiFactory.label("路口 #%d" % node_id, HudStyle.FONT_SMALL, HudStyle.COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	var status := HudUiFactory.label("", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	status.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	status.clip_text = true
	row.add_child(status)
	return SignalMonitorRow.new(title, status)
