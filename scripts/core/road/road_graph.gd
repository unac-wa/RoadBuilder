class_name RoadGraph
extends Node

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=road_graph_model|deps=road_edge.gd,road_defaults.gd,lane.gd,lane_group.gd,road_geometry.gd,sidewalk_prop_settings.gd|callers=main.gd,road_mesh_builder.gd|risk=4
#@ai:tags=graph,edge,node,lane.group,marking.store,custom.line,signal,prop,sidewalk.tree,node.props,junction.prop,node.band,node.height,elevation
# @AI:INVARIANT road width independent of lane widths; lane widths only drive markings
# @AI:INVARIANT node positions stay planar(y=0); elevation lives in node_heights only
# @AI:INVARIANT every mutation emits changed; mesh builder rebuilds via deferred flush
# @AI:INVARIANT every changed.emit is preceded by mark_all/mark_edge/mark_node
# @AI:INVARIANT structural edits(clear/add/remove/weld/restore/bulk) always mark_all
# @AI:HAZARD never edit edge/lane fields from outside: use setters so changed fires

signal changed  # @AI:SIG emit=clear,add_custom_marking,remove_custom_marking,set_custom_marking_form,set_custom_marking_color,set_custom_marking_pattern,set_custom_marking_curve,set_transition_form,set_transition_color,set_transition_pattern,set_transition_median,set_transition_median_link,clear_junction_markings,move_node,set_node_height,remove_node,add_edge,add_edge_from_template,remove_edge,set_edge_param,set_marking_form,set_marking_color,set_crosswalk_length,set_marking_pattern,set_lane_offset,set_edge_end_offset,set_edge_curve,reset_edge_curve,set_edge_tangents,set_lane_width,set_lane_setback,set_bike_setback,set_lane_forward,set_lane_kind,add_lane,add_median,remove_lane,set_lane_speed,set_lane_speeds,apply_lane_preset,apply_road_presets,reverse_lane_group,set_node_prop_override,rebuild ; connect=main.gd:_ready,road_mesh_builder.gd:setup

# @AI:VAR custom link bulge default, percent of chord; stored per link so links never share a curve
const DEFAULT_CUSTOM_CURVE := 50.0

# @AI:VAR node elevation range: HUD fields share the same window
const HEIGHT_MIN := -50.0
const HEIGHT_MAX := 200.0

# @AI:VAR manual median link modes: shared by the HUD dropdown and set_transition_median_link
enum MedianLink {
	AUTO,
	NONE,
	PAIR,
}

# @AI:VAR id -> node position (y=0); id -> edge; ids start at 1 (0 == invalid)
var nodes: Dictionary[int, Vector3] = {}
var edges: Dictionary[int, RoadEdge] = {}

# @AI:VAR id -> elevation in metres; sparse, a missing key means ground level (0)
# @AI:SCHEMA node_heights: nid:int -> float ; shared by every incident edge, so seams never crack
var node_heights: Dictionary[int, float] = {}

# @AI:VAR node id -> incident edge ids; rebuilt lazily after a topology mutation
var _incident: Dictionary[int, PackedInt32Array] = {}
var _incident_dirty := true

# @AI:VAR custom junction paint: vertex-pair links owned by a junction or transition node
# @AI:SCHEMA custom_markings[]: id:int ; form:int ; pattern:int ; color:int ; curve:float(percent) ; a:anchor ; b:anchor ; anchor=pos,dir,pair,yellow
var custom_markings: Array[Dictionary] = []

# @AI:VAR transition paint overrides: node id -> {seam key: MarkingForm}; AUTO = follow both roads
# @AI:SCHEMA transition_markings: nid:int -> (seam_key:String -> MarkingForm:int); seam key = "ea:sa|eb:sb" sorted
var transition_markings: Dictionary[int, Dictionary] = {}

# @AI:VAR transition paint colour overrides: node id -> {seam key: MarkingColor}; AUTO = follow both roads
# @AI:SCHEMA transition_colors: nid:int -> (seam_key:String -> MarkingColor:int)
var transition_colors: Dictionary[int, Dictionary] = {}

# @AI:VAR transition paint pattern overrides: node id -> {seam key: MarkingPattern}; AUTO = follow both roads
# @AI:SCHEMA transition_patterns: nid:int -> (seam_key:String -> MarkingPattern:int)
var transition_patterns: Dictionary[int, Dictionary] = {}

# @AI:VAR per node switch: true = medians of both roads are joined across a deg-2 transition
# @AI:SCHEMA transition_medians: nid:int -> bool; a missing key means true (old save files)
var transition_medians: Dictionary[int, bool] = {}

# @AI:VAR manual median pairing per node: overrides the nearest-centre auto pairing
# @AI:SCHEMA transition_median_pairs: nid:int -> Array[PackedInt32Array [edge_a, lane_a, edge_b, lane_b]]; lane_b < 0 = keep unjoined
var transition_median_pairs: Dictionary[int, Array] = {}

# @AI:VAR per node sidewalk prop override: node id -> settings; a missing key follows the global record
# @AI:SCHEMA node_prop_overrides: nid:int -> SidewalkPropSettings ; runtime keys stay int, never strings
var node_prop_overrides: Dictionary[int, SidewalkPropSettings] = {}

# @AI:VAR last handle-driven edge: degree-2 tangent reload follows the edited edge
var last_curve_edge := -1

var _next_node := 1
var _next_edge := 1
var _next_custom := 1

# @AI:VAR dirty set: incremental rebuild scope; _dirty_all wins over the id lists
var _dirty_edges: PackedInt32Array = PackedInt32Array()
var _dirty_nodes: PackedInt32Array = PackedInt32Array()
var _dirty_all := true


