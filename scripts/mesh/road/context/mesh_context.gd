class_name MeshContext
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_context|deps=road_graph.gd,mesh_snapshot.gd,cache/mesh_part_cache.gd,cache/mesh_node_info_cache.gd,cache/mesh_sector_index.gd,roadspatial_index.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd,marking_catalog.gd|callers=road_mesh_builder.gd,job/mesh_pipeline.gd,job/mesh_dispatch.gd,paint/mesh_edge_paint.gd,paint/mesh_node_paint.gd,paint/mesh_marks.gd|risk=5
#@ai:tags=mesh,context,constant,snap,paint.primitive,spatial,overlay,anchor,curve.cache,job.scope,layer.mask,delete.set,pick,grid,bounds
# @AI:INVARIANT no part holds a RoadMeshBuilder reference: this file is the only shared cell
# @AI:INVARIANT constants are defined here only, every part aliases them with const
# @AI:CONSTRAINT packed arrays are never forwarded through a getter: direct member access only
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

# @AI:VAR layer heights stack top->bottom; keep MARK_Y > TINT_Y > ROAD_Y > ground
# @AI:SYNC geometry/mesh_ribbon.gd:MARK_Y ; the value is defined there only
const CURB_HEIGHT := 0.16
const ROAD_Y := 0.02
const TINT_Y := 0.032
const MARK_Y := MeshRibbon.MARK_Y
const HULL_LIFT := 0.004
const BAND_BOTTOM := 0.001
const UP := Vector3.UP

# @AI:VAR deterministic per-edge jitter: breaks coplanar z-fighting between straight arms

# @AI:VAR curve sampling: overlay hides trim mismatch; sagitta driven, no fixed step
const MIN_EDGE_LENGTH := 0.1
const TRIM_MAX_RATIO := 0.45
# @AI:VAR shortest asphalt kept between the two end faces of one edge
const MIN_MID_SEGMENT := 0.5
# @AI:VAR chord error of one edge segment, metres
const CURVE_SAGITTA := 0.05
# @AI:WHY kept for paint/mesh_marks.gd: the edge sweep is sagitta driven now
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
const SELECTION_LIFT := 0.09
const LANE_HIGHLIGHT_LIFT := 0.35

# @AI:VAR markings: crosswalk pad, dead-end pad, paint widths
const CROSSWALK_PAD := 3.9
# @AI:SYNC paint/mesh_marking_rules.gd:DEAD_END_PAD ; the value is defined there only
const DEAD_END_PAD := MeshMarkingRules.DEAD_END_PAD
const DEGREE_PASS_THROUGH := 2
const MIN_MARKING_SPAN := 1.0
const MIN_MARKING_SEGMENT := 0.05
const BOUNDARY_HALF_WIDTH := 0.14
const EDGE_LINE_INSET := 0.28
const EDGE_LINE_MIN_CLEAR := 0.34
const MIN_EDGE_OFFSET := 0.5
# @AI:SYNC paint/mesh_marking_rules.gd:LINE_WIDTH,DOUBLE_LINE_CLEAR ; the values are defined there only
const LINE_WIDTH := MeshMarkingRules.LINE_WIDTH
const DOUBLE_LINE_CLEAR := MeshMarkingRules.DOUBLE_LINE_CLEAR
const SOLID_STUB := 1.2
const LANE_TINT_CLAMP := 0.12
const MIN_TINT_WIDTH := 0.1

# @AI:VAR arrow stickers: decal lift over the paint layer, curve conform segment length
const ARROW_STICKER_LIFT := 0.004
const ARROW_STICKER_SEGMENT := 1.5
const WAIT_ARROW_MAX_LENGTH := 3.0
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
# @AI:SYNC paint/mesh_marking_rules.gd:MEDIAN_LINE_CLEARANCE ; the value is defined there only
const MEDIAN_LINE_CLEARANCE := MeshMarkingRules.MEDIAN_LINE_CLEARANCE

# @AI:VAR corner fillet: trim margin + loop arc sampling + curb band thresholds
const CORNER_RADIUS := 3.0
const CORNER_ARC_STEPS := 8
const CORNER_MIN_GAP := 0.001
# @AI:VAR dot threshold: below this the two arms count as one straight-through pair
const STRAIGHT_PAIR_DOT := 0.9
const MIN_CORNER_SIDEWALK := 0.2
# @AI:SYNC geometry/mesh_ribbon.gd:MIN_CAP_LENGTH ; the value is defined there only
const MIN_CAP_LENGTH := MeshRibbon.MIN_CAP_LENGTH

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
# @AI:SYNC paint/mesh_marking_rules.gd:ZEBRA_START_PAD ; the value is defined there only
const ZEBRA_START_PAD := MeshMarkingRules.ZEBRA_START_PAD
const ZEBRA_WIDTH := 0.45
const ZEBRA_GAP_MIN := 0.6
const ZEBRA_GAP_MAX := 0.8
const ZEBRA_PITCH_MIN := ZEBRA_WIDTH + ZEBRA_GAP_MIN
const ZEBRA_PITCH_MAX := ZEBRA_WIDTH + ZEBRA_GAP_MAX
const ZEBRA_PITCH_TARGET := (ZEBRA_PITCH_MIN + ZEBRA_PITCH_MAX) * 0.5
const ZEBRA_SIDE_PAD := 0.35
const ZEBRA_EDGE_PAD := 0.3
# @AI:SYNC paint/mesh_marking_rules.gd:CROSSWALK_PAD_MARGIN,STOP_LINE_GAP ; the values are defined there only
const CROSSWALK_PAD_MARGIN := MeshMarkingRules.CROSSWALK_PAD_MARGIN
const STOP_LINE_GAP := MeshMarkingRules.STOP_LINE_GAP
const STOP_LINE_WIDTH := 0.35
const CROSSWALK_LINE_WIDTH := 0.45

