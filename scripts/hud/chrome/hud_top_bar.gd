class_name HudTopBar
extends PanelContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_top_bar|deps=hud_chrome_style.gd,session_bus.gd,hud_style.gd,save_slot.gd,save_confirm_button.gd,hide_button.gd,perf_readout.gd|callers=hud_chrome.gd|risk=2
#@ai:tags=hud,chrome,topbar,header,brand,files,history,playback,speed,save,settings,resolution,ui.scale,layout,help
# @AI:INVARIANT the header only emits intent: own signals or HudSessionBus, never touches hud or graph
# @AI:INVARIANT programmatic widget writes keep _is_syncing set, so mirrors never echo as intent
# @AI:INVARIANT left and right groups both expand, so the playback pill stays centred
# @AI:WHY standalone PanelContainer, not HudBlock: the header replaces the main card top strip

signal ui_scale_requested(percent: float)  # @AI:SIG emit=_on_ui_scale_selected ; connect=hud_chrome.gd:_on_ui_scale_requested
signal persist_layout_requested  # @AI:SIG emit=_on_status_check_toggled ; connect=hud_chrome.gd:_on_persist_layout_requested

# @AI:VAR display presets: canvas_items stretch rescales every preset uniformly
const WINDOW_PRESETS: Array[Vector2i] = [Vector2i(1920, 1080), Vector2i(2560, 1440), Vector2i(3840, 2160)]
const WINDOW_FULLSCREEN_INDEX := 3
const WINDOW_MATCH_TOLERANCE := 8

# @AI:VAR playback: rates mirror the three speed buttons, 1x running at boot
const RATES: Array[float] = [1.0, 2.0, 4.0]
const COLOR_PILL_BG := Color("#242931")
const COLOR_PILL_BORDER := Color("#373e47")
const COLOR_SPEED_ACTIVE_BG := Color("#443228")

# @AI:VAR playback state: _speed is the last running rate, _paused mirrors the pill icon
var _speed := 1.0
var _paused := false

# @AI:VAR slot cache: dropdown index -> SaveSlot, rebuilt by set_save_slots
var _slots: Array[SaveSlot] = []

# @AI:VAR sync guard: programmatic writes never echo as bus intent
var _is_syncing := false

# @AI:VAR integration handles: hide toggle and perf readout for hud_chrome.gd
@onready var hide_slot: HBoxContainer = %HideSlot as HBoxContainer
@onready var hide_button: HudHideButton = %HideButton as HudHideButton
@onready var perf_readout: HudPerfReadout = %PerfReadout as HudPerfReadout

# @AI:VAR header widgets: brand, files dropdown, history, playback pill
@onready var _left_group: HBoxContainer = $Row/LeftGroup as HBoxContainer
@onready var _brand_logo: TextureRect = $Row/LeftGroup/BrandLogo as TextureRect
@onready var _brand_road: Label = $Row/LeftGroup/BrandRoad as Label
@onready var _brand_builder: Label = $Row/LeftGroup/BrandBuilder as Label
@onready var _files_button: Button = %FilesButton
@onready var _undo_button: Button = %UndoButton
@onready var _redo_button: Button = %RedoButton
@onready var _pill: PanelContainer = $Row/PlaybackPill as PanelContainer
@onready var _play_button: Button = %PlayButton
@onready var _rates: Array[Button] = [%Speed1, %Speed2, %Speed4]

# @AI:VAR right group widgets: saved chip, save dropdown, settings gear
@onready var _right_group: HBoxContainer = $Row/RightGroup as HBoxContainer
@onready var _cloud_icon: TextureRect = $Row/RightGroup/SavedGroup/CloudIcon as TextureRect
@onready var _saved_label: Label = $Row/RightGroup/SavedGroup/SavedLabel
@onready var _save_button: Button = %SaveButton
@onready var _settings_button: Button = %SettingsButton

# @AI:VAR popups: files save/load panel and settings panel
@onready var _files: PopupPanel = %Files
@onready var _settings: PopupPanel = %Settings

