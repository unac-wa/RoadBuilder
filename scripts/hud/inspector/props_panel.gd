class_name HudFacilityPanel
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_facility_panel|extends=HudBlock|deps=block_base.gd,hud_chrome_style.gd,hud_switch.gd,drag_number.gd,hud_style.gd,prop_bus.gd,session_bus.gd,sidewalk_prop_settings.gd,prop_side_settings.gd,facility_settings.gd,facility_preview.gd|callers=hud.gd,hud_inspector_card.tscn|risk=3
#@ai:tags=hud,inspector,facility,lamp,tree,guardrail,bus.stop,sign,fold,pick
# @AI:INVARIANT _is_syncing guards programmatic widget writes: they never reach a bus
# @AI:INVARIANT facility tiles stay 5: signal light is intentionally absent
# @AI:INVARIANT one visible parameter section: tree draft or generic facility draft, never both
# @AI:INVARIANT tree side row is 4 options: 0 off, 1 left, 2 both, 3 right; index = Side + 1
# @AI:WHY preload const: resolves before the global class cache registers the new inspector types
# @AI:BLOCK tags=facility.panel,build,facility.handlers,tree.handlers,facility.api,facility.sync

const FacilityModel := preload("res://scripts/game/app/model/facility_settings.gd")
const PreviewScript := preload("res://scripts/hud/inspector/facility_preview.gd")

# @AI:VAR kind tiles: index == FacilitySettings.Kind, signal light is absent
const KIND_ICONS: PackedStringArray = ["lamp", "tree", "guard", "bus", "sign"]
const KIND_LABELS: PackedStringArray = ["路灯", "行道树", "护栏", "公交站", "标志牌"]
const KIND_COLUMNS := 5

# @AI:VAR option labels: index == FacilitySettings.Side and Align
const SIDE_LABELS: PackedStringArray = ["左侧", "双侧", "右侧"]
const ALIGN_LABELS: PackedStringArray = ["两侧对齐", "交错布置"]

# @AI:VAR tree side options: index 0 disables trees, others map to FacilitySettings.Side
const TREE_SIDE_LABELS: PackedStringArray = ["关闭", "左侧", "双侧", "右侧"]
const TREE_SIDE_OFF := 0
const TREE_SIDE_SHIFT := 1

# @AI:VAR metric ranges: generic facility draft
const POLE_MIN := 0.5
const POLE_MAX := 30.0
const POLE_STEP := 0.5
const FACILITY_SPACING_MIN := 2.0
const FACILITY_SPACING_MAX := 100.0
const FACILITY_SPACING_STEP := 0.5

# @AI:VAR widget metrics in 1920x1080 design units
const ROW_LABEL_WIDTH := 80.0
const OPTION_HEIGHT := 34.0
const TILE_HEIGHT := 62.0
const TILE_ICON_SIZE := 22
const FIELD_HEIGHT := 38.0
const LIST_ROW_HEIGHT := 38.0
const FOLD_HEIGHT := 32.0
const RESTORE_WIDTH := 92.0
const GRID_SEPARATION := 6
const ROW_SEPARATION := 6
const SECTION_SEPARATION := 9
const GROUP_SEPARATION := 8
const CAPTION_SEPARATION := 5
const APPLIED_INFO := "已应用设施设置"

# @AI:VAR scene chrome: body VBox comes from props_panel.tscn
@onready var _body: VBoxContainer = %Body

# @AI:VAR global defaults owned by this page: seed a fresh draft, fallback without a bound edge
var prop_settings := SidewalkPropSettings.new()

# @AI:VAR selected edge/node tree draft, null when nothing is bound; drives the restore button
var _prop_edge_settings: SidewalkPropSettings = null
var _prop_edge_has_override := false

# @AI:VAR facility draft: live copy of the generic facility parameters
var _facility: FacilityModel = FacilityModel.new()

# @AI:VAR preview widget: clickable roadside sketch, a click picks the placement side
var _preview: PreviewScript

# @AI:VAR facility widgets: current kind name, kind tiles, side/align toggles, height/spacing fields, avoid switch
var _kind_label: Label
var _kind_buttons: Array[Button] = []
var _side_buttons: Array[Button] = []
var _align_buttons: Array[Button] = []
var _pole_field: DragNumber
var _spacing_field: DragNumber
var _avoid_switch: HudSwitch

