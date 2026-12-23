class_name HudToolOptions
extends PanelContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_tool_options|deps=hud_chrome_style.gd,hud_style.gd,hud.gd,road_edge.gd,session_bus.gd,marking_bus.gd,build_bus.gd,junction_bus.gd|callers=hud_chrome.gd|risk=2
#@ai:tags=hud,chrome,tool.options,line.options,replace,auto.junction,curve
# @AI:INVARIANT the panel never writes the graph: every edit leaves through HudMarkingBus/HudBuildBus/HudJunctionBus
# @AI:INVARIANT programmatic widget writes keep _is_syncing set, so mirrors never echo as intent
# @AI:WHY listeners attach in _ready: hud.gd pushes road_presets_changed right after instantiation

# @AI:VAR line tool widgets: form, pattern and colour dropdowns, curve slider and readout
@onready var _line_section: VBoxContainer = %LineSection
@onready var _line_form_option: OptionButton = %LineFormOption
@onready var _line_pattern_option: OptionButton = %LinePatternOption
@onready var _line_color_option: OptionButton = %LineColorOption
@onready var _line_curve_value: Label = %LineCurveValue
@onready var _line_curve_slider: HSlider = %LineCurveSlider

# @AI:VAR replace sub-mode: arm check, target preset and keep width
@onready var _replace_check: CheckBox = %ReplaceCheck
@onready var _replace_option: OptionButton = %ReplaceOption
@onready var _replace_keep_check: CheckBox = %ReplaceKeepCheck

# @AI:VAR build tool widgets: auto junction switch
@onready var _build_section: VBoxContainer = %BuildSection
@onready var _auto_junction_check: CheckBox = %AutoJunctionCheck

# @AI:VAR replace preset ids: dropdown index -> stable preset id
var _replace_ids: PackedStringArray = []

# @AI:VAR mirror guard: programmatic widget writes never echo back as intent
var _is_syncing := false


# @AI:BLOCK tags=options.bind,wiring
# @AI:FN <=hud_chrome.gd ; style, wire widgets and buses before the first tool push arrives
func _ready() -> void:
	add_theme_stylebox_override(&"panel", _panel_style())
	_style_controls()
	_wire_line_options()
	_wire_replace()
	_wire_build()
	_connect_buses()
	visible = false
	_line_section.visible = false
	_build_section.visible = false


# @AI:FN <=_ready ; floating dark shell with 14px padding
func _panel_style() -> StyleBoxFlat:
	var box := HudChromeStyle.panel_box(15)
	box.content_margin_left = 14.0
	box.content_margin_right = 14.0
	box.content_margin_top = 14.0
	box.content_margin_bottom = 14.0
	return box


# @AI:FN <=_ready ; dark tile options and soft text checks
func _style_controls() -> void:
	var options: Array[OptionButton] = [_line_form_option, _line_pattern_option, _line_color_option, _replace_option]
	for option in options:
		_style_option(option)
	var checks: Array[CheckBox] = [_replace_check, _replace_keep_check, _auto_junction_check]
	for check in checks:
		_style_check(check)


# @AI:FN <=_style_controls ; tile skin with small text and no focus ring
func _style_option(option: OptionButton) -> void:
	HudChromeStyle.style_tile(option, HudChromeStyle.RADIUS_SMALL, 10.0, 5.0)
	option.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_SMALL)
	option.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	option.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	option.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_TEXT)
	option.add_theme_color_override(&"font_hover_pressed_color", HudChromeStyle.COLOR_TEXT)
	option.add_theme_color_override(&"font_focus_color", HudChromeStyle.COLOR_TEXT_SOFT)


