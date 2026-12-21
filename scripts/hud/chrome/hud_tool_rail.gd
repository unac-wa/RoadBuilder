class_name HudToolRail
extends PanelContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_tool_rail|deps=hud_chrome_style.gd,hud.gd,session_bus.gd|callers=hud_chrome.gd|risk=1
#@ai:tags=hud,chrome,rail,tool,toolbar,button,icon,switch
# @AI:INVARIANT rail never writes tool state: presses emit tool_changed, visuals mirror tool_state_changed
# @AI:INVARIANT DisplayButton is not a tool: it toggles the status pill via status_visible_changed
# @AI:WHY no ButtonGroup: the bus is the single source of truth for the active tool

const ITEM_RADIUS := 10
const ICON_SIZE := 24

# @AI:VAR item palette: idle icon and label tint, active uses COLOR_ON_ACCENT on the orange tile
const COLOR_IDLE := Color("#c5ccd4")

# @AI:VAR bold face: active label uses a heavier weight, generated once
static var _bold_font: FontVariation

# @AI:VAR tool buttons: one toggle per tool, plus the eyedropper and the display toggle
@onready var _select_button: Button = %SelectButton
@onready var _build_button: Button = %BuildButton
@onready var _delete_button: Button = %DeleteButton
@onready var _line_button: Button = %LineButton
@onready var _split_button: Button = %SplitButton
@onready var _merge_button: Button = %MergeButton
@onready var _edge_merge_button: Button = %EdgeMergeButton
@onready var _eyedropper_button: Button = %EyedropperButton
@onready var _building_button: Button = %BuildingButton
@onready var _display_button: Button = %DisplayButton

# @AI:VAR rail items: parallel rows, index i binds buttons[i] to icon_names[i] and tool_ids[i]
var _buttons: Array[Button] = []
var _icons: Array[TextureRect] = []
var _labels: Array[Label] = []
var _icon_names: PackedStringArray = []
var _tool_ids: PackedInt32Array = []

# @AI:VAR display item: icon and label of the status pill toggle, not a tool
var _display_icon: TextureRect
var _display_label: Label

# @AI:VAR mirror guard: programmatic writes never echo back as intent
var _is_syncing := false

# @AI:VAR active tool: last mirrored tool id, eyedropper press toggles back to SELECT
var _active_tool := RoadHUD.Tool.SELECT


# @AI:BLOCK tags=rail.bind,wiring
# @AI:FN <=hud_chrome.gd ; style the shell, bind items, mirror tool and status state
func _ready() -> void:
	add_theme_stylebox_override(&"panel", _panel_style())
	_bind_items()
	_wire()
	HudSessionBus.tool_state_changed.connect(_on_tool_state_changed)
	HudSessionBus.status_visible_changed.connect(_on_status_visible_changed)
	_sync_tool(_active_tool)
	_sync_display(true)


# @AI:FN <=_ready ; floating dark shell with 8px inner padding
func _panel_style() -> StyleBoxFlat:
	var box := HudChromeStyle.panel_box(15)
	box.content_margin_left = 8.0
	box.content_margin_right = 8.0
	box.content_margin_top = 8.0
	box.content_margin_bottom = 8.0
	return box


# @AI:FN <=_ready ; cache icon/label children and style every item button
func _bind_items() -> void:
	_buttons.assign([_select_button, _build_button, _delete_button, _line_button, _split_button, _merge_button, _edge_merge_button, _eyedropper_button, _building_button])
	_icon_names = PackedStringArray(["pointer", "road", "trash", "mark", "node", "merge", "node", "pick", "building"])
	_tool_ids = PackedInt32Array([
		RoadHUD.Tool.SELECT,
		RoadHUD.Tool.BUILD,
		RoadHUD.Tool.DELETE,
		RoadHUD.Tool.LINE,
		RoadHUD.Tool.SPLIT,
		RoadHUD.Tool.NODE_MERGE,
		RoadHUD.Tool.MERGE,
		RoadHUD.Tool.EYEDROPPER,
		RoadHUD.Tool.BUILDING,
	])
	for button in _buttons:
		_style_item(button)
		_cache_parts(button)
	_style_display(_display_button)
	var content := _display_button.get_node("Content") as VBoxContainer
	_display_icon = content.get_node("Icon") as TextureRect
	_display_label = content.get_node("Label") as Label


# @AI:FN <=_bind_items ; append the icon and label children of one button
func _cache_parts(button: Button) -> void:
	var content := button.get_node("Content") as VBoxContainer
	_icons.append(content.get_node("Icon") as TextureRect)
	_labels.append(content.get_node("Label") as Label)


