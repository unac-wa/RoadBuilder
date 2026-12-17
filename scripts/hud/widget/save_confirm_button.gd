class_name SaveConfirmButton
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_confirm_button|deps=none|callers=hud_editor.gd|risk=2
#@ai:tags=hud,button,confirm,countdown,delete,overwrite,signal
# @AI:INVARIANT states are exclusive: action | countdown | yes-no, children are hidden, never freed
# @AI:INVARIANT a destructive action never commits on the first click: countdown then yes
# @AI:WHY container min size follows the visible child: the row never jumps while states swap

signal confirmed  # @AI:SIG emit=_on_action_pressed,_on_yes_pressed ; connect=hud.gd:_wire_nodes,hud_editor.gd:_make_save_section x2

# @AI:VAR confirm timing; the countdown runs first, the choice waits for the user
const CONFIRM_SECONDS := 1

@export var action_text := ""
@export_multiline var action_tooltip := ""
@export var requires_confirmation := false

var _tween: Tween

@onready var _action: Button = $Action
@onready var _count: Label = $Countdown
@onready var _choice: HBoxContainer = $Choice


func _ready() -> void:
	set_action(action_text, requires_confirmation)
	set_action_tooltip(action_tooltip)

# @AI:BLOCK tags=confirm.state,api
# @AI:FN <=hud_editor.gd:_refresh_save_buttons ; label plus whether the action needs a confirm
func set_action(label: String, danger: bool) -> void:
	action_text = label
	requires_confirmation = danger
	if _action == null:
		return
	_action.text = label
	_action.theme_type_variation = &"DangerButton" if danger else &"Button"


# @AI:FN <=hud_editor.gd:_make_save_section ; tooltip lives on the inner button
func set_action_tooltip(text: String) -> void:
	action_tooltip = text
	if _action != null:
		_action.tooltip_text = text


# @AI:FN <=hud_editor.gd:_refresh_save_buttons ; disabled while no slot is selected
func set_enabled(on: bool) -> void:
	if _action != null:
		_action.disabled = not on


# @AI:FN <=_on_action_pressed ; destructive actions start the countdown, plain actions fire at once
func _on_action_pressed() -> void:
	if requires_confirmation:
		begin_confirm()
	else:
		confirmed.emit()


# @AI:FN <=_on_action_pressed ; delete -> countdown 2..1 -> yes/no, never auto commits
func begin_confirm() -> void:
	if _tween != null and _tween.is_valid():
		_tween.kill()
	# @AI:WHY measured width: the label keeps the action footprint so the row never jumps
	var action_width := maxf(_action.size.x, _action.custom_minimum_size.x)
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
