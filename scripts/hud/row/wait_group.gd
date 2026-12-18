class_name WaitGroup
extends VBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_wait_group|extends=VBoxContainer|deps=scenes/hud/rows/wait_group.tscn|callers=junction_page.gd|risk=1
#@ai:tags=hud,junction.wait.area,group,heading,row.scene

# @AI:VAR road heading, text pushed per wait lane layout
@onready var heading: Label = %Heading
