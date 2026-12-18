class_name SignalPhaseRowItem
extends VBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_phase_row|extends=VBoxContainer|deps=scenes/hud/rows/signal_phase_row.tscn,drag_number.gd|callers=signal_page.gd|risk=1
#@ai:tags=hud,signal,phase,row,timing,clipboard,scene
# @AI:WHY row scene: one phase row owns its timing fields and actions, the page binds them

# @AI:VAR row widgets, resolved from the row scene
@onready var red: DragNumber = %Red
@onready var yellow: DragNumber = %Yellow
@onready var green: DragNumber = %Green
@onready var copy: Button = %Copy
@onready var paste: Button = %Paste
@onready var save: Button = %Save
@onready var save_plan: Button = %SavePlan


# @AI:FN <=signal_page.gd ; finish typing before an action reads committed numbers
func finish_input() -> void:
	for field in [red, yellow, green]:
		if field.has_focus():
			field.release_focus()
