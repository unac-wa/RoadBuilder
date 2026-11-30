class_name RoadHUDEditor
extends RoadHUDJunctionPanel

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part4_storage|extends=hud_junction_panel.gd|deps=hud_junction_panel.gd,hud_base.gd,lane.gd,lane_preset.gd,save_slot.gd,save_confirm_button.gd|callers=main.gd,main_ui.gd|next=hud_lane_panel.gd|risk=2
#@ai:split=part4/7|next=hud_lane_panel.gd
#@ai:tags=hud,lane.preset,save.slot,storage,preset,slot,overwrite,confirm
# @AI:INVARIANT dropdown item 0 is the create entry: saving never needs a free slot in advance
# @AI:INVARIANT a confirmed delete is a two-step countdown, the first click never deletes
# @AI:WHY part 4 owns persistent storage UI only: lane presets and save slots
# @AI:BLOCK tags=lane.preset,save.slot,storage


func _build_preset_panel(preset_page: VBoxContainer) -> void:
	# @AI:VAR lane preset editor: lives in its own tab, item 0 = new preset, save swaps to overwrite
	var preset_body := _collapsible_section(preset_page, "车道组预设")
	var preset_name_row := HBoxContainer.new()
	preset_name_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	preset_body.add_child(preset_name_row)
	_preset_name = LineEdit.new()
	_preset_name.placeholder_text = "预设名称"
	_preset_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preset_name_row.add_child(_preset_name)
	_preset_save = SaveConfirmButton.new()
	_preset_save.set_action_tooltip("保存为新预设\n选中已有预设时变为覆盖")
	preset_name_row.add_child(_preset_save)
	_preset_save.confirmed.connect(_on_preset_save_pressed)
	var preset_row := HBoxContainer.new()
	preset_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	preset_body.add_child(preset_row)
	_preset_option = OptionButton.new()
	_preset_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_preset_option.fit_to_longest_item = false
	_preset_option.clip_text = true
	preset_row.add_child(_preset_option)
	_preset_option.item_selected.connect(_on_preset_option_selected)
	_preset_apply = Button.new()
	_preset_apply.text = "应用"
	_preset_apply.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	preset_row.add_child(_preset_apply)
	_preset_delete = SaveConfirmButton.new()
	_preset_delete.set_action("删除", true)
	_preset_delete.set_action_tooltip("删除选中预设")
	preset_row.add_child(_preset_delete)
	_preset_apply.pressed.connect(_on_preset_apply_pressed)
	_preset_delete.confirmed.connect(_on_preset_delete_pressed)
	_reload_presets()


# @AI:BLOCK tags=lane.preset,storage
# @AI:FN <=_ready, save/delete, option switch ; reload the stored list, item 0 = new preset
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


# @AI:FN <=_on_preset_save_pressed, _on_preset_apply_pressed, _on_preset_delete_pressed ; -1 = create entry
func _selected_preset_index() -> int:
	var position := _preset_option.selected
	if position <= 0 or position > _presets.size():
		return -1
	return position - 1


# @AI:FN <=_refresh_lane_controls, _reload_presets, _on_preset_option_selected ; saved edge + picked preset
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


# @AI:FN <=_reload_presets, _on_preset_option_selected ; drop pending confirms
func _abort_preset_confirms() -> void:
	if _preset_save != null:
		_preset_save.abort()
	if _preset_delete != null:
		_preset_delete.abort()


# @AI:FN <=preset dropdown ; switching presets aborts pending confirms and mirrors the stored name
func _on_preset_option_selected(_position: int) -> void:
	if _is_syncing:
		return
	_abort_preset_confirms()
	var index := _selected_preset_index()
	_preset_name.text = _presets[index].name if index >= 0 else ""
	_refresh_preset_buttons()


# @AI:FN <=preset save button ; snapshot the HUD mirror, overwrite replaces the picked preset in place
func _on_preset_save_pressed() -> void:
	if _lanes.is_empty():
		return
	var index := _selected_preset_index()
	var typed := _preset_name.text.strip_edges()
	var preset := LanePreset.new()
	if index >= 0 and not typed.is_empty():
		preset.name = typed
	elif index >= 0:
		preset.name = _presets[index].name
		# @AI:WHY empty field on overwrite: keep the stored name instead of renaming to a placeholder
	for lane in _lanes:
		preset.lanes.append(lane.copy())
	preset.speeds = _lane_speeds.duplicate()
	preset.forms = _marking_forms.duplicate()
	preset.patterns = _marking_patterns.duplicate()
	preset.colors = _marking_colors.duplicate()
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


# @AI:FN <=preset apply button ; main writes the preset into the selected edge
func _on_preset_apply_pressed() -> void:
	var index := _selected_preset_index()
	if index < 0:
		return
	lane_preset_apply_requested.emit(_presets[index])


# @AI:FN <=_preset_delete confirmed ; drop by index and rewrite the whole file
func _on_preset_delete_pressed() -> void:
	var index := _selected_preset_index()
	if index < 0:
		return
	_presets.remove_at(index)
	LanePreset.save_all(_presets)
	_reload_presets(clampi(index, 0, maxi(_presets.size() - 1, 0)))


