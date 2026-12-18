class_name HudJunctionPage
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_junction_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,junction_bus.gd,junction_arm.gd,junction_arm_row.gd,channel_row.gd,wait_row.gd,transition_pair_row.gd,median_pair_entry.gd,junction_design.gd,road_graph.gd|callers=hud.gd|risk=3
#@ai:tags=hud,junction,page,arm,arm.row,arm.check,junction.design,guide.line,channelization,wait.area,crosswalk,lights,median.pair,row.scene,collapse
# @AI:INVARIANT the page never writes road_graph: every edit leaves through HudJunctionBus
# @AI:INVARIANT arm row index stays parallel to _arm_rows / _arm_edges, signals bind by edge id
# @AI:WHY page owns arm + design rows only: junction paint rows and signal rows live in their own blocks
# @AI:WHY scene chrome: every static label, button, box and fold arrow lives in junction_page.tscn, the script only caches nodes and maps data

# @AI:VAR wait kind labels: index == JunctionDesign.WaitKind
const DESIGN_WAIT_LABELS: PackedStringArray = ["关闭", "直行", "左转"]
const DEFAULT_WAIT_LENGTH := 8.0

# @AI:VAR row templates: one scene instance per incident edge / per median run
const ARM_ROW_SCENE: PackedScene = preload("res://scenes/hud/rows/junction_arm_row.tscn")
const CHANNEL_ROW_SCENE: PackedScene = preload("res://scenes/hud/rows/channel_row.tscn")
const WAIT_ROW_SCENE: PackedScene = preload("res://scenes/hud/rows/wait_row.tscn")
const TRANSITION_PAIR_ROW_SCENE: PackedScene = preload("res://scenes/hud/rows/transition_pair_row.tscn")

# @AI:VAR arm hint texts: empty list gets its own wording
const ARM_HINT := "勾选道路显示偏移控制柄，可多选"
const ARM_EMPTY_HINT := "此路口没有连接道路"

# @AI:VAR scene chrome: arm section widgets
@onready var _map_edit: Button = %MapEdit
@onready var _details_toggle: Button = %DetailsToggle
@onready var _details_body: VBoxContainer = %DetailsBody
@onready var _junction_hint: Label = %JunctionHint
@onready var _arm_all_button: Button = %ArmAllButton
@onready var _arm_none_button: Button = %ArmNoneButton
@onready var _junction_arms_box: VBoxContainer = %ArmBox

# @AI:VAR scene chrome: junction flags + manual median pairing rows of a transition node
@onready var _crosswalk_check: CheckBox = %CrosswalkCheck
@onready var _lights_check: CheckBox = %LightsCheck
@onready var _transition_median_check: CheckBox = %TransitionMedianCheck
@onready var _transition_pair_box: VBoxContainer = %TransitionPairBox

# @AI:VAR scene chrome: junction design block, hidden while no junction
@onready var _junction_design_box: VBoxContainer = %DesignBox
@onready var _guide_header: HBoxContainer = %GuideHeader
@onready var _guide_body: VBoxContainer = %GuideBody
@onready var _guide_arrow: CollapseArrow = %GuideArrow
@onready var _junction_guide_edit_button: Button = %GuideEditButton
@onready var _junction_guide_clear_button: Button = %GuideClearButton
@onready var _channel_section: VBoxContainer = %ChannelSection
@onready var _channel_header: HBoxContainer = %ChannelHeader
@onready var _channel_body: VBoxContainer = %ChannelBody
@onready var _channel_arrow: CollapseArrow = %ChannelArrow
@onready var _channel_box: VBoxContainer = %ChannelBox
@onready var _wait_section: VBoxContainer = %WaitSection
@onready var _wait_header: HBoxContainer = %WaitHeader
@onready var _wait_body: VBoxContainer = %WaitBody
@onready var _wait_arrow: CollapseArrow = %WaitArrow
@onready var _wait_box: VBoxContainer = %WaitBox
@onready var _wait_empty: Label = %WaitEmpty

# @AI:VAR arm rows mirror the selected junction; checked edge ids drive the 3D gizmos
var _arm_rows: Dictionary[int, JunctionArmRow] = {}
var _arm_edges: PackedInt32Array = []
var _arm_checked: PackedInt32Array = []

# @AI:VAR manual median pairing rows of a transition node
var _transition_pair_rows: Array[TransitionPairRowItem] = []
var _transition_pair_entries: Array[MedianPairEntry] = []

