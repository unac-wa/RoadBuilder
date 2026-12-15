class_name RoadRadialMenu
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_radial_wheel|deps=none|callers=hud.gd,hud_base.gd,main.gd|risk=3
#@ai:tags=radial,wheel,right.click,hud,tool,tool.split,tool.merge,tool.line,tween,animation,fade,expand,sub.menu,guide.line,guide.edit
# @AI:INVARIANT level 0 slot id: 0 = line, +1 = node group, +2 = junction group, -99 = centre
# @AI:INVARIANT level 1 ignores the level 0 hit test: only the parent slot brings level 0 back
# @AI:INVARIANT hit test is angle only: past the outer rim the sector under the cursor still wins
# @AI:INVARIANT mouse_filter stays IGNORE: the 3D tools must keep receiving every click
# @AI:HAZARD every new tween kills the old one: stacked tweens make the ring jitter

# @AI:VAR level 0 ring geometry in HUD design units: compact ring, narrow label band
# @AI:VAR slot ids: 0 = top, +1 = upper right, +2 = lower right, -3 = bottom, -2 = lower left, -1 = upper left
const SECTOR_COUNT := 6
const SECTOR_STEP_DEG := 60.0
const TOP_ANGLE_DEG := -90.0
const INNER_RADIUS := 46.0
const OUTER_RADIUS := 118.0
const LABEL_RADIUS := 82.0
const ARC_SEGMENTS := 12
const RIM_WIDTH := 2.0
const FONT_SIZE := 16
const CENTRE_FONT_SIZE := 15
const SLOT_NONE := -99
# @AI:VAR group opened only while a junction node is selected, otherwise the slot freezes
const JUNCTION_SLOT := 2

# @AI:VAR level 1 ring: third concentric circle, children split the 120 degree span below it
const SUB_INNER_RADIUS := 134.0
const SUB_OUTER_RADIUS := 202.0
const SUB_LABEL_RADIUS := 168.0
const SUB_SPAN_DEG := 120.0

# @AI:VAR motion: no gap while idle, every slot opens up once one is hovered
const SECTOR_GAP_DEG := 3.5
const RING_PUSH := 5.0
const SELECT_LIFT := 12.0
const MOTION_TIME := 0.18
const FADE_TIME := 0.18
const DIM_ALPHA := 0.35

# @AI:VAR plain level 0 buttons own a direct action, group slots grow a third ring instead
const SLOT_LABELS := {
	0: "设置标线",
}

# @AI:VAR action ids handed to main.gd when the right button is released
enum Action {
	NONE,
	LINE,
	SPLIT,
	MERGE,
	GUIDE,
}

# @AI:VAR plain button actions: a slot without an entry here releases as NONE
const SLOT_ACTIONS := {
	0: Action.LINE,
}

# @AI:VAR group table: any level 0 slot may own level 1, children are keyed -1 / +1 around it
# @AI:VAR slot +2 (lower right) is the junction group, its only child arms the lane link edit
const GROUPS := {
	1: {
		"label": "节点",
		"children": {-1: "增节点", 1: "删节点"},
		"actions": {-1: Action.SPLIT, 1: Action.MERGE},
	},
	2: {
		"label": "路口",
		"children": {0: "导向连线"},
		"actions": {0: Action.GUIDE},
	},
}

# @AI:VAR palette: flat fill, mirrors hud_base card bg / border / accent, outer drop shadow only
const COLOR_SHADOW := Color(0.0, 0.0, 0.0, 0.18)
const COLOR_SHADOW_SOFT := Color(0.0, 0.0, 0.0, 0.09)
const COLOR_SLOT := Color(0.09, 0.09, 0.098, 0.95)
const COLOR_SLOT_DEAD := Color(0.09, 0.09, 0.098, 0.5)
const COLOR_HOVER := Color(0.945, 0.49, 0.125, 0.98)
const COLOR_BORDER := Color(0.28, 0.28, 0.3, 0.9)
const COLOR_HOVER_BORDER := Color(1.0, 0.72, 0.36, 1.0)
const COLOR_SEPARATOR := Color(0.0, 0.0, 0.0, 0.5)
const COLOR_LABEL := Color(0.95, 0.95, 0.95)
const COLOR_LABEL_SHADOW := Color(0.0, 0.0, 0.0, 0.65)
const COLOR_HINT := Color(0.52, 0.52, 0.55)