# @AI:BLOCK tags=save.slot,storage,new.slot
# @AI:FN <=hud.gd:_ready ; collapsible slot block: name + save, then slot pick + load/delete
func _make_save_section(parent: VBoxContainer) -> void:
	var body := _collapsible_section(parent, "存档 / 读档", null, false)
	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	body.add_child(name_row)
	_save_name = LineEdit.new()
	_save_name.placeholder_text = "存档名称"
	_save_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	name_row.add_child(_save_name)
	# @AI:VAR save/overwrite: plain save commits at once, overwrite asks for the confirm flow
	_save_action = SaveConfirmButton.new()
	_save_action.set_action_tooltip("保存为新档位\n选中已有档位时变为覆盖")
	name_row.add_child(_save_action)
	_save_action.confirmed.connect(_on_save_pressed)
	var slot_row := HBoxContainer.new()
	slot_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	body.add_child(slot_row)
	_save_option = OptionButton.new()
	_save_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_save_option.fit_to_longest_item = false
	_save_option.clip_text = true
	slot_row.add_child(_save_option)
	_save_option.item_selected.connect(_on_save_option_selected)
	_save_load_button = Button.new()
	_save_load_button.text = "读取"
	_save_load_button.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	slot_row.add_child(_save_load_button)
	_save_load_button.pressed.connect(_on_load_pressed)
	# @AI:VAR delete: countdown 2..1 then yes/no, the first click never deletes
	_save_delete = SaveConfirmButton.new()
	_save_delete.set_action("删除", true)
	_save_delete.set_action_tooltip("删除选中档位")
	slot_row.add_child(_save_delete)
	_save_delete.confirmed.connect(_on_slot_delete_pressed)
	reload_saves()


# @AI:FN <=_make_save_section, main_ui save/delete handlers ; rebuild the dropdown, item 0 = new slot
# @AI:INVARIANT dropdown item 0 is the create entry: saving never needs a free slot in advance
func reload_saves(select_index: int = -1) -> void:
	if _save_option == null:
		return
	_abort_confirms()
	_is_syncing = true
	_slots = SaveSlot.list_all()
	_save_option.clear()
	_save_option.add_item("+ 新建存档位")
	for slot in _slots:
		_save_option.add_item(slot.name)
		_save_option.set_item_tooltip(_save_option.item_count - 1, "档位 %d · %d 节点 %d 路段" % [slot.index, slot.node_count, slot.edge_count])
	_save_option.select(_slot_position(select_index))
	_is_syncing = false
	_refresh_save_buttons()


# @AI:FN <=reload_saves ; dropdown position of a slot id, 0 for the create entry
func _slot_position(slot_index: int) -> int:
	for i in _slots.size():
		if _slots[i].index == slot_index:
			return i + 1
	return 0


# @AI:FN <=_on_save_pressed, _on_load_pressed, _on_slot_delete_pressed, _refresh_save_buttons ; 0 = create entry
func _selected_slot_index() -> int:
	var position := _save_option.selected
	if position <= 0 or position > _slots.size():
		return 0
	return _slots[position - 1].index


# @AI:FN <=_on_save_option_selected ; the picked slot row, null on the create entry
func _selected_slot() -> SaveSlot:
	var slot_index := _selected_slot_index()
	if slot_index <= 0:
		return null
	for slot in _slots:
		if slot.index == slot_index:
			return slot
	return null


# @AI:FN <=reload_saves, _on_save_option_selected ; an existing slot swaps save to overwrite
func _refresh_save_buttons() -> void:
	if _save_action == null:
		return
	var has_slot := _selected_slot_index() > 0
	_save_action.set_action("覆盖" if has_slot else "保存", has_slot)
	_save_load_button.disabled = not has_slot
	_save_delete.set_enabled(has_slot)
	if not has_slot:
		_abort_confirms()


# @AI:FN <=_save_action confirmed ; new slot commits at once, overwrite only after yes
func _on_save_pressed() -> void:
	if _is_syncing:
		return
	save_requested.emit(_selected_slot_index(), _save_name.text.strip_edges())


# @AI:FN <=load button ; main rebuilds graph + defaults + camera + gates
func _on_load_pressed() -> void:
	if _is_syncing:
		return
	var slot_index := _selected_slot_index()
	if slot_index > 0:
		load_requested.emit(slot_index)


# @AI:FN <=_save_delete confirmed ; main erases the section once the user pressed yes
func _on_slot_delete_pressed() -> void:
	if _is_syncing:
		return
	var slot_index := _selected_slot_index()
	if slot_index > 0:
		slot_delete_requested.emit(slot_index)


# @AI:FN <=reload_saves, _on_save_option_selected, _refresh_save_buttons ; drop pending confirms
func _abort_confirms() -> void:
	if _save_action != null:
		_save_action.abort()
	if _save_delete != null:
		_save_delete.abort()


# @AI:FN <=slot dropdown ; switching slots aborts pending confirms and mirrors the base name
func _on_save_option_selected(_position: int) -> void:
	if _is_syncing:
		return
	_abort_confirms()
	var slot := _selected_slot()
	# @AI:WHY base name only: the date suffix is storage metadata, editing it back in would stack dates
	_save_name.text = slot.name.get_slice(SaveSlot.NAME_SEPARATOR, 0).strip_edges() if slot != null else ""
	_refresh_save_buttons()


# @AI:FN <=main_ui.gd:_on_load_requested ; restore the build gate without emitting
func set_auto_junction(on: bool) -> void:
	_is_syncing = true
	_auto_junction_check.button_pressed = on
	_is_syncing = false
