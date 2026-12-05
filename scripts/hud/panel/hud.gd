class_name RoadHUD
extends RoadHUDPropPanel

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part7_shell|extends=hud_prop_panel.gd|deps=hud_prop_panel.gd,hud_lane_panel.gd,hud_marking_panel.gd,hud_junction_panel.gd,hud_editor.gd,hud_base.gd,ui_theme.gd,hud.tscn,hud_main_card.tscn,hud_inspector_card.tscn,collapse_arrow.gd,save_confirm_button.gd|callers=main.gd,main_ui.gd,main_base.gd|next=none|risk=3
#@ai:split=part7/7|next=none
#@ai:tags=hud,panel,scene.bind,toolbar,selection,window,resolution,ui.scale,status.bar,help,history,measure,stats,ready,orchestrator
# @AI:CHAIN hud_base.gd -> hud_marking_panel.gd -> hud_junction_panel.gd -> hud_editor.gd -> hud_lane_panel.gd -> hud_prop_panel.gd -> hud.gd
# @AI:INVARIANT full HUD invariant list + palette live in hud_base.gd (part 1)
# @AI:INVARIANT hud.tscn owns every shell widget: this file binds nodes and wires signals only
# @AI:CONSTRAINT _ready only orchestrates: bind scene, wire signals, then hand each page to its part
# @AI:CONSTRAINT a part may call only itself or an earlier part; this shell may call them all

# @AI:VAR display presets: canvas_items stretch rescales every preset uniformly
# @AI:VAR ui scale row: percent slider x auto fit, 100% == the 2560x1440 look
const WINDOW_PRESETS: Array[Vector2i] = [Vector2i(1920, 1080), Vector2i(2560, 1440), Vector2i(3840, 2160)]
const WINDOW_FULLSCREEN_INDEX := 3
const WINDOW_MATCH_TOLERANCE := 8

# @AI:VAR scene shell: root, stack, card content and the radial wheel come from hud.tscn
var _root: Control
var _main_card: HudCard
var _main_content: VBoxContainer

# @AI:VAR toolbar foldouts: shortcut cheatsheet and display section, both folded by default
var _help_toggle: Button
var _help_box: VBoxContainer
var _display_header: HBoxContainer
var _display_body: VBoxContainer
var _display_arrow: CollapseArrow

# @AI:VAR window size dropdown, mirrors the live window
var _resolution_option: OptionButton

# @AI:VAR inspector pages: one per Tab, each body stays empty until its owning part fills it
var _surface_page: VBoxContainer
var _markings_page: VBoxContainer
var _props_page: VBoxContainer
var _presets_page: VBoxContainer
var _junction_page: VBoxContainer
var _signal_page: VBoxContainer


# @AI:BLOCK tags=ready,orchestrator
# @AI:FN =>main.gd:_ready via the hud.tscn instance ; binds the scene, no tree building
func _ready() -> void:
	_bind_nodes()
	# @AI:WHY default on: the scene must show street trees before the card is touched
	prop_settings.enabled = true
	prop_settings.left.species = PropSideSettings.Species.BROADLEAF
	prop_settings.right.species = PropSideSettings.Species.BROADLEAF
	# @AI:WHY root ignores mouse so 3D tools still receive orbit/wheel outside the panel
	_root.theme = UITheme.build()
	_main_card = _adopt_card(%MainCard as PanelContainer, CARD_MAIN)
	_prop_card = _adopt_card(%InspectorCard as PanelContainer, CARD_ROAD)
	_main_content = _main_card.content
	_bind_inspector()
	_wire_nodes()
	# @AI:VAR display presets folded by default: canvas_items stretch scales every preset uniformly
	_adopt_collapsible(_display_header, _display_body, _display_arrow, false)

	# @AI:VAR bottom status pill: replaces the old info block inside the main card
	_make_status_bar(_stack)
	# @AI:VAR perf readout: fixed top right FPS + vehicle count
	_make_perf_readout(_stack)
	# @AI:VAR bottom build bar: modes, constraints and preset cards, build tool only
	_make_build_bar(_stack)
	_fill_replace_presets()
	# @AI:VAR eyedropper entry: round floating button bottom left, outside the hideable stack
	_make_eyedropper_button(_root)
	# @AI:VAR paint quick editor: smaller floating panel, drag it by its blank area
	_build_marking_popup(_stack, _card_style())
	# @AI:VAR radial wheel: last child of root so it paints above every card
	_root.move_child(radial_menu, -1)

	# @AI:VAR save/load block: folded by default, it is a session action like clear/reset
	_make_save_section(_main_content)
	# @AI:WHY moved after the save block: the scene keeps the display section last, save sits above it
	_main_content.move_child(_display_header, -1)
	_main_content.move_child(_display_body, -1)

	# @AI:WHY free cards have no container: seed each rect from its own content minimum
	_update_card_scrolls()
	_load_layout()
	_layout_status()

	get_window().size_changed.connect(_on_window_resized)
	_update_hud_scale()