# @AI:VAR tree widgets: side toggles, spacing, species options, fold header, layout fields and restore button
var _tree_side_buttons: Array[Button] = []
var _tree_spacing_field: DragNumber
var _species_left_option: OptionButton
var _species_right_option: OptionButton
var _more_chevron: TextureRect
var _more_body: VBoxContainer
var _offset_field: DragNumber
var _range_field: DragNumber
var _margin_start_field: DragNumber
var _margin_end_field: DragNumber
var _tree_restore_button: Button

# @AI:VAR sections: generic facility params vs tree params, only one visible at a time
var _facility_section: VBoxContainer
var _tree_section: VBoxContainer


# @AI:FN <=block_base.gd:attach ; seed tree defaults, build widgets, wire buses
func build() -> void:
	# @AI:WHY defaults: a fresh session starts with trees on both sidewalks
	prop_settings.enabled = true
	prop_settings.left.species = PropSideSettings.Species.BROADLEAF
	prop_settings.right.species = PropSideSettings.Species.BROADLEAF
	_build_preview_group()
	_build_kind_group()
	_build_facility_section()
	_build_tree_section()
	HudPropBus.prop_context_changed.connect(set_prop_context)
	HudPropBus.facility_apply_requested.connect(_on_facility_apply_requested)
	_refresh_facility_controls()
	_refresh_prop_controls()


# @AI:FN <=build ; title plus the clickable roadside preview widget
func _build_preview_group() -> void:
	var group := VBoxContainer.new()
	group.add_theme_constant_override(&"separation", GROUP_SEPARATION)
	_body.add_child(group)
	group.add_child(_make_label("沿路布置", HudChromeStyle.FONT_TITLE, HudChromeStyle.COLOR_TEXT, true))
	_preview = PreviewScript.new()
	_preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preview.side_picked.connect(_on_preview_side_picked)
	group.add_child(_preview)


# @AI:FN <=build ; section title with the orange current kind name and the 5 kind tiles in one row
func _build_kind_group() -> void:
	var group := VBoxContainer.new()
	group.add_theme_constant_override(&"separation", GROUP_SEPARATION)
	_body.add_child(group)
	var header := HBoxContainer.new()
	group.add_child(header)
	header.add_child(_make_label("设施类型", HudChromeStyle.FONT_TITLE, HudChromeStyle.COLOR_TEXT, true))
	header.add_child(_make_spacer())
	_kind_label = _make_label(KIND_LABELS[FacilityModel.Kind.LAMP], HudChromeStyle.FONT_BODY, HudChromeStyle.COLOR_ACCENT, true)
	header.add_child(_kind_label)
	var grid := GridContainer.new()
	grid.columns = KIND_COLUMNS
	grid.add_theme_constant_override(&"h_separation", GRID_SEPARATION)
	grid.add_theme_constant_override(&"v_separation", GRID_SEPARATION)
	group.add_child(grid)
	for kind in KIND_LABELS.size():
		var button := _make_kind_tile(kind)
		grid.add_child(button)
		_kind_buttons.append(button)


