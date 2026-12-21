class_name HudChromeStyle
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_chrome_style|deps=none|callers=hud_chrome.gd,hud_top_bar.gd,hud_tool_rail.gd,hud_context_bar.gd,hud_view_bar.gd,hud_action_bar.gd,hud_footer_bar.gd,hud_tool_options.gd|risk=1
#@ai:tags=hud,chrome,style,palette,icon,svg,stylebox,button
# @AI:INVARIANT one palette for every chrome panel, mirrors the sample image colours
# @AI:INVARIANT icons are generated at runtime from path data, no imported texture needed
# @AI:WHY runtime svg: icons tint per state without shipping 60 imported assets

# @AI:VAR palette: sample image dark shell with orange accent
const COLOR_ACCENT := Color("#ff913a")
const COLOR_ACCENT_HOVER := Color("#ffa65c")
const COLOR_ACCENT_PRESSED := Color("#e57c25")
const COLOR_ACCENT_DEEP := Color("#3f3027")
const COLOR_ON_ACCENT := Color("#171a1e")
const COLOR_TEXT := Color("#f4f6f9")
const COLOR_TEXT_SOFT := Color("#c1c8d1")
const COLOR_MUTED := Color("#aab2be")
const COLOR_DIM := Color("#8a94a0")
const COLOR_DANGER := Color("#ff897e")
const COLOR_GREEN := Color("#5bdfb7")
const COLOR_HEADER := Color("#15191f")
const COLOR_PANEL := Color("#191d23")
const COLOR_TILE := Color("#272d35")
const COLOR_TILE_HOVER := Color("#313943")
const COLOR_TILE_PRESSED := Color("#412e23")
const COLOR_BORDER := Color("#373e47")
const COLOR_BORDER_SOFT := Color(1.0, 1.0, 1.0, 0.07)
const COLOR_DIVIDER := Color("#40464f")
const COLOR_SWITCH_OFF := Color("#47505a")

# @AI:VAR metrics: 1920x1080 design units
const RADIUS_PANEL := 15
const RADIUS_TILE := 9
const RADIUS_SMALL := 7
const FONT_SMALL := 13
const FONT_BODY := 15
const FONT_TITLE := 16
const ICON_STROKE := 1.8

