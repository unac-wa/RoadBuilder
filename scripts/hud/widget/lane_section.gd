extends Control

signal selected(index: int)
signal hovered(index: int)
signal width_previewed(value: float)
signal width_ended
signal width_committed(value: float)
signal order_requested(from_index: int, to_index: int)
signal menu_requested(position: Vector2)

const MixedRoadFields := preload("res://scripts/game/app/model/mixed_road_fields.gd")

const GRIP := 4.0
const DRAG_THRESHOLD := 4.0
const ROAD_TOP := 5.0
const ROAD_HEIGHT := 59.0

var _lanes: Array[Lane] = []
var _cells: Array[Rect2] = []
var _road_width := 0.0
var _sidewalks := Vector2.ZERO
var _offset := 0.0
var _selected := -1
var _hovered := -1
var _pressed := -1
var _drop := -1
var _press_x := 0.0
var _resize := false
var _drag_scale := 1.0
var _draft_width := -1.0
var _mixed_fields := MixedRoadFields.new()


func _ready() -> void:
	set_process_input(false)
	mouse_exited.connect(_leave)
	resized.connect(_layout)
	tooltip_text = "点击选中车道，拖动右边界调宽，拖动车道排序，右键打开操作菜单"


func present(lanes: Array[Lane], selected_index: int, width: float, offset: float, sidewalks: Vector2) -> void:
	if _pressed >= 0:
		_cancel()
	_lanes = lanes
	_selected = selected_index
	_road_width = width
	_offset = offset
	_sidewalks = sidewalks
	visible = not _lanes.is_empty()
	_layout()


func highlight(index: int) -> void:
	if _hovered != index:
		_hovered = index
		queue_redraw()


func preview_width(value: float) -> void:
	_draft_width = value
	_layout()


func set_mixed_fields(fields: MixedRoadFields) -> void:
	_mixed_fields = fields
	queue_redraw()


func _width(index: int) -> float:
	if index == _selected and _draft_width >= 0.0:
		return _draft_width
	return _lanes[index].width


func _layout() -> void:
	_cells.clear()
	var total := 0.0
	for i in _lanes.size():
		total += _width(i)
	var spare := (_road_width - total) * 0.5
	var left := _sidewalks.x + maxf(spare - _offset, 0.0)
	var right := _sidewalks.y + maxf(spare + _offset, 0.0)
	var scale_x := maxf(size.x - 2.0 * GRIP, 1.0) / maxf(total + left + right, 0.01)
	if _pressed < 0:
		_drag_scale = scale_x
	var x := GRIP + left * scale_x
	# Paint offsets run from right to left along A → B, so index 0 is on the right.
	_cells.resize(_lanes.size())
	for i in range(_lanes.size() - 1, -1, -1):
		var width := _width(i) * scale_x
		_cells[i] = Rect2(x, ROAD_TOP, width, ROAD_HEIGHT)
		x += width
	queue_redraw()


func _draw() -> void:
	if _cells.is_empty():
		return
	draw_rect(Rect2(0, ROAD_TOP, size.x, ROAD_HEIGHT), UITheme.COLOR_BG)
	var left := _cells.back() as Rect2
	var right := _cells.front() as Rect2
	_draw_side(Rect2(GRIP, ROAD_TOP, left.position.x - GRIP, ROAD_HEIGHT), _sidewalks.x)
	_draw_side(Rect2(right.end.x, ROAD_TOP, size.x - GRIP - right.end.x, ROAD_HEIGHT), _sidewalks.y)
	for i in _cells.size():
		var cell := _cells[i]
		var lane := _lanes[i]
		var fill := UITheme.COLOR_PANEL_HOVER if i == _hovered else UITheme.COLOR_PANEL
		var mixed_kind := _mixed_fields.is_lane_kind_mixed(i)
		if not mixed_kind and Lane.is_median(lane.kind):
			fill = Color("394837") if lane.kind == Lane.Kind.MEDIAN_GREEN else UITheme.COLOR_TEXT_DIM
		if i == _selected:
			fill = fill.lerp(UITheme.COLOR_ACCENT, 0.22)
		draw_rect(cell, fill)
		draw_rect(cell, UITheme.COLOR_BORDER, false)
		var label := "↑" if lane.forward else "↓"
		if lane.kind != Lane.Kind.MOTOR:
			label = ["", "公交", "骑行", "绿化", "栏"][lane.kind]
			if not Lane.is_median(lane.kind):
				label += "↑" if lane.forward else "↓"
		_label(cell, "混合" if mixed_kind else label, 23.0, 15)
		var mixed_width := _mixed_fields.is_lane_width_mixed(i)
		var width_label := "—" if mixed_width and (i != _selected or _draft_width < 0.0) else "%.2f" % _width(i)
		_label(cell, width_label, 46.0, 13)
		if i == _selected or i == _hovered or i == _drop:
			var outline := UITheme.COLOR_ACCENT if i == _selected else Color("65d3de")
			draw_rect(cell, outline, false, 2.0)
		if i == _selected and lane.kind != Lane.Kind.MEDIAN_RAIL:
			draw_rect(Rect2(cell.end.x - 2.5, cell.position.y + 19.0, 5.0, 21.0), UITheme.COLOR_ACCENT)


