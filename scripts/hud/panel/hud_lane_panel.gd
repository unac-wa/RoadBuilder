class_name RoadHUDLanePanel
extends RoadHUDEditor

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part5_lane|extends=hud_editor.gd|deps=hud_editor.gd,hud_marking_panel.gd,hud_base.gd,lane.gd,road_edge.gd,bike_lane_calculator.gd,ui_factory.gd|callers=main.gd,main_ui.gd,main_base.gd|next=hud_prop_panel.gd|risk=3
#@ai:split=part5/7|next=hud_prop_panel.gd
#@ai:tags=hud,lane.editor,lane.props,bike.lane,width,speed,arrow,setback,insert,reverse
# @AI:INVARIANT _lanes is a UI-owned mirror: the graph stays authoritative until the user edits
# @AI:INVARIANT lane row index == _lanes index; arrow dropdown index == Lane.Arrow id
# @AI:WHY part 5 owns road width + lane rows; it calls marking refresh (part 2) and presets (part 4)
# @AI:BLOCK tags=lane.editor,lane.props,lane.api,lane.handler

# @AI:VAR shared toggle group: pooled rows keep one selected lane across every rebuild
var _lane_button_group := ButtonGroup.new()


func _build_lane_panel(surface_page: VBoxContainer) -> void:
	# @AI:VAR lane editor shares the surface page: one tab holds road shape + lanes
	_lane_total = HudUiFactory.label("", FONT_SECTION, COLOR_TOTAL)
	var lane_body := _collapsible_section(surface_page, "车道设置", _lane_total)

	# @AI:VAR fixed first row: derived side bike lanes, width + direction, grey under 1m
	var bike_row := HBoxContainer.new()
	bike_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_body.add_child(bike_row)
	bike_row.add_child(HudUiFactory.label("非机动车道", FONT_SMALL, COLOR_MUTED))
	_bike_left_label = HudUiFactory.label("", FONT_SMALL, COLOR_ROW_LABEL)
	_bike_left_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bike_row.add_child(_bike_left_label)
	_bike_right_label = HudUiFactory.label("", FONT_SMALL, COLOR_ROW_LABEL)
	_bike_right_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bike_row.add_child(_bike_right_label)
	# @AI:VAR bike stop-line retreat: one value per side, only editable when that strip exists
	var bike_setback_row := HBoxContainer.new()
	bike_setback_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_body.add_child(bike_setback_row)
	var bike_setback_title := HudUiFactory.label("非机动车道退缩", FONT_SMALL, COLOR_MUTED)
	bike_setback_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bike_setback_row.add_child(bike_setback_title)
	_bike_setback_left = _make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_bike_setback_left.custom_minimum_size = Vector2(LANE_SPEED_WIDTH, 0.0)
	_bike_setback_left.tooltip_text = "左侧非机动车道停止线后退距离(0 = 不退缩)"
	bike_setback_row.add_child(HudUiFactory.label("左", FONT_SMALL, COLOR_MUTED))
	bike_setback_row.add_child(_bike_setback_left)
	_bike_setback_left.value_changed.connect(_on_bike_setback_changed.bind(true))
	bike_setback_row.add_child(HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED))
	_bike_setback_right = _make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_bike_setback_right.custom_minimum_size = Vector2(LANE_SPEED_WIDTH, 0.0)
	_bike_setback_right.tooltip_text = "右侧非机动车道停止线后退距离(0 = 不退缩)"
	bike_setback_row.add_child(HudUiFactory.label("右", FONT_SMALL, COLOR_MUTED))
	bike_setback_row.add_child(_bike_setback_right)
	_bike_setback_right.value_changed.connect(_on_bike_setback_changed.bind(false))
	bike_setback_row.add_child(HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED))
	_refresh_bike_row()

	_lane_hint = HudUiFactory.label("选择一条路段以编辑车道", FONT_SECTION, COLOR_MUTED)
	lane_body.add_child(_lane_hint)

	# @AI:VAR lane list is a scroll box of toggle buttons, rebuilt on set_lanes
	var lane_scroll := ScrollContainer.new()
	lane_scroll.custom_minimum_size = Vector2(0.0, LANE_SCROLL_HEIGHT)
	lane_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lane_body.add_child(lane_scroll)
	_lane_scroll = lane_scroll
	_lane_buttons_box = VBoxContainer.new()
	_lane_buttons_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lane_buttons_box.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	lane_scroll.add_child(_lane_buttons_box)

	# @AI:VAR per-lane property rows: direction | width | kind, then speed, then add/remove
	var lane_props := VBoxContainer.new()
	lane_props.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	lane_body.add_child(lane_props)
	_lane_props = lane_props
	var lane_row := HBoxContainer.new()
	lane_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_row)
	_lane_dir = OptionButton.new()
	_lane_dir.add_item("正向")
	_lane_dir.add_item("反向")
	_lane_dir.custom_minimum_size = Vector2(LANE_DIRECTION_WIDTH, 0.0)
	lane_row.add_child(_lane_dir)
	_lane_width = DragNumber.new()
	_lane_width.min_value = LANE_WIDTH_MIN
	_lane_width.max_value = LANE_WIDTH_MAX
	_lane_width.step = LANE_WIDTH_STEP
	_lane_width.decimals = 2
	_lane_width.custom_minimum_size = Vector2(LANE_WIDTH_FIELD_WIDTH, 0.0)
	lane_row.add_child(_lane_width)
	var lane_width_unit := HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED)
	lane_width_unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_row.add_child(lane_width_unit)
	_lane_width.set_value(Lane.DEFAULT_WIDTH)
	_lane_kind = OptionButton.new()
	# @AI:INVARIANT option order == Lane.Kind order: index is the stored kind
	for kind in Lane.KIND_COUNT:
		_lane_kind.add_item(Lane.kind_label(kind))
	_lane_kind.custom_minimum_size = Vector2(LANE_KIND_WIDTH, 0.0)
	# @AI:WHY clip: the speed row shares this line, so the kind label must fit a narrow box
	_lane_kind.fit_to_longest_item = false
	_lane_kind.clip_text = true
	lane_row.add_child(_lane_kind)
	# @AI:VAR speed shares the direction row: field, unit, then the per-lane lock
	_lane_speed = _make_number_field(0.0, float(LaneGroup.MAX_SPEED_LIMIT), 5.0, 0.0, 0)
	_lane_speed.custom_minimum_size = Vector2(LANE_SPEED_WIDTH, 0.0)
	lane_row.add_child(_lane_speed)
	lane_row.add_child(HudUiFactory.label("km/h", FONT_SMALL, COLOR_MUTED))
	# @AI:VAR lock pressed = whole group unified (default), released = single lane
	_lane_speed_single_button = LockButton.new()
	_lane_speed_single_button.button_size = Vector2(LANE_SPEED_MODE_WIDTH, LANE_SPEED_MODE_WIDTH)
	_lane_speed_single_button.color = COLOR_LOCK
	_lane_speed_single_button.accent = COLOR_LOCK_ACTIVE
	_lane_speed_single_button.tooltip_text = "按下整组统一限速\n弹起逐条车道设置; 0 = 不限"
	lane_row.add_child(_lane_speed_single_button)
	# @AI:WHY no-signal: the pressed default must not run the batch action while building
	_lane_speed_single_button.set_pressed_no_signal(true)
	_lane_speed_single_button.toggled.connect(_on_lane_speed_single_toggled)
	_lane_speed.value_changed.connect(_on_lane_speed_changed)
	# @AI:VAR manual junction setback: only this lane's stop line retreats from the crosswalk
	var lane_setback_row := HBoxContainer.new()
	lane_setback_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_setback_row)
	var setback_title := HudUiFactory.label("路口退缩", FONT_ROW, COLOR_ROW_LABEL)
	setback_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	setback_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_setback_row.add_child(setback_title)
	_lane_setback = _make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_lane_setback.custom_minimum_size = Vector2(LANE_WIDTH_FIELD_WIDTH, 0.0)
	_lane_setback.tooltip_text = "该车道停止线在路口前额外后退(仅移动停止线, 0 = 不退缩)"
	lane_setback_row.add_child(_lane_setback)
	_lane_setback.value_changed.connect(_on_lane_setback_changed)
	lane_setback_row.add_child(HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED))
	# @AI:VAR guidance arrow: shape dropdown plus size override, AUTO follows the speed rule
	var lane_arrow_row := HBoxContainer.new()
	lane_arrow_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_arrow_row)
	var arrow_title := HudUiFactory.label("导向箭头", FONT_ROW, COLOR_ROW_LABEL)
	arrow_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	arrow_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_arrow_row.add_child(arrow_title)
	_lane_arrow = OptionButton.new()
	# @AI:INVARIANT item index == Lane.Arrow id: the stored arrow is the selection
	for arrow_id in Lane.ARROW_COUNT:
		_lane_arrow.add_item(Lane.arrow_label(arrow_id))
	_lane_arrow.custom_minimum_size = Vector2(LANE_ARROW_WIDTH, 0.0)
	_lane_arrow.fit_to_longest_item = false
	_lane_arrow.clip_text = true
	_lane_arrow.tooltip_text = "车道导向箭头形状\n自动 = 行驶车道取直行, 隔离带不绘制"
	lane_arrow_row.add_child(_lane_arrow)
	_lane_arrow.item_selected.connect(_on_lane_arrow_selected)
	_lane_arrow_size = OptionButton.new()
	# @AI:INVARIANT item index == Lane.ArrowSize id
	for size_id in Lane.ARROW_SIZE_COUNT:
		_lane_arrow_size.add_item(Lane.arrow_size_label(size_id))
	_lane_arrow_size.custom_minimum_size = Vector2(LANE_ARROW_SIZE_WIDTH, 0.0)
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
	_lane_reverse.pressed.connect(func(): lane_group_reverse_requested.emit())
	# @AI:VAR separator above the add buttons: visual break from the per-lane fields
	lane_props.add_child(HSeparator.new())
	var lane_buttons_row := HBoxContainer.new()
	lane_buttons_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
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
	insert_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_props.add_child(insert_row)
	insert_row.add_child(HudUiFactory.label("新建位置", FONT_SMALL, COLOR_MUTED))
	var insert_group := ButtonGroup.new()
	_lane_insert_buttons.clear()
	for pos in INSERT_POS_LABELS.size():
		var insert_button := Button.new()
		insert_button.text = INSERT_POS_LABELS[pos]
		insert_button.toggle_mode = true
		insert_button.button_group = insert_group
		insert_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		insert_button.add_theme_font_size_override("font_size", FONT_SMALL)
		insert_button.button_pressed = pos == InsertPos.BELOW
		insert_button.pressed.connect(_on_lane_insert_pos_pressed.bind(pos))
		insert_row.add_child(insert_button)
		_lane_insert_buttons.append(insert_button)
	_lane_dir.item_selected.connect(_on_lane_dir_selected)
	_lane_width.value_changed.connect(_on_lane_width_changed)
	_lane_kind.item_selected.connect(_on_lane_kind_selected)
	_lane_add.pressed.connect(func(): lane_add_requested.emit())
	_lane_add_median.pressed.connect(func(): median_add_requested.emit())
	_rebuild_lane_buttons()
	_refresh_lane_controls()


