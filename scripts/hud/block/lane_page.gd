class_name HudLanePage
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_lane_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,lane_bus.gd,surface_bus.gd,lane.gd,lane_group.gd,bike_lane_calculator.gd,lane_row.gd|callers=hud.gd,main_ui.gd|risk=3
#@ai:tags=hud,lane,row.pool,scene,bike,width,speed,arrow,setback,insert,reverse,total
# @AI:INVARIANT _lanes is a UI-owned mirror: the graph stays authoritative until the user edits
# @AI:INVARIANT lane row index == _lanes index; dropdown index == Lane.Kind / Lane.Arrow id
# @AI:INVARIANT widgets live in lane_page.tscn / lane_row.tscn, build() only wires signals
# @AI:WHY one block: bike strips, per-lane rows and the insert bar all read the same mirror

# @AI:VAR lane row template: one instance per lane, the pool only hides the spare rows
const LANE_ROW_SCENE := preload("res://scenes/hud/rows/lane_row.tscn")
const MixedRoadFields := preload("res://scripts/hud/model/mixed_road_fields.gd")
const LaneSection := preload("res://scripts/hud/widget/lane_section.gd")
const VISIBLE_LANE_ROWS := 4

enum SectionAction { MARKINGS, REVERSE, KIND, INSERT, REMOVE }

@onready var _section: LaneSection = %LaneSection
@onready var _section_menu: PopupMenu = %SectionMenu
var _sidewalks := Vector2.ZERO

# @AI:VAR scene chrome: section header, collapsible body and the fold arrow
@onready var _lane_header: HBoxContainer = %LaneHeader
@onready var _lane_body: VBoxContainer = %LaneBody
@onready var _lane_arrow_control: CollapseArrow = %LaneArrow

# @AI:VAR fixed top row: lane total in the header, derived bike strip width per side
@onready var _lane_total: Label = %LaneTotal
@onready var _bike_left_label: Label = %BikeLeftLabel
@onready var _bike_right_label: Label = %BikeRightLabel

# @AI:VAR bike stop-line retreat per side: only editable when that strip exists
@onready var _bike_setback_left: DragNumber = %BikeSetbackLeft
@onready var _bike_setback_right: DragNumber = %BikeSetbackRight

# @AI:VAR lane list: scroll box of pooled rows, empty hint while no edge is selected
@onready var _lane_hint: Label = %LaneHint
@onready var _lane_scroll: ScrollContainer = %LaneScroll
@onready var _lane_buttons_box: VBoxContainer = %LaneBox

# @AI:VAR per-lane property rows: direction | width | kind | speed, setback and arrow
@onready var _lane_props: VBoxContainer = %LaneProps
@onready var _lane_dir: OptionButton = %LaneDir
@onready var _lane_width: DragNumber = %LaneWidth
@onready var _lane_kind: OptionButton = %LaneKind
@onready var _lane_speed: DragNumber = %LaneSpeed
@onready var _lane_setback: DragNumber = %LaneSetback
@onready var _lane_arrow: OptionButton = %LaneArrowOption
@onready var _lane_arrow_size: OptionButton = %LaneArrowSizeOption
# @AI:VAR speed lock: pressed = whole group unified (default), released = single lane
@onready var _lane_speed_single_button: LockButton = %LaneSpeedLock

# @AI:VAR add / reverse buttons and the insert position toggle group, default 下方
@onready var _lane_add: Button = %LaneAddButton
@onready var _lane_add_median: Button = %LaneAddMedianButton
@onready var _lane_reverse: Button = %LaneReverseButton
@onready var _lane_insert_buttons: Array[Button] = [
	%InsertHead as Button,
	%InsertAbove as Button,
	%InsertBelow as Button,
	%InsertTail as Button,
]

# @AI:VAR lane mirror of the selected edge, owned copy so UI edits stay local until emitted
var _lanes: Array[Lane] = []
var _lane_speeds: PackedInt32Array = []
var _selected_lane := -1
var _road_width := RoadEdge.DEFAULT_WIDTH
var _lane_offset := 0.0
var _lane_width_locked := false
var _mixed_fields := MixedRoadFields.new()

