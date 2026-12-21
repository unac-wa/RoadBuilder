class_name HudElevationPreview
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_elevation_preview|extends=Control|deps=hud_chrome_style.gd,hud_style.gd|callers=elevation_panel.gd|risk=3
#@ai:tags=hud,elevation,curve,preview,plan,profile,draw,drag
# @AI:INVARIANT design space mirrors the mockup svg: plan 374x149, profile 374x124
# @AI:INVARIANT pure view: setters only store data and queue_redraw, no bus traffic
# @AI:INVARIANT profile drag emits height_previewed per change and height_committed once on release
# @AI:WHY one control two modes: plan and profile share the plate, grid and palette
# @AI:WHY fixed pixels per metre: drag delta and drawn dot share one scale

signal height_previewed(at_b: bool, height_m: float)  # @AI:SIG emit=_drag_to ; connect=elevation_panel.gd:_on_height_previewed
signal height_committed(at_b: bool, height_m: float)  # @AI:SIG emit=_release_drag ; connect=elevation_panel.gd:_on_height_committed

enum Mode { PLAN, PROFILE }

# @AI:VAR palette: mockup curve() svg colours, green accent comes from HudChromeStyle
const COLOR_PLATE := Color("#10151b")
const COLOR_PLATE_EDGE := Color(1.0, 1.0, 1.0, 0.05)
const COLOR_GRID := Color("#262d36")
const COLOR_ROAD_OUTER := Color("#515965")
const COLOR_ROAD_INNER := Color("#343d48")
const COLOR_BLUE := Color("#69cfff")
const COLOR_BLUE_FILL := Color(0.392, 0.82, 1.0, 0.13)
const COLOR_PURPLE := Color("#bd9bff")
const COLOR_DIM_TEXT := Color("#94a0ac")
const COLOR_LABEL := Color("#e9edf2")
const COLOR_LABEL_SOFT := Color("#cdd4de")
const COLOR_NODE_INK := Color("#111820")

# @AI:VAR metrics: mockup svg view boxes, grid pitch and profile scale
const PLAN_SIZE := Vector2(374.0, 149.0)
const PROFILE_SIZE := Vector2(374.0, 124.0)
const GRID_PITCH := 24.0
const PLATE_RADIUS := 11
const TEXT_BOX_WIDTH := 220.0
const NODE_RADIUS := 13.0
const JOINT_RADIUS := 7.0
const JOINT_CORE_RADIUS := 3.0
const PROFILE_DOT_RADIUS := 6.0
const PROFILE_PIXELS_PER_METER := 10.0
const PROFILE_TOP_PAD := 14.0
const PROFILE_FLOOR_PAD := 10.0
const DRAG_HIT_RADIUS := 14.0
const JOINT_RATIOS: PackedFloat32Array = [0.265, 0.735]

# @AI:VAR view data: mode picks the plate, length <= 0 = unknown, heights in metres
var mode := Mode.PLAN
var length_m := -1.0
var height_a_m := 0.0
var height_b_m := 0.0
var slope_percent := 0.0

# @AI:VAR profile frame: anchor centres the drawn line, fixed while dragging
var _anchor_height_m := 0.0

# @AI:VAR drag gesture: -1 idle, 0 = A dot, 1 = B dot; press values keep the drag absolute
var _drag_at_b := -1
var _drag_changed := false
var _drag_press_y := 0.0
var _drag_press_height_m := 0.0
var _hover_at_b := -1


# @AI:FN <=scene ready ; redraw on resize, profile mode takes mouse for dot dragging
func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP if mode == Mode.PROFILE else Control.MOUSE_FILTER_IGNORE
	resized.connect(queue_redraw)
	mouse_exited.connect(_on_mouse_exited)


# @AI:FN <=elevation_panel.gd:_refresh ; selected edge length in metres, <= 0 shows "-- m"
func set_length(length: float) -> void:
	length_m = length
	queue_redraw()


# @AI:FN <=elevation_panel.gd:_refresh ; end heights in metres plus the computed grade
func set_profile(height_a: float, height_b: float, slope: float) -> void:
	var external := not is_equal_approx(height_a, height_a_m) or not is_equal_approx(height_b, height_b_m)
	height_a_m = height_a
	height_b_m = height_b
	slope_percent = slope
	# @AI:WHY anchor only on external change: dragged dot stays under the cursor
	if external and _drag_at_b < 0:
		_anchor_height_m = (height_a + height_b) * 0.5
	queue_redraw()


