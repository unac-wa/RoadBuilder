class_name HudMarkingPage
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_marking_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,marking_bus.gd,session_bus.gd,lane_bus.gd|callers=hud.gd,main_base.gd|risk=3
#@ai:tags=hud,marking,marking.row,road.paint,highlight,hover,auto.spec,lane.count,row.pool
# @AI:INVARIANT marking row index == RoadEdge slot id; option index == enum value
# @AI:INVARIANT _is_syncing guards every programmatic write: mirroring never echoes intent
# @AI:WHY pool: creating dozens of controls per click cost ~50ms; now only visibility changes
# @AI:BLOCK tags=marking,paint,row

# @AI:VAR scene nodes: the page body lives in hud_inspector_card.tscn
var _section: VBoxContainer
var _box: VBoxContainer

# @AI:VAR pooled rows and their pickers, keyed by slot
var _row_pool: Dictionary[int, HBoxContainer] = {}
var _rows: Dictionary[int, OptionButton] = {}
var _pattern_rows: Dictionary[int, OptionButton] = {}
var _color_rows: Dictionary[int, OptionButton] = {}

# @AI:VAR mirror of the selected edge: owned copy so UI edits are local until emitted
var _forms: Dictionary = {}
var _patterns: Dictionary = {}
var _colors: Dictionary = {}
var _lanes: Array[Lane] = []
var _lane_count := 0
var _crosswalk_a := false
var _crosswalk_b := false

# @AI:VAR last hovered slot, 0 means nothing hovered
var _hover := 0


# @AI:BLOCK tags=build,section
# @AI:FN <=hud.gd:_attach_blocks ; build the road paint list, then listen to the buses
func build() -> void:
	_section = VBoxContainer.new()
	_section.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	add_child(_section)
	var body := HudStyle.collapsible_section(_section, "路段标线")
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0.0, HudStyle.MARKING_SCROLL_HEIGHT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(scroll)
	_box = VBoxContainer.new()
	_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	scroll.add_child(_box)
	hud.marking_bus.markings_changed.connect(_on_markings_changed)
	hud.session_bus.selection_mode_changed.connect(_on_selection_mode)
	# @AI:WHY lane bus: AUTO items resolve against the selected edge lane list
	hud.lane_bus.lanes_changed.connect(_on_lanes_changed)
	_rebuild_rows()


# @AI:BLOCK tags=marking.api,row
# @AI:FN <=marking_bus.markings_changed ; mirror edge forms/patterns/colours for the selected edge
func _on_markings_changed(forms: Dictionary, patterns: Dictionary, colors: Dictionary, lane_count: int, crosswalk_a: bool, crosswalk_b: bool) -> void:
	_forms = forms.duplicate()
	_patterns = patterns.duplicate()
	_colors = colors.duplicate()
	_sync_shape(lane_count, crosswalk_a, crosswalk_b)
	_is_syncing = true
	for slot in _rows:
		_rows[slot].select(_forms.get(slot, RoadEdge.MarkingForm.AUTO))
	for slot in _pattern_rows:
		_pattern_rows[slot].select(_patterns.get(slot, RoadEdge.MarkingPattern.AUTO))
	for slot in _color_rows:
		_color_rows[slot].select(_colors.get(slot, RoadEdge.MarkingColor.AUTO))
	_is_syncing = false
	_refresh_auto_labels()


# @AI:FN <=lane_bus.lanes_changed ; lane list drives the AUTO label resolution
func _on_lanes_changed(group: LaneGroup, _selected: int) -> void:
	if group == null:
		return
	_lanes = group.lanes
	_refresh_auto_labels()


# @AI:FN <=session_bus.selection_mode_changed ; a junction has no road paint list
func _on_selection_mode(mode: int) -> void:
	visible = mode == RoadHUD.SelectionMode.ROAD


# @AI:FN <=_on_markings_changed ; boundary rows follow lanes, crosswalk rows follow flags
func _sync_shape(count: int, crosswalk_a: bool, crosswalk_b: bool) -> void:
	if count == _lane_count and crosswalk_a == _crosswalk_a and crosswalk_b == _crosswalk_b:
		return
	_lane_count = count
	_crosswalk_a = crosswalk_a
	_crosswalk_b = crosswalk_b
	_rebuild_rows()


