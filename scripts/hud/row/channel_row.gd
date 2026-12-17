class_name ChannelRowItem
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_channel_row|extends=HBoxContainer|deps=scenes/hud/rows/channel_row.tscn|callers=junction_page.gd|risk=1
#@ai:tags=hud,junction.channelization,row,scene

# @AI:VAR row widgets, resolved from the row scene
@onready var check: CheckBox = %Check
@onready var title: Label = %Title
@onready var lane: DragNumber = %Lane
@onready var taper: DragNumber = %Taper
@onready var island: DragNumber = %Island
