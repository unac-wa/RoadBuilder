class_name RoadMeshBase
extends Node3D

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_core_state|deps=road_graph.gd,road_edge.gd,lane.gd,curve_sample.gd,node_info.gd,mesh_snapshot.gd,mesh_layer.gd,sector_layer.gd,surface_builder.gd,road_spatial_index.gd,marking_row.gd,slot_geometry.gd,paint_mark.gd,math_util.gd,mesh_util.gd,point_util.gd|callers=paint/road_mesh_edge_paint.gd|next=paint/road_mesh_edge_paint.gd|risk=5
#@ai:tags=mesh,paint,marking.style,slot.geometry,dash,solid,lane.tint,sidewalk.curve,spatial.hash,curve.trim,sector,snapshot,pick,layer.gate
# @AI:INVARIANT arm asphalt overlaps the junction by 1.2m; hull lift 0.004 covers the seam
# @AI:INVARIANT degree-2 marking pads=0; dashed lines get 1.2m stubs only without a seam band
# @AI:INVARIANT left/right sidewalk widths are independent per edge
# @AI:INVARIANT junction panel = one CCW loop(end faces + fillet arcs) filled by a single triangulate call
# @AI:INVARIANT corner band inner points ARE the panel fillet arc points: zero seam
# @AI:INVARIANT deg-2 seam = Hermite band; skipped only when faces + layout + forms all match
# @AI:INVARIANT transition paint pairs by face fraction: both roads' markings flow through
# @AI:INVARIANT stop lines are segment paint: one quad per approach lane, curb to partition
# @AI:INVARIANT hull/trim and sweep share one resolved outward dir per node end
# @AI:INVARIANT layer meshes are written by rebuild, the selection/highlight setters and the compose drain; graph.changed defers rebuild
# @AI:HAZARD per-edge y jitter must stay below HULL_LIFT, else junction seams reappear

# @AI:VAR layer heights stack top->bottom; keep MARK_Y > TINT_Y > ROAD_Y > ground
const CURB_HEIGHT := 0.16
const ROAD_Y := 0.02
const TINT_Y := 0.032
const MARK_Y := 0.06
const HULL_LIFT := 0.004
const BAND_BOTTOM := 0.001
const UP := Vector3.UP

# @AI:VAR deterministic per-edge jitter: breaks coplanar z-fighting between straight arms
const EDGE_JITTER_STRIDE := 13
const EDGE_JITTER_MOD := 7
const EDGE_JITTER_STEP := 0.0005

# @AI:VAR curve sampling: overlay hides trim mismatch; sagitta driven, no fixed step
const ASPHALT_END_OVERLAY := 1.2
const MIN_EDGE_LENGTH := 0.1
const TRIM_MAX_RATIO := 0.45
# @AI:VAR shortest asphalt kept between the two end faces of one edge
const MIN_MID_SEGMENT := 0.5
# @AI:VAR chord error of one edge segment, metres
const CURVE_SAGITTA := 0.05
# @AI:WHY kept for paint/road_mesh_custom_paint.gd: the edge sweep is sagitta driven now
const CURVE_STEP_LENGTH := 1.0
const HANDLE_LENGTH_DIVISOR := 3.0
const HANDLE_CHORD_DIVISOR := 6.0
const HANDLE_MIN_RATIO := 0.08
const HANDLE_MAX_RATIO := 0.42

# @AI:VAR sidewalk ribbons
const MIN_SIDEWALK := 0.02
const MIN_SIDEWALK_SPAN := 0.5
# @AI:SYNC curve_frames.gd:END_DIR_TOLERANCE ; the value is defined there only
const END_DIR_TOLERANCE := RoadCurveFrames.END_DIR_TOLERANCE

# @AI:VAR selection overlay sits above paint so it reads over crosswalks
const SELECTION_INSET := 0.3
const SELECTION_WIDTH_RATIO := 0.44
const SELECTION_LIFT := 0.09

# @AI:VAR markings: crosswalk pad, dead-end pad, paint widths
const CROSSWALK_PAD := 3.9
const DEAD_END_PAD := 0.6
const DEGREE_PASS_THROUGH := 2
const MIN_MARKING_SPAN := 1.0
const MIN_MARKING_SEGMENT := 0.05
const BOUNDARY_HALF_WIDTH := 0.14
const EDGE_LINE_INSET := 0.28
const EDGE_LINE_MIN_CLEAR := 0.34
const MIN_EDGE_OFFSET := 0.5
# @AI:VAR GB 5768.3-2025 line width: 15cm for every solid and dashed form
const LINE_WIDTH := 0.15
# @AI:VAR double lines: clear gap between the two strands, centre spacing = width + this
const DOUBLE_LINE_CLEAR := 0.15
const SOLID_STUB := 1.2
const LANE_TINT_CLAMP := 0.12
const MIN_TINT_WIDTH := 0.1

# @AI:VAR arrow stickers: decal lift over the paint layer, curve conform segment length
const ARROW_STICKER_LIFT := 0.004
const ARROW_STICKER_SEGMENT := 1.5
# @AI:VAR sticker base names indexed by Lane.Arrow - STRAIGHT, one set of 1..4 files each
const ARROW_STICKER_NAMES := [
	"直行", "左转", "右转", "左右转", "掉头",
	"左转直行", "右转直行", "左转掉头", "右转掉头",
	"直行掉头", "左前方", "右前方",
]
# @AI:VAR size class -> file suffix: 3m=1, 6m=2, 9m=3, 4.5m=4; xx2 is the default fallback
const ARROW_STICKER_S3 := 1
const ARROW_STICKER_S6 := 2
const ARROW_STICKER_S9 := 3
const ARROW_STICKER_S4_5 := 4
const ARROW_STICKER_DEFAULT := ARROW_STICKER_S6
const ARROW_STICKER_STRIDE := 10
# @AI:VAR size class split points: midpoints between 3 / 4.5 / 6 / 9 metres
const ARROW_STICKER_SPLIT_S9 := 7.5
const ARROW_STICKER_SPLIT_S6 := 5.25
const ARROW_STICKER_SPLIT_S4_5 := 3.75

# @AI:VAR overlay chunk ids: one sector layer per overlay material, ids are the dictionary keys
# @AI:WHY 100 gap: an arrow sticker id is the sticker key plus OVERLAY_ARROW_BASE
# @AI:INVARIANT overlay ids never enter MeshChunkMath.LAYER_ORDER, the plan holds them per base cell
const OVERLAY_CUSTOM_WHITE := 1
const OVERLAY_CUSTOM_YELLOW := 2
const OVERLAY_CUSTOM_ORANGE := 3
const OVERLAY_ARROW_BASE := 100

# @AI:VAR median strips: heights per kind, rail band span, minimum visible width
const MEDIAN_GREEN_HEIGHT := 0.35
const MEDIAN_RAIL_HEIGHT := 0.75
const MEDIAN_RAIL_LOWER := 0.42
const MEDIAN_RAIL_UPPER := 0.72
const MEDIAN_RAIL_POST_STEP := 3
const MIN_MEDIAN_WIDTH := 0.05
# @AI:VAR clear gap between a median strip edge and its flanking lane line
const MEDIAN_LINE_CLEARANCE := 0.03

# @AI:VAR corner fillet: trim margin + loop arc sampling + curb band thresholds
const CORNER_RADIUS := 3.0
const CORNER_ARC_STEPS := 8
const CORNER_MIN_GAP := 0.001
# @AI:VAR dot threshold: below this the two arms count as one straight-through pair
const STRAIGHT_PAIR_DOT := 0.9
const MIN_CORNER_SIDEWALK := 0.2
const MIN_CAP_LENGTH := 0.02

