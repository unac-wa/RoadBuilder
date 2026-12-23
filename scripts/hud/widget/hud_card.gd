class_name HudCard
extends Control

# A panel can be unavailable (no selection), folded by its owner, or temporarily
# hidden by the HUD stack. Only the fold and dock preferences go to disk.
signal layout_dirty

enum Dock { FLOATING, LEFT, RIGHT, TOP, BOTTOM }

const EDGE := 12.0
const SNAP := 32.0
const SIDE_TOP := 86.0
const DOCK_GAP := 12.0
# @AI:WHY bottom inset clears the 36px footer and the 66px action bar above it
const BOTTOM_INSET := 140.0
const BOTTOM_CENTER_MIN := 320.0
const STRIP_SCENE := preload("res://scenes/hud/hud_dock_strip.tscn")
const RESTORE_BUTTON_SCENE := preload("res://scenes/hud/hud_card_restore_button.tscn")
const RESIZE_OVERLAY_SCENE := preload("res://scenes/hud/hud_card_resize_overlay.tscn")

var id := ""
var panel: PanelContainer
var scroll: ScrollContainer
var content: Control
var collapsed := false
var dock := Dock.FLOATING
var _home := Dock.LEFT
var _available := true
var _restore: Button
var _preferred := Vector2.ZERO
var _floating := Vector2.ZERO
var _gesture_origin := Vector2.ZERO
var _start_rect := Rect2()
var _pressed := false
var _moved := false
var _refit_queued := false


# Top and bottom strips share a scroll viewport. The actual
# controls remain live as the user resizes or detaches the panel.
static func wrap_strip(stack: Control, strip: Control, title: String) -> PanelContainer:
	var wrapper := STRIP_SCENE.instantiate() as PanelContainer
	wrapper.name = strip.name + "Dock"
	var header: HBoxContainer = wrapper.get_node("Body/Header")
	var caption := Label.new()
	caption.text = title
	caption.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(caption)
	header.move_child(caption, 0)
	stack.add_child(wrapper)
	strip.reparent(wrapper.get_node("Body/Scroll"), false)
	strip.name = "Content"
	strip.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return wrapper


func bind(target: PanelContainer, card_id: String) -> void:
	panel = target
	id = card_id
	scroll = panel.get_node("Body/Scroll")
	content = scroll.get_node("Content")
	var header: HBoxContainer = panel.get_node("Body/Header")
	var collapse: Button = header.get_node("CollapseButton")
	var label := ""
	match id:
		HudStyle.CARD_MAIN:
			_home = Dock.LEFT
			label = "工具"
		HudStyle.CARD_ROAD:
			_home = Dock.RIGHT
			label = "属性"
		HudStyle.CARD_TOP:
			_home = Dock.TOP
			label = "顶栏"
		HudStyle.CARD_BUILD:
			_home = Dock.BOTTOM
			label = "建造"
	dock = _home
	# @AI:WHY custom skin: the new inspector scene ships its own rounded panel stylebox
	if not panel.has_meta(&"custom_skin"):
		var skin := HudStyle.card_style()
		if _is_strip():
			skin.set_content_margin_all(8)
		panel.add_theme_stylebox_override(&"panel", skin)
	panel.custom_minimum_size = Vector2.ZERO
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	content.minimum_size_changed.connect(_queue_refit)
	header.mouse_filter = Control.MOUSE_FILTER_STOP
	header.mouse_default_cursor_shape = Control.CURSOR_MOVE
	header.tooltip_text = "拖动浮动面板，靠近边缘停靠"
	header.gui_input.connect(_on_drag.bind(false))
	collapse.toggle_mode = false
	collapse.focus_mode = Control.FOCUS_NONE
	# @AI:WHY icon guard: the new inspector close button draws its own × icon
	if collapse.icon == null:
		collapse.text = "−"
	collapse.tooltip_text = "收起" + label
	collapse.pressed.connect(_toggle_collapsed)

	_restore = RESTORE_BUTTON_SCENE.instantiate() as Button
	_restore.name = "Restore_" + id
	_restore.text = label
	_restore.tooltip_text = "展开" + label
	_restore.pressed.connect(expand)
	panel.get_parent().add_child(_restore)
	_restore.reset_size()

	var overlay := RESIZE_OVERLAY_SCENE.instantiate() as Control
	panel.add_child(overlay)
	var grip: Control = overlay.get_node("ResizeGrip")
	grip.gui_input.connect(_on_drag.bind(true))
	set_available(true)


