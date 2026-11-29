class_name RoadHUDEditor
extends RoadHUDBase

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part2_editors|extends=hud_base.gd|deps=hud_base.gd,lane.gd,road_edge.gd,junction_arm_row.gd,junction_marking_entry.gd,save_slot.gd,save_confirm_button.gd|next=hud.gd|risk=2
#@ai:split=part2/3|next=hud.gd
#@ai:tags=hud,lane.editor,marking.editor,junction.marking,popup,highlight,save.slot,storage
# @AI:INVARIANT _is_syncing guards all programmatic writes here; see hud_base.gd


# @AI:FN <=row rebuilds, clears ; drop every child so the pool can rebuild it
func _free_children(box: Node) -> void:
	for child in box.get_children():
		box.remove_child(child)
		child.queue_free()


# @AI:BLOCK tags=lane.editor,lane.buttons
# @AI:FN rebuild from _lanes mirror; destroys buttons because lane count changed
func _rebuild_lane_buttons() -> void:
	_free_children(_lane_buttons_box)
	_lane_buttons.clear()
	_lane_row_remove_buttons.clear()
	_lane_row_arrow_buttons.clear()
	# @AI:WHY before the early return: a stale hover must not relight on the next selection
	if _hover_lane != -1:
		_hover_lane = -1
		lane_hovered.emit(-1)
	if _lanes.is_empty():
		return
	var group := ButtonGroup.new()
	for i in _lanes.size():
		var lane := _lanes[i]
		# @AI:VAR row = red x delete button + full-width lane toggle
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
		_lane_buttons_box.add_child(row)
		var remove := Button.new()
		remove.text = "x"
		remove.tooltip_text = "删除该车道"
		remove.theme_type_variation = &"DangerButton"
		remove.custom_minimum_size = Vector2(LANE_DELETE_WIDTH, LANE_BUTTON_HEIGHT)
		remove.add_theme_font_size_override("font_size", FONT_SMALL)
		remove.disabled = _lanes.size() <= 1
		remove.pressed.connect(_on_lane_row_remove_pressed.bind(i))
		row.add_child(remove)
		_lane_row_remove_buttons.append(remove)
		var button := Button.new()
		button.text = _lane_text(i, lane)
		button.toggle_mode = true
		button.button_group = group
		button.alignment = HORIZONTAL_ALIGNMENT_LEFT
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.custom_minimum_size = Vector2(0.0, LANE_BUTTON_HEIGHT)
		button.add_theme_font_size_override("font_size", FONT_BUTTON)
		button.button_pressed = i == _selected_lane
		button.pressed.connect(_on_lane_button_pressed.bind(i))
		# @AI:WHY hover feeds the 3D cyan band: hovering the row must not change selection
		button.mouse_entered.connect(_on_lane_hover.bind(i))
		button.mouse_exited.connect(_on_lane_unhover.bind(i))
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
		arrow.disabled = Lane.is_median(lane.kind)
		arrow.selected = Lane.clamp_arrow(lane.arrow)
		arrow.item_selected.connect(_on_lane_row_arrow_selected.bind(i))
		row.add_child(arrow)
		_lane_row_arrow_buttons.append(arrow)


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


# @AI:FN <=main_ui.gd:_update_info road branch ; edge owns the bike strip retreat values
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



# @AI:BLOCK tags=lane.api
# @AI:FN <=main_ui.gd:_update_info, _on_lane_add_requested, _on_lane_remove_requested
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


# @AI:FN <=main_ui.gd:_update_info node/none branch ; drop lane mirror and reset widgets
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


# @AI:FN <=main_ui.gd:_update_info, _on_setting_changed ; field follows edge width silently
func set_road_width(width: float) -> void:
	_road_width = width
	_width_field.set_value(width)
	_refresh_lane_total()


# @AI:FN <=main_ui.gd:_update_info ; pushes edge/default approach solid length
func set_stop_solid_length(value: float) -> void:
	_is_syncing = true
	_stop_solid_field.set_value(value)
	_is_syncing = false


# @AI:FN <=main_ui.gd:_update_info ; pushes edge lane group offset
func set_lane_offset(value: float) -> void:
	_is_syncing = true
	_lane_offset_field.set_value(value)
	_is_syncing = false



