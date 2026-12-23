extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_build_readout|deps=build_bus.gd,build_hint.gd|callers=scenes/hud/build_readout.tscn|risk=2
#@ai:tags=hud,readout,build.hint,caption,guide,tab,input,color
# @AI:INVARIANT HUD-only projected coordinates; guides never intercept 3D mouse input

@onready var _text: Label = $Caption
@onready var _style: StyleBoxFlat = _text.get_theme_stylebox(&"normal")
var _target := Vector2.INF
var _start := Vector2.INF
var _metrics: Dictionary[String, String] = {}
var _header: Dictionary[String, Rect2] = {}
var _chip := StyleBoxFlat.new()
const PLAN_COLOR := Color("ffb160")
const HEIGHT_COLOR := Color("78e2ea")
const CURVE_COLOR := Color("c5b6ff")
var _lines := PackedVector2Array()
var _centerline := PackedVector2Array()
var _segments: Array[Dictionary] = []
var _obstacles: Array[Rect2] = []
var _color := BuildHint.tint(BuildHint.Level.NORMAL)
var edit_key: Callable


# @AI:FN <=build_bus.gd:readout_changed ; <=build_bus.gd:readout_hidden ; <=build_bus.gd:build_key_handler_changed
func _ready() -> void:
	_chip.bg_color = Color("11171ff5")
	_chip.set_corner_radius_all(7)
	HudBuildBus.readout_changed.connect(_on_readout_changed)
	HudBuildBus.readout_hidden.connect(_on_readout_hidden)
	HudBuildBus.build_key_handler_changed.connect(_on_build_key_handler_changed)


func _input(event: InputEvent) -> void:
	if not event is InputEventKey or not event.pressed or event.echo:
		return
	# Tab must reach the dimensional editor before Godot's focus navigation.
	if event.keycode in [KEY_TAB, KEY_ESCAPE] and edit_key.is_valid() and edit_key.call(event):
		get_viewport().set_input_as_handled()


# @AI:FN <=_on_readout_changed ; level -> BuildHint.tint color, widget owns the projected markers
func _on_readout_changed(level: int, caption: String, marker: Vector2, guides: Dictionary) -> void:
	_start = guides.get("start", Vector2.INF)
	_metrics.assign(guides.get("metrics", {}))
	_centerline = guides.get("centerline", PackedVector2Array())
	_segments.assign(guides.get("segments", []))
	display(caption, BuildHint.tint(level), marker, guides.get("points", PackedVector2Array()))


func _on_readout_hidden() -> void:
	_segments.clear()
	_metrics.clear()
	_header.clear()
	hide()


func _on_build_key_handler_changed(handler: Callable) -> void:
	edit_key = handler


