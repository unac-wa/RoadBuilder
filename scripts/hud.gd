class_name RoadHUD
extends RoadHUDEditor

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part3_shell|extends=hud_editor.gd|callers=main.gd|risk=2
#@ai:split=part3/3|parts=hud_base.gd,hud_editor.gd
#@ai:tags=hud,panel,toolbar,selection,junction.arm,info,lane.preset,hide
# @AI:INVARIANT full HUD invariant list + palette live in hud_base.gd (part 1)



# @AI:BLOCK tags=ready,layout,panel
# @AI:FN =>main.gd:_ready via add_child ; builds whole tree imperatively, no .tscn dependency
func _ready() -> void:
	# @AI:WHY root ignores mouse so 3D tools still receive orbit/wheel outside the panel
	var root := Control.new()
	root.name = "HUDRoot"
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(root)

	# @AI:WHY free-floating cards: no container layout, every card is drag-positioned
	var stack := Control.new()
	stack.name = "HUDStack"
	stack.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(stack)
	_stack = stack

	# @AI:VAR dark translucent card; thin border keeps 3D context visible
	var style := StyleBoxFlat.new()
	style.bg_color = COLOR_CARD_BG
	style.border_color = COLOR_CARD_BORDER
	style.set_border_width_all(CARD_BORDER_WIDTH)
	style.set_corner_radius_all(CARD_RADIUS)
	style.set_content_margin_all(CARD_MARGIN)

	var vbox := _card(stack, style)
	vbox.add_child(_label("ROAD BUILDER", FONT_TITLE, COLOR_TITLE))
	vbox.add_child(_label("曲线道路与逐车道编辑", FONT_SUBTITLE, COLOR_SUBTITLE))

	# @AI:WHY ButtonGroup makes tools mutually exclusive; ids are Tool.*
	var tools := HBoxContainer.new()
	tools.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	vbox.add_child(tools)
	var group := ButtonGroup.new()
	_build_button = _tool_button(tools, "建造", group)
	_select_button = _tool_button(tools, "选择", group)
	_delete_button = _tool_button(tools, "删除", group)
	_split_button = _tool_button(tools, "切分", group)
	_cross_button = _tool_button(tools, "交口", group)
	_line_button = _tool_button(tools, "画线", group)
	_merge_button = _tool_button(tools, "合并", group)
	# @AI:WHY SELECT is the app default: build must be an explicit choice
	_select_button.button_pressed = true
	_build_button.pressed.connect(func(): _emit_tool(Tool.BUILD))
	_select_button.pressed.connect(func(): _emit_tool(Tool.SELECT))
	_delete_button.pressed.connect(func(): _emit_tool(Tool.DELETE))
	_split_button.pressed.connect(func(): _emit_tool(Tool.SPLIT))
	_cross_button.pressed.connect(func(): _emit_tool(Tool.CROSS))
	_line_button.pressed.connect(func(): _emit_tool(Tool.LINE))
	_merge_button.pressed.connect(func(): _emit_tool(Tool.MERGE))

	# @AI:WHY default on: crossing an existing road should become a junction without extra steps
	_auto_junction_check = CheckBox.new()
	_auto_junction_check.text = "自动生成路口"
	_auto_junction_check.button_pressed = true
	# @AI:WHY only the build tool creates roads: the checkbox is hidden until it is picked
	_auto_junction_check.visible = false
	vbox.add_child(_auto_junction_check)
	_auto_junction_check.toggled.connect(_on_auto_junction_toggled)

	# @AI:VAR line options: hidden until the line tool is picked (only it paints links)
	_line_form_option = OptionButton.new()
	_fill_marking_form_option(_line_form_option)
	_line_form_option.select(RoadEdge.MarkingForm.SOLID)
	_line_form_option.visible = false
	vbox.add_child(_line_form_option)
	_line_form_option.item_selected.connect(_on_line_form_selected)

	# @AI:VAR line pattern: single/double/mixed combined with the chosen form
	_line_pattern_row = HBoxContainer.new()
	_line_pattern_row.visible = false
	vbox.add_child(_line_pattern_row)
	var line_pattern_label := _label("线条组合", FONT_ROW, COLOR_ROW_LABEL)
	line_pattern_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_line_pattern_row.add_child(line_pattern_label)
	_line_pattern_option = OptionButton.new()
	_fill_marking_pattern_option(_line_pattern_option)
	_line_pattern_option.select(_line_pattern)
	_line_pattern_option.custom_minimum_size = Vector2(MARKING_PATTERN_WIDTH, 0.0)
	_line_pattern_row.add_child(_line_pattern_option)
	_line_pattern_option.item_selected.connect(_on_line_pattern_selected)

	# @AI:VAR line colour: AUTO keeps white, yellow follows the centre-line starter anchor
	_line_color_row = HBoxContainer.new()
	_line_color_row.visible = false
	vbox.add_child(_line_color_row)
	var line_color_label := _label("标线颜色", FONT_ROW, COLOR_ROW_LABEL)
	line_color_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_line_color_row.add_child(line_color_label)
	_line_color_option = OptionButton.new()
	_fill_marking_color_option(_line_color_option)
	_line_color_option.select(_line_color)
	_line_color_option.custom_minimum_size = Vector2(MARKING_COLOR_WIDTH, 0.0)
	_line_color_row.add_child(_line_color_option)
	_line_color_option.item_selected.connect(_on_line_color_selected)

	_line_curve_box = VBoxContainer.new()
	_line_curve_box.visible = false
	vbox.add_child(_line_curve_box)
	var curve_head := HBoxContainer.new()
	_line_curve_box.add_child(curve_head)
	var curve_title := _label("连线弧度", FONT_ROW, COLOR_ROW_LABEL)
	curve_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	curve_head.add_child(curve_title)
	_line_curve_value = _label("%d %%" % int(LINE_CURVE_DEFAULT), FONT_VALUE, COLOR_VALUE)
	curve_head.add_child(_line_curve_value)
	_line_curve_slider = HSlider.new()
	_line_curve_slider.min_value = LINE_CURVE_MIN
	_line_curve_slider.max_value = LINE_CURVE_MAX
	_line_curve_slider.step = LINE_CURVE_STEP
	_line_curve_slider.value = LINE_CURVE_DEFAULT
	_line_curve_slider.custom_minimum_size = Vector2(0.0, SLIDER_HEIGHT)
	_line_curve_box.add_child(_line_curve_slider)
	_line_curve_slider.value_changed.connect(_on_line_curve_slider)

	vbox.add_child(HSeparator.new())
	_info = _label("点击「建造」开始铺路", FONT_SUBTITLE, COLOR_BODY)
	_info.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_info.custom_minimum_size = Vector2(0.0, INFO_MIN_HEIGHT)
	vbox.add_child(_info)

	var clear_button := Button.new()
	clear_button.text = "清空路网"
	clear_button.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	vbox.add_child(clear_button)
	clear_button.pressed.connect(func(): clear_requested.emit())

	# @AI:VAR road card: visible only while an edge is selected
	_road_panel = _card_panel(stack, style)
	var road_box := _card_box(_road_panel)
	road_box.add_child(_label("道路参数", FONT_SECTION, COLOR_SUBTITLE))
	var width_row := _slider_row(road_box, "道路宽度", WIDTH_MIN, WIDTH_MAX, WIDTH_STEP, RoadEdge.DEFAULT_WIDTH)
	_width_slider = width_row.slider
	_width_value = width_row.value_label
	_width_slider.value_changed.connect(_on_width_slider)
	var sidewalk_row := _slider_row(road_box, "左人行道宽度", SIDEWALK_MIN, SIDEWALK_MAX, SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK)
	_sidewalk_left_slider = sidewalk_row.slider
	_sidewalk_left_value = sidewalk_row.value_label
	_sidewalk_left_slider.value_changed.connect(_on_sidewalk_left_slider)
	var sidewalk_right_row := _slider_row(road_box, "右人行道宽度", SIDEWALK_MIN, SIDEWALK_MAX, SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK)
	_sidewalk_right_slider = sidewalk_right_row.slider
	_sidewalk_right_value = sidewalk_right_row.value_label
	_sidewalk_right_slider.value_changed.connect(_on_sidewalk_right_slider)
	var solid_row := _slider_row(road_box, "停止线前实线长度", STOP_SOLID_MIN, STOP_SOLID_MAX, STOP_SOLID_STEP, RoadEdge.DEFAULT_STOP_SOLID)
	_stop_solid_slider = solid_row.slider
	_stop_solid_value = solid_row.value_label
	_stop_solid_slider.value_changed.connect(_on_stop_solid_slider)
	var offset_row := _slider_row(road_box, "车道组偏移", LANE_OFFSET_MIN, LANE_OFFSET_MAX, LANE_OFFSET_STEP, 0.0)
	_lane_offset_slider = offset_row.slider
	_lane_offset_value = offset_row.value_label
	_lane_offset_slider.value_changed.connect(_on_lane_offset_slider)
	_curve_reset = Button.new()
	_curve_reset.text = "重置曲线为平滑"
	_curve_reset.custom_minimum_size = Vector2(0.0, CURVE_RESET_HEIGHT)
	_curve_reset.disabled = true
	road_box.add_child(_curve_reset)
	_curve_reset.pressed.connect(func(): curve_reset_requested.emit())

	road_box.add_child(HSeparator.new())
	var lane_head := HBoxContainer.new()
	road_box.add_child(lane_head)
	var lane_title := _label("车道设置", FONT_SECTION, COLOR_SUBTITLE)
	lane_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_head.add_child(lane_title)
	_lane_total = _label("", FONT_SECTION, COLOR_TOTAL)
	lane_head.add_child(_lane_total)

	_lane_hint = _label("选择一条路段以编辑车道", FONT_SECTION, COLOR_MUTED)
	road_box.add_child(_lane_hint)

	# @AI:VAR lane list is a scroll box of toggle buttons, rebuilt on set_lanes
	var lane_scroll := ScrollContainer.new()
	lane_scroll.custom_minimum_size = Vector2(0.0, LANE_SCROLL_HEIGHT)
	lane_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	road_box.add_child(lane_scroll)
	_lane_scroll = lane_scroll
	_lane_buttons_box = VBoxContainer.new()
	_lane_buttons_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lane_buttons_box.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	lane_scroll.add_child(_lane_buttons_box)

	# @AI:VAR per-lane property row: direction | width | kind, then add/remove
	var lane_props := VBoxContainer.new()
	lane_props.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	road_box.add_child(lane_props)
	_lane_props = lane_props
	var lane_row := HBoxContainer.new()
	lane_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	lane_props.add_child(lane_row)
	_lane_dir = OptionButton.new()
	_lane_dir.add_item("正向")
	_lane_dir.add_item("反向")
	_lane_dir.custom_minimum_size = Vector2(LANE_DIRECTION_WIDTH, 0.0)
	lane_row.add_child(_lane_dir)
	_lane_width = SpinBox.new()
	_lane_width.min_value = LANE_WIDTH_MIN
	_lane_width.max_value = LANE_WIDTH_MAX
	_lane_width.step = LANE_WIDTH_STEP
	_lane_width.value = Lane.DEFAULT_WIDTH
	_lane_width.suffix = " m"
	_lane_width.custom_minimum_size = Vector2(LANE_DIRECTION_WIDTH, 0.0)
	lane_row.add_child(_lane_width)
	_lane_kind = OptionButton.new()
	# @AI:INVARIANT option order == Lane.Kind order: index is the stored kind
	for kind in Lane.KIND_COUNT:
		_lane_kind.add_item(Lane.kind_label(kind))
	_lane_kind.custom_minimum_size = Vector2(LANE_KIND_WIDTH, 0.0)
	lane_row.add_child(_lane_kind)
	var lane_buttons_row := HBoxContainer.new()
	lane_buttons_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	lane_props.add_child(lane_buttons_row)
	_lane_add = Button.new()
	_lane_add.text = "+ 添加车道"
	_lane_add.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_buttons_row.add_child(_lane_add)
	_lane_remove = Button.new()
	_lane_remove.text = "删除车道"
	_lane_remove.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_buttons_row.add_child(_lane_remove)
	_lane_dir.item_selected.connect(_on_lane_dir_selected)
	_lane_width.value_changed.connect(_on_lane_width_changed)
	_lane_kind.item_selected.connect(_on_lane_kind_selected)
	_lane_add.pressed.connect(func(): lane_add_requested.emit())
	_lane_remove.pressed.connect(func(): lane_remove_requested.emit())
	_rebuild_lane_buttons()
	_refresh_lane_controls()

	# @AI:VAR lane preset editor: name + save, then pick + apply/delete
	road_box.add_child(HSeparator.new())
	road_box.add_child(_label("车道组预设", FONT_SECTION, COLOR_SUBTITLE))
	var preset_name_row := HBoxContainer.new()
	preset_name_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	road_box.add_child(preset_name_row)
	_preset_name = LineEdit.new()
	_preset_name.placeholder_text = "预设名称"
	_preset_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preset_name_row.add_child(_preset_name)
	_preset_save = Button.new()
	_preset_save.text = "保存"
	_preset_save.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	preset_name_row.add_child(_preset_save)
	var preset_row := HBoxContainer.new()
	preset_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	road_box.add_child(preset_row)
	_preset_option = OptionButton.new()
	_preset_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	preset_row.add_child(_preset_option)
	_preset_apply = Button.new()
	_preset_apply.text = "应用"
	_preset_apply.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	preset_row.add_child(_preset_apply)
	_preset_delete = Button.new()
	_preset_delete.text = "删除"
	_preset_delete.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	preset_row.add_child(_preset_delete)
	_preset_save.pressed.connect(_on_preset_save_pressed)
	_preset_apply.pressed.connect(_on_preset_apply_pressed)
	_preset_delete.pressed.connect(_on_preset_delete_pressed)
	_reload_presets()

	# @AI:VAR marking form editor: one row per slot, rebuilt when the lane count changes
	road_box.add_child(HSeparator.new())
	road_box.add_child(_label("标线形式", FONT_SECTION, COLOR_SUBTITLE))
	var marking_scroll := ScrollContainer.new()
	marking_scroll.custom_minimum_size = Vector2(0.0, MARKING_SCROLL_HEIGHT)
	marking_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	road_box.add_child(marking_scroll)
	_marking_box = VBoxContainer.new()
	_marking_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_marking_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	marking_scroll.add_child(_marking_box)
	_rebuild_marking_rows()
	_road_panel.visible = false

	# @AI:VAR junction card: visible only while a node is selected
	_junction_panel = _card_panel(stack, style)
	var junction_box := _card_box(_junction_panel)
	junction_box.add_child(_label("交口手臂偏移", FONT_SECTION, COLOR_SUBTITLE))
	_junction_hint = _label("勾选道路显示偏移控制柄，可多选", FONT_SECTION, COLOR_MUTED)
	junction_box.add_child(_junction_hint)
	_junction_arms_box = VBoxContainer.new()
	_junction_arms_box.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	junction_box.add_child(_junction_arms_box)
	junction_box.add_child(HSeparator.new())
	junction_box.add_child(_label("路口标线", FONT_SECTION, COLOR_SUBTITLE))
	# @AI:WHY per arm slots: junction paint is stored on each connected edge, like road paint
	var junction_marking_scroll := ScrollContainer.new()
	junction_marking_scroll.custom_minimum_size = Vector2(0.0, MARKING_SCROLL_HEIGHT)
	junction_marking_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	junction_box.add_child(junction_marking_scroll)
	_junction_marking_box = VBoxContainer.new()
	_junction_marking_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_junction_marking_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	junction_marking_scroll.add_child(_junction_marking_box)
	junction_box.add_child(HSeparator.new())
	junction_box.add_child(_label("路口细节", FONT_SECTION, COLOR_SUBTITLE))
	_crosswalk_check = CheckBox.new()
	_crosswalk_check.text = "自动生成斑马线"
	_crosswalk_check.button_pressed = true
	junction_box.add_child(_crosswalk_check)
	_crosswalk_check.toggled.connect(_on_crosswalks_toggled)
	_lights_check = CheckBox.new()
	_lights_check.text = "自动生成红绿灯"
	_lights_check.button_pressed = true
	junction_box.add_child(_lights_check)
	_lights_check.toggled.connect(_on_lights_toggled)
	_junction_panel.visible = false

	vbox.add_child(HSeparator.new())
	# @AI:VAR shortcut cheatsheet mirrors camera_rig.gd + main.gd key bindings; keep in sync
	vbox.add_child(_label(
		"左键 按当前工具操作 (1建造 2选择 3删除 4切分 5交口 6画线)\n右键或 Esc 结束连续建造\n选择模式拖动节点形成曲线\n拖动蓝/红球调整贝塞尔控制点\n选中路口勾选道路,拖动黄/青球偏移端面\n中键旋转  滚轮缩放  WASD 平移",
		FONT_SMALL, COLOR_HINT))

	# @AI:VAR paint quick editor: cursor popup, no drag handle, hidden until a paint click
	_popup = PanelContainer.new()
	_popup.name = "MarkingPopup"
	_popup.custom_minimum_size = Vector2(POPUP_WIDTH, 0.0)
	_popup.mouse_filter = Control.MOUSE_FILTER_STOP
	_popup.visible = false
	_popup.add_theme_stylebox_override("panel", style)
	stack.add_child(_popup)
	var popup_box := VBoxContainer.new()
	popup_box.add_theme_constant_override("separation", CARD_SEPARATION)
	_popup.add_child(popup_box)
	_popup_title = _label("标线", FONT_ROW, COLOR_TITLE)
	popup_box.add_child(_popup_title)
	_popup_form = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingForm
	_fill_marking_form_option(_popup_form)
	popup_box.add_child(_popup_form)
	_popup_form.item_selected.connect(_on_popup_form_selected)
	_popup_pattern = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingPattern
	_fill_marking_pattern_option(_popup_pattern)
	popup_box.add_child(_popup_pattern)
	_popup_pattern.item_selected.connect(_on_popup_pattern_selected)
	_popup_color = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingColor
	_fill_marking_color_option(_popup_color)
	popup_box.add_child(_popup_color)
	_popup_color.item_selected.connect(_on_popup_color_selected)
	var popup_curve_head := HBoxContainer.new()
	popup_box.add_child(popup_curve_head)
	var popup_curve_title := _label("连线弧度", FONT_ROW, COLOR_ROW_LABEL)
	popup_curve_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	popup_curve_head.add_child(popup_curve_title)
	_popup_curve_value = _label("%d %%" % int(LINE_CURVE_DEFAULT), FONT_VALUE, COLOR_VALUE)
	popup_curve_head.add_child(_popup_curve_value)
	_popup_curve = HSlider.new()
	_popup_curve.min_value = LINE_CURVE_MIN
	_popup_curve.max_value = LINE_CURVE_MAX
	_popup_curve.step = LINE_CURVE_STEP
	_popup_curve.value = LINE_CURVE_DEFAULT
	_popup_curve.custom_minimum_size = Vector2(0.0, SLIDER_HEIGHT)
	popup_box.add_child(_popup_curve)
	_popup_curve.value_changed.connect(_on_popup_curve_slider)
	_popup_delete = Button.new()
	_popup_delete.text = "删除标线"
	_popup_delete.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	popup_box.add_child(_popup_delete)
	_popup_delete.pressed.connect(_on_popup_delete_pressed)

	# @AI:VAR hide toggle: always visible above the cards, collapses to a left edge strip
	_hide_button = Button.new()
	_hide_button.text = "隐藏"
	_hide_button.focus_mode = Control.FOCUS_NONE
	_hide_button.custom_minimum_size = HIDE_BUTTON_SIZE
	_hide_button.size = HIDE_BUTTON_SIZE
	_hide_button.position = STACK_OFFSET
	_hide_button.pressed.connect(_toggle_hud_hidden)
	root.add_child(_hide_button)

	# @AI:WHY free cards have no container: seed each rect from its own content minimum
	_update_card_scrolls()
	for child in stack.get_children():
		var panel := child as Control
		panel.size = panel.get_combined_minimum_size()

	get_window().size_changed.connect(_update_hud_scale)
	_update_hud_scale()