# @AI:BLOCK tags=marking.api,row
# @AI:FN <=main_ui.gd:_update_info ; mirror edge forms/patterns/colours for the selected edge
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


# @AI:FN <=_auto_marking_spec, main_ui.gd:_build_junction_markings ; lane list in, resolved spec out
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


# @AI:FN <=main_ui.gd:_open_marking_popup ; public slot name for the popup title
func marking_label(slot: int) -> String:
	return _marking_slot_label(slot)



# @AI:BLOCK tags=popup,inspector,drag
# @AI:FN <=main_ui.gd:_open_marking_popup ; small panel beside the cursor, no title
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


# @AI:FN <=main_ui.gd:_on_popup_curve_changed ; mirror the percent on both curve widgets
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



# @AI:FN <=set_junction_markings, set_crosswalk_rows ; row identity is the key order
func _keys_match(keys: Array[String], previous: Array[String]) -> bool:
	if keys.size() != previous.size():
		return false
	for i in keys.size():
		if keys[i] != previous[i]:
			return false
	return true


# @AI:BLOCK tags=junction.marking,row
# @AI:FN <=main_ui.gd:_update_info junction branch ; rows are custom links + crosswalks of this node
# @AI:INVARIANT road slot paint never enters this list: it is not removable here
func set_junction_markings(entries: Array[JunctionMarkingEntry]) -> void:
	var keys: Array[String] = []
	for entry in entries:
		keys.append(entry.key)
	var same := _keys_match(keys, _junction_marking_keys)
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


# @AI:FN <=main_ui.gd:_update_info road/none branch ; drop per-arm rows
func clear_junction_markings() -> void:
	_junction_marking_keys.clear()
	_junction_auto_specs.clear()
	_junction_marking_rows.clear()
	_junction_marking_pattern_rows.clear()
	_junction_marking_color_rows.clear()
	_free_children(_junction_marking_box)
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


# @AI:FN <=main_ui.gd:_update_info junction branch ; crosswalk rows: band length + colour
func set_crosswalk_rows(entries: Array[CrosswalkEntry]) -> void:
	if _crosswalk_box == null:
		return
	var keys: Array[String] = []
	for entry in entries:
		keys.append(entry.key)
	var same := _keys_match(keys, _crosswalk_keys)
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


# @AI:FN <=main_ui.gd:_update_info road/none branch ; drop crosswalk rows
func clear_crosswalk_rows() -> void:
	if _crosswalk_box == null:
		return
	_crosswalk_keys.clear()
	_crosswalk_length_rows.clear()
	_crosswalk_color_rows.clear()
	_crosswalk_rows.clear()
	_free_children(_crosswalk_box)


# @AI:FN <=set_crosswalk_rows ; length field + unit + colour dropdown, two arms per grid row
func _rebuild_crosswalk_rows(entries: Array[CrosswalkEntry]) -> void:
	_free_children(_crosswalk_box)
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
		var unit := _label("m", FONT_SMALL, COLOR_MUTED)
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
	_free_children(_junction_marking_box)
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



# @AI:BLOCK tags=lane.preset,storage
# @AI:FN <=_ready, save/delete, option switch ; reload the stored list, item 0 = new preset
# @AI:INVARIANT dropdown item 0 is the create entry: saving never needs a free slot in advance
func _reload_presets(select_index: int = -1) -> void:
	if _preset_option == null:
		return
	_abort_preset_confirms()
	_presets = LanePreset.load_all()
	_is_syncing = true
	_preset_option.clear()
	_preset_option.add_item("+ 新建预设位")
	for preset in _presets:
		_preset_option.add_item(preset.name)
	_preset_option.disabled = false
	_preset_option.select(_preset_position(select_index))
	_is_syncing = false
	_refresh_preset_buttons()


# @AI:FN <=_reload_presets ; dropdown position of a preset index, 0 for the create entry
func _preset_position(preset_index: int) -> int:
	if preset_index < 0 or preset_index >= _presets.size():
		return 0
	return preset_index + 1


# @AI:FN <=_on_preset_save_pressed, _on_preset_apply_pressed, _on_preset_delete_pressed ; -1 = create entry
func _selected_preset_index() -> int:
	var position := _preset_option.selected
	if position <= 0 or position > _presets.size():
		return -1
	return position - 1