# @AI:VAR save slots: name + save, then slot pick + load/delete
@onready var _save_name: LineEdit = %SaveName
@onready var _save_action: SaveConfirmButton = %SaveAction
@onready var _save_option: OptionButton = %SaveOption
@onready var _save_load_button: Button = %SaveLoad
@onready var _save_delete: SaveConfirmButton = %SaveDelete

# @AI:VAR settings: resolution, ui zoom, status bar, reset/clear, auto pause, help
@onready var _resolution_option: OptionButton = %ResolutionOption
@onready var _ui_scale_option: OptionButton = %UiScaleOption
@onready var _status_check: CheckBox = %StatusCheck
@onready var _reset_button: Button = %ResetButton
@onready var _clear_button: SaveConfirmButton = %ClearButton
@onready var _auto_pause: CheckBox = %AutoPause
@onready var _help_toggle: Button = %HelpToggle
@onready var _help_box: VBoxContainer = %HelpBox


# @AI:FN =>hud_chrome.gd ; boot hook, @onready nodes are already resolved
func _ready() -> void:
	_apply_style()
	_wire_top()
	_wire_display()
	_wire_actions()
	_wire_save()
	_sync_playback(false)


func set_unsaved(unsaved: bool) -> void:
	var caption := "未保存" if unsaved else "已保存"
	if _saved_label.text == caption:
		return
	var color := HudChromeStyle.COLOR_ACCENT if unsaved else HudChromeStyle.COLOR_GREEN
	_saved_label.text = caption
	_saved_label.add_theme_color_override(&"font_color", color)
	HudChromeStyle.set_icon(_cloud_icon, "cloud", 18, color)


# @AI:BLOCK tags=style,palette,chrome
# @AI:FN <=_ready ; palette, icons, button skins, dividers and popup theme overrides
func _apply_style() -> void:
	_brand_logo.texture = HudChromeStyle.brand_logo(30)
	_brand_logo.stretch_mode = TextureRect.STRETCH_KEEP_CENTERED
	# @AI:WHY FontVariation from the live theme font: bold brand without a shipped font file
	var bold := FontVariation.new()
	bold.base_font = _brand_road.get_theme_font(&"font")
	bold.variation_embolden = 0.55
	_brand_road.add_theme_font_override(&"font", bold)
	_brand_builder.add_theme_font_override(&"font", bold)
	HudChromeStyle.set_icon(_cloud_icon, "cloud", 18, HudChromeStyle.COLOR_GREEN)
	_style_header_button(_files_button, "folder", 10.0)
	_style_header_button(_undo_button, "undo")
	_style_header_button(_redo_button, "redo")
	_style_header_button(_save_button, "save", 10.0)
	_style_header_button(_settings_button, "gear")
	_style_pill()
	_style_hide_button()
	_style_perf_readout()
	_insert_divider(_left_group, _files_button)
	_insert_divider(_left_group, _undo_button)
	_insert_divider(_right_group, _save_button)
	_style_popup(_files)
	_style_popup(_settings)
	_style_line_edit(_save_name)
	_style_option(_save_option)
	_style_option(_resolution_option)
	_style_option(_ui_scale_option)
	_style_check(_status_check)
	_style_check(_auto_pause)
	_style_popup_button(_save_load_button)
	_style_popup_button(_reset_button)
	_style_popup_button(_help_toggle)


