class_name HudTabBar
extends HBoxContainer

# Top-level tabs are exclusive. Sections inside a tab fold independently.
signal folds_changed
signal tab_selected(tab: int)


class FoldSection extends RefCounted:
	var body: Control
	var config_key: String
	var expanded: bool

	func _init(section_body: Control, key: String) -> void:
		body = section_body
		config_key = key
		expanded = body.visible


var _pages: Dictionary[int, Control] = {}
var _scroll: ScrollContainer
var _buttons: Array[Button] = []
var _sections: Array[FoldSection] = []
var _current := -1
var _mode := -1


func _ready() -> void:
	for child in get_children():
		if child is Button:
			child.toggle_mode = true
			child.pressed.connect(_switch_tab.bind(_buttons.size()))
			_buttons.append(child)


func bind_pages(pages: Dictionary[int, Control], scroll: ScrollContainer) -> void:
	_pages = pages
	_scroll = scroll
	for page in _pages.values():
		for body in page.find_children("*", "VBoxContainer", true, false):
			if body.has_meta("fold_arrow"):
				var section := FoldSection.new(body, String(get_parent().get_path_to(body)))
				_sections.append(section)
				body.visibility_changed.connect(_on_fold.bind(section))
	restore(ConfigFile.new())


func _on_fold(section: FoldSection) -> void:
	var expanded := section.body.visible
	if section.expanded == expanded:
		return
	section.expanded = expanded
	folds_changed.emit()


func _set_section(section: FoldSection, opened: bool) -> void:
	section.expanded = opened
	section.body.visible = opened
	var arrow: CollapseArrow = section.body.get_meta("fold_arrow")
	arrow.set_expanded(opened)


func restore(config: ConfigFile) -> void:
	for section in _sections:
		var key := section.config_key
		var expanded := not key.begins_with("ElevationPage/") and not key.begins_with("AdvancedPage/")
		_set_section(section, bool(config.get_value("inspector_groups", key, expanded)))


func store(config: ConfigFile) -> void:
	for section in _sections:
		config.set_value("inspector_groups", section.config_key, section.expanded)


func _parent_tab(id: int) -> int:
	match id:
		RoadHUD.Tab.LANES, RoadHUD.Tab.ELEVATION, RoadHUD.Tab.ADVANCED:
			return RoadHUD.Tab.SURFACE
	return id


func current_tab() -> int:
	return _current


func _switch_tab(tab: int) -> void:
	if not _buttons[tab].visible:
		return
	tab_selected.emit(tab)
	for index in _buttons.size():
		_buttons[index].set_pressed_no_signal(index == tab)
	if _current == tab:
		return
	_current = tab
	for id in _pages:
		_pages[id].visible = _parent_tab(id) == tab
	_scroll.scroll_vertical = 0


# World picks and radial actions can also request a section within the road tab.
func show_tab(tab_id: int) -> void:
	if not _pages.has(tab_id):
		return
	var tab := _parent_tab(tab_id)
	if not _buttons[tab].visible:
		return
	_switch_tab(tab)
	var page := _pages[tab_id]
	var changed := false
	for section in _sections:
		if page.is_ancestor_of(section.body) and not section.body.visible:
			_set_section(section, true)
			changed = true
	if changed:
		folds_changed.emit()
	if tab_id != tab:
		await get_tree().process_frame
		if is_inside_tree() and page.is_visible_in_tree():
			_scroll.ensure_control_visible(page)


func apply_visible_tabs(wanted: PackedInt32Array, mode: int) -> void:
	if _mode == mode:
		return
	_mode = mode
	for index in _buttons.size():
		_buttons[index].visible = wanted.has(index)
	if not wanted.has(_current):
		_switch_tab(wanted[0])
	else:
		_scroll.scroll_vertical = 0
