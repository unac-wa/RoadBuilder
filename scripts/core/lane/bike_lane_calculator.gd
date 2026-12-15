class_name BikeLaneCalculator
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=bike_lane_calculator|deps=none|callers=road_edge.gd,hud_editor.gd|risk=2
#@ai:tags=bike.lane,width,offset,auto.layout
# @AI:INVARIANT lateral is +left of a->b; the road spans [-W/2,+W/2]
# @AI:INVARIANT the lane group spans [offset-T/2, offset+T/2]
# @AI:INVARIANT side space below MIN_BIKE_WIDTH yields 0: that side gets no bike lane
# @AI:INVARIANT no upper cap: the whole spare side space belongs to the bike lane

# @AI:VAR minimum usable one-way bike lane width in metres
const MIN_BIKE_WIDTH := 1.0


# @AI:FN <=road_edge, HUD ; x = left width, y = right width in metres
static func compute(road_width: float, group_total_width: float, group_offset: float) -> Vector2:
	# @AI:WHY side space is pure in (road_width, group_total_width): compute once for both sides
	var side := _side_space(road_width, group_total_width)
	return Vector2(_fit(side - group_offset), _fit(side + group_offset))


# @AI:FN <=compute ; spare space on the left of the lane group, 0 when unusable
static func left_width(road_width: float, group_total_width: float, group_offset: float) -> float:
	return _fit(_side_space(road_width, group_total_width) - group_offset)


# @AI:FN <=compute ; spare space on the right of the lane group, 0 when unusable
static func right_width(road_width: float, group_total_width: float, group_offset: float) -> float:
	return _fit(_side_space(road_width, group_total_width) + group_offset)


# @AI:FN <=left_width, right_width, compute ; space on each side between the lane group and the curb
static func _side_space(road_width: float, group_total_width: float) -> float:
	return (maxf(0.0, road_width) - maxf(0.0, group_total_width)) * 0.5


# @AI:FN <=left_width, right_width, compute ; below min means no bike lane on that side
static func _fit(space: float) -> float:
	if space < MIN_BIKE_WIDTH:
		return 0.0
	return space