# @AI:FN <=_apply_style ; ghost header button with a tinted icon, text colours follow state
func _style_header_button(button: Button, icon_name: String, pad_h: float = 8.0) -> void:
	HudChromeStyle.style_ghost(button, HudChromeStyle.RADIUS_TILE, pad_h, 6.0)
	# @AI:WHY white texture: Button icon_*_color modulates it per state, tinting twice would darken
	HudChromeStyle.set_button_icon(button, icon_name, 18, Color.WHITE)
	button.add_theme_color_override(&"icon_normal_color", HudChromeStyle.COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"icon_hover_color", HudChromeStyle.COLOR_TEXT)
	button.add_theme_color_override(&"icon_pressed_color", HudChromeStyle.COLOR_ACCENT)
	button.add_theme_color_override(&"icon_hover_pressed_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"icon_focus_color", HudChromeStyle.COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"icon_disabled_color", HudChromeStyle.COLOR_DIM.darkened(0.35))
	button.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	button.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_ACCENT)
	button.add_theme_color_override(&"font_hover_pressed_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"font_focus_color", HudChromeStyle.COLOR_TEXT)
	button.add_theme_color_override(&"font_disabled_color", HudChromeStyle.COLOR_DIM.darkened(0.35))
	button.add_theme_font_size_override(&"font_size", 15)


# @AI:FN <=_apply_style ; pill skin plus the orange play tile and the speed buttons
func _style_pill() -> void:
	_pill.add_theme_stylebox_override(&"panel", HudChromeStyle.flat_box(COLOR_PILL_BG, COLOR_PILL_BORDER, 11, 1, 4.0, 4.0))
	HudChromeStyle.style_primary(_play_button, 8, 0.0, 0.0)
	for button in _rates:
		_style_speed_button(button)


# @AI:FN <=_style_pill ; toggle button: pressed state is the active speed tint
func _style_speed_button(button: Button) -> void:
	var blank := Color(0.0, 0.0, 0.0, 0.0)
	button.add_theme_stylebox_override(&"normal", HudChromeStyle.flat_box(blank, blank, HudChromeStyle.RADIUS_SMALL, 0, 8.0, 4.0))
	button.add_theme_stylebox_override(&"hover", HudChromeStyle.flat_box(Color(1.0, 1.0, 1.0, 0.06), blank, HudChromeStyle.RADIUS_SMALL, 0, 8.0, 4.0))
	button.add_theme_stylebox_override(&"pressed", HudChromeStyle.flat_box(COLOR_SPEED_ACTIVE_BG, blank, HudChromeStyle.RADIUS_SMALL, 0, 8.0, 4.0))
	button.add_theme_stylebox_override(&"hover_pressed", HudChromeStyle.flat_box(COLOR_SPEED_ACTIVE_BG, blank, HudChromeStyle.RADIUS_SMALL, 0, 8.0, 4.0))
	button.add_theme_stylebox_override(&"disabled", HudChromeStyle.flat_box(blank, blank, HudChromeStyle.RADIUS_SMALL, 0, 8.0, 4.0))
	button.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())
	button.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_MUTED)
	button.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	button.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_ACCENT)
	button.add_theme_color_override(&"font_hover_pressed_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"font_focus_color", HudChromeStyle.COLOR_MUTED)
	button.add_theme_font_size_override(&"font_size", 14)
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


# @AI:FN <=_apply_style ; hide toggle uses the same ghost skin as the header buttons
func _style_hide_button() -> void:
	HudChromeStyle.style_ghost(hide_button, HudChromeStyle.RADIUS_SMALL, 10.0, 4.0)
	hide_button.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	hide_button.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	hide_button.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_ACCENT)
	hide_button.add_theme_color_override(&"font_hover_pressed_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	hide_button.add_theme_font_size_override(&"font_size", 14)


# @AI:FN <=_apply_style ; flatten the legacy perf pill into plain header text
func _style_perf_readout() -> void:
	perf_readout.add_theme_stylebox_override(&"panel", StyleBoxEmpty.new())
	var label := perf_readout.get_node_or_null("%Label") as Label
	if label != null:
		label.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_DIM)
		label.add_theme_font_size_override(&"font_size", 13)


# @AI:FN <=_apply_style ; one pixel rule inserted right before the anchor button
func _insert_divider(group: HBoxContainer, before: Control) -> void:
	var line := HudChromeStyle.divider(true, HudChromeStyle.COLOR_BORDER)
	group.add_child(line)
	group.move_child(line, before.get_index())


# @AI:FN <=_apply_style ; dark floating panel shared by the files and settings popups
func _style_popup(popup: PopupPanel) -> void:
	popup.add_theme_stylebox_override(&"panel", HudChromeStyle.flat_box(HudChromeStyle.COLOR_PANEL, HudChromeStyle.COLOR_BORDER, 12, 1, 12.0, 12.0))


