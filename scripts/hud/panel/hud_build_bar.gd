class_name HudBuildBar
extends PanelContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_build_bar|deps=hud_build_bar.tscn,preset_card.tscn,build_bus.gd,hud_style.gd,road_preset.gd,build_constraint.gd|callers=hud.gd|risk=2
#@ai:tags=hud,build,panel,mode,constraint,preset,card,search,responsive,build.height,build.height.drag,build.preset.rename,build.preset.delete,blank.blur,wheel.gate,scene,preset.card
# @AI:INVARIANT the bar never writes the graph: every change leaves as a signal
# @AI:INVARIANT every static row comes from hud_build_bar.tscn: this script only wires and filters
# @AI:WHY its own scene: the build workflow must not bloat the inspector card

signal mode_changed(mode: int)  # @AI:SIG emit=_on_mode_pressed ; connect=_wire_bus
signal constraint_toggled(kind: int, on: bool)  # @AI:SIG emit=_on_constraint_toggled ; connect=_wire_bus
signal constraint_value_changed(kind: int, value: float)  # @AI:SIG emit=_on_angle_changed,_on_distance_changed ; connect=_wire_bus
signal preset_selected(preset_id: String)  # @AI:SIG emit=_on_card_pressed ; connect=_wire_bus
signal preset_save_requested  # @AI:SIG emit=_on_save_pressed ; connect=_wire_bus
signal preserve_curves_toggled(on: bool)  # @AI:SIG emit=_on_preserve_toggled ; connect=_wire_bus
signal build_height_changed(at_b: bool, value: float)  # @AI:SIG emit=_on_height_a_changed,_on_height_b_changed ; connect=_wire_bus

const BAR_WIDTH_RATIO := 0.64
const BAR_WIDTH_MIN := 520.0
const BAR_WIDTH_MAX := 980.0
const CARD_MIN := Vector2(128.0, 58.0)
const HEIGHT_MIN := -50.0
const HEIGHT_MAX := 200.0
const HEIGHT_STEP := 0.25
const HEIGHT_DECIMALS := 2

# @AI:VAR card template: one toggle button per visible preset; size and focus live in the scene
const PRESET_CARD_SCENE: PackedScene = preload("res://scenes/hud/widgets/preset_card.tscn")

# @AI:VAR live preset list: built-ins + every saved row, filtered into cards
var _presets: Array[RoadPreset] = []

# @AI:VAR preset actions: id of the card picked last, empty disables rename/delete
var _selected_id := ""
var _sidewalk_mode := false

# @AI:VAR seed from the shell: hud.gd loads the cards first, the bar adopts the same array
# @AI:INVARIANT a seeded array stays shared with the shell: a saved card lands on both sides
var preset_seed: Array[RoadPreset] = []

# @AI:VAR runtime cards: one toggle button per visible preset, rebuilt by _refresh_cards
var _cards: Array[Button] = []
var _card_group := ButtonGroup.new()

# @AI:VAR scene widgets, unique names from hud_build_bar.tscn
@onready var _height_a_field: DragNumber = %HeightA
@onready var _height_b_field: DragNumber = %HeightB
@onready var _zero_a_button: Button = %HeightAZero
@onready var _zero_b_button: Button = %HeightBZero
@onready var _rename_button: Button = %RenameButton
@onready var _delete_button: SaveConfirmButton = %DeleteButton
@onready var _rename_popup: PopupPanel = %RenamePopup
@onready var _rename_edit: LineEdit = %RenameEdit
@onready var _rename_cancel: Button = %RenameCancel
@onready var _rename_ok: Button = %RenameOk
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
	_configure_height_fields()
	_mode_buttons.assign([%ModeStraight, %ModeArc, %ModeComplex, %ModeTransition])
	_constraint_buttons.assign([%ChkCollinear, %ChkPerpendicular, %ChkAngle, %ChkDistance])
	_presets = preset_seed
	_wire_rows()
	_wire_bus()
	_bind_ramp_draft()
	_fill_categories()
	_refresh_cards()


# @AI:FN <=_ready ; every row intent leaves for the build bus, the shell stays out of it
func _wire_bus() -> void:
	%Continuous.toggled.connect(HudBuildBus.continuous_toggled.emit)
	%Tangent.toggled.connect(HudBuildBus.tangent_toggled.emit)
	%RelaxedBuild.toggled.connect(HudBuildBus.relaxed_build_toggled.emit)
	HudBuildBus.heights_updated.connect(set_build_heights)
	mode_changed.connect(func(mode: int) -> void: HudBuildBus.build_mode_changed.emit(mode))
	constraint_toggled.connect(_forward_constraint_toggled)
	constraint_value_changed.connect(func(kind: int, value: float) -> void: HudBuildBus.build_constraint_value_changed.emit(kind, value))
	preset_selected.connect(func(preset_id: String) -> void: HudBuildBus.road_preset_selected.emit(preset_id))
	preset_save_requested.connect(func() -> void: HudBuildBus.road_preset_save_requested.emit())
	preserve_curves_toggled.connect(func(on: bool) -> void: HudBuildBus.preserve_curves_toggled.emit(on))
	build_height_changed.connect(func(at_b: bool, value: float) -> void: HudBuildBus.build_height_changed.emit(at_b, value))


