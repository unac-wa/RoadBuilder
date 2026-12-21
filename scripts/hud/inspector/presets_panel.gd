class_name HudPresetsPanel
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_presets_panel|extends=HudBlock|deps=block_base.gd,hud_chrome_style.gd,collapse_arrow.gd,preset_preview.gd,road_preset.gd,lane_group.gd,lane_preset.gd,build_bus.gd,lane_bus.gd|callers=hud.gd|risk=2
# @AI:SYNC preset_preview.gd:PresetPreview
#@ai:tags=hud,inspector,preset,road.preset,search,card,preview,lane.preset
# @AI:INVARIANT build() starts from an empty road preset list and mirrors hud pushes
# @AI:INVARIANT selected road preset survives a refresh only while its id stays visible
# @AI:INVARIANT category chips = all + present buckets; a vanished active bucket falls back to all
# @AI:INVARIANT card double click selects first then applies exactly once
# @AI:INVARIANT lane preset fold loads once on first open via HudLaneBus.presets_requested
# @AI:CONSTRAINT footer CTA belongs to the inspector card shell, this page adds no apply button
# @AI:HAZARD inspector card attaches lazily: build() reads hud._build_presets once for the missed push

# @AI:VAR preview script: preload keeps the panel parseable before the class cache rescans
const PresetPreviewScript := preload("res://scripts/hud/inspector/preset_preview.gd")

# @AI:VAR filter categories: all chip first, present buckets follow in this fixed order
const CATEGORY_ALL := "全部"
const CATEGORY_ORDER: PackedStringArray = ["城市道路", "快速路", "支路", "自定义"]

# @AI:VAR layout metrics in 1920x1080 design units
const SEARCH_HEIGHT := 38.0
const CHIP_HEIGHT := 32.0
const FOLD_HEIGHT := 36.0
const BODY_GAP := 10
const GRID_COLUMNS := 2
const GRID_GAP := 10
const LANE_BUTTON_WIDTH := 58.0

# @AI:VAR road preset state: all rows from hud, filtered rows shown, current selection
var _all_presets: Array[RoadPreset] = []
var _visible_presets: Array[RoadPreset] = []
var _selected: RoadPreset = null
var _cards: Array[CardView] = []
var _active_category := CATEGORY_ALL
var _search_text := ""

# @AI:VAR lane preset state: stored rows, lazy load flag, save gate and delete confirm
var _lane_presets: Array[LanePreset] = []
var _lane_loaded := false
var _can_save_lane := false
var _delete_armed := false

# @AI:VAR widgets built in code under the scene Body box
var _search_edit: LineEdit
var _chips_row: HBoxContainer
var _grid: GridContainer
var _empty_label: Label
var _fold_header: HBoxContainer
var _fold_arrow: CollapseArrow
var _fold_body: VBoxContainer
var _lane_option: OptionButton
var _lane_name: LineEdit
var _lane_save: Button
var _lane_apply: Button
var _lane_delete: Button


