class_name HudSwitch
extends BaseButton

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_chrome_switch|extends=BaseButton|deps=hud_chrome_style.gd|callers=hud_context_bar.gd,hud_tool_options.gd,hud_top_bar.gd|risk=1
#@ai:tags=hud,chrome,switch,toggle,handles
# @AI:INVARIANT pill track 40x24, knob 18px, orange when on
# @AI:WHY custom draw: native CheckButton look does not match the sample switch

const TRACK_SIZE := Vector2(40.0, 24.0)
const KNOB_RADIUS := 8.5
const KNOB_MARGIN := 4.0

static var _track_off: StyleBoxFlat
static var _track_on: StyleBoxFlat


func _init() -> void:
	toggle_mode = true
	focus_mode = Control.FOCUS_NONE
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	custom_minimum_size = TRACK_SIZE
	size = TRACK_SIZE
	toggled.connect(_on_toggled)


func _on_toggled(_on: bool) -> void:
	queue_redraw()


# @AI:FN <=chrome panels ; mirror state without emitting toggled
func set_on(on: bool) -> void:
	set_pressed_no_signal(on)
	queue_redraw()


func is_on() -> bool:
	return button_pressed


func _draw() -> void:
	var track := _on_track() if button_pressed else _off_track()
	draw_style_box(track, Rect2(Vector2.ZERO, size))
	var radius := minf(KNOB_RADIUS, size.y * 0.5 - KNOB_MARGIN + 1.5)
	var x := size.x - KNOB_MARGIN - radius if button_pressed else KNOB_MARGIN + radius
	draw_circle(Vector2(x, size.y * 0.5), radius, Color("#fafbfc"))


static func _off_track() -> StyleBoxFlat:
	if _track_off == null:
		_track_off = HudChromeStyle.flat_box(HudChromeStyle.COLOR_SWITCH_OFF, Color(0.0, 0.0, 0.0, 0.0), 12, 0)
		_track_off.set_corner_radius_all(12)
	return _track_off


static func _on_track() -> StyleBoxFlat:
	if _track_on == null:
		_track_on = HudChromeStyle.flat_box(HudChromeStyle.COLOR_ACCENT, Color(0.0, 0.0, 0.0, 0.0), 12, 0)
		_track_on.set_corner_radius_all(12)
	return _track_on
