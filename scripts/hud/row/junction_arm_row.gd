class_name JunctionArmRow
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_arm_row|extends=HBoxContainer|deps=scenes/hud/rows/junction_arm_row.tscn|callers=junction_page.gd|risk=2
#@ai:tags=hud,junction.arm,widgets,row,scene,arm.check
# @AI:INVARIANT widgets come from the row scene once per edge set; values refresh in place

# @AI:VAR row widgets, resolved from the row scene
@onready var check: CheckBox = %Check
@onready var title: Label = %Title
@onready var lateral: DragNumber = %Lateral
@onready var slide: DragNumber = %Slide

# @AI:VAR row face side
var at_b := false