# @AI:FN <=_apply_style ; slot name field on the dark popup
func _style_line_edit(edit: LineEdit) -> void:
	edit.add_theme_stylebox_override(&"normal", HudChromeStyle.tile_box(HudChromeStyle.RADIUS_SMALL, 10.0, 6.0))
	edit.add_theme_stylebox_override(&"focus", HudChromeStyle.flat_box(HudChromeStyle.COLOR_TILE, HudChromeStyle.COLOR_ACCENT, HudChromeStyle.RADIUS_SMALL, 1, 10.0, 6.0))
	edit.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	edit.add_theme_color_override(&"font_placeholder_color", HudChromeStyle.COLOR_DIM)
	edit.add_theme_color_override(&"caret_color", HudChromeStyle.COLOR_ACCENT)
	edit.add_theme_font_size_override(&"font_size", 14)


# @AI:FN <=_apply_style ; dropdown readable on the dark popup, list menu included
func _style_option(option: OptionButton) -> void:
	option.add_theme_stylebox_override(&"normal", HudChromeStyle.tile_box(HudChromeStyle.RADIUS_SMALL, 10.0, 5.0))
	option.add_theme_stylebox_override(&"hover", HudChromeStyle.flat_box(HudChromeStyle.COLOR_TILE_HOVER, Color(1.0, 1.0, 1.0, 0.08), HudChromeStyle.RADIUS_SMALL, 1, 10.0, 5.0))
	option.add_theme_stylebox_override(&"pressed", HudChromeStyle.flat_box(HudChromeStyle.COLOR_TILE_PRESSED, HudChromeStyle.COLOR_ACCENT, HudChromeStyle.RADIUS_SMALL, 1, 10.0, 5.0))
	option.add_theme_stylebox_override(&"focus", StyleBoxEmpty.new())
	option.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	option.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	option.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_TEXT)
	option.add_theme_color_override(&"font_focus_color", HudChromeStyle.COLOR_TEXT)
	option.add_theme_color_override(&"font_disabled_color", HudChromeStyle.COLOR_DIM)
	option.add_theme_font_size_override(&"font_size", 14)
	option.focus_mode = Control.FOCUS_NONE
	option.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	var menu := option.get_popup()
	menu.add_theme_stylebox_override(&"panel", HudChromeStyle.flat_box(HudChromeStyle.COLOR_PANEL, HudChromeStyle.COLOR_BORDER, 8, 1, 6.0, 6.0))
	menu.add_theme_stylebox_override(&"hover", HudChromeStyle.flat_box(HudChromeStyle.COLOR_ACCENT, HudChromeStyle.COLOR_ACCENT, HudChromeStyle.RADIUS_SMALL, 0, 8.0, 4.0))
	menu.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT)
	menu.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_ON_ACCENT)
	menu.add_theme_font_size_override(&"font_size", 14)


# @AI:FN <=_apply_style ; check box text on the dark popup
func _style_check(check: CheckBox) -> void:
	check.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	check.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	check.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_TEXT)
	check.add_theme_color_override(&"font_hover_pressed_color", HudChromeStyle.COLOR_TEXT)
	check.add_theme_color_override(&"font_focus_color", HudChromeStyle.COLOR_TEXT)
	check.add_theme_font_size_override(&"font_size", 14)
	check.focus_mode = Control.FOCUS_NONE
	check.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND


# @AI:FN <=_apply_style ; plain popup action button in the header tile skin
func _style_popup_button(button: Button) -> void:
	HudChromeStyle.style_tile(button, HudChromeStyle.RADIUS_SMALL, 12.0, 5.0)
	button.add_theme_color_override(&"font_color", HudChromeStyle.COLOR_TEXT_SOFT)
	button.add_theme_color_override(&"font_hover_color", HudChromeStyle.COLOR_TEXT)
	button.add_theme_color_override(&"font_pressed_color", HudChromeStyle.COLOR_ACCENT)
	button.add_theme_color_override(&"font_hover_pressed_color", HudChromeStyle.COLOR_ACCENT_HOVER)
	button.add_theme_color_override(&"font_disabled_color", HudChromeStyle.COLOR_DIM)
	button.add_theme_font_size_override(&"font_size", 14)


