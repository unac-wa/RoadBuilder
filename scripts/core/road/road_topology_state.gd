class_name RoadTopologyState
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_topology_state|extends=none|deps=road_graph.gd,road_edge.gd,curve_sample.gd|next=road_topology_geom.gd|risk=4
#@ai:tags=topology,split,junction.auto,merge,stub,absorb,weld,constants

const MIN_SPLIT_OFFSET := 2.0
const MERGE_RADIUS := 0.75
const CANDIDATE_MARGIN := 30.0
const PARALLEL_EPS := 0.0001
const MIN_SEGMENT_LENGTH := 0.0001

# @AI:VAR auto junction cleanup: a split half shorter than this stops being a road
const SHORT_STUB_LENGTH := 12.0
# @AI:VAR junction splits hug the face: the leftover sliver is pruned right after
const MIN_STUB_SPLIT_OFFSET := 0.5
# @AI:VAR junction welding: nodes closer than this collapse before a junction is made
const AUTO_WELD_RADIUS := 2.0
# @AI:VAR junction arm absorption: arms shorter than half width + pad are hidden by the body
const JUNCTION_ARM_PAD := 3.0
const ABSORB_PASSES := 4
# @AI:VAR mirrors road_mesh_base.TRIM_MAX_RATIO: a trim pinned to the clamp is a full-body arm
const JUNCTION_TRIM_CLAMP := 0.45

# @AI:VAR graph + providers: curve_source(eid) -> CurveSample; candidate_source(a, b, margin) -> edge ids
var graph: RoadGraph
var _curve_source: Callable
var _candidate_source: Callable
