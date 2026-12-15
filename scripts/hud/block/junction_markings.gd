class_name HudJunctionMarkings
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_junction_markings|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd,junction_bus.gd,session_bus.gd,junction_marking_entry.gd,crosswalk_entry.gd,save_confirm_button.gd,marking_pick_row.gd,crosswalk_row.gd|callers=hud.gd,main_base.gd|risk=3
#@ai:tags=hud,junction,junction.marking,crosswalk,row,row.pool,row.budget,highlight,hover,clear.all,auto.label,scene.template
# @AI:INVARIANT junction row key is "x:edge:slot" for crosswalks, "c:id" / "t:..." for custom and seam links
# @AI:INVARIANT row widgets come from marking_row.tscn: form, pattern, colour, remove
# @AI:INVARIANT _is_syncing guards every programmatic write: mirroring never echoes intent as user intent
# @AI:BUS emit=HudJunctionBus.junction_marking_form_changed,junction_marking_pattern_changed,junction_marking_color_changed,junction_marking_hovered,junction_marking_remove_requested,junction_markings_clear_requested,crosswalk_length_changed,crosswalk_color_changed
# @AI:BUS listen=HudJunctionBus.junction_markings_changed,junction_markings_cleared,crosswalk_rows_changed,crosswalk_rows_cleared ; HudSessionBus.selection_mode_changed
# @AI:WHY pool + budget: one row owns three OptionButtons with static item lists, creating dozens in one frame froze the HUD for ~150ms

# @AI:VAR scene chrome: both section headers, bodies, fold arrows and the clear button live in junction_markings_page.tscn
@onready var _section: VBoxContainer = %Section
@onready var _header: HBoxContainer = %MarkingHeader
@onready var _arrow: CollapseArrow = %MarkingArrow
@onready var _body: VBoxContainer = %MarkingBody
@onready var _scroll: ScrollContainer = %MarkingScroll
@onready var _marking_box: VBoxContainer = %MarkingBox
@onready var _clear: SaveConfirmButton = %ClearButton
@onready var _crosswalk_section: VBoxContainer = %CrosswalkSection
@onready var _crosswalk_header: HBoxContainer = %CrosswalkHeader
@onready var _crosswalk_arrow: CollapseArrow = %CrosswalkArrow
@onready var _crosswalk_body: VBoxContainer = %CrosswalkBody
@onready var _crosswalk_box: GridContainer = %CrosswalkGrid

# @AI:VAR row templates: every size and theme of both row kinds lives in the row scenes
const MARKING_ROW_SCENE := preload("res://scenes/hud/rows/marking_row.tscn")
const CROSSWALK_ROW_SCENE := preload("res://scenes/hud/rows/crosswalk_row.tscn")

# @AI:VAR paint list: pooled rows inside a fixed height scroll, key order follows the entry list
var _pool: Array[MarkingPickRow] = []
var _rows: Dictionary[String, OptionButton] = {}
var _pattern_rows: Dictionary[String, OptionButton] = {}
var _color_rows: Dictionary[String, OptionButton] = {}

# @AI:VAR mirror of the selected node: key order plus the resolved AUTO spec per row
var _keys: PackedStringArray = []
var _auto_specs: Dictionary[String, Vector3i] = {}
var _hover := ""

# @AI:VAR build token: a newer selection cancels the incremental build of the previous one
var _build_token := 0
# @AI:VAR pending flag: rows are still landing, a refresh must re-bind instead of trusting keys
var _build_pending := false

# @AI:VAR crosswalk rows: key -> widgets, two arms per grid row
var _crosswalk_rows: Dictionary[String, Control] = {}
var _crosswalk_length_rows: Dictionary[String, DragNumber] = {}
var _crosswalk_color_rows: Dictionary[String, OptionButton] = {}
var _crosswalk_keys: PackedStringArray = []

# @AI:VAR incremental row build budget per frame in microseconds
const ROW_BUILD_BUDGET_US := 4000