# @AI:BLOCK tags=scene.bind
# @AI:FN <=_ready ; take every shell widget from hud.tscn, nothing is created here
# @AI:WHY % inside a card scene: the unique node lookup runs from the card content, its owner scope
func _bind_nodes() -> void:
	_root = %HUDRoot as Control
	_stack = %HUDStack as Control
	_hide_button = %HideButton as Button
	radial_menu = %RadialMenu as RoadRadialMenu

	var main_box := (%MainCard as PanelContainer).get_node("Body/Scroll/Content")
	_help_toggle = main_box.get_node("%HelpToggle") as Button
	_help_box = main_box.get_node("%HelpBox") as VBoxContainer
	_status_check = main_box.get_node("%StatusCheck") as CheckBox
	_select_button = main_box.get_node("%SelectButton") as Button
	_build_button = main_box.get_node("%BuildButton") as Button
	_delete_button = main_box.get_node("%DeleteButton") as Button
	_line_button = main_box.get_node("%LineButton") as Button
	_split_button = main_box.get_node("%SplitButton") as Button
	_merge_button = main_box.get_node("%MergeButton") as Button
	_cross_button = main_box.get_node("%CrossButton") as Button
	_undo_button = main_box.get_node("%UndoButton") as Button
	_redo_button = main_box.get_node("%RedoButton") as Button
	_measure_label = main_box.get_node("%MeasureLabel") as Label
	_stats_label = main_box.get_node("%StatsLabel") as Label
	_auto_junction_check = main_box.get_node("%AutoJunctionCheck") as CheckBox
	_line_options_box = main_box.get_node("%LineOptions") as VBoxContainer
	_line_form_option = main_box.get_node("%LineFormOption") as OptionButton
	_line_pattern_option = main_box.get_node("%LinePatternOption") as OptionButton
	_line_color_option = main_box.get_node("%LineColorOption") as OptionButton
	_line_curve_value = main_box.get_node("%LineCurveValue") as Label
	_line_curve_slider = main_box.get_node("%LineCurveSlider") as HSlider
	_replace_check = main_box.get_node("%ReplaceCheck") as CheckBox
	_replace_option = main_box.get_node("%ReplaceOption") as OptionButton
	_replace_keep_check = main_box.get_node("%ReplaceKeepCheck") as CheckBox
	_display_header = main_box.get_node("%DisplaySectionHeader") as HBoxContainer
	_display_body = main_box.get_node("%DisplayBody") as VBoxContainer
	_display_arrow = main_box.get_node("%DisplayArrow") as CollapseArrow
	_resolution_option = main_box.get_node("%ResolutionOption") as OptionButton
	_ui_scale_option = main_box.get_node("%UiScaleOption") as OptionButton

	var inspector_box := (%InspectorCard as PanelContainer).get_node("Body/Scroll/Content")
	_lane_width_lock = inspector_box.get_node("%LaneWidthLock") as LockButton
	_width_field = inspector_box.get_node("%WidthField") as DragNumber
	_sidewalk_left_field = inspector_box.get_node("%SidewalkLeftField") as DragNumber
	_sidewalk_right_field = inspector_box.get_node("%SidewalkRightField") as DragNumber
	_stop_solid_field = inspector_box.get_node("%StopSolidField") as DragNumber
	_height_a_field = inspector_box.get_node("%HeightAField") as DragNumber
	_height_b_field = inspector_box.get_node("%HeightBField") as DragNumber
	_ramp_a_field = inspector_box.get_node("%RampAField") as DragNumber
	_ramp_b_field = inspector_box.get_node("%RampBField") as DragNumber
	_lane_offset_field = inspector_box.get_node("%LaneOffsetField") as DragNumber
	_curve_reset = inspector_box.get_node("%CurveReset") as Button