# @AI:VAR svg path table: copied from the sample image icon set
const ICONS: Dictionary = {
	"building": "M4 21V4h11v17M15 9h5v12M2 21h20M7 8h2m3 0h1M7 12h2m3 0h1M7 16h2m3 0h1M17 13h1m-1 3h1",
	"road": "M7 3 3 21M17 3l4 18M12 3v4m0 4v3m0 4v3",
	"folder": "M2 6V4h8l2 3h10v13H2V6M2 10h20",
	"down": "m6 9 6 6 6-6",
	"right": "m9 6 6 6-6 6",
	"back": "m14 6-6 6 6-6",
	"undo": "M9 4 3 10l6 6M3 10h11q7 0 7 9",
	"redo": "m15 4 6 6-6 6m6-6H10q-7 0-7 9",
	"play": "M6 3 20 12 6 21Z",
	"pause": "M8 5v14m8-14v14",
	"save": "M3 4h14l4 4v13H3ZM7 4v6h9V4M7 21v-7h10v7",
	"check": "m4 12 5 5L20 6",
	"cloud": "M7 18a5 5 0 0 1-1-10 7 7 0 0 1 13 2 4 4 0 0 1-1 8M9 15l3 3 5-6",
	"gear": "M9 4l1-2h4l1 2 2 1 3 0 2 4-2 2v2l2 2-2 4-3 0-2 1-1 2h-4l-1-2-2-1H4l-2-4 2-2v-2L2 9l2-4h3ZM16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0",
	"pointer": "M4 2 21 14l-8 1-5 7Z",
	"trash": "M3 6h18M9 6V3h6v3M5 6l1 15h12l1-15M10 10v7m4-7v7",
	"mark": "M3 20 20 3M10 21l3-3m2-2 3-3m2-2 2-2M2 14 13 3",
	"node": "M3 18 9 14m6-4 6-4M16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0M3 6h5M5.5 3.5v5",
	"merge": "M5 3v3q0 3 4 5t3 6v4m7-18v3q0 3-4 5l-3 2M8 17l4 4 4-4",
	"pick": "m14 6 4-4 4 4-4 4m-5-5 6 6M15 9 4 20l-2 1 1-3 11-11",
	"layers": "m2 8 10-5 10 5-10 5ZM2 12l10 5 10-5M2 16l10 5 10-5",
	"close": "M5 5l14 14M5 19 19 5",
	"plus": "M4 12h16M12 4v16",
	"minus": "M4 12h16",
	"lamp": "M5 21h8M9 21V8q0-5 5-5t5 5M15 9h8M16 13l-1 2m4-2v3m3-3 1 2",
	"grid": "M3 3h7v7H3ZM14 3h7v7h-7ZM3 14h7v7H3Zm11 0h7v7h-7Z",
	"cross": "M3 9h6V3m6 0v6h6M3 15h6v6m6 0v-6h6",
	"car": "m4 10 2-5h12l2 5M3 11l2-1h14l2 1v7H3ZM5 18v2m14-2v2M6 14h2m8 0h2",
	"walk": "M14 4a1.5 1.5 0 1 1-3 0 1.5 1.5 0 1 1 3 0M5 12l2-4 5-1 3 4 4 1M12 7l-2 7 5 3 1 5M10 14l-2 5-4 2",
	"up": "M12 21V3m-7 7 7-7 7 7",
	"reverse": "M12 3v18m-7-7 7 7 7-7",
	"left": "M18 21v-8q0-5-5-5H4m6-6L4 8l6 6",
	"turn": "M6 21v-8q0-5 5-5h9m-6-6 6 6-6 6",
	"both": "M12 21V3M6 9l6-6 6 6M12 18l-9-8m0 6v-6h6",
	"swap": "M2 8h19l-5-5M22 16H3l5 5",
	"width": "M2 5v14M22 5v14M5 12h14m-4-4 4 4-4 4M9 8l-4 4 4 4",
	"move": "M2 12h20M12 2v20M9 5l3-3 3 3M9 19l3 3 3-3M5 9l-3 3 3 3m14-6 3 3-3 3",
	"height": "M12 2v20M7 7l5-5 5 5M7 17l5 5 5-5",
	"curve": "M4 18C16 18 8 6 20 6M2 16h4v4H2ZM18 4h4v4h-4Z",
	"copy": "M9 9h12v12H9ZM5 15H3V3h12v2",
	"eye": "M2 12q10-16 20 0-10 16-20 0M15 12a3 3 0 1 1-6 0 3 3 0 1 1 6 0",
	"target": "M20 12a8 8 0 1 1-16 0 8 8 0 1 1 16 0M12 2v5m0 10v5M2 12h5m10 0h5",
	"mouse": "M5 9a7 7 0 0 1 14 0v6a7 7 0 0 1-14 0ZM12 6v4",
	"hand": "M7 13V6a1.5 1.5 0 0 1 3 0v5-7a1.5 1.5 0 0 1 3 0v7-6a1.5 1.5 0 0 1 3 0v7-4a1.5 1.5 0 0 1 3 0v7q0 7-6 7H9l-7-9q1-3 5 0",
	"tree": "M12 17v5M7 17a5 5 0 0 1-2-9A7 7 0 0 1 19 8a5 5 0 0 1-2 9Z",
	"guard": "M2 6h20v7H2ZM6 13v7m12-7v7M5 10l1-1m5 1 1-1m5 1 1-1",
	"bus": "M5 3h14v16H5ZM5 12h14M8 19v2m8-2v2M8 15h1m6 0h1M10 6h4",
	"sign": "M12 15v7M19 9a7 7 0 1 1-14 0 7 7 0 1 1 14 0M9 9h6",
	"light": "M7 2h10v17H7ZM12 19v3M12 6h.1m-.1 4h.1m-.1 4h.1",
	"stripe": "M2 4v16M7 4v16M12 4v16M17 4v16M22 4v16",
	"link": "M10 13q3 3 6 0l4-4q5-8-5-6l-3 3m2 5q-3-3-6 0l-4 4q-4 8 5 6l3-3",
	"search": "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0M15 15l6 6",
	"star": "m12 2 3 7 7 .5-5 5 1 7-6-3-6 3 1-7-5-5L9 9Z",
	"cube": "m12 2 10 5v10l-10 5-10-5V7ZM2 7l10 5 10-5M12 12v10",
	"fit": "M3 9V3h6m6 0h6v6m0 6v6h-6m-6 0H3v-6",
	"reset": "M3 4v6h6M3 10a9 9 0 1 1 2 8",
	"ban": "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0M6 6l12 12",
	"tee": "M3 8h18M3 14h6v7m6 0v-7h6",
	"circle": "M18 12a6 6 0 1 1-12 0 6 6 0 1 1 12 0M2 12h4m12 0h4M12 2v4m0 12v4",
	"keyboard": "M2 5h20v14H2ZM6 9h.1m3.9 0h.1m3.9 0h.1m3.9 0h.1M8 15h8",
}