# @AI:BLOCK tags=playback,pill,speed
# @AI:FN <=_ready, _on_play_pressed, _on_speed_pressed ; icon and active speed tint, no emit
func _sync_playback(paused: bool) -> void:
	_paused = paused
	HudChromeStyle.set_button_icon(_play_button, "play" if paused else "pause", 18, HudChromeStyle.COLOR_ON_ACCENT)
	_play_button.tooltip_text = "继续交通模拟" if paused else "暂停交通模拟"
	for i in _rates.size():
		_rates[i].set_pressed_no_signal(is_equal_approx(RATES[i], _speed))


# @AI:FN <=play button ; running -> pause at 0.0, paused -> resume at the last rate
func _on_play_pressed() -> void:
	var resume := _paused
	_sync_playback(not resume)
	HudSessionBus.speed_requested.emit(_speed if resume else 0.0)


# @AI:FN <=speed buttons ; pick a rate and resume when paused
func _on_speed_pressed(rate: float) -> void:
	_speed = rate
	_sync_playback(false)
	HudSessionBus.speed_requested.emit(rate)


# @AI:BLOCK tags=wiring,bus,history,popup
# @AI:FN <=_ready ; wire header buttons, popups and the session bus mirrors
func _wire_top() -> void:
	_files_button.pressed.connect(_open_popup.bind(_files, _files_button))
	_save_button.pressed.connect(_open_popup.bind(_files, _save_button))
	_settings_button.pressed.connect(_open_popup.bind(_settings, _settings_button))
	_files.popup_hide.connect(_abort_confirms)
	_files.popup_hide.connect(_release_popup_focus)
	_settings.popup_hide.connect(_clear_button.abort)
	_settings.popup_hide.connect(_release_popup_focus)
	_undo_button.pressed.connect(func() -> void: HudSessionBus.undo_requested.emit())
	_redo_button.pressed.connect(func() -> void: HudSessionBus.redo_requested.emit())
	_play_button.pressed.connect(_on_play_pressed)
	for i in _rates.size():
		_rates[i].pressed.connect(_on_speed_pressed.bind(RATES[i]))
	_auto_pause.toggled.connect(_on_auto_pause_toggled)
	HudSessionBus.history_state_changed.connect(_on_history_state_changed)
	HudSessionBus.status_visible_changed.connect(_on_status_visible_changed)


# @AI:FN <=FilesButton, SaveButton, SettingsButton ; drop the panel under the anchor button
func _open_popup(popup: PopupPanel, anchor: Button) -> void:
	if popup.visible:
		popup.hide()
		return
	popup.reset_size()
	var origin := anchor.get_global_rect().end - Vector2(anchor.size.x, -8)
	var available := get_viewport_rect().size - Vector2(popup.size)
	popup.popup(Rect2i(Vector2i(origin.clamp(Vector2.ZERO, available.max(Vector2.ZERO))), popup.size))


# @AI:FN <=Files/Settings popup_hide ; hidden fields must not keep text focus or key filters alive
func _release_popup_focus() -> void:
	var focus := get_viewport().gui_get_focus_owner()
	if focus is LineEdit or focus is TextEdit:
		focus.release_focus()


# @AI:FN <=HudSessionBus.history_state_changed ; the history stacks own the button state
func _on_history_state_changed(can_undo: bool, can_redo: bool) -> void:
	_undo_button.disabled = not can_undo
	_redo_button.disabled = not can_redo


# @AI:FN <=auto pause check ; the data layer owns the flag
func _on_auto_pause_toggled(on: bool) -> void:
	HudSessionBus.auto_pause_changed.emit(on)


# @AI:BLOCK tags=settings,display,window,scale,status,help
# @AI:FN <=_ready ; resolution presets, ui zoom row and the status check mirror
func _wire_display() -> void:
	for preset in WINDOW_PRESETS:
		_resolution_option.add_item("%d × %d" % [preset.x, preset.y])
	_resolution_option.add_item("全屏")
	_resolution_option.item_selected.connect(_on_resolution_selected)
	sync_resolution()
	# @AI:VAR ui zoom: 100% reproduces the 2560x1440 look, canvas scaled so text stays sharp
	for percent in HudStyle.UI_SCALE_OPTIONS:
		_ui_scale_option.add_item("%d %%" % int(percent))
	_ui_scale_option.select(HudStyle.UI_SCALE_OPTIONS.find(HudStyle.UI_SCALE_PERCENT_DEFAULT))
	_ui_scale_option.item_selected.connect(_on_ui_scale_selected)
	_status_check.toggled.connect(_on_status_check_toggled)
	_help_toggle.pressed.connect(_on_help_toggled)


