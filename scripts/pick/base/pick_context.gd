class_name PickContext
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=pick_context|deps=road_graph.gd,road_mesh_builder.gd|callers=pick_target.gd,eyedropper_tool.gd,road_pick_target.gd|risk=1
#@ai:tags=pick,context,scene,readonly
# @AI:INVARIANT read-only view: a target must never mutate graph or builder
# @AI:INVARIANT null members mean the scene is not ready: targets must return a miss

# @AI:VAR scene access shared by every probe; owned by EyedropperTool
var graph: RoadGraph
var builder: RoadMeshBuilder


# @AI:FN <=eyedropper_tool.gd:setup
func _init(p_graph: RoadGraph = null, p_builder: RoadMeshBuilder = null) -> void:
	graph = p_graph
	builder = p_builder