# @AI:VAR pooled lane rows: set_lanes runs on every refresh, a rebuild may only add or hide rows
var _lane_row_pool: Array[HBoxContainer] = []
var _lane_buttons: Array[Button] = []
var _lane_row_arrow_buttons: Array[OptionButton] = []
var _lane_row_remove_buttons: Array[Button] = []
var _lane_button_group := ButtonGroup.new()
var _hover_lane := -1

# @AI:VAR bike stop-line retreat values mirrored from HudLaneBus
var _bike_setback_l := 0.0
var _bike_setback_r := 0.0

# @AI:VAR insert position and speed mode, default 下方 and whole group
var _lane_insert_pos := RoadHUD.InsertPos.BELOW
var _lane_speed_single := false


# @AI:BLOCK tags=hud.lane,build
# @AI:FN <=block_base.gd:attach ; adopt the scene section, bind the option lists, then wire the two buses
func build() -> void:
	HudStyle.adopt_collapsible(_lane_header, _lane_body, _lane_arrow_control, true)
	_bind_options()
	_bind_section()
	HudLaneBus.lanes_changed.connect(_on_lanes_changed)
	HudLaneBus.lanes_cleared.connect(_on_lanes_cleared)
	HudLaneBus.bike_setbacks_changed.connect(_on_bike_setbacks_changed)
	HudSurfaceBus.road_width_state_changed.connect(_on_road_width_state)
	HudSurfaceBus.lane_width_lock_changed.connect(_on_width_lock_changed)
	HudSurfaceBus.width_lock_state_changed.connect(_on_width_lock_changed)
	HudSurfaceBus.values_changed.connect(_on_surface_values)
	HudSurfaceBus.lane_offset_changed.connect(_on_lane_offset_changed)
	HudSurfaceBus.lane_offset_state_changed.connect(_on_lane_offset_changed)
	HudSurfaceBus.mixed_fields_changed.connect(_on_mixed_fields)
	_rebuild_lane_buttons()
	_refresh_lane_controls()
	_refresh_bike_row()


func _bind_section() -> void:
	_section.selected.connect(_on_lane_button_pressed)
	_section.hovered.connect(_on_lane_hover)
	_section.width_previewed.connect(_preview_lane_width)
	_section.width_ended.connect(_end_lane_preview)
	_section.width_committed.connect(_on_lane_width_changed)
	_section.order_requested.connect(HudLaneBus.lane_order_requested.emit)
	_section.menu_requested.connect(_open_section_menu)
	HudLaneBus.lane_hover_changed.connect(_section.highlight)
	_lane_width.preview_changed.connect(_preview_lane_width)
	_lane_width.preview_ended.connect(_end_lane_preview)
	_section_menu.add_item("设置标线", SectionAction.MARKINGS)
	_section_menu.add_item("反转方向", SectionAction.REVERSE)
	_section_menu.add_item("修改类型", SectionAction.KIND)
	_section_menu.add_item("插入车道", SectionAction.INSERT)
	_section_menu.add_item("删除车道", SectionAction.REMOVE)
	_section_menu.id_pressed.connect(_on_section_action)


func _open_section_menu(point: Vector2) -> void:
	_section_menu.set_item_disabled(SectionAction.REMOVE, _lanes.size() <= LaneGroup.MIN_LANES)
	_section_menu.popup(Rect2i(Vector2i(point), Vector2i.ZERO))


func open_kind_menu() -> void:
	if _can_edit_lane():
		_lane_kind.call_deferred("show_popup")


func _on_section_action(action: int) -> void:
	if not _can_edit_lane():
		return
	match action:
		SectionAction.MARKINGS:
			HudLaneBus.lane_markings_requested.emit(_selected_lane)
		SectionAction.REVERSE:
			_lane_dir.select(1 - _lane_dir.selected)
			_on_lane_dir_selected(_lane_dir.selected)
		SectionAction.KIND:
			open_kind_menu()
		SectionAction.INSERT:
			HudLaneBus.lane_add_requested.emit()
		SectionAction.REMOVE:
			HudLaneBus.lane_remove_requested.emit()


