extends Node

var _viewport := SubViewport.new()
var _failures := 0


func _ready() -> void:
	_viewport.size = Vector2i(1280, 720)
	add_child(_viewport)
	var layer := Control.new()
	layer.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.theme = UITheme.build()
	_viewport.add_child(layer)
	layer.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	var card := _make_card(layer, HudStyle.CARD_ROAD)
	await get_tree().process_frame
	await get_tree().process_frame
	await _test_dock_and_resize(card)
	await _test_collapse_and_restore(card)
	await _test_bottom_layout(layer, card)
	print("HUD card: ALL PASS" if _failures == 0 else "HUD card: %d FAILURES" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)


func _make_card(layer: Control, card_id: String) -> HudCard:
	var body := Label.new()
	body.text = "道路属性"
	layer.add_child(body)
	var panel := HudCard.wrap_strip(layer, body, "属性")
	var card := HudCard.new()
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	layer.add_child(card)
	card.bind(panel, card_id)
	return card


func _test_dock_and_resize(card: HudCard) -> void:
	_check(card.dock == HudCard.Dock.RIGHT and card.panel.visible, "inspector opens docked")
	var header := card.panel.get_node("Body/Header") as Control
	var header_point := header.get_global_rect().position + Vector2(10, header.size.y / 2)
	_drag(header_point, header_point + Vector2(-200, 90))
	await get_tree().process_frame
	_check(card.dock == HudCard.Dock.FLOATING, "dragging the header detaches the inspector")

	var grip := card.panel.get_node("ResizeOverlay/ResizeGrip") as Control
	var before := card.panel.size
	var resize_point := grip.get_global_rect().get_center()
	_drag(resize_point, resize_point + Vector2(70, 45))
	await get_tree().process_frame
	_check(card.panel.size.x > before.x and card.panel.size.y > before.y, "corner grip resizes the inspector")
	var config := ConfigFile.new()
	card.store(config)
	var preferred_size := card.panel.size
	card.reset_layout()
	card.restore(config)
	_check(card.dock == HudCard.Dock.FLOATING and card.panel.size.is_equal_approx(preferred_size),
		"layout restores the floating inspector size")

	header_point = header.get_global_rect().position + Vector2(10, header.size.y / 2)
	_drag(header_point, header_point + Vector2(-card.panel.position.x + 10.0, 0.0))
	await get_tree().process_frame
	_check(card.dock == HudCard.Dock.LEFT, "inspector snaps to a nearby eligible edge")


func _test_collapse_and_restore(card: HudCard) -> void:
	var collapse := card.panel.get_node("Body/Header/CollapseButton") as Button
	_click(collapse.get_global_rect().get_center())
	await get_tree().process_frame
	_check(card.collapsed and not card.panel.visible and card._restore.visible, "collapse exposes an edge button")
	card.set_available(false)
	_check(not card._restore.visible and not card.panel.visible, "the inactive inspector consumes no space")
	card.set_available(true)
	_check(card._restore.visible and not card.panel.visible, "selecting again preserves the collapsed preference")
	var config := ConfigFile.new()
	card.store(config)
	card.reset_layout()
	card.restore(config)
	await get_tree().process_frame
	_check(card.collapsed and card._restore.visible, "layout restores the collapsed preference")
	_click(card._restore.get_global_rect().get_center())
	_check(not card.collapsed and card.panel.visible and not card._restore.visible, "the edge button opens the panel")


func _test_bottom_layout(layer: Control, inspector: HudCard) -> void:
	inspector.reset_layout()
	inspector.content.custom_minimum_size.y = 600.0
	var tools := _make_card(layer, HudStyle.CARD_MAIN)
	var build := _make_card(layer, HudStyle.CARD_BUILD)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(build.panel.position.x >= tools.panel.get_rect().end.x
		and build.panel.get_rect().end.x <= inspector.panel.position.x, "build bar avoids both side panels")

	_viewport.size = Vector2i(760, 385)
	tools.refit()
	inspector.refit()
	build.refit()
	await get_tree().process_frame
	await get_tree().process_frame
	_check(build.panel.size.x > 650, "a narrow window uses a full-width row for build controls")
	_check(tools.panel.get_rect().end.y <= build.panel.position.y
		and inspector.panel.get_rect().end.y <= build.panel.position.y, "side panels stop above the build row")

	var constrained_height := inspector.panel.size.y
	build.set_available(false)
	await get_tree().process_frame
	await get_tree().process_frame
	_check(inspector.panel.visible and inspector.panel.size.y > constrained_height,
		"disabling the build panel returns the space to the inspector")


func _drag(start: Vector2, end: Vector2) -> void:
	_button(start, true)
	var motion := InputEventMouseMotion.new()
	motion.position = end
	motion.global_position = end
	motion.button_mask = MOUSE_BUTTON_MASK_LEFT
	_viewport.push_input(motion, true)
	_button(end, false)


func _click(point: Vector2) -> void:
	_button(point, true)
	_button(point, false)


func _button(point: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.position = point
	event.global_position = point
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	_viewport.push_input(event, true)


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		printerr("FAIL: %s" % message)