# @AI:VAR texture cache: name|size|colour -> generated ImageTexture
static var _icon_cache: Dictionary = {}

# @AI:VAR bold face: generated once from the fallback font for titles and CTA buttons
static var _bold_face: FontVariation


# @AI:FN <=all chrome scripts ; tinted vector icon generated from the path table
static func icon(name: String, size: int, color: Color) -> Texture2D:
	var key := "%s|%d|%s" % [name, size, color.to_html(true)]
	if _icon_cache.has(key):
		return _icon_cache[key]
	var path := String(ICONS.get(name, ICONS["circle"]))
	var filled := name == "play" or name == "pointer"
	var svg := ""
	if filled:
		svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"0 0 24 24\"><path d=\"%s\" fill=\"%s\"/></svg>" % [size, size, path, "#" + color.to_html(false)]
	else:
		svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"%s\" stroke-width=\"%.2f\" stroke-linejoin=\"round\" stroke-linecap=\"round\"><path d=\"%s\"/></svg>" % [size, size, "#" + color.to_html(false), ICON_STROKE, path]
	var image := Image.new()
	if image.load_svg_from_string(svg, 1.0) != OK:
		return null
	var texture := ImageTexture.create_from_image(image)
	_icon_cache[key] = texture
	return texture


# @AI:FN <=hud_top_bar.gd ; brand mark from the sample image
static func brand_logo(size: int, color: Color = COLOR_ACCENT) -> Texture2D:
	var key := "brand|%d|%s" % [size, color.to_html(true)]
	if _icon_cache.has(key):
		return _icon_cache[key]
	var svg := "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"%d\" height=\"%d\" viewBox=\"0 0 34 34\"><path fill=\"%s\" d=\"M9 3h6L9 31H0zM19 3h6l9 28h-9zM16 4h2v6h-2zm0 10h2v6h-2zm0 10h2v7h-2z\"/></svg>" % [size, size, "#" + color.to_html(false)]
	var image := Image.new()
	if image.load_svg_from_string(svg, 1.0) != OK:
		return null
	var texture := ImageTexture.create_from_image(image)
	_icon_cache[key] = texture
	return texture


# @AI:FN <=chrome panels ; point a TextureRect at a tinted icon
static func set_icon(rect: TextureRect, name: String, size: int, color: Color) -> void:
	rect.texture = icon(name, size, color)
	rect.custom_minimum_size = Vector2(size, size)
	rect.size = Vector2(size, size)
	rect.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED


# @AI:FN <=chrome panels ; button icon, the button owns the texture
static func set_button_icon(button: Button, name: String, size: int, color: Color) -> void:
	button.icon = icon(name, size, color)
	button.expand_icon = false
	button.add_theme_constant_override(&"icon_max_width", size)


# @AI:FN <=chrome panels ; flat panel with border, padding and optional shadow
static func flat_box(bg: Color, border: Color, radius: int, border_width: int = 1, pad_h: float = 0.0, pad_v: float = 0.0) -> StyleBoxFlat:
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


# @AI:FN <=chrome panels ; floating sample panel: dark fill, hairline border, soft shadow
static func panel_box(radius: int = RADIUS_PANEL) -> StyleBoxFlat:
	var box := flat_box(COLOR_PANEL, COLOR_BORDER_SOFT, radius, 1, 0.0, 0.0)
	box.shadow_color = Color(0.03, 0.05, 0.09, 0.35)
	box.shadow_size = 16
	box.shadow_offset = Vector2(0, 6)
	return box


# @AI:FN <=chrome panels ; input tile: #272d35 with soft edge
static func tile_box(radius: int = RADIUS_TILE, pad_h: float = 12.0, pad_v: float = 0.0) -> StyleBoxFlat:
	return flat_box(COLOR_TILE, Color(1.0, 1.0, 1.0, 0.035), radius, 1, pad_h, pad_v)