func _on_surface_values(_width: float, left: float, right: float) -> void:
	_sidewalks = Vector2(left, right)
	_refresh_section()


func _refresh_section() -> void:
	_section.present(_lanes, _selected_lane, _road_width, _lane_offset, _sidewalks)


func _preview_lane_width(width: float) -> void:
	if not _can_edit_lane():
		return
	_section.preview_width(width)
	var delta := width - _lanes[_selected_lane].width
	_set_total_label(_lane_width_total() + delta, _road_width + delta if _lane_width_locked else _road_width)
	HudLaneBus.preview_requested.emit(&"lane_width", _selected_lane, width)


func _end_lane_preview() -> void:
	_section.preview_width(-1.0)
	_set_total_label(_lane_width_total(), _road_width)
	HudLaneBus.preview_ended.emit()


# @AI:FN <=build ; option labels come from Lane, every widget signal is wired here
# @AI:INVARIANT option order == Lane.Kind / Lane.Arrow / Lane.ArrowSize order: index is the value
func _bind_options() -> void:
	_lane_dir.add_item("正向")
	_lane_dir.add_item("反向")
	for kind in Lane.KIND_COUNT:
		_lane_kind.add_item(Lane.kind_label(kind))
	for arrow_id in Lane.ARROW_COUNT:
		_lane_arrow.add_item(Lane.arrow_label(arrow_id))
	for size_id in Lane.ARROW_SIZE_COUNT:
		_lane_arrow_size.add_item(Lane.arrow_size_label(size_id))
	_lane_width.set_value(Lane.DEFAULT_WIDTH)
	_lane_dir.item_selected.connect(_on_lane_dir_selected)
	_lane_width.value_changed.connect(_on_lane_width_changed)
	_lane_kind.item_selected.connect(_on_lane_kind_selected)
	_lane_speed.value_changed.connect(_on_lane_speed_changed)
	_lane_speed_single_button.toggled.connect(_on_lane_speed_single_toggled)
	_lane_setback.value_changed.connect(_on_lane_setback_changed)
	_lane_arrow.item_selected.connect(_on_lane_arrow_selected)
	_lane_arrow_size.item_selected.connect(_on_lane_arrow_size_selected)
	_lane_reverse.pressed.connect(func() -> void: HudLaneBus.lane_group_reverse_requested.emit())
	_lane_add.pressed.connect(func() -> void: HudLaneBus.lane_add_requested.emit())
	_lane_add_median.pressed.connect(func() -> void: HudLaneBus.median_add_requested.emit())
	for pos in _lane_insert_buttons.size():
		_lane_insert_buttons[pos].pressed.connect(_on_lane_insert_pos_pressed.bind(pos))
	_bike_setback_left.value_changed.connect(_on_bike_setback_changed.bind(true))
	_bike_setback_right.value_changed.connect(_on_bike_setback_changed.bind(false))


# @AI:BLOCK tags=hud.lane,row.pool
# @AI:FN <=build, set_lanes ; rebuild from the mirror, only a growing count creates a row
# @AI:WHY pool: set_lanes runs on every selection refresh; recreating N rows + N dropdowns each time was the cost
func _rebuild_lane_buttons() -> void:
	# @AI:WHY before the early return: a stale hover must not relight on the next selection
	if _hover_lane != -1:
		_hover_lane = -1
		HudLaneBus.lane_hovered.emit(-1)
	for i in _lanes.size():
		if i >= _lane_row_pool.size():
			_lane_row_pool.append(_create_lane_row(i))
		_lane_row_pool[i].visible = true
	for i in range(_lanes.size(), _lane_row_pool.size()):
		_lane_row_pool[i].visible = false
	var shown := mini(_lanes.size(), VISIBLE_LANE_ROWS)
	var height := maxf(shown - 1, 0) * _lane_buttons_box.get_theme_constant(&"separation")
	for i in shown:
		height += _lane_row_pool[i].get_combined_minimum_size().y
	_lane_scroll.custom_minimum_size.y = height
	_refresh_lane_buttons()