# @AI:BLOCK tags=build,section
# @AI:FN <=hud.gd:_attach_blocks ; adopt the two scene sections, then listen to the buses
# @AI:BUS connect=hud.HudJunctionBus.junction_markings_changed->_on_markings_changed,hud.HudJunctionBus.junction_markings_cleared->_on_markings_cleared,hud.HudJunctionBus.crosswalk_rows_changed->_on_crosswalk_changed,hud.HudJunctionBus.crosswalk_rows_cleared->_on_crosswalk_cleared,hud.HudSessionBus.selection_mode_changed->_on_selection_mode
func build() -> void:
	HudStyle.adopt_collapsible(_header, _body, _arrow, true)
	# @AI:WHY per arm slots: junction paint is stored on each connected edge, like road paint
	HudStyle.adopt_collapsible(_crosswalk_header, _crosswalk_body, _crosswalk_arrow, true)
	_clear.set_action("清除所有", true)
	_clear.set_action_tooltip("清除本节点全部路口/过渡段标线,斑马线不受影响")
	_clear.confirmed.connect(func() -> void: hud.HudJunctionBus.junction_markings_clear_requested.emit())
	HudJunctionBus.junction_markings_changed.connect(_on_markings_changed)
	HudJunctionBus.junction_markings_cleared.connect(_on_markings_cleared)
	HudJunctionBus.crosswalk_rows_changed.connect(_on_crosswalk_changed)
	HudJunctionBus.crosswalk_rows_cleared.connect(_on_crosswalk_cleared)
	HudSessionBus.selection_mode_changed.connect(_on_selection_mode)


# @AI:BLOCK tags=junction.marking,row
# @AI:FN <=HudSessionBus.selection_mode_changed ; junction paint only exists under a junction
func _on_selection_mode(mode: int) -> void:
	visible = mode == RoadHUD.SelectionMode.JUNCTION


# @AI:FN <=HudJunctionBus.junction_markings_changed ; rows are custom links + crosswalks of this node
# @AI:INVARIANT road slot paint never enters this list: it is not removable here
func _on_markings_changed(entries: Array) -> void:
	var keys := PackedStringArray()
	for entry: JunctionMarkingEntry in entries:
		keys.append(entry.key)
	var same := HudUiFactory.keys_match(keys, _keys) and not _build_pending
	_abort_clear()
	_is_syncing = true
	_keys = keys
	_auto_specs.clear()
	for entry: JunctionMarkingEntry in entries:
		_auto_specs[entry.key] = entry.auto_spec
	if same:
		for entry: JunctionMarkingEntry in entries:
			_select(_rows.get(entry.key) as OptionButton, entry.form, RoadEdge.MARKING_FORM_COUNT)
			_select(_pattern_rows.get(entry.key) as OptionButton, entry.pattern, RoadEdge.MARKING_PATTERN_COUNT)
			_select(_color_rows.get(entry.key) as OptionButton, entry.color, RoadEdge.MARKING_COLOR_COUNT)
	else:
		_rebuild_rows(entries)
	_apply_auto_labels()
	_is_syncing = false
	_apply_hover()
	_refresh_clear_button()


# @AI:FN <=_on_markings_changed ; silent dropdown write, index clamped to the enum range
func _select(option: OptionButton, value: int, count: int) -> void:
	if option == null:
		return
	option.select(clampi(value, 0, count - 1))


# @AI:FN <=_on_markings_changed ; AUTO items show the resolved spec like the road rows
func _apply_auto_labels() -> void:
	for key in _rows:
		var spec: Vector3i = _auto_specs.get(key, Vector3i(-1, -1, -1))
		if spec.x < 0:
			continue
		_rows[key].set_item_text(0, "自动(%s)" % HudStyle.MARKING_FORM_SHORT[spec.x])
		var pattern_option := _pattern_rows.get(key) as OptionButton
		if pattern_option != null:
			pattern_option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_PATTERN_SHORT[spec.z])
		var color_option := _color_rows.get(key) as OptionButton
		if color_option != null:
			color_option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_COLOR_SHORT[spec.y])


# @AI:FN <=HudJunctionBus.junction_markings_cleared ; drop per-arm rows, the pool stays alive
func _on_markings_cleared() -> void:
	_build_token += 1
	_build_pending = false
	_keys.clear()
	_auto_specs.clear()
	_rows.clear()
	_pattern_rows.clear()
	_color_rows.clear()
	for row in _pool:
		row.visible = false
	_hover = ""
	_refresh_clear_button()


# @AI:FN <=_on_markings_changed, _on_markings_cleared ; button follows the clearable row count
func _refresh_clear_button() -> void:
	var has_rows := not _keys.is_empty()
	_clear.visible = has_rows
	_clear.set_enabled(has_rows)
	if not has_rows:
		_clear.abort()


