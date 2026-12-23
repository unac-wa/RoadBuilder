class_name RoadHUD
extends CanvasLayer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_shell|extends=CanvasLayer|deps=bus/*.gd,hud_style.gd,block_base.gd,hud_card.gd,hud_tab_bar.gd,hide_button.gd,ui_theme.gd,hud.tscn,chrome/hud_chrome.tscn,inspector/hud_inspector_card.tscn,inspector/inspector_card.gd,inspector/lane_panel.gd,inspector/markings_panel.gd,inspector/props_panel.gd,inspector/presets_panel.gd,inspector/elevation_panel.gd,hud_build_bar.tscn,signal_map_editor.tscn,radial_menu.gd,save_confirm_button.gd,junction_markings.gd,junction_page.gd,signal_page.gd,marking_popup.gd,perf_readout.gd|callers=main.gd,main_ui.gd,main_base.gd,main_input.gd|next=none|risk=3
#@ai:tags=hud,shell,assembly,bus,card,tab,layout,ui.scale,hide,window,status,chrome,radial,wheel,facade,build.bar,lazy.slot,typed.page,inspector
# @AI:INVARIANT shell owns the eight region buses: blocks never reference each other
# @AI:INVARIANT every public set_* turns into one bus emission, no widget is touched here
# @AI:INVARIANT cards and tabs manage their own widgets; this file assembles, scales and persists
# @AI:CHAIN blocks: main_card_block -> surface_page -> lane_page -> marking_page -> junction_markings -> junction_page -> signal_page -> presets_page -> props_page -> marking_popup -> status_panel -> perf_readout

# @AI:VAR display presets: canvas_items stretch rescales every preset uniformly
const WINDOW_PRESETS: Array[Vector2i] = [Vector2i(1920, 1080), Vector2i(2560, 1440), Vector2i(3840, 2160)]
const WINDOW_FULLSCREEN_INDEX := 3
const WINDOW_MATCH_TOLERANCE := 8

# @AI:VAR build bar scene: loaded on the first build tool press, presets stay in this shell
const BUILD_BAR_SCENE := "res://scenes/hud/hud_build_bar.tscn"

# @AI:VAR inspector scene: loaded on the first selection, hud.tscn only keeps a placeholder slot
const INSPECTOR_CARD_SCENE := "res://scenes/hud/inspector/hud_inspector_card.tscn"

# @AI:VAR signal map editor scene: instantiated on the first junction map request
const SIGNAL_MAP_EDITOR_SCENE := preload("res://scenes/hud/signal_map_editor.tscn")

signal wait_controls_changed(node: int, edge: int, slot: int, controls: PackedVector2Array)
signal junction_setback_changed(node: int, edge: int, slot: int, value: float)
signal junction_editor_toggled(open: bool)

# @AI:VAR signal map overlay: editor, floating entry button and selection box
var _junction_editor: HudSignalMapEditor
var _junction_button: Button
var _selection_box: ColorRect

# @AI:VAR shared tool ids; main.gd compares against RoadHUD.Tool
enum Tool {
	BUILD,
	SELECT,
	DELETE,
	SPLIT,
	# @AI:VAR node merge: two node picks become one junction panel, id 4 keeps old saves valid
	NODE_MERGE,
	LINE,
	MERGE,
	# @AI:VAR appended last so stored tool ids stay valid
	EYEDROPPER,
	BUILDING,
}

# @AI:VAR card visibility modes; main.gd passes RoadHUD.SelectionMode
enum SelectionMode {
	NONE,
	ROAD,
	JUNCTION,
}

# @AI:VAR add lane / median insertion spot relative to the selected lane
enum InsertPos {
	HEAD,
	ABOVE,
	BELOW,
	TAIL,
}

# @AI:VAR inspector tabs: road 路面/标线/摆件/预设, junction 交口/红绿灯/标线/摆件
enum Tab {
	SURFACE,
	MARKINGS,
	PROPS,
	PRESETS,
	JUNCTION,
	SIGNAL,
	LANES,
	ELEVATION,
	ADVANCED,
}


# @AI:VAR scene shell: root, stack, hide toggle and the radial wheel come from hud.tscn
var radial_menu: HudRadialMenu
var _root: Control
var _stack: Control
var _hide_button: HudHideButton

# @AI:VAR cards: the scene chrome manages drag, fold and height on its own
var _prop_card: HudCard
var _cards: Array[HudCard] = []

# @AI:VAR chrome: fixed shell panels replacing the old tool card and status pill
var _chrome: HudChrome
var building_panel: Control

# @AI:VAR tabs: the row widget owns buttons and pages, the shell only binds them
var _tab_bar: HudInspectorTabs

# @AI:VAR blocks: attached in dependency order, floating ones also get layout calls
var _blocks: Array[HudBlock] = []

# @AI:VAR inspector pages: resolved and attached only when the card is first created
var _inspector_blocks: Array[HudBlock] = []
var _sidewalk_mode := false
var _building_sidewalk := false
var _inspector_card: HudInspectorCard
var _surface_page: HudSurfacePanel
var _markings_page: HudMarkingsPanel
var _junction_markings: HudJunctionMarkings
var _junction_page: HudJunctionPage
var _signal_page: HudSignalPage
var _presets_page: HudPresetsPanel
var _props_page: HudFacilityPanel
var _elevation_page: HudElevationPanel
var _marking_popup: HudMarkingPopup
var _status_block: HudFooterBar
var _perf_block: HudPerfReadout

# @AI:VAR build bar: docked under HUDStack, instanced on the first build tool press
var _build_bar: HudBuildBar
var _build_card: HudCard

# @AI:VAR preset rows: owned by the shell so id lookups work before the bar exists
var _build_presets: Array[RoadPreset] = []

# @AI:VAR bar intent cache: the bus pushes land before the bar exists, replayed once it is built
var _bar_mode := 0
var _bar_constraint: BuildConstraint = null
var _bar_preserve := true

# @AI:VAR boot pushes: the inspector is lazy, the default surface values arrive before its pages
var _pending_values: Array[float] = []
var _pending_stop_solid := -1.0

# @AI:VAR selection: last mirrored mode, footer routing reads it for shared tabs
var _selection_mode := SelectionMode.NONE

# @AI:VAR responsive shell: canvas content scale, user zoom, hidden state
var _ui_scale_percent := HudStyle.UI_SCALE_PERCENT_DEFAULT
var _hud_canvas_scale := 1.0
var _hud_hidden := false
var _status_visible := true


# @AI:BLOCK tags=ready,assembly
# @AI:FN =>main.gd:_ready via the hud.tscn instance ; adopts cards, attaches blocks, loads layout
func _ready() -> void:
	_bind_scene()
	# @AI:WHY root ignores mouse so 3D tools still receive orbit/wheel outside the panel
	_root.theme = UITheme.build()
	if _chrome == null:
		push_error("HUD: HudChrome panel missing")
		return
	building_panel = preload("res://scripts/hud/panel/building_panel.gd").new()
	_chrome.add_child(building_panel)
	# @AI:WHY lazy inspector: the inspector scene is heavy and hidden until the first selection
	_collect_blocks()
	_attach_blocks()
	# @AI:VAR shell intent: layout reset and status visibility are pure view actions
	HudSessionBus.layout_reset_requested.connect(reset_layout)
	HudSessionBus.status_visible_changed.connect(_on_status_visible)
	HudSessionBus.tool_state_changed.connect(_on_build_tool_changed)
	# @AI:VAR hide toggle: always visible above the cards, collapses to a left edge strip
	_hide_button.pressed.connect(_toggle_hud_hidden)
	# @AI:VAR radial wheel: last child of root so it paints above every card
	_root.move_child(radial_menu, -1)

	_load_layout()
	_refit_cards()
	_layout_floats()
	get_window().size_changed.connect(_on_window_resized)
	_update_hud_scale()


# @AI:BLOCK tags=scene.bind
# @AI:FN <=_ready ; take the shell widgets from hud.tscn, nothing is created here
func _bind_scene() -> void:
	_root = %HUDRoot as Control
	_stack = %HUDStack as Control
	radial_menu = %RadialMenu as HudRadialMenu
	_chrome = %HudChrome as HudChrome
	_status_block = _chrome.footer if _chrome != null else null
	_marking_popup = %MarkingPopup as HudMarkingPopup
	_junction_button = %JunctionMapButton as Button
	_selection_box = %SelectionBox as ColorRect
	_selection_box.draw.connect(_draw_selection_border)


# @AI:FN <=_ready ; resolve the always-on blocks, the inspector pages wait for their card
func _collect_blocks() -> void:
	_perf_block = _chrome.perf_readout
	_hide_button = _chrome.hide_button
	_blocks = [_chrome, _marking_popup, _status_block, _perf_block]


# @AI:FN <=_ensure_inspector ; resolve the inspector pages once the card scene exists
func _collect_inspector_blocks() -> void:
	var inspector_box := _prop_card.content
	_inspector_card = _prop_card.panel as HudInspectorCard
	_surface_page = inspector_box.get_node("SurfacePage") as HudSurfacePanel
	_markings_page = inspector_box.get_node("MarkingsPage/RoadMarkings") as HudMarkingsPanel
	_junction_markings = inspector_box.get_node("MarkingsPage/JunctionMarkings") as HudJunctionMarkings
	_presets_page = inspector_box.get_node("PresetsPage") as HudPresetsPanel
	_props_page = inspector_box.get_node("PropsPage") as HudFacilityPanel
	_elevation_page = inspector_box.get_node("ElevationPage") as HudElevationPanel
	_junction_page = inspector_box.get_node("JunctionPage") as HudJunctionPage
	_signal_page = inspector_box.get_node("SignalPage") as HudSignalPage
	_inspector_blocks = [
		_surface_page, _markings_page, _junction_markings,
		_junction_page, _signal_page, _presets_page, _props_page, _elevation_page,
	]


# @AI:FN <=_collect_blocks ; hand the shell services to every block in dependency order
func _attach_blocks() -> void:
	_attach_list(_blocks)
	# @AI:WHY push once: the main card attached after the preset load, it missed the first emit
	HudBuildBus.road_presets_changed.emit(_build_presets)


# @AI:FN <=_attach_blocks, _ensure_inspector ; attach one block list, order inside the list matters
func _attach_list(blocks: Array[HudBlock]) -> void:
	for block in blocks:
		if block != null:
			block.attach(self)


# @AI:BLOCK tags=tab,inspector
# @AI:FN <=_ensure_inspector ; hand the page set to the scene tab row widget
func _bind_tabs() -> void:
	var box := _prop_card.content
	_tab_bar = _prop_card.panel.get_node("Body/TabsWrap/TabRow") as HudInspectorTabs
	if _tab_bar == null:
		return
	var pages: Dictionary[int, Control] = {
		Tab.SURFACE: box.get_node("SurfacePage") as Control,
		Tab.MARKINGS: box.get_node("MarkingsPage") as Control,
		Tab.PROPS: box.get_node("PropsPage") as Control,
		Tab.PRESETS: box.get_node("PresetsPage") as Control,
		Tab.JUNCTION: box.get_node("JunctionPage") as Control,
		Tab.SIGNAL: box.get_node("SignalPage") as Control,
		Tab.ELEVATION: box.get_node("ElevationPage") as Control,
	}
	_tab_bar.bind_pages(pages, _prop_card.scroll)
	_tab_bar.view_changed.connect(func(_view: int) -> void: _save_layout())
	_tab_bar.tab_selected.connect(func(tab: int) -> void: HudSessionBus.inspector_tab_selected.emit(tab))
	if _inspector_card != null:
		_inspector_card.footer_pressed.connect(_on_inspector_footer_pressed)


# @AI:FN <=blocks ; open one inspector tab without echoing a button press
func open_section(tab: int) -> void:
	if _prop_card != null:
		_prop_card.expand()
		show_tab(tab)


func open_lane_kind() -> void:
	open_section(Tab.LANES)
	await get_tree().process_frame
	if _surface_page != null and _surface_page.is_visible_in_tree():
		_surface_page.open_kind_menu()


func show_tab(tab_id: int) -> void:
	if _tab_bar != null:
		_tab_bar.show_tab(tab_id)


func is_markings_open() -> bool:
	return _prop_card != null and _prop_card.panel.is_visible_in_tree() \
		and _tab_bar != null and _tab_bar.current_tab() == Tab.MARKINGS


# @AI:FN <=hud_chrome.gd:_on_elevation_requested ; inspector counts as open only while its panel is visible
func is_inspector_open() -> bool:
	return _prop_card != null and _prop_card.panel.is_visible_in_tree()


# @AI:BLOCK tags=card,track
# @AI:FN <=_ready, _ensure_inspector ; one card chrome joins the layout set, the driver lives in code
func _track_card(panel: PanelContainer, id: String) -> HudCard:
	if panel == null:
		return null
	var card := HudCard.new()
	card.name = "Card_%s" % id
	# @AI:WHY ignore: the driver is pure logic, it must never eat clicks or paint over the card
	card.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.add_child(card)
	card.bind(panel, id)
	card.layout_dirty.connect(_save_layout)
	_cards.append(card)
	return card


# @AI:FN <=_refit_cards, _update_hud_scale ; visible canvas area in HUD design units
func hud_view_size() -> Vector2:
	return Vector2(get_window().size) / maxf(_hud_canvas_scale, 0.01)


# @AI:BLOCK tags=layout,persist,reset
# @AI:FN <=_ready end, reset button ; restore saved drag positions + folded states
func _load_layout() -> void:
	var config := ConfigFile.new()
	if config.load(HudStyle.LAYOUT_PATH) != OK:
		return
	for card in _cards:
		card.restore(config)
	_apply_ui_scale_percent(float(config.get_value(HudStyle.LAYOUT_DISPLAY_SECTION, "ui_scale", HudStyle.UI_SCALE_PERCENT_DEFAULT)))
	set_status_visible(bool(config.get_value(HudStyle.LAYOUT_DISPLAY_SECTION, "status_visible", true)))


# @AI:FN <=_ensure_inspector ; restore the saved rect of a card created after boot
func _load_card_layout(card: HudCard) -> void:
	var config := ConfigFile.new()
	if config.load(HudStyle.LAYOUT_PATH) != OK:
		return
	card.restore(config)
	if card == _prop_card:
		_tab_bar.restore(config)


# @AI:FN <=card layout_dirty, ui scale drag end ; write positions + folded flags
func _save_layout(reset := false) -> void:
	var config := ConfigFile.new()
	# @AI:WHY load first: a card that is still lazy keeps its saved section
	config.load(HudStyle.LAYOUT_PATH)
	if reset:
		for section in [HudStyle.CARD_ROAD, HudStyle.CARD_BUILD, "inspector_groups"]:
			if config.has_section(section):
				config.erase_section(section)
	for card in _cards:
		card.store(config)
	if _tab_bar != null:
		_tab_bar.store(config)
	config.set_value(HudStyle.LAYOUT_DISPLAY_SECTION, "ui_scale", _ui_scale_percent)
	config.set_value(HudStyle.LAYOUT_DISPLAY_SECTION, "status_visible", _status_visible)
	config.save(HudStyle.LAYOUT_PATH)


# @AI:FN <=main_card_block.gd, status toggle ; persist the current view state
func persist_layout() -> void:
	_save_layout()


# @AI:FN <=HudSessionBus.layout_reset_requested ; back to default columns, everything expanded
func reset_layout() -> void:
	for card in _cards:
		card.reset_layout()
	if _tab_bar != null:
		_tab_bar.restore(ConfigFile.new())
	_save_layout(true)


# @AI:BLOCK tags=responsive,scale,hide
# @AI:FN <=window size_changed, _ready, apply_ui_scale ; canvas scale = fit x user percent
# @AI:WHY content scale: node scale blurs fonts and icons, the window content transform keeps
# every glyph rasterized at its final pixel size; the 2560x1440 fit is the ceiling
func _update_hud_scale() -> void:
	var window := get_window()
	var pixels := Vector2(window.size)
	var fit := minf(pixels.x / HudStyle.HUD_REF_SIZE.x, pixels.y / HudStyle.HUD_REF_SIZE.y)
	var ceiling := minf(HudStyle.HUD_BASE_RESOLUTION.x / HudStyle.HUD_REF_SIZE.x, HudStyle.HUD_BASE_RESOLUTION.y / HudStyle.HUD_REF_SIZE.y)
	var target := clampf(minf(fit, ceiling) * (_ui_scale_percent / 100.0), HudStyle.HUD_SCALE_MIN, HudStyle.HUD_SCALE_MAX)
	var factor := clampf(target / maxf(fit, 0.001), 0.05, 8.0)
	_hud_canvas_scale = fit * factor
	# @AI:WHY guard: writing an equal value still re-emits size_changed and would loop
	if window.content_scale_size != Vector2i(HudStyle.HUD_REF_SIZE):
		window.content_scale_size = Vector2i(HudStyle.HUD_REF_SIZE)
	if not is_equal_approx(window.content_scale_factor, factor):
		window.content_scale_factor = factor
	_refit_cards()
	_layout_floats()


# @AI:FN <=_update_hud_scale ; floating blocks own their own anchoring
func _layout_floats() -> void:
	var view := hud_view_size()
	for block in _blocks:
		if block != null:
			block.layout(view)


# @AI:FN <=main_card_block.gd ui scale row ; card offsets follow the zoom ratio
func apply_ui_scale(percent: float) -> void:
	var ratio := _ui_scale_percent / maxf(percent, 1.0)
	for card in _cards:
		card.panel.position *= ratio
	_apply_ui_scale_percent(percent)
	_update_hud_scale()
	_save_layout()


# @AI:FN <=_load_layout, apply_ui_scale ; clamp + mirror the percent into the main card
func _apply_ui_scale_percent(percent: float) -> void:
	_ui_scale_percent = clampf(percent, HudStyle.UI_SCALE_OPTIONS[0], HudStyle.UI_SCALE_OPTIONS[HudStyle.UI_SCALE_OPTIONS.size() - 1])
	var best := 0
	for i in HudStyle.UI_SCALE_OPTIONS.size():
		if absf(HudStyle.UI_SCALE_OPTIONS[i] - _ui_scale_percent) < absf(HudStyle.UI_SCALE_OPTIONS[best] - _ui_scale_percent):
			best = i
	_ui_scale_percent = HudStyle.UI_SCALE_OPTIONS[best]
	if _chrome != null:
		_chrome.set_ui_scale_percent(_ui_scale_percent)


# @AI:FN <=window size_changed ; mirror the live window size in the resolution dropdown
func _on_window_resized() -> void:
	_update_hud_scale()
	if _chrome != null:
		_chrome.sync_resolution()


# @AI:FN <=_ready, _update_hud_scale, _ensure_inspector ; every card refits its own height
func _refit_cards() -> void:
	for card in _cards:
		card.refit()


# @AI:FN <=_hide_button ; collapse every card into the edge strip and back
func _toggle_hud_hidden() -> void:
	_set_hud_hidden(not _hud_hidden)


# @AI:FN <=_toggle_hud_hidden, Tab ; hidden state keeps one slim restore button at the left edge
func _set_hud_hidden(hidden: bool) -> void:
	if _hud_hidden == hidden:
		return
	_hud_hidden = hidden
	_hide_button.reparent(_root if hidden else _chrome.hide_slot, false)
	_hide_button.set_hidden_visual(hidden)
	_hide_button.tooltip_text = "显示界面 (Tab)" if hidden else "隐藏界面 (Tab)"
	if _stack != null:
		_stack.visible = not hidden
	if hidden:
		radial_close()
		_release_input_focus()


func is_editing_text() -> bool:
	var focused := get_viewport().gui_get_focus_owner()
	return focused is LineEdit or focused is TextEdit


# @AI:FN engine key filter ; Tab toggles the whole HUD without touching 3D tools
func _input(event: InputEvent) -> void:
	if not event is InputEventKey or is_editing_text():
		return
	var key := event as InputEventKey
	if is_junction_editor_open():
		if key.is_action_pressed(&"cancel"):
			if is_dragging_wait_curve():
				_junction_editor.canvas.cancel_drag()
			elif _junction_editor.is_close_confirmation_open():
				_junction_editor.dismiss_close_confirmation()
			else:
				_junction_editor.close()
			get_viewport().set_input_as_handled()
		return
	if key.pressed and not key.echo and key.keycode == KEY_TAB and not (key.ctrl_pressed or key.alt_pressed or key.meta_pressed):
		_toggle_hud_hidden()
		get_viewport().set_input_as_handled()


# @AI:FN <=panel press, 3D click ; leave text edit mode when clicking HUD blank space
func _release_input_focus() -> void:
	var focused := get_viewport().gui_get_focus_owner()
	if focused is LineEdit or focused is TextEdit:
		focused.release_focus()


# @AI:FN engine ; clicks that miss every HUD control also commit an active input field
func _unhandled_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index == MOUSE_BUTTON_LEFT and button.pressed:
		_release_input_focus()


# @AI:FN <=blocks ; leave text edit mode before a view change steals the field
func release_input_focus() -> void:
	_release_input_focus()


# @AI:BLOCK tags=selection.box,overlay
# @AI:FN <=main_input.gd:_begin_batch_pick ; show the rubber-band rect in viewport coordinates
func show_selection_box(rect: Rect2) -> void:
	move_selection_box(rect)
	_selection_box.show()


func _draw_selection_border() -> void:
	_selection_box.draw_rect(Rect2(Vector2.ZERO, _selection_box.size), HudStyle.COLOR_ACCENT_HOVER, false, 2.0)


# @AI:FN <=main_input.gd:_input ; follow the drag point
func move_selection_box(rect: Rect2) -> void:
	_selection_box.position = rect.position
	_selection_box.size = rect.size


# @AI:FN <=main_input.gd ; cancel or finish hides the rect
func hide_selection_box() -> void:
	_selection_box.hide()


# @AI:BLOCK tags=radial
# @AI:FN <=main.gd right press ; centre the wheel on the press point
func radial_open(view_pos: Vector2) -> void:
	if radial_menu != null:
		radial_menu.open(view_pos)


# @AI:FN <=main.gd right motion ; highlight the slot under the cursor
func radial_move(view_pos: Vector2) -> void:
	if radial_menu != null:
		radial_menu.set_cursor(view_pos)


# @AI:FN <=main_input.gd ; fade on confirmation, hide immediately on cancel
func radial_close(confirmed := false) -> void:
	if radial_menu != null:
		radial_menu.close(confirmed)


# @AI:FN <=main.gd right release ; action id of the current ring state, NONE when nothing armed
func radial_action() -> int:
	if radial_menu == null:
		return HudRadialMenu.Action.NONE
	return radial_menu.current_action()


# @AI:BLOCK tags=facade,session
# @AI:FN <=main_input.gd:_set_tool ; mirror the active tool into every block
func set_tool(tool: int) -> void:
	HudSessionBus.tool_state_changed.emit(tool)


# @AI:FN <=main_base.gd:_push_default_params ; pushes edge/default road parameters
func set_values(width: float, sidewalk_left: float, sidewalk_right: float) -> void:
	_pending_values = [width, sidewalk_left, sidewalk_right]
	HudSurfaceBus.values_changed.emit(width, sidewalk_left, sidewalk_right)


# @AI:FN <=selection_presenter.gd ; pushes node elevations of the selected edge
func set_elevation(height_a: float, height_b: float, ramp_a: float, ramp_b: float) -> void:
	HudSurfaceBus.elevation_changed.emit(height_a, height_b, ramp_a, ramp_b)


# @AI:FN <=selection_presenter.gd ; pushes the selected edge length for the elevation preview
func set_edge_metrics(length: float) -> void:
	HudSurfaceBus.edge_metrics_changed.emit(length)


# @AI:FN <=selection_presenter.gd ; road vs junction decides the visible tabs
func set_selection_mode(mode: int) -> void:
	_selection_mode = mode
	if mode != SelectionMode.NONE:
		_ensure_inspector()
	if _prop_card != null:
		_prop_card.set_available(mode != SelectionMode.NONE)
	_on_inspector_visibility_changed()
	if _tab_bar != null:
		if mode == SelectionMode.ROAD:
			_tab_bar.apply_visible_tabs(PackedInt32Array([Tab.SURFACE]) if _sidewalk_mode else PackedInt32Array([Tab.SURFACE, Tab.MARKINGS, Tab.PROPS, Tab.PRESETS]), mode)
		elif mode == SelectionMode.JUNCTION:
			_tab_bar.apply_visible_tabs(PackedInt32Array([Tab.JUNCTION]) if _sidewalk_mode else PackedInt32Array([Tab.JUNCTION, Tab.SIGNAL, Tab.MARKINGS, Tab.PROPS]), mode)
	# @AI:VAR blocks toggle their own sections: road markings vs junction markings
	HudSessionBus.selection_mode_changed.emit(mode)


# @AI:FN <=main_base.gd:history ; undo/redo availability
func set_history_state(can_undo: bool, can_redo: bool) -> void:
	HudSessionBus.history_state_changed.emit(can_undo, can_redo)


# @AI:FN <=main.gd hover ; live length/bearing readout
func set_measure(text: String) -> void:
	HudSessionBus.measure_changed.emit(text)


# @AI:FN <=main.gd:_refresh_network_stats ; node/edge counts
func set_network_stats(text: String, unsaved := false) -> void:
	HudSessionBus.stats_changed.emit(text)
	if _chrome != null:
		_chrome.top_bar.set_unsaved(unsaved)


# @AI:FN <=selection_presenter.gd:_update_info ; status pill text
func set_info(text: String) -> void:
	HudSessionBus.info_changed.emit(text)


# @AI:FN <=main.gd perf timer ; one line, never reflows while the numbers grow
func set_perf_stats(fps: int, vehicles: int) -> void:
	HudSessionBus.perf_changed.emit(fps, vehicles)


# @AI:FN <=status check, _load_layout ; show or hide the hint pill
func set_status_visible(on: bool) -> void:
	HudSessionBus.status_visible_changed.emit(on)


# @AI:FN <=HudSessionBus.status_visible_changed ; remember the choice for layout persistence
func _on_status_visible(on: bool) -> void:
	_status_visible = on


# @AI:BLOCK tags=facade,road
# @AI:FN <=main_base.gd:_apply_selected_edge ; lane group of the selected edge
func set_lanes(group: LaneGroup, selected_index: int = 0) -> void:
	HudLaneBus.lanes_changed.emit(group, selected_index)


# @AI:FN <=main_base.gd:_apply_selected_edge ; no road selected
func clear_lanes() -> void:
	HudLaneBus.lanes_cleared.emit()


# @AI:FN <=main_base.gd:_apply_selected_edge ; bike strip retreat per side
func set_bike_setbacks(left: float, right: float) -> void:
	HudLaneBus.bike_setbacks_changed.emit(left, right)


# @AI:FN <=main_base.gd width lock ; mirror the current road width
func set_road_width(width: float) -> void:
	HudSurfaceBus.road_width_state_changed.emit(width)


# @AI:FN <=main_ui.gd:_on_setting_changed ; mirror the stop line solid length
func set_stop_solid_length(value: float) -> void:
	_pending_stop_solid = value
	HudSurfaceBus.stop_solid_state_changed.emit(value)


# @AI:FN <=main_ui.gd:_on_setting_changed ; mirror the lane group lateral offset
func set_lane_offset(value: float) -> void:
	HudSurfaceBus.lane_offset_state_changed.emit(value)


# @AI:FN <=selection_presenter.gd ; curve reset availability follows the selected edge
func set_curve_reset_enabled(on: bool) -> void:
	HudSurfaceBus.curve_reset_enabled_changed.emit(on)


# @AI:FN <=main_base.gd lane ops ; true = road width follows lane total deltas
func is_lane_width_locked() -> bool:
	if _surface_page != null:
		return _surface_page.is_lane_width_locked()
	return false


# @AI:BLOCK tags=facade,marking
# @AI:FN <=main_base.gd:_apply_selected_edge ; road slot markings
func set_markings(forms: Dictionary, patterns: Dictionary, colors: Dictionary, lane_count: int, crosswalk_a: bool = false, crosswalk_b: bool = false) -> void:
	HudMarkingBus.markings_changed.emit(forms, patterns, colors, lane_count, crosswalk_a, crosswalk_b)


# @AI:FN <=main_base.gd ; line tool curve percent
func set_line_curve(percent: float) -> void:
	HudMarkingBus.line_curve_state_changed.emit(percent)


# @AI:FN <=view/marking_popup.gd ; open the floating paint editor
func open_marking_popup(pos: Vector2, title: String, form: int, pattern: int, color: int, percent: float, can_delete := true, is_crosswalk := false, length := RoadEdge.DEFAULT_CROSSWALK_LENGTH) -> void:
	HudMarkingBus.popup_requested.emit(pos, title, form, pattern, color, percent, can_delete, is_crosswalk, length)


# @AI:FN <=main_input.gd, main_ui.gd ; close the floating paint editor
func close_marking_popup() -> void:
	HudMarkingBus.popup_closed.emit()


# @AI:FN <=main_base.gd hover ; highlight one road marking row
func highlight_marking_row(slot: int) -> void:
	if _markings_page != null:
		_markings_page.highlight_row(slot)


# @AI:FN <=main_base.gd popup ; short label of one road slot
func marking_label(slot: int) -> String:
	if _markings_page != null:
		return _markings_page.marking_label(slot)
	return ""


# @AI:BLOCK tags=facade,junction
# @AI:FN <=selection_presenter.gd ; junction design rows
func set_junction_design(design: JunctionDesign) -> void:
	HudJunctionBus.junction_design_changed.emit(design)


# @AI:FN <=selection_presenter.gd ; no junction design to edit
func clear_junction_design() -> void:
	HudJunctionBus.junction_design_cleared.emit()


# @AI:FN <=selection_presenter.gd ; incident arm rows
func set_junction_arms(arms: Array[JunctionArmEntry]) -> void:
	HudJunctionBus.junction_arms_changed.emit(arms)


# @AI:FN <=selection_presenter.gd ; no junction selected
func clear_junction_arms() -> void:
	HudJunctionBus.junction_arms_cleared.emit()


# @AI:FN <=selection_presenter.gd:_update_info ; mirror the crosswalk switch of the selected junction
func set_crosswalks(on: bool) -> void:
	HudJunctionBus.crosswalks_state_changed.emit(on)


# @AI:FN <=selection_presenter.gd:_update_info ; mirror the traffic light switch of the selected junction
func set_lights(on: bool) -> void:
	HudJunctionBus.lights_state_changed.emit(on)


# @AI:FN <=main_ui.gd load ; mirror transition median flag
func set_transition_median(on: bool) -> void:
	HudJunctionBus.transition_median_state_changed.emit(on)


# @AI:FN <=main_input.gd radial GUIDE ; mirror the 3D guide edit armed state into the page button
func set_junction_guide_edit(on: bool) -> void:
	HudJunctionBus.junction_guide_edit_state_changed.emit(on)


# @AI:FN <=selection_presenter.gd ; median pairing rows of a transition node
func set_transition_median_pairs(entries: Array[MedianPairEntry]) -> void:
	HudJunctionBus.transition_median_pairs_changed.emit(entries)


# @AI:FN <=main_ui.gd load ; mirror the auto junction flag
func set_auto_junction(on: bool) -> void:
	HudJunctionBus.auto_junction_state_changed.emit(on)


# @AI:FN <=selection_presenter.gd ; junction marking rows
func set_junction_markings(entries: Array[JunctionMarkingEntry]) -> void:
	HudJunctionBus.junction_markings_changed.emit(entries)


# @AI:FN <=selection_presenter.gd ; no junction markings
func clear_junction_markings() -> void:
	HudJunctionBus.junction_markings_cleared.emit()


# @AI:FN <=selection_presenter.gd ; crosswalk rows per arm
func set_crosswalk_rows(entries: Array[CrosswalkEntry]) -> void:
	HudJunctionBus.crosswalk_rows_changed.emit(entries)


# @AI:FN <=selection_presenter.gd ; no crosswalk rows
func clear_crosswalk_rows() -> void:
	HudJunctionBus.crosswalk_rows_cleared.emit()


# @AI:FN <=main_base.gd hover ; highlight one junction marking row
func highlight_junction_marking_row(key: String) -> void:
	if _junction_markings != null:
		_junction_markings.highlight_row(key)


# @AI:BLOCK tags=facade,signal
func set_junction_map(node: int, rows: Array[Dictionary], arms: Dictionary[int, Dictionary]) -> void:
	if _signal_page != null:
		_signal_page.set_map_available(not rows.is_empty())
		_junction_page.set_map_available(not rows.is_empty())
	if _junction_editor == null:
		if rows.is_empty() or _signal_page == null:
			return
		_junction_editor = SIGNAL_MAP_EDITOR_SCENE.instantiate() as HudSignalMapEditor
		_stack.add_child(_junction_editor)
		_junction_editor.bind(_signal_page)
		_junction_editor.controls_changed.connect(wait_controls_changed.emit)
		_junction_editor.setback_changed.connect(junction_setback_changed.emit)
		_junction_editor.visibility_changed.connect(func() -> void: junction_editor_toggled.emit(is_junction_editor_open()))
		HudSignalBus.map_edit_requested.connect(_open_junction_editor)
		HudJunctionBus.wait_curve_requested.connect(_open_junction_editor)
		_junction_button.pressed.connect(_open_junction_editor)
	_junction_editor.set_rows(node, rows, arms)
	if rows.is_empty():
		_junction_button.hide()


func orient_junction_map(angle: float) -> void:
	_junction_editor.canvas.orient(angle)


func _open_junction_editor(edge := -1, slot := -1) -> void:
	_release_input_focus()
	_stack.move_child(_junction_editor, -1)
	_junction_editor.open(edge, slot)


func place_junction_button(point: Vector2) -> void:
	if _junction_button == null or _junction_editor == null:
		return
	var view := _stack.size
	_junction_button.visible = not is_junction_editor_open() and Rect2(Vector2.ZERO, view).has_point(point)
	if not _junction_button.visible:
		return
	var box := _junction_button.size
	var y := point.y - box.y - 40 if point.y > box.y + 48 else point.y + 40
	var pos := Vector2(point.x - box.x * 0.5, y)
	for card in _cards:
		if not card.panel.is_visible_in_tree():
			continue
		var rect := card.panel.get_rect().grow(8)
		if rect.intersects(Rect2(pos, box)):
			pos.x = rect.position.x - box.x if rect.get_center().x > point.x else rect.end.x
	_junction_button.position = pos.clamp(Vector2(6, 6), view - box - Vector2(6, 6))


func is_junction_editor_open() -> bool:
	return _junction_editor != null and _junction_editor.is_visible_in_tree()


func is_dragging_wait_curve() -> bool:
	return is_junction_editor_open() and _junction_editor.canvas.is_dragging()


# @AI:FN <=main.gd sim tick ; live signal monitor rows
func set_signal_monitor(rows: Array[Dictionary]) -> void:
	HudSignalBus.signal_monitor_changed.emit(rows)


# @AI:BLOCK tags=facade,prop,build
# @AI:FN <=main_ui.gd selection ; props override of the selected edge
func set_prop_context(override: SidewalkPropSettings, has_edge: bool) -> void:
	HudPropBus.prop_context_changed.emit(override, has_edge)


# @AI:FN <=main_base.gd:get_prop_edge_settings ; current override, null = global defaults
func get_prop_edge_settings() -> SidewalkPropSettings:
	if _props_page != null:
		return _props_page.get_prop_edge_settings()
	return null


# @AI:FN <=selection_presenter.gd:_update_info ; mirror the active build mode
func set_build_mode(mode: int) -> void:
	_bar_mode = mode
	HudBuildBus.build_mode_state_changed.emit(mode)
	if _build_bar != null:
		_build_bar.set_mode(mode)


# @AI:FN <=selection_presenter.gd:_update_info ; mirror constraint switches
func set_build_constraints(constraint: BuildConstraint) -> void:
	_bar_constraint = constraint
	HudBuildBus.build_constraints_changed.emit(constraint)
	if _build_bar != null:
		_build_bar.set_constraints(constraint)


# @AI:FN <=main_ui.gd:_on_preserve_curves_toggled ; mirror the curve protection switch
func set_preserve_curves(on: bool) -> void:
	_bar_preserve = on
	HudBuildBus.preserve_curves_state_changed.emit(on)
	if _build_bar != null:
		_build_bar.set_preserve_curves(on)


# @AI:FN <=main_ui.gd:_on_replace_mode_toggled ; mirror the check without an echo
func set_replace_mode(on: bool) -> void:
	HudBuildBus.replace_mode_state_changed.emit(on)


var _active_build_id := ""


func set_active_build_preset(id: String) -> void:
	_active_build_id = id
	if _build_bar != null:
		_build_bar.set_active_preset(id)


# Display copies only. The application persists the preset list.
func set_build_presets(presets: Array[RoadPreset]) -> void:
	_build_presets = presets
	if _build_bar != null:
		_build_bar.adopt_presets(_build_presets)
	HudBuildBus.road_presets_changed.emit(_build_presets)


# @AI:FN <=main_ui.gd:_on_road_preset_save_requested ; persist a new card
func add_build_preset(preset: RoadPreset) -> void:
	if preset == null:
		return
	if _build_bar != null:
		_build_bar.add_preset(preset)
	else:
		_build_presets.append(preset)
	HudBuildBus.road_presets_changed.emit(_build_presets)


# @AI:BLOCK tags=build.bar,dock
# @AI:FN <=HudSessionBus.tool_state_changed ; the bar only docks under the build tool
func _on_build_tool_changed(tool: int) -> void:
	if tool == Tool.BUILD:
		_ensure_build_bar()
	elif _build_card != null:
		_release_input_focus()
	if _build_card != null:
		_build_card.set_available(tool == Tool.BUILD)


# @AI:FN <=_on_build_tool_changed ; load the scene once, replay the cached intent
# @AI:INVARIANT the seeded preset array is shared: a card saved here stays visible to both sides
func _ensure_build_bar() -> void:
	if _build_bar != null:
		return
	var node := _stack.get_node_or_null("BuildBar")
	# @AI:WHY placeholder: the engine defers the scene load until create_instance is called
	if node is InstancePlaceholder:
		node = (node as InstancePlaceholder).create_instance(true)
	if node is HudBuildBar:
		# @AI:WHY reuse: the slot already holds a live instance, only the presets need sharing
		_build_bar = node as HudBuildBar
		_build_bar.adopt_presets(_build_presets)
	else:
		_build_bar = (load(BUILD_BAR_SCENE) as PackedScene).instantiate() as HudBuildBar
		_build_bar.preset_seed = _build_presets
		_stack.add_child(_build_bar)
	_build_bar.set_active_preset(_active_build_id)
	_build_bar.set_sidewalk_mode(_building_sidewalk)
	_build_bar.set_mode(_bar_mode)
	if _bar_constraint != null:
		_build_bar.set_constraints(_bar_constraint)
	_build_bar.set_preserve_curves(_bar_preserve)
	_build_bar.visible = true
	_build_card = _track_card(HudCard.wrap_strip(_stack, _build_bar, "建造"), HudStyle.CARD_BUILD)
	_load_card_layout(_build_card)


# @AI:BLOCK tags=inspector,lazy
# @AI:FN <=set_selection_mode ; load the inspector scene the first time a selection shows up
func _ensure_inspector() -> void:
	if _prop_card != null:
		return
	var node := _stack.get_node_or_null("InspectorCard")
	# @AI:WHY placeholder: the engine defers the scene load until create_instance is called
	if node is InstancePlaceholder:
		node = (node as InstancePlaceholder).create_instance(true)
	var panel: PanelContainer
	if node is PanelContainer:
		panel = node as PanelContainer
	else:
		panel = (load(INSPECTOR_CARD_SCENE) as PackedScene).instantiate() as PanelContainer
		_stack.add_child(panel)
	_prop_card = _track_card(panel, HudStyle.CARD_ROAD)
	if _prop_card == null:
		return
	_prop_card.panel.visibility_changed.connect(_on_inspector_visibility_changed)
	_collect_inspector_blocks()
	if _inspector_card != null:
		_inspector_card.attach(self)
	_attach_list(_inspector_blocks)
	_surface_page.set_sidewalk_mode(_sidewalk_mode)
	_bind_tabs()
	_apply_ui_scale_percent(_ui_scale_percent)
	_load_card_layout(_prop_card)
	_prop_card.set_available(false)
	_on_inspector_visibility_changed()
	_replay_pending_surface()
	_refit_cards()


# @AI:FN <=set_selection_mode, _ensure_inspector, panel.visibility_changed ; mirror inspector open state into chrome
func _on_inspector_visibility_changed() -> void:
	if _chrome != null:
		_chrome.set_inspector_open(is_inspector_open())


# @AI:FN <=hud_inspector_card.gd:footer_pressed ; route the fixed CTA of the active page
func _on_inspector_footer_pressed(view: int) -> void:
	match view:
		Tab.SURFACE:
			HudBuildBus.road_preset_save_requested.emit()
		Tab.MARKINGS:
			if _selection_mode == SelectionMode.JUNCTION:
				HudJunctionBus.junction_apply_requested.emit()
			else:
				HudMarkingBus.markings_apply_requested.emit()
		Tab.PROPS:
			HudPropBus.facility_apply_requested.emit()
		Tab.PRESETS:
			if _presets_page == null or not _presets_page.apply_selected():
				HudSessionBus.info_changed.emit("请先选择一个道路预设")
		Tab.ELEVATION:
			show_tab(Tab.SURFACE)
		Tab.JUNCTION, Tab.SIGNAL:
			HudJunctionBus.junction_apply_requested.emit()


# @AI:FN <=_ensure_inspector ; boot defaults landed before the surface page existed
func _replay_pending_surface() -> void:
	if not _pending_values.is_empty():
		HudSurfaceBus.values_changed.emit(_pending_values[0], _pending_values[1], _pending_values[2])
	if _pending_stop_solid >= 0.0:
		HudSurfaceBus.stop_solid_state_changed.emit(_pending_stop_solid)


# @AI:BLOCK tags=facade,session.slots
# @AI:FN <=main_ui.gd save/load ; refresh the slot rows
func set_save_slots(slots: Array[SaveSlot], select_index: int = -1) -> void:
	_chrome.set_save_slots(slots, select_index)


# @AI:FN <=surface panel API ; insertion spot picked by the row buttons
func lane_insert_index() -> int:
	if _surface_page != null:
		return _surface_page.lane_insert_index()
	return InsertPos.BELOW


func set_sidewalk_mode(on: bool, building_sidewalk := false) -> void:
	_sidewalk_mode = on
	_building_sidewalk = building_sidewalk
	if _build_bar != null:
		_build_bar.set_sidewalk_mode(building_sidewalk)
	if _surface_page != null:
		_surface_page.set_sidewalk_mode(on)
	if _tab_bar != null and _selection_mode == SelectionMode.ROAD:
		_tab_bar.apply_visible_tabs(PackedInt32Array([Tab.SURFACE]) if on else PackedInt32Array([Tab.SURFACE, Tab.MARKINGS, Tab.PROPS, Tab.PRESETS]), _selection_mode)
	elif _tab_bar != null and _selection_mode == SelectionMode.JUNCTION:
		_tab_bar.apply_visible_tabs(PackedInt32Array([Tab.JUNCTION]) if on else PackedInt32Array([Tab.JUNCTION, Tab.SIGNAL, Tab.MARKINGS, Tab.PROPS]), _selection_mode)
