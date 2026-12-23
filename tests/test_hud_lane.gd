extends Node

const MixedRoadFields := preload("res://scripts/game/app/model/mixed_road_fields.gd")

# Exercise real GUI dispatch with a detached presentation model, without the road scene or a save file.
var _failures := 0
var _widths: Array[float] = []
var _previews: Array[float] = []
var _orders: Array[Vector2i] = []
var _saved: Array[String] = []


func _ready() -> void:
	var page := preload("res://scenes/hud/pages/lane_page.tscn").instantiate() as HudLanePage
	add_child(page)
	page.size = Vector2(450, 600)
	page.attach(self)
	HudLaneBus.lane_width_changed.connect(func(_index: int, width: float) -> void: _widths.append(width))
	HudLaneBus.preview_requested.connect(func(_field: StringName, _index: int, value: float) -> void: _previews.append(value))
	HudLaneBus.lane_order_requested.connect(func(source: int, target: int) -> void: _orders.append(Vector2i(source, target)))
	var source := LaneGroup.make_default()
	HudSurfaceBus.values_changed.emit(14.0, 3.0, 3.0)
	HudLaneBus.lanes_changed.emit(source, 0)
	await get_tree().process_frame
	await get_tree().process_frame
	_test_section(page)
	_test_number(page._lane_width)
	_test_fine_adjust(page._lane_width)
	_check(is_equal_approx(source.lanes[1].width, 3.5), "editing a field must not mutate the supplied lanes")
	_test_mixed_lane(page, source)
	_test_preset(source)
	await _test_slider_scroll()
	print("HUD lane: ALL PASS" if _failures == 0 else "HUD lane: %d FAILURES" % _failures)
	get_tree().quit(0 if _failures == 0 else 1)


func _test_section(page: HudLanePage) -> void:
	var section := page._section
	var grip := section.global_position + section._cells[1].end - Vector2(0, 20)
	_left(grip, true)
	_move(grip + Vector2(6, 0))
	_move(grip + Vector2(12, 0))
	_check(not _previews.is_empty() and _widths.is_empty(), "boundary drag only previews")
	_left(grip + Vector2(12, 0), false)
	_check(_widths.size() == 1 and page._selected_lane == 1, "boundary release commits the chosen lane once")
	var target := section.global_position + section._cells[2].get_center()
	_left(section.global_position + section._cells[1].get_center(), true)
	_move(target)
	_left(target, false)
	_check(_orders.size() == 1 and _orders.front() == Vector2i(1, 2), "moving a lane requests one reorder")
	page._lane_kind.item_selected.emit(Lane.Kind.MEDIAN_RAIL)
	_check(_widths.size() == 1, "a type change must not request a second width edit")


func _test_number(field: DragNumber) -> void:
	var point := field.get_global_rect().get_center()
	_left(point, true)
	_move(point + Vector2(10, 0))
	var escape := InputEventKey.new()
	escape.pressed = true
	escape.keycode = KEY_ESCAPE
	get_viewport().push_input(escape, true)
	_left(point, false)
	_check(_widths.size() == 1 and field.text == "3.50", "escape discards the draft")
	_left(point, true)
	_move(point + Vector2(10, 0))
	_left(point + Vector2(15, 0), false)
	_check(_widths.size() == 2 and is_equal_approx(_widths.back(), 4.25), "a release can overtake the last motion")
	_left(point, true)
	_left(point, false)
	field.text = "3.17"
	field.release_focus()
	_check(_widths.size() == 3 and is_equal_approx(_widths.back(), 3.17), "typed metres retain precision")
	field.set_mixed(true)
	_check(field.text.is_empty() and not field.placeholder_text.is_empty(), "mixed values are not numbers")
	_left(point, true)
	_left(point, false)
	field.text = "3.17"
	field.release_focus()
	_check(_widths.size() == 4, "a mixed selection accepts an explicit value equal to the first road")