# @AI:FN <=_build_kind_group ; toggle tile with icon, label and selected corner dot
func _make_kind_tile(kind: int) -> Button:
	var button := Button.new()
	button.toggle_mode = true
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	button.custom_minimum_size = Vector2(0.0, TILE_HEIGHT)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	HudChromeStyle.style_toggle_tile(button, HudChromeStyle.RADIUS_TILE, 6.0, 6.0)
	var content := VBoxContainer.new()
	content.name = "Content"
	content.anchor_left = 0.0
	content.anchor_top = 0.0
	content.anchor_right = 1.0
	content.anchor_bottom = 1.0
	content.offset_left = 0.0
	content.offset_top = 0.0
	content.offset_right = 0.0
	content.offset_bottom = 0.0
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.alignment = BoxContainer.ALIGNMENT_CENTER
	content.add_theme_constant_override(&"separation", 4)
	button.add_child(content)
	var icon := TextureRect.new()
	icon.name = "Icon"
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.size_flags_horizontal = Control.SIZE_SHRINK_CENTER
	HudChromeStyle.set_icon(icon, KIND_ICONS[kind], TILE_ICON_SIZE, HudChromeStyle.COLOR_TEXT_SOFT)
	content.add_child(icon)
	var label := _make_label(KIND_LABELS[kind], HudChromeStyle.FONT_SMALL - 1, HudChromeStyle.COLOR_TEXT_SOFT)
	label.name = "Label"
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	content.add_child(label)
	var dot := Panel.new()
	dot.name = "Dot"
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dot.add_theme_stylebox_override(&"panel", HudChromeStyle.flat_box(HudChromeStyle.COLOR_ACCENT, Color(0.0, 0.0, 0.0, 0.0), 3, 0))
	dot.anchor_left = 1.0
	dot.anchor_right = 1.0
	dot.offset_left = -12.0
	dot.offset_top = 6.0
	dot.offset_right = -6.0
	dot.offset_bottom = 12.0
	dot.visible = false
	button.add_child(dot)
	button.pressed.connect(_on_kind_pressed.bind(kind))
	return button


# @AI:FN <=build ; generic facility params: side, height, spacing, alignment and junction avoidance
func _build_facility_section() -> void:
	_facility_section = VBoxContainer.new()
	_facility_section.add_theme_constant_override(&"separation", SECTION_SEPARATION)
	_body.add_child(_facility_section)
	_side_buttons = _build_option_row(_facility_section, "布置位置", SIDE_LABELS, _on_facility_side_pressed)
	var metrics := HBoxContainer.new()
	metrics.add_theme_constant_override(&"separation", SECTION_SEPARATION)
	_facility_section.add_child(metrics)
	_pole_field = _build_number_group(metrics, "灯杆高度", POLE_MIN, POLE_MAX, POLE_STEP, _facility.pole_height_m, 2)
	_pole_field.value_changed.connect(_on_pole_height_changed)
	_spacing_field = _build_number_group(metrics, "沿路间距", FACILITY_SPACING_MIN, FACILITY_SPACING_MAX, FACILITY_SPACING_STEP, _facility.spacing_m, 2)
	_spacing_field.value_changed.connect(_on_facility_spacing_changed)
	_align_buttons = _build_option_row(_facility_section, "排列方式", ALIGN_LABELS, _on_align_pressed)
	var avoid_row := _build_switch_row(_facility_section, "cross", "自动避开路口")
	_avoid_switch = HudSwitch.new()
	_avoid_switch.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_avoid_switch.toggled.connect(_on_avoid_junction_toggled)
	avoid_row.add_child(_avoid_switch)


# @AI:FN <=build ; sidewalk tree settings shown only for the tree kind
func _build_tree_section() -> void:
	_tree_section = VBoxContainer.new()
	_tree_section.add_theme_constant_override(&"separation", SECTION_SEPARATION)
	_body.add_child(_tree_section)
	_tree_side_buttons = _build_option_row(_tree_section, "布置位置", TREE_SIDE_LABELS, _on_tree_side_pressed)
	_tree_spacing_field = _build_number_group(_tree_section, "沿路间距", SidewalkPropSettings.SPACING_MIN, SidewalkPropSettings.SPACING_MAX, SidewalkPropSettings.SNAP_STEP, SidewalkPropSettings.SPACING_DEFAULT, 2)
	_tree_spacing_field.value_changed.connect(_on_tree_spacing_changed)
	var species_row := HBoxContainer.new()
	species_row.add_theme_constant_override(&"separation", SECTION_SEPARATION)
	_tree_section.add_child(species_row)
	_species_left_option = _build_species_group(species_row, "左侧树种", _on_species_selected.bind(true))
	_species_right_option = _build_species_group(species_row, "右侧树种", _on_species_selected.bind(false))
	_build_more_fold()