# @AI:FN <=_on_markings_changed, _rebuild_rows ; a pending confirm dies with its rows
func _abort_clear() -> void:
	_clear.abort()


# @AI:FN <=_on_markings_changed ; one row per custom link or crosswalk, key comes from main
func _rebuild_rows(entries: Array) -> void:
	_abort_clear()
	_build_token += 1
	_rows.clear()
	_pattern_rows.clear()
	_color_rows.clear()
	for i in range(entries.size(), _pool.size()):
		_pool[i].visible = false
	var built := _build_rows_budgeted(entries, 0)
	_build_pending = built < entries.size()
	if _build_pending:
		_build_rows_deferred(entries, built, _build_token)
	if _hover != "" and not _rows.has(_hover) and not _crosswalk_rows.has(_hover):
		_hover = ""


# @AI:FN <=_rebuild_rows, _build_rows_deferred ; bind rows until the frame budget dies
func _build_rows_budgeted(entries: Array, from: int) -> int:
	var deadline := Time.get_ticks_usec() + ROW_BUILD_BUDGET_US
	var i := from
	while i < entries.size():
		_bind_row(entries[i] as JunctionMarkingEntry, i)
		i += 1
		if Time.get_ticks_usec() >= deadline:
			break
	return i


# @AI:FN <=_rebuild_rows ; remaining rows land one small batch per frame
# @AI:INVARIANT token check: a newer selection must never be overwritten by this build
func _build_rows_deferred(entries: Array, from: int, token: int) -> void:
	var i := from
	while i < entries.size():
		if not is_inside_tree():
			return
		await get_tree().process_frame
		if token != _build_token:
			return
		i = _build_rows_budgeted(entries, i)
	_build_pending = false


# @AI:FN <=_build_rows_budgeted ; reuse the pooled row at this index or create it once
func _bind_row(entry: JunctionMarkingEntry, index: int) -> void:
	var row: MarkingPickRow = null
	if index < _pool.size():
		row = _pool[index]
	else:
		row = _create_row(index)
		_pool.append(row)
	var option := row.form
	var pattern_option := row.pattern
	var color_option := row.color
	var remove := row.remove
	option.select(clampi(entry.form, 0, RoadEdge.MARKING_FORM_COUNT - 1))
	pattern_option.select(clampi(entry.pattern, 0, RoadEdge.MARKING_PATTERN_COUNT - 1))
	color_option.select(clampi(entry.color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
	var spec: Vector3i = _auto_specs.get(entry.key, Vector3i(-1, -1, -1))
	if spec.x >= 0:
		option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_FORM_SHORT[spec.x])
		pattern_option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_PATTERN_SHORT[spec.z])
		color_option.set_item_text(0, "自动(%s)" % HudStyle.MARKING_COLOR_SHORT[spec.y])
	# @AI:WHY crosswalk rows are structural: deleting them would erase the sidewalk passage
	var deletable := not entry.key.begins_with(MarkingRowKey.CROSSWALK_PREFIX)
	remove.disabled = not deletable
	remove.tooltip_text = "删除标线" if deletable else "人行道标线不可删除"
	row.visible = true
	_marking_box.move_child(row, index)
	_rows[entry.key] = option
	_pattern_rows[entry.key] = pattern_option
	_color_rows[entry.key] = color_option


# @AI:FN <=_bind_row first use of an index ; template row + picker/remove wiring
# @AI:WHY add hidden first: the row must be inside the tree before its @onready pickers resolve,
# a hidden row is skipped by the container sort so filling items costs no layout pass
func _create_row(index: int) -> MarkingPickRow:
	var row := MARKING_ROW_SCENE.instantiate() as MarkingPickRow
	row.visible = false
	_marking_box.add_child(row)
	HudStyle.fill_marking_form_option(row.form)
	HudStyle.fill_marking_pattern_option(row.pattern)
	HudStyle.fill_marking_color_option(row.color)
	row.form.select(RoadEdge.MarkingForm.AUTO)
	row.pattern.select(RoadEdge.MarkingPattern.AUTO)
	row.color.select(RoadEdge.MarkingColor.AUTO)
	# @AI:WHY per-picker signals: index == form/pattern/colour slot of the same row
	row.form.item_selected.connect(_on_form_selected.bind(index))
	row.pattern.item_selected.connect(_on_pattern_selected.bind(index))
	row.color.item_selected.connect(_on_color_selected.bind(index))
	row.form.mouse_entered.connect(_on_row_hover.bind(index))
	row.form.mouse_exited.connect(_on_row_unhover.bind(index))
	row.pattern.mouse_entered.connect(_on_row_hover.bind(index))
	row.pattern.mouse_exited.connect(_on_row_unhover.bind(index))
	row.color.mouse_entered.connect(_on_row_hover.bind(index))
	row.color.mouse_exited.connect(_on_row_unhover.bind(index))
	row.mouse_entered.connect(_on_row_hover.bind(index))
	row.mouse_exited.connect(_on_row_unhover.bind(index))
	row.remove.pressed.connect(_on_remove_pressed.bind(index))
	return row