func _bind_ramp_draft() -> void:
	%RampOptions.toggled.connect(_show_ramp_options)
	HudBuildBus.ramp_draft_reset.connect(_reset_ramp_options)
	for at_b: bool in [false, true]:
		var row := _ramp_row(at_b)
		var required: CheckBox = row.get_node("Required")
		var method: OptionButton = row.get_node("Method")
		var length: DragNumber = row.get_node("Length")
		method.add_item("直接接入")
		method.add_item("变速车道")
		HudStyle.bind_number_field(length, 0.0, JunctionGroup.MAX_RUN_M, 1.0, 0.0, 2)
		length.value_changed.connect(_emit_ramp_length.bind(at_b))
		required.toggled.connect(_emit_ramp_required.bind(at_b))
		method.item_selected.connect(_emit_ramp_method.bind(at_b))


func _ramp_row(at_b: bool) -> HBoxContainer:
	return %RampRows.get_node("End" if at_b else "Start")


func _show_ramp_options(on: bool) -> void:
	%RampRows.visible = on and not %RampOptions.disabled and not _sidewalk_mode
	_relayout_deferred.call_deferred()


func _reset_ramp_options() -> void:
	for at_b: bool in [false, true]:
		var row := _ramp_row(at_b)
		(row.get_node("Required") as CheckBox).set_pressed_no_signal(false)
		(row.get_node("Method") as OptionButton).select(0)
		var length: DragNumber = row.get_node("Length")
		length.set_value(0.0)
		length.hide()


func _emit_ramp_length(value: float, at_b: bool) -> void:
	HudBuildBus.ramp_draft_edited.emit(at_b, &"run_m", value)


func _emit_ramp_required(on: bool, at_b: bool) -> void:
	HudBuildBus.ramp_draft_edited.emit(at_b, &"required", float(on))


func _emit_ramp_method(index: int, at_b: bool) -> void:
	(_ramp_row(at_b).get_node("Length") as DragNumber).visible = index == 1
	HudBuildBus.ramp_draft_edited.emit(at_b, &"speed_lane", float(index))
	_relayout_deferred.call_deferred()


# @AI:FN <=_wire_bus, constraint switch ; forward the switch and refit the taller bar
func _forward_constraint_toggled(kind: int, on: bool) -> void:
	HudBuildBus.build_constraint_toggled.emit(kind, on)
	# @AI:WHY deferred: the field row appears after this signal, the bar height changes
	_relayout_deferred.call_deferred()


# @AI:FN <=_forward_constraint_toggled ; self refit in design units
func _relayout_deferred() -> void:
	layout(get_viewport_rect().size)


# @AI:FN <=_ready ; drag fields snap every value to the 0.25 m grid before clamping
func _configure_height_fields() -> void:
	for field in [_height_a_field, _height_b_field]:
		field.min_value = HEIGHT_MIN
		field.max_value = HEIGHT_MAX
		field.step = HEIGHT_STEP
		field.decimals = HEIGHT_DECIMALS
		field.set_value(0.0)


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
	_zero_a_button.pressed.connect(func() -> void: _height_a_field.set_value(0.0, true))
	_zero_b_button.pressed.connect(func() -> void: _height_b_field.set_value(0.0, true))
	_rename_button.pressed.connect(_on_rename_pressed)
	_delete_button.set_enabled(false)
	_delete_button.confirmed.connect(_on_delete_confirmed)
	_rename_cancel.pressed.connect(func() -> void: _rename_popup.hide())
	_rename_ok.pressed.connect(_on_rename_confirmed)
	_rename_edit.text_submitted.connect(func(_text: String) -> void: _on_rename_confirmed())
	_rename_popup.popup_hide.connect(_rename_edit.release_focus)
	# @AI:WHY blank press + wheel: the panel owns its empty area, same blur rule as the inspector
	gui_input.connect(_on_bar_gui_input)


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
		var card := PRESET_CARD_SCENE.instantiate() as Button
		card.text = "%s\n%s" % [preset.name, preset.summary()]
		card.tooltip_text = "%s · %s" % [preset.category, preset.summary()]
		card.button_group = _card_group
		card.custom_minimum_size = CARD_MIN
		card.pressed.connect(_on_card_pressed.bind(preset.id))
		card.set_pressed_no_signal(preset.id == _selected_id)
		_card_flow.add_child(card)
		_cards.append(card)
		shown += 1
	_sum_label.text = "%d 项" % shown if shown != _presets.size() else ""
	_sync_preset_actions()
	_sync_ramp_visibility()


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
	_fill_categories()
	_refresh_cards()