# @AI:FN <=_refresh_lane_controls, _reload_presets, _on_preset_option_selected ; saved edge + picked preset
func _refresh_preset_buttons() -> void:
	if _preset_save == null:
		return
	var has_preset := _selected_preset_index() >= 0
	_preset_save.set_enabled(not _lanes.is_empty())
	_preset_save.set_action("覆盖" if has_preset else "保存", has_preset)
	_preset_apply.disabled = not has_preset
	_preset_delete.set_enabled(has_preset)
	if not has_preset:
		_abort_preset_confirms()


# @AI:FN <=_reload_presets, _on_preset_option_selected ; drop pending confirms
func _abort_preset_confirms() -> void:
	if _preset_save != null:
		_preset_save.abort()
	if _preset_delete != null:
		_preset_delete.abort()


# @AI:FN <=preset dropdown ; switching presets aborts pending confirms and mirrors the stored name
func _on_preset_option_selected(_position: int) -> void:
	if _is_syncing:
		return
	_abort_preset_confirms()
	var index := _selected_preset_index()
	_preset_name.text = _presets[index].name if index >= 0 else ""
	_refresh_preset_buttons()


# @AI:FN <=preset save button ; snapshot the HUD mirror, overwrite replaces the picked preset in place
func _on_preset_save_pressed() -> void:
	if _lanes.is_empty():
		return
	var index := _selected_preset_index()
	var typed := _preset_name.text.strip_edges()
	var preset := LanePreset.new()
	if index >= 0 and not typed.is_empty():
		preset.name = typed
	elif index >= 0:
		preset.name = _presets[index].name
		# @AI:WHY empty field on overwrite: keep the stored name instead of renaming to a placeholder
	for lane in _lanes:
		preset.lanes.append(lane.copy())
	preset.speeds = _lane_speeds.duplicate()
	preset.forms = _marking_forms.duplicate()
	preset.patterns = _marking_patterns.duplicate()
	preset.colors = _marking_colors.duplicate()
	if preset.name.is_empty():
		preset.name = "预设 %d" % (_presets.size() + 1)
	if index >= 0:
		_presets[index] = preset
	else:
		_presets.append(preset)
		index = _presets.size() - 1
	LanePreset.save_all(_presets)
	_preset_name.text = ""
	_reload_presets(index)


# @AI:FN <=preset apply button ; main writes the preset into the selected edge
func _on_preset_apply_pressed() -> void:
	var index := _selected_preset_index()
	if index < 0:
		return
	lane_preset_apply_requested.emit(_presets[index])


# @AI:FN <=_preset_delete confirmed ; drop by index and rewrite the whole file
func _on_preset_delete_pressed() -> void:
	var index := _selected_preset_index()
	if index < 0:
		return
	_presets.remove_at(index)
	LanePreset.save_all(_presets)
	_reload_presets(clampi(index, 0, maxi(_presets.size() - 1, 0)))



# @AI:BLOCK tags=save.slot,storage,new.slot
# @AI:FN <=hud.gd:_ready ; collapsible slot block: name + save, then slot pick + load/delete
func _make_save_section(parent: VBoxContainer) -> void:
	var body := _collapsible_section(parent, "存档 / 读档", null, false)
	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	body.add_child(name_row)
	_save_name = LineEdit.new()
	_save_name.placeholder_text = "存档名称"
	_save_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_row.add_child(_save_name)
	# @AI:VAR save/overwrite: plain save commits at once, overwrite asks for the confirm flow
	_save_action = SaveConfirmButton.new()
	_save_action.set_action_tooltip("保存为新档位\n选中已有档位时变为覆盖")
	name_row.add_child(_save_action)
	_save_action.confirmed.connect(_on_save_pressed)
	var slot_row := HBoxContainer.new()
	slot_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	body.add_child(slot_row)
	_save_option = OptionButton.new()
	_save_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_save_option.fit_to_longest_item = false
	_save_option.clip_text = true
	slot_row.add_child(_save_option)
	_save_option.item_selected.connect(_on_save_option_selected)
	_save_load_button = Button.new()
	_save_load_button.text = "读取"
	_save_load_button.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	slot_row.add_child(_save_load_button)
	_save_load_button.pressed.connect(_on_load_pressed)
	# @AI:VAR delete: countdown 2..1 then yes/no, the first click never deletes
	_save_delete = SaveConfirmButton.new()
	_save_delete.set_action("删除", true)
	_save_delete.set_action_tooltip("删除选中档位")
	slot_row.add_child(_save_delete)
	_save_delete.confirmed.connect(_on_slot_delete_pressed)
	reload_saves()


