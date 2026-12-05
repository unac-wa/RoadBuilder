class_name HudMainCardBlock
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_main_card_block|extends=HudBlock|deps=block_base.gd,hud_style.gd,session_bus.gd,marking_bus.gd,build_bus.gd,junction_bus.gd,save_slot.gd,save_confirm_button.gd|callers=hud.gd:reload_saves,hud.gd:set_ui_scale_percent,hud.gd:sync_resolution,hud_main_card.tscn|risk=3
#@ai:tags=hud,main.card,toolbar,tool,help,history,measure,stats,line.options,replace,save.slot,display,resolution,ui.scale,layout.reset
# @AI:INVARIANT the card never writes the graph: every intent leaves through a region bus
# @AI:INVARIANT programmatic widget writes keep _is_syncing set, so mirrors never echo as intent
# @AI:WHY scene bound: hud_main_card.tscn owns every toolbar widget, this block wires and mirrors
# @AI:CHAIN session_bus -> toolbar/history/readouts ; marking_bus -> line options ; build_bus -> replace rows ; junction_bus -> auto junction

# @AI:VAR display presets: canvas_items stretch rescales every preset uniformly
const WINDOW_PRESETS: Array[Vector2i] = [Vector2i(1920, 1080), Vector2i(2560, 1440), Vector2i(3840, 2160)]
const WINDOW_FULLSCREEN_INDEX := 3
const WINDOW_MATCH_TOLERANCE := 8

# @AI:VAR toolbar widgets: help foldout, status mirror, seven tools, history
@onready var _help_toggle: Button = %HelpToggle
@onready var _help_box: VBoxContainer = %HelpBox
@onready var _status_check: CheckBox = %StatusCheck
@onready var _select_button: Button = %SelectButton
@onready var _build_button: Button = %BuildButton
@onready var _delete_button: Button = %DeleteButton
@onready var _line_button: Button = %LineButton
@onready var _split_button: Button = %SplitButton
@onready var _merge_button: Button = %MergeButton
@onready var _cross_button: Button = %CrossButton
@onready var _undo_button: Button = %UndoButton
@onready var _redo_button: Button = %RedoButton

# @AI:VAR readouts: measure text and network counters, then the build gate checkbox
@onready var _measure_label: Label = %MeasureLabel
@onready var _stats_label: Label = %StatsLabel
@onready var _auto_junction_check: CheckBox = %AutoJunctionCheck

# @AI:VAR line tool options: form fills the row, pattern/colour stay narrow
@onready var _line_options_box: VBoxContainer = %LineOptions
@onready var _line_form_option: OptionButton = %LineFormOption
@onready var _line_pattern_option: OptionButton = %LinePatternOption
@onready var _line_color_option: OptionButton = %LineColorOption
@onready var _line_curve_value: Label = %LineCurveValue
@onready var _line_curve_slider: HSlider = %LineCurveSlider

# @AI:VAR replace sub-mode: arm check, target preset and keep width
@onready var _replace_check: CheckBox = %ReplaceCheck
@onready var _replace_option: OptionButton = %ReplaceOption
@onready var _replace_keep_check: CheckBox = %ReplaceKeepCheck

# @AI:VAR display + actions: foldable display section, resolution, ui zoom, reset/clear
@onready var _display_header: HBoxContainer = %DisplaySectionHeader
@onready var _display_body: VBoxContainer = %DisplayBody
@onready var _display_arrow: CollapseArrow = %DisplayArrow
@onready var _resolution_option: OptionButton = %ResolutionOption
@onready var _ui_scale_option: OptionButton = %UiScaleOption
@onready var _reset_button: Button = %ResetButton
@onready var _clear_button: SaveConfirmButton = %ClearButton

# @AI:VAR save slots: built here, name + save, then slot pick + load/delete
var _save_name: LineEdit
var _save_action: SaveConfirmButton
var _save_option: OptionButton
var _save_load_button: Button
var _save_delete: SaveConfirmButton
var _slots: Array[SaveSlot] = []

# @AI:VAR replace preset ids: dropdown index -> stable preset id
var _replace_ids: PackedStringArray = []


# @AI:BLOCK tags=build,wiring
# @AI:FN <=attach ; wire the scene widgets, then create the save block and reorder display last
func build() -> void:
	_wire_toolbar()
	_wire_line_options()
	_wire_replace()
	_wire_actions()
	_wire_display()
	# @AI:VAR save/load block: folded by default, it is a session action like clear/reset
	_make_save_section(self)
	# @AI:WHY moved after the save block: the scene keeps the display section last, save sits above it
	move_child(_display_header, -1)
	move_child(_display_body, -1)
	_connect_buses()


