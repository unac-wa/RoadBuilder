class_name CrosswalkRowItem
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=crosswalk_row|extends=HBoxContainer|deps=drag_number.gd|callers=junction_markings.gd|risk=1
#@ai:tags=hud,crosswalk,row,template,length,color
# @AI:INVARIANT the row is a template: the page only writes the value and wires the signals
# @AI:WHY template scene: range, step, width and unit stay in crosswalk_row.tscn

# @AI:VAR band length of one arm; range 2..6 m comes from the scene, the page pushes the value
@onready var length_field: DragNumber = %LengthField  # @AI:SIG connect=junction_markings.gd:_on_crosswalk_length_changed

# @AI:VAR colour dropdown, items are filled by the page
@onready var color: OptionButton = %Color  # @AI:SIG connect=junction_markings.gd:_on_crosswalk_color_selected