# @AI:FN <=_rebuild_lane_buttons first use of a lane index ; row = lane_row.tscn instance
# @AI:WHY add the row first: the @onready members of the row resolve on enter tree
func _create_lane_row(index: int) -> LaneRowItem:
	var row := LANE_ROW_SCENE.instantiate() as LaneRowItem
	_lane_buttons_box.add_child(row)
	row.lane_button.button_group = _lane_button_group
	# @AI:VAR per-row arrow selector: edits exactly this lane, no selection step needed
	for arrow_id in Lane.ARROW_COUNT:
		row.arrow_option.add_item(Lane.arrow_label(arrow_id))
	row.remove_button.pressed.connect(_on_lane_row_remove_pressed.bind(index))
	row.lane_button.pressed.connect(_on_lane_button_pressed.bind(index))
	# @AI:WHY hover feeds the 3D cyan band: hovering the row must not change selection
	row.lane_button.mouse_entered.connect(_on_lane_hover.bind(index))
	row.lane_button.mouse_exited.connect(_on_lane_unhover.bind(index))
	row.arrow_option.item_selected.connect(_on_lane_row_arrow_selected.bind(index))
	_lane_row_remove_buttons.append(row.remove_button)
	_lane_buttons.append(row.lane_button)
	_lane_row_arrow_buttons.append(row.arrow_option)
	return row


# @AI:FN <=per-row arrow dropdown ; edits exactly that lane, the property row mirrors it
func _on_lane_row_arrow_selected(arrow: int, index: int) -> void:
	if _is_syncing or index < 0 or index >= _lanes.size():
		return
	if Lane.is_median(_lanes[index].kind):
		return
	var clamped := Lane.clamp_arrow(arrow)
	_lanes[index].arrow = clamped
	_is_syncing = true
	if index == _selected_lane:
		_lane_arrow.selected = clamped
	_is_syncing = false
	HudLaneBus.lane_arrow_changed.emit(index, clamped)


# @AI:FN <=per-row x button ; select first so main removes exactly this index
func _on_lane_row_remove_pressed(index: int) -> void:
	if _lanes.size() <= 1:
		return
	_on_lane_button_pressed(index)
	HudLaneBus.lane_remove_requested.emit()


# @AI:FN row format shared by rebuild/refresh: index, dir, width, kind label, speed
func _lane_text(index: int, lane: Lane) -> String:
	var width := "混合值" if _mixed_fields.is_lane_width_mixed(index) else "%.2f m" % lane.width
	var mixed_kind := _mixed_fields.is_lane_kind_mixed(index)
	var kind := "混合值" if mixed_kind else Lane.kind_label(lane.kind)
	if Lane.is_median(lane.kind) and not mixed_kind:
		return "%02d   隔离带   %s   %s" % [index + 1, width, kind]
	var direction := "正向" if lane.forward else "反向"
	var speed := _lane_speeds[index] if index < _lane_speeds.size() else 0
	var speed_text := ("%d km/h" % speed) if speed > 0 else "不限"
	var text := "%02d   %s   %s   %s   %s" % [index + 1, direction, width, kind, speed_text]
	if lane.setback > 0.0:
		text += "   退 %.2f m" % lane.setback
	return text


# @AI:FN in-place text/selection refresh when the count is unchanged (avoids focus loss)
func _refresh_lane_buttons() -> void:
	for i in _lane_buttons.size():
		if i < _lanes.size():
			_lane_buttons[i].text = _lane_text(i, _lanes[i])
			_lane_buttons[i].button_pressed = i == _selected_lane
			if i < _lane_row_remove_buttons.size():
				_lane_row_remove_buttons[i].disabled = _lanes.size() <= 1
			if i < _lane_row_arrow_buttons.size():
				_lane_row_arrow_buttons[i].disabled = Lane.is_median(_lanes[i].kind)
				_lane_row_arrow_buttons[i].selected = Lane.clamp_arrow(_lanes[i].arrow)


