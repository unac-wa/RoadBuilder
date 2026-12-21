class_name HudLaneDiagram
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_lane_diagram|extends=Control|deps=hud_chrome_style.gd,hud_style.gd,lane.gd,mixed_road_fields.gd|callers=lane_panel.gd|risk=3
#@ai:tags=hud,lane,diagram,width,drag,pick,order,double.click
# @AI:INVARIANT display order is right-to-left: lane index 0 sits on the right edge
# @AI:INVARIANT lane number = lanes.size() - index, so 01 is leftmost
# @AI:INVARIANT draft width only overrides the selected lane while a resize drag is active
# @AI:WHY own draw: the sample cross-section look (striped sidewalk, median, active handle) is not a widget

signal lane_selected(index: int)  # @AI:SIG emit=_press ; connect=lane_panel.gd:_bind_diagram
signal lane_double_clicked(index: int)  # @AI:SIG emit=_press ; connect=lane_panel.gd:_bind_diagram
signal lane_hovered(index: int)  # @AI:SIG emit=_hover ; connect=lane_panel.gd:_bind_diagram
signal width_previewed(value: float)  # @AI:SIG emit=_drag ; connect=lane_panel.gd:_bind_diagram
signal width_ended  # @AI:SIG emit=_cancel ; connect=lane_panel.gd:_bind_diagram
signal width_committed(value: float)  # @AI:SIG emit=_release ; connect=lane_panel.gd:_bind_diagram
signal order_requested(from_index: int, to_index: int)  # @AI:SIG emit=_release ; connect=lane_panel.gd:_bind_diagram
signal menu_requested(position: Vector2)  # @AI:SIG emit=_press ; connect=lane_panel.gd:_bind_diagram

const MixedRoadFields := preload("res://scripts/game/app/model/mixed_road_fields.gd")

# @AI:VAR geometry: inner padding, grip half width, drag slop and handle pill
const PAD := 3.0
const GRIP := 5.0
const DRAG_THRESHOLD := 4.0
const DIVIDER_WIDTH := 2.0
const MEDIAN_GAP := 7.0
const HANDLE_W := 8.0
const HANDLE_H := 29.0

# @AI:VAR palette: mirrors the sample lane panel colours
const BG := Color("#10151b")
const LANE_FILL := Color("#323942")
const LANE_HOVER := Color("#3c444e")
const ACTIVE_FILL := Color("#593a25")
const SIDEWALK_FILL := Color("#272d35")
const SIDEWALK_STRIPE := Color("#2d333b")
const SIDEWALK_TEXT := Color("#aeb6c0")
const MEDIAN_FILL := Color("#272c32")
const MEDIAN_GREEN_FILL := Color("#2b3a31")
const MEDIAN_EDGE := Color("#e4b55f")
const DIVIDER := Color("#9fa7b2")
const TEXT_TOP := Color("#bec6d3")
const TEXT_VALUE := Color("#e9edf2")
const HOVER_OUTLINE := Color("#65d3de")
const DROP_OUTLINE := Color("#ff943f")

# @AI:VAR style cache: colour|radius|border|width -> StyleBoxFlat
static var _boxes: Dictionary = {}

# @AI:VAR lane mirror reference owned by lane_panel; cells indexed by lane index
var _lanes: Array[Lane] = []
var _cells: Array[Rect2] = []
var _dividers: Array[Rect2] = []
var _medians: Array[Rect2] = []
var _left_side := Rect2()
var _right_side := Rect2()

# @AI:VAR layout inputs: road width, sidewalks, group offset and mixed flags
var _road_width := 0.0
var _sidewalks := Vector2.ZERO
var _offset := 0.0
var _mixed_fields := MixedRoadFields.new()

# @AI:VAR interaction state: selected, hovered, pressed lane, drop target and draft width
var _selected := -1
var _hovered := -1
var _pressed := -1
var _drop := -1
var _press_x := 0.0
var _resize := false
var _drag_scale := 1.0
var _draft_width := -1.0


# @AI:FN engine enter tree ; start idle, repaint on resize, install tooltip
func _ready() -> void:
	set_process_input(false)
	mouse_exited.connect(_leave)
	resized.connect(_layout)
	tooltip_text = "点击选中 · 双击切换方向 · 拖动边界调宽 · 拖动排序 · 右键菜单"


# @AI:FN <=lane_panel.gd:_refresh_diagram ; adopt the mirror and rebuild cell rects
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


# @AI:FN <=lane_panel.gd:_on_lane_hover_changed ; external hover mirror
func highlight(index: int) -> void:
	if _hovered != index:
		_hovered = index
		queue_redraw()