func _is_strip() -> bool:
	return _home == Dock.TOP or _home == Dock.BOTTOM


func set_available(on: bool) -> void:
	var show_panel := on and not collapsed
	var visibility_changed := panel.visible != show_panel
	if not show_panel and panel.visible:
		_release_panel_focus()
	_available = on
	panel.visible = show_panel
	_restore.visible = on and collapsed
	if on:
		refit()
	if visibility_changed:
		_queue_dock_neighbors()


func _release_panel_focus() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus != null and panel.is_ancestor_of(focus):
		focus.release_focus()


func expand() -> void:
	if collapsed:
		_toggle_collapsed()


func _toggle_collapsed() -> void:
	collapsed = not collapsed
	set_available(_available)
	layout_dirty.emit()


func reset_layout() -> void:
	_preferred = Vector2.ZERO
	dock = _home
	collapsed = false
	set_available(_available)


func _queue_refit() -> void:
	if _refit_queued:
		return
	_refit_queued = true
	_refit_deferred.call_deferred()


func _refit_deferred() -> void:
	_refit_queued = false
	refit()


func refit() -> void:
	if not _available:
		return
	var view := get_viewport_rect().size
	if collapsed:
		_restore.reset_size()
		_restore.position = _docked_position(_home, _restore.size, view)
		return
	var extent := content.get_combined_minimum_size()
	var limit := view - Vector2(EDGE * 2, EDGE * 2)
	var bottom_span := Vector2(EDGE, view.x - EDGE)
	var minimum := Vector2(156, 126)
	# @AI:WHY custom chrome: the inspector card has a fixed 85 header + 65 tabs + 80 footer above and below the scroll
	var chrome_y := 240.0 if panel.has_meta(&"custom_skin") else 68.0
	var natural := extent + Vector2(42, chrome_y)
	if _is_strip():
		minimum = Vector2(428, 54)
		natural = extent + Vector2(108, 18)
	if _home == Dock.TOP:
		natural.x = limit.x
	elif _home == Dock.BOTTOM:
		natural.x = maxf(natural.x, minf(view.x * 0.66, 1100.0))
	elif _home == Dock.RIGHT:
		minimum.x = HudStyle.PANEL_WIDTH
		natural.x = maxf(natural.x, 490.0)
	if dock == Dock.LEFT or dock == Dock.RIGHT:
		limit.y = view.y - SIDE_TOP - EDGE
		# In a narrow window the build bar uses a full-width row below the side panels.
		for neighbor in _dock_neighbors():
			if neighbor.dock == Dock.BOTTOM and neighbor.panel.visible:
				var gap := neighbor._bottom_center_span(view)
				if gap.y - gap.x < BOTTOM_CENTER_MIN and neighbor.panel.position.y > SIDE_TOP:
					limit.y = minf(limit.y, neighbor.panel.position.y - SIDE_TOP - DOCK_GAP)
	elif dock == Dock.BOTTOM:
		var center := _bottom_center_span(view)
		if center.y - center.x >= BOTTOM_CENTER_MIN:
			bottom_span = center
		else:
			natural.x = limit.x
		limit.x = bottom_span.y - bottom_span.x
	var target := natural if _preferred == Vector2.ZERO else _preferred
	target = target.max(minimum).min(limit)
	if target.x < natural.x - 4.0:
		target.y = minf(maxf(target.y, minimum.y + 16.0), limit.y)
	var previous := panel.get_rect()
	panel.size = target
	panel.position = _docked_position(dock, panel.size, view)
	if dock == Dock.BOTTOM:
		panel.position.x = (bottom_span.x + bottom_span.y - panel.size.x) * 0.5
	if previous != panel.get_rect():
		_queue_dock_neighbors()