# @AI:BLOCK tags=lane.editor,lane.buttons
# @AI:FN rebuild from _lanes mirror; pooled rows, only a growing lane count creates a row
# @AI:WHY pool: set_lanes runs on every selection refresh; recreating N rows + N dropdowns each time was the cost
func _rebuild_lane_buttons() -> void:
	# @AI:WHY before the early return: a stale hover must not relight on the next selection
	if _hover_lane != -1:
		_hover_lane = -1
		lane_hovered.emit(-1)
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
	row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	var remove := Button.new()
	remove.text = "x"
	remove.tooltip_text = "删除该车道"
	remove.theme_type_variation = &"DangerButton"
	remove.custom_minimum_size = Vector2(LANE_DELETE_WIDTH, LANE_BUTTON_HEIGHT)
	remove.add_theme_font_size_override("font_size", FONT_SMALL)
	remove.pressed.connect(_on_lane_row_remove_pressed.bind(index))
	row.add_child(remove)
	_lane_row_remove_buttons.append(remove)
	var button := Button.new()
	button.toggle_mode = true
	button.button_group = _lane_button_group
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.custom_minimum_size = Vector2(0.0, LANE_BUTTON_HEIGHT)
	button.add_theme_font_size_override("font_size", FONT_BUTTON)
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
	arrow.custom_minimum_size = Vector2(LANE_ROW_ARROW_WIDTH, LANE_BUTTON_HEIGHT)
	arrow.fit_to_longest_item = false
	arrow.clip_text = true
	arrow.tooltip_text = "该车道的导向箭头"
	arrow.item_selected.connect(_on_lane_row_arrow_selected.bind(index))
	row.add_child(arrow)
	_lane_row_arrow_buttons.append(arrow)
	_lane_buttons_box.add_child(row)
	return row