# @AI:VAR card view: one road preset tile, owns its preview, footer and selection skin
class CardView extends PanelContainer:
	const RADIUS := 11
	const CARD_HEIGHT := 128.0
	const PREVIEW_HEIGHT := 88.0
	const FOOTER_HEIGHT := 40.0
	const TOOLTIP := "单击选择 · 双击应用"
	const BG := Color("#252b33")
	const HOVER_BG := Color("#2d343d")
	const SELECTED_BG := Color("#3b2a1f")
	const BORDER := Color(1.0, 1.0, 1.0, 0.06)
	const HOVER_BORDER := Color("#4a525d")

	var preset: RoadPreset
	var preview: PresetPreviewScript
	var name_label: Label
	var width_label: Label
	var check_icon: TextureRect
	var selected := false
	var hovered := false

	# @AI:FN <=HudPresetsPanel._create_card ; preview on top, name + width footer below
	func setup(p_preset: RoadPreset) -> void:
		preset = p_preset
		custom_minimum_size = Vector2(0.0, CARD_HEIGHT)
		size_flags_horizontal = Control.SIZE_EXPAND_FILL
		mouse_filter = Control.MOUSE_FILTER_STOP
		mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
		tooltip_text = TOOLTIP
		clip_children = CanvasItem.CLIP_CHILDREN_ONLY
		var column := VBoxContainer.new()
		column.name = "Column"
		column.mouse_filter = Control.MOUSE_FILTER_IGNORE
		column.add_theme_constant_override(&"separation", 0)
		add_child(column)
		preview = PresetPreviewScript.new()
		preview.name = "Preview"
		preview.custom_minimum_size = Vector2(0.0, PREVIEW_HEIGHT)
		preview.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		preview.size_flags_vertical = Control.SIZE_EXPAND_FILL
		preview.mouse_filter = Control.MOUSE_FILTER_IGNORE
		preview.set_preset(preset)
		column.add_child(preview)
		var footer := MarginContainer.new()
		footer.name = "Footer"
		footer.custom_minimum_size = Vector2(0.0, FOOTER_HEIGHT)
		footer.size_flags_vertical = Control.SIZE_SHRINK_END
		footer.mouse_filter = Control.MOUSE_FILTER_IGNORE
		footer.add_theme_constant_override(&"margin_left", 11)
		footer.add_theme_constant_override(&"margin_right", 11)
		column.add_child(footer)
		var row := HBoxContainer.new()
		row.name = "Row"
		row.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_theme_constant_override(&"separation", 6)
		footer.add_child(row)
		name_label = Label.new()
		name_label.text = preset.name
		name_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		name_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		name_label.clip_text = true
		name_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		name_label.add_theme_font_size_override(&"font_size", 14)
		row.add_child(name_label)
		width_label = Label.new()
		width_label.text = format_width(preset.width)
		width_label.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		width_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
		width_label.add_theme_font_size_override(&"font_size", 13)
		width_label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
		row.add_child(width_label)
		check_icon = TextureRect.new()
		HudChromeStyle.set_icon(check_icon, "check", 16, HudChromeStyle.COLOR_ACCENT)
		check_icon.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		check_icon.mouse_filter = Control.MOUSE_FILTER_IGNORE
		row.add_child(check_icon)
		mouse_entered.connect(_on_mouse_entered)
		mouse_exited.connect(_on_mouse_exited)
		_refresh_style()

	# @AI:FN <=HudPresetsPanel._select_card ; selected = orange border, orange name and check
	func set_selected(on: bool) -> void:
		selected = on
		_refresh_style()

	# @AI:FN <=setup ; width text drops trailing zeros: 14.0 -> "14 m", 10.5 -> "10.5 m"
	static func format_width(width: float) -> String:
		return "%s m" % String.num(width, 2)

	func _on_mouse_entered() -> void:
		hovered = true
		_refresh_style()

	func _on_mouse_exited() -> void:
		hovered = false
		_refresh_style()

	# @AI:FN <=setup, set_selected, hover ; one style site for normal, hover and selected
	func _refresh_style() -> void:
		var bg := SELECTED_BG if selected else (HOVER_BG if hovered else BG)
		var border := HudChromeStyle.COLOR_ACCENT if selected else (HOVER_BORDER if hovered else BORDER)
		var border_width := 2 if selected else 1
		add_theme_stylebox_override(&"panel", HudChromeStyle.flat_box(bg, border, RADIUS, border_width, float(border_width), float(border_width)))
		name_label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_ACCENT_HOVER if selected else HudChromeStyle.COLOR_TEXT)
		width_label.visible = not selected
		check_icon.visible = selected


# @AI:FN engine enter tree ; build the widget skeleton before attach wires the buses
func _ready() -> void:
	_ensure_layout()


# @AI:BLOCK tags=preset.mirror,bus.wiring,filter,card.grid
# @AI:FN <=block_base.gd:attach ; wire road + lane buses and mirror the initial road presets
func build() -> void:
	_ensure_layout()
	HudBuildBus.road_presets_changed.connect(_on_road_presets_changed)
	HudLaneBus.presets_changed.connect(_reload_lane_presets)
	HudLaneBus.lanes_changed.connect(_on_lanes_changed)
	HudLaneBus.lanes_cleared.connect(_on_lanes_cleared)
	_on_road_presets_changed(_initial_presets())
	_refresh_lane_buttons()


