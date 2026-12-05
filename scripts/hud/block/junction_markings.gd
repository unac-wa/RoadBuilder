class_name HudJunctionMarkings
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_junction_markings|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,junction_bus.gd,session_bus.gd,junction_marking_entry.gd,crosswalk_entry.gd,save_confirm_button.gd|callers=hud.gd,main_base.gd|risk=3
#@ai:tags=hud,junction,junction.marking,crosswalk,row,row.pool,row.budget,highlight,hover,clear.all,auto.label
# @AI:INVARIANT junction row key is "x:edge:slot" for crosswalks, "c:id" / "t:..." for custom and seam links
# @AI:INVARIANT row children: 0 form, 1 pattern, 2 colour, 3 remove
# @AI:INVARIANT _is_syncing guards every programmatic write: mirroring never echoes intent as user intent
# @AI:BUS emit=junction_bus.junction_marking_form_changed,junction_marking_pattern_changed,junction_marking_color_changed,junction_marking_hovered,junction_marking_remove_requested,junction_markings_clear_requested,crosswalk_length_changed,crosswalk_color_changed
# @AI:BUS listen=junction_bus.junction_markings_changed,junction_markings_cleared,crosswalk_rows_changed,crosswalk_rows_cleared ; session_bus.selection_mode_changed
# @AI:WHY pool + budget: one row owns three OptionButtons with static item lists, creating dozens in one frame froze the HUD for ~150ms

# @AI:VAR section body: the whole card section lives here, hidden outside a junction
var _section: VBoxContainer

# @AI:VAR paint list: pooled rows inside a fixed height scroll, key order follows the entry list
var _marking_box: VBoxContainer
var _pool: Array[HBoxContainer] = []
var _rows: Dictionary[String, OptionButton] = {}
var _pattern_rows: Dictionary[String, OptionButton] = {}
var _color_rows: Dictionary[String, OptionButton] = {}

# @AI:VAR mirror of the selected node: key order plus the resolved AUTO spec per row
var _keys: PackedStringArray = []
var _auto_specs: Dictionary[String, Vector3i] = {}
var _hover := ""

# @AI:VAR build token: a newer selection cancels the incremental build of the previous one
var _build_token := 0
# @AI:VAR pending flag: rows are still landing, a refresh must re-bind instead of trusting keys
var _build_pending := false

# @AI:VAR clear-all button: outside the scroll so it never scrolls away with the rows
var _clear: SaveConfirmButton

# @AI:VAR crosswalk rows: key -> widgets, two arms per grid row
var _crosswalk_box: GridContainer
var _crosswalk_rows: Dictionary[String, Control] = {}
var _crosswalk_length_rows: Dictionary[String, DragNumber] = {}
var _crosswalk_color_rows: Dictionary[String, OptionButton] = {}
var _crosswalk_keys: PackedStringArray = []

# @AI:VAR incremental row build budget per frame in microseconds
const ROW_BUILD_BUDGET_US := 4000


# @AI:BLOCK tags=build,section
# @AI:FN <=hud.gd:_attach_blocks ; build the junction paint + crosswalk lists, then listen to the buses
func build() -> void:
	_section = VBoxContainer.new()
	_section.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	add_child(_section)
	# @AI:WHY per arm slots: junction paint is stored on each connected edge, like road paint
	var body := HudStyle.collapsible_section(_section, "路口标线")
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0.0, HudStyle.MARKING_SCROLL_HEIGHT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	body.add_child(scroll)
	_marking_box = VBoxContainer.new()
	_marking_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_marking_box.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	scroll.add_child(_marking_box)
	_clear = SaveConfirmButton.new()
	_clear.set_action("清除所有", true)
	_clear.set_action_tooltip("清除本节点全部路口/过渡段标线,斑马线不受影响")
	_clear.custom_minimum_size = Vector2(0.0, HudStyle.CLEAR_BUTTON_HEIGHT)
	_clear.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_clear.visible = false
	body.add_child(_clear)
	_clear.confirmed.connect(func() -> void: hud.junction_bus.junction_markings_clear_requested.emit())
	# @AI:VAR crosswalk rows: child menu of 路口标线, per arm band length + colour
	var crosswalk_section := VBoxContainer.new()
	crosswalk_section.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	body.add_child(crosswalk_section)
	var crosswalk_body := HudStyle.collapsible_section(crosswalk_section, "斑马线")
	_crosswalk_box = GridContainer.new()
	_crosswalk_box.columns = 2
	_crosswalk_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_crosswalk_box.add_theme_constant_override("h_separation", HudStyle.LANE_ROW_SEPARATION)
	_crosswalk_box.add_theme_constant_override("v_separation", HudStyle.LANE_ROW_SEPARATION)
	crosswalk_body.add_child(_crosswalk_box)
	hud.junction_bus.junction_markings_changed.connect(_on_markings_changed)
	hud.junction_bus.junction_markings_cleared.connect(_on_markings_cleared)
	hud.junction_bus.crosswalk_rows_changed.connect(_on_crosswalk_changed)
	hud.junction_bus.crosswalk_rows_cleared.connect(_on_crosswalk_cleared)
	hud.session_bus.selection_mode_changed.connect(_on_selection_mode)


