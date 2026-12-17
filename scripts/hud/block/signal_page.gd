class_name HudSignalPage
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,signal_bus.gd,signal_plan.gd,signal_phase_row.gd,signal_monitor_row.gd|callers=hud.gd|risk=3
#@ai:tags=hud,signal,traffic.light,phase,timing,monitor,mode.tab,clipboard,row.scene
# @AI:INVARIANT the page never writes the graph: a save leaves through signal_phase_saved only
# @AI:INVARIANT phase row index == timings index, lamp fields map (green, yellow, all_red) -> (x, y, z)
# @AI:INVARIANT static chrome lives in signal_page.tscn, phase and monitor rows in the two row scenes
# @AI:BUS emit=HudSignalBus.signal_phase_saved
# @AI:BUS listen=HudSignalBus.signal_plan_changed,HudSignalBus.signal_monitor_changed
# @AI:WHY the whole 红绿灯 tab is one collapsible section: config and monitor are two views of it

# @AI:VAR row templates: one instantiated row per phase, one per configured signal node
const SIGNAL_PHASE_ROW_SCENE := preload("res://scenes/hud/rows/signal_phase_row.tscn")
const SIGNAL_MONITOR_ROW_SCENE := preload("res://scenes/hud/rows/signal_monitor_row.tscn")

# @AI:VAR lamp tables: index == SignalPlan.State, labels and colours follow that order
const SIGNAL_STATE_LABELS: PackedStringArray = ["绿灯", "黄灯", "红灯"]
const SIGNAL_STATE_COLORS: Array[Color] = [Color(0.30, 0.85, 0.40), Color(1.0, 0.80, 0.16), Color(1.0, 0.32, 0.28)]

# @AI:VAR hints and mode ids: the two toggle buttons of the body swap the two views
const SIGNAL_CONFIG_HINT := "逐相位配置红灯(全红窗口)/黄灯/绿灯时长(0~600秒),单相位保存,支持复制粘贴"
const SIGNAL_EMPTY_HINT := "选择度数不小于 3 的路口后可配置信号机"
const SIGNAL_MODE_CONFIG := 0
const SIGNAL_MODE_MONITOR := 1

# @AI:VAR scene chrome: section, collapsible body and fold arrow come from signal_page.tscn
@onready var _section: VBoxContainer = %Section
@onready var _header: HBoxContainer = %Header
@onready var _body: VBoxContainer = %Body
@onready var _arrow: CollapseArrow = %SignalArrow

# @AI:VAR mode tabs: two exclusive toggle buttons, one view each
@onready var _mode_config: Button = %ModeConfig
@onready var _mode_monitor: Button = %ModeMonitor

# @AI:VAR config view: hint, cycle summary, phase rows and the two message lines
@onready var _config_box: VBoxContainer = %ConfigBox
@onready var _hint: Label = %Hint
@onready var _cycle_label: Label = %CycleLabel
@onready var _phase_box: VBoxContainer = %PhaseBox
@onready var _error_label: Label = %ErrorLabel
@onready var _status_label: Label = %StatusLabel

# @AI:VAR monitor view: reused rows plus the empty placeholder
@onready var _monitor_box: VBoxContainer = %MonitorBox
@onready var _monitor_list: VBoxContainer = %MonitorList
@onready var _monitor_placeholder: Label = %MonitorPlaceholder

# @AI:VAR phase rows: regenerated only when the phase count changes, keyed by phase index
var _phase_rows: Dictionary[int, SignalPhaseRowItem] = {}
var _node := -1

# @AI:VAR monitor rows: node id -> reused row, a refresh only adds and removes differences
var _monitor_rows: Dictionary[int, SignalMonitorRowItem] = {}

# @AI:VAR clipboard: x = red, y = green, z = yellow, x < 0 means empty
var _clipboard := Vector3(-1.0, -1.0, -1.0)


# @AI:BLOCK tags=build,section,mode.tab
# @AI:FN <=hud.gd:_attach_blocks ; adopt the scene section, wire the mode tabs, then listen to the two buses
func build() -> void:
	HudStyle.adopt_collapsible(_header, _body, _arrow, true)
	_mode_config.toggled.connect(_on_mode_toggled.bind(SIGNAL_MODE_CONFIG))
	_mode_monitor.toggled.connect(_on_mode_toggled.bind(SIGNAL_MODE_MONITOR))
	HudSignalBus.signal_plan_changed.connect(_on_plan_changed)
	HudSignalBus.signal_monitor_changed.connect(_on_monitor_changed)


# @AI:FN <=mode tab buttons ; config and monitor are exclusive views
func _on_mode_toggled(on: bool, mode: int) -> void:
	if not on:
		return
	_config_box.visible = mode == SIGNAL_MODE_CONFIG
	_monitor_box.visible = mode == SIGNAL_MODE_MONITOR