# @AI:VAR hard stop for dash/zebra loops: degenerate geometry must never spin forever
# @AI:SYNC geometry/mesh_ribbon.gd:DASH_LOOP_LIMIT ; the value is defined there only
const DASH_LOOP_LIMIT := MeshRibbon.DASH_LOOP_LIMIT
const ZEBRA_STRIPE_LIMIT := 512

# @AI:VAR spatial hash pad around each asphalt face, metres
const SPATIAL_PAD := 1.0

# @AI:VAR crosswalk pick bias: lines crossing the zebra box still win when closer
const CROSSWALK_PICK_BIAS := 0.3

# @AI:VAR custom pick bias: custom paint sits on top, so it wins ties against slot rows
const CUSTOM_PICK_BIAS := 0.02

# @AI:VAR pick bounds guard: AABB lower bounds skip only beyond this margin, the exact test still decides
const PICK_BOUND_MARGIN := 0.01

# @AI:VAR anchor pick grid cell, metres
const ANCHOR_CELL := 4.0


# @AI:FN <=main.gd line curve slider ; UI percent -> chord ratio with ease-in: 100 percent == 0.90
static func curve_ratio_from_percent(percent: float) -> float:
	var t := clampf(percent, 0.0, CUSTOM_LINE_CURVE_PERCENT_MAX) / CUSTOM_LINE_CURVE_PERCENT_MAX
	return t * t * CUSTOM_LINE_CURVE_RATIO_MAX


# @AI:FN <=add_custom_line, main.gd popup ; chord ratio -> UI percent, inverse of the ease-in
static func curve_percent_from_ratio(ratio: float) -> float:
	var t := clampf(ratio, 0.0, CUSTOM_LINE_CURVE_RATIO_MAX) / CUSTOM_LINE_CURVE_RATIO_MAX
	return sqrt(t) * CUSTOM_LINE_CURVE_PERCENT_MAX


# @AI:VAR part cache keys: one SurfaceBuilder per edge/node and layer
const LAYER_ASPHALT := "asphalt"
const LAYER_SIDEWALK := "sidewalk"
const LAYER_WHITE := "white"
const LAYER_YELLOW := "yellow"
const LAYER_ORANGE := "orange"
const LAYER_BUS := "bus"
const LAYER_BIKE := "bike"
const LAYER_MEDIAN_GREEN := "median_green"
const LAYER_MEDIAN_RAIL := "median_rail"
const LAYER_WAIT_ARROW_STRAIGHT := "wait_arrow_straight"
const LAYER_WAIT_ARROW_LEFT := "wait_arrow_left"

# @AI:VAR upload gating: only layers whose cached parts changed are recomposed and uploaded
const UPLOAD_BASE_LAYERS: PackedStringArray = [LAYER_ASPHALT, LAYER_SIDEWALK]
const UPLOAD_MARKING_LAYERS: PackedStringArray = [
	LAYER_WHITE, LAYER_YELLOW, LAYER_ORANGE, LAYER_BUS, LAYER_BIKE,
	LAYER_MEDIAN_GREEN, LAYER_MEDIAN_RAIL, LAYER_WAIT_ARROW_STRAIGHT, LAYER_WAIT_ARROW_LEFT,
]
# @AI:VAR layers a paint-only job rebuilds: marking rows only, base and median parts stay cached
const EDGE_PAINT_LAYERS: Array[String] = [LAYER_WHITE, LAYER_YELLOW, LAYER_ORANGE, LAYER_BUS, LAYER_BIKE]

# @AI:VAR invalidation masks: bit index = position inside MeshChunkMath.LAYER_ORDER
# @AI:SYNC geometry/mesh_chunk_math.gd:LAYER_ORDER ; a new layer extends LAYER_MASK_ALL, an edge paint layer also extends LAYER_MASK_PAINT
# @AI:WHY masks: one part write invalidates its own layers only, the other layers of that chunk survive
const LAYER_MASK_PAINT := (1 << 2) | (1 << 3) | (1 << 4) | (1 << 5) | (1 << 6)
const LAYER_MASK_ALL := (1 << 11) - 1

# @AI:VAR sector plane: chunk sizes divide the world plane, mask index follows LAYER_ORDER
# @AI:SYNC geometry/mesh_chunk_math.gd:LAYER_ORDER ; value defined there only
const LAYER_ORDER: PackedStringArray = MeshChunkMath.LAYER_ORDER
const SECTOR_SIZES: Array[int] = [32, 64, 128, 256, 512]

# @AI:VAR drawing ownership: finest slot a part can own, = BASE_CELL >> MAX_LEVEL, metres
# @AI:SYNC sector/sector_grid.gd:MAX_LEVEL ; a deeper subdivision must lower this value and SECTOR_SIZES
const OWNER_SLOT := 32

# @AI:VAR part handle: kind in the high bits so one index table serves edges, nodes and zebras
const PART_EDGE := 0
const PART_NODE := 1
const PART_CROSSWALK := 2
# @AI:SYNC geometry/mesh_chunk_math.gd:PART_KIND_SHIFT ; value defined there only
const PART_KIND_SHIFT := MeshChunkMath.PART_KIND_SHIFT

# @AI:VAR LOD refresh gate: camera step and timeout, visible radius caps drawn chunks
const LOD_VIEW_RADIUS := 1500.0
const LOD_MOVE_STEP := 8.0
const LOD_REFRESH_MS := 100
# @AI:VAR view direction gate: frustum culling must follow a rotation that keeps the camera in place
const LOD_TURN_DOT := 0.999