# @AI:BLOCK tags=junction.marking,row
# @AI:FN <=session_bus.selection_mode_changed ; junction paint only exists under a junction
func _on_selection_mode(mode: int) -> void:
	visible = mode == RoadHUD.SelectionMode.JUNCTION


# @AI:FN <=junction_bus.junction_markings_changed ; rows are custom links + crosswalks of this node
# @AI:INVARIANT road slot paint never enters this list: it is not removable here
func _on_markings_changed(entries: Array) -> void:
	var keys := PackedStringArray()
	for entry: JunctionMarkingEntry in entries:
		keys.append(entry.key)
	var same := HudUiFactory.keys_match(keys, _keys) and not _build_pending
	_abort_clear()
	_is_syncing = true
	_keys = keys
	_auto_specs.clear()
	for entry: JunctionMarkingEntry in entries:
		_auto_specs[entry.key] = entry.auto_spec
	if same:
		for entry: JunctionMarkingEntry in entries:
			_select(_rows.get(entry.key) as OptionButton, entry.form, RoadEdge.MARKING_FORM_COUNT)
			_select(_pattern_rows.get(entry.key) as OptionButton, entry.pattern, RoadEdge.MARKING_PATTERN_COUNT)
			_select(_color_rows.get(entry.key) as OptionButton, entry.color, RoadEdge.MARKING_COLOR_COUNT)
	else:
		_rebuild_rows(entries)
	_apply_auto_labels()
	_is_syncing = false
	_apply_hover()
	_refresh_clear_button()


# @AI:FN <=_on_markings_changed ; silent dropdown write, index clamped to the enum range
func _select(option: OptionButton, value: int, count: int) -> void:
	if option == null:
		return
	option.select(clampi(value, 0, count - 1))


# @AI:FN <=_on_markings_changed ; AUTO items show the resolved spec like the road rows
func _apply_auto_labels() -> void:
	for key in _rows:
		var spec: Vector3i = _auto_specs.get(key, Vector3i(-1, -1, -1))
		if spec.x < 0:
			continue
		_rows[key].set_item_text(0, "自动(%s)" % HudStyle.MARKING_FORM_SHORT[spec.x])
		var pattern_option := _pattern_rows.get(key) as OptionButton
		if pattern_option != null:
			pattern_option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_PATTERN_SHORT[spec.z])
		var color_option := _color_rows.get(key) as OptionButton
		if color_option != null:
			color_option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_COLOR_SHORT[spec.y])


# @AI:FN <=junction_bus.junction_markings_cleared ; drop per-arm rows, the pool stays alive
func _on_markings_cleared() -> void:
	_build_token += 1
	_build_pending = false
	_keys.clear()
	_auto_specs.clear()
	_rows.clear()
	_pattern_rows.clear()
	_color_rows.clear()
	for row in _pool:
		row.visible = false
	_hover = ""
	_refresh_clear_button()


# @AI:FN <=_on_markings_changed, _on_markings_cleared ; button follows the clearable row count
func _refresh_clear_button() -> void:
	var has_rows := not _keys.is_empty()
	_clear.visible = has_rows
	_clear.set_enabled(has_rows)
	if not has_rows:
		_clear.abort()


# @AI:FN <=_on_markings_changed, _rebuild_rows ; a pending confirm dies with its rows
func _abort_clear() -> void:
	_clear.abort()


# @AI:FN <=_on_markings_changed ; one row per custom link or crosswalk, key comes from main
func _rebuild_rows(entries: Array) -> void:
	_abort_clear()
	_build_token += 1
	_rows.clear()
	_pattern_rows.clear()
	_color_rows.clear()
	for i in range(entries.size(), _pool.size()):
		_pool[i].visible = false
	var built := _build_rows_budgeted(entries, 0)
	_build_pending = built < entries.size()
	if _build_pending:
		_build_rows_deferred(entries, built, _build_token)
	if _hover != "" and not _rows.has(_hover) and not _crosswalk_rows.has(_hover):
		_hover = ""


