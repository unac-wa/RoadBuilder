class_name HudElevationPanel
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_elevation_panel|extends=HudBlock|deps=block_base.gd,hud_style.gd,hud_chrome_style.gd,surface_bus.gd,drag_number.gd,elevation_preview.gd|callers=hud.gd,elevation_panel.tscn|risk=2
#@ai:tags=hud,elevation,curve,ramp,height,slope,preview,drag
# @AI:INVARIANT user edits leave through HudSurfaceBus; state pushes arrive as *_changed signals
# @AI:INVARIANT _is_syncing guards programmatic field writes: they never echo back to the bus
# @AI:INVARIANT line and curve tiles are local view state; auto smooth emits curve_reset_requested
# @AI:WHY code built layout: the scene carries only the margin + body, spacing mirrors the mockup
# @AI:CONSTRAINT never add the footer CTA here, the inspector card owns it

const ElevationPreview := preload("res://scripts/hud/inspector/elevation_preview.gd")

# @AI:VAR metrics: compact sizes keep the whole page inside one viewport
const PREVIEW_HEIGHT_PLAN := 132.0
const PREVIEW_HEIGHT_PROFILE := 114.0
const MODE_BUTTON_HEIGHT := 36.0
const FIELD_HEIGHT := 38.0
const MODE_ICON_SIZE := 18
const TITLE_FONT_SIZE := 16
const LABEL_FONT_SIZE := 14
const VALUE_FONT_SIZE := 15
const NOTE_FONT_SIZE := 13
const HINT_FONT_SIZE := 12
const HINT_TEXT := "画布: 拖动节点/弧线/路宽手柄直接调整\n纵向高程图: 上下拖动 A/B 点直接调整高程"

enum Mode { STRAIGHT, CURVE, AUTO }

# @AI:VAR mirrored state: metres, length <= 0 means the selection carries no edge
var _length_m := -1.0
var _height_a_m := 0.0
var _height_b_m := 0.0

# @AI:VAR local view state: selected line mode tile, changed by user presses only
var _mode := Mode.STRAIGHT

# @AI:VAR scene chrome: the scene provides the padded body column
@onready var _body: VBoxContainer = $Body

# @AI:VAR header readouts: plan length and profile slope, orange accent values
var _length_label: Label
var _slope_label: Label

# @AI:VAR previews: plan alignment plate and draggable longitudinal profile plate
var _plan_preview: ElevationPreview
var _profile_preview: ElevationPreview

# @AI:VAR mode tiles: index == Mode, exclusive pressed state
var _mode_buttons: Array[Button] = []

# @AI:VAR elevation fields: node heights and per-end transition lengths
var _height_a_field: DragNumber
var _height_b_field: DragNumber
var _ramp_a_field: DragNumber
var _ramp_b_field: DragNumber
var _clearance: DragNumber
var _station: DragNumber
var _pier_row: HBoxContainer
var _pier: OptionButton
var _bridge_note: Label
var _bridge_id := -1
var _stations := PackedFloat32Array()


# @AI:BLOCK tags=elevation,layout,build
# @AI:FN <=block_base.gd:attach ; assemble the page sections, wire the surface bus, seed readouts
func build() -> void:
	_build_plan_section()
	_build_profile_section()
	_build_fields_section()
	_build_bridge_section()
	_build_hint()
	HudSurfaceBus.elevation_changed.connect(_on_elevation)
	HudSurfaceBus.edge_metrics_changed.connect(_on_edge_metrics)
	HudSurfaceBus.curve_reset_enabled_changed.connect(_on_curve_reset_enabled)
	_refresh()


# @AI:BLOCK tags=elevation,preview,mode
# @AI:FN <=build ; plan title with edge length, alignment plate and the three mode tiles
func _build_plan_section() -> void:
	var header := _make_header("平面线形", "")
	_length_label = _make_value_label("-- m")
	header.add_child(_length_label)
	_body.add_child(header)
	_plan_preview = ElevationPreview.new()
	_plan_preview.mode = ElevationPreview.Mode.PLAN
	_plan_preview.custom_minimum_size = Vector2(0.0, PREVIEW_HEIGHT_PLAN)
	_plan_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_child(_plan_preview)
	_body.add_child(_build_mode_row())