# @AI:VAR frustum cull: pad the cell box, drop a cell only after it stays hidden for N plans
# @AI:WHY hysteresis: dropping a chunk frees its mesh, a fast camera turn would recompose every frame
const FRUSTUM_PAD := 64.0
const FRUSTUM_CULL_PLANS := 2

# @AI:VAR graph injected by setup; layer refs created once in setup
var graph: RoadGraph
# @AI:VAR job snapshot: non-null only while a rebuild job runs, every worker reads it instead of graph
var snap: MeshSnapshot = null
var selected_edge := -1
# @AI:VAR drag mirror: set by the facade, a drag skips the stagger delay of the rebuild scheduler
var dragging := false

# @AI:VAR data parts: part cache, node info cache and sector index
var parts := MeshPartCache.new()
var info_cache := MeshNodeInfoCache.new()
var sector_index := MeshSectorIndex.new()

# @AI:VAR mesh layers moved out: SectorLayer and MeshLayer instances are Node children, owned by road_mesh_builder.gd
# @AI:VAR data parts: the three caches every part reads, injected once by the facade

# @AI:VAR per-node reload table: manual edge wins, auto neighbour mirrors it (nid -> edge -> outward)
var node_tangent_override: Dictionary[int, Dictionary] = {}

# @AI:VAR deg-2 nodes bridged by a seam band: own dir and local handle, no neighbour coupling
var seam_band_nodes: Dictionary[int, bool] = {}

# @AI:VAR last rebuild curve samples + lazy spatial hash; topology queries never resample
var edge_curves: Dictionary[int, CurveSample] = {}
var spatial := RoadSpatialIndex.new()
# @AI:VAR full rebuild flag, only a structural job needs to drop every bucket
var spatial_dirty := true
# @AI:VAR edges whose cached curve changed since the last index refresh, incremental only
var spatial_stale: Dictionary[int, bool] = {}

# @AI:VAR edges whose arrow has no sticker file and needs the vector marking geometry pass
var arrow_paint_edges: Dictionary[int, bool] = {}
# @AI:VAR edges the last decal pass found sticker-less, consumed by the builder's job scope
# @AI:WHY scope only: a bare curve drag never reprojects the arrows of the whole network
var arrow_paint_needed: Dictionary[int, bool] = {}

# @AI:VAR edge ids this job evicted from the caches: the arrow decal pass prunes these entries only
# @AI:SCHEMA deleted_edges: eid:int -> true ; filled by job/mesh_pipeline.gd:_consume_deleted
# @AI:INVARIANT cleared at every _begin_rebuild, so a later job never reuses an old deletion
var deleted_edges: Dictionary[int, bool] = {}

# @AI:VAR HUD hover state: lane index of the selected edge, marking slot (0 = none)
var hover_lane := -1
# @AI:VAR persistent band for the lane selected in the HUD, -1 clears it
var selected_lane_highlight := -1
# @AI:VAR arrow sticker table: key = arrow * ARROW_STICKER_STRIDE + suffix, one layer per file
var arrow_stickers: Dictionary[int, Texture2D] = {}
var arrow_sticker_layers: Dictionary[int, SectorLayer] = {}
# Calculated during setup so node mesh workers only read numeric texture proportions.
var wait_arrow_aspects: Dictionary[String, float] = {}

# @AI:VAR overlay chunk plan: custom lines + arrow stickers on the sector base cell grid
# @AI:SCHEMA overlay_layers: id:int -> SectorLayer ; overlay_cells: id:int -> (cell:Vector2i -> SurfaceBuilder)
# @AI:WHY declared here: the paint scripts publish overlays, the planner drains the queue by reference
var overlay_layers: Dictionary[int, SectorLayer] = {}
var overlay_cells: Dictionary[int, Dictionary] = {}
var overlay_queue: Array[Vector2i] = []
var overlay_queued: Dictionary[Vector2i, bool] = {}
# @AI:VAR cells whose own surface changed: the drain swaps the mesh in place instead of hiding it
# @AI:WHY dirty: clear then rebuild leaves a one frame hole, the arrow sticker blinks on every drag job
var overlay_dirty: Dictionary[Vector2i, bool] = {}
var hover_marking := 0

# @AI:VAR line tool state: exposed face vertices, hovered/pending vertex, painted links
# @AI:SCHEMA anchor: pos:Vector3 ; dir:Vector3 ; pair:String ; yellow:bool
# @AI:SCHEMA paint_anchors: node:int -> Array[anchor]
var show_anchors := false
var hover_anchor_ref: Dictionary = {}
var pending_anchor_ref: Dictionary = {}
var paint_anchors: Dictionary[int, Array] = {}
# @AI:VAR custom paint pick cache: link id + drawn centreline, rebuilt with the custom layer
# @AI:SCHEMA custom_paints[]: id:int ; points:PackedVector3Array ; bounds:Rect2
var custom_paints: Array[Dictionary] = []

# @AI:VAR anchor pick index: flat tables in paint_anchors order plus a 4m XZ grid over the anchors
var _anchor_pos: PackedVector3Array = PackedVector3Array()
var _anchor_node: PackedInt32Array = PackedInt32Array()
var _anchor_group: PackedInt32Array = PackedInt32Array()
var _anchor_index: PackedInt32Array = PackedInt32Array()
# @AI:VAR cache guard: node keys in iteration order and the per-node groups array identities
var _anchor_nids: PackedInt32Array = PackedInt32Array()
var _anchor_refs: Array = []
var _anchor_grid: Dictionary[Vector2i, PackedInt32Array] = {}
var _anchor_valid := false

# @AI:VAR custom line bulge: handle length as a fraction of the chord, HUD adjustable
var custom_line_curve_ratio := CUSTOM_LINE_CURVE_RATIO