# @AI:VAR junction design block: incident edge set of the rows currently built
var _design_edges: PackedInt32Array = []

# @AI:VAR right-turn channelization rows: one int-keyed row per incident edge
var _channel_rows: Dictionary[int, ChannelRowItem] = {}
var _channel_checks: Dictionary[int, CheckBox] = {}
var _channel_lane_rows: Dictionary[int, DragNumber] = {}
var _channel_taper_rows: Dictionary[int, DragNumber] = {}
var _channel_island_rows: Dictionary[int, DragNumber] = {}

# @AI:VAR wait area rows: edge id and lane slot key, in presented order
var _wait_rows: Dictionary[Vector2i, WaitRowItem] = {}
var _wait_order: Array[Vector2i] = []
var _wait_headings: Dictionary[int, Label] = {}


# @AI:BLOCK tags=build,page,arm,detail,junction.design,collapse
# @AI:FN <=attach ; preserve detailed controls under the junction map entry
func build() -> void:
	HudStyle.adopt_collapsible(_guide_header, _guide_body, _guide_arrow)
	HudStyle.adopt_collapsible(_channel_header, _channel_body, _channel_arrow)
	HudStyle.adopt_collapsible(_wait_header, _wait_body, _wait_arrow, false)
	_map_edit.pressed.connect(HudSignalBus.map_edit_requested.emit)
	_details_toggle.toggled.connect(_on_details_toggled)
	_listen()


# @AI:FN <=hud.gd and arm updates ; transitions retain their existing inspector controls
func set_map_available(available: bool) -> void:
	_map_edit.visible = available
	_details_toggle.visible = available
	_on_details_toggled(_details_toggle.button_pressed)


# @AI:FN <=details toggle and junction availability updates
func _on_details_toggled(expanded: bool) -> void:
	_details_toggle.text = "%s 详细路口设置" % ("▾" if expanded else "▸")
	_details_body.visible = not _map_edit.visible or expanded


# @AI:FN <=build ; every row is pushed in by the shell through the junction bus
func _listen() -> void:
	HudJunctionBus.junction_design_changed.connect(set_junction_design)
	HudJunctionBus.junction_design_cleared.connect(clear_junction_design)
	HudJunctionBus.wait_lanes_changed.connect(_set_wait_lanes)
	HudJunctionBus.junction_arms_changed.connect(set_junction_arms)
	HudJunctionBus.junction_arms_cleared.connect(clear_junction_arms)
	HudJunctionBus.crosswalks_state_changed.connect(set_crosswalks)
	HudJunctionBus.lights_state_changed.connect(set_lights)
	HudJunctionBus.transition_median_state_changed.connect(set_transition_median)
	HudJunctionBus.transition_median_pairs_changed.connect(set_transition_median_pairs)
	HudJunctionBus.junction_guide_edit_state_changed.connect(set_junction_guide_edit)
	# @AI:SIG connect=_arm_all_button.pressed ; emit=HudJunctionBus.junction_arm_selection_changed
	_arm_all_button.pressed.connect(_on_arm_select_all.bind(true))
	_arm_none_button.pressed.connect(_on_arm_select_all.bind(false))
	_crosswalk_check.toggled.connect(_on_crosswalks_toggled)
	_lights_check.toggled.connect(_on_lights_toggled)
	_transition_median_check.toggled.connect(_on_transition_median_toggled)
	_junction_guide_edit_button.toggled.connect(_on_junction_guide_edit_toggled)
	_junction_guide_clear_button.pressed.connect(_on_junction_guide_clear_requested)


