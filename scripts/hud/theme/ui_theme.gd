class_name UITheme
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_theme_factory|deps=none|callers=hud.gd|risk=1
#@ai:tags=theme,palette,button,slider,scroll,popup,card,status
# @AI:WHY runtime theme: the whole HUD is built in code, no .tres to keep in sync
# @AI:INVARIANT palette mirrors hud_base COLOR_* constants, keep both sides in sync
# @AI:HAZARD Button styles cascade into CheckBox: every blank state is reset to StyleBoxEmpty

# @AI:VAR palette + metrics: mirrored by hud_base COLOR_*; one theme for every widget
const COLOR_BG := Color(0.075, 0.075, 0.082)
const COLOR_PANEL := Color(0.145, 0.145, 0.157)
const COLOR_PANEL_HOVER := Color(0.196, 0.196, 0.212)
const COLOR_CONTROL := Color(0.113, 0.113, 0.122)
const COLOR_BORDER := Color(0.286, 0.286, 0.306)
const COLOR_BORDER_SOFT := Color(0.22, 0.22, 0.235)
const COLOR_TEXT := Color(0.902, 0.902, 0.902)
const COLOR_TEXT_DIM := Color(0.56, 0.56, 0.58)
const COLOR_ACCENT := Color(0.945, 0.49, 0.125)
const COLOR_ACCENT_HOVER := Color(1.0, 0.62, 0.26)
const COLOR_ACCENT_DEEP := Color(0.76, 0.35, 0.06)
const COLOR_ON_ACCENT := Color(0.09, 0.055, 0.02)
const COLOR_DANGER := Color(0.86, 0.28, 0.22)
const COLOR_DANGER_HOVER := Color(0.96, 0.38, 0.3)
const COLOR_DANGER_DEEP := Color(0.6, 0.16, 0.12)
const RADIUS := 6
const RADIUS_SMALL := 4
const FONT_SIZE := 15
const PAD_H := 10.0
const PAD_V := 5.0
const OPTION_PAD_H := 6.0
const TRACK_HEIGHT := 5.0
const GRABBER_SIZE := 16
const GRABBER_RING := 1.5
const SCROLLBAR_WIDTH := 6.0


# @AI:VAR generated once per process: a 16px orange disc for every HSlider
static var _grabber_texture: ImageTexture



# @AI:FN =>hud.gd:_ready ; full ZBrush style theme applied to the HUD root
static func build() -> Theme:
	var theme := Theme.new()
	theme.default_font_size = FONT_SIZE
	_style_labels(theme)
	_style_buttons(theme)
	_style_checks(theme)
	_style_inputs(theme)
	_style_sliders(theme)
	_style_scrollbars(theme)
	_style_popups(theme)
	_style_separators(theme)
	_style_variations(theme)
	return theme



# @AI:FN <=build ; flat box with border + padding, shared by every widget state
static func _box(bg: Color, border: Color, border_width := 1, radius := RADIUS, pad_h := PAD_H, pad_v := PAD_V) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_width)
	box.set_corner_radius_all(radius)
	box.content_margin_left = pad_h
	box.content_margin_right = pad_h
	box.content_margin_top = pad_v
	box.content_margin_bottom = pad_v
	return box



# @AI:FN <=build ; transparent outline drawn on keyboard focus only
static func _focus_box() -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = Color(0.0, 0.0, 0.0, 0.0)
	box.draw_center = false
	box.border_color = COLOR_ACCENT
	box.set_border_width_all(1)
	box.set_corner_radius_all(RADIUS)
	return box



# @AI:FN <=build ; default text colour for every unstyled label
static func _style_labels(theme: Theme) -> void:
	theme.set_color("font_color", "Label", COLOR_TEXT)
	theme.set_font_size("font_size", "Label", FONT_SIZE)



