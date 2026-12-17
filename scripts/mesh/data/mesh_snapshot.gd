class_name MeshSnapshot
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_job_snapshot|deps=road_graph.gd,road_edge.gd,node_info.gd,curve_sample.gd,junction_design.gd,junction_group.gd|callers=context/mesh_context.gd,road_mesh_builder.gd|risk=4
#@ai:tags=mesh,snapshot,thread,read.only,job.scope,curve,junction.design,junction.group,member.degree,merged.degree,junction.switch,crosswalk
# @AI:INVARIANT frozen by the main thread in _begin_rebuild, read by every worker, never written after
# @AI:INVARIANT nodes table is complete; edges, curves, incident and transition overrides cover the job scope and its arm edges only
# @AI:HAZARD an out-of-scope edge falls back to the live RoadEdge: the main thread must not edit it mid-job
# @AI:WHY copy the scope: workers then read immutable lane data while the user keeps dragging

var info: Dictionary[int, NodeInfo] = {}

var nodes: Dictionary[int, Vector3] = {}
var edges: Dictionary[int, RoadEdge] = {}
var incident: Dictionary[int, PackedInt32Array] = {}

# @AI:VAR nid -> elevation; frozen with the nodes so workers can shape the grade
var node_heights: Dictionary[int, float] = {}

# @AI:VAR eid -> arm curve of a scope junction; sampled on the main thread before dispatch
# @AI:WHY frozen: worker zebra paint must not read the main thread edge_curves cache mid merge
var curves: Dictionary[int, CurveSample] = {}

var transition_forms: Dictionary[int, Dictionary] = {}
var transition_colors: Dictionary[int, Dictionary] = {}
var transition_patterns: Dictionary[int, Dictionary] = {}
var transition_medians: Dictionary[int, bool] = {}
var transition_median_pairs: Dictionary[int, Array] = {}

# @AI:VAR nid or group rep -> crosswalk switch; a missing key means true, so an old scope keeps its zebras
var crosswalk_flags: Dictionary[int, bool] = {}

# @AI:VAR nid -> junction design copy; a missing key means the node draws a plain junction
var designs: Dictionary[int, JunctionDesign] = {}

# @AI:VAR junction groups of the job scope, keyed by rep; worker read only
# @AI:SCHEMA junctions: rep:int -> JunctionGroup copy ; _junction_of: member:int -> rep:int
var junctions: Dictionary[int, JunctionGroup] = {}
var _junction_of: Dictionary[int, int] = {}
# @AI:VAR hull arm count per rep: frozen on the main thread so a worker never walks the members
var panel_degrees: Dictionary[int, int] = {}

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


# @AI:FN <=road_mesh_base._snap_curve ; null means the edge is absent or shorter than the curve minimum
func curve(eid: int) -> CurveSample:
	return curves.get(eid, null)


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
# @AI:WHY a panel member reports the whole hull: one arm must not read as a dead end
# @AI:WHY live group fallback: a decal or paint job freezes no junction row, so a member would
#        count only its own two edges, read as a dead end and move its arrow onto the zebra
func degree(nid: int) -> int:
	var group_row := junction(nid)
	if group_row == null and _live != null:
		group_row = _live.junction_group(_live.junction_of(nid))
	if group_row != null and (group_row.panel_members.has(nid) or group_row.ramp):
		var cached: int = panel_degrees.get(group_row.rep, -1)
		return cached if cached >= 0 else _panel_degree(group_row)
	if incident.has(nid):
		return incident[nid].size()
	if _live == null:
		return 0
	return _live.degree(nid)


# @AI:FN <=degree ; distinct roads leaving the hull ring, merged self members excluded
# @AI:WHY ramp: all members report the whole 3-arm connection so edges draw no dead-end cap
func _panel_degree(group_row: JunctionGroup) -> int:
	var seen := PackedInt32Array()
	var source := group_row.members if group_row.ramp else group_row.panel_members
	for member in source:
		for eid in incident_edges(member):
			if not seen.has(eid):
				seen.append(eid)
	return seen.size()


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


# @AI:FN <=road_mesh_base._snap_crosswalk ; frozen under the arm node id and under its rep
func crosswalk(nid: int) -> bool:
	return bool(crosswalk_flags.get(nid, true))


# @AI:FN <=road_mesh_junction_design._junction_design ; null when this node owns no design
func design(nid: int) -> JunctionDesign:
	return designs.get(nid, null)


# @AI:FN <=degree, paint/mesh_node_paint.gd:_junction_split ; group of a member or of the rep itself
# @AI:INVARIANT keyed by rep first: a rep that is also a member resolves without the member map
func junction(nid: int) -> JunctionGroup:
	if junctions.has(nid):
		return junctions[nid]
	var rep: int = _junction_of.get(nid, -1)
	return junctions.get(rep, null)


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


# @AI:FN <=mesh_pipeline._freeze_snapshot ; one junction crosswalk switch, written under both keys
# @AI:WHY both keys: a self rendered member reads its own id, a hull panel reads the group rep
func freeze_crosswalk_switch(src: RoadGraph, nid: int) -> void:
	# @AI:WHY ramp: a ramp port never paints a zebra or a crosswalk
	var ramp := false
	var jid := src.junction_of(nid)
	if jid >= 0:
		var ramp_group: JunctionGroup = src.junction_group(jid)
		ramp = ramp_group != null and ramp_group.ramp
	var on := false if ramp else src.get_junction_crosswalk(nid)
	crosswalk_flags[nid] = on
	crosswalk_flags[src.junction_rep(nid)] = on


# @AI:FN <=road_mesh_builder._freeze_snapshot ; copy the group of one member, keyed by rep
# @AI:INVARIANT one copy per rep: every member of the job scope shares the same frozen row
func freeze_junction(src: RoadGraph, nid: int) -> void:
	var jid := src.junction_of(nid)
	if jid == -1:
		return
	var live: JunctionGroup = src.junction_group(jid)
	if live == null or junctions.has(live.rep):
		return
	junctions[live.rep] = live.copy()
	for member in live.members:
		_junction_of[member] = live.rep
	# @AI:WHY frozen count: a worker stop line test must not read the live group table
	# @AI:WHY ramp: count every member edge so both members report the full 3-arm connection
	var arms := PackedInt32Array()
	var source := live.members if live.ramp else live.panel_members
	for member in source:
		for eid in src.incident_edges(member):
			if not arms.has(eid):
				arms.append(eid)
	panel_degrees[live.rep] = arms.size()
