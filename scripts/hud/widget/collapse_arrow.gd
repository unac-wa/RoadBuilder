class_name CollapseArrow
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=collapse_arrow|deps=none|callers=hud_base.gd|risk=1
#@ai:tags=section,collapse,arrow,draw
# @AI:WHY drawn triangle: the default font may lack triangle glyphs, and this stays crisp

# @AI:VAR expanded = points down (open), collapsed = points right
var expanded := true
var tint := Color(0.52, 0.52, 0.55)



# @AI:FN engine enter tree ; fixed grip size, pure decoration
func _ready() -> void:
	custom_minimum_size = Vector2(12.0, 12.0)
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	size_flags_vertical = Control.SIZE_SHRINK_CENTER


# @AI:FN <=header press ; repaint for the new direction
func set_expanded(value: bool) -> void:
	expanded = value
	queue_redraw()


# @AI:FN engine draw ; small solid triangle
func _draw() -> void:
	var center := size * 0.5
	var points: PackedVector2Array
	if expanded:
		points = PackedVector2Array([
			center + Vector2(-4.0, -2.0),
			center + Vector2(4.0, -2.0),
			center + Vector2(0.0, 3.0),
		])
	else:
		points = PackedVector2Array([
			center + Vector2(-2.0, -4.0),
			center + Vector2(-2.0, 4.0),
			center + Vector2(3.0, 0.0),
		])
	draw_colored_polygon(points, tint)
