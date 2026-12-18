class_name HudRadialMenu
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_radial_wheel|deps=none|callers=hud.gd,main_input.gd,test_editor_interaction.gd|risk=3
#@ai:tags=radial,wheel,right.click,hud,tool,tool.split,tool.merge,tool.line,tween,animation,fade,expand,sub.menu,guide.line,guide.edit

var _actions: Array = []
var _sector_step := 45.0


const TOP_ANGLE_DEG := -90.0
const INNER_RADIUS := 46.0
const OUTER_RADIUS := 150.0
const LABEL_RADIUS := 105.0
const ARC_SEGMENTS := 12
const FONT_SIZE := 16
const SLOT_NONE := -99

const OPEN_TIME := 0.18
const FADE_TIME := 0.50
const HOVER_TIME := 0.12
const RETRACT_DISTANCE := 34.0
const RING_PUSH := 6.0
const HOVER_LIFT := 12.0
const INACTIVE_ALPHA := 0.65
const INACTIVE_INSET := 2.0
const INACTIVE_GAP := 0.03
const EDGE_MARGIN := OUTER_RADIUS + RING_PUSH + HOVER_LIFT + 12.0

enum Action {
	NONE, LINE, SPLIT, MERGE, GUIDE, MARKINGS, LANES, REPLACE, COPY,
	ELEVATION, DELETE, DIRECTION, KIND, INSERT, REMOVE, SIGNALS, SHAPE,
	BUILD, SELECT, PICK,
}

const LABELS := ["取消", "手动画线", "插入节点", "删节点", "导向连接", "设置标线",
	"编辑车道", "道路替换", "复制参数", "编辑高程", "删除道路", "反向行驶",
	"修改类型", "插入车道", "删除车道", "信号配时", "交口形状", "建造", "选择", "吸管"]


func configure(mode: int, lane: bool) -> void:
	match mode:
		RoadHUD.SelectionMode.JUNCTION:
			_actions = [Action.MARKINGS, Action.GUIDE, Action.SIGNALS, Action.SHAPE, Action.MERGE, Action.LINE]
		RoadHUD.SelectionMode.ROAD:
			if lane:
				_actions = [Action.MARKINGS, Action.KIND, Action.DIRECTION, Action.INSERT, Action.REMOVE, Action.LINE]
			else:
				_actions = [Action.MARKINGS, Action.LANES, Action.SPLIT, Action.ELEVATION,
					Action.REPLACE, Action.COPY, Action.DELETE, Action.LINE]
		_:
			_actions = [Action.BUILD, Action.SELECT, Action.PICK]
	_sector_step = 360.0 / _actions.size()


const COLOR_SHADOW := Color(0.0, 0.0, 0.0, 0.18)
const COLOR_SLOT := Color(0.09, 0.09, 0.098, 0.95)
const COLOR_HOVER := Color(0.945, 0.49, 0.125, 0.98)
const COLOR_BORDER := Color(0.28, 0.28, 0.3, 0.9)
const COLOR_LABEL := Color(0.95, 0.95, 0.95)
const COLOR_LABEL_SHADOW := Color(0.0, 0.0, 0.0, 0.65)

var _center := Vector2.ZERO
var _open := false
var _hover := SLOT_NONE
var _spread := 0.0
var _ring_push := 0.0
var _sector_lifts := PackedFloat32Array()
var _motion: Tween
var _hover_motion: Tween


func _ready() -> void:
	configure(RoadHUD.SelectionMode.NONE, false)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	visible = false


func open(center_viewport: Vector2) -> void:
	_stop_motion()
	_spread = 0.0
	_ring_push = 0.0
	_sector_lifts.resize(_actions.size())
	_sector_lifts.fill(0.0)
	modulate.a = 1.0
	_center = to_local_viewport(center_viewport)
	var margin := Vector2.ONE * EDGE_MARGIN
	_center = _center.clamp(margin, size.max(margin * 2.0) - margin)
	_open = true
	_hover = SLOT_NONE
	show()
	queue_redraw()
	_motion = create_tween()
	_motion.tween_method(_set_spread, 0.0, 1.0, OPEN_TIME).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func close(confirmed := false) -> void:
	_open = false
	_stop_motion()
	if not confirmed or _hover == SLOT_NONE:
		hide()
		return
	# Keep the confirmed sector at its current position while it fades.
	queue_redraw()
	_motion = create_tween()
	_motion.tween_property(self, "modulate:a", 0.0, FADE_TIME).set_trans(Tween.TRANS_SINE)
	_motion.tween_callback(hide)


func _stop_motion() -> void:
	if _motion != null:
		_motion.kill()
	if _hover_motion != null:
		_hover_motion.kill()


func _set_spread(value: float) -> void:
	_spread = value
	queue_redraw()


func set_cursor(cursor_viewport: Vector2) -> void:
	if not _open:
		return
	var offset := to_local_viewport(cursor_viewport) - _center
	var next := SLOT_NONE
	if offset.length() >= INNER_RADIUS:
		var angle := rad_to_deg(offset.angle()) - TOP_ANGLE_DEG
		next = wrapi(roundi(angle / _sector_step), 0, _actions.size())
	if next != _hover:
		_hover = next
		_animate_hover()
		queue_redraw()