# @AI:FN <=hud.gd:_on_inspector_footer_pressed ; emit the picked preset id, false when nothing picked
# @AI:FN =>HudBuildBus.road_preset_apply_requested
func apply_selected() -> bool:
	if _selected == null:
		return false
	HudBuildBus.road_preset_apply_requested.emit(_selected.id)
	return true


# @AI:FN <=build ; cached hud rows cover the lazy inspector attach that missed the first push
func _initial_presets() -> Array:
	if hud == null:
		return []
	var cached: Variant = hud.get("_build_presets")
	return cached if cached is Array else []


# @AI:FN <=HudBuildBus.road_presets_changed ; keep typed RoadPreset rows and rebuild the grid
func _on_road_presets_changed(presets: Array) -> void:
	if _grid == null:
		return
	_all_presets.clear()
	for item in presets:
		if item is RoadPreset:
			_all_presets.append(item as RoadPreset)
	_rebuild_chips()
	_refresh_cards()


# @AI:FN <=search text, category chip, data push ; filter, keep selection, rebuild cards
func _refresh_cards() -> void:
	var selected_id := _selected.id if _selected != null else ""
	_visible_presets.clear()
	for preset in _all_presets:
		if _matches_filter(preset):
			_visible_presets.append(preset)
	_selected = null
	for preset in _visible_presets:
		if preset.id == selected_id:
			_selected = preset
			break
	if _selected == null and not _visible_presets.is_empty():
		_selected = _visible_presets[0]
	_rebuild_grid()


# @AI:FN <=_refresh_cards ; category chip and case-insensitive name search
func _matches_filter(preset: RoadPreset) -> bool:
	if _active_category != CATEGORY_ALL and preset.category != _active_category:
		return false
	if _search_text.is_empty():
		return true
	return preset.name.to_lower().contains(_search_text)


# @AI:FN <=_refresh_cards ; drop old card nodes and build one CardView per visible preset
func _rebuild_grid() -> void:
	for child in _grid.get_children():
		_grid.remove_child(child)
		child.queue_free()
	_cards.clear()
	for preset in _visible_presets:
		var card := _create_card(preset)
		_grid.add_child(card)
		_cards.append(card)
	_empty_label.visible = _visible_presets.is_empty()


# @AI:FN <=_rebuild_grid ; one clickable card, clicks handled by the page
func _create_card(preset: RoadPreset) -> CardView:
	var card := CardView.new()
	card.setup(preset)
	card.set_selected(preset == _selected)
	card.gui_input.connect(_on_card_input.bind(card))
	return card


# @AI:FN <=CardView.gui_input ; left press selects, double click selects then applies once
# @AI:FN =>apply_selected
func _on_card_input(event: InputEvent, card: CardView) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index != MOUSE_BUTTON_LEFT or not button.pressed:
		return
	_select_card(card)
	if button.double_click:
		apply_selected()
	card.accept_event()


# @AI:FN <=_on_card_input ; mirror the new selection into every card skin
func _select_card(card: CardView) -> void:
	_selected = card.preset
	for view in _cards:
		view.set_selected(view == card)


# @AI:FN <=_search_edit.text_changed ; trimmed lowercase query drives the name filter
func _on_search_changed(text: String) -> void:
	_search_text = text.strip_edges().to_lower()
	_refresh_cards()


# @AI:FN <=category chip pressed ; switch the active bucket and rebuild the grid
func _on_category_pressed(category: String) -> void:
	if _active_category == category:
		return
	_active_category = category
	_refresh_cards()


# @AI:BLOCK tags=layout,search,chip,fold
# @AI:FN <=_ready, build ; create every widget once under the scene Body box
func _ensure_layout() -> void:
	if _grid != null:
		return
	var body := get_node_or_null("Body") as VBoxContainer
	if body == null:
		body = VBoxContainer.new()
		body.name = "Body"
		add_child(body)
	body.add_theme_constant_override(&"separation", BODY_GAP)
	_build_search(body)
	_build_chips(body)
	_build_grid(body)
	_build_fold(body)


