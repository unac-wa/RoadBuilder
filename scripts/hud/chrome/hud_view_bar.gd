class_name HudViewBar
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_view_bar|deps=hud_chrome_style.gd|callers=hud_chrome.gd|risk=1
#@ai:tags=hud,chrome,view,zoom,dropdown,popup,orbit,fit,inset
# @AI:INVARIANT interface only: emits view intent, camera logic lives in main.gd
# @AI:INVARIANT root ignores mouse; only the two panels take clicks
# @AI:INVARIANT right inset: 520 with inspector open, 20 when inspector hidden
# @AI:WHY popup menu: view modes are exclusive, the pill shows the current one

signal view_mode_requested(mode: int)  # @AI:SIG emit=_on_view_item_selected ; connect=none
signal zoom_in_requested  # @AI:SIG emit=_on_zoom_in_pressed ; connect=none
signal zoom_out_requested  # @AI:SIG emit=_on_zoom_out_pressed ; connect=none
signal view_fit_requested  # @AI:SIG emit=_on_fit_pressed ; connect=none

# @AI:VAR view modes: item id == index, label shown on the pill
const VIEW_LABELS: PackedStringArray = ["俯视", "透视", "跟随"]

# @AI:VAR metrics: zoom buttons 40x40, icons 20px, chevron 14px, menu gap 6px
const BUTTON_SIZE := 40.0
const ICON_SIZE := 20
const CHEVRON_SIZE := 14
const MENU_GAP := 6

# @AI:VAR inset: open clears the 490px inspector + 12px edge + 18px gap; closed hugs the right edge
const RIGHT_INSET_OPEN := 520.0
const RIGHT_INSET_CLOSED := 20.0
const VIEW_WIDTH := 180.0
const ZOOM_WIDTH := 60.0

# @AI:VAR panels: the scene owns the anchors and the child widgets
@onready var _view_panel: PanelContainer = $ViewPanel
@onready var _zoom_panel: PanelContainer = $ZoomPanel

# @AI:VAR view pill widgets: cube icon, mode button, chevron and popup menu
@onready var _view_icon: TextureRect = %ViewIcon
@onready var _view_button: Button = %ViewButton
@onready var _view_chevron: TextureRect = %ViewChevron
@onready var _view_menu: PopupMenu = %ViewMenu

# @AI:VAR zoom column buttons: in, out and fit
@onready var _zoom_in: Button = %ZoomInButton
@onready var _zoom_out: Button = %ZoomOutButton
@onready var _fit: Button = %FitButton

# @AI:VAR current view mode, default top-down
var _mode := 0


# @AI:FN <=scene ready ; style the two panels, fill the menu and wire buttons
func _ready() -> void:
	_style_view_panel()
	_style_zoom_panel()
	_build_view_menu()
	_view_button.pressed.connect(_open_menu)
	_view_menu.id_pressed.connect(_on_view_item_selected)
	_zoom_in.pressed.connect(_on_zoom_in_pressed)
	_zoom_out.pressed.connect(_on_zoom_out_pressed)
	_fit.pressed.connect(_on_fit_pressed)
	set_inspector_open(false)


# @AI:FN <=hud_chrome.gd:set_inspector_open ; slide the view pill and zoom column between the two right insets
func set_inspector_open(on: bool) -> void:
	var right := RIGHT_INSET_OPEN if on else RIGHT_INSET_CLOSED
	_view_panel.offset_right = -right
	_view_panel.offset_left = -right - VIEW_WIDTH
	_zoom_panel.offset_right = -right
	_zoom_panel.offset_left = -right - ZOOM_WIDTH


# @AI:BLOCK tags=style,pill,zoom
# @AI:FN <=_ready ; pill skin: 16px side padding, cube + label + chevron row
func _style_view_panel() -> void:
	var panel := HudChromeStyle.panel_box(HudChromeStyle.RADIUS_PANEL)
	panel.content_margin_left = 16.0
	panel.content_margin_right = 16.0
	_view_panel.add_theme_stylebox_override(&"panel", panel)
	HudChromeStyle.set_icon(_view_icon, "cube", ICON_SIZE, HudChromeStyle.COLOR_TEXT_SOFT)
	HudChromeStyle.set_icon(_view_chevron, "down", CHEVRON_SIZE, HudChromeStyle.COLOR_TEXT_SOFT)
	HudChromeStyle.style_ghost(_view_button, HudChromeStyle.RADIUS_SMALL, 6.0, 4.0)
	_view_button.text = VIEW_LABELS[_mode]
	_view_button.alignment = HORIZONTAL_ALIGNMENT_CENTER
	_view_button.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_BODY)
	_view_button.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	_view_button.add_theme_color_override(&"font_hover_color", Color.WHITE)
	_view_button.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_TEXT)
	_view_button.add_theme_color_override(&"font_hover_pressed_color", Color.WHITE)
	_view_button.add_theme_color_override(&"font_focus_color", HudChromeStyle.COLOR_TEXT)