# @AI:FN <=_ready ; reset layout and the destructive clear flow
func _wire_actions() -> void:
	_reset_button.pressed.connect(func() -> void: HudSessionBus.layout_reset_requested.emit())
	# @AI:VAR clear: destructive, reuses the countdown + yes/no flow of the save delete button
	_clear_button.confirmed.connect(func() -> void: HudSessionBus.clear_requested.emit())


# @AI:FN <=ui scale dropdown ; the shell rescales the canvas, it owns the zoom percent
func _on_ui_scale_selected(index: int) -> void:
	if index < 0 or index >= HudStyle.UI_SCALE_OPTIONS.size():
		return
	ui_scale_requested.emit(HudStyle.UI_SCALE_OPTIONS[index])


# @AI:FN <=hud.gd:_apply_ui_scale_percent ; mirror the zoom row without triggering a change
func set_ui_scale_percent(percent: float) -> void:
	if _ui_scale_option == null:
		return
	var clamped := clampf(percent, HudStyle.UI_SCALE_OPTIONS[0], HudStyle.UI_SCALE_OPTIONS[HudStyle.UI_SCALE_OPTIONS.size() - 1])
	var best := 0
	for i in HudStyle.UI_SCALE_OPTIONS.size():
		if absf(HudStyle.UI_SCALE_OPTIONS[i] - clamped) < absf(HudStyle.UI_SCALE_OPTIONS[best] - clamped):
			best = i
	_ui_scale_option.select(best)


# @AI:FN <=resolution dropdown ; resize + centre, the last entry is full screen
func _on_resolution_selected(index: int) -> void:
	var window := get_window()
	if index >= WINDOW_PRESETS.size():
		window.mode = Window.MODE_FULLSCREEN
		sync_resolution()
		return
	if window.mode != Window.MODE_WINDOWED:
		window.mode = Window.MODE_WINDOWED
	var target := WINDOW_PRESETS[index]
	DisplayServer.window_set_size(target)
	var screen := DisplayServer.screen_get_size()
	DisplayServer.window_set_position((screen - target) / 2)
	sync_resolution()


# @AI:FN <=_wire_display, window size_changed ; mirror the live window size
func sync_resolution() -> void:
	if _resolution_option == null:
		return
	if get_window().mode == Window.MODE_FULLSCREEN:
		_resolution_option.select(WINDOW_FULLSCREEN_INDEX)
		return
	var window_size := DisplayServer.window_get_size()
	for i in WINDOW_PRESETS.size():
		var preset := WINDOW_PRESETS[i]
		if absi(window_size.x - preset.x) <= WINDOW_MATCH_TOLERANCE and absi(window_size.y - preset.y) <= WINDOW_MATCH_TOLERANCE:
			_resolution_option.select(i)
			return
	_resolution_option.select(-1)


# @AI:FN <=status check ; emit the intent, then ask the shell to persist the layout
func _on_status_check_toggled(on: bool) -> void:
	if _is_syncing:
		return
	HudSessionBus.status_visible_changed.emit(on)
	persist_layout_requested.emit()


# @AI:FN <=HudSessionBus.status_visible_changed ; mirror the check, persistence stays in the shell
func _on_status_visible_changed(on: bool) -> void:
	_is_syncing = true
	_status_check.set_pressed_no_signal(on)
	_is_syncing = false


# @AI:FN <=help toggle ; fold the shortcut cheatsheet in and out
func _on_help_toggled() -> void:
	_help_box.visible = _help_toggle.button_pressed
	_settings.reset_size.call_deferred()