# @AI:FN slider callbacks -> main_ui.gd:_on_setting_changed ; label updates always, emit gated
func _on_width_slider(value: float) -> void:
	_width_value.text = "%.2f m" % value
	_road_width = value
	_refresh_lane_total()
	if _is_syncing:
		return
	width_changed.emit(value)


# @AI:FN -> main_base.gd:_on_lane_forward_changed -> RoadGraph.set_lane_forward
func _on_lane_dir_selected(index: int) -> void:
	if _is_syncing or _selected_lane < 0 or _selected_lane >= _lanes.size():
		return
	var forward := index == LANE_DIRECTION_FORWARD
	_lanes[_selected_lane].forward = forward
	_refresh_lane_buttons()
	lane_forward_changed.emit(_selected_lane, forward)


# @AI:FN -> main_base.gd:_on_lane_width_changed ; mirror updated first so UI stays responsive
func _on_lane_width_changed(value: float) -> void:
	if _is_syncing or _selected_lane < 0 or _selected_lane >= _lanes.size():
		return
	_lanes[_selected_lane].width = value
	_refresh_lane_buttons()
	_refresh_lane_total()
	lane_width_changed.emit(_selected_lane, value)


# @AI:FN -> main_base.gd:_on_lane_kind_changed ; option index == Lane.Kind
func _on_lane_kind_selected(index: int) -> void:
	if _is_syncing or _selected_lane < 0 or _selected_lane >= _lanes.size():
		return
	var kind := Lane.clamp_kind(index)
	_lanes[_selected_lane].kind = kind
	_refresh_lane_buttons()
	lane_kind_changed.emit(_selected_lane, kind)



