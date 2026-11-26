class_name RoadHUDBase
extends CanvasLayer

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part1_style|deps=lane.gd,road_edge.gd,junction_arm.gd,junction_arm_row.gd|next=hud_editor.gd|risk=2
#@ai:split=part1/3|next=hud_editor.gd
#@ai:tags=hud,theme,layout,widget,slider,arm.row,drag.panel,responsive,hide,lane.preset
# @AI:INVARIANT lane editor hidden unless an edge is selected (has_lane)
# @AI:INVARIANT _is_syncing guards echo loops: programmatic set_* never re-emits user signals
# @AI:INVARIANT cards float freely: drag a card background to move it, position persists
# @AI:HAZARD ui strings are Chinese by design; only comments are english

# @AI:VAR signal surface consumed one-to-one by main.gd:_connect_hud; keep names stable
signal tool_changed(tool: int)
signal width_changed(value: float)
signal sidewalk_left_changed(value: float)
signal sidewalk_right_changed(value: float)
signal stop_solid_changed(value: float)
signal junction_arm_offset_changed(edge_id: int, at_b: bool, lateral: float, slide: float)
signal junction_arm_selection_changed(edges: PackedInt32Array)
signal crosswalks_toggled(on: bool)
signal lights_toggled(on: bool)
signal auto_junction_toggled(on: bool)
signal clear_requested
signal curve_reset_requested
signal lane_selected(index: int)
signal lane_forward_changed(index: int, forward: bool)
signal lane_width_changed(index: int, width: float)
signal lane_kind_changed(index: int, kind: int)
signal lane_add_requested
signal lane_remove_requested
signal lane_offset_changed(value: float)
signal lane_preset_apply_requested(preset: LanePreset)
signal marking_form_changed(slot: int, form: int)
signal marking_pattern_changed(slot: int, pattern: int)
signal marking_color_changed(slot: int, color: int)
signal lane_hovered(index: int)
signal marking_hovered(slot: int)
signal line_form_changed(form: int)
signal line_pattern_changed(pattern: int)
signal line_color_changed(color: int)
signal line_curve_changed(percent: float)
signal marking_popup_form_changed(form: int)
signal marking_popup_pattern_changed(pattern: int)
signal marking_popup_color_changed(color: int)
signal marking_popup_curve_changed(percent: float)
signal marking_popup_delete_requested
signal junction_marking_form_changed(key: String, form: int)
signal junction_marking_pattern_changed(key: String, pattern: int)
signal junction_marking_color_changed(key: String, color: int)
signal junction_marking_hovered(key: String)
signal junction_marking_remove_requested(key: String)

# @AI:VAR shared tool ids; main.gd compares against RoadHUD.Tool
enum Tool {
	BUILD,
	SELECT,
	DELETE,
	SPLIT,
	CROSS,
	LINE,
	MERGE,
}

# @AI:VAR card visibility modes; main.gd passes RoadHUD.SelectionMode
enum SelectionMode {
	NONE,
	ROAD,
	JUNCTION,
}

# @AI:VAR panel chrome: size, spacing, palette
const STACK_OFFSET := Vector2(18.0, 18.0)
const PANEL_COLUMN_GAP := 10.0
const DRAG_KEEP_VISIBLE := Vector2(80.0, 40.0)
const PANEL_WIDTH := 448.0
const CARD_SEPARATION := 8
const CARD_MARGIN := 16
const CARD_RADIUS := 14
const CARD_BORDER_WIDTH := 1
const COLOR_CARD_BG := Color(0.055, 0.07, 0.09, 0.94)
const COLOR_CARD_BORDER := Color(0.35, 0.62, 0.75, 0.3)
const COLOR_TITLE := Color(0.9, 0.95, 0.98)
const COLOR_SUBTITLE := Color(0.5, 0.68, 0.78)
const COLOR_BODY := Color(0.66, 0.79, 0.86)
const COLOR_MUTED := Color(0.55, 0.62, 0.68)
const COLOR_VALUE := Color(0.95, 0.79, 0.4)
const COLOR_ROW_LABEL := Color(0.78, 0.86, 0.9)
const COLOR_TOTAL := Color(0.76, 0.83, 0.88)
const COLOR_TOTAL_WARN := Color(1.0, 0.46, 0.36)
const COLOR_HINT := Color(0.46, 0.58, 0.66)
const COLOR_ROW_ACTIVE := Color(0.55, 0.95, 1.0)
const COLOR_ROW_ACTIVE_TINT := Color(0.72, 1.0, 1.0)

