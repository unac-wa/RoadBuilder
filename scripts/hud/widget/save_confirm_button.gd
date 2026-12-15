class_name SaveConfirmButton
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_confirm_button|deps=none|callers=hud_editor.gd|risk=2
#@ai:tags=hud,button,confirm,countdown,delete,overwrite,signal
# @AI:INVARIANT states are exclusive: action | countdown | yes-no, children are hidden, never freed
# @AI:INVARIANT a destructive action never commits on the first click: countdown then yes
# @AI:WHY container min size follows the visible child: the row never jumps while states swap

signal confirmed  # @AI:SIG emit=_on_action_pressed,_on_yes_pressed ; connect=hud.gd:_wire_nodes,hud_editor.gd:_make_save_section x2

# @AI:VAR confirm timing + metrics; the countdown runs first, the choice waits for the user
const CONFIRM_SECONDS := 1
const ACTION_WIDTH := 64.0
const CHOICE_WIDTH := 32.0
const CHOICE_SEPARATION := 5
const COUNT_FONT_SIZE := 16
const COUNT_COLOR := Color(1.0, 0.6, 0.2)

# @AI:VAR widgets: action button, countdown label, yes/no pair
var _action: Button
var _count: Label
var _choice: HBoxContainer
var _tween: Tween

# @AI:VAR true when the action destroys data: click starts the countdown instead of firing
var _needs_confirm := false



# @AI:FN <=hud_editor.gd:_make_save_section ; builds the three exclusive states
func _init() -> void:
	add_theme_constant_override("separation", CHOICE_SEPARATION)
	_action = Button.new()
	_action.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_action.custom_minimum_size = Vector2(ACTION_WIDTH, 0.0)
	_action.pressed.connect(_on_action_pressed)
	add_child(_action)
	_count = Label.new()
	_count.visible = false
	_count.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_count.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_count.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_count.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_count.custom_minimum_size = Vector2(ACTION_WIDTH, 0.0)
	_count.add_theme_font_size_override("font_size", COUNT_FONT_SIZE)
	_count.add_theme_color_override("font_color", COUNT_COLOR)
	add_child(_count)
	_choice = HBoxContainer.new()
	_choice.visible = false
	_choice.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_choice.alignment = BoxContainer.ALIGNMENT_CENTER
	_choice.add_theme_constant_override("separation", CHOICE_SEPARATION)
	add_child(_choice)
	# @AI:WHY both red: yes destroys data and no is the only way back, both must read as danger
	var yes := Button.new()
	yes.text = "√"
	yes.tooltip_text = "确认"
	yes.theme_type_variation = &"DangerButton"
	yes.custom_minimum_size = Vector2(CHOICE_WIDTH, 0.0)
	_choice.add_child(yes)
	yes.pressed.connect(_on_yes_pressed)
	var no := Button.new()
	no.text = "×"
	no.tooltip_text = "取消"
	no.theme_type_variation = &"DangerButton"
	no.custom_minimum_size = Vector2(CHOICE_WIDTH, 0.0)
	_choice.add_child(no)
	no.pressed.connect(abort)



# @AI:BLOCK tags=confirm.state,api
# @AI:FN <=hud_editor.gd:_refresh_save_buttons ; label plus whether the action needs a confirm
func set_action(label: String, danger: bool) -> void:
	_action.text = label
	_action.theme_type_variation = &"DangerButton" if danger else &"Button"
	_needs_confirm = danger


# @AI:FN <=hud_editor.gd:_make_save_section ; tooltip lives on the inner button
func set_action_tooltip(text: String) -> void:
	if _action != null:
		_action.tooltip_text = text


# @AI:FN <=hud_editor.gd:_refresh_save_buttons ; disabled while no slot is selected
func set_enabled(on: bool) -> void:
	if _action != null:
		_action.disabled = not on


# @AI:FN <=_on_action_pressed ; destructive actions start the countdown, plain actions fire at once
func _on_action_pressed() -> void:
	if _needs_confirm:
		begin_confirm()
	else:
		confirmed.emit()


# @AI:FN <=_on_action_pressed ; delete -> countdown 2..1 -> yes/no, never auto commits
func begin_confirm() -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	# @AI:WHY measured width: the label keeps the action footprint so the row never jumps
	var action_width := maxf(_action.size.x, ACTION_WIDTH)
	_action.visible = false
	_choice.visible = false
	_count.custom_minimum_size = Vector2(action_width, 0.0)
	_count.visible = true
	_count.text = str(CONFIRM_SECONDS)
	_tween = create_tween()
	for second in range(CONFIRM_SECONDS - 1, 0, -1):
		_tween.tween_interval(1.0)
		_tween.tween_callback(_set_count.bind(str(second)))
	_tween.tween_interval(1.0)
	_tween.tween_callback(_show_choice)


# @AI:FN <=no button, list refresh, slot switch ; back to the plain action button
# @AI:WHY tween killed first: a running countdown must not reopen the choice after abort
func abort() -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	_count.visible = false
	_choice.visible = false
	_action.visible = true


# @AI:FN <=yes button ; the owner performs the destructive action
func _on_yes_pressed() -> void:
	abort()
	confirmed.emit()


# @AI:FN <=begin_confirm ; remaining seconds, 2 then 1
func _set_count(text: String) -> void:
	if _count.visible:
		_count.text = text


# @AI:FN <=begin_confirm end ; countdown over, the user must still press yes
func _show_choice() -> void:
	_count.visible = false
	_choice.visible = true