func _test_fine_adjust(field: DragNumber) -> void:
	var point := field.get_global_rect().get_center()
	field.set_value(3.50)
	_widths.clear()
	_left(point, true)
	_move(point + Vector2(5, 0))
	_move(point + Vector2(15, 0), true)
	_check(field.text == "3.77" and _widths.is_empty(), "Shift changes future drag steps only")
	_move(point + Vector2(20, 0))
	_left(point + Vector2(20, 0), false)
	_check(_widths.size() == 1 and field.text == "4.02", "returning to normal steps keeps the fine adjustment")
	_left(point, true)
	_left(point, false)
	_key(KEY_DOWN)
	_key(KEY_UP, true)
	_check(field.text == "3.78" and _widths.size() == 1, "arrow edits stay local")
	_key(KEY_ESCAPE)
	_check(field.text == "4.02" and _widths.size() == 1 and not field.has_focus(), "Escape drops keyboard changes")
	_left(point, true)
	_left(point, false)
	field.text = "3.18"
	_key(KEY_UP, true)
	_key(KEY_ENTER)
	_check(field.text == "3.19" and _widths.size() == 2 and not field.has_focus(), "Enter commits the adjusted draft once")
	field.snap_to_step = true
	field.set_value(3.5)
	_left(point, true)
	_left(point, false)
	_key(KEY_UP, true)
	_check(field.text == "3.75", "fixed-grid fields always respect their step")
	_key(KEY_ESCAPE)
	field.snap_to_step = false
	_left(point, true)
	_move(point + Vector2(150, 0))
	_move(point + Vector2(145, 0))
	_check(field.text == "4.75", "reversing after overshooting a bound responds immediately")
	_key(KEY_ESCAPE)
	_left(point, false)
	_left(point, true)
	_left(point, false)
	field.text = "-"
	_key(KEY_UP)
	_check(field.text == "-", "arrow adjustment preserves incomplete input")
	_key(KEY_ENTER)
	_check(field.text == "3.50" and _widths.size() == 2, "invalid input restores the committed value")


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed:
		_check(false, "editing key leaked to the scene: %s" % event.as_text())


func _test_slider_scroll() -> void:
	var scroll := ScrollContainer.new()
	scroll.size = Vector2(180, 100)
	add_child(scroll)
	var content := VBoxContainer.new()
	content.custom_minimum_size = Vector2(150, 400)
	scroll.add_child(content)
	var slider := HSlider.new()
	slider.value = 45.0
	content.add_child(slider)
	HudStyle.bind_slider_reset(slider, 50.0)
	await get_tree().process_frame
	await get_tree().process_frame
	var wheel := InputEventMouseButton.new()
	wheel.button_index = MOUSE_BUTTON_WHEEL_DOWN
	wheel.pressed = true
	wheel.position = slider.get_global_rect().get_center()
	wheel.global_position = wheel.position
	get_viewport().push_input(wheel, true)
	_check(slider.value == 45.0 and scroll.scroll_vertical > 0, "wheel over a slider scrolls the inspector without changing the value")


func _test_preset(source: LaneGroup) -> void:
	var presets := preload("res://scenes/hud/pages/presets_page.tscn").instantiate() as HudPresetsPage
	add_child(presets)
	presets.attach(self)
	HudLaneBus.preset_save_requested.connect(func(_index: int, title: String) -> void: _saved.append(title))
	var rows: Array[LanePreset] = []
	HudLaneBus.presets_changed.emit(rows, -1)
	HudLaneBus.lanes_changed.emit(source, 0)
	presets._preset_name.text = "  四车道  "
	presets._preset_save.confirmed.emit()
	_check(_saved.size() == 1 and _saved.front() == "四车道", "preset save sends a name to the application")


func _test_mixed_lane(page: HudLanePage, source: LaneGroup) -> void:
	HudLaneBus.lanes_changed.emit(source, 0)
	var mixed := MixedRoadFields.new()
	mixed.lane_widths = PackedByteArray([1])
	mixed.lane_kinds = PackedByteArray([1])
	HudSurfaceBus.mixed_fields_changed.emit(mixed)
	_check(page._lane_width.placeholder_text == "混合值", "mixed lane width received from the app")
	_check(page._lane_kind.text == "混合值", "mixed lane kind received from the app")
	page._on_lane_button_pressed(1)
	_check(page._lane_width.text == "3.50", "another lane keeps its shared width")
	_check(page._lane_kind.selected == source.lanes[1].kind, "another lane keeps its shared type")
	page._on_lane_button_pressed(0)
	HudSurfaceBus.mixed_fields_changed.emit(MixedRoadFields.new())
	_check(page._lane_width.text == "3.50" and page._lane_kind.item_count == Lane.KIND_COUNT,
		"returning to a single selection restores its width and type")


func _left(point: Vector2, pressed: bool) -> void:
	var event := InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = pressed
	event.button_mask = MOUSE_BUTTON_MASK_LEFT if pressed else 0
	event.position = point
	event.global_position = point
	get_viewport().push_input(event, true)


func _key(code: Key, shift := false) -> void:
	var event := InputEventKey.new()
	event.pressed = true
	event.keycode = code
	event.shift_pressed = shift
	get_viewport().push_input(event, true)


func _move(point: Vector2, shift := false) -> void:
	var event := InputEventMouseMotion.new()
	event.shift_pressed = shift
	event.button_mask = MOUSE_BUTTON_MASK_LEFT
	event.position = point
	event.global_position = point
	get_viewport().push_input(event, true)


func _check(condition: bool, message: String) -> void:
	if not condition:
		_failures += 1
		printerr("FAIL: %s" % message)
