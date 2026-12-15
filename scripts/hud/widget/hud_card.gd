class_name HudCard
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_card_controller|extends=Control|deps=hud_style.gd|callers=hud.gd|risk=2
#@ai:tags=hud,card,panel,drag,collapse,persist,refit,self.managed
# @AI:INVARIANT the card owns its chrome, drag, fold and height: the shell assigns id only
# @AI:INVARIANT the card never writes the layout file: store/restore are called by the shell
# @AI:WHY code node: the editor writes script overrides onto instanced scene roots, an inert
# Control child created by the shell is immune; without bind() every node stays a no-op

signal layout_dirty  # @AI:SIG emit=_toggle_collapsed,_on_card_input ; connect=hud.gd:_track_card

# @AI:VAR persistence key, also the ConfigFile section name
var id := ""

# @AI:VAR collapsed cards keep their header so the user can reopen them
var collapsed := false

# @AI:VAR chrome: the PanelContainer owns position and size, this node only drives it
var panel: PanelContainer
var header: HBoxContainer
var scroll: ScrollContainer
var content: VBoxContainer
var collapse_button: Button

# @AI:VAR header press session: a short click folds the card, a drag moves it
var _header_pressed := false
var _press_pos := Vector2.ZERO
var _moved := false

# @AI:VAR panel drag session: left press on the card background moves the whole card
var _drag_active := false

# @AI:VAR one deferred refit per frame, minimum_size_changed can fire many times
var _refit_queued := false


# @AI:BLOCK tags=card.bind,self.managed
# @AI:FN <=hud.gd:_track_card ; adopt one card chrome, the only entry point of this widget
func bind(target: PanelContainer, card_id: String) -> void:
	panel = target
	id = card_id
	header = panel.get_node("Body/Header") as HBoxContainer
	scroll = panel.get_node("Body/Scroll") as ScrollContainer
	content = panel.get_node("Body/Scroll/Content") as VBoxContainer
	collapse_button = panel.get_node("Body/Header/CollapseButton") as Button
	panel.custom_minimum_size.x = HudStyle.PANEL_WIDTH
	# @AI:WHY event driven: a per-frame min-size poll cost one full layout query every idle frame
	content.minimum_size_changed.connect(_queue_refit)
	header.gui_input.connect(_on_header_input)
	collapse_button.pressed.connect(_toggle_collapsed)
	panel.gui_input.connect(_on_card_input)
	_apply_collapsed(false)


# @AI:FN <=header click, collapse arrow ; fold + persist
func _toggle_collapsed() -> void:
	_apply_collapsed(not collapsed)
	layout_dirty.emit()


# @AI:FN <=_toggle_collapsed, restore ; arrow + body visibility
func _apply_collapsed(folded: bool) -> void:
	collapsed = folded
	scroll.visible = not folded
	if collapse_button != null:
		collapse_button.text = "▸" if folded else "▾"
	refit()


# @AI:FN <=hud.gd:reset_layout ; back to the default column slot, expanded
func reset_at(target: Vector2) -> void:
	panel.position = target
	_apply_collapsed(false)


# @AI:BLOCK tags=card.height,refit
# @AI:FN <=hud.gd:_refit_cards, content minimum_size_changed ; height = content, capped above the status bar
func refit() -> void:
	var view := get_viewport_rect().size
	var limit := maxf(view.y - HudStyle.STACK_OFFSET.y * 2.0 - HudStyle.HUD_TOP_INSET - HudStyle.STATUS_RESERVE, 160.0)
	var height := content.get_combined_minimum_size().y
	scroll.custom_minimum_size.y = 0.0 if collapsed else minf(height, limit)
	panel.size = panel.get_combined_minimum_size()
	_clamp()


# @AI:FN <=card content minimum_size_changed ; coalesce a burst into one deferred refit
func _queue_refit() -> void:
	if _refit_queued:
		return
	_refit_queued = true
	_refit_deferred.call_deferred()


# @AI:FN <=_queue_refit ; the deferred half of the coalesced refit
func _refit_deferred() -> void:
	_refit_queued = false
	refit()


# @AI:BLOCK tags=card.drag,interaction
# @AI:FN <=header gui_input ; a short press folds the card, a drag moves it
func _on_header_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			_header_pressed = true
			_press_pos = button.global_position
			_moved = false
			return
		if not _header_pressed:
			return
		var clicked := not _moved and button.global_position.distance_to(_press_pos) <= HudStyle.CARD_CLICK_SLOP
		_header_pressed = false
		if clicked:
			_toggle_collapsed()
		return
	if event is InputEventMouseMotion and _header_pressed:
		var motion := event as InputEventMouseMotion
		if (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			return
		if motion.global_position.distance_to(_press_pos) > HudStyle.CARD_CLICK_SLOP:
			_moved = true


# @AI:FN <=panel gui_input ; relative motion moves the card, release saves layout
# @AI:HAZARD PASS children forward their press: a stale drag made the card follow the mouse
func _on_card_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			var hovered := get_viewport().gui_get_hovered_control()
			if hovered != null and hovered != panel and panel.is_ancestor_of(hovered) and _is_interactive(hovered):
				return
			_release_focus()
			_drag_active = true
		else:
			var dragged := _drag_active
			_drag_active = false
			_header_pressed = false
			if dragged:
				layout_dirty.emit()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion and _drag_active:
		var motion := event as InputEventMouseMotion
		if (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			_drag_active = false
			return
		if _header_pressed and motion.global_position.distance_to(_press_pos) > HudStyle.CARD_CLICK_SLOP:
			_moved = true
		panel.position += motion.relative
		_clamp()
		get_viewport().set_input_as_handled()


# @AI:FN <=_on_card_input ; widgets keep their clicks, every other area drags the card
func _is_interactive(control: Control) -> bool:
	return control is BaseButton or control is Range or control is LineEdit or control is TextEdit


# @AI:FN <=_on_card_input ; keep a grab strip on screen after a drag
func _clamp() -> void:
	var view := get_viewport_rect().size
	var min_pos := HudStyle.DRAG_KEEP_VISIBLE - Vector2(HudStyle.PANEL_WIDTH, panel.size.y)
	var max_pos := view - HudStyle.DRAG_KEEP_VISIBLE
	panel.position = panel.position.clamp(min_pos, max_pos)


# @AI:FN <=_on_card_input ; leave text edit mode when the card background is pressed
func _release_focus() -> void:
	var focused := get_viewport().gui_get_focus_owner()
	if focused is LineEdit:
		focused.release_focus()


# @AI:BLOCK tags=card.persist
# @AI:FN <=hud.gd:_save_layout ; write one card section of the layout file
func store(config: ConfigFile) -> void:
	config.set_value(id, "x", panel.position.x)
	config.set_value(id, "y", panel.position.y)
	config.set_value(id, "collapsed", collapsed)


# @AI:FN <=hud.gd:_load_layout ; restore position and fold state
func restore(config: ConfigFile) -> void:
	if not config.has_section(id):
		return
	panel.position = Vector2(
		float(config.get_value(id, "x", panel.position.x)),
		float(config.get_value(id, "y", panel.position.y)))
	_apply_collapsed(bool(config.get_value(id, "collapsed", false)))
	_clamp()
