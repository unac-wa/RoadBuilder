class_name HudPresetsPage
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_presets_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,lane_bus.gd,marking_bus.gd,lane_preset.gd,save_confirm_button.gd|callers=hud.gd|risk=2
#@ai:tags=hud,preset,lane.preset,storage,save,apply,delete,overwrite,confirm
# @AI:INVARIANT dropdown item 0 is the create entry: saving never needs a free slot in advance
# @AI:INVARIANT a delete is a two-step countdown, the first click never deletes
# @AI:WHY no lane page reference: lanes, speeds and markings arrive through the two region buses
# @AI:BLOCK tags=lane.preset,build,storage,handlers,state

# @AI:VAR stored preset list: persistence lives in LanePreset, the page keeps the list
var _presets: Array[LanePreset] = []

# @AI:VAR selected edge mirror, pushed by lane_bus and marking_bus
var _lanes: Array[Lane] = []
var _lane_speeds: PackedInt32Array = []
var _forms: Dictionary = {}
var _patterns: Dictionary = {}
var _colors: Dictionary = {}

# @AI:VAR widgets: preset name + save, then preset dropdown + apply / delete
var _preset_name: LineEdit
var _preset_save: SaveConfirmButton
var _preset_option: OptionButton
var _preset_apply: Button
var _preset_delete: SaveConfirmButton


# @AI:FN <=block_base.gd:attach ; build the card, then wire the two source buses
func build() -> void:
	var preset_body := HudStyle.collapsible_section(self, "车道组预设")
	_build_name_row(preset_body)
	_build_list_row(preset_body)
	_reload_presets()
	hud.lane_bus.lanes_changed.connect(_on_lanes_changed)
	hud.lane_bus.lanes_cleared.connect(_on_lanes_cleared)
	hud.lane_bus.lane_speeds_changed.connect(_on_lane_speeds_changed)
	hud.marking_bus.markings_changed.connect(_on_markings_changed)


# @AI:FN <=build ; name field plus the save/overwrite button
func _build_name_row(parent: VBoxContainer) -> void:
	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	parent.add_child(name_row)
	_preset_name = LineEdit.new()
	_preset_name.placeholder_text = "预设名称"
	_preset_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_row.add_child(_preset_name)
	_preset_save = SaveConfirmButton.new()
	_preset_save.set_action_tooltip("保存为新预设\n选中已有预设时变为覆盖")
	name_row.add_child(_preset_save)
	_preset_save.confirmed.connect(_on_preset_save_pressed)


# @AI:FN <=build ; preset dropdown + apply + confirmed delete
func _build_list_row(parent: VBoxContainer) -> void:
	var preset_row := HBoxContainer.new()
	preset_row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	parent.add_child(preset_row)
	_preset_option = OptionButton.new()
	_preset_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preset_option.fit_to_longest_item = false
	_preset_option.clip_text = true
	preset_row.add_child(_preset_option)
	_preset_option.item_selected.connect(_on_preset_option_selected)
	_preset_apply = Button.new()
	_preset_apply.text = "应用"
	_preset_apply.custom_minimum_size = Vector2(HudStyle.PRESET_BUTTON_WIDTH, 0.0)
	preset_row.add_child(_preset_apply)
	_preset_delete = SaveConfirmButton.new()
	_preset_delete.set_action("删除", true)
	_preset_delete.set_action_tooltip("删除选中预设")
	preset_row.add_child(_preset_delete)
	_preset_apply.pressed.connect(_on_preset_apply_pressed)
	_preset_delete.confirmed.connect(_on_preset_delete_pressed)


# @AI:FN <=build, save/delete, option switch ; reload the stored list, item 0 = new preset
# @AI:INVARIANT dropdown item 0 is the create entry: saving never needs a free slot in advance
func _reload_presets(select_index: int = -1) -> void:
	if _preset_option == null:
		return
	_abort_preset_confirms()
	_presets = LanePreset.load_all()
	_is_syncing = true
	_preset_option.clear()
	_preset_option.add_item("+ 新建预设位")
	for preset in _presets:
		_preset_option.add_item(preset.name)
	_preset_option.disabled = false
	_preset_option.select(_preset_position(select_index))
	_is_syncing = false
	_refresh_preset_buttons()


# @AI:FN <=_reload_presets ; dropdown position of a preset index, 0 for the create entry
func _preset_position(preset_index: int) -> int:
	if preset_index < 0 or preset_index >= _presets.size():
		return 0
	return preset_index + 1