# @AI:VAR deg-2 seam transition: length scales with the largest attribute delta
const TRANSITION_MIN := 4.0
const TRANSITION_MAX := 18.0
const TRANSITION_WIDTH_K := 1.2
const TRANSITION_STEP_LENGTH := 0.75
const TRANSITION_EPS := 0.01
const TRANSITION_TANGENT_RATIO := 0.4
# @AI:VAR manual seam: length grows with the arm turn, handles shrink when the band folds back
const TRANSITION_ANGLE_K := 8.0
const TRANSITION_FOLD_DOT := -0.5
const TRANSITION_FOLD_RATIO := 0.25
const TRANSITION_MARK_MATCH := 0.3
const TRANSITION_MARK_MARGIN := 0.01
const TRANSITION_PARALLEL_EPS := 0.0001
# @AI:VAR transition paint pairing: yellow centre lines pair by role, not by lane boundary index
const CENTRE_MARK_PAIR := -1

# @AI:VAR hover highlight: cyan overlay above paint, padded so thin lines stay readable
const HIGHLIGHT_LIFT := 0.012
const HIGHLIGHT_WIDTH_PAD := 0.18
const ANCHOR_DOT_HALF := 0.32
const CUSTOM_LINE_WIDTH := 0.15
const CUSTOM_LINE_LIFT := 0.003
const CUSTOM_LINE_CURVE_RATIO := 0.225
const CUSTOM_LINE_CURVE_MAX := 24.0
const CUSTOM_LINE_CURVE_PERCENT_MAX := 100.0
# @AI:VAR UI percent is eased (t*t): 50 percent keeps the old bulge, 100 percent reaches 0.90 chord
const CUSTOM_LINE_CURVE_RATIO_MAX := 0.90
# @AI:VAR crosswalk stripes: per-edge band depth, 0.45m wide, adaptive 0.6~0.8m gap
const ZEBRA_START_PAD := 0.8
const ZEBRA_WIDTH := 0.45
const ZEBRA_GAP_MIN := 0.6
const ZEBRA_GAP_MAX := 0.8
const ZEBRA_PITCH_MIN := ZEBRA_WIDTH + ZEBRA_GAP_MIN
const ZEBRA_PITCH_MAX := ZEBRA_WIDTH + ZEBRA_GAP_MAX
const ZEBRA_PITCH_TARGET := (ZEBRA_PITCH_MIN + ZEBRA_PITCH_MAX) * 0.5
const ZEBRA_SIDE_PAD := 0.35
const ZEBRA_EDGE_PAD := 0.3
const CROSSWALK_PAD_MARGIN := 0.2
const STOP_LINE_GAP := 0.7
const STOP_LINE_WIDTH := 0.35
const CROSSWALK_LINE_WIDTH := 0.45

# @AI:VAR hard stop for dash/zebra loops: degenerate geometry must never spin forever
const DASH_LOOP_LIMIT := 4096
const ZEBRA_STRIPE_LIMIT := 512

# @AI:VAR spatial hash pad around each asphalt face, metres
const SPATIAL_PAD := 1.0

# @AI:VAR crosswalk pick bias: lines crossing the zebra box still win when closer
const CROSSWALK_PICK_BIAS := 0.3

# @AI:VAR custom pick bias: custom paint sits on top, so it wins ties against slot rows
const CUSTOM_PICK_BIAS := 0.02


# @AI:FN <=main.gd line curve slider ; UI percent -> chord ratio with ease-in: 100 percent == 0.90
static func curve_ratio_from_percent(percent: float) -> float:
	var t := clampf(percent, 0.0, CUSTOM_LINE_CURVE_PERCENT_MAX) / CUSTOM_LINE_CURVE_PERCENT_MAX
	return t * t * CUSTOM_LINE_CURVE_RATIO_MAX


# @AI:FN <=add_custom_line, main.gd popup ; chord ratio -> UI percent, inverse of the ease-in
static func curve_percent_from_ratio(ratio: float) -> float:
	var t := clampf(ratio, 0.0, CUSTOM_LINE_CURVE_RATIO_MAX) / CUSTOM_LINE_CURVE_RATIO_MAX
	return sqrt(t) * CUSTOM_LINE_CURVE_PERCENT_MAX


# @AI:VAR graph injected by setup; layer refs created once in setup
var graph: RoadGraph
# @AI:VAR job snapshot: non-null only while a rebuild job runs, every worker reads it instead of graph
var snap: MeshSnapshot = null
var show_crosswalks := true
var show_traffic_lights := true
var selected_edge := -1

# @AI:VAR mesh layers: nine base layers and the overlays are sector pooled, pick ribbons stay one mesh
var _asphalt: SectorLayer
var _sidewalk: SectorLayer
var _markings_white: SectorLayer
var _markings_yellow: SectorLayer
var _markings_orange: SectorLayer
var _tint_bus: SectorLayer
var _tint_bike: SectorLayer
var _median_green: SectorLayer
var _median_rail: SectorLayer
var _selection: MeshLayer
var _highlight: MeshLayer
var _custom_white: SectorLayer
var _custom_yellow: SectorLayer
var _custom_orange: SectorLayer
var _traffic: TrafficLightSystem

# @AI:VAR per-node reload table: manual edge wins, auto neighbour mirrors it (nid -> edge -> outward)
var _node_tangent_override: Dictionary[int, Dictionary] = {}

# @AI:VAR deg-2 nodes bridged by a seam band: own dir and local handle, no neighbour coupling
var _seam_band_nodes: Dictionary[int, bool] = {}

# @AI:VAR last rebuild curve samples + lazy spatial hash; topology queries never resample
var _edge_curves: Dictionary[int, CurveSample] = {}
var _spatial := RoadSpatialIndex.new()
# @AI:VAR full rebuild flag, only a structural job needs to drop every bucket
var _spatial_dirty := true
# @AI:VAR edges whose cached curve changed since the last index refresh, incremental only
var _spatial_stale: Dictionary[int, bool] = {}

# @AI:VAR edges whose arrow has no sticker file and needs the vector marking geometry pass
var _arrow_paint_edges: Dictionary[int, bool] = {}
# @AI:VAR edges the last decal pass found sticker-less, consumed by the builder's job scope
# @AI:WHY scope only: a bare curve drag never reprojects the arrows of the whole network
var _arrow_paint_needed: Dictionary[int, bool] = {}

# @AI:VAR HUD hover state: lane index of the selected edge, marking slot (0 = none)
var _hover_lane := -1
# @AI:VAR persistent band for the lane selected in the HUD, -1 clears it
var _selected_lane_highlight := -1
# @AI:VAR arrow sticker table: key = arrow * ARROW_STICKER_STRIDE + suffix, one layer per file
var _arrow_stickers: Dictionary[int, Texture2D] = {}
var _arrow_sticker_layers: Dictionary[int, SectorLayer] = {}

# @AI:VAR overlay chunk plan: custom lines + arrow stickers on the sector base cell grid
# @AI:SCHEMA _overlay_layers: id:int -> SectorLayer ; _overlay_cells: id:int -> (cell:Vector2i -> SurfaceBuilder)
# @AI:WHY declared here: the paint scripts publish overlays, only the builder drains the queue
var _overlay_layers: Dictionary[int, SectorLayer] = {}
var _overlay_cells: Dictionary[int, Dictionary] = {}
var _overlay_queue: Array[Vector2i] = []
var _overlay_queued: Dictionary[Vector2i, bool] = {}
# @AI:VAR cells whose own surface changed: the drain swaps the mesh in place instead of hiding it
# @AI:WHY dirty: clear then rebuild leaves a one frame hole, the arrow sticker blinks on every drag job
var _overlay_dirty: Dictionary[Vector2i, bool] = {}
var _hover_marking := 0