# @AI:FN <=_rebuild_rows, _build_rows_deferred ; bind rows until the frame budget dies
func _build_rows_budgeted(entries: Array, from: int) -> int:
	var deadline := Time.get_ticks_usec() + ROW_BUILD_BUDGET_US
	var i := from
	while i < entries.size():
		_bind_row(entries[i] as JunctionMarkingEntry, i)
		i += 1
		if Time.get_ticks_usec() >= deadline:
			break
	return i


# @AI:FN <=_rebuild_rows ; remaining rows land one small batch per frame
# @AI:INVARIANT token check: a newer selection must never be overwritten by this build
func _build_rows_deferred(entries: Array, from: int, token: int) -> void:
	var i := from
	while i < entries.size():
		if not is_inside_tree():
			return
		await get_tree().process_frame
		if token != _build_token:
			return
		i = _build_rows_budgeted(entries, i)
	_build_pending = false


# @AI:FN <=_build_rows_budgeted ; reuse the pooled row at this index or create it once
func _bind_row(entry: JunctionMarkingEntry, index: int) -> void:
	var row: HBoxContainer = null
	if index < _pool.size():
		row = _pool[index]
	else:
		row = _create_row(index)
		_pool.append(row)
	var option := row.get_child(0) as OptionButton
	var pattern_option := row.get_child(1) as OptionButton
	var color_option := row.get_child(2) as OptionButton
	var remove := row.get_child(3) as Button
	option.select(clampi(entry.form, 0, RoadEdge.MARKING_FORM_COUNT - 1))
	pattern_option.select(clampi(entry.pattern, 0, RoadEdge.MARKING_PATTERN_COUNT - 1))
	color_option.select(clampi(entry.color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	var spec: Vector3i = _auto_specs.get(entry.key, Vector3i(-1, -1, -1))
	if spec.x >= 0:
		option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_FORM_SHORT[spec.x])
		pattern_option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_PATTERN_SHORT[spec.z])
		color_option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_COLOR_SHORT[spec.y])
	# @AI:WHY crosswalk rows are structural: deleting them would erase the sidewalk passage
	var deletable := not entry.key.begins_with("x:")
	remove.disabled = not deletable
	remove.tooltip_text = "删除标线" if deletable else "人行道标线不可删除"
	row.visible = true
	_marking_box.move_child(row, index)
	_rows[entry.key] = option
	_pattern_rows[entry.key] = pattern_option
	_color_rows[entry.key] = color_option


# @AI:FN <=_bind_row first use of an index ; pickers + row + remove button
# @AI:WHY add the row last: children built outside the tree never trigger a layout sort
func _create_row(index: int) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	var pickers := _make_pickers(row)
	# @AI:WHY per-picker signals: index == form/pattern/colour slot of the same row
	pickers[0].item_selected.connect(_on_form_selected.bind(index))
	pickers[1].item_selected.connect(_on_pattern_selected.bind(index))
	pickers[2].item_selected.connect(_on_color_selected.bind(index))
	for picker in pickers:
		picker.mouse_entered.connect(_on_row_hover.bind(index))
		picker.mouse_exited.connect(_on_row_unhover.bind(index))
	row.mouse_entered.connect(_on_row_hover.bind(index))
	row.mouse_exited.connect(_on_row_unhover.bind(index))
	var remove := Button.new()
	remove.text = "×"
	remove.theme_type_variation = &"DangerButton"
	remove.add_theme_font_size_override("font_size", HudStyle.FONT_SMALL)
	remove.custom_minimum_size = Vector2(HudStyle.MARKING_REMOVE_WIDTH, 0.0)
	remove.mouse_filter = Control.MOUSE_FILTER_PASS
	remove.pressed.connect(_on_remove_pressed.bind(index))
	row.add_child(remove)
	_marking_box.add_child(row)
	return row


