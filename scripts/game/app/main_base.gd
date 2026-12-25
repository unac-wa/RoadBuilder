class_name RoadBuilderBase
extends MarkerFactory

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part2_foundation|extends=marker_factory.gd|deps=marker_factory.gd,ground_probe.gd,build_snap.gd,build_preview.gd,arm_pick.gd,chain_builder.gd,road_graph.gd,road_defaults.gd,road_edge.gd,lane.gd,road_mesh_builder.gd,road_topology.gd,hud.gd,build_bus.gd,camera_rig.gd,point_hit.gd,arm_handle_data.gd,model/junction_arm_entry.gd,paint_mark.gd,undo_history.gd,sidewalk_prop_builder.gd|callers=view/selection_presenter.gd,view/marking_popup.gd,main_ui.gd,main_input.gd,main.gd|risk=4
#@ai:split=part2/7|next=view/selection_presenter.gd
#@ai:tags=scene,scene.node,camera.node,state,build,build.height,elevation.gate,chain,input.snap,undo,history,autosave,junction.drag,member.drag
# @AI:INVARIANT actions come from ProjectSettings input map
# @AI:INVARIANT first handle drag seeds both manual offsets from current auto controls
# @AI:HAZARD selection ids validated on every graph.changed: deleted ids must not linger
# @AI:INVARIANT arm gizmos exist only for HUD-checked arms of the selected junction (select tool)
# @AI:INVARIANT gizmo consts and marker fields are inherited from marker_factory.gd

# @AI:VAR exported scene tuning; every value below is read at runtime, HUD toggles the live copies
# @AI:VAR pick radii; tuned against marker radii in marker_factory.gd:_setup_markers
@export_group("pick")
@export var node_pick := 2.2
@export var edge_pick := 1.2
@export var handle_pick := 2.6
@export var control_handle_pick := 2.4
@export var guide_pick := 0.9
@export var anchor_pick := 1.2
@export var mark_pick := 0.7
# @AI:VAR merge tool: nearest partner search radius around the clicked node
@export var merge_pick_radius := 3.0
# @AI:VAR gestures: press-to-drag threshold, right drag distance that opens the tool wheel
@export var drag_threshold_px := 4.0
@export var radial_open_threshold_px := 26.0

# @AI:VAR shift constraint: free placements snap to this bearing step around the anchor
@export_group("snap")
@export var angle_snap_step_deg := 15.0
@export var angle_snap_min_length := 2.0

# @AI:VAR autosave: idle delay after the last edit, reserved slot id far from user slots
@export_group("autosave")
@export var autosave_idle_msec := 45000
@export var autosave_slot := 9999

# @AI:VAR build gates: scene defaults, the HUD toggles them at runtime
@export_group("build")
# @AI:WHY preserve on: a new road must not bend the roads it meets; it never gates the short arm absorb
@export var preserve_curves := true
# @AI:VAR auto junction gate: build tool splits crossed roads only while true
@export var auto_junction := true

# @AI:VAR sun shadows: near splits stay tight so curb and median shadows keep their contact
# @AI:INVARIANT shadow range follows the orbit radius, so a wide overview keeps shadows instead of clipping them at a fixed 850 m
const SUN_SHADOW_DISTANCE := 850.0
const SUN_SHADOW_DISTANCE_PER_ZOOM := 1.5
const SUN_SHADOW_DISTANCE_MAX := 2200.0
var graphics_shadow_distance_limit := SUN_SHADOW_DISTANCE_MAX
# @AI:WHY hysteresis: refitting the splits on every millimetre of wheel zoom would flicker for no visible gain
const SUN_SHADOW_DISTANCE_STEP := 40.0

# @AI:VAR ground plane span, authored in main.tscn: only the ground shader tiling still reads it here
const GROUND_SIZE := 900.0

# @AI:VAR junction paint reach: paint owned by a junction may sit this far past the edge end
const JUNCTION_PAINT_MARGIN := 4.0

# @AI:VAR dragged bezier end; A/B name the two control points
enum HandleId {
	NONE,
	A,
	B,
}

# @AI:VAR autosave slot label; the slot id and delay are exported scene tuning
const AUTOSAVE_BASE := "自动保存"


# @AI:INVARIANT drag session record is arm_pick.gd:ArmDrag; it mirrors _sync_builder_dragging


# @AI:VAR scene nodes authored in main.tscn; bound by @onready before _ready runs
@onready var graph: RoadGraph = %RoadGraph
@onready var builder: RoadMeshBuilder = %RoadMeshBuilder
@onready var hud: RoadHUD = %HUD
# @AI:VAR camera rig authored in main.tscn: the Camera3D child carries fov/near/far, target/distance are exported
@onready var camera_rig: CameraRig = %CameraRig

# @AI:VAR sun light from main.tscn: kept for the zoom adaptive shadow range in _sync_shadow_range
@onready var _sun: DirectionalLight3D = $Sun

# @AI:VAR undo/redo history: one transaction per click, one merged step per slider drag
var _history := UndoHistory.new()
@onready var _bridge_preview := preload("res://scripts/game/app/build/bridge_preview.gd").new()
@onready var _buildings := preload("res://scripts/building/building_tool.gd").new()

# @AI:VAR unsaved flag: set by graph changes, cleared by a manual or automatic save
var _has_unsaved := false
var _dirty_at_msec := 0
# @AI:VAR last autosave clock text, empty until the first autosave lands
var _autosave_stamp := ""

# @AI:VAR defaults applied to new edges and shown when nothing is selected
var _road_defaults := RoadDefaults.new()

# @AI:VAR eyedropper framework: target registry + last absorbed snapshot
var _eyedropper: EyedropperTool

# @AI:VAR absorbed road template: build mode copies it for every new edge
var _road_template: RoadEdge = null
# @AI:VAR cached default bridge-preview template: width and sidewalks refreshed from _road_defaults per use
var _preview_default_edge: RoadEdge = null

# @AI:VAR build mode + constraints: every click path reads these two
var _build_mode: int = BuildMode.Kind.STRAIGHT
var _build_constraints := BuildConstraint.new()

# @AI:VAR build heights: elevation of the next leg start/end, edited in the build bar
var _build_height_a := 0.0
var _build_height_b := 0.0

# @AI:VAR curve picks: staged clicks; ARC uses 3, COMPLEX uses 4, nothing is built before the last
# @AI:INVARIANT empty means no staged curve: a cancel or a commit must clear it
var _curve_points := PackedVector3Array()

# @AI:VAR transition first arm: empty = waiting for the first end pick
# @AI:SCHEMA _transition_first: node:int ; group:int ; index:int ; pos:Vector3
var _transition_first: Dictionary = {}

# @AI:VAR build bar preset: template edge built once, then copied by every new road
var _build_preset: RoadPreset = null
var _preset_edge: RoadEdge = null