# @AI:BLOCK tags=signal,phase,timing
# @AI:FN <=HudSignalBus.signal_plan_changed ; refill the phase rows, rebuild only when the count changed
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
		var row: SignalPhaseRowItem = _phase_rows.get(i)
		var timing := timings[i]
		# @AI:WHY 打包行顺序是 (green, yellow, all_red): 红灯字段对应 all_red, 不能按 UI 列序直取
		row.red.set_value(timing.z, false)
		row.yellow.set_value(timing.y, false)
		row.green.set_value(timing.x, false)
	_hint.text = SIGNAL_CONFIG_HINT
	_update_cycle_label(timings.size(), timings)
	_is_syncing = false


# @AI:FN <=_on_plan_changed ; one row scene instance, the title and the six handlers are bound here
func _make_phase_row(index: int) -> SignalPhaseRowItem:
	var row: SignalPhaseRowItem = SIGNAL_PHASE_ROW_SCENE.instantiate()
	_phase_box.add_child(row)
	row.title.text = "相位 %d" % (index + 1)
	# @AI:WHY validator per field: a rejected commit names its own lamp, nothing is written or clamped
	row.red.validator = Callable(self, "_valid_signal_time")
	row.yellow.validator = Callable(self, "_valid_signal_time")
	row.green.validator = Callable(self, "_valid_signal_time")
	row.red.input_rejected.connect(_on_time_rejected.bind("红灯"))
	row.yellow.input_rejected.connect(_on_time_rejected.bind("黄灯"))
	row.green.input_rejected.connect(_on_time_rejected.bind("绿灯"))
	row.copy.pressed.connect(_on_copy_pressed.bind(index))
	row.paste.pressed.connect(_on_paste_pressed.bind(index))
	row.save.pressed.connect(_on_phase_save.bind(index))
	return row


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
	var row: SignalPhaseRowItem = _phase_rows.get(phase_index)
	if row == null:
		return
	_clipboard = Vector3(row.red.get_value(), row.green.get_value(), row.yellow.get_value())
	_status_label.text = "已复制相位 %d 时长" % (phase_index + 1)


# @AI:FN <=粘 button ; writes the three fields only, a 存 press is still required
func _on_paste_pressed(phase_index: int) -> void:
	var row: SignalPhaseRowItem = _phase_rows.get(phase_index)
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
	var row: SignalPhaseRowItem = _phase_rows.get(phase_index)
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
	HudSignalBus.signal_phase_saved.emit(_node, phase_index, green, yellow, red)


# @AI:FN <=DragNumber.input_rejected ; per-field wording, nothing is written or clamped
func _on_time_rejected(_value: float, label_name: String) -> void:
	_error_label.text = "%s时长需在 0~600 秒之间" % label_name


# @AI:FN <=_make_phase_row validator, _on_phase_save ; shared timing window
func _valid_signal_time(value: float) -> bool:
	return value >= SignalPlan.MIN_TIMING and value <= SignalPlan.MAX_TIMING


# @AI:BLOCK tags=signal,monitor
# @AI:FN <=HudSignalBus.signal_monitor_changed ; reuse one row per node id, only the difference is touched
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
		var row: SignalMonitorRowItem = _monitor_rows.get(node)
		if row == null:
			row = _make_monitor_row(node)
			_monitor_rows[node] = row
		_fill_monitor_row(row, data)
	var stale: Array[int] = []
	for row_id in _monitor_rows:
		if not seen.has(row_id):
			stale.append(row_id)
	for row_id in stale:
		var row: SignalMonitorRowItem = _monitor_rows.get(row_id)
		_monitor_rows.erase(row_id)
		if row != null and is_instance_valid(row.title):
			row.queue_free()
	_monitor_placeholder.visible = _monitor_rows.is_empty()


# @AI:FN <=_on_monitor_changed ; title + lamp text, the whole row turns muted when offline
# @AI:WHY cache text + colour per row: an unchanged write still reshapes and queues a redraw
func _fill_monitor_row(row: SignalMonitorRowItem, entry: Dictionary) -> void:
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
		row.title.add_theme_color_override(&"font_color", title_color)
	if row.status_color != status_color:
		row.status_color = status_color
		row.status.add_theme_color_override(&"font_color", status_color)


# @AI:FN <=_on_monitor_changed ; one row scene instance: node title on the left, lamp state on the right
func _make_monitor_row(node_id: int) -> SignalMonitorRowItem:
	var row: SignalMonitorRowItem = SIGNAL_MONITOR_ROW_SCENE.instantiate()
	_monitor_list.add_child(row)
	row.title.text = "路口 #%d" % node_id
	return row
