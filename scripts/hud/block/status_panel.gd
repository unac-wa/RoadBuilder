class_name HudStatusPanel
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_status_panel|extends=HudBlock|deps=block_base.gd,hud_style.gd|callers=hud.gd|risk=1
#@ai:tags=hud,status,pill,info,flash,layout
# @AI:INVARIANT read only block: it renders HudSessionBus text and never writes data
# @AI:WHY mouse ignore: the pill floats over the 3D view, clicks must reach the tools
# @AI:WHY scene bound: status_panel.tscn owns the panel skin and the hint label

# @AI:VAR single line hint label, width fixed so the pill never jitters
@onready var _label: Label = %Label

# @AI:VAR flash tween and last mirrored text keep identical pushes from re-triggering
var _tween: Tween
var _last := ""


# @AI:BLOCK tags=build,status
# @AI:FN <=attach ; the scene supplies the chrome, only the session bus stays here
func build() -> void:
	HudSessionBus.info_changed.connect(_on_info)
	HudSessionBus.status_visible_changed.connect(_on_visible)


# @AI:FN <=HudSessionBus.info_changed ; status text + accent flash on real changes
func _on_info(text: String) -> void:
	if text == _last:
		return
	_last = text
	_label.text = text
	call_deferred("layout", hud.hud_view_size())
	_pulse()


# @AI:FN <=HudSessionBus.status_visible_changed ; hide or show the pill, text keeps flowing
func _on_visible(on: bool) -> void:
	visible = on
	if on:
		layout(hud.hud_view_size())


# @AI:FN <=_on_info ; brief accent flash so status changes are noticed
func _pulse() -> void:
	if not visible:
		return
	if _tween != null and _tween.is_valid():
		_tween.kill()
	modulate = HudStyle.COLOR_ACCENT_HOVER
	_tween = create_tween()
	_tween.tween_property(self, "modulate", Color.WHITE, HudStyle.STATUS_FLASH_TIME)


# @AI:FN <=hud.gd:_layout_floats ; top centred inside the free strip above the cards
func layout(view: Vector2) -> void:
	if not visible:
		return
	size = get_combined_minimum_size()
	position = Vector2((view.x - size.x) * 0.5, HudStyle.STACK_OFFSET.y)