# @AI:FN <=_bind_items ; transparent tile, soft hover, solid orange pressed tile
func _style_item(button: Button) -> void:
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var blank := Color(0.0, 0.0, 0.0, 0.0)
	button.add_theme_stylebox_override(&"normal", HudChromeStyle.flat_box(blank, blank, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"hover", HudChromeStyle.flat_box(Color(1.0, 1.0, 1.0, 0.07), blank, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"pressed", HudChromeStyle.flat_box(HudChromeStyle.COLOR_ACCENT, HudChromeStyle.COLOR_ACCENT, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"hover_pressed", HudChromeStyle.flat_box(HudChromeStyle.COLOR_ACCENT, HudChromeStyle.COLOR_ACCENT, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"disabled", HudChromeStyle.flat_box(blank, blank, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())


# @AI:FN <=_bind_items ; display toggle is not a tool: subtle pressed tint, never the orange tool tile
func _style_display(button: Button) -> void:
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var blank := Color(0.0, 0.0, 0.0, 0.0)
	button.add_theme_stylebox_override(&"normal", HudChromeStyle.flat_box(blank, blank, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"hover", HudChromeStyle.flat_box(Color(1.0, 1.0, 1.0, 0.07), blank, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"pressed", HudChromeStyle.flat_box(Color(1.0, 1.0, 1.0, 0.06), blank, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"hover_pressed", HudChromeStyle.flat_box(Color(1.0, 1.0, 1.0, 0.09), blank, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"disabled", HudChromeStyle.flat_box(blank, blank, ITEM_RADIUS, 0))
	button.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())


# @AI:FN <=_ready ; tool presses, eyedropper toggle and display toggle
func _wire() -> void:
	_select_button.pressed.connect(_on_tool_pressed.bind(RoadHUD.Tool.SELECT))
	_build_button.pressed.connect(_on_tool_pressed.bind(RoadHUD.Tool.BUILD))
	_delete_button.pressed.connect(_on_tool_pressed.bind(RoadHUD.Tool.DELETE))
	_line_button.pressed.connect(_on_tool_pressed.bind(RoadHUD.Tool.LINE))
	_split_button.pressed.connect(_on_tool_pressed.bind(RoadHUD.Tool.SPLIT))
	_merge_button.pressed.connect(_on_tool_pressed.bind(RoadHUD.Tool.NODE_MERGE))
	_edge_merge_button.pressed.connect(_on_tool_pressed.bind(RoadHUD.Tool.MERGE))
	_building_button.pressed.connect(_on_tool_pressed.bind(RoadHUD.Tool.BUILDING))
	_eyedropper_button.pressed.connect(_on_eyedropper_pressed)
	_display_button.toggled.connect(_on_display_toggled)


# @AI:BLOCK tags=rail.sync,state
# @AI:FN <=tool button pressed ; mirror at once, then emit one tool intent
func _on_tool_pressed(tool: int) -> void:
	if _is_syncing:
		return
	_sync_tool(tool)
	HudSessionBus.tool_changed.emit(tool)


# @AI:FN <=eyedropper button pressed ; second press drops back to select
func _on_eyedropper_pressed() -> void:
	if _is_syncing:
		return
	var tool := RoadHUD.Tool.SELECT if _active_tool == RoadHUD.Tool.EYEDROPPER else RoadHUD.Tool.EYEDROPPER
	_sync_tool(tool)
	HudSessionBus.tool_changed.emit(tool)


# @AI:FN <=display button toggled ; on = status pill visible
func _on_display_toggled(on: bool) -> void:
	if _is_syncing:
		return
	HudSessionBus.status_visible_changed.emit(on)


# @AI:FN <=HudSessionBus.tool_state_changed ; mirror the active tool without an echo
func _on_tool_state_changed(tool: int) -> void:
	_is_syncing = true
	_sync_tool(tool)
	_is_syncing = false


# @AI:FN <=HudSessionBus.status_visible_changed ; mirror the display toggle without an echo
func _on_status_visible_changed(on: bool) -> void:
	_is_syncing = true
	_sync_display(on)
	_is_syncing = false


# @AI:FN <=_on_tool_pressed, _on_tool_state_changed ; single writer of the tool item visuals
func _sync_tool(tool: int) -> void:
	_active_tool = tool
	for i in _buttons.size():
		var active := _tool_ids[i] == tool
		_buttons[i].set_pressed_no_signal(active)
		_apply_visual(_icons[i], _labels[i], _icon_names[i], active)


# @AI:FN <=_on_display_toggled, _on_status_visible_changed ; display tile mirrors the pill state
func _sync_display(on: bool) -> void:
	_display_button.set_pressed_no_signal(on)
	var color := HudChromeStyle.COLOR_ACCENT if on else COLOR_IDLE
	_apply_colors(_display_icon, _display_label, "layers", color, false)


# @AI:FN <=_sync_tool ; tint the icon and label, bold the active label
func _apply_visual(icon_rect: TextureRect, label: Label, icon_name: String, active: bool) -> void:
	var color := HudChromeStyle.COLOR_ON_ACCENT if active else COLOR_IDLE
	_apply_colors(icon_rect, label, icon_name, color, active)


# @AI:FN <=_apply_visual, _sync_display ; single icon/label writer
func _apply_colors(icon_rect: TextureRect, label: Label, icon_name: String, color: Color, bold: bool) -> void:
	HudChromeStyle.set_icon(icon_rect, icon_name, ICON_SIZE, color)
	label.add_theme_color_override(&"font_color", color)
	if bold:
		label.add_theme_font_override(&"font", _bold_face())
	else:
		label.remove_theme_font_override(&"font")


# @AI:FN <=_apply_visual ; emboldened default face for the active item label
static func _bold_face() -> Font:
	if _bold_font == null:
		_bold_font = FontVariation.new()
		_bold_font.base_font = ThemeDB.fallback_font
		_bold_font.variation_embolden = 0.6
	return _bold_font
