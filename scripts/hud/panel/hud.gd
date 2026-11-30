class_name RoadHUD
extends RoadHUDEditor

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part3_shell|extends=hud_editor.gd|callers=main.gd|risk=2
#@ai:split=part3/3|parts=hud_base.gd,hud_editor.gd
#@ai:tags=hud,panel,toolbar,selection,junction.arm,info,lane.preset,hide,status.bar,help,undo,redo,history,measure,stats,network,mileage,radial.wheel,props,tree,scope

# @AI:INVARIANT full HUD invariant list + palette live in hud_base.gd (part 1)

# @AI:VAR display presets: canvas_items stretch rescales every preset uniformly
# @AI:VAR ui scale row: percent slider x auto fit, 100% == the 2560x1440 look
const WINDOW_PRESETS: Array[Vector2i] = [Vector2i(1920, 1080), Vector2i(2560, 1440), Vector2i(3840, 2160)]
const WINDOW_FULLSCREEN_INDEX := 3
const WINDOW_MATCH_TOLERANCE := 8
const HELP_TOGGLE_WIDTH := 34.0


# @AI:VAR toolbar help foldout: hidden until the help toggle is pressed
var _help_toggle: Button
var _help_box: VBoxContainer

# @AI:VAR window size dropdown, mirrors the live window
var _resolution_option: OptionButton



