class_name MarkingPickRow
extends HBoxContainer

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=marking_pick_row|extends=HBoxContainer|deps=none|callers=marking_page.gd,junction_markings.gd|risk=1
#@ai:tags=hud,marking,row,template,picker,remove
# @AI:INVARIANT option index == RoadEdge.MarkingForm / MarkingPattern / MarkingColor
# @AI:WHY template scene: the page only fills items and wires signals, never sizes or themes a row

# @AI:VAR pickers: form expands, pattern and colour keep their fixed width from marking_row.tscn
@onready var form: OptionButton = %Form  # @AI:SIG connect=marking_page.gd:_on_form_selected,junction_markings.gd:_on_form_selected
@onready var pattern: OptionButton = %Pattern  # @AI:SIG connect=marking_page.gd:_on_pattern_selected,junction_markings.gd:_on_pattern_selected
@onready var color: OptionButton = %Color  # @AI:SIG connect=marking_page.gd:_on_color_selected,junction_markings.gd:_on_color_selected

# @AI:VAR remove: junction rows only, hidden by the road page
@onready var remove: Button = %Remove  # @AI:SIG connect=junction_markings.gd:_on_remove_pressed