# @AI:BLOCK tags=graph.reset,custom.line.crud,anchor.identity
# @AI:FN <=main_ui.gd:_on_clear_requested ; resets ids so redo starts at 1
func clear() -> void:
	Log.info("graph clear nodes=%d edges=%d custom=%d" % [nodes.size(), edges.size(), custom_markings.size()], "road_graph", "clear")
	nodes.clear()
	edges.clear()
	node_heights.clear()
	_invalidate_incident()
	custom_markings.clear()
	transition_markings.clear()
	transition_colors.clear()
	transition_patterns.clear()
	transition_medians.clear()
	transition_median_pairs.clear()
	node_prop_overrides.clear()
	last_curve_edge = -1
	_next_node = 1
	_next_edge = 1
	_next_custom = 1
	mark_all()
	changed.emit()


# @AI:FN <=main.gd line tool ; returns the new link id, emits changed
func add_custom_marking(a: Dictionary, b: Dictionary, form: int, color: int = RoadEdge.MarkingColor.AUTO, pattern: int = RoadEdge.MarkingPattern.AUTO, curve: float = DEFAULT_CUSTOM_CURVE) -> int:
	var id := _next_custom
	_next_custom += 1
	custom_markings.append({
		"id": id,
		"a": _anchor_ref(a),
		"b": _anchor_ref(b),
		"form": int(form),
		"color": int(color),
		"pattern": int(pattern),
		"curve": float(curve),
	})
	mark_all()
	changed.emit()
	return id


# @AI:FN <=main.gd paint popup, line toggle ; silent no-op for unknown ids
func remove_custom_marking(id: int) -> void:
	var index := _custom_index(id)
	if index == -1:
		return
	custom_markings.remove_at(index)
	mark_all()
	changed.emit()


# @AI:FN <=main.gd paint popup ; form index == RoadEdge.MarkingForm
func set_custom_marking_form(id: int, form: int) -> void:
	var index := _custom_index(id)
	if index == -1 or int(custom_markings[index]["form"]) == form:
		return
	custom_markings[index]["form"] = int(form)
	mark_all()
	changed.emit()


# @AI:FN <=main.gd paint popup ; colour index == RoadEdge.MarkingColor
func set_custom_marking_color(id: int, color: int) -> void:
	var index := _custom_index(id)
	if index == -1 or int(custom_markings[index].get("color", RoadEdge.MarkingColor.AUTO)) == color:
		return
	custom_markings[index]["color"] = int(color)
	mark_all()
	changed.emit()


# @AI:FN <=main.gd line click toggle ; undirected endpoint match, -1 = not linked
func find_custom_marking(a: Dictionary, b: Dictionary) -> int:
	for link in custom_markings:
		var same := _anchor_matches(link["a"], a) and _anchor_matches(link["b"], b)
		var flipped := _anchor_matches(link["a"], b) and _anchor_matches(link["b"], a)
		if same or flipped:
			return int(link["id"])
	return -1


# @AI:FN <=main.gd paint popup ; true while a link id still exists
func has_custom_marking(id: int) -> bool:
	return _custom_index(id) != -1


# @AI:FN <=find_custom_marking ; form index of one link, AUTO when absent
func get_custom_marking_form(id: int) -> int:
	var index := _custom_index(id)
	if index == -1:
		return RoadEdge.MarkingForm.AUTO
	return int(custom_markings[index]["form"])


# @AI:FN <=main.gd paint popup ; colour index of one link, AUTO when absent
func get_custom_marking_color(id: int) -> int:
	var index := _custom_index(id)
	if index == -1:
		return RoadEdge.MarkingColor.AUTO
	return int(custom_markings[index].get("color", RoadEdge.MarkingColor.AUTO))


# @AI:FN <=main.gd paint popup ; pattern index of one link, AUTO when absent
func get_custom_marking_pattern(id: int) -> int:
	var index := _custom_index(id)
	if index == -1:
		return RoadEdge.MarkingPattern.AUTO
	return int(custom_markings[index].get("pattern", RoadEdge.MarkingPattern.AUTO))


# @AI:FN <=main.gd paint popup ; pattern index == RoadEdge.MarkingPattern
func set_custom_marking_pattern(id: int, pattern: int) -> void:
	var index := _custom_index(id)
	if index == -1 or int(custom_markings[index].get("pattern", RoadEdge.MarkingPattern.AUTO)) == pattern:
		return
	custom_markings[index]["pattern"] = int(pattern)
	mark_all()
	changed.emit()


# @AI:FN <=main.gd paint popup ; curve percent of one link, default when absent
func get_custom_marking_curve(id: int) -> float:
	var index := _custom_index(id)
	if index == -1:
		return DEFAULT_CUSTOM_CURVE
	return float(custom_markings[index].get("curve", DEFAULT_CUSTOM_CURVE))


# @AI:FN <=main.gd paint popup ; writes this link only, sibling junction links stay untouched
func set_custom_marking_curve(id: int, curve: float) -> void:
	var index := _custom_index(id)
	if index == -1 or is_equal_approx(float(custom_markings[index].get("curve", DEFAULT_CUSTOM_CURVE)), curve):
		return
	custom_markings[index]["curve"] = float(curve)
	mark_all()
	changed.emit()


# @AI:FN <=add_custom_marking ; keep only the stable vertex identity, not the position
# @AI:SCHEMA anchor_ref: node:int ; group:int ; index:int
func _anchor_ref(anchor: Dictionary) -> Dictionary:
	return {"node": int(anchor["node"]), "group": int(anchor["group"]), "index": int(anchor["index"])}


# @AI:FN <=find_custom_marking ; node + group + index identity compare
func _anchor_matches(ref: Dictionary, anchor: Dictionary) -> bool:
	return (
		int(ref["node"]) == int(anchor["node"])
		and int(ref["group"]) == int(anchor["group"])
		and int(ref["index"]) == int(anchor["index"])
	)