# @AI:BLOCK tags=save.slot,storage
# @AI:FN <=_ready ; adopt the scene slot block, then wire its confirm flows
func _wire_save() -> void:
	# @AI:VAR save/overwrite: plain save commits at once, overwrite asks for the confirm flow
	_save_action.confirmed.connect(_on_save_pressed)
	_save_option.item_selected.connect(_on_save_option_selected)
	_save_load_button.pressed.connect(_on_load_pressed)
	# @AI:VAR delete: countdown then yes/no, the first click never deletes
	_save_delete.confirmed.connect(_on_slot_delete_pressed)


# @AI:FN <=hud.gd:set_save_slots ; rebuild the dropdown and mirror the selected slot
func set_save_slots(slots: Array[SaveSlot], select_index: int = -1) -> void:
	_abort_confirms()
	_is_syncing = true
	_slots = slots
	_save_option.clear()
	_save_option.add_item("+ 新建存档位")
	for slot in _slots:
		_save_option.add_item(slot.name)
		_save_option.set_item_tooltip(_save_option.item_count - 1, "档位 %d · %d 节点 %d 路段" % [slot.index, slot.node_count, slot.edge_count])
	_save_option.select(_slot_position(select_index))
	_is_syncing = false
	_refresh_save_buttons()


# @AI:FN <=set_save_slots ; dropdown position of a slot id, 0 for the create entry
func _slot_position(slot_index: int) -> int:
	for i in _slots.size():
		if _slots[i].index == slot_index:
			return i + 1
	return 0


# @AI:FN <=_on_save_pressed, _on_load_pressed, _on_slot_delete_pressed, _refresh_save_buttons ; 0 = create entry
func _selected_slot_index() -> int:
	var position := _save_option.selected
	if position <= 0 or position > _slots.size():
		return 0
	return _slots[position - 1].index


# @AI:FN <=_on_save_option_selected ; the picked slot row, null on the create entry
func _selected_slot() -> SaveSlot:
	var slot_index := _selected_slot_index()
	if slot_index <= 0:
		return null
	for slot in _slots:
		if slot.index == slot_index:
			return slot
	return null


# @AI:FN <=set_save_slots, _on_save_option_selected ; an existing slot swaps save to overwrite
func _refresh_save_buttons() -> void:
	if _save_action == null:
		return
	var has_slot := _selected_slot_index() > 0
	_save_action.set_action("覆盖" if has_slot else "保存", has_slot)
	_save_load_button.disabled = not has_slot
	_save_delete.set_enabled(has_slot)
	if not has_slot:
		_abort_confirms()


# @AI:FN <=_save_action confirmed ; new slot commits at once, overwrite only after yes
func _on_save_pressed() -> void:
	if _is_syncing:
		return
	HudSessionBus.save_requested.emit(_selected_slot_index(), _save_name.text.strip_edges())


# @AI:FN <=load button ; main rebuilds graph + defaults + camera + gates
func _on_load_pressed() -> void:
	if _is_syncing:
		return
	var slot_index := _selected_slot_index()
	if slot_index > 0:
		HudSessionBus.load_requested.emit(slot_index)


# @AI:FN <=_save_delete confirmed ; main erases the section once the user pressed yes
func _on_slot_delete_pressed() -> void:
	if _is_syncing:
		return
	var slot_index := _selected_slot_index()
	if slot_index > 0:
		HudSessionBus.slot_delete_requested.emit(slot_index)


# @AI:FN <=set_save_slots, _on_save_option_selected, _refresh_save_buttons, files popup_hide ; drop pending confirms
func _abort_confirms() -> void:
	if _save_action != null:
		_save_action.abort()
	if _save_delete != null:
		_save_delete.abort()


# @AI:FN <=slot dropdown ; switching slots aborts pending confirms and mirrors the base name
func _on_save_option_selected(_position: int) -> void:
	if _is_syncing:
		return
	_abort_confirms()
	var slot := _selected_slot()
	# @AI:WHY base name only: the date suffix is storage metadata, editing it back in would stack dates
	_save_name.text = slot.name.get_slice(SaveSlot.NAME_SEPARATOR, 0).strip_edges() if slot != null else ""
	_refresh_save_buttons()