# @AI:FN <=per-row arrow dropdown ; edits exactly that lane, property row mirrors it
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
	lane_arrow_changed.emit(index, clamped)


# @AI:FN <=per-row x button ; select first so main removes exactly this index
func _on_lane_row_remove_pressed(index: int) -> void:
	if _lanes.size() <= 1:
		return
	_on_lane_button_pressed(index)
	lane_remove_requested.emit()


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


# @AI:FN in-place text/selection refresh when count unchanged (avoids focus loss)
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


# @AI:FN <=_refresh_lane_total, _refresh_bike_row ; sum of the mirrored lane widths
func _lane_width_total() -> float:
	var total := 0.0
	for lane in _lanes:
		total += lane.width
	return total


# @AI:FN warning colour when lane widths exceed road width; road_mesh_builder clamps marks anyway
func _refresh_lane_total() -> void:
	_refresh_bike_row()
	if _lanes.is_empty():
		_lane_total.text = ""
		return
	var total := _lane_width_total()
	_lane_total.text = "合计 %.2f / %.2f m" % [total, _road_width]
	if total > _road_width + TOTAL_WARN_MARGIN:
		_lane_total.add_theme_color_override("font_color", COLOR_TOTAL_WARN)
	else:
		_lane_total.add_theme_color_override("font_color", COLOR_TOTAL)


