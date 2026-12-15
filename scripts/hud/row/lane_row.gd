class_name LaneRowItem
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_lane_row|extends=HBoxContainer|deps=lane_page.gd|callers=lane_page.gd|risk=1
#@ai:tags=hud,lane,row,template,pool,delete,arrow

@onready var remove_button: Button = %RemoveButton
@onready var lane_button: Button = %LaneButton
@onready var arrow_option: OptionButton = %ArrowOption
