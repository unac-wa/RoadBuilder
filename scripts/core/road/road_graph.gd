class_name RoadGraph
extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_graph_model|deps=road_edge.gd,road_defaults.gd,lane.gd,lane_group.gd,road_geometry.gd,sidewalk_prop_settings.gd,custom_marking_store.gd,transition_override_store.gd,junction_switch_store.gd,junction_design.gd,graph_adjacency.gd|callers=main.gd,road_mesh_builder.gd|risk=4
#@ai:tags=graph,edge,node,lane.group,marking.store,custom.line,signal,prop,sidewalk.tree,node.props,junction.prop,node.band,node.height,elevation,junction.height.gate,adjacency,incident,seam.key,dirty.set,delete.queue,id.alloc,weld.guard,scope,closure,junction.design,guide.line,channelization,wait.area,junction.group,junction.member,legacy.migration,node.merge,junction.switch,crosswalk,traffic.light,layer.height,pick,diff,incremental
# @AI:INVARIANT road width independent of lane widths; lane widths only drive markings
# @AI:INVARIANT node positions stay planar(y=0); elevation lives in node_heights only
# @AI:INVARIANT every mutation emits changed; mesh builder rebuilds via deferred flush
# @AI:INVARIANT every changed.emit is preceded by mark_all/mark_edge/mark_node/mark_node_face/commit_scoped
# @AI:INVARIANT whole graph replacement(clear/rebuild/load) mark_all; remove/weld/explode/undo use commit_scoped or commit_diff
# @AI:INVARIANT add_edge scopes the job to its own edge, its two ends and every touched junction arm
# @AI:INVARIANT explode only visits candidates queued by edge additions and welds, never all nodes
# @AI:INVARIANT every removed edge or node id is recorded once in the delete queue until a consumer takes it
# @AI:INVARIANT a junction group keeps >= survival_floor live members; prune_junction dissolves the rest
# @AI:INVARIANT no graph edge joins two members of one group: the lane graph links them by rep
# @AI:HAZARD never edit edge/lane fields from outside: use setters so changed fires
# @AI:WHY the paint maps live in stores: this class owns topology, signals and the dirty set only
# @AI:SYNC custom_marking_store.gd:links ; transition_override_store.gd:markings,colors,patterns,medians,pairs ; junction_switch_store.gd:crosswalks,lights

signal changed  # @AI:SIG emit=_commit_all,_commit_node,_commit_node_face,_commit_edge,_commit_custom,commit_scoped,commit_diff,set_junction_crosswalk,set_junction_lights,move_node,set_node_height,move_junction,set_edge_param,toggle_junction_guide_override,seed_pending_transition_guides,set_marking_form,set_marking_color,set_marking_pattern,set_edge_end_offset,set_edge_curve,reset_edge_curve,set_edge_tangents,edit_lane_shape,reorder_lane,set_lane_arrow,set_lane_arrow_size,_insert_lane,remove_lane,apply_road_presets ; connect=main.gd:_ready,road_mesh_builder.gd:setup

# @AI:VAR custom link bulge default, percent of chord; stored per link so links never share a curve
const DEFAULT_CUSTOM_CURVE := 50.0

# @AI:VAR node elevation range: HUD fields share the same window
const HEIGHT_MIN := -50.0
const HEIGHT_MAX := 200.0

# @AI:VAR junction height gate: two decks farther apart than this never fuse into one junction
const JUNCTION_HEIGHT_THRESHOLD := 2.0
const DEFAULT_CLEARANCE := 5.0
var clearance_target := DEFAULT_CLEARANCE

# @AI:VAR manual median link modes: shared by the HUD dropdown and set_transition_median_link
# @AI:SYNC transition_override_store.gd:MedianLink
enum MedianLink {
	AUTO,
	NONE,
	PAIR,
}

# @AI:VAR id -> node position (y=0); id -> edge; ids start at 1 (0 == invalid)
# 编辑会话开关，不随路网存档或撤销操作改变。
var relaxed_build := false
var nodes: Dictionary[int, Vector3] = {}
var edges: Dictionary[int, RoadEdge] = {}

# @AI:VAR id -> elevation in metres; sparse, a missing key means ground level (0)
# @AI:SCHEMA node_heights: nid:int -> float ; shared by every incident edge, so seams never crack
var node_heights: Dictionary[int, float] = {}

# @AI:VAR cached layer table: 0.0 plus distinct node heights ascending; dropped by every height write
var _layer_heights_cache := PackedFloat32Array()
var _layer_heights_valid := false
var _layer_heights_count := 0

# @AI:VAR per node sidewalk prop override: node id -> settings; a missing key follows the global record
# @AI:SCHEMA node_prop_overrides: nid:int -> SidewalkPropSettings ; runtime keys stay int, never strings
var node_prop_overrides: Dictionary[int, SidewalkPropSettings] = {}

# @AI:VAR per node junction design: guide lines, channelization and wait areas of one intersection
# @AI:SCHEMA node_designs: nid:int -> JunctionDesign ; a missing key draws the plain junction
# @AI:INVARIANT dropped only when the node disappears: an edge removal never touches this map
var node_designs: Dictionary[int, JunctionDesign] = {}

# @AI:VAR 新节点待播种默认导向对接, 拓扑完成后统一处理
var _pending_guide_nodes := PackedInt32Array()

# @AI:VAR explode candidates: endpoints touched by edge additions and welds, drained by explode_pending_junctions
var _pending_junction_nodes := PackedInt32Array()

# @AI:VAR last handle-driven edge: degree-2 tangent reload follows the edited edge
var last_curve_edge := -1

# @AI:VAR junction groups: one arm per member node, the group owns the shared centre
# @AI:SCHEMA junctions: jid:int -> JunctionGroup ; node_junction: nid:int -> jid
var junctions: Dictionary[int, JunctionGroup] = {}
var node_junction: Dictionary[int, int] = {}

var _next_node := 1
var _next_edge := 1
var _next_junction := 1

# @AI:VAR single responsibility helpers: paint stores and the adjacency cache
var _custom := CustomMarkingStore.new()
var _transitions := TransitionOverrideStore.new()
var _switches := JunctionSwitchStore.new()
var _adjacency := GraphAdjacency.new()
var _spatial := GraphSpatialIndex.new()

# @AI:VAR custom junction paint: vertex-pair links owned by a junction or transition node
# @AI:SCHEMA custom_markings[]: id:int ; form:int ; pattern:int ; color:int ; curve:float(percent) ; a:anchor ; b:anchor ; anchor=pos,dir,pair,yellow
var custom_markings: Array[Dictionary]:
	get:
		return _custom.links
	set(value):
		_custom.links = value

# @AI:VAR transition paint overrides: node id -> {seam key: MarkingForm}; AUTO = follow both roads
# @AI:SCHEMA transition_markings: nid:int -> (seam_key:String -> MarkingForm:int); seam key = "ea:sa|eb:sb" sorted
var transition_markings: Dictionary[int, Dictionary]:
	get:
		return _transitions.markings
	set(value):
		_transitions.markings = value

# @AI:VAR transition paint colour overrides: node id -> {seam key: MarkingColor}; AUTO = follow both roads
# @AI:SCHEMA transition_colors: nid:int -> (seam_key:String -> MarkingColor:int)
var transition_colors: Dictionary[int, Dictionary]:
	get:
		return _transitions.colors
	set(value):
		_transitions.colors = value

# @AI:VAR transition paint pattern overrides: node id -> {seam key: MarkingPattern}; AUTO = follow both roads
# @AI:SCHEMA transition_patterns: nid:int -> (seam_key:String -> MarkingPattern:int)
var transition_patterns: Dictionary[int, Dictionary]:
	get:
		return _transitions.patterns
	set(value):
		_transitions.patterns = value

# @AI:VAR per node switch: true = medians of both roads are joined across a deg-2 transition
# @AI:SCHEMA transition_medians: nid:int -> bool; a missing key means false, medians stay unjoined
var transition_medians: Dictionary[int, bool]:
	get:
		return _transitions.medians
	set(value):
		_transitions.medians = value

# @AI:VAR manual median pairing per node: overrides the nearest-centre auto pairing
# @AI:SCHEMA transition_median_pairs: nid:int -> Array[PackedInt32Array [edge_a, lane_a, edge_b, lane_b]]; lane_b < 0 = keep unjoined
var transition_median_pairs: Dictionary[int, Array]:
	get:
		return _transitions.pairs
	set(value):
		_transitions.pairs = value

# @AI:VAR per junction crosswalk switch: owned by the instance, no global builder gate exists
# @AI:SCHEMA junction_crosswalks: key:int -> bool; key = -(jid+1) when grouped, nid otherwise
# @AI:SCHEMA a missing key means auto: degree > 2 draws crosswalks, otherwise it does not
var junction_crosswalks: Dictionary[int, bool]:
	get:
		return _switches.crosswalks
	set(value):
		_switches.crosswalks = value

# @AI:VAR per junction traffic light switch: same key and auto rule as junction_crosswalks
# @AI:SCHEMA junction_lights: key:int -> bool; a missing key means auto (degree > 2)
var junction_lights: Dictionary[int, bool]:
	get:
		return _switches.lights
	set(value):
		_switches.lights = value

# @AI:VAR dirty set: incremental rebuild scope; _dirty_all wins over the id lists
var _dirty_edges: PackedInt32Array = PackedInt32Array()
var _dirty_nodes: PackedInt32Array = PackedInt32Array()
# @AI:VAR face-only scope: hull + seam paint of these nodes, their incident edges stay cached
var _dirty_face_nodes: PackedInt32Array = PackedInt32Array()
var _dirty_all := true
# @AI:VAR decal-only marker: the mesh job still runs for the sticker pass, geometry stays untouched
var _dirty_decal := false
# @AI:VAR decal edges: empty means every edge, a list keeps the sticker pass on those roads only
var _dirty_decal_edges: PackedInt32Array = PackedInt32Array()
# @AI:VAR paint-only marker: rebuild the marking layers of these edges, keep every other part
var _dirty_paint_edges: PackedInt32Array = PackedInt32Array()
# @AI:VAR custom layer marker: repaint the custom line overlay only, geometry stays cached
var _dirty_custom := false

# @AI:VAR delete queue: ids the mesh pipeline must evict from its caches, take-and-clear
# @AI:SCHEMA deleted: edges:PackedInt32Array ; nodes:PackedInt32Array, dedup, order irrelevant
# @AI:INVARIANT idempotent: a repeated removal appends nothing, a consumer validates every id
var _deleted_edges: PackedInt32Array = PackedInt32Array()
var _deleted_nodes: PackedInt32Array = PackedInt32Array()

# @AI:VAR sim dirty set: a parallel copy, so the sim never steals a mesh rebuild scope
# @AI:INVARIANT the sim set starts dirty: the first consumer builds the whole lane table
var _sim_dirty_edges: PackedInt32Array = PackedInt32Array()
var _sim_dirty_nodes: PackedInt32Array = PackedInt32Array()
var _sim_dirty_all := true
# @AI:VAR structural marker: an edge, node or group membership changed since the last sim consume
var _sim_structural := false


# @AI:BLOCK tags=graph.reset,custom.line.crud,anchor.identity
# @AI:FN <=main_ui.gd:_on_clear_requested ; resets ids so redo starts at 1
func clear() -> void:
	clearance_target = DEFAULT_CLEARANCE
	Log.info("graph clear nodes=%d edges=%d custom=%d" % [nodes.size(), edges.size(), custom_markings.size()], "road_graph", "clear")
	nodes.clear()
	edges.clear()
	junctions.clear()
	node_junction.clear()
	node_heights.clear()
	_invalidate_layer_heights()
	_spatial.clear()
	_adjacency.invalidate()
	_custom.clear()
	_transitions.clear_all()
	_switches.clear_all()
	node_prop_overrides.clear()
	node_designs.clear()
	_pending_junction_nodes = PackedInt32Array()
	last_curve_edge = -1
	_next_node = 1
	_next_edge = 1
	_next_junction = 1
	clear_deleted_queue()
	_commit_all()


# @AI:FN <=main.gd line tool ; returns the new link id, emits changed
func add_custom_marking(a: Dictionary, b: Dictionary, form: int, color: int = RoadEdge.MarkingColor.AUTO, pattern: int = RoadEdge.MarkingPattern.AUTO, curve: float = DEFAULT_CUSTOM_CURVE) -> int:
	var id := _custom.add(a, b, form, color, pattern, curve)
	_commit_custom()
	return id


# @AI:FN <=main.gd paint popup, line toggle ; silent no-op for unknown ids
func remove_custom_marking(id: int) -> void:
	if not _custom.remove(id):
		return
	_commit_custom()