# @AI:VAR replace sub-mode of the line tool: preset applied per click or per box drag
var _replace_active := false
var _replace_keep_width := true
var _replace_preset: RoadPreset = null
var _replace_rect_from := Vector3.INF

# @AI:VAR curved preview: pooled planes laid along the sampled cubic
var _preview_segments: Array[MeshInstance3D] = []
var _segment_materials: Array[ShaderMaterial] = []

# @AI:VAR graph surgery shared by auto junction, split tool and cross tool
var _topology: RoadTopology
# @AI:VAR cached chain tool: inputs refreshed on every _chain_tool call, no build state survives inside
var _chain_tool_instance: ChainBuilder = null

# @AI:VAR interaction state; _chain_anchor = continuous-build anchor node
# @AI:WHY default SELECT: entering the app must never create geometry by a stray click
var _tool: int = RoadHUD.Tool.SELECT
var _chain_anchor := -1
# @AI:VAR pending road split: the first build click only previews, the confirming click splits
var _chain_pending_edge := -1
var _chain_pending_point := Vector3.ZERO
var _selected_node := -1
var _selected_edge := -1
var _selected_lane := -1
var _lane_active := false
var _lock_width := false
var _insert_position := RoadHUD.InsertPos.BELOW
var _auto_pause := false
var _handles_visible := true
var _batch := preload("res://scripts/game/app/road_selection.gd").new()
@onready var _road_overlay := preload("res://scripts/game/app/gizmo/road_edit_overlay.gd").new()
# @AI:VAR drag mirror: the setter keeps builder.set_dragging in step with every input branch
# @AI:WHY setter instead of call sites: main.gd clears this from four unrelated handlers
var _dragging: bool = false:
	set(value):
		_dragging = value
		_sync_builder_dragging()

# @AI:VAR node merge tool first pick; -1 = waiting for the first node
var _node_merge_first := -1

# @AI:VAR line tool first vertex; empty = waiting for the first pick
# @AI:SCHEMA _line_first: node:int ; group:int ; index:int ; pos:Vector3
var _line_first: Dictionary = {}

# @AI:VAR paint owning the open quick editor; null = popup closed
var _popup_mark: PaintMark = null

# @AI:VAR line tool form: link style written by the HUD dropdown (index == MarkingForm)
var _line_form: int = RoadEdge.MarkingForm.SOLID
var _line_pattern: int = RoadEdge.MarkingPattern.AUTO
var _line_color: int = RoadEdge.MarkingColor.AUTO

# @AI:VAR node drag grab offset: the node keeps its grabbed point under the cursor
var _drag_grab := Vector3.ZERO

# @AI:VAR junction drag state: _drag_member = physical node picked for a whole junction drag
# @AI:VAR _dragging_member = junction member button being dragged, _member_grab keeps the node under the cursor
var _drag_member := -1
var _dragging_member := -1
var _member_grab := Vector3.ZERO
var _shape_history_open := false

# @AI:VAR press pixel + threshold: a click that selects a node must not nudge it
var _press_px := Vector2.ZERO
var _drag_started: bool = false:
	set(value):
		_drag_started = value
		_sync_builder_dragging()

# @AI:VAR hover throttle: the pick pass runs only after input, a camera move or a graph edit
var _hover_dirty := true
var _hover_px := Vector2.INF
# @AI:VAR last frame's camera pose: a difference means the view is gliding, so the hover pass stands down
var _hover_cam_seen := Transform3D()
var _hover_view := Vector2.ZERO
var _hover_shift := false

# @AI:VAR radial wheel state: press anchor, pending right click, wheel already shown
var _radial_anchor := Vector2.ZERO
var _radial_pending := false
var _radial_shown := false

# @AI:VAR bezier handle drag; marker nodes themselves live in marker_factory.gd
var _dragging_handle: int = HandleId.NONE:
	set(value):
		_dragging_handle = value
		_sync_builder_dragging()

# @AI:VAR junction arm gizmos: checked arms in the HUD own one slide arrow each
var _selected_arms: PackedInt32Array = []
var _arm_handles: Array[Node3D] = []
var _arm_handle_data: Array[ArmHandleData] = []
var _dragging_arm := ArmPick.ArmDrag.new()


# @AI:BLOCK tags=world,setup,scene.node,ground
# @AI:FN called from main.gd:_ready only; the ground plane and the camera come from main.tscn
func _setup_ground() -> void:
	# @AI:VAR ground plane is scene authored; only its tiling material is built here
	var ground_mat := ProceduralTextures.ground_material()
	# @AI:WHY tile_uv_scale: one texture tile per GROUND_TILE_METRES keeps the asphalt scale independent of the plane span
	ground_mat.set_shader_parameter(&"tile_uv_scale", GROUND_SIZE / ProceduralTextures.GROUND_TILE_METRES)
	$Ground.material_override = ground_mat


# @AI:FN <=main.gd:_process ; widen the shadow range with the orbit radius
# @AI:WHY a frozen SUN_SHADOW_DISTANCE would clip the casters away as soon as the camera zooms past it, which pops every shadow at once
func _sync_shadow_range() -> void:
	if _sun == null or camera_rig == null:
		return
	var limit := maxf(graphics_shadow_distance_limit, 64.0)
	var minimum := minf(SUN_SHADOW_DISTANCE, limit)
	var want := clampf(camera_rig.distance * SUN_SHADOW_DISTANCE_PER_ZOOM, minimum, limit)
	if absf(want - _sun.directional_shadow_max_distance) < SUN_SHADOW_DISTANCE_STEP:
		return
	_sun.directional_shadow_max_distance = want


# @AI:FN graphics settings API ; the live zoom fit remains bounded by this user-selected distance
func set_graphics_shadow_distance_limit(distance_m: float) -> void:
	graphics_shadow_distance_limit = maxf(distance_m, 64.0)
	if _sun == null or camera_rig == null:
		return
	var minimum := minf(SUN_SHADOW_DISTANCE, graphics_shadow_distance_limit)
	_sun.directional_shadow_max_distance = clampf(
		camera_rig.distance * SUN_SHADOW_DISTANCE_PER_ZOOM,
		minimum,
		graphics_shadow_distance_limit
	)