# @AI:BLOCK tags=tool,api
# @AI:FN <=main.gd:_set_tool (keyboard shortcuts) ; guarded to avoid tool_changed echo
func set_tool(tool: int) -> void:
	_is_syncing = true
	_sync_tool_visuals(tool)
	_is_syncing = false


# @AI:FN <=main_base.gd:_push_default_params ; <=main_ui.gd:_update_info ; pushes edge/default params
func set_values(width: float, sidewalk_left: float, sidewalk_right: float) -> void:
	_is_syncing = true
	_width_slider.value = width
	_width_value.text = "%.2f m" % width
	_sidewalk_left_slider.value = sidewalk_left
	_sidewalk_left_value.text = "%.2f m" % sidewalk_left
	_sidewalk_right_slider.value = sidewalk_right
	_sidewalk_right_value.text = "%.2f m" % sidewalk_right
	_road_width = width
	_is_syncing = false
	_refresh_lane_total()


# @AI:FN <=main_ui.gd:_update_info ; card visibility from SelectionMode
func set_selection_mode(mode: int) -> void:
	_road_panel.visible = mode == SelectionMode.ROAD
	_junction_panel.visible = mode == SelectionMode.JUNCTION



# @AI:BLOCK tags=junction.arm,api
# @AI:FN <=main_ui.gd:_update_info ; rebuild rows only when the edge set changed
# @AI:INVARIANT unchanged edge set updates values in place to keep spinbox focus
func set_junction_arms(arms: Array[JunctionArm]) -> void:
	var ids: PackedInt32Array = []
	for arm in arms:
		ids.append(arm.edge_id)
	var same := ids.size() == _arm_edges.size()
	if same:
		for i in ids.size():
			if ids[i] != _arm_edges[i]:
				same = false
				break
	_is_syncing = true
	if same:
		for arm in arms:
			var row := _arm_rows[arm.edge_id]
			row.lateral.value = arm.lateral
			row.slide.value = arm.slide
	else:
		_clear_arm_rows()
		# @AI:WHY default all arms checked: every end face is editable right after selecting a junction
		_arm_checked = ids.duplicate()
		_arm_edges = ids
		for arm in arms:
			_arm_rows[arm.edge_id] = _make_arm_row(arm)
	_is_syncing = false
	_junction_hint.text = "勾选道路显示偏移控制柄，可多选" if not _arm_rows.is_empty() else "此路口没有连接道路"
	if not same:
		junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=main_ui.gd:_update_info road/none branch ; drop rows and checks
