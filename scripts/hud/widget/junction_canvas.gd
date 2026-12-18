class_name HudJunctionCanvas
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_junction_canvas|extends=Control|deps=junction_lane_path.gd,lane.gd,signal_plan.gd,junction_design.gd,hud_style.gd|callers=signal_map_editor.gd|risk=4
#@ai:tags=junction,canvas,map,pick,drag,wait.curve,zoom,pan,top.down
# @AI:INVARIANT drag previews never mutate a live lane path
# Top-down XZ projection in metres. Drag previews never mutate a live lane path.
const JunctionPath = preload("res://scripts/core/road/junction_lane_path.gd")
const INK := Color("#10171e")
const ROAD := Color("#303b46")
const BLUE := Color("#60d4ff")
const ORANGE := Color("#ffad50")
const MODES := [Color("#ff7974"), Color("#61dd9b"), BLUE]
const ARROWS := {
	Lane.Arrow.STRAIGHT: preload("res://stickers/直行1.png"),
	Lane.Arrow.LEFT: preload("res://stickers/左转2.png"),
	Lane.Arrow.RIGHT: preload("res://stickers/右转2.png"),
	Lane.Arrow.LEFT_RIGHT: preload("res://stickers/左右转2.png"),
	Lane.Arrow.LEFT_STRAIGHT: preload("res://stickers/左转直行2.png"),
	Lane.Arrow.RIGHT_STRAIGHT: preload("res://stickers/右转直行2.png"),
	Lane.Arrow.U_TURN: preload("res://stickers/掉头2.png"),
	Lane.Arrow.SLIGHT_LEFT: preload("res://stickers/左前方2.png"),
	Lane.Arrow.SLIGHT_RIGHT: preload("res://stickers/右前方2.png"),
}
const MIN_APPROACH := 14.0
const HIT := 14.0
enum Drag { NONE, FIRST, SECOND, STOP, PAN }

signal picked(index: int)
signal edit_curve(controls: PackedVector2Array)
signal edit_length(metres: float)
signal hint_changed(text: String)

var rows: Array[Dictionary] = []
var arms: Dictionary[int, Dictionary] = {}
var show_traces := false
var _angle := 0.0
var selected := 0
var draft: SignalPlan
var phase := 0
var _center := Vector2.ZERO
var _span := Vector2.ONE
var _approach := MIN_APPROACH
var _zoom := 1.0
var _pan := Vector2.ZERO
var _hover := -1
var _hover_handle := Drag.NONE
var _drag := Drag.NONE
var _pan_button := MOUSE_BUTTON_NONE
var _grab := Vector2.ZERO
var _preview: JunctionPath.Wait
var _controls := PackedVector2Array()
var _length := 0.0
var _invalid := false
var _moved := false


func _ready() -> void:
	clip_contents = true
	mouse_filter = MOUSE_FILTER_STOP
	mouse_force_pass_scroll_events = false
	resized.connect(queue_redraw)
	mouse_exited.connect(_leave)
	get_window().focus_exited.connect(cancel_drag)


func set_traces(on: bool) -> void:
	show_traces = on
	queue_redraw()


func set_rows(next: Array[Dictionary], index: int, reset: bool, roads: Dictionary[int, Dictionary]) -> void:
	if reset or next.is_empty() or rows.is_empty() or rows[selected].get("path") != next[index].get("path"):
		cancel_drag()
	rows = next
	arms = roads
	selected = index
	_hover = -1
	_approach = MIN_APPROACH
	for row in rows:
		_approach = maxf(_approach, row.stop_offset + 7.0)
	orient(_angle)
	if reset:
		fit()


# Match the 3D camera on open. Project and unproject every gesture in this frame.
func orient(angle: float) -> void:
	_angle = angle
	var bounds := Rect2()
	var first := true
	for arm in arms.values():
		var normal: Vector2 = arm.outward.orthogonal() * arm.road_width * 0.5
		for point: Vector2 in [arm.mouth, arm.mouth + arm.outward * _approach]:
			if first:
				bounds.position = point.rotated(angle)
				first = false
			bounds = bounds.expand((point + normal).rotated(angle)).expand((point - normal).rotated(angle))
	_center = bounds.get_center().rotated(-angle)
	_span = bounds.size.max(Vector2.ONE)
	queue_redraw()


func fit() -> void:
	_zoom = 1.0
	_pan = Vector2.ZERO
	queue_redraw()


func zoom(closer: bool) -> void:
	_zoom_at(size * 0.5, closer)


