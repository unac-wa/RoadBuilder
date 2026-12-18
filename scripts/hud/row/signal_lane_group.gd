class_name SignalLaneGroup
extends VBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_lane_group|extends=VBoxContainer|deps=scenes/hud/rows/signal_lane_group.tscn|callers=signal_page.gd|risk=1
#@ai:tags=hud,signal,lane,group,heading,row.scene

# @AI:VAR road heading, text pushed per lane layout
@onready var heading: Label = %Heading