# @AI:BLOCK tags=demo,graph.fixture
# @AI:FN demo topology: 4-way cross + T junction + 3-bend chain + curve chain
# @AI:WHY lane overrides on south edge: proves per-lane type rendering without user input
func _create_demo_network() -> void:
	var north := graph.add_node(Vector3(0.0, 0.0, -45.0))
	var center := graph.add_node(Vector3(0.0, 0.0, 0.0))
	var south := graph.add_node(Vector3(0.0, 0.0, 45.0))
	var west_t := graph.add_node(Vector3(-45.0, 0.0, 0.0))
	var west_n := graph.add_node(Vector3(-45.0, 0.0, -35.0))
	var west_s := graph.add_node(Vector3(-45.0, 0.0, 35.0))
	var east := graph.add_node(Vector3(45.0, 0.0, 0.0))
	var bend_a := graph.add_node(Vector3(80.0, 0.0, 10.0))
	var bend_b := graph.add_node(Vector3(70.0, 0.0, 50.0))
	var curve_a := graph.add_node(Vector3(-25.0, 0.0, -70.0))
	var curve_b := graph.add_node(Vector3(-55.0, 0.0, -70.0))
	var curve_c := graph.add_node(Vector3(-70.0, 0.0, -45.0))
	# @AI:VAR add_edge deep-copies the lane group so per-edge edits stay isolated
	var north_edge := graph.add_edge(north, center, _road_defaults)
	graph.add_edge(center, south, _road_defaults)
	graph.add_edge(west_t, center, _road_defaults)
	graph.add_edge(center, east, _road_defaults)
	graph.add_edge(west_n, west_t, _road_defaults)
	graph.add_edge(west_t, west_s, _road_defaults)
	graph.add_edge(east, bend_a, _road_defaults)
	graph.add_edge(bend_a, bend_b, _road_defaults)
	graph.add_edge(north, curve_a, _road_defaults)
	graph.add_edge(curve_a, curve_b, _road_defaults)
	graph.add_edge(curve_b, curve_c, _road_defaults)
	var south_edge := graph.edge_between(center, south)
	if south_edge != -1:
		var last_lane := graph.edges[south_edge].lane_group.lane_count() - 1
		graph.set_lane_kind(south_edge, 0, Lane.Kind.BUS)
		graph.set_lane_kind(south_edge, last_lane, Lane.Kind.BIKE)
		graph.set_lane_kind(north_edge, last_lane, Lane.Kind.BIKE)


# @AI:FN <=_update_info node/none branches, _ready ; push shared default params
# @AI:WHY preset wins over template: the bar card is the newest explicit choice
func _push_default_params() -> void:
	if _preset_edge != null:
		hud.set_values(_preset_edge.width, _preset_edge.sidewalk_left, _preset_edge.sidewalk_right)
		hud.set_stop_solid_length(_preset_edge.stop_solid)
		return
	if _road_template != null:
		hud.set_values(_road_template.width, _road_template.sidewalk_left, _road_template.sidewalk_right)
		hud.set_stop_solid_length(_road_template.stop_solid)
		return
	hud.set_values(_road_defaults.width, _road_defaults.sidewalk_left, _road_defaults.sidewalk_right)
	hud.set_stop_solid_length(_road_defaults.stop_solid)


# @AI:FN <=_on_clear_requested, right-click/Esc cancel, delete paths ; drop all selection
func _clear_selection() -> void:
	_batch.ids.clear()
	_lane_active = false
	_road_overlay.clear()
	_selected_node = -1
	_selected_edge = -1
	_selected_lane = -1
	_selected_arms.clear()
	_dragging_arm.clear()
	_drag_member = -1
	_dragging_member = -1
	_member_grab = Vector3.ZERO
	_node_merge_first = -1
	_line_first = {}
	_popup_mark = null
	if builder != null:
		builder.set_pending_anchor({})
	if hud != null:
		hud.close_marking_popup()
		hud.highlight_marking_row(0)


# @AI:BLOCK tags=history,undo,redo,hud.sync
# @AI:FN <=main.gd every history write, main_ui.gd clear/load ; buttons mirror the stacks
# @AI:WHY lives in part1: part2 and part3 both need it, a base class cannot call subclass helpers
func _sync_history_buttons() -> void:
	if hud != null:
		hud.set_history_state(_history.can_undo(), _history.can_redo())


# @AI:FN <=every graph write in parts 2..7 ; one transaction per user edit
# @AI:WHY no graph arg: every caller edits the same graph, the pair keeps the tag the only variable
func _begin_edit() -> void:
	_history.begin(graph)


# @AI:FN <=every graph write in parts 2..7 ; tag names the undo step
func _end_edit(tag: String) -> void:
	_history.commit(graph, tag)
	_sync_history_buttons()


func _cancel_active_shape_edit() -> void:
	pass


# @AI:BLOCK tags=handlers,lane,marking
# @AI:FN <=hud.lane_hovered ; -1 clears the cyan band
func _on_lane_hovered(index: int) -> void:
	if builder != null:
		builder.set_hover_lane(index)


# @AI:FN <=hud.marking_hovered ; 0 clears the cyan band
func _on_marking_hovered(slot: int) -> void:
	if builder != null:
		builder.set_hover_marking(slot)


# @AI:FN <=hud.lane_selected ; HUD already shows the lane; only cache index here
func _on_lane_selected(index: int) -> void:
	_lane_active = true
	_selected_lane = index
	_sync_lane_highlight()


# @AI:FN <=lane select/add/remove/reverse/clear ; persistent 3D band follows the HUD lane
func _sync_lane_highlight() -> void:
	if builder != null:
		builder.set_selected_lane(_selected_lane if _lane_active else -1)


# @AI:FN <=hud.lane_forward_changed -> RoadGraph.set_lane_forward
func _on_lane_forward_changed(index: int, forward: bool) -> void:
	if not _lanes_compatible(index):
		return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		graph.set_lane_forward(id, index, forward)
	_end_edit("lane.forward")
	_push_lanes()


# @AI:FN <=hud.lane_width_changed -> RoadGraph.set_lane_width ; locked width follows delta
func _on_lane_width_changed(index: int, width: float) -> void:
	_edit_lane_shape(index, -1, width)


func _on_lane_kind_changed(index: int, kind: int) -> void:
	_edit_lane_shape(index, kind, NAN)


func _edit_lane_shape(index: int, kind: int, width: float) -> void:
	if not graph.edges.has(_selected_edge):
		return
	if not _lanes_compatible(index):
		return
	var ids := _batch.targets(_selected_edge)
	_begin_edit()
	for id in ids:
		var lane := graph.edges[id].lane_group.lanes[index]
		var next_kind := lane.kind if kind < 0 else kind
		var next_width := lane.width if is_nan(width) else width
		graph.edit_lane_shape(id, index, next_kind, next_width, _lock_width)
	_end_edit("lane.shape")
	_push_lanes()


func _lanes_compatible(index: int) -> bool:
	if not graph.edges.has(_selected_edge) or index < 0:
		return false
	for id in _batch.targets(_selected_edge):
		if not graph.edges.has(id) or index >= graph.edges[id].lane_group.lane_count():
			hud.set_info("所选路段的车道数量不同，缺少第 %d 条车道" % (index + 1))
			_push_lanes()
			return false
	return true