# @AI:VAR font sizes
const FONT_TITLE := 22
const FONT_SUBTITLE := 12
const FONT_SECTION := 12
const FONT_ROW := 14
const FONT_VALUE := 13
const FONT_SMALL := 11
const FONT_BUTTON := 12

# @AI:VAR widget metrics
const CONTROL_HEIGHT := 34.0
const INFO_MIN_HEIGHT := 40.0
const CLEAR_BUTTON_HEIGHT := 30.0
const CURVE_RESET_HEIGHT := 28.0
const SLIDER_HEIGHT := 18.0
const LANE_SCROLL_HEIGHT := 126.0
const LANE_BUTTON_HEIGHT := 28.0
const LANE_ROW_SEPARATION := 6
const LANE_BUTTON_SEPARATION := 4
const LANE_DIRECTION_WIDTH := 88.0
const LANE_KIND_WIDTH := 132.0
const ARM_CHECK_WIDTH := 24.0
const ARM_SPIN_WIDTH := 76.0

# @AI:VAR slider ranges: road defaults land at 14 / 3 / 3 / 20
const WIDTH_MIN := 6.0
const WIDTH_MAX := 30.0
const WIDTH_STEP := 0.5
const SIDEWALK_MIN := 0.0
const SIDEWALK_MAX := 8.0
const SIDEWALK_STEP := 0.25
const STOP_SOLID_MIN := 0.0
const STOP_SOLID_MAX := 60.0
const STOP_SOLID_STEP := 1.0
const LANE_WIDTH_MIN := 2.0
const LANE_WIDTH_MAX := 5.0
const LANE_WIDTH_STEP := 0.25
const LANE_OFFSET_MIN := -4.0
const LANE_OFFSET_MAX := 4.0
const LANE_OFFSET_STEP := 0.1
const ARM_LATERAL_LIMIT := 7.0
const ARM_SLIDE_LIMIT := 12.0
const ARM_SPIN_STEP := 0.5
const LINE_CURVE_MIN := 0.0
const LINE_CURVE_MAX := 150.0
const LINE_CURVE_STEP := 5.0
const LINE_CURVE_DEFAULT := 50.0
const POPUP_WIDTH := 240.0
const POPUP_MOUSE_INSET := Vector2(16.0, 12.0)
const TOTAL_WARN_MARGIN := 0.01

# @AI:VAR responsive layout: uniform scale around the 1080p reference, clamped
const HUD_REF_SIZE := Vector2(1920.0, 1080.0)
const HUD_SCALE_MIN := 0.75
const HUD_SCALE_MAX := 1.25
# @AI:VAR top inset keeps the always-visible hide toggle above the first card
const HUD_TOP_INSET := 36.0
const HIDE_BUTTON_SIZE := Vector2(64.0, 26.0)
const HIDE_STRIP_SIZE := Vector2(26.0, 96.0)
const HIDE_STRIP_POSITION := Vector2(0.0, 220.0)
const PRESET_BUTTON_WIDTH := 58.0

