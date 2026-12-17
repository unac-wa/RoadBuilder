class_name HudStyle
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_style|deps=ui_factory.gd,drag_number.gd,collapse_arrow.gd,marking_catalog.gd,road_graph.gd,lane.gd|callers=all hud blocks|risk=2
#@ai:tags=hud,style,theme,palette,metric,builder,section,number.field,option
# @AI:INVARIANT one palette and one metric table for every block: no block declares its own
# @AI:INVARIANT builders only create widgets, they never read or write data layer state
# @AI:WHY static: blocks extend Control, a shared static helper keeps them free of a class chain

# @AI:VAR panel chrome: size, spacing, ZBrush black/orange palette
const STACK_OFFSET := Vector2(18.0, 18.0)
const PANEL_COLUMN_GAP := 12.0
const DRAG_KEEP_VISIBLE := Vector2(80.0, 40.0)
const PANEL_WIDTH := 460.0
const CARD_SEPARATION := 10
const CARD_MARGIN := 12
const CARD_RADIUS := 6
const CARD_BORDER_WIDTH := 1
const CARD_CLICK_SLOP := 4.0
const COLOR_CARD_BG := Color(0.09, 0.09, 0.098, 0.95)
const COLOR_CARD_BORDER := Color(0.28, 0.28, 0.3, 0.9)
const COLOR_CARD_SHADOW := Color(0.0, 0.0, 0.0, 0.5)
const COLOR_TITLE := Color(0.95, 0.95, 0.95)
const COLOR_SUBTITLE := Color(0.95, 0.55, 0.18)
const COLOR_BODY := UITheme.COLOR_TEXT
const COLOR_MUTED := UITheme.COLOR_TEXT_DIM
const COLOR_VALUE := Color(1.0, 0.64, 0.25)
const COLOR_ROW_LABEL := Color(0.88, 0.88, 0.9)
const COLOR_TOTAL := Color(0.74, 0.74, 0.76)
const COLOR_TOTAL_WARN := Color(1.0, 0.38, 0.3)
const COLOR_HINT := UITheme.COLOR_TEXT_DIM
const COLOR_ROW_ACTIVE := Color(1.0, 0.6, 0.2)
const COLOR_ROW_ACTIVE_TINT := Color(1.0, 0.85, 0.72)
const COLOR_ACCENT := UITheme.COLOR_ACCENT
const COLOR_ACCENT_HOVER := UITheme.COLOR_ACCENT_HOVER
const COLOR_LOCK := Color(0.52, 0.52, 0.55, 1.0)
const COLOR_LOCK_ACTIVE := Color(0.626, 0.626, 0.654, 1.0)

# @AI:VAR font sizes: tuned for the 1920x1080 design space
const FONT_TITLE_SMALL := 18
const FONT_SUBTITLE := 14
const FONT_SECTION := 14
const FONT_ROW := 16
const FONT_VALUE := 15
const FONT_SMALL := 13
const FONT_BUTTON := 14

# @AI:VAR widget metrics
const CONTROL_HEIGHT := 38.0
const CLEAR_BUTTON_HEIGHT := 34.0
const CURVE_RESET_HEIGHT := 32.0
const SLIDER_HEIGHT := 20.0
const NUMBER_FIELD_WIDTH := 108.0
const SIDEWALK_FIELD_WIDTH := 88.0
const LANE_SCROLL_HEIGHT := 140.0
const LANE_BUTTON_HEIGHT := 32.0
const LANE_ROW_SEPARATION := 8
const LANE_FIELD_SEPARATION := 5
const LANE_BUTTON_SEPARATION := 6
const LANE_DIRECTION_WIDTH := 74.0
const LANE_WIDTH_FIELD_WIDTH := 80.0
const LANE_SPEED_WIDTH := 56.0
const LANE_SPEED_MODE_WIDTH := 22.0
const LANE_ARROW_WIDTH := 108.0
const LANE_ARROW_SIZE_WIDTH := 72.0
const LANE_ROW_ARROW_WIDTH := 100.0
const LANE_KIND_WIDTH := 102.0
const LANE_DELETE_WIDTH := 26.0
const ARM_CHECK_WIDTH := 26.0
const ARM_SPIN_WIDTH := 84.0