# @AI:VAR live state: _level switches the whole hit test, _parent names the level 0 entry slot
var _center := Vector2.ZERO
var _open := false
var _level := 0
var _parent := SLOT_NONE
var _hover := SLOT_NONE
var _sub := SLOT_NONE
# @AI:VAR latch: true once the cursor left the parent button, only then a return closes level 1
var _parent_left := false
# @AI:VAR rearm: true once the cursor was outside the button area, a later entry opens level 1
var _parent_rearm := false
var _expand := 0.0
var _sub_expand := 0.0
# @AI:VAR selection gate of JUNCTION_SLOT, pushed by hud.gd:set_selection_mode
var _junction_ready := false
var _expand_tween: Tween
var _sub_tween: Tween
var _fade_tween: Tween



# @AI:FN entry ; invisible until main.gd opens it, never eats the mouse
func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	modulate.a = 0.0
	visible = false



# @AI:FN <=hud_base.gd:radial_open ; viewport press point becomes the wheel centre
func open(center_viewport: Vector2) -> void:
	_kill_tweens()
	_center = to_local_viewport(center_viewport)
	_open = true
	_level = 0
	_parent = SLOT_NONE
	_hover = SLOT_NONE
	_sub = SLOT_NONE
	_parent_left = false
	_parent_rearm = false
	_set_expand(0.0)
	_set_sub_expand(0.0)
	modulate.a = 1.0
	visible = true
	queue_redraw()


# @AI:FN <=hud_base.gd:radial_close ; fade out on the last highlight, hide on arrival
func close() -> void:
	if not _open:
		return
	_open = false
	_kill_tweens()
	_fade_tween = create_tween()
	_fade_tween.tween_property(self, "modulate:a", 0.0, FADE_TIME).set_trans(Tween.TRANS_SINE)
	_fade_tween.tween_callback(hide)


# @AI:FN <=hud.gd:set_selection_mode ; a frozen junction slot draws dead and never opens level 1
func set_junction_ready(on: bool) -> void:
	if _junction_ready == on:
		return
	_junction_ready = on
	if not on and _level == 1 and _parent == JUNCTION_SLOT:
		_exit_sub()
	queue_redraw()


# @AI:FN <=hud.gd:radial_move ; level 0 aims, level 1 only answers to its own parent slot
func set_cursor(cursor_viewport: Vector2) -> void:
	if not _open:
		return
	var local := to_local_viewport(cursor_viewport)
	if _level == 0:
		_cursor_level_zero(local)
		return
	_cursor_level_one(local)


# @AI:FN <=hud_base.gd:radial_action ; the release point decides the action
func current_action() -> int:
	if not _open:
		return Action.NONE
	if _level == 1:
		if not GROUPS.has(_parent):
			return Action.NONE
		var actions: Dictionary = GROUPS[_parent]["actions"]
		return int(actions.get(_sub, Action.NONE))
	return int(SLOT_ACTIONS.get(_hover, Action.NONE))


# @AI:WHY transform_with_canvas: the HUD layer is content scaled, a bare global transform
# would drop that scale and the wheel would drift away from the cursor
func to_local_viewport(point: Vector2) -> Vector2:
	return get_global_transform_with_canvas().affine_inverse() * point



# @AI:BLOCK tags=fsm
# @AI:FN <=set_cursor ; hover switches from anywhere, only entering the button area opens level 1
func _cursor_level_zero(local: Vector2) -> void:
	var slot := _slot_at(local)
	if _is_live(slot) and GROUPS.has(slot):
		var came_from_other := _hover != slot
		_hover = slot
		var in_ring := (local - _center).length() <= OUTER_RADIUS + RING_PUSH
		# @AI:WHY outside the ring only highlights: level 1 needs a real entry into the button
		if not in_ring:
			_parent_rearm = true
			queue_redraw()
			return
		if came_from_other or _parent_rearm:
			_parent_rearm = false
			_enter_sub(slot)
			return
		return
	if slot == _hover:
		return
	_hover = slot
	# @AI:WHY centre circle collapses the ring: the user is aborting, not aiming
	_animate_expand(1.0 if slot != SLOT_NONE else 0.0)