# @AI:FN <=main.gd paint popup ; form index == RoadEdge.MarkingForm
func set_custom_marking_form(id: int, form: int) -> void:
	if not _custom.set_form(id, form):
		return
	_commit_custom()


# @AI:FN <=main.gd paint popup ; colour index == RoadEdge.MarkingColor
func set_custom_marking_color(id: int, color: int) -> void:
	if not _custom.set_color(id, color):
		return
	_commit_custom()


# @AI:FN <=main.gd line click toggle ; undirected endpoint match, -1 = not linked
func find_custom_marking(a: Dictionary, b: Dictionary) -> int:
	return _custom.find(a, b)


# @AI:FN <=main.gd paint popup ; true while a link id still exists
func has_custom_marking(id: int) -> bool:
	return _custom.has_link(id)


# @AI:FN <=find_custom_marking ; form index of one link, AUTO when absent
func get_custom_marking_form(id: int) -> int:
	return _custom.form_of(id)


# @AI:FN <=main.gd paint popup ; colour index of one link, AUTO when absent
func get_custom_marking_color(id: int) -> int:
	return _custom.color_of(id)


# @AI:FN <=main.gd paint popup ; pattern index of one link, AUTO when absent
func get_custom_marking_pattern(id: int) -> int:
	return _custom.pattern_of(id)


# @AI:FN <=main.gd paint popup ; pattern index == RoadEdge.MarkingPattern
func set_custom_marking_pattern(id: int, pattern: int) -> void:
	if not _custom.set_pattern(id, pattern):
		return
	_commit_custom()


# @AI:FN <=main.gd paint popup ; curve percent of one link, default when absent
func get_custom_marking_curve(id: int) -> float:
	return _custom.curve_of(id, DEFAULT_CUSTOM_CURVE)


# @AI:FN <=main.gd paint popup ; writes this link only, sibling junction links stay untouched
func set_custom_marking_curve(id: int, curve: float) -> void:
	if not _custom.set_curve(id, curve, DEFAULT_CUSTOM_CURVE):
		return
	_commit_custom()