# @AI:BLOCK tags=hud.lane,total,bike
# @AI:FN <=_refresh_lane_total, _refresh_bike_row ; sum of the mirrored lane widths
func _lane_width_total() -> float:
	var total := 0.0
	for lane in _lanes:
		total += lane.width
	return total


# @AI:FN warning colour when lane widths exceed the road width, the mesh clamps marks anyway
func _refresh_lane_total() -> void:
	_refresh_bike_row()
	_refresh_section()
	_set_total_label(_lane_width_total(), _road_width)


func _set_total_label(total: float, width: float) -> void:
	if _lanes.is_empty():
		_lane_total.text = ""
		return
	_lane_total.text = "合计 %.2f / %.2f m" % [total, width]
	if total > width + HudStyle.TOTAL_WARN_MARGIN:
		_lane_total.add_theme_color_override(&"font_color", HudStyle.COLOR_TOTAL_WARN)
	else:
		_lane_total.add_theme_color_override(&"font_color", HudStyle.COLOR_TOTAL)


# @AI:FN <=_refresh_lane_total ; side bike lanes = spare space, direction follows outer lane
func _refresh_bike_row() -> void:
	if _bike_left_label == null or _bike_setback_left == null:
		return
	if _bike_setback_right == null:
		return
	var total := _lane_width_total()
	var widths := BikeLaneCalculator.compute(_road_width, total, _lane_offset)
	var left_forward: bool = _lanes.back().forward if not _lanes.is_empty() else true
	var right_forward: bool = _lanes[0].forward if not _lanes.is_empty() else true
	_set_bike_side(_bike_left_label, "左", widths.x, left_forward)
	_set_bike_side(_bike_right_label, "右", widths.y, right_forward)
	# @AI:WHY editable only when that strip exists: no bike lane means no strip to retreat
	_bike_setback_left.editable = widths.x >= BikeLaneCalculator.MIN_BIKE_WIDTH
	_bike_setback_right.editable = widths.y >= BikeLaneCalculator.MIN_BIKE_WIDTH
	# @AI:WHY set_value is silent: no _is_syncing needed, callers keep their own guard
	_bike_setback_left.set_value(0.0 if not _bike_setback_left.editable else _bike_setback_l)
	_bike_setback_right.set_value(0.0 if not _bike_setback_right.editable else _bike_setback_r)


# @AI:FN <=_refresh_bike_row ; below MIN_BIKE_WIDTH the side has no bike lane and greys out
func _set_bike_side(label: Label, prefix: String, width: float, forward: bool) -> void:
	if width < BikeLaneCalculator.MIN_BIKE_WIDTH:
		label.text = "%s 无" % prefix
		label.add_theme_color_override(&"font_color", HudStyle.COLOR_MUTED)
		return
	label.text = "%s %.2f m %s" % [prefix, width, "正向" if forward else "反向"]
	label.add_theme_color_override(&"font_color", HudStyle.COLOR_ROW_LABEL)