# @AI:BLOCK tags=junction.arm,api
# @AI:FN <=HudJunctionBus.junction_arms_changed ; rebuild rows only when the edge set changed
# @AI:INVARIANT unchanged edge set updates values in place to keep field focus
func set_junction_arms(arms: Array) -> void:
	var ids: PackedInt32Array = []
	for item in arms:
		var arm := item as JunctionArm
		if arm != null:
			ids.append(arm.edge_id)
	var same := ids.size() == _arm_edges.size()
	if same:
		for i in ids.size():
			if ids[i] != _arm_edges[i]:
				same = false
				break
	_is_syncing = true
	if same:
		for item in arms:
			var arm := item as JunctionArm
			if arm == null:
				continue
			var row: JunctionArmRow = _arm_rows.get(arm.edge_id)
			if row != null:
				row.lateral.set_value(arm.lateral)
				row.slide.set_value(arm.slide)
	else:
		_clear_arm_rows()
		# @AI:WHY default all arms checked: every end face is editable right after selecting a junction
		_arm_checked = ids.duplicate()
		_arm_edges = ids
		for item in arms:
			var arm := item as JunctionArm
			if arm != null:
				_arm_rows[arm.edge_id] = _make_arm_row(arm)
	_is_syncing = false
	_junction_hint.text = ARM_HINT if not _arm_rows.is_empty() else ARM_EMPTY_HINT
	_arm_all_button.disabled = _arm_rows.is_empty()
	_arm_none_button.disabled = _arm_rows.is_empty()
	set_map_available(ids.size() >= 3)
	if not same:
		# @AI:SIG emit=HudJunctionBus.junction_arm_selection_changed ; connect=main.gd:_connect_hud
		HudJunctionBus.junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=HudJunctionBus.junction_arms_cleared ; drop rows and checks
func clear_junction_arms() -> void:
	_is_syncing = true
	_clear_arm_rows()
	_arm_edges.clear()
	_arm_checked.clear()
	_is_syncing = false
	_junction_hint.text = ARM_HINT
	_arm_all_button.disabled = true
	_arm_none_button.disabled = true
	set_map_available(false)


# @AI:FN <=set_junction_arms, clear_junction_arms ; frees every arm row
func _clear_arm_rows() -> void:
	for child in _junction_arms_box.get_children():
		_junction_arms_box.remove_child(child)
		child.queue_free()
	_arm_rows.clear()


# @AI:FN <=HudJunctionBus.crosswalks_state_changed ; checkbox sync for external toggles
func set_crosswalks(on: bool) -> void:
	_is_syncing = true
	_crosswalk_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=HudJunctionBus.lights_state_changed ; checkbox sync for external toggles
func set_lights(on: bool) -> void:
	_is_syncing = true
	_lights_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=HudJunctionBus.transition_median_state_changed ; per node switch read back, echo guarded
func set_transition_median(on: bool) -> void:
	_is_syncing = true
	_transition_median_check.button_pressed = on
	_is_syncing = false


# @AI:FN <=HudJunctionBus.junction_guide_edit_state_changed ; echo guarded button mirror
func set_junction_guide_edit(on: bool) -> void:
	_is_syncing = true
	_junction_guide_edit_button.set_pressed_no_signal(on)
	_is_syncing = false


# @AI:FN <=HudJunctionBus.transition_median_pairs_changed ; one dropdown per median run of the seam
# @AI:INVARIANT row indexes stay parallel to _transition_pair_entries: signals bind by int
func set_transition_median_pairs(entries: Array) -> void:
	_is_syncing = true
	var typed: Array[MedianPairEntry] = []
	for item in entries:
		var entry := item as MedianPairEntry
		if entry != null:
			typed.append(entry)
	_transition_pair_entries = typed
	_ensure_transition_pair_rows(typed.size())
	for i in typed.size():
		_fill_transition_pair_row(_transition_pair_rows[i], typed[i])
	_transition_pair_box.visible = not typed.is_empty()
	_is_syncing = false


# @AI:FN <=set_transition_median_pairs ; reuse row widgets so a sync keeps the panel layout
func _ensure_transition_pair_rows(count: int) -> void:
	while _transition_pair_rows.size() > count:
		var extra: TransitionPairRowItem = _transition_pair_rows.pop_back()
		extra.queue_free()
	while _transition_pair_rows.size() < count:
		var row := TRANSITION_PAIR_ROW_SCENE.instantiate() as TransitionPairRowItem
		_transition_pair_box.add_child(row)
		# @AI:WHY get_popup().id_pressed: OptionButton has no id_pressed signal; item_selected never fires on re-selecting the same item, so "unlink when already joined" would break
		row.option.get_popup().id_pressed.connect(_on_transition_pair_selected.bind(_transition_pair_rows.size()))
		_transition_pair_rows.append(row)