# @AI:FN <=set_cursor ; level 1 latches: it collapses only after a real return to the parent
func _cursor_level_one(local: Vector2) -> void:
	var offset := local - _center
	var distance := offset.length()
	var on_parent := distance >= INNER_RADIUS and distance < OUTER_RADIUS + RING_PUSH and _slot_at(local) == _parent
	if on_parent:
		# @AI:WHY latch: the wheel was born on this button, leaving it once is the return gesture
		if _parent_left:
			_exit_sub()
		return
	_parent_left = true
	if distance < OUTER_RADIUS + RING_PUSH:
		# @AI:WHY level 1 owns its lock: other buttons stay dead until the parent is re-entered
		if _sub != SLOT_NONE:
			_sub = SLOT_NONE
			queue_redraw()
		return
	var sub := _sub_slot_at(local)
	if sub == _sub:
		return
	_sub = sub
	queue_redraw()


# @AI:FN <=_cursor_level_zero ; any group slot picked, its third ring grows out of it
func _enter_sub(parent_slot: int) -> void:
	_level = 1
	_parent = parent_slot
	_hover = parent_slot
	_sub = SLOT_NONE
	_parent_left = false
	_parent_rearm = false
	_animate_expand(1.0)
	_animate_sub(1.0)


# @AI:FN <=_cursor_level_one ; parent slot re-entered, third ring folds back
func _exit_sub() -> void:
	_level = 0
	_hover = _parent
	_sub = SLOT_NONE
	_parent_rearm = false
	_animate_sub(0.0)



# @AI:BLOCK tags=animation
# @AI:FN <=_cursor_level_zero, _enter_sub ; single driver for the ring push, gap and selected lift
func _animate_expand(target: float) -> void:
	if _expand_tween != null and _expand_tween.is_valid():
		_expand_tween.kill()
	_expand_tween = create_tween()
	_expand_tween.tween_method(_set_expand, _expand, target, MOTION_TIME).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


# @AI:FN <=_enter_sub, _exit_sub ; level 1 has its own progress so both rings never fight
func _animate_sub(target: float) -> void:
	if _sub_tween != null and _sub_tween.is_valid():
		_sub_tween.kill()
	_sub_tween = create_tween()
	_sub_tween.tween_method(_set_sub_expand, _sub_expand, target, MOTION_TIME).set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


# @AI:FN <=_animate_expand ; the only writer of _expand, redraws on every step
func _set_expand(value: float) -> void:
	_expand = value
	queue_redraw()


# @AI:FN <=_animate_sub ; the only writer of _sub_expand, redraws on every step
func _set_sub_expand(value: float) -> void:
	_sub_expand = value
	queue_redraw()


# @AI:FN <=open, close ; every tween dies together, a stale fade would hide the next wheel
func _kill_tweens() -> void:
	for tween in [_expand_tween, _sub_tween, _fade_tween]:
		if tween != null and tween.is_valid():
			tween.kill()
	_fade_tween = null



# @AI:BLOCK tags=geometry
# @AI:FN <=_cursor_level_zero, _cursor_level_one ; only the centre circle owns no slot
func _slot_at(local: Vector2) -> int:
	var offset := local - _center
	if offset.length() < INNER_RADIUS:
		return SLOT_NONE
	var steps := roundi((rad_to_deg(offset.angle()) - TOP_ANGLE_DEG) / SECTOR_STEP_DEG)
	# @AI:WHY wrap: -3 and +3 both name the bottom slot
	return wrapi(steps + SECTOR_COUNT / 2, 0, SECTOR_COUNT) - SECTOR_COUNT / 2


# @AI:FN <=_cursor_level_one ; level 1 splits the span around its parent button
# @AI:WHY window clamp: outside the group span a child button owns nothing
func _sub_slot_at(local: Vector2) -> int:
	var keys := _child_keys()
	if keys.is_empty():
		return SLOT_NONE
	var offset := local - _center
	var mid := TOP_ANGLE_DEG + float(_parent) * SECTOR_STEP_DEG
	var delta := wrapf(rad_to_deg(offset.angle()) - mid, -180.0, 180.0)
	if absf(delta) > SUB_SPAN_DEG * 0.5:
		return SLOT_NONE
	var width := SUB_SPAN_DEG / float(keys.size())
	var index := clampi(int(floor((delta + SUB_SPAN_DEG * 0.5) / width)), 0, keys.size() - 1)
	return keys[index]


