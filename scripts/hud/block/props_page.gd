class_name HudPropsPage
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_props_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,prop_bus.gd,sidewalk_prop_settings.gd,prop_side_settings.gd|callers=hud.gd|risk=2
#@ai:tags=hud,props,sidewalk,tree,species,scope,override,settings
# @AI:INVARIANT _is_syncing guards programmatic widget writes: they never reach the bus
# @AI:INVARIANT the props tab is shared by road and junction selections
# @AI:WHY no global scope: the inspector edits one edge or node, defaults only seed a fresh draft
# @AI:BLOCK tags=props,build,settings,handlers

# @AI:VAR global defaults owned by this page: seed a fresh draft, fallback without a bound edge
var prop_settings := SidewalkPropSettings.new()

# @AI:VAR selected edge/node draft, null when nothing is bound; drives the restore button
var _prop_edge_settings: SidewalkPropSettings = null
var _prop_edge_has_override := false

# @AI:VAR widgets: one tree switch, two species dropdowns and the layout fields
var _prop_enabled_check: CheckBox
var _prop_species_left: OptionButton
var _prop_species_right: OptionButton
var _prop_spacing_field: DragNumber
var _prop_offset_field: DragNumber
var _prop_range_field: DragNumber
var _prop_margin_start_field: DragNumber
var _prop_margin_end_field: DragNumber
var _prop_edge_clear_button: Button


# @AI:FN <=block_base.gd:attach ; seed the defaults, build the card, then listen to the bus
func build() -> void:
	# @AI:WHY defaults: a fresh session starts with trees on both sidewalks
	prop_settings.enabled = true
	prop_settings.left.species = PropSideSettings.Species.BROADLEAF
	prop_settings.right.species = PropSideSettings.Species.BROADLEAF
	_build_prop_panel()
	hud.prop_bus.prop_context_changed.connect(set_prop_context)


# @AI:FN <=build ; per-object tree settings, level with the surface and marking tabs
func _build_prop_panel() -> void:
	var props_body := HudStyle.collapsible_section(self, "人行道摆件")
	_prop_enabled_check = CheckBox.new()
	_prop_enabled_check.text = "生成树木"
	_prop_enabled_check.tooltip_text = "关闭后该对象的人行道不再摆放树木"
	props_body.add_child(_prop_enabled_check)
	_prop_enabled_check.toggled.connect(_on_prop_enabled_toggled)
	_prop_species_left = _prop_species_row(props_body, "左侧树种", true)
	_prop_species_right = _prop_species_row(props_body, "右侧树种", false)
	_prop_spacing_field = HudStyle.number_row(props_body, "间距 (m)",
		SidewalkPropSettings.SPACING_MIN, SidewalkPropSettings.SPACING_MAX, 0.25,
		SidewalkPropSettings.SPACING_DEFAULT, 2)
	_prop_offset_field = HudStyle.number_row(props_body, "横向偏移 (m)",
		SidewalkPropSettings.LATERAL_OFFSET_MIN, SidewalkPropSettings.LATERAL_OFFSET_MAX, 0.25,
		SidewalkPropSettings.LATERAL_OFFSET_DEFAULT, 2)
	_prop_range_field = HudStyle.number_row(props_body, "横向范围 (m)",
		SidewalkPropSettings.LATERAL_RANGE_MIN, SidewalkPropSettings.LATERAL_RANGE_MAX, 0.25,
		SidewalkPropSettings.LATERAL_RANGE_DEFAULT, 2)
	_prop_margin_start_field = HudStyle.number_row(props_body, "起点余量 (m)",
		SidewalkPropSettings.MARGIN_MIN, SidewalkPropSettings.MARGIN_MAX, 0.5,
		SidewalkPropSettings.MARGIN_DEFAULT, 1)
	_prop_margin_end_field = HudStyle.number_row(props_body, "终点余量 (m)",
		SidewalkPropSettings.MARGIN_MIN, SidewalkPropSettings.MARGIN_MAX, 0.5,
		SidewalkPropSettings.MARGIN_DEFAULT, 1)
	_prop_spacing_field.value_changed.connect(_on_prop_spacing_changed)
	_prop_offset_field.value_changed.connect(_on_prop_offset_changed)
	_prop_range_field.value_changed.connect(_on_prop_range_changed)
	_prop_margin_start_field.value_changed.connect(_on_prop_margin_start_changed)
	_prop_margin_end_field.value_changed.connect(_on_prop_margin_end_changed)
	_prop_edge_clear_button = Button.new()
	_prop_edge_clear_button.text = "恢复全局默认"
	_prop_edge_clear_button.tooltip_text = "该对象恢复使用默认摆件参数"
	_prop_edge_clear_button.custom_minimum_size = Vector2(0.0, HudStyle.CLEAR_BUTTON_HEIGHT)
	_prop_edge_clear_button.visible = false
	props_body.add_child(_prop_edge_clear_button)
	_prop_edge_clear_button.pressed.connect(_on_prop_clear_pressed)
	_refresh_prop_controls()