# @AI:BLOCK tags=button,option,state
# @AI:FN <=build ; normal/hover/pressed/disabled/focus for Button and OptionButton
# @AI:WHY OptionButton gets tighter padding: its dropdown rows must fit the 448px card
static func _style_buttons(theme: Theme) -> void:
	_apply_button_type(theme, "Button", PAD_H)
	_apply_button_type(theme, "OptionButton", OPTION_PAD_H)



# @AI:FN <=_style_buttons ; one state matrix, padding differs per type
static func _apply_button_type(theme: Theme, type: StringName, pad_h: float) -> void:
	theme.set_stylebox("normal", type, _box(COLOR_PANEL, COLOR_BORDER, 1, RADIUS, pad_h))
	theme.set_stylebox("hover", type, _box(COLOR_PANEL_HOVER, COLOR_ACCENT, 1, RADIUS, pad_h))
	theme.set_stylebox("pressed", type, _box(COLOR_ACCENT, COLOR_ACCENT, 1, RADIUS, pad_h))
	theme.set_stylebox("hover_pressed", type, _box(COLOR_ACCENT_HOVER, COLOR_ACCENT_HOVER, 1, RADIUS, pad_h))
	theme.set_stylebox("disabled", type, _box(COLOR_CONTROL, COLOR_BORDER_SOFT, 1, RADIUS, pad_h))
	theme.set_stylebox("focus", type, _focus_box())
	theme.set_color("font_color", type, COLOR_TEXT)
	theme.set_color("font_hover_color", type, Color.WHITE)
	theme.set_color("font_pressed_color", type, COLOR_ON_ACCENT)
	theme.set_color("font_hover_pressed_color", type, COLOR_ON_ACCENT)
	theme.set_color("font_focus_color", type, COLOR_TEXT)
	theme.set_color("font_disabled_color", type, COLOR_TEXT_DIM.darkened(0.35))
	theme.set_font_size("font_size", type, FONT_SIZE)



# @AI:FN <=build ; CheckBox keeps its icons, every inherited button box is blanked
static func _style_checks(theme: Theme) -> void:
	for state in ["normal", "hover", "pressed", "hover_pressed", "disabled", "focus"]:
		theme.set_stylebox(state, "CheckBox", StyleBoxEmpty.new())
	theme.set_color("font_color", "CheckBox", COLOR_TEXT)
	theme.set_color("font_hover_color", "CheckBox", Color.WHITE)
	theme.set_color("font_pressed_color", "CheckBox", COLOR_ACCENT)
	theme.set_color("font_hover_pressed_color", "CheckBox", COLOR_ACCENT)
	theme.set_color("font_disabled_color", "CheckBox", COLOR_TEXT_DIM.darkened(0.35))
	theme.set_font_size("font_size", "CheckBox", FONT_SIZE)
	theme.set_constant("h_separation", "CheckBox", 8)



# @AI:FN <=build ; LineEdit / SpinBox field chrome + accent caret
static func _style_inputs(theme: Theme) -> void:
	theme.set_stylebox("normal", "LineEdit", _box(COLOR_CONTROL, COLOR_BORDER, 1, RADIUS_SMALL, OPTION_PAD_H, 4.0))
	theme.set_stylebox("read_only", "LineEdit", _box(COLOR_BG, COLOR_BORDER_SOFT, 1, RADIUS_SMALL, OPTION_PAD_H, 4.0))
	theme.set_stylebox("focus", "LineEdit", _focus_box())
	theme.set_color("font_color", "LineEdit", COLOR_TEXT)
	theme.set_color("font_placeholder_color", "LineEdit", COLOR_TEXT_DIM)
	theme.set_color("caret_color", "LineEdit", COLOR_ACCENT)
	theme.set_color("selection_color", "LineEdit", Color(COLOR_ACCENT.r, COLOR_ACCENT.g, COLOR_ACCENT.b, 0.35))
	theme.set_color("font_uneditable_color", "LineEdit", COLOR_TEXT_DIM)
	theme.set_font_size("font_size", "LineEdit", FONT_SIZE)



