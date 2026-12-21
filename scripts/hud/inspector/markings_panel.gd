class_name HudMarkingsPanel
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_markings_panel|extends=HudBlock|deps=block_base.gd,hud_chrome_style.gd,hud_style.gd,marking_preview.gd,marking_bus.gd,lane_bus.gd,session_bus.gd,marking_catalog.gd,road_edge.gd,mesh_marking_rules.gd|callers=hud.gd,hud_inspector_card.tscn|risk=3
#@ai:tags=hud,inspector,marking,form,dash,pattern,color,preview
# @AI:INVARIANT slot index == RoadEdge slot id; option index == RoadEdge.MarkingForm / MarkingPattern / MarkingColor
# @AI:INVARIANT _is_syncing guards every programmatic write: mirroring never echoes intent
# @AI:BUS emit=HudMarkingBus.marking_form_changed,HudMarkingBus.marking_pattern_changed,HudMarkingBus.marking_color_changed,HudMarkingBus.marking_hovered
# @AI:BUS listen=HudMarkingBus.markings_changed ; HudSessionBus.selection_mode_changed ; HudLaneBus.lanes_changed,HudLaneBus.lanes_cleared

# @AI:VAR scene chrome: the margin root owns one vertical content box
@onready var _content: VBoxContainer = $Content

# @AI:VAR preview script: preload keeps the inner Glyph type available before the class cache refresh
const Preview := preload("res://scripts/hud/inspector/marking_preview.gd")

# @AI:VAR metrics: 1920x1080 design units, inner page width about 404 px
const PREVIEW_HEIGHT := 136.0
const FORM_COLUMNS := 4
const TILE_HEIGHT := 60.0
const OPTION_HEIGHT := 34.0
const ROW_LABEL_WIDTH := 64.0
const SECTION_SEPARATION := 8

# @AI:VAR labels + hints: short tile captions, index == RoadEdge.MarkingForm
const FORM_TILE_LABELS: PackedStringArray = ["自动", "无", "实线", "4-6线", "6-9线", "3-9线", "2-4线", ".6-.3线", ".5-.5线", "1-1线", "2-2线"]
const ICON_STATES: PackedStringArray = ["icon_normal_color", "icon_hover_color", "icon_pressed_color", "icon_hover_pressed_color", "icon_focus_color", "icon_disabled_color"]

# @AI:VAR swatch texture cache: MarkingColor id -> generated circle icon
static var _swatch_cache: Dictionary = {}

# @AI:VAR header + preview widgets
var _position_label: Label
var _preview: Preview

# @AI:VAR form grid widgets: index == RoadEdge.MarkingForm
var _form_buttons: Array[Button] = []
var _form_glyphs: Array[Preview.Glyph] = []
var _form_labels: Array[Label] = []
var _form_dots: Array[Panel] = []

# @AI:VAR pattern + colour toggles: index == RoadEdge.MarkingPattern / MarkingColor
var _pattern_buttons: Array[Button] = []
var _color_buttons: Array[Button] = []

# @AI:VAR compact readout: line width + dash shape of the resolved form, sits right of the form title
var _info_label: Label

# @AI:VAR mirror of the selected edge: owned copy so UI edits are local until emitted
var _forms: Dictionary = {}
var _patterns: Dictionary = {}
var _colors: Dictionary = {}
var _lanes: Array[Lane] = []
var _lane_count := 0
var _crosswalk_a := false
var _crosswalk_b := false

# @AI:VAR edit target: slot selected in the preview, 0 = none until first data push
var _selected_slot := 0

# @AI:VAR last hovered slot, 0 means nothing hovered
var _hover := 0

# @AI:VAR build guard: UI is built once from _ready or build
var _ui_built := false


# @AI:FN <=scene ready ; build the static controls once
func _ready() -> void:
	_ensure_ui()


