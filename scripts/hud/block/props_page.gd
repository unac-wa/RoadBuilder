class_name HudPropsPage
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_props_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,prop_bus.gd,sidewalk_prop_settings.gd,prop_side_settings.gd|callers=hud.gd|risk=2
#@ai:tags=hud,props,sidewalk,tree,species,scope,override,settings,scene
# @AI:INVARIANT _is_syncing guards programmatic widget writes: they never reach the bus
# @AI:INVARIANT the props tab is shared by road and junction selections
# @AI:INVARIANT every widget is a node of props_page.tscn: build() only fills options and wires
# @AI:WHY no global scope: the inspector edits one edge or node, defaults only seed a fresh draft
# @AI:BLOCK tags=props,build,settings,handlers

# @AI:VAR scene chrome: collapsible body and fold arrow come from props_page.tscn
@onready var _body: VBoxContainer = %PropsBody
@onready var _arrow: CollapseArrow = %PropsArrow

# @AI:VAR widgets: one tree switch, two species dropdowns and the layout fields
@onready var _prop_enabled_check: CheckBox = %PropEnabledCheck
@onready var _prop_species_left: OptionButton = %PropSpeciesLeft
@onready var _prop_species_right: OptionButton = %PropSpeciesRight
@onready var _prop_spacing_field: DragNumber = %PropSpacingField
@onready var _prop_offset_field: DragNumber = %PropOffsetField
@onready var _prop_range_field: DragNumber = %PropRangeField
@onready var _prop_margin_start_field: DragNumber = %PropMarginStartField
@onready var _prop_margin_end_field: DragNumber = %PropMarginEndField
@onready var _prop_edge_clear_button: Button = %PropEdgeClear

# @AI:VAR global defaults owned by this page: seed a fresh draft, fallback without a bound edge
var prop_settings := SidewalkPropSettings.new()

# @AI:VAR selected edge/node draft, null when nothing is bound; drives the restore button
var _prop_edge_settings: SidewalkPropSettings = null
var _prop_edge_has_override := false


# @AI:FN <=block_base.gd:attach ; seed the defaults, adopt the scene card, then listen to the bus
func build() -> void:
	# @AI:WHY defaults: a fresh session starts with trees on both sidewalks
	prop_settings.enabled = true
	prop_settings.left.species = PropSideSettings.Species.BROADLEAF
	prop_settings.right.species = PropSideSettings.Species.BROADLEAF
	HudStyle.adopt_collapsible(_arrow.get_parent() as HBoxContainer, _body, _arrow, true)
	_bind_widgets()
	_refresh_prop_controls()
	HudPropBus.prop_context_changed.connect(set_prop_context)


# @AI:FN <=build ; species item list plus every widget signal, index == PropSideSettings.Species
# @AI:INVARIANT item index == PropSideSettings.Species: the label table keeps the order
func _bind_widgets() -> void:
	for species: int in PropSideSettings.SPECIES_COUNT:
		_prop_species_left.add_item(HudStyle.PROP_SPECIES_LABELS[species])
		_prop_species_right.add_item(HudStyle.PROP_SPECIES_LABELS[species])
	_prop_enabled_check.toggled.connect(_on_prop_enabled_toggled)
	_prop_species_left.item_selected.connect(_on_prop_species_selected.bind(true))
	_prop_species_right.item_selected.connect(_on_prop_species_selected.bind(false))
	_prop_spacing_field.value_changed.connect(_on_prop_spacing_changed)
	_prop_offset_field.value_changed.connect(_on_prop_offset_changed)
	_prop_range_field.value_changed.connect(_on_prop_range_changed)
	_prop_margin_start_field.value_changed.connect(_on_prop_margin_start_changed)
	_prop_margin_end_field.value_changed.connect(_on_prop_margin_end_changed)
	_prop_edge_clear_button.pressed.connect(_on_prop_clear_pressed)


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
# @AI:SIG HudPropBus.prop_override_clear_requested.emit() -> main_ui.gd:_on_prop_override_clear_requested
func _on_prop_clear_pressed() -> void:
	HudPropBus.prop_override_clear_requested.emit()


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
	HudPropBus.prop_settings_changed.emit(settings.copy())


# @AI:BLOCK tags=props,api,state
# @AI:FN <=main_ui.gd:_on_prop_settings_changed ; selected edge/node draft copy, null when nothing is bound
func get_prop_edge_settings() -> SidewalkPropSettings:
	if _prop_edge_settings == null:
		return null
	return _prop_edge_settings.copy()


# @AI:FN <=HudPropBus.prop_context_changed ; rebind the props tab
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
