class_name WaitRowItem
extends VBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_wait_row|extends=VBoxContainer|deps=scenes/hud/rows/wait_row.tscn|callers=junction_page.gd|risk=1
#@ai:tags=hud,junction.wait.area,row,scene

# @AI:VAR row widgets, resolved from the row scene
@onready var title: Label = %Title
@onready var kind: OptionButton = %Kind
@onready var length: DragNumber = %Length
@onready var bend: DragNumber = %Bend
@onready var warning: Label = %Warning


# @AI:FN <=junction_page.gd ; closed lanes leave numeric fields read-only
func set_enabled(enabled: bool) -> void:
	length.editable = enabled
	bend.editable = enabled