# @AI:FN <=_ensure_layout ; dark rounded field with a left search icon
func _build_search(parent: VBoxContainer) -> void:
	var field := PanelContainer.new()
	field.name = "SearchField"
	field.custom_minimum_size = Vector2(0.0, SEARCH_HEIGHT)
	field.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	field.add_theme_stylebox_override(&"panel", HudChromeStyle.tile_box(11, 12.0, 0.0))
	parent.add_child(field)
	var row := HBoxContainer.new()
	row.add_theme_constant_override(&"separation", 8)
	row.mouse_filter = Control.MOUSE_FILTER_IGNORE
	field.add_child(row)
	var icon_rect := TextureRect.new()
	HudChromeStyle.set_icon(icon_rect, "search", 17, HudChromeStyle.COLOR_MUTED)
	icon_rect.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	icon_rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	row.add_child(icon_rect)
	_search_edit = LineEdit.new()
	_search_edit.placeholder_text = "搜索预设"
	_search_edit.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_search_edit.add_theme_stylebox_override(&"normal", StyleBoxEmpty.new())
	_search_edit.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())
	_search_edit.add_theme_stylebox_override(&"read_only", StyleBoxEmpty.new())
	_search_edit.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	_search_edit.add_theme_color_override(&"font_placeholder_color", HudChromeStyle.COLOR_MUTED)
	_search_edit.add_theme_color_override(&"caret_color", HudChromeStyle.COLOR_ACCENT)
	_search_edit.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_BODY)
	_search_edit.text_changed.connect(_on_search_changed)
	row.add_child(_search_edit)


# @AI:FN <=_ensure_layout ; empty chip row, _rebuild_chips fills it from the preset list
func _build_chips(parent: VBoxContainer) -> void:
	_chips_row = HBoxContainer.new()
	_chips_row.name = "Chips"
	_chips_row.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_chips_row.add_theme_constant_override(&"separation", 8)
	parent.add_child(_chips_row)


# @AI:FN <=_on_road_presets_changed ; all chip plus every bucket present, one toggle tile each
func _rebuild_chips() -> void:
	var present := PackedStringArray()
	for category in CATEGORY_ORDER:
		if _has_category(category):
			present.append(category)
	if _active_category != CATEGORY_ALL and not present.has(_active_category):
		_active_category = CATEGORY_ALL
	for child in _chips_row.get_children():
		_chips_row.remove_child(child)
		child.queue_free()
	var group := ButtonGroup.new()
	group.allow_unpress = false
	var categories := PackedStringArray([CATEGORY_ALL])
	categories.append_array(present)
	for category in categories:
		_chips_row.add_child(_make_chip(category, group))


# @AI:FN <=_rebuild_chips ; bucket counts only while some preset carries it
func _has_category(category: String) -> bool:
	for preset in _all_presets:
		if preset.category == category:
			return true
	return false


# @AI:FN <=_rebuild_chips ; toggle tile bound to its bucket, pressed mirrors the active bucket
func _make_chip(category: String, group: ButtonGroup) -> Button:
	var chip := Button.new()
	chip.text = category
	chip.toggle_mode = true
	chip.button_group = group
	chip.button_pressed = category == _active_category
	chip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	chip.custom_minimum_size = Vector2(0.0, CHIP_HEIGHT)
	HudChromeStyle.style_toggle_tile(chip, HudChromeStyle.RADIUS_TILE, 8.0, 6.0)
	chip.pressed.connect(_on_category_pressed.bind(category))
	return chip


# @AI:FN <=_ensure_layout ; 2-column grid plus the empty-filter hint
func _build_grid(parent: VBoxContainer) -> void:
	_grid = GridContainer.new()
	_grid.name = "Grid"
	_grid.columns = GRID_COLUMNS
	_grid.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_grid.add_theme_constant_override(&"h_separation", GRID_GAP)
	_grid.add_theme_constant_override(&"v_separation", GRID_GAP)
	parent.add_child(_grid)
	_empty_label = Label.new()
	_empty_label.text = "没有匹配的预设"
	_empty_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty_label.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_SMALL)
	_empty_label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_DIM)
	_empty_label.visible = false
	parent.add_child(_empty_label)