# @AI:FN <=hud.gd:_ensure_build_bar ; adopt the shell rows when the placeholder was already live
func set_active_preset(id: String) -> void:
	if id != _selected_id:
		_selected_id = id
		_refresh_cards()


func adopt_presets(presets: Array[RoadPreset]) -> void:
	preset_seed = presets
	_presets = presets
	_fill_categories()
	_refresh_cards()


# @AI:FN <=hud.gd:set_build_mode ; mirror the active mode into the button row
func set_mode(mode: int) -> void:
	if mode < 0 or mode >= _mode_buttons.size():
		return
	_mode_buttons[mode].button_pressed = true
	%RampOptions.disabled = mode == BuildMode.Kind.TRANSITION
	_sync_ramp_visibility()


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
	_height_a_field.set_value(height_a, false, false)
	_height_b_field.set_value(height_b, false, false)


# @AI:FN <=hud.gd:_layout_floats ; bar width follows the viewport
func fit_width(view_width: float) -> void:
	custom_minimum_size.x = clampf(view_width * BAR_WIDTH_RATIO, BAR_WIDTH_MIN, BAR_WIDTH_MAX)


# @AI:FN <=hud.gd:_layout_floats ; keep the bar centred above the status pill
func layout(view: Vector2) -> void:
	if get_parent() is ScrollContainer:
		return
	fit_width(view.x)
	size = get_combined_minimum_size()
	position = Vector2(
		(view.x - size.x) * 0.5,
		view.y - size.y - HudStyle.BUILD_BAR_BOTTOM)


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
	_selected_id = preset_id
	_sync_preset_actions()
	_sync_ramp_visibility()
	preset_selected.emit(preset_id)


# @AI:FN <=_refresh_cards, _on_card_pressed ; rename/delete need one picked card
func _sync_preset_actions() -> void:
	var picked := _find_preset(_selected_id)
	var editable := picked != null and picked.id != RoadPreset.SIDEWALK_ID
	_rename_button.disabled = not editable
	_delete_button.set_enabled(editable)


# @AI:FN <=_sync_preset_actions, _on_rename_pressed, _on_delete_confirmed ; id lookup over the live list
func _find_preset(preset_id: String) -> RoadPreset:
	for preset in _presets:
		if preset.id == preset_id:
			return preset
	return null


# @AI:FN <=rename button ; prefill the popup with the picked card name
func _on_rename_pressed() -> void:
	var picked := _find_preset(_selected_id)
	if picked == null:
		return
	_rename_edit.text = picked.name
	_rename_popup.popup_centered(Vector2i(300, 136))
	_rename_edit.grab_focus()
	_rename_edit.select_all()


# @AI:FN <=rename ok, rename enter ; forward the new name for the selected preset
func _on_rename_confirmed() -> void:
	var picked := _find_preset(_selected_id)
	var new_name := _rename_edit.text.strip_edges()
	_rename_popup.hide()
	if picked == null or new_name.is_empty() or new_name == picked.name:
		return
	HudBuildBus.road_preset_rename_requested.emit(picked.id, new_name)


# @AI:FN <=delete confirmed ; clear the selection and forward the preset id
func _on_delete_confirmed() -> void:
	var picked := _find_preset(_selected_id)
	if picked == null:
		return
	_selected_id = ""
	HudBuildBus.road_preset_delete_requested.emit(picked.id)


# @AI:FN <=bar.gui_input ; wheel never reaches the camera, a blank press commits field text
func _on_bar_gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.pressed and (button.button_index == MOUSE_BUTTON_WHEEL_UP or button.button_index == MOUSE_BUTTON_WHEEL_DOWN):
		accept_event()
		return
	if button.button_index == MOUSE_BUTTON_LEFT and button.pressed:
		var focused := get_viewport().gui_get_focus_owner()
		if focused is LineEdit:
			focused.release_focus()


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


func _sync_ramp_visibility() -> void:
	var picked := _find_preset(_selected_id)
	var is_walk := _sidewalk_mode or (picked != null and picked.kind == RoadEdge.Kind.SIDEWALK)
	%RampOptions.visible = not is_walk
	if is_walk:
		%RampRows.hide()
	else:
		_show_ramp_options(%RampOptions.button_pressed)


func set_sidewalk_mode(on: bool) -> void:
	_sidewalk_mode = on
	_sync_ramp_visibility()
