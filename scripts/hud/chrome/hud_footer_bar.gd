class_name HudFooterBar
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_footer_bar|extends=HudBlock|deps=block_base.gd,hud_chrome_style.gd,hud_style.gd,session_bus.gd|callers=hud_chrome.gd,hud.gd|risk=1
#@ai:tags=hud,chrome,footer,status,hint,scalebar,info,keyboard
# @AI:INVARIANT read only: renders HudSessionBus text and never writes data
# @AI:INVARIANT anchored full width: layout() is a no-op
# @AI:WHY footer absorbs status_panel: hints, status text and scale share one strip

# @AI:VAR hint icons: 16px muted glyphs tinted by HudChromeStyle
const HINT_ICON_SIZE := 16
const HINT_ICON_COLOR := Color("#9aa3ad")

# @AI:VAR scale bar: draws the sample 94x12 scale line with end and middle ticks
class ScaleBar:
	extends Control

	const TICK_HALF := 4.0
	const LINE_WIDTH := 1.5
	const BAR_COLOR := Color("#c4ccd3")

	# @AI:FN <=scene ready ; one horizontal line plus left, middle and right ticks
	func _draw() -> void:
		var end := size.x - 1.0
		var mid := end * 0.5
		var y := size.y * 0.5
		draw_line(Vector2(0.0, y), Vector2(end, y), BAR_COLOR, LINE_WIDTH, true)
		draw_line(Vector2(0.0, y - TICK_HALF), Vector2(0.0, y + TICK_HALF), BAR_COLOR, LINE_WIDTH, true)
		draw_line(Vector2(mid, y - TICK_HALF), Vector2(mid, y + TICK_HALF), BAR_COLOR, LINE_WIDTH, true)
		draw_line(Vector2(end, y - TICK_HALF), Vector2(end, y + TICK_HALF), BAR_COLOR, LINE_WIDTH, true)

# @AI:VAR scene widgets: centred status text, scale bar control and hint icons
@onready var _label: Label = %InfoLabel
@onready var _scale_bar: Control = %ScaleBar
@onready var _zoom_icon: TextureRect = %ZoomIcon
@onready var _pan_icon: TextureRect = %PanIcon
@onready var _tab_hint: Label = $Bar/HideHint/HideLabel

# @AI:VAR flash tween and last mirrored text keep identical pushes from re-triggering
var _tween: Tween
var _last := ""


# @AI:FN <=scene ready ; attach the scale bar painter and tint the hint icons
func _ready() -> void:
	_label.max_lines_visible = 1
	_scale_bar.set_script(ScaleBar)
	_scale_bar.queue_redraw()
	HudChromeStyle.set_icon(_zoom_icon, "mouse", HINT_ICON_SIZE, HINT_ICON_COLOR)
	HudChromeStyle.set_icon(_pan_icon, "hand", HINT_ICON_SIZE, HINT_ICON_COLOR)


# @AI:BLOCK tags=build,status,flash
# @AI:FN <=attach ; the scene supplies the chrome, only the session bus stays here
func build() -> void:
	HudSessionBus.info_changed.connect(_on_info)
	HudSessionBus.status_visible_changed.connect(_on_visible)
	HudBuildBus.readout_changed.connect(_on_build_readout)
	HudBuildBus.readout_hidden.connect(_reset_tab_hint)


func _on_build_readout(_level: int, _caption: String, _marker: Vector2, guides: Dictionary) -> void:
	_tab_hint.text = "切换尺寸" if guides.get("editing_dimensions", false) else "隐藏界面"


func _reset_tab_hint() -> void:
	_tab_hint.text = "隐藏界面"


# @AI:FN <=HudSessionBus.info_changed ; status text, tooltip and accent flash on real changes
func _on_info(text: String) -> void:
	if text == _last:
		return
	_last = text
	# @AI:WHY single-line footer: flatten multi-line hints, full text stays in the tooltip
	_label.text = text.replace("\n", "  ·  ")
	_label.tooltip_text = text
	_pulse()


# @AI:FN <=HudSessionBus.status_visible_changed ; hide or show the strip, text keeps flowing
func _on_visible(on: bool) -> void:
	visible = on


# @AI:FN <=_on_info ; brief accent flash on the status text so changes are noticed
func _pulse() -> void:
	if not visible:
		return
	if _tween != null and _tween.is_valid():
		_tween.kill()
	# @AI:WHY label only: flashing the whole footer would tint hints and scale bar
	_label.modulate = HudStyle.COLOR_ACCENT_HOVER
	_tween = create_tween()
	_tween.tween_property(_label, "modulate", Color.WHITE, HudStyle.STATUS_FLASH_TIME)


# @AI:FN <=hud.gd:_layout_floats ; anchored full width, nothing to position
func layout(_view: Vector2) -> void:
	pass