# @AI:FN <=_ensure_layout ; divider, fold header and the collapsed lane preset controls
func _build_fold(parent: VBoxContainer) -> void:
	parent.add_child(HudChromeStyle.divider(false, HudChromeStyle.COLOR_BORDER))
	_fold_header = HBoxContainer.new()
	_fold_header.name = "FoldHeader"
	_fold_header.custom_minimum_size = Vector2(0.0, FOLD_HEIGHT)
	_fold_header.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fold_header.add_theme_constant_override(&"separation", 8)
	_fold_header.mouse_filter = Control.MOUSE_FILTER_STOP
	_fold_header.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	_fold_header.gui_input.connect(_on_fold_header_input)
	parent.add_child(_fold_header)
	_fold_arrow = CollapseArrow.new()
	_fold_arrow.tint = HudChromeStyle.COLOR_MUTED
	_fold_arrow.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	_fold_header.add_child(_fold_arrow)
	_fold_arrow.set_expanded(false)
	var title := Label.new()
	title.text = "车道组预设"
	title.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	title.mouse_filter = Control.MOUSE_FILTER_IGNORE
	title.add_theme_font_size_override(&"font_size", HudChromeStyle.FONT_BODY)
	title.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	_fold_header.add_child(title)
	_fold_body = VBoxContainer.new()
	_fold_body.name = "FoldBody"
	_fold_body.visible = false
	_fold_body.add_theme_constant_override(&"separation", 8)
	parent.add_child(_fold_body)
	var list_row := HBoxContainer.new()
	list_row.add_theme_constant_override(&"separation", 8)
	_fold_body.add_child(list_row)
	_lane_option = OptionButton.new()
	_lane_option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lane_option.clip_text = true
	_lane_option.fit_to_longest_item = false
	HudChromeStyle.style_option(_lane_option, HudChromeStyle.RADIUS_TILE, 12.0, 7.0)
	_lane_option.add_item("+ 新建预设位")
	_lane_option.select(0)
	_lane_option.item_selected.connect(_on_lane_option_selected)
	list_row.add_child(_lane_option)
	_lane_apply = _make_lane_button("应用")
	_lane_apply.pressed.connect(_on_lane_apply_pressed)
	list_row.add_child(_lane_apply)
	_lane_delete = _make_lane_button("删除")
	_lane_delete.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_DANGER)
	_lane_delete.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_DANGER)
	_lane_delete.pressed.connect(_on_lane_delete_pressed)
	list_row.add_child(_lane_delete)
	var name_row := HBoxContainer.new()
	name_row.add_theme_constant_override(&"separation", 8)
	_fold_body.add_child(name_row)
	_lane_name = LineEdit.new()
	_lane_name.placeholder_text = "预设名称"
	_lane_name.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	HudChromeStyle.style_line_edit(_lane_name, HudChromeStyle.RADIUS_TILE, 12.0, 7.0)
	name_row.add_child(_lane_name)
	_lane_save = _make_lane_button("保存")
	_lane_save.pressed.connect(_on_lane_save_pressed)
	name_row.add_child(_lane_save)


# @AI:FN <=_build_fold ; compact secondary tile button for the lane preset row
func _make_lane_button(label_text: String) -> Button:
	var button := Button.new()
	button.text = label_text
	button.custom_minimum_size = Vector2(LANE_BUTTON_WIDTH, 0.0)
	HudChromeStyle.style_soft_tile(button, HudChromeStyle.RADIUS_TILE, 10.0, 7.0)
	return button


# @AI:BLOCK tags=fold,lane.preset,storage,save,apply,delete
# @AI:FN <=_fold_header.gui_input ; left press folds or unfolds the lane preset body
func _on_fold_header_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index != MOUSE_BUTTON_LEFT or not button.pressed:
		return
	_toggle_fold()
	_fold_header.accept_event()


# @AI:FN <=_on_fold_header_input ; first open requests the stored lane preset list
# @AI:FN =>HudLaneBus.presets_requested
func _toggle_fold() -> void:
	_fold_body.visible = not _fold_body.visible
	_fold_arrow.set_expanded(_fold_body.visible)
	if _fold_body.visible and not _lane_loaded:
		_lane_loaded = true
		HudLaneBus.presets_requested.emit()


