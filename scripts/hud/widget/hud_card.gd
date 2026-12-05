class_name HudCard
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_card_handle|deps=none|callers=hud_base.gd|risk=1
#@ai:tags=hud,card,header,scroll,collapse,persist
# @AI:WHY plain data handle: the card tree lives in hud_base, this only carries its parts


# @AI:VAR persistence key, also the ConfigFile section name
var id := ""

# @AI:VAR card parts: filled by hud_base._adopt_card from the card scenes, null before that
var panel: PanelContainer
var header: HBoxContainer
var scroll: ScrollContainer
var content: VBoxContainer
var collapse_button: Button

# @AI:VAR collapsed cards keep their header so the user can reopen them
var collapsed := false