# @AI:FN <=chrome panels ; transparent button with hover tint, no focus ring
static func style_ghost(button: Button, radius: int = RADIUS_TILE, pad_h: float = 10.0, pad_v: float = 6.0) -> void:
	button.add_theme_stylebox_override(&"normal", flat_box(Color(0.0, 0.0, 0.0, 0.0), Color(0.0, 0.0, 0.0, 0.0), radius, 0, pad_h, pad_v))
	button.add_theme_stylebox_override(&"hover", flat_box(Color(1.0, 1.0, 1.0, 0.07), Color(0.0, 0.0, 0.0, 0.0), radius, 0, pad_h, pad_v))
	button.add_theme_stylebox_override(&"pressed", flat_box(Color(1.0, 0.57, 0.23, 0.20), COLOR_ACCENT, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"hover_pressed", flat_box(Color(1.0, 0.57, 0.23, 0.24), COLOR_ACCENT, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"disabled", flat_box(Color(0.0, 0.0, 0.0, 0.0), Color(0.0, 0.0, 0.0, 0.0), radius, 0, pad_h, pad_v))
	button.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


# @AI:FN <=chrome panels ; tile button with selected orange state, used by option rows
static func style_tile(button: Button, radius: int = RADIUS_TILE, pad_h: float = 12.0, pad_v: float = 6.0) -> void:
	button.add_theme_stylebox_override(&"normal", flat_box(COLOR_TILE, Color(1.0, 1.0, 1.0, 0.035), radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"hover", flat_box(COLOR_TILE_HOVER, Color(1.0, 1.0, 1.0, 0.08), radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"pressed", flat_box(COLOR_TILE_PRESSED, COLOR_ACCENT, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"hover_pressed", flat_box(COLOR_TILE_PRESSED, COLOR_ACCENT, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"disabled", flat_box(COLOR_TILE, Color(1.0, 1.0, 1.0, 0.02), radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


# @AI:FN <=chrome panels ; solid orange call-to-action button
static func style_primary(button: Button, radius: int = RADIUS_TILE, pad_h: float = 12.0, pad_v: float = 8.0) -> void:
	button.add_theme_stylebox_override(&"normal", flat_box(COLOR_ACCENT, COLOR_ACCENT, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"hover", flat_box(COLOR_ACCENT_HOVER, COLOR_ACCENT_HOVER, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"pressed", flat_box(COLOR_ACCENT_PRESSED, COLOR_ACCENT_PRESSED, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"hover_pressed", flat_box(COLOR_ACCENT_PRESSED, COLOR_ACCENT_PRESSED, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"disabled", flat_box(Color(0.25, 0.22, 0.19, 0.9), COLOR_BORDER, radius, 1, pad_h, pad_v))
	button.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())
	button.add_theme_color_override(&"font_color", COLOR_ON_ACCENT)
	button.add_theme_color_override(&"font_hover_color", COLOR_ON_ACCENT)
	button.add_theme_color_override(&"font_pressed_color", COLOR_ON_ACCENT)
	button.add_theme_color_override(&"font_hover_pressed_color", COLOR_ON_ACCENT)
	button.add_theme_color_override(&"font_disabled_color", COLOR_DIM)
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


# @AI:FN <=inspector pages ; dark dropdown tile + matching popup menu skin
static func style_option(option: OptionButton, radius: int = RADIUS_SMALL, pad_h: float = 10.0, pad_v: float = 5.0) -> void:
	option.add_theme_stylebox_override(&"normal", tile_box(radius, pad_h, pad_v))
	option.add_theme_stylebox_override(&"hover", flat_box(COLOR_TILE_HOVER, Color(1.0, 1.0, 1.0, 0.08), radius, 1, pad_h, pad_v))
	option.add_theme_stylebox_override(&"pressed", flat_box(COLOR_TILE_PRESSED, COLOR_ACCENT, radius, 1, pad_h, pad_v))
	option.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())
	option.add_theme_color_override(&"font_color", COLOR_TEXT)
	option.add_theme_color_override(&"font_hover_color", COLOR_TEXT)
	option.add_theme_color_override(&"font_pressed_color", COLOR_TEXT)
	option.add_theme_color_override(&"font_hover_pressed_color", COLOR_TEXT)
	option.add_theme_color_override(&"font_focus_color", COLOR_TEXT)
	option.add_theme_color_override(&"font_disabled_color", COLOR_DIM)
	option.add_theme_font_size_override(&"font_size", FONT_SMALL + 1)
	option.focus_mode = Control.FOCUS_NONE
	option.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	style_popup_menu(option.get_popup())


# @AI:FN <=style_option, inspector pages ; dark popup menu with orange hover row
static func style_popup_menu(menu: PopupMenu) -> void:
	menu.add_theme_stylebox_override(&"panel", flat_box(COLOR_PANEL, COLOR_BORDER, 8, 1, 6.0, 6.0))
	menu.add_theme_stylebox_override(&"hover", flat_box(COLOR_ACCENT, COLOR_ACCENT, RADIUS_SMALL, 0, 8.0, 4.0))
	menu.add_theme_color_override(&"font_color", COLOR_TEXT)
	menu.add_theme_color_override(&"font_hover_color", COLOR_ON_ACCENT)
	menu.add_theme_color_override(&"font_disabled_color", COLOR_DIM)
	menu.add_theme_font_size_override(&"font_size", FONT_SMALL + 1)


# @AI:FN <=inspector pages ; dark number / text field tile
static func style_line_edit(edit: LineEdit, radius: int = RADIUS_TILE, pad_h: float = 12.0, pad_v: float = 7.0) -> void:
	edit.add_theme_stylebox_override(&"normal", tile_box(radius, pad_h, pad_v))
	edit.add_theme_stylebox_override(&"focus", flat_box(COLOR_TILE, COLOR_ACCENT, radius, 1, pad_h, pad_v))
	edit.add_theme_stylebox_override(&"read_only", flat_box(COLOR_TILE, Color(1.0, 1.0, 1.0, 0.03), radius, 1, pad_h, pad_v))
	edit.add_theme_color_override(&"font_color", COLOR_TEXT)
	edit.add_theme_color_override(&"font_uneditable_color", COLOR_MUTED)
	edit.add_theme_color_override(&"font_placeholder_color", COLOR_DIM)
	edit.add_theme_color_override(&"caret_color", COLOR_ACCENT)
	edit.add_theme_font_size_override(&"font_size", FONT_BODY + 1)


# @AI:FN <=inspector pages ; toggle tile: orange tinted border + text when pressed
static func style_toggle_tile(button: Button, radius: int = RADIUS_TILE, pad_h: float = 10.0, pad_v: float = 8.0) -> void:
	style_tile(button, radius, pad_h, pad_v)
	button.toggle_mode = true
	button.add_theme_font_size_override(&"font_size", FONT_SMALL + 1)
	button.add_theme_color_override(&"font_color", COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"font_hover_color", COLOR_TEXT)
	button.add_theme_color_override(&"font_pressed_color", COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"font_hover_pressed_color", COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"font_focus_color", COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"font_disabled_color", COLOR_DIM)
	button.add_theme_color_override(&"icon_normal_color", COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"icon_hover_color", COLOR_TEXT)
	button.add_theme_color_override(&"icon_pressed_color", COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"icon_hover_pressed_color", COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"icon_focus_color", COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"icon_disabled_color", COLOR_DIM)


# @AI:FN <=inspector pages ; flat secondary tile button with soft text
static func style_soft_tile(button: Button, radius: int = RADIUS_TILE, pad_h: float = 10.0, pad_v: float = 8.0) -> void:
	style_tile(button, radius, pad_h, pad_v)
	button.add_theme_font_size_override(&"font_size", FONT_SMALL + 1)
	button.add_theme_color_override(&"font_color", COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"font_hover_color", COLOR_TEXT)
	button.add_theme_color_override(&"font_pressed_color", COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"font_hover_pressed_color", COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"font_focus_color", COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"font_disabled_color", COLOR_DIM)
	button.add_theme_color_override(&"icon_normal_color", COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"icon_hover_color", COLOR_TEXT)
	button.add_theme_color_override(&"icon_pressed_color", COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"icon_hover_pressed_color", COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"icon_focus_color", COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"icon_disabled_color", COLOR_DIM)


# @AI:FN <=inspector pages ; bold face generated once from the fallback font
static func bold_font(weight: float = 0.55) -> Font:
	if _bold_face == null:
		_bold_face = FontVariation.new()
		_bold_face.base_font = ThemeDB.fallback_font
		_bold_face.variation_embolden = weight
	return _bold_face


# @AI:FN <=chrome panels ; one pixel line used as divider in hbox / vbox
static func divider(vertical: bool, color: Color = COLOR_BORDER) -> ColorRect:
	var rect := ColorRect.new()
	rect.color = color
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.custom_minimum_size = Vector2(1, 24) if vertical else Vector2(0, 1)
	if vertical:
		rect.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	return rect