# @AI:BLOCK tags=build,bus
# @AI:FN <=hud.gd:_attach_blocks ; listen to the buses after the shell hands its services in
# @AI:BUS connect=HudMarkingBus.markings_changed->_on_markings_changed,HudSessionBus.selection_mode_changed->_on_selection_mode,HudLaneBus.lanes_changed->_on_lanes_changed,HudLaneBus.lanes_cleared->_on_lanes_cleared
func build() -> void:
	_ensure_ui()
	HudMarkingBus.markings_changed.connect(_on_markings_changed)
	HudSessionBus.selection_mode_changed.connect(_on_selection_mode)
	# @AI:WHY lane bus: AUTO items resolve against the selected edge lane list
	HudLaneBus.lanes_changed.connect(_on_lanes_changed)
	HudLaneBus.lanes_cleared.connect(_on_lanes_cleared)
	_sync_ui()


# @AI:FN <=_ready, build ; build the widget tree once, content box comes from markings_panel.tscn
func _ensure_ui() -> void:
	if _ui_built:
		return
	if _content == null:
		_content = get_node_or_null("Content") as VBoxContainer
	if _content == null:
		return
	_ui_built = true
	_content.add_child(_build_header_section())
	_content.add_child(_build_form_section())
	_content.add_child(_build_pattern_row())
	_content.add_child(_build_color_row())


# @AI:BLOCK tags=mirror,bus,state
# @AI:FN <=HudMarkingBus.markings_changed ; mirror edge forms/patterns/colours for the selected edge
func _on_markings_changed(forms: Dictionary, patterns: Dictionary, colors: Dictionary, lane_count: int, crosswalk_a: bool, crosswalk_b: bool) -> void:
	_forms = forms.duplicate()
	_patterns = patterns.duplicate()
	_colors = colors.duplicate()
	_lane_count = lane_count
	_crosswalk_a = crosswalk_a
	_crosswalk_b = crosswalk_b
	_resolve_selection()
	_is_syncing = true
	_sync_ui()
	_is_syncing = false


# @AI:FN <=HudLaneBus.lanes_changed ; lane list drives the AUTO resolution and the preview widths
func _on_lanes_changed(group: LaneGroup, _selected: int) -> void:
	_lanes.clear()
	if group != null:
		for lane in group.lanes:
			_lanes.append(lane.copy())
	_sync_ui()


# @AI:FN <=HudLaneBus.lanes_cleared ; no road bound, preview falls back to equal lanes
func _on_lanes_cleared() -> void:
	_lanes.clear()
	_sync_ui()


# @AI:FN <=HudSessionBus.selection_mode_changed ; road markings only exist under a road selection
func _on_selection_mode(mode: int) -> void:
	visible = mode == RoadHUD.SelectionMode.ROAD


# @AI:FN <=_on_markings_changed ; keep the edit slot valid, default to the first interior boundary
func _resolve_selection() -> void:
	var slots := _slots()
	if _hover != 0 and not slots.has(_hover):
		_hover = 0
		HudMarkingBus.marking_hovered.emit(0)
	if _selected_slot != 0 and slots.has(_selected_slot):
		return
	_selected_slot = slots[0] if not slots.is_empty() else 0


# @AI:FN <=_resolve_selection, _sync_ui ; paintable slots for the current lane count
# @AI:INVARIANT same rule as old marking_page.gd:_slots: boundaries 1..n-1 then fixed slots then flags
func _slots() -> PackedInt32Array:
	var slots: PackedInt32Array = []
	for i in range(1, _lane_count):
		slots.append(i)
	slots.append(RoadEdge.SLOT_LANE_LEFT)
	slots.append(RoadEdge.SLOT_LANE_RIGHT)
	slots.append(RoadEdge.SLOT_CURB_LEFT)
	slots.append(RoadEdge.SLOT_CURB_RIGHT)
	slots.append(RoadEdge.SLOT_STOP_LINE)
	if _crosswalk_a:
		slots.append(RoadEdge.SLOT_CROSSWALK_A)
	if _crosswalk_b:
		slots.append(RoadEdge.SLOT_CROSSWALK_B)
	return slots


# @AI:FN <=markings_panel.gd:_sync_ui ; mirror the selected slot into every widget, never emits
func _sync_ui() -> void:
	if not _ui_built:
		return
	var slot := _selected_slot
	var form := _current_form(slot)
	var pattern := _current_pattern(slot)
	var color := _current_color(slot)
	_preview.set_state(_lanes, _forms, _patterns, _colors, _slots(), _lane_count)
	_preview.set_selected(slot)
	_preview.set_highlight(_hover)
	var spec: Vector3i = _preview.resolved_spec(slot)
	_position_label.text = _position_text(slot)
	_sync_form_tiles(form, spec)
	_sync_pattern_buttons(pattern)
	_sync_color_buttons(color)
	_sync_info(spec.x)