# @AI:FN <=build ; help toggle, status mirror, the seven exclusive tools and history buttons
func _wire_toolbar() -> void:
	_help_toggle.pressed.connect(_on_help_toggled)
	_status_check.toggled.connect(_on_status_check_toggled)
	# @AI:WHY ButtonGroup lives in the scene: the seven tool buttons are already exclusive
	_build_button.pressed.connect(_emit_tool.bind(RoadHUD.Tool.BUILD))
	_select_button.pressed.connect(_emit_tool.bind(RoadHUD.Tool.SELECT))
	_delete_button.pressed.connect(_emit_tool.bind(RoadHUD.Tool.DELETE))
	_split_button.pressed.connect(_emit_tool.bind(RoadHUD.Tool.SPLIT))
	_cross_button.pressed.connect(_emit_tool.bind(RoadHUD.Tool.CROSS))
	_line_button.pressed.connect(_emit_tool.bind(RoadHUD.Tool.LINE))
	_merge_button.pressed.connect(_emit_tool.bind(RoadHUD.Tool.MERGE))
	# @AI:WHY plain buttons, not toggles: undo/redo fire once per click and keep no state
	_undo_button.pressed.connect(func() -> void: hud.session_bus.undo_requested.emit())
	_redo_button.pressed.connect(func() -> void: hud.session_bus.redo_requested.emit())
	_auto_junction_check.toggled.connect(_on_auto_junction_toggled)


# @AI:FN <=build ; line style dropdowns, curve slider and its double click reset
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
	HudStyle.bind_slider_reset(_line_curve_slider, HudStyle.LINE_CURVE_DEFAULT)
	_line_curve_slider.value_changed.connect(_on_line_curve_slider)


# @AI:FN <=build ; replace sub-mode rows, shared with the line options box
func _wire_replace() -> void:
	_replace_check.toggled.connect(_on_replace_toggled)
	_replace_option.item_selected.connect(_on_replace_preset_selected)
	_replace_keep_check.toggled.connect(_on_replace_keep_width_toggled)


# @AI:FN <=build ; reset layout and the destructive clear flow
func _wire_actions() -> void:
	_reset_button.pressed.connect(func() -> void: hud.session_bus.layout_reset_requested.emit())
	# @AI:VAR clear: destructive, so it reuses the countdown + yes/no flow of the save delete button
	_clear_button.set_action("清空路网", true)
	_clear_button.set_action_tooltip("移除全部节点与路段")
	_clear_button.confirmed.connect(func() -> void: hud.session_bus.clear_requested.emit())


# @AI:FN <=build ; display foldout, resolution presets and the ui zoom row
func _wire_display() -> void:
	HudStyle.adopt_collapsible(_display_header, _display_body, _display_arrow, false)
	for preset in WINDOW_PRESETS:
		_resolution_option.add_item("%d × %d" % [preset.x, preset.y])
	_resolution_option.add_item("全屏")
	_resolution_option.item_selected.connect(_on_resolution_selected)
	sync_resolution()
	# @AI:VAR ui zoom: 100% reproduces the 2560x1440 look, canvas scaled so text stays sharp
	for percent in HudStyle.UI_SCALE_OPTIONS:
		_ui_scale_option.add_item("%d %%" % int(percent))
	_ui_scale_option.select(HudStyle.UI_SCALE_OPTIONS.find(HudStyle.UI_SCALE_PERCENT_DEFAULT))
	_ui_scale_option.item_selected.connect(_on_ui_scale_selected)


# @AI:FN <=build ; emit side of the buses plus the data layer mirrors
func _connect_buses() -> void:
	hud.session_bus.tool_state_changed.connect(_on_tool_state_changed)
	hud.session_bus.history_state_changed.connect(_on_history_state_changed)
	hud.session_bus.measure_changed.connect(_on_measure_changed)
	hud.session_bus.stats_changed.connect(_on_stats_changed)
	hud.session_bus.status_visible_changed.connect(_on_status_visible_changed)
	hud.marking_bus.line_curve_state_changed.connect(_on_line_curve_state_changed)
	hud.build_bus.replace_mode_state_changed.connect(_on_replace_mode_state_changed)
	hud.build_bus.road_presets_changed.connect(_on_road_presets_changed)
	hud.junction_bus.auto_junction_state_changed.connect(_on_auto_junction_state_changed)


# @AI:BLOCK tags=tool,toolbar
# @AI:FN <=tool button pressed ; single writer of the toolbar visuals, then one bus emit
func _emit_tool(tool: int) -> void:
	if _is_syncing:
		return
	_sync_tool_visuals(tool)
	hud.session_bus.tool_changed.emit(tool)