# @AI:BLOCK tags=ready,layout,panel
# @AI:FN =>main.gd:_ready via add_child ; builds whole tree imperatively, no .tscn dependency
func _ready() -> void:
	# @AI:WHY default on: the scene must show street trees before the card is touched
	prop_settings.enabled = true
	prop_settings.left.species = PropSideSettings.Species.BROADLEAF
	prop_settings.right.species = PropSideSettings.Species.BROADLEAF
	# @AI:WHY root ignores mouse so 3D tools still receive orbit/wheel outside the panel
	var root := Control.new()
	root.name = "HUDRoot"
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.theme = UITheme.build()
	add_child(root)

	# @AI:WHY free-floating cards: no container layout, every card is drag-positioned
	var stack := Control.new()
	stack.name = "HUDStack"
	stack.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.add_child(stack)
	_stack = stack

	# @AI:VAR ZBrush style card: near-black glass, hairline border, soft drop shadow
	var style := StyleBoxFlat.new()
	style.bg_color = COLOR_CARD_BG
	style.border_color = COLOR_CARD_BORDER
	style.set_border_width_all(CARD_BORDER_WIDTH)
	style.set_corner_radius_all(CARD_RADIUS)
	style.set_content_margin_all(CARD_MARGIN)
	style.shadow_color = COLOR_CARD_SHADOW
	style.shadow_size = 12
	style.shadow_offset = Vector2(0.0, 4.0)

	var vbox := _card(stack, style, CARD_MAIN, "ROAD BUILDER")
	# @AI:VAR subtitle row hosts the help toggle: the old 工具 header row is gone
	var subtitle_row := HBoxContainer.new()
	subtitle_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	vbox.add_child(subtitle_row)
	var subtitle := _label("道路建造器 · 曲线道路与逐车道编辑", FONT_SUBTITLE, COLOR_SUBTITLE)
	subtitle.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	subtitle.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	subtitle_row.add_child(subtitle)
	_help_toggle = Button.new()
	_help_toggle.text = "?"
	_help_toggle.toggle_mode = true
	_help_toggle.focus_mode = Control.FOCUS_NONE
	_help_toggle.theme_type_variation = &"GhostButton"
	_help_toggle.tooltip_text = "展开快捷键与操作说明"
	_help_toggle.custom_minimum_size = Vector2(HELP_TOGGLE_WIDTH, 0.0)
	subtitle_row.add_child(_help_toggle)
	_help_toggle.pressed.connect(_on_help_toggled)

	# @AI:VAR status toggle: the hint pill is top centred, this hides it entirely
	_status_check = CheckBox.new()
	_status_check.text = "显示提示信息"
	_status_check.tooltip_text = "关闭后顶部提示框不再显示"
	_status_check.toggled.connect(_on_status_check_toggled)
	vbox.add_child(_status_check)

	# @AI:VAR tool grid: row1 select/build/dozer, row2 marking, row3 topology tools
	# @AI:WHY ButtonGroup makes tools mutually exclusive; ids are Tool.*
	var group := ButtonGroup.new()
	var tool_top := _tool_strip(vbox)
	_select_button = _tool_button(tool_top, "选择 [1]", group, "选择 · 快捷键 1\n点选节点/路段，拖动节点形成曲线")
	_build_button = _tool_button(tool_top, "建造 [2]", group, "建造 · 快捷键 2\n左键连续放置节点，右键或 Esc 结束")
	_delete_button = _tool_button(tool_top, "推土机 [3]", group, "推土机 · 快捷键 3\n删除节点或路段")
	var tool_middle := _tool_strip(vbox)
	_line_button = _tool_button(tool_middle, "设置标线 [4]", group, "设置标线 · 快捷键 4\n连接端点顶点绘制自定义标线")
	var tool_bottom := _tool_strip(vbox)
	_split_button = _tool_button(tool_bottom, "增节点 [5]", group, "增节点 · 快捷键 5\n在点击处插入节点")
	_merge_button = _tool_button(tool_bottom, "删节点 [6]", group, "删节点 · 快捷键 6\n合并两段道路并删除中间节点")
	_cross_button = _tool_button(tool_bottom, "成交口 [7]", group, "成交口 · 快捷键 7\n在两条道路交叉处生成路口")
	# @AI:WHY SELECT is the app default: build must be an explicit choice
	_select_button.button_pressed = true
	_build_button.pressed.connect(func(): _emit_tool(Tool.BUILD))
	_select_button.pressed.connect(func(): _emit_tool(Tool.SELECT))
	_delete_button.pressed.connect(func(): _emit_tool(Tool.DELETE))
	_split_button.pressed.connect(func(): _emit_tool(Tool.SPLIT))
	_cross_button.pressed.connect(func(): _emit_tool(Tool.CROSS))
	_line_button.pressed.connect(func(): _emit_tool(Tool.LINE))
	_merge_button.pressed.connect(func(): _emit_tool(Tool.MERGE))

	# @AI:VAR history row: sits right under the tool grid, disabled until a step exists
	# @AI:WHY plain buttons, not toggles: undo/redo fire once per click and keep no state
	var history_row := HBoxContainer.new()
	history_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	vbox.add_child(history_row)
	_undo_button = Button.new()
	_undo_button.text = "撤销 (Ctrl+Z)"
	_undo_button.tooltip_text = "撤销上一步操作"
	_undo_button.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	_undo_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_undo_button.disabled = true
	history_row.add_child(_undo_button)
	_undo_button.pressed.connect(func(): undo_requested.emit())
	_redo_button = Button.new()
	_redo_button.text = "重做 (Ctrl+Shift+Z)"
	_redo_button.tooltip_text = "重做已撤销的操作 · Ctrl+Y"
	_redo_button.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	_redo_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_redo_button.disabled = true
	history_row.add_child(_redo_button)
	_redo_button.pressed.connect(func(): redo_requested.emit())

	# @AI:VAR measure row: one monospaced-ish small label, hidden until the build preview runs
	_measure_label = _label("", FONT_SMALL, COLOR_HINT)
	_measure_label.visible = false
	_measure_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(_measure_label)

	# @AI:VAR stats row: always visible so an empty network still reports zero
	_stats_label = _label("", FONT_SMALL, COLOR_HINT)
	_stats_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(_stats_label)

	# @AI:VAR help foldout: collapsed by default so the main card stays short
	_help_box = VBoxContainer.new()
	_help_box.visible = false
	_help_box.add_theme_constant_override("separation", CARD_SEPARATION)
	vbox.add_child(_help_box)
	_help_box.add_child(HSeparator.new())
	_help_box.add_child(_label(
		"左键 按当前工具操作 · 右键点击或 Esc 结束连续建造\n右键拖动 弹出工具轮盘, 松开执行: 上 设置标线 / 右 节点(再滑出 增节点·删节点)\n选择模式拖动节点形成曲线\n拖动蓝/红球调整贝塞尔控制点\n选中路口勾选道路，拖动黄/青球偏移端面\n属性检查器按 路面/标线/预设 分页，选路口切到交口页\n按住 Shift 建造时按 15° 吸附方向\n中键旋转  滚轮缩放  WASD 平移  Tab 隐藏界面",
		FONT_SMALL, COLOR_HINT))

	# @AI:WHY default on: crossing an existing road should become a junction without extra steps
	_auto_junction_check = CheckBox.new()
	_auto_junction_check.text = "自动生成路口"
	_auto_junction_check.button_pressed = true
	# @AI:WHY only the build tool creates roads: the checkbox is hidden until it is picked
	_auto_junction_check.visible = false
	vbox.add_child(_auto_junction_check)
	_auto_junction_check.toggled.connect(_on_auto_junction_toggled)

	# @AI:VAR line options: one compact block, form fills the row, pattern/colour stay narrow
	_line_options_box = VBoxContainer.new()
	_line_options_box.visible = false
	_line_options_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	vbox.add_child(_line_options_box)
	_line_options_box.add_child(HSeparator.new())
	var line_row := HBoxContainer.new()
	line_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	_line_options_box.add_child(line_row)
	_line_form_option = OptionButton.new()
	_fill_marking_form_option(_line_form_option)
	_line_form_option.select(RoadEdge.MarkingForm.SOLID)
	_line_form_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_line_form_option.tooltip_text = "连线线型"
	line_row.add_child(_line_form_option)
	_line_form_option.item_selected.connect(_on_line_form_selected)
	_line_pattern_option = OptionButton.new()
	_fill_marking_pattern_option(_line_pattern_option)
	_line_pattern_option.select(_line_pattern)
	_line_pattern_option.custom_minimum_size = Vector2(MARKING_PATTERN_WIDTH, 0.0)
	_line_pattern_option.tooltip_text = "线条组合"
	line_row.add_child(_line_pattern_option)
	_line_pattern_option.item_selected.connect(_on_line_pattern_selected)
	_line_color_option = OptionButton.new()
	_fill_marking_color_option(_line_color_option)
	_line_color_option.select(_line_color)
	_line_color_option.custom_minimum_size = Vector2(MARKING_COLOR_WIDTH, 0.0)
	_line_color_option.tooltip_text = "标线颜色"
	line_row.add_child(_line_color_option)
	_line_color_option.item_selected.connect(_on_line_color_selected)
	var line_curve_row := HBoxContainer.new()
	_line_options_box.add_child(line_curve_row)
	var curve_title := _label("连线弧度", FONT_ROW, COLOR_ROW_LABEL)
	curve_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	curve_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	line_curve_row.add_child(curve_title)
	_line_curve_value = _label("%d %%" % int(LINE_CURVE_DEFAULT), FONT_VALUE, COLOR_VALUE)
	line_curve_row.add_child(_line_curve_value)
	_line_curve_slider = HSlider.new()
	_line_curve_slider.min_value = LINE_CURVE_MIN
	_line_curve_slider.max_value = LINE_CURVE_MAX
	_line_curve_slider.step = LINE_CURVE_STEP
	_line_curve_slider.value = LINE_CURVE_DEFAULT
	_line_curve_slider.custom_minimum_size = Vector2(0.0, SLIDER_HEIGHT)
	_line_options_box.add_child(_line_curve_slider)
	_bind_slider_reset(_line_curve_slider, LINE_CURVE_DEFAULT)
	_line_curve_slider.value_changed.connect(_on_line_curve_slider)

	# @AI:VAR replace sub-mode: configure the target once, then click or box select roads
	# @AI:WHY inside the line block: the bottom build bar stays build-only, no extra panel
	_line_options_box.add_child(HSeparator.new())
	_replace_check = CheckBox.new()
	_replace_check.text = "道路替换模式"
	_replace_check.tooltip_text = "开启后点击道路直接替换,按住左键拖出选框批量替换\n只改类型与标线,位置和曲线保持不变"
	_replace_check.toggled.connect(_on_replace_toggled)
	_line_options_box.add_child(_replace_check)
	var replace_row := HBoxContainer.new()
	replace_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	_line_options_box.add_child(replace_row)
	_replace_option = OptionButton.new()
	_replace_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_replace_option.tooltip_text = "替换目标的道路类型"
	replace_row.add_child(_replace_option)
	_replace_option.item_selected.connect(_on_replace_preset_selected)
	_replace_keep_check = CheckBox.new()
	_replace_keep_check.text = "保留宽度"
	_replace_keep_check.button_pressed = true
	_replace_keep_check.tooltip_text = "保留原道路宽度,只替换车道与标线"
	replace_row.add_child(_replace_keep_check)
	_replace_keep_check.toggled.connect(_on_replace_keep_width_toggled)

	vbox.add_child(HSeparator.new())
	# @AI:VAR actions: safe reset first, destructive clear last so a misclick cannot wipe the net
	var actions := HBoxContainer.new()
	actions.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	vbox.add_child(actions)
	var reset_button := Button.new()
	reset_button.text = "重置布局"
	reset_button.tooltip_text = "恢复卡片默认位置与展开状态"
	reset_button.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	reset_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actions.add_child(reset_button)
	reset_button.pressed.connect(reset_layout)
	# @AI:VAR clear: destructive, so it reuses the countdown + yes/no flow of the save delete button
	var clear_button := SaveConfirmButton.new()
	clear_button.set_action("清空路网", true)
	clear_button.set_action_tooltip("移除全部节点与路段")
	clear_button.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	clear_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	actions.add_child(clear_button)
	clear_button.confirmed.connect(func(): clear_requested.emit())

	# @AI:VAR save/load block: folded by default, it is a session action like clear/reset
	_make_save_section(vbox)

	# @AI:VAR display presets folded by default: canvas_items stretch scales every preset uniformly
	var display_body := _collapsible_section(vbox, "显示", null, false)
	_resolution_option = OptionButton.new()
	_resolution_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_resolution_option.tooltip_text = "切换窗口分辨率，HUD 会自动等比缩放"
	for preset in WINDOW_PRESETS:
		_resolution_option.add_item("%d × %d" % [preset.x, preset.y])
	_resolution_option.add_item("全屏")
	_resolution_option.item_selected.connect(_on_resolution_selected)
	display_body.add_child(_resolution_option)
	_sync_resolution_option()
	# @AI:VAR ui zoom: 100% reproduces the 2560x1440 look, canvas scaled so text stays sharp
	var scale_row := HBoxContainer.new()
	scale_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	display_body.add_child(scale_row)
	var scale_title := _label("UI 缩放", FONT_ROW, COLOR_ROW_LABEL)
	scale_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	scale_row.add_child(scale_title)
	_ui_scale_option = OptionButton.new()
	_ui_scale_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_ui_scale_option.tooltip_text = "界面整体缩放,默认 100% 即 2560 × 1440 下的大小\n更高分辨率保持该大小,更低分辨率按比例缩小"
	for percent in UI_SCALE_OPTIONS:
		_ui_scale_option.add_item("%d %%" % int(percent))
	_ui_scale_option.select(UI_SCALE_OPTIONS.find(UI_SCALE_PERCENT_DEFAULT))
	_ui_scale_option.item_selected.connect(_on_ui_scale_selected)
	scale_row.add_child(_ui_scale_option)

	# @AI:VAR inspector card: tabs split the old stacked sections into one page each
	var inspector := _card_panel(stack, style, CARD_ROAD, "属性检查器")
	_prop_card = inspector
	var inspector_box := inspector.content
	_make_tabs(inspector_box)
	var surface_page := _tab_page(inspector_box, Tab.SURFACE)
	var marking_page := _tab_page(inspector_box, Tab.MARKINGS)
	var preset_page := _tab_page(inspector_box, Tab.PRESETS)
	var junction_page := _tab_page(inspector_box, Tab.JUNCTION)
	var road_body := _collapsible_section(surface_page, "路面参数")
	# @AI:VAR width row: lane-total lock sits immediately left of the width field
	var width_row := HBoxContainer.new()
	width_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	road_body.add_child(width_row)
	var width_title := _label("道路宽度", FONT_ROW, COLOR_ROW_LABEL)
	width_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	width_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	width_row.add_child(width_title)
	var width_lock_label := _label("车道总宽", FONT_SMALL, COLOR_MUTED)
	width_lock_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	width_row.add_child(width_lock_label)
	_lane_width_lock = LockButton.new()
	_lane_width_lock.color = COLOR_LOCK
	_lane_width_lock.accent = COLOR_LOCK_ACTIVE
	_lane_width_lock.tooltip_text = "车道总宽锁定\n开启后道路总宽随增删车道、修改车道宽度自动增减"
	_lane_width_lock.toggled.connect(_on_lane_width_lock_toggled)
	width_row.add_child(_lane_width_lock)
	_width_field = _make_number_field(WIDTH_MIN, WIDTH_MAX, WIDTH_STEP, RoadEdge.DEFAULT_WIDTH, 2, false, false)
	width_row.add_child(_width_field)
	width_row.add_child(_label("m", FONT_SMALL, COLOR_MUTED))
	_width_field.value_changed.connect(_on_width_slider)
	# @AI:VAR sidewalks share one row: 左/右 tags keep the two fields unambiguous
	var sidewalk_row := HBoxContainer.new()
	sidewalk_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	road_body.add_child(sidewalk_row)
	var sidewalk_title := _label("人行道宽度", FONT_ROW, COLOR_ROW_LABEL)
	sidewalk_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sidewalk_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	sidewalk_row.add_child(sidewalk_title)
	sidewalk_row.add_child(_label("左", FONT_SMALL, COLOR_MUTED))
	_sidewalk_left_field = _make_number_field(SIDEWALK_MIN, SIDEWALK_MAX, SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_left_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_sidewalk_left_field.tooltip_text = "左人行道宽度\n直接输入，或按住左键左右拖动"
	sidewalk_row.add_child(_sidewalk_left_field)
	sidewalk_row.add_child(_label("右", FONT_SMALL, COLOR_MUTED))
	_sidewalk_right_field = _make_number_field(SIDEWALK_MIN, SIDEWALK_MAX, SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_right_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_sidewalk_right_field.tooltip_text = "右人行道宽度\n直接输入，或按住左键左右拖动"
	sidewalk_row.add_child(_sidewalk_right_field)
	sidewalk_row.add_child(_label("m", FONT_SMALL, COLOR_MUTED))
	_sidewalk_left_field.value_changed.connect(_on_sidewalk_left_slider)
	_sidewalk_right_field.value_changed.connect(_on_sidewalk_right_slider)
	_stop_solid_field = _number_row(road_body, "停止线前实线长度", STOP_SOLID_MIN, STOP_SOLID_MAX, STOP_SOLID_STEP, RoadEdge.DEFAULT_STOP_SOLID, 2)
	_stop_solid_field.value_changed.connect(_on_stop_solid_slider)
	# @AI:VAR elevation row: node heights are shared by every incident road
	var height_row := HBoxContainer.new()
	height_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	road_body.add_child(height_row)
	var height_title := _label("节点高程", FONT_ROW, COLOR_ROW_LABEL)
	height_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	height_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	height_row.add_child(height_title)
	height_row.add_child(_label("起", FONT_SMALL, COLOR_MUTED))
	_height_a_field = _make_number_field(HEIGHT_MIN, HEIGHT_MAX, HEIGHT_STEP, 0.0, 2)
	_height_a_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_height_a_field.tooltip_text = "起点节点高程\n高程由相连道路共享,改一处两边同步抬升"
	height_row.add_child(_height_a_field)
	height_row.add_child(_label("终", FONT_SMALL, COLOR_MUTED))
	_height_b_field = _make_number_field(HEIGHT_MIN, HEIGHT_MAX, HEIGHT_STEP, 0.0, 2)
	_height_b_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_height_b_field.tooltip_text = "终点节点高程\n高程由相连道路共享,改一处两边同步抬升"
	height_row.add_child(_height_b_field)
	height_row.add_child(_label("m", FONT_SMALL, COLOR_MUTED))
	_height_a_field.value_changed.connect(_on_height_a_changed)
	_height_b_field.value_changed.connect(_on_height_b_changed)
	# @AI:VAR transition row: 0 = follow the auto shared grade, larger = flatter entry
	var ramp_row := HBoxContainer.new()
	ramp_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	road_body.add_child(ramp_row)
	var ramp_title := _label("过渡段长度", FONT_ROW, COLOR_ROW_LABEL)
	ramp_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ramp_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	ramp_row.add_child(ramp_title)
	ramp_row.add_child(_label("起", FONT_SMALL, COLOR_MUTED))
	_ramp_a_field = _make_number_field(RAMP_MIN, RAMP_MAX, RAMP_STEP, 0.0, 2)
	_ramp_a_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_ramp_a_field.tooltip_text = "起点竖曲线长度\n0 = 跟随相邻道路坡度,数值越大进出越平缓"
	ramp_row.add_child(_ramp_a_field)
	ramp_row.add_child(_label("终", FONT_SMALL, COLOR_MUTED))
	_ramp_b_field = _make_number_field(RAMP_MIN, RAMP_MAX, RAMP_STEP, 0.0, 2)
	_ramp_b_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_ramp_b_field.tooltip_text = "终点竖曲线长度\n0 = 跟随相邻道路坡度,数值越大进出越平缓"
	ramp_row.add_child(_ramp_b_field)
	ramp_row.add_child(_label("m", FONT_SMALL, COLOR_MUTED))
	_ramp_a_field.value_changed.connect(_on_ramp_a_changed)
	_ramp_b_field.value_changed.connect(_on_ramp_b_changed)
	_lane_offset_field = _number_row(road_body, "车道组偏移", LANE_OFFSET_MIN, LANE_OFFSET_MAX, LANE_OFFSET_STEP, 0.0, 2, true, false)
	_lane_offset_field.value_changed.connect(_on_lane_offset_slider)
	# @AI:WHY extra hook: the bike row lives in the editor part, base cannot call it
	_lane_offset_field.value_changed.connect(func(_value: float) -> void: _refresh_lane_total())
	_curve_reset = Button.new()
	_curve_reset.text = "重置曲线为平滑"
	_curve_reset.custom_minimum_size = Vector2(0.0, CURVE_RESET_HEIGHT)
	_curve_reset.disabled = true
	road_body.add_child(_curve_reset)
	_curve_reset.pressed.connect(func(): curve_reset_requested.emit())

	# @AI:VAR lane editor shares the surface page: one tab holds road shape + lanes
	_lane_total = _label("", FONT_SECTION, COLOR_TOTAL)
	var lane_body := _collapsible_section(surface_page, "车道设置", _lane_total)

	# @AI:VAR fixed first row: derived side bike lanes, width + direction, grey under 1m
	var bike_row := HBoxContainer.new()
	bike_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_body.add_child(bike_row)
	bike_row.add_child(_label("非机动车道", FONT_SMALL, COLOR_MUTED))
	_bike_left_label = _label("", FONT_SMALL, COLOR_ROW_LABEL)
	_bike_left_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bike_row.add_child(_bike_left_label)
	_bike_right_label = _label("", FONT_SMALL, COLOR_ROW_LABEL)
	_bike_right_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bike_row.add_child(_bike_right_label)
	# @AI:VAR bike stop-line retreat: one value per side, only editable when that strip exists
	var bike_setback_row := HBoxContainer.new()
	bike_setback_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_body.add_child(bike_setback_row)
	var bike_setback_title := _label("非机动车道退缩", FONT_SMALL, COLOR_MUTED)
	bike_setback_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	bike_setback_row.add_child(bike_setback_title)
	_bike_setback_left = _make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_bike_setback_left.custom_minimum_size = Vector2(LANE_SPEED_WIDTH, 0.0)
	_bike_setback_left.tooltip_text = "左侧非机动车道停止线后退距离(0 = 不退缩)"
	bike_setback_row.add_child(_label("左", FONT_SMALL, COLOR_MUTED))
	bike_setback_row.add_child(_bike_setback_left)
	_bike_setback_left.value_changed.connect(_on_bike_setback_changed.bind(true))
	bike_setback_row.add_child(_label("m", FONT_SMALL, COLOR_MUTED))
	_bike_setback_right = _make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_bike_setback_right.custom_minimum_size = Vector2(LANE_SPEED_WIDTH, 0.0)
	_bike_setback_right.tooltip_text = "右侧非机动车道停止线后退距离(0 = 不退缩)"
	bike_setback_row.add_child(_label("右", FONT_SMALL, COLOR_MUTED))
	bike_setback_row.add_child(_bike_setback_right)
	_bike_setback_right.value_changed.connect(_on_bike_setback_changed.bind(false))
	bike_setback_row.add_child(_label("m", FONT_SMALL, COLOR_MUTED))
	_refresh_bike_row()

	_lane_hint = _label("选择一条路段以编辑车道", FONT_SECTION, COLOR_MUTED)
	lane_body.add_child(_lane_hint)

	# @AI:VAR lane list is a scroll box of toggle buttons, rebuilt on set_lanes
	var lane_scroll := ScrollContainer.new()
	lane_scroll.custom_minimum_size = Vector2(0.0, LANE_SCROLL_HEIGHT)
	lane_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	lane_body.add_child(lane_scroll)
	_lane_scroll = lane_scroll
	_lane_buttons_box = VBoxContainer.new()
	_lane_buttons_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lane_buttons_box.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	lane_scroll.add_child(_lane_buttons_box)

	# @AI:VAR per-lane property rows: direction | width | kind, then speed, then add/remove
	var lane_props := VBoxContainer.new()
	lane_props.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	lane_body.add_child(lane_props)
	_lane_props = lane_props
	var lane_row := HBoxContainer.new()
	lane_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_row)
	_lane_dir = OptionButton.new()
	_lane_dir.add_item("正向")
	_lane_dir.add_item("反向")
	_lane_dir.custom_minimum_size = Vector2(LANE_DIRECTION_WIDTH, 0.0)
	lane_row.add_child(_lane_dir)
	_lane_width = DragNumber.new()
	_lane_width.min_value = LANE_WIDTH_MIN
	_lane_width.max_value = LANE_WIDTH_MAX
	_lane_width.step = LANE_WIDTH_STEP
	_lane_width.decimals = 2
	_lane_width.custom_minimum_size = Vector2(LANE_WIDTH_FIELD_WIDTH, 0.0)
	lane_row.add_child(_lane_width)
	var lane_width_unit := _label("m", FONT_SMALL, COLOR_MUTED)
	lane_width_unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_row.add_child(lane_width_unit)
	_lane_width.set_value(Lane.DEFAULT_WIDTH)
	_lane_kind = OptionButton.new()
	# @AI:INVARIANT option order == Lane.Kind order: index is the stored kind
	for kind in Lane.KIND_COUNT:
		_lane_kind.add_item(Lane.kind_label(kind))
	_lane_kind.custom_minimum_size = Vector2(LANE_KIND_WIDTH, 0.0)
	# @AI:WHY clip: the speed row shares this line, so the kind label must fit a narrow box
	_lane_kind.fit_to_longest_item = false
	_lane_kind.clip_text = true
	lane_row.add_child(_lane_kind)
	# @AI:VAR speed shares the direction row: field, unit, then the per-lane lock
	_lane_speed = _make_number_field(0.0, float(LaneGroup.MAX_SPEED_LIMIT), 5.0, 0.0, 0)
	_lane_speed.custom_minimum_size = Vector2(LANE_SPEED_WIDTH, 0.0)
	lane_row.add_child(_lane_speed)
	lane_row.add_child(_label("km/h", FONT_SMALL, COLOR_MUTED))
	# @AI:VAR lock pressed = whole group unified (default), released = single lane
	_lane_speed_single_button = LockButton.new()
	_lane_speed_single_button.button_size = Vector2(LANE_SPEED_MODE_WIDTH, LANE_SPEED_MODE_WIDTH)
	_lane_speed_single_button.color = COLOR_LOCK
	_lane_speed_single_button.accent = COLOR_LOCK_ACTIVE
	_lane_speed_single_button.tooltip_text = "按下整组统一限速\n弹起逐条车道设置; 0 = 不限"
	lane_row.add_child(_lane_speed_single_button)
	# @AI:WHY no-signal: the pressed default must not run the batch action while building
	_lane_speed_single_button.set_pressed_no_signal(true)
	_lane_speed_single_button.toggled.connect(_on_lane_speed_single_toggled)
	_lane_speed.value_changed.connect(_on_lane_speed_changed)
	# @AI:VAR manual junction setback: only this lane's stop line retreats from the crosswalk
	var lane_setback_row := HBoxContainer.new()
	lane_setback_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_setback_row)
	var setback_title := _label("路口退缩", FONT_ROW, COLOR_ROW_LABEL)
	setback_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	setback_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_setback_row.add_child(setback_title)
	_lane_setback = _make_number_field(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_lane_setback.custom_minimum_size = Vector2(LANE_WIDTH_FIELD_WIDTH, 0.0)
	_lane_setback.tooltip_text = "该车道停止线在路口前额外后退(仅移动停止线, 0 = 不退缩)"
	lane_setback_row.add_child(_lane_setback)
	_lane_setback.value_changed.connect(_on_lane_setback_changed)
	lane_setback_row.add_child(_label("m", FONT_SMALL, COLOR_MUTED))
	# @AI:VAR guidance arrow: shape dropdown plus size override, AUTO follows the speed rule
	var lane_arrow_row := HBoxContainer.new()
	lane_arrow_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_props.add_child(lane_arrow_row)
	var arrow_title := _label("导向箭头", FONT_ROW, COLOR_ROW_LABEL)
	arrow_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	arrow_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lane_arrow_row.add_child(arrow_title)
	_lane_arrow = OptionButton.new()
	# @AI:INVARIANT item index == Lane.Arrow id: the stored arrow is the selection
	for arrow_id in Lane.ARROW_COUNT:
		_lane_arrow.add_item(Lane.arrow_label(arrow_id))
	_lane_arrow.custom_minimum_size = Vector2(LANE_ARROW_WIDTH, 0.0)
	_lane_arrow.fit_to_longest_item = false
	_lane_arrow.clip_text = true
	_lane_arrow.tooltip_text = "车道导向箭头形状\n自动 = 行驶车道取直行, 隔离带不绘制"
	lane_arrow_row.add_child(_lane_arrow)
	_lane_arrow.item_selected.connect(_on_lane_arrow_selected)
	_lane_arrow_size = OptionButton.new()
	# @AI:INVARIANT item index == Lane.ArrowSize id
	for size_id in Lane.ARROW_SIZE_COUNT:
		_lane_arrow_size.add_item(Lane.arrow_size_label(size_id))
	_lane_arrow_size.custom_minimum_size = Vector2(LANE_ARROW_SIZE_WIDTH, 0.0)
	_lane_arrow_size.fit_to_longest_item = false
	_lane_arrow_size.clip_text = true
	_lane_arrow_size.tooltip_text = "箭头尺寸档\n自动 = 按限速选择 3m / 6m / 9m，未设限速时默认 6m"
	lane_arrow_row.add_child(_lane_arrow_size)
	_lane_arrow_size.item_selected.connect(_on_lane_arrow_size_selected)
	# @AI:VAR full-row mirror button: lane 0 is the leftmost, so the order flips with it
	_lane_reverse = Button.new()
	_lane_reverse.text = "反转车道组"
	_lane_reverse.tooltip_text = "左右镜像车道顺序, 并翻转每条行驶车道的方向\n隔离带只换位置, 限速跟随车道"
	_lane_reverse.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_props.add_child(_lane_reverse)
	_lane_reverse.pressed.connect(func(): lane_group_reverse_requested.emit())
	# @AI:VAR separator above the add buttons: visual break from the per-lane fields
	lane_props.add_child(HSeparator.new())
	var lane_buttons_row := HBoxContainer.new()
	lane_buttons_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	lane_props.add_child(lane_buttons_row)
	_lane_add = Button.new()
	_lane_add.text = "+ 添加车道"
	_lane_add.tooltip_text = "在选中车道之后插入一条机动车道"
	_lane_add.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_buttons_row.add_child(_lane_add)
	_lane_add_median = Button.new()
	_lane_add_median.text = "+ 隔离带"
	_lane_add_median.tooltip_text = "在选中车道之后插入隔离带\n可切换为绿化带/护栏"
	_lane_add_median.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lane_buttons_row.add_child(_lane_add_median)
	# @AI:VAR insert position group under the add buttons, default 下方
	var insert_row := HBoxContainer.new()
	insert_row.add_theme_constant_override("separation", LANE_FIELD_SEPARATION)
	lane_props.add_child(insert_row)
	insert_row.add_child(_label("新建位置", FONT_SMALL, COLOR_MUTED))
	var insert_group := ButtonGroup.new()
	_lane_insert_buttons.clear()
	for pos in INSERT_POS_LABELS.size():
		var insert_button := Button.new()
		insert_button.text = INSERT_POS_LABELS[pos]
		insert_button.toggle_mode = true
		insert_button.button_group = insert_group
		insert_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		insert_button.add_theme_font_size_override("font_size", FONT_SMALL)
		insert_button.button_pressed = pos == InsertPos.BELOW
		insert_button.pressed.connect(_on_lane_insert_pos_pressed.bind(pos))
		insert_row.add_child(insert_button)
		_lane_insert_buttons.append(insert_button)
	_lane_dir.item_selected.connect(_on_lane_dir_selected)
	_lane_width.value_changed.connect(_on_lane_width_changed)
	_lane_kind.item_selected.connect(_on_lane_kind_selected)
	_lane_add.pressed.connect(func(): lane_add_requested.emit())
	_lane_add_median.pressed.connect(func(): median_add_requested.emit())
	_rebuild_lane_buttons()
	_refresh_lane_controls()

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

	# @AI:VAR road marking list: wrapper lets the junction list take the page over
	_road_marking_section = VBoxContainer.new()
	_road_marking_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	marking_page.add_child(_road_marking_section)
	var marking_body := _collapsible_section(_road_marking_section, "路段标线")
	var marking_scroll := ScrollContainer.new()
	marking_scroll.custom_minimum_size = Vector2(0.0, MARKING_SCROLL_HEIGHT)
	marking_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	marking_body.add_child(marking_scroll)
	_marking_box = VBoxContainer.new()
	_marking_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_marking_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	marking_scroll.add_child(_marking_box)
	_rebuild_marking_rows()

	# @AI:VAR junction paint rows: same page as road markings, swapped by selection mode
	_junction_marking_section = VBoxContainer.new()
	_junction_marking_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	marking_page.add_child(_junction_marking_section)
	# @AI:WHY per arm slots: junction paint is stored on each connected edge, like road paint
	var junction_marking_body := _collapsible_section(_junction_marking_section, "路口标线")
	var junction_marking_scroll := ScrollContainer.new()
	junction_marking_scroll.custom_minimum_size = Vector2(0.0, MARKING_SCROLL_HEIGHT)
	junction_marking_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	junction_marking_body.add_child(junction_marking_scroll)
	_junction_marking_box = VBoxContainer.new()
	_junction_marking_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_junction_marking_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	junction_marking_scroll.add_child(_junction_marking_box)
	# @AI:VAR clear-all row: outside the scroll so it never scrolls away with the paint rows
	_junction_markings_clear = SaveConfirmButton.new()
	_junction_markings_clear.set_action("清除所有", true)
	_junction_markings_clear.set_action_tooltip("清除本节点全部路口/过渡段标线,斑马线不受影响")
	_junction_markings_clear.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	_junction_markings_clear.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_junction_markings_clear.visible = false
	junction_marking_body.add_child(_junction_markings_clear)
	_junction_markings_clear.confirmed.connect(func(): junction_markings_clear_requested.emit())

	# @AI:VAR crosswalk rows: child menu of 路口标线, per arm band length + colour
	_crosswalk_section = VBoxContainer.new()
	_crosswalk_section.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	junction_marking_body.add_child(_crosswalk_section)
	var crosswalk_body := _collapsible_section(_crosswalk_section, "斑马线")
	_crosswalk_box = GridContainer.new()
	_crosswalk_box.columns = 2
	_crosswalk_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_crosswalk_box.add_theme_constant_override("h_separation", LANE_ROW_SEPARATION)
	_crosswalk_box.add_theme_constant_override("v_separation", LANE_ROW_SEPARATION)
	crosswalk_body.add_child(_crosswalk_box)

	# @AI:VAR junction page: arm offsets with bulk check buttons, then the detail toggles
	_section(junction_page, "交口手臂偏移")
	_junction_hint = _label("勾选道路显示偏移控制柄，可多选", FONT_SECTION, COLOR_MUTED)
	junction_page.add_child(_junction_hint)
	var arm_tools := HBoxContainer.new()
	arm_tools.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	junction_page.add_child(arm_tools)
	_arm_all_button = Button.new()
	_arm_all_button.text = "全选"
	_arm_all_button.theme_type_variation = &"GhostButton"
	_arm_all_button.focus_mode = Control.FOCUS_NONE
	_arm_all_button.tooltip_text = "显示全部连接道路的偏移控制柄"
	_arm_all_button.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	arm_tools.add_child(_arm_all_button)
	_arm_all_button.pressed.connect(_on_arm_select_all.bind(true))
	_arm_none_button = Button.new()
	_arm_none_button.text = "清空"
	_arm_none_button.theme_type_variation = &"GhostButton"
	_arm_none_button.focus_mode = Control.FOCUS_NONE
	_arm_none_button.tooltip_text = "隐藏全部偏移控制柄"
	_arm_none_button.custom_minimum_size = Vector2(PRESET_BUTTON_WIDTH, 0.0)
	arm_tools.add_child(_arm_none_button)
	_arm_none_button.pressed.connect(_on_arm_select_all.bind(false))
	_junction_arms_box = VBoxContainer.new()
	_junction_arms_box.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	junction_page.add_child(_junction_arms_box)
	junction_page.add_child(HSeparator.new())
	_section(junction_page, "路口细节")
	_crosswalk_check = CheckBox.new()
	_crosswalk_check.text = "自动生成斑马线"
	_crosswalk_check.button_pressed = true
	junction_page.add_child(_crosswalk_check)
	_crosswalk_check.toggled.connect(_on_crosswalks_toggled)
	_lights_check = CheckBox.new()
	_lights_check.text = "自动生成红绿灯"
	_lights_check.button_pressed = true
	junction_page.add_child(_lights_check)
	_lights_check.toggled.connect(_on_lights_toggled)
	_transition_median_check = CheckBox.new()
	_transition_median_check.text = "自动生成过渡隔离带"
	_transition_median_check.button_pressed = true
	_transition_median_check.tooltip_text = "过渡段自动连接两侧道路的绿化带与护栏"
	junction_page.add_child(_transition_median_check)
	_transition_median_check.toggled.connect(_on_transition_median_toggled)
	# @AI:VAR manual pairing rows: shown only for a deg-2 node whose arms carry medians
	_transition_pair_box = VBoxContainer.new()
	_transition_pair_box.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	_transition_pair_box.visible = false
	junction_page.add_child(_transition_pair_box)
	_prop_card.panel.visible = false

	# @AI:VAR props tab: per-object tree settings, level with the surface and marking tabs
	var props_page := _tab_page(inspector_box, Tab.PROPS)
	var props_body := _collapsible_section(props_page, "人行道摆件")
	_prop_enabled_check = CheckBox.new()
	_prop_enabled_check.text = "生成树木"
	_prop_enabled_check.tooltip_text = "关闭后该对象的人行道不再摆放树木"
	props_body.add_child(_prop_enabled_check)
	_prop_enabled_check.toggled.connect(_on_prop_enabled_toggled)
	_prop_species_left = _prop_species_row(props_body, "左侧树种", true)
	_prop_species_right = _prop_species_row(props_body, "右侧树种", false)
	_prop_spacing_field = _number_row(props_body, "间距 (m)",
		SidewalkPropSettings.SPACING_MIN, SidewalkPropSettings.SPACING_MAX, 0.25,
		SidewalkPropSettings.SPACING_DEFAULT, 2)
	_prop_offset_field = _number_row(props_body, "横向偏移 (m)",
		SidewalkPropSettings.LATERAL_OFFSET_MIN, SidewalkPropSettings.LATERAL_OFFSET_MAX, 0.25,
		SidewalkPropSettings.LATERAL_OFFSET_DEFAULT, 2)
	_prop_range_field = _number_row(props_body, "横向范围 (m)",
		SidewalkPropSettings.LATERAL_RANGE_MIN, SidewalkPropSettings.LATERAL_RANGE_MAX, 0.25,
		SidewalkPropSettings.LATERAL_RANGE_DEFAULT, 2)
	_prop_margin_start_field = _number_row(props_body, "起点余量 (m)",
		SidewalkPropSettings.MARGIN_MIN, SidewalkPropSettings.MARGIN_MAX, 0.5,
		SidewalkPropSettings.MARGIN_DEFAULT, 1)
	_prop_margin_end_field = _number_row(props_body, "终点余量 (m)",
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
	_prop_edge_clear_button.custom_minimum_size = Vector2(0.0, CLEAR_BUTTON_HEIGHT)
	_prop_edge_clear_button.visible = false
	props_body.add_child(_prop_edge_clear_button)
	_prop_edge_clear_button.pressed.connect(_on_prop_clear_pressed)
	_refresh_prop_controls()

	# @AI:VAR bottom status pill: replaces the old info block inside the main card
	_make_status_bar(stack)

	# @AI:VAR bottom build bar: modes, constraints and preset cards, build tool only
	_make_build_bar(stack)
	_fill_replace_presets()

	# @AI:VAR eyedropper entry: round floating button bottom left, outside the hideable stack
	_make_eyedropper_button(root)

	# @AI:VAR paint quick editor: smaller floating panel, drag it by its blank area
	_popup = PanelContainer.new()
	_popup.name = "MarkingPopup"
	_popup.custom_minimum_size = Vector2(POPUP_WIDTH, 0.0)
	_popup.mouse_filter = Control.MOUSE_FILTER_STOP
	_popup.visible = false
	var popup_style := style.duplicate() as StyleBoxFlat
	popup_style.set_content_margin_all(POPUP_MARGIN)
	_popup.add_theme_stylebox_override("panel", popup_style)
	_popup.gui_input.connect(_on_popup_gui_input)
	stack.add_child(_popup)
	var popup_box := VBoxContainer.new()
	# @AI:WHY PASS: blank areas must bubble presses to the popup so it can be dragged
	popup_box.mouse_filter = Control.MOUSE_FILTER_PASS
	popup_box.add_theme_constant_override("separation", POPUP_SEPARATION)
	_popup.add_child(popup_box)
	_popup_form = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingForm
	_fill_marking_form_option(_popup_form)
	_popup_form.custom_minimum_size = Vector2(0.0, POPUP_ROW_HEIGHT)
	popup_box.add_child(_popup_form)
	_popup_form.item_selected.connect(_on_popup_form_selected)
	_popup_pattern = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingPattern
	_fill_marking_pattern_option(_popup_pattern)
	_popup_pattern.custom_minimum_size = Vector2(0.0, POPUP_ROW_HEIGHT)
	popup_box.add_child(_popup_pattern)
	_popup_pattern.item_selected.connect(_on_popup_pattern_selected)
	_popup_color = OptionButton.new()
	# @AI:INVARIANT option index == RoadEdge.MarkingColor
	_fill_marking_color_option(_popup_color)
	_popup_color.custom_minimum_size = Vector2(0.0, POPUP_ROW_HEIGHT)
	popup_box.add_child(_popup_color)
	_popup_color.item_selected.connect(_on_popup_color_selected)
	# @AI:VAR zebra band length: only shown while a crosswalk paint is edited
	_popup_length_row = HBoxContainer.new()
	_popup_length_row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	popup_box.add_child(_popup_length_row)
	_popup_length = _make_number_field(
		RoadEdge.CROSSWALK_LENGTH_MIN, RoadEdge.CROSSWALK_LENGTH_MAX, 0.25,
		RoadEdge.DEFAULT_CROSSWALK_LENGTH, 2)
	_popup_length.tooltip_text = "斑马线条带长度(行人左右方向)"
	_popup_length.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_popup_length_row.add_child(_popup_length)
	_popup_length.value_changed.connect(_on_popup_length_changed)
	var popup_length_unit := _label("m", FONT_SMALL, COLOR_MUTED)
	popup_length_unit.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_popup_length_row.add_child(popup_length_unit)
	_popup_curve_head = HBoxContainer.new()
	popup_box.add_child(_popup_curve_head)
	var popup_curve_title := _label("连线弧度", FONT_SMALL, COLOR_ROW_LABEL)
	popup_curve_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_popup_curve_head.add_child(popup_curve_title)
	_popup_curve_value = _label("%d %%" % int(LINE_CURVE_DEFAULT), FONT_SMALL, COLOR_VALUE)
	_popup_curve_head.add_child(_popup_curve_value)
	_popup_curve = HSlider.new()
	_popup_curve.min_value = LINE_CURVE_MIN
	_popup_curve.max_value = LINE_CURVE_MAX
	_popup_curve.step = LINE_CURVE_STEP
	_popup_curve.value = LINE_CURVE_DEFAULT
	_popup_curve.custom_minimum_size = Vector2(0.0, POPUP_SLIDER_HEIGHT)
	popup_box.add_child(_popup_curve)
	_bind_slider_reset(_popup_curve, LINE_CURVE_DEFAULT)
	_popup_curve.value_changed.connect(_on_popup_curve_slider)
	_popup_delete = Button.new()
	_popup_delete.text = "删除标线"
	_popup_delete.theme_type_variation = &"DangerButton"
	_popup_delete.custom_minimum_size = Vector2(0.0, POPUP_ROW_HEIGHT)
	popup_box.add_child(_popup_delete)
	_popup_delete.pressed.connect(_on_popup_delete_pressed)

	# @AI:VAR hide toggle: always visible above the cards, collapses to a left edge strip
	_hide_button = Button.new()
	_hide_button.text = "隐藏"
	_hide_button.theme_type_variation = &"GhostButton"
	_hide_button.focus_mode = Control.FOCUS_NONE
	_hide_button.tooltip_text = "隐藏界面 (Tab)"
	_hide_button.custom_minimum_size = HIDE_BUTTON_SIZE
	_hide_button.size = HIDE_BUTTON_SIZE
	_hide_button.position = STACK_OFFSET
	_hide_button.pressed.connect(_toggle_hud_hidden)
	root.add_child(_hide_button)

	# @AI:VAR radial wheel: last child of root so it paints above every card
	radial_menu = RoadRadialMenu.new()
	radial_menu.name = "RadialMenu"
	radial_menu.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_child(radial_menu)

	# @AI:WHY free cards have no container: seed each rect from its own content minimum
	_update_card_scrolls()
	_load_layout()
	_layout_status()

	get_window().size_changed.connect(_on_window_resized)
	_update_hud_scale()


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


# @AI:FN <=_ready, _on_window_resized ; mirror the live window size in the dropdown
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


# @AI:FN <=lane field handlers ; guard: no sync echo and a lane must be selected
func _can_edit_lane() -> bool:
	return not _is_syncing and _selected_lane >= 0 and _selected_lane < _lanes.size()


# @AI:FN <=lane speed handlers ; one speed broadcast to every lane of the group
func _apply_group_speed(speed: int) -> void:
	if _lane_speeds.size() != _lanes.size():
		_lane_speeds.resize(_lanes.size())
	for i in _lane_speeds.size():
		_lane_speeds[i] = speed
	_refresh_lane_buttons()
	lane_speeds_changed.emit(_lane_speeds.duplicate())


# @AI:FN <=width field ; refresh the lane total first, emit gated
func _on_width_slider(value: float) -> void:
	_road_width = value
	_refresh_lane_total()
	if _is_syncing:
		return
	width_changed.emit(value)


# @AI:FN -> main.gd:_on_node_height_changed ; elevation lives on the shared node
func _on_height_a_changed(value: float) -> void:
	if _is_syncing:
		return
	node_height_changed.emit(false, value)


# @AI:FN -> main.gd:_on_node_height_changed ; elevation lives on the shared node
func _on_height_b_changed(value: float) -> void:
	if _is_syncing:
		return
	node_height_changed.emit(true, value)


# @AI:FN -> main.gd:_on_vertical_curve_changed ; edge-scoped transition length
func _on_ramp_a_changed(value: float) -> void:
	if _is_syncing:
		return
	vertical_curve_changed.emit(false, value)


# @AI:FN -> main.gd:_on_vertical_curve_changed ; edge-scoped transition length
func _on_ramp_b_changed(value: float) -> void:
	if _is_syncing:
		return
	vertical_curve_changed.emit(true, value)


# @AI:FN -> main_base.gd:_on_lane_forward_changed -> RoadGraph.set_lane_forward
func _on_lane_dir_selected(index: int) -> void:
	if not _can_edit_lane():
		return
	var forward := index == LANE_DIRECTION_FORWARD
	_lanes[_selected_lane].forward = forward
	_refresh_lane_buttons()
	_refresh_marking_auto_labels()
	lane_forward_changed.emit(_selected_lane, forward)


# @AI:FN -> main_base.gd:_on_lane_width_changed ; mirror updated first so UI stays responsive
# @AI:WHY clamp here: the graph stores raw metres, so the median legal span is enforced once
func _on_lane_width_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var lane := _lanes[_selected_lane]
	var clamped := value
	if Lane.is_median(lane.kind):
		clamped = Lane.fit_width(lane.kind, value)
		var limits := Lane.width_range(lane.kind)
		if not is_equal_approx(clamped, value):
			# @AI:WHY silent write: the field must show the clamped value without a second emit
			_lane_width.set_value(clamped)
		# @AI:WHY bound hint: a typed 0.1 or 25 is clamped by the field before the signal fires
		if not is_equal_approx(clamped, lane.width) and (is_equal_approx(clamped, limits.x) or is_equal_approx(clamped, limits.y)):
			set_info(Lane.width_hint(lane.kind))
	lane.width = clamped
	_refresh_lane_buttons()
	_refresh_lane_total()
	lane_width_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_lane_kind_changed ; option index == Lane.Kind
# @AI:WHY fit_width: a rail locks to 0.25 m and green falls back into its legal span
func _on_lane_kind_selected(index: int) -> void:
	if not _can_edit_lane():
		return
	var kind := Lane.clamp_kind(index)
	var lane := _lanes[_selected_lane]
	lane.kind = kind
	var fitted := Lane.fit_width(kind, lane.width) if Lane.is_median(kind) else clampf(lane.width, LANE_WIDTH_MIN, LANE_WIDTH_MAX)
	var width_shifted := not is_equal_approx(fitted, lane.width)
	lane.width = fitted
	_refresh_lane_buttons()
	_refresh_lane_controls()
	_refresh_marking_auto_labels()
	lane_kind_changed.emit(_selected_lane, kind)
	# @AI:WHY second emit: turning a wide median into a road lane must not keep its old metres
	if width_shifted:
		lane_width_changed.emit(_selected_lane, fitted)


# @AI:FN -> main_base.gd:_on_lane_setback_changed ; manual stop-line retreat of this lane
func _on_lane_setback_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var setback := clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	_is_syncing = true
	_lane_setback.set_value(setback)
	_is_syncing = false
	_lanes[_selected_lane].setback = setback
	_refresh_lane_buttons()
	lane_setback_changed.emit(_selected_lane, setback)


# @AI:FN -> main_base.gd:_on_lane_arrow_changed ; guidance arrow shape of this lane
func _on_lane_arrow_selected(arrow: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow(arrow)
	_lanes[_selected_lane].arrow = clamped
	_refresh_lane_buttons()
	lane_arrow_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_lane_arrow_size_changed ; manual size class override
func _on_lane_arrow_size_selected(size: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow_size(size)
	_lanes[_selected_lane].arrow_size = clamped
	lane_arrow_size_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_bike_setback_changed ; side strip retreat, edge owns the value
func _on_bike_setback_changed(value: float, left: bool) -> void:
	if _is_syncing:
		return
	var field := _bike_setback_left if left else _bike_setback_right
	# @AI:WHY no strip on that side: reset the widget instead of writing a dead value
	if not field.editable:
		_refresh_bike_row()
		return
	var clamped := clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	_is_syncing = true
	if left:
		_bike_setback_left.set_value(clamped)
	else:
		_bike_setback_right.set_value(clamped)
	_is_syncing = false
	if left:
		_bike_setback_l = clamped
	else:
		_bike_setback_r = clamped
	bike_setback_changed.emit(left, clamped)


# @AI:FN <=speed mode lock ; pressed = whole group, released = single lane
# @AI:WHY pressing applies the displayed value to the group: the lock itself is the batch action
func _on_lane_speed_single_toggled(pressed: bool) -> void:
	_lane_speed_single = not pressed
	if _lane_speed_single or not _can_edit_lane():
		return
	var speed := LaneGroup.snap_speed(int(_lane_speed.get_value()))
	_apply_group_speed(speed)


# @AI:FN -> main_base.gd speed handlers ; 0 = no limit, snaps to 5 km/h
func _on_lane_speed_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var speed := LaneGroup.snap_speed(int(value))
	_is_syncing = true
	_lane_speed.set_value(float(speed))
	_is_syncing = false
	if _lane_speed_single:
		if _lane_speeds.size() != _lanes.size():
			_lane_speeds.resize(_lanes.size())
		_lane_speeds[_selected_lane] = speed
		_refresh_lane_buttons()
		lane_speed_changed.emit(_selected_lane, speed)
		return
	_apply_group_speed(speed)


# @AI:BLOCK tags=props,scope,tree,handlers
# @AI:FN <=_ready ; one species dropdown, item index == PropSideSettings.Species
func _prop_species_row(parent: VBoxContainer, title: String, left: bool) -> OptionButton:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
	parent.add_child(row)
	var title_label := _label(title, FONT_ROW, COLOR_ROW_LABEL)
	title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	row.add_child(title_label)
	var option := OptionButton.new()
	# @AI:INVARIANT item index == PropSideSettings.Species: the label table keeps the order
	for species: int in PropSideSettings.SPECIES_COUNT:
		option.add_item(PROP_SPECIES_LABELS[species])
	option.custom_minimum_size = Vector2(PROP_SPECIES_WIDTH, 0.0)
	row.add_child(option)
	option.item_selected.connect(_on_prop_species_selected.bind(left))
	return option


# @AI:FN <=props enabled checkbox ; writes the selected road draft then publishes
func _on_prop_enabled_toggled(on: bool) -> void:
	if _prop_sync:
		return
	_prop_target().enabled = on
	_commit_prop_change()


# @AI:FN <=props species dropdowns ; writes left/right species then publishes
func _on_prop_species_selected(index: int, left: bool) -> void:
	if _prop_sync:
		return
	var settings := _prop_target()
	if left:
		settings.left.species = index
	else:
		settings.right.species = index
	_commit_prop_change()


# @AI:FN <=props spacing field
func _on_prop_spacing_changed(value: float) -> void:
	if _prop_sync:
		return
	_prop_target().spacing_m = value
	_commit_prop_change()


# @AI:FN <=props lateral offset field
func _on_prop_offset_changed(value: float) -> void:
	if _prop_sync:
		return
	_prop_target().lateral_offset_m = value
	_commit_prop_change()


# @AI:FN <=props lateral range field
func _on_prop_range_changed(value: float) -> void:
	if _prop_sync:
		return
	_prop_target().lateral_range_m = value
	_commit_prop_change()


# @AI:FN <=props start margin field
func _on_prop_margin_start_changed(value: float) -> void:
	if _prop_sync:
		return
	_prop_target().margin_start_m = value
	_commit_prop_change()


# @AI:FN <=props end margin field
func _on_prop_margin_end_changed(value: float) -> void:
	if _prop_sync:
		return
	_prop_target().margin_end_m = value
	_commit_prop_change()


# @AI:FN <=props clear button ; main_ui owns the graph write, the HUD only asks
func _on_prop_clear_pressed() -> void:
	prop_override_clear_requested.emit()


# @AI:FN <=props handlers ; sanitize the road draft, mirror it back, then publish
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
	prop_settings_changed.emit()


# @AI:BLOCK tags=tool,api
# @AI:FN <=main.gd:_set_tool (keyboard shortcuts) ; guarded to avoid tool_changed echo
func set_tool(tool: int) -> void:
	_is_syncing = true
	_sync_tool_visuals(tool)
	_is_syncing = false


# @AI:FN <=main_base.gd:_push_default_params ; <=main_ui.gd:_update_info ; pushes edge/default params
func set_values(width: float, sidewalk_left: float, sidewalk_right: float) -> void:
	_is_syncing = true
	_width_field.set_value(width)
	_sidewalk_left_field.set_value(sidewalk_left)
	_sidewalk_right_field.set_value(sidewalk_right)
	_road_width = width
	_is_syncing = false
	_refresh_lane_total()


# @AI:FN <=main_ui.gd:_update_info ; node elevations + transition lengths of the selected road
func set_elevation(height_a: float, height_b: float, ramp_a: float, ramp_b: float) -> void:
	_is_syncing = true
	_height_a_field.set_value(height_a)
	_height_b_field.set_value(height_b)
	_ramp_a_field.set_value(ramp_a)
	_ramp_b_field.set_value(ramp_b)
	_is_syncing = false


# @AI:FN <=main_ui.gd:_update_info ; card visibility + tab set from SelectionMode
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
	_arm_all_button.disabled = _arm_rows.is_empty()
	_arm_none_button.disabled = _arm_rows.is_empty()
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
	_arm_all_button.disabled = true
	_arm_none_button.disabled = true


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
# @AI:FN <=main_ui.gd:_update_info ; status pill text + accent flash on real changes
func set_info(text: String) -> void:
	if _info == null or text == _status_last:
		return
	_status_last = text
	_info.text = text
	call_deferred("_layout_status")
	_pulse_status()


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


# @AI:FN <=main_ui.gd:_update_info junction branch ; per node switch read back, echo guarded
func set_transition_median(on: bool) -> void:
	_is_syncing = true
	_transition_median_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=main_ui.gd:_update_info junction branch ; one dropdown per median run of the seam
# @AI:INVARIANT row indexes stay parallel to _transition_pair_entries: signals bind by int
func set_transition_median_pairs(entries: Array[MedianPairEntry]) -> void:
	_is_syncing = true
	_transition_pair_entries = entries
	_ensure_transition_pair_rows(entries.size())
	for i in entries.size():
		_fill_transition_pair_row(_transition_pair_rows[i], entries[i])
	_transition_pair_box.visible = not entries.is_empty()
	_is_syncing = false
	# @AI:WHY refresh after the rows exist: the card scroll height is cached per tab switch
	_update_card_scrolls()


# @AI:FN <=set_transition_median_pairs ; reuse row widgets so a sync keeps the panel layout
func _ensure_transition_pair_rows(count: int) -> void:
	while _transition_pair_rows.size() > count:
		var extra: OptionButton = _transition_pair_rows.pop_back()
		extra.get_parent().queue_free()
	while _transition_pair_rows.size() < count:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", LANE_ROW_SEPARATION)
		_transition_pair_box.add_child(row)
		var label := _label("", FONT_SECTION, COLOR_MUTED)
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		label.clip_text = true
		row.add_child(label)
		var option := OptionButton.new()
		option.fit_to_longest_item = false
		option.clip_text = true
		option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(option)
		option.item_selected.connect(_on_transition_pair_selected.bind(_transition_pair_rows.size()))
		_transition_pair_rows.append(option)


# @AI:FN <=set_transition_median_pairs ; label + items: auto, unjoined, same-kind partners
func _fill_transition_pair_row(option: OptionButton, entry: MedianPairEntry) -> void:
	var label := option.get_parent().get_child(0) as Label
	if label != null:
		label.text = entry.label
	option.clear()
	option.add_item("自动(就近)")
	option.add_item("不连接")
	var selected := 1 if entry.mode == RoadGraph.MedianLink.NONE else 0
	for i in entry.peers.size():
		var peer := entry.peers[i]
		option.add_item(entry.peer_labels[i] if i < entry.peer_labels.size() else "同类隔离带")
		if entry.mode == RoadGraph.MedianLink.PAIR and peer.x == entry.peer_edge and peer.y == entry.peer_lane:
			selected = i + 2
	option.select(selected)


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


# @AI:FN <=main_ui.gd:_refresh_network_stats ; same text is skipped, empty never hides
func set_network_stats(text: String) -> void:
	if _stats_label == null:
		return
	if _stats_label.text != text:
		_stats_label.text = text