func _push_lanes() -> void:
	if graph.edges.has(_selected_edge):
		var edge := graph.edges[_selected_edge]
		hud.set_lanes(edge.lane_group.copy(), _selected_lane)
		hud.set_road_width(edge.width)
		HudSurfaceBus.mixed_fields_changed.emit(_batch.mixed_fields(graph, _selected_edge))


func _reorder_lane(source: int, target: int) -> void:
	if not graph.edges.has(_selected_edge) or source == target:
		return
	var count := graph.edges[_selected_edge].lane_group.lane_count()
	if mini(source, target) < 0 or maxi(source, target) >= count:
		return
	for id in _batch.targets(_selected_edge):
		if graph.edges[id].lane_group.lane_count() != count:
			hud.set_info("车道数量不同，无法同时调整排列")
			_push_lanes()
			return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		graph.reorder_lane(id, source, target)
	_end_edit("lane.order")
	_on_lane_selected(target)
	_push_lanes()


func _open_lane_markings(index: int) -> void:
	_on_lane_selected(index)
	hud.open_section(RoadHUD.Tab.MARKINGS)


# @AI:FN <=hud.lane_setback_changed -> RoadGraph.set_lane_setback ; manual stop-line retreat
func _on_lane_setback_changed(index: int, value: float) -> void:
	if not _lanes_compatible(index):
		return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		graph.set_lane_setback(id, index, value)
	_end_edit("edit.setback")


# @AI:FN <=hud.lane_arrow_changed -> RoadGraph.set_lane_arrow ; guidance arrow shape
func _on_lane_arrow_changed(index: int, arrow: int) -> void:
	if not _lanes_compatible(index):
		return
	_begin_edit()
	var seeds: Array[Vector2i] = []
	for id in _batch.targets(_selected_edge):
		graph.set_lane_arrow(id, index, arrow)
		seeds.append(Vector2i(id, index))
	_propagate_guide_arrows_upstream(seeds)
	_end_edit("lane.arrow")


# @AI:BLOCK tags=guide.propagation,lane.arrow,transition
# @AI:VAR reverse propagation re-entry lock: arrow writes during the walk never start a second walk
var _guide_propagating := false


# @AI:FN <=_on_lane_arrow_changed, main_ui.gd:_guide_pick_click, main.gd:_on_junction_guide_clear_requested
# @AI:INVARIANT only deg-2 transition nodes are walked: a junction of degree > 2 stops the chain
# @AI:WHY visited keys (node, in_edge, in_lane): one lane appears once per end, never twice
func _propagate_guide_arrows_upstream(seeds: Array[Vector2i]) -> void:
	if _guide_propagating or seeds.is_empty() or graph == null:
		return
	_guide_propagating = true
	var visited: Dictionary[Vector3i, bool] = {}
	var frontier: Array[Vector2i] = seeds.duplicate()
	var guard := 0
	while not frontier.is_empty() and guard < 512:
		guard += 1
		var current: Vector2i = frontier.pop_back()
		if not graph.edges.has(current.x):
			continue
		var edge: RoadEdge = graph.edges[current.x]
		for nid in [edge.a, edge.b]:
			if not graph.nodes.has(nid) or graph.degree(nid) != 2:
				continue
			var design: JunctionDesign = graph.get_junction_design(nid)
			if design == null:
				continue
			for row in design.guide_overrides:
				if int(row.z) != current.x or int(row.w) != current.y:
					continue
				var key := Vector3i(nid, int(row.x), int(row.y))
				if visited.has(key):
					continue
				visited[key] = true
				_refresh_guide_lane_arrow(nid, int(row.x), int(row.y))
				frontier.append(Vector2i(int(row.x), int(row.y)))
	_guide_propagating = false


# @AI:FN <=_propagate_guide_arrows_upstream ; empty here, main_ui.gd recomputes from the target lane
func _refresh_guide_lane_arrow(_nid: int, _in_edge: int, _in_lane: int) -> void:
	pass


# @AI:FN <=hud.lane_arrow_size_changed -> RoadGraph.set_lane_arrow_size ; manual size class
func _on_lane_arrow_size_changed(index: int, size: int) -> void:
	if not _lanes_compatible(index):
		return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		graph.set_lane_arrow_size(id, index, size)
	_end_edit("edit.arrow_size")


# @AI:FN <=hud.lane_group_reverse_requested -> RoadGraph.reverse_lane_group ; mirror the stack
# @AI:WHY resync the lane mirror here: the HUD owns a copy, a graph-only flip leaves it stale
func _on_lane_group_reverse_requested() -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.reverse")
		return
	for id in _batch.targets(_selected_edge):
		graph.reverse_lane_group(id)
	if graph.edges.has(_selected_edge):
		var edge := graph.edges[_selected_edge]
		var group := edge.lane_group
		var count := group.lane_count()
		if count == 0:
			_selected_lane = -1
		elif _selected_lane >= 0:
			# @AI:WHY mirrored index: the selected lane moved to the opposite end of the stack
			_selected_lane = count - 1 - mini(_selected_lane, count - 1)
		hud.set_lanes(group.copy(), _selected_lane)
		_sync_lane_highlight()
		hud.set_bike_setbacks(edge.bike_setback_left, edge.bike_setback_right)
		# @AI:WHY re-mirrored maps: the slot rows must show the paint that moved with its lane
		hud.set_markings(edge.marking_forms.duplicate(), edge.marking_patterns.duplicate(), edge.marking_colors.duplicate(), count, graph.junction_degree(edge.a) >= 3, graph.junction_degree(edge.b) >= 3)
	_end_edit("lane.reverse")


# @AI:FN <=hud.bike_setback_changed -> RoadGraph.set_bike_setback ; side strip retreat
func _on_bike_setback_changed(left: bool, value: float) -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("bike.setback")
		return
	graph.set_bike_setback(_selected_edge, left, value)
	_end_edit("bike.setback")


# @AI:FN <=hud.lane_speed_changed -> RoadGraph.set_lane_speed ; 0 = no limit
func _on_lane_speed_changed(index: int, speed: int) -> void:
	if not _lanes_compatible(index):
		return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		graph.set_lane_speed(id, index, speed)
	_end_edit("edit.speed")


# @AI:FN <=hud.lane_speeds_changed -> RoadGraph.set_lane_speeds ; whole group mode
func _on_lane_speeds_changed(speeds: PackedInt32Array) -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.speeds")
		return
	for id in _batch.targets(_selected_edge):
		var limits := speeds.duplicate()
		limits.resize(graph.edges[id].lane_group.lane_count())
		if not speeds.is_empty() and limits.size() != speeds.size():
			limits.fill(speeds[0])
		graph.set_lane_speeds(id, limits)
	_end_edit("lane.speeds")