# @AI:FN <=_refresh_lane_total ; side bike lanes = spare space, direction follows outer lane
func _refresh_bike_row() -> void:
	if _bike_left_label == null or _lane_offset_field == null:
		return
	if _bike_setback_left == null or _bike_setback_right == null:
		return
	var total := _lane_width_total()
	var widths := BikeLaneCalculator.compute(_road_width, total, _lane_offset_field.get_value())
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


# @AI:FN <=selection_presenter.gd:_update_info road branch ; edge owns the bike strip retreat values
func set_bike_setbacks(left: float, right: float) -> void:
	_bike_setback_l = clampf(left, 0.0, Lane.SETBACK_MAX)
	_bike_setback_r = clampf(right, 0.0, Lane.SETBACK_MAX)
	_refresh_bike_row()


# @AI:FN <=_refresh_bike_row ; below MIN_BIKE_WIDTH the side has no bike lane and greys out
func _set_bike_side(label: Label, prefix: String, width: float, forward: bool) -> void:
	if width < BikeLaneCalculator.MIN_BIKE_WIDTH:
		label.text = "%s 无" % prefix
		label.add_theme_color_override("font_color", COLOR_MUTED)
		return
	label.text = "%s %.2f m %s" % [prefix, width, "正向" if forward else "反向"]
	label.add_theme_color_override("font_color", COLOR_ROW_LABEL)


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
		_lane_width.min_value = LANE_MEDIAN_WIDTH_MIN if is_median else LANE_WIDTH_MIN
		_lane_width.max_value = LANE_MEDIAN_WIDTH_MAX if is_median else LANE_WIDTH_MAX
		_lane_width.tooltip_text = Lane.width_hint(lane.kind) if is_median else ""
		_lane_dir.selected = LANE_DIRECTION_FORWARD if lane.forward else LANE_DIRECTION_REVERSE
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
	_refresh_preset_buttons()


