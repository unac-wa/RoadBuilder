class_name GraphAdjacency
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=graph_adjacency|deps=road_edge.gd|callers=road_graph.gd|risk=3
#@ai:tags=adjacency,incident,degree,neighbour,cache,lazy.rebuild
# @AI:INVARIANT the cache is rebuilt from the live edge map only after invalidate()
# @AI:HAZARD every topology mutation must call invalidate: a stale cache hides a fresh edge
# @AI:WHY edges is passed in: the cache never owns the container, one graph keeps one edge map

# @AI:VAR nid -> incident edge ids; rebuilt lazily after invalidate()
var _incident: Dictionary[int, PackedInt32Array] = {}
var _dirty := true


# @AI:FN <=road_graph.gd:add_edge,remove_edge,remove_node,weld_node,clear,rebuild ; marks the cache stale
func invalidate() -> void:
	_dirty = true


# @AI:BLOCK tags=adjacency,query,duplicate.guard
# @AI:FN <=road_graph.gd:edge_between ; first edge joining both nodes, -1 when none
func edge_between(edges: Dictionary[int, RoadEdge], a: int, b: int) -> int:
	_ensure(edges)
	for eid in _incident.get(a, PackedInt32Array()):
		if edges[eid].has_node(b):
			return eid
	return -1


# @AI:FN <=road_graph.gd:incident_edges ; cached adjacency lookup
func incident_edges(edges: Dictionary[int, RoadEdge], node_id: int) -> PackedInt32Array:
	_ensure(edges)
	return _incident.get(node_id, PackedInt32Array())


# @AI:FN <=road_graph.gd:degree ; degree<3 => pass-through/dead-end
func degree(edges: Dictionary[int, RoadEdge], node_id: int) -> int:
	_ensure(edges)
	return _incident.get(node_id, PackedInt32Array()).size()


# @AI:FN <=edge_between, incident_edges, degree ; one O(E) pass after a topology change
func _ensure(edges: Dictionary[int, RoadEdge]) -> void:
	if not _dirty:
		return
	_dirty = false
	_incident.clear()
	for eid in edges:
		var edge: RoadEdge = edges[eid]
		_append(edge.a, eid)
		if edge.b != edge.a:
			_append(edge.b, eid)


# @AI:FN <=_ensure ; packed arrays are value types, so append then store back
func _append(nid: int, eid: int) -> void:
	var bucket: PackedInt32Array = _incident.get(nid, PackedInt32Array())
	bucket.append(eid)
	_incident[nid] = bucket