# @AI:VAR slider ranges: road defaults land at 14 / 3 / 3 / 20
const WIDTH_MIN := 6.0
const WIDTH_MAX := 30.0
const WIDTH_STEP := 0.25
const SIDEWALK_MIN := 0.0
const SIDEWALK_MAX := 8.0
const SIDEWALK_STEP := 0.25
const STOP_SOLID_MIN := 0.0
const STOP_SOLID_MAX := 60.0
const STOP_SOLID_STEP := 0.25
const HEIGHT_MIN := RoadGraph.HEIGHT_MIN
const HEIGHT_MAX := RoadGraph.HEIGHT_MAX
const HEIGHT_STEP := 0.25
const RAMP_MIN := 0.0
const RAMP_MAX := 120.0
const RAMP_STEP := 1.0
const LANE_WIDTH_MIN := 2.0
const LANE_WIDTH_MAX := 5.0
const LANE_WIDTH_STEP := 0.25
const LANE_MEDIAN_WIDTH_MIN := Lane.MEDIAN_WIDTH_MIN
const LANE_MEDIAN_WIDTH_MAX := Lane.MEDIAN_WIDTH_MAX
const INSERT_POS_LABELS: PackedStringArray = ["头部", "上方", "下方", "尾部"]
const LANE_OFFSET_MIN := -4.0
const LANE_OFFSET_MAX := 4.0
const LANE_OFFSET_STEP := 0.25
const ARM_LATERAL_LIMIT := 7.0
const ARM_SLIDE_LIMIT := 12.0
const ARM_SPIN_STEP := 0.5
const LINE_CURVE_MIN := 0.0
const LINE_CURVE_MAX := 100.0
const LINE_CURVE_STEP := 5.0
const LINE_CURVE_DEFAULT := 50.0
const POPUP_WIDTH := 176.0
const POPUP_MARGIN := 7
const POPUP_ROW_HEIGHT := 30.0
const POPUP_SLIDER_HEIGHT := 14.0
const POPUP_SEPARATION := 6
const TOTAL_WARN_MARGIN := 0.01

# @AI:VAR responsive layout: HUD lives in a fixed 1920x1080 design space
const HUD_REF_SIZE := Vector2(1920.0, 1080.0)
const HUD_BASE_RESOLUTION := Vector2(2560.0, 1440.0)
const HUD_SCALE_MIN := 0.5
const HUD_SCALE_MAX := 3.0
const UI_SCALE_OPTIONS: Array[float] = [50.0, 75.0, 90.0, 100.0, 110.0, 125.0, 150.0, 200.0]
const UI_SCALE_PERCENT_DEFAULT := 100.0
const LAYOUT_DISPLAY_SECTION := "display"
const HUD_TOP_INSET := 62.0
const HIDE_BUTTON_SIZE := Vector2(76.0, 30.0)
const HIDE_STRIP_SIZE := Vector2(30.0, 108.0)
const HIDE_STRIP_POSITION := Vector2(0.0, 220.0)
const PRESET_BUTTON_WIDTH := 64.0
const EYEDROPPER_SIZE := 48.0
const EYEDROPPER_MARGIN := 24.0

# @AI:VAR status pill and perf readout
const STATUS_TEXT_WIDTH := 360.0
const STATUS_RESERVE := 24.0
const STATUS_FLASH_TIME := 0.4
const PERF_READOUT_WIDTH := 150.0

# @AI:VAR build bar
const BUILD_BAR_BOTTOM := 58.0

# @AI:VAR layout persistence and card ids
const LAYOUT_PATH := "user://ui_layout.cfg"
const CARD_MAIN := "main"
const CARD_ROAD := "road"
const CARD_TOP := "session"
const CARD_BUILD := "build"

# @AI:VAR inspector tab bar
const TAB_HEIGHT := 30.0
const TAB_SEPARATION := 4