# @AI:FN <=_build_plan_section ; straight and curve are local modes, auto smooth resets the curve
func _build_mode_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 7)
	var straight := _make_mode_button("直线", "minus", "直线连接两端节点")
	straight.button_pressed = true
	var curve := _make_mode_button("曲线", "curve", "拖动紫色手柄调整弧度")
	var auto := _make_mode_button("自动平滑", "", "平滑过渡并清除手动弧度")
	straight.toggled.connect(_on_mode_toggled.bind(Mode.STRAIGHT))
	curve.toggled.connect(_on_mode_toggled.bind(Mode.CURVE))
	auto.toggled.connect(_on_mode_toggled.bind(Mode.AUTO))
	_mode_buttons = [straight, curve, auto]
	for button in _mode_buttons:
		row.add_child(button)
	return row


# @AI:FN <=_build_mode_row ; one toggle tile, icon tinted by the style overrides
func _make_mode_button(text: String, icon_name: String, tip: String) -> Button:
	var button := Button.new()
	button.text = text
	button.tooltip_text = tip
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.custom_minimum_size = Vector2(0.0, MODE_BUTTON_HEIGHT)
	HudChromeStyle.style_toggle_tile(button, HudChromeStyle.RADIUS_TILE, 10.0, 8.0)
	button.add_theme_constant_override(&"h_separation", 6)
	if not icon_name.is_empty():
		# @AI:WHY white texture: style_toggle_tile tints the icon per state
		HudChromeStyle.set_button_icon(button, icon_name, MODE_ICON_SIZE, Color.WHITE)
	return button


# @AI:FN <=build ; profile title with the slope readout and the draggable longitudinal plate
func _build_profile_section() -> void:
	var header := _make_header("纵向高程", "坡度")
	_slope_label = _make_value_label("0.0%")
	header.add_child(_slope_label)
	_body.add_child(header)
	_profile_preview = ElevationPreview.new()
	_profile_preview.mode = ElevationPreview.Mode.PROFILE
	_profile_preview.custom_minimum_size = Vector2(0.0, PREVIEW_HEIGHT_PROFILE)
	_profile_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_profile_preview.height_previewed.connect(_on_height_previewed)
	_profile_preview.height_committed.connect(_on_height_committed)
	_body.add_child(_profile_preview)


# @AI:FN <=_build_plan_section, _build_profile_section ; bold title on the left, muted note on the right
func _make_header(title: String, note: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 8)
	var title_label := Label.new()
	title_label.text = title
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.45))
	title_label.add_theme_font_size_override(&"font_size", TITLE_FONT_SIZE)
	title_label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	row.add_child(title_label)
	if not note.is_empty():
		var note_label := Label.new()
		note_label.text = note
		note_label.add_theme_font_size_override(&"font_size", NOTE_FONT_SIZE)
		note_label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
		row.add_child(note_label)
	return row


# @AI:FN <=_build_plan_section, _build_profile_section ; orange accent readout of a header row
func _make_value_label(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.45))
	label.add_theme_font_size_override(&"font_size", VALUE_FONT_SIZE)
	label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ACCENT)
	return label


# @AI:BLOCK tags=elevation,fields,input
# @AI:FN <=build ; A/B node heights and per-end transition lengths, every input is a DragNumber
func _build_fields_section() -> void:
	var height_row := HBoxContainer.new()
	height_row.add_theme_constant_override(&"separation", 10)
	_body.add_child(height_row)
	_height_a_field = _make_number_field(height_row, "A 点高程", HudStyle.HEIGHT_MIN, HudStyle.HEIGHT_MAX, HudStyle.HEIGHT_STEP, "起点高程,相连道路共享")
	_height_a_field.value_changed.connect(_emit_pair.bind(false, HudSurfaceBus.node_height_changed))
	_height_b_field = _make_number_field(height_row, "B 点高程", HudStyle.HEIGHT_MIN, HudStyle.HEIGHT_MAX, HudStyle.HEIGHT_STEP, "终点高程,相连道路共享")
	_height_b_field.value_changed.connect(_emit_pair.bind(true, HudSurfaceBus.node_height_changed))
	var ramp_row := HBoxContainer.new()
	ramp_row.add_theme_constant_override(&"separation", 10)
	_body.add_child(ramp_row)
	_ramp_a_field = _make_number_field(ramp_row, "起点过渡段", HudStyle.RAMP_MIN, HudStyle.RAMP_MAX, HudStyle.RAMP_STEP, "起点竖曲线长度,0 = 自动")
	_ramp_a_field.value_changed.connect(_emit_pair.bind(false, HudSurfaceBus.vertical_curve_changed))
	_ramp_b_field = _make_number_field(ramp_row, "终点过渡段", HudStyle.RAMP_MIN, HudStyle.RAMP_MAX, HudStyle.RAMP_STEP, "终点竖曲线长度,0 = 自动")
	_ramp_b_field.value_changed.connect(_emit_pair.bind(true, HudSurfaceBus.vertical_curve_changed))