# @AI:VAR line tool state: exposed face vertices, hovered/pending vertex, painted links
# @AI:SCHEMA anchor: pos:Vector3 ; dir:Vector3 ; pair:String ; yellow:bool
# @AI:SCHEMA _paint_anchors: node:int -> Array[anchor]
var _show_anchors := false
var _hover_anchor_ref: Dictionary = {}
var _pending_anchor_ref: Dictionary = {}
var _paint_anchors: Dictionary[int, Array] = {}
# @AI:VAR custom paint pick cache: link id + drawn centreline, rebuilt with the custom layer
# @AI:SCHEMA _custom_paints[]: id:int ; points:PackedVector3Array
var _custom_paints: Array[Dictionary] = []

# @AI:VAR custom line bulge: handle length as a fraction of the chord, HUD adjustable
var custom_line_curve_ratio := CUSTOM_LINE_CURVE_RATIO

# @AI:VAR 3D paint hover: edge+slot or transition pair identity, null = nothing hovered
var _hover_paint: PaintMark = null

# @AI:VAR transition paint cache: drawn polyline + both source slots, rebuilt every rebuild
# @AI:SCHEMA _transition_paints[]: node:int ; edge_a:int ; slot_a:int ; edge_b:int ; slot_b:int ; points:PackedVector3Array ; width:float ; dashed:bool
var _transition_paints: Array[Dictionary] = []

# @AI:VAR crosswalk paint cache: arm box + owning edge slot, rebuilt every rebuild
# @AI:SCHEMA _crosswalk_paints[]: node:int ; edge:int ; slot:int ; center:Vector3 ; dir:Vector3 ; lat:Vector3 ; half:float
var _crosswalk_paints: Array[Dictionary] = []


# @AI:BLOCK tags=snapshot,read.only,worker
# @AI:FN <=every geometry phase ; snapshot when a job runs, live graph otherwise
# @AI:INVARIANT geometry code and worker tasks read graph data only through these resolvers
# @AI:WHY single choke point: worker tasks must never touch a mutable graph while the main thread edits it

# @AI:FN <=_sample_edge, _build_edge_surface, paint paths
func _snap_edge(eid: int) -> RoadEdge:
	if snap != null:
		return snap.edge(eid)
	return graph.edges.get(eid)


# @AI:FN <=_build_direction_arrows, _build_edge_arrow_stickers ; arrow length -> sticker suffix
func _arrow_sticker_suffix(length: float) -> int:
	if length >= ARROW_STICKER_SPLIT_S9:
		return ARROW_STICKER_S9
	if length >= ARROW_STICKER_SPLIT_S6:
		return ARROW_STICKER_S6
	if length >= ARROW_STICKER_SPLIT_S4_5:
		return ARROW_STICKER_S4_5
	return ARROW_STICKER_S3


# @AI:FN <=_build_direction_arrows, _build_edge_arrow_stickers ; resolved key, xx2 default
# @AI:INVARIANT -1 means no file for this shape: the vector arrow keeps drawing it
func _arrow_sticker_key(arrow: int, length: float) -> int:
	var key := arrow * ARROW_STICKER_STRIDE + _arrow_sticker_suffix(length)
	if _arrow_sticker_layers.has(key):
		return key
	key = arrow * ARROW_STICKER_STRIDE + ARROW_STICKER_DEFAULT
	return key if _arrow_sticker_layers.has(key) else -1


# @AI:FN <=_rebuild_arrow_stickers, road_mesh_builder._setup_arrow_stickers ; sticker key -> overlay id
func _overlay_id_arrow(key: int) -> int:
	return OVERLAY_ARROW_BASE + key


# @AI:FN <=_sample_edge, _raw_outward, _handle_length
func _snap_node(nid: int) -> Vector3:
	if snap != null:
		return snap.node(nid)
	return graph.nodes.get(nid, Vector3.ZERO)


# @AI:FN <=_build_edge_markings, _build_stop_lines, _handle_length
func _snap_degree(nid: int) -> int:
	if snap != null:
		return snap.degree(nid)
	return graph.degree(nid)


# @AI:FN <=_sample_edge elevation profile, junction panels ; 0 = ground level
func _snap_height(nid: int) -> float:
	if snap != null:
		return snap.height(nid)
	return graph.get_node_height(nid)


# @AI:FN <=_handle_length, topology walks
func _snap_incident(nid: int) -> PackedInt32Array:
	if snap != null:
		return snap.incident_edges(nid)
	return graph.incident_edges(nid)


# @AI:FN <=_sample_edge, _raw_outward, _handle_length
func _snap_other(eid: int, nid: int) -> int:
	if snap != null:
		return snap.other_node(eid, nid)
	return graph.other_node(eid, nid)


# @AI:FN <=edge existence guards in geometry phases
func _snap_has_edge(eid: int) -> bool:
	if snap != null:
		return snap.has_edge(eid)
	return graph.edges.has(eid)