# @AI:BLOCK tags=slider,track,grabber
# @AI:FN <=build ; dark track with an orange filled left side and disc grabber
static func _style_sliders(theme: Theme) -> void:
	theme.set_stylebox("slider", "HSlider", _track_box(Color(0.18, 0.18, 0.192)))
	theme.set_stylebox("grabber_area", "HSlider", _track_box(COLOR_ACCENT))
	theme.set_stylebox("grabber_area_highlight", "HSlider", _track_box(COLOR_ACCENT_HOVER))
	theme.set_icon("grabber", "HSlider", _grabber())



# @AI:FN <=_style_sliders ; 5px rounded track, vertical centring comes from the margins
static func _track_box(color: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(2)
	box.content_margin_top = TRACK_HEIGHT * 0.5
	box.content_margin_bottom = TRACK_HEIGHT * 0.5
	return box



# @AI:FN <=_style_sliders ; cached antialiased disc, generated without external art
static func _grabber() -> ImageTexture:
	if _grabber_texture != null:
		return _grabber_texture
	var image := Image.create(GRABBER_SIZE, GRABBER_SIZE, false, Image.FORMAT_RGBA8)
	var center := (GRABBER_SIZE - 1) * 0.5
	var radius := GRABBER_SIZE * 0.5 - 1.0
	for y in GRABBER_SIZE:
		for x in GRABBER_SIZE:
			var distance := Vector2(float(x) - center, float(y) - center).length()
			var alpha := clampf(radius - distance + 0.5, 0.0, 1.0)
			var color := COLOR_ACCENT_HOVER if distance > radius - GRABBER_RING else COLOR_ACCENT
			color.a *= alpha
			image.set_pixel(x, y, color)
	_grabber_texture = ImageTexture.create_from_image(image)
	return _grabber_texture



# @AI:FN <=build ; thin dark scrollbars with an orange thumb
static func _style_scrollbars(theme: Theme) -> void:
	for type in ["VScrollBar", "HScrollBar"]:
		theme.set_stylebox("scroll", type, _bar_box(Color(0.0, 0.0, 0.0, 0.0)))
		theme.set_stylebox("grabber", type, _bar_box(Color(0.32, 0.32, 0.34)))
		theme.set_stylebox("grabber_highlight", type, _bar_box(COLOR_ACCENT))
		theme.set_stylebox("grabber_pressed", type, _bar_box(COLOR_ACCENT_HOVER))



# @AI:FN <=_style_scrollbars ; 6px wide rounded bar
static func _bar_box(color: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(3)
	box.content_margin_left = SCROLLBAR_WIDTH * 0.5
	box.content_margin_right = SCROLLBAR_WIDTH * 0.5
	box.content_margin_top = 2.0
	box.content_margin_bottom = 2.0
	return box



# @AI:FN <=build ; dropdown / tooltip / menu surfaces
static func _style_popups(theme: Theme) -> void:
	theme.set_stylebox("panel", "PopupMenu", _box(COLOR_CONTROL, COLOR_BORDER, 1, RADIUS, OPTION_PAD_H, 4.0))
	theme.set_stylebox("hover", "PopupMenu", _box(COLOR_ACCENT, COLOR_ACCENT, 0, RADIUS_SMALL, OPTION_PAD_H, 4.0))
	theme.set_stylebox("separator", "PopupMenu", _line_box(COLOR_BORDER_SOFT))
	theme.set_color("font_color", "PopupMenu", COLOR_TEXT)
	theme.set_color("font_hover_color", "PopupMenu", COLOR_ON_ACCENT)
	theme.set_color("font_accelerator_color", "PopupMenu", COLOR_TEXT_DIM)
	theme.set_color("font_disabled_color", "PopupMenu", COLOR_TEXT_DIM.darkened(0.4))
	theme.set_font_size("font_size", "PopupMenu", FONT_SIZE)
	theme.set_constant("v_separation", "PopupMenu", 6)

	theme.set_stylebox("panel", "PopupPanel", _box(COLOR_CONTROL, COLOR_BORDER, 1, RADIUS, OPTION_PAD_H, 4.0))
	theme.set_stylebox("panel", "TooltipPanel", _box(Color(0.08, 0.08, 0.09, 0.98), COLOR_BORDER, 1, RADIUS_SMALL, 8.0, 4.0))
	theme.set_color("font_color", "TooltipLabel", COLOR_TEXT)
	theme.set_font_size("font_size", "TooltipLabel", FONT_SIZE - 1)



# @AI:FN <=build ; one hairline colour for every separator
static func _style_separators(theme: Theme) -> void:
	theme.set_stylebox("separator", "HSeparator", _line_box(COLOR_BORDER_SOFT))
	theme.set_stylebox("separator", "VSeparator", _line_box(COLOR_BORDER_SOFT))



# @AI:FN <=_style_separators ; 1px line style
static func _line_box(color: Color) -> StyleBoxLine:
	var line := StyleBoxLine.new()
	line.color = color
	line.thickness = 1
	return line



# @AI:BLOCK tags=variation,primary,danger,ghost,status
# @AI:FN <=build ; semantic button skins + status pill used by hud.gd
static func _style_variations(theme: Theme) -> void:
	theme.set_type_variation("PrimaryButton", "Button")
	theme.set_stylebox("normal", "PrimaryButton", _box(COLOR_ACCENT, COLOR_ACCENT))
	theme.set_stylebox("hover", "PrimaryButton", _box(COLOR_ACCENT_HOVER, COLOR_ACCENT_HOVER))
	theme.set_stylebox("pressed", "PrimaryButton", _box(COLOR_ACCENT_DEEP, COLOR_ACCENT_DEEP))
	theme.set_stylebox("hover_pressed", "PrimaryButton", _box(COLOR_ACCENT_DEEP, COLOR_ACCENT_DEEP))
	theme.set_stylebox("disabled", "PrimaryButton", _box(COLOR_CONTROL, COLOR_BORDER_SOFT))
	theme.set_stylebox("focus", "PrimaryButton", _focus_box())
	theme.set_color("font_color", "PrimaryButton", COLOR_ON_ACCENT)
	theme.set_color("font_hover_color", "PrimaryButton", COLOR_ON_ACCENT)
	theme.set_color("font_pressed_color", "PrimaryButton", COLOR_ON_ACCENT)
	theme.set_color("font_hover_pressed_color", "PrimaryButton", COLOR_ON_ACCENT)
	theme.set_color("font_focus_color", "PrimaryButton", COLOR_ON_ACCENT)
	theme.set_color("font_disabled_color", "PrimaryButton", COLOR_TEXT_DIM.darkened(0.35))
	theme.set_font_size("font_size", "PrimaryButton", FONT_SIZE)

	theme.set_type_variation("DangerButton", "Button")
	theme.set_stylebox("normal", "DangerButton", _box(COLOR_PANEL, COLOR_DANGER, 1, RADIUS))
	theme.set_stylebox("hover", "DangerButton", _box(COLOR_DANGER, COLOR_DANGER_HOVER, 1, RADIUS))
	theme.set_stylebox("pressed", "DangerButton", _box(COLOR_DANGER_DEEP, COLOR_DANGER_DEEP, 1, RADIUS))
	theme.set_stylebox("hover_pressed", "DangerButton", _box(COLOR_DANGER_HOVER, COLOR_DANGER_HOVER, 1, RADIUS))
	theme.set_stylebox("disabled", "DangerButton", _box(COLOR_CONTROL, COLOR_BORDER_SOFT, 1, RADIUS))
	theme.set_stylebox("focus", "DangerButton", _focus_box())
	theme.set_color("font_color", "DangerButton", COLOR_DANGER_HOVER)
	theme.set_color("font_hover_color", "DangerButton", Color.WHITE)
	theme.set_color("font_pressed_color", "DangerButton", Color.WHITE)
	theme.set_color("font_hover_pressed_color", "DangerButton", Color.WHITE)
	theme.set_color("font_focus_color", "DangerButton", COLOR_DANGER_HOVER)
	theme.set_color("font_disabled_color", "DangerButton", COLOR_TEXT_DIM.darkened(0.35))
	theme.set_font_size("font_size", "DangerButton", FONT_SIZE)

	theme.set_type_variation("TabButton", "Button")
	theme.set_stylebox("normal", "TabButton", _box(COLOR_CONTROL, COLOR_BORDER_SOFT, 1, RADIUS_SMALL, OPTION_PAD_H, 3.0))
	theme.set_stylebox("hover", "TabButton", _box(COLOR_PANEL_HOVER, COLOR_ACCENT, 1, RADIUS_SMALL, OPTION_PAD_H, 3.0))
	theme.set_stylebox("pressed", "TabButton", _box(COLOR_ACCENT, COLOR_ACCENT, 1, RADIUS_SMALL, OPTION_PAD_H, 3.0))
	theme.set_stylebox("hover_pressed", "TabButton", _box(COLOR_ACCENT_HOVER, COLOR_ACCENT_HOVER, 1, RADIUS_SMALL, OPTION_PAD_H, 3.0))
	theme.set_stylebox("disabled", "TabButton", _box(COLOR_CONTROL, COLOR_BORDER_SOFT, 1, RADIUS_SMALL, OPTION_PAD_H, 3.0))
	theme.set_stylebox("focus", "TabButton", _focus_box())
	theme.set_color("font_color", "TabButton", COLOR_TEXT_DIM)
	theme.set_color("font_hover_color", "TabButton", COLOR_TEXT)
	theme.set_color("font_pressed_color", "TabButton", COLOR_ON_ACCENT)
	theme.set_color("font_hover_pressed_color", "TabButton", COLOR_ON_ACCENT)
	theme.set_color("font_focus_color", "TabButton", COLOR_TEXT_DIM)
	theme.set_color("font_disabled_color", "TabButton", COLOR_TEXT_DIM.darkened(0.35))
	theme.set_font_size("font_size", "TabButton", FONT_SIZE - 1)

	theme.set_type_variation("GhostButton", "Button")
	var blank := _box(Color(0.0, 0.0, 0.0, 0.0), Color(0.0, 0.0, 0.0, 0.0), 0)
	theme.set_stylebox("normal", "GhostButton", blank)
	theme.set_stylebox("hover", "GhostButton", _box(COLOR_PANEL_HOVER, COLOR_BORDER_SOFT))
	theme.set_stylebox("pressed", "GhostButton", _box(COLOR_PANEL_HOVER, COLOR_ACCENT))
	theme.set_stylebox("hover_pressed", "GhostButton", _box(COLOR_PANEL_HOVER, COLOR_ACCENT_HOVER))
	theme.set_stylebox("disabled", "GhostButton", blank)
	theme.set_stylebox("focus", "GhostButton", _focus_box())
	theme.set_color("font_color", "GhostButton", COLOR_TEXT_DIM)
	theme.set_color("font_hover_color", "GhostButton", COLOR_TEXT)
	theme.set_color("font_pressed_color", "GhostButton", COLOR_ACCENT)
	theme.set_color("font_hover_pressed_color", "GhostButton", COLOR_ACCENT_HOVER)
	theme.set_color("font_focus_color", "GhostButton", COLOR_TEXT)
	theme.set_color("font_disabled_color", "GhostButton", COLOR_TEXT_DIM.darkened(0.35))
	theme.set_font_size("font_size", "GhostButton", FONT_SIZE)

	theme.set_type_variation("StatusPanel", "PanelContainer")
	var status := _box(Color(0.07, 0.07, 0.078, 0.94), COLOR_ACCENT, 0, 8, 16.0, 8.0)
	status.border_width_left = 3
	theme.set_stylebox("panel", "StatusPanel", status)
