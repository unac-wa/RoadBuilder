class_name EyedropperButton
extends Button

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=eyedropper_button|deps=hud_style.gd|callers=hud.gd,hud.tscn|risk=1
#@ai:tags=hud,pick,button,float,icon
# @AI:INVARIANT the round face is a StyleBox override: it draws UNDER the label
# @AI:INVARIANT the button is a toggle: pressed means the eyedropper tool is active

const BUTTON_SIZE := 48.0
const BORDER_WIDTH := 1
const CORNER_RADIUS := 24
const GLYPH := "吸"
const FONT_SIZE := 26

# @AI:VAR ZBrush palette, mirrors the HUD card colours
const COLOR_FACE := Color(0.09, 0.09, 0.098, 0.95)
const COLOR_FACE_HOVER := Color(0.16, 0.16, 0.17, 0.98)
const COLOR_FACE_ACTIVE := Color(0.2, 0.13, 0.06, 0.98)
const COLOR_BORDER := Color(0.35, 0.35, 0.37, 1.0)
const COLOR_BORDER_ACTIVE := Color(0.945, 0.49, 0.125, 1.0)
const COLOR_GLYPH := Color(1.0, 1.0, 1.0)
const COLOR_GLYPH_ACTIVE := Color(1.0, 0.78, 0.42)


# @AI:FN <=hud_base.gd:_make_eyedropper_button
# @AI:WHY stylebox not draw signal: a canvas draw pass would paint over the native label
func _init() -> void:
	toggle_mode = true
	focus_mode = Control.FOCUS_NONE
	text = GLYPH
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	custom_minimum_size = Vector2(BUTTON_SIZE, BUTTON_SIZE)
	size = Vector2(BUTTON_SIZE, BUTTON_SIZE)
	add_theme_font_size_override(&"font_size", FONT_SIZE)
	# @AI:WHY every state colour: a toggle keeps the pressed look while the tool is armed
	add_theme_color_override(&"font_color", COLOR_GLYPH)
	add_theme_color_override(&"font_hover_color", COLOR_GLYPH)
	add_theme_color_override(&"font_pressed_color", COLOR_GLYPH_ACTIVE)
	add_theme_color_override(&"font_hover_pressed_color", COLOR_GLYPH_ACTIVE)
	add_theme_color_override(&"font_outline_color", Color(0.0, 0.0, 0.0, 0.9))
	add_theme_constant_override(&"outline_size", 4)
	add_theme_stylebox_override(&"normal", _round_style(COLOR_FACE, COLOR_BORDER))
	add_theme_stylebox_override(&"hover", _round_style(COLOR_FACE_HOVER, COLOR_BORDER))
	add_theme_stylebox_override(&"pressed", _round_style(COLOR_FACE_ACTIVE, COLOR_BORDER_ACTIVE))
	add_theme_stylebox_override(&"hover_pressed", _round_style(COLOR_FACE_ACTIVE, COLOR_BORDER_ACTIVE))
	add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())


# @AI:FN <=hud.gd:_update_hud_scale ; anchor the round entry to the design bottom left
func layout(view: Vector2) -> void:
	position = Vector2(
		HudStyle.EYEDROPPER_MARGIN,
		view.y - HudStyle.EYEDROPPER_MARGIN - BUTTON_SIZE)


# @AI:FN <=hud.gd:_sync_eyedropper ; pressed mirrors the active tool, no echo
func set_active(on: bool) -> void:
	set_pressed_no_signal(on)


# @AI:FN <=_init x5 ; circular panel with a hairline border, zero content margin
func _round_style(bg: Color, border: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = bg
	style.border_color = border
	style.set_border_width_all(BORDER_WIDTH)
	style.set_corner_radius_all(CORNER_RADIUS)
	style.set_content_margin_all(0.0)
	return style