# @AI:FN <=custom link getters/setters ; index of a link id in custom_markings, -1 when absent
func _custom_index(id: int) -> int:
	for i in custom_markings.size():
		if int(custom_markings[i]["id"]) == id:
			return i
	return -1


# @AI:BLOCK tags=transition.override,seam.key
# @AI:FN <=builder,_main,mesh_snapshot ; seam key joins both slot ends, order-independent
# @AI:WHY static: the mesh snapshot rebuilds the same key without a live graph instance
static func transition_mark_key(edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> String:
	var key_a := "%d:%d" % [edge_a, slot_a]
	var key_b := "%d:%d" % [edge_b, slot_b]
	if key_a <= key_b:
		return "%s|%s" % [key_a, key_b]
	return "%s|%s" % [key_b, key_a]


# @AI:FN <=builder._build_transition_markings,_main._open_marking_popup ; AUTO when no override
func get_transition_form(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	var forms: Dictionary = transition_markings.get(nid, {})
	if forms.is_empty():
		return RoadEdge.MarkingForm.AUTO
	return int(forms.get(transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingForm.AUTO))


# @AI:FN <=main transition popup ; overrides one seam only, both roads keep their forms
func set_transition_form(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, form: int) -> void:
	var key := transition_mark_key(edge_a, slot_a, edge_b, slot_b)
	if form == RoadEdge.MarkingForm.AUTO:
		if not transition_markings.has(nid):
			return
		transition_markings[nid].erase(key)
		if transition_markings[nid].is_empty():
			transition_markings.erase(nid)
	else:
		if not transition_markings.has(nid):
			transition_markings[nid] = {}
		transition_markings[nid][key] = int(form)
	mark_node(nid)
	changed.emit()


# @AI:FN <=builder._draw_transition_mark, _main._open_marking_popup ; AUTO when no override
func get_transition_color(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	var colors: Dictionary = transition_colors.get(nid, {})
	if colors.is_empty():
		return RoadEdge.MarkingColor.AUTO
	return int(colors.get(transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingColor.AUTO))


# @AI:FN <=main transition popup ; colour override of one seam, AUTO cleared
func set_transition_color(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, color: int) -> void:
	var key := transition_mark_key(edge_a, slot_a, edge_b, slot_b)
	if color == RoadEdge.MarkingColor.AUTO:
		if not transition_colors.has(nid):
			return
		transition_colors[nid].erase(key)
		if transition_colors[nid].is_empty():
			transition_colors.erase(nid)
	else:
		if not transition_colors.has(nid):
			transition_colors[nid] = {}
		transition_colors[nid][key] = int(color)
	mark_node(nid)
	changed.emit()


# @AI:FN <=builder._draw_transition_mark, _main._open_marking_popup ; AUTO when no override
func get_transition_pattern(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	var patterns: Dictionary = transition_patterns.get(nid, {})
	if patterns.is_empty():
		return RoadEdge.MarkingPattern.AUTO
	return int(patterns.get(transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingPattern.AUTO))


# @AI:FN <=main transition popup ; pattern override of one seam, AUTO cleared
func set_transition_pattern(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, pattern: int) -> void:
	var key := transition_mark_key(edge_a, slot_a, edge_b, slot_b)
	if pattern == RoadEdge.MarkingPattern.AUTO:
		if not transition_patterns.has(nid):
			return
		transition_patterns[nid].erase(key)
		if transition_patterns[nid].is_empty():
			transition_patterns.erase(nid)
	else:
		if not transition_patterns.has(nid):
			transition_patterns[nid] = {}
		transition_patterns[nid][key] = int(pattern)
	mark_node(nid)
	changed.emit()


# @AI:FN <=road_mesh_markings._build_transition_median, main_ui._update_info ; default on
func get_transition_median(nid: int) -> bool:
	return bool(transition_medians.get(nid, true))


# @AI:FN <=hud.transition_median_toggled -> main_ui._on_transition_median_toggled ; per node switch
func set_transition_median(nid: int, on: bool) -> void:
	if get_transition_median(nid) == on:
		return
	transition_medians[nid] = on
	mark_node(nid)
	changed.emit()


# @AI:FN <=road_mesh_markings._build_transition_median ; raw manual rows, empty = fully auto
func get_transition_median_pairs(nid: int) -> Array:
	return transition_median_pairs.get(nid, [])


# @AI:FN <=hud.transition_median_pair_changed -> main_ui._on_transition_median_pair_changed
# @AI:INVARIANT mode: 0 = auto, 1 = keep unjoined, 2 = join peer; a rewrite drops every conflicting row
# @AI:WHY one method for all three: the HUD row is a single dropdown, a split API would rebuild twice
func set_transition_median_link(nid: int, edge: int, lane: int, mode: int, peer_edge: int, peer_lane: int) -> void:
	if not nodes.has(nid) or edge < 0 or lane < 0:
		return
	if mode == MedianLink.PAIR and (peer_edge < 0 or peer_lane < 0):
		return
	var kept: Array = []
	for row in transition_median_pairs.get(nid, []):
		if _median_link_touches(row, edge, lane):
			continue
		if mode == MedianLink.PAIR and _median_link_touches(row, peer_edge, peer_lane):
			continue
		kept.append(row)
	if mode == MedianLink.NONE:
		kept.append(PackedInt32Array([edge, lane, -1, -1]))
	elif mode == MedianLink.PAIR:
		kept.append(PackedInt32Array([edge, lane, peer_edge, peer_lane]))
	if kept.is_empty():
		transition_median_pairs.erase(nid)
	else:
		transition_median_pairs[nid] = kept
	mark_node(nid)
	changed.emit()


# @AI:FN <=set_transition_median_link ; true when the row references this edge-lane run
func _median_link_touches(row: Variant, edge: int, lane: int) -> bool:
	if not row is PackedInt32Array or row.size() < 4:
		return false
	return (int(row[0]) == edge and int(row[1]) == lane) or (int(row[2]) == edge and int(row[3]) == lane)


# @AI:BLOCK tags=junction.marking.clear,transition.override,custom.line
# @AI:FN <=main_ui.gd:_on_junction_markings_clear_requested ; one mark_all + one emit for the whole wipe
# @AI:INVARIANT crosswalk slots are never touched here: they can only be hidden, not deleted
func clear_junction_markings(node_id: int, seam_keys: PackedStringArray = PackedStringArray()) -> void:
	if not nodes.has(node_id):
		return
	var dirty := false
	# @AI:WHY explicit NONE: an AUTO seam keeps painting, so the row would survive the clear
	var forms: Dictionary = transition_markings.get(node_id, {})
	for key in seam_keys:
		if forms.has(key) and int(forms[key]) == RoadEdge.MarkingForm.NONE:
			continue
		forms[key] = RoadEdge.MarkingForm.NONE
		dirty = true
	for key in forms.keys():
		if int(forms[key]) == RoadEdge.MarkingForm.NONE:
			continue
		forms[key] = RoadEdge.MarkingForm.NONE
		dirty = true
	if not forms.is_empty():
		transition_markings[node_id] = forms
	var kept: Array[Dictionary] = []
	for link in custom_markings:
		if int(link["a"].get("node", -1)) == node_id or int(link["b"].get("node", -1)) == node_id:
			dirty = true
			continue
		kept.append(link)
	if kept.size() != custom_markings.size():
		custom_markings = kept
	if not dirty:
		return
	mark_all()
	changed.emit()


# @AI:BLOCK tags=node.crud,edge.crud,face.offset,curve,node.height,elevation
# @AI:FN <=main_base.gd:_create_demo_network ; <=main.gd:_build_click ; returns new id
func add_node(pos: Vector3, height := 0.0) -> int:
	var id := _next_node
	_next_node += 1
	nodes[id] = Vector3(pos.x, 0.0, pos.z)
	if not is_zero_approx(height):
		node_heights[id] = clampf(height, HEIGHT_MIN, HEIGHT_MAX)
	Log.debug("node add id=%d pos=(%.1f, %.1f) height=%.2f" % [id, pos.x, pos.z, get_node_height(id)], "road_graph", "add_node")
	# @AI:WHY no emit: a node without edges has no mesh, so the first build click stays free
	return id


# @AI:FN <=mesh builder elevation profile, HUD push, save ; 0 = ground level
func get_node_height(nid: int) -> float:
	return node_heights.get(nid, 0.0)


# @AI:FN <=HUD height field -> main_ui.gd:_on_node_height_changed ; raises every incident edge
# @AI:WHY incident edges marked: shared node height changes both their profiles
func set_node_height(nid: int, height: float) -> void:
	if not nodes.has(nid):
		return
	var clamped := clampf(height, HEIGHT_MIN, HEIGHT_MAX)
	if is_equal_approx(get_node_height(nid), clamped):
		return
	if is_zero_approx(clamped):
		node_heights.erase(nid)
	else:
		node_heights[nid] = clamped
	mark_node(nid)
	for eid in incident_edges(nid):
		mark_edge(eid)
	changed.emit()


# @AI:FN <=main.gd node drag (select tool)
func move_node(id: int, pos: Vector3) -> void:
	if not nodes.has(id):
		return
	nodes[id] = Vector3(pos.x, 0.0, pos.z)
	# @AI:WHY incident curves follow the node: both the edges and the node faces change
	mark_node(id)
	for eid in incident_edges(id):
		mark_edge(eid)
	changed.emit()


# @AI:FN <=main.gd delete handlers ; cascades incident edges
# @AI:WHY two-pass: erase after iteration avoids dictionary mutation during loop
func remove_node(id: int) -> void:
	if not nodes.has(id):
		Log.warn("node remove ignored: id=%d missing" % id, "road_graph", "remove_node")
		return
	var doomed := incident_edges(id)
	for eid in doomed:
		edges.erase(eid)
	_invalidate_incident()
	_forget_node(id)
	Log.info("node remove id=%d cascade_edges=%d" % [id, doomed.size()], "road_graph", "remove_node")
	mark_all()
	changed.emit()


# @AI:FN <=remove_node, remove_edge_cascade ; drops one node and its junction side data
# @AI:WHY no emit: callers batch one mark_all + changed after the topology settles
func _forget_node(id: int) -> void:
	nodes.erase(id)
	node_heights.erase(id)
	transition_markings.erase(id)
	transition_colors.erase(id)
	transition_patterns.erase(id)
	transition_medians.erase(id)
	transition_median_pairs.erase(id)
	node_prop_overrides.erase(id)


# @AI:FN <=main.gd build click, demo network ; rejects self/duplicate/missing
# @AI:HAZARD lane group is deep-copied: callers may pass one shared source group
func add_edge(a: int, b: int, defaults: RoadDefaults = null, lane_source: LaneGroup = null) -> int:
	if a == b:
		Log.warn("edge add rejected: self loop node=%d" % a, "road_graph", "add_edge")
		return -1
	if not nodes.has(a) or not nodes.has(b):
		Log.warn("edge add rejected: missing node %d-%d" % [a, b], "road_graph", "add_edge")
		return -1
	if edge_between(a, b) != -1:
		Log.debug("edge add skipped: %d-%d already linked" % [a, b], "road_graph", "add_edge")
		return -1
	var id := _next_edge
	_next_edge += 1
	var road := defaults if defaults != null else RoadDefaults.new()
	var edge := RoadEdge.new(a, b)
	edge.width = road.width
	edge.sidewalk_left = road.sidewalk_left
	edge.sidewalk_right = road.sidewalk_right
	edge.stop_solid = road.stop_solid
	edge.lane_group = lane_source.copy() if lane_source != null else LaneGroup.make_default()
	edges[id] = edge
	_invalidate_incident()
	Log.info("edge add id=%d %d-%d width=%.2f lanes=%d" % [id, a, b, edge.width, edge.lane_group.lane_count()], "road_graph", "add_edge")
	mark_all()
	changed.emit()
	return id


# @AI:FN <=main_base.gd:_add_edge ; every field of the template deep-copied to the new edge
# @AI:HAZARD template.copy keeps lanes and marking maps isolated: never store the template itself
func add_edge_from_template(a: int, b: int, template: RoadEdge) -> int:
	if template == null:
		return add_edge(a, b)
	if a == b:
		Log.warn("edge add rejected: self loop node=%d" % a, "road_graph", "add_edge_from_template")
		return -1
	if not nodes.has(a) or not nodes.has(b):
		Log.warn("edge add rejected: missing node %d-%d" % [a, b], "road_graph", "add_edge_from_template")
		return -1
	if edge_between(a, b) != -1:
		Log.debug("edge add skipped: %d-%d already linked" % [a, b], "road_graph", "add_edge_from_template")
		return -1
	var id := _next_edge
	_next_edge += 1
	var edge := template.copy()
	edge.a = a
	edge.b = b
	edges[id] = edge
	_invalidate_incident()
	Log.info("edge add from template id=%d %d-%d width=%.2f lanes=%d" % [id, a, b, edge.width, edge.lane_group.lane_count()], "road_graph", "add_edge_from_template")
	mark_all()
	changed.emit()
	return id


# @AI:FN <=main.gd delete handlers
func remove_edge(id: int) -> void:
	if not edges.has(id):
		Log.warn("edge remove ignored: id=%d missing" % id, "road_graph", "remove_edge")
		return
	edges.erase(id)
	_invalidate_incident()
	_prune_median_links(id)
	Log.info("edge remove id=%d" % id, "road_graph", "remove_edge")
	mark_all()
	changed.emit()


# @AI:FN <=main.gd delete handlers ; removes the road, then any endpoint left with no arm
# @AI:WHY an orphan node would still render as a split/merge dot after its road is gone
func remove_edge_cascade(id: int) -> void:
	if not edges.has(id):
		Log.warn("edge cascade remove ignored: id=%d missing" % id, "road_graph", "remove_edge_cascade")
		return
	var edge: RoadEdge = edges[id]
	var ends := PackedInt32Array([edge.a, edge.b])
	edges.erase(id)
	_invalidate_incident()
	_prune_median_links(id)
	var pruned := 0
	for nid in ends:
		if nodes.has(nid) and degree(nid) == 0:
			_forget_node(nid)
			pruned += 1
	Log.info("edge cascade remove id=%d pruned_nodes=%d" % [id, pruned], "road_graph", "remove_edge_cascade")
	mark_all()
	changed.emit()


# @AI:FN <=remove_edge ; forget every manual median row that referenced the removed edge
func _prune_median_links(edge: int) -> void:
	if transition_median_pairs.is_empty():
		return
	for nid in transition_median_pairs.keys():
		var kept: Array = []
		for row in transition_median_pairs[nid]:
			if not row is PackedInt32Array or row.size() < 4:
				continue
			if int(row[0]) == edge or (int(row[2]) >= 0 and int(row[2]) == edge):
				continue
			kept.append(row)
		if kept.is_empty():
			transition_median_pairs.erase(nid)
		else:
			transition_median_pairs[nid] = kept


# @AI:FN <=main_ui.gd:_on_setting_changed ; RoadEdge.Param whitelist
func set_edge_param(id: int, param: int, value: float) -> void:
	var edge := _edge_or_null(id)
	if edge == null:
		return
	edge.set_param(param, value)
	mark_edge(id)
	changed.emit()


# @AI:BLOCK tags=prop.override,sidewalk.tree,node.props,junction.prop
# @AI:FN <=main_ui.gd prop settings handler, HUD edge override ; null clears the override
# @AI:WHY no rebuild call: the prop builder listens to the mesh_rebuilt signal
func set_edge_prop_override(eid: int, settings: SidewalkPropSettings) -> void:
	if not edges.has(eid):
		return
	var edge: RoadEdge = edges[eid]
	edge.set_prop_override(settings)
	mark_edge(eid)
	changed.emit()


# @AI:FN <=sidewalk_prop_builder.rebuild node pass, HUD node panel ; null = follow the global record
func get_node_prop_override(nid: int) -> SidewalkPropSettings:
	return node_prop_overrides.get(nid, null)


# @AI:FN <=main_ui.gd node prop handler, HUD junction override ; null clears the override
# @AI:WHY no rebuild call: the prop builder listens to the mesh_rebuilt signal
# @AI:INVARIANT unknown node ids are rejected so no orphan override survives a deletion
func set_node_prop_override(nid: int, settings: SidewalkPropSettings) -> void:
	if not nodes.has(nid):
		return
	if settings != null:
		node_prop_overrides[nid] = settings.copy()
	else:
		node_prop_overrides.erase(nid)
	mark_node(nid)
	changed.emit()


# @AI:FN <=main.gd marking form handler ; sparse override, rebuilds paint
func set_marking_form(edge_id: int, slot: int, form: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.set_marking_form(slot, form)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main.gd marking colour handler ; sparse override, rebuilds paint
func set_marking_color(edge_id: int, slot: int, color: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.set_marking_color(slot, color)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=HUD crosswalk rows ; band depth per end, rebuilds the owner edge
func set_crosswalk_length(edge_id: int, at_b: bool, length: float) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.set_crosswalk_length(at_b, length)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main.gd marking pattern handler ; sparse override, rebuilds paint
func set_marking_pattern(edge_id: int, slot: int, pattern: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.set_marking_pattern(slot, pattern)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main.gd lane offset handler ; shifts lane group paint and tints
func set_lane_offset(edge_id: int, value: float) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.lane_group.offset = value
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main.gd arm row spin + gizmo drag
# @AI:INVARIANT slide is setback only: negative would push the face inside the hull
func set_edge_end_offset(edge_id: int, at_b: bool, lateral: float, slide: float) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	# @AI:WHY drag emits every mouse move: identical writes must not rebuild the whole mesh
	var setback := maxf(0.0, slide)
	if is_equal_approx(edge.get_offset(at_b), lateral) and is_equal_approx(edge.get_slide(at_b), setback):
		return
	edge.set_end_offset(at_b, lateral, slide)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main.gd handle drag ; enables manual_curve
# @AI:INVARIANT ctrl args stay endpoint-relative
func set_edge_curve(edge_id: int, ctrl_a: Vector3, ctrl_b: Vector3) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.ctrl_a = Vector3(ctrl_a.x, 0.0, ctrl_a.z)
	edge.ctrl_b = Vector3(ctrl_b.x, 0.0, ctrl_b.z)
	edge.manual_curve = true
	last_curve_edge = edge_id
	_mark_tangent_scope(edge_id)
	changed.emit()


# @AI:FN <=main.gd curve reset ; back to auto tangents
func reset_edge_curve(edge_id: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.manual_curve = false
	_mark_tangent_scope(edge_id)
	changed.emit()


# @AI:FN <=road_mesh_builder._outward ; ZERO clears to auto
# @AI:INVARIANT args are OUTWARD dirs: away from the endpoint, pointing into the edge
func set_edge_tangents(edge_id: int, start_outward: Vector3, end_outward: Vector3) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.tangent_start = RoadGeometry.flat_normalized(start_outward)
	edge.tangent_end = RoadGeometry.flat_normalized(end_outward)
	_mark_tangent_scope(edge_id)
	changed.emit()


# @AI:BLOCK tags=lane.crud,speed.limit,preset.apply
# @AI:FN <=main.gd lane handlers + demo overrides
func set_lane_width(edge_id: int, lane_index: int, width: float) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.width = width
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main_base.gd:_on_lane_setback_changed ; manual junction stop-line retreat
func set_lane_setback(edge_id: int, lane_index: int, value: float) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.setback = clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main_base.gd:_on_lane_arrow_changed ; per lane guidance arrow shape
func set_lane_arrow(edge_id: int, lane_index: int, arrow: int) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.arrow = Lane.clamp_arrow(arrow)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main_base.gd:_on_lane_arrow_size_changed ; manual size class overrides the speed rule
func set_lane_arrow_size(edge_id: int, lane_index: int, size: int) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.arrow_size = Lane.clamp_arrow_size(size)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main_base.gd:_on_bike_setback_changed ; side strips recede independently
func set_bike_setback(edge_id: int, left: bool, value: float) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	var clamped := clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	if left:
		edge.bike_setback_left = clamped
	else:
		edge.bike_setback_right = clamped
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main.gd lane direction toggle
func set_lane_forward(edge_id: int, lane_index: int, forward: bool) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.forward = forward
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main_base.gd:_on_lane_group_reverse_requested ; mirror the whole lane stack
# @AI:INVARIANT lane count and total width survive: only the order and forward flip
# @AI:WHY markings follow the lanes: their slot keys mirror with the stack
func reverse_lane_group(edge_id: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.lane_group.reverse_order()
	edge.mirror_markings(edge.lane_group.lanes.size())
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main.gd lane kind option, demo overrides
# @AI:WHY fit_width: a rail is fixed at 0.25 m and green stays inside its legal range
func set_lane_kind(edge_id: int, lane_index: int, kind: int) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.kind = Lane.clamp_kind(kind)
	# @AI:WHY median only: road lanes keep their width until the HUD clamps and re-emits it
	if Lane.is_median(lane.kind):
		lane.width = Lane.fit_width(lane.kind, lane.width)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main_ui.gd lane add handler ; insert_at is absolute, -1 appends
# @AI:WHY inherit direction from neighbour: avoids accidental opposing lane in one half
func add_lane(edge_id: int, insert_at: int = -1) -> int:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return -1
	var group := edge.lane_group
	var index := group.lanes.size() if insert_at < 0 else clampi(insert_at, 0, group.lanes.size())
	var forward := true
	if not group.lanes.is_empty():
		forward = group.lanes[mini(index, group.lanes.size() - 1)].forward
	group.insert_lane(index, Lane.new(Lane.DEFAULT_WIDTH, Lane.Kind.MOTOR, forward), 0)
	mark_edge(edge_id)
	changed.emit()
	return index


# @AI:FN <=main_ui.gd median handler ; inserts one median lane at the absolute index
# @AI:WHY inherit direction from neighbour: a median must not flip one half's flow
func add_median(edge_id: int, insert_at: int = -1) -> int:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return -1
	var group := edge.lane_group
	var index := group.lanes.size() if insert_at < 0 else clampi(insert_at, 0, group.lanes.size())
	var forward := true
	if not group.lanes.is_empty():
		forward = group.lanes[mini(index, group.lanes.size() - 1)].forward
	group.insert_lane(index, Lane.new(Lane.DEFAULT_MEDIAN_WIDTH, Lane.Kind.MEDIAN_GREEN, forward), 0)
	mark_edge(edge_id)
	changed.emit()
	return index


# @AI:FN <=main.gd remove lane ; returns clamped new selection
# @AI:INVARIANT minimum 1 lane per edge: zero-lane edges would break markings
func remove_lane(edge_id: int, lane_index: int) -> int:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return -1
	var group := edge.lane_group
	if group.lanes.size() <= LaneGroup.MIN_LANES or lane_index < 0 or lane_index >= group.lanes.size():
		return lane_index
	group.remove_lane_at(lane_index)
	mark_edge(edge_id)
	changed.emit()
	return clampi(lane_index, 0, group.lanes.size() - 1)


# @AI:FN <=main_base.gd:_on_lane_speed_changed ; per lane limit, 0 = unset
func set_lane_speed(edge_id: int, lane_index: int, speed: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.lane_group.set_speed_limit(lane_index, speed)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main_base.gd:_on_lane_speeds_changed ; whole group in one rebuild
func set_lane_speeds(edge_id: int, speeds: PackedInt32Array) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	var group := edge.lane_group
	for i in mini(speeds.size(), group.lanes.size()):
		group.set_speed_limit(i, speeds[i])
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=main_ui.gd:_on_lane_preset_apply_requested ; bulk replace, one rebuild
func apply_lane_preset(edge_id: int, preset: LanePreset) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null or preset == null or preset.lanes.is_empty():
		return
	preset.apply_to(edge)
	mark_edge(edge_id)
	changed.emit()


# @AI:FN <=road_replace.gd:apply_many ; swap type + markings on many roads, one rebuild
# @AI:INVARIANT curve fields stay untouched: replacement must never bend an existing road
func apply_road_presets(edge_ids: PackedInt32Array, preset: RoadPreset, keep_width := false) -> int:
	if preset == null:
		return 0
	var applied := 0
	for eid in edge_ids:
		if not edges.has(eid):
			continue
		preset.write_to(edges[eid], keep_width)
		mark_edge(eid)
		applied += 1
	if applied == 0:
		return 0
	Log.info("road preset applied ids=%d preset=%s" % [applied, preset.id], "road_graph", "apply_road_presets")
	changed.emit()
	return applied


# @AI:BLOCK tags=adjacency,query,weld,pick
# @AI:FN <=main.gd build duplicate guard, demo lane overrides
# @AI:WHY incident list instead of all edges: duplicate guard runs once per build click
func edge_between(a: int, b: int) -> int:
	_ensure_incident()
	for eid in _incident.get(a, PackedInt32Array()):
		if edges[eid].has_node(b):
			return eid
	return -1


# @AI:FN <=add_edge, remove_edge, remove_node, weld_node, clear ; marks the adjacency stale
func _invalidate_incident() -> void:
	_incident_dirty = true


# @AI:FN <=incident_edges, degree, edge_between ; one O(E) pass after a topology change
func _ensure_incident() -> void:
	if not _incident_dirty:
		return
	_incident_dirty = false
	_incident.clear()
	for eid in edges:
		var edge: RoadEdge = edges[eid]
		_append_incident(edge.a, eid)
		if edge.b != edge.a:
			_append_incident(edge.b, eid)


# @AI:FN <=_ensure_incident ; packed arrays are value types, so append then store back
func _append_incident(nid: int, eid: int) -> void:
	var bucket: PackedInt32Array = _incident.get(nid, PackedInt32Array())
	bucket.append(eid)
	_incident[nid] = bucket


# @AI:FN <=road_mesh_builder tangents, main junction rows ; cached adjacency lookup
func incident_edges(node_id: int) -> PackedInt32Array:
	_ensure_incident()
	return _incident.get(node_id, PackedInt32Array())


# @AI:FN <=main.gd info, road_mesh_builder pads ; degree<3 => pass-through/dead-end
func degree(node_id: int) -> int:
	_ensure_incident()
	return _incident.get(node_id, PackedInt32Array()).size()


# @AI:FN <=road_mesh_builder tangent resolution
func other_node(edge_id: int, node_id: int) -> int:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return -1
	return edge.other_node(node_id)


# @AI:FN <=main.gd info (chord length only, not arc length)
func edge_length(edge_id: int) -> float:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return 0.0
	return nodes[edge.a].distance_to(nodes[edge.b])


# @AI:FN <=main.gd preview target, build snap, select/delete pick
func nearest_node(pos: Vector3, max_dist: float) -> int:
	var best := -1
	var best_d := max_dist
	for nid in nodes:
		var d := pos.distance_to(nodes[nid])
		if d < best_d:
			best_d = d
			best = nid
	return best


# @AI:FN <=weld_nearby, main.gd merge tool ; collapse from_id into to_id in place
# @AI:INVARIANT a welded edge keeps its per-end data: the physical end did not move
# @AI:WHY self loops and parallel doubles are dropped: weld must never emit them
func weld_node(from_id: int, to_id: int) -> void:
	if from_id == to_id or not nodes.has(from_id) or not nodes.has(to_id):
		Log.warn("weld ignored: invalid pair %d-%d" % [from_id, to_id], "road_graph", "weld_node")
		return
	Log.info("weld node %d -> %d" % [from_id, to_id], "road_graph", "weld_node")
	mark_all()
	var moved := incident_edges(from_id)
	for eid in moved:
		if not edges.has(eid):
			continue
		var edge: RoadEdge = edges[eid]
		var other := edge.other_node(from_id)
		if other == to_id or edge_between(other, to_id) != -1:
			edges.erase(eid)
			_invalidate_incident()
			continue
		if edge.a == from_id:
			edge.a = to_id
		else:
			edge.b = to_id
		# @AI:WHY per-mutation: edge_between below must see the rewritten endpoint
		_invalidate_incident()
	# @AI:WHY transfer: welding a ramp end into a ground node must not flatten the deck
	if is_zero_approx(get_node_height(to_id)):
		set_node_height(to_id, get_node_height(from_id))
	remove_node(from_id)


# @AI:FN <=main_base._build_click, main.gd merge tool ; collapse every close node pair
# @AI:WHY a junction beside an existing node leaves an untrimmable sliver: weld first
# @AI:INVARIANT keep ids win: the pair always collapses into the kept node
func weld_nearby(radius: float, keep: PackedInt32Array = []) -> void:
	if radius <= 0.0:
		return
	Log.debug("weld nearby radius=%.2f keep=%s" % [radius, str(keep)], "road_graph", "weld_nearby")
	var ids: PackedInt32Array = []
	for nid in nodes:
		ids.append(nid)
	ids.sort()
	for i in ids.size():
		if not nodes.has(ids[i]):
			continue
		for j in range(i + 1, ids.size()):
			if not nodes.has(ids[j]):
				continue
			if nodes[ids[i]].distance_to(nodes[ids[j]]) > radius:
				continue
			var keep_i := keep.has(ids[i])
			var keep_j := keep.has(ids[j])
			if keep_i and keep_j:
				continue
			if keep_j:
				weld_node(ids[i], ids[j])
			else:
				weld_node(ids[j], ids[i])


# @AI:FN <=main.gd select/delete pick
# @AI:WHY tolerance widens by half road width: asphalt clicks must pick the edge
func nearest_edge(pos: Vector3, max_dist: float) -> int:
	var best := -1
	var best_score := INF
	for eid in edges:
		var edge := edges[eid]
		var d := RoadGeometry.distance_to_segment(pos, nodes[edge.a], nodes[edge.b])
		var allowance := max_dist + edge.width * 0.5
		if d <= allowance and d < best_score:
			best_score = d
			best = eid
	return best


# @AI:FN <=set_edge_param, set_edge_end_offset, lane setters
func _edge_or_null(id: int) -> RoadEdge:
	if not edges.has(id):
		Log.warn("edge lookup miss id=%d" % id, "road_graph", "_edge_or_null")
		return null
	return edges[id]


# @AI:BLOCK tags=save.slot,counter,rebuild
# @AI:FN <=road_state.gd:capture ; [next_node, next_edge, next_custom]
func id_counters() -> PackedInt32Array:
	return PackedInt32Array([_next_node, _next_edge, _next_custom])


# @AI:FN <=road_state.gd:apply_to ; stored counters win, max id + 1 is the floor
func restore_ids(saved: PackedInt32Array) -> void:
	if saved.size() < 3:
		return
	_next_node = maxi(int(saved[0]), _max_id(nodes) + 1)
	_next_edge = maxi(int(saved[1]), _max_id(edges) + 1)
	_next_custom = maxi(int(saved[2]), _max_custom_id() + 1)
	Log.debug("ids restored node=%d edge=%d custom=%d" % [_next_node, _next_edge, _next_custom], "road_graph", "restore_ids")
	mark_all()


# @AI:FN <=road_state.gd:apply_to ; one changed emit after an external bulk write
func rebuild() -> void:
	_invalidate_incident()
	Log.debug("graph rebuild nodes=%d edges=%d custom=%d" % [nodes.size(), edges.size(), custom_markings.size()], "road_graph", "rebuild")
	mark_all()
	changed.emit()


# @AI:FN <=restore_ids ; highest key of a node/edge map, 0 when empty
func _max_id(source: Dictionary) -> int:
	var result := 0
	for id in source:
		result = maxi(result, int(id))
	return result


# @AI:FN <=restore_ids ; highest custom link id, 0 when none
func _max_custom_id() -> int:
	var result := 0
	for link in custom_markings:
		result = maxi(result, int(link.get("id", 0)))
	return result


# @AI:FN <=lane setters ; range-checked accessor
func _lane_at(edge_id: int, lane_index: int) -> Lane:
	var edge := _edge_or_null(edge_id)
	if edge == null or lane_index < 0 or lane_index >= edge.lane_group.lanes.size():
		return null
	return edge.lane_group.lanes[lane_index]


# @AI:BLOCK tags=dirty.set,runtime,rebuild.scope
# @AI:FN <=mesh builder ; dedup append, never emits changed
func mark_edge(eid: int) -> void:
	if eid < 0 or _dirty_edges.has(eid):
		return
	_dirty_edges.append(eid)


# @AI:FN <=mesh builder ; dedup append, never emits changed
func mark_node(nid: int) -> void:
	if nid < 0 or _dirty_nodes.has(nid):
		return
	_dirty_nodes.append(nid)


# @AI:FN <=any unmigrated writer ; full rebuild, keeps legacy behaviour
func mark_all() -> void:
	_dirty_all = true


# @AI:FN <=set_edge_curve, reset_edge_curve, set_edge_tangents ; edge + its ends + deg-2 partners
# @AI:WHY a degree-2 node resolves one shared travel tangent: the far edge sweeps with it too
func _mark_tangent_scope(eid: int) -> void:
	mark_edge(eid)
	var edge := _edge_or_null(eid)
	if edge == null:
		return
	for nid in [edge.a, edge.b]:
		mark_node(nid)
		if degree(nid) != 2:
			continue
		for inc in incident_edges(nid):
			if inc != eid:
				mark_edge(inc)


# @AI:FN =>mesh builder:_begin_rebuild ; take-and-clear, one frame of writes merges
# @AI:SCHEMA dirty: all:bool ; edges:PackedInt32Array ; nodes:PackedInt32Array
# @AI:INVARIANT empty scope escalates to all: an unscoped rebuild must never guess
# @AI:SYNC road_mesh_builder.gd:_begin_rebuild
func take_dirty() -> Dictionary:
	var all := _dirty_all or (_dirty_edges.is_empty() and _dirty_nodes.is_empty())
	var result := {
		"all": all,
		"edges": _dirty_edges,
		"nodes": _dirty_nodes,
	}
	_dirty_edges = PackedInt32Array()
	_dirty_nodes = PackedInt32Array()
	_dirty_all = false
	return result
