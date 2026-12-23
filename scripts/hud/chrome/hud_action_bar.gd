class_name HudActionBar
extends PanelContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_action_bar|deps=hud_chrome_style.gd,session_bus.gd,build_bus.gd,hud.gd|callers=hud_chrome.gd|risk=2
#@ai:tags=hud,chrome,action,bar,toolbar,copy,replace,elevation,delete
# @AI:INVARIANT tool presses go through the region buses, never touch graph or camera
# @AI:INVARIANT replace button mirrors HudBuildBus.replace_mode_state_changed only
# @AI:INVARIANT elevation stays highlighted once selected, cleared by other actions, tool/selection/tab changes or inspector close
# @AI:WHY bus emit: main.gd owns tool state and camera, the bar only declares intent

signal elevation_requested  # @AI:SIG emit=_on_elevation_pressed ; connect=hud_chrome.gd:_on_elevation_requested

# @AI:VAR button metrics: 44px tiles, 14px side padding, 14px text, 18px icons
const BUTTON_HEIGHT := 44.0
const BUTTON_PAD_H := 14.0
const FONT_SIZE := 14
const ICON_SIZE := 18
const ICON_GAP := 8

# @AI:VAR scene buttons: copy, replace, elevation and delete
@onready var _copy_button: Button = %CopyButton
@onready var _replace_button: Button = %ReplaceButton
@onready var _elevation_button: Button = %ElevationButton
@onready var _delete_button: Button = %DeleteRoadButton

# @AI:VAR elevation state: true only while the elevation section is the active bottom-bar function
var _elevation_active := false


# @AI:FN <=scene ready ; skin the bar, wire the buttons and mirror replace state
func _ready() -> void:
	var panel := HudChromeStyle.panel_box(HudChromeStyle.RADIUS_PANEL)
	panel.content_margin_left = 12.0
	panel.content_margin_right = 12.0
	panel.content_margin_top = 9.0
	panel.content_margin_bottom = 9.0
	add_theme_stylebox_override(&"panel", panel)
	_apply_skin(_copy_button, "copy", HudChromeStyle.COLOR_TEXT, false)
	_apply_skin(_replace_button, "swap", HudChromeStyle.COLOR_TEXT, false)
	_apply_skin(_elevation_button, "curve", HudChromeStyle.COLOR_TEXT, false)
	_apply_skin(_delete_button, "trash", HudChromeStyle.COLOR_DANGER, false)
	_copy_button.pressed.connect(_on_copy_pressed)
	_replace_button.pressed.connect(_on_replace_pressed)
	_elevation_button.pressed.connect(_on_elevation_pressed)
	_delete_button.pressed.connect(_on_delete_pressed)
	_copy_button.tooltip_text = "复制所选路段的参数并建造，未选路段时使用吸管"
	_replace_button.tooltip_text = "单击替换一条路，或拖框批量替换"
	_delete_button.tooltip_text = "切换到拆除工具"
	_on_selection_mode_changed(RoadHUD.SelectionMode.NONE)
	HudBuildBus.replace_mode_state_changed.connect(_on_replace_mode_state_changed)
	HudSessionBus.tool_state_changed.connect(_on_tool_state_changed)
	HudSessionBus.selection_mode_changed.connect(_on_selection_mode_changed)
	HudSessionBus.inspector_tab_selected.connect(_on_inspector_tab_selected)


