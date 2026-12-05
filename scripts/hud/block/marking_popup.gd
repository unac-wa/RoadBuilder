class_name HudMarkingPopup
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_marking_popup|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,marking_bus.gd,session_bus.gd|callers=hud.gd|risk=3
#@ai:tags=hud,marking,popup,quick.editor,drag,clamp,crosswalk,curve,length
# @AI:INVARIANT the popup only mirrors marking_bus state; every edit leaves through the bus
# @AI:INVARIANT _is_syncing guards programmatic writes: a mirror never echoes user intent
# @AI:WHY separate block from marking_page: this one floats beside the cursor and is draggable
# @AI:BLOCK tags=popup,build

# @AI:VAR scene nodes: the panel itself, one field row per editable paint property
var _form: OptionButton
var _pattern: OptionButton
var _color: OptionButton
var _length_row: HBoxContainer
var _length: DragNumber
var _curve_head: HBoxContainer
var _curve: HSlider
var _curve_value: Label
var _delete: Button

# @AI:VAR drag session: press on its blank area moves the window anywhere on the stack
var _drag := false
var _drag_offset := Vector2.ZERO


# @AI:BLOCK tags=build,fields
# @AI:FN <=hud.gd:_attach_blocks ; fill the panel built by hud.tscn, then listen to the bus
func build() -> void:
	# @AI:WHY card skin: the popup must look identical to the .tscn cards, only tighter
	var style := HudStyle.card_style()
	style.set_content_margin_all(HudStyle.POPUP_MARGIN)
	add_theme_stylebox_override("panel", style)
	custom_minimum_size = Vector2(HudStyle.POPUP_WIDTH, 0.0)
	mouse_filter = Control.MOUSE_FILTER_STOP
	gui_input.connect(_on_gui_input)
	var popup_box := VBoxContainer.new()
	# @AI:WHY PASS: blank areas must bubble presses to the popup so it can be dragged
	popup_box.mouse_filter = Control.MOUSE_FILTER_PASS
	popup_box.add_theme_constant_override("separation", HudStyle.POPUP_SEPARATION)
	add_child(popup_box)
	_form = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingForm
	HudStyle.fill_marking_form_option(_form)
	_form.custom_minimum_size = Vector2(0.0, HudStyle.POPUP_ROW_HEIGHT)
	popup_box.add_child(_form)
	_form.item_selected.connect(_on_form_selected)
	_pattern = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingPattern
	HudStyle.fill_marking_pattern_option(_pattern)
	_pattern.custom_minimum_size = Vector2(0.0, HudStyle.POPUP_ROW_HEIGHT)
	popup_box.add_child(_pattern)
	_pattern.item_selected.connect(_on_pattern_selected)
	_color = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingColor
	HudStyle.fill_marking_color_option(_color)
	_color.custom_minimum_size = Vector2(0.0, HudStyle.POPUP_ROW_HEIGHT)
	popup_box.add_child(_color)
	_color.item_selected.connect(_on_color_selected)
	# @AI:VAR zebra band length: only shown while a crosswalk paint is edited
	_length_row = HBoxContainer.new()
	_length_row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	popup_box.add_child(_length_row)
	_length = HudStyle.make_number_field(
		RoadEdge.CROSSWALK_LENGTH_MIN, RoadEdge.CROSSWALK_LENGTH_MAX, 0.25,
		RoadEdge.DEFAULT_CROSSWALK_LENGTH, 2)
	_length.tooltip_text = "斑马线条带长度(行人左右方向)"
	_length.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_length_row.add_child(_length)
	_length.value_changed.connect(_on_length_changed)
	var length_unit := HudUiFactory.label("m", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	length_unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_length_row.add_child(length_unit)
	_curve_head = HBoxContainer.new()
	popup_box.add_child(_curve_head)
	var curve_title := HudUiFactory.label("连线弧度", HudStyle.FONT_SMALL, HudStyle.COLOR_ROW_LABEL)
	curve_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_curve_head.add_child(curve_title)
	_curve_value = HudUiFactory.label("%d %%" % int(HudStyle.LINE_CURVE_DEFAULT), HudStyle.FONT_SMALL, HudStyle.COLOR_VALUE)
	_curve_head.add_child(_curve_value)
	_curve = HSlider.new()
	_curve.min_value = HudStyle.LINE_CURVE_MIN
	_curve.max_value = HudStyle.LINE_CURVE_MAX
	_curve.step = HudStyle.LINE_CURVE_STEP
	_curve.value = HudStyle.LINE_CURVE_DEFAULT
	_curve.custom_minimum_size = Vector2(0.0, HudStyle.POPUP_SLIDER_HEIGHT)
	popup_box.add_child(_curve)
	HudStyle.bind_slider_reset(_curve, HudStyle.LINE_CURVE_DEFAULT)
	_curve.value_changed.connect(_on_curve_slider)
	_delete = Button.new()
	_delete.text = "删除标线"
	_delete.theme_type_variation = &"DangerButton"
	_delete.custom_minimum_size = Vector2(0.0, HudStyle.POPUP_ROW_HEIGHT)
	popup_box.add_child(_delete)
	_delete.pressed.connect(_on_delete_pressed)
	visible = false
	hud.marking_bus.popup_requested.connect(_on_popup_requested)
	hud.marking_bus.popup_closed.connect(_on_popup_closed)
	hud.marking_bus.line_curve_state_changed.connect(_on_curve_state)


# @AI:BLOCK tags=popup,lifecycle
# @AI:FN <=marking_bus.popup_requested ; small panel beside the cursor, no title
# @AI:WHY title removed: the row/slot already identifies the paint, the panel stays compact
# @AI:WHY crosswalk mode: a zebra only owns colour + band length, no form/pattern/curve
func _on_popup_requested(pos: Vector2, _title: String, form: int, pattern: int, color: int, percent: float, can_delete: bool, is_crosswalk: bool, length: float) -> void:
	_is_syncing = true
	_form.select(clampi(form, 0, RoadEdge.MARKING_FORM_COUNT - 1))
	_pattern.select(clampi(pattern, 0, RoadEdge.MARKING_PATTERN_COUNT - 1))
	_color.select(clampi(color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	_curve.value = clampf(percent, HudStyle.LINE_CURVE_MIN, HudStyle.LINE_CURVE_MAX)
	_length.set_value(length, false)
	_is_syncing = false
	_form.visible = not is_crosswalk
	_pattern.visible = not is_crosswalk
	_curve_head.visible = not is_crosswalk
	_curve.visible = not is_crosswalk
	_length_row.visible = is_crosswalk
	_curve_value.text = "%d %%" % int(_curve.value)
	_delete.text = "隐藏斑马线" if is_crosswalk else "删除标线"
	_delete.visible = can_delete
	_drag = false
	visible = true
	reset_size()
	position = _stack_local(pos)
	_clamp()
	# @AI:WHY auto switch: the edited slot belongs to the marking rows, no manual tab hunt
	hud.show_tab(RoadHUD.Tab.MARKINGS)


# @AI:FN <=marking_bus.popup_closed ; hide the quick editor
func _on_popup_closed() -> void:
	visible = false
	_drag = false


# @AI:BLOCK tags=popup,drag,clamp
# @AI:FN <=gui_input ; press on blank popup area drags the panel
func _on_gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index != MOUSE_BUTTON_LEFT:
		return
	if button.pressed:
		var hovered := get_viewport().gui_get_hovered_control()
		# @AI:WHY interactive child owns the click: dropdowns/sliders must not move the panel
		if hovered != null and hovered != self and is_ancestor_of(hovered) and _is_interactive(hovered):
			return
		_drag = true
		_drag_offset = position - _stack_local(get_viewport().get_mouse_position())
		move_to_front()
		accept_event()
	else:
		_drag = false


# @AI:FN engine global input ; motion outside the popup keeps dragging it
func _input(event: InputEvent) -> void:
	if not _drag:
		return
	if event is InputEventMouseMotion:
		position = _stack_local(get_viewport().get_mouse_position()) + _drag_offset
		_clamp()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_LEFT and not button.pressed:
			_drag = false
			get_viewport().set_input_as_handled()


# @AI:FN <=_on_gui_input ; widgets keep their clicks, every other area drags the popup
func _is_interactive(control: Control) -> bool:
	return control is BaseButton or control is Range or control is LineEdit or control is TextEdit


# @AI:FN <=popup open/drag ; viewport mouse -> stack local, includes the CanvasLayer scale
# @AI:WHY transform_with_canvas: the HUD canvas layer is scaled, plain global transform drops that
func _stack_local(mouse_viewport: Vector2) -> Vector2:
	var parent := get_parent() as Control
	if parent == null:
		return mouse_viewport
	return parent.get_global_transform_with_canvas().affine_inverse() * mouse_viewport


# @AI:FN <=_on_popup_requested, _input, layout ; keep the popup fully on screen
func _clamp() -> void:
	var view: Vector2 = hud.hud_view_size()
	var limit: Vector2 = (view - size).max(Vector2.ZERO)
	position = position.clamp(Vector2.ZERO, limit)


# @AI:FN <=hud.gd:_layout_floats ; clamp only, visibility belongs to the bus
func layout(_view: Vector2) -> void:
	_clamp()


# @AI:BLOCK tags=popup,emit
# @AI:FN <=marking_bus.line_curve_state_changed ; mirror the percent without an echo
func _on_curve_state(percent: float) -> void:
	var clamped := clampf(percent, HudStyle.LINE_CURVE_MIN, HudStyle.LINE_CURVE_MAX)
	_is_syncing = true
	_curve.value = clamped
	_is_syncing = false
	_curve_value.text = "%d %%" % int(clamped)


# @AI:FN <=form dropdown ; index == RoadEdge.MarkingForm
func _on_form_selected(index: int) -> void:
	if _is_syncing:
		return
	hud.marking_bus.marking_popup_form_changed.emit(index)


# @AI:FN <=pattern dropdown ; index == RoadEdge.MarkingPattern
func _on_pattern_selected(index: int) -> void:
	if _is_syncing:
		return
	hud.marking_bus.marking_popup_pattern_changed.emit(index)


# @AI:FN <=colour dropdown ; index == RoadEdge.MarkingColor
func _on_color_selected(index: int) -> void:
	if _is_syncing:
		return
	hud.marking_bus.marking_popup_color_changed.emit(index)


# @AI:FN <=curve slider ; label always updates, emit gated by sync
# @AI:WHY two emits: the popup edit also drives the top line tool slider through the same bus
func _on_curve_slider(value: float) -> void:
	_curve_value.text = "%d %%" % int(value)
	if _is_syncing:
		return
	hud.marking_bus.marking_popup_curve_changed.emit(value)
	hud.marking_bus.line_curve_changed.emit(value)


# @AI:FN <=zebra length field ; gated emit, one graph write per change
func _on_length_changed(value: float) -> void:
	if _is_syncing:
		return
	hud.marking_bus.marking_popup_length_changed.emit(value)


# @AI:FN <=delete button ; main removes the hovered paint
func _on_delete_pressed() -> void:
	hud.marking_bus.marking_popup_delete_requested.emit()