# @AI:BLOCK tags=hud.lane,controls
# @AI:FN visibility/enable matrix + mirror->widget push (guarded)
func _refresh_lane_controls() -> void:
	var has_lane := _selected_lane >= 0 and _selected_lane < _lanes.size()
	# @AI:WHY median rows carry no speed limit; direction picks the retreat end and stays editable
	var is_median := has_lane and Lane.is_median(_lanes[_selected_lane].kind)
	# @AI:WHY rail width is fixed at Lane.RAIL_WIDTH: the field is read-only for that kind
	var is_rail := has_lane and _lanes[_selected_lane].kind == Lane.Kind.MEDIAN_RAIL
	_lane_scroll.visible = has_lane
	_lane_props.visible = has_lane
	_lane_hint.visible = not has_lane
	_lane_dir.disabled = not has_lane
	_lane_width.editable = has_lane and not is_rail
	_lane_kind.disabled = not has_lane
	_lane_speed.editable = has_lane and not is_median
	_lane_setback.editable = has_lane
	_lane_arrow.disabled = not has_lane or is_median
	_lane_arrow_size.disabled = not has_lane or is_median
	_lane_add.disabled = _lanes.is_empty()
	_lane_add_median.disabled = _lanes.is_empty()
	for insert_button in _lane_insert_buttons:
		insert_button.disabled = _lanes.is_empty()
	_is_syncing = true
	if has_lane:
		var lane := _lanes[_selected_lane]
		_lane_width.min_value = HudStyle.LANE_MEDIAN_WIDTH_MIN if is_median else HudStyle.LANE_WIDTH_MIN
		_lane_width.max_value = HudStyle.LANE_MEDIAN_WIDTH_MAX if is_median else HudStyle.LANE_WIDTH_MAX
		_lane_width.tooltip_text = Lane.width_hint(lane.kind) if is_median else ""
		_lane_dir.selected = HudStyle.LANE_DIRECTION_FORWARD if lane.forward else HudStyle.LANE_DIRECTION_REVERSE
		# @AI:WHY clamp off: a stored value outside the field range must still read truthfully
		_lane_width.clamp_enabled = false
		_lane_width.set_value(Lane.fit_width(lane.kind, lane.width) if is_median else lane.width)
		_lane_width.clamp_enabled = true
		var speed := 0 if is_median else (_lane_speeds[_selected_lane] if _selected_lane < _lane_speeds.size() else 0)
		_lane_speed.set_value(float(speed))
		_lane_setback.set_value(lane.setback)
		_lane_arrow.selected = Lane.clamp_arrow(lane.arrow)
		_lane_arrow_size.selected = Lane.clamp_arrow_size(lane.arrow_size)
	_refresh_mixed_fields()
	_is_syncing = false
	_refresh_lane_total()


func _on_mixed_fields(fields: MixedRoadFields) -> void:
	if _mixed_fields.lane_widths == fields.lane_widths and _mixed_fields.lane_kinds == fields.lane_kinds:
		return
	_mixed_fields = fields
	_refresh_mixed_fields()
	_refresh_lane_buttons()
	_section.set_mixed_fields(fields)


func _refresh_mixed_fields() -> void:
	var has_lane := _selected_lane >= 0 and _selected_lane < _lanes.size()
	var mixed_width := has_lane and _mixed_fields.is_lane_width_mixed(_selected_lane)
	_lane_width.set_mixed(mixed_width)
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


# @AI:FN -> main_base.gd:_on_lane_selected (selection only; no graph write)
func _on_lane_button_pressed(index: int) -> void:
	if _is_syncing:
		return
	_selected_lane = index
	_refresh_lane_buttons()
	_refresh_lane_controls()
	HudLaneBus.lane_selected.emit(index)


# @AI:FN <=insert position buttons ; only the mode changes, insertion happens on add
func _on_lane_insert_pos_pressed(pos: int) -> void:
	_lane_insert_pos = pos
	HudLaneBus.lane_insert_position_changed.emit(pos)


# @AI:FN =>hud.gd:lane_insert_index ; absolute insertion index for the picked mode
func lane_insert_index() -> int:
	var count := _lanes.size()
	match _lane_insert_pos:
		RoadHUD.InsertPos.HEAD:
			return 0
		RoadHUD.InsertPos.ABOVE:
			return clampi(_selected_lane, 0, count)
		RoadHUD.InsertPos.TAIL:
			return count
	return clampi(_selected_lane + 1, 0, count)


# @AI:FN <=lane buttons ; forwards hover to main.gd so the 3D lane band lights up
func _on_lane_hover(index: int) -> void:
	if _hover_lane == index:
		return
	_hover_lane = index
	_section.highlight(index)
	HudLaneBus.lane_hovered.emit(index)


# @AI:FN <=lane buttons ; -1 clears the 3D highlight
func _on_lane_unhover(index: int) -> void:
	if _hover_lane != index:
		return
	_hover_lane = -1
	_section.highlight(-1)
	HudLaneBus.lane_hovered.emit(-1)


