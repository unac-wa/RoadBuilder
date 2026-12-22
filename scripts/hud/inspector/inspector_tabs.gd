class_name HudInspectorTabs
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_inspector_tabs|extends=HBoxContainer|deps=hud_chrome_style.gd,hud.gd|callers=hud_inspector_card.gd,hud.gd|risk=2
#@ai:tags=hud,inspector,tab,tabbar,icon,underline,subpage,elevation,persist
# @AI:INVARIANT button index == RoadHUD.Tab id for the six tabs: surface, markings, props, presets, junction, signal
# @AI:INVARIANT sub pages (LANES, ELEVATION, ADVANCED) keep the SURFACE button lit
# @AI:WHY view differs from tab: elevation is a full page while the road tab stays highlighted

signal tab_selected(tab: int)  # @AI:SIG emit=show_view ; connect=hud.gd:_bind_tabs
signal view_changed(view: int)  # @AI:SIG emit=show_view,restore ; connect=hud.gd:_bind_tabs,hud_inspector_card.gd:_on_view_changed

# @AI:VAR tab icons: index == tab button index
const TAB_ICONS: PackedStringArray = ["road", "mark", "lamp", "grid", "cross", "light"]
const ICON_SIZE := 21
const VIEW_SECTION := "inspector_groups"
const VIEW_KEY := "view"

# @AI:VAR pages: view id -> page node, owned by the inspector card scene
var _pages: Dictionary[int, Control] = {}
var _scroll: ScrollContainer
var _buttons: Array[Button] = []
var _view := RoadHUD.Tab.SURFACE
var _mode := -1
var _visible_tabs := PackedInt32Array()


# @AI:FN <=scene ready ; collect tab buttons in scene order and skin them transparent
func _ready() -> void:
	for child in get_children():
		if child is Button:
			child.toggle_mode = true
			child.focus_mode = Control.FOCUS_NONE
			child.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
			child.pressed.connect(_on_button_pressed.bind(_buttons.size()))
			_buttons.append(child)
	_style_buttons()
	_sync_visuals()


# @AI:FN <=hud.gd:_bind_tabs ; adopt the page table and restore the last saved view silently
func bind_pages(pages: Dictionary[int, Control], scroll: ScrollContainer) -> void:
	_pages = pages
	_scroll = scroll
	restore(ConfigFile.new())


# @AI:FN <=hud.gd:is_markings_open ; highlighted tab button index
func current_tab() -> int:
	return _parent_tab(_view)


# @AI:FN <=hud_inspector_card.gd ; active page id, may be a sub page such as ELEVATION
func current_view() -> int:
	return _view


# @AI:FN <=hud.gd:open_section, show_tab ; alias kept for the old tab bar callers
func show_tab(id: int) -> void:
	show_view(id)


# @AI:FN <=hud.gd:show_tab, _on_button_pressed ; show one page and light its parent tab
func show_view(id: int, notify := true) -> void:
	var page_id := _page_id(id)
	if not _pages.has(page_id):
		return
	var tab := _parent_tab(page_id)
	if tab < 0 or tab >= _buttons.size() or not _buttons[tab].visible:
		return
	var changed := _view != page_id
	_view = page_id
	for index in _pages:
		_pages[index].visible = _page_id(index) == page_id
	_sync_visuals()
	if _scroll != null:
		_scroll.scroll_vertical = 0
	if notify:
		tab_selected.emit(tab)
		if changed:
			view_changed.emit(page_id)


# @AI:FN <=hud.gd:set_selection_mode ; road and junction selections expose different tab sets
func apply_visible_tabs(wanted: PackedInt32Array, mode: int) -> void:
	if _mode == mode and _visible_tabs == wanted:
		return
	_mode = mode
	_visible_tabs = wanted.duplicate()
	for index in _buttons.size():
		_buttons[index].visible = wanted.has(index)
	# @AI:WHY reorder: junction selection shows 路口/红绿灯 first, road selection keeps 路面 first
	for order in wanted.size():
		if wanted[order] >= 0 and wanted[order] < _buttons.size():
			move_child(_buttons[wanted[order]], order)
	if not wanted.has(_parent_tab(_view)):
		show_view(wanted[0], true)
	else:
		_sync_visuals()


# @AI:FN <=hud.gd:_load_card_layout, reset_layout ; bring back the persisted view without emitting
func restore(config: ConfigFile) -> void:
	var saved := int(config.get_value(VIEW_SECTION, VIEW_KEY, RoadHUD.Tab.SURFACE))
	show_view(saved, false)
	view_changed.emit(_view)


# @AI:FN <=hud.gd:_save_layout ; remember the current page across sessions
func store(config: ConfigFile) -> void:
	config.set_value(VIEW_SECTION, VIEW_KEY, _view)


# @AI:FN <=_on_button_pressed, apply_visible_tabs ; LANES and ADVANCED reuse the surface page
func _page_id(id: int) -> int:
	match id:
		RoadHUD.Tab.LANES, RoadHUD.Tab.ADVANCED:
			return RoadHUD.Tab.SURFACE
	return id


# @AI:FN <=current_tab, show_view ; page id -> lit tab button index
func _parent_tab(id: int) -> int:
	match id:
		RoadHUD.Tab.LANES, RoadHUD.Tab.ELEVATION, RoadHUD.Tab.ADVANCED:
			return RoadHUD.Tab.SURFACE
	return id


# @AI:FN <=scene ready ; transparent tab buttons, the icon and underline children carry the look
func _style_buttons() -> void:
	for button in _buttons:
		var blank := Color(0.0, 0.0, 0.0, 0.0)
		button.add_theme_stylebox_override(&"normal", HudChromeStyle.flat_box(blank, blank, 0, 0))
		button.add_theme_stylebox_override(&"hover", HudChromeStyle.flat_box(Color(1.0, 1.0, 1.0, 0.04), blank, 0, 0))
		button.add_theme_stylebox_override(&"pressed", HudChromeStyle.flat_box(blank, blank, 0, 0))
		button.add_theme_stylebox_override(&"hover_pressed", HudChromeStyle.flat_box(blank, blank, 0, 0))
		button.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())


# @AI:FN <=_on_button_pressed ; a visible tab button was clicked
func _on_button_pressed(index: int) -> void:
	if index < 0 or index >= _buttons.size() or not _buttons[index].visible:
		return
	show_view(index, true)


# @AI:FN <=show_view, apply_visible_tabs, _on_button_pressed ; pressed state, icon tint and underline
func _sync_visuals() -> void:
	var active := _parent_tab(_view)
	for index in _buttons.size():
		var button := _buttons[index]
		var selected := index == active
		button.set_pressed_no_signal(selected)
		var tint := HudChromeStyle.COLOR_ACCENT_HOVER if selected else HudChromeStyle.COLOR_MUTED
		var icon_rect := button.get_node_or_null("Content/Icon") as TextureRect
		if icon_rect != null and index < TAB_ICONS.size():
			HudChromeStyle.set_icon(icon_rect, TAB_ICONS[index], ICON_SIZE, tint)
		var label := button.get_node_or_null("Content/Label") as Label
		if label != null:
			label.add_theme_color_override(&"font_color", tint)
			if selected:
				label.add_theme_font_override(&"font", HudChromeStyle.bold_font(0.45))
			else:
				label.remove_theme_font_override(&"font")
		var underline := button.get_node_or_null("Underline") as ColorRect
		if underline != null:
			underline.visible = selected
