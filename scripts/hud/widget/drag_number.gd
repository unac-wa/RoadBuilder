class_name DragNumber
extends LineEdit

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=drag_number_field|deps=none|callers=hud_base.gd,hud.gd,hud_editor.gd|risk=2
#@ai:tags=number,field,drag,input,commit,fine.adjust,signal,validator,reject
# @AI:INVARIANT set_value never emits: programmatic sync must not echo back to the graph
# @AI:INVARIANT drag uses Node._input so the gesture survives leaving the field

signal value_changed(value: float)  # @AI:SIG emit=set_value ; connect=hud.gd:_wire_nodes x9,hud_base.gd:_make_arm_row x2,hud_editor.gd:_rebuild_crosswalk_rows
signal input_rejected(value: float)  # @AI:SIG emit=_commit_text ; connect=hud_junction_panel.gd:_make_signal_field

# @AI:VAR numeric config: set these before the first set_value call
var min_value := 0.0
var max_value := 1.0
var step := 0.1
var decimals := 2
var show_plus := false

# @AI:VAR validator: optional gate, a rejected commit keeps the old value instead of clamping
var validator: Callable = Callable()

# @AI:VAR clamp_enabled off = free input, road width and lane offset ignore min/max
var clamp_enabled := true

# @AI:VAR drag gesture: 5px of travel equals one step
const DRAG_PIXELS_PER_STEP := 5.0
const DRAG_SLOP := 3.0

# @AI:VAR gesture state: press seeds it, _input keeps it alive outside the field
var _value := 0.0
var _dragging := false
var _drag_moved := false
var _press_pos := Vector2.ZERO
var _start_value := 0.0

# @AI:VAR _text_mode: our own edit flag, engine focus alone does not count
var _text_mode := false



# @AI:FN <=_ready ; arrow cursor signals drag mode, an I-beam marks editable text
func _ready() -> void:
	alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_update_cursor()
	text_submitted.connect(_on_text_submitted)
	focus_exited.connect(_on_focus_exited)
	gui_input.connect(_on_gui_input)
	_sync_text()


# @AI:FN <=_end_drag, _on_focus_exited ; cursor follows the current mode
func _update_cursor() -> void:
	mouse_default_cursor_shape = Control.CURSOR_IBEAM if _text_mode else Control.CURSOR_HSIZE


# @AI:FN <=hud rows, graph sync ; silent write, drag and commit pass notify=true
# @AI:WHY drag snaps to step, typing keeps the shown precision so text never lies
func set_value(new_value: float, notify := false, snap := true) -> void:
	var grid := step if snap else pow(10.0, -decimals)
	var target := snappedf(new_value, grid)
	if clamp_enabled:
		target = clampf(target, min_value, max_value)
	var changed := not is_equal_approx(target, _value)
	_value = target
	_sync_text()
	if notify and changed:
		value_changed.emit(_value)


# @AI:FN <=_on_gui_input, _on_text_submitted ; current committed value
func get_value() -> float:
	return _value


# @AI:FN <=set_value ; single formatter, "+" prefix reserved for the lane offset
func _sync_text() -> void:
	var pattern := "%." + str(decimals) + "f"
	if show_plus:
		pattern = "%+." + str(decimals) + "f"
	text = pattern % _value


# @AI:FN <=gui_input press/release ; drag only outside text mode, click starts typing
# @AI:INVARIANT text mode is entered only by a no-travel release, never by press
# @AI:WHY accept on press: LineEdit default press would place a caret and steal the gesture
func _on_gui_input(event: InputEvent) -> void:
	if not editable or _text_mode:
		return
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index != MOUSE_BUTTON_LEFT:
		return
	if button.pressed:
		_release_other_focus()
		_dragging = true
		_drag_moved = false
		_press_pos = button.global_position
		_start_value = _value
		accept_event()
		return
	if _dragging:
		_end_drag()
		accept_event()


# @AI:FN <=_on_gui_input ; the engine may grant focus on the same press, take it back
func _release_other_focus() -> void:
	var focused := get_viewport().gui_get_focus_owner()
	if focused is LineEdit:
		focused.release_focus()


# @AI:FN <=motion and release anywhere ; displacement decides drag vs click
# @AI:WHY Node._input: gui_input stops once the cursor leaves the field mid gesture
# @AI:INVARIANT below DRAG_SLOP nothing changes: a jittery click must still open the editor
func _input(event: InputEvent) -> void:
	if not _dragging:
		return
	if event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		if (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			return
		var offset := motion.global_position - _press_pos
		if not _drag_moved:
			if offset.length() <= DRAG_SLOP:
				return
			_drag_moved = true
			_text_mode = false
			_update_cursor()
			if has_focus():
				release_focus()
		set_value(_start_value + (offset.x / DRAG_PIXELS_PER_STEP) * step, true)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index == MOUSE_BUTTON_LEFT and not button.pressed:
			# @AI:WHY release position decides: a fast flick may skip the last motion event
			var offset := button.global_position - _press_pos
			if not _drag_moved and offset.length() > DRAG_SLOP:
				_drag_moved = true
			if _drag_moved:
				set_value(_start_value + (offset.x / DRAG_PIXELS_PER_STEP) * step, true)
			_end_drag()
			get_viewport().set_input_as_handled()


# @AI:FN <=_on_gui_input, _input release ; click without travel enters text mode
func _end_drag() -> void:
	_dragging = false
	if _drag_moved:
		_text_mode = false
		_update_cursor()
		if has_focus():
			release_focus()
		return
	grab_focus()
	select_all()
	_text_mode = true
	_update_cursor()


# @AI:FN <=LineEdit text_submitted ; Enter commits and leaves edit mode
func _on_text_submitted(_text: String) -> void:
	_commit_text()
	release_focus()


# @AI:FN <=LineEdit focus_exited ; clicking elsewhere commits and leaves text mode
func _on_focus_exited() -> void:
	_text_mode = false
	_update_cursor()
	_commit_text()


# @AI:FN <=_on_text_submitted, _on_focus_exited ; parse, snap to step, revert invalid text
# @AI:WHY validator runs before set_value: clamping would hide an out-of-range typo instead of reporting it
func _commit_text() -> void:
	var raw := text.strip_edges()
	if raw.is_empty() or not raw.is_valid_float():
		_sync_text()
		return
	var parsed := raw.to_float()
	if validator.is_valid() and not bool(validator.call(parsed)):
		input_rejected.emit(parsed)
		_sync_text()
		return
	set_value(parsed, true)