# @AI:BLOCK tags=hud.lane,state
# @AI:FN <=HudLaneBus.lanes_changed ; owns a copy so the graph stays authoritative until an edit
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
	_rebuild_lane_buttons()
	_refresh_lane_controls()


# @AI:FN <=HudLaneBus.lanes_cleared ; drop the mirror and reset every lane widget
func _on_lanes_cleared() -> void:
	_lanes.clear()
	_lane_speeds.clear()
	_selected_lane = -1
	_rebuild_lane_buttons()
	_refresh_lane_controls()


# @AI:FN <=HudLaneBus.bike_setbacks_changed ; the edge owns both strip retreat values
func _on_bike_setbacks_changed(left: float, right: float) -> void:
	_bike_setback_l = clampf(left, 0.0, Lane.SETBACK_MAX)
	_bike_setback_r = clampf(right, 0.0, Lane.SETBACK_MAX)
	_refresh_bike_row()


# @AI:FN <=HudSurfaceBus.road_width_state_changed ; total line follows the road width
func _on_road_width_state(width: float) -> void:
	_road_width = width
	_refresh_lane_total()


# @AI:FN <=HudSurfaceBus.lane_width_lock_changed ; the lock gates the road width delta in main
func _on_width_lock_changed(on: bool) -> void:
	_lane_width_locked = on
	_refresh_lane_total()


# @AI:FN <=HudSurfaceBus.lane_offset_changed, lane_offset_state_changed ; bike widths follow the group offset
func _on_lane_offset_changed(value: float) -> void:
	_lane_offset = value
	_refresh_lane_total()


# @AI:BLOCK tags=hud.lane,edit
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
	HudLaneBus.lane_speeds_changed.emit(_lane_speeds.duplicate())


# @AI:FN -> main_base.gd:_on_lane_forward_changed -> RoadGraph.set_lane_forward
func _on_lane_dir_selected(index: int) -> void:
	if not _can_edit_lane():
		return
	var forward := index == HudStyle.LANE_DIRECTION_FORWARD
	_lanes[_selected_lane].forward = forward
	_refresh_lane_buttons()
	HudLaneBus.lane_forward_changed.emit(_selected_lane, forward)


# The application validates type and width in one edit and republishes the accepted group.
func _on_lane_width_changed(value: float) -> void:
	if _can_edit_lane():
		HudLaneBus.lane_width_changed.emit(_selected_lane, value)


func _on_lane_kind_selected(index: int) -> void:
	if _can_edit_lane() and index >= 0 and index < Lane.KIND_COUNT:
		HudLaneBus.lane_kind_changed.emit(_selected_lane, index)


func _on_lane_setback_changed(value: float) -> void:
	if not _can_edit_lane():
		return
	var setback := clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	_is_syncing = true
	_lane_setback.set_value(setback)
	_is_syncing = false
	_lanes[_selected_lane].setback = setback
	_refresh_lane_buttons()
	HudLaneBus.lane_setback_changed.emit(_selected_lane, setback)


# @AI:FN -> main_base.gd:_on_lane_arrow_changed ; guidance arrow shape of this lane
func _on_lane_arrow_selected(arrow: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow(arrow)
	_lanes[_selected_lane].arrow = clamped
	_refresh_lane_buttons()
	HudLaneBus.lane_arrow_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_lane_arrow_size_changed ; manual size class override
func _on_lane_arrow_size_selected(size: int) -> void:
	if _is_syncing or not _can_edit_lane():
		return
	var clamped := Lane.clamp_arrow_size(size)
	_lanes[_selected_lane].arrow_size = clamped
	HudLaneBus.lane_arrow_size_changed.emit(_selected_lane, clamped)


# @AI:FN -> main_base.gd:_on_bike_setback_changed ; side strip retreat, the edge owns the value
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
		HudLaneBus.lane_speed_changed.emit(_selected_lane, speed)
		return
	_apply_group_speed(speed)