# @AI:FN <=_sync_shape, build ; pool rows, never free them
# @AI:HAZARD boundary slots are lane indexes: adding/removing a lane shifts their meaning
func _rebuild_rows() -> void:
	var slots := _slots()
	var order := 0
	for slot in slots:
		var row: HBoxContainer = _row_pool.get(slot)
		if row == null:
			row = _create_row(slot)
			_row_pool[slot] = row
			_box.add_child(row)
		_box.move_child(row, order)
		row.visible = true
		order += 1
	for slot in _row_pool:
		if not slots.has(slot):
			_row_pool[slot].visible = false
	if _hover != 0 and not slots.has(_hover):
		_hover = 0
		hud.marking_bus.marking_hovered.emit(0)
	_apply_hover()
	_refresh_auto_labels()


# @AI:FN <=_rebuild_rows ; paintable slots for the current lane count
func _slots() -> PackedInt32Array:
	var slots: PackedInt32Array = []
	for i in range(1, _lane_count):
		slots.append(i)
	slots.append(RoadEdge.SLOT_LANE_LEFT)
	slots.append(RoadEdge.SLOT_LANE_RIGHT)
	slots.append(RoadEdge.SLOT_CURB_LEFT)
	slots.append(RoadEdge.SLOT_CURB_RIGHT)
	slots.append(RoadEdge.SLOT_STOP_LINE)
	if _crosswalk_a:
		slots.append(RoadEdge.SLOT_CROSSWALK_A)
	if _crosswalk_b:
		slots.append(RoadEdge.SLOT_CROSSWALK_B)
	return slots