# @AI:FN <=_sync_ui ; raw form mirror value of one slot
func _current_form(slot: int) -> int:
	return clampi(int(_forms.get(slot, RoadEdge.MarkingForm.AUTO)), 0, RoadEdge.MARKING_FORM_COUNT - 1)


# @AI:FN <=_sync_ui ; raw pattern mirror value of one slot
func _current_pattern(slot: int) -> int:
	return clampi(int(_patterns.get(slot, RoadEdge.MarkingPattern.AUTO)), 0, RoadEdge.MARKING_PATTERN_COUNT - 1)


# @AI:FN <=_sync_ui ; raw colour mirror value of one slot
func _current_color(slot: int) -> int:
	return clampi(int(_colors.get(slot, RoadEdge.MarkingColor.AUTO)), 0, RoadEdge.MARKING_COLOR_COUNT - 1)


# @AI:BLOCK tags=form.tile,pattern,color,sync
# @AI:FN <=_sync_ui ; pressed state, accent label, dot and mini stroke of every form tile
func _sync_form_tiles(form: int, spec: Vector3i) -> void:
	var paint: Color = Preview.paint_color(spec.y)
	for i in _form_buttons.size():
		var selected := i == form
		_form_buttons[i].set_pressed_no_signal(selected)
		_form_dots[i].visible = selected
		_form_labels[i].add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ACCENT_HOVER if selected else HudChromeStyle.COLOR_TEXT_SOFT)
		if selected:
			_form_labels[i].add_theme_font_override(&"font", HudChromeStyle.bold_font(0.4))
		else:
			_form_labels[i].remove_theme_font_override(&"font")
		_form_glyphs[i].set_glyph(i, spec.z, paint, selected)


# @AI:FN <=_sync_ui ; pressed state of the pattern toggles
func _sync_pattern_buttons(pattern: int) -> void:
	for i in _pattern_buttons.size():
		_pattern_buttons[i].set_pressed_no_signal(i == pattern)


# @AI:FN <=_sync_ui ; pressed state of the colour toggles
func _sync_color_buttons(color: int) -> void:
	for i in _color_buttons.size():
		_color_buttons[i].set_pressed_no_signal(i == color)


# @AI:FN <=_sync_ui ; one compact readout: constant line width + dash shape of the resolved form
func _sync_info(form: int) -> void:
	var width_cm := roundi(MeshMarkingRules.LINE_WIDTH * 100.0)
	if form == RoadEdge.MarkingForm.NONE:
		_info_label.text = "线宽 %d cm · 不绘制" % width_cm
		return
	var shape := MarkingCatalog.dash_shape(form)
	if shape.x <= 0.0:
		_info_label.text = "线宽 %d cm · 实线" % width_cm
		return
	_info_label.text = "线宽 %d cm · 虚线 %.2f m / 间隔 %.2f m" % [width_cm, shape.x, shape.y]


# @AI:BLOCK tags=emit,marking
# @AI:FN <=form tile toggled ; index == RoadEdge.MarkingForm
# @AI:BUS emit=HudMarkingBus.marking_form_changed
func _on_form_toggled(_on: bool, form: int) -> void:
	if _is_syncing or _selected_slot == 0:
		return
	_forms[_selected_slot] = form
	HudMarkingBus.marking_form_changed.emit(_selected_slot, form)
	_sync_ui()


# @AI:FN <=pattern toggle ; index == RoadEdge.MarkingPattern
# @AI:BUS emit=HudMarkingBus.marking_pattern_changed
func _on_pattern_toggled(_on: bool, pattern: int) -> void:
	if _is_syncing or _selected_slot == 0:
		return
	_patterns[_selected_slot] = pattern
	HudMarkingBus.marking_pattern_changed.emit(_selected_slot, pattern)
	_sync_ui()


