class_name PropContext
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=prop_generation_context|deps=road_edge.gd,curve_sample.gd,sidewalk_prop_settings.gd|callers=prop_generator.gd,tree_prop_generator.gd,sidewalk_prop_builder.gd|risk=2
#@ai:tags=prop,context,edge,curve,settings,node.band,junction.prop
# @AI:INVARIANT settings is the resolved record: edge/node override when present, else the global one
# @AI:INVARIANT curve is the same sample the sidewalk mesh used: props follow the visible ribbon
# @AI:INVARIANT node_id >= 0 means edge and curve are null and bands is the only geometry source

# @AI:VAR one edge per generate() call; node_id -1 selects the edge path
var edge_id := 0
var node_id := -1

# @AI:VAR resolved inputs: never null for a running generator
var edge: RoadEdge
var curve: CurveSample
var settings: SidewalkPropSettings

# @AI:VAR node sidewalk bands as flat pairs [inner0, outer0, inner1, outer1, ...]; empty for an edge
var bands: Array[PackedVector3Array] = []

# Only actual transitions end with two ordered sidewalk pairs. Corners have no side.
var has_transition := false