# @AI:FN <=set_transition_median_pairs ; label + items: auto, unjoined, same-kind partners
func _fill_transition_pair_row(row: TransitionPairRowItem, entry: MedianPairEntry) -> void:
	row.title.text = entry.label
	row.option.clear()
	row.option.add_item("自动(就近)")
	row.option.add_item("不连接")
	var selected := 1 if entry.mode == RoadGraph.MedianLink.NONE else 0
	for i in entry.peers.size():
		var peer: Vector2i = entry.peers[i]
		row.option.add_item(entry.peer_labels[i] if i < entry.peer_labels.size() else "同类隔离带")
		if entry.mode == RoadGraph.MedianLink.PAIR and peer.x == entry.peer_edge and peer.y == entry.peer_lane:
			selected = i + 2
	row.option.select(selected)


# @AI:BLOCK tags=junction.design,api
# @AI:FN <=HudJunctionBus.junction_design_changed ; refill in place, rebuild only when edges changed
# @AI:WHY ids come from _arm_edges: 设计行跟随 set_junction_arms 已写入的臂集合
func set_junction_design(design: JunctionDesign) -> void:
	var ids: PackedInt32Array = _arm_edges.duplicate()
	var safe: JunctionDesign = design if design != null else JunctionDesign.new()
	_is_syncing = true
	_junction_design_box.visible = true
	# @AI:WHY 过渡段(deg-2 只有 2 条手臂)没有渠化与待行区网格: 只保留车道导向
	var has_arms := ids.size() >= 3
	_channel_section.visible = has_arms
	_wait_section.visible = has_arms
	if not _design_edges_match(ids):
		_design_edges = ids
		_rebuild_design_rows()
	_fill_design_controls(ids, safe)
	_is_syncing = false


# @AI:FN <=HudJunctionBus.junction_design_cleared ; drop rows, hide the block
func clear_junction_design() -> void:
	_is_syncing = true
	_design_edges.clear()
	_clear_design_rows()
	_clear_wait_rows()
	# @AI:WHY 恢复两区显示: 上一次选中的过渡段不应影响下一个交口
	_channel_section.visible = true
	_wait_section.visible = true
	# @AI:WHY reset edit mode with the block: a hidden panel must not keep the 3D wire armed
	_junction_guide_edit_button.set_pressed_no_signal(false)
	_junction_design_box.visible = false
	_is_syncing = false


# @AI:FN <=set_junction_design ; true when the incident edge set matches the row set
func _design_edges_match(ids: PackedInt32Array) -> bool:
	if ids.size() != _design_edges.size():
		return false
	for i in ids.size():
		if ids[i] != _design_edges[i]:
			return false
	return true


# @AI:FN <=set_junction_design ; refill every per-arm row value without an echo
func _fill_design_controls(ids: PackedInt32Array, design: JunctionDesign) -> void:
	for edge_id in ids:
		var channel: Vector4 = design.channelization.get(edge_id, Vector4.ZERO)
		var check := _channel_checks.get(edge_id) as CheckBox
		if check != null:
			check.set_pressed_no_signal(channel.x > 0.5)
		_set_number(_channel_lane_rows, edge_id, channel.y if channel.y > 0.0 else JunctionDesign.CHANNEL_LANE_MIN)
		_set_number(_channel_taper_rows, edge_id, channel.z)
		_set_number(_channel_island_rows, edge_id, channel.w if channel.w > 0.0 else JunctionDesign.ISLAND_WIDTH_MIN)


# @AI:FN <=_fill_design_controls ; one row field, untouched when the row is gone
func _set_number(rows: Dictionary[int, DragNumber], edge_id: int, value: float) -> void:
	var field := rows.get(edge_id) as DragNumber
	if field != null:
		field.set_value(value)


# @AI:FN <=set_junction_design, clear_junction_design ; free every per-arm row
func _clear_design_rows() -> void:
	HudUiFactory.free_children(_channel_box)
	_channel_rows.clear()
	_channel_checks.clear()
	_channel_lane_rows.clear()
	_channel_taper_rows.clear()
	_channel_island_rows.clear()


# @AI:FN <=set_junction_design ; one channelization row per incident edge
func _rebuild_design_rows() -> void:
	_clear_design_rows()
	for edge_id in _design_edges:
		_make_channel_row(edge_id)


func _configure_number(field: DragNumber, minimum: float, maximum: float) -> void:
	var width := field.custom_minimum_size.x
	var description := field.tooltip_text
	field.snap_to_step = true
	HudStyle.bind_number_field(field, minimum, maximum, 0.25, minimum, 2)
	field.custom_minimum_size.x = width
	field.tooltip_text = description + "\n" + field.tooltip_text