# @AI:FN <=_ready ; tab bar + one page per Tab, then each page builder in its owning part
# @AI:WHY page order is fixed: road, lane, preset, marking, junction marking, junction, signal, props
func _bind_inspector() -> void:
	var inspector_box := _prop_card.content
	_adopt_tabs(inspector_box.get_node("TabRow") as HBoxContainer)
	_surface_page = _bind_tab_page(inspector_box.get_node("SurfacePage") as VBoxContainer, Tab.SURFACE)
	_markings_page = _bind_tab_page(inspector_box.get_node("MarkingsPage") as VBoxContainer, Tab.MARKINGS)
	_props_page = _bind_tab_page(inspector_box.get_node("PropsPage") as VBoxContainer, Tab.PROPS)
	_presets_page = _bind_tab_page(inspector_box.get_node("PresetsPage") as VBoxContainer, Tab.PRESETS)
	_junction_page = _bind_tab_page(inspector_box.get_node("JunctionPage") as VBoxContainer, Tab.JUNCTION)
	_signal_page = _bind_tab_page(inspector_box.get_node("SignalPage") as VBoxContainer, Tab.SIGNAL)
	_adopt_collapsible(
		inspector_box.get_node("SurfacePage/RoadHeader") as HBoxContainer,
		inspector_box.get_node("SurfacePage/RoadBody") as VBoxContainer,
		inspector_box.get_node("SurfacePage/RoadHeader/RoadArrow") as CollapseArrow)
	_build_lane_panel(_surface_page)
	_build_preset_panel(_presets_page)
	_build_marking_panel(_markings_page)
	_build_junction_marking_panel(_markings_page)
	_build_junction_panel(_junction_page)
	_build_signal_panel(_signal_page)
	_build_prop_panel(_props_page)