# @AI:FN <=save/apply/delete handlers ; -1 = create entry
func _selected_preset_index() -> int:
	var position := _preset_option.selected
	if position <= 0 or position > _presets.size():
		return -1
	return position - 1


# @AI:FN <=lanes change, _reload_presets, option switch ; saved edge + picked preset
func _refresh_preset_buttons() -> void:
	if _preset_save == null:
		return
	var has_preset := _selected_preset_index() >= 0
	_preset_save.set_enabled(not _lanes.is_empty())
	_preset_save.set_action("覆盖" if has_preset else "保存", has_preset)
	_preset_apply.disabled = not has_preset
	_preset_delete.set_enabled(has_preset)
	if not has_preset:
		_abort_preset_confirms()


# @AI:FN <=_reload_presets, option switch ; drop pending confirms
func _abort_preset_confirms() -> void:
	if _preset_save != null:
		_preset_save.abort()
	if _preset_delete != null:
		_preset_delete.abort()


# @AI:FN <=preset dropdown ; switching presets aborts pending confirms and mirrors the name
func _on_preset_option_selected(_position: int) -> void:
	if _is_syncing:
		return
	_abort_preset_confirms()
	var index := _selected_preset_index()
	_preset_name.text = _presets[index].name if index >= 0 else ""
	_refresh_preset_buttons()


# @AI:FN <=preset save button ; snapshot the mirrored edge, overwrite replaces in place
func _on_preset_save_pressed() -> void:
	if _lanes.is_empty():
		return
	var index := _selected_preset_index()
	var typed := _preset_name.text.strip_edges()
	var preset := LanePreset.new()
	if index >= 0 and not typed.is_empty():
		preset.name = typed
	elif index >= 0:
		# @AI:WHY empty field on overwrite: keep the stored name instead of a placeholder
		preset.name = _presets[index].name
	for lane in _lanes:
		preset.lanes.append(lane.copy())
	preset.speeds = _lane_speeds.duplicate()
	preset.forms = _forms.duplicate()
	preset.patterns = _patterns.duplicate()
	preset.colors = _colors.duplicate()
	if preset.name.is_empty():
		preset.name = "预设 %d" % (_presets.size() + 1)
	if index >= 0:
		_presets[index] = preset
	else:
		_presets.append(preset)
		index = _presets.size() - 1
	LanePreset.save_all(_presets)
	_preset_name.text = ""
	_reload_presets(index)


# @AI:FN <=preset apply button ; the app writes the preset into the selected edge
# @AI:SIG lane_bus.lane_preset_apply_requested.emit(preset) -> main.gd:_on_lane_preset_apply_requested
func _on_preset_apply_pressed() -> void:
	var index := _selected_preset_index()
	if index < 0:
		return
	hud.lane_bus.lane_preset_apply_requested.emit(_presets[index])


# @AI:FN <=delete confirmed ; drop by index and rewrite the whole file
func _on_preset_delete_pressed() -> void:
	var index := _selected_preset_index()
	if index < 0:
		return
	_presets.remove_at(index)
	LanePreset.save_all(_presets)
	_reload_presets(clampi(index, 0, maxi(_presets.size() - 1, 0)))


# @AI:BLOCK tags=lane.preset,state
# @AI:FN <=lane_bus.lanes_changed ; owned lane copy + speeds keep saving local to this page
func _on_lanes_changed(group: LaneGroup, _selected: int) -> void:
	_lanes.clear()
	_lane_speeds.clear()
	if group != null:
		for lane in group.lanes:
			_lanes.append(lane.copy())
		_lane_speeds = group.speed_limits.duplicate()
	_refresh_preset_buttons()


# @AI:FN <=lane_bus.lanes_cleared ; no road selected, saving greys out
func _on_lanes_cleared() -> void:
	_lanes.clear()
	_lane_speeds.clear()
	_refresh_preset_buttons()


# @AI:FN <=lane_bus.lane_speeds_changed ; group speed edit reaches the preset snapshot
func _on_lane_speeds_changed(speeds: PackedInt32Array) -> void:
	_lane_speeds = speeds.duplicate()


# @AI:FN <=marking_bus.markings_changed ; sparse marking overrides ride along with the preset
func _on_markings_changed(forms: Dictionary, patterns: Dictionary, colors: Dictionary, _lane_count: int, _crosswalk_a: bool, _crosswalk_b: bool) -> void:
	_forms = forms.duplicate()
	_patterns = patterns.duplicate()
	_colors = colors.duplicate()