# @AI:FN -> main_base.gd:_on_lane_selected (selection only; no graph write)
func _on_lane_button_pressed(index: int) -> void:
	if _is_syncing:
		return
	_selected_lane = index
	_refresh_lane_buttons()
	_refresh_lane_controls()
	lane_selected.emit(index)


# @AI:FN <=insert position buttons ; only the mode changes, insertion happens on add
func _on_lane_insert_pos_pressed(pos: int) -> void:
	_lane_insert_pos = pos


# @AI:FN <=main_ui.gd lane/median add handlers ; absolute insertion index for the mode
func lane_insert_index() -> int:
	var count := _lanes.size()
	match _lane_insert_pos:
		InsertPos.HEAD:
			return 0
		InsertPos.ABOVE:
			return clampi(_selected_lane, 0, count)
		InsertPos.TAIL:
			return count
	return clampi(_selected_lane + 1, 0, count)


# @AI:FN <=lane buttons ; forwards hover to main.gd so the 3D lane band lights up
func _on_lane_hover(index: int) -> void:
	if _hover_lane == index:
		return
	_hover_lane = index
	lane_hovered.emit(index)


# @AI:FN <=lane buttons ; -1 clears the 3D highlight
func _on_lane_unhover(index: int) -> void:
	if _hover_lane != index:
		return
	_hover_lane = -1
	lane_hovered.emit(-1)


# @AI:BLOCK tags=lane.api
# @AI:FN <=selection_presenter.gd:_update_info, main_ui.gd:_on_lane_add_requested, _on_lane_remove_requested
# @AI:WHY copies lanes into a UI-owned mirror: graph stays authoritative until user edits
func set_lanes(group: LaneGroup, selected_index: int = 0) -> void:
	_lanes.clear()
	_lane_speeds.clear()
	if group != null:
		for lane in group.lanes:
			_lanes.append(lane.copy())
		_lane_speeds = group.speed_limits.duplicate()
	if _lanes.is_empty():
		_selected_lane = -1
	else:
		_selected_lane = clampi(selected_index, 0, _lanes.size() - 1)
	_rebuild_lane_buttons()
	_refresh_lane_controls()
	_sync_marking_lane_count(_lanes.size())
	_refresh_marking_auto_labels()


# @AI:FN <=selection_presenter.gd:_update_info node/none branch ; drop lane mirror and reset widgets
func clear_lanes() -> void:
	_lanes.clear()
	_lane_speeds.clear()
	_selected_lane = -1
	_rebuild_lane_buttons()
	_refresh_lane_controls()
	# @AI:WHY forced rebuild: junction rows must not survive a cleared selection
	_marking_lane_count = 0
	_marking_crosswalk_a = false
	_marking_crosswalk_b = false
	_rebuild_marking_rows()


# @AI:FN <=selection_presenter.gd:_update_info, main_ui.gd:_on_setting_changed ; field follows edge width silently
func set_road_width(width: float) -> void:
	_road_width = width
	_width_field.set_value(width)
	_refresh_lane_total()


# @AI:FN <=selection_presenter.gd:_update_info ; pushes edge/default approach solid length
func set_stop_solid_length(value: float) -> void:
	_is_syncing = true
	_stop_solid_field.set_value(value)
	_is_syncing = false