# @AI:FN <=_emit_tool, session_bus.tool_state_changed ; buttons, build gate and line options
func _sync_tool_visuals(tool: int) -> void:
	_build_button.set_pressed_no_signal(tool == RoadHUD.Tool.BUILD)
	_select_button.set_pressed_no_signal(tool == RoadHUD.Tool.SELECT)
	_delete_button.set_pressed_no_signal(tool == RoadHUD.Tool.DELETE)
	_split_button.set_pressed_no_signal(tool == RoadHUD.Tool.SPLIT)
	_cross_button.set_pressed_no_signal(tool == RoadHUD.Tool.CROSS)
	_line_button.set_pressed_no_signal(tool == RoadHUD.Tool.LINE)
	_merge_button.set_pressed_no_signal(tool == RoadHUD.Tool.MERGE)
	_auto_junction_check.visible = tool == RoadHUD.Tool.BUILD
	_line_options_box.visible = tool == RoadHUD.Tool.LINE


# @AI:FN <=session_bus.tool_state_changed ; mirror the active tool without an echo
func _on_tool_state_changed(tool: int) -> void:
	_is_syncing = true
	_sync_tool_visuals(tool)
	_is_syncing = false


# @AI:BLOCK tags=help,status,history,readouts
# @AI:FN <=help toggle button ; fold the shortcut cheatsheet in and out
func _on_help_toggled() -> void:
	_help_box.visible = _help_toggle.button_pressed


# @AI:FN <=status check ; emit the intent, then persist the choice
func _on_status_check_toggled(on: bool) -> void:
	if _is_syncing:
		return
	hud.session_bus.status_visible_changed.emit(on)
	hud.persist_layout()


# @AI:FN <=session_bus.status_visible_changed ; mirror the check, persistence stays in the shell
func _on_status_visible_changed(on: bool) -> void:
	_is_syncing = true
	_status_check.set_pressed_no_signal(on)
	_is_syncing = false


# @AI:FN <=session_bus.history_state_changed ; the history stacks own the button state
func _on_history_state_changed(can_undo: bool, can_redo: bool) -> void:
	_undo_button.disabled = not can_undo
	_redo_button.disabled = not can_redo


# @AI:FN <=session_bus.measure_changed ; empty text hides the readout, same text is skipped
func _on_measure_changed(text: String) -> void:
	_measure_label.visible = not text.is_empty()
	if _measure_label.text != text:
		_measure_label.text = text


# @AI:FN <=session_bus.stats_changed ; same text is skipped, empty never hides
func _on_stats_changed(text: String) -> void:
	if _stats_label.text != text:
		_stats_label.text = text


# @AI:FN <=auto junction checkbox ; gated emit, the data layer owns the flag
func _on_auto_junction_toggled(on: bool) -> void:
	if _is_syncing:
		return
	hud.junction_bus.auto_junction_toggled.emit(on)


# @AI:FN <=junction_bus.auto_junction_state_changed ; mirror the flag without an echo
func _on_auto_junction_state_changed(on: bool) -> void:
	_is_syncing = true
	_auto_junction_check.set_pressed_no_signal(on)
	_is_syncing = false


# @AI:BLOCK tags=line.options
# @AI:FN <=line form OptionButton ; index == RoadEdge.MarkingForm
func _on_line_form_selected(index: int) -> void:
	if _is_syncing:
		return
	hud.marking_bus.line_form_changed.emit(index)


# @AI:FN <=line pattern OptionButton ; index == RoadEdge.MarkingPattern
func _on_line_pattern_selected(index: int) -> void:
	if _is_syncing:
		return
	hud.marking_bus.line_pattern_changed.emit(index)


# @AI:FN <=line colour OptionButton ; index == RoadEdge.MarkingColor
func _on_line_color_selected(index: int) -> void:
	if _is_syncing:
		return
	hud.marking_bus.line_color_changed.emit(index)


# @AI:FN <=line curve slider ; percent of the chord used by the bezier handles
func _on_line_curve_slider(value: float) -> void:
	_line_curve_value.text = "%d %%" % int(value)
	if _is_syncing:
		return
	hud.marking_bus.line_curve_changed.emit(value)


# @AI:FN <=marking_bus.line_curve_state_changed ; mirror the percent without an echo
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
	hud.build_bus.replace_mode_toggled.emit(on)


# @AI:FN <=replace dropdown ; index -> stable preset id
func _on_replace_preset_selected(index: int) -> void:
	if _is_syncing or index < 0 or index >= _replace_ids.size():
		return
	hud.build_bus.replace_preset_selected.emit(_replace_ids[index])


# @AI:FN <=keep width check ; width stays, only lanes and markings change
func _on_replace_keep_width_toggled(on: bool) -> void:
	if _is_syncing:
		return
	hud.build_bus.replace_keep_width_toggled.emit(on)