# @AI:FN <=_build_tree_section ; collapsed layout fold row with the restore button on its right
func _build_more_fold() -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", ROW_SEPARATION)
	_tree_section.add_child(row)
	var header := Button.new()
	header.custom_minimum_size = Vector2(0.0, FOLD_HEIGHT)
	header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.focus_mode = Control.FOCUS_NONE
	header.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	HudChromeStyle.style_soft_tile(header, HudChromeStyle.RADIUS_TILE, 12.0, 6.0)
	header.pressed.connect(_on_more_pressed)
	row.add_child(header)
	var content := HBoxContainer.new()
	content.add_theme_constant_override(&"separation", 8)
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(content)
	content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	content.offset_left = 12.0
	content.offset_right = -12.0
	_more_chevron = TextureRect.new()
	HudChromeStyle.set_icon(_more_chevron, "right", 15, HudChromeStyle.COLOR_MUTED)
	_more_chevron.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_more_chevron.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	content.add_child(_more_chevron)
	content.add_child(_make_label("更多参数", HudChromeStyle.FONT_SMALL + 1, HudChromeStyle.COLOR_TEXT_SOFT))
	_tree_restore_button = Button.new()
	_tree_restore_button.text = "恢复默认"
	_tree_restore_button.tooltip_text = "该对象恢复使用默认摆件参数"
	_tree_restore_button.focus_mode = Control.FOCUS_NONE
	_tree_restore_button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_tree_restore_button.custom_minimum_size = Vector2(RESTORE_WIDTH, FOLD_HEIGHT)
	HudChromeStyle.style_soft_tile(_tree_restore_button, HudChromeStyle.RADIUS_TILE, 10.0, 6.0)
	_tree_restore_button.pressed.connect(_on_prop_clear_pressed)
	_tree_restore_button.visible = false
	row.add_child(_tree_restore_button)
	_more_body = VBoxContainer.new()
	_more_body.visible = false
	_more_body.add_theme_constant_override(&"separation", SECTION_SEPARATION)
	_tree_section.add_child(_more_body)
	var layout_grid := GridContainer.new()
	layout_grid.columns = 2
	layout_grid.add_theme_constant_override(&"h_separation", SECTION_SEPARATION)
	layout_grid.add_theme_constant_override(&"v_separation", GROUP_SEPARATION)
	_more_body.add_child(layout_grid)
	_offset_field = _build_number_group(layout_grid, "横向偏移", SidewalkPropSettings.LATERAL_OFFSET_MIN, SidewalkPropSettings.LATERAL_OFFSET_MAX, SidewalkPropSettings.SNAP_STEP, SidewalkPropSettings.LATERAL_OFFSET_DEFAULT, 2)
	_offset_field.value_changed.connect(_on_offset_changed)
	_range_field = _build_number_group(layout_grid, "横向范围", SidewalkPropSettings.LATERAL_RANGE_MIN, SidewalkPropSettings.LATERAL_RANGE_MAX, SidewalkPropSettings.SNAP_STEP, SidewalkPropSettings.LATERAL_RANGE_DEFAULT, 2)
	_range_field.value_changed.connect(_on_range_changed)
	_margin_start_field = _build_number_group(layout_grid, "起点余量", SidewalkPropSettings.MARGIN_MIN, SidewalkPropSettings.MARGIN_MAX, 0.5, SidewalkPropSettings.MARGIN_DEFAULT, 1)
	_margin_start_field.value_changed.connect(_on_margin_start_changed)
	_margin_end_field = _build_number_group(layout_grid, "终点余量", SidewalkPropSettings.MARGIN_MIN, SidewalkPropSettings.MARGIN_MAX, 0.5, SidewalkPropSettings.MARGIN_DEFAULT, 1)
	_margin_end_field.value_changed.connect(_on_margin_end_changed)


# @AI:FN <=_build_facility_section, _build_tree_section ; label plus equal width toggle buttons
func _build_option_row(parent: VBoxContainer, title: String, labels: PackedStringArray, handler: Callable) -> Array[Button]:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 10)
	parent.add_child(row)
	var label := _make_label(title, HudChromeStyle.FONT_SMALL + 1, HudChromeStyle.COLOR_TEXT_SOFT)
	label.custom_minimum_size = Vector2(ROW_LABEL_WIDTH, 0.0)
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(label)
	var group := HBoxContainer.new()
	group.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	group.add_theme_constant_override(&"separation", ROW_SEPARATION)
	row.add_child(group)
	var buttons: Array[Button] = []
	for index in labels.size():
		var button := Button.new()
		button.text = labels[index]
		button.toggle_mode = true
		button.focus_mode = Control.FOCUS_NONE
		button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		button.custom_minimum_size = Vector2(0.0, OPTION_HEIGHT)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		HudChromeStyle.style_toggle_tile(button, HudChromeStyle.RADIUS_TILE, 6.0, 4.0)
		button.pressed.connect(handler.bind(index))
		group.add_child(button)
		buttons.append(button)
	return buttons


