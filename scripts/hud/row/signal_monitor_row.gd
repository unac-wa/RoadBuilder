class_name SignalMonitorRowItem
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_monitor_row|extends=HBoxContainer|deps=scenes/hud/rows/signal_monitor_row.tscn|callers=signal_page.gd|risk=1
#@ai:tags=hud,signal,monitor,row,scene,color.cache
# @AI:WHY row scene: a live monitor row is one node title plus one lamp state label

# @AI:VAR applied colour cache: a same-colour override still reshapes and redraws the label
var title_color := Color(-1.0, -1.0, -1.0, -1.0)
var status_color := Color(-1.0, -1.0, -1.0, -1.0)

# @AI:VAR row widgets, resolved from the row scene
@onready var title: Label = %Title
@onready var status: Label = %Status
