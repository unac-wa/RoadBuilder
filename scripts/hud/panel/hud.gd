class_name RoadHUD
extends RoadHUDPropPanel

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_part7_shell|extends=hud_prop_panel.gd|deps=hud_prop_panel.gd,hud_lane_panel.gd,hud_marking_panel.gd,hud_junction_panel.gd,hud_editor.gd,hud_base.gd,ui_theme.gd,ui_factory.gd|callers=main.gd,main_ui.gd,main_base.gd|next=none|risk=3
#@ai:split=part7/7|next=none
#@ai:tags=hud,panel,toolbar,selection,window,resolution,ui.scale,status.bar,help,history,measure,stats,ready,orchestrator
# @AI:CHAIN hud_base.gd -> hud_marking_panel.gd -> hud_junction_panel.gd -> hud_editor.gd -> hud_lane_panel.gd -> hud_prop_panel.gd -> hud.gd
# @AI:INVARIANT full HUD invariant list + palette live in hud_base.gd (part 1)
# @AI:CONSTRAINT _ready only orchestrates: builder order fixes node z-order and tab page order
# @AI:CONSTRAINT a part may call only itself or an earlier part; this shell may call them all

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


# @AI:BLOCK tags=ready,orchestrator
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
	_build_card_header(vbox)
	_build_toolbar(vbox)
	_build_help_box(vbox)
	_build_build_options(vbox)
	_build_actions(vbox)
	# @AI:VAR save/load block: folded by default, it is a session action like clear/reset
	_make_save_section(vbox)
	_build_display_panel(vbox)

	# @AI:VAR inspector card: tabs split the old stacked sections into one page each
	var inspector := _card_panel(stack, style, CARD_ROAD, "属性检查器")
	_prop_card = inspector
	_build_inspector(inspector.content)

	# @AI:VAR bottom status pill: replaces the old info block inside the main card
	_make_status_bar(stack)
	# @AI:VAR perf readout: fixed top right FPS + vehicle count
	_make_perf_readout(stack)
	# @AI:VAR bottom build bar: modes, constraints and preset cards, build tool only
	_make_build_bar(stack)
	_fill_replace_presets()
	# @AI:VAR eyedropper entry: round floating button bottom left, outside the hideable stack
	_make_eyedropper_button(root)
	# @AI:VAR paint quick editor: smaller floating panel, drag it by its blank area
	_build_marking_popup(stack, style)
	# @AI:VAR hide toggle: always visible above the cards, collapses to a left edge strip
	_build_hide_button(root)
	# @AI:VAR radial wheel: last child of root so it paints above every card
	_build_radial_menu(root)

	# @AI:WHY free cards have no container: seed each rect from its own content minimum
	_update_card_scrolls()
	_load_layout()
	_layout_status()

	get_window().size_changed.connect(_on_window_resized)
	_update_hud_scale()


# @AI:FN <=_ready ; tab bar + one page per Tab, then each page builder in its owning part
# @AI:WHY page order is fixed: road, lane, preset, marking, junction marking, junction, signal, props
func _build_inspector(inspector_box: VBoxContainer) -> void:
	_make_tabs(inspector_box)
	var surface_page := _tab_page(inspector_box, Tab.SURFACE)
	var marking_page := _tab_page(inspector_box, Tab.MARKINGS)
	var preset_page := _tab_page(inspector_box, Tab.PRESETS)
	var junction_page := _tab_page(inspector_box, Tab.JUNCTION)
	var signal_page := _tab_page(inspector_box, Tab.SIGNAL)
	_build_road_panel(surface_page)
	_build_lane_panel(surface_page)
	_build_preset_panel(preset_page)
	_build_marking_panel(marking_page)
	_build_junction_marking_panel(marking_page)
	_build_junction_panel(junction_page)
	_build_signal_panel(signal_page)
	_build_prop_panel(inspector_box)


func _build_card_header(vbox: VBoxContainer) -> void:
	# @AI:VAR subtitle row hosts the help toggle: the old 工具 header row is gone
	var subtitle_row := HBoxContainer.new()
	subtitle_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	vbox.add_child(subtitle_row)
	var subtitle := HudUiFactory.label("道路建造器 · 曲线道路与逐车道编辑", FONT_SUBTITLE, COLOR_SUBTITLE)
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