# @AI:FN <=_build_prop_panel ; one species dropdown, item index == PropSideSettings.Species
func _prop_species_row(parent: VBoxContainer, title: String, left: bool) -> OptionButton:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	parent.add_child(row)
	var title_label := HudUiFactory.label(title, HudStyle.FONT_ROW, HudStyle.COLOR_ROW_LABEL)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(title_label)
	var option := OptionButton.new()
	# @AI:INVARIANT item index == PropSideSettings.Species: the label table keeps the order
	for species: int in PropSideSettings.SPECIES_COUNT:
		option.add_item(HudStyle.PROP_SPECIES_LABELS[species])
	option.custom_minimum_size = Vector2(HudStyle.PROP_SPECIES_WIDTH, 0.0)
	row.add_child(option)
	option.item_selected.connect(_on_prop_species_selected.bind(left))
	return option


# @AI:FN <=props enabled checkbox ; writes the draft then publishes
func _on_prop_enabled_toggled(on: bool) -> void:
	if _is_syncing:
		return
	_prop_target().enabled = on
	_commit_prop_change()


# @AI:FN <=props species dropdowns ; writes left/right species then publishes
func _on_prop_species_selected(index: int, left: bool) -> void:
	if _is_syncing:
		return
	var settings := _prop_target()
	if left:
		settings.left.species = index
	else:
		settings.right.species = index
	_commit_prop_change()


# @AI:FN <=props spacing field
func _on_prop_spacing_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().spacing_m = value
	_commit_prop_change()


# @AI:FN <=props lateral offset field
func _on_prop_offset_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().lateral_offset_m = value
	_commit_prop_change()


# @AI:FN <=props lateral range field
func _on_prop_range_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().lateral_range_m = value
	_commit_prop_change()


# @AI:FN <=props start margin field
func _on_prop_margin_start_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().margin_start_m = value
	_commit_prop_change()


# @AI:FN <=props end margin field
func _on_prop_margin_end_changed(value: float) -> void:
	if _is_syncing:
		return
	_prop_target().margin_end_m = value
	_commit_prop_change()


# @AI:FN <=props clear button ; the app owns the graph write, the page only asks
# @AI:SIG prop_bus.prop_override_clear_requested.emit() -> main_ui.gd:_on_prop_override_clear_requested
func _on_prop_clear_pressed() -> void:
	hud.prop_bus.prop_override_clear_requested.emit()


# @AI:FN <=props handlers ; sanitize the draft, mirror it back, then publish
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
	hud.prop_bus.prop_settings_changed.emit()


# @AI:BLOCK tags=props,api,state
# @AI:FN <=main_ui.gd:_on_prop_settings_changed ; selected edge/node draft copy, null when nothing is bound
func get_prop_edge_settings() -> SidewalkPropSettings:
	if _prop_edge_settings == null:
		return null
	return _prop_edge_settings.copy()


# @AI:FN <=prop_bus.prop_context_changed ; rebind the props tab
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


# @AI:FN <=props handlers ; the selected edge/node draft, defaults when nothing is bound
func _prop_target() -> SidewalkPropSettings:
	if _prop_edge_settings != null:
		return _prop_edge_settings
	return prop_settings


# @AI:FN <=set_prop_context ; silent widget mirror
# @AI:INVARIANT runs under _is_syncing: no widget write may reach prop_settings_changed
func _refresh_prop_controls() -> void:
	if _prop_enabled_check == null:
		return
	var settings := _prop_target()
	_is_syncing = true
	_prop_enabled_check.set_pressed_no_signal(settings.enabled)
	_prop_species_left.select(settings.left.species)
	_prop_species_right.select(settings.right.species)
	_prop_spacing_field.set_value(settings.spacing_m)
	_prop_offset_field.set_value(settings.lateral_offset_m)
	_prop_range_field.set_value(settings.lateral_range_m)
	_prop_margin_start_field.set_value(settings.margin_start_m)
	_prop_margin_end_field.set_value(settings.margin_end_m)
	if _prop_edge_clear_button != null:
		_prop_edge_clear_button.visible = _prop_edge_has_override
	_is_syncing = false