# @AI:FN <=colour toggle ; index == RoadEdge.MarkingColor
# @AI:BUS emit=HudMarkingBus.marking_color_changed
func _on_color_toggled(_on: bool, color: int) -> void:
	if _is_syncing or _selected_slot == 0:
		return
	_colors[_selected_slot] = color
	HudMarkingBus.marking_color_changed.emit(_selected_slot, color)
	_sync_ui()


# @AI:BLOCK tags=preview.hover,highlight,pick,cycle
# @AI:FN <=preview slot_picked ; click on a preview line switches the edit slot locally
func _on_preview_picked(slot: int) -> void:
	if slot == 0 or slot == _selected_slot:
		return
	_selected_slot = slot
	_sync_ui()


# @AI:FN <=preview hover_changed ; pointer hover forwards to the 3D highlight, 0 clears it
# @AI:BUS emit=HudMarkingBus.marking_hovered
func _on_preview_hover(slot: int) -> void:
	if _hover == slot:
		return
	_hover = slot
	_preview.set_highlight(slot)
	HudMarkingBus.marking_hovered.emit(slot)


# @AI:FN <=preview form_cycle_requested ; double click advances the slot form, skips NONE, wraps to AUTO
# @AI:WHY reuse _on_form_toggled: the form emit stays in one place, bus SIG map stays accurate
func _on_preview_cycle_form(slot: int) -> void:
	if _is_syncing or slot == 0:
		return
	if slot != _selected_slot:
		_selected_slot = slot
		_sync_ui()
	_on_form_toggled(false, _next_form(_preview.resolved_spec(slot).x))


# @AI:FN <=_on_preview_cycle_form ; next selectable form in enum order, NONE is skipped
func _next_form(form: int) -> int:
	var next := form + 1
	if next > RoadEdge.MarkingForm.DASH_2_2:
		return RoadEdge.MarkingForm.AUTO
	if next == RoadEdge.MarkingForm.NONE:
		next += 1
	return next


# @AI:FN <=hud.gd:highlight_marking_row ; 3D -> HUD, highlight without re-emitting
func highlight_row(slot: int) -> void:
	if _hover == slot:
		return
	_hover = slot
	_preview.set_highlight(slot)


# @AI:BLOCK tags=marking.label
# @AI:FN <=hud.gd:marking_label ; Chinese label per slot, wording kept from old marking_page.gd
func marking_label(slot: int) -> String:
	match slot:
		RoadEdge.SLOT_LANE_LEFT:
			return "车道组左缘线"
		RoadEdge.SLOT_LANE_RIGHT:
			return "车道组右缘线"
		RoadEdge.SLOT_CURB_LEFT:
			return "左路缘线"
		RoadEdge.SLOT_CURB_RIGHT:
			return "右路缘线"
		RoadEdge.SLOT_STOP_LINE:
			return "停止线"
		RoadEdge.SLOT_CROSSWALK_A:
			return "人行横道(起点端)"
		RoadEdge.SLOT_CROSSWALK_B:
			return "人行横道(终点端)"
	return "车道分界 %02d" % slot


# @AI:FN <=_sync_ui ; friendly edit position wording for the header, e.g. 车道 03 / 04 之间
func _position_text(slot: int) -> String:
	if slot >= 1:
		return "车道 %02d / %02d 之间" % [slot, slot + 1]
	match slot:
		RoadEdge.SLOT_LANE_LEFT:
			return "车道组左缘线"
		RoadEdge.SLOT_LANE_RIGHT:
			return "车道组右缘线"
		RoadEdge.SLOT_CURB_LEFT:
			return "左路缘线"
		RoadEdge.SLOT_CURB_RIGHT:
			return "右路缘线"
		RoadEdge.SLOT_STOP_LINE:
			return "停止线"
		RoadEdge.SLOT_CROSSWALK_A:
			return "人行横道(起点端)"
		RoadEdge.SLOT_CROSSWALK_B:
			return "人行横道(终点端)"
	return "未选择"


