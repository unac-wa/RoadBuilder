class_name PedestrianGraph
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=sim.pedestrian_graph|deps=road_graph.gd|callers=crossing_system.gd|risk=2
#@ai:tags=sim,pedestrian,graph,sidewalk,compile
# @AI:SKELETON empty implementation, signature change must sync docs/05_planning/P0-P2细化执行单.md 4.3
# @AI:INVARIANT build only reads RoadGraph; the skeleton compiles no path
# @AI:CONSTRAINT no mesh, no Node

# @AI:VAR _nodes: sidewalk node ids | _links: link pairs, 2 ints per link
var _nodes := PackedInt32Array()
var _links := PackedInt32Array()


# @AI:FN <=RoadGraph read-only ; skeleton stage returns an empty graph
static func build(graph: RoadGraph) -> PedestrianGraph:
	return PedestrianGraph.new()


# @AI:FN =>CrossingSystem ; true while path compile is not implemented
func is_empty() -> bool:
	return _nodes.is_empty() and _links.is_empty()


# @AI:FN =>SaveSlot ; pure data, no Node reference leaks out
# @AI:SCHEMA {nodes: PackedInt32Array, links: PackedInt32Array}
func to_dict() -> Dictionary:
	return {"nodes": _nodes, "links": _links}


# @AI:FN <=SaveSlot ; missing keys fall back to empty columns
static func from_dict(data: Dictionary) -> PedestrianGraph:
	var graph := PedestrianGraph.new()
	graph._nodes = PackedInt32Array(data.get("nodes", PackedInt32Array()))
	graph._links = PackedInt32Array(data.get("links", PackedInt32Array()))
	return graph