# @AI:BLOCK tags=skin,button
# @AI:FN <=_ready, _on_replace_mode_state_changed ; ghost tile, or orange-tinted when active
func _apply_skin(button: Button, icon_name: String, color: Color, is_active: bool) -> void:
	var radius := HudChromeStyle.RADIUS_TILE
	HudChromeStyle.style_ghost(button, radius, BUTTON_PAD_H, 0.0)
	if is_active:
		button.add_theme_stylebox_override(&"normal", HudChromeStyle.flat_box(HudChromeStyle.COLOR_ACCENT_DEEP, HudChromeStyle.COLOR_ACCENT, radius, 1, BUTTON_PAD_H, 0.0))
		button.add_theme_stylebox_override(&"hover", HudChromeStyle.flat_box(HudChromeStyle.COLOR_TILE_PRESSED, HudChromeStyle.COLOR_ACCENT_HOVER, radius, 1, BUTTON_PAD_H, 0.0))
		button.add_theme_stylebox_override(&"pressed", HudChromeStyle.flat_box(HudChromeStyle.COLOR_ACCENT_DEEP, HudChromeStyle.COLOR_ACCENT_PRESSED, radius, 1, BUTTON_PAD_H, 0.0))
		button.add_theme_stylebox_override(&"hover_pressed", HudChromeStyle.flat_box(HudChromeStyle.COLOR_TILE_PRESSED, HudChromeStyle.COLOR_ACCENT_HOVER, radius, 1, BUTTON_PAD_H, 0.0))
	button.custom_minimum_size = Vector2(0.0, BUTTON_HEIGHT)
	HudChromeStyle.set_button_icon(button, icon_name, ICON_SIZE, color)
	button.add_theme_font_size_override(&"font_size", FONT_SIZE)
	button.add_theme_constant_override(&"h_separation", ICON_GAP)
	button.add_theme_color_override(&"font_color", color)
	button.add_theme_color_override(&"font_hover_color", color.lightened(0.25))
	button.add_theme_color_override(&"font_pressed_color", color)
	button.add_theme_color_override(&"font_hover_pressed_color", color.lightened(0.25))
	button.add_theme_color_override(&"font_focus_color", color)


# @AI:BLOCK tags=press,replace,state
# @AI:FN <=CopyButton.pressed ; hand the copy request to the integration layer, drop elevation highlight
func _on_copy_pressed() -> void:
	set_elevation_active(false)
	HudBuildBus.copy_params_requested.emit()


# @AI:FN <=ReplaceButton.pressed ; arm line tool in replace sub-mode
func _on_replace_pressed() -> void:
	set_elevation_active(false)
	HudSessionBus.tool_changed.emit(RoadHUD.Tool.LINE)
	HudBuildBus.replace_mode_toggled.emit(true)


# @AI:FN <=ElevationButton.pressed ; integration opens the inspector elevation tab and reports the result
func _on_elevation_pressed() -> void:
	elevation_requested.emit()


# @AI:FN <=DeleteRoadButton.pressed ; switch to the delete tool
func _on_delete_pressed() -> void:
	set_elevation_active(false)
	HudSessionBus.tool_changed.emit(RoadHUD.Tool.DELETE)


# @AI:FN <=hud_chrome.gd:_on_elevation_requested ; orange-tint the elevation button while it is the selected action
func set_elevation_active(on: bool) -> void:
	if _elevation_active == on:
		return
	_elevation_active = on
	var color := HudChromeStyle.COLOR_ACCENT_HOVER if on else HudChromeStyle.COLOR_TEXT
	_apply_skin(_elevation_button, "curve", color, on)


# @AI:FN <=HudBuildBus.replace_mode_state_changed ; orange-tint the replace button while armed
func _on_replace_mode_state_changed(on: bool) -> void:
	var color := HudChromeStyle.COLOR_ACCENT_HOVER if on else HudChromeStyle.COLOR_TEXT
	_apply_skin(_replace_button, "swap", color, on)


# @AI:FN <=HudSessionBus.tool_state_changed ; another tool was picked, elevation is no longer the active action
func _on_tool_state_changed(tool: int) -> void:
	visible = tool != RoadHUD.Tool.BUILDING
	set_elevation_active(false)


# @AI:FN <=HudSessionBus.selection_mode_changed ; a new selection resets the action highlight
func _on_selection_mode_changed(mode: int) -> void:
	_elevation_button.disabled = mode != RoadHUD.SelectionMode.ROAD
	_elevation_button.tooltip_text = "编辑所选路段的曲线与高程" if not _elevation_button.disabled else "请先选择路段"
	set_elevation_active(false)


# @AI:FN <=HudSessionBus.inspector_tab_selected ; switching inspector tabs leaves the elevation action
func _on_inspector_tab_selected(_tab: int) -> void:
	set_elevation_active(false)