# @AI:FN <=elevation_panel.gd:_on_elevation ; external state pushes skip while a dot drag is live
func is_dragging() -> bool:
	return _drag_at_b >= 0


# @AI:BLOCK tags=elevation,preview,plate,text
# @AI:FN <=queue_redraw ; plate, grid and the active mode content in one pass
func _draw() -> void:
	_draw_plate()
	if mode == Mode.PLAN:
		_draw_plan()
	else:
		_draw_profile()


# @AI:FN <=_draw ; dark rounded plate with the mockup grid, outer lines replaced by the border
func _draw_plate() -> void:
	draw_style_box(HudChromeStyle.flat_box(COLOR_PLATE, COLOR_PLATE_EDGE, PLATE_RADIUS, 1), Rect2(Vector2.ZERO, size))
	var columns := int(ceil(size.x / GRID_PITCH))
	for index in range(1, columns):
		var x := index * GRID_PITCH
		if x < size.x - 1.0:
			draw_line(Vector2(x, 1.0), Vector2(x, size.y - 1.0), COLOR_GRID, 1.0)
	var rows := int(ceil(size.y / GRID_PITCH))
	for index in range(1, rows):
		var y := index * GRID_PITCH
		if y < size.y - 1.0:
			draw_line(Vector2(1.0, y), Vector2(size.x - 1.0, y), COLOR_GRID, 1.0)


# @AI:FN <=_draw ; plan alignment: road band, dashed centre line, A/B nodes, dimension line
func _draw_plan() -> void:
	var font := HudChromeStyle.bold_font(0.3)
	var width := size.x
	var height := size.y
	var x_a := width * 38.0 / PLAN_SIZE.x
	var x_b := width - x_a
	var y_center := height * 80.0 / PLAN_SIZE.y
	draw_line(Vector2(x_a, y_center), Vector2(x_b, y_center), COLOR_ROAD_OUTER, 44.0)
	draw_line(Vector2(x_a, y_center), Vector2(x_b, y_center), COLOR_ROAD_INNER, 36.0)
	draw_dashed_line(Vector2(x_a, y_center), Vector2(x_b, y_center), COLOR_PURPLE, 2.0, 6.0)
	# @AI:CONTEXT two decorative purple joints sit on the centre line, not editable handles
	for ratio in JOINT_RATIOS:
		var joint := Vector2(lerpf(x_a, x_b, ratio), y_center)
		draw_circle(joint, JOINT_RADIUS, COLOR_PURPLE)
		draw_circle(joint, JOINT_CORE_RADIUS, COLOR_NODE_INK)
	draw_circle(Vector2(x_a, y_center), NODE_RADIUS, HudChromeStyle.COLOR_GREEN)
	draw_circle(Vector2(x_b, y_center), NODE_RADIUS, HudChromeStyle.COLOR_GREEN)
	_draw_text(font, "A", x_a, y_center + 5.0, 14, COLOR_NODE_INK)
	_draw_text(font, "B", x_b, y_center + 5.0, 14, COLOR_NODE_INK)
	_draw_text(font, "直线路段", width * 0.5, height * 36.0 / PLAN_SIZE.y, 13, COLOR_PURPLE)
	_draw_dimension(font, x_a, x_b, height * 123.0 / PLAN_SIZE.y, _length_text())


# @AI:FN <=_draw_plan ; dimension line with end ticks and the length label centred in the gap
func _draw_dimension(font: Font, x_a: float, x_b: float, y: float, text: String) -> void:
	var center := (x_a + x_b) * 0.5
	var gap := 36.0
	draw_line(Vector2(x_a, y - 6.0), Vector2(x_a, y + 6.0), COLOR_DIM_TEXT, 1.4)
	draw_line(Vector2(x_b, y - 6.0), Vector2(x_b, y + 6.0), COLOR_DIM_TEXT, 1.4)
	draw_line(Vector2(x_a, y), Vector2(center - gap, y), COLOR_DIM_TEXT, 1.4)
	draw_line(Vector2(center + gap, y), Vector2(x_b, y), COLOR_DIM_TEXT, 1.4)
	_draw_text(font, text, center, y + 5.0, 13, COLOR_LABEL)


