class_name SignalLaneRow
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_lane_row|extends=HBoxContainer|deps=scenes/hud/rows/signal_lane_row.tscn|callers=signal_page.gd|risk=1
#@ai:tags=hud,signal,lane,row,scene,mode,lamp,wait.area
# @AI:WHY row scene: info title + optional wait details, lamp cell and mode dropdown stay in the tscn

# @AI:VAR row widgets, resolved from the row scene
@onready var title: Label = %Title
@onready var details: Label = %Details
@onready var lamp: Label = %Lamp
@onready var mode: OptionButton = %Mode