# @AI:FN <=build_bus.replace_mode_state_changed ; mirror the check without an echo
func _on_replace_mode_state_changed(on: bool) -> void:
	_is_syncing = true
	_replace_check.set_pressed_no_signal(on)
	_is_syncing = false


# @AI:FN <=build_bus.road_presets_changed ; replace dropdown mirrors the live preset rows
func _on_road_presets_changed(presets: Array) -> void:
	_replace_option.clear()
	_replace_ids.clear()
	for preset in presets:
		_replace_option.add_item(preset.name)
		_replace_ids.append(preset.id)


# @AI:BLOCK tags=display,window,scale
# @AI:FN <=ui scale dropdown ; the shell rescales the canvas, owner of the zoom percent
func _on_ui_scale_selected(index: int) -> void:
	if index < 0 or index >= HudStyle.UI_SCALE_OPTIONS.size():
		return
	hud.apply_ui_scale(HudStyle.UI_SCALE_OPTIONS[index])


# @AI:FN <=hud.gd:_apply_ui_scale_percent ; mirror the zoom row without triggering a change
func set_ui_scale_percent(percent: float) -> void:
	if _ui_scale_option == null:
		return
	var clamped := clampf(percent, HudStyle.UI_SCALE_OPTIONS[0], HudStyle.UI_SCALE_OPTIONS[HudStyle.UI_SCALE_OPTIONS.size() - 1])
	var best := 0
	for i in HudStyle.UI_SCALE_OPTIONS.size():
		if absf(HudStyle.UI_SCALE_OPTIONS[i] - clamped) < absf(HudStyle.UI_SCALE_OPTIONS[best] - clamped):
			best = i
	_ui_scale_option.select(best)


# @AI:FN <=resolution dropdown ; resize + centre, the last entry is full screen
func _on_resolution_selected(index: int) -> void:
	var window := get_window()
	if index >= WINDOW_PRESETS.size():
		window.mode = Window.MODE_FULLSCREEN
		sync_resolution()
		return
	if window.mode != Window.MODE_WINDOWED:
		window.mode = Window.MODE_WINDOWED
	var target := WINDOW_PRESETS[index]
	DisplayServer.window_set_size(target)
	var screen := DisplayServer.screen_get_size()
	DisplayServer.window_set_position((screen - target) / 2)
	sync_resolution()


# @AI:FN <=hud.gd:_on_window_resized, _wire_display ; mirror the live window size
func sync_resolution() -> void:
	if _resolution_option == null:
		return
	if get_window().mode == Window.MODE_FULLSCREEN:
		_resolution_option.select(WINDOW_FULLSCREEN_INDEX)
		return
	var window_size := DisplayServer.window_get_size()
	for i in WINDOW_PRESETS.size():
		var preset := WINDOW_PRESETS[i]
		if absi(window_size.x - preset.x) <= WINDOW_MATCH_TOLERANCE and absi(window_size.y - preset.y) <= WINDOW_MATCH_TOLERANCE:
			_resolution_option.select(i)
			return
	_resolution_option.select(-1)


# @AI:BLOCK tags=save.slot,storage
# @AI:FN <=build ; collapsible slot block: name + save, then slot pick + load/delete
func _make_save_section(parent: Control) -> void:
	var body := HudStyle.collapsible_section(parent, "存档 / 读档", null, false)
	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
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
	slot_row.add_theme_constant_override("separation", HudStyle.LANE_ROW_SEPARATION)
	body.add_child(slot_row)
	_save_option = OptionButton.new()
	_save_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_save_option.fit_to_longest_item = false
	_save_option.clip_text = true
	slot_row.add_child(_save_option)
	_save_option.item_selected.connect(_on_save_option_selected)
	_save_load_button = Button.new()
	_save_load_button.text = "读取"
	_save_load_button.custom_minimum_size = Vector2(HudStyle.PRESET_BUTTON_WIDTH, 0.0)
	slot_row.add_child(_save_load_button)
	_save_load_button.pressed.connect(_on_load_pressed)
	# @AI:VAR delete: countdown then yes/no, the first click never deletes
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
	hud.session_bus.save_requested.emit(_selected_slot_index(), _save_name.text.strip_edges())


# @AI:FN <=load button ; main rebuilds graph + defaults + camera + gates
func _on_load_pressed() -> void:
	if _is_syncing:
		return
	var slot_index := _selected_slot_index()
	if slot_index > 0:
		hud.session_bus.load_requested.emit(slot_index)


# @AI:FN <=_save_delete confirmed ; main erases the section once the user pressed yes
func _on_slot_delete_pressed() -> void:
	if _is_syncing:
		return
	var slot_index := _selected_slot_index()
	if slot_index > 0:
		hud.session_bus.slot_delete_requested.emit(slot_index)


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