func _zoom_at(point: Vector2, closer: bool) -> void:
	if _drag != Drag.NONE:
		return
	var old := _zoom
	_zoom = clampf(old * (1.18 if closer else 1.0 / 1.18), 0.65, 6.0)
	if _zoom == old:
		return
	_pan += (point - size * 0.5 - _pan) * (1.0 - _zoom / old)
	_leave()


func _scale() -> float:
	return maxf(0.1, minf((size.x - 86.0) / _span.x, (size.y - 76.0) / _span.y)) * _zoom


func _screen(p: Vector2) -> Vector2:
	return size * 0.5 + _pan + (p - _center).rotated(_angle) * _scale()


func _project(p: Vector3) -> Vector2:
	return _screen(Vector2(p.x, p.z))


func _badge(row: Dictionary) -> Vector2:
	if row.kind == "walk":
		var side: Vector2 = row.outward.orthogonal() * (float(row.road_width) * 0.5 + 1.4)
		return _screen(row.entry + side)
	return _screen(row.entry + row.outward * (_approach - 3.0))


func _text(p: Vector2, value: String, color: Color, font_size := 14) -> void:
	var font := get_theme_default_font()
	var w := font.get_string_size(value, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	draw_string(font, p + Vector2(-w * 0.5, font_size * 0.35), value, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, color)


func _draw() -> void:
	draw_rect(Rect2(Vector2.ZERO, size), INK)
	if rows.is_empty():
		return
	var grid := maxf(_scale() * 5.0, 24.0)
	var origin := _screen(_center)
	for axis in [Vector2.RIGHT, Vector2.DOWN]:
		var distance := fposmod(origin.dot(axis), grid)
		while distance < size.dot(axis):
			draw_line(axis * distance, axis * distance + axis.orthogonal().abs() * size, Color("#1c2831"))
			distance += grid
	var mouths := PackedVector2Array()
	for row in arms.values():
		var outward: Vector2 = row.outward
		var half := outward.orthogonal() * float(row.road_width) * 0.5
		var a := _screen(row.mouth + half)
		var b := _screen(row.mouth - half)
		var end := outward.rotated(_angle) * _approach * _scale()
		mouths.append(a)
		mouths.append(b)
		draw_colored_polygon(PackedVector2Array([a,b,b+end,a+end]), ROAD)
		for p in [a, b]:
			draw_line(p, p + end, Color("#75818b"), 2, true)
		var center := _screen(row.mouth)
		_draw_exits(row, end)
		var label_pos := center + end + end.normalized() * 18.0
		if Rect2(Vector2.ZERO, size).has_point(label_pos):
			var tint := ORANGE if row.edge == rows[selected].edge else HudStyle.COLOR_ROW_LABEL
			_text(label_pos.clamp(Vector2(50, 10), size - Vector2(50, 10)), row.edge_label, tint, 15)
	if mouths.size() >= 3:
		var hull := Geometry2D.convex_hull(mouths)
		if hull.size() > 3:
			hull.resize(hull.size() - 1)
			draw_colored_polygon(hull, ROAD)
	for i in rows.size():
		_draw_lane(i)
	for i in rows.size():
		if rows[i].get("path") != null and i != selected:
			_draw_path(rows[i].path, false)
	if show_traces:
		for i in rows.size():
			if i != selected:
				_draw_trace(rows[i], false)
		_draw_trace(rows[selected], true)
	for i in rows.size():
		_draw_badge(i)
	var path: JunctionPath.Wait = rows[selected].get("path")
	if path != null:
		_draw_path(_preview if _preview != null else path, true)


func _draw_arrow(at: Vector2, heading: Vector2, arrow: int, height: float, tint: Color) -> void:
	var texture: Texture2D = ARROWS.get(arrow, ARROWS[Lane.Arrow.STRAIGHT])
	var extent := Vector2(maxf(5.0, height * texture.get_width() / texture.get_height()), height)
	draw_set_transform(at, Vector2.UP.angle_to(heading))
	draw_texture_rect(texture, Rect2(-extent * 0.5, extent), false, tint)
	draw_set_transform(Vector2.ZERO)


func _draw_exits(arm: Dictionary, end: Vector2) -> void:
	var out := end.normalized()
	var s := _scale()
	for lane in arm.exits:
		var start := _screen(lane.entry)
		var active: bool = show_traces and rows[selected].target == lane.id
		var tint := BLUE if active else Color("#abb8c3")
		var line := start + out * s * (LaneGraph.STOP_PAD + float(arm.crossing_width) + 0.5)
		var shift := out.orthogonal() * s * float(lane.width) * 0.5
		if active:
			draw_line(line, start + end, Color(BLUE, 0.18), shift.length() * 1.85)
		for side: Vector2 in [shift, -shift]:
			draw_dashed_line(line + side, start + end + side, Color(tint, 0.4), 1.0, 7.0)
		_draw_arrow(line.lerp(start + end, 0.52), out, Lane.Arrow.STRAIGHT, clampf(s * 2.8, 15, 46), tint)
		if active:
			_text(start + end - out * s, str(lane.slot + 1), BLUE, 15)


func _draw_trace(row: Dictionary, active: bool) -> void:
	var points: PackedVector3Array = row.trace
	if active and _preview != null:
		points = _preview.points
	if points.size() < 2:
		return
	var trace := PackedVector2Array()
	for point in points:
		trace.append(_project(point))
	var tint := BLUE if active else Color(_color(row), 0.55)
	if active:
		draw_polyline(trace, INK, 6.5, true)
	draw_polyline(trace, tint, 3.5 if active else 1.8, true)
	var tip := trace[-1]
	var dir := trace[-2].direction_to(tip)
	var side := dir.orthogonal() * 5.0
	draw_colored_polygon(PackedVector2Array([tip, tip - dir * 12 + side, tip - dir * 12 - side]), tint)


func _color(row: Dictionary) -> Color:
	if draft == null:
		return HudStyle.COLOR_ROW_LABEL
	return MODES[draft.lane_mode(phase, row.key, row.arm)]


func _draw_lane(i: int) -> void:
	var row := rows[i]
	var out: Vector2 = row.outward.rotated(_angle)
	var right := out.orthogonal()
	var p := _screen(row.entry)
	var s := _scale()
	var active := selected == i or _hover == i
	var color := _color(row)
	var half := float(row.width) * 0.5
	if row.kind == "walk":
		var bars := maxi(2, roundi(row.width / 0.85))
		for k in bars:
			var mid := p + right * s * half * ((k + 0.5) * 2.0 / bars - 1.0)
			var dy := out * s * float(row.crossing_width) * 0.43
			draw_line(mid - dy, mid + dy, Color(color, 0.9 if active else 0.40), s * 0.41, true)
		return
	var line := p + out * s * float(row.stop_offset)
	var end := p + out * s * _approach
	draw_line(line, end, Color(color, 0.38 if active else 0.14), s * half * 1.85)
	draw_line(line - right * s * half, line + right * s * half, color, 3.0 if active else 1.6, true)
	for sign_side in [-1, 1]:
		var shift := right * s * half * float(sign_side)
		draw_dashed_line(line + shift, end + shift, Color(1, 1, 1, 0.32), 1, 7)
	var height := clampf(s * 2.8, 14, 48)
	_draw_arrow(line + out * s * 1.9, -out, row.arrow, height, color)


func _draw_badge(i: int) -> void:
	var row := rows[i]
	var p := _badge(row)
	var color := _color(row)
	var radius := clampf(_scale() * row.width * 0.40, 10, 19)
	if i == selected or i == _hover:
		draw_circle(p, radius + 4, Color.WHITE if selected == i else HudStyle.COLOR_MUTED, false, 2.0, true)
	draw_circle(p, radius, color, true, -1, true)
	var label := str(int(row.slot) + 1)
	if row.kind == "walk":
		label = "行"
	elif row.kind == "bike":
		label = "骑"
	_text(p, label, INK, 14)


# Keep two independently draggable handles even when the control points coincide.
func _handles(path: JunctionPath.Wait) -> PackedVector2Array:
	var first := _project(path.c1)
	var second := _project(path.c2)
	if first.distance_to(second) < 28.0:
		var mid := (first + second) * 0.5
		var axis := first.direction_to(second) if first != second else Vector2.RIGHT
		first = mid - axis * 14.0
		second = mid + axis * 14.0
	return PackedVector2Array([first, second])


# Use the same grip for painting and picking, even if a blue handle covers
# the end of the stop line. The short extension stays on its perpendicular.
func _stop_grip(center: Vector2, side: Vector2, handles: PackedVector2Array) -> Vector2:
	var grip := center + side
	if minf(handles[0].distance_to(grip), handles[1].distance_to(grip)) < 24:
		grip = center - side
		if minf(handles[0].distance_to(grip), handles[1].distance_to(grip)) < 24:
			grip -= side.normalized() * 24.0
	return grip


func _draw_path(path: JunctionPath.Wait, active: bool) -> void:
	var pts := PackedVector2Array()
	var zone := PackedVector2Array()
	for i in path.points.size():
		pts.append(_project(path.points[i]))
		if path.cum[i] < path.stop:
			zone.append(pts[-1])
	var stop := path.pose_at(path.stop)
	var p := _project(stop.origin)
	zone.append(p)
	var side := Vector2(stop.basis.z.x, stop.basis.z.z).rotated(_angle) * _scale() * path.source.width * 0.48
	var tint := BLUE if active else Color("#91a8b7")
	if active and _invalid:
		tint = MODES[0]
	draw_polyline(zone, Color(tint, 0.24), side.length() * 1.8, true)
	if active and not show_traces:
		draw_polyline(pts, Color(tint, 0.65), 2.0, true)
	draw_polyline(zone, tint, 3.0, true)
	var pose := path.pose_at(path.stop * 0.5)
	var heading := PointUtil.point_to_xz(pose.basis.x).rotated(_angle)
	var arrow := Lane.Arrow.LEFT if path.kind == JunctionDesign.WaitKind.LEFT else Lane.Arrow.STRAIGHT
	_draw_arrow(_project(pose.origin), heading, arrow, clampf(_scale() * minf(3.0, path.stop * 0.6), 18.0, 54.0), Color.WHITE)
	draw_line(p - side, p + side, ORANGE if active else tint, 4, true)
	if not active:
		return
	var first := _project(path.c1)
	var second := _project(path.c2)
	draw_dashed_line(pts[0], first, BLUE, 2, 6)
	draw_dashed_line(pts[-1], second, BLUE, 2, 6)
	var handles := _handles(path)
	for i in 2:
		var control := handles[i]
		draw_line(first if i == 0 else second, control, BLUE, 1.5)
		if _hover_handle == (Drag.FIRST if i == 0 else Drag.SECOND):
			draw_circle(control, 14, Color.WHITE, false, 2, true)
		draw_circle(control, 12, INK, true, -1, true)
		draw_circle(control, 10, BLUE, true, -1, true)
		_text(control, str(i+1), INK, 13)
	var grip := _stop_grip(p, side, handles)
	if grip.distance_to(p) > side.length() + 1.0:
		draw_dashed_line(p - side, grip, ORANGE, 1.5, 3)
	if _hover_handle == Drag.STOP:
		draw_circle(grip, 12, Color.WHITE, false, 2, true)
	draw_circle(grip, 10, INK, true, -1, true)
	draw_circle(grip, 8, ORANGE, true, -1, true)
	var label_pos := grip + p.direction_to(grip) * 44
	draw_rect(Rect2(label_pos - Vector2(28,11),Vector2(56,22)), INK)
	_text(label_pos, "%.1f m" % path.stop, ORANGE, 13)


func _pick(pos: Vector2) -> int:
	var best := -1
	var distance := INF
	for i in rows.size():
		var row := rows[i]
		var d := pos.distance_to(_badge(row))
		var diff := (pos - _screen(row.entry)).rotated(-_angle) / _scale()
		var along := diff.dot(row.outward)
		var across := absf(diff.cross(row.outward))
		var band := float(row.crossing_width) * 0.5
		var inside: bool = absf(along) <= band if row.kind == "walk" else along >= row.stop_offset and along <= _approach
		if d < distance and (d < 20.0 or (inside and across <= row.width * 0.5)):
			distance = d
			best = i
	return best


func _handle(pos: Vector2) -> int:
	var path: JunctionPath.Wait = rows[selected].get("path")
	if path == null:
		return Drag.NONE
	var stop := path.pose_at(path.stop)
	var side := stop.basis.z * path.source.width * 0.48
	var handles := _handles(path)
	var center := _project(stop.origin)
	var grip := _stop_grip(center, _project(stop.origin + side) - center, handles)
	if grip.distance_to(pos) <= 10.0:
		return Drag.STOP
	if pos.distance_to(handles[0]) <= HIT:
		return Drag.FIRST
	if pos.distance_to(handles[1]) <= HIT:
		return Drag.SECOND
	var near := Geometry2D.get_closest_point_to_segment(pos, _project(stop.origin - side), _project(stop.origin + side))
	return Drag.STOP if near.distance_to(pos) <= 10.0 else Drag.NONE


func _gui_input(event: InputEvent) -> void:
	if rows.is_empty():
		return
	if event is InputEventMouseMotion:
		if _drag == Drag.PAN:
			_pan += event.relative
		elif is_dragging():
			_move(event.position)
		else:
			var handle := _handle(event.position)
			var hit := _pick(event.position) if handle == Drag.NONE else -1
			mouse_default_cursor_shape = CURSOR_DRAG if handle != Drag.NONE else (CURSOR_POINTING_HAND if hit >= 0 else CURSOR_ARROW)
			if hit == _hover and handle == _hover_handle:
				return
			_hover = hit
			_hover_handle = handle
			if handle != Drag.NONE:
				hint_changed.emit(["", "拖动调整驶入曲线", "拖动调整驶出曲线", "拖动调整待行长度"][handle])
			elif hit >= 0:
				var row := rows[hit]
				hint_changed.emit("  ·  ".join([row.edge_label, row.label, row.route]) if row.route else row.edge_label + "  ·  " + row.label)
			else:
				hint_changed.emit("")
		queue_redraw()
	if not event is InputEventMouseButton:
		return
	accept_event()
	var pos: Vector2 = event.position
	match event.button_index:
		MOUSE_BUTTON_WHEEL_UP, MOUSE_BUTTON_WHEEL_DOWN:
			if event.pressed:
				_zoom_at(pos, event.button_index == MOUSE_BUTTON_WHEEL_UP)
		MOUSE_BUTTON_MIDDLE:
			if event.pressed and _drag == Drag.NONE:
				_start_pan(MOUSE_BUTTON_MIDDLE)
			elif not event.pressed and _pan_button == MOUSE_BUTTON_MIDDLE:
				cancel_drag()
		MOUSE_BUTTON_RIGHT:
			if event.pressed:
				cancel_drag()
		MOUSE_BUTTON_LEFT:
			if event.pressed:
				if _drag != Drag.NONE:
					return
				_grab = pos
				_drag = _handle(pos)
				if _drag == Drag.NONE:
					var hit := _pick(pos)
					if hit >= 0:
						picked.emit(hit)
					else:
						_start_pan(MOUSE_BUTTON_LEFT)
			elif _pan_button == MOUSE_BUTTON_LEFT:
				cancel_drag()
			elif is_dragging():
				_move(pos)
				if _moved and not _invalid:
					if _drag == Drag.STOP:
						edit_length.emit(_length)
					else:
						edit_curve.emit(_controls)
				cancel_drag()
	queue_redraw()


func _start_pan(button: MouseButton) -> void:
	_leave()
	_drag = Drag.PAN
	_pan_button = button
	mouse_default_cursor_shape = CURSOR_DRAG


func _move(pos: Vector2) -> void:
	if not _moved and pos.distance_to(_grab) < 2.0:
		return
	_moved = true
	var path: JunctionPath.Wait = rows[selected].path
	var delta := (pos - _grab).rotated(-_angle) / _scale()
	if _drag == Drag.STOP:
		var at := path.pose_at(path.stop).origin
		var target := Vector2(at.x, at.z) + delta
		var best := INF
		for i in range(1, path.points.size()):
			var a := PointUtil.point_to_xz(path.points[i - 1])
			var b := PointUtil.point_to_xz(path.points[i])
			var near := Geometry2D.get_closest_point_to_segment(target, a, b)
			var d := near.distance_squared_to(target)
			if d < best:
				best = d
				_length = path.cum[i - 1] + a.distance_to(near)
		_length = JunctionDesign.clamp_wait_length(snappedf(minf(_length, path.total * JunctionPath.MAX_WAIT_SHARE), 0.1))
		_preview = path.preview(rows[selected].controls, _length)
	else:
		var change := Vector3(delta.x, 0, delta.y)
		_controls = path.controls_from_world(path.c1 + change if _drag == Drag.FIRST else path.c1, path.c2 + change if _drag == Drag.SECOND else path.c2)
		_preview = path.preview(_controls)
	_invalid = _preview == null
	hint_changed.emit("曲线回折或超出范围" if _invalid else "待行长度 %.1f 米" % _preview.stop)


func is_dragging() -> bool:
	return _drag != Drag.NONE and _drag != Drag.PAN


func _leave() -> void:
	_hover = -1
	_hover_handle = Drag.NONE
	if not is_dragging():
		mouse_default_cursor_shape = CURSOR_DRAG if _drag == Drag.PAN else CURSOR_ARROW
		hint_changed.emit("")
	queue_redraw()


func cancel_drag() -> void:
	_drag = Drag.NONE
	_pan_button = MOUSE_BUTTON_NONE
	_preview = null
	_moved = false
	_invalid = false
	_leave()