func _build_bridge_section() -> void:
	var settings := HBoxContainer.new()
	settings.add_theme_constant_override(&"separation", 10)
	_body.add_child(settings)
	_clearance = _make_number_field(settings, "全路网净空目标", 0.1, RoadGraph.HEIGHT_MAX, 0.1, "低于目标仍可建造")
	_clearance.value_changed.connect(HudSurfaceBus.clearance_edited.emit)
	_bridge_note = Label.new()
	_bridge_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_bridge_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_bridge_note.add_theme_font_size_override(&"font_size", NOTE_FONT_SIZE)
	settings.add_child(_bridge_note)
	_pier_row = HBoxContainer.new()
	_body.add_child(_pier_row)
	_pier_row.add_theme_constant_override(&"separation", 8)
	_pier_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_pier_row.hide()
	_pier = OptionButton.new()
	_pier_row.add_child(_pier)
	_pier.item_selected.connect(func(i: int) -> void: _station.set_value(_stations[i]))
	_station = _make_number_field(_pier_row, "距 A 端", 0.0, 100000.0, 0.5, "沿路段中心线调整墩位，按 A 至 B 排序")
	_station.value_changed.connect(func(value: float) -> void: HudSurfaceBus.pier_edited.emit(_pier.selected, value))
	var reset := Button.new()
	reset.text = "自动布墩"
	reset.pressed.connect(func() -> void: HudSurfaceBus.pier_edited.emit(-1, 0.0))
	_pier_row.add_child(reset)
	HudSurfaceBus.bridge_changed.connect(_on_bridge)


func _on_bridge(eid: int, target: float, stations: PackedFloat32Array, minimum: float, status: String) -> void:
	_clearance.set_value(target)
	var note := status
	if is_finite(minimum):
		note += "\n最小净空 %.2f m" % minimum
		if minimum < target:
			note += " · 差 %.2f m" % (target - minimum)
	_bridge_note.text = note.strip_edges()
	_bridge_note.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ACCENT if minimum < target or not status.is_empty() else HudChromeStyle.COLOR_TEXT)
	_pier_row.visible = not stations.is_empty()
	var index := maxi(0, _pier.selected) if _bridge_id == eid else 0
	_bridge_id = eid
	_stations = stations
	if stations.is_empty():
		return
	if _pier.item_count != stations.size():
		_pier.clear()
		for i in stations.size():
			_pier.add_item("桥墩 %d" % (i + 1))
	_pier.select(mini(index, stations.size() - 1))
	_station.set_value(stations[_pier.selected])


# @AI:FN <=_build_fields_section ; caption above a tile holding the field and its metre unit
func _make_number_field(parent: HBoxContainer, caption: String, min_value: float, max_value: float, step_value: float, tip: String) -> DragNumber:
	var column := VBoxContainer.new()
	column.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	column.add_theme_constant_override(&"separation", 5)
	parent.add_child(column)
	var label := Label.new()
	label.text = caption
	label.add_theme_font_size_override(&"font_size", LABEL_FONT_SIZE)
	label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	column.add_child(label)
	var tile := PanelContainer.new()
	tile.custom_minimum_size = Vector2(0.0, FIELD_HEIGHT)
	tile.add_theme_stylebox_override(&"panel", HudChromeStyle.tile_box(HudChromeStyle.RADIUS_TILE, 13.0, 0.0))
	column.add_child(tile)
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 6)
	tile.add_child(row)
	var field := DragNumber.new()
	HudStyle.bind_number_field(field, min_value, max_value, step_value, 0.0, 2)
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	field.tooltip_text = tip
	_style_bare_field(field)
	row.add_child(field)
	# @AI:WHY left align: the mockup prints the value left, the unit sits at the tile right
	field.alignment = HORIZONTAL_ALIGNMENT_LEFT
	var unit := Label.new()
	unit.text = "m"
	unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	unit.mouse_filter = Control.MOUSE_FILTER_IGNORE
	unit.add_theme_font_size_override(&"font_size", LABEL_FONT_SIZE)
	unit.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
	row.add_child(unit)
	return field