# @AI:BLOCK tags=junction.marking.hover,highlight
# @AI:FN <=hud.gd:highlight_junction_marking_row paint hover ; 3D -> HUD, style without re-emitting
func highlight_row(key: String) -> void:
	if _hover == key:
		return
	_hover = key
	_apply_hover()


# @AI:FN <=junction rows ; HUD -> 3D direction, forwards the row key to main
func _on_hover(key: String) -> void:
	if _hover == key:
		return
	_hover = key
	_apply_hover()
	HudJunctionBus.junction_marking_hovered.emit(key)


# @AI:FN <=junction rows ; deferred clear survives the row -> dropdown hand-off
func _on_unhover(key: String) -> void:
	call_deferred("_drop_hover", key)


# @AI:WHY rect test: entering the OptionButton fires the row exit first
func _drop_hover(key: String) -> void:
	if _hover != key:
		return
	var option := _rows.get(key) as OptionButton
	var row: Control = _crosswalk_rows.get(key) as Control
	if option != null:
		row = option.get_parent() as Control
	if row != null and row.get_global_rect().has_point(row.get_global_mouse_position()):
		return
	_hover = ""
	_apply_hover()
	HudJunctionBus.junction_marking_hovered.emit("")


# @AI:FN <=hover helpers ; restyle every junction row and crosswalk row
func _apply_hover() -> void:
	for key in _rows:
		_style_marking_row(key, key == _hover)
	for key in _crosswalk_rows:
		_style_crosswalk_row(key, key == _hover)


# @AI:FN <=_apply_hover ; crosswalk rows only own a length field + colour
func _style_crosswalk_row(key: String, active: bool) -> void:
	var row := _crosswalk_rows.get(key) as Control
	if row == null:
		return
	row.modulate = HudStyle.COLOR_ROW_ACTIVE_TINT if active else Color.WHITE


# @AI:FN <=_apply_hover ; the three pickers tint together, the row owns no label cell
func _style_marking_row(key: String, active: bool) -> void:
	var option := _rows.get(key) as OptionButton
	if option == null:
		return
	_tint_option(option, active)
	_tint_option(_pattern_rows.get(key) as OptionButton, active)
	_tint_option(_color_rows.get(key) as OptionButton, active)


# @AI:FN <=_style_marking_row ; row tint marks the active key
func _tint_option(option: OptionButton, active: bool) -> void:
	if option == null:
		return
	option.modulate = HudStyle.COLOR_ROW_ACTIVE_TINT if active else Color.WHITE


# @AI:FN <=pooled junction rows ; row index -> key, empty when the index is stale
func _key_at(row_index: int) -> String:
	if row_index < 0 or row_index >= _keys.size():
		return ""
	return _keys[row_index]


# @AI:FN <=pooled junction rows ; row index -> key hand-off to the key-based hover path
func _on_row_hover(row_index: int) -> void:
	var key := _key_at(row_index)
	if key != "":
		_on_hover(key)


# @AI:FN <=pooled junction rows ; row index -> key hand-off to the deferred hover clear
func _on_row_unhover(row_index: int) -> void:
	var key := _key_at(row_index)
	if key != "":
		_on_unhover(key)


# @AI:BLOCK tags=junction.marking.emit
# @AI:FN <=junction marking dropdown ; index == RoadEdge.MarkingForm
# @AI:BUS emit=hud.HudJunctionBus.junction_marking_form_changed
func _on_form_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _key_at(row_index)
	if key == "":
		return
	HudJunctionBus.junction_marking_form_changed.emit(key, index)


