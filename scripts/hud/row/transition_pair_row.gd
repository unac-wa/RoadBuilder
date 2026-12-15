class_name TransitionPairRowItem
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_transition_pair_row|extends=HBoxContainer|deps=scenes/hud/rows/transition_pair_row.tscn|callers=junction_page.gd|risk=1
#@ai:tags=hud,transition.median,pairing,row,scene

# @AI:VAR row widgets, resolved from the row scene
@onready var title: Label = %Title
@onready var option: OptionButton = %Option