# @AI:FN <=_build_facility_section, _build_tree_section, _build_more_fold ; caption above a drag number with the metre unit
func _build_number_group(parent: Control, title: String, min_v: float, max_v: float, step_v: float, value: float, decimals: int) -> DragNumber:
	var group := VBoxContainer.new()
	group.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	group.add_theme_constant_override(&"separation", CAPTION_SEPARATION)
	parent.add_child(group)
	group.add_child(_make_label(title, HudChromeStyle.FONT_SMALL + 1, HudChromeStyle.COLOR_TEXT_SOFT))
	var field_row := HBoxContainer.new()
	field_row.add_theme_constant_override(&"separation", 8)
	group.add_child(field_row)
	var field := DragNumber.new()
	HudStyle.bind_number_field(field, min_v, max_v, step_v, value, decimals)
	field.custom_minimum_size = Vector2(0.0, FIELD_HEIGHT)
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	HudChromeStyle.style_line_edit(field, HudChromeStyle.RADIUS_TILE, 12.0, 6.0)
	field_row.add_child(field)
	var unit := _make_label("m", HudChromeStyle.FONT_SMALL + 1, HudChromeStyle.COLOR_MUTED)
	unit.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	field_row.add_child(unit)
	return field


# @AI:FN <=_build_tree_section ; caption above a species dropdown, item index == PropSideSettings.Species
func _build_species_group(parent: HBoxContainer, title: String, handler: Callable) -> OptionButton:
	var group := VBoxContainer.new()
	group.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	group.add_theme_constant_override(&"separation", CAPTION_SEPARATION)
	parent.add_child(group)
	group.add_child(_make_label(title, HudChromeStyle.FONT_SMALL + 1, HudChromeStyle.COLOR_TEXT_SOFT))
	var option := OptionButton.new()
	option.custom_minimum_size = Vector2(0.0, FIELD_HEIGHT)
	option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	HudChromeStyle.style_option(option, HudChromeStyle.RADIUS_TILE, 12.0, 6.0)
	for species in PropSideSettings.SPECIES_COUNT:
		option.add_item(HudStyle.PROP_SPECIES_LABELS[species])
	option.item_selected.connect(handler)
	group.add_child(option)
	return option


# @AI:FN <=_build_facility_section ; rounded list row with a leading icon, caller adds the switch
func _build_switch_row(parent: VBoxContainer, icon_name: String, title: String) -> HBoxContainer:
	var panel := PanelContainer.new()
	panel.add_theme_stylebox_override(&"panel", HudChromeStyle.tile_box(HudChromeStyle.RADIUS_TILE, 14.0, 0.0))
	panel.custom_minimum_size = Vector2(0.0, LIST_ROW_HEIGHT)
	parent.add_child(panel)
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 9)
	panel.add_child(row)
	var icon := TextureRect.new()
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	HudChromeStyle.set_icon(icon, icon_name, 18, HudChromeStyle.COLOR_TEXT_SOFT)
	row.add_child(icon)
	var label := _make_label(title, HudChromeStyle.FONT_SMALL + 1, HudChromeStyle.COLOR_TEXT_SOFT)
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	row.add_child(label)
	return row


# @AI:FN <=build helpers ; themed label, bold face optional
func _make_label(text: String, font_size: int, color: Color, bold := false) -> Label:
	var label := Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override(&"font_size", font_size)
	label.add_theme_color_override(&"font_color", color)
	if bold:
		label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.45))
	return label


# @AI:FN <=build helpers ; expanding invisible spacer inside a horizontal row
func _make_spacer() -> Control:
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return spacer