# @AI:FN <=_rebuild_design_rows ; 启用 + 道路标签 + 渠化车道宽 + 渐变长 + 导流岛宽
func _make_channel_row(edge_id: int) -> void:
	var row := CHANNEL_ROW_SCENE.instantiate() as ChannelRowItem
	_channel_box.add_child(row)
	row.title.text = "道路 #%d" % edge_id
	row.check.tooltip_text = "启用道路 #%d 的右转渠化" % edge_id
	row.check.toggled.connect(_on_channel_toggled.bind(edge_id))
	_configure_number(row.lane, JunctionDesign.CHANNEL_LANE_MIN, JunctionDesign.CHANNEL_LANE_MAX)
	row.lane.value_changed.connect(_on_channel_number.bind(edge_id))
	_configure_number(row.taper, JunctionDesign.TAPER_MIN, JunctionDesign.TAPER_MAX)
	row.taper.value_changed.connect(_on_channel_number.bind(edge_id))
	_configure_number(row.island, JunctionDesign.ISLAND_WIDTH_MIN, JunctionDesign.ISLAND_WIDTH_MAX)
	row.island.value_changed.connect(_on_channel_number.bind(edge_id))
	_channel_rows[edge_id] = row
	_channel_checks[edge_id] = row.check
	_channel_lane_rows[edge_id] = row.lane
	_channel_taper_rows[edge_id] = row.taper
	_channel_island_rows[edge_id] = row.island


# @AI:FN <=HudJunctionBus.wait_lanes_changed ; reuse line edits across value-only updates
func _set_wait_lanes(lanes: Array[Dictionary]) -> void:
	var order: Array[Vector2i] = []
	for lane in lanes:
		order.append(Vector2i(int(lane["edge"]), int(lane["slot"])))
	if _wait_order != order:
		_clear_wait_rows()
		_wait_order = order
		var groups: Dictionary[int, VBoxContainer] = {}
		for i in lanes.size():
			var key := order[i]
			var group: VBoxContainer = groups.get(key.x)
			if group == null:
				group = VBoxContainer.new()
				group.add_theme_constant_override(&"separation", 6)
				var road := str(lanes[i].get("edge_label", "道路 #%d" % key.x))
				var heading := HudUiFactory.label(road, HudStyle.FONT_SUBTITLE, HudStyle.COLOR_SUBTITLE)
				heading.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
				_wait_box.add_child(group)
				group.add_child(heading)
				_wait_headings[key.x] = heading
				groups[key.x] = group
			_wait_rows[key] = _make_wait_row(group, key)
	_is_syncing = true
	for i in lanes.size():
		var lane := lanes[i]
		var row: WaitRowItem = _wait_rows[order[i]]
		var heading := _wait_headings[order[i].x]
		heading.text = str(lane.get("edge_label", "道路 #%d" % order[i].x))
		row.title.text = str(lane["label"])
		var wait: Vector2 = lane.get("wait", Vector2.ZERO)
		var enabled := wait.x > JunctionDesign.WaitKind.NONE
		row.kind.select(clampi(int(wait.x), 0, DESIGN_WAIT_LABELS.size() - 1))
		row.length.set_value(wait.y if enabled and wait.y > 0.0 else DEFAULT_WAIT_LENGTH)
		row.set_enabled(enabled)
		var warning := ""
		if enabled:
			var actual_length := float(lane.get("actual_length", wait.y))
			if not bool(lane.get("wait_valid", true)):
				warning = "未匹配出口，请检查车道导向或交口空间"
			elif wait.y - actual_length > 0.1:
				warning = "交口空间受限，实际长度 %.1f m" % actual_length
		row.warning.text = warning
		row.warning.visible = not warning.is_empty()
	_wait_empty.visible = lanes.is_empty()
	_is_syncing = false


# @AI:FN <=clear_junction_design,_set_wait_lanes
func _clear_wait_rows() -> void:
	HudUiFactory.free_children(_wait_box)
	_wait_rows.clear()
	_wait_headings.clear()
	_wait_order.clear()
	_wait_empty.visible = true


