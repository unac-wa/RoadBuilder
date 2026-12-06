class_name RoadHUD
extends CanvasLayer

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_shell|extends=CanvasLayer|deps=bus/*.gd,hud_style.gd,block_base.gd,hud_card.gd,ui_theme.gd,hud.tscn,hud_main_card.tscn,hud_inspector_card.tscn,hud_build_bar.tscn,radial_menu.gd,eyedropper_button.gd,save_confirm_button.gd|callers=main.gd,main_ui.gd,main_base.gd,main_input.gd|next=none|risk=3
#@ai:tags=hud,shell,assembly,bus,card,tab,layout,ui.scale,hide,window,status,eyedropper,radial,wheel,facade,build.bar,lazy.slot
# @AI:INVARIANT shell owns the eight region buses: blocks never reference each other
# @AI:INVARIANT every public set_* turns into one bus emission, no widget is touched here
# @AI:INVARIANT cards, tabs and layout persistence stay in this file: they are view policy
# @AI:CHAIN blocks: main_card_block -> surface_page -> lane_page -> marking_page -> junction_markings -> junction_page -> signal_page -> presets_page -> props_page -> marking_popup -> status_panel -> perf_readout

# @AI:VAR display presets: canvas_items stretch rescales every preset uniformly
const WINDOW_PRESETS: Array[Vector2i] = [Vector2i(1920, 1080), Vector2i(2560, 1440), Vector2i(3840, 2160)]
const WINDOW_FULLSCREEN_INDEX := 3
const WINDOW_MATCH_TOLERANCE := 8

# @AI:VAR build bar scene: loaded on the first build tool press, presets stay in this shell
const BUILD_BAR_SCENE := "res://scenes/hud/hud_build_bar.tscn"

# @AI:VAR inspector scene: loaded on the first selection, hud.tscn only keeps a placeholder slot
const INSPECTOR_CARD_SCENE := "res://scenes/hud/hud_inspector_card.tscn"

# @AI:VAR shared tool ids; main.gd compares against RoadHUD.Tool
enum Tool {
	BUILD,
	SELECT,
	DELETE,
	SPLIT,
	CROSS,
	LINE,
	MERGE,
	# @AI:VAR appended last so stored tool ids stay valid
	EYEDROPPER,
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
}


# @AI:VAR scene shell: root, stack, hide toggle and the radial wheel come from hud.tscn
var radial_menu: RoadRadialMenu
var _root: Control
var _stack: Control
var _hide_button: Button

# @AI:VAR cards: chrome and drag state, content is filled by its own block
var _main_card: HudCard
var _prop_card: HudCard
var _cards: Array[HudCard] = []
# @AI:VAR one deferred card refit per frame, minimum_size_changed can fire many times
var _resize_queued := false

# @AI:VAR tabs: surface/markings/props/presets/junction/signal
var _tab_buttons: Dictionary[int, Button] = {}
var _tab_pages: Dictionary[int, Control] = {}
var _tab_current := -1

# @AI:VAR blocks: attached in dependency order, floating ones also get layout calls
var _blocks: Array[Node] = []

# @AI:VAR inspector pages: resolved and attached only when the card is first created
var _inspector_blocks: Array[Node] = []
var _main_block: Node
var _surface_page: Node
var _lane_page: Node
var _marking_page: Node
var _junction_markings: Node
var _junction_page: Node
var _signal_page: Node
var _presets_page: Node
var _props_page: Node
var _marking_popup: Node
var _status_block: Node
var _perf_block: Node

# @AI:VAR build bar: docked under HUDStack, instanced on the first build tool press
var _build_bar: RoadBuildBar

# @AI:VAR preset rows: owned by the shell so id lookups work before the bar exists
var _build_presets: Array[RoadPreset] = []

# @AI:VAR bar intent cache: the bus pushes land before the bar exists, replayed once it is built
var _bar_mode := 0
var _bar_constraint: BuildConstraint = null
var _bar_preserve := true
var _bar_height_a := 0.0
var _bar_height_b := 0.0

# @AI:VAR boot pushes: the inspector is lazy, the default surface values arrive before its pages
var _pending_values: Array[float] = []
var _pending_stop_solid := -1.0

# @AI:VAR card drag session: press pos decides collapse vs drag on release
var _drag_panel: Control
var _header_card: HudCard
var _header_press := Vector2.ZERO
var _header_moved := false

# @AI:VAR responsive shell: canvas content scale, user zoom, hidden state
var _ui_scale_percent := HudStyle.UI_SCALE_PERCENT_DEFAULT
var _hud_canvas_scale := 1.0
var _hud_hidden := false
var _status_visible := true
var _eyedropper_button: EyedropperButton


# @AI:BLOCK tags=ready,assembly
# @AI:FN =>main.gd:_ready via the hud.tscn instance ; adopts cards, attaches blocks, loads layout
func _ready() -> void:
	_bind_scene()
	# @AI:WHY root ignores mouse so 3D tools still receive orbit/wheel outside the panel
	_root.theme = UITheme.build()
	_main_card = _adopt_card(%MainCard as PanelContainer, HudStyle.CARD_MAIN)
	# @AI:WHY lazy inspector: the inspector scene is heavy and hidden until the first selection
	_build_presets = RoadPreset.load_all()
	_collect_blocks()
	_attach_blocks()
	# @AI:VAR shell intent: layout reset and status visibility are pure view actions
	HudSessionBus.layout_reset_requested.connect(reset_layout)
	HudSessionBus.status_visible_changed.connect(_on_status_visible)
	HudSessionBus.tool_state_changed.connect(_sync_eyedropper)
	HudSessionBus.tool_state_changed.connect(_on_build_tool_changed)
	# @AI:VAR hide toggle: always visible above the cards, collapses to a left edge strip
	_hide_button.pressed.connect(_toggle_hud_hidden)
	# @AI:VAR eyedropper entry: round floating button bottom left, outside the hideable stack
	_make_eyedropper_button(_root)
	# @AI:VAR radial wheel: last child of root so it paints above every card
	_root.move_child(radial_menu, -1)

	_load_layout()
	_update_card_scrolls()
	_layout_floats()
	get_window().size_changed.connect(_on_window_resized)
	_update_hud_scale()


# @AI:BLOCK tags=scene.bind
# @AI:FN <=_ready ; take the shell widgets from hud.tscn, nothing is created here
func _bind_scene() -> void:
	_root = %HUDRoot as Control
	_stack = %HUDStack as Control
	_hide_button = %HideButton as Button
	radial_menu = %RadialMenu as RoadRadialMenu
	_status_block = %StatusBar
	_perf_block = %PerfReadout
	_marking_popup = %MarkingPopup


# @AI:FN <=_ready ; resolve the always-on blocks, the inspector pages wait for their card
func _collect_blocks() -> void:
	_main_block = _main_card.content
	_blocks = [_main_block, _marking_popup, _status_block, _perf_block]


# @AI:FN <=_ensure_inspector ; resolve the inspector pages once the card scene exists
func _collect_inspector_blocks() -> void:
	var inspector_box := _prop_card.content
	_surface_page = inspector_box.get_node("SurfacePage")
	_lane_page = _surface_page.get_node("LanePage")
	_marking_page = inspector_box.get_node("MarkingsPage/RoadMarkings")
	_junction_markings = inspector_box.get_node("MarkingsPage/JunctionMarkings")
	_presets_page = inspector_box.get_node("PresetsPage")
	_props_page = inspector_box.get_node("PropsPage")
	_junction_page = inspector_box.get_node("JunctionPage")
	_signal_page = inspector_box.get_node("SignalPage")
	_inspector_blocks = [
		_surface_page, _lane_page, _marking_page, _junction_markings,
		_junction_page, _signal_page, _presets_page, _props_page,
	]


# @AI:FN <=_collect_blocks ; hand the shell services to every block in dependency order
func _attach_blocks() -> void:
	_attach_list(_blocks)
	# @AI:WHY push once: the main card attached after the preset load, it missed the first emit
	HudBuildBus.road_presets_changed.emit(_build_presets)


# @AI:FN <=_attach_blocks, _ensure_inspector ; attach one block list, order inside the list matters
func _attach_list(blocks: Array[Node]) -> void:
	for block in blocks:
		if block != null and block.has_method("attach"):
			block.call("attach", self)


# @AI:BLOCK tags=tab,inspector
# @AI:FN <=_ready ; tab bar comes from the scene, child index == Tab id
func _adopt_tabs() -> void:
	var inspector_box := _prop_card.content
	var row := inspector_box.get_node("TabRow") as HBoxContainer
	var index := 0
	for child in row.get_children():
		var button := child as Button
		if button == null:
			continue
		button.pressed.connect(_switch_tab.bind(index))
		_tab_buttons[index] = button
		index += 1
	_tab_pages[Tab.SURFACE] = inspector_box.get_node("SurfacePage") as Control
	_tab_pages[Tab.MARKINGS] = inspector_box.get_node("MarkingsPage") as Control
	_tab_pages[Tab.PROPS] = inspector_box.get_node("PropsPage") as Control
	_tab_pages[Tab.PRESETS] = inspector_box.get_node("PresetsPage") as Control
	_tab_pages[Tab.JUNCTION] = inspector_box.get_node("JunctionPage") as Control
	_tab_pages[Tab.SIGNAL] = inspector_box.get_node("SignalPage") as Control


# @AI:FN <=blocks ; open one inspector tab without echoing a button press
func show_tab(tab_id: int) -> void:
	_switch_tab(tab_id)


# @AI:FN <=tab press, set_selection_mode ; swap the visible page
func _switch_tab(tab_id: int) -> void:
	if not _tab_pages.has(tab_id):
		return
	_tab_current = tab_id
	for id in _tab_pages:
		_tab_pages[id].visible = id == tab_id
	for id in _tab_buttons:
		_tab_buttons[id].set_pressed_no_signal(id == tab_id)
	_update_card_scrolls()


# @AI:FN <=selection mode change ; tabs follow the selection type
func _rebuild_tabs(mode: int) -> void:
	if mode == SelectionMode.NONE:
		return
	var wanted: Array[int] = []
	if mode == SelectionMode.ROAD:
		wanted = [Tab.SURFACE, Tab.MARKINGS, Tab.PROPS, Tab.PRESETS]
	elif mode == SelectionMode.JUNCTION:
		wanted = [Tab.JUNCTION, Tab.SIGNAL, Tab.MARKINGS, Tab.PROPS]
	for id in _tab_buttons:
		_tab_buttons[id].visible = wanted.has(id)
	if not wanted.has(_tab_current):
		_switch_tab(Tab.SURFACE if mode == SelectionMode.ROAD else Tab.JUNCTION)


# @AI:BLOCK tags=card,adopt,drag,collapse,persist
# @AI:FN <=_ready ; bind a card chrome built by a .tscn instead of creating it
func _adopt_card(panel: PanelContainer, id: String) -> HudCard:
	panel.custom_minimum_size.x = HudStyle.PANEL_WIDTH
	var card := HudCard.new()
	card.id = id
	card.panel = panel
	card.header = panel.get_node("Body/Header") as HBoxContainer
	card.scroll = panel.get_node("Body/Scroll") as ScrollContainer
	card.content = panel.get_node("Body/Scroll/Content") as VBoxContainer
	card.collapse_button = panel.get_node("Body/Header/CollapseButton") as Button
	_cards.append(card)
	# @AI:WHY event driven: a per-frame min-size poll cost one full layout query every idle frame
	card.content.minimum_size_changed.connect(_on_card_content_resized)
	_make_draggable(panel)
	card.header.gui_input.connect(_on_card_header_input.bind(card))
	card.collapse_button.pressed.connect(_toggle_card_collapsed.bind(card))
	_set_card_collapsed(card, false)
	return card


# @AI:FN <=card header gui_input ; a short press folds the card, a drag moves it
func _on_card_header_input(event: InputEvent, card: HudCard) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			_header_card = card
			_header_press = button.global_position
			_header_moved = false
			return
		if _header_card == card:
			var clicked := not _header_moved and button.global_position.distance_to(_header_press) <= HudStyle.CARD_CLICK_SLOP
			_header_card = null
			if clicked:
				_toggle_card_collapsed(card)
		return
	if event is InputEventMouseMotion and _header_card == card:
		var motion := event as InputEventMouseMotion
		if (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			return
		if motion.global_position.distance_to(_header_press) > HudStyle.CARD_CLICK_SLOP:
			_header_moved = true


# @AI:FN <=header click, collapse arrow ; fold + persist
func _toggle_card_collapsed(card: HudCard) -> void:
	_set_card_collapsed(card, not card.collapsed)
	_save_layout()


# @AI:FN <=_toggle_card_collapsed, _load_layout, reset_layout ; arrow + body visibility
func _set_card_collapsed(card: HudCard, folded: bool) -> void:
	card.collapsed = folded
	card.scroll.visible = not folded
	if card.collapse_button != null:
		card.collapse_button.text = "▸" if folded else "▾"
	_update_card_scrolls()


# @AI:FN <=_adopt_card ; drag a card by its own background
func _make_draggable(panel: Control) -> void:
	panel.gui_input.connect(_on_panel_gui_input.bind(panel))


# @AI:FN <=panel gui_input ; relative motion moves the card, release saves layout
# @AI:HAZARD PASS children forward their press: a stale drag made the card follow the mouse
func _on_panel_gui_input(event: InputEvent, panel: Control) -> void:
	if event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT:
			return
		if button.pressed:
			var hovered := get_viewport().gui_get_hovered_control()
			if hovered != null and hovered != panel and panel.is_ancestor_of(hovered) and _is_interactive(hovered):
				return
			_release_input_focus()
			_drag_panel = panel
		else:
			var dragged := _drag_panel == panel
			_drag_panel = null
			_header_card = null
			if dragged:
				_save_layout()
		get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion and _drag_panel == panel:
		var motion := event as InputEventMouseMotion
		if (motion.button_mask & MOUSE_BUTTON_MASK_LEFT) == 0:
			_drag_panel = null
			return
		if _header_card != null and motion.global_position.distance_to(_header_press) > HudStyle.CARD_CLICK_SLOP:
			_header_moved = true
		panel.position += motion.relative
		_clamp_panel(panel)
		get_viewport().set_input_as_handled()


# @AI:FN <=_on_panel_gui_input ; widgets keep their clicks, every other area drags the card
func _is_interactive(control: Control) -> bool:
	return control is BaseButton or control is Range or control is LineEdit or control is TextEdit


# @AI:FN <=_on_panel_gui_input ; keep a grab strip on screen after a drag
func _clamp_panel(panel: Control) -> void:
	var view := hud_view_size()
	var min_pos := HudStyle.DRAG_KEEP_VISIBLE - Vector2(HudStyle.PANEL_WIDTH, panel.size.y)
	var max_pos := view - HudStyle.DRAG_KEEP_VISIBLE
	panel.position = panel.position.clamp(min_pos, max_pos)


# @AI:FN <=_clamp_panel, _update_hud_scale ; visible canvas area in HUD design units
func hud_view_size() -> Vector2:
	return Vector2(get_window().size) / maxf(_hud_canvas_scale, 0.01)


# @AI:BLOCK tags=layout,persist,reset
# @AI:FN <=_ready end, reset button ; restore saved drag positions + folded states
func _load_layout() -> void:
	var config := ConfigFile.new()
	if config.load(HudStyle.LAYOUT_PATH) != OK:
		return
	for card in _cards:
		_apply_card_layout(config, card)
	_apply_ui_scale_percent(float(config.get_value(HudStyle.LAYOUT_DISPLAY_SECTION, "ui_scale", HudStyle.UI_SCALE_PERCENT_DEFAULT)))
	set_status_visible(bool(config.get_value(HudStyle.LAYOUT_DISPLAY_SECTION, "status_visible", true)))


# @AI:FN <=_ensure_inspector ; restore the saved rect of a card created after boot
func _load_card_layout(card: HudCard) -> void:
	var config := ConfigFile.new()
	if config.load(HudStyle.LAYOUT_PATH) != OK:
		return
	_apply_card_layout(config, card)


# @AI:FN <=_load_layout, _load_card_layout ; one card section of the saved layout
func _apply_card_layout(config: ConfigFile, card: HudCard) -> void:
	if not config.has_section(card.id):
		return
	card.panel.position = Vector2(
		float(config.get_value(card.id, "x", card.panel.position.x)),
		float(config.get_value(card.id, "y", card.panel.position.y)))
	_set_card_collapsed(card, bool(config.get_value(card.id, "collapsed", false)))
	_clamp_panel(card.panel)


# @AI:FN <=drag release, collapse toggle, ui scale drag end ; write positions + folded flags
func _save_layout() -> void:
	var config := ConfigFile.new()
	# @AI:WHY load first: a card that is still lazy keeps its saved section
	config.load(HudStyle.LAYOUT_PATH)
	for card in _cards:
		config.set_value(card.id, "x", card.panel.position.x)
		config.set_value(card.id, "y", card.panel.position.y)
		config.set_value(card.id, "collapsed", card.collapsed)
	config.set_value(HudStyle.LAYOUT_DISPLAY_SECTION, "ui_scale", _ui_scale_percent)
	config.set_value(HudStyle.LAYOUT_DISPLAY_SECTION, "status_visible", _status_visible)
	config.save(HudStyle.LAYOUT_PATH)


# @AI:FN <=main_card_block.gd, status toggle ; persist the current view state
func persist_layout() -> void:
	_save_layout()


# @AI:FN <=HudSessionBus.layout_reset_requested ; back to default columns, everything expanded
func reset_layout() -> void:
	_header_card = null
	_drag_panel = null
	_header_moved = false
	var origin := HudStyle.STACK_OFFSET + Vector2(0.0, HudStyle.HUD_TOP_INSET)
	for i in _cards.size():
		var card := _cards[i]
		card.panel.position = origin + Vector2(HudStyle.PANEL_WIDTH + HudStyle.PANEL_COLUMN_GAP, 0.0) * float(i)
		_set_card_collapsed(card, false)
	_save_layout()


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
	_update_card_scrolls()
	for card in _cards:
		_clamp_panel(card.panel)
	_layout_floats()


# @AI:FN <=_update_hud_scale ; floating blocks own their own anchoring
func _layout_floats() -> void:
	var view := hud_view_size()
	for block in _blocks:
		if block != null and block.has_method("layout"):
			block.call("layout", view)
	_layout_build_bar()
	_layout_eyedropper()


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
	if _main_block != null and _main_block.has_method("set_ui_scale_percent"):
		_main_block.call("set_ui_scale_percent", _ui_scale_percent)


# @AI:FN <=window size_changed ; mirror the live window size in the resolution dropdown
func _on_window_resized() -> void:
	_update_hud_scale()
	if _main_block != null and _main_block.has_method("sync_resolution"):
		_main_block.call("sync_resolution")


# @AI:FN <=card content minimum_size_changed ; coalesce a burst into one deferred refit
func _on_card_content_resized() -> void:
	if _resize_queued:
		return
	_resize_queued = true
	_refit_cards_deferred.call_deferred()


# @AI:FN <=_on_card_content_resized ; the deferred half of the coalesced refit
func _refit_cards_deferred() -> void:
	_resize_queued = false
	_update_card_scrolls()


# @AI:FN <=_update_hud_scale, _process ; card height = content, capped above the status bar
func _update_card_scrolls() -> void:
	var limit := maxf(hud_view_size().y - HudStyle.STACK_OFFSET.y * 2.0 - HudStyle.HUD_TOP_INSET - HudStyle.STATUS_RESERVE, 160.0)
	for card in _cards:
		var height := card.content.get_combined_minimum_size().y
		card.scroll.custom_minimum_size.y = 0.0 if card.collapsed else minf(height, limit)
		card.panel.size = card.panel.get_combined_minimum_size()
	_layout_floats()


# @AI:FN <=_hide_button ; collapse every card into the edge strip and back
func _toggle_hud_hidden() -> void:
	_set_hud_hidden(not _hud_hidden)


# @AI:FN <=_toggle_hud_hidden, Tab ; hidden state keeps one slim restore button at the left edge
func _set_hud_hidden(hidden: bool) -> void:
	_hud_hidden = hidden
	if _stack != null:
		_stack.visible = not hidden
	if _marking_popup != null:
		_marking_popup.visible = false
	if _hide_button == null:
		return
	_hide_button.text = "显" if hidden else "隐藏"
	_hide_button.custom_minimum_size = HudStyle.HIDE_STRIP_SIZE if hidden else HudStyle.HIDE_BUTTON_SIZE
	_hide_button.size = HudStyle.HIDE_STRIP_SIZE if hidden else HudStyle.HIDE_BUTTON_SIZE
	_hide_button.position = HudStyle.HIDE_STRIP_POSITION if hidden else HudStyle.STACK_OFFSET
	_hide_button.modulate = Color(1.0, 1.0, 1.0, 0.55) if hidden else Color.WHITE


# @AI:FN engine key filter ; Tab toggles the whole HUD without touching 3D tools
func _unhandled_key_input(event: InputEvent) -> void:
	if not (event is InputEventKey):
		return
	var key := event as InputEventKey
	if key.pressed and not key.echo and key.keycode == KEY_TAB:
		_toggle_hud_hidden()
		get_viewport().set_input_as_handled()


# @AI:FN <=panel press, 3D click ; leave text edit mode when clicking HUD blank space
func _release_input_focus() -> void:
	var focused := get_viewport().gui_get_focus_owner()
	if focused is LineEdit:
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


# @AI:BLOCK tags=eyedropper,radial
# @AI:FN <=_ready ; round eyedropper entry, bottom left, mouse opaque
func _make_eyedropper_button(root: Control) -> void:
	var button := EyedropperButton.new()
	button.name = "EyedropperButton"
	button.tooltip_text = "吸管 · 吸取道路参数\n吸取后自动进入建造模式"
	button.custom_minimum_size = Vector2(HudStyle.EYEDROPPER_SIZE, HudStyle.EYEDROPPER_SIZE)
	button.size = Vector2(HudStyle.EYEDROPPER_SIZE, HudStyle.EYEDROPPER_SIZE)
	root.add_child(button)
	button.toggled.connect(_on_eyedropper_toggled)
	_eyedropper_button = button
	_layout_eyedropper()


# @AI:FN <=_make_eyedropper_button, _update_hud_scale ; anchor the button to the design bottom left
func _layout_eyedropper() -> void:
	if _eyedropper_button == null:
		return
	var view := hud_view_size()
	_eyedropper_button.position = Vector2(
		HudStyle.EYEDROPPER_MARGIN,
		view.y - HudStyle.EYEDROPPER_MARGIN - HudStyle.EYEDROPPER_SIZE)


# @AI:FN <=eyedropper_button.toggled ; on = absorb mode, off = back to select
func _on_eyedropper_toggled(on: bool) -> void:
	HudSessionBus.tool_changed.emit(Tool.EYEDROPPER if on else Tool.SELECT)


# @AI:FN <=HudSessionBus.tool_state_changed ; keep the round entry in sync without an echo
func _sync_eyedropper(tool: int) -> void:
	if _eyedropper_button != null:
		_eyedropper_button.set_pressed_no_signal(tool == Tool.EYEDROPPER)


# @AI:FN <=main.gd right press ; centre the wheel on the press point
func radial_open(view_pos: Vector2) -> void:
	if radial_menu != null:
		radial_menu.open(view_pos)


# @AI:FN <=main.gd right motion ; highlight the slot under the cursor
func radial_move(view_pos: Vector2) -> void:
	if radial_menu != null:
		radial_menu.set_cursor(view_pos)


# @AI:FN <=main.gd right release ; hide the wheel
func radial_close() -> void:
	if radial_menu != null:
		radial_menu.close()


# @AI:FN <=main.gd right release ; action id of the current ring state, NONE when nothing armed
func radial_action() -> int:
	if radial_menu == null:
		return RoadRadialMenu.Action.NONE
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


# @AI:FN <=selection_presenter.gd ; road vs junction decides the visible tabs
func set_selection_mode(mode: int) -> void:
	if mode != SelectionMode.NONE:
		_ensure_inspector()
	if _prop_card != null:
		_prop_card.panel.visible = mode != SelectionMode.NONE
	_rebuild_tabs(mode)
	# @AI:VAR blocks toggle their own sections: road markings vs junction markings
	HudSessionBus.selection_mode_changed.emit(mode)


# @AI:FN <=main_base.gd:history ; undo/redo availability
func set_history_state(can_undo: bool, can_redo: bool) -> void:
	HudSessionBus.history_state_changed.emit(can_undo, can_redo)


# @AI:FN <=main.gd hover ; live length/bearing readout
func set_measure(text: String) -> void:
	HudSessionBus.measure_changed.emit(text)


# @AI:FN <=main.gd:_refresh_network_stats ; node/edge counts
func set_network_stats(text: String) -> void:
	HudSessionBus.stats_changed.emit(text)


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
	if _surface_page != null and _surface_page.has_method("is_lane_width_locked"):
		return bool(_surface_page.call("is_lane_width_locked"))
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
	if _marking_page != null and _marking_page.has_method("highlight_row"):
		_marking_page.call("highlight_row", slot)


# @AI:FN <=main_base.gd hover ; AUTO spec of one slot, x=form y=color z=pattern
func auto_marking_spec(lanes: Array[Lane], slot: int) -> Vector3i:
	if _marking_page != null and _marking_page.has_method("auto_marking_spec"):
		return _marking_page.call("auto_marking_spec", lanes, slot)
	return Vector3i(-1, -1, -1)


# @AI:FN <=main_base.gd popup ; short label of one road slot
func marking_label(slot: int) -> String:
	if _marking_page != null and _marking_page.has_method("marking_label"):
		return str(_marking_page.call("marking_label", slot))
	return ""


# @AI:BLOCK tags=facade,junction
# @AI:FN <=selection_presenter.gd ; junction design rows
func set_junction_design(design: JunctionDesign) -> void:
	HudJunctionBus.junction_design_changed.emit(design)


# @AI:FN <=selection_presenter.gd ; no junction design to edit
func clear_junction_design() -> void:
	HudJunctionBus.junction_design_cleared.emit()


# @AI:FN <=selection_presenter.gd ; incident arm rows
func set_junction_arms(arms: Array[JunctionArm]) -> void:
	HudJunctionBus.junction_arms_changed.emit(arms)


# @AI:FN <=selection_presenter.gd ; no junction selected
func clear_junction_arms() -> void:
	HudJunctionBus.junction_arms_cleared.emit()


# @AI:FN <=main_ui.gd load ; mirror junction flags
func set_crosswalks(on: bool) -> void:
	HudJunctionBus.crosswalks_state_changed.emit(on)


# @AI:FN <=main_ui.gd load ; mirror traffic light flag
func set_lights(on: bool) -> void:
	HudJunctionBus.lights_state_changed.emit(on)


# @AI:FN <=main_ui.gd load ; mirror transition median flag
func set_transition_median(on: bool) -> void:
	HudJunctionBus.transition_median_state_changed.emit(on)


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
	if _junction_markings != null and _junction_markings.has_method("highlight_row"):
		_junction_markings.call("highlight_row", key)


# @AI:BLOCK tags=facade,signal
# @AI:FN <=main.gd signal plan ; editable timing table of one node
func set_signal_plan(node_id: int, timings: PackedVector3Array) -> void:
	HudSignalBus.signal_plan_changed.emit(node_id, timings)


# @AI:FN <=main.gd sim tick ; live signal monitor rows
func set_signal_monitor(rows: Array[Dictionary]) -> void:
	HudSignalBus.signal_monitor_changed.emit(rows)


# @AI:BLOCK tags=facade,prop,build
# @AI:FN <=main_ui.gd selection ; props override of the selected edge
func set_prop_context(override: SidewalkPropSettings, has_edge: bool) -> void:
	HudPropBus.prop_context_changed.emit(override, has_edge)


# @AI:FN <=main_base.gd:get_prop_edge_settings ; current override, null = global defaults
func get_prop_edge_settings() -> SidewalkPropSettings:
	if _props_page != null and _props_page.has_method("get_prop_edge_settings"):
		return _props_page.call("get_prop_edge_settings")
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


# @AI:FN <=main_ui.gd:_find_preset ; live preset list owned by this shell
func build_presets() -> Array[RoadPreset]:
	return _build_presets


# @AI:FN <=main_ui.gd:_on_road_preset_save_requested ; persist a new card
func add_build_preset(preset: RoadPreset) -> void:
	if preset == null:
		return
	if _build_bar != null:
		_build_bar.add_preset(preset)
	else:
		_build_presets.append(preset)
		RoadPreset.save_all(_build_presets)
	HudBuildBus.road_presets_changed.emit(_build_presets)


# @AI:BLOCK tags=build.bar,dock
# @AI:FN <=HudSessionBus.tool_state_changed ; the bar only docks under the build tool
func _on_build_tool_changed(tool: int) -> void:
	if tool != Tool.BUILD:
		if _build_bar != null:
			_build_bar.visible = false
		return
	_ensure_build_bar()
	if _build_bar == null:
		return
	_build_bar.visible = true
	_layout_build_bar()


# @AI:FN <=_on_build_tool_changed ; load the scene once, wire its rows, replay the cached intent
# @AI:INVARIANT the seeded preset array is shared: a card saved here stays visible to both sides
func _ensure_build_bar() -> void:
	if _build_bar != null:
		return
	var node := _stack.get_node_or_null("BuildBar")
	# @AI:WHY placeholder: the engine defers the scene load until create_instance is called
	if node is InstancePlaceholder:
		node = (node as InstancePlaceholder).create_instance(true)
	if node is RoadBuildBar:
		# @AI:WHY reuse: the slot already holds a live instance, only the presets need sharing
		_build_bar = node as RoadBuildBar
		_build_bar.adopt_presets(_build_presets)
	else:
		_build_bar = (load(BUILD_BAR_SCENE) as PackedScene).instantiate() as RoadBuildBar
		_build_bar.preset_seed = _build_presets
		_stack.add_child(_build_bar)
	_build_bar.mode_changed.connect(func(mode: int) -> void: HudBuildBus.build_mode_changed.emit(mode))
	_build_bar.constraint_toggled.connect(func(kind: int, on: bool) -> void:
		HudBuildBus.build_constraint_toggled.emit(kind, on)
		# @AI:WHY deferred: the field row appears after this signal, the bar height changes
		call_deferred("_layout_build_bar"))
	_build_bar.constraint_value_changed.connect(func(kind: int, value: float) -> void: HudBuildBus.build_constraint_value_changed.emit(kind, value))
	_build_bar.preset_selected.connect(func(preset_id: String) -> void: HudBuildBus.road_preset_selected.emit(preset_id))
	_build_bar.preset_save_requested.connect(func() -> void: HudBuildBus.road_preset_save_requested.emit())
	_build_bar.preserve_curves_toggled.connect(func(on: bool) -> void: HudBuildBus.preserve_curves_toggled.emit(on))
	_build_bar.build_height_changed.connect(_on_build_height_changed)
	_build_bar.presets_changed.connect(func() -> void: HudBuildBus.road_presets_changed.emit(_build_presets))
	_build_bar.set_mode(_bar_mode)
	if _bar_constraint != null:
		_build_bar.set_constraints(_bar_constraint)
	_build_bar.set_preserve_curves(_bar_preserve)
	_build_bar.set_build_heights(_bar_height_a, _bar_height_b)
	_build_bar.visible = false


# @AI:FN <=bar.build_height_changed ; cache the live heights and forward the intent
func _on_build_height_changed(at_b: bool, value: float) -> void:
	if at_b:
		_bar_height_b = value
	else:
		_bar_height_a = value
	HudBuildBus.build_height_changed.emit(at_b, value)


# @AI:FN <=_layout_floats, _ensure_build_bar ; keep the bar centred above the status pill
func _layout_build_bar() -> void:
	if _build_bar == null:
		return
	var view := hud_view_size()
	_build_bar.fit_width(view.x)
	_build_bar.size = _build_bar.get_combined_minimum_size()
	_build_bar.position = Vector2(
		(view.x - _build_bar.size.x) * 0.5,
		view.y - _build_bar.size.y - HudStyle.BUILD_BAR_BOTTOM)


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
	if panel == null:
		return
	_prop_card = _adopt_card(panel, HudStyle.CARD_ROAD)
	_collect_inspector_blocks()
	_adopt_tabs()
	_attach_list(_inspector_blocks)
	_apply_ui_scale_percent(_ui_scale_percent)
	_load_card_layout(_prop_card)
	_prop_card.panel.visible = false
	_replay_pending_surface()
	_update_card_scrolls()


# @AI:FN <=_ensure_inspector ; boot defaults landed before the surface page existed
func _replay_pending_surface() -> void:
	if not _pending_values.is_empty():
		HudSurfaceBus.values_changed.emit(_pending_values[0], _pending_values[1], _pending_values[2])
	if _pending_stop_solid >= 0.0:
		HudSurfaceBus.stop_solid_state_changed.emit(_pending_stop_solid)


# @AI:BLOCK tags=facade,session.slots
# @AI:FN <=main_ui.gd save/load ; refresh the slot rows
func reload_saves(select_index: int = -1) -> void:
	if _main_block != null and _main_block.has_method("reload_saves"):
		_main_block.call("reload_saves", select_index)


# @AI:FN <=lane page API ; insertion spot picked by the row buttons
func lane_insert_index() -> int:
	if _lane_page != null and _lane_page.has_method("lane_insert_index"):
		return int(_lane_page.call("lane_insert_index"))
	return InsertPos.BELOW
