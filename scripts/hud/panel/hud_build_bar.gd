class_name RoadBuildBar
extends PanelContainer

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_build_bar|deps=build_mode.gd,build_constraint.gd,road_preset.gd|callers=hud_base.gd|risk=2
#@ai:tags=hud,build,panel,mode,constraint,preset,card,search,responsive,build.height
# @AI:INVARIANT the bar never writes the graph: every change leaves as a signal
# @AI:INVARIANT one category chip plus one search text filter the same card list
# @AI:WHY its own class: the build workflow must not bloat the inspector card

signal mode_changed(mode: int)  # @AI:SIG emit=_on_mode_pressed ; connect=hud_base.gd:_make_build_bar
signal constraint_toggled(kind: int, on: bool)  # @AI:SIG emit=_on_constraint_toggled ; connect=hud_base.gd:_make_build_bar
signal constraint_value_changed(kind: int, value: float)  # @AI:SIG emit=_on_constraint_value ; connect=hud_base.gd:_make_build_bar
signal preset_selected(preset_id: String)  # @AI:SIG emit=_on_card_pressed ; connect=hud_base.gd:_make_build_bar
signal preset_save_requested  # @AI:SIG emit=_on_save_pressed ; connect=hud_base.gd:_make_build_bar
signal preserve_curves_toggled(on: bool)  # @AI:SIG emit=_on_preserve_toggled ; connect=hud_base.gd:_make_build_bar
signal build_height_changed(at_b: bool, value: float)  # @AI:SIG emit=_on_height_a_changed,_on_height_b_changed ; connect=build_block.gd:_ensure_bar

const BAR_WIDTH_RATIO := 0.64
const BAR_WIDTH_MIN := 520.0
const BAR_WIDTH_MAX := 980.0
const CARD_MIN := Vector2(128.0, 58.0)
const CARD_HEIGHT := 108.0
const ROW_SEPARATION := 6
const FIELD_WIDTH := 74.0
const HEIGHT_MIN := -50.0
const HEIGHT_MAX := 200.0
const HEIGHT_STEP := 0.5
const HEIGHT_FIELD_WIDTH := 86.0

# @AI:VAR live preset list: built-ins + every saved row, filtered into cards
var _presets: Array[RoadPreset] = []

# @AI:VAR seed from the adapter: the block loads the cards first, the bar adopts the same array
# @AI:INVARIANT a seeded array stays shared with the block: a saved card lands on both sides
var preset_seed: Array[RoadPreset] = []

# @AI:VAR widget refs, all created in _ready
var _mode_group: ButtonGroup
var _mode_buttons: Array[Button] = []
var _constraint_buttons: Array[CheckButton] = []
var _angle_field: SpinBox
var _distance_field: SpinBox
var _search: LineEdit
var _category_option: OptionButton
var _card_flow: HFlowContainer
var _card_group: ButtonGroup
var _cards: Array[Button] = []
var _preserve_check: CheckButton
var _sum_label: Label
var _height_a_field: SpinBox
var _height_b_field: SpinBox


# @AI:BLOCK tags=bar.build,layout
# @AI:FN <=hud_base.gd:_make_build_bar ; build the whole bar imperatively
# @AI:WHY seed: the adapter already read the cards, a second load_all would only repeat the IO
func _ready() -> void:
	name = "BuildBar"
	theme_type_variation = &"StatusPanel"
	mouse_filter = Control.MOUSE_FILTER_STOP
	custom_minimum_size = Vector2(BAR_WIDTH_MIN, 0.0)
	_presets = preset_seed if not preset_seed.is_empty() else RoadPreset.load_all()
	var box := VBoxContainer.new()
	box.add_theme_constant_override("separation", ROW_SEPARATION)
	add_child(box)
	_build_mode_row(box)
	_build_height_row(box)
	_build_constraint_row(box)
	_build_filter_row(box)
	_build_cards(box)
	_refresh_cards()