# @AI:FN <=_set_wait_lanes ; lane-level kind, length and map curve editing
func _make_wait_row(group: VBoxContainer, key: Vector2i) -> WaitRowItem:
	var row := WAIT_ROW_SCENE.instantiate() as WaitRowItem
	group.add_child(row)
	for text in DESIGN_WAIT_LABELS:
		row.kind.add_item(text)
	row.kind.item_selected.connect(_on_wait_kind_selected.bind(key))
	_configure_number(row.length, JunctionDesign.WAIT_LENGTH_MIN, JunctionDesign.WAIT_LENGTH_MAX)
	row.length.value_changed.connect(_on_wait_number.bind(key))
	row.curve_button.pressed.connect(_on_wait_curve_requested.bind(key))
	return row


# @AI:BLOCK tags=arm.row,slider,arm.check,row.scene
# @AI:FN <=set_junction_arms ; one row scene instance per incident edge: check + name + lateral/slide
func _make_arm_row(arm: JunctionArm) -> JunctionArmRow:
	var row := ARM_ROW_SCENE.instantiate() as JunctionArmRow
	_junction_arms_box.add_child(row)
	row.title.text = arm.label
	row.check.button_pressed = _arm_checked.has(arm.edge_id)
	_configure_number(row.lateral, -7.0, 7.0)
	row.lateral.set_value(arm.lateral)
	_configure_number(row.slide, 0.0, 12.0)
	row.slide.set_value(arm.slide)
	row.at_b = arm.at_b
	row.check.toggled.connect(_on_arm_toggled.bind(arm.edge_id))
	row.lateral.value_changed.connect(_on_arm_number.bind(arm.edge_id))
	row.slide.value_changed.connect(_on_arm_number.bind(arm.edge_id))
	return row


# @AI:BLOCK tags=arm.action,crosswalk,lights,median
# @AI:FN <=arm 全选/清空 buttons ; one emit for the whole arm set
func _on_arm_select_all(on: bool) -> void:
	if _is_syncing:
		return
	_arm_checked.clear()
	for edge_id in _arm_edges:
		var row: JunctionArmRow = _arm_rows.get(edge_id)
		if row == null:
			continue
		row.check.set_pressed_no_signal(on)
		if on:
			_arm_checked.append(edge_id)
	# @AI:SIG emit=HudJunctionBus.junction_arm_selection_changed ; connect=main.gd:_connect_hud
	HudJunctionBus.junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=arm CheckBox toggled ; multi-select drives which arms own a 3D gizmo
func _on_arm_toggled(on: bool, edge_id: int) -> void:
	if _is_syncing:
		return
	if on:
		if not _arm_checked.has(edge_id):
			_arm_checked.append(edge_id)
	else:
		_arm_checked.erase(edge_id)
	# @AI:SIG emit=HudJunctionBus.junction_arm_selection_changed ; connect=main.gd:_connect_hud
	HudJunctionBus.junction_arm_selection_changed.emit(_arm_checked.duplicate())


# @AI:FN <=arm DragNumber value_changed ; emits the row pair so main writes one edge end
func _on_arm_number(_value: float, edge_id: int) -> void:
	if _is_syncing or not _arm_rows.has(edge_id):
		return
	var row: JunctionArmRow = _arm_rows[edge_id]
	# @AI:SIG emit=HudJunctionBus.junction_arm_offset_changed ; connect=main.gd:_connect_hud
	HudJunctionBus.junction_arm_offset_changed.emit(edge_id, row.at_b, row.lateral.get_value(), row.slide.get_value())


# @AI:FN <=crosswalk checkbox ; gated emit
func _on_crosswalks_toggled(on: bool) -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=HudJunctionBus.crosswalks_toggled ; connect=main.gd:_connect_hud
	HudJunctionBus.crosswalks_toggled.emit(on)


# @AI:FN <=lights checkbox ; gated emit
func _on_lights_toggled(on: bool) -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=HudJunctionBus.lights_toggled ; connect=main.gd:_connect_hud
	HudJunctionBus.lights_toggled.emit(on)


# @AI:FN <=transition median checkbox ; gated emit
func _on_transition_median_toggled(on: bool) -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=HudJunctionBus.transition_median_toggled ; connect=main.gd:_connect_hud
	HudJunctionBus.transition_median_toggled.emit(on)