func _build_toolbar(vbox: VBoxContainer) -> void:
	# @AI:VAR tool grid: row1 select/build/dozer, row2 marking, row3 topology tools
	# @AI:WHY ButtonGroup makes tools mutually exclusive; ids are Tool.*
	var group := ButtonGroup.new()
	var tool_top := HudUiFactory.tool_strip(vbox, LANE_BUTTON_SEPARATION)
	_select_button = HudUiFactory.tool_button(tool_top, "选择 [1]", group, "选择 · 快捷键 1\n点选节点/路段，拖动节点形成曲线", CONTROL_HEIGHT)
	_build_button = HudUiFactory.tool_button(tool_top, "建造 [2]", group, "建造 · 快捷键 2\n左键连续放置节点，右键或 Esc 结束", CONTROL_HEIGHT)
	_delete_button = HudUiFactory.tool_button(tool_top, "推土机 [3]", group, "推土机 · 快捷键 3\n删除节点或路段", CONTROL_HEIGHT)
	var tool_middle := HudUiFactory.tool_strip(vbox, LANE_BUTTON_SEPARATION)
	_line_button = HudUiFactory.tool_button(tool_middle, "设置标线 [4]", group, "设置标线 · 快捷键 4\n连接端点顶点绘制自定义标线", CONTROL_HEIGHT)
	var tool_bottom := HudUiFactory.tool_strip(vbox, LANE_BUTTON_SEPARATION)
	_split_button = HudUiFactory.tool_button(tool_bottom, "增节点 [5]", group, "增节点 · 快捷键 5\n在点击处插入节点", CONTROL_HEIGHT)
	_merge_button = HudUiFactory.tool_button(tool_bottom, "删节点 [6]", group, "删节点 · 快捷键 6\n合并两段道路并删除中间节点", CONTROL_HEIGHT)
	_cross_button = HudUiFactory.tool_button(tool_bottom, "成交口 [7]", group, "成交口 · 快捷键 7\n在两条道路交叉处生成路口", CONTROL_HEIGHT)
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
	_measure_label = HudUiFactory.label("", FONT_SMALL, COLOR_HINT)
	_measure_label.visible = false
	_measure_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(_measure_label)

	# @AI:VAR stats row: always visible so an empty network still reports zero
	_stats_label = HudUiFactory.label("", FONT_SMALL, COLOR_HINT)
	_stats_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	vbox.add_child(_stats_label)


func _build_help_box(vbox: VBoxContainer) -> void:
	# @AI:VAR help foldout: collapsed by default so the main card stays short
	_help_box = VBoxContainer.new()
	_help_box.visible = false
	_help_box.add_theme_constant_override("separation", CARD_SEPARATION)
	vbox.add_child(_help_box)
	_help_box.add_child(HSeparator.new())
	_help_box.add_child(HudUiFactory.label(
		"左键 按当前工具操作 · 右键点击或 Esc 结束连续建造\n右键拖动 弹出工具轮盘, 松开执行: 上 设置标线 / 右 节点(再滑出 增节点·删节点)\n选择模式拖动节点形成曲线\n拖动蓝/红球调整贝塞尔控制点\n选中路口勾选道路，拖动黄/青球偏移端面\n属性检查器按 路面/标线/预设 分页，选路口切到交口页\n按住 Shift 建造时按 15° 吸附方向\n中键旋转  滚轮缩放  WASD 平移  Tab 隐藏界面",
		FONT_SMALL, COLOR_HINT))


func _build_build_options(vbox: VBoxContainer) -> void:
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
	var curve_title := HudUiFactory.label("连线弧度", FONT_ROW, COLOR_ROW_LABEL)
	curve_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	curve_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	line_curve_row.add_child(curve_title)
	_line_curve_value = HudUiFactory.label("%d %%" % int(LINE_CURVE_DEFAULT), FONT_VALUE, COLOR_VALUE)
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


func _build_actions(vbox: VBoxContainer) -> void:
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


func _build_display_panel(vbox: VBoxContainer) -> void:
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
	var scale_title := HudUiFactory.label("UI 缩放", FONT_ROW, COLOR_ROW_LABEL)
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


