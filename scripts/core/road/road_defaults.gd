class_name RoadDefaults
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=new_road_defaults|deps=road_edge.gd:Param|callers=main.gd,road_graph.gd|risk=1
#@ai:tags=defaults,param,config
# @AI:INVARIANT mirrors RoadEdge defaults; new edges copy these values at creation

# @AI:VAR shared defaults: also drive HUD values when nothing is selected
var width := RoadEdge.DEFAULT_WIDTH
var sidewalk_left := RoadEdge.DEFAULT_SIDEWALK
var sidewalk_right := RoadEdge.DEFAULT_SIDEWALK
var stop_solid := RoadEdge.DEFAULT_STOP_SOLID
var vertical_curve_a := 0.0
var vertical_curve_b := 0.0


# @AI:FN <=main.gd default slider edits ; RoadEdge.Param keeps one param vocabulary
func set_param(param: int, value: float) -> void:
	match param:
		RoadEdge.Param.WIDTH:
			width = value
		RoadEdge.Param.SIDEWALK_LEFT:
			sidewalk_left = value
		RoadEdge.Param.SIDEWALK_RIGHT:
			sidewalk_right = value
		RoadEdge.Param.STOP_SOLID:
			stop_solid = value
		RoadEdge.Param.VERTICAL_CURVE_A:
			vertical_curve_a = maxf(0.0, value)
		RoadEdge.Param.VERTICAL_CURVE_B:
			vertical_curve_b = maxf(0.0, value)


# @AI:FN <=main.gd HUD push ; safe for unknown params
func get_param(param: int) -> float:
	match param:
		RoadEdge.Param.WIDTH:
			return width
		RoadEdge.Param.SIDEWALK_LEFT:
			return sidewalk_left
		RoadEdge.Param.SIDEWALK_RIGHT:
			return sidewalk_right
		RoadEdge.Param.STOP_SOLID:
			return stop_solid
		RoadEdge.Param.VERTICAL_CURVE_A:
			return vertical_curve_a
		RoadEdge.Param.VERTICAL_CURVE_B:
			return vertical_curve_b
	return 0.0


# @AI:FN <=RoadGraph.add_edge ; independent copy per edge
func copy() -> RoadDefaults:
	var result := RoadDefaults.new()
	result.width = width
	result.sidewalk_left = sidewalk_left
	result.sidewalk_right = sidewalk_right
	result.stop_solid = stop_solid
	result.vertical_curve_a = vertical_curve_a
	result.vertical_curve_b = vertical_curve_b
	return result


# @AI:FN <=SessionSnapshot.apply_to ; in-place write keeps the scene reference valid
func copy_from(other: RoadDefaults) -> void:
	if other == null:
		return
	width = other.width
	sidewalk_left = other.sidewalk_left
	sidewalk_right = other.sidewalk_right
	stop_solid = other.stop_solid
	vertical_curve_a = other.vertical_curve_a
	vertical_curve_b = other.vertical_curve_b


# @AI:FN <=SessionSnapshot.to_dict ; six floats, no nesting
func to_dict() -> Dictionary:
	return {
		"width": width,
		"sidewalk_left": sidewalk_left,
		"sidewalk_right": sidewalk_right,
		"stop_solid": stop_solid,
		"vertical_curve_a": vertical_curve_a,
		"vertical_curve_b": vertical_curve_b,
	}


# @AI:FN <=SessionSnapshot.from_dict ; clamped so a stale file cannot inject a zero-width road
static func from_dict(data: Dictionary) -> RoadDefaults:
	var result := RoadDefaults.new()
	if data.is_empty():
		return result
	result.width = clampf(float(data.get("width", RoadEdge.DEFAULT_WIDTH)), 1.0, 80.0)
	result.sidewalk_left = clampf(float(data.get("sidewalk_left", RoadEdge.DEFAULT_SIDEWALK)), 0.0, 20.0)
	result.sidewalk_right = clampf(float(data.get("sidewalk_right", RoadEdge.DEFAULT_SIDEWALK)), 0.0, 20.0)
	result.stop_solid = clampf(float(data.get("stop_solid", RoadEdge.DEFAULT_STOP_SOLID)), 0.0, 200.0)
	result.vertical_curve_a = maxf(0.0, float(data.get("vertical_curve_a", 0.0)))
	result.vertical_curve_b = maxf(0.0, float(data.get("vertical_curve_b", 0.0)))
	return result