# @AI:BLOCK tags=facility.handlers,kind,side,align,metrics,avoid,pick
# @AI:FN <=kind tiles ; switch the active facility kind and publish the draft
func _on_kind_pressed(kind: int) -> void:
	if _is_syncing:
		return
	if _facility.kind == kind:
		_refresh_facility_controls()
		return
	_facility.kind = kind
	_refresh_facility_controls()
	_publish_facility()


# @AI:FN <=side toggles, preview click ; write the placement side then publish
func _on_facility_side_pressed(side: int) -> void:
	if _is_syncing:
		return
	_facility.side = side
	_refresh_facility_controls()
	_publish_facility()


# @AI:FN <=align toggles ; write the alignment mode then publish
func _on_align_pressed(align_mode: int) -> void:
	if _is_syncing:
		return
	_facility.align = align_mode
	_refresh_facility_controls()
	_publish_facility()


# @AI:FN <=pole height field ; write the facility height then publish
func _on_pole_height_changed(value: float) -> void:
	if _is_syncing:
		return
	_facility.pole_height_m = value
	_publish_facility()
	_refresh_preview()


# @AI:FN <=facility spacing field ; write the spacing then publish
func _on_facility_spacing_changed(value: float) -> void:
	if _is_syncing:
		return
	_facility.spacing_m = value
	_publish_facility()
	_refresh_preview()


# @AI:FN <=avoid junction switch ; write the flag then publish
func _on_avoid_junction_toggled(on: bool) -> void:
	if _is_syncing:
		return
	_facility.avoid_junction = on
	_publish_facility()


# @AI:FN <=facility_preview.gd:side_picked ; preview click reuses the side buttons of the active section
func _on_preview_side_picked(side: int) -> void:
	if _is_syncing:
		return
	if _facility.kind == FacilityModel.Kind.TREE:
		_on_tree_side_pressed(side + TREE_SIDE_SHIFT)
	else:
		_on_facility_side_pressed(side)


# @AI:BLOCK tags=tree.handlers,side,species,spacing,layout,fold,restore
# @AI:FN <=tree species dropdowns ; writes left/right species then publishes
func _on_species_selected(index: int, left: bool) -> void:
	if _is_syncing:
		return
	var settings := _prop_target()
	if left:
		settings.left.species = index
	else:
		settings.right.species = index
	_commit_prop_change()
	_publish_facility()
	_refresh_preview()


# @AI:FN <=tree side toggles, preview click ; derive enabled and left/right species from the 4-way option
# @AI:INVARIANT selected side always leaves the kept side non-NONE; off only clears enabled
func _on_tree_side_pressed(option: int) -> void:
	if _is_syncing:
		return
	var settings := _prop_target()
	if option == TREE_SIDE_OFF:
		settings.enabled = false
	else:
		settings.enabled = true
		match option - TREE_SIDE_SHIFT:
			FacilityModel.Side.LEFT:
				settings.right.species = PropSideSettings.Species.NONE
				if settings.left.species == PropSideSettings.Species.NONE:
					settings.left.species = PropSideSettings.Species.BROADLEAF
			FacilityModel.Side.RIGHT:
				settings.left.species = PropSideSettings.Species.NONE
				if settings.right.species == PropSideSettings.Species.NONE:
					settings.right.species = PropSideSettings.Species.BROADLEAF
			_:
				if settings.left.species == PropSideSettings.Species.NONE:
					settings.left.species = PropSideSettings.Species.BROADLEAF
				if settings.right.species == PropSideSettings.Species.NONE:
					settings.right.species = PropSideSettings.Species.BROADLEAF
	_commit_prop_change()
	_publish_facility()
	_refresh_preview()


# @AI:FN <=tree spacing field ; mirrors the value into the facility draft as well
func _on_tree_spacing_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().spacing_m = value
	_commit_prop_change()
	_publish_facility()
	_refresh_preview()


# @AI:FN <=tree lateral offset field ; writes the draft then publishes
func _on_offset_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().lateral_offset_m = value
	_commit_prop_change()


# @AI:FN <=tree lateral range field ; writes the draft then publishes
func _on_range_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().lateral_range_m = value
	_commit_prop_change()


# @AI:FN <=tree start margin field ; writes the draft then publishes
func _on_margin_start_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().margin_start_m = value
	_commit_prop_change()


