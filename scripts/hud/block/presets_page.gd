class_name HudPresetsPage
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_presets_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,lane_bus.gd,marking_bus.gd,lane_preset.gd,save_confirm_button.gd|callers=hud.gd|risk=2
#@ai:tags=hud,preset,lane.preset,storage,save,apply,delete,overwrite,confirm,scene
# @AI:INVARIANT dropdown item 0 is the create entry: saving never needs a free slot in advance
# @AI:INVARIANT a delete is a two-step countdown, the first click never deletes
# @AI:INVARIANT the whole card lives in presets_page.tscn: build() only labels, wires and reloads
# The application captures the committed selection on save.
# @AI:BLOCK tags=lane.preset,build,storage,handlers,state

# @AI:VAR scene chrome: section header, collapsible body and fold arrow come from presets_page.tscn
@onready var _header: HBoxContainer = %PresetHeader
@onready var _body: VBoxContainer = %PresetBody
@onready var _arrow: CollapseArrow = %PresetArrow

# @AI:VAR widgets: preset name + save, then preset dropdown + apply / delete
@onready var _preset_name: LineEdit = %PresetName
@onready var _preset_save: SaveConfirmButton = %PresetSave
@onready var _preset_option: OptionButton = %PresetOption
@onready var _preset_apply: Button = %PresetApply
@onready var _preset_delete: SaveConfirmButton = %PresetDelete

# @AI:VAR stored preset list: persistence lives in LanePreset, the page keeps the list
var _presets: Array[LanePreset] = []

# @AI:VAR lazy load flag: the stored list is read on the first show, not at boot
var _loaded := false

var _can_save := false

func build() -> void:
	HudStyle.adopt_collapsible(_header, _body, _arrow, true)
	_preset_option.item_selected.connect(_on_preset_option_selected)
	_preset_apply.pressed.connect(_on_preset_apply_pressed)
	_preset_save.confirmed.connect(_on_preset_save_pressed)
	_preset_delete.confirmed.connect(_on_preset_delete_pressed)
	HudLaneBus.presets_changed.connect(_reload_presets)
	HudLaneBus.lanes_changed.connect(_on_lanes_changed)
	HudLaneBus.lanes_cleared.connect(_on_lanes_cleared)
	visibility_changed.connect(_on_visibility_changed)
	_refresh_preset_buttons()
	_on_visibility_changed()


# @AI:FN <=build, visibility_changed ; read the stored list the first time the card is shown
func _on_visibility_changed() -> void:
	if _loaded or not is_visible_in_tree():
		return
	_loaded = true
	HudLaneBus.presets_requested.emit()


# @AI:FN <=build, save/delete, option switch ; reload the stored list, item 0 = new preset
# @AI:INVARIANT dropdown item 0 is the create entry: saving never needs a free slot in advance
func _reload_presets(presets: Array[LanePreset], select_index: int) -> void:
	if _preset_option == null:
		return
	_abort_preset_confirms()
	_presets = presets.duplicate()
	_is_syncing = true
	_preset_option.clear()
	_preset_option.add_item("+ 新建预设位")
	for preset in _presets:
		_preset_option.add_item(preset.name)
	_preset_option.disabled = false
	_preset_option.select(_preset_position(select_index))
	_preset_name.text = _presets[select_index].name if _selected_preset_index() >= 0 else ""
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
	_preset_save.set_enabled(_can_save)
	_preset_save.set_action("覆盖" if has_preset else "保存", has_preset)
	_preset_apply.disabled = not has_preset or not _can_save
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


func _on_preset_save_pressed() -> void:
	if _can_save:
		var index := _selected_preset_index()
		var preset_name := _preset_name.text.strip_edges()
		if preset_name.is_empty():
			preset_name = _presets[index].name if index >= 0 else "预设 %d" % (_presets.size() + 1)
		HudLaneBus.preset_save_requested.emit(index, preset_name)


# @AI:FN <=preset apply button ; the app writes the preset into the selected edge
# @AI:SIG HudLaneBus.lane_preset_apply_requested.emit(preset) -> main.gd:_on_lane_preset_apply_requested
func _on_preset_apply_pressed() -> void:
	var index := _selected_preset_index()
	if index < 0:
		return
	HudLaneBus.lane_preset_apply_requested.emit(_presets[index])


func _on_preset_delete_pressed() -> void:
	var index := _selected_preset_index()
	if index >= 0:
		HudLaneBus.preset_delete_requested.emit(index)


func _on_lanes_changed(group: LaneGroup, _selected: int) -> void:
	_can_save = group != null and not group.lanes.is_empty()
	_refresh_preset_buttons()


func _on_lanes_cleared() -> void:
	_can_save = false
	_refresh_preset_buttons()
