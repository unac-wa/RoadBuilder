class_name HudLanePage
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_lane_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,lane_bus.gd,surface_bus.gd,lane.gd,lane_group.gd,bike_lane_calculator.gd|callers=hud.gd,main_ui.gd|risk=3
#@ai:tags=hud,lane,row.pool,bike,width,speed,arrow,setback,insert,reverse,total
# @AI:INVARIANT _lanes is a UI-owned mirror: the graph stays authoritative until the user edits
# @AI:INVARIANT lane row index == _lanes index; dropdown index == Lane.Kind / Lane.Arrow id
# @AI:INVARIANT every widget is created in build(), handlers never look nodes up again
# @AI:WHY one block: bike strips, per-lane rows and the insert bar all read the same mirror

# @AI:VAR lane mirror of the selected edge, owned copy so UI edits stay local until emitted
var _lanes: Array[Lane] = []
var _lane_speeds: PackedInt32Array = []
var _selected_lane := -1
var _road_width := RoadEdge.DEFAULT_WIDTH
var _lane_offset := 0.0
var _lane_width_locked := false

# @AI:VAR pooled lane rows: set_lanes runs on every refresh, a rebuild may only add or hide rows
var _lane_row_pool: Array[HBoxContainer] = []
var _lane_buttons: Array[Button] = []
var _lane_row_arrow_buttons: Array[OptionButton] = []
var _lane_row_remove_buttons: Array[Button] = []
var _lane_button_group := ButtonGroup.new()
var _hover_lane := -1

# @AI:VAR fixed top row: lane total in the header, derived bike strip width per side
var _lane_total: Label
var _bike_left_label: Label
var _bike_right_label: Label

# @AI:VAR bike stop-line retreat per side: only editable when that strip exists
var _bike_setback_left: DragNumber
var _bike_setback_right: DragNumber
var _bike_setback_l := 0.0
var _bike_setback_r := 0.0

# @AI:VAR lane list: scroll box of pooled rows, empty hint while no edge is selected
var _lane_hint: Label
var _lane_scroll: ScrollContainer
var _lane_buttons_box: VBoxContainer

# @AI:VAR per-lane property rows: direction | width | kind | speed, setback and arrow
var _lane_props: VBoxContainer
var _lane_dir: OptionButton
var _lane_width: DragNumber
var _lane_kind: OptionButton
var _lane_speed: DragNumber
var _lane_setback: DragNumber
var _lane_arrow: OptionButton
var _lane_arrow_size: OptionButton
# @AI:VAR speed lock: pressed = whole group unified (default), released = single lane
var _lane_speed_single_button: LockButton
var _lane_speed_single := false

# @AI:VAR add / reverse buttons and the insert position toggle group, default 下方
var _lane_add: Button
var _lane_add_median: Button
var _lane_reverse: Button
var _lane_insert_buttons: Array[Button] = []
var _lane_insert_pos := RoadHUD.InsertPos.BELOW


# @AI:BLOCK tags=hud.lane,build
# @AI:FN <=block_base.gd:attach ; build every widget into this VBox, then wire the two buses
func build() -> void:
	_lane_total = HudUiFactory.label("", HudStyle.FONT_SECTION, HudStyle.COLOR_TOTAL)
	var lane_body := HudStyle.collapsible_section(self, "车道设置", _lane_total)
	_build_bike_block(lane_body)
	_build_lane_list(lane_body)
	_build_lane_props(lane_body)
	_rebuild_lane_buttons()
	_refresh_lane_controls()
	hud.lane_bus.lanes_changed.connect(_on_lanes_changed)
	hud.lane_bus.lanes_cleared.connect(_on_lanes_cleared)
	hud.lane_bus.bike_setbacks_changed.connect(_on_bike_setbacks_changed)
	hud.surface_bus.road_width_state_changed.connect(_on_road_width_state)
	hud.surface_bus.lane_width_lock_changed.connect(_on_width_lock_changed)
	hud.surface_bus.lane_offset_changed.connect(_on_lane_offset_changed)
	hud.surface_bus.lane_offset_state_changed.connect(_on_lane_offset_changed)