# @AI:FN <=tree end margin field ; writes the draft then publishes
func _on_margin_end_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().margin_end_m = value
	_commit_prop_change()


# @AI:FN <=more fold header ; toggle the hidden tree layout fields and flip the chevron
func _on_more_pressed() -> void:
	_more_body.visible = not _more_body.visible
	HudChromeStyle.set_icon(_more_chevron, "down" if _more_body.visible else "right", 15, HudChromeStyle.COLOR_MUTED)


# @AI:FN <=tree restore button ; the app owns the graph write, the page only asks
func _on_prop_clear_pressed() -> void:
	HudPropBus.prop_override_clear_requested.emit()


# @AI:FN <=tree handlers ; sanitize the draft, mirror it back, then publish
# @AI:WHY mirror back: sanitize snaps to its own grid, a stale field would lie about the stored value
# @AI:BOUNDARY no road bound: refresh the widgets and drop the edit instead of touching defaults
func _commit_prop_change() -> void:
	if _prop_edge_settings == null:
		_refresh_prop_controls()
		return
	var settings := _prop_edge_settings
	settings.sanitize()
	_prop_edge_has_override = true
	_refresh_prop_controls()
	HudPropBus.prop_settings_changed.emit(settings.copy())


# @AI:BLOCK tags=facility.api,state,publish,apply
# @AI:FN <=main_ui.gd:_on_prop_settings_changed ; selected edge/node draft copy, null when nothing is bound
func get_prop_edge_settings() -> SidewalkPropSettings:
	if _prop_edge_settings == null:
		return null
	return _prop_edge_settings.copy()


# @AI:FN <=HudPropBus.prop_context_changed ; rebind the tree draft
# @AI:WHY no global scope: the inspector edits one edge or node, defaults only seed a fresh draft
func set_prop_context(override: SidewalkPropSettings, has_edge: bool) -> void:
	if not has_edge:
		_prop_edge_settings = null
		_prop_edge_has_override = false
	elif override != null:
		_prop_edge_settings = override.copy()
		_prop_edge_has_override = true
	else:
		_prop_edge_settings = prop_settings.copy()
		_prop_edge_has_override = false
	_refresh_prop_controls()
	_refresh_preview()


# @AI:FN <=facility handlers, _on_facility_apply_requested ; emit the live facility draft copy
# @AI:WHY tree mode mirrors spacing and side from the tree draft so both payloads agree
func _publish_facility() -> void:
	if _facility.kind == FacilityModel.Kind.TREE:
		_sync_facility_from_tree()
	HudPropBus.facility_settings_changed.emit(_facility.copy())


# @AI:FN <=HudPropBus.facility_apply_requested ; footer CTA re-applies the active draft and hints the user
func _on_facility_apply_requested() -> void:
	if _facility.kind == FacilityModel.Kind.TREE:
		var settings := _prop_target()
		settings.sanitize()
		if _prop_edge_settings != null:
			_prop_edge_has_override = true
		_refresh_prop_controls()
		_sync_facility_from_tree()
		_refresh_preview()
		HudPropBus.prop_settings_changed.emit(settings.copy())
	else:
		_publish_facility()
	HudSessionBus.info_changed.emit(APPLIED_INFO)


# @AI:FN <=tree handlers, _on_facility_apply_requested ; selected edge/node draft, defaults when nothing is bound
func _prop_target() -> SidewalkPropSettings:
	if _prop_edge_settings != null:
		return _prop_edge_settings
	return prop_settings


# @AI:FN <=_publish_facility ; keep the facility payload coherent with the tree draft
func _sync_facility_from_tree() -> void:
	var settings := _prop_target()
	_facility.spacing_m = settings.spacing_m
	var tree_side := _tree_side(settings)
	_facility.side = FacilityModel.Side.BOTH if tree_side < 0 else tree_side


# @AI:FN <=_sync_facility_from_tree, _refresh_prop_controls ; placement side derived from left/right species
func _tree_side(settings: SidewalkPropSettings) -> int:
	var has_left := settings.left.species != PropSideSettings.Species.NONE
	var has_right := settings.right.species != PropSideSettings.Species.NONE
	if has_left and has_right:
		return FacilityModel.Side.BOTH
	if has_left:
		return FacilityModel.Side.LEFT
	if has_right:
		return FacilityModel.Side.RIGHT
	return -1