# @AI:BLOCK tags=transition.override,seam.key
# @AI:FN =>MarkingRowKey.seam ; <=marking_popup.gd, mesh_snapshot.gd ; seam key joins both slot ends, order-independent
# @AI:WHY static: the mesh snapshot rebuilds the same key without a live graph instance
static func transition_mark_key(edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> String:
	return MarkingRowKey.seam(edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=context/mesh_context.gd:_snap_transition_form, marking_popup.gd:_open_marking_popup ; AUTO when no override
func get_transition_form(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	return _transitions.form_of(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=marking_popup.gd transition popup ; overrides one seam only, both roads keep their forms
func set_transition_form(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, form: int) -> void:
	if not _transitions.set_form(nid, edge_a, slot_a, edge_b, slot_b, form):
		return
	_commit_node_face(nid)


# @AI:FN <=context/mesh_context.gd:_snap_transition_color, marking_popup.gd:_open_marking_popup ; AUTO when no override
func get_transition_color(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	return _transitions.color_of(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=marking_popup.gd transition popup ; colour override of one seam, AUTO cleared
func set_transition_color(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, color: int) -> void:
	if not _transitions.set_color(nid, edge_a, slot_a, edge_b, slot_b, color):
		return
	_commit_node_face(nid)


# @AI:FN <=context/mesh_context.gd:_snap_transition_pattern, marking_popup.gd:_open_marking_popup ; AUTO when no override
func get_transition_pattern(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	return _transitions.pattern_of(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=marking_popup.gd transition popup ; pattern override of one seam, AUTO cleared
func set_transition_pattern(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, pattern: int) -> void:
	if not _transitions.set_pattern(nid, edge_a, slot_a, edge_b, slot_b, pattern):
		return
	_commit_node_face(nid)


# @AI:FN <=context/mesh_context.gd:_snap_transition_median, selection_presenter.gd:_update_info ; default off
func get_transition_median(nid: int) -> bool:
	return _transitions.median_of(nid)


# @AI:FN <=hud.transition_median_toggled -> main_ui._on_transition_median_toggled ; per node switch
func set_transition_median(nid: int, on: bool) -> void:
	if not _transitions.set_median(nid, on):
		return
	_commit_node_face(nid)


# @AI:FN <=context/mesh_context.gd:_snap_transition_median_pairs, selection_presenter.gd:_build_median_pair_entries ; raw manual rows, empty = fully auto
func get_transition_median_pairs(nid: int) -> Array:
	return _transitions.pairs_of(nid)


# @AI:FN <=hud.transition_median_pair_changed -> main_ui._on_transition_median_pair_changed
# @AI:INVARIANT mode: 0 = auto, 1 = keep unjoined, 2 = join peer; a rewrite drops every conflicting row
# @AI:WHY one method for all three: the HUD row is a single dropdown, a split API would rebuild twice
func set_transition_median_link(nid: int, edge: int, lane: int, mode: int, peer_edge: int, peer_lane: int) -> void:
	if not nodes.has(nid) or edge < 0 or lane < 0:
		return
	if mode == MedianLink.PAIR and (peer_edge < 0 or peer_lane < 0):
		return
	_transitions.set_median_link(nid, edge, lane, mode, peer_edge, peer_lane)
	_commit_node_face(nid)


# @AI:BLOCK tags=junction.switch,crosswalk,traffic.light
# @AI:FN <=selection_presenter.gd:_update_info, mesh_context.gd:snap_crosswalk ; stable key of one instance switch
# @AI:WHY group id: members may be merged away, the group id keeps the flag on the same intersection
# @AI:WHY negative: node ids start at 1, a bare group id would collide with a plain node id
func junction_switch_key(nid: int) -> int:
	var jid := junction_of(nid)
	return -(jid + 1) if jid >= 0 else nid


# @AI:FN <=mesh_context.gd:snap_crosswalk, selection_presenter.gd:_update_info ; auto default when no row
func get_junction_crosswalk(nid: int) -> bool:
	return _switches.crosswalk_of(junction_switch_key(nid), _switch_auto(nid))


# @AI:FN <=main_ui.gd:_on_crosswalks_toggled ; one instance only, writing the auto value erases the row
# @AI:SIG emit=changed ; connect=main.gd:_ready,road_mesh_builder.gd:setup
func set_junction_crosswalk(nid: int, on: bool) -> void:
	if not nodes.has(nid):
		return
	if not _switches.set_crosswalk(junction_switch_key(nid), on, _switch_auto(nid)):
		return
	_mark_junction_switch(nid)
	changed.emit()


# @AI:FN <=mesh_context.gd:snap_lights, selection_presenter.gd:_update_info, sim_world.gd:_junction_lights_on ; auto default when no row
func get_junction_lights(nid: int) -> bool:
	return _switches.light_of(junction_switch_key(nid), _switch_auto(nid))


# @AI:FN <=main_ui.gd:_on_lights_toggled ; one instance only, writing the auto value erases the row
# @AI:SIG emit=changed ; connect=main.gd:_ready,road_mesh_builder.gd:setup
func set_junction_lights(nid: int, on: bool) -> void:
	if not nodes.has(nid):
		return
	if not _switches.set_light(junction_switch_key(nid), on, _switch_auto(nid)):
		return
	_mark_junction_switch(nid)
	changed.emit()


# @AI:FN <=get_junction_crosswalk, get_junction_lights ; a real intersection is on, a pass-through is off
func _switch_auto(nid: int) -> bool:
	return junction_degree(nid) > 2


# @AI:FN <=set_junction_crosswalk, set_junction_lights ; dirty the parts this switch repaints
# @AI:WHY panel key: the hull zebra parts are rebuilt under the group rep
# @AI:WHY self members: a member outside panel_members draws its own faces and zebras
func _mark_junction_switch(nid: int) -> void:
	var group := junction_group(junction_of(nid))
	if group == null:
		mark_node(nid)
		return
	if group.has_panel():
		mark_node(group.rep)
	for member in group.members:
		if group.panel_members.has(member):
			continue
		mark_node(member)


# @AI:BLOCK tags=junction.marking.clear,transition.override,custom.line
# @AI:FN <=marking_popup.gd:_on_junction_markings_clear_requested ; one scoped dirty set + one emit for the whole wipe
# @AI:INVARIANT crosswalk slots are never touched here: they can only be hidden, not deleted
func clear_junction_markings(node_id: int, seam_keys: PackedStringArray = PackedStringArray()) -> void:
	if not nodes.has(node_id):
		return
	var seam_dirty := _transitions.mark_seams_none(node_id, seam_keys)
	var custom_dirty := _custom.drop_for_node(node_id)
	if not seam_dirty and not custom_dirty:
		return
	if seam_dirty:
		mark_node_face(node_id)
	if custom_dirty:
		mark_custom()
	changed.emit()


# @AI:BLOCK tags=node.crud,edge.crud,face.offset,curve,node.height,elevation
# @AI:FN <=main_base.gd:_create_demo_network ; <=main_input.gd:_build_click ; returns new id
func add_node(pos: Vector3, height := 0.0) -> int:
	var id := _next_node
	_next_node += 1
	nodes[id] = Vector3(pos.x, 0.0, pos.z)
	_spatial.touch_node(self, id)
	if not is_zero_approx(height):
		node_heights[id] = clampf(height, HEIGHT_MIN, HEIGHT_MAX)
		_invalidate_layer_heights()
	Log.debug("node add id=%d pos=(%.1f, %.1f) height=%.2f" % [id, pos.x, pos.z, get_node_height(id)], "road_graph", "add_node")
	_queue_guide_node(id)
	# @AI:WHY no emit: a node without edges has no mesh, so the first build click stays free
	return id


# @AI:FN <=mesh builder elevation profile, HUD push, save ; 0 = ground level
func get_node_height(nid: int) -> float:
	return node_heights.get(nid, 0.0)


# @AI:FN <=ground_probe.gd:surface_height ; distinct node heights plus the plan plane, ascending
# @AI:WHY cached: every hover frame reads the layer table before the deck probes
func layer_heights() -> PackedFloat32Array:
	if _layer_heights_valid and node_heights.size() == _layer_heights_count:
		return _layer_heights_cache
	var heights := PackedFloat32Array([0.0])
	for nid in node_heights:
		var height := get_node_height(int(nid))
		var known := false
		for existing in heights:
			if is_equal_approx(existing, height):
				known = true
				break
		if not known:
			heights.append(height)
	heights.sort()
	_layer_heights_cache = heights
	_layer_heights_valid = true
	_layer_heights_count = node_heights.size()
	return _layer_heights_cache


# @AI:FN <=height writers, clear, rebuild ; drops the cached layer table
func _invalidate_layer_heights() -> void:
	_layer_heights_valid = false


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
	_invalidate_layer_heights()
	mark_node(nid)
	if junction_of(nid) >= 0:
		_mark_junction_group(nid)
	else:
		_mark_affected_scope(incident_edges(nid))
	changed.emit()


# @AI:FN <=main.gd node drag (select tool)
# @AI:WHY closure scope: incident roads plus every junction at either end must re-sweep its arms
func move_node(id: int, pos: Vector3) -> void:
	if not nodes.has(id):
		return
	var target := Vector3(pos.x, 0.0, pos.z)
	if nodes[id] == target:
		return
	nodes[id] = target
	_spatial.touch_node(self, id)
	mark_node_face(id)
	mark_sim_node(id)
	if junction_of(id) >= 0:
		_mark_junction_group(id)
	else:
		_mark_affected_scope(incident_edges(id))
	changed.emit()


# @AI:FN <=main.gd junction drag ; translate every member so the junction keeps its shape
# @AI:WHY one delta per member: the members of a fresh junction coincide, a shared target would collapse them
# @AI:SIG emit=changed ; connect=road_mesh_builder rebuild, sim_world dirty consume
func move_junction(jid: int, delta: Vector3) -> void:
	var group := junction_group(jid)
	if group == null:
		return
	if is_zero_approx(delta.x) and is_zero_approx(delta.z):
		return
	for nid in group.members:
		if not nodes.has(nid):
			continue
		var pos: Vector3 = nodes[nid]
		nodes[nid] = Vector3(pos.x + delta.x, 0.0, pos.z + delta.z)
		_spatial.touch_node(self, nid)
	refresh_junction(jid)
	var seeds := PackedInt32Array()
	for nid in group.members:
		if not nodes.has(nid):
			continue
		mark_node_face(nid)
		mark_sim_node(nid)
		seeds.append_array(incident_edges(nid))
	_mark_affected_scope(seeds)
	changed.emit()


# @AI:FN <=main.gd delete handlers ; cascades incident edges
# @AI:WHY two-pass: erase after iteration avoids dictionary mutation during loop
func remove_node(id: int) -> void:
	if not nodes.has(id):
		Log.warn("node remove ignored: id=%d missing" % id, "road_graph", "remove_node")
		return
	var doomed := incident_edges(id)
	var jid := junction_of(id)
	var group_members := PackedInt32Array()
	if jid >= 0:
		group_members = junction_members(id).duplicate()
	var touched := PackedInt32Array()
	for eid in doomed:
		var doomed_edge: RoadEdge = edges[eid]
		var other := doomed_edge.other_node(id)
		_spatial.touch_edge(self, doomed_edge)
		edges.erase(eid)
		_record_deleted_edge(eid)
		if not touched.has(other):
			touched.append(other)
	_adjacency.invalidate()
	_forget_node(id)
	var seed_nodes := touched.duplicate()
	_detach_incomplete_ramps(seed_nodes)
	for member in group_members:
		if nodes.has(member) and not seed_nodes.has(member):
			seed_nodes.append(member)
	var seed_edges := PackedInt32Array()
	for nid in seed_nodes:
		if not nodes.has(nid):
			continue
		if junction_of(nid) >= 0:
			refresh_junction(junction_of(nid))
		for inc in incident_edges(nid):
			if not seed_edges.has(inc):
				seed_edges.append(inc)
	Log.info("node remove id=%d cascade_edges=%d" % [id, doomed.size()], "road_graph", "remove_node")
	# @AI:WHY always emit: even an empty scope owns deleted ids the mesh must evict from its caches
	commit_scoped(seed_nodes, seed_edges)


# @AI:FN <=main.gd delete tool, delete selection ; removes every member edge and node of one group
# @AI:WHY whole group: deleting the rep alone would leave an armless hull and orphan members behind
# @AI:SIG emit=changed ; connect=road_mesh_builder rebuild, main_ui._on_graph_changed
func remove_junction(jid: int) -> void:
	var group := junction_group(jid)
	if group == null:
		return
	var doomed := PackedInt32Array()
	var touched := PackedInt32Array()
	for nid in group.members:
		for eid in incident_edges(nid):
			if not doomed.has(eid):
				doomed.append(eid)
				touched.append(other_node(eid, nid))
	for eid in doomed:
		_spatial.touch_edge(self, edges[eid])
		edges.erase(eid)
		_record_deleted_edge(eid)
		_transitions.prune_links(eid)
	_adjacency.invalidate()
	_spatial.touch_group(jid)
	junctions.erase(jid)
	_detach_incomplete_ramps(touched)
	for nid in group.members:
		node_junction.erase(nid)
		if nodes.has(nid):
			_forget_node(nid)
	Log.info("group=%d rep=%d edges=%d nodes=%d" % [jid, group.rep, doomed.size(), group.members.size()], "junction", "remove_junction")
	var seed_nodes := PackedInt32Array()
	for nid in touched:
		if nodes.has(nid) and not seed_nodes.has(nid):
			seed_nodes.append(nid)
	var seed_edges := PackedInt32Array()
	for nid in seed_nodes:
		if junction_of(nid) >= 0:
			refresh_junction(junction_of(nid))
		for inc in incident_edges(nid):
			if not seed_edges.has(inc):
				seed_edges.append(inc)
	commit_scoped(seed_nodes, seed_edges)


# @AI:FN <=remove_node, remove_edge_cascade, remove_junction, weld_node ; drops one node and its junction side data
# @AI:WHY no emit: callers commit one scoped dirty set after the topology settles
func _forget_node(id: int) -> void:
	nodes.erase(id)
	_record_deleted_node(id)
	_spatial.touch_node(self, id)
	node_heights.erase(id)
	_invalidate_layer_heights()
	_transitions.forget_node(id)
	node_prop_overrides.erase(id)
	node_designs.erase(id)
	# @AI:WHY after the erase: prune_junction must not count a node that is already gone
	_detach_junction(id)


# @AI:FN <=main.gd build click, demo network ; rejects self/duplicate/missing
# @AI:HAZARD lane group is deep-copied: callers may pass one shared source group
func add_edge(a: int, b: int, defaults: RoadDefaults = null, lane_source: LaneGroup = null, kind: RoadEdge.Kind = RoadEdge.Kind.ROAD) -> int:
	if a == b:
		Log.warn("edge add rejected: self loop node=%d" % a, "road_graph", "add_edge")
		return -1
	if not nodes.has(a) or not nodes.has(b):
		Log.warn("edge add rejected: missing node %d-%d" % [a, b], "road_graph", "add_edge")
		return -1
	# @AI:WHY same group: the lane graph joins the arms at the rep, an internal edge would double it
	if junction_of(a) >= 0 and junction_of(a) == junction_of(b):
		Log.warn("edge add rejected: %d-%d inside one junction" % [a, b], "road_graph", "add_edge")
		return -1
	if edge_between(a, b) != -1:
		Log.debug("edge add skipped: %d-%d already linked" % [a, b], "road_graph", "add_edge")
		return -1
	if not node_accepts_kind(a, kind) or not node_accepts_kind(b, kind):
		return -1
	var id := _next_edge
	_next_edge += 1
	var road := defaults if defaults != null else RoadDefaults.new()
	var edge := RoadEdge.new(a, b)
	edge.kind = kind
	edge.width = road.width if defaults != null or not edge.is_sidewalk() else RoadEdge.DEFAULT_SIDEWALK_WIDTH
	edge.sidewalk_left = road.sidewalk_left
	edge.sidewalk_right = road.sidewalk_right
	edge.stop_solid = road.stop_solid
	edge.lane_group = lane_source.copy() if lane_source != null else LaneGroup.make_default()
	edge.enforce_kind()
	edges[id] = edge
	_adjacency.invalidate()
	_spatial.touch_edge(self, edge)
	# @AI:WHY endpoints: an old dead end joined by this edge becomes a new degree-2 transition
	_queue_guide_node(a)
	_queue_guide_node(b)
	Log.info("edge add id=%d %d-%d width=%.2f lanes=%d" % [id, a, b, edge.width, edge.lane_group.lane_count()], "road_graph", "add_edge")
	_commit_edge_added(id, a, b)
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
	# @AI:WHY same group: the lane graph joins the arms at the rep, an internal edge would double it
	if junction_of(a) >= 0 and junction_of(a) == junction_of(b):
		Log.warn("edge add rejected: %d-%d inside one junction" % [a, b], "road_graph", "add_edge_from_template")
		return -1
	if edge_between(a, b) != -1:
		Log.debug("edge add skipped: %d-%d already linked" % [a, b], "road_graph", "add_edge_from_template")
		return -1
	if not node_accepts_kind(a, template.kind) or not node_accepts_kind(b, template.kind):
		return -1
	var id := _next_edge
	_next_edge += 1
	var edge := template.copy()
	edge.bridge_piers = PackedFloat32Array()
	edge.a = a
	edge.b = b
	edges[id] = edge
	_adjacency.invalidate()
	_spatial.touch_edge(self, edge)
	_queue_guide_node(a)
	_queue_guide_node(b)
	Log.info("edge add from template id=%d %d-%d width=%.2f lanes=%d" % [id, a, b, edge.width, edge.lane_group.lane_count()], "road_graph", "add_edge_from_template")
	_commit_edge_added(id, a, b)
	return id


# @AI:FN <=main.gd delete handlers
func remove_edge(id: int) -> void:
	if not edges.has(id):
		Log.warn("edge remove ignored: id=%d missing" % id, "road_graph", "remove_edge")
		return
	var edge: RoadEdge = edges[id]
	var ends := PackedInt32Array([edge.a, edge.b])
	_spatial.touch_edge(self, edge)
	edges.erase(id)
	_record_deleted_edge(id)
	_adjacency.invalidate()
	_transitions.prune_links(id)
	var seed_edges := PackedInt32Array()
	for nid in ends:
		if not nodes.has(nid):
			continue
		if junction_of(nid) >= 0:
			refresh_junction(junction_of(nid))
		for inc in incident_edges(nid):
			if not seed_edges.has(inc):
				seed_edges.append(inc)
	Log.info("edge remove id=%d" % id, "road_graph", "remove_edge")
	commit_scoped(ends, seed_edges)


# @AI:FN <=main.gd delete handlers ; removes the road, then any endpoint left with no arm
# @AI:WHY an orphan node would still render as a split/merge dot after its road is gone
func remove_edge_cascade(id: int) -> void:
	if not edges.has(id):
		Log.warn("edge cascade remove ignored: id=%d missing" % id, "road_graph", "remove_edge_cascade")
		return
	var edge: RoadEdge = edges[id]
	var ends := PackedInt32Array([edge.a, edge.b])
	_spatial.touch_edge(self, edge)
	edges.erase(id)
	_record_deleted_edge(id)
	_adjacency.invalidate()
	_transitions.prune_links(id)
	var pruned := 0
	var seed_nodes := PackedInt32Array()
	for nid in ends:
		if not nodes.has(nid):
			continue
		if degree(nid) == 0:
			var jid := junction_of(nid)
			var group_members := junction_members(nid).duplicate() if jid >= 0 else PackedInt32Array()
			_forget_node(nid)
			pruned += 1
			for member in group_members:
				if nodes.has(member) and not seed_nodes.has(member):
					seed_nodes.append(member)
		elif not seed_nodes.has(nid):
			seed_nodes.append(nid)
	_detach_incomplete_ramps(seed_nodes)
	var seed_edges := PackedInt32Array()
	for nid in seed_nodes:
		if not nodes.has(nid):
			continue
		if junction_of(nid) >= 0:
			refresh_junction(junction_of(nid))
		for inc in incident_edges(nid):
			if not seed_edges.has(inc):
				seed_edges.append(inc)
	Log.info("edge cascade remove id=%d pruned_nodes=%d" % [id, pruned], "road_graph", "remove_edge_cascade")
	# @AI:WHY always emit: the delete queue alone still needs one scoped mesh job
	commit_scoped(seed_nodes, seed_edges)


# 删除一条主路臂后两个成员可能都还存在。此时解除连接，让剩余道路各自重建端面。
# 仅在删除操作结束时处理，避免切分道路的中间状态拆掉完整匝道。
func _detach_incomplete_ramps(touched: PackedInt32Array) -> void:
	for nid in touched.duplicate():
		var group := junction_group(junction_of(nid))
		if group == null or not group.ramp:
			continue
		var expected := 2 if nid == group.rep else 1
		if degree(nid) == expected:
			continue
		for member in group.members:
			if not touched.has(member):
				touched.append(member)
		remove_junction_member(group.id, nid)


# @AI:FN <=main_ui.gd:_on_setting_changed ; RoadEdge.Param whitelist
# @AI:WHY closure scope: width and sidewalk reshape the arm faces and sibling trims; stop line is paint only
func set_edge_param(id: int, param: int, value: float) -> void:
	var edge := _edge_or_null(id)
	if edge == null:
		return
	edge.set_param(param, value)
	if param == RoadEdge.Param.STOP_SOLID:
		mark_edge(id)
	else:
		_mark_tangent_scope(id)
	changed.emit()


# @AI:BLOCK tags=prop.override,sidewalk.tree,node.props,junction.prop
# @AI:FN <=main_ui.gd prop settings handler, HUD edge override ; null clears the override
# @AI:WHY no rebuild call: the prop builder listens to the mesh_rebuilt signal
func set_edge_prop_override(eid: int, settings: SidewalkPropSettings) -> void:
	if not edges.has(eid):
		return
	var edge: RoadEdge = edges[eid]
	edge.set_prop_override(settings)
	_commit_edge(eid)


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
	_commit_node(nid)


# @AI:BLOCK tags=junction.design,guide.line,channelization,wait.area
# @AI:FN <=mesh snapshot, HUD junction panel ; null when the node never got a design
# @AI:WHY no auto create: a read must not dirty the graph or emit changed
func get_junction_design(nid: int) -> JunctionDesign:
	return node_designs.get(nid, null)


# @AI:FN <=HUD first edit of one node ; null for an unknown node
# @AI:WHY register without emit: the caller follows with set_junction_design and one rebuild
func get_or_create_junction_design(nid: int) -> JunctionDesign:
	if not nodes.has(nid):
		return null
	var existing: JunctionDesign = node_designs.get(nid, null)
	if existing != null:
		return existing
	var created := JunctionDesign.new()
	node_designs[nid] = created
	return created


# @AI:FN <=HUD junction panel ; null clears the row, deep copy keeps the caller isolated
func set_junction_design(nid: int, design: JunctionDesign) -> void:
	if not nodes.has(nid):
		return
	if design != null:
		node_designs[nid] = design.copy()
	else:
		node_designs.erase(nid)
	_commit_node(nid)


# @AI:FN <=main_ui.gd:_guide_pick_click ; 已存在则删除, 否则追加; true = 新增, false = 删除
# @AI:SIG emit=main.gd:_on_graph_changed ; precedes=mark_node
func toggle_junction_guide_override(nid: int, in_edge: int, in_lane: int, out_edge: int, out_lane: int) -> bool:
	if not nodes.has(nid):
		return false
	var design := get_or_create_junction_design(nid)
	if design == null:
		return false
	var added := true
	if design.has_guide_override(in_edge, in_lane, out_edge, out_lane):
		design.remove_guide_override(in_edge, in_lane, out_edge, out_lane)
		added = false
	else:
		design.add_guide_override(in_edge, in_lane, out_edge, out_lane)
	# A guided exit also determines the path painted inside a waiting area.
	mark_decal()
	if design.wait_for(in_edge, in_lane).x != JunctionDesign.WaitKind.NONE:
		mark_node(nid)
	else:
		mark_sim_node(nid)
	changed.emit()
	return added


# @AI:FN <=add_node, add_edge, add_edge_from_template ; 候选节点去重登记, 拓扑完成后统一判定
func _queue_guide_node(nid: int) -> void:
	if nid < 0 or not nodes.has(nid):
		return
	if not _pending_guide_nodes.has(nid):
		_pending_guide_nodes.append(nid)


# @AI:FN <=main.gd press branch ; 新生成或新成为 deg-2 的节点两端同向车道数均衡时写入默认对齐对接
# @AI:SIG emit=main.gd:_on_graph_changed ; precedes=main_input.gd:_end_edit commit
func seed_pending_transition_guides() -> void:
	if _pending_guide_nodes.is_empty():
		return
	var pending := _pending_guide_nodes
	_pending_guide_nodes = PackedInt32Array()
	var touched := false
	for nid in pending:
		touched = _seed_transition_guides(int(nid)) or touched
	if touched:
		changed.emit()


# @AI:FN <=seed_pending_transition_guides ; 仅 deg-2 且无手动对接时播种
func _seed_transition_guides(nid: int) -> bool:
	if not nodes.has(nid) or degree(nid) != 2:
		return false
	# 匝道主路的代表节点本身只有两条边，分支在另一个成员上。
	# 写入普通过渡段的直行绑定会使外侧车道失去按路线驶出的机会。
	var group := junction_group(junction_of(nid))
	if group != null and group.ramp:
		return false
	var ids := incident_edges(nid)
	if ids.size() != 2:
		return false
	var existing: JunctionDesign = node_designs.get(nid, null)
	if existing != null and not existing.guide_overrides.is_empty():
		return false
	var rows := _transition_guide_rows(nid, ids[0], ids[1])
	if rows.is_empty():
		return false
	var design := get_or_create_junction_design(nid)
	for row in rows:
		design.add_guide_override(row.x, row.y, row.z, row.w)
	mark_node(nid)
	return true


# @AI:FN <=_seed_transition_guides ; 双向分别判定, 均衡才配对
func _transition_guide_rows(nid: int, e0: int, e1: int) -> Array[Vector4i]:
	var rows: Array[Vector4i] = []
	_append_guide_rows(nid, e0, e1, rows)
	_append_guide_rows(nid, e1, e0, rows)
	return rows


# @AI:FN <=_transition_guide_rows ; 进口/出口同向车道数相等则按序号 i->i 配对
func _append_guide_rows(nid: int, in_edge: int, out_edge: int, rows: Array[Vector4i]) -> void:
	var in_lanes := _travel_lanes_at_node(nid, in_edge, true)
	var out_lanes := _travel_lanes_at_node(nid, out_edge, false)
	if in_lanes.is_empty() or in_lanes.size() != out_lanes.size():
		return
	for i in in_lanes.size():
		rows.append(Vector4i(in_edge, in_lanes[i], out_edge, out_lanes[i]))


# @AI:FN <=_append_guide_rows ; 非隔离带同向车道, 按行驶方向左->右排序
# @AI:INVARIANT lane.forward = b->a 行驶: forward 车道反向取序号才能左右对齐
func _travel_lanes_at_node(nid: int, eid: int, entering: bool) -> PackedInt32Array:
	var result := PackedInt32Array()
	if not edges.has(eid):
		return result
	var edge: RoadEdge = edges[eid]
	var at_a := edge.a == nid
	var slots := PackedInt32Array()
	for i in edge.lane_group.lanes.size():
		var lane: Lane = edge.lane_group.lanes[i]
		if Lane.is_median(lane.kind):
			continue
		if (lane.forward == at_a) != entering:
			continue
		slots.append(i)
	if not slots.is_empty() and edge.lane_group.lanes[slots[0]].forward:
		for i in range(slots.size() - 1, -1, -1):
			result.append(slots[i])
	else:
		result = slots
	return result


# @AI:FN <=main.gd marking form handler ; sparse override, rebuilds paint
func set_marking_form(edge_id: int, slot: int, form: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.set_marking_form(slot, form)
	# @AI:WHY paint only: the row shape lives in the marking layer, the ribbon and hull do not read it
	mark_edge_paint(edge_id)
	changed.emit()


# @AI:FN <=main.gd marking colour handler ; sparse override, rebuilds paint
func set_marking_color(edge_id: int, slot: int, color: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.set_marking_color(slot, color)
	# @AI:WHY paint only: the colour picks a marking layer material, the road surface is untouched
	mark_edge_paint(edge_id)
	changed.emit()


# @AI:FN <=HUD crosswalk rows ; band depth per end, rebuilds the owner edge
func set_crosswalk_length(edge_id: int, at_b: bool, length: float) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.set_crosswalk_length(at_b, length)
	_commit_edge(edge_id)


# @AI:FN <=main.gd marking pattern handler ; sparse override, rebuilds paint
func set_marking_pattern(edge_id: int, slot: int, pattern: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.set_marking_pattern(slot, pattern)
	# @AI:WHY paint only: a dash pattern changes the row quads, never the swept surface
	mark_edge_paint(edge_id)
	changed.emit()


# @AI:FN <=main.gd lane offset handler ; shifts lane group paint and tints
func set_lane_offset(edge_id: int, value: float) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null or edge.is_sidewalk():
		return
	edge.lane_group.offset = value
	_commit_edge(edge_id)


# @AI:FN <=main.gd arm row spin + gizmo drag
# @AI:INVARIANT slide is setback only: negative would push the face inside the hull
# @AI:WHY handle drag: the face trim moves, so every arm of both junction ends must re-sweep
func set_edge_end_offset(edge_id: int, at_b: bool, lateral: float, slide: float) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	# @AI:WHY drag emits every mouse move: identical writes must not rebuild the whole mesh
	var setback := maxf(0.0, slide)
	if is_equal_approx(edge.get_offset(at_b), lateral) and is_equal_approx(edge.get_slide(at_b), setback):
		return
	edge.set_end_offset(at_b, lateral, slide)
	_mark_tangent_scope(edge_id)
	changed.emit()


# @AI:FN <=main.gd handle drag ; enables manual_curve
# @AI:INVARIANT ctrl args stay endpoint-relative
func set_edge_curve(edge_id: int, ctrl_a: Vector3, ctrl_b: Vector3) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	var a := Vector3(ctrl_a.x, 0.0, ctrl_a.z)
	var b := Vector3(ctrl_b.x, 0.0, ctrl_b.z)
	if edge.manual_curve and edge.ctrl_a == a and edge.ctrl_b == b:
		return
	edge.ctrl_a = a
	edge.ctrl_b = b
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
# Apply a type change and the resulting width change in one graph notification.
func edit_lane_shape(edge_id: int, index: int, kind: int, width: float, locked: bool) -> void:
	var lane := _lane_at(edge_id, index)
	if lane == null or not is_finite(width):
		return
	kind = Lane.clamp_kind(kind)
	var fitted := Lane.edit_width(kind, width)
	var delta := fitted - lane.width
	if kind == lane.kind and is_zero_approx(delta):
		return
	lane.kind = kind
	lane.width = fitted
	if locked and not is_zero_approx(delta):
		set_edge_param(edge_id, RoadEdge.Param.WIDTH, edges[edge_id].width + delta)
	else:
		_mark_tangent_scope(edge_id)
		changed.emit()


# Boundary markings stay in their physical slots. Lane-specific references follow the move.
func reorder_lane(edge_id: int, source: int, target: int) -> void:
	if source == target or _lane_at(edge_id, source) == null or _lane_at(edge_id, target) == null:
		return
	var group := edges[edge_id].lane_group
	group.speed_limits.resize(group.lane_count())
	var order := range(group.lane_count())
	order.remove_at(source)
	order.insert(target, source)
	var moved := group.lanes[source]
	var speed := group.speed_limits[source]
	group.remove_lane_at(source)
	group.insert_lane(target, moved, speed)
	var index_map := PackedInt32Array()
	index_map.resize(order.size())
	for i in order.size():
		index_map[order[i]] = i
	_remap_lane_references(edge_id, index_map)
	_mark_tangent_scope(edge_id)
	changed.emit()


# Each old index maps to its new index or to -1 when that lane was removed.
func _remap_lane_references(edge_id: int, index_map: PackedInt32Array) -> void:
	for design in node_designs.values():
		if design == null:
			continue
		design.remap_lane_controls(edge_id, index_map)
		for i in range(design.guide_overrides.size() - 1, -1, -1):
			var row: Vector4i = design.guide_overrides[i]
			if row.x != edge_id and row.z != edge_id:
				continue
			if row.x == edge_id:
				row.y = _remap_lane_index(index_map, row.y)
			if row.z == edge_id:
				row.w = _remap_lane_index(index_map, row.w)
			if row.y < 0 or row.w < 0:
				design.guide_overrides.remove_at(i)
			else:
				design.guide_overrides[i] = row
	for nid in transition_median_pairs.keys():
		var pairs := transition_median_pairs[nid]
		for i in range(pairs.size() - 1, -1, -1):
			var pair: PackedInt32Array = pairs[i]
			var removed := false
			for offset in [0, 2]:
				if pair[offset] == edge_id:
					pair[offset + 1] = _remap_lane_index(index_map, pair[offset + 1])
					removed = removed or pair[offset + 1] < 0
			if removed:
				pairs.remove_at(i)
			else:
				pairs[i] = pair
		if pairs.is_empty():
			transition_median_pairs.erase(nid)


static func _remap_lane_index(index_map: PackedInt32Array, index: int) -> int:
	return index_map[index] if index >= 0 and index < index_map.size() else -1


# @AI:FN <=main.gd lane handlers + demo overrides
func set_lane_width(edge_id: int, lane_index: int, width: float) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.width = width
	_commit_edge(edge_id)


# @AI:FN <=main_base.gd:_on_lane_setback_changed ; manual junction stop-line retreat
func set_lane_setback(edge_id: int, lane_index: int, value: float) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.setback = clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	_commit_edge(edge_id)


# @AI:FN <=main_base.gd:_on_lane_arrow_changed ; per lane guidance arrow shape
func set_lane_arrow(edge_id: int, lane_index: int, arrow: int) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.arrow = Lane.clamp_arrow(arrow)
	# @AI:WHY decal only: the arrow is a sticker, rebuilding the ribbon and the node hull was waste
	mark_decal(edge_id)
	mark_sim_edge(edge_id)
	changed.emit()


# @AI:FN <=main_base.gd:_on_lane_arrow_size_changed ; manual size class overrides the speed rule
func set_lane_arrow_size(edge_id: int, lane_index: int, size: int) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.arrow_size = Lane.clamp_arrow_size(size)
	# @AI:WHY decal only: the size class changes the sticker quad, never the road surface
	mark_decal(edge_id)
	mark_sim_edge(edge_id)
	changed.emit()


# @AI:FN <=main_base.gd:_on_bike_setback_changed ; side strips recede independently
func set_bike_setback(edge_id: int, left: bool, value: float) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null or edge.is_sidewalk():
		return
	var clamped := clampf(snappedf(value, 0.5), 0.0, Lane.SETBACK_MAX)
	if left:
		edge.bike_setback_left = clamped
	else:
		edge.bike_setback_right = clamped
	_commit_edge(edge_id)


# @AI:FN <=main.gd lane direction toggle
func set_lane_forward(edge_id: int, lane_index: int, forward: bool) -> void:
	var lane := _lane_at(edge_id, lane_index)
	if lane == null:
		return
	lane.forward = forward
	_commit_edge(edge_id)


# @AI:FN <=main_base.gd:_on_lane_group_reverse_requested ; mirror the whole lane stack
# @AI:INVARIANT lane count and total width survive: only the order and forward flip
# @AI:WHY markings follow the lanes: their slot keys mirror with the stack
func reverse_lane_group(edge_id: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.lane_group.reverse_order()
	edge.mirror_markings(edge.lane_group.lanes.size())
	_commit_edge(edge_id)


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
	_commit_edge(edge_id)


# @AI:FN <=main_ui.gd lane add handler ; insert_at is absolute, -1 appends
# @AI:WHY inherit direction from neighbour: avoids accidental opposing lane in one half
func add_lane(edge_id: int, insert_at: int = -1) -> int:
	return _insert_lane(edge_id, insert_at, Lane.DEFAULT_WIDTH, Lane.Kind.MOTOR)


# @AI:FN <=main_ui.gd median handler ; inserts one median lane at the absolute index
# @AI:WHY inherit direction from neighbour: a median must not flip one half's flow
func add_median(edge_id: int, insert_at: int = -1) -> int:
	return _insert_lane(edge_id, insert_at, Lane.DEFAULT_MEDIAN_WIDTH, Lane.Kind.MEDIAN_GREEN)


func _insert_lane(edge_id: int, insert_at: int, width: float, kind: int) -> int:
	var edge := _edge_or_null(edge_id)
	if edge == null or edge.is_sidewalk():
		return -1
	var group := edge.lane_group
	var count := group.lane_count()
	var index := count if insert_at < 0 else clampi(insert_at, 0, count)
	var forward := true
	if count > 0:
		forward = group.lanes[mini(index, count - 1)].forward
	group.speed_limits.resize(count)
	group.insert_lane(index, Lane.new(width, kind, forward))
	if index < count:
		var index_map := PackedInt32Array()
		for i in count:
			index_map.append(i if i < index else i + 1)
		_remap_lane_references(edge_id, index_map)
	_mark_tangent_scope(edge_id)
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
	var index_map := PackedInt32Array()
	for i in group.lane_count():
		if i < lane_index:
			index_map.append(i)
		elif i == lane_index:
			index_map.append(-1)
		else:
			index_map.append(i - 1)
	group.remove_lane_at(lane_index)
	_remap_lane_references(edge_id, index_map)
	_mark_tangent_scope(edge_id)
	changed.emit()
	return clampi(lane_index, 0, group.lanes.size() - 1)


# @AI:FN <=main_base.gd:_on_lane_speed_changed ; per lane limit, 0 = unset
func set_lane_speed(edge_id: int, lane_index: int, speed: int) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	edge.lane_group.set_speed_limit(lane_index, speed)
	_commit_edge(edge_id)


# @AI:FN <=main_base.gd:_on_lane_speeds_changed ; whole group in one rebuild
func set_lane_speeds(edge_id: int, speeds: PackedInt32Array) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null:
		return
	var group := edge.lane_group
	for i in mini(speeds.size(), group.lanes.size()):
		group.set_speed_limit(i, speeds[i])
	_commit_edge(edge_id)


# @AI:FN <=main_ui.gd:_on_lane_preset_apply_requested ; bulk replace, one rebuild
func apply_lane_preset(edge_id: int, preset: LanePreset) -> void:
	var edge := _edge_or_null(edge_id)
	if edge == null or edge.is_sidewalk() or preset == null or preset.lanes.is_empty():
		return
	preset.apply_to(edge)
	_commit_edge(edge_id)


# @AI:FN <=road_replace.gd:apply_many ; swap type + markings on many roads, one rebuild
# @AI:INVARIANT curve fields stay untouched: replacement must never bend an existing road
# @AI:WHY closure scope: a width or sidewalk change reshapes every junction arm it meets
func can_apply_road_preset(eid: int, preset: RoadPreset) -> bool:
	var edge := _edge_or_null(eid)
	if edge == null or preset == null:
		return false
	if edge.kind == preset.kind:
		return true
	return degree(edge.a) == 1 and degree(edge.b) == 1 and not is_junction_member(edge.a) and not is_junction_member(edge.b)


func apply_road_presets(edge_ids: PackedInt32Array, preset: RoadPreset, keep_width := false) -> int:
	if preset == null:
		return 0
	var applied := 0
	var seeds := PackedInt32Array()
	for eid in edge_ids:
		if not can_apply_road_preset(eid, preset):
			continue
		preset.write_to(edges[eid], keep_width)
		seeds.append(eid)
		applied += 1
	if applied == 0:
		return 0
	_mark_affected_scope(seeds)
	Log.info("road preset applied ids=%d preset=%s" % [applied, preset.id], "road_graph", "apply_road_presets")
	changed.emit()
	return applied


# @AI:BLOCK tags=adjacency,query,weld,pick
# @AI:FN <=main.gd build duplicate guard, demo lane overrides
# @AI:WHY incident list instead of all edges: duplicate guard runs once per build click
func edge_between(a: int, b: int) -> int:
	return _adjacency.edge_between(edges, a, b)


# @AI:FN <=road_mesh_builder tangents, main junction rows ; cached adjacency lookup
func incident_edges(node_id: int) -> PackedInt32Array:
	return _adjacency.incident_edges(edges, node_id)


# @AI:FN <=main.gd info, road_mesh_builder pads ; degree<3 => pass-through/dead-end
func degree(node_id: int) -> int:
	return _adjacency.degree(edges, node_id)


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


# @AI:FN <=main.gd preview target, build snap, select/delete pick ; spatial candidates, XZ distance
# @AI:WHY spatial: a linear node scan per hover does not scale with a road grid
# @AI:INVARIANT candidate order is insertion rank, mirrors the nodes dictionary order on ties
func nearest_node(pos: Vector3, max_dist: float) -> int:
	var best := -1
	var best_d := max_dist
	for nid in spatial_nodes(pos, pos, max_dist):
		# @AI:WHY flat: the cursor already sits on the aimed deck, its y must not eat the pick radius
		var d := RoadGeometry.flat_distance(pos, nodes[nid])
		if d < best_d:
			best_d = d
			best = nid
	return best


# @AI:FN <=weld_nearby, input_build.gd:_attach_fresh_node, road_topology absorb flows ; collapse from_id into to_id in place
# @AI:INVARIANT a welded edge keeps its per-end data: the physical end did not move
# @AI:WHY duplicate links refused: a refused weld leaves the graph untouched
# @AI:VAR allow_junction: reserved for an explicit merge tool, default refuses junction members
func weld_node(from_id: int, to_id: int, allow_junction := false) -> bool:
	if from_id == to_id or not nodes.has(from_id) or not nodes.has(to_id):
		Log.warn("weld ignored: invalid pair %d-%d" % [from_id, to_id], "road_graph", "weld_node")
		return false
	# @AI:WHY one arm per member: welding two members would merge two arms into one port
	if not allow_junction and (is_junction_member(from_id) or is_junction_member(to_id)):
		Log.warn("weld refused: %d-%d touches a junction member" % [from_id, to_id], "road_graph", "weld_node")
		return false
	# @AI:WHY height gate: welding two decks far apart would fold a ramp into a cliff
	if absf(get_node_height(from_id) - get_node_height(to_id)) > JUNCTION_HEIGHT_THRESHOLD:
		Log.warn("weld refused: %d-%d height gap too large" % [from_id, to_id], "road_graph", "weld_node")
		return false
	var moved := incident_edges(from_id)
	# @AI:WHY pre-pass: every arm is validated before any rewrite, a refusal must not half weld
	var seen: PackedInt32Array = []
	for eid in moved:
		if not edges.has(eid):
			continue
		var edge: RoadEdge = edges[eid]
		if not node_accepts_kind(to_id, edge.kind):
			return false
		var other: int = edge.other_node(from_id)
		# @AI:WHY 重复连线一律拒绝，禁止静默删除既有路段
		if other == to_id or edge_between(other, to_id) != -1 or seen.has(other):
			Log.warn("weld refused: %d-%d would duplicate or self loop via edge %d" % [from_id, to_id, eid], "road_graph", "weld_node")
			return false
		seen.append(other)
	Log.info("weld node %d -> %d" % [from_id, to_id], "road_graph", "weld_node")
	var from_jid := junction_of(from_id)
	var group_members := PackedInt32Array()
	if from_jid >= 0:
		group_members = junction_members(from_id).duplicate()
	for eid in moved:
		if not edges.has(eid):
			continue
		var edge: RoadEdge = edges[eid]
		if edge.a == from_id:
			edge.a = to_id
		else:
			edge.b = to_id
		_spatial.touch_node(self, from_id)
		_spatial.touch_edge(self, edge)
	# @AI:WHY once after the rewrites: the adjacency cache must not keep the old endpoint
	_adjacency.invalidate()
	# @AI:WHY transfer: welding a ramp end into a ground node must not flatten the deck
	if is_zero_approx(get_node_height(to_id)):
		var from_height := get_node_height(from_id)
		if not is_zero_approx(from_height):
			node_heights[to_id] = clampf(from_height, HEIGHT_MIN, HEIGHT_MAX)
			_invalidate_layer_heights()
	_forget_node(from_id)
	if nodes.has(to_id):
		_queue_junction_candidate(to_id)
	var seed_nodes := PackedInt32Array([to_id])
	for member in group_members:
		if nodes.has(member) and not seed_nodes.has(member):
			seed_nodes.append(member)
	var seed_edges := PackedInt32Array()
	for eid in moved:
		if not edges.has(eid):
			continue
		seed_edges.append(eid)
		var other := edges[eid].other_node(to_id)
		if not seed_nodes.has(other):
			seed_nodes.append(other)
	commit_scoped(seed_nodes, seed_edges)
	return true


# @AI:FN <=main_input.gd:_build_click, main.gd merge tool ; collapse every close node pair
# @AI:WHY a junction beside an existing node leaves an untrimmable sliver: weld first
# @AI:INVARIANT keep ids win: the pair always collapses into the kept node
# @AI:VAR scope: non-empty keeps pairs with at least one endpoint in scope, empty = whole graph
# @AI:WHY scope: without anchors a global weld would merge unrelated nodes
func weld_nearby(radius: float, keep: PackedInt32Array = [], scope: PackedInt32Array = []) -> void:
	if radius <= 0.0:
		return
	Log.debug("weld nearby radius=%.2f keep=%s scope=%s" % [radius, str(keep), str(scope)], "road_graph", "weld_nearby")
	var ids: PackedInt32Array = []
	# @AI:WHY scoped candidates: scanning every node pair on each build click stalled the main thread
	if scope.is_empty():
		for nid in nodes:
			ids.append(nid)
	else:
		# @AI:WHY nearby neighbours included: scope filters the pair, not the candidate set
		for nid in scope:
			if not nodes.has(nid):
				continue
			if not ids.has(nid):
				ids.append(nid)
			for near in spatial_nodes(nodes[nid], nodes[nid], radius):
				if nodes.has(near) and not ids.has(near):
					ids.append(near)
	ids.sort()
	var skipped := 0
	for i in ids.size():
		if not nodes.has(ids[i]):
			continue
		for j in range(i + 1, ids.size()):
			if not nodes.has(ids[i]):
				break
			if not nodes.has(ids[j]):
				continue
			if not scope.is_empty() and not scope.has(ids[i]) and not scope.has(ids[j]):
				continue
			if nodes[ids[i]].distance_to(nodes[ids[j]]) > radius:
				continue
			# @AI:WHY silent skip: a junction member is a separate arm, welding it would swallow a leg
			if is_junction_member(ids[i]) or is_junction_member(ids[j]):
				skipped += 1
				continue
			var keep_i := keep.has(ids[i])
			var keep_j := keep.has(ids[j])
			if keep_i and keep_j:
				continue
			if keep_j:
				weld_node(ids[i], ids[j])
			else:
				weld_node(ids[j], ids[i])
	if skipped > 0:
		Log.debug("weld nearby skipped junction pairs=%d" % skipped, "road_graph", "weld_nearby")


# @AI:FN <=set_edge_param, set_edge_end_offset, lane setters
func _edge_or_null(id: int) -> RoadEdge:
	if not edges.has(id):
		Log.warn("edge lookup miss id=%d" % id, "road_graph", "_edge_or_null")
		return null
	return edges[id]


# @AI:BLOCK tags=junction.group,junction.member,group.center,legacy.migration
# @AI:FN <=mesh builder, lane graph, HUD ; -1 = plain node, not a member
func junction_of(nid: int) -> int:
	return node_junction.get(nid, -1)


# @AI:FN <=HUD junction panel, signal plan, node_designs/node_heights owners ; plain nodes are their own rep
func junction_rep(nid: int) -> int:
	var group := junction_group(junction_of(nid))
	return group.rep if group != null else nid


# @AI:FN <=mesh arm collection, lane graph port bucket ; empty for a plain node
func junction_members(nid: int) -> PackedInt32Array:
	var group := junction_group(junction_of(nid))
	return group.members if group != null else PackedInt32Array()


# @AI:FN <=mesh hull centre, gizmo handles ; plain node returns its own position
func junction_center(nid: int) -> Vector3:
	var group := junction_group(junction_of(nid))
	if group != null:
		return group.center
	return nodes.get(nid, Vector3.ZERO)


# @AI:FN <=HUD junction panel "connect N roads", selection presenter ; arm count instead of member count
# @AI:WHY arms: a merged group owns every arm of its members, its size is not the road count
func junction_degree(nid: int) -> int:
	var group := junction_group(junction_of(nid))
	return junction_incident_edges(nid).size() if group != null else degree(nid)


# @AI:FN <=mesh trim pass, HUD arm rows ; sorted union over every member
func junction_incident_edges(nid: int) -> PackedInt32Array:
	var group := junction_group(junction_of(nid))
	if group == null:
		return incident_edges(nid)
	var result := PackedInt32Array()
	for member in group.members:
		for eid in incident_edges(member):
			if not result.has(eid):
				result.append(eid)
	result.sort()
	return result


# @AI:FN <=weld guards, junction capture rule ; true while nid belongs to a group
func is_junction_member(nid: int) -> bool:
	return node_junction.has(nid)


# @AI:FN <=junction_of, junction_rep, mesh arm collection ; null when the id is gone
func junction_group(jid: int) -> JunctionGroup:
	return junctions.get(jid, null)


func ramp_at_branch(nid: int) -> JunctionGroup:
	var group := junction_group(junction_of(nid))
	return group if group != null and group.ramp and group.rep != nid else null


func set_ramp_setting(branch_node: int, field: StringName, value: float) -> bool:
	var group := ramp_at_branch(branch_node)
	if group == null or not group.set_ramp_setting(field, value):
		return false
	_mark_junction_group(branch_node)
	changed.emit()
	return true


# @AI:FN <=merge_nodes ; allocates an id, never emits changed
# @AI:INVARIANT every member exists and is unowned: a half built group is never created
# @AI:VAR panel_members stays empty: a created group is logical only, the caller opts into a hull
func node_accepts_kind(nid: int, kind: RoadEdge.Kind) -> bool:
	for eid in junction_incident_edges(nid):
		var edge: RoadEdge = edges[eid]
		if edge.kind != kind:
			return false
	return true


func _nodes_share_kind(members: PackedInt32Array) -> bool:
	var has_road := false
	var has_sidewalk := false
	for nid in members:
		for eid in junction_incident_edges(nid):
			var edge: RoadEdge = edges[eid]
			if edge.is_sidewalk():
				has_sidewalk = true
			else:
				has_road = true
			if has_road and has_sidewalk:
				return false
	return true


func create_junction(members: PackedInt32Array, kind: int = 0, rep: int = -1) -> int:
	if members.is_empty():
		Log.warn("junction create rejected: members=0", "junction", "create_junction")
		return -1
	var unique := PackedInt32Array()
	for nid in members:
		if unique.has(nid):
			continue
		if not nodes.has(nid) or node_junction.has(nid):
			Log.warn("junction create rejected: node=%d missing or already grouped" % nid, "junction", "create_junction")
			return -1
		unique.append(nid)
	if unique.size() < JunctionGroup.MIN_MEMBERS:
		Log.debug("junction create small: members=%d min=%d" % [unique.size(), JunctionGroup.MIN_MEMBERS], "junction", "create_junction")
	if not _nodes_share_kind(unique):
		return -1
	var group := JunctionGroup.new()
	group.id = _next_junction
	_next_junction += 1
	group.kind = clampi(kind, JunctionGroup.Kind.INTERSECTION, JunctionGroup.Kind.DIVERGE)
	group.rep = rep if unique.has(rep) else unique[0]
	for nid in unique:
		group.add_member(nid)
		node_junction[nid] = group.id
	junctions[group.id] = group
	refresh_junction(group.id)
	Log.info("group=%d rep=%d members=%d kind=%d" % [group.id, group.rep, group.member_count(), group.kind], "junction", "create_junction")
	# @AI:WHY no emit: the caller owns the rebuild of the chain it just split
	return group.id


# @AI:FN <=road_topology junction capture, merge_nodes ; no emit, the caller rebuilds
# @AI:VAR as_panel: a captured leg joins the hull, a merged node stays a self rendering member
func add_junction_member(jid: int, nid: int, as_panel := true) -> bool:
	var group := junction_group(jid)
	if group == null or not nodes.has(nid) or node_junction.has(nid):
		Log.warn("group=%d add rejected: node=%d missing or owned" % [jid, nid], "junction", "add_junction_member")
		return false
	if not _nodes_share_kind(PackedInt32Array([group.rep, nid])):
		return false
	group.add_member(nid)
	if as_panel:
		# @AI:WHY promote on capture: a leg drawn into a merge-only group turns it into a real hull junction
		if group.panel_members.is_empty():
			group.panel_members = group.members.duplicate()
		elif not group.panel_members.has(nid):
			group.panel_members.append(nid)
	node_junction[nid] = jid
	refresh_junction(jid)
	Log.info("group=%d rep=%d members=%d node=%d" % [jid, group.rep, group.member_count(), nid], "junction", "add_junction_member")
	return true


# @AI:BLOCK tags=node.merge,junction.group
# @AI:FN <=main_input.gd:_node_merge_click ; fuse two picked nodes into one logical junction
# @AI:INVARIANT no edge endpoint moves and no panel_members change: the mesh stays exactly as it was
# @AI:WHY direct edge pair refused: an internal edge would leave a road inside the junction
# @AI:WHY two groups refused: fusing hulls would delete one panel, the merge must stay invisible
# @AI:WHY height gate: two decks far apart would fold a ramp into a cliff
# @AI:VAR merged: the group survives with two members, survival_floor drops to MERGED_MIN_MEMBERS
# @AI:CONSTRAINT ramp groups are refused: their unwelded boundary pair must not gain a third member
func merge_nodes(first: int, second: int) -> int:
	if first == second or not nodes.has(first) or not nodes.has(second):
		Log.warn("node merge rejected: invalid pair %d-%d" % [first, second], "junction", "merge_nodes")
		return -1
	if not _nodes_share_kind(PackedInt32Array([first, second])):
		return -1
	var jid_first := junction_of(first)
	var jid_second := junction_of(second)
	var group_first := junction_group(jid_first)
	var group_second := junction_group(jid_second)
	if (group_first != null and group_first.ramp) or (group_second != null and group_second.ramp):
		Log.warn("node merge rejected: %d-%d touches a ramp group" % [first, second], "junction", "merge_nodes")
		return -1
	if jid_first >= 0 and jid_first == jid_second:
		Log.warn("node merge rejected: %d-%d already share group %d" % [first, second, jid_first], "junction", "merge_nodes")
		return -1
	if jid_first >= 0 and jid_second >= 0:
		Log.warn("node merge rejected: %d-%d belong to two different junctions" % [first, second], "junction", "merge_nodes")
		return -1
	if _has_internal_edge(first, second):
		Log.warn("node merge rejected: %d-%d would leave a road inside the junction" % [first, second], "junction", "merge_nodes")
		return -1
	if _union_arm_count(first, second) < 3:
		Log.warn("node merge rejected: %d-%d own less than three roads" % [first, second], "junction", "merge_nodes")
		return -1
	if absf(get_node_height(first) - get_node_height(second)) > JUNCTION_HEIGHT_THRESHOLD:
		Log.warn("node merge rejected: %d-%d height gap too large" % [first, second], "junction", "merge_nodes")
		return -1
	var jid := jid_first
	if jid_first >= 0:
		if not add_junction_member(jid_first, second, false):
			return -1
	elif jid_second >= 0:
		jid = jid_second
		if not add_junction_member(jid, first, false):
			return -1
	else:
		jid = create_junction(PackedInt32Array([first, second]), JunctionGroup.Kind.INTERSECTION, first)
	if jid < 0:
		return -1
	var group := junction_group(jid)
	if group == null:
		return -1
	group.merged = true
	refresh_junction(jid)
	var seed_nodes := PackedInt32Array()
	var seed_edges := PackedInt32Array()
	for member in group.members:
		if not nodes.has(member):
			continue
		if not seed_nodes.has(member):
			seed_nodes.append(member)
		for inc in incident_edges(member):
			if not seed_edges.has(inc):
				seed_edges.append(inc)
	Log.info("node merge %d+%d -> group=%d rep=%d members=%d panel=%d" % [first, second, jid, group.rep, group.member_count(), group.panel_members.size()], "junction", "merge_nodes")
	commit_scoped(seed_nodes, seed_edges)
	return group.rep


# @AI:FN <=merge_nodes ; true when any member pair of both sides already shares a road
# @AI:WHY internal edge refused: a group never owns an edge between two of its members
func _has_internal_edge(first: int, second: int) -> bool:
	var left := junction_members(first)
	var right := junction_members(second)
	if left.is_empty():
		left = PackedInt32Array([first])
	if right.is_empty():
		right = PackedInt32Array([second])
	for a in left:
		for b in right:
			if edge_between(a, b) != -1:
				return true
	return false


# @AI:FN <=merge_nodes ; distinct roads leaving the merged node set, overlaps counted once
func _union_arm_count(first: int, second: int) -> int:
	var arms := junction_incident_edges(first)
	for eid in junction_incident_edges(second):
		if not arms.has(eid):
			arms.append(eid)
	return arms.size()


# @AI:FN <=_detach_junction, mesh delete ; prune follows, so a group below the floor dissolves
func remove_junction_member(jid: int, nid: int) -> void:
	var group := junction_group(jid)
	if group == null or not group.remove_member(nid):
		return
	node_junction.erase(nid)
	# @AI:WHY prune picks the next rep: it prefers a hull member, a plain pick would orphan the panel
	prune_junction(jid)


# @AI:FN <=move_node, set_node_height, create/add/remove member ; planar point cloud centroid
func refresh_junction(jid: int) -> void:
	var group := junction_group(jid)
	if group == null:
		return
	var sum := Vector3.ZERO
	var count := 0
	# @AI:WHY anchor members: a hull must not shift when the merge tool attaches a far node
	for nid in group.anchor_members():
		var pos: Variant = nodes.get(nid, null)
		if pos == null:
			continue
		sum += Vector3(pos.x, 0.0, pos.z)
		count += 1
	group.center = sum / float(count) if count > 0 else Vector3.ZERO
	_spatial.touch_group(jid)


# @AI:FN <=remove_junction_member, _validate_junctions ; drops dead members, dissolves a small group
# @AI:WHY one cleanup path: a shrinking group must never keep a stale node_junction row
func prune_junction(jid: int) -> void:
	var group := junction_group(jid)
	if group == null:
		return
	var alive := PackedInt32Array()
	for nid in group.members:
		if nodes.has(nid) and node_junction.get(nid, -1) == jid:
			alive.append(nid)
		elif node_junction.get(nid, -1) == jid:
			node_junction.erase(nid)
	group.members = alive
	var panel_alive := PackedInt32Array()
	for nid in group.panel_members:
		if alive.has(nid):
			panel_alive.append(nid)
	group.panel_members = panel_alive
	if group.members.size() < group.survival_floor():
		for nid in group.members:
			node_junction.erase(nid)
			# @AI:WHY dissolved member becomes plain: its body coverage and degree-3 queue must refresh
			_spatial.touch_node(self, nid)
			if nodes.has(nid) and degree(nid) >= 3:
				_queue_junction_candidate(nid)
		_spatial.touch_group(jid)
		junctions.erase(jid)
		Log.info("group=%d rep=%d members=%d reason=dissolve" % [jid, group.rep, group.members.size()], "junction", "prune_junction")
		return
	# @AI:WHY panel first: the rep key must stay inside the hull ring, or the panel loses its arms
	if group.has_panel() and not group.panel_members.has(group.rep):
		group.rep = _min_member(group.panel_members)
	elif not group.members.has(group.rep):
		group.rep = _min_member(group.members)
	refresh_junction(jid)


# @AI:FN <=explode_pending_junctions, migrate_legacy_junctions ; one arm per member node, the rep keeps the first arm
# @AI:VAR legacy: true only for an old save migration, so the readers know the group was not built by hand
# @AI:INVARIANT only a plain degree >= 3 node explodes: a member is never split a second time
# @AI:INVARIANT the rep keeps the original id: node_designs, node_heights and signal plans stay valid
# @AI:INVARIANT the fresh members sit on the original position and height: nothing moves on screen
# @AI:WHY direct endpoint rewrite instead of add_edge: add_edge would reject the duplicate pair
# @AI:WHY no emit: explode_pending_junctions commits one scoped dirty set after all candidates
func explode_junction_node(nid: int, legacy := false) -> int:
	if not nodes.has(nid) or node_junction.has(nid):
		return -1
	var arms := incident_edges(nid)
	if arms.size() < 3:
		return -1
	arms.sort()
	var group := JunctionGroup.new()
	group.id = _next_junction
	_next_junction += 1
	group.rep = nid
	group.legacy = legacy
	group.add_member(nid)
	node_junction[nid] = group.id
	var origin: Vector3 = nodes[nid]
	var height := get_node_height(nid)
	var moved := PackedInt32Array()
	for i in range(1, arms.size()):
		var eid := arms[i]
		var edge: RoadEdge = edges.get(eid, null)
		if edge == null:
			continue
		var fresh := add_node(origin, height)
		if edge.a == nid:
			edge.a = fresh
		else:
			edge.b = fresh
		_adjacency.invalidate()
		group.add_member(fresh)
		node_junction[fresh] = group.id
		moved.append(eid)
	junctions[group.id] = group
	# @AI:WHY panel members: an exploded node keeps its hull, every member owns exactly one arm
	group.panel_members = group.members.duplicate()
	refresh_junction(group.id)
	Log.info("group=%d rep=%d members=%d arms=%s legacy=%s" % [group.id, group.rep, group.member_count(), str(moved), str(legacy)], "junction", "explode_junction_node")
	return group.id


# @AI:FN <=main_input.gd:_settle_junction_groups ; candidate nodes of one build become groups
# @AI:INVARIANT existing groups are skipped, so a protection rule never sees a nested split
# @AI:WHY scoped queue: scanning every node on each click was O(N) and forced a global rebuild
# @AI:WHY scoped commit: only the new group members and their incident arms are dirty
func explode_pending_junctions() -> int:
	var ids := _pending_junction_nodes.duplicate()
	_pending_junction_nodes = PackedInt32Array()
	ids.sort()
	var created := 0
	var created_groups := PackedInt32Array()
	for nid in ids:
		if not nodes.has(nid) or degree(nid) < 3:
			continue
		var jid := explode_junction_node(nid)
		if jid >= 0:
			created += 1
			created_groups.append(jid)
	if created == 0:
		return 0
	Log.info("explode groups=%d nodes=%d" % [created, nodes.size()], "junction", "explode_pending_junctions")
	var seed_nodes := PackedInt32Array()
	var seed_edges := PackedInt32Array()
	for jid in created_groups:
		var group: JunctionGroup = junction_group(jid)
		if group == null:
			continue
		# @AI:WHY members not panel_members: a hull-less group keeps its arms on every member
		for member in group.members:
			if not nodes.has(member):
				continue
			if not seed_nodes.has(member):
				seed_nodes.append(member)
			for inc in incident_edges(member):
				if not seed_edges.has(inc):
					seed_edges.append(inc)
	commit_scoped(seed_nodes, seed_edges)
	return created


# @AI:FN <=main_input.gd:_cancel_chain ; drop members that own no arm anymore
# @AI:WHY cancel only: a fresh build anchor is legitimately armless until its chain edge lands
func drop_bare_members() -> int:
	var doomed := PackedInt32Array()
	for jid in junctions:
		var group: JunctionGroup = junction_group(int(jid))
		if group == null:
			continue
		for nid in group.members:
			if nodes.has(nid) and incident_edges(nid).is_empty():
				doomed.append(nid)
	for nid in doomed:
		remove_node(nid)
	if not doomed.is_empty():
		Log.info("bare members dropped=%s" % str(doomed), "junction", "drop_bare_members")
	return doomed.size()


# @AI:FN <=road_state.gd:apply_to ; one group per old degree>=3 node, the rep keeps the first arm
# @AI:INVARIANT call after restore_ids: the fresh member nodes must not reuse a saved id
func migrate_legacy_junctions() -> int:
	var ids := PackedInt32Array()
	for nid in nodes:
		ids.append(int(nid))
	ids.sort()
	var created := 0
	for nid in ids:
		if explode_junction_node(nid, true) >= 0:
			created += 1
	mark_all()
	# @AI:WHY no emit: road_state.apply_to follows with rebuild()
	return created


# @AI:FN <=rebuild ; every group re-checked before the mesh reads it
# @AI:WHY bumps _next_junction: an external install of saved groups must not collide later
func _validate_junctions() -> void:
	var ids := PackedInt32Array()
	for jid in junctions:
		ids.append(int(jid))
	ids.sort()
	for jid in ids:
		prune_junction(jid)
	_next_junction = maxi(_next_junction, _max_id(junctions) + 1)


# @AI:FN <=_forget_node ; no-op for a plain node
func _detach_junction(nid: int) -> void:
	var jid := junction_of(nid)
	if jid >= 0:
		remove_junction_member(jid, nid)


# @AI:FN <=move_node, set_node_height ; refresh the centre, then dirty every member and its arms
# @AI:WHY the junction face is drawn from the centre: one member move changes the whole hull
# @AI:WHY closure: nested junctions touched by an arm must re-sweep their sibling arms too
func _mark_junction_group(nid: int) -> void:
	var jid := junction_of(nid)
	if jid < 0:
		return
	refresh_junction(jid)
	var group := junction_group(jid)
	if group == null:
		return
	var seeds := PackedInt32Array()
	for member in group.members:
		mark_node_face(member)
		mark_sim_node(member)
		seeds.append_array(incident_edges(member))
	_mark_affected_scope(seeds)


# @AI:FN <=road_topology.gd:junction_pair_from_seam ; drops the cached adjacency after an endpoint rewrite
# @AI:WHY exposed: the seam split rewrites edge ends outside this class, so the cache must be told
func invalidate_adjacency() -> void:
	_adjacency.invalidate()


# @AI:FN <=O1 topology and build queries ; packed candidates in original insertion order.
func spatial_nodes(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	return _spatial.query_nodes(self, a, b, margin)


func spatial_groups(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	return _spatial.query_groups(self, a, b, margin)


# @AI:FN <=RoadState.apply_to ; explicit bulk replacement, independent of mesh rebuild.
func reset_spatial_index() -> void:
	_spatial.rebuild(self)
	_invalidate_layer_heights()


# @AI:FN <=external endpoint rewrites ; include both old and new endpoints.
func touch_spatial_node(nid: int) -> void:
	_spatial.touch_node(self, nid)


# @AI:FN <=remove_junction_member, prune_junction ; -1 for an empty member list
func _min_member(members: PackedInt32Array) -> int:
	var result := -1
	for nid in members:
		if result < 0 or nid < result:
			result = nid
	return result


# @AI:BLOCK tags=save.slot,counter,rebuild
# @AI:FN <=road_state.gd:capture ; [next_node, next_edge, next_custom, next_junction]
func id_counters() -> PackedInt32Array:
	return PackedInt32Array([_next_node, _next_edge, _custom.next_id, _next_junction])


# @AI:FN <=road_state.gd:apply_to,apply_diff_to ; stored counters win, max id + 1 is the floor
# @AI:INVARIANT 3 entry counters are a legacy save: the junction counter starts from the group table
# @AI:VAR mark_dirty: false on a scoped diff, the caller commits its own dirty set
func restore_ids(saved: PackedInt32Array, mark_dirty := true) -> void:
	if saved.size() < 3:
		return
	_next_node = maxi(int(saved[0]), _max_id(nodes) + 1)
	_next_edge = maxi(int(saved[1]), _max_id(edges) + 1)
	_custom.next_id = maxi(int(saved[2]), _custom.max_id() + 1)
	if saved.size() >= 4:
		_next_junction = maxi(int(saved[3]), _max_id(junctions) + 1)
	else:
		_next_junction = maxi(_next_junction, _max_id(junctions) + 1)
	Log.debug("ids restored node=%d edge=%d custom=%d junction=%d" % [_next_node, _next_edge, _custom.next_id, _next_junction], "road_graph", "restore_ids")
	if mark_dirty:
		mark_all()


# @AI:FN <=road_state.gd:apply_to ; one changed emit after an external bulk write
func rebuild() -> void:
	# @AI:WHY the queued junction and guide edits belong to the previous graph state
	_pending_junction_nodes = PackedInt32Array()
	_pending_guide_nodes = PackedInt32Array()
	_validate_junctions()
	_adjacency.invalidate()
	_invalidate_layer_heights()
	Log.debug("graph rebuild nodes=%d edges=%d custom=%d groups=%d" % [nodes.size(), edges.size(), custom_markings.size(), junctions.size()], "road_graph", "rebuild")
	_commit_all()


# @AI:FN <=restore_ids ; highest key of a node/edge map, 0 when empty
func _max_id(source: Dictionary) -> int:
	var result := 0
	for id in source:
		result = maxi(result, int(id))
	return result


# @AI:FN <=lane setters ; range-checked accessor
func _lane_at(edge_id: int, lane_index: int) -> Lane:
	var edge := _edge_or_null(edge_id)
	if edge == null or lane_index < 0 or lane_index >= edge.lane_group.lanes.size():
		return null
	return edge.lane_group.lanes[lane_index]


# @AI:BLOCK tags=dirty.set,runtime,rebuild.scope
# @AI:FN <=mesh builder, sim world ; dedup append to both sets, never emits changed
# @AI:WHY mark_faces: a direct edge edit reshapes both end seams; a swept junction arm keeps its far face cached
func mark_edge(eid: int, mark_faces := true) -> void:
	if edges.has(eid):
		_spatial.touch_edge(self, edges[eid])
	if eid < 0:
		return
	if not _dirty_edges.has(eid):
		_dirty_edges.append(eid)
	mark_sim_edge(eid)
	if not mark_faces:
		return
	var edge: RoadEdge = edges.get(eid)
	if edge != null:
		mark_node_face(edge.a)
		mark_node_face(edge.b)


# @AI:FN <=mesh builder, sim world ; dedup append to both sets, never emits changed
func mark_node(nid: int) -> void:
	if nid < 0:
		return
	if not _dirty_nodes.has(nid):
		_dirty_nodes.append(nid)
	mark_sim_node(nid)


# @AI:FN <=set_lane_arrow, set_lane_arrow_size, toggle_junction_guide_override ; decal pass only
# @AI:VAR eid: -1 = every edge, a concrete id scopes the sticker pass to one road
func mark_decal(eid := -1) -> void:
	_dirty_decal = true
	if eid < 0:
		return
	if not _dirty_decal_edges.has(eid):
		_dirty_decal_edges.append(eid)


# @AI:FN <=_mark_affected_scope, _mark_junction_group, move_node, transition seam and median edits ; hull and seam paint only
# @AI:WHY no incident edge here: the closure decides which arms join; this only records the face
func mark_node_face(nid: int) -> void:
	if nid < 0:
		return
	if not _dirty_face_nodes.has(nid):
		_dirty_face_nodes.append(nid)


# @AI:FN <=set_marking_form, set_marking_color, set_marking_pattern ; marking layers only
# @AI:WHY separate set: a marking row changes no vertex, a full edge rebuild wasted the sweep and hull
func mark_edge_paint(eid: int) -> void:
	if eid < 0:
		return
	if not _dirty_paint_edges.has(eid):
		_dirty_paint_edges.append(eid)
	mark_sim_edge(eid)


# @AI:FN <=add_custom_marking, remove_custom_marking, set_custom_marking_form, set_custom_marking_color, set_custom_marking_pattern, set_custom_marking_curve, clear_junction_markings, commit_diff ; custom line overlay only
func mark_custom() -> void:
	_dirty_custom = true


# @AI:FN <=mark_edge, lane arrow setters ; sim-only, the mesh geometry does not read this data
func mark_sim_edge(eid: int) -> void:
	if eid < 0:
		return
	if not _sim_dirty_edges.has(eid):
		_sim_dirty_edges.append(eid)


# @AI:FN <=mark_node, toggle_junction_guide_override ; sim-only, the mesh geometry does not read this data
func mark_sim_node(nid: int) -> void:
	if nid < 0:
		return
	if not _sim_dirty_nodes.has(nid):
		_sim_dirty_nodes.append(nid)


# @AI:FN <=any unmigrated writer ; full rebuild, keeps legacy behaviour
func mark_all() -> void:
	_dirty_all = true
	_sim_dirty_all = true


# @AI:FN <=every graph mutator ; one change broadcast for the mesh and the HUD
# @AI:WHY pair: store classes never emit, the graph is the single notification source
func _commit_all() -> void:
	mark_all()
	changed.emit()


# @AI:FN <=set_node_prop_override, set_junction_design ; node mark + changed broadcast
# @AI:WHY pair: store classes never emit, the graph is the single notification source
func _commit_node(nid: int) -> void:
	mark_node(nid)
	changed.emit()


# @AI:FN <=set_transition_form, set_transition_color, set_transition_pattern, set_transition_median, set_transition_median_link ; face mark + changed broadcast
# @AI:WHY pair: store classes never emit, the graph is the single notification source
func _commit_node_face(nid: int) -> void:
	mark_node_face(nid)
	changed.emit()


# @AI:FN <=add_custom_marking, remove_custom_marking, set_custom_marking_form, set_custom_marking_color, set_custom_marking_pattern, set_custom_marking_curve ; custom layer mark + changed broadcast
# @AI:WHY pair: store classes never emit, the graph is the single notification source
func _commit_custom() -> void:
	mark_custom()
	changed.emit()


# @AI:FN <=set_edge_prop_override, set_crosswalk_length, set_lane_offset, set_lane_width, set_lane_setback, set_bike_setback, set_lane_forward, reverse_lane_group, set_lane_kind, set_lane_speed, set_lane_speeds, apply_lane_preset ; edge mark + changed broadcast
# @AI:WHY pair: store classes never emit, the graph is the single notification source
func _commit_edge(eid: int) -> void:
	# 匝道方向、车道宽度等编辑会改变相邻端面的裁剪和补片碰撞范围。
	var edge: RoadEdge = edges.get(eid)
	if edge != null and (_is_ramp_member(edge.a) or _is_ramp_member(edge.b)):
		_mark_tangent_scope(eid)
	else:
		mark_edge(eid)
	changed.emit()


func _is_ramp_member(nid: int) -> bool:
	var group := junction_group(junction_of(nid))
	return group != null and group.ramp


# @AI:FN =>road_topology.gd:junction_pair_from_seam ; one scoped dirty commit for structural edits
# @AI:WHY scoped: mark_all cleared every part cache and rebuilt every node for one delete or weld
# @AI:INVARIANT every seed node gets a face mark, plain nodes also a node mark, every seed edge feeds the closure
# @AI:INVARIANT the closure still refreshes every touched junction group and its sibling arms
func commit_scoped(seed_nodes: PackedInt32Array, seed_edges: PackedInt32Array) -> void:
	for nid in seed_nodes:
		if not nodes.has(nid):
			continue
		mark_node_face(nid)
		if not is_junction_member(nid):
			mark_node(nid)
		mark_sim_node(nid)
	_mark_affected_scope(seed_edges)
	# @AI:WHY structural flag not all: the sim patches the added or removed ids instead of a full rebuild
	_sim_structural = true
	changed.emit()


# @AI:FN <=road_state.gd:apply_diff_to ; one scoped dirty commit after an external incremental write
# @AI:SCHEMA scope: all:bool ; structural:bool ; custom:bool ; deleted_edges:PackedInt32Array ; deleted_nodes:PackedInt32Array ; seed_nodes:PackedInt32Array ; seed_edges:PackedInt32Array ; face_nodes:PackedInt32Array ; paint_edges:PackedInt32Array ; decal_edges:PackedInt32Array ; node_marks:PackedInt32Array ; switch_keys:PackedInt32Array
# @AI:INVARIANT seed nodes expand to their live incident edges so the junction closure matches commit_scoped
# @AI:INVARIANT a recorded deletion is kept for the mesh delete queue; restored ids are skipped by the live map check
# @AI:WHY scoped: undo/redo used to mark_all and rebuild every edge, node and panel of the network
func commit_diff(scope: Dictionary) -> void:
	_pending_junction_nodes = PackedInt32Array()
	_pending_guide_nodes = PackedInt32Array()
	# @AI:WHY before validate: prune_junction reads degree, the cache still points at the old edge map
	_adjacency.invalidate()
	_validate_junctions()
	_invalidate_layer_heights()
	if bool(scope.get("all", false)):
		mark_all()
		changed.emit()
		return
	for eid in scope.get("deleted_edges", PackedInt32Array()):
		_record_deleted_edge(int(eid))
	for nid in scope.get("deleted_nodes", PackedInt32Array()):
		_record_deleted_node(int(nid))
	var closure_edges := PackedInt32Array()
	for eid in scope.get("seed_edges", PackedInt32Array()):
		var live_eid := int(eid)
		if edges.has(live_eid) and not closure_edges.has(live_eid):
			closure_edges.append(live_eid)
	for nid in scope.get("seed_nodes", PackedInt32Array()):
		var live_nid := int(nid)
		if not nodes.has(live_nid):
			continue
		mark_node_face(live_nid)
		if not is_junction_member(live_nid):
			mark_node(live_nid)
		mark_sim_node(live_nid)
		for inc in incident_edges(live_nid):
			if not closure_edges.has(inc):
				closure_edges.append(inc)
	_mark_affected_scope(closure_edges)
	for nid in scope.get("face_nodes", PackedInt32Array()):
		if nodes.has(int(nid)):
			mark_node_face(int(nid))
	for nid in scope.get("node_marks", PackedInt32Array()):
		if nodes.has(int(nid)):
			mark_node(int(nid))
	for key in scope.get("switch_keys", PackedInt32Array()):
		_mark_switch_key(int(key))
	for eid in scope.get("paint_edges", PackedInt32Array()):
		if edges.has(int(eid)):
			mark_edge_paint(int(eid))
	for eid in scope.get("decal_edges", PackedInt32Array()):
		if edges.has(int(eid)):
			mark_decal(int(eid))
			mark_sim_edge(int(eid))
	if bool(scope.get("custom", false)):
		mark_custom()
	if bool(scope.get("structural", false)):
		_sim_structural = true
	changed.emit()


# @AI:FN <=commit_diff ; mirror _mark_junction_switch for a stored switch key
# @AI:WHY negative key: a grouped junction flag maps back to its group id
func _mark_switch_key(key: int) -> void:
	if key >= 0:
		if nodes.has(key):
			_mark_junction_switch(key)
		return
	var group := junction_group(-key - 1)
	if group == null:
		return
	if group.has_panel():
		mark_node(group.rep)
	for member in group.members:
		mark_sim_node(member)
		if not group.panel_members.has(member):
			mark_node(member)


# @AI:FN <=_commit_edge_added, weld_node ; queue a node whose degree may reach the explode threshold
func _queue_junction_candidate(nid: int) -> void:
	if nodes.has(nid) and not _pending_junction_nodes.has(nid):
		_pending_junction_nodes.append(nid)


# @AI:FN <=add_edge, add_edge_from_template ; a new road only reshapes its own ends
# @AI:WHY scoped: mark_all rebuilt every edge and every panel of the old network per segment
# @AI:WHY closure scope: a junction end must re-sweep every sibling arm, plain deg>=3 and grouped alike
func _commit_edge_added(eid: int, a: int, b: int) -> void:
	_queue_junction_candidate(a)
	_queue_junction_candidate(b)
	commit_scoped(PackedInt32Array([a, b]), PackedInt32Array([eid]))


# @AI:FN <=move_node, move_junction, set_node_height, _commit_edge_added, set_edge_end_offset, set_edge_curve, reset_edge_curve, set_edge_tangents, set_edge_param ; seed edges plus one ring of touched junction arms
# @AI:WHY changed edges touch both endpoint panels; rebuild their other arms once without spreading through the connected network
# @AI:INVARIANT secondary arms are marked for rebuild but never expand from their far endpoints
func _mark_affected_scope(seed_edges: PackedInt32Array) -> void:
	var affected: Dictionary[int, bool] = {}
	var seen_nodes: Dictionary[int, bool] = {}
	var seen_groups: Dictionary[int, bool] = {}
	for eid in seed_edges:
		var edge: RoadEdge = edges.get(eid)
		if edge == null:
			continue
		affected[eid] = true
		for nid: int in [edge.a, edge.b]:
			if not nodes.has(nid) or seen_nodes.has(nid):
				continue
			seen_nodes[nid] = true
			mark_node_face(nid)
			var jid := junction_of(nid)
			if jid >= 0:
				if seen_groups.has(jid):
					continue
				seen_groups[jid] = true
				refresh_junction(jid)
				var group := junction_group(jid)
				if group == null:
					continue
				for member in group.members:
					mark_node_face(member)
					mark_sim_node(member)
					for inc in incident_edges(member):
						affected[inc] = true
			else:
				for inc in incident_edges(nid):
					affected[inc] = true
	# @AI:WHY no far faces: seed endpoints already carry a face mark, secondary arms only re-cut their near end
	for eid in affected:
		mark_edge(eid, false)


# @AI:FN <=set_edge_curve, reset_edge_curve, set_edge_tangents, set_edge_end_offset, set_edge_param ; one-edge seed of the junction closure
# @AI:WHY closure scope: the handle bends this road, every arm at either junction end shares the retreat
func _mark_tangent_scope(eid: int) -> void:
	_mark_affected_scope(PackedInt32Array([eid]))


func pending_geometry() -> Dictionary:
	return {"edges": _dirty_edges, "nodes": _dirty_nodes, "face_nodes": _dirty_face_nodes}


func set_bridge_piers(eid: int, stations: PackedFloat32Array) -> void:
	if not edges.has(eid) or edges[eid].bridge_piers == stations:
		return
	edges[eid].bridge_piers = stations.duplicate()
	_commit_edge(eid)


# @AI:FN =>mesh builder:_begin_rebuild ; take-and-clear, one frame of writes merges
# @AI:SCHEMA dirty: all:bool ; edges:PackedInt32Array ; nodes:PackedInt32Array ; face_nodes:PackedInt32Array ; paint_edges:PackedInt32Array ; decal:bool ; decal_edges:PackedInt32Array ; custom:bool
# @AI:INVARIANT empty scope escalates to all: an unscoped rebuild must never guess
# @AI:INVARIANT a decal-only, paint-only or custom-only marker keeps the scope non-empty, so the job stays narrow
# @AI:WHY deleted ids keep all=false: a delete-only job only evicts caches and uploads dirty chunks
# @AI:SYNC road_mesh_builder.gd:_begin_rebuild ; job/mesh_pipeline.gd:_begin_rebuild
func take_dirty() -> Dictionary:
	var all := _dirty_all or (
		_dirty_edges.is_empty() and _dirty_nodes.is_empty() and _dirty_face_nodes.is_empty()
		and _dirty_paint_edges.is_empty() and not _dirty_decal and not _dirty_custom
		and _deleted_edges.is_empty() and _deleted_nodes.is_empty()
	)
	var result := {
		"all": all,
		"edges": _dirty_edges,
		"nodes": _dirty_nodes,
		"face_nodes": _dirty_face_nodes,
		"paint_edges": _dirty_paint_edges,
		"decal": _dirty_decal,
		"decal_edges": _dirty_decal_edges,
		"custom": _dirty_custom,
	}
	_dirty_edges = PackedInt32Array()
	_dirty_nodes = PackedInt32Array()
	_dirty_face_nodes = PackedInt32Array()
	_dirty_paint_edges = PackedInt32Array()
	_dirty_all = false
	_dirty_decal = false
	_dirty_decal_edges = PackedInt32Array()
	_dirty_custom = false
	return result


# @AI:BLOCK tags=delete.queue,cache.evict
# @AI:FN <=remove_node, remove_junction, remove_edge, remove_edge_cascade, commit_diff ; idempotent record of one dead edge
# @AI:WHY queue instead of a scan: the pipeline evicts exactly these ids, a plain edit scans nothing
func _record_deleted_edge(eid: int) -> void:
	if eid < 0 or _deleted_edges.has(eid):
		return
	_deleted_edges.append(eid)


# @AI:FN <=_forget_node ; idempotent record of one dead node id
func _record_deleted_node(nid: int) -> void:
	if nid < 0 or _deleted_nodes.has(nid):
		return
	_deleted_nodes.append(nid)


# @AI:FN =>job/mesh_pipeline.gd:_consume_deleted ; take-and-clear, the consumer evicts the caches
# @AI:INVARIANT the consumer validates every id against the live maps, so a restored id is skipped
func take_deleted() -> Dictionary:
	var result := {
		"edges": _deleted_edges,
		"nodes": _deleted_nodes,
	}
	_deleted_edges = PackedInt32Array()
	_deleted_nodes = PackedInt32Array()
	return result


# @AI:FN <=clear, road_state.gd:apply_to ; a replaced graph owns no pending deletion
# @AI:INVARIANT apply_diff_to keeps the queue: the mesh validates restored ids against the live map
func clear_deleted_queue() -> void:
	_deleted_edges = PackedInt32Array()
	_deleted_nodes = PackedInt32Array()


# @AI:FN =>sim_world:_consume_dirty ; take-and-clear, the mesh keeps its own scope
# @AI:SCHEMA sim_dirty: all:bool ; edges:PackedInt32Array ; nodes:PackedInt32Array ; structural:bool
# @AI:WHY no empty-escalates-to-all: a quiet frame must not rebuild the lane table
# @AI:WHY structural: an edge, node or group membership change lets the sim patch incrementally instead of rebuilding all
func take_sim_dirty() -> Dictionary:
	var result := {
		"all": _sim_dirty_all,
		"edges": _sim_dirty_edges,
		"nodes": _sim_dirty_nodes,
		"structural": _sim_structural,
	}
	_sim_dirty_edges = PackedInt32Array()
	_sim_dirty_nodes = PackedInt32Array()
	_sim_dirty_all = false
	_sim_structural = false
	return result