# @AI:FN <=selection_presenter.gd:_update_info ; pushes edge lane group offset
func set_lane_offset(value: float) -> void:
	_is_syncing = true
	_lane_offset_field.set_value(value)
	_is_syncing = false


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
	lane_speeds_changed.emit(_lane_speeds.duplicate())


# @AI:FN <=width field ; refresh the lane total first, emit gated
func _on_width_slider(value: float) -> void:
	_road_width = value
	_refresh_lane_total()
	if _is_syncing:
		return
	width_changed.emit(value)


# @AI:FN -> main_base.gd:_on_lane_forward_changed -> RoadGraph.set_lane_forward
func _on_lane_dir_selected(index: int) -> void:
	if not _can_edit_lane():
		return
	var forward := index == LANE_DIRECTION_FORWARD
	_lanes[_selected_lane].forward = forward
	_refresh_lane_buttons()
	_refresh_marking_auto_labels()
	lane_forward_changed.emit(_selected_lane, forward)


# @AI:FN -> main_base.gd:_on_lane_width_changed ; mirror updated first so UI stays responsive
# @AI:WHY clamp here: the graph stores raw metres, so the median legal span is enforced once
func _on_lane_width_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var lane := _lanes[_selected_lane]
	var clamped := value
	if Lane.is_median(lane.kind):
		clamped = Lane.fit_width(lane.kind, value)
		var limits := Lane.width_range(lane.kind)
		if not is_equal_approx(clamped, value):
			# @AI:WHY silent write: the field must show the clamped value without a second emit
			_lane_width.set_value(clamped)
		# @AI:WHY bound hint: a typed 0.1 or 25 is clamped by the field before the signal fires
		if not is_equal_approx(clamped, lane.width) and (is_equal_approx(clamped, limits.x) or is_equal_approx(clamped, limits.y)):
			set_info(Lane.width_hint(lane.kind))
	lane.width = clamped
	_refresh_lane_buttons()
	_refresh_lane_total()
	lane_width_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_lane_kind_changed ; option index == Lane.Kind
# @AI:WHY fit_width: a rail locks to 0.25 m and green falls back into its legal span
func _on_lane_kind_selected(index: int) -> void:
	if not _can_edit_lane():
		return
	var kind := Lane.clamp_kind(index)
	var lane := _lanes[_selected_lane]
	lane.kind = kind
	var fitted := Lane.fit_width(kind, lane.width) if Lane.is_median(kind) else clampf(lane.width, LANE_WIDTH_MIN, LANE_WIDTH_MAX)
	var width_shifted := not is_equal_approx(fitted, lane.width)
	lane.width = fitted
	_refresh_lane_buttons()
	_refresh_lane_controls()
	_refresh_marking_auto_labels()
	lane_kind_changed.emit(_selected_lane, kind)
	# @AI:WHY second emit: turning a wide median into a road lane must not keep its old metres
	if width_shifted:
		lane_width_changed.emit(_selected_lane, fitted)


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
	lane_setback_changed.emit(_selected_lane, setback)


# @AI:FN -> main_base.gd:_on_lane_arrow_changed ; guidance arrow shape of this lane
func _on_lane_arrow_selected(arrow: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow(arrow)
	_lanes[_selected_lane].arrow = clamped
	_refresh_lane_buttons()
	lane_arrow_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_lane_arrow_size_changed ; manual size class override
func _on_lane_arrow_size_selected(size: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow_size(size)
	_lanes[_selected_lane].arrow_size = clamped
	lane_arrow_size_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_bike_setback_changed ; side strip retreat, edge owns the value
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
	if left:
		_bike_setback_left.set_value(clamped)
	else:
		_bike_setback_right.set_value(clamped)
	_is_syncing = false
	if left:
		_bike_setback_l = clamped
	else:
		_bike_setback_r = clamped
	bike_setback_changed.emit(left, clamped)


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
		lane_speed_changed.emit(_selected_lane, speed)
		return
	_apply_group_speed(speed)