# @AI:FN <=_refresh_prop_controls ; 4-way option index: off when disabled or species-free, else Side + 1
func _tree_side_option(settings: SidewalkPropSettings) -> int:
	if not settings.enabled:
		return TREE_SIDE_OFF
	var tree_side := _tree_side(settings)
	return TREE_SIDE_OFF if tree_side < 0 else tree_side + TREE_SIDE_SHIFT


# @AI:BLOCK tags=facility.sync,preview,tiles,fold
# @AI:FN <=build, facility handlers ; silent mirror of the facility draft into every widget
# @AI:INVARIANT runs under _is_syncing: no widget write may reach facility_settings_changed
func _refresh_facility_controls() -> void:
	if _kind_label == null:
		return
	_is_syncing = true
	_kind_label.text = KIND_LABELS[_facility.kind]
	var is_tree := _facility.kind == FacilityModel.Kind.TREE
	_facility_section.visible = not is_tree
	_tree_section.visible = is_tree
	_sync_kind_tiles()
	_sync_toggle_group(_side_buttons, _facility.side)
	_sync_toggle_group(_align_buttons, _facility.align)
	_pole_field.set_value(_facility.pole_height_m)
	_spacing_field.set_value(_facility.spacing_m)
	_avoid_switch.set_on(_facility.avoid_junction)
	_is_syncing = false
	_refresh_preview()


# @AI:FN <=_refresh_facility_controls ; pressed state, icon tint, bold label and corner dot of the kind tiles
func _sync_kind_tiles() -> void:
	for kind in _kind_buttons.size():
		var button := _kind_buttons[kind]
		var selected := kind == _facility.kind
		button.set_pressed_no_signal(selected)
		var tint := HudChromeStyle.COLOR_ACCENT_HOVER if selected else HudChromeStyle.COLOR_TEXT_SOFT
		var icon := button.get_node_or_null("Content/Icon") as TextureRect
		if icon != null:
			HudChromeStyle.set_icon(icon, KIND_ICONS[kind], TILE_ICON_SIZE, tint)
		var label := button.get_node_or_null("Content/Label") as Label
		if label != null:
			label.add_theme_color_override(&"font_color", tint)
			if selected:
				label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.4))
			else:
				label.remove_theme_font_override(&"font")
		var dot := button.get_node_or_null("Dot") as Control
		if dot != null:
			dot.visible = selected


# @AI:FN <=_refresh_facility_controls, _refresh_prop_controls ; exclusive pressed state of one toggle row
func _sync_toggle_group(buttons: Array[Button], active: int) -> void:
	for index in buttons.size():
		var button := buttons[index]
		var selected := index == active
		button.set_pressed_no_signal(selected)
		if selected:
			button.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.4))
		else:
			button.remove_theme_font_override(&"font")


# @AI:FN <=build, set_prop_context ; silent mirror of the tree draft into every widget
# @AI:INVARIANT runs under _is_syncing: no widget write may reach prop_settings_changed
func _refresh_prop_controls() -> void:
	if _tree_spacing_field == null:
		return
	var settings := _prop_target()
	_is_syncing = true
	_sync_toggle_group(_tree_side_buttons, _tree_side_option(settings))
	_tree_spacing_field.set_value(settings.spacing_m)
	_species_left_option.select(settings.left.species)
	_species_right_option.select(settings.right.species)
	_offset_field.set_value(settings.lateral_offset_m)
	_range_field.set_value(settings.lateral_range_m)
	_margin_start_field.set_value(settings.margin_start_m)
	_margin_end_field.set_value(settings.margin_end_m)
	_tree_restore_button.visible = _prop_edge_has_override
	_is_syncing = false


# @AI:FN <=_refresh_facility_controls, tree handlers, set_prop_context ; hand the live draft to the preview
func _refresh_preview() -> void:
	if _preview == null:
		return
	if _facility.kind == FacilityModel.Kind.TREE:
		var settings := _prop_target()
		_preview.show_tree(_tree_side(settings), settings.spacing_m, settings.enabled, settings.left.species, settings.right.species, _facility.align)
	else:
		_preview.show_facility(_facility)
