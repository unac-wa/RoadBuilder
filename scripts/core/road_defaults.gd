class_name RoadDefaults
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=new_road_defaults|deps=road_edge.gd:Param|callers=main.gd,road_graph.gd|risk=1
#@ai:tags=defaults,param,config
# @AI:INVARIANT mirrors RoadEdge defaults; new edges copy these values at creation

# @AI:VAR shared defaults: also drive HUD values when nothing is selected
var width := RoadEdge.DEFAULT_WIDTH
var sidewalk_left := RoadEdge.DEFAULT_SIDEWALK
var sidewalk_right := RoadEdge.DEFAULT_SIDEWALK
var stop_solid := RoadEdge.DEFAULT_STOP_SOLID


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
	return 0.0


# @AI:FN <=RoadGraph.add_edge ; independent copy per edge
func copy() -> RoadDefaults:
	var result := RoadDefaults.new()
	result.width = width
	result.sidewalk_left = sidewalk_left
	result.sidewalk_right = sidewalk_right
	result.stop_solid = stop_solid
	return result
