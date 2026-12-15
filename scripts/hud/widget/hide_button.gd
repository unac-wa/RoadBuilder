class_name HudHideButton
extends Button

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_hide_button|extends=Button|deps=hud_style.gd|callers=hud.gd,hud.tscn|risk=1
#@ai:tags=hud,hide,strip,toggle,self.managed
# @AI:INVARIANT hidden state keeps one slim restore strip at the left edge


# @AI:FN <=hud.gd:_set_hud_hidden ; swap between the full button and the edge strip
func set_hidden_visual(hidden: bool) -> void:
	text = "显" if hidden else "隐藏"
	custom_minimum_size = HudStyle.HIDE_STRIP_SIZE if hidden else HudStyle.HIDE_BUTTON_SIZE
	size = HudStyle.HIDE_STRIP_SIZE if hidden else HudStyle.HIDE_BUTTON_SIZE
	position = HudStyle.HIDE_STRIP_POSITION if hidden else HudStyle.STACK_OFFSET
	modulate = Color(1.0, 1.0, 1.0, 0.55) if hidden else Color.WHITE
