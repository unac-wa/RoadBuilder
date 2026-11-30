class_name RoadHUDMarkingPanel
extends RoadHUDBase

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part2_marking|extends=hud_base.gd|deps=hud_base.gd,lane.gd,road_edge.gd,ui_factory.gd|callers=main.gd,main_ui.gd|next=hud_junction_panel.gd|risk=3
#@ai:split=part2/7|next=hud_junction_panel.gd
#@ai:tags=hud,marking,marking.row,line.tool,popup,highlight,hover,auto.spec,lane.count
# @AI:INVARIANT _is_syncing guards every programmatic write here; see hud_base.gd
# @AI:INVARIANT marking row index == RoadEdge slot id; option index == enum value
# @AI:WHY part 2 owns road paint and the quick popup; junction paint lives in part 3
# @AI:BLOCK tags=marking,paint,row,popup


func _build_marking_panel(marking_page: VBoxContainer) -> void:
	# @AI:VAR road marking list: wrapper lets the junction list take the page over
	_road_marking_section = VBoxContainer.new()
	_road_marking_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	marking_page.add_child(_road_marking_section)
	var marking_body := _collapsible_section(_road_marking_section, "路段标线")
	var marking_scroll := ScrollContainer.new()
	marking_scroll.custom_minimum_size = Vector2(0.0, MARKING_SCROLL_HEIGHT)
	marking_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	marking_body.add_child(marking_scroll)
	_marking_box = VBoxContainer.new()
	_marking_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_marking_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	marking_scroll.add_child(_marking_box)
	_rebuild_marking_rows()


func _build_marking_popup(stack: Control, style: StyleBoxFlat) -> void:
	# @AI:VAR paint quick editor: smaller floating panel, drag it by its blank area
	_popup = PanelContainer.new()
	_popup.name = "MarkingPopup"
	_popup.custom_minimum_size = Vector2(POPUP_WIDTH, 0.0)
	_popup.mouse_filter = Control.MOUSE_FILTER_STOP
	_popup.visible = false
	var popup_style := style.duplicate() as StyleBoxFlat
	popup_style.set_content_margin_all(POPUP_MARGIN)
	_popup.add_theme_stylebox_override("panel", popup_style)
	_popup.gui_input.connect(_on_popup_gui_input)
	stack.add_child(_popup)
	var popup_box := VBoxContainer.new()
	# @AI:WHY PASS: blank areas must bubble presses to the popup so it can be dragged
	popup_box.mouse_filter = Control.MOUSE_FILTER_PASS
	popup_box.add_theme_constant_override("separation", POPUP_SEPARATION)
	_popup.add_child(popup_box)
	_popup_form = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingForm
	_fill_marking_form_option(_popup_form)
	_popup_form.custom_minimum_size = Vector2(0.0, POPUP_ROW_HEIGHT)
	popup_box.add_child(_popup_form)
	_popup_form.item_selected.connect(_on_popup_form_selected)
	_popup_pattern = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingPattern
	_fill_marking_pattern_option(_popup_pattern)
	_popup_pattern.custom_minimum_size = Vector2(0.0, POPUP_ROW_HEIGHT)
	popup_box.add_child(_popup_pattern)
	_popup_pattern.item_selected.connect(_on_popup_pattern_selected)
	_popup_color = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingColor
	_fill_marking_color_option(_popup_color)
	_popup_color.custom_minimum_size = Vector2(0.0, POPUP_ROW_HEIGHT)
	popup_box.add_child(_popup_color)
	_popup_color.item_selected.connect(_on_popup_color_selected)
	# @AI:VAR zebra band length: only shown while a crosswalk paint is edited
	_popup_length_row = HBoxContainer.new()
	_popup_length_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	popup_box.add_child(_popup_length_row)
	_popup_length = _make_number_field(
		RoadEdge.CROSSWALK_LENGTH_MIN, RoadEdge.CROSSWALK_LENGTH_MAX, 0.25,
		RoadEdge.DEFAULT_CROSSWALK_LENGTH, 2)
	_popup_length.tooltip_text = "斑马线条带长度(行人左右方向)"
	_popup_length.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_popup_length_row.add_child(_popup_length)
	_popup_length.value_changed.connect(_on_popup_length_changed)
	var popup_length_unit := HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED)
	popup_length_unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_popup_length_row.add_child(popup_length_unit)
	_popup_curve_head = HBoxContainer.new()
	popup_box.add_child(_popup_curve_head)
	var popup_curve_title := HudUiFactory.label("连线弧度", FONT_SMALL, COLOR_ROW_LABEL)
	popup_curve_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_popup_curve_head.add_child(popup_curve_title)
	_popup_curve_value = HudUiFactory.label("%d %%" % int(LINE_CURVE_DEFAULT), FONT_SMALL, COLOR_VALUE)
	_popup_curve_head.add_child(_popup_curve_value)
	_popup_curve = HSlider.new()
	_popup_curve.min_value = LINE_CURVE_MIN
	_popup_curve.max_value = LINE_CURVE_MAX
	_popup_curve.step = LINE_CURVE_STEP
	_popup_curve.value = LINE_CURVE_DEFAULT
	_popup_curve.custom_minimum_size = Vector2(0.0, POPUP_SLIDER_HEIGHT)
	popup_box.add_child(_popup_curve)
	_bind_slider_reset(_popup_curve, LINE_CURVE_DEFAULT)
	_popup_curve.value_changed.connect(_on_popup_curve_slider)
	_popup_delete = Button.new()
	_popup_delete.text = "删除标线"
	_popup_delete.theme_type_variation = &"DangerButton"
	_popup_delete.custom_minimum_size = Vector2(0.0, POPUP_ROW_HEIGHT)
	popup_box.add_child(_popup_delete)
	_popup_delete.pressed.connect(_on_popup_delete_pressed)