# @AI:FN <=_draw_plan ; selected edge length, unknown length keeps the mockup placeholder
func _length_text() -> String:
	if length_m <= 0.0:
		return "-- m"
	return "%.2f m" % length_m


# @AI:BLOCK tags=elevation,profile,drag,handle
# @AI:FN <=_draw_profile, _drag_to ; profile frame shared by drawing and drag mapping
func _profile_x_a() -> float:
	return size.x * 33.0 / PROFILE_SIZE.x


func _profile_x_b() -> float:
	return size.x - _profile_x_a()


func _profile_y_mid() -> float:
	return size.y * 69.0 / PROFILE_SIZE.y


func _profile_y_floor() -> float:
	return size.y * 118.0 / PROFILE_SIZE.y


# @AI:FN <=_draw_profile ; fixed scale around the anchor, clamped inside the plate
func _profile_y(height_m: float) -> float:
	var y := _profile_y_mid() - (height_m - _anchor_height_m) * PROFILE_PIXELS_PER_METER
	return clampf(y, PROFILE_TOP_PAD, _profile_y_floor() - PROFILE_FLOOR_PAD)


# @AI:FN <=_draw ; profile: light blue area, blue grade line, A/B dots, grade and end labels
func _draw_profile() -> void:
	var font := HudChromeStyle.bold_font(0.3)
	var width := size.x
	var height := size.y
	var x_a := _profile_x_a()
	var x_b := _profile_x_b()
	var y_a := _profile_y(height_a_m)
	var y_b := _profile_y(height_b_m)
	var y_floor := _profile_y_floor()
	var area := PackedVector2Array([Vector2(x_a, y_a), Vector2(x_b, y_b), Vector2(x_b, y_floor), Vector2(x_a, y_floor)])
	draw_colored_polygon(area, COLOR_BLUE_FILL)
	draw_line(Vector2(x_a, y_a), Vector2(x_b, y_b), COLOR_BLUE, 3.0, true)
	var active_at_b := _drag_at_b if _drag_at_b >= 0 else _hover_at_b
	if active_at_b >= 0:
		var active_point := Vector2(x_a, y_a) if active_at_b == 0 else Vector2(x_b, y_b)
		draw_circle(active_point, PROFILE_DOT_RADIUS + 5.0, Color(COLOR_BLUE, 0.25))
	draw_circle(Vector2(x_a, y_a), PROFILE_DOT_RADIUS, COLOR_BLUE)
	draw_circle(Vector2(x_b, y_b), PROFILE_DOT_RADIUS, COLOR_BLUE)
	_draw_text(font, "%.2f m" % height_a_m, x_a, maxf(y_a - 20.0, 16.0), 13, COLOR_BLUE)
	_draw_text(font, "%.2f m" % height_b_m, x_b, maxf(y_b - 20.0, 16.0), 13, COLOR_BLUE)
	_draw_text(font, "%.1f%%" % slope_percent, width * 0.5, clampf((y_a + y_b) * 0.5 - 13.0, 26.0, y_floor - 6.0), 16, COLOR_LABEL)
	_draw_text(font, "起点 A", x_a, height * 109.0 / PROFILE_SIZE.y, 13, COLOR_LABEL_SOFT)
	_draw_text(font, "终点 B", x_b, height * 109.0 / PROFILE_SIZE.y, 13, COLOR_LABEL_SOFT)


# @AI:FN <=_draw_plan, _draw_profile ; one centred svg style text line at a baseline
func _draw_text(font: Font, text: String, center_x: float, baseline_y: float, font_size: int, color: Color) -> void:
	draw_string(font, Vector2(center_x - TEXT_BOX_WIDTH * 0.5, baseline_y), text, HORIZONTAL_ALIGNMENT_CENTER, TEXT_BOX_WIDTH, font_size, color)


# @AI:BLOCK tags=elevation,profile,drag,input,cursor
# @AI:FN <=profile dots ; left press near a dot starts the drag, release commits it
func _gui_input(event: InputEvent) -> void:
	if mode != Mode.PROFILE:
		return
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			var hit := _hit_dot(button.position)
			if hit < 0:
				return
			_drag_at_b = hit
			_drag_changed = false
			_drag_press_y = button.position.y
			_drag_press_height_m = height_b_m if hit == 1 else height_a_m
			_set_hover(hit)
			accept_event()
		elif _drag_at_b >= 0:
			_release_drag()
			accept_event()
	elif event is InputEventMouseMotion:
		if _drag_at_b >= 0:
			_drag_to((event as InputEventMouseMotion).position.y)
			accept_event()
		else:
			_set_hover(_hit_dot((event as InputEventMouseMotion).position))