func _draw_side(rect: Rect2, width: float) -> void:
	if width <= 0.0:
		return
	_label(rect, "人行", 23.0, 12)
	_label(rect, "%.2f" % width, 46.0, 12)


func _label(rect: Rect2, label: String, baseline: float, font_size: int) -> void:
	var font := get_theme_default_font()
	if font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x <= rect.size.x - 2.0:
		draw_string(font, rect.position + Vector2(0, baseline), label, HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, font_size, UITheme.COLOR_TEXT)


func _hit(point: Vector2, grip: bool) -> int:
	for i in _cells.size():
		var rect := _cells[i]
		if grip:
			if _lanes[i].kind == Lane.Kind.MEDIAN_RAIL:
				continue
			rect = Rect2(rect.end.x - GRIP, rect.position.y, GRIP * 2.0, rect.size.y)
		if rect.has_point(point):
			return i
	return -1


func _leave() -> void:
	highlight(-1)
	hovered.emit(-1)


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var grip := _hit(event.position, true)
		mouse_default_cursor_shape = CURSOR_HSIZE if grip >= 0 else CURSOR_POINTING_HAND
		if _pressed < 0:
			var index := grip if grip >= 0 else _hit(event.position, false)
			if index != _hovered:
				highlight(index)
				hovered.emit(index)
			return
		_drag(event.position)
		accept_event()
	elif event is InputEventMouseButton and event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
		accept_event()
		if event.pressed:
			_press(event.position, event.button_index)
		elif _pressed >= 0 and event.button_index == MOUSE_BUTTON_LEFT:
			_drag(event.position)
			_release()


func _press(point: Vector2, button: int) -> void:
	var grip := _hit(point, true) if button == MOUSE_BUTTON_LEFT else -1
	var index := grip if grip >= 0 else _hit(point, false)
	if index < 0:
		return
	selected.emit(index)
	if button == MOUSE_BUTTON_RIGHT:
		menu_requested.emit(get_screen_transform() * point)
		return
	_pressed = index
	_press_x = point.x
	_resize = grip >= 0
	set_process_input(true)


func _drag(point: Vector2) -> void:
	var dx := point.x - _press_x
	if absf(dx) < DRAG_THRESHOLD and _draft_width < 0.0 and _drop < 0:
		return
	if _resize:
		var lane := _lanes[_pressed]
		var next := snappedf(lane.width + dx / _drag_scale, HudStyle.LANE_WIDTH_STEP)
		if Lane.is_median(lane.kind):
			next = Lane.fit_width(lane.kind, next)
		else:
			next = clampf(next, HudStyle.LANE_WIDTH_MIN, HudStyle.LANE_WIDTH_MAX)
		if not is_equal_approx(next, _draft_width):
			width_previewed.emit(next)
	else:
		_drop = _hit(point, false)
		queue_redraw()


func _release() -> void:
	var index := _pressed
	var target := _drop
	var width := _draft_width
	_cancel()
	if width >= 0.0 and not is_equal_approx(width, _lanes[index].width):
		width_committed.emit(width)
	elif target >= 0 and target != index:
		order_requested.emit(index, target)


func _cancel() -> void:
	_pressed = -1
	_drop = -1
	set_process_input(false)
	if _draft_width >= 0.0:
		width_ended.emit()
	queue_redraw()


func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_cancel()
		get_viewport().set_input_as_handled()


func _notification(what: int) -> void:
	if _pressed >= 0 and (what == NOTIFICATION_WM_WINDOW_FOCUS_OUT or (what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree())):
		_cancel()