# @AI:FN <=build ; derived bike strip row + the per-side stop line retreat fields
func _build_bike_block(lane_body: VBoxContainer) -> void:
	var bike_row := HBoxContainer.new()
	bike_row.add_theme_constant_override("separation", HudStyle.LANE_FIELD_SEPARATION)
	lane_body.add_child(bike_row)
	bike_row.add_child(HudUiFactory.label("非机动车道", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	_bike_left_label = HudUiFactory.label("", HudStyle.FONT_SMALL, HudStyle.COLOR_ROW_LABEL)
	_bike_left_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bike_row.add_child(_bike_left_label)
	_bike_right_label = HudUiFactory.label("", HudStyle.FONT_SMALL, HudStyle.COLOR_ROW_LABEL)
	_bike_right_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bike_row.add_child(_bike_right_label)
	var bike_setback_row := HBoxContainer.new()
	bike_setback_row.add_theme_constant_override("separation", HudStyle.LANE_FIELD_SEPARATION)
	lane_body.add_child(bike_setback_row)
	var bike_setback_title := HudUiFactory.label("非机动车道退缩", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	bike_setback_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bike_setback_row.add_child(bike_setback_title)
	_bike_setback_left = HudStyle.make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_bike_setback_left.custom_minimum_size = Vector2(HudStyle.LANE_SPEED_WIDTH, 0.0)
	_bike_setback_left.tooltip_text = "左侧非机动车道停止线后退距离(0 = 不退缩)"
	bike_setback_row.add_child(HudUiFactory.label("左", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	bike_setback_row.add_child(_bike_setback_left)
	_bike_setback_left.value_changed.connect(_on_bike_setback_changed.bind(true))
	bike_setback_row.add_child(HudUiFactory.label("m", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	_bike_setback_right = HudStyle.make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_bike_setback_right.custom_minimum_size = Vector2(HudStyle.LANE_SPEED_WIDTH, 0.0)
	_bike_setback_right.tooltip_text = "右侧非机动车道停止线后退距离(0 = 不退缩)"
	bike_setback_row.add_child(HudUiFactory.label("右", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	bike_setback_row.add_child(_bike_setback_right)
	_bike_setback_right.value_changed.connect(_on_bike_setback_changed.bind(false))
	bike_setback_row.add_child(HudUiFactory.label("m", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	_refresh_bike_row()


# @AI:FN <=build ; empty hint + scroll box that owns the pooled lane rows
func _build_lane_list(lane_body: VBoxContainer) -> void:
	_lane_hint = HudUiFactory.label("选择一条路段以编辑车道", HudStyle.FONT_SECTION, HudStyle.COLOR_MUTED)
	lane_body.add_child(_lane_hint)
	var lane_scroll := ScrollContainer.new()
	lane_scroll.custom_minimum_size = Vector2(0.0, HudStyle.LANE_SCROLL_HEIGHT)
	lane_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lane_body.add_child(lane_scroll)
	_lane_scroll = lane_scroll
	_lane_buttons_box = VBoxContainer.new()
	_lane_buttons_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lane_buttons_box.add_theme_constant_override("separation", HudStyle.LANE_BUTTON_SEPARATION)
	lane_scroll.add_child(_lane_buttons_box)


# @AI:FN <=build ; selected lane fields, reverse mirror and the add / insert bar
func _build_lane_props(lane_body: VBoxContainer) -> void:
	var lane_props := VBoxContainer.new()
	lane_props.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	lane_body.add_child(lane_props)
	_lane_props = lane_props
	var lane_row := HBoxContainer.new()
	lane_row.add_theme_constant_override("separation", HudStyle.LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_row)
	_lane_dir = OptionButton.new()
	_lane_dir.add_item("正向")
	_lane_dir.add_item("反向")
	_lane_dir.custom_minimum_size = Vector2(HudStyle.LANE_DIRECTION_WIDTH, 0.0)
	lane_row.add_child(_lane_dir)
	_lane_width = DragNumber.new()
	_lane_width.min_value = HudStyle.LANE_WIDTH_MIN
	_lane_width.max_value = HudStyle.LANE_WIDTH_MAX
	_lane_width.step = HudStyle.LANE_WIDTH_STEP
	_lane_width.decimals = 2
	_lane_width.custom_minimum_size = Vector2(HudStyle.LANE_WIDTH_FIELD_WIDTH, 0.0)
	lane_row.add_child(_lane_width)
	var lane_width_unit := HudUiFactory.label("m", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	lane_width_unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_row.add_child(lane_width_unit)
	_lane_width.set_value(Lane.DEFAULT_WIDTH)
	_lane_kind = OptionButton.new()
	# @AI:INVARIANT option order == Lane.Kind order: index is the stored kind
	for kind in Lane.KIND_COUNT:
		_lane_kind.add_item(Lane.kind_label(kind))
	_lane_kind.custom_minimum_size = Vector2(HudStyle.LANE_KIND_WIDTH, 0.0)
	# @AI:WHY clip: the speed row shares this line, so the kind label must fit a narrow box
	_lane_kind.fit_to_longest_item = false
	_lane_kind.clip_text = true
	lane_row.add_child(_lane_kind)
	# @AI:VAR speed shares the direction row: field, unit, then the per-lane lock
	_lane_speed = HudStyle.make_number_field(0.0, float(LaneGroup.MAX_SPEED_LIMIT), 5.0, 0.0, 0)
	_lane_speed.custom_minimum_size = Vector2(HudStyle.LANE_SPEED_WIDTH, 0.0)
	lane_row.add_child(_lane_speed)
	lane_row.add_child(HudUiFactory.label("km/h", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	_lane_speed_single_button = LockButton.new()
	_lane_speed_single_button.button_size = Vector2(HudStyle.LANE_SPEED_MODE_WIDTH, HudStyle.LANE_SPEED_MODE_WIDTH)
	_lane_speed_single_button.color = HudStyle.COLOR_LOCK
	_lane_speed_single_button.accent = HudStyle.COLOR_LOCK_ACTIVE
	_lane_speed_single_button.tooltip_text = "按下整组统一限速\n弹起逐条车道设置; 0 = 不限"
	lane_row.add_child(_lane_speed_single_button)
	# @AI:WHY no-signal: the pressed default must not run the batch action while building
	_lane_speed_single_button.set_pressed_no_signal(true)
	_lane_speed_single_button.toggled.connect(_on_lane_speed_single_toggled)
	_lane_speed.value_changed.connect(_on_lane_speed_changed)
	# @AI:VAR manual junction setback: only this lane's stop line retreats from the crosswalk
	var lane_setback_row := HBoxContainer.new()
	lane_setback_row.add_theme_constant_override("separation", HudStyle.LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_setback_row)
	var setback_title := HudUiFactory.label("路口退缩", HudStyle.FONT_ROW, HudStyle.COLOR_ROW_LABEL)
	setback_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	setback_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_setback_row.add_child(setback_title)
	_lane_setback = HudStyle.make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_lane_setback.custom_minimum_size = Vector2(HudStyle.LANE_WIDTH_FIELD_WIDTH, 0.0)
	_lane_setback.tooltip_text = "该车道停止线在路口前额外后退(仅移动停止线, 0 = 不退缩)"
	lane_setback_row.add_child(_lane_setback)
	_lane_setback.value_changed.connect(_on_lane_setback_changed)
	lane_setback_row.add_child(HudUiFactory.label("m", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	# @AI:VAR guidance arrow: shape dropdown plus size override, AUTO follows the speed rule
	var lane_arrow_row := HBoxContainer.new()
	lane_arrow_row.add_theme_constant_override("separation", HudStyle.LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_arrow_row)
	var arrow_title := HudUiFactory.label("导向箭头", HudStyle.FONT_ROW, HudStyle.COLOR_ROW_LABEL)
	arrow_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	arrow_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_arrow_row.add_child(arrow_title)
	_lane_arrow = OptionButton.new()
	# @AI:INVARIANT item index == Lane.Arrow id: the stored arrow is the selection
	for arrow_id in Lane.ARROW_COUNT:
		_lane_arrow.add_item(Lane.arrow_label(arrow_id))
	_lane_arrow.custom_minimum_size = Vector2(HudStyle.LANE_ARROW_WIDTH, 0.0)
	_lane_arrow.fit_to_longest_item = false
	_lane_arrow.clip_text = true
	_lane_arrow.tooltip_text = "车道导向箭头形状\n自动 = 行驶车道取直行, 隔离带不绘制"
	lane_arrow_row.add_child(_lane_arrow)
	_lane_arrow.item_selected.connect(_on_lane_arrow_selected)
	_lane_arrow_size = OptionButton.new()
	# @AI:INVARIANT item index == Lane.ArrowSize id
	for size_id in Lane.ARROW_SIZE_COUNT:
		_lane_arrow_size.add_item(Lane.arrow_size_label(size_id))
	_lane_arrow_size.custom_minimum_size = Vector2(HudStyle.LANE_ARROW_SIZE_WIDTH, 0.0)
	_lane_arrow_size.fit_to_longest_item = false
	_lane_arrow_size.clip_text = true
	_lane_arrow_size.tooltip_text = "箭头尺寸档\n自动 = 按限速选择 3m / 6m / 9m，未设限速时默认 6m"
	lane_arrow_row.add_child(_lane_arrow_size)
	_lane_arrow_size.item_selected.connect(_on_lane_arrow_size_selected)
	# @AI:VAR full-row mirror button: lane 0 is the leftmost, so the order flips with it
	_lane_reverse = Button.new()
	_lane_reverse.text = "反转车道组"
	_lane_reverse.tooltip_text = "左右镜像车道顺序, 并翻转每条行驶车道的方向\n隔离带只换位置, 限速跟随车道"
	_lane_reverse.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_props.add_child(_lane_reverse)
	_lane_reverse.pressed.connect(func() -> void: hud.lane_bus.lane_group_reverse_requested.emit())
	# @AI:VAR separator above the add buttons: visual break from the per-lane fields
	lane_props.add_child(HSeparator.new())
	var lane_buttons_row := HBoxContainer.new()
	lane_buttons_row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	lane_props.add_child(lane_buttons_row)
	_lane_add = Button.new()
	_lane_add.text = "+ 添加车道"
	_lane_add.tooltip_text = "在选中车道之后插入一条机动车道"
	_lane_add.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_buttons_row.add_child(_lane_add)
	_lane_add_median = Button.new()
	_lane_add_median.text = "+ 隔离带"
	_lane_add_median.tooltip_text = "在选中车道之后插入隔离带\n可切换为绿化带/护栏"
	_lane_add_median.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_buttons_row.add_child(_lane_add_median)
	# @AI:VAR insert position group under the add buttons, default 下方
	var insert_row := HBoxContainer.new()
	insert_row.add_theme_constant_override("separation", HudStyle.LANE_FIELD_SEPARATION)
	lane_props.add_child(insert_row)
	insert_row.add_child(HudUiFactory.label("新建位置", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED))
	var insert_group := ButtonGroup.new()
	_lane_insert_buttons.clear()
	for pos in HudStyle.INSERT_POS_LABELS.size():
		var insert_button := Button.new()
		insert_button.text = HudStyle.INSERT_POS_LABELS[pos]
		insert_button.toggle_mode = true
		insert_button.button_group = insert_group
		insert_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		insert_button.add_theme_font_size_override("font_size", HudStyle.FONT_SMALL)
		insert_button.button_pressed = pos == RoadHUD.InsertPos.BELOW
		insert_button.pressed.connect(_on_lane_insert_pos_pressed.bind(pos))
		insert_row.add_child(insert_button)
		_lane_insert_buttons.append(insert_button)
	_lane_dir.item_selected.connect(_on_lane_dir_selected)
	_lane_width.value_changed.connect(_on_lane_width_changed)
	_lane_kind.item_selected.connect(_on_lane_kind_selected)
	_lane_add.pressed.connect(func() -> void: hud.lane_bus.lane_add_requested.emit())
	_lane_add_median.pressed.connect(func() -> void: hud.lane_bus.median_add_requested.emit())


# @AI:BLOCK tags=hud.lane,row.pool
# @AI:FN <=build, set_lanes ; rebuild from the mirror, only a growing count creates a row
# @AI:WHY pool: set_lanes runs on every selection refresh; recreating N rows + N dropdowns each time was the cost
func _rebuild_lane_buttons() -> void:
	# @AI:WHY before the early return: a stale hover must not relight on the next selection
	if _hover_lane != -1:
		_hover_lane = -1
		hud.lane_bus.lane_hovered.emit(-1)
	for i in _lanes.size():
		if i >= _lane_row_pool.size():
			_lane_row_pool.append(_create_lane_row(i))
		_lane_row_pool[i].visible = true
	for i in range(_lanes.size(), _lane_row_pool.size()):
		_lane_row_pool[i].visible = false
	_refresh_lane_buttons()


# @AI:FN <=_rebuild_lane_buttons first use of a lane index ; row = delete x + lane toggle + arrow
# @AI:WHY add the row last: children built outside the tree never trigger a layout sort
func _create_lane_row(index: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", HudStyle.LANE_BUTTON_SEPARATION)
	var remove := Button.new()
	remove.text = "x"
	remove.tooltip_text = "删除该车道"
	remove.theme_type_variation = &"DangerButton"
	remove.custom_minimum_size = Vector2(HudStyle.LANE_DELETE_WIDTH, HudStyle.LANE_BUTTON_HEIGHT)
	remove.add_theme_font_size_override("font_size", HudStyle.FONT_SMALL)
	remove.pressed.connect(_on_lane_row_remove_pressed.bind(index))
	row.add_child(remove)
	_lane_row_remove_buttons.append(remove)
	var button := Button.new()
	button.toggle_mode = true
	button.button_group = _lane_button_group
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.custom_minimum_size = Vector2(0.0, HudStyle.LANE_BUTTON_HEIGHT)
	button.add_theme_font_size_override("font_size", HudStyle.FONT_BUTTON)
	button.pressed.connect(_on_lane_button_pressed.bind(index))
	# @AI:WHY hover feeds the 3D cyan band: hovering the row must not change selection
	button.mouse_entered.connect(_on_lane_hover.bind(index))
	button.mouse_exited.connect(_on_lane_unhover.bind(index))
	row.add_child(button)
	_lane_buttons.append(button)
	# @AI:VAR per-row arrow selector: edits exactly this lane, no selection step needed
	var arrow := OptionButton.new()
	for arrow_id in Lane.ARROW_COUNT:
		arrow.add_item(Lane.arrow_label(arrow_id))
	arrow.custom_minimum_size = Vector2(HudStyle.LANE_ROW_ARROW_WIDTH, HudStyle.LANE_BUTTON_HEIGHT)
	arrow.fit_to_longest_item = false
	arrow.clip_text = true
	arrow.tooltip_text = "该车道的导向箭头"
	arrow.item_selected.connect(_on_lane_row_arrow_selected.bind(index))
	row.add_child(arrow)
	_lane_row_arrow_buttons.append(arrow)
	_lane_buttons_box.add_child(row)
	return row


# @AI:FN <=per-row arrow dropdown ; edits exactly that lane, the property row mirrors it
func _on_lane_row_arrow_selected(arrow: int, index: int) -> void:
	if _is_syncing or index < 0 or index >= _lanes.size():
		return
	if Lane.is_median(_lanes[index].kind):
		return
	var clamped := Lane.clamp_arrow(arrow)
	_lanes[index].arrow = clamped
	_is_syncing = true
	if index == _selected_lane:
		_lane_arrow.selected = clamped
	_is_syncing = false
	hud.lane_bus.lane_arrow_changed.emit(index, clamped)


# @AI:FN <=per-row x button ; select first so main removes exactly this index
func _on_lane_row_remove_pressed(index: int) -> void:
	if _lanes.size() <= 1:
		return
	_on_lane_button_pressed(index)
	hud.lane_bus.lane_remove_requested.emit()


# @AI:FN row format shared by rebuild/refresh: index, dir, width, kind label, speed
func _lane_text(index: int, lane: Lane) -> String:
	if Lane.is_median(lane.kind):
		return "%02d   隔离带   %.2f m   %s" % [index + 1, lane.width, Lane.kind_label(lane.kind)]
	var direction := "正向" if lane.forward else "反向"
	var speed := _lane_speeds[index] if index < _lane_speeds.size() else 0
	var speed_text := ("%d km/h" % speed) if speed > 0 else "不限"
	var text := "%02d   %s   %.2f m   %s   %s" % [index + 1, direction, lane.width, Lane.kind_label(lane.kind), speed_text]
	if lane.setback > 0.0:
		text += "   退 %.2f m" % lane.setback
	return text


# @AI:FN in-place text/selection refresh when the count is unchanged (avoids focus loss)
func _refresh_lane_buttons() -> void:
	for i in _lane_buttons.size():
		if i < _lanes.size():
			_lane_buttons[i].text = _lane_text(i, _lanes[i])
			_lane_buttons[i].button_pressed = i == _selected_lane
			if i < _lane_row_remove_buttons.size():
				_lane_row_remove_buttons[i].disabled = _lanes.size() <= 1
			if i < _lane_row_arrow_buttons.size():
				_lane_row_arrow_buttons[i].disabled = Lane.is_median(_lanes[i].kind)
				_lane_row_arrow_buttons[i].selected = Lane.clamp_arrow(_lanes[i].arrow)


# @AI:BLOCK tags=hud.lane,total,bike
# @AI:FN <=_refresh_lane_total, _refresh_bike_row ; sum of the mirrored lane widths
func _lane_width_total() -> float:
	var total := 0.0
	for lane in _lanes:
		total += lane.width
	return total


# @AI:FN warning colour when lane widths exceed the road width, the mesh clamps marks anyway
func _refresh_lane_total() -> void:
	_refresh_bike_row()
	if _lanes.is_empty():
		_lane_total.text = ""
		return
	var total := _lane_width_total()
	_lane_total.text = "合计 %.2f / %.2f m" % [total, _road_width]
	if total > _road_width + HudStyle.TOTAL_WARN_MARGIN:
		_lane_total.add_theme_color_override("font_color", HudStyle.COLOR_TOTAL_WARN)
	else:
		_lane_total.add_theme_color_override("font_color", HudStyle.COLOR_TOTAL)


# @AI:FN <=_refresh_lane_total ; side bike lanes = spare space, direction follows outer lane
func _refresh_bike_row() -> void:
	if _bike_left_label == null or _bike_setback_left == null:
		return
	if _bike_setback_right == null:
		return
	var total := _lane_width_total()
	var widths := BikeLaneCalculator.compute(_road_width, total, _lane_offset)
	var left_forward: bool = _lanes.back().forward if not _lanes.is_empty() else true
	var right_forward: bool = _lanes[0].forward if not _lanes.is_empty() else true
	_set_bike_side(_bike_left_label, "左", widths.x, left_forward)
	_set_bike_side(_bike_right_label, "右", widths.y, right_forward)
	# @AI:WHY editable only when that strip exists: no bike lane means no strip to retreat
	_bike_setback_left.editable = widths.x >= BikeLaneCalculator.MIN_BIKE_WIDTH
	_bike_setback_right.editable = widths.y >= BikeLaneCalculator.MIN_BIKE_WIDTH
	# @AI:WHY set_value is silent: no _is_syncing needed, callers keep their own guard
	_bike_setback_left.set_value(0.0 if not _bike_setback_left.editable else _bike_setback_l)
	_bike_setback_right.set_value(0.0 if not _bike_setback_right.editable else _bike_setback_r)


# @AI:FN <=_refresh_bike_row ; below MIN_BIKE_WIDTH the side has no bike lane and greys out
func _set_bike_side(label: Label, prefix: String, width: float, forward: bool) -> void:
	if width < BikeLaneCalculator.MIN_BIKE_WIDTH:
		label.text = "%s 无" % prefix
		label.add_theme_color_override("font_color", HudStyle.COLOR_MUTED)
		return
	label.text = "%s %.2f m %s" % [prefix, width, "正向" if forward else "反向"]
	label.add_theme_color_override("font_color", HudStyle.COLOR_ROW_LABEL)


# @AI:BLOCK tags=hud.lane,controls
# @AI:FN visibility/enable matrix + mirror->widget push (guarded)
func _refresh_lane_controls() -> void:
	var has_lane := _selected_lane >= 0 and _selected_lane < _lanes.size()
	# @AI:WHY median rows carry no travel direction and no speed limit: both stay read-only
	var is_median := has_lane and Lane.is_median(_lanes[_selected_lane].kind)
	# @AI:WHY rail width is fixed at Lane.RAIL_WIDTH: the field is read-only for that kind
	var is_rail := has_lane and _lanes[_selected_lane].kind == Lane.Kind.MEDIAN_RAIL
	_lane_scroll.visible = has_lane
	_lane_props.visible = has_lane
	_lane_hint.visible = not has_lane
	_lane_dir.disabled = not has_lane or is_median
	_lane_width.editable = has_lane and not is_rail
	_lane_kind.disabled = not has_lane
	_lane_speed.editable = has_lane and not is_median
	_lane_setback.editable = has_lane and not is_median
	_lane_arrow.disabled = not has_lane or is_median
	_lane_arrow_size.disabled = not has_lane or is_median
	_lane_add.disabled = _lanes.is_empty()
	_lane_add_median.disabled = _lanes.is_empty()
	for insert_button in _lane_insert_buttons:
		insert_button.disabled = _lanes.is_empty()
	_is_syncing = true
	if has_lane:
		var lane := _lanes[_selected_lane]
		_lane_width.min_value = HudStyle.LANE_MEDIAN_WIDTH_MIN if is_median else HudStyle.LANE_WIDTH_MIN
		_lane_width.max_value = HudStyle.LANE_MEDIAN_WIDTH_MAX if is_median else HudStyle.LANE_WIDTH_MAX
		_lane_width.tooltip_text = Lane.width_hint(lane.kind) if is_median else ""
		_lane_dir.selected = HudStyle.LANE_DIRECTION_FORWARD if lane.forward else HudStyle.LANE_DIRECTION_REVERSE
		# @AI:WHY clamp off: a stored value outside the field range must still read truthfully
		_lane_width.clamp_enabled = false
		_lane_width.set_value(Lane.fit_width(lane.kind, lane.width) if is_median else lane.width)
		_lane_width.clamp_enabled = true
		_lane_kind.selected = Lane.clamp_kind(lane.kind)
		var speed := 0 if is_median else (_lane_speeds[_selected_lane] if _selected_lane < _lane_speeds.size() else 0)
		_lane_speed.set_value(float(speed))
		_lane_setback.set_value(0.0 if is_median else lane.setback)
		_lane_arrow.selected = Lane.clamp_arrow(lane.arrow)
		_lane_arrow_size.selected = Lane.clamp_arrow_size(lane.arrow_size)
	_is_syncing = false
	_refresh_lane_total()


# @AI:FN -> main_base.gd:_on_lane_selected (selection only; no graph write)
func _on_lane_button_pressed(index: int) -> void:
	if _is_syncing:
		return
	_selected_lane = index
	_refresh_lane_buttons()
	_refresh_lane_controls()
	hud.lane_bus.lane_selected.emit(index)


# @AI:FN <=insert position buttons ; only the mode changes, insertion happens on add
func _on_lane_insert_pos_pressed(pos: int) -> void:
	_lane_insert_pos = pos


# @AI:FN =>hud.gd:lane_insert_index ; absolute insertion index for the picked mode
func lane_insert_index() -> int:
	var count := _lanes.size()
	match _lane_insert_pos:
		RoadHUD.InsertPos.HEAD:
			return 0
		RoadHUD.InsertPos.ABOVE:
			return clampi(_selected_lane, 0, count)
		RoadHUD.InsertPos.TAIL:
			return count
	return clampi(_selected_lane + 1, 0, count)


# @AI:FN <=lane buttons ; forwards hover to main.gd so the 3D lane band lights up
func _on_lane_hover(index: int) -> void:
	if _hover_lane == index:
		return
	_hover_lane = index
	hud.lane_bus.lane_hovered.emit(index)


# @AI:FN <=lane buttons ; -1 clears the 3D highlight
func _on_lane_unhover(index: int) -> void:
	if _hover_lane != index:
		return
	_hover_lane = -1
	hud.lane_bus.lane_hovered.emit(-1)


# @AI:BLOCK tags=hud.lane,state
# @AI:FN <=lane_bus.lanes_changed ; owns a copy so the graph stays authoritative until an edit
func _on_lanes_changed(group: LaneGroup, selected: int) -> void:
	_lanes.clear()
	_lane_speeds.clear()
	if group != null:
		for lane in group.lanes:
			_lanes.append(lane.copy())
		_lane_speeds = group.speed_limits.duplicate()
	if _lanes.is_empty():
		_selected_lane = -1
	else:
		_selected_lane = clampi(selected, 0, _lanes.size() - 1)
	_rebuild_lane_buttons()
	_refresh_lane_controls()


# @AI:FN <=lane_bus.lanes_cleared ; drop the mirror and reset every lane widget
func _on_lanes_cleared() -> void:
	_lanes.clear()
	_lane_speeds.clear()
	_selected_lane = -1
	_rebuild_lane_buttons()
	_refresh_lane_controls()


# @AI:FN <=lane_bus.bike_setbacks_changed ; the edge owns both strip retreat values
func _on_bike_setbacks_changed(left: float, right: float) -> void:
	_bike_setback_l = clampf(left, 0.0, Lane.SETBACK_MAX)
	_bike_setback_r = clampf(right, 0.0, Lane.SETBACK_MAX)
	_refresh_bike_row()


# @AI:FN <=surface_bus.road_width_state_changed ; total line follows the road width
func _on_road_width_state(width: float) -> void:
	_road_width = width
	_refresh_lane_total()


# @AI:FN <=surface_bus.lane_width_lock_changed ; the lock gates the road width delta in main
func _on_width_lock_changed(on: bool) -> void:
	_lane_width_locked = on
	_refresh_lane_total()


# @AI:FN <=surface_bus.lane_offset_changed, lane_offset_state_changed ; bike widths follow the group offset
func _on_lane_offset_changed(value: float) -> void:
	_lane_offset = value
	_refresh_lane_total()


# @AI:BLOCK tags=hud.lane,edit
# @AI:FN <=lane field handlers ; guard: no sync echo and a lane must be selected
func _can_edit_lane() -> bool:
	return not _is_syncing and _selected_lane >= 0 and _selected_lane < _lanes.size()


# @AI:FN <=lane speed handlers ; one speed broadcast to every lane of the group
func _apply_group_speed(speed: int) -> void:
	if _lane_speeds.size() != _lanes.size():
		_lane_speeds.resize(_lanes.size())
	for i in _lane_speeds.size():
		_lane_speeds[i] = speed
	_refresh_lane_buttons()
	hud.lane_bus.lane_speeds_changed.emit(_lane_speeds.duplicate())


# @AI:FN -> main_base.gd:_on_lane_forward_changed -> RoadGraph.set_lane_forward
func _on_lane_dir_selected(index: int) -> void:
	if not _can_edit_lane():
		return
	var forward := index == HudStyle.LANE_DIRECTION_FORWARD
	_lanes[_selected_lane].forward = forward
	_refresh_lane_buttons()
	hud.lane_bus.lane_forward_changed.emit(_selected_lane, forward)


# @AI:FN -> main_base.gd:_on_lane_width_changed ; mirror updated first so UI stays responsive
# @AI:WHY clamp here: the graph stores raw metres, so the median legal span is enforced once
func _on_lane_width_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var lane := _lanes[_selected_lane]
	var clamped := value
	if Lane.is_median(lane.kind):
		clamped = Lane.fit_width(lane.kind, value)
		if not is_equal_approx(clamped, value):
			# @AI:WHY silent write: the field must show the clamped value without a second emit
			_lane_width.set_value(clamped)
	lane.width = clamped
	_refresh_lane_buttons()
	_refresh_lane_total()
	hud.lane_bus.lane_width_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_lane_kind_changed ; option index == Lane.Kind
# @AI:WHY fit_width: a rail locks to 0.25 m and green falls back into its legal span
func _on_lane_kind_selected(index: int) -> void:
	if not _can_edit_lane():
		return
	var kind := Lane.clamp_kind(index)
	var lane := _lanes[_selected_lane]
	lane.kind = kind
	var fitted := Lane.fit_width(kind, lane.width) if Lane.is_median(kind) else clampf(lane.width, HudStyle.LANE_WIDTH_MIN, HudStyle.LANE_WIDTH_MAX)
	var width_shifted := not is_equal_approx(fitted, lane.width)
	lane.width = fitted
	_refresh_lane_buttons()
	_refresh_lane_controls()
	hud.lane_bus.lane_kind_changed.emit(_selected_lane, kind)
	# @AI:WHY second emit: turning a wide median into a road lane must not keep its old metres
	if width_shifted:
		hud.lane_bus.lane_width_changed.emit(_selected_lane, fitted)


# @AI:FN -> main_base.gd:_on_lane_setback_changed ; manual stop-line retreat of this lane
func _on_lane_setback_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var setback := clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	_is_syncing = true
	_lane_setback.set_value(setback)
	_is_syncing = false
	_lanes[_selected_lane].setback = setback
	_refresh_lane_buttons()
	hud.lane_bus.lane_setback_changed.emit(_selected_lane, setback)


# @AI:FN -> main_base.gd:_on_lane_arrow_changed ; guidance arrow shape of this lane
func _on_lane_arrow_selected(arrow: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow(arrow)
	_lanes[_selected_lane].arrow = clamped
	_refresh_lane_buttons()
	hud.lane_bus.lane_arrow_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_lane_arrow_size_changed ; manual size class override
func _on_lane_arrow_size_selected(size: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow_size(size)
	_lanes[_selected_lane].arrow_size = clamped
	hud.lane_bus.lane_arrow_size_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_bike_setback_changed ; side strip retreat, the edge owns the value
func _on_bike_setback_changed(value: float, left: bool) -> void:
	if _is_syncing:
		return
	var field := _bike_setback_left if left else _bike_setback_right
	# @AI:WHY no strip on that side: reset the widget instead of writing a dead value
	if not field.editable:
		_refresh_bike_row()
		return
	var clamped := clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	_is_syncing = true
	field.set_value(clamped)
	_is_syncing = false
	if left:
		_bike_setback_l = clamped
	else:
		_bike_setback_r = clamped
	hud.lane_bus.bike_setback_changed.emit(left, clamped)


# @AI:FN <=speed mode lock ; pressed = whole group, released = single lane
# @AI:WHY pressing applies the displayed value to the group: the lock itself is the batch action
func _on_lane_speed_single_toggled(pressed: bool) -> void:
	_lane_speed_single = not pressed
	if _lane_speed_single or not _can_edit_lane():
		return
	var speed := LaneGroup.snap_speed(int(_lane_speed.get_value()))
	_apply_group_speed(speed)


# @AI:FN -> main_base.gd speed handlers ; 0 = no limit, snaps to 5 km/h
func _on_lane_speed_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var speed := LaneGroup.snap_speed(int(value))
	_is_syncing = true
	_lane_speed.set_value(float(speed))
	_is_syncing = false
	if _lane_speed_single:
		if _lane_speeds.size() != _lanes.size():
			_lane_speeds.resize(_lanes.size())
		_lane_speeds[_selected_lane] = speed
		_refresh_lane_buttons()
		hud.lane_bus.lane_speed_changed.emit(_selected_lane, speed)
		return
	_apply_group_speed(speed)