# @AI:FN <=_sub_slot_at, _draw_level_one, _draw_centre ; child keys of the open group
func _child_keys() -> PackedInt32Array:
	var keys := PackedInt32Array()
	if not GROUPS.has(_parent):
		return keys
	var children: Dictionary = GROUPS[_parent]["children"]
	for key in children:
		keys.append(int(key))
	return keys


# @AI:FN <=_draw_level_zero, _draw_centre ; a slot is live when it owns an action or a ready group
func _is_live(slot: int) -> bool:
	if slot == JUNCTION_SLOT and not _junction_ready:
		return false
	return GROUPS.has(slot) or SLOT_LABELS.has(slot)


# @AI:FN <=_draw_level_zero, _draw_centre ; label lookup shared by both rings
func _slot_label(slot: int) -> String:
	if GROUPS.has(slot):
		return str(GROUPS[slot]["label"])
	if SLOT_LABELS.has(slot):
		return str(SLOT_LABELS[slot])
	return ""



# @AI:BLOCK tags=draw
# @AI:FN <=_set_expand, _set_sub_expand ; two concentric rings, level 1 drawn outside level 0
func _draw() -> void:
	var push := RING_PUSH * _expand
	var inner := INNER_RADIUS + push
	var outer := OUTER_RADIUS + push
	var gap := deg_to_rad(SECTOR_GAP_DEG) * _expand
	# @AI:WHY shadow discs sit behind the whole wheel: outer depth only, the sectors stay flat
	draw_circle(_center + Vector2(0.0, 10.0), outer + 18.0, COLOR_SHADOW_SOFT)
	draw_circle(_center + Vector2(0.0, 6.0), outer + 8.0, COLOR_SHADOW)
	# @AI:WHY rim first: a lifted slot must cover the ring line instead of being pierced by it
	_draw_rim(inner, outer, 1.0)
	for i in range(SECTOR_COUNT):
		_draw_level_zero(i - SECTOR_COUNT / 2, inner, outer, gap)
	_draw_separators(inner, outer, gap)
	_draw_level_one()
	_draw_centre(inner)


# @AI:FN <=_draw ; level 0 slot, dimmed while level 1 owns the interaction
func _draw_level_zero(slot: int, inner: float, outer: float, gap: float) -> void:
	var live := _is_live(slot)
	var active := live and slot == _hover
	var dim := 1.0
	if _sub_expand > 0.001 and slot != _parent:
		dim = lerpf(1.0, DIM_ALPHA, _sub_expand)
	var lift := SELECT_LIFT * _expand if active else 0.0
	var tint := COLOR_SLOT_DEAD
	if live:
		tint = COLOR_HOVER if active else COLOR_SLOT
	var outline := COLOR_BORDER
	if _expand > 0.02:
		outline = COLOR_HOVER_BORDER if active else COLOR_BORDER
	var mid := TOP_ANGLE_DEG + float(slot) * SECTOR_STEP_DEG
	_draw_sector(mid, inner + lift, outer + lift, gap, SECTOR_STEP_DEG, _fade(tint, dim), _fade(outline, dim if _expand > 0.02 else 0.0))
	if not live:
		return
	var radius := LABEL_RADIUS + (inner - INNER_RADIUS) + lift
	_draw_label(_slot_label(slot), mid, radius, _fade(COLOR_LABEL, dim))


# @AI:FN <=_draw ; third ring: one button per child of the open group
func _draw_level_one() -> void:
	if _sub_expand <= 0.001:
		return
	var keys := _child_keys()
	if keys.is_empty():
		return
	var push := RING_PUSH * _sub_expand
	var inner := SUB_INNER_RADIUS + push
	var outer := SUB_OUTER_RADIUS + push
	var gap := deg_to_rad(SECTOR_GAP_DEG) * _sub_expand
	var width := SUB_SPAN_DEG / float(keys.size())
	_draw_rim(inner, outer, _sub_expand)
	var mid := TOP_ANGLE_DEG + float(_parent) * SECTOR_STEP_DEG
	for i in range(keys.size()):
		var key := keys[i]
		var active := _sub == key
		var lift := SELECT_LIFT * _sub_expand if active else 0.0
		var slot_mid := mid + (float(i) - float(keys.size() - 1) * 0.5) * width
		var tint := COLOR_HOVER if active else _fade(COLOR_SLOT, _sub_expand)
		var outline := COLOR_HOVER_BORDER if active else _fade(COLOR_BORDER, _sub_expand)
		_draw_sector(slot_mid, inner + lift, outer + lift, gap, width, tint, outline)
		var radius := SUB_LABEL_RADIUS + (inner - SUB_INNER_RADIUS) + lift
		var children: Dictionary = GROUPS[_parent]["children"]
		_draw_label(str(children[key]), slot_mid, radius, _fade(COLOR_LABEL, _sub_expand))