# @AI:FN <=_ready ; zoom column skin: 10px padding, three 40x40 icon buttons
func _style_zoom_panel() -> void:
	var panel := HudChromeStyle.panel_box(HudChromeStyle.RADIUS_PANEL)
	panel.set_content_margin_all(10.0)
	_zoom_panel.add_theme_stylebox_override(&"panel", panel)
	_skin_icon_button(_zoom_in, "plus")
	_skin_icon_button(_zoom_out, "minus")
	_skin_icon_button(_fit, "fit")


# @AI:FN <=_style_zoom_panel ; ghost button with a tinted icon, white on hover
func _skin_icon_button(button: Button, icon_name: String) -> void:
	HudChromeStyle.style_ghost(button, HudChromeStyle.RADIUS_SMALL, 0.0, 0.0)
	button.custom_minimum_size = Vector2(BUTTON_SIZE, BUTTON_SIZE)
	# @AI:WHY icon-only button: default icon_alignment LEFT pins the glyph to the tile edge
	button.alignment = HORIZONTAL_ALIGNMENT_CENTER
	button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	button.vertical_icon_alignment = VERTICAL_ALIGNMENT_CENTER
	HudChromeStyle.set_button_icon(button, icon_name, ICON_SIZE, HudChromeStyle.COLOR_TEXT_SOFT)
	button.mouse_entered.connect(_tint_icon.bind(button, icon_name, Color.WHITE))
	button.mouse_exited.connect(_tint_icon.bind(button, icon_name, HudChromeStyle.COLOR_TEXT_SOFT))


# @AI:FN <=mouse_entered, mouse_exited ; swap the icon tint without touching the layout
func _tint_icon(button: Button, icon_name: String, color: Color) -> void:
	HudChromeStyle.set_button_icon(button, icon_name, ICON_SIZE, color)


# @AI:FN <=_ready ; view menu items mirror VIEW_LABELS, item id == mode
func _build_view_menu() -> void:
	_view_menu.add_theme_stylebox_override(&"panel", HudChromeStyle.flat_box(HudChromeStyle.COLOR_PANEL, HudChromeStyle.COLOR_BORDER, HudChromeStyle.RADIUS_SMALL, 1, 6.0, 6.0))
	_view_menu.add_theme_stylebox_override(&"hover", HudChromeStyle.flat_box(Color(1.0, 1.0, 1.0, 0.07), Color(0.0, 0.0, 0.0, 0.0), HudChromeStyle.RADIUS_SMALL - 2, 0, 6.0, 3.0))
	_view_menu.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_SMALL)
	_view_menu.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	_view_menu.add_theme_color_override(&"font_hover_color", Color.WHITE)
	for mode in VIEW_LABELS.size():
		_view_menu.add_item(VIEW_LABELS[mode], mode)


# @AI:FN <=ViewButton.pressed ; drop the menu under the pill
func _open_menu() -> void:
	var at := Vector2i(_view_button.get_screen_position()) + Vector2i(0, int(_view_button.size.y) + MENU_GAP)
	_view_menu.popup(Rect2i(at, Vector2i(_view_menu.get_contents_minimum_size())))


# @AI:FN <=ViewMenu.id_pressed ; update the pill label, then forward the mode
func _on_view_item_selected(id: int) -> void:
	if id < 0 or id >= VIEW_LABELS.size():
		return
	_mode = id
	_view_button.text = VIEW_LABELS[_mode]
	view_mode_requested.emit(_mode)


# @AI:FN <=ZoomInButton.pressed ; forward zoom intent to the camera owner
func _on_zoom_in_pressed() -> void:
	zoom_in_requested.emit()


# @AI:FN <=ZoomOutButton.pressed ; forward zoom intent to the camera owner
func _on_zoom_out_pressed() -> void:
	zoom_out_requested.emit()


# @AI:FN <=FitButton.pressed ; forward fit-view intent to the camera owner
func _on_fit_pressed() -> void:
	view_fit_requested.emit()