# @AI:VAR 3D paint hover: edge+slot or transition pair identity, null = nothing hovered
var hover_paint: PaintMark = null

# @AI:VAR transition paint cache: drawn polyline + both source slots, rebuilt every rebuild
# @AI:SCHEMA transition_paints[]: node:int ; edge_a:int ; slot_a:int ; edge_b:int ; slot_b:int ; points:PackedVector3Array ; width:float ; dashed:bool ; bounds:Rect2
var transition_paints: Array[Dictionary] = []

# @AI:VAR crosswalk paint cache: arm box + owning edge slot, rebuilt every rebuild
# @AI:SCHEMA crosswalk_paints[]: node:int ; edge:int ; slot:int ; center:Vector3 ; dir:Vector3 ; lat:Vector3 ; half:float
var crosswalk_paints: Array[Dictionary] = []


# @AI:BLOCK tags=snapshot,read.only,worker
# @AI:FN <=every geometry phase ; snapshot when a job runs, live graph otherwise
# @AI:INVARIANT geometry code and worker tasks read graph data only through these resolvers
# @AI:WHY single choke point: worker tasks must never touch a mutable graph while the main thread edits it

# @AI:FN <=_sample_edge, _build_edge_surface, paint paths
func snap_edge(eid: int) -> RoadEdge:
	if snap != null:
		return snap.edge(eid)
	return graph.edges.get(eid)


# @AI:FN <=_build_direction_arrows, _build_edgearrow_stickers ; arrow length -> sticker suffix
func arrow_sticker_suffix(length: float) -> int:
	if length >= ARROW_STICKER_SPLIT_S9:
		return ARROW_STICKER_S9
	if length >= ARROW_STICKER_SPLIT_S6:
		return ARROW_STICKER_S6
	if length >= ARROW_STICKER_SPLIT_S4_5:
		return ARROW_STICKER_S4_5
	return ARROW_STICKER_S3


# @AI:FN <=_build_direction_arrows, _build_edgearrow_stickers ; resolved key, xx2 default
# @AI:INVARIANT -1 means no file for this shape: the vector arrow keeps drawing it
func arrow_sticker_key(arrow: int, length: float) -> int:
	var key := arrow * ARROW_STICKER_STRIDE + arrow_sticker_suffix(length)
	if arrow_sticker_layers.has(key):
		return key
	key = arrow * ARROW_STICKER_STRIDE + ARROW_STICKER_DEFAULT
	return key if arrow_sticker_layers.has(key) else -1


# @AI:FN <=_rebuildarrow_stickers, road_mesh_builder._setuparrow_stickers ; sticker key -> overlay id
func overlay_id_arrow(key: int) -> int:
	return OVERLAY_ARROW_BASE + key


# @AI:FN <=_sample_edge, _raw_outward, _handle_length
func snap_node(nid: int) -> Vector3:
	if snap != null:
		return snap.node(nid)
	return graph.nodes.get(nid, Vector3.ZERO)


# @AI:FN <=_build_edge_markings, _build_stop_lines, _handle_length
func snap_degree(nid: int) -> int:
	if snap != null:
		return snap.degree(nid)
	return graph.degree(nid)


# @AI:FN <=marking_span, paint/mesh_edge_paint.gd:stop and overlay gates ; true when nid belongs to a ramp group
# @AI:WHY snapshot first: workers must never read live junction tables
func is_ramp_node(nid: int) -> bool:
	if snap != null:
		var row: JunctionGroup = snap.junction(nid)
		return row != null and row.ramp
	if graph == null or not graph.nodes.has(nid):
		return false
	var jid := graph.junction_of(nid)
	if jid < 0:
		return false
	var group: JunctionGroup = graph.junction_group(jid)
	return group != null and group.ramp


# @AI:FN <=_sample_edge elevation profile, junction panels ; 0 = ground level
func snap_height(nid: int) -> float:
	if snap != null:
		return snap.height(nid)
	return graph.get_node_height(nid)


# @AI:FN <=_handle_length, topology walks
func snap_incident(nid: int) -> PackedInt32Array:
	if snap != null:
		return snap.incident_edges(nid)
	return graph.incident_edges(nid)


# @AI:FN <=_sample_edge, _raw_outward, _handle_length
func snap_other(eid: int, nid: int) -> int:
	if snap != null:
		return snap.other_node(eid, nid)
	return graph.other_node(eid, nid)


# @AI:FN <=edge existence guards in geometry phases
func snap_has_edge(eid: int) -> bool:
	if snap != null:
		return snap.has_edge(eid)
	return graph.edges.has(eid)


