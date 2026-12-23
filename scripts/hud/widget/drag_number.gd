class_name DragNumber
extends LineEdit

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=drag_number_field|deps=none|callers=hud_base.gd,hud.gd,hud_editor.gd|risk=2
#@ai:tags=number,field,drag,input,commit,fine.adjust,signal,validator,reject
# Preview text is local. Only release or a validated text edit changes the committed value.
# @AI:INVARIANT drag uses Node._input so the gesture survives leaving the field

signal preview_changed(value: float)
signal preview_ended
signal value_changed(value: float)  # @AI:SIG emit=set_value ; connect=hud.gd:_wire_nodes x9,hud_base.gd:_make_arm_row x2,hud_editor.gd:_rebuild_crosswalk_rows
signal input_rejected(value: float)  # @AI:SIG emit=_commit_text ; connect=hud_junction_panel.gd:_make_signal_field

# @AI:VAR numeric config: set these before the first set_value call
var min_value := 0.0
var max_value := 1.0
var step := 0.1
var decimals := 2
var show_plus := false
var snap_to_step := false

# @AI:VAR validator: optional gate, a rejected commit keeps the old value instead of clamping
var validator: Callable = Callable()

# @AI:VAR clamp_enabled off = free input, road width and lane offset ignore min/max
var clamp_enabled := true

# @AI:VAR drag gesture: 5px of travel equals one step
const DRAG_PIXELS_PER_STEP := 5.0
const DRAG_SLOP := 3.0

# Mouse capture survives leaving the field. The committed value stays unchanged during the drag.
var _value := 0.0
var _dragging := false
var _drag_moved := false
var _press_pos := Vector2.ZERO
var _last_drag_x := 0.0
var _drag_origin_value := 0.0
var _fine_drag := false
var _preview_value := 0.0
var _mixed := false

# @AI:VAR _text_mode: our own edit flag, engine focus alone does not count
var _text_mode := false



# @AI:FN <=_ready ; arrow cursor signals drag mode, an I-beam marks editable text
func _ready() -> void:
	alignment = HORIZONTAL_ALIGNMENT_RIGHT
	set_process_input(false)
	_update_cursor()
	text_submitted.connect(_on_text_submitted)
	focus_entered.connect(_begin_keyboard_edit, CONNECT_DEFERRED)
	focus_exited.connect(_on_focus_exited)
	gui_input.connect(_on_gui_input)
	_sync_text()


func _begin_keyboard_edit() -> void:
	if has_focus() and editable and not _dragging and not _text_mode:
		_text_mode = true
		set_process_input(true)
		_update_cursor()
		select_all()


func _update_cursor() -> void:
	mouse_default_cursor_shape = Control.CURSOR_IBEAM if _text_mode else Control.CURSOR_HSIZE


func _normalized(value: float, snap: bool) -> float:
	var grid := step if snap or snap_to_step else pow(10.0, -decimals)
	var target := snappedf(value, grid)
	return clampf(target, min_value, max_value) if clamp_enabled else target


func set_value(new_value: float, notify := false, snap := false) -> void:
	var target := _normalized(new_value, snap)
	var changed := _mixed or not is_equal_approx(target, _value)
	if not changed and not notify and (_dragging or _text_mode or text == _format_value(target)):
		return
	_cancel_edit()
	_value = target
	_mixed = false
	_sync_text()
	if notify and changed:
		value_changed.emit(_value)


func get_value() -> float:
	return _value


func set_mixed(mixed: bool) -> void:
	if mixed == _mixed:
		return
	_mixed = mixed
	_sync_text()


func _sync_text() -> void:
	placeholder_text = "混合值" if _mixed else ""
	text = "" if _mixed else _format_value(_value)


func _format_value(value: float) -> String:
	var pattern := ("%+." if show_plus else "%.") + str(decimals) + "f"
	return pattern % value