# @AI:VAR marking option labels: index == RoadEdge.MarkingForm
const MARKING_FORM_LABELS: PackedStringArray = MarkingCatalog.FORM_LABELS
const MARKING_FORM_HINTS: PackedStringArray = [
	"按车道方向自动选择线型\n对向分界 4-6线,同向分界 2-4线",
	"不绘制该标线",
	"实线,线宽 15 cm",
	"虚线:线段 4 m,间隔 6 m\n可跨越对向车道/潮汐车道",
	"虚线:线段 6 m,间隔 9 m\n可跨越同向车道",
	"虚线:线段 3 m,间隔 9 m\n可跨越同向车道",
	"虚线:线段 2 m,间隔 4 m\n可跨越同向车道",
	"虚线:线段 0.6 m,间隔 0.3 m\n路侧开口,允许进出",
	"虚线:线段 0.5 m,间隔 0.5 m\n左弯待转区",
	"虚线:线段 1 m,间隔 1 m\n换道线",
	"虚线:线段 2 m,间隔 2 m\n路口导向线",
]
const MARKING_PATTERN_LABELS: PackedStringArray = ["自动", "单线", "双线", "虚实线"]
const MARKING_PATTERN_HINTS: PackedStringArray = [
	"自动:单线",
	"单线:一条线",
	"双线:两条平行线,净距 15 cm\n如双实线/双虚线",
	"虚实线:一条实线 + 一条虚线",
]
const MARKING_COLOR_LABELS: PackedStringArray = ["自动", "白色", "黄色", "橙红"]
const MARKING_FORM_SHORT: PackedStringArray = ["自动", "无", "实线", "4-6", "6-9", "3-9", "2-4", ".6-.3", ".5-.5", "1-1", "2-2"]
const MARKING_PATTERN_SHORT: PackedStringArray = ["自动", "单线", "双线", "虚实"]
const MARKING_COLOR_SHORT: PackedStringArray = ["自动", "白", "黄", "橙红"]
const MARKING_COLOR_WIDTH := 70.0
const MARKING_PATTERN_WIDTH := 70.0
const CROSSWALK_COLOR_WIDTH := 62.0
const MARKING_FORM_MIN_WIDTH := 150.0
const MARKING_SCROLL_HEIGHT := 168.0
const MARKING_REMOVE_WIDTH := 30.0

# @AI:VAR props card option labels: item index == PropSideSettings.Species
const PROP_SPECIES_LABELS: PackedStringArray = ["无", "阔叶树", "针叶树", "灌木"]
const PROP_SPECIES_WIDTH := 120.0

# @AI:VAR OptionButton order: 0 forward, 1 reverse; lane kind order == Lane.Kind
const LANE_DIRECTION_FORWARD := 0
const LANE_DIRECTION_REVERSE := 1


# @AI:BLOCK tags=builder,section
# @AI:FN <=blocks ; accent bar + title row shared by every section
static func section_header(title: String) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 6)
	row.add_child(HudUiFactory.accent_bar(12.0, COLOR_ACCENT))
	row.add_child(HudUiFactory.label(title, FONT_SECTION, COLOR_SUBTITLE))
	return row


# @AI:FN <=section_header ; adds the header row to a card body
static func section(parent: Control, title: String) -> void:
	parent.add_child(section_header(title))


# @AI:FN <=blocks ; header toggles its own body, expanded by default
static func collapsible_section(parent: Control, title: String, extra: Label = null, expanded := true) -> VBoxContainer:
	var header := section_header(title)
	for child in header.get_children():
		(child as Control).mouse_filter = Control.MOUSE_FILTER_IGNORE
	if extra != null:
		extra.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		extra.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		extra.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		extra.mouse_filter = Control.MOUSE_FILTER_IGNORE
		header.add_child(extra)
	else:
		var spacer := Control.new()
		spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		header.add_child(spacer)
	var arrow := CollapseArrow.new()
	arrow.tint = COLOR_MUTED
	header.add_child(arrow)
	header.mouse_filter = Control.MOUSE_FILTER_STOP
	header.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	parent.add_child(header)
	var body := VBoxContainer.new()
	body.add_theme_constant_override(&"separation", LANE_ROW_SEPARATION)
	body.visible = expanded
	parent.add_child(body)
	arrow.set_expanded(expanded)
	body.set_meta("fold_arrow", arrow)
	header.gui_input.connect(_toggle_collapsible.bind(body, arrow))
	return body


# @AI:FN <=collapsible header gui_input ; left press folds or unfolds the body
static func _toggle_collapsible(event: InputEvent, body: VBoxContainer, arrow: CollapseArrow) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index == MOUSE_BUTTON_LEFT and button.pressed:
		body.visible = not body.visible
		arrow.set_expanded(body.visible)


