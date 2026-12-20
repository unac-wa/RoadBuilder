extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_build_readout|deps=build_bus.gd,build_hint.gd|callers=scenes/hud/build_readout.tscn|risk=2
#@ai:tags=hud,readout,build.hint,caption,guide,tab,input,color
# @AI:INVARIANT HUD-only projected coordinates; guides never intercept 3D mouse input

@onready var _text: Label = $Caption
@onready var _style: StyleBoxFlat = _text.get_theme_stylebox(&"normal")
var _target := Vector2.INF
var _lines := PackedVector2Array()
var _color := BuildHint.tint(BuildHint.Level.NORMAL)
var edit_key: Callable


# @AI:FN <=build_bus.gd:readout_changed ; <=build_bus.gd:readout_hidden ; <=build_bus.gd:build_key_handler_changed
func _ready() -> void:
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
func _on_readout_changed(level: int, caption: String, marker: Vector2, guides: PackedVector2Array) -> void:
	display(caption, BuildHint.tint(level), marker, guides)


func _on_readout_hidden() -> void:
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
		_text.reset_size()
	if _style.border_color != color:
		_style.border_color = color
	_text.position = _caption_position(get_local_mouse_position())
	queue_redraw()


func _caption_position(mouse: Vector2) -> Vector2:
	var pad := Vector2.ONE * 8
	var limit := (size - _text.size - pad).max(pad)
	var gap := Vector2(24, 20)
	var preferred := (mouse + gap).clamp(pad, limit)
	var obstacles: Array[Rect2] = []
	_collect_obstacles(get_parent(), obstacles)
	for offset in [gap, Vector2(-_text.size.x - gap.x, gap.y),
			Vector2(gap.x, -_text.size.y - gap.y), -_text.size - gap]:
		var pos := (mouse + Vector2(offset)).clamp(pad, limit)
		for obstacle in obstacles:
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
		for obstacle in obstacles:
			if rect.intersects(obstacle):
				clear = false
				break
		if clear:
			return pos
	return preferred


# @AI:FN <=_caption_position ; gather visible panels, including chrome panels nested in the ignore-mouse shell
func _collect_obstacles(node: Node, out: Array[Rect2]) -> void:
	for child in node.get_children():
		if child == self or not child is Control:
			continue
		var control := child as Control
		if not control.visible:
			continue
		if control is PanelContainer:
			out.append(control.get_rect().grow(4))
		elif control.mouse_filter == Control.MOUSE_FILTER_IGNORE:
			_collect_obstacles(control, out)


func _draw() -> void:
	for i in range(0, _lines.size(), 2):
		var a := _lines[i]
		var b := _lines[i + 1]
		if a.is_finite() and b.is_finite() and a.distance_to(b) > 1.0:
			draw_dashed_line(a, b, Color(BuildHint.tint(BuildHint.Level.SNAP), 0.80), 1.5, 9)
	if _target.is_finite():
		draw_circle(_target, 7.0, _color, false, 2.0, true)
		draw_circle(_target, 2.5, _color)
