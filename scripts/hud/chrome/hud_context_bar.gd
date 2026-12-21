class_name HudContextBar
extends PanelContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_context_bar|deps=hud_chrome_style.gd,hud_switch.gd,hud.gd,session_bus.gd|callers=hud_chrome.gd|risk=1
#@ai:tags=hud,chrome,context,mode,title,handles,switch
# @AI:INVARIANT title and icon mirror the active tool; the bar never emits tool_changed
# @AI:INVARIANT handles_changed has no state signal: the switch emits intent only

# @AI:VAR mode table: index == RoadHUD.Tool
const MODE_ICONS: PackedStringArray = ["road", "pointer", "trash", "node", "merge", "mark", "node", "pick", "building"]
const MODE_TITLES: PackedStringArray = ["道路建造", "路段编辑", "推土机", "加节点", "合并节点", "标线编辑", "删节点", "吸管取样", "建筑生成"]
const MODE_ICON_SIZE := 20

# @AI:VAR widgets: mode icon, mode title and the 3D handles switch
@onready var _mode_icon: TextureRect = %ModeIcon
@onready var _mode_title: Label = %ModeTitle
@onready var _handles_switch: HudSwitch = %HandlesSwitch

# @AI:VAR bold face: mode title uses a heavier weight, generated once
static var _bold_font: FontVariation

# @AI:VAR mirror guard: programmatic switch writes never echo as intent
var _is_syncing := false

# @AI:VAR current tool: last mirrored tool id, selection changes re-apply its label
var _tool := RoadHUD.Tool.SELECT


# @AI:BLOCK tags=context.bind,wiring
# @AI:FN <=hud_chrome.gd ; style the shell, wire the switch, mirror the active tool
func _ready() -> void:
	add_theme_stylebox_override(&"panel", _panel_style())
	_mode_title.add_theme_font_override(&"font", _bold_face())
	HudSessionBus.tool_state_changed.connect(_on_tool_state_changed)
	HudSessionBus.selection_mode_changed.connect(_on_selection_mode_changed)
	_handles_switch.toggled.connect(_on_handles_toggled)
	_handles_switch.set_on(true)
	_apply_tool(_tool)


# @AI:FN <=_ready ; floating dark pill with 20px side padding
func _panel_style() -> StyleBoxFlat:
	var box := HudChromeStyle.panel_box(15)
	box.content_margin_left = 20.0
	box.content_margin_right = 20.0
	return box


# @AI:FN <=HudSessionBus.tool_state_changed ; swap the icon and title for the active tool
func _on_tool_state_changed(tool: int) -> void:
	_apply_tool(tool)


# @AI:FN <=HudSessionBus.selection_mode_changed ; mode does not change the tool label, re-apply keeps it aligned
func _on_selection_mode_changed(_mode: int) -> void:
	_apply_tool(_tool)


# @AI:FN <=_on_tool_state_changed, _on_selection_mode_changed ; icon in accent orange, title in text colour
func _apply_tool(tool: int) -> void:
	_tool = tool if tool >= 0 and tool < MODE_TITLES.size() else RoadHUD.Tool.SELECT
	_mode_title.text = MODE_TITLES[_tool]
	for item: Control in [$Body/Divider, $Body/HandlesLabel, _handles_switch]:
		item.visible = _tool != RoadHUD.Tool.BUILDING
	HudChromeStyle.set_icon(_mode_icon, MODE_ICONS[_tool], MODE_ICON_SIZE, HudChromeStyle.COLOR_ACCENT)


# @AI:FN <=handles switch toggled ; on = show the 3D edit handles
func _on_handles_toggled(on: bool) -> void:
	if _is_syncing:
		return
	HudSessionBus.handles_changed.emit(on)


# @AI:FN <=_ready ; emboldened default face for the mode title
static func _bold_face() -> Font:
	if _bold_font == null:
		_bold_font = FontVariation.new()
		_bold_font.base_font = ThemeDB.fallback_font
		_bold_font.variation_embolden = 0.6
	return _bold_font