# @AI:FN <=HudLaneBus.presets_changed ; mirror stored lane presets into the dropdown
func _reload_lane_presets(presets: Array[LanePreset], select_index: int) -> void:
	if _lane_option == null:
		return
	_lane_presets = presets.duplicate()
	_disarm_delete()
	_is_syncing = true
	_lane_option.clear()
	_lane_option.add_item("+ 新建预设位")
	for preset in _lane_presets:
		_lane_option.add_item(preset.name)
	_lane_option.select(_lane_position(select_index))
	var index := _selected_lane_index()
	_lane_name.text = _lane_presets[index].name if index >= 0 else ""
	_is_syncing = false
	_refresh_lane_buttons()


# @AI:FN <=_reload_lane_presets ; dropdown position of a preset index, 0 = create entry
func _lane_position(preset_index: int) -> int:
	if preset_index < 0 or preset_index >= _lane_presets.size():
		return 0
	return preset_index + 1


# @AI:FN <=lane handlers ; dropdown selection as preset index, -1 = create entry
func _selected_lane_index() -> int:
	var position := _lane_option.selected
	if position <= 0 or position > _lane_presets.size():
		return -1
	return position - 1


# @AI:FN <=_reload_lane_presets, lane change, option switch ; enable and label buttons
func _refresh_lane_buttons() -> void:
	if _lane_save == null:
		return
	var has_preset := _selected_lane_index() >= 0
	_lane_save.disabled = not _can_save_lane
	_lane_save.text = "覆盖" if has_preset else "保存"
	_lane_apply.disabled = not has_preset or not _can_save_lane
	_lane_delete.disabled = not has_preset
	if not has_preset:
		_disarm_delete()


# @AI:FN <=_reload_lane_presets, _on_lane_option_selected, delete ; reset the two-step confirm
func _disarm_delete() -> void:
	_delete_armed = false
	if _lane_delete != null:
		_lane_delete.text = "删除"


# @AI:FN <=_lane_option.item_selected ; switching entries mirrors the name and drops confirm
func _on_lane_option_selected(_position: int) -> void:
	if _is_syncing:
		return
	_disarm_delete()
	var index := _selected_lane_index()
	_lane_name.text = _lane_presets[index].name if index >= 0 else ""
	_refresh_lane_buttons()


# @AI:FN <=_lane_save.pressed ; save as new (index -1) or overwrite the picked preset
# @AI:FN =>HudLaneBus.preset_save_requested
func _on_lane_save_pressed() -> void:
	if not _can_save_lane:
		return
	var index := _selected_lane_index()
	var preset_name := _lane_name.text.strip_edges()
	if preset_name.is_empty():
		preset_name = _lane_presets[index].name if index >= 0 else "预设 %d" % (_lane_presets.size() + 1)
	HudLaneBus.preset_save_requested.emit(index, preset_name)


# @AI:FN <=_lane_apply.pressed ; hand the picked lane preset to the data layer
# @AI:FN =>HudLaneBus.lane_preset_apply_requested
func _on_lane_apply_pressed() -> void:
	var index := _selected_lane_index()
	if index < 0 or not _can_save_lane:
		return
	HudLaneBus.lane_preset_apply_requested.emit(_lane_presets[index])


# @AI:FN <=_lane_delete.pressed ; two-step confirm, first press only arms the button
# @AI:FN =>HudLaneBus.preset_delete_requested
func _on_lane_delete_pressed() -> void:
	var index := _selected_lane_index()
	if index < 0:
		return
	if not _delete_armed:
		_delete_armed = true
		_lane_delete.text = "确认删除"
		return
	_disarm_delete()
	HudLaneBus.preset_delete_requested.emit(index)


# @AI:FN <=HudLaneBus.lanes_changed ; a non-empty lane stack unlocks save / apply
func _on_lanes_changed(group: LaneGroup, _selected: int) -> void:
	_can_save_lane = group != null and not group.lanes.is_empty()
	_refresh_lane_buttons()


# @AI:FN <=HudLaneBus.lanes_cleared ; no road bound locks save / apply
func _on_lanes_cleared() -> void:
	_can_save_lane = false
	_refresh_lane_buttons()