func display(caption: String, color: Color, target: Vector2, guides: PackedVector2Array) -> void:
	show()
	_lines = guides
	_target = target
	_color = color
	if _text.text != caption:
		_text.text = caption
	# Keep a readable pixel floor when the entire HUD scales down on smaller displays.
	var scale_x := maxf(0.5, get_viewport().get_final_transform().get_scale().x)
	var font_size := clampi(ceili(13.0 / scale_x), 15, 22)
	if _text.get_theme_font_size(&"font_size") != font_size:
		_text.add_theme_font_size_override(&"font_size", font_size)
	var font := _text.get_theme_font(&"font")
	var width := font.get_multiline_string_size(caption, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x + 32
	_text.custom_minimum_size.x = minf(clampf(width, 8 * font_size, 27 * font_size), maxf(1, size.x - 24))
	# Autowrap computes height from the actual width, which starts at zero on the first preview.
	if not is_equal_approx(_text.size.x, _text.custom_minimum_size.x):
		_text.size.x = _text.custom_minimum_size.x
		_text.update_minimum_size()
	_text.reset_size()
	_obstacles.clear()
	_collect_obstacles(get_parent(), _obstacles)
	_layout_header(font, font_size)
	if _style.border_color != color:
		_style.border_color = color
	_text.position = _caption_position(get_local_mouse_position())
	queue_redraw()


func _caption_position(mouse: Vector2) -> Vector2:
	var pad := Vector2.ONE * 8
	var limit := (size - _text.size - pad).max(pad)
	var gap := Vector2(24, 20)
	var anchor := _target if Rect2(Vector2.ZERO, size).has_point(_target) else mouse
	var preferred := (anchor + gap).clamp(pad, limit)
	var fallback := Vector2.INF
	var above := -_text.size.y - gap.y
	var clearance := 76.0
	for offset in [gap, Vector2(-_text.size.x - gap.x, gap.y),
			Vector2(gap.x, above), -_text.size - gap,
			Vector2(gap.x, above - clearance), Vector2(-_text.size.x - gap.x, above - clearance),
			Vector2(gap.x, gap.y + clearance), Vector2(-_text.size.x - gap.x, gap.y + clearance),
			Vector2(gap.x, -anchor.y), Vector2(-_text.size.x - gap.x, -anchor.y),
			size * 0.5 - _text.size * 0.5 - anchor]:
		var pos := (anchor + Vector2(offset)).clamp(pad, limit)
		for obstacle in _obstacles:
			if Rect2(pos, _text.size).intersects(obstacle):
				# Slide past the closest edge of the top/bottom strip or side panel.
				if obstacle.size.x > obstacle.size.y:
					pos.y = obstacle.end.y if obstacle.get_center().y < size.y / 2 else obstacle.position.y - _text.size.y
				else:
					pos.x = obstacle.end.x if obstacle.get_center().x < size.x / 2 else obstacle.position.x - _text.size.x
				pos = pos.clamp(pad, limit)
		var rect := Rect2(pos, _text.size)
		if rect.grow(6).has_point(mouse) or (_target.is_finite() and rect.grow(8).has_point(_target)):
			continue
		var clear := true
		for obstacle in _obstacles:
			if rect.intersects(obstacle):
				clear = false
				break
		if not clear:
			continue
		if not fallback.is_finite():
			fallback = pos
		var road_margin := rect.grow(32)
		for point in _centerline:
			if road_margin.has_point(point):
				clear = false
				break
		if clear:
			for segment in _segments:
				if rect.grow(55).has_point(segment["center"]):
					clear = false
					break
		if clear:
			return pos
	return fallback if fallback.is_finite() else preferred


# @AI:FN <=_caption_position ; gather visible panels, including chrome panels nested in the ignore-mouse shell
func _collect_obstacles(node: Node, out: Array[Rect2]) -> void:
	for child in node.get_children():
		if child == self or not child is Control:
			continue
		var control := child as Control
		if not control.visible:
			continue
		if control is PanelContainer:
			out.append((get_global_transform().affine_inverse() * control.get_global_rect()).grow(4))
		elif control.mouse_filter == Control.MOUSE_FILTER_IGNORE:
			_collect_obstacles(control, out)


# Reserve a stable row below the toolbar before placing the moving action prompt.
func _layout_header(font: Font, font_size: int) -> void:
	_header.clear()
	if _metrics.is_empty():
		return
	var gap := 10.0
	var row := Vector2.ZERO
	for key in ["length", "bearing", "width"]:
		var extent := font.get_string_size(_metrics[key], HORIZONTAL_ALIGNMENT_LEFT, -1, font_size) + Vector2(34, 18)
		_header[key] = Rect2(Vector2(row.x, 0), extent)
		row.x += extent.x + gap
		row.y = maxf(row.y, extent.y)
	row.x -= gap
	var top := 12.0
	for panel in _obstacles:
		if panel.position.y <= 4 and panel.size.x > size.x * 0.7:
			top = maxf(top, panel.end.y + 12)
	for i in 4:
		var pos := Vector2(roundf((size.x - row.x) * 0.5), top + i * (row.y + gap))
		var rect := Rect2(pos, row)
		for panel in _obstacles:
			if rect.intersects(panel):
				rect.position.x = panel.end.x + gap if panel.get_center().x < size.x * 0.5 else panel.position.x - gap - row.x
		if not _fits(rect, _obstacles) or rect.grow(18).has_point(_target) or rect.grow(18).has_point(_start):
			continue
		for key in _header:
			_header[key].position += rect.position
		_obstacles.append(rect.grow(5))
		return
	_header.clear()


func _fits(rect: Rect2, occupied: Array[Rect2]) -> bool:
	if not Rect2(Vector2.ZERO, size).grow(-6).encloses(rect):
		return false
	for other in occupied:
		if rect.grow(4).intersects(other):
			return false
	return true


func _paint_metric(key: String, rect: Rect2, tint: Color, font: Font, font_size: int) -> void:
	draw_style_box(_chip, rect)
	var x := rect.position.x + 12
	var y := rect.get_center().y
	draw_circle(Vector2(x, y), 3.5, tint, true, -1, true)
	var baseline := y + (font.get_ascent(font_size) - font.get_descent(font_size)) * 0.5
	draw_string(font, Vector2(x + 10, baseline).round(), _metrics[key], HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color("f4f7fb"))


func _place_metric(key: String, anchor: Vector2, direction: Vector2, tint: Color, occupied: Array[Rect2]) -> void:
	if not _metrics.has(key) or not anchor.is_finite():
		return
	var font := _text.get_theme_font(&"font")
	var font_size := _text.get_theme_font_size(&"font_size") - 1
	var extent := font.get_string_size(_metrics[key], HORIZONTAL_ALIGNMENT_LEFT, -1, font_size) + Vector2(34, 12)
	var bounds := Rect2(Vector2.ZERO, size).grow(-8)
	anchor = anchor.clamp(bounds.position, bounds.end)
	for gap: float in [48.0, 98.0, 152.0]:
		for side: Vector2 in [direction, -direction, Vector2.LEFT, Vector2.RIGHT, Vector2.UP, Vector2.DOWN]:
			var offset := side * (extent.dot(side.abs()) * 0.5 + gap)
			var pos := (anchor + offset - extent * 0.5).clamp(bounds.position, bounds.end - extent)
			var rect := Rect2(pos.round(), extent)
			if not _fits(rect, occupied) or rect.grow(16).has_point(anchor):
				continue
			var clear := true
			for point in _centerline:
				if rect.grow(26).has_point(point):
					clear = false
					break
			if not clear:
				continue
			if key in ["start", "end"] and bounds.has_point(_start if key == "start" else _target):
				var foot := anchor.clamp(rect.position, rect.end)
				draw_line(anchor, foot, Color(tint, 0.75), 1.5, true)
			_paint_metric(key, rect, tint, font, font_size)
			occupied.append(rect)
			return


func _draw() -> void:
	for i in range(0, _lines.size(), 2):
		var a := _lines[i]
		var b := _lines[i + 1]
		if a.is_finite() and b.is_finite() and a.distance_to(b) > 1.0:
			draw_dashed_line(a, b, Color(BuildHint.tint(BuildHint.Level.SNAP), 0.80), 1.5, 9)
	if _target.is_finite():
		draw_circle(_target, 7.0, _color, false, 2.0, true)
		draw_circle(_target, 2.5, _color)
	if _start.is_finite():
		draw_circle(_start, 5, HEIGHT_COLOR, false, 2.0, true)
	for key in _header:
		_paint_metric(key, _header[key], PLAN_COLOR, _text.get_theme_font(&"font"), _text.get_theme_font_size(&"font_size"))
	_draw_segment_labels()


func _draw_segment_labels() -> void:
	var font := _text.get_theme_font(&"font")
	var font_size := _text.get_theme_font_size(&"font_size") - 1
	var occupied: Array[Rect2] = [Rect2(_text.position, _text.size).grow(6)]
	occupied.append_array(_obstacles)
	if _target.is_finite():
		occupied.append(Rect2(_target - Vector2.ONE * 12, Vector2.ONE * 24))
	occupied.append(Rect2(get_local_mouse_position() - Vector2.ONE * 12, Vector2.ONE * 24))
	if _metrics.is_empty():
		return
	var middle := _centerline[_centerline.size() / 2] if not _centerline.is_empty() else size * 0.5
	var normal := Vector2.DOWN
	if _centerline.size() > 1:
		var axis := _centerline[-1] - _centerline[0]
		if axis.length_squared() > 1.0:
			normal = axis.normalized().orthogonal()
			if normal.y < 0:
				normal = -normal
	if _header.is_empty():
		for key in ["length", "bearing", "width"]:
			_place_metric(key, size * Vector2(0.5, 0.15), Vector2.DOWN, PLAN_COLOR, occupied)
	_place_metric("start", _start, -normal, HEIGHT_COLOR, occupied)
	_place_metric("end", _target, -normal, HEIGHT_COLOR, occupied)
	for segment in _segments:
		var center: Vector2 = segment.get("center", Vector2.INF)
		var a: Vector2 = segment.get("a", Vector2.INF)
		var b: Vector2 = segment.get("b", Vector2.INF)
		if not center.is_finite() or not a.is_finite() or not b.is_finite() or a.distance_to(b) < 42.0:
			continue
		var label := "%02d   %.1f m" % [int(segment.get("index", 0)), float(segment.get("length", 0.0))]
		var extent := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size) + Vector2(14, 8)
		var perpendicular := (b - a).normalized().orthogonal()
		var distance := extent.dot(perpendicular.abs()) * 0.5 + float(segment["clearance"]) + 7.0
		for side in [1.0, -1.0]:
			var rect := Rect2(center + perpendicular * side * distance - extent * 0.5, extent)
			if not _fits(rect, occupied):
				continue
			draw_line(center, rect.get_center(), Color(0.92, 0.96, 1.0, 0.8), 1.5, true)
			draw_circle(center, 3, Color.WHITE)
			draw_rect(rect, Color(0.055, 0.065, 0.075, 0.96))
			var tint: Color = segment.get("color", Color.WHITE)
			draw_rect(Rect2(rect.position, Vector2(3, rect.size.y)), tint)
			draw_string(font, rect.position + Vector2(8, 4 + font.get_ascent(font_size)), label, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, Color.WHITE)
			occupied.append(rect)
			break
	_place_metric("grade", middle, normal, HEIGHT_COLOR, occupied)
	_place_metric("curve", middle, -normal, CURVE_COLOR, occupied)