# @AI:BLOCK tags=marking.hover,highlight
# @AI:FN <=marking rows ; forwards hover so main.gd highlights that painted slot
func _on_marking_hover(slot: int) -> void:
	if _hover_marking == slot:
		return
	_hover_marking = slot
	_apply_marking_hover()
	marking_hovered.emit(slot)


# @AI:FN <=marking rows ; deferred clear survives the row -> dropdown hand-off
func _on_marking_unhover(slot: int) -> void:
	call_deferred("_drop_marking_hover", slot)


# @AI:WHY rect test instead of a plain clear: entering the OptionButton fires the row exit first
func _drop_marking_hover(slot: int) -> void:
	if _hover_marking != slot:
		return
	var option := _marking_rows.get(slot) as OptionButton
	if option != null:
		var row := option.get_parent() as Control
		if row != null and row.get_global_rect().has_point(row.get_global_mouse_position()):
			return
	_hover_marking = 0
	_apply_marking_hover()
	marking_hovered.emit(0)


# @AI:FN <=main.gd paint hover ; 3D -> HUD direction: style a row without re-emitting
func highlight_marking_row(slot: int) -> void:
	if _hover_marking == slot:
		return
	_hover_marking = slot
	_apply_marking_hover()


# @AI:FN <=_on_marking_hover, _drop_marking_hover, highlight_marking_row ; restyle every row
func _apply_marking_hover() -> void:
	for slot in _marking_rows:
		_style_marking_row(slot, slot == _hover_marking)


# @AI:FN <=_style_marking_row, _style_junction_marking_row ; row tint marks the active slot
func _tint_option(option: OptionButton, active: bool) -> void:
	if option == null:
		return
	option.modulate = COLOR_ROW_ACTIVE_TINT if active else Color.WHITE


# @AI:FN <=_apply_marking_hover ; label colour + option tint mark the active slot
func _style_marking_row(slot: int, active: bool) -> void:
	var option := _marking_rows.get(slot) as OptionButton
	if option == null:
		return
	var row := option.get_parent() as Control
	if row != null and row.get_child_count() > 0:
		var name_label := row.get_child(0) as Label
		if name_label != null:
			name_label.add_theme_color_override("font_color", COLOR_ROW_ACTIVE if active else COLOR_ROW_LABEL)
	_tint_option(option, active)
	_tint_option(_marking_pattern_rows.get(slot) as OptionButton, active)
	_tint_option(_marking_color_rows.get(slot) as OptionButton, active)


