class_name MeshSnapshot
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_job_snapshot|deps=road_graph.gd,road_edge.gd,node_info.gd,junction_design.gd|callers=road_mesh_base.gd,road_mesh_builder.gd|risk=4
#@ai:tags=mesh,snapshot,thread,read.only,job.scope,junction.design
# @AI:INVARIANT frozen by the main thread in _begin_rebuild, read by every worker, never written after
# @AI:INVARIANT nodes table is complete; edges, incident and transition overrides cover the job scope only
# @AI:HAZARD an out-of-scope edge falls back to the live RoadEdge: the main thread must not edit it mid-job
# @AI:WHY copy the scope: workers then read immutable lane data while the user keeps dragging

var info: Dictionary[int, NodeInfo] = {}

var nodes: Dictionary[int, Vector3] = {}
var edges: Dictionary[int, RoadEdge] = {}
var incident: Dictionary[int, PackedInt32Array] = {}

# @AI:VAR nid -> elevation; frozen with the nodes so workers can shape the grade
var node_heights: Dictionary[int, float] = {}

var transition_forms: Dictionary[int, Dictionary] = {}
var transition_colors: Dictionary[int, Dictionary] = {}
var transition_patterns: Dictionary[int, Dictionary] = {}
var transition_medians: Dictionary[int, bool] = {}
var transition_median_pairs: Dictionary[int, Array] = {}

# @AI:VAR nid -> junction design copy; a missing key means the node draws a plain junction
var designs: Dictionary[int, JunctionDesign] = {}

var _live: RoadGraph = null


# @AI:FN <=road_mesh_builder._freeze_snapshot
func _init(live: RoadGraph = null) -> void:
	_live = live


# @AI:BLOCK tags=read,edge,node,adjacency
# @AI:FN <=road_mesh_base._snap_edge ; scoped copy first, live fallback for untouched ids
func edge(eid: int) -> RoadEdge:
	if edges.has(eid):
		return edges[eid]
	if _live == null:
		return null
	return _live.edges.get(eid)


# @AI:FN <=road_mesh_base._snap_has_edge
func has_edge(eid: int) -> bool:
	if edges.has(eid):
		return true
	return _live != null and _live.edges.has(eid)


# @AI:FN <=road_mesh_base._snap_node ; node positions are copied whole, so this never falls back
func node(nid: int) -> Vector3:
	if nodes.has(nid):
		return nodes[nid]
	if _live == null:
		return Vector3.ZERO
	return _live.nodes.get(nid, Vector3.ZERO)


# @AI:FN <=road_mesh_base._snap_height
func height(nid: int) -> float:
	if node_heights.has(nid):
		return node_heights[nid]
	if _live == null:
		return 0.0
	return _live.get_node_height(nid)


# @AI:FN <=road_mesh_base._snap_degree
func degree(nid: int) -> int:
	if incident.has(nid):
		return incident[nid].size()
	if _live == null:
		return 0
	return _live.degree(nid)


# @AI:FN <=road_mesh_base._snap_incident
func incident_edges(nid: int) -> PackedInt32Array:
	if incident.has(nid):
		return incident[nid]
	if _live == null:
		return PackedInt32Array()
	return _live.incident_edges(nid)


# @AI:FN <=road_mesh_base._snap_other ; endpoint mirror read from the frozen edge
func other_node(eid: int, nid: int) -> int:
	var edge_row := edge(eid)
	if edge_row != null:
		return edge_row.other_node(nid)
	if _live == null:
		return -1
	return _live.other_node(eid, nid)


# @AI:BLOCK tags=read,transition.override
# @AI:FN <=road_mesh_base._snap_transition_form
func transition_form(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	var forms: Dictionary = transition_forms.get(nid, {})
	if forms.is_empty():
		return RoadEdge.MarkingForm.AUTO
	return int(forms.get(RoadGraph.transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingForm.AUTO))


# @AI:FN <=road_mesh_base._snap_transition_color
func transition_color(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	var colors: Dictionary = transition_colors.get(nid, {})
	if colors.is_empty():
		return RoadEdge.MarkingColor.AUTO
	return int(colors.get(RoadGraph.transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingColor.AUTO))


# @AI:FN <=road_mesh_base._snap_transition_pattern
func transition_pattern(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	var patterns: Dictionary = transition_patterns.get(nid, {})
	if patterns.is_empty():
		return RoadEdge.MarkingPattern.AUTO
	return int(patterns.get(RoadGraph.transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingPattern.AUTO))


# @AI:FN <=road_mesh_base._snap_transition_median
func transition_median(nid: int) -> bool:
	return bool(transition_medians.get(nid, false))


# @AI:FN <=road_mesh_base._snap_transition_median_pairs
func transition_median_pair_rows(nid: int) -> Array:
	return transition_median_pairs.get(nid, [])


# @AI:FN <=road_mesh_junction_design._junction_design ; null when this node owns no design
func design(nid: int) -> JunctionDesign:
	return designs.get(nid, null)


# @AI:BLOCK tags=freeze
# @AI:FN <=road_mesh_builder._freeze_snapshot ; one node's seam overrides, deep copied
# @AI:WHY duplicate(true): the HUD may rewrite the nested rows while workers still read them
func freeze_transition(src: RoadGraph, nid: int) -> void:
	if src.transition_markings.has(nid):
		transition_forms[nid] = (src.transition_markings[nid] as Dictionary).duplicate(true)
	if src.transition_colors.has(nid):
		transition_colors[nid] = (src.transition_colors[nid] as Dictionary).duplicate(true)
	if src.transition_patterns.has(nid):
		transition_patterns[nid] = (src.transition_patterns[nid] as Dictionary).duplicate(true)
	if src.transition_medians.has(nid):
		transition_medians[nid] = bool(src.transition_medians[nid])
	if src.transition_median_pairs.has(nid):
		transition_median_pairs[nid] = (src.transition_median_pairs[nid] as Array).duplicate(true)


# @AI:FN <=road_mesh_builder._freeze_snapshot ; deep copy so the HUD may rewrite the live row
func freeze_design(src: RoadGraph, nid: int) -> void:
	var live: JunctionDesign = src.get_junction_design(nid)
	if live != null:
		designs[nid] = live.copy()