# @AI:FN <=_ready ; mode buttons + preserve curves switch
func _build_mode_row(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", ROW_SEPARATION)
	parent.add_child(row)
	var title := Label.new()
	title.text = "建造模式"
	title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(title)
	_mode_group = ButtonGroup.new()
	for kind in BuildMode.COUNT:
		var button := Button.new()
		button.text = BuildMode.LABELS[kind]
		button.tooltip_text = BuildMode.TIPS[kind]
		button.toggle_mode = true
		button.button_group = _mode_group
		button.focus_mode = Control.FOCUS_NONE
		button.pressed.connect(_on_mode_pressed.bind(kind))
		row.add_child(button)
		_mode_buttons.append(button)
	_mode_buttons[0].button_pressed = true
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(spacer)
	_preserve_check = CheckButton.new()
	_preserve_check.text = "曲线保护"
	_preserve_check.button_pressed = true
	_preserve_check.tooltip_text = "新建道路不改动现有道路的曲线走向\n路口只按原曲线精确切分"
	_preserve_check.toggled.connect(_on_preserve_toggled)
	row.add_child(_preserve_check)


# @AI:FN <=_ready ; start and end elevation of the next built road, default ground level
func _build_height_row(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", ROW_SEPARATION)
	parent.add_child(row)
	var title := Label.new()
	title.text = "建造高度"
	title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(title)
	_height_a_field = _make_height_field()
	_height_a_field.tooltip_text = "起点高度: 落点处新建节点的标高(米)"
	_height_a_field.value_changed.connect(_on_height_a_changed)
	row.add_child(_height_a_field)
	_height_b_field = _make_height_field()
	_height_b_field.tooltip_text = "终点高度: 目标点处新建节点的标高(米)"
	_height_b_field.value_changed.connect(_on_height_b_changed)
	row.add_child(_height_b_field)


# @AI:FN <=_build_height_row ; same spin box for both ends
func _make_height_field() -> SpinBox:
	var field := _make_field(HEIGHT_MIN, HEIGHT_MAX, HEIGHT_STEP, 0.0)
	field.custom_minimum_size = Vector2(HEIGHT_FIELD_WIDTH, 0.0)
	return field


# @AI:FN <=_ready ; four constraint switches, angle and spacing fields follow their switch
func _build_constraint_row(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", ROW_SEPARATION)
	parent.add_child(row)
	for kind in BuildConstraint.COUNT:
		var check := CheckButton.new()
		check.text = BuildConstraint.LABELS[kind]
		check.tooltip_text = BuildConstraint.TIPS[kind]
		# @AI:WHY disabled: the constraint row is parked, the widgets stay for the panel layout
		check.disabled = true
		check.toggled.connect(_on_constraint_toggled.bind(kind))
		row.add_child(check)
		_constraint_buttons.append(check)
	_angle_field = _make_field(BuildConstraint.ANGLE_MIN, BuildConstraint.ANGLE_MAX, BuildConstraint.ANGLE_STEP, BuildConstraint.DEFAULT_ANGLE)
	_angle_field.tooltip_text = "固定角度: 从起点出射的方位角"
	_angle_field.visible = false
	_angle_field.value_changed.connect(_on_angle_changed)
	row.add_child(_angle_field)
	_distance_field = _make_field(BuildConstraint.DISTANCE_MIN, BuildConstraint.DISTANCE_MAX, BuildConstraint.DISTANCE_STEP, BuildConstraint.DEFAULT_DISTANCE)
	_distance_field.tooltip_text = "固定间距: 与起点的直线距离"
	_distance_field.visible = false
	_distance_field.value_changed.connect(_on_distance_changed)
	row.add_child(_distance_field)


# @AI:FN <=_build_constraint_row ; degree suffix kept out: the tooltip names the unit
func _make_field(min_v: float, max_v: float, step_v: float, value: float) -> SpinBox:
	var field := SpinBox.new()
	field.min_value = min_v
	field.max_value = max_v
	field.step = step_v
	field.value = value
	field.custom_minimum_size = Vector2(FIELD_WIDTH, 0.0)
	return field


# @AI:FN <=_ready ; search field, category chips and the save-current button
func _build_filter_row(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", ROW_SEPARATION)
	parent.add_child(row)
	_search = LineEdit.new()
	_search.placeholder_text = "搜索道路类型"
	_search.clear_button_enabled = true
	_search.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search.text_changed.connect(_on_search_changed)
	row.add_child(_search)
	_category_option = OptionButton.new()
	_category_option.custom_minimum_size = Vector2(120.0, 0.0)
	_category_option.item_selected.connect(_on_category_selected)
	row.add_child(_category_option)
	var save_button := Button.new()
	save_button.text = "保存当前"
	save_button.tooltip_text = "把当前参数或选中道路保存成一张常用道路卡片"
	save_button.pressed.connect(_on_save_pressed)
	row.add_child(save_button)
	_sum_label = Label.new()
	_sum_label.text = ""
	row.add_child(_sum_label)
	_fill_categories()


# @AI:FN <=_ready ; scrollable card flow, one visual card per preset
func _build_cards(parent: VBoxContainer) -> void:
	var scroll := ScrollContainer.new()
	scroll.custom_minimum_size = Vector2(0.0, CARD_HEIGHT)
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	parent.add_child(scroll)
	_card_flow = HFlowContainer.new()
	_card_flow.add_theme_constant_override("h_separation", ROW_SEPARATION)
	_card_flow.add_theme_constant_override("v_separation", ROW_SEPARATION)
	_card_flow.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.add_child(_card_flow)
	_card_group = ButtonGroup.new()


# @AI:BLOCK tags=bar.filter,cards
# @AI:FN <=_ready, add_preset, remove ; rebuild the visible card set from filters
func _refresh_cards() -> void:
	if _card_flow == null:
		return
	for card in _cards:
		_card_flow.remove_child(card)
		card.queue_free()
	_cards.clear()
	var text := _search.text.strip_edges().to_lower()
	var category := _current_category()
	var shown := 0
	for preset in _presets:
		if category != RoadPreset.CATEGORY_ALL and preset.category != category:
			continue
		if not text.is_empty() and not (preset.name.to_lower().contains(text) or preset.category.to_lower().contains(text)):
			continue
		var card := Button.new()
		card.text = "%s\n%s" % [preset.name, preset.summary()]
		card.tooltip_text = "%s · %s" % [preset.category, preset.summary()]
		card.toggle_mode = true
		card.button_group = _card_group
		card.focus_mode = Control.FOCUS_NONE
		card.custom_minimum_size = CARD_MIN
		card.pressed.connect(_on_card_pressed.bind(preset.id))
		_card_flow.add_child(card)
		_cards.append(card)
		shown += 1
	_sum_label.text = "%d 项" % shown if shown != _presets.size() else ""


# @AI:FN <=_refresh_cards ; filter chips, the first one always shows every preset
func _fill_categories() -> void:
	_category_option.clear()
	_category_option.add_item(RoadPreset.CATEGORY_ALL)
	var seen: PackedStringArray = []
	for preset in _presets:
		if preset.category.is_empty() or seen.has(preset.category):
			continue
		seen.append(preset.category)
		_category_option.add_item(preset.category)
	_category_option.select(0)


# @AI:FN <=_refresh_cards ; current chip text, "全部" when nothing is picked
func _current_category() -> String:
	if _category_option == null or _category_option.selected < 0:
		return RoadPreset.CATEGORY_ALL
	return _category_option.get_item_text(_category_option.selected)


# @AI:BLOCK tags=bar.api,state
# @AI:FN <=main_ui.gd:_on_road_preset_save_requested ; append one row and persist it
func add_preset(preset: RoadPreset) -> void:
	if preset == null:
		return
	_presets.append(preset)
	RoadPreset.save_all(_presets)
	_fill_categories()
	_refresh_cards()


# @AI:FN <=hud_base.gd:set_build_mode ; mirror the active mode into the button row
func set_mode(mode: int) -> void:
	if mode < 0 or mode >= _mode_buttons.size():
		return
	_mode_buttons[mode].button_pressed = true


# @AI:FN <=hud_base.gd:set_build_constraints ; mirror switches + field visibility
func set_constraints(constraint: BuildConstraint) -> void:
	if constraint == null:
		return
	for kind in _constraint_buttons.size():
		_constraint_buttons[kind].set_pressed_no_signal(constraint.is_on(kind))
	_angle_field.visible = constraint.is_on(BuildConstraint.Kind.FIXED_ANGLE)
	_distance_field.visible = constraint.is_on(BuildConstraint.Kind.FIXED_DISTANCE)
	_angle_field.set_value_no_signal(constraint.angle_deg)
	_distance_field.set_value_no_signal(constraint.distance)


# @AI:FN <=hud_base.gd:set_preserve_curves ; mirror the switch, no echo
func set_preserve_curves(on: bool) -> void:
	if _preserve_check == null:
		return
	_preserve_check.set_pressed_no_signal(on)


# @AI:FN <=build_block.gd:_ensure_bar replay ; mirror cached heights without echo
func set_build_heights(height_a: float, height_b: float) -> void:
	if _height_a_field == null:
		return
	_height_a_field.set_value_no_signal(height_a)
	_height_b_field.set_value_no_signal(height_b)


# @AI:FN <=hud_base.gd:_layout_build_bar ; bar width follows the viewport
func fit_width(view_width: float) -> void:
	custom_minimum_size.x = clampf(view_width * BAR_WIDTH_RATIO, BAR_WIDTH_MIN, BAR_WIDTH_MAX)


# @AI:BLOCK tags=bar.handlers
# @AI:FN <=mode button ; one mode at a time, the group already drops the others
func _on_mode_pressed(kind: int) -> void:
	mode_changed.emit(kind)


# @AI:FN <=constraint switch ; angle and distance fields follow their own switch
func _on_constraint_toggled(on: bool, kind: int) -> void:
	if kind == BuildConstraint.Kind.FIXED_ANGLE:
		_angle_field.visible = on
	elif kind == BuildConstraint.Kind.FIXED_DISTANCE:
		_distance_field.visible = on
	constraint_toggled.emit(kind, on)


# @AI:FN <=angle field
func _on_angle_changed(value: float) -> void:
	constraint_value_changed.emit(BuildConstraint.Kind.FIXED_ANGLE, value)


# @AI:FN <=distance field
func _on_distance_changed(value: float) -> void:
	constraint_value_changed.emit(BuildConstraint.Kind.FIXED_DISTANCE, value)


# @AI:FN <=height field
func _on_height_a_changed(value: float) -> void:
	build_height_changed.emit(false, value)


# @AI:FN <=height field
func _on_height_b_changed(value: float) -> void:
	build_height_changed.emit(true, value)


# @AI:FN <=preset card ; the toggled card stays lit as the current road type
func _on_card_pressed(preset_id: String) -> void:
	preset_selected.emit(preset_id)


# @AI:FN <=search field ; every keystroke refilters the cards
func _on_search_changed(_text: String) -> void:
	_refresh_cards()


# @AI:FN <=category chip
func _on_category_selected(_index: int) -> void:
	_refresh_cards()


# @AI:FN <=save button
func _on_save_pressed() -> void:
	preset_save_requested.emit()


# @AI:FN <=preserve switch
func _on_preserve_toggled(on: bool) -> void:
	preserve_curves_toggled.emit(on)