# @AI:FN <=median pairing dropdowns ; gated emit, mode values follow RoadGraph.MedianLink
# @AI:WHY 已连接则删除: 下拉不会自己复位, 同一项再次点选必须由回调比较当前行状态
func _on_transition_pair_selected(index: int, row: int) -> void:
	if _is_syncing or row < 0 or row >= _transition_pair_entries.size():
		return
	var entry: MedianPairEntry = _transition_pair_entries[row]
	# @AI:SIG emit=HudJunctionBus.transition_median_pair_changed ; connect=main.gd:_connect_hud
	if index == 0:
		HudJunctionBus.transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.AUTO, -1, -1)
		return
	if index == 1:
		HudJunctionBus.transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.NONE, -1, -1)
		return
	var peer_index := index - 2
	if peer_index < 0 or peer_index >= entry.peers.size():
		return
	var peer: Vector2i = entry.peers[peer_index]
	if entry.mode == RoadGraph.MedianLink.PAIR and peer.x == entry.peer_edge and peer.y == entry.peer_lane:
		HudJunctionBus.transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.NONE, -1, -1)
		return
	HudJunctionBus.transition_median_pair_changed.emit(entry.edge, entry.lane, RoadGraph.MedianLink.PAIR, peer.x, peer.y)


# @AI:BLOCK tags=junction.design,guide.line,channelization,wait.area
# @AI:FN <=guide 编辑导向连线 button ; gated emit, pressed state drives the 3D endpoint gizmos
func _on_junction_guide_edit_toggled(on: bool) -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=HudJunctionBus.junction_guide_edit_toggled ; connect=main.gd:_connect_hud
	HudJunctionBus.junction_guide_edit_toggled.emit(on)


# @AI:FN <=清除导向连线 button ; gated emit, main drops every row of this node
func _on_junction_guide_clear_requested() -> void:
	if _is_syncing:
		return
	# @AI:SIG emit=HudJunctionBus.junction_guide_clear_requested ; connect=main.gd:_connect_hud
	HudJunctionBus.junction_guide_clear_requested.emit()


# @AI:FN <=channel checkbox ; gated emit through the row snapshot
func _on_channel_toggled(_on: bool, edge_id: int) -> void:
	_emit_channel(edge_id)


# @AI:FN <=channel numeric fields ; gated emit through the row snapshot
func _on_channel_number(_value: float, edge_id: int) -> void:
	_emit_channel(edge_id)


# @AI:FN <=_on_channel_toggled, _on_channel_number ; clamped on the UI side before the emit
func _emit_channel(edge_id: int) -> void:
	if _is_syncing:
		return
	var check := _channel_checks.get(edge_id) as CheckBox
	var lane := _channel_lane_rows.get(edge_id) as DragNumber
	var taper := _channel_taper_rows.get(edge_id) as DragNumber
	var island := _channel_island_rows.get(edge_id) as DragNumber
	if check == null or lane == null or taper == null or island == null:
		return
	# @AI:SIG emit=HudJunctionBus.junction_channel_changed ; connect=main.gd:_connect_hud
	HudJunctionBus.junction_channel_changed.emit(edge_id, check.button_pressed,
		JunctionDesign.clamp_lane_width(lane.get_value()),
		JunctionDesign.clamp_taper(taper.get_value()),
		JunctionDesign.clamp_island_width(island.get_value()))


# @AI:FN <=wait kind dropdown ; gated emit through the row snapshot
func _on_wait_kind_selected(index: int, key: Vector2i) -> void:
	var row: WaitRowItem = _wait_rows.get(key)
	if row != null:
		row.set_enabled(index != JunctionDesign.WaitKind.NONE)
	_emit_wait(key)


# @AI:FN <=wait numeric fields ; gated emit through the row snapshot
func _on_wait_number(_value: float, key: Vector2i) -> void:
	_emit_wait(key)


# @AI:FN <=_on_wait_kind_selected, _on_wait_number ; clamped on the UI side before the emit
func _emit_wait(key: Vector2i) -> void:
	if _is_syncing:
		return
	var row: WaitRowItem = _wait_rows.get(key)
	if row == null:
		return
	# @AI:SIG emit=HudJunctionBus.junction_wait_changed ; connect=main.gd:_connect_hud
	HudJunctionBus.junction_wait_changed.emit(key.x, key.y, row.kind.selected, row.length.get_value())


# @AI:FN <=wait curve button ; commit length before handing the lane to the map
func _on_wait_curve_requested(key: Vector2i) -> void:
	var row: WaitRowItem = _wait_rows.get(key)
	if row == null or row.curve_button.disabled:
		return
	if row.length.has_focus():
		row.length.release_focus()
	HudJunctionBus.wait_curve_requested.emit(key.x, key.y)