func _animate_hover() -> void:
	if _hover_motion != null:
		_hover_motion.kill()
	_hover_motion = create_tween()
	_hover_motion.tween_method(_update_hover_offsets.bind(_ring_push, _sector_lifts.duplicate()),
		0.0, 1.0, HOVER_TIME).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _update_hover_offsets(weight: float, initial_push: float, initial_lifts: PackedFloat32Array) -> void:
	_ring_push = lerpf(initial_push, 0.0 if _hover == SLOT_NONE else RING_PUSH, weight)
	for i in _sector_lifts.size():
		_sector_lifts[i] = lerpf(initial_lifts[i], HOVER_LIFT if i == _hover else 0.0, weight)
	queue_redraw()


func current_action() -> int:
	if not _open or _hover == SLOT_NONE:
		return Action.NONE
	return _actions[_hover]


func to_local_viewport(point: Vector2) -> Vector2:
	return get_global_transform_with_canvas().affine_inverse() * point


func _draw() -> void:
	var retraction := RETRACT_DISTANCE * (1.0 - _spread)
	var inner := INNER_RADIUS - retraction
	var outer := OUTER_RADIUS - retraction + _ring_push
	var label_radius := LABEL_RADIUS - retraction + _ring_push
	var gap := lerpf(0.001, 0.013, _spread)
	var alpha := smoothstep(0.0, 0.65, _spread)
	if _open:
		draw_circle(_center + Vector2(0, 5), outer + 8, Color(COLOR_SHADOW, COLOR_SHADOW.a * alpha))
	for i in _actions.size():
		var hovered := i == _hover
		if not _open and not hovered:
			continue
		var angle := TOP_ANGLE_DEG + float(i) * _sector_step
		var tint := COLOR_HOVER if hovered else COLOR_SLOT
		var lift := _sector_lifts[i]
		var dim := clampf(_ring_push / RING_PUSH - lift / HOVER_LIFT, 0.0, 1.0)
		var sector_alpha := alpha * lerpf(1.0, INACTIVE_ALPHA, dim)
		var inset := INACTIVE_INSET * dim
		_draw_sector(angle, inner + _ring_push + lift + inset, outer + lift - inset,
			gap + INACTIVE_GAP * dim, _sector_step,
			Color(tint, tint.a * sector_alpha), Color(COLOR_BORDER, COLOR_BORDER.a * sector_alpha))
		_draw_label(LABELS[_actions[i]], angle, label_radius + lift,
			Color.BLACK if hovered else COLOR_LABEL, sector_alpha)
	if not _open:
		return
	var cancel_alpha := lerpf(1.0, INACTIVE_ALPHA, _ring_push / RING_PUSH)
	draw_circle(_center, inner - 2.0, Color(COLOR_SLOT, COLOR_SLOT.a * alpha * cancel_alpha))
	var font := get_theme_default_font()
	var center_alpha := smoothstep(0.45, 1.0, _spread) * cancel_alpha
	draw_string(font, _center + Vector2(-45, 5), LABELS[current_action()], HORIZONTAL_ALIGNMENT_CENTER, 90, 15, Color(COLOR_LABEL, center_alpha))


func _draw_sector(mid_deg: float, inner: float, outer: float, gap: float, width_deg: float, tint: Color, outline: Color) -> void:
	var mid := deg_to_rad(mid_deg)
	var half := deg_to_rad(width_deg * 0.5)
	var start := mid - half + gap
	var end := mid + half - gap
	var points := PackedVector2Array()
	for i in range(ARC_SEGMENTS + 1):
		var ang := lerpf(start, end, float(i) / float(ARC_SEGMENTS))
		points.append(_center + Vector2(cos(ang), sin(ang)) * outer)
	for i in range(ARC_SEGMENTS + 1):
		var ang := lerpf(end, start, float(i) / float(ARC_SEGMENTS))
		points.append(_center + Vector2(cos(ang), sin(ang)) * inner)
	draw_colored_polygon(points, tint)
	if outline.a <= 0.01:
		return
	var closed := points.duplicate()
	closed.append(points[0])
	draw_polyline(closed, outline, 1.5, true)


func _draw_label(text: String, mid_deg: float, radius: float, tint: Color, alpha: float) -> void:
	var font := get_theme_default_font()
	if font == null:
		return
	var width := OUTER_RADIUS - INNER_RADIUS
	var mid := deg_to_rad(mid_deg)
	var anchor := _center + Vector2(cos(mid), sin(mid)) * radius
	var origin := anchor + Vector2(-width * 0.5, font.get_ascent(FONT_SIZE) * 0.5)
	draw_string(font, origin + Vector2(0.0, 1.5), text, HORIZONTAL_ALIGNMENT_CENTER, width, FONT_SIZE, Color(COLOR_LABEL_SHADOW, COLOR_LABEL_SHADOW.a * alpha))
	draw_string(font, origin, text, HORIZONTAL_ALIGNMENT_CENTER, width, FONT_SIZE, Color(tint, tint.a * alpha))