# @AI:BLOCK tags=ui.build,title,preview,hint
# @AI:FN <=_ensure_ui ; title row with the orange edit position, preview and hint line
func _build_header_section() -> VBoxContainer:
	var section := VBoxContainer.new()
	section.add_theme_constant_override(&"separation", SECTION_SEPARATION)
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 8)
	var title := _make_title("选择标线")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(title)
	_position_label = Label.new()
	_position_label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.35))
	_position_label.add_theme_font_size_override(&"font_size", 14)
	_position_label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ACCENT)
	_position_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_position_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_position_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(_position_label)
	section.add_child(row)
	_preview = Preview.new()
	_preview.custom_minimum_size = Vector2(0, PREVIEW_HEIGHT)
	_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview.tooltip_text = "单击选择,双击切换线型"
	_preview.slot_picked.connect(_on_preview_picked)
	_preview.hover_changed.connect(_on_preview_hover)
	_preview.form_cycle_requested.connect(_on_preview_cycle_form)
	section.add_child(_preview)
	section.add_child(_build_hint_row())
	return section


# @AI:FN <=_build_header_section ; pointer icon + hint text under the preview
func _build_hint_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 7)
	var icon := TextureRect.new()
	HudChromeStyle.set_icon(icon, "pointer", 15, HudChromeStyle.COLOR_MUTED)
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon)
	var label := Label.new()
	label.text = "点击线条切换编辑位置"
	label.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_SMALL)
	label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(label)
	return row


# @AI:FN <=_build_header_section, _build_form_section ; bold white section title
func _make_title(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.45))
	label.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_TITLE)
	label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


# @AI:FN <=_build_pattern_row, _build_color_row ; fixed narrow row caption
func _make_row_label(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.custom_minimum_size = Vector2(ROW_LABEL_WIDTH, 0)
	label.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_SMALL + 1)
	label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


# @AI:BLOCK tags=ui.build,form.tile,info
# @AI:FN <=_ensure_ui ; 线型 title + compact info readout + four column grid of every MarkingForm
func _build_form_section() -> VBoxContainer:
	var section := VBoxContainer.new()
	section.add_theme_constant_override(&"separation", SECTION_SEPARATION)
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 8)
	var title := _make_title("线型")
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(title)
	_info_label = Label.new()
	_info_label.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_SMALL)
	_info_label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
	_info_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	_info_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_info_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(_info_label)
	section.add_child(row)
	var grid := GridContainer.new()
	grid.columns = FORM_COLUMNS
	grid.add_theme_constant_override(&"h_separation", 8)
	grid.add_theme_constant_override(&"v_separation", 8)
	grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for form in RoadEdge.MARKING_FORM_COUNT:
		grid.add_child(_make_form_tile(form))
	section.add_child(grid)
	return section


# @AI:FN <=_build_form_section ; one toggle tile: mini stroke + short label + selected dot
func _make_form_tile(form: int) -> Button:
	var button := Button.new()
	button.custom_minimum_size = Vector2(0, TILE_HEIGHT)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	HudChromeStyle.style_toggle_tile(button, HudChromeStyle.RADIUS_TILE, 6.0, 4.0)
	button.tooltip_text = HudStyle.MARKING_FORM_HINTS[form] if form < HudStyle.MARKING_FORM_HINTS.size() else HudStyle.MARKING_FORM_LABELS[form]
	button.toggled.connect(_on_form_toggled.bind(form))
	var box := VBoxContainer.new()
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.alignment = BoxContainer.ALIGNMENT_CENTER
	box.add_theme_constant_override(&"separation", 4)
	button.add_child(box)
	box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	box.offset_top = 7.0
	box.offset_bottom = -5.0
	var glyph: Preview.Glyph = Preview.Glyph.new()
	glyph.custom_minimum_size = Vector2(0, 22)
	glyph.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	glyph.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(glyph)
	var label := Label.new()
	label.text = FORM_TILE_LABELS[form] if form < FORM_TILE_LABELS.size() else HudStyle.MARKING_FORM_SHORT[form]
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_SMALL + 1)
	label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	box.add_child(label)
	var dot := Panel.new()
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dot.add_theme_stylebox_override(&"panel", HudChromeStyle.flat_box(HudChromeStyle.COLOR_ACCENT, Color(0.0, 0.0, 0.0, 0.0), 3, 0))
	dot.anchor_left = 1.0
	dot.anchor_right = 1.0
	dot.offset_left = -13.0
	dot.offset_right = -7.0
	dot.offset_top = 7.0
	dot.offset_bottom = 13.0
	dot.visible = false
	button.add_child(dot)
	_form_buttons.append(button)
	_form_glyphs.append(glyph)
	_form_labels.append(label)
	_form_dots.append(dot)
	return button