func _on_gui_input(event: InputEvent) -> void:
	if not editable or _text_mode or not event is InputEventMouseButton:
		return
	var button := event as InputEventMouseButton
	if button.button_index != MOUSE_BUTTON_LEFT or not button.pressed:
		return
	var focused := get_viewport().gui_get_focus_owner()
	if focused is LineEdit and focused != self:
		focused.release_focus()
	_dragging = true
	_drag_moved = false
	_press_pos = button.global_position
	_last_drag_x = _press_pos.x
	_drag_origin_value = _value
	_fine_drag = button.shift_pressed
	_preview_value = _value
	set_process_input(true)
	accept_event()


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_ESCAPE:
		_cancel_edit()
		release_focus()
		get_viewport().set_input_as_handled()
		return
	if _text_mode and editable and event is InputEventKey and event.pressed:
		if event.keycode in [KEY_UP, KEY_DOWN] and not (event.ctrl_pressed or event.alt_pressed or event.meta_pressed):
			_nudge_text(1 if event.keycode == KEY_UP else -1, event.shift_pressed)
			get_viewport().set_input_as_handled()
			return
	if not _dragging:
		return
	if event is InputEventMouseMotion:
		if (event.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			_cancel_edit()
			return
		_preview_drag(event.global_position, event.shift_pressed)
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT and not event.pressed:
		_preview_drag(event.global_position, event.shift_pressed)
		get_viewport().set_input_as_handled()
		_dragging = false
		if _drag_moved:
			set_process_input(false)
			preview_ended.emit()
			if _mixed and is_equal_approx(_preview_value, _value):
				_sync_text()
			else:
				_commit(_preview_value)
			release_focus()
		else:
			_text_mode = true
			grab_focus()
			select_all()
			_update_cursor()


func _adjust_step(fine: bool) -> float:
	if fine and not snap_to_step and decimals > 0:
		return pow(10.0, -decimals)
	return step


func _nudge_text(direction: int, fine: bool) -> void:
	var raw := text.strip_edges()
	if not raw.is_valid_float() or not is_finite(raw.to_float()):
		return
	var target := _normalized(raw.to_float() + direction * _adjust_step(fine), false)
	text = _format_value(target)
	select_all()


func _preview_drag(point: Vector2, fine: bool) -> void:
	if not _drag_moved and point.distance_to(_press_pos) <= DRAG_SLOP:
		return
	# Switching precision must not rescale the distance already travelled.
	if fine != _fine_drag:
		_press_pos.x = _last_drag_x
		_drag_origin_value = _preview_value
		_fine_drag = fine
	_last_drag_x = point.x
	_drag_moved = true
	var ticks := roundf((point.x - _press_pos.x) / DRAG_PIXELS_PER_STEP)
	var raw := _drag_origin_value + ticks * _adjust_step(fine)
	var target := _normalized(raw, false)
	# Discard travel past a limit so the next reverse step takes effect immediately.
	if clamp_enabled and (raw < min_value or raw > max_value):
		_press_pos.x = point.x
		_drag_origin_value = target
	if is_equal_approx(target, _preview_value):
		return
	_preview_value = target
	text = _format_value(target)
	preview_changed.emit(target)


func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_WINDOW_FOCUS_OUT or (what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree()):
		_cancel_edit()


func _cancel_edit() -> void:
	if not _dragging and not _text_mode:
		return
	var had_preview := _dragging and _drag_moved
	_dragging = false
	_text_mode = false
	set_process_input(false)
	_update_cursor()
	_sync_text()
	if had_preview:
		preview_ended.emit()


func _on_text_submitted(_text: String) -> void:
	release_focus()


func _on_focus_exited() -> void:
	if not _text_mode:
		return
	_text_mode = false
	set_process_input(false)
	_update_cursor()
	var raw := text.strip_edges()
	if not raw.is_valid_float() or not is_finite(raw.to_float()):
		_sync_text()
		return
	_commit(raw.to_float())


func _commit(value: float) -> void:
	if validator.is_valid() and not bool(validator.call(value)):
		_sync_text()
		input_rejected.emit(value)
		return
	set_value(value, true, false)