# @AI:VAR option labels: index == RoadEdge.MarkingForm; dashed forms carry their GB scenario
const MARKING_FORM_LABELS: Array[String] = ["自动", "无", "实线", "4-6线(对向可变)", "6-9线(同向可跨)", "3-9线(同向可跨)", "2-4线(同向可跨)", ".6-.3线(路侧开口)", ".5-.5线(待转区)", "1-1线(换道)", "2-2线(导向)"]
const MARKING_FORM_HINTS: Array[String] = [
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
# @AI:VAR strand pattern: combined with every form, so doubles reuse all dash specs
const MARKING_PATTERN_LABELS: Array[String] = ["自动", "单线", "双线", "虚实线"]
const MARKING_PATTERN_HINTS: Array[String] = [
	"自动:单线",
	"单线:一条线",
	"双线:两条平行线,净距 15 cm\n如双实线/双虚线",
	"虚实线:一条实线 + 一条虚线",
]
const MARKING_COLOR_LABELS: Array[String] = ["自动", "白色", "黄色", "橙红"]
const MARKING_COLOR_WIDTH := 68.0
const MARKING_PATTERN_WIDTH := 72.0
const MARKING_FORM_MIN_WIDTH := 148.0
const MARKING_SCROLL_HEIGHT := 148.0
const MARKING_LABEL_WIDTH := 92.0
const MARKING_REMOVE_WIDTH := 26.0

# @AI:VAR OptionButton order: 0 forward, 1 reverse; lane kind order == Lane.Kind
const LANE_DIRECTION_FORWARD := 0
const LANE_DIRECTION_REVERSE := 1

# @AI:VAR re-entry guard for programmatic widget writes (see INVARIANT)
var _is_syncing := false

# @AI:VAR active card drag; null when no card is being moved
var _drag_panel: Control

# @AI:VAR responsive shell: uniform scale, scrollable cards, collapsed strip
var _hud_scale := 1.0
var _hud_hidden := false
var _hide_button: Button
var _stack: Control
var _scrolls: Array[ScrollContainer] = []
var _last_content_size := Vector2.ZERO

# @AI:VAR lane preset editor: storage lives in LanePreset, the HUD keeps the list
var _presets: Array[LanePreset] = []
var _preset_name: LineEdit
var _preset_option: OptionButton
var _preset_save: Button
var _preset_apply: Button
var _preset_delete: Button

# @AI:VAR toolbar widgets
var _build_button: Button
var _select_button: Button
var _delete_button: Button
var _split_button: Button
var _cross_button: Button
var _line_button: Button
var _merge_button: Button

# @AI:VAR last hovered lane/marking slot: -1 / 0 mean "nothing hovered"
var _hover_lane := -1
var _hover_marking := 0

# @AI:VAR build card options: auto junction gates every split made while drawing
var _auto_junction_check: CheckBox

# @AI:VAR line tool options: painted link form + pattern + curve bulge percent
var _line_form_option: OptionButton
var _line_pattern_row: HBoxContainer
var _line_pattern_option: OptionButton
var _line_color_row: HBoxContainer
var _line_color_option: OptionButton
var _line_curve_box: VBoxContainer
var _line_curve_slider: HSlider
var _line_curve_value: Label

# @AI:VAR paint quick editor: floats beside the cursor after a paint click
var _popup: PanelContainer
var _popup_title: Label
var _popup_form: OptionButton
var _popup_pattern: OptionButton
var _popup_color: OptionButton
var _popup_curve: HSlider
var _popup_curve_value: Label
var _popup_delete: Button

# @AI:VAR road param widgets: slider + value label pairs
var _width_slider: HSlider
var _width_value: Label
var _sidewalk_left_slider: HSlider
var _sidewalk_left_value: Label
var _sidewalk_right_slider: HSlider
var _sidewalk_right_value: Label
var _stop_solid_slider: HSlider
var _stop_solid_value: Label
var _lane_offset_slider: HSlider
var _lane_offset_value: Label

# @AI:VAR junction/road cards: one visible at a time, driven by set_selection_mode
var _road_panel: PanelContainer
var _junction_panel: PanelContainer
var _junction_arms_box: VBoxContainer
var _junction_hint: Label
var _curve_reset: Button
var _crosswalk_check: CheckBox
var _lights_check: CheckBox
var _info: Label

# @AI:VAR arm rows mirror the selected junction; checked edge ids drive 3D gizmos
var _arm_rows: Dictionary[int, JunctionArmRow] = {}
var _arm_edges: PackedInt32Array = []
var _arm_checked: PackedInt32Array = []

# @AI:VAR lane mirror of the selected edge; owned copy so UI edits are local until emitted
var _lanes: Array[Lane] = []
var _selected_lane := -1
var _road_width := RoadEdge.DEFAULT_WIDTH
var _lane_buttons_box: VBoxContainer
var _lane_buttons: Array[Button] = []
var _lane_scroll: ScrollContainer
var _lane_props: VBoxContainer
var _lane_hint: Label
var _lane_total: Label
var _lane_dir: OptionButton
var _lane_width: SpinBox
var _lane_kind: OptionButton
var _lane_add: Button
var _lane_remove: Button

# @AI:VAR marking editor: slots depend on lane count, rows rebuilt when it changes
var _marking_box: VBoxContainer
var _marking_rows: Dictionary[int, OptionButton] = {}
var _marking_pattern_rows: Dictionary[int, OptionButton] = {}
var _marking_color_rows: Dictionary[int, OptionButton] = {}
# @AI:VAR grow-only row pool: slot -> container, hidden instead of freed on shape changes
var _marking_row_pool: Dictionary[int, HBoxContainer] = {}
var _marking_forms: Dictionary[int, int] = {}
var _marking_patterns: Dictionary[int, int] = {}
var _marking_colors: Dictionary[int, int] = {}
var _marking_lane_count := 0
var _marking_crosswalk_a := false
var _marking_crosswalk_b := false

# @AI:VAR line tool style, AUTO colour = white, yields to the yellow anchor tint
var _line_color := RoadEdge.MarkingColor.AUTO
var _line_pattern := RoadEdge.MarkingPattern.AUTO

# @AI:VAR junction marking editor: one row per connected-edge slot, key = "edge:slot"
var _junction_marking_box: VBoxContainer
var _junction_marking_rows: Dictionary[String, OptionButton] = {}
var _junction_marking_pattern_rows: Dictionary[String, OptionButton] = {}
var _junction_marking_color_rows: Dictionary[String, OptionButton] = {}
var _junction_marking_keys: Array[String] = []
var _hover_junction_marking := ""


# @AI:FN <=_ready ; title + value head over slider; returns both widgets
class SliderRow extends RefCounted:
	var slider: HSlider
	var value_label: Label

	func _init(p_slider: HSlider, p_value_label: Label) -> void:
		slider = p_slider
		value_label = p_value_label



# @AI:BLOCK tags=widget,factory
# @AI:FN widget factory: labels never eat mouse so clicks pass to 3D viewport
func _label(text: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


# @AI:FN option factories ; one source for labels + spec tooltips, index == MarkingForm
func _fill_marking_form_option(option: OptionButton) -> void:
	for form in RoadEdge.MARKING_FORM_COUNT:
		option.add_item(MARKING_FORM_LABELS[form])
		option.set_item_tooltip(form, MARKING_FORM_HINTS[form])


# @AI:FN option factories ; index == MarkingColor
func _fill_marking_color_option(option: OptionButton) -> void:
	for color in RoadEdge.MARKING_COLOR_COUNT:
		option.add_item(MARKING_COLOR_LABELS[color])


# @AI:FN option factories ; index == MarkingPattern, single/double/mixed over every form
func _fill_marking_pattern_option(option: OptionButton) -> void:
	for pattern in RoadEdge.MARKING_PATTERN_COUNT:
		option.add_item(MARKING_PATTERN_LABELS[pattern])
		option.set_item_tooltip(pattern, MARKING_PATTERN_HINTS[pattern])


# @AI:FN factory for the tool buttons; toggle+grow so they split width evenly
func _tool_button(parent: HBoxContainer, text: String, group: ButtonGroup) -> Button:
	var button := Button.new()
	button.text = text
	button.toggle_mode = true
	button.button_group = group
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.custom_minimum_size = Vector2(0.0, CONTROL_HEIGHT)
	parent.add_child(button)
	return button


# @AI:FN <=_ready ; shared card chrome; returns the inner VBox
func _card(stack: Control, style: StyleBoxFlat) -> VBoxContainer:
	var panel := _card_panel(stack, style)
	return _card_box(panel)


# @AI:FN <=_card, hud.gd:_ready ; inner VBox sits inside the card ScrollContainer
func _card_box(panel: PanelContainer) -> VBoxContainer:
	var scroll := panel.get_child(0) as ScrollContainer
	return scroll.get_child(0) as VBoxContainer


# @AI:BLOCK tags=panel,card,drag
# @AI:FN <=_ready ; panel wrapper so callers can toggle card visibility
# @AI:WHY first card fills the left slot, later cards start in the right slot
# @AI:WHY wrapped in a ScrollContainer: a tall card scrolls instead of leaving the screen
func _card_panel(stack: Control, style: StyleBoxFlat) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.custom_minimum_size = Vector2(PANEL_WIDTH, 0.0)
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.add_theme_stylebox_override("panel", style)
	stack.add_child(panel)
	var column := stack.get_child_count() - 1
	var origin := STACK_OFFSET + Vector2(0.0, HUD_TOP_INSET)
	panel.position = origin if column == 0 else origin + Vector2(PANEL_WIDTH + PANEL_COLUMN_GAP, 0.0)
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scroll.follow_focus = true
	scroll.mouse_filter = Control.MOUSE_FILTER_PASS
	panel.add_child(scroll)
	_scrolls.append(scroll)
	var box := VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", CARD_SEPARATION)
	scroll.add_child(box)
	_make_draggable(panel)
	return panel


# @AI:FN <=_card_panel ; drag a card by its own background
# @AI:WHY children stop their own input: sliders, buttons and scroll never start a drag
func _make_draggable(panel: Control) -> void:
	panel.gui_input.connect(_on_panel_gui_input.bind(panel))


# @AI:FN <=panel gui_input ; relative motion moves the card, release clears the drag
# @AI:HAZARD PASS children forward their press: a stale drag made the card follow the mouse
func _on_panel_gui_input(event: InputEvent, panel: Control) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			var hovered := get_viewport().gui_get_hovered_control()
			# @AI:WHY interactive child owns the click: dragging from it would hijack dropdowns
			if hovered != null and hovered != panel and panel.is_ancestor_of(hovered) and _is_interactive(hovered):
				return
		_drag_panel = panel if button.pressed else null
		get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion and _drag_panel == panel:
		var motion := event as InputEventMouseMotion
		# @AI:WHY release may land outside the card (dropdown popup): lost button releases the drag
		if (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			_drag_panel = null
			return
		# @AI:WHY relative is already layer-local: the CanvasLayer transform scales input too
		panel.position += motion.relative
		_clamp_panel(panel)
		get_viewport().set_input_as_handled()


# @AI:FN <=_on_panel_gui_input ; widgets keep their clicks, every other area drags the card
func _is_interactive(control: Control) -> bool:
	return control is BaseButton or control is Range or control is LineEdit or control is TextEdit


# @AI:FN <=_on_panel_gui_input ; keep a grab strip on screen after a drag
func _clamp_panel(panel: Control) -> void:
	var view := _hud_view_size()
	var min_pos := DRAG_KEEP_VISIBLE - Vector2(PANEL_WIDTH, panel.size.y)
	var max_pos := view - DRAG_KEEP_VISIBLE
	panel.position = panel.position.clamp(min_pos, max_pos)


# @AI:FN <=_clamp_panel, _update_hud_scale ; visible canvas area in HUD units
func _hud_view_size() -> Vector2:
	var window := get_window()
	var size := Vector2(window.size) if window != null else HUD_REF_SIZE
	return size / maxf(_hud_scale, 0.01)


# @AI:BLOCK tags=responsive,scale,hide
# @AI:FN <=window size_changed, _ready ; uniform scale, clamped around the 1080p reference
func _update_hud_scale() -> void:
	var window := get_window()
	if window == null:
		return
	_hud_scale = clampf(
		minf(float(window.size.x) / HUD_REF_SIZE.x, float(window.size.y) / HUD_REF_SIZE.y),
		HUD_SCALE_MIN, HUD_SCALE_MAX)
	scale = Vector2(_hud_scale, _hud_scale)
	_update_card_scrolls()


# @AI:FN engine loop ; re-fit cards only when their content minimum actually changed
func _process(_delta: float) -> void:
	var total := Vector2.ZERO
	for scroll in _scrolls:
		var content := scroll.get_child(0) as Control
		if content != null:
			total += content.get_combined_minimum_size()
	if total == _last_content_size:
		return
	_last_content_size = total
	_update_card_scrolls()


# @AI:FN <=_update_hud_scale, _process ; card height = content, capped by the window
func _update_card_scrolls() -> void:
	var limit := maxf(_hud_view_size().y - STACK_OFFSET.y * 2.0 - HUD_TOP_INSET, 160.0)
	for scroll in _scrolls:
		var content := scroll.get_child(0) as Control
		if content == null:
			continue
		var height := content.get_combined_minimum_size().y
		scroll.custom_minimum_size.y = minf(height, limit)
		var panel := scroll.get_parent() as Control
		if panel != null:
			panel.size = panel.get_combined_minimum_size()


# @AI:FN <=_hide_button ; collapse every card into the edge strip and back
func _toggle_hud_hidden() -> void:
	_set_hud_hidden(not _hud_hidden)


# @AI:FN <=_toggle_hud_hidden ; hidden state keeps one slim restore button at the left edge
func _set_hud_hidden(hidden: bool) -> void:
	_hud_hidden = hidden
	if _stack != null:
		_stack.visible = not hidden
	if _popup != null:
		_popup.visible = false
	if _hide_button == null:
		return
	_hide_button.text = "显" if hidden else "隐藏"
	_hide_button.custom_minimum_size = HIDE_STRIP_SIZE if hidden else HIDE_BUTTON_SIZE
	_hide_button.size = HIDE_STRIP_SIZE if hidden else HIDE_BUTTON_SIZE
	_hide_button.position = HIDE_STRIP_POSITION if hidden else STACK_OFFSET
	_hide_button.modulate = Color(1.0, 1.0, 1.0, 0.55) if hidden else Color.WHITE


# @AI:FN <=_ready x4 ; title+value head over slider; returns both widgets
func _slider_row(parent: VBoxContainer, title: String, min_v: float, max_v: float, step_v: float, value: float) -> SliderRow:
	var head := HBoxContainer.new()
	parent.add_child(head)
	var title_label := _label(title, FONT_ROW, COLOR_ROW_LABEL)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	head.add_child(title_label)
	var value_label := _label("%.2f m" % value, FONT_VALUE, COLOR_VALUE)
	head.add_child(value_label)
	var slider := HSlider.new()
	slider.min_value = min_v
	slider.max_value = max_v
	slider.step = step_v
	slider.value = value
	slider.custom_minimum_size = Vector2(0.0, SLIDER_HEIGHT)
	parent.add_child(slider)
	return SliderRow.new(slider, value_label)


# @AI:FN <=_make_arm_row ; compact spinbox for arm lateral/slide edits
func _mini_spin(parent: HBoxContainer, min_v: float, max_v: float, value: float) -> SpinBox:
	var spin := SpinBox.new()
	spin.min_value = min_v
	spin.max_value = max_v
	spin.step = ARM_SPIN_STEP
	spin.value = value
	spin.suffix = "m"
	spin.custom_minimum_size = Vector2(ARM_SPIN_WIDTH, 0.0)
	parent.add_child(spin)
	return spin



# @AI:BLOCK tags=arm.row,slider
# @AI:FN <=set_junction_arms ; one row per incident edge: check + name + lateral/slide
func _make_arm_row(arm: JunctionArm) -> JunctionArmRow:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	_junction_arms_box.add_child(row)
	var check := CheckBox.new()
	check.custom_minimum_size = Vector2(ARM_CHECK_WIDTH, 0.0)
	check.button_pressed = _arm_checked.has(arm.edge_id)
	row.add_child(check)
	var title := _label(arm.label, FONT_SECTION, COLOR_ROW_LABEL)
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.clip_text = true
	row.add_child(title)
	row.add_child(_label("横", FONT_SMALL, COLOR_MUTED))
	var lateral := _mini_spin(row, -ARM_LATERAL_LIMIT, ARM_LATERAL_LIMIT, arm.lateral)
	row.add_child(_label("退", FONT_SMALL, COLOR_MUTED))
	var slide := _mini_spin(row, 0.0, ARM_SLIDE_LIMIT, arm.slide)
	check.toggled.connect(_on_arm_toggled.bind(arm.edge_id))
	lateral.value_changed.connect(_on_arm_spin.bind(arm.edge_id))
	slide.value_changed.connect(_on_arm_spin.bind(arm.edge_id))
	return JunctionArmRow.new(check, lateral, slide, arm.at_b)



# @AI:BLOCK tags=tool,toolbar
# @AI:FN <=_emit_tool, set_tool ; single writer of button/checkbox state
func _sync_tool_visuals(tool: int) -> void:
	_build_button.button_pressed = tool == Tool.BUILD
	_select_button.button_pressed = tool == Tool.SELECT
	_delete_button.button_pressed = tool == Tool.DELETE
	_split_button.button_pressed = tool == Tool.SPLIT
	_cross_button.button_pressed = tool == Tool.CROSS
	_line_button.button_pressed = tool == Tool.LINE
	_merge_button.button_pressed = tool == Tool.MERGE
	_auto_junction_check.visible = tool == Tool.BUILD
	_line_form_option.visible = tool == Tool.LINE
	_line_pattern_row.visible = tool == Tool.LINE
	_line_color_row.visible = tool == Tool.LINE
	_line_curve_box.visible = tool == Tool.LINE


# @AI:FN tool button callback -> main.gd:_on_tool_changed ; suppressed while syncing
func _emit_tool(tool: int) -> void:
	if _is_syncing:
		return
	_sync_tool_visuals(tool)
	tool_changed.emit(tool)



# @AI:BLOCK tags=signal,handlers
# @AI:FN <=left sidewalk slider ; label always, emit gated
func _on_sidewalk_left_slider(value: float) -> void:
	_sidewalk_left_value.text = "%.2f m" % value
	if _is_syncing:
		return
	sidewalk_left_changed.emit(value)


# @AI:FN <=right sidewalk slider ; label always, emit gated
func _on_sidewalk_right_slider(value: float) -> void:
	_sidewalk_right_value.text = "%.2f m" % value
	if _is_syncing:
		return
	sidewalk_right_changed.emit(value)


# @AI:FN <=stop solid slider ; label always, emit gated
func _on_stop_solid_slider(value: float) -> void:
	_stop_solid_value.text = "%.0f m" % value
	if _is_syncing:
		return
	stop_solid_changed.emit(value)


# @AI:FN <=lane offset slider ; label always, emit gated
func _on_lane_offset_slider(value: float) -> void:
	_lane_offset_value.text = "%+.1f m" % value
	if _is_syncing:
		return
	lane_offset_changed.emit(value)


# @AI:FN <=marking OptionButton ; main.gd writes the override into RoadEdge
func _on_marking_form_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_forms[slot] = index
	marking_form_changed.emit(slot, index)


# @AI:FN <=marking pattern OptionButton ; index == RoadEdge.MarkingPattern
func _on_marking_pattern_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_patterns[slot] = index
	marking_pattern_changed.emit(slot, index)


# @AI:FN <=marking colour OptionButton ; index == RoadEdge.MarkingColor
func _on_marking_color_selected(index: int, slot: int) -> void:
	if _is_syncing:
		return
	_marking_colors[slot] = index
	marking_color_changed.emit(slot, index)


# @AI:FN <=line form OptionButton ; index == RoadEdge.MarkingForm
func _on_line_form_selected(index: int) -> void:
	if _is_syncing:
		return
	line_form_changed.emit(index)


# @AI:FN <=line pattern OptionButton ; index == RoadEdge.MarkingPattern
func _on_line_pattern_selected(index: int) -> void:
	if _is_syncing:
		return
	_line_pattern = index
	line_pattern_changed.emit(index)


# @AI:FN <=line colour OptionButton ; index == RoadEdge.MarkingColor
func _on_line_color_selected(index: int) -> void:
	if _is_syncing:
		return
	_line_color = index
	line_color_changed.emit(index)


# @AI:FN <=line curve slider ; percent of the chord used by the bezier handles
func _on_line_curve_slider(value: float) -> void:
	_line_curve_value.text = "%d %%" % int(value)
	if _is_syncing:
		return
	line_curve_changed.emit(value)


# @AI:FN <=arm CheckBox toggled ; multi-select drives which arms own a 3D gizmo
func _on_arm_toggled(on: bool, edge_id: int) -> void:
	if _is_syncing:
		return
	if on:
		if not _arm_checked.has(edge_id):
			_arm_checked.append(edge_id)
	else:
		_arm_checked.erase(edge_id)
	junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=arm SpinBox value_changed ; emits the row pair so main writes one edge end
func _on_arm_spin(_value: float, edge_id: int) -> void:
	if _is_syncing or not _arm_rows.has(edge_id):
		return
	var row := _arm_rows[edge_id]
	junction_arm_offset_changed.emit(edge_id, row.at_b, row.lateral.value, row.slide.value)


# @AI:FN <=crosswalk checkbox ; gated emit
func _on_crosswalks_toggled(on: bool) -> void:
	if _is_syncing:
		return
	crosswalks_toggled.emit(on)


# @AI:FN <=lights checkbox ; gated emit
func _on_lights_toggled(on: bool) -> void:
	if _is_syncing:
		return
	lights_toggled.emit(on)


# @AI:FN <=auto junction checkbox ; gated emit
func _on_auto_junction_toggled(on: bool) -> void:
	if _is_syncing:
		return
	auto_junction_toggled.emit(on)