# @AI:BLOCK tags=marking.api,row
# @AI:FN <=selection_presenter.gd:_update_info ; mirror edge forms/patterns/colours for the selected edge
func set_markings(forms: Dictionary[int, int], patterns: Dictionary[int, int], colors: Dictionary[int, int], lane_count: int, crosswalk_a: bool = false, crosswalk_b: bool = false) -> void:
	_marking_forms = forms.duplicate()
	_marking_patterns = patterns.duplicate()
	_marking_colors = colors.duplicate()
	_sync_marking_shape(lane_count, crosswalk_a, crosswalk_b)
	_is_syncing = true
	for slot in _marking_rows:
		_marking_rows[slot].select(_marking_forms.get(slot, RoadEdge.MarkingForm.AUTO))
	for slot in _marking_pattern_rows:
		_marking_pattern_rows[slot].select(_marking_patterns.get(slot, RoadEdge.MarkingPattern.AUTO))
	for slot in _marking_color_rows:
		_marking_color_rows[slot].select(_marking_colors.get(slot, RoadEdge.MarkingColor.AUTO))
	_is_syncing = false
	_refresh_marking_auto_labels()


# @AI:FN <=set_lanes, set_markings ; boundary rows follow lanes, junction rows follow degree
func _sync_marking_shape(count: int, crosswalk_a: bool, crosswalk_b: bool) -> void:
	if count == _marking_lane_count and crosswalk_a == _marking_crosswalk_a and crosswalk_b == _marking_crosswalk_b:
		return
	_marking_lane_count = count
	_marking_crosswalk_a = crosswalk_a
	_marking_crosswalk_b = crosswalk_b
	_rebuild_marking_rows()


# @AI:FN <=set_lanes ; boundary rows follow the lane count, junction flags kept
func _sync_marking_lane_count(count: int) -> void:
	if count == _marking_lane_count:
		return
	_marking_lane_count = count
	_rebuild_marking_rows()


# @AI:FN <=_sync_marking_shape, _sync_marking_lane_count, _ready ; pool rows, never free them
# @AI:HAZARD boundary slots are lane indexes: adding/removing a lane shifts their meaning
# @AI:WHY pool: creating dozens of controls per click cost ~50ms; now only visibility changes
func _rebuild_marking_rows() -> void:
	var slots := _marking_slots()
	var order := 0
	for slot in slots:
		var row: HBoxContainer = _marking_row_pool.get(slot)
		if row == null:
			row = _create_marking_row(slot)
			_marking_row_pool[slot] = row
			_marking_box.add_child(row)
		_marking_box.move_child(row, order)
		row.visible = true
		order += 1
	for slot in _marking_row_pool:
		if not slots.has(slot):
			_marking_row_pool[slot].visible = false
	if _hover_marking != 0 and not slots.has(_hover_marking):
		_hover_marking = 0
		marking_hovered.emit(0)
	_apply_marking_hover()
	_refresh_marking_auto_labels()


# @AI:FN <=_rebuild_marking_rows ; paintable slots for the current lane count
func _marking_slots() -> PackedInt32Array:
	var slots: PackedInt32Array = []
	for i in range(1, _marking_lane_count):
		slots.append(i)
	slots.append(RoadEdge.SLOT_LANE_LEFT)
	slots.append(RoadEdge.SLOT_LANE_RIGHT)
	slots.append(RoadEdge.SLOT_CURB_LEFT)
	slots.append(RoadEdge.SLOT_CURB_RIGHT)
	slots.append(RoadEdge.SLOT_STOP_LINE)
	if _marking_crosswalk_a:
		slots.append(RoadEdge.SLOT_CROSSWALK_A)
	if _marking_crosswalk_b:
		slots.append(RoadEdge.SLOT_CROSSWALK_B)
	return slots


