class_name RoadBuildBar
extends PanelContainer

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_build_bar|deps=hud_build_bar.tscn,road_preset.gd,build_constraint.gd|callers=hud.gd|risk=2
#@ai:tags=hud,build,panel,mode,constraint,preset,card,search,responsive,build.height,scene
# @AI:INVARIANT the bar never writes the graph: every change leaves as a signal
# @AI:INVARIANT every static row comes from hud_build_bar.tscn: this script only wires and filters
# @AI:WHY its own scene: the build workflow must not bloat the inspector card

signal mode_changed(mode: int)  # @AI:SIG emit=_on_mode_pressed ; connect=hud.gd:_ensure_build_bar
signal constraint_toggled(kind: int, on: bool)  # @AI:SIG emit=_on_constraint_toggled ; connect=hud.gd:_ensure_build_bar
signal constraint_value_changed(kind: int, value: float)  # @AI:SIG emit=_on_angle_changed,_on_distance_changed ; connect=hud.gd:_ensure_build_bar
signal preset_selected(preset_id: String)  # @AI:SIG emit=_on_card_pressed ; connect=hud.gd:_ensure_build_bar
signal preset_save_requested  # @AI:SIG emit=_on_save_pressed ; connect=hud.gd:_ensure_build_bar
signal preserve_curves_toggled(on: bool)  # @AI:SIG emit=_on_preserve_toggled ; connect=hud.gd:_ensure_build_bar
signal build_height_changed(at_b: bool, value: float)  # @AI:SIG emit=_on_height_a_changed,_on_height_b_changed ; connect=hud.gd:_ensure_build_bar

const BAR_WIDTH_RATIO := 0.64
const BAR_WIDTH_MIN := 520.0
const BAR_WIDTH_MAX := 980.0
const CARD_MIN := Vector2(128.0, 58.0)

# @AI:VAR live preset list: built-ins + every saved row, filtered into cards
var _presets: Array[RoadPreset] = []

# @AI:VAR seed from the adapter: the block loads the cards first, the bar adopts the same array
# @AI:INVARIANT a seeded array stays shared with the block: a saved card lands on both sides
var preset_seed: Array[RoadPreset] = []

# @AI:VAR runtime cards: one toggle button per visible preset, rebuilt by _refresh_cards
var _cards: Array[Button] = []
var _card_group := ButtonGroup.new()

# @AI:VAR scene widgets, unique names from hud_build_bar.tscn
@onready var _height_a_field: SpinBox = %HeightA
@onready var _height_b_field: SpinBox = %HeightB
@onready var _angle_field: SpinBox = %AngleField
@onready var _distance_field: SpinBox = %DistanceField
@onready var _search: LineEdit = %Search
@onready var _category_option: OptionButton = %CategoryOption
@onready var _save_button: Button = %SaveButton
@onready var _sum_label: Label = %SumLabel
@onready var _card_flow: HFlowContainer = %CardFlow
@onready var _preserve_check: CheckButton = %PreserveCheck

# @AI:VAR row buttons: order matches BuildMode.Kind and BuildConstraint.Kind
# @AI:SYNC hud_build_bar.tscn: the mode and constraint rows must stay in Kind order
var _mode_buttons: Array[Button] = []
var _constraint_buttons: Array[CheckButton] = []


# @AI:BLOCK tags=bar.wire,layout
# @AI:FN <=hud.gd:_ensure_build_bar ; adopt the scene rows, then fill the filter and the cards
# @AI:WHY seed: assign in place keeps the shell array shared, even when it starts empty
func _ready() -> void:
	_mode_buttons.assign([%ModeStraight, %ModeArc, %ModeComplex, %ModeTransition])
	_constraint_buttons.assign([%ChkVertical, %ChkHorizontal, %ChkAngle, %ChkDistance])
	if preset_seed.is_empty():
		preset_seed.assign(RoadPreset.load_all())
	_presets = preset_seed
	_wire_rows()
	_fill_categories()
	_refresh_cards()


# @AI:FN <=_ready ; bind the scene widgets, no widget is created here
func _wire_rows() -> void:
	for kind in _mode_buttons.size():
		_mode_buttons[kind].pressed.connect(_on_mode_pressed.bind(kind))
	for kind in _constraint_buttons.size():
		_constraint_buttons[kind].toggled.connect(_on_constraint_toggled.bind(kind))
	_height_a_field.value_changed.connect(_on_height_a_changed)
	_height_b_field.value_changed.connect(_on_height_b_changed)
	_angle_field.value_changed.connect(_on_angle_changed)
	_distance_field.value_changed.connect(_on_distance_changed)
	_search.text_changed.connect(_on_search_changed)
	_category_option.item_selected.connect(_on_category_selected)
	_save_button.pressed.connect(_on_save_pressed)
	_preserve_check.toggled.connect(_on_preserve_toggled)


# @AI:BLOCK tags=bar.filter,cards
# @AI:FN <=_ready, add_preset ; rebuild the visible card set from filters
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


# @AI:FN <=hud.gd:set_build_mode ; mirror the active mode into the button row
func set_mode(mode: int) -> void:
	if mode < 0 or mode >= _mode_buttons.size():
		return
	_mode_buttons[mode].button_pressed = true


# @AI:FN <=hud.gd:set_build_constraints ; mirror switches + field visibility
func set_constraints(constraint: BuildConstraint) -> void:
	if constraint == null:
		return
	for kind in _constraint_buttons.size():
		_constraint_buttons[kind].set_pressed_no_signal(constraint.is_on(kind))
	_angle_field.visible = constraint.is_on(BuildConstraint.Kind.FIXED_ANGLE)
	_distance_field.visible = constraint.is_on(BuildConstraint.Kind.FIXED_DISTANCE)
	_angle_field.set_value_no_signal(constraint.angle_deg)
	_distance_field.set_value_no_signal(constraint.distance)


# @AI:FN <=hud.gd:set_preserve_curves ; mirror the switch, no echo
func set_preserve_curves(on: bool) -> void:
	if _preserve_check == null:
		return
	_preserve_check.set_pressed_no_signal(on)


# @AI:FN <=hud.gd:_ensure_build_bar replay ; mirror cached heights without echo
func set_build_heights(height_a: float, height_b: float) -> void:
	if _height_a_field == null:
		return
	_height_a_field.set_value_no_signal(height_a)
	_height_b_field.set_value_no_signal(height_b)


# @AI:FN <=hud.gd:_layout_floats ; bar width follows the viewport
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