# @AI:FN <=surface page ; adopt a section header + body pair built by the .tscn
static func adopt_collapsible(header: HBoxContainer, body: VBoxContainer, arrow: CollapseArrow, expanded := true) -> VBoxContainer:
	body.set_meta("fold_arrow", arrow)
	header.gui_input.connect(_toggle_collapsible.bind(body, arrow))
	body.visible = expanded
	arrow.set_expanded(expanded)
	return body


# @AI:FN <=marking popup ; card skin recipe, mirrors the StyleBoxFlat inside both card scenes
static func card_style() -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = COLOR_CARD_BG
	style.border_color = COLOR_CARD_BORDER
	style.set_border_width_all(CARD_BORDER_WIDTH)
	style.set_corner_radius_all(CARD_RADIUS)
	style.set_content_margin_all(CARD_MARGIN)
	style.shadow_color = COLOR_CARD_SHADOW
	style.shadow_size = 12
	style.shadow_offset = Vector2(0.0, 4.0)
	return style


# @AI:BLOCK tags=builder,number.field,option
# @AI:FN <=number_row, blocks ; configured drag-number field, no parent row
static func make_number_field(min_v: float, max_v: float, step_v: float, value: float, decimals: int, show_plus := false, clamp_range := true) -> DragNumber:
	return bind_number_field(DragNumber.new(), min_v, max_v, step_v, value, decimals, show_plus, clamp_range)


# @AI:FN <=make_number_field, scene fields ; same config on a field that already exists
static func bind_number_field(field: DragNumber, min_v: float, max_v: float, step_v: float, value: float, decimals: int, show_plus := false, clamp_range := true) -> DragNumber:
	field.min_value = min_v
	field.max_value = max_v
	field.step = step_v
	field.decimals = decimals
	field.show_plus = show_plus
	field.clamp_enabled = clamp_range
	field.custom_minimum_size = Vector2(NUMBER_FIELD_WIDTH, CONTROL_HEIGHT - 8.0)
	field.tooltip_text = "直接输入数值\n按住左键左右拖动可调整"
	field.set_value(value)
	return field


# @AI:FN <=blocks ; label + drag-number field + unit, replaces the old slider row
static func number_row(parent: Control, title: String, min_v: float, max_v: float, step_v: float, value: float, decimals: int, show_plus := false, clamp_range := true) -> DragNumber:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", CARD_SEPARATION)
	parent.add_child(row)
	var title_label := HudUiFactory.label(title, FONT_ROW, COLOR_ROW_LABEL)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(title_label)
	var field := make_number_field(min_v, max_v, step_v, value, decimals, show_plus, clamp_range)
	row.add_child(field)
	var unit := HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED)
	unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(unit)
	return field


# @AI:FN <=line curve sliders ; double click on a slider track restores its default value
static func bind_slider_reset(slider: HSlider, default_value: float) -> void:
	slider.gui_input.connect(_on_slider_gui_input.bind(slider, default_value))


# @AI:FN <=slider gui_input ; reset is silent beyond value_changed, callers already react
static func _on_slider_gui_input(event: InputEvent, slider: HSlider, default_value: float) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index == MOUSE_BUTTON_LEFT and button.pressed and button.double_click:
		slider.value = default_value
		slider.get_viewport().set_input_as_handled()


# @AI:FN option factories ; one source for labels + spec tooltips, index == MarkingForm
static func fill_marking_form_option(option: OptionButton) -> void:
	for form in RoadEdge.MARKING_FORM_COUNT:
		option.add_item(MARKING_FORM_LABELS[form])
		option.set_item_tooltip(form, MARKING_FORM_HINTS[form])


# @AI:FN option factories ; index == MarkingColor
static func fill_marking_color_option(option: OptionButton) -> void:
	for color in RoadEdge.MARKING_COLOR_COUNT:
		option.add_item(MARKING_COLOR_LABELS[color])


# @AI:FN option factories ; index == MarkingPattern, single/double/mixed over every form
static func fill_marking_pattern_option(option: OptionButton) -> void:
	for pattern in RoadEdge.MARKING_PATTERN_COUNT:
		option.add_item(MARKING_PATTERN_LABELS[pattern])
		option.set_item_tooltip(pattern, MARKING_PATTERN_HINTS[pattern])
