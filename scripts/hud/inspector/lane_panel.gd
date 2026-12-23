class_name HudSurfacePanel
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_surface_panel|extends=HudBlock|deps=block_base.gd,hud_chrome_style.gd,hud_style.gd,drag_number.gd,lock_button.gd,lane_diagram.gd,surface_bus.gd,lane_bus.gd,lane.gd,lane_group.gd,bike_lane_calculator.gd,mixed_road_fields.gd|callers=hud.gd,lane_panel.tscn|risk=3
#@ai:tags=hud,inspector,lane,diagram,width,arrow,ramp,bike
# @AI:INVARIANT _lanes is a UI-owned copy; lane index == _lanes index, option index == Lane.Kind / Lane.Arrow / Lane.ArrowSize
# @AI:INVARIANT every programmatic widget write runs under _is_syncing; user edits leave through HudLaneBus or HudSurfaceBus
# @AI:INVARIANT lane display number = lanes.size() - index, matching the diagram left-to-right order
# @AI:INVARIANT new lanes insert right after the selected lane; no selection inserts at index 0
# @AI:WHY merged panel: the sample card shows the cross-section, lane props and road surface on one scroll page

const MixedRoadFields := preload("res://scripts/game/app/model/mixed_road_fields.gd")
const LaneDiagram := preload("res://scripts/hud/inspector/lane_diagram.gd")

enum SectionAction { MARKINGS, REVERSE, KIND, INSERT, REMOVE }

# @AI:VAR shell enum mirror: value matches RoadHUD.Tab.ELEVATION
const TAB_ELEVATION := 7

# @AI:VAR metrics: 1920x1080 design units for the 374 px inspector content column
const ROW_LABEL_WIDTH := 90.0
const ADV_LABEL_WIDTH := 104.0
const FIELD_HEIGHT := 36.0
const BUTTON_HEIGHT := 36.0
const FOLD_HEIGHT := 40.0
const DIAGRAM_HEIGHT := 124.0
const FONT_LABEL := 14
const FONT_VALUE := 16
const FONT_SMALL := 13
const ICON_SIZE := 17
const ARROW_TILE_HEIGHT := 30.0
const ARROW_COLUMNS := 7
const KIND_ICONS: PackedStringArray = ["car", "bus", "walk", "tree", "guard"]
const ARROW_ICONS: PackedStringArray = ["", "ban", "up", "left", "turn", "both", "undo", "", "", "", "", "", "", ""]
const ARROW_TEXTS: PackedStringArray = ["自动", "", "", "", "", "", "", "直左", "直右", "左掉", "右掉", "直掉", "左前", "右前"]
const RAMP_LABELS: PackedStringArray = ["变速段 (m)", "导流段 (m)", "平行段 (%)"]

# @AI:VAR lane mirror: owned copies of the selected edge lane group and speed limits
var _lanes: Array[Lane] = []
var _lane_speeds: PackedInt32Array = []
var _selected_lane := -1
var _lane_speed_single := false
var _hover_lane := -1
var _mixed_fields := MixedRoadFields.new()

# @AI:VAR road mirror: width, sidewalks, lock, offset, node heights and edge length
var _road_width := RoadEdge.DEFAULT_WIDTH
var _sidewalks := Vector2(RoadEdge.DEFAULT_SIDEWALK, RoadEdge.DEFAULT_SIDEWALK)
var _lane_offset := 0.0
var _lane_width_locked := false
var _height_a := 0.0
var _height_b := 0.0
var _edge_length := 0.0

# @AI:VAR bike strip retreat values mirrored from HudLaneBus
var _bike_setback_l := 0.0
var _bike_setback_r := 0.0

# @AI:VAR scene body: the .tscn owns only the margin root and this VBox
var _body: VBoxContainer
var _road_controls: VBoxContainer
var _advanced_controls: VBoxContainer
var _header_title: Label
var _width_title: Label
var _walk_mode := false

# @AI:VAR header widgets: title, editable road width and width lock
var _width_field: DragNumber
var _width_lock: LockButton

# @AI:VAR cross-section widgets: self drawn diagram, drag hint and lane action buttons
var _diagram: LaneDiagram
var _empty_hint: Label
var _hint_row: HBoxContainer
var _add_button: Button
var _median_button: Button
var _reverse_button: Button
var _section_menu: PopupMenu

# @AI:VAR selected lane widgets: title, kind, width, speed, direction, arrows, setback
var _lane_props: VBoxContainer
var _lane_title: Label
var _lane_kind: OptionButton
var _lane_width: DragNumber
var _lane_speed: DragNumber
var _lane_speed_lock: LockButton
var _lane_setback: DragNumber
var _dir_group := ButtonGroup.new()
var _dir_forward: Button
var _dir_reverse: Button
var _arrow_grid: GridContainer
var _arrow_group := ButtonGroup.new()
var _arrow_buttons: Array[Button] = []
var _lane_arrow_size: OptionButton

# @AI:VAR sidewalk fields and fold summary
var _sidewalk_left: DragNumber
var _sidewalk_right: DragNumber
var _slope_label: Label

# @AI:VAR advanced section: offset, stop solid, ramps and bike strips
var _advanced_button: Button
var _advanced_chevron: TextureRect
var _advanced_body: VBoxContainer
var _lane_offset_field: DragNumber
var _stop_solid_field: DragNumber
var _ramp_rows: Array[VBoxContainer] = []
var _ramp_methods: Array[OptionButton] = []
var _ramp_run: Array[DragNumber] = []
var _ramp_gore: Array[DragNumber] = []
var _ramp_parallel: Array[DragNumber] = []
var _ramp_results: Array[Label] = []
var _bike_left_label: Label
var _bike_right_label: Label
var _bike_setback_left: DragNumber
var _bike_setback_right: DragNumber


# @AI:BLOCK tags=hud.surface,build,widgets
# @AI:FN <=block_base.gd:attach ; build every widget in code, then bind the diagram and buses
func build() -> void:
	_body = get_node_or_null("Body") as VBoxContainer
	if _body == null:
		return
	_build_header()
	var root_body := _body
	_road_controls = VBoxContainer.new()
	root_body.add_child(_road_controls)
	_body = _road_controls
	_build_diagram()
	_build_hint()
	_build_actions()
	_body.add_child(HudChromeStyle.divider(false, HudChromeStyle.COLOR_BORDER))
	_build_lane_props()
	_body.add_child(HudChromeStyle.divider(false, HudChromeStyle.COLOR_BORDER))
	_build_sidewalk_row()
	_body = root_body
	_build_fold_row()
	_advanced_controls = VBoxContainer.new()
	root_body.add_child(_advanced_controls)
	_body = _advanced_controls
	_build_advanced()
	_body = root_body
	_bind_diagram()
	_connect_buses()
	_refresh_slope()
	_refresh_lane_controls()


# @AI:FN <=_build_* ; label factory, text is Chinese UI, styling comes from the chrome palette
func _make_label(text: String, font_size: int, color: Color, bold := false) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override(&"font_size", font_size)
	label.add_theme_color_override(&"font_color", color)
	if bold:
		label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.45))
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label


# @AI:FN <=_make_tile ; transparent margin box for the header width field
static func _plain_box(pad_h: float, pad_v: float) -> StyleBoxEmpty:
	var box := StyleBoxEmpty.new()
	box.content_margin_left = pad_h
	box.content_margin_right = pad_h
	box.content_margin_top = pad_v
	box.content_margin_bottom = pad_v
	return box