# @AI:FN <=hud.lane_offset_changed -> RoadGraph.set_lane_offset
func _on_lane_offset_changed(value: float) -> void:
	if not graph.edges.has(_selected_edge):
		return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		graph.set_lane_offset(id, value)
	_end_edit("edit.offset")
	hud.set_lane_offset(value)
	HudSurfaceBus.mixed_fields_changed.emit(_batch.mixed_fields(graph, _selected_edge))



# @AI:FN <=lane ops ; locked road width follows the lane delta exactly
# @AI:WHY additive: margins outside the lanes must survive every lane edit
func _apply_lane_width_delta(edge_id: int, edge: RoadEdge, delta: float) -> void:
	if not _lock_width or is_zero_approx(delta):
		return
	Log.debug("locked road width follows lane delta=%.3f edge_width=%.3f" % [delta, edge.width], "main_base", "_apply_lane_width_delta")
	graph.set_edge_param(edge_id, RoadEdge.Param.WIDTH, edge.width + delta)


# @AI:FN <=hud.marking_form_changed -> RoadGraph.set_marking_form
func _on_marking_form_changed(slot: int, form: int) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_end_edit("marking.form")
		return
	if slot > 0 and not _lanes_compatible(slot):
		_history.cancel()
		return
	for id in _batch.targets(_selected_edge):
		graph.set_marking_form(id, slot, form)
	_end_edit("marking.form")


# @AI:FN <=hud.marking_pattern_changed -> RoadGraph.set_marking_pattern
func _on_marking_pattern_changed(slot: int, pattern: int) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_end_edit("marking.pattern")
		return
	if slot > 0 and not _lanes_compatible(slot):
		_history.cancel()
		return
	for id in _batch.targets(_selected_edge):
		graph.set_marking_pattern(id, slot, pattern)
	_end_edit("marking.pattern")


# @AI:FN <=hud.marking_color_changed -> RoadGraph.set_marking_color
func _on_marking_color_changed(slot: int, color: int) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_end_edit("marking.color")
		return
	if slot > 0 and not _lanes_compatible(slot):
		_history.cancel()
		return
	for id in _batch.targets(_selected_edge):
		graph.set_marking_color(id, slot, color)
	_end_edit("marking.color")


# @AI:FN <=hud.line_form_changed ; the next picked pair uses this form
func _on_line_form_changed(form: int) -> void:
	_line_form = form


# @AI:FN <=hud.line_pattern_changed ; combination applied to the next painted link
func _on_line_pattern_changed(pattern: int) -> void:
	_line_pattern = pattern


# @AI:FN <=hud.line_color_changed ; AUTO keeps white, yellow follows the anchor tint
func _on_line_color_changed(color: int) -> void:
	_line_color = color


# @AI:FN <=hud.line_curve_changed ; percent slider -> builder chord fraction
func _on_line_curve_changed(percent: float) -> void:
	if builder != null:
		builder.set_custom_line_curve_ratio(RoadMeshBuilder.curve_ratio_from_percent(percent))
	# @AI:WHY mirror: the popup slider and the top slider share one ratio
	hud.set_line_curve(percent)


# @AI:FN <=hud.junction_arm_offset_changed ; writes one edge end at the selected node
func _on_junction_arm_offset_changed(edge_id: int, at_b: bool, lateral: float, slide: float) -> void:
	_begin_edit()
	if not graph.edges.has(edge_id):
		_end_edit("arm.offset")
		return
	graph.set_edge_end_offset(edge_id, at_b, lateral, slide)
	_end_edit("arm.offset")


# @AI:BLOCK tags=mapping,slot
# @AI:FN <=_process, _open_marking_popup ; HUD row index matching a hovered/popup paint
func _marking_slot_for_row(mark: PaintMark) -> int:
	if mark == null:
		return 0
	if mark.kind == PaintMark.Kind.TRANSITION:
		if mark.edge_a == _selected_edge:
			return mark.slot_a
		if mark.edge_b == _selected_edge:
			return mark.slot_b
		return 0
	if mark.edge != _selected_edge:
		return 0
	return mark.slot


# @AI:FN <=_paint_owner_node ; node of a link's first vertex, -1 when the link is gone
func _custom_marking_node(id: int) -> int:
	for link in graph.custom_markings:
		if int(link["id"]) == id:
			return int(link["a"].get("node", -1))
	return -1


# @AI:FN <=_junction_marking_key_for, _build_junction_markings ; true when the edge ends at the node
func _edge_touches_node(edge_id: int, nid: int) -> bool:
	if not graph.edges.has(edge_id):
		return false
	var edge := graph.edges[edge_id]
	return edge.a == nid or edge.b == nid


# @AI:FN <=_build_junction_markings ; =>MarkingRowKey.crosswalk
func _junction_crosswalk_key(edge_id: int, slot: int) -> String:
	return MarkingRowKey.crosswalk(edge_id, slot)


# @AI:FN <=crosswalk handlers, main_ui.gd junction handlers ; "x:<edge>:<slot>" -> [edge, slot]
# @AI:INVARIANT empty array when the key is malformed: callers skip the write
func _parse_crosswalk_key(key: String) -> PackedInt32Array:
	return MarkingRowKey.parse(key, MarkingRowKey.CROSSWALK_PREFIX, 2)


# @AI:FN <=_build_junction_markings ; =>MarkingRowKey.custom
func _junction_custom_key(id: int) -> String:
	return MarkingRowKey.custom(id)