# @AI:FN <=_ready ; every connect of the scene widgets plus their non-constant initial values
func _wire_nodes() -> void:
	_help_toggle.pressed.connect(_on_help_toggled)
	_status_check.toggled.connect(_on_status_check_toggled)
	# @AI:VAR hide toggle: always visible above the cards, collapses to a left edge strip
	_hide_button.pressed.connect(_toggle_hud_hidden)

	# @AI:WHY ButtonGroup lives in the scene: the seven tool buttons are already exclusive
	_build_button.pressed.connect(func(): _emit_tool(Tool.BUILD))
	_select_button.pressed.connect(func(): _emit_tool(Tool.SELECT))
	_delete_button.pressed.connect(func(): _emit_tool(Tool.DELETE))
	_split_button.pressed.connect(func(): _emit_tool(Tool.SPLIT))
	_cross_button.pressed.connect(func(): _emit_tool(Tool.CROSS))
	_line_button.pressed.connect(func(): _emit_tool(Tool.LINE))
	_merge_button.pressed.connect(func(): _emit_tool(Tool.MERGE))
	# @AI:WHY plain buttons, not toggles: undo/redo fire once per click and keep no state
	_undo_button.pressed.connect(func(): undo_requested.emit())
	_redo_button.pressed.connect(func(): redo_requested.emit())

	_auto_junction_check.toggled.connect(_on_auto_junction_toggled)

	# @AI:VAR line options: form fills the row, pattern/colour stay narrow
	_fill_marking_form_option(_line_form_option)
	_line_form_option.select(RoadEdge.MarkingForm.SOLID)
	_line_form_option.item_selected.connect(_on_line_form_selected)
	_fill_marking_pattern_option(_line_pattern_option)
	_line_pattern_option.select(_line_pattern)
	_line_pattern_option.item_selected.connect(_on_line_pattern_selected)
	_fill_marking_color_option(_line_color_option)
	_line_color_option.select(_line_color)
	_line_color_option.item_selected.connect(_on_line_color_selected)
	_bind_slider_reset(_line_curve_slider, LINE_CURVE_DEFAULT)
	_line_curve_slider.value_changed.connect(_on_line_curve_slider)
	_replace_check.toggled.connect(_on_replace_toggled)
	_replace_option.item_selected.connect(_on_replace_preset_selected)
	_replace_keep_check.toggled.connect(_on_replace_keep_width_toggled)

	var reset_button := _main_content.get_node("%ResetButton") as Button
	reset_button.pressed.connect(reset_layout)
	# @AI:VAR clear: destructive, so it reuses the countdown + yes/no flow of the save delete button
	var clear_button := _main_content.get_node("%ClearButton") as SaveConfirmButton
	clear_button.set_action("清空路网", true)
	clear_button.set_action_tooltip("移除全部节点与路段")
	clear_button.confirmed.connect(func(): clear_requested.emit())

	for preset in WINDOW_PRESETS:
		_resolution_option.add_item("%d × %d" % [preset.x, preset.y])
	_resolution_option.add_item("全屏")
	_resolution_option.item_selected.connect(_on_resolution_selected)
	_sync_resolution_option()
	# @AI:VAR ui zoom: 100% reproduces the 2560x1440 look, canvas scaled so text stays sharp
	for percent in UI_SCALE_OPTIONS:
		_ui_scale_option.add_item("%d %%" % int(percent))
	_ui_scale_option.select(UI_SCALE_OPTIONS.find(UI_SCALE_PERCENT_DEFAULT))
	_ui_scale_option.item_selected.connect(_on_ui_scale_selected)

	# @AI:VAR width lock: pressed = road width follows lane total deltas, field read-only
	_lane_width_lock.color = COLOR_LOCK
	_lane_width_lock.accent = COLOR_LOCK_ACTIVE
	_lane_width_lock.toggled.connect(_on_lane_width_lock_toggled)

	# @AI:VAR road param fields: drag-number inputs configured here, the nodes live in the scene
	_bind_number_field(_width_field, WIDTH_MIN, WIDTH_MAX, WIDTH_STEP, RoadEdge.DEFAULT_WIDTH, 2, false, false)
	_width_field.value_changed.connect(_on_width_slider)
	_bind_number_field(_sidewalk_left_field, SIDEWALK_MIN, SIDEWALK_MAX, SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_left_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_sidewalk_left_field.tooltip_text = "左人行道宽度\n直接输入，或按住左键左右拖动"
	_sidewalk_left_field.value_changed.connect(_on_sidewalk_left_slider)
	_bind_number_field(_sidewalk_right_field, SIDEWALK_MIN, SIDEWALK_MAX, SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_right_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_sidewalk_right_field.tooltip_text = "右人行道宽度\n直接输入，或按住左键左右拖动"
	_sidewalk_right_field.value_changed.connect(_on_sidewalk_right_slider)
	_bind_number_field(_stop_solid_field, STOP_SOLID_MIN, STOP_SOLID_MAX, STOP_SOLID_STEP, RoadEdge.DEFAULT_STOP_SOLID, 2)
	_stop_solid_field.value_changed.connect(_on_stop_solid_slider)
	# @AI:VAR elevation row: node heights are shared by every incident road
	_bind_number_field(_height_a_field, HEIGHT_MIN, HEIGHT_MAX, HEIGHT_STEP, 0.0, 2)
	_height_a_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_height_a_field.tooltip_text = "起点节点高程\n高程由相连道路共享,改一处两边同步抬升"
	_height_a_field.value_changed.connect(_on_height_a_changed)
	_bind_number_field(_height_b_field, HEIGHT_MIN, HEIGHT_MAX, HEIGHT_STEP, 0.0, 2)
	_height_b_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_height_b_field.tooltip_text = "终点节点高程\n高程由相连道路共享,改一处两边同步抬升"
	_height_b_field.value_changed.connect(_on_height_b_changed)
	# @AI:VAR transition row: 0 = follow the auto shared grade, larger = flatter entry
	_bind_number_field(_ramp_a_field, RAMP_MIN, RAMP_MAX, RAMP_STEP, 0.0, 2)
	_ramp_a_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_ramp_a_field.tooltip_text = "起点竖曲线长度\n0 = 跟随相邻道路坡度,数值越大进出越平缓"
	_ramp_a_field.value_changed.connect(_on_ramp_a_changed)
	_bind_number_field(_ramp_b_field, RAMP_MIN, RAMP_MAX, RAMP_STEP, 0.0, 2)
	_ramp_b_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_ramp_b_field.tooltip_text = "终点竖曲线长度\n0 = 跟随相邻道路坡度,数值越大进出越平缓"
	_ramp_b_field.value_changed.connect(_on_ramp_b_changed)
	_bind_number_field(_lane_offset_field, LANE_OFFSET_MIN, LANE_OFFSET_MAX, LANE_OFFSET_STEP, 0.0, 2, true, false)
	_lane_offset_field.value_changed.connect(_on_lane_offset_slider)
	# @AI:WHY extra hook: the bike row lives in the editor part, base cannot call it
	_lane_offset_field.value_changed.connect(func(_value: float) -> void: _refresh_lane_total())
	_curve_reset.pressed.connect(func(): curve_reset_requested.emit())


# @AI:FN <=status check ; hide the top hint pill and persist the choice
func _on_status_check_toggled(on: bool) -> void:
	set_status_visible(on)
	_save_layout()


# @AI:FN <=help toggle button ; fold the shortcut cheatsheet in and out
func _on_help_toggled() -> void:
	_help_box.visible = _help_toggle.button_pressed
	_update_card_scrolls()


# @AI:FN <=ui scale dropdown ; canvas rescale plus a card offset fix so nothing drifts
# @AI:WHY offsets divided by the zoom ratio: the design space shrinks by that ratio, keeping
# every card on the same physical pixels while its content grows
func _on_ui_scale_selected(index: int) -> void:
	if index < 0 or index >= UI_SCALE_OPTIONS.size():
		return
	var percent := UI_SCALE_OPTIONS[index]
	_scale_card_positions(_ui_scale_percent / maxf(percent, 1.0))
	_set_ui_scale_percent(percent)
	_update_hud_scale()
	_save_layout()


# @AI:FN <=window size_changed ; stretch rescales the pixels, HUD units stay on 1080p
func _on_window_resized() -> void:
	_update_hud_scale()
	_sync_resolution_option()


# @AI:FN <=resolution dropdown ; resize + centre, the last entry is full screen
func _on_resolution_selected(index: int) -> void:
	var window := get_window()
	if index >= WINDOW_PRESETS.size():
		window.mode = Window.MODE_FULLSCREEN
		_sync_resolution_option()
		return
	if window.mode != Window.MODE_WINDOWED:
		window.mode = Window.MODE_WINDOWED
	var target := WINDOW_PRESETS[index]
	DisplayServer.window_set_size(target)
	var screen := DisplayServer.screen_get_size()
	DisplayServer.window_set_position((screen - target) / 2)
	_sync_resolution_option()


# @AI:FN <=_wire_nodes, _on_window_resized ; mirror the live window size in the dropdown
func _sync_resolution_option() -> void:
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


# @AI:BLOCK tags=tool,api
# @AI:FN <=main_input.gd:_set_tool (keyboard shortcuts) ; guarded to avoid tool_changed echo
func set_tool(tool: int) -> void:
	_is_syncing = true
	_sync_tool_visuals(tool)
	_is_syncing = false


# @AI:FN <=main_base.gd:_push_default_params ; <=selection_presenter.gd:_update_info ; pushes edge/default params
func set_values(width: float, sidewalk_left: float, sidewalk_right: float) -> void:
	_is_syncing = true
	_width_field.set_value(width)
	_sidewalk_left_field.set_value(sidewalk_left)
	_sidewalk_right_field.set_value(sidewalk_right)
	_road_width = width
	_is_syncing = false
	_refresh_lane_total()


# @AI:FN <=selection_presenter.gd:_update_info ; node elevations + transition lengths of the selected road
func set_elevation(height_a: float, height_b: float, ramp_a: float, ramp_b: float) -> void:
	_is_syncing = true
	_height_a_field.set_value(height_a)
	_height_b_field.set_value(height_b)
	_ramp_a_field.set_value(ramp_a)
	_ramp_b_field.set_value(ramp_b)
	_is_syncing = false


# @AI:FN <=selection_presenter.gd:_update_info ; card visibility + tab set from SelectionMode
func set_selection_mode(mode: int) -> void:
	var changed := mode != _selection_mode
	_selection_mode = mode
	_prop_card.panel.visible = mode != SelectionMode.NONE
	_rebuild_tabs(mode)
	if not changed:
		return
	# @AI:WHY switch only on mode change: manual tab picks survive repeated _update_info
	if mode == SelectionMode.ROAD:
		_switch_tab(Tab.SURFACE)
	elif mode == SelectionMode.JUNCTION:
		_switch_tab(Tab.JUNCTION)


# @AI:FN <=main_base.gd:_sync_history_buttons ; the history stacks own the button state
func set_history_state(can_undo: bool, can_redo: bool) -> void:
	_undo_button.disabled = not can_undo
	_redo_button.disabled = not can_redo


# @AI:FN <=main.gd:_update_measure ; empty text hides the readout, same text is skipped
func set_measure(text: String) -> void:
	if _measure_label == null:
		return
	_measure_label.visible = not text.is_empty()
	if _measure_label.text != text:
		_measure_label.text = text


# @AI:FN <=selection_presenter.gd:_refresh_network_stats ; same text is skipped, empty never hides
func set_network_stats(text: String) -> void:
	if _stats_label == null:
		return
	if _stats_label.text != text:
		_stats_label.text = text