func clear_junction_arms() -> void:
	_is_syncing = true
	_clear_arm_rows()
	_arm_edges.clear()
	_arm_checked.clear()
	_is_syncing = false
	_junction_hint.text = "勾选道路显示偏移控制柄，可多选"


# @AI:FN <=set_junction_arms, clear_junction_arms ; frees every arm row
func _clear_arm_rows() -> void:
	for child in _junction_arms_box.get_children():
		_junction_arms_box.remove_child(child)
		child.queue_free()
	_arm_rows.clear()


# @AI:FN <=main_ui.gd:_update_info ; only edges with auto/manual curve context can reset
func set_curve_reset_enabled(enabled: bool) -> void:
	_curve_reset.disabled = not enabled



# @AI:BLOCK tags=info,api
# @AI:FN <=main_ui.gd:_update_info ; status line under the panel
func set_info(text: String) -> void:
	_info.text = text


# @AI:FN @SPARE no current caller; checkbox sync for external toggles
func set_crosswalks(on: bool) -> void:
	_is_syncing = true
	_crosswalk_check.button_pressed = on
	_is_syncing = false


# @AI:FN @SPARE no current caller; checkbox sync for external toggles
func set_lights(on: bool) -> void:
	_is_syncing = true
	_lights_check.button_pressed = on
	_is_syncing = false