# @AI:FN <=lane_panel.gd:_preview_lane_width ; draft width of the selected lane, -1 clears
func preview_width(value: float) -> void:
	_draft_width = value
	_layout()


# @AI:FN <=lane_panel.gd:_apply_mixed_fields ; mixed width/kind flags per lane
func set_mixed_fields(fields: MixedRoadFields) -> void:
	_mixed_fields = fields
	queue_redraw()


# @AI:FN <=_layout ; effective lane width, draft overrides the selected lane only
func _width(index: int) -> float:
	if index == _selected and _draft_width >= 0.0:
		return _draft_width
	return _lanes[index].width


# @AI:FN <=_layout ; pixel gap between two display-adjacent lanes
func _gap_width(lower: Lane, upper: Lane) -> float:
	if Lane.is_median(lower.kind) or Lane.is_median(upper.kind):
		return 0.0
	if lower.forward != upper.forward:
		return MEDIAN_GAP
	return DIVIDER_WIDTH


# @AI:FN <=_draw ; true when the gap is the opposite-direction median band
func _is_direction_gap(lower: Lane, upper: Lane) -> bool:
	if Lane.is_median(lower.kind) or Lane.is_median(upper.kind):
		return false
	return lower.forward != upper.forward


# @AI:BLOCK tags=lane.diagram,layout,draw
# @AI:FN <=present, preview_width, resized ; compute lane cells, gaps and sidewalks
func _layout() -> void:
	_cells.clear()
	_dividers.clear()
	_medians.clear()
	_left_side = Rect2()
	_right_side = Rect2()
	if _lanes.is_empty():
		queue_redraw()
		return
	var total := 0.0
	for i in _lanes.size():
		total += _width(i)
	var spare := (_road_width - total) * 0.5
	var left_space := _sidewalks.x + maxf(spare - _offset, 0.0)
	var right_space := _sidewalks.y + maxf(spare + _offset, 0.0)
	var gap_total := 0.0
	for k in _lanes.size() - 1:
		var lower := _lanes.size() - 1 - k
		gap_total += _gap_width(_lanes[lower], _lanes[lower - 1])
	var inner := maxf(size.x - 2.0 * PAD - gap_total, 1.0)
	var scale_x := inner / maxf(total + left_space + right_space, 0.01)
	if _pressed < 0:
		_drag_scale = scale_x
	var top := PAD
	var height := maxf(size.y - 2.0 * PAD, 1.0)
	var x := PAD + left_space * scale_x
	_cells.resize(_lanes.size())
	for k in _lanes.size():
		var i := _lanes.size() - 1 - k
		var w := _width(i) * scale_x
		_cells[i] = Rect2(x, top, w, height)
		x += w
		if k < _lanes.size() - 1:
			var gap := _gap_width(_lanes[i], _lanes[i - 1])
			if gap > 0.0:
				var gap_rect := Rect2(x, top, gap, height)
				if _is_direction_gap(_lanes[i], _lanes[i - 1]):
					_medians.append(gap_rect)
				else:
					_dividers.append(gap_rect)
				x += gap
	var left_cell := _cells[_lanes.size() - 1]
	var right_cell := _cells[0]
	_left_side = Rect2(PAD, top, maxf(left_cell.position.x - PAD, 0.0), height)
	_right_side = Rect2(right_cell.end.x, top, maxf(size.x - PAD - right_cell.end.x, 0.0), height)
	queue_redraw()


# @AI:FN <=_layout, highlight ; paint background, sidewalks, dividers and lanes
func _draw() -> void:
	if _cells.is_empty():
		return
	draw_style_box(_box(BG, 11, Color(0.0, 0.0, 0.0, 0.0), 0), Rect2(Vector2.ZERO, size))
	_draw_sidewalk(_left_side, _sidewalks.x)
	_draw_sidewalk(_right_side, _sidewalks.y)
	for gap in _medians:
		draw_rect(gap, MEDIAN_FILL)
		draw_rect(Rect2(gap.position.x, gap.position.y, 2.0, gap.size.y), MEDIAN_EDGE)
		draw_rect(Rect2(gap.end.x - 2.0, gap.position.y, 2.0, gap.size.y), MEDIAN_EDGE)
	for gap in _dividers:
		var x := gap.position.x + maxf((gap.size.x - 2.0) * 0.5, 0.0)
		var y := gap.position.y
		while y < gap.end.y:
			var seg := minf(10.0, gap.end.y - y)
			draw_rect(Rect2(x, y, 2.0, seg), DIVIDER)
			y += 19.0
	for i in _cells.size():
		_draw_lane(i, _cells[i])