# @AI:FN <=_create_row ; one shared form + pattern + colour picker row
# @AI:RETURN [form, pattern, colour] so callers only wire their own signals
func _make_pickers(row: HBoxContainer) -> Array[OptionButton]:
	var form_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingForm
	HudStyle.fill_marking_form_option(form_option)
	form_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	form_option.custom_minimum_size = Vector2(HudStyle.MARKING_FORM_MIN_WIDTH, 0.0)
	form_option.select(RoadEdge.MarkingForm.AUTO)
	# @AI:WHY PASS: the dropdown keeps clicks but must not swallow row hover
	form_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(form_option)
	var pattern_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingPattern
	HudStyle.fill_marking_pattern_option(pattern_option)
	pattern_option.custom_minimum_size = Vector2(HudStyle.MARKING_PATTERN_WIDTH, 0.0)
	pattern_option.select(RoadEdge.MarkingPattern.AUTO)
	pattern_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(pattern_option)
	var color_option := OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingColor
	HudStyle.fill_marking_color_option(color_option)
	color_option.custom_minimum_size = Vector2(HudStyle.MARKING_COLOR_WIDTH, 0.0)
	color_option.select(RoadEdge.MarkingColor.AUTO)
	color_option.mouse_filter = Control.MOUSE_FILTER_PASS
	row.add_child(color_option)
	var pickers: Array[OptionButton] = [form_option, pattern_option, color_option]
	return pickers


# @AI:BLOCK tags=junction.marking.hover,highlight
# @AI:FN <=hud.gd:highlight_junction_marking_row paint hover ; 3D -> HUD, style without re-emitting
func highlight_row(key: String) -> void:
	if _hover == key:
		return
	_hover = key
	_apply_hover()


# @AI:FN <=junction rows ; HUD -> 3D direction, forwards the row key to main
func _on_hover(key: String) -> void:
	if _hover == key:
		return
	_hover = key
	_apply_hover()
	hud.junction_bus.junction_marking_hovered.emit(key)


# @AI:FN <=junction rows ; deferred clear survives the row -> dropdown hand-off
func _on_unhover(key: String) -> void:
	call_deferred("_drop_hover", key)


# @AI:WHY rect test: entering the OptionButton fires the row exit first
func _drop_hover(key: String) -> void:
	if _hover != key:
		return
	var option := _rows.get(key) as OptionButton
	var row: Control = _crosswalk_rows.get(key) as Control
	if option != null:
		row = option.get_parent() as Control
	if row != null and row.get_global_rect().has_point(row.get_global_mouse_position()):
		return
	_hover = ""
	_apply_hover()
	hud.junction_bus.junction_marking_hovered.emit("")


# @AI:FN <=hover helpers ; restyle every junction row and crosswalk row
func _apply_hover() -> void:
	for key in _rows:
		_style_marking_row(key, key == _hover)
	for key in _crosswalk_rows:
		_style_crosswalk_row(key, key == _hover)


# @AI:FN <=_apply_hover ; crosswalk rows only own a length field + colour
func _style_crosswalk_row(key: String, active: bool) -> void:
	var row := _crosswalk_rows.get(key) as Control
	if row == null:
		return
	row.modulate = HudStyle.COLOR_ROW_ACTIVE_TINT if active else Color.WHITE


# @AI:FN <=_apply_hover ; same label colour + tint as the road rows
func _style_marking_row(key: String, active: bool) -> void:
	var option := _rows.get(key) as OptionButton
	if option == null:
		return
	var row := option.get_parent() as Control
	if row != null and row.get_child_count() > 0:
		var name_label := row.get_child(0) as Label
		if name_label != null:
			name_label.add_theme_color_override("font_color", HudStyle.COLOR_ROW_ACTIVE if active else HudStyle.COLOR_ROW_LABEL)
	_tint_option(option, active)
	_tint_option(_pattern_rows.get(key) as OptionButton, active)
	_tint_option(_color_rows.get(key) as OptionButton, active)


# @AI:FN <=_style_marking_row ; row tint marks the active key
func _tint_option(option: OptionButton, active: bool) -> void:
	if option == null:
		return
	option.modulate = HudStyle.COLOR_ROW_ACTIVE_TINT if active else Color.WHITE


# @AI:FN <=pooled junction rows ; row index -> key, empty when the index is stale
func _key_at(row_index: int) -> String:
	if row_index < 0 or row_index >= _keys.size():
		return ""
	return _keys[row_index]


# @AI:FN <=pooled junction rows ; row index -> key hand-off to the key-based hover path
func _on_row_hover(row_index: int) -> void:
	var key := _key_at(row_index)
	if key != "":
		_on_hover(key)


# @AI:FN <=pooled junction rows ; row index -> key hand-off to the deferred hover clear
func _on_row_unhover(row_index: int) -> void:
	var key := _key_at(row_index)
	if key != "":
		_on_unhover(key)


# @AI:BLOCK tags=junction.marking.emit
# @AI:FN <=junction marking dropdown ; index == RoadEdge.MarkingForm
func _on_form_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _key_at(row_index)
	if key == "":
		return
	hud.junction_bus.junction_marking_form_changed.emit(key, index)