# @AI:FN <=_style_controls ; checkbox text matches the option tint, orange when checked
func _style_check(check: CheckBox) -> void:
	check.focus_mode = Control.FOCUS_NONE
	check.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	check.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_SMALL)
	check.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	check.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	check.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_ACCENT)
	check.add_theme_color_override(&"font_hover_pressed_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	check.add_theme_color_override(&"font_focus_color", HudChromeStyle.COLOR_TEXT_SOFT)


# @AI:FN <=_ready ; line style dropdowns, curve slider and its double click reset
func _wire_line_options() -> void:
	HudStyle.fill_marking_form_option(_line_form_option)
	_line_form_option.select(RoadEdge.MarkingForm.SOLID)
	_line_form_option.item_selected.connect(_on_line_form_selected)
	HudStyle.fill_marking_pattern_option(_line_pattern_option)
	_line_pattern_option.select(RoadEdge.MarkingPattern.AUTO)
	_line_pattern_option.item_selected.connect(_on_line_pattern_selected)
	HudStyle.fill_marking_color_option(_line_color_option)
	_line_color_option.select(RoadEdge.MarkingColor.AUTO)
	_line_color_option.item_selected.connect(_on_line_color_selected)
	_line_curve_slider.min_value = HudStyle.LINE_CURVE_MIN
	_line_curve_slider.max_value = HudStyle.LINE_CURVE_MAX
	_line_curve_slider.step = HudStyle.LINE_CURVE_STEP
	_line_curve_slider.value = HudStyle.LINE_CURVE_DEFAULT
	_line_curve_value.text = "%d %%" % int(HudStyle.LINE_CURVE_DEFAULT)
	HudStyle.bind_slider_reset(_line_curve_slider, HudStyle.LINE_CURVE_DEFAULT)
	_line_curve_slider.value_changed.connect(_on_line_curve_slider)


# @AI:FN <=_ready ; replace sub-mode rows
func _wire_replace() -> void:
	_replace_check.toggled.connect(_on_replace_toggled)
	_replace_option.item_selected.connect(_on_replace_preset_selected)
	_replace_keep_check.toggled.connect(_on_replace_keep_width_toggled)


# @AI:FN <=_ready ; auto junction switch
func _wire_build() -> void:
	_auto_junction_check.toggled.connect(_on_auto_junction_toggled)


# @AI:FN <=_ready ; emit side of the buses plus the data layer mirrors
func _connect_buses() -> void:
	HudSessionBus.tool_state_changed.connect(_on_tool_state_changed)
	HudMarkingBus.line_curve_state_changed.connect(_on_line_curve_state_changed)
	HudBuildBus.replace_mode_state_changed.connect(_on_replace_mode_state_changed)
	HudBuildBus.road_presets_changed.connect(_on_road_presets_changed)
	HudJunctionBus.auto_junction_state_changed.connect(_on_auto_junction_state_changed)


# @AI:BLOCK tags=options.visibility,tool
# @AI:FN <=HudSessionBus.tool_state_changed ; only line and build tools own an options panel
func _on_tool_state_changed(tool: int) -> void:
	var is_line := tool == RoadHUD.Tool.LINE
	var is_build := tool == RoadHUD.Tool.BUILD
	_close_popups()
	visible = is_line or is_build
	_line_section.visible = is_line
	_build_section.visible = is_build


# @AI:FN <=_on_tool_state_changed ; a dropdown popup is a Window and would outlive the hidden panel
func _close_popups() -> void:
	for option: OptionButton in [_line_form_option, _line_pattern_option, _line_color_option, _replace_option]:
		var popup := option.get_popup()
		if popup != null and popup.visible:
			popup.hide()


# @AI:BLOCK tags=line.options
# @AI:FN <=line form OptionButton ; index == RoadEdge.MarkingForm
func _on_line_form_selected(index: int) -> void:
	if _is_syncing:
		return
	HudMarkingBus.line_form_changed.emit(index)


# @AI:FN <=line pattern OptionButton ; index == RoadEdge.MarkingPattern
func _on_line_pattern_selected(index: int) -> void:
	if _is_syncing:
		return
	HudMarkingBus.line_pattern_changed.emit(index)


# @AI:FN <=line colour OptionButton ; index == RoadEdge.MarkingColor
func _on_line_color_selected(index: int) -> void:
	if _is_syncing:
		return
	HudMarkingBus.line_color_changed.emit(index)


# @AI:FN <=line curve slider ; percent of the chord used by the bezier handles
func _on_line_curve_slider(value: float) -> void:
	_line_curve_value.text = "%d %%" % int(value)
	if _is_syncing:
		return
	HudMarkingBus.line_curve_changed.emit(value)


# @AI:FN <=HudMarkingBus.line_curve_state_changed ; mirror the percent without an echo
func _on_line_curve_state_changed(percent: float) -> void:
	var clamped := clampf(percent, HudStyle.LINE_CURVE_MIN, HudStyle.LINE_CURVE_MAX)
	_is_syncing = true
	_line_curve_slider.value = clamped
	_is_syncing = false
	_line_curve_value.text = "%d %%" % int(clamped)


# @AI:BLOCK tags=replace
# @AI:FN <=replace check ; arms the click/box replacement flow
func _on_replace_toggled(on: bool) -> void:
	if _is_syncing:
		return
	HudBuildBus.replace_mode_toggled.emit(on)


# @AI:FN <=replace dropdown ; index -> stable preset id
func _on_replace_preset_selected(index: int) -> void:
	if _is_syncing or index < 0 or index >= _replace_ids.size():
		return
	HudBuildBus.replace_preset_selected.emit(_replace_ids[index])


# @AI:FN <=keep width check ; width stays, only lanes and markings change
func _on_replace_keep_width_toggled(on: bool) -> void:
	if _is_syncing:
		return
	HudBuildBus.replace_keep_width_toggled.emit(on)


# @AI:FN <=HudBuildBus.replace_mode_state_changed ; mirror the check without an echo
func _on_replace_mode_state_changed(on: bool) -> void:
	_is_syncing = true
	_replace_check.set_pressed_no_signal(on)
	_is_syncing = false


# @AI:FN <=HudBuildBus.road_presets_changed ; replace dropdown mirrors the live preset rows
func _on_road_presets_changed(presets: Array) -> void:
	_replace_option.clear()
	_replace_ids.clear()
	for preset in presets:
		_replace_option.add_item(preset.name)
		_replace_ids.append(preset.id)


# @AI:BLOCK tags=auto.junction
# @AI:FN <=auto junction checkbox ; gated emit, the data layer owns the flag
func _on_auto_junction_toggled(on: bool) -> void:
	if _is_syncing:
		return
	HudJunctionBus.auto_junction_toggled.emit(on)


# @AI:FN <=HudJunctionBus.auto_junction_state_changed ; mirror the flag without an echo
func _on_auto_junction_state_changed(on: bool) -> void:
	_is_syncing = true
	_auto_junction_check.set_pressed_no_signal(on)
	_is_syncing = false