# @AI:FN <=_build_transition_markings ; seam style stored on the node, never on the roads
func _snap_transition_form(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	if snap != null:
		return snap.transition_form(nid, edge_a, slot_a, edge_b, slot_b)
	return graph.get_transition_form(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=_build_transition_markings
func _snap_transition_color(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	if snap != null:
		return snap.transition_color(nid, edge_a, slot_a, edge_b, slot_b)
	return graph.get_transition_color(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=_build_transition_markings
func _snap_transition_pattern(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	if snap != null:
		return snap.transition_pattern(nid, edge_a, slot_a, edge_b, slot_b)
	return graph.get_transition_pattern(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=_build_transition_median ; inspector toggle of the joined medians
func _snap_transition_median(nid: int) -> bool:
	if snap != null:
		return snap.transition_median(nid)
	return graph.get_transition_median(nid)


# @AI:FN <=_build_transition_median ; manual median pairing rows of one node
func _snap_transition_median_pairs(nid: int) -> Array:
	if snap != null:
		return snap.transition_median_pair_rows(nid)
	return graph.get_transition_median_pairs(nid)


# @AI:FN <=road_topology.gd:segment_crossings ; broad-phase candidate ids around a new leg
func query_edges_near_segment(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	if graph == null:
		return []
	_ensure_spatial()
	return _spatial.query_segment(a, b, margin)


# @AI:FN <=main_input.gd select/delete/split/cross/replace, ground_probe.gd deck probe, road_pick_target.gd, arm_pick.gd ; centreline pick with asphalt allowance
# @AI:VAR height: NAN = every deck ; a number = only the deck at that height
# @AI:WHY hash prefilter: O(E) polyline scans per click do not scale with a road grid
# @AI:WHY layer gate: an upper deck must not swallow a click aimed at the object below it
func pick_edge_at(point: Vector3, max_dist: float, height := NAN) -> int:
	if graph == null:
		return -1
	_ensure_spatial()
	var best := -1
	var best_d := INF
	for eid in _spatial.query_segment(point, point, max_dist):
		if not graph.edges.has(eid):
			continue
		var curve: CurveSample = _edge_curves.get(eid)
		if curve == null:
			continue
		var metrics := RoadCurveFrames.pick_metrics(point, curve.points)
		if metrics.x > max_dist + graph.edges[eid].width * 0.5 or metrics.x >= best_d:
			continue
		if not is_nan(height) and absf(metrics.y - height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		best_d = metrics.x
		best = eid
	return best


# @AI:BLOCK tags=spatial,pick,index
# @AI:FN <=road_mesh_builder._finish_rebuild ; the next query reinserts only these edges
func mark_spatial_stale(eids: PackedInt32Array) -> void:
	for eid in eids:
		_spatial_stale[eid] = true


# @AI:FN <=query_edges_near_segment, pick_edge_at ; refresh lazily, full or per stale edge
# @AI:WHY incremental: a clicked connector used to re-rasterise every polyline in the network
func _ensure_spatial() -> void:
	if _spatial_dirty:
		_spatial_dirty = false
		_spatial_stale.clear()
		_spatial.clear()
		for eid in _edge_curves:
			if not graph.edges.has(eid):
				continue
			var curve: CurveSample = _edge_curves[eid]
			_spatial.insert(eid, curve.points, graph.edges[eid].width * 0.5 + SPATIAL_PAD)
		return
	if _spatial_stale.is_empty():
		return
	var stale := _spatial_stale
	_spatial_stale = {}
	for eid in stale:
		if not graph.edges.has(eid) or not _edge_curves.has(eid):
			_spatial.remove(eid)
			continue
		var curve: CurveSample = _edge_curves[eid]
		_spatial.insert(eid, curve.points, graph.edges[eid].width * 0.5 + SPATIAL_PAD)


# @AI:BLOCK tags=curve,offset,corner,sidewalk
# @AI:FN <=_collect_node_info ; end-face corners, identical to the sweep laterals
# @AI:INVARIANT c_left/c_right follow arm outward dir (a end = start, b end = reversed)
# @AI:WHY endpoint-only: the old code clipped and built laterals for the whole remaining curve
func _end_corners(curve: CurveSample, nid: int, s: float, half_width: float) -> PackedVector3Array:
	var at_a := nid == curve.a
	var station := s if at_a else curve.total - s
	var center := RoadGeometry.point_at_station(curve, station)
	var travel_lat := RoadGeometry.lateral(RoadCurveFrames.dir_at(curve, station))
	# @AI:WHY shift by travel lateral: offset is +left of travel for both ends
	if at_a:
		var move_a := travel_lat * curve.offset_a
		return [center + move_a + travel_lat * half_width, center + move_a - travel_lat * half_width]
	var move_b := travel_lat * curve.offset_b
	return [center + move_b - travel_lat * half_width, center + move_b + travel_lat * half_width]


# @AI:FN <=_collect_node_info ; sidewalk ribbon start cross-section at trim + inset
# @AI:INVARIANT same clip/lateral path as the sweep ribbons, else patch edges gap
# @AI:WHY trim is an argument: cached curves still hold trim 0 from the first pass
func _sidewalk_start(curve: CurveSample, nid: int, trim: float, half_width: float, sw: float, inset: float, sgn: float) -> PackedVector3Array:
	var at_a := nid == curve.a
	var station := trim + inset if at_a else curve.total - trim - inset
	var center := RoadGeometry.point_at_station(curve, station)
	var travel_lat := RoadGeometry.lateral(RoadCurveFrames.dir_at(curve, station))
	# @AI:WHY shift by travel lateral: patch ring corners must equal the shifted ribbon faces
	if at_a:
		var move_a := travel_lat * curve.offset_a
		var side_a := travel_lat * sgn
		return [center + move_a + side_a * half_width, center + move_a + side_a * (half_width + sw)]
	var move_b := travel_lat * curve.offset_b
	var side_b := -travel_lat * sgn
	return [center + move_b + side_b * half_width, center + move_b + side_b * (half_width + sw)]


# @AI:FN <=_collect_node_info ; unit path tangent at the face, pointing away from the node
# @AI:WHY seam Hermite needs the curve direction: arm.dir ignores bending at the trim
func _end_tangent(curve: CurveSample, nid: int, s: float) -> Vector3:
	var at_a := nid == curve.a
	var station := s if at_a else curve.total - s
	var dir := RoadCurveFrames.segment_dir_at(curve, station)
	if at_a:
		return RoadGeometry.flat_normalized(dir)
	return RoadGeometry.flat_normalized(-dir)


# @AI:BLOCK tags=marking.zone,stop.solid,dash.advance
# @AI:FN <=_build_edge_markings ; paint pad per node end
# @AI:WHY stop line is always drawn: paint pad must not follow the crosswalk toggle
func _marking_pad(deg: int, band: float) -> float:
	if deg >= 3:
		return ZEBRA_START_PAD + band + STOP_LINE_GAP + CROSSWALK_PAD_MARGIN
	if deg <= 1:
		return DEAD_END_PAD
	return 0.0


# @AI:FN <=_draw_dashed_boundary ; approach solid length in metres, 0 disables the zone
# @AI:WHY lane direction replaces the old half test: asymmetric roads broke it
# @AI:INVARIANT needs deg>=3 and an approaching lane on this boundary
func _stop_solid_zone(deg: int, approach: bool, length: float, span: float) -> float:
	if deg < 3 or length <= 0.0 or not approach:
		return 0.0
	return minf(length, span)


# @AI:FN <=_build_edge_markings, paint/road_mesh_highlight.gd:_build_marking_highlight ; painted arc-length window
func _marking_span(curve: CurveSample, edge: RoadEdge) -> Vector2:
	var s0 := curve.trim_a + _marking_pad(_snap_degree(curve.a), edge.get_crosswalk_length(edge.b == curve.a))
	var s1 := curve.total - curve.trim_b - _marking_pad(_snap_degree(curve.b), edge.get_crosswalk_length(edge.b == curve.b))
	return Vector2(s0, s1)


# @AI:FN <=_draw_transition_mark ; dash metres already elapsed when the road reaches the node face
# @AI:INVARIANT matches _draw_dashed_boundary: dashes begin at s0 + zone_a, face sits one pad past s1
# @AI:WHY continuation: a seam must start in the same dash/gap phase as the road it extends
func _road_dash_advance(edge: RoadEdge, edge_id: int, at_a: bool, slot: int) -> float:
	var curve: CurveSample = _edge_curves.get(edge_id)
	if curve == null:
		return 0.0
	var span := _marking_span(curve, edge)
	var deg_a := _snap_degree(curve.a)
	var zone_a := 0.0
	if slot > 0:
		zone_a = _stop_solid_zone(deg_a, _boundary_approach(edge, slot, false), edge.stop_solid, span.y - span.x)
	var dash_from := span.x + zone_a
	if at_a:
		return curve.trim_a - dash_from
	return curve.total - curve.trim_b - dash_from


# @AI:FN <=_build_edge_markings ; true when this node paints a seam band over the joint
# @AI:WHY the band repaints the joint in phase: a solid stub there would break the gap
func _seam_has_transition(info: Dictionary[int, NodeInfo], nid: int) -> bool:
	var node: NodeInfo = info.get(nid)
	return node != null and node.transition_length > 0.0



# @AI:BLOCK tags=marking.style,palette,form,slot
# @AI:FN <=_paint_marking, stop lines, transitions ; colour index -> paint builder
# @AI:FN <=markings/crosswalk/custom paint ; colour -> shared layer builder
# @AI:SCHEMA painters: white:SurfaceBuilder ; yellow:SurfaceBuilder ; orange:SurfaceBuilder
func _paint_builder(painters: Dictionary, color: int) -> SurfaceBuilder:
	match color:
		RoadEdge.MarkingColor.YELLOW:
			return painters["yellow"]
		RoadEdge.MarkingColor.ORANGE:
			return painters["orange"]
	return painters["white"]


# @AI:FN <=_build_edge_markings, _arm_marking_specs, _arm_anchor_specs ; AUTO form/colour/pattern of one boundary
# @AI:VAR x=MarkingForm y=MarkingColor z=MarkingPattern ; lane_index = right lane of the boundary
# @AI:WHY one table for road paint and junction seams: a seam must never disagree with its road
func _auto_boundary(edge: RoadEdge, lane_index: int) -> Vector3i:
	var lanes := edge.lane_group.lanes
	var left := lanes[lane_index - 1]
	var right := lanes[lane_index]
	# @AI:WHY median flanks: opposing road directions turn the pair yellow, always single strand
	if Lane.is_median(left.kind) or Lane.is_median(right.kind):
		var left_flow := _flow_forward(lanes, lane_index - 1, -1)
		var right_flow := _flow_forward(lanes, lane_index, 1)
		var median_color := RoadEdge.MarkingColor.WHITE
		if left_flow >= 0 and right_flow >= 0 and left_flow != right_flow:
			median_color = RoadEdge.MarkingColor.YELLOW
		return Vector3i(RoadEdge.MarkingForm.SOLID, median_color, RoadEdge.MarkingPattern.SINGLE)
	if left.forward != right.forward:
		var each_way := mini(edge.lane_group.forward_count(), edge.lane_group.backward_count())
		if each_way >= 2:
			return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.DOUBLE)
		return Vector3i(RoadEdge.MarkingForm.DASH_4_6, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.SINGLE)
	if left.kind == Lane.Kind.BUS or right.kind == Lane.Kind.BUS:
		return Vector3i(RoadEdge.MarkingForm.DASH_4_6, RoadEdge.MarkingColor.YELLOW, RoadEdge.MarkingPattern.SINGLE)
	if left.kind == Lane.Kind.BIKE or right.kind == Lane.Kind.BIKE:
		return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	return Vector3i(RoadEdge.MarkingForm.DASH_2_4, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)


# @AI:FN <=_auto_boundary, _boundary_trim ; travel direction of the nearest non-median lane
# @AI:WHY lives in road_mesh_base.gd: _auto_boundary runs here and must not call a subclass helper
func _flow_forward(lanes: Array[Lane], index: int, step: int) -> int:
	var i := index
	while i >= 0 and i < lanes.size():
		if not Lane.is_median(lanes[i].kind):
			return 1 if lanes[i].forward else 0
		i += step
	return -1


# @AI:FN <=_build_edge_markings, _arm_marking_specs, _arm_anchor_specs, _slot_geometry
# @AI:WHY 0.03 m gap: half the paint plus the clearance keeps the paint edge off the strip wall
# @AI:INVARIANT zero when both or neither side is a median: interior strip seams stay put
func _median_line_shift(lanes: Array[Lane], slot: int) -> float:
	if slot <= 0 or slot >= lanes.size():
		return 0.0
	var left_median := Lane.is_median(lanes[slot - 1].kind)
	var right_median := Lane.is_median(lanes[slot].kind)
	if left_median == right_median:
		return 0.0
	var shift := LINE_WIDTH * 0.5 + MEDIAN_LINE_CLEARANCE
	return shift if left_median else -shift


# @AI:FN <=_arm_marking_specs, _arm_anchor_specs ; centre pairing needs opposing road lanes
# @AI:WHY median edges are white edge lines: pairing them as centre would join the yellow line
func _boundary_is_centre(edge: RoadEdge, lane_index: int) -> bool:
	var left := edge.lane_group.lanes[lane_index - 1]
	var right := edge.lane_group.lanes[lane_index]
	if Lane.is_median(left.kind) or Lane.is_median(right.kind):
		return false
	return left.forward != right.forward


# @AI:FN <=_paint_marking ; AUTO colour follows the slot role, explicit colour always wins
func _slot_color(edge: RoadEdge, slot: int, auto_color: int) -> int:
	var color := edge.get_marking_color(slot)
	if color != RoadEdge.MarkingColor.AUTO:
		return color
	return auto_color


# @AI:FN <=_paint_marking ; expand a slot form x pattern into paint rows
# @AI:INVARIANT dash_period = segment + gap: the cycle length, never the bare gap
func _form_rows(form: int, offset: float, width: float, auto_form: int, auto_color: int, pattern := RoadEdge.MarkingPattern.AUTO, auto_pattern := RoadEdge.MarkingPattern.SINGLE) -> Array[MarkingRow]:
	var rows: Array[MarkingRow] = []
	var resolved := auto_form if form == RoadEdge.MarkingForm.AUTO else form
	if resolved == RoadEdge.MarkingForm.NONE:
		return rows
	var resolved_pattern := auto_pattern if pattern == RoadEdge.MarkingPattern.AUTO else pattern
	if resolved_pattern == RoadEdge.MarkingPattern.AUTO:
		resolved_pattern = RoadEdge.MarkingPattern.SINGLE
	var shape := _dash_shape(resolved)
	var period := shape.x + shape.y
	if resolved_pattern == RoadEdge.MarkingPattern.SINGLE:
		rows.append(_marking_row(offset, width, auto_color, shape.x, period, shape.x > 0.0))
		return rows
	# @AI:VAR mixed needs a dashed stride: solid base falls back to the standard 4-6 dash
	var dash_shape := shape
	if resolved_pattern == RoadEdge.MarkingPattern.MIXED and shape.x <= 0.0:
		dash_shape = _dash_shape(RoadEdge.MarkingForm.DASH_4_6)
	var dash_period := dash_shape.x + dash_shape.y
	var half_gap := (width + DOUBLE_LINE_CLEAR) * 0.5
	var first_solid := resolved_pattern == RoadEdge.MarkingPattern.MIXED
	if first_solid:
		rows.append(_marking_row(offset + half_gap, width, auto_color, 0.0, 0.0, false))
	else:
		rows.append(_marking_row(offset + half_gap, width, auto_color, dash_shape.x, dash_period, true))
	rows.append(_marking_row(offset - half_gap, width, auto_color, dash_shape.x, dash_period, true))
	return rows


# @AI:FN <=_form_rows, _paint_stop_form ; segment length / gap in metres, ZERO for non-dashed forms
# @AI:WHY catalog owned: the dash table and the HUD labels stay one edit per new form
func _dash_shape(form: int) -> Vector2:
	return MarkingCatalog.dash_shape(form)


# @AI:FN <=_form_rows ; one paint row record
func _marking_row(offset: float, width: float, color: int, dash_len: float, dash_period: float, zoned: bool) -> MarkingRow:
	return MarkingRow.new(offset, width, color, dash_len, dash_period, zoned)


# @AI:FN <=_build_edge_markings ; true when an adjacent lane drives toward this end
# @AI:WHY a end approach = forward lanes, b end approach = reverse lanes: matches right-hand traffic
func _boundary_approach(edge: RoadEdge, lane_index: int, at_b: bool) -> bool:
	var lanes := edge.lane_group.lanes
	var neighbors: PackedInt32Array = [lane_index - 1, lane_index]
	for i in neighbors:
		if i < 0 or i >= lanes.size():
			continue
		if lanes[i].forward != at_b:
			return true
	return false


# @AI:FN <=_paint_marking ; dashed boundary with approach zones + node stubs
func _draw_dashed_boundary(boundary: float, s0: float, s1: float, curve: CurveSample, painter: SurfaceBuilder, width: float, dash_len: float, dash_period: float, a_deg: int, b_deg: int, solid_len: float, approach_a: bool, approach_b: bool, seam_a := false, seam_b := false) -> void:
	var zone_a := _stop_solid_zone(a_deg, approach_a, solid_len, s1 - s0)
	var zone_b := _stop_solid_zone(b_deg, approach_b, solid_len, s1 - s0)
	var dash_from := s0 + zone_a
	var dash_to := s1 - zone_b
	if dash_to - dash_from > MIN_MARKING_SEGMENT:
		_draw_offset_line(boundary, dash_from, dash_to, curve, painter, width, true, dash_len, dash_period)
	if zone_a > MIN_MARKING_SEGMENT:
		_draw_offset_line(boundary, s0, s0 + zone_a, curve, painter, width, false, 0.0, 0.0)
	if zone_b > MIN_MARKING_SEGMENT:
		_draw_offset_line(boundary, s1 - zone_b, s1, curve, painter, width, false, 0.0, 0.0)
	# @AI:WHY solid stubs hide the dash-phase reset at node joints, but a seam band repaints it
	if a_deg == DEGREE_PASS_THROUGH and not seam_a:
		_draw_offset_line(boundary, s0, minf(s1, s0 + SOLID_STUB), curve, painter, width, false, 0.0, 0.0)
	if b_deg == DEGREE_PASS_THROUGH and not seam_b:
		_draw_offset_line(boundary, maxf(s0, s1 - SOLID_STUB), s1, curve, painter, width, false, 0.0, 0.0)


# @AI:FN <=_build_edge_markings ; offset polyline + solid/dashed dispatch
# @AI:WHY end dirs only when the clip reaches the real curve end: avoids kinks at trims
# @AI:VAR clipped/offsets: optional row-shared cache; empty = clip and shift here
func _draw_offset_line(offset: float, s0: float, s1: float, curve: CurveSample, builder: SurfaceBuilder, width: float, dashed: bool, dash_len: float, dash_period: float, clipped := PackedVector3Array(), offsets := PackedFloat64Array()) -> void:
	var pts := clipped
	if pts.is_empty():
		pts = RoadGeometry.clip_curve(curve, s0, s1)
	if pts.size() < 2:
		return
	var start_dir := Vector3.ZERO
	var end_dir := Vector3.ZERO
	if s0 <= END_DIR_TOLERANCE:
		start_dir = curve.start_dir
	if s1 >= curve.total - END_DIR_TOLERANCE:
		end_dir = curve.end_dir
	var line_points := _offset_points(pts, offset, start_dir, end_dir, curve, s0, offsets)
	if line_points.size() < 2:
		return
	if dashed and dash_len > 0.0:
		_draw_dashed_polyline(builder, line_points, width, dash_len, dash_period)
	else:
		_draw_solid_polyline(builder, line_points, width)


# @AI:FN <=_draw_offset_line, _draw_dashed/_solid ; parallel copy at signed lateral offset
# @AI:WHY endpoint dirs injected: clipped first/last segments would under-rotate at curve ends
# @AI:VAR offsets: optional shifts precomputed for the same points + start_s; empty = compute here
func _offset_points(points: PackedVector3Array, offset: float, start_dir: Vector3, end_dir: Vector3, curve: CurveSample, start_s: float, offsets := PackedFloat64Array()) -> PackedVector3Array:
	var shift_table := offsets
	if shift_table.is_empty():
		shift_table = RoadCurveFrames.point_offsets(points, start_s, curve)
	var result: PackedVector3Array = []
	for i in points.size():
		var p := points[i]
		var dir: Vector3
		if i == 0:
			dir = start_dir if start_dir.length() > RoadGeometry.EPS else points[1] - points[0]
		elif i == points.size() - 1:
			dir = end_dir if end_dir.length() > RoadGeometry.EPS else points[i] - points[i - 1]
		else:
			dir = points[i + 1] - points[i - 1]
		if dir.length() < RoadGeometry.MIN_LENGTH:
			continue
		var shift := offset + shift_table[i]
		result.append(p + RoadGeometry.lateral(dir.normalized()) * shift)
	return result


# @AI:FN <=_build_edge_markings, paint/road_mesh_highlight.gd:_build_lane_highlight, paint/road_mesh_highlight.gd:_highlight_stop_band ; fills one lane band at height y
func _build_lane_tint(lane_start: float, lane_end: float, s0: float, s1: float, curve: CurveSample, builder: SurfaceBuilder, y: float = TINT_Y) -> void:
	var clipped := RoadGeometry.clip_curve(curve, s0, s1)
	if clipped.size() < 2:
		return
	var point_offsets := RoadCurveFrames.point_offsets(clipped, s0, curve)
	var left := _offset_points(clipped, lane_start, Vector3.ZERO, Vector3.ZERO, curve, s0, point_offsets)
	var right := _offset_points(clipped, lane_end, Vector3.ZERO, Vector3.ZERO, curve, s0, point_offsets)
	var count := mini(left.size(), right.size())
	for i in range(count - 1):
		builder.add_quad(
			RoadGeometry.at_height(left[i], y),
			RoadGeometry.at_height(left[i + 1], y),
			RoadGeometry.at_height(right[i + 1], y),
			RoadGeometry.at_height(right[i], y), UP)


# @AI:FN <=_draw_offset_line non-dashed path
func _draw_solid_polyline(builder: SurfaceBuilder, points: PackedVector3Array, width: float, y: float = MARK_Y) -> void:
	for i in range(points.size() - 1):
		_marking_quad(builder, points[i], points[i + 1], width, y)



# @AI:BLOCK tags=paint,dash,solid,quad
# @AI:FN <=_draw_offset_line dashed path ; dash length / period per MarkingForm
# @AI:WHY distance accumulates across the polyline: dash phase continues over joins
# @AI:WHY sagitta sampling gives unequal segment lengths, so the sum can land a hair off a dash boundary
# @AI:HAZARD break on a collapsed run/skip freezes distance: every dash after that point vanishes
# @AI:VAR phase_start = metres elapsed at points[0], so a seam can continue a road dash
func _draw_dashed_polyline(builder: SurfaceBuilder, points: PackedVector3Array, width: float, dash_len: float, dash_period: float, y: float = MARK_Y, phase_start := 0.0) -> void:
	# @AI:WHY degenerate dash spec (NaN / zero gap) would never advance: fall back to solid
	if not is_finite(dash_len) or not is_finite(dash_period) or dash_len <= 0.0 or dash_period <= dash_len:
		_draw_solid_polyline(builder, points, width, y)
		return
	var distance := 0.0
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var seg_len := a.distance_to(b)
		if not is_finite(seg_len) or seg_len < RoadGeometry.MIN_LENGTH:
			continue
		var t := 0.0
		var guard := 0
		while t < seg_len - RoadGeometry.MIN_LENGTH and guard < DASH_LOOP_LIMIT:
			guard += 1
			var phase := fposmod(phase_start + distance, dash_period)
			# @AI:WHY snap a residue onto the phase boundary: a phase a hair under dash_len
			# made run collapse to ~0 and the break froze distance for the rest of the line
			if phase > dash_period - RoadGeometry.MIN_LENGTH:
				phase = 0.0
			elif phase < dash_len and phase > dash_len - RoadGeometry.MIN_LENGTH:
				phase = dash_len
			if phase < dash_len:
				var run := minf(dash_len - phase, seg_len - t)
				if run <= RoadGeometry.MIN_LENGTH:
					break
				var p0 := a.lerp(b, t / seg_len)
				var p1 := a.lerp(b, (t + run) / seg_len)
				_marking_quad(builder, p0, p1, width, y)
				t += run
				distance += run
			else:
				var skip := minf(dash_period - phase, seg_len - t)
				if skip <= RoadGeometry.MIN_LENGTH:
					break
				t += skip
				distance += skip


# @AI:FN <=_draw_solid/_draw_dashed ; quad centred on the segment at y
func _marking_quad(builder: SurfaceBuilder, a: Vector3, b: Vector3, width: float, y: float = MARK_Y) -> void:
	var delta := b - a
	var run := delta.length()
	if run < RoadGeometry.EPS:
		return
	var lat := RoadGeometry.lateral(delta.normalized()) * (width * 0.5)
	var p0 := RoadGeometry.at_height(a, y)
	var p1 := RoadGeometry.at_height(b, y)
	# @AI:WHY band-local uv: the paint shader bevels the two long edges into a rounded film
	builder.add_band_quad(p0 - lat, p1 - lat, p1 + lat, p0 + lat, UP,
		Vector2(0.0, 0.0), Vector2(0.0, run), Vector2(1.0, run), Vector2(1.0, 0.0))


# @AI:FN <=_build_custom_lines ; parallel copy at a signed lateral offset (double lines)
func _offset_polyline(points: PackedVector3Array, offset: float) -> PackedVector3Array:
	if is_zero_approx(offset):
		return points
	var result: PackedVector3Array = []
	for i in range(points.size()):
		var dir: Vector3
		if i == 0:
			dir = points[1] - points[0]
		elif i == points.size() - 1:
			dir = points[i] - points[i - 1]
		else:
			dir = points[i + 1] - points[i - 1]
		if dir.length() < RoadGeometry.MIN_LENGTH:
			continue
		result.append(points[i] + RoadGeometry.lateral(dir.normalized()) * offset)
	return result


# @AI:BLOCK tags=overlay,bucket,cell,chunk
# @AI:FN <=_marking_quad_cells, _paint_arrow_sticker ; bucket holding one world point
# @AI:SYNC SectorGrid.BASE_CELL ; the overlay chunk grid is the sector base cell
# @AI:INVARIANT overlay paint carries band-local uv, so the bucket uv_scale is inert
func _overlay_bucket(buckets: Dictionary, at: Vector3) -> SurfaceBuilder:
	var key := Vector2i(floori(at.x / SectorGrid.BASE_CELL), floori(at.z / SectorGrid.BASE_CELL))
	var builder: SurfaceBuilder = buckets.get(key)
	if builder == null:
		builder = SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		buckets[key] = builder
	return builder


# @AI:FN <=_draw_solid_polyline_cells, _draw_dashed_polyline_cells ; one quad into the cell of its midpoint
# @AI:INVARIANT the quad is never clipped, a straddling quad belongs to the cell of its centre
func _marking_quad_cells(buckets: Dictionary, a: Vector3, b: Vector3, width: float, y: float = MARK_Y) -> void:
	_marking_quad(_overlay_bucket(buckets, (a + b) * 0.5), a, b, width, y)


# @AI:FN <=_build_custom_lines ; solid paint, same quads as _draw_solid_polyline over cell buckets
func _draw_solid_polyline_cells(buckets: Dictionary, points: PackedVector3Array, width: float, y: float = MARK_Y) -> void:
	for i in range(points.size() - 1):
		_marking_quad_cells(buckets, points[i], points[i + 1], width, y)


# @AI:FN <=_build_custom_lines ; dashed paint, identical dash walk, only the target bucket changes
# @AI:WHY same phase walk: splitting the polyline per cell would restart the dash at every border
func _draw_dashed_polyline_cells(buckets: Dictionary, points: PackedVector3Array, width: float, dash_len: float, dash_period: float, y: float = MARK_Y, phase_start := 0.0) -> void:
	if not is_finite(dash_len) or not is_finite(dash_period) or dash_len <= 0.0 or dash_period <= dash_len:
		_draw_solid_polyline_cells(buckets, points, width, y)
		return
	var distance := 0.0
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var seg_len := a.distance_to(b)
		if not is_finite(seg_len) or seg_len < RoadGeometry.MIN_LENGTH:
			continue
		var t := 0.0
		var guard := 0
		while t < seg_len - RoadGeometry.MIN_LENGTH and guard < DASH_LOOP_LIMIT:
			guard += 1
			var phase := fposmod(phase_start + distance, dash_period)
			# @AI:WHY same residue snap as _draw_dashed_polyline: a frozen phase drops the rest
			if phase > dash_period - RoadGeometry.MIN_LENGTH:
				phase = 0.0
			elif phase < dash_len and phase > dash_len - RoadGeometry.MIN_LENGTH:
				phase = dash_len
			if phase < dash_len:
				var run := minf(dash_len - phase, seg_len - t)
				if run <= RoadGeometry.MIN_LENGTH:
					break
				var p0 := a.lerp(b, t / seg_len)
				var p1 := a.lerp(b, (t + run) / seg_len)
				_marking_quad_cells(buckets, p0, p1, width, y)
				t += run
				distance += run
			else:
				var skip := minf(dash_period - phase, seg_len - t)
				if skip <= RoadGeometry.MIN_LENGTH:
					break
				t += skip
				distance += skip


# @AI:FN <=_rebuild_custom_layer, _rebuild_arrow_stickers ; publish the per-cell buckets of one overlay
# @AI:WHY dirty instead of clear: a repainted cell keeps its old mesh until the drain swaps it
# @AI:INVARIANT only the cells of the new or the previous bucket set change, every other cell is untouched
func _commit_overlay(id: int, buckets: Dictionary) -> void:
	var previous: Dictionary = _overlay_cells.get(id, {})
	_overlay_cells[id] = buckets
	for cell: Vector2i in previous:
		_overlay_dirty[cell] = true
		_enqueue_overlay(cell)
	for cell: Vector2i in buckets:
		_overlay_dirty[cell] = true
		_enqueue_overlay(cell)


# @AI:FN <=_commit_overlay, _queue_overlay_visibility ; one base cell joins the queue once
func _enqueue_overlay(cell: Vector2i) -> void:
	if _overlay_queued.has(cell):
		return
	_overlay_queued[cell] = true
	_overlay_queue.append(cell)


# @AI:FN <=road_mesh_builder._apply_visibility ; show or hide every overlay cell after a plan change
func _queue_overlay_visibility() -> void:
	for id: int in _overlay_cells:
		var buckets: Dictionary = _overlay_cells[id]
		for cell: Vector2i in buckets:
			_enqueue_overlay(cell)


# @AI:BLOCK tags=slot,highlight
# @AI:FN <=paint/road_mesh_highlight.gd:_build_marking_highlight ; slot -> lateral offset/width/AUTO form and colour of the edge paint
# @AI:INVARIANT mirrors _build_edge_markings: same skip tests, so holes stay unpainted
func _slot_geometry(edge: RoadEdge, slot: int, half_width: float) -> SlotGeometry:
	var result := SlotGeometry.new()
	var lane_group := edge.lane_group
	var lane_total := lane_group.total_width()
	var offset := 0.0
	var width := LINE_WIDTH
	var form := RoadEdge.MarkingForm.SOLID
	var color := RoadEdge.MarkingColor.WHITE
	var pattern := RoadEdge.MarkingPattern.AUTO
	if slot > 0:
		if slot >= lane_group.lanes.size():
			return result
		var cursor := -lane_total * 0.5
		for i in slot:
			cursor += lane_group.lanes[i].width
		offset = cursor + lane_group.offset
		if absf(offset) + BOUNDARY_HALF_WIDTH > half_width - EDGE_LINE_INSET:
			return result
		offset += _median_line_shift(lane_group.lanes, slot)
		var auto := _auto_boundary(edge, slot)
		form = auto.x
		color = auto.y
		pattern = auto.z
	elif slot == RoadEdge.SLOT_LANE_LEFT:
		offset = lane_total * 0.5 + lane_group.offset
		if absf(offset) >= half_width - EDGE_LINE_MIN_CLEAR:
			return result
	elif slot == RoadEdge.SLOT_LANE_RIGHT:
		offset = -lane_total * 0.5 + lane_group.offset
		if absf(offset) >= half_width - EDGE_LINE_MIN_CLEAR:
			return result
	elif slot == RoadEdge.SLOT_CURB_LEFT:
		offset = half_width - EDGE_LINE_INSET
	elif slot == RoadEdge.SLOT_CURB_RIGHT:
		offset = -(half_width - EDGE_LINE_INSET)
	else:
		return result
	if slot == RoadEdge.SLOT_CURB_LEFT or slot == RoadEdge.SLOT_CURB_RIGHT:
		if absf(offset) <= MIN_EDGE_OFFSET:
			return result
	result.valid = true
	result.offset = offset
	result.width = width
	result.form = form
	result.color = color
	result.pattern = pattern
	return result


# @AI:FN <=paint/road_mesh_highlight.gd:_build_marking_highlight ; padded quad at the hover height
func _highlight_quad(builder: SurfaceBuilder, a: Vector3, b: Vector3, width: float) -> void:
	var delta := b - a
	if delta.length() < RoadGeometry.EPS:
		return
	var lat := RoadGeometry.lateral(delta.normalized()) * (width * 0.5)
	var y := MARK_Y + HIGHLIGHT_LIFT
	var p0 := RoadGeometry.at_height(a, y)
	var p1 := RoadGeometry.at_height(b, y)
	builder.add_quad(p0 - lat, p1 - lat, p1 + lat, p0 + lat, UP)


# @AI:FN <=_build_intersection_surface ; CCW ring -> triangle soup at y
# @AI:HAZARD fallback: self-intersecting loop(large offsets) degrades to a convex hull
# @AI:VAR elevations: per-vertex absolute y, same length as ring; empty = flat at y
func _fill_loop(ring: PackedVector2Array, y: float, builder: SurfaceBuilder, elevations := PackedFloat32Array()) -> void:
	if ring.size() < 3:
		return
	var poly := ring.duplicate()
	var ys := elevations.duplicate() if elevations.size() == ring.size() else PackedFloat32Array()
	if RoadGeometry.signed_area(poly) < 0.0:
		poly.reverse()
		if not ys.is_empty():
			ys.reverse()
	var tri := MeshUtil.triangulate(poly)
	if bool(tri["hull"]):
		# @AI:WHY dropped: the hull reorders vertices, so the elevation track no longer matches
		ys = PackedFloat32Array()
	poly = tri["polygon"]
	var indices: PackedInt32Array = tri["indices"]
	if indices.is_empty():
		return
	for i in range(0, indices.size(), 3):
		var a := poly[indices[i]]
		var b := poly[indices[i + 1]]
		var c := poly[indices[i + 2]]
		var ya := ys[indices[i]] if not ys.is_empty() else y
		var yb := ys[indices[i + 1]] if not ys.is_empty() else y
		var yc := ys[indices[i + 2]] if not ys.is_empty() else y
		builder.add_tri(Vector3(a.x, ya, a.y), Vector3(b.x, yb, b.y), Vector3(c.x, yc, c.y), UP)


# @AI:BLOCK tags=loop,fillet,cap
# @AI:FN <=_build_corner_bands ; picks lateral sign so the normal faces away/toward the reference
func _wall_normal(p0: Vector3, p1: Vector3, center: Vector3, inward: bool) -> Vector3:
	var dir := p1 - p0
	dir.y = 0.0
	if dir.length() < RoadGeometry.MIN_LENGTH:
		return Vector3.UP
	var normal := RoadGeometry.lateral(dir.normalized())
	var mid := (p0 + p1) * 0.5
	var to_center := center - mid
	if inward:
		if normal.dot(to_center) < 0.0:
			normal = -normal
	elif normal.dot(to_center) > 0.0:
		normal = -normal
	return normal


# @AI:FN <=_append_corner_arc ; quadratic bezier sample
func _quadratic_point(p0: Vector3, p1: Vector3, p2: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return p0 * (u * u) + p1 * (2.0 * u * t) + p2 * (t * t)


# @AI:FN <=_append_corner_arc ; unit lateral pointing away from the node
func _arc_outward(p: Vector3, p0: Vector3, p1: Vector3, p2: Vector3, t: float, center: Vector3) -> Vector3:
	var u := 1.0 - t
	var delta := (p1 - p0) * (2.0 * u) + (p2 - p1) * (2.0 * t)
	if delta.length() < RoadGeometry.EPS:
		return Vector3.UP
	var normal := RoadGeometry.lateral(delta.normalized())
	if normal.dot(p - center) < 0.0:
		normal = -normal
	return normal


# @AI:FN <=_build_junction_loop, _append_corner_arc ; skip near-duplicate neighbours
# @AI:FN <=_build_junction_loop ; append a loop vertex plus its track elevation
func _loop_append(loop: PackedVector2Array, elevations: PackedFloat32Array, p: Vector3) -> void:
	var q := PointUtil.point_to_xz(p)
	if loop.size() > 0 and loop[loop.size() - 1].distance_to(q) < MIN_CAP_LENGTH:
		return
	loop.append(q)
	elevations.append(p.y)


# @AI:FN <=_build_junction_loop ; drop closing duplicate, force CCW, keep the track in step
func _close_ring(ring: PackedVector2Array, elevations: PackedFloat32Array) -> void:
	if ring.size() >= 2 and ring[0].distance_to(ring[ring.size() - 1]) < MIN_CAP_LENGTH:
		ring.remove_at(ring.size() - 1)
		if not elevations.is_empty():
			elevations.remove_at(elevations.size() - 1)
	if ring.size() >= 3 and RoadGeometry.signed_area(ring) < 0.0:
		ring.reverse()
		elevations.reverse()


# @AI:FN <=_draw_transition_dashes ; flat polyline length in metres
func _polyline_length(points: PackedVector3Array) -> float:
	var total := 0.0
	for i in range(points.size() - 1):
		total += points[i].distance_to(points[i + 1])
	return total


# @AI:FN <=_draw_transition_mark ; seam polyline, lateral offset given in metres
func _transition_band_points(left_points: PackedVector3Array, right_points: PackedVector3Array, f0: float, f1: float, offset: float) -> PackedVector3Array:
	var points: PackedVector3Array = []
	var count := mini(left_points.size(), right_points.size())
	if count < 2:
		return points
	for i in count:
		var f := lerpf(f0, f1, MathUtil.smoothstep01(float(i) / float(count - 1)))
		if not is_zero_approx(offset):
			# @AI:WHY f spans -1..1 across the band: metres -> fraction doubles the shift
			var band := maxf((right_points[i] - left_points[i]).length(), 0.001)
			f = clampf(f + offset * 2.0 / band, -1.0, 1.0)
		points.append(left_points[i].lerp(right_points[i], (1.0 - f) * 0.5))
	return points