# @AI:FN <=_draw_level_zero, _draw_level_one ; flat annular sector with an optional border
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


# @AI:FN <=_draw ; idle ring has no gap, hairline seams keep the six slots readable
func _draw_separators(inner: float, outer: float, gap: float) -> void:
	if gap > 0.001:
		return
	var seam := deg_to_rad(SECTOR_STEP_DEG * 0.5)
	for i in range(SECTOR_COUNT):
		var ang := deg_to_rad(TOP_ANGLE_DEG + float(i) * SECTOR_STEP_DEG) - seam
		var dir := Vector2(cos(ang), sin(ang))
		draw_line(_center + dir * inner, _center + dir * outer, COLOR_SEPARATOR, 1.5, true)


# @AI:FN <=_draw ; flat double rim, alpha lets the level 1 ring fade as a whole
func _draw_rim(inner: float, outer: float, alpha: float) -> void:
	if alpha <= 0.01:
		return
	var tint := _fade(COLOR_BORDER, alpha)
	draw_arc(_center, outer, 0.0, TAU, 96, tint, RIM_WIDTH, true)
	draw_arc(_center, inner, 0.0, TAU, 72, tint, RIM_WIDTH, true)


# @AI:FN <=_draw ; dead centre disc, the hovered name doubles as the focal readout
func _draw_centre(inner: float) -> void:
	draw_circle(_center, inner - RIM_WIDTH, COLOR_SLOT)
	draw_arc(_center, inner, 0.0, TAU, 72, COLOR_BORDER, RIM_WIDTH, true)
	var font := get_theme_default_font()
	if font == null:
		return
	var text := "无操作"
	var tint := COLOR_HINT
	if _level == 1 and GROUPS.has(_parent):
		var children: Dictionary = GROUPS[_parent]["children"]
		if children.has(_sub):
			text = str(children[_sub])
			tint = COLOR_HOVER
		else:
			text = str(GROUPS[_parent]["label"])
	elif _is_live(_hover):
		text = _slot_label(_hover)
		tint = COLOR_HOVER
	var width := inner * 2.0
	var baseline := _center + Vector2(-width * 0.5, font.get_ascent(CENTRE_FONT_SIZE) * 0.5 - 1.0)
	draw_string(font, baseline + Vector2(0.0, 1.5), text, HORIZONTAL_ALIGNMENT_CENTER, width, CENTRE_FONT_SIZE, COLOR_LABEL_SHADOW)
	draw_string(font, baseline, text, HORIZONTAL_ALIGNMENT_CENTER, width, CENTRE_FONT_SIZE, tint)


# @AI:FN <=_draw_level_zero, _draw_level_one ; label centred on its own sector radius
func _draw_label(text: String, mid_deg: float, radius: float, tint: Color) -> void:
	var font := get_theme_default_font()
	if font == null:
		return
	var width := OUTER_RADIUS - INNER_RADIUS
	var mid := deg_to_rad(mid_deg)
	var anchor := _center + Vector2(cos(mid), sin(mid)) * radius
	var origin := anchor + Vector2(-width * 0.5, font.get_ascent(FONT_SIZE) * 0.5)
	draw_string(font, origin + Vector2(0.0, 1.5), text, HORIZONTAL_ALIGNMENT_CENTER, width, FONT_SIZE, COLOR_LABEL_SHADOW)
	draw_string(font, origin, text, HORIZONTAL_ALIGNMENT_CENTER, width, FONT_SIZE, tint)


# @AI:FN <=_draw_level_zero, _draw_level_one, _draw_rim ; uniform alpha scale helper
func _fade(color: Color, alpha: float) -> Color:
	return Color(color.r, color.g, color.b, color.a * alpha)