# @AI:FN <=_draw ; striped sidewalk with label, walk icon and width
func _draw_sidewalk(rect: Rect2, width: float) -> void:
	if width <= 0.0 or rect.size.x < 4.0:
		return
	draw_rect(rect, SIDEWALK_FILL)
	var s := rect.position.x - rect.size.y
	while s < rect.end.x:
		var s0 := maxf(0.0, rect.position.x - s)
		var s1 := minf(rect.size.y, rect.end.x - s)
		if s1 > s0:
			draw_line(Vector2(s + s0, rect.position.y + s0), Vector2(s + s1, rect.position.y + s1), SIDEWALK_STRIPE, 1.0)
		s += 6.0
	_draw_text(rect, "人行", 24.0, 12, SIDEWALK_TEXT)
	if rect.size.x >= 28.0:
		var texture := HudChromeStyle.icon("walk", 24, SIDEWALK_TEXT)
		if texture != null:
			var icon_pos := Vector2(rect.position.x + (rect.size.x - 24.0) * 0.5, rect.position.y + 40.0)
			draw_texture_rect(texture, Rect2(icon_pos, Vector2(24.0, 24.0)), false)
	_draw_text(rect, "%.2f" % width, 112.0, 14, SIDEWALK_TEXT, _value_font())


# @AI:FN <=_draw ; one lane cell: fill, number, arrow or kind, width and active handle
func _draw_lane(index: int, cell: Rect2) -> void:
	var lane := _lanes[index]
	var selected := index == _selected
	var mixed_kind := _mixed_fields.is_lane_kind_mixed(index)
	var mixed_width := _mixed_fields.is_lane_width_mixed(index)
	var is_median := not mixed_kind and Lane.is_median(lane.kind)
	if selected:
		draw_style_box(_box(ACTIVE_FILL, 7, HudChromeStyle.COLOR_ACCENT, 2), cell)
	else:
		var fill := LANE_FILL
		if is_median:
			fill = MEDIAN_GREEN_FILL if lane.kind == Lane.Kind.MEDIAN_GREEN else MEDIAN_FILL
		elif index == _hovered:
			fill = LANE_HOVER
		draw_rect(cell, fill)
		if is_median:
			draw_rect(Rect2(cell.position.x, cell.position.y, 2.0, cell.size.y), MEDIAN_EDGE)
			draw_rect(Rect2(cell.end.x - 2.0, cell.position.y, 2.0, cell.size.y), MEDIAN_EDGE)
		if index == _hovered or index == _drop:
			draw_rect(cell, DROP_OUTLINE if index == _drop else HOVER_OUTLINE, false, 2.0)
	var top_color := HudChromeStyle.COLOR_ACCENT if selected else TEXT_TOP
	# @AI:WHY adaptive fonts: 11-lane roads leave ~24 px per cell, number stays readable
	_draw_text(cell, "%02d" % (_lanes.size() - index), 24.0, 12 if cell.size.x >= 26.0 else 11, top_color)
	if is_median:
		var kind_text := "护栏" if lane.kind == Lane.Kind.MEDIAN_RAIL else "绿化"
		_draw_text(cell, kind_text, 74.0, 12, HudChromeStyle.COLOR_ACCENT_HOVER if selected else TEXT_VALUE)
	elif mixed_kind:
		_draw_text(cell, "混合", 74.0, 13, HudChromeStyle.COLOR_ACCENT_HOVER if selected else TEXT_TOP)
	else:
		var icon_size := 30 if selected else 28
		icon_size = clampi(mini(icon_size, int(cell.size.x) - 6), 14, 30)
		var icon_color := HudChromeStyle.COLOR_ACCENT_HOVER if selected else TEXT_VALUE
		var texture := HudChromeStyle.icon("up" if lane.forward else "reverse", icon_size, icon_color)
		if texture != null and cell.size.x >= icon_size + 4.0:
			var icon_pos := Vector2(cell.position.x + (cell.size.x - icon_size) * 0.5, cell.position.y + (cell.size.y - icon_size) * 0.5 - 4.0)
			draw_texture_rect(texture, Rect2(icon_pos, Vector2(icon_size, icon_size)), false)
	var draft := selected and _draft_width >= 0.0
	var width_text := "—" if mixed_width and not draft else "%.2f" % _width(index)
	if selected or cell.size.x >= 42.0:
		_draw_text(cell, width_text, 112.0, 15 if cell.size.x >= 42.0 else 12, HudChromeStyle.COLOR_ACCENT_HOVER if selected else TEXT_VALUE, _value_font())
	if selected and lane.kind != Lane.Kind.MEDIAN_RAIL:
		var handle := Rect2(cell.end.x - 4.0, cell.get_center().y - HANDLE_H * 0.5, HANDLE_W, HANDLE_H)
		draw_style_box(_box(HudChromeStyle.COLOR_ACCENT, 4, Color("#342920"), 2), handle)