# @AI:FN <=_make_number_field ; strip the LineEdit skin, the surrounding tile draws the box
func _style_bare_field(field: DragNumber) -> void:
	field.add_theme_stylebox_override(&"normal", StyleBoxEmpty.new())
	field.add_theme_stylebox_override(&"read_only", StyleBoxEmpty.new())
	field.add_theme_stylebox_override(&"focus", HudChromeStyle.flat_box(Color(0.0, 0.0, 0.0, 0.0), HudChromeStyle.COLOR_ACCENT, HudChromeStyle.RADIUS_SMALL, 1, 0.0, 0.0))
	field.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	field.add_theme_color_override(&"font_uneditable_color", HudChromeStyle.COLOR_MUTED)
	field.add_theme_color_override(&"font_placeholder_color", HudChromeStyle.COLOR_DIM)
	field.add_theme_color_override(&"caret_color", HudChromeStyle.COLOR_ACCENT)
	field.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_BODY + 1)


# @AI:BLOCK tags=elevation,hint,legend
# @AI:FN <=build ; muted two-line hint replaces the old 2x2 handle legend
func _build_hint() -> void:
	var hint := Label.new()
	hint.text = HINT_TEXT
	# @AI:WHY explicit newlines: autowrap measures a huge min height before the column gets its width
	hint.mouse_filter = Control.MOUSE_FILTER_IGNORE
	hint.add_theme_font_size_override(&"font_size", HINT_FONT_SIZE)
	hint.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
	_body.add_child(hint)


# @AI:BLOCK tags=elevation,state,mirror
# @AI:FN <=build, _on_elevation, _on_edge_metrics ; push mirrored state into labels and previews
func _refresh() -> void:
	_length_label.text = ("%.2f m" % _length_m) if _length_m > 0.0 else "-- m"
	_slope_label.text = "%.1f%%" % _slope_percent()
	_plan_preview.set_length(_length_m)
	_profile_preview.set_profile(_height_a_m, _height_b_m, _slope_percent())


# @AI:FN <=_refresh, _profile_preview ; grade percent of the selected edge, 0 when length unknown
func _slope_percent() -> float:
	if _length_m <= 0.0:
		return 0.0
	return (_height_b_m - _height_a_m) / maxf(_length_m, 0.01) * 100.0


# @AI:FN <=HudSurfaceBus.elevation_changed ; mirror heights and transition lengths into fields
func _on_elevation(height_a: float, height_b: float, ramp_a: float, ramp_b: float) -> void:
	# @AI:WHY drag owns the heights: external pushes wait for the single commit emit
	if _profile_preview.is_dragging():
		return
	_height_a_m = height_a
	_height_b_m = height_b
	_is_syncing = true
	_height_a_field.set_value(height_a)
	_height_b_field.set_value(height_b)
	_ramp_a_field.set_value(ramp_a)
	_ramp_b_field.set_value(ramp_b)
	_is_syncing = false
	_refresh()


# @AI:FN <=elevation_preview.gd:height_previewed ; silent field mirror during a profile drag
func _on_height_previewed(at_b: bool, height_m: float) -> void:
	if at_b:
		_height_b_m = height_m
	else:
		_height_a_m = height_m
	_is_syncing = true
	var field := _height_b_field if at_b else _height_a_field
	field.set_value(height_m)
	_is_syncing = false
	_refresh()


# @AI:FN <=elevation_preview.gd:height_committed ; one bus emit on release keeps a single undo step
func _on_height_committed(at_b: bool, height_m: float) -> void:
	_on_height_previewed(at_b, height_m)
	_emit_pair(height_m, at_b, HudSurfaceBus.node_height_changed)


# @AI:FN <=HudSurfaceBus.edge_metrics_changed ; selected edge length drives the plan readout and grade
func _on_edge_metrics(length: float) -> void:
	_length_m = length
	_refresh()


# @AI:FN <=HudSurfaceBus.curve_reset_enabled_changed ; auto smooth doubles as the old reset button
func _on_curve_reset_enabled(on: bool) -> void:
	_mode_buttons[Mode.AUTO].disabled = not on


# @AI:FN <=mode tiles toggled ; exclusive local selection, auto smooth requests the curve reset
func _on_mode_toggled(on: bool, index: int) -> void:
	if not on:
		# @AI:WHY re-press: clicking the active tile must keep it selected
		_mode_buttons[index].set_pressed_no_signal(index == _mode)
		return
	_mode = index
	for tile_index in _mode_buttons.size():
		_mode_buttons[tile_index].set_pressed_no_signal(tile_index == index)
	if index == Mode.AUTO:
		HudSurfaceBus.curve_reset_requested.emit()