# @AI:FN <=_build_junction_markings, _junction_marking_key_for ; =>MarkingRowKey.transition
func _junction_transition_key(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> String:
	return MarkingRowKey.transition(nid, edge_a, slot_a, edge_b, slot_b)


# @AI:FN <=junction marking handlers ; "t:" key -> [node, edge_a, slot_a, edge_b, slot_b]
# @AI:INVARIANT empty array when the key is malformed: callers skip the write
func _parse_transition_key(key: String) -> PackedInt32Array:
	return MarkingRowKey.parse(key, MarkingRowKey.TRANSITION_PREFIX, 5)


# @AI:FN <=_parse_crosswalk_key, _parse_transition_key ; shared "<prefix>i:i.." field parser
# @AI:INVARIANT empty array on prefix mismatch or wrong field count
func _parse_int_fields(key: String, prefix: String, field_count: int) -> PackedInt32Array:
	return MarkingRowKey.parse(key, prefix, field_count)


# @AI:FN <=_build_junction_markings ; true when either link vertex sits on the node
func _link_touches_node(link: Dictionary, nid: int) -> bool:
	return int(link["a"].get("node", -1)) == nid or int(link["b"].get("node", -1)) == nid


# @AI:BLOCK tags=arm.gizmo,pick
# @AI:FN <=_select_click ; =>arm_pick.gd:try_pick_arm_handle
func _try_pick_arm_handle(point: Vector3) -> ArmHandleData:
	return ArmPick.try_pick_arm_handle(_arm_handle_data, point, handle_pick)


# @AI:FN <=_select_click ; captures a press-time anchor so slide never drifts
func _begin_arm_drag(data: ArmHandleData) -> void:
	var face := data.face
	_dragging_arm.on_change = _sync_builder_dragging
	_dragging_arm.edge_id = data.edge_id
	_dragging_arm.at_b = data.at_b
	_dragging_arm.anchor = face.center - face.left * face.lateral - face.outward * face.slide
	_dragging_arm.outward = face.outward
	_dragging_arm.lateral = face.lateral
	_dragging_arm.slide = face.slide
	_dragging = false
	_dragging_handle = HandleId.NONE
	_sync_builder_dragging()


# @AI:FN <=_dragging/_drag_started/_dragging_handle setters, ArmDrag.edge_id ; mirror the drag
# @AI:WHY builder side needs the base layers only while a drag emits on every mouse move
# @AI:SYNC road_mesh_builder.gd:set_dragging
func _sync_builder_dragging() -> void:
	if builder == null:
		return
	var active := _dragging or _drag_started or _dragging_handle != HandleId.NONE or _dragging_arm.is_active()
	builder.set_dragging(active)
	var geometry_active := _tool == RoadHUD.Tool.SELECT and (
		_dragging or _dragging_member != -1 or _dragging_handle != HandleId.NONE or _dragging_arm.is_active())
	builder.set_geometry_dragging(geometry_active)


# @AI:BLOCK tags=input,ray,snap
# @AI:FN <=_process, _unhandled_input ; mouse-position variant of _ground_point_at
func _mouse_ground_point() -> PointHit:
	return _ground_point_at(get_viewport().get_mouse_position())


# @AI:FN <=_process, _unhandled_input ; =>ground_probe.gd:ground_point_at
# @AI:VAR height: NAN = the deck under the cursor, a number pins the interaction plane (drag)
func _ground_point_at(screen_pos: Vector2, height := NAN) -> PointHit:
	var camera := camera_rig.get_camera() if camera_rig != null else null
	if is_nan(height):
		height = GroundProbe.surface_height(camera, screen_pos, graph, builder, node_pick, edge_pick)
	return GroundProbe.ground_point_at(camera, screen_pos, height)


# @AI:FN free placement; y forced 0 so all nodes stay planar
func _snap_point(point: Vector3) -> Vector3:
	return GroundProbe.snap_point(point)


# @AI:FN <=_build_target, _process preview, _settle_build_point ; node snap only while auto junction is on
func _snap_target(point: Vector3, target_height := 0.0) -> int:
	return GroundProbe.snap_node(graph, point, node_pick, auto_junction, target_height)


# @AI:FN <=main.gd:_process preview ; build origin of the previewed leg, INF when nothing is staged
# @AI:WHY transition arm: the ghost tail must already start on the picked end
func _preview_origin() -> Vector3:
	if _is_curve_mode() and not _curve_points.is_empty():
		return _curve_points[0]
	if _build_mode == BuildMode.Kind.TRANSITION and not _transition_first.is_empty():
		var arm_node := int(_transition_first.get("node", -1))
		if arm_node != -1 and graph.nodes.has(arm_node):
			return graph.nodes[arm_node]
		return _transition_first.get("point", Vector3.INF)
	return _chain_origin()


# @AI:FN <=_settle_build_point ; control dimensions start at the preceding point, endpoint dimensions at the road start
func _constraint_origin() -> Vector3:
	if _is_curve_mode() and not _curve_points.is_empty():
		return _curve_points[-1] if _is_curve_control_step() else _curve_points[0]
	return _chain_origin()


# @AI:FN <=_preview_origin, _settle_build_point ; chain anchor node, else the pending split point
func _chain_origin() -> Vector3:
	if _draft_start.is_finite():
		return _draft_start
	return BuildSnap.chain_origin(graph, _chain_anchor, _chain_pending_edge, _chain_pending_point)


# @AI:BLOCK tags=build.mode,constraint,transition,preview,replace
# @AI:FN <=_resolve_build_point, main.gd:_process preview ; align / angle / spacing locks around the anchor
# @AI:WHY node snap is resolved separately: a constraint must not move an existing node
func _settle_build_point(point: Vector3) -> Vector3:
	return BuildSnap.settle(
		point, _build_constraints, _constraint_origin(), _build_baseline(),
		angle_snap_step_deg, angle_snap_min_length, Input.is_key_pressed(KEY_SHIFT),
		_dimensions.entered_bearing(), _dimensions.entered_distance(), _is_tangent_step())


func _build_constraint_caption(point: Vector3, snapped: bool) -> String:
	var origin := _constraint_origin()
	if not origin.is_finite() or snapped or _build_mode == BuildMode.Kind.TRANSITION:
		return ""
	var parts := PackedStringArray()
	var mode := _build_constraints.direction(_dimensions.entered_bearing(), _is_tangent_step())
	if mode != BuildConstraint.Direction.FREE:
		parts.append(BuildConstraint.DIRECTION_LABELS[mode])
	elif Input.is_key_pressed(KEY_SHIFT) and RoadGeometry.flat_distance(origin, point) >= angle_snap_min_length:
		parts.append("Shift %.0f°" % angle_snap_step_deg)
	if not is_nan(_dimensions.entered_distance()):
		parts.append("数字距离")
	elif _build_constraints.is_on(BuildConstraint.Kind.FIXED_DISTANCE):
		parts.append(BuildConstraint.LABELS[BuildConstraint.Kind.FIXED_DISTANCE])
	return " · ".join(parts)


func _build_baseline() -> Vector3:
	return Vector3.BACK if _draft_axis.is_zero_approx() else _draft_axis


func _is_tangent_step() -> bool:
	return _tangent_enabled and _is_curve_control_step() and _curve_points.size() == 1 and not _draft_axis.is_zero_approx()


func _is_curve_control_step() -> bool:
	return _is_curve_mode() and not _curve_points.is_empty() and _curve_points.size() + 1 < BuildMode.CLICKS[_build_mode]


# @AI:FN <=main_input.gd:_curve_click, _connect_transition ; =>chain_builder.gd:cleanup_junction_ends
func _cleanup_junction_ends(from_node: int, to_node: int) -> PackedInt32Array:
	return ChainBuilder.cleanup_junction_ends(graph, _topology, from_node, to_node, _build_width() * 0.5)


# @AI:FN <=main_input.gd:_transition_click ; =>arm_pick.gd:resolve_arm_node
func _resolve_arm_node(arm: Dictionary) -> int:
	return ArmPick.resolve_arm_node(_topology, arm)


# @AI:FN <=hud.road_preset_selected ; cache one template edge copied by every new road
func _set_build_preset(preset: RoadPreset) -> void:
	var next_kind := preset.kind if preset != null else RoadEdge.Kind.ROAD
	if _topology != null and _tool == RoadHUD.Tool.BUILD:
		_topology.build_kind = next_kind
	if next_kind != _build_kind():
		_reset_build_draft()
		if _tool == RoadHUD.Tool.BUILD:
			_clear_selection()
	_build_preset = preset
	_preset_edge = null
	hud.set_active_build_preset(preset.id if preset != null else "")
	if preset == null:
		return
	_road_template = null
	var template := RoadEdge.new(0, 0)
	preset.write_to(template)
	_preset_edge = template


# @AI:FN <=main.gd:_process ; sampled ghost points of the active mode, empty = straight
# @AI:WHY the same solvers as the commit: the ghost tail must match the landed curve
func _build_preview_points(from: Vector3, to: Vector3, arm: Dictionary) -> PackedVector3Array:
	if _is_curve_mode():
		var points := _curve_points
		if not points.is_empty() and points[0] != from:
			points = points.duplicate()
			points[0] = from
		return BuildPreview.curve_points(_build_mode, points, to)
	if _build_mode == BuildMode.Kind.TRANSITION and not _transition_first.is_empty():
		var head_dir: Vector3 = _transition_first.get("dir", Vector3.ZERO)
		var chord := to - from
		# @AI:WHY flip a free arm: a mid road arm may point away from the cursor and loop
		if _transition_first.get("free", false) and head_dir.dot(chord) < 0.0:
			head_dir = -head_dir
		# @AI:WHY read the hovered end: the ghost tail must already use the coming road tangent
		var tail_dir := -chord
		var tail_kappa := 0.0
		if not arm.is_empty():
			tail_dir = arm.get("dir", -chord)
			tail_kappa = float(arm.get("kappa", 0.0))
			# @AI:WHY into the connector: a free tail arm may run either way along its road
			if arm.get("free", false) and tail_dir.dot(chord) > 0.0:
				tail_dir = -tail_dir
		return BuildPreview.transition_points(from, to, head_dir, float(_transition_first.get("kappa", 0.0)), tail_dir, tail_kappa)
	return PackedVector3Array()


# @AI:FN <=_settle_build_point, _build_preview_points ; true for the two staged curve modes
func _is_curve_mode() -> bool:
	return _build_mode == BuildMode.Kind.ARC or _build_mode == BuildMode.Kind.COMPLEX


# Reuse the same strip pool for subdivided lines and sampled curves.
func _show_preview_segments(parts: Array[PackedVector3Array], camera: Camera3D) -> Array[Dictionary]:
	var labels: Array[Dictionary] = []
	_preview.hide()
	if parts.is_empty():
		for inst in _preview_segments:
			inst.hide()
		return labels
	var width := _build_width() * PREVIEW_WIDTH_RATIO
	var used := 0
	var shift := 0.0
	# @AI:WHY hoisted: the base material never changes inside the loop, only the per-segment colour copy does
	var base_material := _preview.material_override as ShaderMaterial
	for i in parts.size():
		var points := parts[i]
		var material := base_material
		if parts.size() > 1:
			var slot := i % BuildPreview.SEGMENT_COLORS.size()
			var color: Color = BuildPreview.SEGMENT_COLORS[slot]
			if slot >= _segment_materials.size():
				var colored := material.duplicate() as ShaderMaterial
				colored.set_shader_parameter(&"base_color", Color(color, 0.46))
				colored.set_shader_parameter(&"rim_color", color.lightened(0.18))
				_segment_materials.append(colored)
			material = _segment_materials[slot]
			var label := BuildPreview.segment_label(camera, points, i + 1, color, width)
			if not label.is_empty():
				labels.append(label)
		for j in range(1, points.size()):
			var strip := _preview
			if parts.size() > 1 or points.size() > 2:
				if used == _preview_segments.size():
					var inst := MeshInstance3D.new()
					inst.mesh = _preview.mesh
					inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
					add_child(inst)
					_preview_segments.append(inst)
				strip = _preview_segments[used]
				used += 1
				strip.material_override = material
			BuildPreview.place_strip(strip, points[j - 1], points[j], width, PREVIEW_LIFT)
			if strip == _preview:
				continue
			var next_shift := 0.0
			if j + 1 < points.size():
				next_shift = BuildPreview.join_shift(points[j - 1], points[j], points[j + 1], width)
			elif i + 1 < parts.size() and points[j].is_equal_approx(parts[i + 1][0]):
				next_shift = BuildPreview.join_shift(points[j - 1], points[j], parts[i + 1][1], width)
			BuildPreview.join_strip(strip, -shift, next_shift)
			shift = next_shift
	for i in range(used, _preview_segments.size()):
		_preview_segments[i].hide()
	return labels


# @AI:FN <=_transition_click, _on_tool_changed, _cancel_chain ; drop the curved ghost
func _hide_curve_preview() -> void:
	if not _shape_history_open:
		_bridge_preview.clear()
	for inst in _preview_segments:
		inst.visible = false


# @AI:BLOCK tags=build,extend.chain
# @AI:FN <=main_input.gd:_build_click ; =>chain_builder.gd:create_chain
func _create_chain(from_node: int, to_node: int) -> int:
	return _chain_tool().create_chain(from_node, to_node)


# @AI:FN <=_create_chain, main.gd:_refresh_build_ghost, input_build.gd:_build_curve ; cached instance, inputs refreshed per call
# @AI:WHY edge_writer: _add_edge stays the single writer of new edges in this part
func _chain_tool() -> ChainBuilder:
	if _chain_tool_instance == null:
		_chain_tool_instance = ChainBuilder.new()
		_chain_tool_instance.edge_writer = Callable(self, "_add_edge")
	var tool := _chain_tool_instance
	tool.graph = graph
	tool.topology = _topology
	tool.auto_junction = auto_junction
	tool.half_width = _build_width() * 0.5
	return tool


# @AI:FN <=chain_builder.gd:add_subdivided_edge via edge_writer ; single writer of new edges
# @AI:WHY preset branch first: a bar card carries lanes + surface in one template
# @AI:WHY template branch: an absorbed road must reproduce every parameter, not the defaults
func _add_edge(a: int, b: int) -> int:
	if _preset_edge != null:
		return graph.add_edge_from_template(a, b, _preset_edge)
	if _road_template != null:
		return graph.add_edge_from_template(a, b, _road_template)
	return graph.add_edge(a, b, _road_defaults)


# @AI:FN <=main_input.gd:_curve_click, _build_target, _attach_fresh_node, _show_preview_segments ; width in use
func _build_kind() -> RoadEdge.Kind:
	var template := _preset_edge if _preset_edge != null else _road_template
	return template.kind if template != null else RoadEdge.Kind.ROAD


func _build_width() -> float:
	if _preset_edge != null:
		return _preset_edge.width
	return _road_template.width if _road_template != null else _road_defaults.width


# @AI:FN <=main.gd:_refresh_build_ghost ; cached default template for the bridge preview
# @AI:WHY cached: bridge_layer.preview only copies the template, it never writes it back
func _preview_default_template() -> RoadEdge:
	if _preview_default_edge == null:
		_preview_default_edge = RoadEdge.new()
		_preview_default_edge.lane_group = LaneGroup.make_default()
	_preview_default_edge.width = _road_defaults.width
	_preview_default_edge.sidewalk_left = _road_defaults.sidewalk_left
	_preview_default_edge.sidewalk_right = _road_defaults.sidewalk_right
	return _preview_default_edge


# @AI:FN <=main_input.gd:_build_target, main_input.gd:_attach_fresh_node ; deck height meets the build height
func _edge_height_allows(edge_id: int, point: Vector3, target_height: float) -> bool:
	if builder == null or not graph.edges.has(edge_id):
		return true
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null or curve.points.size() < 2:
		return true
	var nearest := CurveUtil.nearest_point_on_polyline_3d(curve.points, point)
	return absf(nearest.y - target_height) <= RoadGraph.JUNCTION_HEIGHT_THRESHOLD


# Placement state shared by input, preview and the tool switch handlers.
class BuildPlacement:
	var curb := false
	var requested := Vector3.ZERO
	var position := Vector3.ZERO
	var node := -1
	var edge := -1
	var junction := -1
	var capture: Dictionary = {}
	var start: BuildPlacement
	var ramp: RampPort
	var ramp_error := ""
	var ramp_locked := false
	var arm: Dictionary = {}


class RampDraft:
	var required := false
	var speed_lane := false
	var run_m := 0.0


var _ramp_drafts: Array[RampDraft] = [RampDraft.new(), RampDraft.new()]
var _draft_ramp_start_point := Vector3.INF
var _readout_visible := false
var _dimensions := preload("res://scripts/game/app/build/build_dimensions.gd").new()
var _continuous_build := false
var _tangent_enabled := false
var _draft_start := Vector3.INF
var _draft_start_node := -1
var _draft_start_junction := -1
var _draft_start_deck := NAN
var _draft_axis := Vector3.ZERO
var _preview_height_a := 0.0
var _preview_height_b := 0.0
# @AI:VAR reusable preview scratch: straight fallback path and skip list, refilled per ghost refresh
# @AI:CONSTRAINT scratch buffers are read only by preview_segments: never retained past the call
var _preview_path := PackedVector3Array()
var _preview_skip := PackedInt32Array()


func _has_build_draft() -> bool:
	return _preview_origin().is_finite() or _dimensions.active >= 0


func _reset_build_draft() -> void:
	_dimensions.clear()
	_ramp_drafts.assign([RampDraft.new(), RampDraft.new()])
	_draft_ramp_start_point = Vector3.INF
	HudBuildBus.ramp_draft_reset.emit()
	_draft_start = Vector3.INF
	_draft_start_node = -1
	_draft_start_junction = -1
	_draft_start_deck = NAN
	_draft_axis = Vector3.ZERO
	_chain_anchor = -1
	_chain_pending_edge = -1
	_transition_first.clear()
	_curve_points.clear()
	_hover_dirty = true
	HudBuildBus.readout_hidden.emit()
	_readout_visible = false
	hud.set_measure("")
	if _preview != null:
		_preview.hide()
	_hide_curve_preview()


func _switch_build_mode(mode: int) -> void:
	var next := clampi(mode, 0, BuildMode.COUNT - 1)
	if next == _build_mode:
		return
	var origin := _preview_origin()
	var tangent := _draft_axis
	var node := _draft_start_node
	var junction := _draft_start_junction
	var deck := _draft_start_deck
	var pending_edge := _chain_pending_edge
	var pending_point := _chain_pending_point
	var ramp_start_point := _draft_ramp_start_point
	var keep_start := _continuous_build and origin.is_finite() and next != BuildMode.Kind.TRANSITION
	_reset_build_draft()
	_build_mode = next
	if keep_start:
		_chain_pending_edge = pending_edge
		_chain_pending_point = pending_point
		_draft_ramp_start_point = ramp_start_point
		_stage_start(origin, node, tangent, deck, junction)
	hud.set_build_mode(next)


func _stage_start(point: Vector3, node: int, tangent: Vector3, deck := NAN, junction := -1) -> void:
	_draft_axis = _snap_point(tangent).normalized()
	_draft_start_node = node
	_draft_start_junction = graph.junction_of(node) if node >= 0 else junction
	_draft_start_deck = deck
	if node >= 0 and graph.nodes.has(node) and graph.junction_of(node) < 0:
		_chain_anchor = node
	elif not _is_curve_mode():
		_draft_start = _snap_point(point)
	if _is_curve_mode():
		_curve_points.append(_snap_point(point))


func _draft_end_height() -> float:
	return _dimensions.end_height(_draft_start_height(), _build_height_b)


func _build_step_height() -> float:
	if not _constraint_origin().is_finite():
		return _build_height_a
	return _build_height_b if _is_curve_control_step() else _draft_end_height()


func _build_aim_height() -> float:
	var height := _build_step_height()
	if not is_finite(height) or height < RoadGraph.HEIGHT_MIN or height > RoadGraph.HEIGHT_MAX:
		return _draft_start_height()
	return height


func _build_hit_at(screen_pos: Vector2) -> PointHit:
	if _build_mode == BuildMode.Kind.TRANSITION:
		return _ground_point_at(screen_pos)
	var origin := _constraint_origin()
	if origin.is_finite() and _dimensions.is_position_fixed():
		return PointHit.hit(origin)
	return _ground_point_at(screen_pos, _build_aim_height())


func _draft_start_height() -> float:
	if _chain_anchor >= 0 and graph.nodes.has(_chain_anchor):
		return graph.get_node_height(_chain_anchor)
	if graph.nodes.has(_draft_start_node):
		var group := graph.junction_group(graph.junction_of(_draft_start_node))
		return graph.get_node_height(group.rep if group != null else _draft_start_node)
	var junction := graph.junction_group(_draft_start_junction)
	if junction != null:
		return graph.get_node_height(junction.rep)
	if not is_nan(_draft_start_deck):
		return _draft_start_deck
	if not _transition_first.is_empty():
		var node := int(_transition_first.get("node", -1))
		if node >= 0 and graph.nodes.has(node):
			return graph.get_node_height(node)
		var foot: Vector3 = _transition_first["point"]
		return foot.y
	return _build_height_a
