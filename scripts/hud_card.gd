class_name HudCard
extends RefCounted

#@ai:role=hud_card_handle|deps=none|callers=hud_base.gd|risk=1
#@ai:tags=hud,card,header,scroll,collapse,persist
# @AI:WHY plain data handle: the card tree lives in hud_base, this only carries its parts


# @AI:VAR persistence key, also the ConfigFile section name
var id := ""

var panel: PanelContainer
var header: HBoxContainer
var scroll: ScrollContainer
var content: VBoxContainer
var collapse_button: Button

# @AI:VAR collapsed cards keep their header so the user can reopen them
var collapsed := false