# @AI:FN <=_build_transition_markings ; seam style stored on the node, never on the roads
func snap_transition_form(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	if snap != null:
		return snap.transition_form(nid, edge_a, slot_a, edge_b, slot_b)
	return graph.get_transition_form(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=_build_transition_markings
func snap_transition_color(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	if snap != null:
		return snap.transition_color(nid, edge_a, slot_a, edge_b, slot_b)
	return graph.get_transition_color(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=_build_transition_markings
func snap_transition_pattern(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	if snap != null:
		return snap.transition_pattern(nid, edge_a, slot_a, edge_b, slot_b)
	return graph.get_transition_pattern(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=_build_transition_median ; inspector toggle of the joined medians
func snap_transition_median(nid: int) -> bool:
	if snap != null:
		return snap.transition_median(nid)
	return graph.get_transition_median(nid)


# @AI:FN <=_build_transition_median ; manual median pairing rows of one node
func snap_transition_median_pairs(nid: int) -> Array:
	if snap != null:
		return snap.transition_median_pair_rows(nid)
	return graph.get_transition_median_pairs(nid)


# @AI:FN <=paint/mesh_marks.gd:_build_crosswalks, job/mesh_dispatch.gd:_build_node ; per junction zebra switch
# @AI:WHY frozen first: the zebra pass runs on a worker thread, a live read would race the HUD
func snap_crosswalk(nid: int) -> bool:
	if snap != null:
		return snap.crosswalk(nid)
	if graph != null:
		return graph.get_junction_crosswalk(nid)
	return false


# @AI:FN <=paint/mesh_marks.gd:_build_crosswalks ; per edge curve for the zebra worker
# @AI:WHY snapshot only under a job: edge_curves is empty or mid merge when the first zebra runs
func snap_curve(eid: int) -> CurveSample:
	if snap != null:
		return snap.curve(eid)
	return edge_curves.get(eid)


# @AI:FN <=paint/mesh_marks.gd:build_traffic ; per junction signal switch
# @AI:WHY live graph: the signal pass runs on the main thread, so a frozen copy buys nothing
func snap_lights(nid: int) -> bool:
	if graph != null:
		return graph.get_junction_lights(nid)
	return true


# @AI:FN <=road_topology.gd:segment_crossings ; broad-phase candidate ids around a new leg
func query_edges_near_segment(a: Vector3, b: Vector3, margin: float) -> PackedInt32Array:
	if graph == null:
		return []
	ensure_spatial()
	return spatial.query_segment(a, b, margin)


# @AI:FN <=pick_edge_at, paint/mesh_marks.gd:_pick_edge_marking, pick_marking ; flat XZ distance to an AABB, zero inside
static func flat_rect_distance(point: Vector3, rect: Rect2) -> float:
	var dx := maxf(maxf(rect.position.x - point.x, point.x - rect.end.x), 0.0)
	var dz := maxf(maxf(rect.position.y - point.z, point.z - rect.end.y), 0.0)
	return sqrt(dx * dx + dz * dz)


# @AI:FN <=main_input.gd select/delete/split/cross/replace, ground_probe.gd deck probe, road_pick_target.gd, arm_pick.gd ; centreline pick with asphalt allowance
# @AI:VAR height: NAN = every deck ; a number = only the deck at that height
# @AI:WHY hash prefilter: O(E) polyline scans per click do not scale with a road grid
# @AI:WHY layer gate: an upper deck must not swallow a click aimed at the object below it
# @AI:WHY bounds gate: a 24m cell reaches far past the polyline, the flat AABB rejects it in O(1)
func pick_edge_at(point: Vector3, max_dist: float, height := NAN) -> int:
	if graph == null:
		return -1
	ensure_spatial()
	var best := -1
	var best_d := INF
	for eid in spatial.query_segment(point, point, max_dist):
		if not graph.edges.has(eid):
			continue
		var curve: CurveSample = edge_curves.get(eid)
		if curve == null:
			continue
		var reach := max_dist + graph.edges[eid].width * 0.5
		var bound := flat_rect_distance(point, curve.flat_bounds())
		if bound > reach + PICK_BOUND_MARGIN or bound >= best_d + PICK_BOUND_MARGIN:
			continue
		var metrics := RoadCurveFrames.pick_metrics(point, curve.points)
		if metrics.x > reach or metrics.x >= best_d:
			continue
		if not is_nan(height) and absf(metrics.y - height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		best_d = metrics.x
		best = eid
	return best


# @AI:BLOCK tags=anchor,pick,grid
# @AI:FN <=paint/mesh_marks.gd:pick_paint_anchor ; nearest face vertex under the cursor, empty when none
# @AI:WHY flat grid: every anchor of every node was scanned with a fresh dictionary per hover frame
# @AI:INVARIANT ties keep the first anchor in paint_anchors iteration order
func pick_paint_anchor(point: Vector3, max_dist: float) -> Dictionary:
	if not _anchor_cache_matches():
		_rebuild_anchor_cache()
	var best := -1
	var best_distance := max_dist
	if max_dist > ANCHOR_CELL:
		for i in _anchor_pos.size():
			var distance := RoadGeometry.flat_distance(point, _anchor_pos[i])
			if distance < best_distance:
				best_distance = distance
				best = i
	else:
		var lo := Vector2i(floori((point.x - max_dist) / ANCHOR_CELL), floori((point.z - max_dist) / ANCHOR_CELL))
		var hi := Vector2i(floori((point.x + max_dist) / ANCHOR_CELL), floori((point.z + max_dist) / ANCHOR_CELL))
		for cx in range(lo.x, hi.x + 1):
			for cz in range(lo.y, hi.y + 1):
				var key := Vector2i(cx, cz)
				if not _anchor_grid.has(key):
					continue
				for i in _anchor_grid[key]:
					var distance := RoadGeometry.flat_distance(point, _anchor_pos[i])
					if distance < best_distance:
						best_distance = distance
						best = i
					elif distance == best_distance and best >= 0 and i < best:
						best = i
	if best < 0:
		return {}
	return {"node": _anchor_node[best], "group": _anchor_group[best], "index": _anchor_index[best], "pos": _anchor_pos[best]}


# @AI:FN <=pick_paint_anchor ; cheap guard: node keys and groups array identities must be unchanged
func _anchor_cache_matches() -> bool:
	if not _anchor_valid or paint_anchors.size() != _anchor_nids.size():
		return false
	var slot := 0
	for nid in paint_anchors:
		if _anchor_nids[slot] != nid or not is_same(_anchor_refs[slot], paint_anchors[nid]):
			return false
		slot += 1
	return true


# @AI:FN <=pick_paint_anchor ; rebuild the flat anchor tables and the XZ grid
func _rebuild_anchor_cache() -> void:
	_anchor_pos.clear()
	_anchor_node.clear()
	_anchor_group.clear()
	_anchor_index.clear()
	_anchor_nids.clear()
	_anchor_refs.clear()
	_anchor_grid.clear()
	for nid in paint_anchors:
		var groups: Array = paint_anchors[nid]
		_anchor_nids.append(nid)
		_anchor_refs.append(groups)
		for group in groups.size():
			var entries: Array = groups[group]
			for index in entries.size():
				var pos: Vector3 = entries[index]["pos"]
				var slot := _anchor_pos.size()
				_anchor_pos.append(pos)
				_anchor_node.append(nid)
				_anchor_group.append(group)
				_anchor_index.append(index)
				var key := Vector2i(floori(pos.x / ANCHOR_CELL), floori(pos.z / ANCHOR_CELL))
				var bucket: PackedInt32Array = _anchor_grid.get(key, PackedInt32Array())
				bucket.append(slot)
				_anchor_grid[key] = bucket
	_anchor_valid = true


# @AI:BLOCK tags=spatial,pick,index
# @AI:FN <=road_mesh_builder._finish_rebuild ; the next query reinserts only these edges
func mark_spatial_stale(eids: PackedInt32Array) -> void:
	for eid in eids:
		spatial_stale[eid] = true


# @AI:FN <=query_edges_near_segment, pick_edge_at ; refresh lazily, full or per stale edge
# @AI:WHY incremental: a clicked connector used to re-rasterise every polyline in the network
func ensure_spatial() -> void:
	if spatial_dirty:
		spatial_dirty = false
		spatial_stale.clear()
		spatial.clear()
		for eid in edge_curves:
			if not graph.edges.has(eid):
				continue
			var curve: CurveSample = edge_curves[eid]
			spatial.insert(eid, curve.points, graph.edges[eid].width * 0.5 + SPATIAL_PAD)
		return
	if spatial_stale.is_empty():
		return
	var stale := spatial_stale
	spatial_stale = {}
	for eid in stale:
		if not graph.edges.has(eid) or not edge_curves.has(eid):
			spatial.remove(eid)
			continue
		var curve: CurveSample = edge_curves[eid]
		spatial.insert(eid, curve.points, graph.edges[eid].width * 0.5 + SPATIAL_PAD)


# @AI:BLOCK tags=marking.zone,stop.solid,dash.advance
# @AI:FN <=_build_edge_markings, paint/mesh_marks.gd:_build_marking_highlight ; painted arc-length window
func marking_span(curve: CurveSample, edge: RoadEdge) -> Vector2:
	# @AI:WHY ramp port: no zebra or stop-line pad, the patch owns the marking continuation at the port
	var pad_a := 0.0 if is_ramp_node(curve.a) else MeshMarkingRules.marking_pad(snap_degree(curve.a), edge.get_crosswalk_length(edge.b == curve.a))
	var pad_b := 0.0 if is_ramp_node(curve.b) else MeshMarkingRules.marking_pad(snap_degree(curve.b), edge.get_crosswalk_length(edge.b == curve.b))
	var s0 := curve.trim_a + pad_a
	var s1 := curve.total - curve.trim_b - pad_b
	return Vector2(s0, s1)


# @AI:FN <=_draw_transition_mark ; dash metres already elapsed when the road reaches the node face
# @AI:INVARIANT matches draw_dashed_boundary: dashes begin at s0 + zone_a, face sits one pad past s1
# @AI:WHY continuation: a seam must start in the same dash/gap phase as the road it extends
func road_dash_advance(edge: RoadEdge, edge_id: int, at_a: bool, slot: int) -> float:
	var curve: CurveSample = edge_curves.get(edge_id)
	if curve == null:
		return 0.0
	var span := marking_span(curve, edge)
	var deg_a := snap_degree(curve.a)
	var zone_a := 0.0
	if slot > 0:
		zone_a = MeshMarkingRules.stop_solid_zone(deg_a, boundary_approach(edge, slot, false), edge.stop_solid, span.y - span.x)
	var dash_from := span.x + zone_a
	if at_a:
		return curve.trim_a - dash_from
	return curve.total - curve.trim_b - dash_from


# @AI:FN <=_build_edge_markings ; true when this node paints a seam band over the joint
# @AI:WHY the band repaints the joint in phase: a solid stub there would break the gap
func seam_has_transition(info: Dictionary[int, NodeInfo], nid: int) -> bool:
	var node: NodeInfo = info.get(nid)
	return node != null and node.transition_length > 0.0



# @AI:BLOCK tags=marking.style,palette,form,slot
# @AI:FN <=_paint_marking, stop lines, transitions ; colour index -> paint builder
# @AI:FN <=markings/crosswalk/custom paint ; colour -> shared layer builder
# @AI:SCHEMA painters: RoadEdge.MarkingColor -> SurfaceBuilder
func paint_builder(painters: Dictionary[int, SurfaceBuilder], color: int) -> SurfaceBuilder:
	return painters.get(color, painters[RoadEdge.MarkingColor.WHITE])


# @AI:FN <=_build_edge_markings, _arm_marking_specs, _arm_anchor_specs ; AUTO form/colour/pattern of one boundary
# @AI:WHY single source: MarkingCatalog.auto_boundary keeps road paint, junction seams and HUD labels aligned
func auto_boundary(edge: RoadEdge, lane_index: int) -> Vector3i:
	return MarkingCatalog.auto_boundary(edge.lane_group.lanes, lane_index)


# @AI:FN <=_arm_marking_specs, _arm_anchor_specs ; centre pairing needs opposing road lanes
# @AI:WHY median edges are white edge lines: pairing them as centre would join the yellow line
func boundary_is_centre(edge: RoadEdge, lane_index: int) -> bool:
	var left := edge.lane_group.lanes[lane_index - 1]
	var right := edge.lane_group.lanes[lane_index]
	if Lane.is_median(left.kind) or Lane.is_median(right.kind):
		return false
	return left.forward != right.forward


# @AI:FN <=_paint_marking ; AUTO colour follows the slot role, explicit colour always wins
func slot_color(edge: RoadEdge, slot: int, auto_color: int) -> int:
	var color := edge.get_marking_color(slot)
	if color != RoadEdge.MarkingColor.AUTO:
		return color
	return auto_color


# @AI:FN <=_build_edge_markings ; true when an adjacent lane drives toward this end
# @AI:WHY a end approach = forward lanes, b end approach = reverse lanes: matches right-hand traffic
func boundary_approach(edge: RoadEdge, lane_index: int, at_b: bool) -> bool:
	var lanes := edge.lane_group.lanes
	var neighbors: PackedInt32Array = [lane_index - 1, lane_index]
	for i in neighbors:
		if i < 0 or i >= lanes.size():
			continue
		if lanes[i].forward != at_b:
			return true
	return false


# @AI:FN <=_paint_marking ; dashed boundary with approach zones + node stubs
func draw_dashed_boundary(boundary: float, s0: float, s1: float, curve: CurveSample, painter: SurfaceBuilder, width: float, dash_len: float, dash_period: float, a_deg: int, b_deg: int, solid_len: float, approach_a: bool, approach_b: bool, seam_a := false, seam_b := false) -> void:
	var zone_a := MeshMarkingRules.stop_solid_zone(a_deg, approach_a, solid_len, s1 - s0)
	var zone_b := MeshMarkingRules.stop_solid_zone(b_deg, approach_b, solid_len, s1 - s0)
	var dash_from := s0 + zone_a
	var dash_to := s1 - zone_b
	if dash_to - dash_from > MIN_MARKING_SEGMENT:
		draw_offset_line(boundary, dash_from, dash_to, curve, painter, width, true, dash_len, dash_period)
	if zone_a > MIN_MARKING_SEGMENT:
		draw_offset_line(boundary, s0, s0 + zone_a, curve, painter, width, false, 0.0, 0.0)
	if zone_b > MIN_MARKING_SEGMENT:
		draw_offset_line(boundary, s1 - zone_b, s1, curve, painter, width, false, 0.0, 0.0)
	# @AI:WHY solid stubs hide the dash-phase reset at node joints, but a seam band repaints it
	if a_deg == DEGREE_PASS_THROUGH and not seam_a:
		draw_offset_line(boundary, s0, minf(s1, s0 + SOLID_STUB), curve, painter, width, false, 0.0, 0.0)
	if b_deg == DEGREE_PASS_THROUGH and not seam_b:
		draw_offset_line(boundary, maxf(s0, s1 - SOLID_STUB), s1, curve, painter, width, false, 0.0, 0.0)


# @AI:FN <=_build_edge_markings ; offset polyline + solid/dashed dispatch
# @AI:WHY end dirs only when the clip reaches the real curve end: avoids kinks at trims
# @AI:VAR clipped/offsets: optional row-shared cache; empty = clip and shift here
func draw_offset_line(
	offset: float, 
	s0: float, s1: float, 
	curve: CurveSample, 
	builder: SurfaceBuilder,
	width: float, 
	dashed: bool, dash_len: float, dash_period: float, 
	clipped := PackedVector3Array(), 
	offsets := PackedFloat64Array()
) -> void:
	var line_points := marking_points(offset, s0, s1, curve, clipped, offsets)
	if line_points.size() < 2:
		return
	if dashed and dash_len > 0.0:
		MeshRibbon.draw_dashed_polyline(builder, line_points, width, dash_len, dash_period)
	else:
		MeshRibbon.draw_solid_polyline(builder, line_points, width)


# 匝道补片与路段共用标线轨迹，保证带坡度、偏移的曲线也按实际绘制长度续接虚线。
func marking_points(offset: float, s0: float, s1: float, curve: CurveSample, clipped := PackedVector3Array(), offsets := PackedFloat64Array()) -> PackedVector3Array:
	var pts := clipped
	if pts.is_empty():
		pts = RoadGeometry.clip_curve(curve, s0, s1)
	if pts.size() < 2:
		return PackedVector3Array()
	var start_dir := Vector3.ZERO
	var end_dir := Vector3.ZERO
	if s0 <= END_DIR_TOLERANCE:
		start_dir = curve.start_dir
	if s1 >= curve.total - END_DIR_TOLERANCE:
		end_dir = curve.end_dir
	var line_points := MeshRibbon.offset_points(pts, offset, start_dir, end_dir, curve, s0, offsets)
	if line_points.size() < 2:
		return line_points
	if absf(s0 - curve.trim_a) < RoadGeometry.EPS and is_ramp_node(curve.a):
		line_points[0] = RoadGeometry.point_at_station(curve, s0) + RoadMeshGeometry.face_lateral(curve, s0) * (offset + curve.offset_at(s0))
	if absf(s1 - (curve.total - curve.trim_b)) < RoadGeometry.EPS and is_ramp_node(curve.b):
		line_points[-1] = RoadGeometry.point_at_station(curve, s1) + RoadMeshGeometry.face_lateral(curve, s1) * (offset + curve.offset_at(s1))
	return line_points


# @AI:FN <=tests/test_lane_marking.gd ; delegation kept for the out-of-chain test caller
func offset_points(points: PackedVector3Array, offset: float, start_dir: Vector3, end_dir: Vector3, curve: CurveSample, start_s: float, offsets := PackedFloat64Array()) -> PackedVector3Array:
	return MeshRibbon.offset_points(points, offset, start_dir, end_dir, curve, start_s, offsets)


# @AI:FN <=_build_edge_markings, paint/mesh_marks.gd:_build_lane_highlight, paint/mesh_marks.gd:_highlight_stop_band ; fills one lane band at height y
func build_lane_tint(lane_start: float, lane_end: float, s0: float, s1: float, curve: CurveSample, builder: SurfaceBuilder, y: float = TINT_Y) -> void:
	var clipped := RoadGeometry.clip_curve(curve, s0, s1)
	if clipped.size() < 2:
		return
	var point_offsets := RoadCurveFrames.point_offsets(clipped, s0, curve)
	var left := MeshRibbon.offset_points(clipped, lane_start, Vector3.ZERO, Vector3.ZERO, curve, s0, point_offsets)
	var right := MeshRibbon.offset_points(clipped, lane_end, Vector3.ZERO, Vector3.ZERO, curve, s0, point_offsets)
	var count := mini(left.size(), right.size())
	for i in range(count - 1):
		builder.add_quad(
			RoadGeometry.at_height(left[i], y),
			RoadGeometry.at_height(left[i + 1], y),
			RoadGeometry.at_height(right[i + 1], y),
			RoadGeometry.at_height(right[i], y), UP)


# @AI:BLOCK tags=overlay,bucket,cell,chunk
# @AI:FN <=marking_quad_cells, _paint_arrow_sticker ; bucket holding one world point
# @AI:SYNC SectorGrid.BASE_CELL ; the overlay chunk grid is the sector base cell
# @AI:INVARIANT overlay paint carries band-local uv, so the bucket uv_scale is inert
func overlay_bucket(buckets: Dictionary, at: Vector3) -> SurfaceBuilder:
	var key := Vector2i(floori(at.x / SectorGrid.BASE_CELL), floori(at.z / SectorGrid.BASE_CELL))
	var builder: SurfaceBuilder = buckets.get(key)
	if builder == null:
		builder = SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
		buckets[key] = builder
	return builder


# @AI:FN <=draw_solid_polyline_cells, draw_dashed_polyline_cells ; one quad into the cell of its midpoint
# @AI:INVARIANT the quad is never clipped, a straddling quad belongs to the cell of its centre
func marking_quad_cells(buckets: Dictionary, a: Vector3, b: Vector3, width: float, y: float = MARK_Y) -> void:
	MeshRibbon.marking_quad(overlay_bucket(buckets, (a + b) * 0.5), a, b, width, y)


# @AI:FN <=_build_custom_lines ; solid paint, same quads as _draw_solid_polyline over cell buckets
func draw_solid_polyline_cells(buckets: Dictionary, points: PackedVector3Array, width: float, y: float = MARK_Y) -> void:
	for i in range(points.size() - 1):
		marking_quad_cells(buckets, points[i], points[i + 1], width, y)


# @AI:FN <=_build_custom_lines ; dashed paint, identical dash walk, only the target bucket changes
# @AI:WHY same phase walk: splitting the polyline per cell would restart the dash at every border
func draw_dashed_polyline_cells(buckets: Dictionary, points: PackedVector3Array, width: float, dash_len: float, dash_period: float, y: float = MARK_Y, phase_start := 0.0) -> void:
	if not is_finite(dash_len) or not is_finite(dash_period) or dash_len <= 0.0 or dash_period <= dash_len:
		draw_solid_polyline_cells(buckets, points, width, y)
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
				marking_quad_cells(buckets, p0, p1, width, y)
				t += run
				distance += run
			else:
				var skip := minf(dash_period - phase, seg_len - t)
				if skip <= RoadGeometry.MIN_LENGTH:
					break
				t += skip
				distance += skip


# @AI:FN <=_rebuild_custom_layer, _rebuildarrow_stickers ; publish the per-cell buckets of one overlay
# @AI:WHY dirty instead of clear: a repainted cell keeps its old mesh until the drain swaps it
# @AI:INVARIANT only the cells of the new or the previous bucket set change, every other cell is untouched
func commit_overlay(id: int, buckets: Dictionary) -> void:
	var previous: Dictionary = overlay_cells.get(id, {})
	overlay_cells[id] = buckets
	for cell: Vector2i in previous:
		overlay_dirty[cell] = true
		enqueue_overlay(cell)
	for cell: Vector2i in buckets:
		overlay_dirty[cell] = true
		enqueue_overlay(cell)


# @AI:FN <=commit_overlay ; one base cell joins the queue once
func enqueue_overlay(cell: Vector2i) -> void:
	if overlay_queued.has(cell):
		return
	overlay_queued[cell] = true
	overlay_queue.append(cell)


# @AI:BLOCK tags=slot,highlight
# @AI:FN <=paint/mesh_marks.gd:_build_marking_highlight ; slot -> lateral offset/width/AUTO form and colour of the edge paint
# @AI:INVARIANT mirrors _build_edge_markings: same skip tests, so holes stay unpainted
func slot_geometry(edge: RoadEdge, slot: int, half_width: float) -> SlotGeometry:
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
		offset += MeshMarkingRules.median_line_shift(lane_group.lanes, slot)
		var auto := auto_boundary(edge, slot)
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


# @AI:FN <=paint/mesh_marks.gd:_build_marking_highlight ; padded quad at the hover height
func highlight_quad(builder: SurfaceBuilder, a: Vector3, b: Vector3, width: float) -> void:
	var delta := b - a
	if delta.length() < RoadGeometry.EPS:
		return
	var lat := RoadGeometry.lateral(delta.normalized()) * (width * 0.5)
	var y := MARK_Y + HIGHLIGHT_LIFT
	var p0 := RoadGeometry.at_height(a, y)
	var p1 := RoadGeometry.at_height(b, y)
	builder.add_quad(p0 - lat, p1 - lat, p1 + lat, p0 + lat, UP)
