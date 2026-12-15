class_name HudTabBar
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_tab_bar|extends=HBoxContainer|deps=none|callers=hud.gd,hud_inspector_card.tscn|risk=2
#@ai:tags=hud,inspector,tab,page,switch,filter,self.managed
# @AI:INVARIANT child index == tab id: the scene keeps the buttons in Tab order
# @AI:INVARIANT only this widget toggles page visibility, no block writes it
# @AI:WHY no enum: the shell passes page ids and the wanted list, the enum stays in RoadHUD

# @AI:VAR tab id -> page control, filled once by bind_pages
var _pages: Dictionary[int, Control] = {}

# @AI:VAR tab id -> toggle button, filled from the scene children
var _buttons: Dictionary[int, Button] = {}

# @AI:VAR current page id, -1 until the first switch
var _current := -1


# @AI:FN <=scene ; child index == tab id, no button is created here
func _ready() -> void:
	var index := 0
	for child in get_children():
		var button := child as Button
		if button == null:
			continue
		button.pressed.connect(show_tab.bind(index))
		_buttons[index] = button
		index += 1


# @AI:FN <=hud.gd:_bind_tabs ; adopt the pages that sit next to the tab row
func bind_pages(pages: Dictionary[int, Control]) -> void:
	_pages = pages


# @AI:FN <=tab press, hud.gd:show_tab ; swap the visible page, no echo
func show_tab(tab_id: int) -> void:
	if not _pages.has(tab_id):
		return
	_current = tab_id
	for id in _pages:
		_pages[id].visible = id == tab_id
	for id in _buttons:
		_buttons[id].set_pressed_no_signal(id == tab_id)


# @AI:FN <=hud.gd:set_selection_mode ; hide the tabs the selection type has no use for
func apply_visible_tabs(wanted: PackedInt32Array, fallback: int) -> void:
	for id in _buttons:
		_buttons[id].visible = wanted.has(id)
	if not wanted.has(_current):
		show_tab(fallback)