# @AI:BLOCK tags=ui.build,pattern,color
# @AI:FN <=_ensure_ui ; 线型样式 row: 自动 / 单线 / 双线 / 虚实线 toggles
func _build_pattern_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 7)
	row.add_child(_make_row_label("线型样式"))
	var group := HBoxContainer.new()
	group.add_theme_constant_override(&"separation", 7)
	group.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for pattern in RoadEdge.MARKING_PATTERN_COUNT:
		var button := Button.new()
		button.text = HudStyle.MARKING_PATTERN_LABELS[pattern]
		button.custom_minimum_size = Vector2(0, OPTION_HEIGHT)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		HudChromeStyle.style_toggle_tile(button, HudChromeStyle.RADIUS_TILE, 8.0, 4.0)
		button.tooltip_text = HudStyle.MARKING_PATTERN_HINTS[pattern]
		button.toggled.connect(_on_pattern_toggled.bind(pattern))
		group.add_child(button)
		_pattern_buttons.append(button)
	row.add_child(group)
	return row


# @AI:FN <=_ensure_ui ; 颜色 row: 自动 / 白色 / 黄色 / 橙红 toggles with round swatches
func _build_color_row() -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 7)
	row.add_child(_make_row_label("颜色"))
	var group := HBoxContainer.new()
	group.add_theme_constant_override(&"separation", 7)
	group.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for color in RoadEdge.MARKING_COLOR_COUNT:
		var button := Button.new()
		button.text = HudStyle.MARKING_COLOR_LABELS[color]
		button.icon = _swatch_texture(color)
		button.expand_icon = false
		button.add_theme_constant_override(&"icon_max_width", 18)
		button.add_theme_constant_override(&"h_separation", 6)
		button.custom_minimum_size = Vector2(0, OPTION_HEIGHT)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		HudChromeStyle.style_toggle_tile(button, HudChromeStyle.RADIUS_TILE, 8.0, 4.0)
		# @AI:WHY white icon tint: the swatch texture already carries its paint colour
		for state in ICON_STATES:
			button.add_theme_color_override(state, Color.WHITE)
		button.toggled.connect(_on_color_toggled.bind(color))
		group.add_child(button)
		_color_buttons.append(button)
	row.add_child(group)
	return row


# @AI:FN <=_build_color_row ; generated 19 px swatch circle, dashed ring for AUTO
static func _swatch_texture(color_id: int) -> Texture2D:
	if _swatch_cache.has(color_id):
		return _swatch_cache[color_id]
	var svg := ""
	match color_id:
		RoadEdge.MarkingColor.WHITE:
			svg = _swatch_svg("#f4f6f9", "#ffffff25")
		RoadEdge.MarkingColor.YELLOW:
			svg = _swatch_svg("#f1c25e", "#ffffff25")
		RoadEdge.MarkingColor.ORANGE:
			svg = _swatch_svg("#ff6b45", "#ffffff25")
		_:
			svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"19\" height=\"19\" viewBox=\"0 0 19 19\"><circle cx=\"9.5\" cy=\"9.5\" r=\"7.5\" fill=\"none\" stroke=\"#aab2be\" stroke-width=\"2\" stroke-dasharray=\"3 2\"/></svg>"
	var image := Image.new()
	if image.load_svg_from_string(svg, 1.0) != OK:
		return null
	var texture := ImageTexture.create_from_image(image)
	_swatch_cache[color_id] = texture
	return texture


# @AI:FN <=_swatch_texture ; filled swatch circle svg body
static func _swatch_svg(fill: String, stroke: String) -> String:
	return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"19\" height=\"19\" viewBox=\"0 0 19 19\"><circle cx=\"9.5\" cy=\"9.5\" r=\"7.5\" fill=\"%s\" stroke=\"%s\" stroke-width=\"2\"/></svg>" % [fill, stroke]