# @AI:FN <=junction pattern dropdown ; index == RoadEdge.MarkingPattern
func _on_pattern_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _key_at(row_index)
	if key == "":
		return
	hud.junction_bus.junction_marking_pattern_changed.emit(key, index)


# @AI:FN <=junction colour dropdown ; index == RoadEdge.MarkingColor
func _on_color_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _key_at(row_index)
	if key == "":
		return
	hud.junction_bus.junction_marking_color_changed.emit(key, index)


# @AI:FN <=junction row delete button ; main removes the custom link or resets the crosswalk
func _on_remove_pressed(row_index: int) -> void:
	var key := _key_at(row_index)
	if key == "":
		return
	hud.junction_bus.junction_marking_remove_requested.emit(key)


# @AI:BLOCK tags=crosswalk,row
# @AI:FN <=junction_bus.crosswalk_rows_changed ; crosswalk rows: band length + colour
func _on_crosswalk_changed(entries: Array) -> void:
	var keys := PackedStringArray()
	for entry: CrosswalkEntry in entries:
		keys.append(entry.key)
	var same := HudUiFactory.keys_match(keys, _crosswalk_keys)
	_is_syncing = true
	_crosswalk_keys = keys
	if same:
		for entry: CrosswalkEntry in entries:
			var field := _crosswalk_length_rows.get(entry.key) as DragNumber
			if field != null:
				field.set_value(entry.length, false)
			_select(_crosswalk_color_rows.get(entry.key) as OptionButton, entry.color, RoadEdge.MARKING_COLOR_COUNT)
	else:
		_rebuild_crosswalk_rows(entries)
	_is_syncing = false


# @AI:FN <=junction_bus.crosswalk_rows_cleared ; drop crosswalk rows
func _on_crosswalk_cleared() -> void:
	_crosswalk_keys.clear()
	_crosswalk_length_rows.clear()
	_crosswalk_color_rows.clear()
	_crosswalk_rows.clear()
	HudUiFactory.free_children(_crosswalk_box)


# @AI:FN <=_on_crosswalk_changed ; length field + unit + colour dropdown, two arms per grid row
func _rebuild_crosswalk_rows(entries: Array) -> void:
	HudUiFactory.free_children(_crosswalk_box)
	_crosswalk_length_rows.clear()
	_crosswalk_color_rows.clear()
	_crosswalk_rows.clear()
	for entry: CrosswalkEntry in entries:
		var key := entry.key
		var row := HBoxContainer.new()
		row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
		_crosswalk_box.add_child(row)
		var field := HudStyle.make_number_field(
			RoadEdge.CROSSWALK_LENGTH_MIN, RoadEdge.CROSSWALK_LENGTH_MAX, 0.25, entry.length, 2)
		field.tooltip_text = "斑马线条带长度(行人左右方向)"
		field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		field.value_changed.connect(_on_crosswalk_length_changed.bind(key))
		row.add_child(field)
		var unit := HudUiFactory.label("m", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
		unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
		row.add_child(unit)
		var color_option := OptionButton.new()
		HudStyle.fill_marking_color_option(color_option)
		color_option.custom_minimum_size = Vector2(HudStyle.CROSSWALK_COLOR_WIDTH, 0.0)
		color_option.select(clampi(entry.color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
		color_option.mouse_filter = Control.MOUSE_FILTER_PASS
		color_option.item_selected.connect(_on_crosswalk_color_selected.bind(key))
		color_option.mouse_entered.connect(_on_hover.bind(key))
		color_option.mouse_exited.connect(_on_unhover.bind(key))
		row.add_child(color_option)
		row.mouse_entered.connect(_on_hover.bind(key))
		row.mouse_exited.connect(_on_unhover.bind(key))
		_crosswalk_length_rows[key] = field
		_crosswalk_color_rows[key] = color_option
		_crosswalk_rows[key] = row
	if _hover != "" and not _crosswalk_rows.has(_hover) and not _rows.has(_hover):
		_hover = ""


# @AI:FN <=crosswalk length field ; gated emit, one graph write per change
func _on_crosswalk_length_changed(value: float, key: String) -> void:
	if _is_syncing:
		return
	hud.junction_bus.crosswalk_length_changed.emit(key, value)


# @AI:FN <=crosswalk colour dropdown ; gated emit
func _on_crosswalk_color_selected(index: int, key: String) -> void:
	if _is_syncing:
		return
	hud.junction_bus.crosswalk_color_changed.emit(key, index)