func _dock_neighbors() -> Array[HudCard]:
	var result: Array[HudCard] = []
	for child in get_parent().get_children():
		if child is HudCard and child != self and child.panel != null:
			result.append(child)
	return result


func _queue_dock_neighbors() -> void:
	for neighbor in _dock_neighbors():
		if (_is_strip() and neighbor.dock in [Dock.LEFT, Dock.RIGHT]) or neighbor.dock == Dock.BOTTOM:
			neighbor._queue_refit()


func _bottom_center_span(view: Vector2) -> Vector2:
	var span := Vector2(EDGE, view.x - EDGE)
	for neighbor in _dock_neighbors():
		if not neighbor.panel.visible:
			continue
		match neighbor.dock:
			Dock.LEFT:
				span.x = maxf(span.x, EDGE + neighbor.panel.size.x + DOCK_GAP)
			Dock.RIGHT:
				span.y = minf(span.y, view.x - EDGE - neighbor.panel.size.x - DOCK_GAP)
	return span


func _docked_position(side: Dock, extent: Vector2, view: Vector2) -> Vector2:
	var remaining := view - extent
	match side:
		Dock.LEFT:
			return Vector2(EDGE, SIDE_TOP)
		Dock.RIGHT:
			return Vector2(remaining.x - EDGE, SIDE_TOP)
		Dock.TOP:
			return Vector2(remaining.x * 0.5, EDGE)
		Dock.BOTTOM:
			return Vector2(remaining.x * 0.5, remaining.y - BOTTOM_INSET)
	return _floating.clamp(Vector2.ZERO, remaining.max(Vector2.ZERO))


func _on_drag(event: InputEvent, resizing: bool) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_pressed = true
			_moved = false
			_gesture_origin = event.global_position
			_start_rect = panel.get_rect()
			panel.move_to_front()
		elif _pressed:
			_pressed = false
			if _moved:
				if not resizing:
					dock = _nearest_dock()
				refit()
				layout_dirty.emit()
			elif not resizing:
				_toggle_collapsed()
		return
	if not _pressed or not event is InputEventMouseMotion:
		return
	if not event.button_mask & MOUSE_BUTTON_MASK_LEFT:
		_pressed = false
		return
	var delta: Vector2 = event.global_position - _gesture_origin
	if not _moved and delta.length() < HudStyle.CARD_CLICK_SLOP:
		return
	_moved = true
	if resizing:
		_preferred = (_start_rect.size + delta).max(Vector2.ONE)
	else:
		dock = Dock.FLOATING
		_floating = _start_rect.position + delta
	refit()


func _nearest_dock() -> Dock:
	var gap := get_viewport_rect().size - panel.get_rect().end
	if _is_strip():
		if panel.position.y <= SNAP:
			return Dock.TOP
		if gap.y <= SNAP:
			return Dock.BOTTOM
	else:
		if panel.position.x <= SNAP:
			return Dock.LEFT
		if gap.x <= SNAP:
			return Dock.RIGHT
	return Dock.FLOATING


func store(config: ConfigFile) -> void:
	config.set_value(id, "x", panel.position.x)
	config.set_value(id, "y", panel.position.y)
	config.set_value(id, "size", _preferred)
	config.set_value(id, "dock", dock)
	config.set_value(id, "collapsed", collapsed)


func restore(config: ConfigFile) -> void:
	if not config.has_section(id):
		return
	_floating = Vector2(float(config.get_value(id, "x", EDGE)), float(config.get_value(id, "y", SIDE_TOP)))
	_preferred = config.get_value(id, "size", Vector2.ZERO)
	# Legacy layouts only store x/y and folded state.
	dock = clampi(int(config.get_value(id, "dock", Dock.FLOATING)), Dock.FLOATING, Dock.BOTTOM) as Dock
	collapsed = bool(config.get_value(id, "collapsed", false))
	set_available(_available)