# @AI:FN <=_make_number ; DragNumber with the transparent inner field look
func _style_inner_field(field: DragNumber) -> void:
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.custom_minimum_size = Vector2.ZERO
	field.add_theme_stylebox_override(&"normal", StyleBoxEmpty.new())
	field.add_theme_stylebox_override(&"read_only", StyleBoxEmpty.new())
	field.add_theme_stylebox_override(&"focus", HudChromeStyle.flat_box(Color(0.0, 0.0, 0.0, 0.0), HudChromeStyle.COLOR_ACCENT, HudChromeStyle.RADIUS_SMALL, 1, 0.0, 0.0))
	field.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	field.add_theme_color_override(&"font_uneditable_color", HudChromeStyle.COLOR_MUTED)
	field.add_theme_color_override(&"font_placeholder_color", HudChromeStyle.COLOR_DIM)
	field.add_theme_color_override(&"caret_color", HudChromeStyle.COLOR_ACCENT)
	field.add_theme_font_size_override(&"font_size", FONT_VALUE)


# @AI:FN <=_build_* ; typed DragNumber with HudStyle range, step and decimals
func _make_number(min_v: float, max_v: float, step_v: float, value: float, decimals: int, show_plus := false, clamp_range := true) -> DragNumber:
	var field := DragNumber.new()
	HudStyle.bind_number_field(field, min_v, max_v, step_v, value, decimals, show_plus, clamp_range)
	_style_inner_field(field)
	return field


# @AI:FN <=_build_* ; dark tile with optional prefix label and unit label around the field
func _make_tile(field: DragNumber, unit := "", prefix := "") -> PanelContainer:
	var tile := PanelContainer.new()
	tile.add_theme_stylebox_override(&"panel", HudChromeStyle.tile_box(HudChromeStyle.RADIUS_TILE, 12.0, 0.0))
	tile.custom_minimum_size = Vector2(0.0, FIELD_HEIGHT)
	tile.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 6)
	tile.add_child(row)
	if not prefix.is_empty():
		row.add_child(_make_label(prefix, FONT_SMALL, HudChromeStyle.COLOR_MUTED))
	row.add_child(field)
	if not unit.is_empty():
		row.add_child(_make_label(unit, FONT_SMALL, HudChromeStyle.COLOR_MUTED))
	return tile


# @AI:FN <=_build_* ; label column + expanding control row
func _make_row(label_text: String, control: Control, label_width := ROW_LABEL_WIDTH) -> HBoxContainer:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 9)
	var label := _make_label(label_text, FONT_LABEL, HudChromeStyle.COLOR_TEXT_SOFT)
	label.custom_minimum_size.x = label_width
	row.add_child(label)
	control.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(control)
	return row


# @AI:FN <=_build_lane_props ; title above a tile control
func _make_group(title: String, control: Control) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.add_theme_constant_override(&"separation", 5)
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_child(_make_label(title, FONT_LABEL, HudChromeStyle.COLOR_TEXT_SOFT))
	box.add_child(control)
	return box


# @AI:FN <=_build_actions ; soft tile button with leading icon
func _make_action_button(icon_name: String, text: String) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(0.0, BUTTON_HEIGHT)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	HudChromeStyle.style_soft_tile(button, HudChromeStyle.RADIUS_TILE, 10.0, 8.0)
	HudChromeStyle.set_button_icon(button, icon_name, 16, Color.WHITE)
	button.add_theme_font_size_override(&"font_size", FONT_LABEL)
	button.add_theme_constant_override(&"h_separation", 6)
	return button


# @AI:FN <=_build_lane_props ; exclusive toggle tile with leading icon
func _make_toggle_button(icon_name: String, text: String, group: ButtonGroup) -> Button:
	var button := Button.new()
	button.text = text
	button.button_group = group
	button.custom_minimum_size = Vector2(0.0, FIELD_HEIGHT)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	HudChromeStyle.style_toggle_tile(button, HudChromeStyle.RADIUS_TILE, 10.0, 8.0)
	HudChromeStyle.set_button_icon(button, icon_name, ICON_SIZE, Color.WHITE)
	button.add_theme_font_size_override(&"font_size", FONT_LABEL)
	button.add_theme_constant_override(&"h_separation", 6)
	return button


# @AI:FN <=_build_fold_row, _build_advanced ; full width tile button with icon, title and trailing slot
func _make_fold_button(icon_name: String, title_text: String, icon_color: Color) -> Array:
	var button := Button.new()
	button.custom_minimum_size = Vector2(0.0, FOLD_HEIGHT)
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	HudChromeStyle.style_soft_tile(button, HudChromeStyle.RADIUS_TILE, 13.0, 8.0)
	var content := HBoxContainer.new()
	content.add_theme_constant_override(&"separation", 8)
	content.mouse_filter = Control.MOUSE_FILTER_IGNORE
	button.add_child(content)
	content.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	content.offset_left = 13.0
	content.offset_right = -13.0
	var icon := TextureRect.new()
	HudChromeStyle.set_icon(icon, icon_name, 17, icon_color)
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	content.add_child(icon)
	content.add_child(_make_label(title_text, FONT_LABEL, HudChromeStyle.COLOR_TEXT))
	var spacer := Control.new()
	spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	spacer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	content.add_child(spacer)
	return [button, content]


# @AI:BLOCK tags=hud.surface,header,diagram,actions
# @AI:FN <=build ; title row with editable road width and the width lock
func _build_header() -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 8)
	_body.add_child(row)
	_header_title = _make_label("车道横断面", 16, HudChromeStyle.COLOR_TEXT, true)
	var title := _header_title
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	row.add_child(title)
	_width_title = _make_label("车道总宽", FONT_SMALL, HudChromeStyle.COLOR_MUTED)
	row.add_child(_width_title)
	_width_field = DragNumber.new()
	HudStyle.bind_number_field(_width_field, HudStyle.WIDTH_MIN, HudStyle.WIDTH_MAX, HudStyle.WIDTH_STEP, RoadEdge.DEFAULT_WIDTH, 2, false, false)
	_width_field.custom_minimum_size = Vector2(78.0, 28.0)
	_width_field.size_flags_horizontal = Control.SIZE_SHRINK_END
	_width_field.add_theme_stylebox_override(&"normal", _plain_box(6.0, 2.0))
	_width_field.add_theme_stylebox_override(&"read_only", _plain_box(6.0, 2.0))
	_width_field.add_theme_stylebox_override(&"focus", HudChromeStyle.flat_box(Color(1.0, 1.0, 1.0, 0.05), HudChromeStyle.COLOR_ACCENT, HudChromeStyle.RADIUS_SMALL, 1, 6.0, 2.0))
	_width_field.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ACCENT)
	_width_field.add_theme_color_override(&"font_uneditable_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	_width_field.add_theme_font_size_override(&"font_size", 15)
	_width_field.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.35))
	_width_field.value_changed.connect(_emit_value.bind(HudSurfaceBus.width_changed))
	_width_field.preview_changed.connect(_preview_surface_field.bind(&"width"))
	_width_field.preview_ended.connect(HudLaneBus.preview_ended.emit)
	row.add_child(_width_field)
	row.add_child(_make_label("m", FONT_SMALL, HudChromeStyle.COLOR_ACCENT))
	_width_lock = LockButton.new()
	_width_lock.color = HudStyle.COLOR_LOCK
	_width_lock.accent = HudChromeStyle.COLOR_ACCENT
	_width_lock.button_size = Vector2(28.0, 28.0)
	_width_lock.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_width_lock.tooltip_text = "锁定总宽\n调宽车道时同步增减道路总宽"
	_width_lock.toggled.connect(_on_width_lock_toggled)
	row.add_child(_width_lock)