# @AI:FN <=_gui_input, _set_hover ; nearest profile dot within the hit radius, -1 none
func _hit_dot(position: Vector2) -> int:
	if position.distance_to(Vector2(_profile_x_a(), _profile_y(height_a_m))) <= DRAG_HIT_RADIUS:
		return 0
	if position.distance_to(Vector2(_profile_x_b(), _profile_y(height_b_m))) <= DRAG_HIT_RADIUS:
		return 1
	return -1


# @AI:FN <=_gui_input ; drag maps pointer travel to metres at the shared profile scale
func _drag_to(pointer_y: float) -> void:
	var delta := (_drag_press_y - pointer_y) / PROFILE_PIXELS_PER_METER
	var target := _clamp_drag_height(_drag_press_height_m + delta)
	if _drag_at_b == 1:
		if is_equal_approx(target, height_b_m):
			return
		height_b_m = target
	else:
		if is_equal_approx(target, height_a_m):
			return
		height_a_m = target
	_drag_changed = true
	slope_percent = _grade_percent()
	queue_redraw()
	height_previewed.emit(_drag_at_b == 1, target)


# @AI:FN <=_drag_to ; snap to the height step and keep the dragged dot inside the plate
func _clamp_drag_height(value: float) -> float:
	var mid_y := _profile_y_mid()
	var low := _anchor_height_m - (_profile_y_floor() - PROFILE_FLOOR_PAD - mid_y) / PROFILE_PIXELS_PER_METER
	var high := _anchor_height_m + (mid_y - PROFILE_TOP_PAD) / PROFILE_PIXELS_PER_METER
	low = ceilf(maxf(low, HudStyle.HEIGHT_MIN) / HudStyle.HEIGHT_STEP) * HudStyle.HEIGHT_STEP
	high = floorf(minf(high, HudStyle.HEIGHT_MAX) / HudStyle.HEIGHT_STEP) * HudStyle.HEIGHT_STEP
	if high < low:
		return clampf(_anchor_height_m, HudStyle.HEIGHT_MIN, HudStyle.HEIGHT_MAX)
	return clampf(snappedf(value, HudStyle.HEIGHT_STEP), low, high)


# @AI:FN <=_drag_to ; grade percent of the previewed heights, 0 when length unknown
func _grade_percent() -> float:
	if length_m <= 0.0:
		return 0.0
	return (height_b_m - height_a_m) / maxf(length_m, 0.01) * 100.0


# @AI:FN <=_gui_input ; release re-centres the profile and emits one commit for undo
func _release_drag() -> void:
	var at_b := _drag_at_b == 1
	var height_m := height_b_m if at_b else height_a_m
	var changed := _drag_changed
	_drag_at_b = -1
	_drag_changed = false
	_anchor_height_m = (height_a_m + height_b_m) * 0.5
	_set_hover(-1)
	if changed:
		height_committed.emit(at_b, height_m)


# @AI:FN <=_gui_input, _release_drag ; hover cursor and tooltip on the profile dots
func _set_hover(index: int) -> void:
	var active := index >= 0 or _drag_at_b >= 0
	if index != _hover_at_b:
		_hover_at_b = index
		queue_redraw()
	var cursor := Control.CURSOR_VSIZE if active else Control.CURSOR_ARROW
	if mouse_default_cursor_shape != cursor:
		mouse_default_cursor_shape = cursor
	tooltip_text = "上下拖动调整高程" if active else ""


# @AI:FN <=mouse_exited ; leaving the plate clears hover state
func _on_mouse_exited() -> void:
	if _drag_at_b < 0:
		_set_hover(-1)


# @AI:FN <=visibility changed ; hiding the page aborts a live drag so state never sticks
func _notification(what: int) -> void:
	if what == NOTIFICATION_VISIBILITY_CHANGED and not is_visible_in_tree() and _drag_at_b >= 0:
		_drag_at_b = -1
		_drag_changed = false
		_set_hover(-1)