# @AI:FN <=junction pattern dropdown ; index == RoadEdge.MarkingPattern
# @AI:BUS emit=hud.HudJunctionBus.junction_marking_pattern_changed
func _on_pattern_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _key_at(row_index)
	if key == "":
		return
	HudJunctionBus.junction_marking_pattern_changed.emit(key, index)


# @AI:FN <=junction colour dropdown ; index == RoadEdge.MarkingColor
# @AI:BUS emit=hud.HudJunctionBus.junction_marking_color_changed
func _on_color_selected(index: int, row_index: int) -> void:
	if _is_syncing:
		return
	var key := _key_at(row_index)
	if key == "":
		return
	hud.HudJunctionBus.junction_marking_color_changed.emit(key, index)


# @AI:FN <=junction row delete button ; main removes the custom link or resets the crosswalk
# @AI:BUS emit=hud.HudJunctionBus.junction_marking_remove_requested
func _on_remove_pressed(row_index: int) -> void:
	var key := _key_at(row_index)
	if key == "":
		return
	hud.HudJunctionBus.junction_marking_remove_requested.emit(key)


# @AI:BLOCK tags=crosswalk,row
# @AI:FN <=HudJunctionBus.crosswalk_rows_changed ; crosswalk rows: band length + colour
func _on_crosswalk_changed(entries: Array) -> void:
	var keys := PackedStringArray()
	for entry: CrosswalkEntry in entries:
		keys.append(entry.key)
	var same := HudUiFactory.keys_match(keys, _crosswalk_keys)
	_is_syncing = true
	_crosswalk_keys = keys
	if same:
		for entry: CrosswalkEntry in entries:
			var field := _crosswalk_length_rows.get(entry.key) as DragNumber
			if field != null:
				field.set_value(entry.length, false)
			_select(_crosswalk_color_rows.get(entry.key) as OptionButton, entry.color, RoadEdge.MARKING_COLOR_COUNT)
	else:
		_rebuild_crosswalk_rows(entries)
	_is_syncing = false


# @AI:FN <=HudJunctionBus.crosswalk_rows_cleared ; drop crosswalk rows
func _on_crosswalk_cleared() -> void:
	_crosswalk_keys.clear()
	_crosswalk_length_rows.clear()
	_crosswalk_color_rows.clear()
	_crosswalk_rows.clear()
	HudUiFactory.free_children(_crosswalk_box)


# @AI:FN <=_on_crosswalk_changed ; one template row per arm: length field + unit + colour
func _rebuild_crosswalk_rows(entries: Array) -> void:
	HudUiFactory.free_children(_crosswalk_box)
	_crosswalk_length_rows.clear()
	_crosswalk_color_rows.clear()
	_crosswalk_rows.clear()
	for entry: CrosswalkEntry in entries:
		var key := entry.key
		var row := CROSSWALK_ROW_SCENE.instantiate() as CrosswalkRowItem
		_crosswalk_box.add_child(row)
		var field := row.length_field
		field.set_value(entry.length)
		field.value_changed.connect(_on_crosswalk_length_changed.bind(key))
		HudStyle.fill_marking_color_option(row.color)
		row.color.select(clampi(entry.color, 0, RoadEdge.MARKING_COLOR_COUNT - 1))
		row.color.item_selected.connect(_on_crosswalk_color_selected.bind(key))
		row.color.mouse_entered.connect(_on_hover.bind(key))
		row.color.mouse_exited.connect(_on_unhover.bind(key))
		row.mouse_entered.connect(_on_hover.bind(key))
		row.mouse_exited.connect(_on_unhover.bind(key))
		_crosswalk_length_rows[key] = field
		_crosswalk_color_rows[key] = row.color
		_crosswalk_rows[key] = row
	if _hover != "" and not _crosswalk_rows.has(_hover) and not _rows.has(_hover):
		_hover = ""


# @AI:FN <=crosswalk length field ; gated emit, one graph write per change
# @AI:BUS emit=hud.HudJunctionBus.crosswalk_length_changed
func _on_crosswalk_length_changed(value: float, key: String) -> void:
	if _is_syncing:
		return
	hud.HudJunctionBus.crosswalk_length_changed.emit(key, value)


# @AI:FN <=crosswalk colour dropdown ; gated emit
# @AI:BUS emit=hud.HudJunctionBus.crosswalk_color_changed
func _on_crosswalk_color_selected(index: int, key: String) -> void:
	if _is_syncing:
		return
	hud.HudJunctionBus.crosswalk_color_changed.emit(key, index)