func _build_road_panel(surface_page: VBoxContainer) -> void:
	var road_body := _collapsible_section(surface_page, "路面参数")
	# @AI:VAR width row: lane-total lock sits immediately left of the width field
	var width_row := HBoxContainer.new()
	width_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	road_body.add_child(width_row)
	var width_title := HudUiFactory.label("道路宽度", FONT_ROW, COLOR_ROW_LABEL)
	width_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	width_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	width_row.add_child(width_title)
	var width_lock_label := HudUiFactory.label("车道总宽", FONT_SMALL, COLOR_MUTED)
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
	width_row.add_child(HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED))
	_width_field.value_changed.connect(_on_width_slider)
	# @AI:VAR sidewalks share one row: 左/右 tags keep the two fields unambiguous
	var sidewalk_row := HBoxContainer.new()
	sidewalk_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	road_body.add_child(sidewalk_row)
	var sidewalk_title := HudUiFactory.label("人行道宽度", FONT_ROW, COLOR_ROW_LABEL)
	sidewalk_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sidewalk_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	sidewalk_row.add_child(sidewalk_title)
	sidewalk_row.add_child(HudUiFactory.label("左", FONT_SMALL, COLOR_MUTED))
	_sidewalk_left_field = _make_number_field(SIDEWALK_MIN, SIDEWALK_MAX, SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_left_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_sidewalk_left_field.tooltip_text = "左人行道宽度\n直接输入，或按住左键左右拖动"
	sidewalk_row.add_child(_sidewalk_left_field)
	sidewalk_row.add_child(HudUiFactory.label("右", FONT_SMALL, COLOR_MUTED))
	_sidewalk_right_field = _make_number_field(SIDEWALK_MIN, SIDEWALK_MAX, SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_right_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_sidewalk_right_field.tooltip_text = "右人行道宽度\n直接输入，或按住左键左右拖动"
	sidewalk_row.add_child(_sidewalk_right_field)
	sidewalk_row.add_child(HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED))
	_sidewalk_left_field.value_changed.connect(_on_sidewalk_left_slider)
	_sidewalk_right_field.value_changed.connect(_on_sidewalk_right_slider)
	_stop_solid_field = _number_row(road_body, "停止线前实线长度", STOP_SOLID_MIN, STOP_SOLID_MAX, STOP_SOLID_STEP, RoadEdge.DEFAULT_STOP_SOLID, 2)
	_stop_solid_field.value_changed.connect(_on_stop_solid_slider)
	# @AI:VAR elevation row: node heights are shared by every incident road
	var height_row := HBoxContainer.new()
	height_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	road_body.add_child(height_row)
	var height_title := HudUiFactory.label("节点高程", FONT_ROW, COLOR_ROW_LABEL)
	height_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	height_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	height_row.add_child(height_title)
	height_row.add_child(HudUiFactory.label("起", FONT_SMALL, COLOR_MUTED))
	_height_a_field = _make_number_field(HEIGHT_MIN, HEIGHT_MAX, HEIGHT_STEP, 0.0, 2)
	_height_a_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_height_a_field.tooltip_text = "起点节点高程\n高程由相连道路共享,改一处两边同步抬升"
	height_row.add_child(_height_a_field)
	height_row.add_child(HudUiFactory.label("终", FONT_SMALL, COLOR_MUTED))
	_height_b_field = _make_number_field(HEIGHT_MIN, HEIGHT_MAX, HEIGHT_STEP, 0.0, 2)
	_height_b_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_height_b_field.tooltip_text = "终点节点高程\n高程由相连道路共享,改一处两边同步抬升"
	height_row.add_child(_height_b_field)
	height_row.add_child(HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED))
	_height_a_field.value_changed.connect(_on_height_a_changed)
	_height_b_field.value_changed.connect(_on_height_b_changed)
	# @AI:VAR transition row: 0 = follow the auto shared grade, larger = flatter entry
	var ramp_row := HBoxContainer.new()
	ramp_row.add_theme_constant_override("separation", LANE_BUTTON_SEPARATION)
	road_body.add_child(ramp_row)
	var ramp_title := HudUiFactory.label("过渡段长度", FONT_ROW, COLOR_ROW_LABEL)
	ramp_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ramp_title.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	ramp_row.add_child(ramp_title)
	ramp_row.add_child(HudUiFactory.label("起", FONT_SMALL, COLOR_MUTED))
	_ramp_a_field = _make_number_field(RAMP_MIN, RAMP_MAX, RAMP_STEP, 0.0, 2)
	_ramp_a_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_ramp_a_field.tooltip_text = "起点竖曲线长度\n0 = 跟随相邻道路坡度,数值越大进出越平缓"
	ramp_row.add_child(_ramp_a_field)
	ramp_row.add_child(HudUiFactory.label("终", FONT_SMALL, COLOR_MUTED))
	_ramp_b_field = _make_number_field(RAMP_MIN, RAMP_MAX, RAMP_STEP, 0.0, 2)
	_ramp_b_field.custom_minimum_size.x = SIDEWALK_FIELD_WIDTH
	_ramp_b_field.tooltip_text = "终点竖曲线长度\n0 = 跟随相邻道路坡度,数值越大进出越平缓"
	ramp_row.add_child(_ramp_b_field)
	ramp_row.add_child(HudUiFactory.label("m", FONT_SMALL, COLOR_MUTED))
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


func _build_hide_button(root: Control) -> void:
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


func _build_radial_menu(root: Control) -> void:
	# @AI:VAR radial wheel: last child of root so it paints above every card
	radial_menu = RoadRadialMenu.new()
	radial_menu.name = "RadialMenu"
	radial_menu.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	root.add_child(radial_menu)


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
