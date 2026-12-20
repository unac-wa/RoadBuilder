class_name HudChrome
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_chrome|extends=HudBlock|deps=block_base.gd,hud_chrome_style.gd,hud_top_bar.gd,hud_tool_rail.gd,hud_context_bar.gd,hud_view_bar.gd,hud_action_bar.gd,hud_tool_options.gd,hud_footer_bar.gd|callers=hud.gd,hud.tscn|risk=2
#@ai:tags=hud,chrome,shell,topbar,tool.rail,context,view,action,footer,compat,layout
# @AI:INVARIANT chrome only composes panels and forwards shell calls, panels own their bus wiring
# @AI:INVARIANT shell compatibility API: set_save_slots, set_ui_scale_percent, sync_resolution, hide_slot
# @AI:WHY single chrome scene: replaces the old MainCard tool card and StatusBar without touching inspector

# @AI:VAR child panels: fixed anchors inside the 1920x1080 HUD design space
@onready var top_bar: HudTopBar = $TopBar
@onready var tool_rail: HudToolRail = $ToolRail
@onready var context_bar: HudContextBar = $ContextBar
@onready var view_bar: HudViewBar = $ViewBar
@onready var action_bar: HudActionBar = $ActionBar
@onready var tool_options: HudToolOptions = $ToolOptions
@onready var footer: HudFooterBar = $FooterBar

# @AI:VAR shell handles: mirrored from top bar for hud.gd binding
var hide_slot: HBoxContainer
var hide_button: HudHideButton
var perf_readout: HudPerfReadout


# @AI:FN <=scene ready ; cache the top bar handles and connect shell-facing requests
func _ready() -> void:
	hide_slot = top_bar.hide_slot
	hide_button = top_bar.hide_button
	perf_readout = top_bar.perf_readout
	top_bar.ui_scale_requested.connect(_on_ui_scale_requested)
	top_bar.persist_layout_requested.connect(_on_persist_layout_requested)
	action_bar.elevation_requested.connect(_on_elevation_requested)
	view_bar.set_inspector_open(false)


# @AI:FN <=hud.gd:_attach_blocks ; HudBlock attach hook, children already wired themselves
func build() -> void:
	pass


# @AI:FN <=top_bar.ui_scale_requested ; the shell owns the canvas scale percent
func _on_ui_scale_requested(percent: float) -> void:
	if hud != null and hud.has_method("apply_ui_scale"):
		hud.apply_ui_scale(percent)


# @AI:FN <=top_bar.persist_layout_requested ; the shell owns the layout file
func _on_persist_layout_requested() -> void:
	if hud != null and hud.has_method("persist_layout"):
		hud.persist_layout()


# @AI:FN <=action_bar.elevation_requested ; open the elevation section and keep the button selected until another action
func _on_elevation_requested() -> void:
	if hud != null and hud.has_method("open_section"):
		hud.open_section(RoadHUD.Tab.ELEVATION)
	action_bar.set_elevation_active(true)


# @AI:FN <=hud.gd:_on_inspector_visibility_changed ; follow inspector show/hide in the view bar and action bar
func set_inspector_open(on: bool) -> void:
	view_bar.set_inspector_open(on)
	if not on:
		action_bar.set_elevation_active(false)


# @AI:FN <=hud.gd:set_save_slots ; forward the slot rows to the files popup
func set_save_slots(slots: Array[SaveSlot], select_index: int = -1) -> void:
	top_bar.set_save_slots(slots, select_index)


# @AI:FN <=hud.gd:_apply_ui_scale_percent ; mirror the ui zoom dropdown
func set_ui_scale_percent(percent: float) -> void:
	top_bar.set_ui_scale_percent(percent)


# @AI:FN <=hud.gd:_on_window_resized ; mirror the live window size in settings
func sync_resolution() -> void:
	top_bar.sync_resolution()


# @AI:FN <=hud.gd:_layout_floats ; every panel is anchor-driven, nothing to position
func layout(_view: Vector2) -> void:
	pass