# @AI:FN <=_make_save_section, main_ui save/delete handlers ; rebuild the dropdown, item 0 = new slot
# @AI:INVARIANT dropdown item 0 is the create entry: saving never needs a free slot in advance
func reload_saves(select_index: int = -1) -> void:
	if _save_option == null:
		return
	_abort_confirms()
	_is_syncing = true
	_slots = SaveSlot.list_all()
	_save_option.clear()
	_save_option.add_item("+ 新建存档位")
	for slot in _slots:
		_save_option.add_item(slot.name)
		_save_option.set_item_tooltip(_save_option.item_count - 1, "档位 %d · %d 节点 %d 路段" % [slot.index, slot.node_count, slot.edge_count])
	_save_option.select(_slot_position(select_index))
	_is_syncing = false
	_refresh_save_buttons()


# @AI:FN <=reload_saves ; dropdown position of a slot id, 0 for the create entry
func _slot_position(slot_index: int) -> int:
	for i in _slots.size():
		if _slots[i].index == slot_index:
			return i + 1
	return 0


# @AI:FN <=_on_save_pressed, _on_load_pressed, _on_slot_delete_pressed, _refresh_save_buttons ; 0 = create entry
func _selected_slot_index() -> int:
	var position := _save_option.selected
	if position <= 0 or position > _slots.size():
		return 0
	return _slots[position - 1].index


# @AI:FN <=_on_save_option_selected ; the picked slot row, null on the create entry
func _selected_slot() -> SaveSlot:
	var slot_index := _selected_slot_index()
	if slot_index <= 0:
		return null
	for slot in _slots:
		if slot.index == slot_index:
			return slot
	return null


# @AI:FN <=reload_saves, _on_save_option_selected ; an existing slot swaps save to overwrite
func _refresh_save_buttons() -> void:
	if _save_action == null:
		return
	var has_slot := _selected_slot_index() > 0
	_save_action.set_action("覆盖" if has_slot else "保存", has_slot)
	_save_load_button.disabled = not has_slot
	_save_delete.set_enabled(has_slot)
	if not has_slot:
		_abort_confirms()


# @AI:FN <=_save_action confirmed ; new slot commits at once, overwrite only after yes
func _on_save_pressed() -> void:
	if _is_syncing:
		return
	save_requested.emit(_selected_slot_index(), _save_name.text.strip_edges())


# @AI:FN <=load button ; main rebuilds graph + defaults + camera + gates
func _on_load_pressed() -> void:
	if _is_syncing:
		return
	var slot_index := _selected_slot_index()
	if slot_index > 0:
		load_requested.emit(slot_index)


# @AI:FN <=_save_delete confirmed ; main erases the section once the user pressed yes
func _on_slot_delete_pressed() -> void:
	if _is_syncing:
		return
	var slot_index := _selected_slot_index()
	if slot_index > 0:
		slot_delete_requested.emit(slot_index)


# @AI:FN <=reload_saves, _on_save_option_selected, _refresh_save_buttons ; drop pending confirms
func _abort_confirms() -> void:
	if _save_action != null:
		_save_action.abort()
	if _save_delete != null:
		_save_delete.abort()


# @AI:FN <=slot dropdown ; switching slots aborts pending confirms and mirrors the base name
func _on_save_option_selected(_position: int) -> void:
	if _is_syncing:
		return
	_abort_confirms()
	var slot := _selected_slot()
	# @AI:WHY base name only: the date suffix is storage metadata, editing it back in would stack dates
	_save_name.text = slot.name.get_slice(SaveSlot.NAME_SEPARATOR, 0).strip_edges() if slot != null else ""
	_refresh_save_buttons()


# @AI:FN <=main_ui.gd:_on_load_requested ; restore the build gate without emitting
func set_auto_junction(on: bool) -> void:
	_is_syncing = true
	_auto_junction_check.button_pressed = on
	_is_syncing = false