# @AI:FN <=_draw_sidewalk, _draw_lane ; centered single line, skipped when wider than the cell
func _draw_text(rect: Rect2, text: String, baseline: float, font_size: int, color: Color, font: Font = null) -> void:
	var use_font := font if font != null else get_theme_default_font()
	if use_font == null:
		return
	if use_font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x > rect.size.x - 2.0:
		return
	draw_string(use_font, Vector2(rect.position.x, rect.position.y + baseline), text, HORIZONTAL_ALIGNMENT_CENTER, rect.size.x, font_size, color)


# @AI:FN <=_draw_lane, _draw_sidewalk ; bold face for widths and numbers
func _value_font() -> Font:
	return HudChromeStyle.bold_font(0.35)


# @AI:FN <=_draw ; cached rounded StyleBoxFlat per fill/radius/border
static func _box(fill: Color, radius: int, border: Color, border_width: int) -> StyleBoxFlat:
	var key := "%s|%d|%s|%d" % [fill.to_html(true), radius, border.to_html(true), border_width]
	if _boxes.has(key):
		return _boxes[key]
	var box := HudChromeStyle.flat_box(fill, border, radius, border_width)
	_boxes[key] = box
	return box


# @AI:BLOCK tags=lane.diagram,pick,drag,reorder,menu
# @AI:FN <=_gui_input, _press, _leave ; lane under point, grip hit widens the right boundary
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


# @AI:FN <=_gui_input, _leave ; hover change emits once so the 3D band follows
func _hover(index: int) -> void:
	if _hovered == index:
		return
	_hovered = index
	queue_redraw()
	lane_hovered.emit(index)


# @AI:FN <=mouse_exited ; clear hover when the cursor leaves the diagram
func _leave() -> void:
	_hover(-1)


# @AI:FN <=_press, _hover ; left press selects, right press opens the menu, drag resizes or reorders
func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var grip := _hit(event.position, true)
		mouse_default_cursor_shape = CURSOR_HSIZE if grip >= 0 else CURSOR_POINTING_HAND
		if _pressed < 0:
			_hover(grip if grip >= 0 else _hit(event.position, false))
			return
		_drag(event.position)
		accept_event()
	elif event is InputEventMouseButton and event.button_index in [MOUSE_BUTTON_LEFT, MOUSE_BUTTON_RIGHT]:
		accept_event()
		if event.pressed:
			_press(event.position, event.button_index, event.double_click)
		elif _pressed >= 0 and event.button_index == MOUSE_BUTTON_LEFT:
			_drag(event.position)
			_release()


# @AI:FN <=_gui_input ; select the hit lane, then double click flips, drag resizes/reorders or opens the menu
func _press(point: Vector2, button: int, double_click := false) -> void:
	var grip := _hit(point, true) if button == MOUSE_BUTTON_LEFT else -1
	var index := grip if grip >= 0 else _hit(point, false)
	if index < 0:
		return
	lane_selected.emit(index)
	if button == MOUSE_BUTTON_RIGHT:
		menu_requested.emit(get_screen_transform() * point)
		return
	if double_click:
		_cancel()
		lane_double_clicked.emit(index)
		return
	_pressed = index
	_press_x = point.x
	_resize = grip >= 0
	set_process_input(true)


# @AI:FN <=_gui_input ; grip drag previews width, body drag picks a drop target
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


# @AI:FN <=_gui_input ; release commits a width change or requests the reorder
func _release() -> void:
	var index := _pressed
	var target := _drop
	var width := _draft_width
	_cancel()
	if width >= 0.0 and not is_equal_approx(width, _lanes[index].width):
		width_committed.emit(width)
	elif target >= 0 and target != index:
		order_requested.emit(index, target)


# @AI:FN <=_release, _press, _input ; abort drag and close any active width preview
func _cancel() -> void:
	_pressed = -1
	_drop = -1
	set_process_input(false)
	if _draft_width >= 0.0:
		_draft_width = -1.0
		width_ended.emit()
	queue_redraw()


# @AI:FN <=engine input ; ESC aborts an active drag
func _input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
		_cancel()
		get_viewport().set_input_as_handled()


# @AI:FN <=engine notification ; focus loss or hiding aborts an active drag
func _notification(what: int) -> void:
	if _pressed >= 0 and (what == NOTIFICATION_WM_WINDOW_FOCUS_OUT or (what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree())):
		_cancel()