# @AI:FN <=_create_row ; one shared form + pattern + colour picker row
# @AI:RETURN [form, pattern, colour] so callers only wire their own signals
func _make_pickers(row: HBoxContainer, form: int, pattern: int, color: int) -> Array[OptionButton]:
	var form_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingForm
	HudStyle.fill_marking_form_option(form_option)
	form_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form_option.custom_minimum_size = Vector2(HudStyle.MARKING_FORM_MIN_WIDTH, 0.0)
	form_option.select(clampi(form, 0, RoadEdge.MARKING_FORM_COUNT - 1))
	# @AI:WHY PASS: the dropdown keeps clicks but must not swallow row hover
	form_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(form_option)
	var pattern_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingPattern
	HudStyle.fill_marking_pattern_option(pattern_option)
	pattern_option.custom_minimum_size = Vector2(HudStyle.MARKING_PATTERN_WIDTH, 0.0)
	pattern_option.select(clampi(pattern, 0, RoadEdge.MARKING_PATTERN_COUNT - 1))
	pattern_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(pattern_option)
	var color_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingColor
	HudStyle.fill_marking_color_option(color_option)
	color_option.custom_minimum_size = Vector2(HudStyle.MARKING_COLOR_WIDTH, 0.0)
	color_option.select(clampi(color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	color_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(color_option)
	var pickers: Array[OptionButton] = [form_option, pattern_option, color_option]
	return pickers


# @AI:FN <=_rebuild_rows first sight of a slot ; shared pickers + hover/click wiring
func _create_row(slot: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	var pickers := _make_pickers(row,
		_forms.get(slot, RoadEdge.MarkingForm.AUTO),
		_patterns.get(slot, RoadEdge.MarkingPattern.AUTO),
		_colors.get(slot, RoadEdge.MarkingColor.AUTO))
	var option := pickers[0]
	option.item_selected.connect(_on_form_selected.bind(slot))
	option.mouse_entered.connect(_on_hover.bind(slot))
	option.mouse_exited.connect(_on_unhover.bind(slot))
	row.mouse_entered.connect(_on_hover.bind(slot))
	row.mouse_exited.connect(_on_unhover.bind(slot))
	_rows[slot] = option
	var pattern_option := pickers[1]
	pattern_option.item_selected.connect(_on_pattern_selected.bind(slot))
	pattern_option.mouse_entered.connect(_on_hover.bind(slot))
	pattern_option.mouse_exited.connect(_on_unhover.bind(slot))
	_pattern_rows[slot] = pattern_option
	var color_option := pickers[2]
	color_option.item_selected.connect(_on_color_selected.bind(slot))
	color_option.mouse_entered.connect(_on_hover.bind(slot))
	color_option.mouse_exited.connect(_on_unhover.bind(slot))
	_color_rows[slot] = color_option
	return row


# @AI:BLOCK tags=marking.hover,highlight
# @AI:FN <=row hover ; forwards hover so main.gd highlights that painted slot
func _on_hover(slot: int) -> void:
	if _hover == slot:
		return
	_hover = slot
	_apply_hover()
	hud.marking_bus.marking_hovered.emit(slot)


# @AI:FN <=row exit ; deferred clear survives the row -> dropdown hand-off
func _on_unhover(slot: int) -> void:
	call_deferred("_drop_hover", slot)


# @AI:WHY rect test instead of a plain clear: entering the OptionButton fires the row exit first
func _drop_hover(slot: int) -> void:
	if _hover != slot:
		return
	var option := _rows.get(slot) as OptionButton
	if option != null:
		var row := option.get_parent() as Control
		if row != null and row.get_global_rect().has_point(row.get_global_mouse_position()):
			return
	_hover = 0
	_apply_hover()
	hud.marking_bus.marking_hovered.emit(0)


# @AI:FN <=hud.gd:highlight_marking_row paint hover ; 3D -> HUD, style without re-emitting
func highlight_row(slot: int) -> void:
	if _hover == slot:
		return
	_hover = slot
	_apply_hover()


# @AI:FN <=_on_hover, _drop_hover, highlight_row ; restyle every row
func _apply_hover() -> void:
	for slot in _rows:
		_style_row(slot, slot == _hover)


# @AI:FN <=_style_row ; row tint marks the active slot
func _tint_option(option: OptionButton, active: bool) -> void:
	if option == null:
		return
	option.modulate = HudStyle.COLOR_ROW_ACTIVE_TINT if active else Color.WHITE


# @AI:FN <=_apply_hover ; label colour + option tint mark the active slot
func _style_row(slot: int, active: bool) -> void:
	var option := _rows.get(slot) as OptionButton
	if option == null:
		return
	var row := option.get_parent() as Control
	if row != null and row.get_child_count() > 0:
		var name_label := row.get_child(0) as Label
		if name_label != null:
			name_label.add_theme_color_override("font_color", HudStyle.COLOR_ROW_ACTIVE if active else HudStyle.COLOR_ROW_LABEL)
	_tint_option(option, active)
	_tint_option(_pattern_rows.get(slot) as OptionButton, active)
	_tint_option(_color_rows.get(slot) as OptionButton, active)


# @AI:BLOCK tags=marking.emit
# @AI:FN <=form dropdown ; index == RoadEdge.MarkingForm
func _on_form_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_forms[slot] = index
	hud.marking_bus.marking_form_changed.emit(slot, index)


# @AI:FN <=pattern dropdown ; index == RoadEdge.MarkingPattern
func _on_pattern_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_patterns[slot] = index
	hud.marking_bus.marking_pattern_changed.emit(slot, index)


# @AI:FN <=colour dropdown ; index == RoadEdge.MarkingColor
func _on_color_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_colors[slot] = index
	hud.marking_bus.marking_color_changed.emit(slot, index)


# @AI:BLOCK tags=marking.auto.spec
# @AI:FN <=_rebuild_rows, _on_lanes_changed ; AUTO item shows the resolved spec
# @AI:WHY labels stay on item 0: the dropdown index must remain == MarkingForm
func _refresh_auto_labels() -> void:
	for slot in _rows:
		var spec := _auto_spec(slot)
		var form_text := "斑马线" if spec.x == RoadEdge.MarkingForm.AUTO else HudStyle.MARKING_FORM_SHORT[spec.x]
		_rows[slot].set_item_text(0, "自动(%s)" % form_text)
		_pattern_rows[slot].set_item_text(0, "自动(%s)" % HudStyle.MARKING_PATTERN_SHORT[spec.z])
		_color_rows[slot].set_item_text(0, "自动(%s)" % HudStyle.MARKING_COLOR_SHORT[spec.y])


# @AI:FN <=_refresh_auto_labels ; mirrors the mesh AUTO resolution, x=form y=color z=pattern
func _auto_spec(slot: int) -> Vector3i:
	return auto_marking_spec(_lanes, slot)


# @AI:FN <=_auto_spec, hud.gd:auto_marking_spec ; lane list in, resolved spec out
# @AI:INVARIANT interior slots are the right-lane index 1..n-1, negatives are group/curb/stop/crosswalk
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


# @AI:BLOCK tags=marking.label
# @AI:FN <=hud.gd:marking_label ; Chinese label per slot
func marking_label(slot: int) -> String:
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