# @AI:FN <=build ; cross-section diagram plus its right-click menu
func _build_diagram() -> void:
	_diagram = LaneDiagram.new()
	_diagram.custom_minimum_size = Vector2(0.0, DIAGRAM_HEIGHT)
	_diagram.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_body.add_child(_diagram)
	_empty_hint = _make_label("选择一条路段以编辑车道", FONT_LABEL, HudChromeStyle.COLOR_DIM)
	_empty_hint.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_hint.custom_minimum_size.y = 48.0
	_body.add_child(_empty_hint)
	_section_menu = PopupMenu.new()
	_section_menu.add_item("设置标线", SectionAction.MARKINGS)
	_section_menu.add_item("反转方向", SectionAction.REVERSE)
	_section_menu.add_item("修改类型", SectionAction.KIND)
	_section_menu.add_item("插入车道", SectionAction.INSERT)
	_section_menu.add_item("删除车道", SectionAction.REMOVE)
	HudChromeStyle.style_popup_menu(_section_menu)
	_section_menu.id_pressed.connect(_on_section_action)
	add_child(_section_menu)


# @AI:FN <=build ; drag hint under the diagram
func _build_hint() -> void:
	_hint_row = HBoxContainer.new()
	_hint_row.alignment = BoxContainer.ALIGNMENT_CENTER
	_hint_row.add_theme_constant_override(&"separation", 6)
	var icon := TextureRect.new()
	HudChromeStyle.set_icon(icon, "width", 14, HudChromeStyle.COLOR_MUTED)
	icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
	icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_hint_row.add_child(icon)
	_hint_row.add_child(_make_label("拖动边界调宽 · 拖动排序 · 右键更多", FONT_SMALL, HudChromeStyle.COLOR_MUTED))
	_body.add_child(_hint_row)


# @AI:FN <=build ; add lane, add median and reverse group buttons
func _build_actions() -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 9)
	_body.add_child(row)
	_add_button = _make_action_button("plus", "车道")
	_add_button.pressed.connect(func() -> void: HudLaneBus.lane_add_requested.emit())
	row.add_child(_add_button)
	_median_button = _make_action_button("plus", "隔离带")
	_median_button.pressed.connect(func() -> void: HudLaneBus.median_add_requested.emit())
	row.add_child(_median_button)
	_reverse_button = _make_action_button("swap", "反转方向")
	_reverse_button.pressed.connect(func() -> void: HudLaneBus.lane_group_reverse_requested.emit())
	row.add_child(_reverse_button)


