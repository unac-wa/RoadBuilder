class_name SignalPhaseRowItem
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_phase_row|extends=HBoxContainer|deps=scenes/hud/rows/signal_phase_row.tscn,drag_number.gd|callers=signal_page.gd|risk=1
#@ai:tags=hud,signal,phase,row,timing,clipboard,scene
# @AI:WHY row scene: one phase row owns its three fields and three buttons, the page only binds

# @AI:VAR row widgets, resolved from the row scene
@onready var title: Label = %Title
@onready var red: DragNumber = %Red
@onready var yellow: DragNumber = %Yellow
@onready var green: DragNumber = %Green
@onready var copy: Button = %Copy
@onready var paste: Button = %Paste
@onready var save: Button = %Save