# @AI:FN <=road and junction marking rows ; one shared form + pattern + colour picker row
# @AI:RETURN [form, pattern, colour] so callers only wire their own signals
func _make_marking_pickers(row: HBoxContainer, form: int, pattern: int, color: int) -> Array[OptionButton]:
	var form_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingForm
	_fill_marking_form_option(form_option)
	form_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form_option.custom_minimum_size = Vector2(MARKING_FORM_MIN_WIDTH, 0.0)
	form_option.select(clampi(form, 0, RoadEdge.MARKING_FORM_COUNT - 1))
	# @AI:WHY PASS: the dropdown keeps clicks but must not swallow row hover
	form_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(form_option)
	var pattern_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingPattern
	_fill_marking_pattern_option(pattern_option)
	pattern_option.custom_minimum_size = Vector2(MARKING_PATTERN_WIDTH, 0.0)
	pattern_option.select(clampi(pattern, 0, RoadEdge.MARKING_PATTERN_COUNT - 1))
	pattern_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(pattern_option)
	var color_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingColor
	_fill_marking_color_option(color_option)
	color_option.custom_minimum_size = Vector2(MARKING_COLOR_WIDTH, 0.0)
	color_option.select(clampi(color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	color_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(color_option)
	var pickers: Array[OptionButton] = [form_option, pattern_option, color_option]
	return pickers


# @AI:FN <=_rebuild_marking_rows first sight of a slot ; shared pickers + road signals
func _create_marking_row(slot: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	var pickers := _make_marking_pickers(row,
		_marking_forms.get(slot, RoadEdge.MarkingForm.AUTO),
		_marking_patterns.get(slot, RoadEdge.MarkingPattern.AUTO),
		_marking_colors.get(slot, RoadEdge.MarkingColor.AUTO))
	var option := pickers[0]
	option.item_selected.connect(_on_marking_form_selected.bind(slot))
	option.mouse_entered.connect(_on_marking_hover.bind(slot))
	option.mouse_exited.connect(_on_marking_unhover.bind(slot))
	row.mouse_entered.connect(_on_marking_hover.bind(slot))
	row.mouse_exited.connect(_on_marking_unhover.bind(slot))
	_marking_rows[slot] = option
	var pattern_option := pickers[1]
	pattern_option.item_selected.connect(_on_marking_pattern_selected.bind(slot))
	pattern_option.mouse_entered.connect(_on_marking_hover.bind(slot))
	pattern_option.mouse_exited.connect(_on_marking_unhover.bind(slot))
	_marking_pattern_rows[slot] = pattern_option
	var color_option := pickers[2]
	color_option.item_selected.connect(_on_marking_color_selected.bind(slot))
	color_option.mouse_entered.connect(_on_marking_hover.bind(slot))
	color_option.mouse_exited.connect(_on_marking_unhover.bind(slot))
	_marking_color_rows[slot] = color_option
	return row


# @AI:FN <=set_lanes, set_markings, _rebuild_marking_rows ; AUTO item shows the resolved spec
# @AI:WHY labels stay on item 0: the dropdown index must remain == MarkingForm
func _refresh_marking_auto_labels() -> void:
	for slot in _marking_rows:
		var spec := _auto_marking_spec(slot)
		var form_text := "斑马线" if spec.x == RoadEdge.MarkingForm.AUTO else MARKING_FORM_SHORT[spec.x]
		_marking_rows[slot].set_item_text(0, "自动(%s)" % form_text)
		_marking_pattern_rows[slot].set_item_text(0, "自动(%s)" % MARKING_PATTERN_SHORT[spec.z])
		_marking_color_rows[slot].set_item_text(0, "自动(%s)" % MARKING_COLOR_SHORT[spec.y])


# @AI:FN <=_refresh_marking_auto_labels ; mirrors the mesh AUTO resolution, x=form y=color z=pattern
# @AI:INVARIANT interior slots are the right-lane index 1..n-1, negatives are group/curb/stop/crosswalk
func _auto_marking_spec(slot: int) -> Vector3i:
	return auto_marking_spec(_lanes, slot)


# @AI:FN <=_auto_marking_spec, selection_presenter.gd:_build_junction_markings ; lane list in, resolved spec out
func auto_marking_spec(lanes: Array[Lane], slot: int) -> Vector3i:
	if slot >= 1 and slot < lanes.size():
		var left := lanes[slot - 1]
		var right := lanes[slot]
		# @AI:WHY median flanks: opposing road directions turn the pair yellow, always single strand
		if Lane.is_median(left.kind) or Lane.is_median(right.kind):
			var left_flow := _nearest_lane_forward(lanes, slot - 1, -1)
			var right_flow := _nearest_lane_forward(lanes, slot, 1)
			var median_color := RoadEdge.MarkingColor.WHITE
			if left_flow >= 0 and right_flow >= 0 and left_flow != right_flow:
				median_color = RoadEdge.MarkingColor.YELLOW
			return Vector3i(RoadEdge.MarkingForm.SOLID, median_color, RoadEdge.MarkingPattern.SINGLE)
		if left.forward != right.forward:
			var forward := 0
			for lane in lanes:
				if lane.forward:
					forward += 1
			if mini(forward, lanes.size() - forward) >= 2:
				return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.DOUBLE)
			return Vector3i(RoadEdge.MarkingForm.DASH_4_6, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.SINGLE)
		if left.kind == Lane.Kind.BUS or right.kind == Lane.Kind.BUS:
			return Vector3i(RoadEdge.MarkingForm.DASH_4_6, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.SINGLE)
		if left.kind == Lane.Kind.BIKE or right.kind == Lane.Kind.BIKE:
			return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
		return Vector3i(RoadEdge.MarkingForm.DASH_2_4, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	if slot == RoadEdge.SLOT_CROSSWALK_A or slot == RoadEdge.SLOT_CROSSWALK_B:
		return Vector3i(RoadEdge.MarkingForm.AUTO, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)


# @AI:FN <=auto_marking_spec ; travel direction of the nearest non-median lane, -1 = none
func _nearest_lane_forward(lanes: Array[Lane], index: int, step: int) -> int:
	var i := index
	while i >= 0 and i < lanes.size():
		if not Lane.is_median(lanes[i].kind):
			return 1 if lanes[i].forward else 0
		i += step
	return -1


# @AI:FN <=_rebuild_marking_rows ; Chinese label per slot
func _marking_slot_label(slot: int) -> String:
	match slot:
		RoadEdge.SLOT_LANE_LEFT:
			return "车道组左缘线"
		RoadEdge.SLOT_LANE_RIGHT:
			return "车道组右缘线"
		RoadEdge.SLOT_CURB_LEFT:
			return "左路缘线"
		RoadEdge.SLOT_CURB_RIGHT:
			return "右路缘线"
		RoadEdge.SLOT_STOP_LINE:
			return "停止线"
		RoadEdge.SLOT_CROSSWALK_A:
			return "人行横道(起点端)"
		RoadEdge.SLOT_CROSSWALK_B:
			return "人行横道(终点端)"
	return "车道分界 %02d" % slot


# @AI:FN <=marking_popup.gd:_open_marking_popup ; public slot name for the popup title
func marking_label(slot: int) -> String:
	return _marking_slot_label(slot)


# @AI:BLOCK tags=popup,inspector,drag
# @AI:FN <=marking_popup.gd:_open_marking_popup ; small panel beside the cursor, no title
# @AI:WHY title removed: the row/slot already identifies the paint, the panel stays compact
# @AI:WHY crosswalk mode: a zebra only owns colour + band length, no form/pattern/curve
func open_marking_popup(pos: Vector2, _title: String, form: int, pattern: int, color: int, percent: float, can_delete := true, is_crosswalk := false, length := RoadEdge.DEFAULT_CROSSWALK_LENGTH) -> void:
	if _popup == null:
		return
	_is_syncing = true
	_popup_form.select(clampi(form, 0, RoadEdge.MARKING_FORM_COUNT - 1))
	_popup_pattern.select(clampi(pattern, 0, RoadEdge.MARKING_PATTERN_COUNT - 1))
	_popup_color.select(clampi(color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	_popup_curve.value = clampf(percent, LINE_CURVE_MIN, LINE_CURVE_MAX)
	_popup_length.set_value(length, false)
	_is_syncing = false
	_popup_form.visible = not is_crosswalk
	_popup_pattern.visible = not is_crosswalk
	_popup_curve_head.visible = not is_crosswalk
	_popup_curve.visible = not is_crosswalk
	_popup_length_row.visible = is_crosswalk
	_popup_curve_value.text = "%d %%" % int(_popup_curve.value)
	_popup_delete.text = "隐藏斑马线" if is_crosswalk else "删除标线"
	_popup_delete.visible = can_delete
	_popup_drag = false
	_popup.visible = true
	_popup.reset_size()
	_popup.position = _stack_local(pos)
	_clamp_popup()
	# @AI:WHY auto switch: the edited slot belongs to the marking rows, no manual tab hunt
	_switch_tab(Tab.MARKINGS)


# @AI:FN <=main.gd selection/tool changes ; hide the quick editor
func close_marking_popup() -> void:
	if _popup != null:
		_popup.visible = false
	_popup_drag = false


# @AI:FN <=popup gui_input ; press on blank popup area drags the panel
func _on_popup_gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index != MOUSE_BUTTON_LEFT:
		return
	if button.pressed:
		var hovered := get_viewport().gui_get_hovered_control()
		# @AI:WHY interactive child owns the click: dropdowns/sliders must not move the panel
		if hovered != null and hovered != _popup and _popup.is_ancestor_of(hovered) and _is_interactive(hovered):
			return
		_popup_drag = true
		_popup_drag_offset = _popup.position - _stack_local(get_viewport().get_mouse_position())
		_popup.move_to_front()
		_popup.accept_event()
	else:
		_popup_drag = false


# @AI:FN engine global input ; motion outside the popup keeps dragging it
func _input(event: InputEvent) -> void:
	if not _popup_drag:
		return
	if event is InputEventMouseMotion:
		_popup.position = _stack_local(get_viewport().get_mouse_position()) + _popup_drag_offset
		_clamp_popup()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_LEFT and not button.pressed:
			_popup_drag = false
			get_viewport().set_input_as_handled()


# @AI:FN <=popup open/drag ; viewport mouse -> stack local, includes the CanvasLayer scale
# @AI:WHY transform_with_canvas: the HUD canvas layer is scaled, plain global transform drops that
func _stack_local(mouse_viewport: Vector2) -> Vector2:
	var parent := _popup.get_parent() as Control
	if parent == null:
		return mouse_viewport
	return parent.get_global_transform_with_canvas().affine_inverse() * mouse_viewport


# @AI:FN <=marking_popup.gd:_on_popup_curve_changed ; mirror the percent on both curve widgets
func set_line_curve(percent: float) -> void:
	if _line_curve_slider == null:
		return
	var clamped := clampf(percent, LINE_CURVE_MIN, LINE_CURVE_MAX)
	_is_syncing = true
	_line_curve_slider.value = clamped
	_popup_curve.value = clamped
	_is_syncing = false
	_line_curve_value.text = "%d %%" % int(clamped)
	_popup_curve_value.text = "%d %%" % int(clamped)


# @AI:FN <=open_marking_popup ; keep the popup fully on screen
func _clamp_popup() -> void:
	var view := _hud_view_size()
	var limit := (view - _popup.size).max(Vector2.ZERO)
	_popup.position = _popup.position.clamp(Vector2.ZERO, limit)


# @AI:FN <=popup delete button ; main removes the hovered paint
func _on_popup_delete_pressed() -> void:
	marking_popup_delete_requested.emit()


# @AI:FN <=popup form dropdown ; index == RoadEdge.MarkingForm
func _on_popup_form_selected(index: int) -> void:
	if _is_syncing:
		return
	marking_popup_form_changed.emit(index)


# @AI:FN <=popup pattern dropdown ; index == RoadEdge.MarkingPattern
func _on_popup_pattern_selected(index: int) -> void:
	if _is_syncing:
		return
	marking_popup_pattern_changed.emit(index)


# @AI:FN <=popup colour dropdown ; index == RoadEdge.MarkingColor
func _on_popup_color_selected(index: int) -> void:
	if _is_syncing:
		return
	marking_popup_color_changed.emit(index)


# @AI:FN <=popup curve slider ; label always updates, emit gated by sync
func _on_popup_curve_slider(value: float) -> void:
	_popup_curve_value.text = "%d %%" % int(value)
	if _is_syncing:
		return
	marking_popup_curve_changed.emit(value)


# @AI:FN <=popup zebra length field ; gated emit, one graph write per change
func _on_popup_length_changed(value: float) -> void:
	if _is_syncing:
		return
	marking_popup_length_changed.emit(value)


# @AI:FN <=marking OptionButton ; main.gd writes the override into RoadEdge
func _on_marking_form_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_forms[slot] = index
	marking_form_changed.emit(slot, index)


# @AI:FN <=marking pattern OptionButton ; index == RoadEdge.MarkingPattern
func _on_marking_pattern_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_patterns[slot] = index
	marking_pattern_changed.emit(slot, index)


# @AI:FN <=marking colour OptionButton ; index == RoadEdge.MarkingColor
func _on_marking_color_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_colors[slot] = index
	marking_color_changed.emit(slot, index)


# @AI:FN <=line form OptionButton ; index == RoadEdge.MarkingForm
func _on_line_form_selected(index: int) -> void:
	if _is_syncing:
		return
	line_form_changed.emit(index)


# @AI:FN <=line pattern OptionButton ; index == RoadEdge.MarkingPattern
func _on_line_pattern_selected(index: int) -> void:
	if _is_syncing:
		return
	_line_pattern = index
	line_pattern_changed.emit(index)


# @AI:FN <=line colour OptionButton ; index == RoadEdge.MarkingColor
func _on_line_color_selected(index: int) -> void:
	if _is_syncing:
		return
	_line_color = index
	line_color_changed.emit(index)


# @AI:FN <=line curve slider ; percent of the chord used by the bezier handles
func _on_line_curve_slider(value: float) -> void:
	_line_curve_value.text = "%d %%" % int(value)
	if _is_syncing:
		return
	line_curve_changed.emit(value)