# @AI:BLOCK tags=hud.surface,lane.props,kind,width,speed,arrow,setback
# @AI:FN <=build ; selected lane title, kind, width, speed, direction, arrows and setback
func _build_lane_props() -> void:
	_lane_props = VBoxContainer.new()
	_lane_props.add_theme_constant_override(&"separation", 7)
	_body.add_child(_lane_props)
	var title_row := HBoxContainer.new()
	title_row.add_theme_constant_override(&"separation", 8)
	_lane_props.add_child(title_row)
	_lane_title = _make_label("车道 --", 16, HudChromeStyle.COLOR_ACCENT, true)
	_lane_title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_row.add_child(_lane_title)
	_lane_kind = OptionButton.new()
	_lane_kind.custom_minimum_size = Vector2(172.0, FIELD_HEIGHT)
	_lane_kind.size_flags_horizontal = Control.SIZE_SHRINK_END
	_lane_kind.tooltip_text = "车道类型"
	HudChromeStyle.style_option(_lane_kind)
	for kind in Lane.KIND_COUNT:
		_lane_kind.add_item(Lane.kind_label(kind), kind)
		_lane_kind.set_item_icon(kind, HudChromeStyle.icon(KIND_ICONS[kind], ICON_SIZE, HudChromeStyle.COLOR_MUTED))
	_lane_kind.item_selected.connect(_on_lane_kind_selected)
	title_row.add_child(_lane_kind)
	var size_row := HBoxContainer.new()
	size_row.add_theme_constant_override(&"separation", 9)
	_lane_props.add_child(size_row)
	_lane_width = _make_number(HudStyle.LANE_WIDTH_MIN, HudStyle.LANE_WIDTH_MAX, HudStyle.LANE_WIDTH_STEP, Lane.DEFAULT_WIDTH, 2)
	_lane_width.value_changed.connect(_on_lane_width_changed)
	_lane_width.preview_changed.connect(_preview_lane_width)
	_lane_width.preview_ended.connect(_end_lane_preview)
	size_row.add_child(_make_group("车道宽度", _make_tile(_lane_width, "m")))
	_lane_speed = _make_number(0.0, float(LaneGroup.MAX_SPEED_LIMIT), float(LaneGroup.SPEED_LIMIT_STEP), 0.0, 0)
	_lane_speed.tooltip_text = "限速 km/h，0 = 不限"
	_lane_speed.value_changed.connect(_on_lane_speed_changed)
	_lane_speed_lock = LockButton.new()
	_lane_speed_lock.color = HudStyle.COLOR_LOCK
	_lane_speed_lock.accent = HudChromeStyle.COLOR_ACCENT
	_lane_speed_lock.button_size = Vector2(24.0, 24.0)
	_lane_speed_lock.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_lane_speed_lock.tooltip_text = "整组限速\n按下 = 同组统一限速\n松开 = 仅当前车道"
	_lane_speed_lock.toggled.connect(_on_speed_lock_toggled)
	var speed_row := HBoxContainer.new()
	speed_row.add_theme_constant_override(&"separation", 4)
	speed_row.add_child(_make_tile(_lane_speed, "km/h"))
	speed_row.add_child(_lane_speed_lock)
	size_row.add_child(_make_group("限速", speed_row))
	_lane_speed_lock.set_pressed_no_signal(true)
	_lane_speed_lock.queue_redraw()
	var dir_row := HBoxContainer.new()
	dir_row.add_theme_constant_override(&"separation", 9)
	_lane_props.add_child(dir_row)
	var dir_label := _make_label("行驶方向", FONT_LABEL, HudChromeStyle.COLOR_TEXT_SOFT)
	dir_label.custom_minimum_size.x = ROW_LABEL_WIDTH
	dir_row.add_child(dir_label)
	_dir_forward = _make_toggle_button("up", "正向", _dir_group)
	_dir_forward.pressed.connect(_apply_forward.bind(true))
	dir_row.add_child(_dir_forward)
	_dir_reverse = _make_toggle_button("reverse", "反向", _dir_group)
	_dir_reverse.pressed.connect(_apply_forward.bind(false))
	dir_row.add_child(_dir_reverse)
	_lane_props.add_child(_make_label("导向箭头", FONT_LABEL, HudChromeStyle.COLOR_TEXT_SOFT))
	# @AI:WHY grid 7 columns: 14 arrow tiles fit two compact rows at full panel width
	_arrow_grid = GridContainer.new()
	_arrow_grid.columns = ARROW_COLUMNS
	_arrow_grid.add_theme_constant_override(&"h_separation", 4)
	_arrow_grid.add_theme_constant_override(&"v_separation", 4)
	_arrow_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lane_props.add_child(_arrow_grid)
	for arrow_id in Lane.ARROW_COUNT:
		var button := Button.new()
		button.button_group = _arrow_group
		button.custom_minimum_size = Vector2(0.0, ARROW_TILE_HEIGHT)
		button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		button.tooltip_text = Lane.arrow_label(arrow_id)
		HudChromeStyle.style_toggle_tile(button, HudChromeStyle.RADIUS_SMALL, 4.0, 3.0)
		button.add_theme_font_size_override(&"font_size", 12)
		if ARROW_ICONS[arrow_id].is_empty():
			button.text = ARROW_TEXTS[arrow_id]
		else:
			HudChromeStyle.set_button_icon(button, ARROW_ICONS[arrow_id], 16, Color.WHITE)
		button.pressed.connect(_on_arrow_pressed.bind(arrow_id))
		_arrow_grid.add_child(button)
		_arrow_buttons.append(button)
	var setback_row := HBoxContainer.new()
	setback_row.add_theme_constant_override(&"separation", 9)
	_lane_props.add_child(setback_row)
	_lane_setback = _make_number(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_lane_setback.tooltip_text = "停止线退缩（米）\n0 = 与斑马线齐平"
	_lane_setback.value_changed.connect(_on_lane_setback_changed)
	setback_row.add_child(_make_group("停止线退缩", _make_tile(_lane_setback, "m")))
	_lane_arrow_size = OptionButton.new()
	_lane_arrow_size.custom_minimum_size = Vector2(0.0, FIELD_HEIGHT)
	_lane_arrow_size.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lane_arrow_size.tooltip_text = "导向箭头尺寸"
	HudChromeStyle.style_option(_lane_arrow_size)
	for size_id in Lane.ARROW_SIZE_COUNT:
		_lane_arrow_size.add_item(Lane.arrow_size_label(size_id))
	_lane_arrow_size.item_selected.connect(_on_arrow_size_selected)
	setback_row.add_child(_make_group("箭头尺寸", _lane_arrow_size))


# @AI:FN <=build ; left and right sidewalk widths
func _build_sidewalk_row() -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 9)
	_body.add_child(row)
	var label := _make_label("人行道宽度", FONT_LABEL, HudChromeStyle.COLOR_TEXT_SOFT)
	label.custom_minimum_size.x = ROW_LABEL_WIDTH
	row.add_child(label)
	_sidewalk_left = _make_number(HudStyle.SIDEWALK_MIN, HudStyle.SIDEWALK_MAX, HudStyle.SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_left.tooltip_text = "左人行道宽度\n拖动或输入"
	_sidewalk_left.value_changed.connect(_emit_value.bind(HudSurfaceBus.sidewalk_left_changed))
	_sidewalk_left.preview_changed.connect(_preview_surface_field.bind(&"sidewalk_left"))
	_sidewalk_left.preview_ended.connect(HudLaneBus.preview_ended.emit)
	row.add_child(_make_tile(_sidewalk_left, "m", "左"))
	_sidewalk_right = _make_number(HudStyle.SIDEWALK_MIN, HudStyle.SIDEWALK_MAX, HudStyle.SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_right.tooltip_text = "右人行道宽度\n拖动或输入"
	_sidewalk_right.value_changed.connect(_emit_value.bind(HudSurfaceBus.sidewalk_right_changed))
	_sidewalk_right.preview_changed.connect(_preview_surface_field.bind(&"sidewalk_right"))
	_sidewalk_right.preview_ended.connect(HudLaneBus.preview_ended.emit)
	row.add_child(_make_tile(_sidewalk_right, "m", "右"))


# @AI:FN <=build ; curve and elevation fold row with slope summary
func _build_fold_row() -> void:
	var parts := _make_fold_button("curve", "曲线与高程", HudChromeStyle.COLOR_ACCENT)
	var button := parts[0] as Button
	var content := parts[1] as HBoxContainer
	button.pressed.connect(_on_elevation_pressed)
	_body.add_child(button)
	_slope_label = _make_label("平坡 0.0%", FONT_SMALL, HudChromeStyle.COLOR_MUTED)
	content.add_child(_slope_label)
	var chevron := TextureRect.new()
	HudChromeStyle.set_icon(chevron, "right", 15, HudChromeStyle.COLOR_MUTED)
	chevron.mouse_filter = Control.MOUSE_FILTER_IGNORE
	chevron.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	content.add_child(chevron)


# @AI:BLOCK tags=hud.surface,advanced,offset,stop.solid,ramp,bike
# @AI:FN <=build ; collapsed advanced section with offset, stop solid, ramps and bike rows
func _build_advanced() -> void:
	var parts := _make_fold_button("gear", "高级参数", HudChromeStyle.COLOR_MUTED)
	_advanced_button = parts[0] as Button
	var content := parts[1] as HBoxContainer
	_advanced_button.pressed.connect(_toggle_advanced)
	_body.add_child(_advanced_button)
	_advanced_chevron = TextureRect.new()
	HudChromeStyle.set_icon(_advanced_chevron, "right", 15, HudChromeStyle.COLOR_MUTED)
	_advanced_chevron.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_advanced_chevron.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	content.add_child(_advanced_chevron)
	_advanced_body = VBoxContainer.new()
	_advanced_body.visible = false
	_advanced_body.add_theme_constant_override(&"separation", 7)
	_body.add_child(_advanced_body)
	_lane_offset_field = _make_number(HudStyle.LANE_OFFSET_MIN, HudStyle.LANE_OFFSET_MAX, HudStyle.LANE_OFFSET_STEP, 0.0, 2, true, false)
	_lane_offset_field.tooltip_text = "车道组横向偏移\n正值向左，负值向右"
	_lane_offset_field.value_changed.connect(_emit_value.bind(HudSurfaceBus.lane_offset_changed))
	_lane_offset_field.preview_changed.connect(_preview_surface_field.bind(&"lane_offset"))
	_lane_offset_field.preview_ended.connect(HudLaneBus.preview_ended.emit)
	_advanced_body.add_child(_make_row("车道组偏移", _make_tile(_lane_offset_field, "m"), ADV_LABEL_WIDTH))
	_stop_solid_field = _make_number(HudStyle.STOP_SOLID_MIN, HudStyle.STOP_SOLID_MAX, HudStyle.STOP_SOLID_STEP, RoadEdge.DEFAULT_STOP_SOLID, 2)
	_stop_solid_field.tooltip_text = "停止线前实线长度\n拖动或输入"
	_stop_solid_field.value_changed.connect(_emit_value.bind(HudSurfaceBus.stop_solid_changed))
	_advanced_body.add_child(_make_row("停止线前实线", _make_tile(_stop_solid_field, "m"), ADV_LABEL_WIDTH))
	for at_b in [false, true]:
		_advanced_body.add_child(_build_ramp_row(at_b))
	var bike_row := HBoxContainer.new()
	bike_row.add_theme_constant_override(&"separation", 9)
	var bike_label := _make_label("非机动车道", FONT_LABEL, HudChromeStyle.COLOR_TEXT_SOFT)
	bike_label.custom_minimum_size.x = ADV_LABEL_WIDTH
	bike_row.add_child(bike_label)
	_bike_left_label = _make_label("左 无", FONT_SMALL, HudChromeStyle.COLOR_MUTED)
	_bike_left_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bike_row.add_child(_bike_left_label)
	_bike_right_label = _make_label("右 无", FONT_SMALL, HudChromeStyle.COLOR_MUTED)
	_bike_right_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bike_row.add_child(_bike_right_label)
	_advanced_body.add_child(bike_row)
	_bike_setback_left = _make_number(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_bike_setback_left.tooltip_text = "左非机动车道退缩（米）\n0 = 不退缩"
	_bike_setback_left.value_changed.connect(_on_bike_setback_changed.bind(true))
	_bike_setback_right = _make_number(0.0, Lane.SETBACK_MAX, 0.5, 0.0, 2)
	_bike_setback_right.tooltip_text = "右非机动车道退缩（米）\n0 = 不退缩"
	_bike_setback_right.value_changed.connect(_on_bike_setback_changed.bind(false))
	var setback_row := HBoxContainer.new()
	setback_row.add_theme_constant_override(&"separation", 9)
	var setback_label := _make_label("非机动车道退缩", FONT_SMALL, HudChromeStyle.COLOR_TEXT_SOFT)
	setback_label.custom_minimum_size.x = ADV_LABEL_WIDTH
	setback_row.add_child(setback_label)
	setback_row.add_child(_make_tile(_bike_setback_left, "m", "左"))
	setback_row.add_child(_make_tile(_bike_setback_right, "m", "右"))
	_advanced_body.add_child(setback_row)


# @AI:FN <=_build_advanced ; one ramp end row: header, reset, run/gore/parallel fields, result
func _build_ramp_row(at_b: bool) -> VBoxContainer:
	var row := VBoxContainer.new()
	# @AI:WHY legacy names: existing interaction tests look up RampStart/RampEnd and their Result child
	row.name = "RampEnd" if at_b else "RampStart"
	row.add_theme_constant_override(&"separation", 6)
	row.visible = false
	var header := HBoxContainer.new()
	header.add_theme_constant_override(&"separation", 8)
	row.add_child(header)
	header.add_child(_make_label("终点匝道" if at_b else "起点匝道", FONT_LABEL, HudChromeStyle.COLOR_ACCENT, true))
	var hint := _make_label("长度填 0 自动计算", 12, HudChromeStyle.COLOR_MUTED)
	hint.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header.add_child(hint)
	var reset := Button.new()
	reset.text = "恢复默认"
	reset.focus_mode = Control.FOCUS_NONE
	reset.tooltip_text = "仅恢复这一端的匝道参数"
	HudChromeStyle.style_ghost(reset, HudChromeStyle.RADIUS_SMALL, 8.0, 4.0)
	reset.add_theme_font_size_override(&"font_size", 12)
	reset.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
	reset.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	reset.pressed.connect(func() -> void: HudSurfaceBus.ramp_setting_edited.emit(at_b, &"reset", 0.0))
	header.add_child(reset)
	var method := OptionButton.new()
	method.name = "Method"
	method.add_item("原接法")
	method.set_item_disabled(JunctionGroup.RampMode.LEGACY, true)
	method.add_item("直接接入")
	method.add_item("变速车道")
	method.item_selected.connect(func(index: int) -> void:
		_edit_ramp(float(index == JunctionGroup.RampMode.SPEED), at_b, &"speed_lane"))
	row.add_child(method)
	var grid := GridContainer.new()
	grid.columns = 3
	grid.add_theme_constant_override(&"h_separation", 8)
	grid.add_theme_constant_override(&"v_separation", 4)
	row.add_child(grid)
	for label_text in RAMP_LABELS:
		var label := _make_label(label_text, 12, HudChromeStyle.COLOR_MUTED)
		label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		grid.add_child(label)
	var run := _make_number(0.0, JunctionGroup.MAX_RUN_M, 1.0, 0.0, 2)
	run.tooltip_text = "变速段长度上限 120 m\n受可用路段限制"
	run.value_changed.connect(_edit_ramp.bind(at_b, &"run_m"))
	var gore := _make_number(0.0, JunctionGroup.MAX_GORE_M, 0.5, 0.0, 2)
	gore.tooltip_text = "导流段长度上限 60 m\n受连接形状限制"
	gore.value_changed.connect(_edit_ramp.bind(at_b, &"gore_m"))
	var parallel := _make_number(0.0, JunctionGroup.MAX_PARALLEL_PERCENT, 1.0, JunctionGroup.DEFAULT_PARALLEL_PERCENT, 1)
	parallel.tooltip_text = "平行段占比\n越大收窄越集中"
	parallel.value_changed.connect(_edit_ramp.bind(at_b, &"parallel_percent"))
	grid.add_child(_make_tile(run))
	grid.add_child(_make_tile(gore))
	grid.add_child(_make_tile(parallel))
	var result := _make_label("", 12, HudChromeStyle.COLOR_MUTED)
	result.name = "Result"
	result.visible = false
	result.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	row.add_child(result)
	_ramp_rows.append(row)
	_ramp_methods.append(method)
	_ramp_run.append(run)
	_ramp_gore.append(gore)
	_ramp_parallel.append(parallel)
	_ramp_results.append(result)
	return row


# @AI:BLOCK tags=hud.surface,state,refresh
# @AI:FN <=build ; diagram signal wiring in one place
func _bind_diagram() -> void:
	_diagram.lane_selected.connect(_on_lane_button_pressed)
	_diagram.lane_double_clicked.connect(_on_lane_double_clicked)
	_diagram.lane_hovered.connect(_on_lane_hover)
	_diagram.width_previewed.connect(_preview_lane_width)
	_diagram.width_ended.connect(_end_lane_preview)
	_diagram.width_committed.connect(_on_lane_width_changed)
	_diagram.order_requested.connect(HudLaneBus.lane_order_requested.emit)
	_diagram.menu_requested.connect(_open_section_menu)


# @AI:FN <=build ; bus subscriptions: lane mirror, road state, mixed flags and ramps
func _connect_buses() -> void:
	HudLaneBus.lanes_changed.connect(_on_lanes_changed)
	HudLaneBus.lanes_cleared.connect(_on_lanes_cleared)
	HudLaneBus.lane_hover_changed.connect(_on_lane_hover_changed)
	HudLaneBus.bike_setbacks_changed.connect(_on_bike_setbacks_changed)
	HudSurfaceBus.values_changed.connect(_on_values)
	HudSurfaceBus.elevation_changed.connect(_on_elevation)
	HudSurfaceBus.edge_metrics_changed.connect(_on_edge_metrics)
	HudSurfaceBus.stop_solid_state_changed.connect(_on_stop_solid_state)
	HudSurfaceBus.lane_offset_state_changed.connect(_on_lane_offset_state)
	HudSurfaceBus.road_width_state_changed.connect(_on_road_width_state)
	HudSurfaceBus.lane_width_lock_changed.connect(_on_width_lock_changed)
	HudSurfaceBus.width_lock_state_changed.connect(_on_width_lock_changed)
	HudSurfaceBus.mixed_fields_changed.connect(_on_mixed_fields)
	HudSurfaceBus.ramp_settings_changed.connect(_on_ramp_settings)
	HudSurfaceBus.ramp_result_changed.connect(_on_ramp_result)


# @AI:FN <=_connect_buses ; owned copy so the graph stays authoritative until an edit
func _on_lanes_changed(group: LaneGroup, selected: int) -> void:
	_lanes.clear()
	_lane_speeds.clear()
	if group != null:
		for lane in group.lanes:
			_lanes.append(lane.copy())
		_lane_speeds = group.speed_limits.duplicate()
	if _lanes.is_empty():
		_selected_lane = -1
	else:
		_selected_lane = clampi(selected, 0, _lanes.size() - 1)
	_refresh_lane_controls()


# @AI:FN <=_connect_buses ; drop the mirror and reset every lane widget
func _on_lanes_cleared() -> void:
	_lanes.clear()
	_lane_speeds.clear()
	_selected_lane = -1
	_refresh_lane_controls()


# @AI:FN <=_connect_buses ; external hover mirror
func _on_lane_hover_changed(index: int) -> void:
	_diagram.highlight(index)


# @AI:FN <=_connect_buses ; width and sidewalks of the selected edge, silent writes
func _on_values(width: float, sidewalk_left: float, sidewalk_right: float) -> void:
	_road_width = width
	_sidewalks = Vector2(sidewalk_left, sidewalk_right)
	_is_syncing = true
	_width_field.set_value(width)
	_sidewalk_left.set_value(sidewalk_left)
	_sidewalk_right.set_value(sidewalk_right)
	_is_syncing = false
	_refresh_lane_total()


# @AI:FN <=_connect_buses ; node heights drive the slope summary, transition lengths belong to the elevation page
func _on_elevation(height_a: float, height_b: float, _ramp_a: float, _ramp_b: float) -> void:
	_height_a = height_a
	_height_b = height_b
	_refresh_slope()


# @AI:FN =>hud.gd:set_edge_metrics ; edge length feeds the slope summary only
func _on_edge_metrics(length: float) -> void:
	_edge_length = length
	_refresh_slope()


# @AI:FN <=_connect_buses ; edge or default approach solid length
func _on_stop_solid_state(value: float) -> void:
	_is_syncing = true
	_stop_solid_field.set_value(value)
	_is_syncing = false


# @AI:FN <=_connect_buses ; lateral offset of the lane group
func _on_lane_offset_state(value: float) -> void:
	_lane_offset = value
	_is_syncing = true
	_lane_offset_field.set_value(value)
	_is_syncing = false
	_refresh_lane_total()


# @AI:FN <=_connect_buses ; road width pushed by the shell after width edits
func _on_road_width_state(value: float) -> void:
	_road_width = value
	_is_syncing = true
	_width_field.set_value(value)
	_is_syncing = false
	_refresh_lane_total()


# @AI:FN <=_connect_buses ; mixed flags for surface fields, lane widths and lane kinds
func _on_mixed_fields(fields: MixedRoadFields) -> void:
	_mixed_fields = fields
	_apply_mixed_fields()
	_refresh_lane_total()


# @AI:FN <=_connect_buses ; per-end ramp parameters, negative run hides that end
func _on_ramp_settings(at_b: bool, run_m: float, gore_m: float, parallel_percent: float, kind: int, mode: int) -> void:
	var index := 1 if at_b else 0
	var row := _ramp_rows[index]
	row.visible = run_m >= 0.0
	if not row.visible:
		_on_ramp_result(at_b, "")
		return
	_is_syncing = true
	var method := _ramp_methods[index]
	var merge := kind == JunctionGroup.Kind.MERGE
	method.set_item_text(JunctionGroup.RampMode.DIRECT, "直入" if merge else "直出")
	method.set_item_text(JunctionGroup.RampMode.SPEED, "加速车道" if merge else "减速车道")
	method.select(mode)
	_ramp_run[index].editable = mode != JunctionGroup.RampMode.DIRECT
	_ramp_run[index].set_value(run_m)
	_ramp_gore[index].set_value(gore_m)
	_ramp_parallel[index].set_value(parallel_percent)
	_is_syncing = false


# @AI:FN <=_connect_buses ; actual ramp summary under the fields
func _on_ramp_result(at_b: bool, summary: String) -> void:
	var result := _ramp_results[1 if at_b else 0]
	result.text = summary
	result.visible = not summary.is_empty()


# @AI:FN <=_connect_buses ; the edge owns both bike strip retreat values
func _on_bike_setbacks_changed(left: float, right: float) -> void:
	_bike_setback_l = clampf(left, 0.0, Lane.SETBACK_MAX)
	_bike_setback_r = clampf(right, 0.0, Lane.SETBACK_MAX)
	_refresh_bike_row()


# @AI:BLOCK tags=hud.surface,refresh,mixed,bike
# @AI:FN <=_on_lanes_changed, _on_lane_button_pressed ; enable matrix plus guarded mirror push
func _refresh_lane_controls() -> void:
	var has_lane := _selected_lane >= 0 and _selected_lane < _lanes.size()
	var is_median := has_lane and Lane.is_median(_lanes[_selected_lane].kind)
	var is_rail := has_lane and _lanes[_selected_lane].kind == Lane.Kind.MEDIAN_RAIL
	_lane_props.visible = has_lane
	_empty_hint.visible = _lanes.is_empty()
	_hint_row.visible = not _lanes.is_empty()
	_lane_title.text = ("车道 %02d" % (_lanes.size() - _selected_lane)) if has_lane else "车道 --"
	_lane_kind.disabled = not has_lane
	_lane_width.editable = has_lane and not is_rail
	_lane_speed.editable = has_lane and not is_median
	_lane_speed_lock.disabled = not has_lane or is_median
	_lane_setback.editable = has_lane
	_lane_arrow_size.disabled = not has_lane or is_median
	for arrow_button in _arrow_buttons:
		arrow_button.disabled = not has_lane or is_median
	_dir_forward.disabled = not has_lane
	_dir_reverse.disabled = not has_lane
	_add_button.disabled = _lanes.is_empty()
	_median_button.disabled = _lanes.is_empty()
	_reverse_button.disabled = _lanes.is_empty()
	_is_syncing = true
	if has_lane:
		var lane := _lanes[_selected_lane]
		var limits := Lane.width_range(lane.kind) if is_median else Vector2(HudStyle.LANE_WIDTH_MIN, HudStyle.LANE_WIDTH_MAX)
		_lane_width.min_value = limits.x
		_lane_width.max_value = limits.y
		_lane_width.tooltip_text = Lane.width_hint(lane.kind) if is_median else "车道宽度\n拖动或输入"
		_dir_forward.set_pressed_no_signal(lane.forward)
		_dir_reverse.set_pressed_no_signal(not lane.forward)
		_lane_width.clamp_enabled = false
		_lane_width.set_value(Lane.fit_width(lane.kind, lane.width) if is_median else lane.width)
		_lane_width.clamp_enabled = true
		var speed := 0 if is_median else (_lane_speeds[_selected_lane] if _selected_lane < _lane_speeds.size() else 0)
		_lane_speed.set_value(float(speed))
		_lane_setback.set_value(lane.setback)
		_lane_arrow_size.select(Lane.clamp_arrow_size(lane.arrow_size))
		var arrow := Lane.clamp_arrow(lane.arrow)
		for i in _arrow_buttons.size():
			_arrow_buttons[i].set_pressed_no_signal(i == arrow)
	else:
		_dir_forward.set_pressed_no_signal(false)
		_dir_reverse.set_pressed_no_signal(false)
		for arrow_button in _arrow_buttons:
			arrow_button.set_pressed_no_signal(false)
	_apply_mixed_fields()
	_is_syncing = false
	_refresh_lane_total()


# @AI:FN <=_on_mixed_fields, _refresh_lane_controls ; mirror mixed flags into every field
func _apply_mixed_fields() -> void:
	_width_field.set_mixed(_mixed_fields.width)
	_sidewalk_left.set_mixed(_mixed_fields.sidewalk_left)
	_sidewalk_right.set_mixed(_mixed_fields.sidewalk_right)
	_stop_solid_field.set_mixed(_mixed_fields.stop_solid)
	_lane_offset_field.set_mixed(_mixed_fields.lane_offset)
	_diagram.set_mixed_fields(_mixed_fields)
	_refresh_mixed_fields()


# @AI:FN <=_apply_mixed_fields ; mixed width placeholder and mixed kind extra option
func _refresh_mixed_fields() -> void:
	var has_lane := _selected_lane >= 0 and _selected_lane < _lanes.size()
	_lane_width.set_mixed(has_lane and _mixed_fields.is_lane_width_mixed(_selected_lane))
	var mixed_kind := has_lane and _mixed_fields.is_lane_kind_mixed(_selected_lane)
	if mixed_kind:
		if _lane_kind.item_count == Lane.KIND_COUNT:
			_lane_kind.add_item("混合值")
			_lane_kind.set_item_disabled(Lane.KIND_COUNT, true)
		_lane_kind.select(Lane.KIND_COUNT)
	else:
		if _lane_kind.item_count > Lane.KIND_COUNT:
			_lane_kind.remove_item(Lane.KIND_COUNT)
		_lane_kind.select(Lane.clamp_kind(_lanes[_selected_lane].kind) if has_lane else -1)


# @AI:FN <=_refresh_lane_controls ; sum of the mirrored lane widths
func _lane_width_total() -> float:
	var total := 0.0
	for lane in _lanes:
		total += lane.width
	return total


# @AI:FN <=_refresh_lane_controls, _on_values ; diagram, bike strips and width warning colour
func _refresh_lane_total() -> void:
	_refresh_diagram()
	_refresh_bike_row()
	_refresh_width_color(_lane_width_total(), _road_width)


# @AI:FN <=_refresh_lane_total ; hand the mirror to the self-drawn diagram
func _refresh_diagram() -> void:
	_diagram.present(_lanes, _selected_lane, _road_width, _lane_offset, _sidewalks)


# @AI:FN <=_refresh_lane_total, _preview_lane_width ; warn when lanes exceed the road width
func _refresh_width_color(total: float, width: float) -> void:
	var warn := not _lanes.is_empty() and total > width + HudStyle.TOTAL_WARN_MARGIN
	_width_field.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_DANGER if warn else HudChromeStyle.COLOR_ACCENT)
	_width_field.add_theme_color_override(&"font_uneditable_color", HudChromeStyle.COLOR_DANGER if warn else HudChromeStyle.COLOR_ACCENT_HOVER)
	var prefix := ("车道合计 %.2f m 超过道路总宽 %.2f m\n" % [total, width]) if warn else ""
	_width_field.tooltip_text = prefix + "道路总宽\n拖动或输入"


# @AI:FN <=_refresh_lane_total ; side bike lanes = spare space, direction follows outer lane
func _refresh_bike_row() -> void:
	if _bike_left_label == null or _bike_right_label == null:
		return
	var widths := BikeLaneCalculator.compute(_road_width, _lane_width_total(), _lane_offset)
	var left_forward: bool = _lanes.back().forward if not _lanes.is_empty() else true
	var right_forward: bool = _lanes[0].forward if not _lanes.is_empty() else true
	_set_bike_side(_bike_left_label, "左", widths.x, left_forward)
	_set_bike_side(_bike_right_label, "右", widths.y, right_forward)
	_bike_setback_left.editable = widths.x >= BikeLaneCalculator.MIN_BIKE_WIDTH
	_bike_setback_right.editable = widths.y >= BikeLaneCalculator.MIN_BIKE_WIDTH
	_bike_setback_left.set_value(0.0 if not _bike_setback_left.editable else _bike_setback_l)
	_bike_setback_right.set_value(0.0 if not _bike_setback_right.editable else _bike_setback_r)


# @AI:FN <=_refresh_bike_row ; below MIN_BIKE_WIDTH the side has no bike lane and greys out
func _set_bike_side(label: Label, prefix: String, width: float, forward: bool) -> void:
	if width < BikeLaneCalculator.MIN_BIKE_WIDTH:
		label.text = "%s 无" % prefix
		label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
		return
	label.text = "%s %.2f m %s" % [prefix, width, "正向" if forward else "反向"]
	label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)


# @AI:FN <=_on_elevation, _on_edge_metrics ; flat or sloped summary of the fold row
func _refresh_slope() -> void:
	if _slope_label == null:
		return
	var text := "平坡 0.0%"
	if _edge_length > 0.01:
		var grade := (_height_b - _height_a) / _edge_length * 100.0
		if absf(grade) >= 0.05:
			text = "坡度 %.1f%%" % grade
	_slope_label.text = text


# @AI:BLOCK tags=hud.surface,edit,preview
# @AI:FN <=lane handlers ; guard: no sync echo and a lane must be selected
func _can_edit_lane() -> bool:
	return not _is_syncing and _selected_lane >= 0 and _selected_lane < _lanes.size()


# @AI:FN <=_build_* preview wiring ; surface field drag preview with index -1
func _preview_surface_field(value: float, key: StringName) -> void:
	HudLaneBus.preview_requested.emit(key, -1, value)


# @AI:FN <=diagram.width_previewed, lane width field ; preview one lane width
func _preview_lane_width(width: float) -> void:
	if not _can_edit_lane():
		return
	_diagram.preview_width(width)
	var delta := width - _lanes[_selected_lane].width
	var total := _lane_width_total() + delta
	var road := _road_width + delta if _lane_width_locked else _road_width
	if _lane_width_locked:
		_is_syncing = true
		_width_field.set_value(road)
		_is_syncing = false
	_refresh_width_color(total, road)
	HudLaneBus.preview_requested.emit(&"lane_width", _selected_lane, width)


# @AI:FN <=diagram.width_ended, lane width field ; restore committed display and end preview
func _end_lane_preview() -> void:
	_diagram.preview_width(-1.0)
	_is_syncing = true
	_width_field.set_value(_road_width)
	_is_syncing = false
	_refresh_width_color(_lane_width_total(), _road_width)
	HudLaneBus.preview_ended.emit()


# @AI:FN <=diagram.width_committed, lane width field ; the application validates and republishes
func _on_lane_width_changed(value: float) -> void:
	if _can_edit_lane():
		HudLaneBus.lane_width_changed.emit(_selected_lane, value)


# @AI:FN <=lane kind dropdown ; emits the chosen Lane.Kind
func _on_lane_kind_selected(index: int) -> void:
	if _can_edit_lane() and index >= 0 and index < Lane.KIND_COUNT:
		HudLaneBus.lane_kind_changed.emit(_selected_lane, index)


# @AI:FN <=direction buttons, section menu, _on_lane_double_clicked ; write direction to the mirror and emit
func _apply_forward(forward: bool) -> void:
	if not _can_edit_lane():
		return
	_lanes[_selected_lane].forward = forward
	_is_syncing = true
	_dir_forward.set_pressed_no_signal(forward)
	_dir_reverse.set_pressed_no_signal(not forward)
	_is_syncing = false
	_refresh_diagram()
	HudLaneBus.lane_forward_changed.emit(_selected_lane, forward)


# @AI:FN <=arrow toggle tiles ; guidance arrow shape of this lane
func _on_arrow_pressed(arrow_id: int) -> void:
	if not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow(arrow_id)
	_lanes[_selected_lane].arrow = clamped
	_refresh_diagram()
	HudLaneBus.lane_arrow_changed.emit(_selected_lane, clamped)


# @AI:FN <=arrow size dropdown ; manual size class override
func _on_arrow_size_selected(size: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow_size(size)
	_lanes[_selected_lane].arrow_size = clamped
	HudLaneBus.lane_arrow_size_changed.emit(_selected_lane, clamped)


# @AI:FN <=setback field ; manual stop-line retreat snapped to 0.5 m
func _on_lane_setback_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var setback := clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	_is_syncing = true
	_lane_setback.set_value(setback)
	_is_syncing = false
	_lanes[_selected_lane].setback = setback
	_refresh_diagram()
	HudLaneBus.lane_setback_changed.emit(_selected_lane, setback)


# @AI:FN <=speed lock button ; pressed = whole group, released = single lane
# @AI:WHY pressing applies the displayed value to the group: the lock itself is the batch action
func _on_speed_lock_toggled(pressed: bool) -> void:
	_lane_speed_single = not pressed
	if _lane_speed_single or not _can_edit_lane():
		return
	_apply_group_speed(LaneGroup.snap_speed(int(_lane_speed.get_value())))


# @AI:FN <=speed field ; 0 = no limit, snaps to 5 km/h, group or single lane mode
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
		HudLaneBus.lane_speed_changed.emit(_selected_lane, speed)
		return
	_apply_group_speed(speed)


# @AI:FN <=_on_speed_lock_toggled, _on_lane_speed_changed ; one speed broadcast to every lane
func _apply_group_speed(speed: int) -> void:
	if _lane_speeds.size() != _lanes.size():
		_lane_speeds.resize(_lanes.size())
	for i in _lane_speeds.size():
		_lane_speeds[i] = speed
	HudLaneBus.lane_speeds_changed.emit(_lane_speeds.duplicate())


# @AI:FN <=bike setback fields ; side strip retreat, the edge owns the value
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
	field.set_value(clamped)
	_is_syncing = false
	if left:
		_bike_setback_l = clamped
	else:
		_bike_setback_r = clamped
	HudLaneBus.bike_setback_changed.emit(left, clamped)


# @AI:FN <=ramp fields ; emit one ramp parameter edit unless mirroring
func _edit_ramp(value: float, at_b: bool, field: StringName) -> void:
	if not _is_syncing:
		HudSurfaceBus.ramp_setting_edited.emit(at_b, field, value)


# @AI:FN <=width lock button ; locked disables typing and dragging the width field
func _on_width_lock_toggled(pressed: bool) -> void:
	_lane_width_locked = pressed
	if pressed and hud != null:
		hud.release_input_focus()
	_width_field.editable = not pressed
	HudSurfaceBus.lane_width_lock_changed.emit(pressed)


# @AI:FN <=HudSurfaceBus.lane_width_lock_changed, width_lock_state_changed ; mirror the lock
func _on_width_lock_changed(on: bool) -> void:
	_lane_width_locked = on
	_width_lock.set_pressed_no_signal(on)
	_width_lock.queue_redraw()
	_width_field.editable = _walk_mode or not on


# @AI:FN <=diagram.menu_requested ; right-click actions, remove disabled at MIN_LANES
func _open_section_menu(point: Vector2) -> void:
	_section_menu.set_item_disabled(SectionAction.REMOVE, _lanes.size() <= LaneGroup.MIN_LANES)
	_section_menu.popup(Rect2i(Vector2i(point), Vector2i.ZERO))


# @AI:FN <=section menu ; dispatch one lane action
func _on_section_action(action: int) -> void:
	if not _can_edit_lane():
		return
	match action:
		SectionAction.MARKINGS:
			HudLaneBus.lane_markings_requested.emit(_selected_lane)
		SectionAction.REVERSE:
			_apply_forward(not _lanes[_selected_lane].forward)
		SectionAction.KIND:
			open_kind_menu()
		SectionAction.INSERT:
			HudLaneBus.lane_add_requested.emit()
		SectionAction.REMOVE:
			HudLaneBus.lane_remove_requested.emit()


# @AI:FN <=diagram.lane_selected ; select only, no graph write
func _on_lane_button_pressed(index: int) -> void:
	if _is_syncing or index < 0 or index >= _lanes.size():
		return
	_selected_lane = index
	_refresh_lane_controls()
	HudLaneBus.lane_selected.emit(index)


# @AI:FN <=diagram.lane_double_clicked ; flip the selected lane direction
func _on_lane_double_clicked(index: int) -> void:
	if not _can_edit_lane() or index != _selected_lane:
		return
	_apply_forward(not _lanes[index].forward)


# @AI:FN <=diagram.lane_hovered ; forwards hover to the shell so the 3D lane band lights up
func _on_lane_hover(index: int) -> void:
	if _hover_lane == index:
		return
	_hover_lane = index
	_diagram.highlight(index)
	HudLaneBus.lane_hovered.emit(index)


# @AI:FN <=fold row ; open the elevation page of the inspector card
func _on_elevation_pressed() -> void:
	if hud != null and hud.has_method("open_section"):
		hud.open_section(TAB_ELEVATION)


# @AI:FN <=advanced header ; toggle the advanced body and flip its chevron
func _toggle_advanced() -> void:
	_advanced_body.visible = not _advanced_body.visible
	HudChromeStyle.set_icon(_advanced_chevron, "down" if _advanced_body.visible else "right", 15, HudChromeStyle.COLOR_MUTED)


# @AI:BLOCK tags=hud.surface,api
# @AI:FN =>hud.gd:open_kind_menu ; deferred popup of the lane kind dropdown
func open_kind_menu() -> void:
	if _can_edit_lane():
		_lane_kind.call_deferred("show_popup")


# @AI:FN =>hud.gd:lane_insert_index ; insert after the selected lane, index 0 without selection
func lane_insert_index() -> int:
	return clampi(_selected_lane + 1, 0, _lanes.size())


# @AI:FN =>hud.gd:is_lane_width_locked ; true = road width follows lane total deltas
func is_lane_width_locked() -> bool:
	return _lane_width_locked and not _walk_mode


func set_sidewalk_mode(on: bool) -> void:
	_walk_mode = on
	if _road_controls == null:
		return
	_road_controls.visible = not on
	_advanced_controls.visible = not on
	_header_title.text = "人行道" if on else "车道横断面"
	_width_title.text = "步行宽度" if on else "车道总宽"
	_width_lock.visible = not on
	_width_field.min_value = 1.0 if on else HudStyle.WIDTH_MIN
	_width_field.editable = on or not _lane_width_locked
