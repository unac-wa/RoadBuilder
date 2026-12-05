class_name RoadBuilderBase
extends MarkerFactory

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=scene_part2_foundation|extends=marker_factory.gd|deps=marker_factory.gd,ground_probe.gd,arm_pick.gd,chain_builder.gd,road_graph.gd,road_defaults.gd,road_edge.gd,lane.gd,road_mesh_builder.gd,road_topology.gd,hud.gd,camera_rig.gd,point_hit.gd,arm_handle_data.gd,junction_arm.gd,paint_mark.gd,undo_history.gd,sidewalk_prop_builder.gd|callers=view/selection_presenter.gd,view/marking_popup.gd,main_ui.gd,main_input.gd,main.gd|risk=4
#@ai:split=part2/7|next=view/selection_presenter.gd
#@ai:tags=scene,state,build,chain,input.snap,undo,history,autosave,junction.drag,member.drag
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

# @AI:VAR camera: starting orbit target and distance of a fresh scene
@export_group("camera")
@export var camera_start_target := Vector3(4.0, 0.0, 4.0)
@export var camera_start_distance := 220.0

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

# @AI:VAR environment: sky palette, sun pose, ground tiling
const SKY_TOP := Color(0.14, 0.25, 0.4)
const SKY_HORIZON := Color(0.52, 0.62, 0.72)
const SKY_GROUND_HORIZON := Color(0.27, 0.3, 0.29)
const SKY_GROUND_BOTTOM := Color(0.08, 0.1, 0.09)
const AMBIENT_ENERGY := 0.42
const SUN_ROTATION := Vector3(-48.0, -38.0, 0.0)
const SUN_COLOR := Color(1.0, 0.97, 0.92)
const SUN_ENERGY := 1.55
# @AI:VAR tonemap + ambient blend: exposure 1 keeps the paint levels the shaders were tuned for
const AMBIENT_SKY_CONTRIBUTION := 0.9
const TONEMAP_EXPOSURE := 1.0
const TONEMAP_WHITE := 6.0
# @AI:VAR sun shadows: near splits stay tight so curb and median shadows keep their contact
# @AI:INVARIANT shadow range follows the orbit radius, so a wide overview keeps shadows instead of clipping them at a fixed 850 m
const SUN_ANGULAR_DIAMETER := 0.6
const SUN_SHADOW_DISTANCE := 850.0
const SUN_SHADOW_DISTANCE_PER_ZOOM := 1.5
const SUN_SHADOW_DISTANCE_MAX := 2200.0
# @AI:WHY hysteresis: refitting the splits on every millimetre of wheel zoom would flicker for no visible gain
const SUN_SHADOW_DISTANCE_STEP := 40.0
const SUN_SHADOW_SPLIT_1 := 0.04
const SUN_SHADOW_SPLIT_2 := 0.13
const SUN_SHADOW_SPLIT_3 := 0.30
const SUN_SHADOW_BIAS := 0.06
const SUN_SHADOW_NORMAL_BIAS := 1.5
const SUN_SHADOW_BLUR := 1.2
# @AI:VAR SSAO: contact depth where curbs, medians and paint meet the asphalt
const SSAO_RADIUS := 1.6
const SSAO_INTENSITY := 2.1
const SSAO_POWER := 2.0
const SSAO_LIGHT_AFFECT := 0.15
# @AI:VAR SSIL: screen-space one-bounce fill so asphalt beside a median is not pitch black
const SSIL_RADIUS := 4.0
const SSIL_INTENSITY := 0.6
# @AI:VAR glow picks up the emissive signal lamps only; threshold keeps paint out of the bloom
const GLOW_INTENSITY := 0.35
const GLOW_THRESHOLD := 1.1
# @AI:VAR mild grade: a hint of contrast and saturation, no brightness shift
const ADJUST_CONTRAST := 1.04
const ADJUST_SATURATION := 1.02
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


# @AI:VAR engine refs created in _ready; null until then (guards in _process/_update_markers)
var graph: RoadGraph
var builder: RoadMeshBuilder
var camera_rig: CameraRig
var hud: RoadHUD

# @AI:VAR sun light: kept for the zoom adaptive shadow range in _sync_shadow_range
var _sun: DirectionalLight3D

# @AI:VAR road footprint: one curved Area3D + static prism per edge, follows curve and edge width
var _area_builder: RoadAreaBuilder

# @AI:VAR sidewalk props: trees/props on both sidewalks, follows the HUD prop settings
var _prop_builder: SidewalkPropBuilder

# @AI:VAR undo/redo history: one transaction per click, one merged step per slider drag
var _history := UndoHistory.new()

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

# @AI:VAR build mode + constraints: every click path reads these two
var _build_mode: int = BuildMode.Kind.STRAIGHT
var _build_constraints := BuildConstraint.new()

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

# @AI:VAR graph surgery shared by auto junction, split tool and cross tool
var _topology: RoadTopology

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
# @AI:VAR drag mirror: the setter keeps builder.set_dragging in step with every input branch
# @AI:WHY setter instead of call sites: main.gd clears this from four unrelated handlers
var _dragging: bool = false:
	set(value):
		_dragging = value
		_sync_builder_dragging()

# @AI:VAR cross tool first pick; -1 = waiting for the first road
var _cross_first_edge := -1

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
# @AI:VAR _dragging_member = member sphere being dragged, _member_grab keeps it under the cursor
var _drag_member := -1
var _dragging_member := -1
var _member_grab := Vector3.ZERO

# @AI:VAR press pixel + threshold: a click that selects a node must not nudge it
var _press_px := Vector2.ZERO
var _drag_started: bool = false:
	set(value):
		_drag_started = value
		_sync_builder_dragging()

# @AI:VAR hover throttle: the pick pass runs only after input, camera motion or a graph edit
var _hover_dirty := true
var _hover_px := Vector2.INF
var _hover_cam := Transform3D()
var _hover_view := Vector2.ZERO
var _hover_shift := false

# @AI:VAR camera only repick cadence: an orbit moves the pose every frame, the pick sweep does not have to
# @AI:WHY 2: the hover readout lags one frame at 30 Hz, which is invisible, while the sweep costs O(roads)
var _hover_orbit_skip := 0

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


# @AI:BLOCK tags=world,setup,sky,camera
# @AI:FN called from _ready only; environment+sun+ground+camera, all procedural
func _setup_world() -> void:
	# @AI:VAR sky + ACES tonemap; ambient from sky so unlit materials stay readable
	var world := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = SKY_TOP
	sky_mat.sky_horizon_color = SKY_HORIZON
	sky_mat.ground_horizon_color = SKY_GROUND_HORIZON
	sky_mat.ground_bottom_color = SKY_GROUND_BOTTOM
	sky.sky_material = sky_mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_energy = AMBIENT_ENERGY
	# @AI:WHY sky contribution < 1: a touch of flat ambient lifts the shadow side without blowing paint
	env.ambient_light_sky_contribution = AMBIENT_SKY_CONTRIBUTION
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	env.tonemap_exposure = TONEMAP_EXPOSURE
	env.tonemap_white = TONEMAP_WHITE
	# @AI:WHY SSAO: flat road tops need contact darkening only where curbs, medians and paint meet
	env.ssao_enabled = true
	env.ssao_radius = SSAO_RADIUS
	env.ssao_intensity = SSAO_INTENSITY
	env.ssao_power = SSAO_POWER
	env.ssao_light_affect = SSAO_LIGHT_AFFECT
	# @AI:WHY SSIL needs Forward+ and SSAO: it reuses the same depth/normal buffers
	env.ssil_enabled = true
	env.ssil_radius = SSIL_RADIUS
	env.ssil_intensity = SSIL_INTENSITY
	env.glow_enabled = true
	env.glow_intensity = GLOW_INTENSITY
	env.glow_hdr_threshold = GLOW_THRESHOLD
	env.adjustment_enabled = true
	env.adjustment_contrast = ADJUST_CONTRAST
	env.adjustment_saturation = ADJUST_SATURATION
	world.environment = env
	add_child(world)

	var sun := DirectionalLight3D.new()
	_sun = sun
	sun.name = "Sun"
	sun.rotation_degrees = SUN_ROTATION
	sun.light_color = SUN_COLOR
	sun.light_energy = SUN_ENERGY
	# @AI:WHY angular diameter: gives the penumbra a physical size instead of a hard stencil edge
	sun.light_angular_distance = SUN_ANGULAR_DIAMETER
	sun.shadow_enabled = true
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.directional_shadow_max_distance = SUN_SHADOW_DISTANCE
	sun.directional_shadow_split_1 = SUN_SHADOW_SPLIT_1
	sun.directional_shadow_split_2 = SUN_SHADOW_SPLIT_2
	sun.directional_shadow_split_3 = SUN_SHADOW_SPLIT_3
	sun.directional_shadow_blend_splits = true
	sun.shadow_bias = SUN_SHADOW_BIAS
	sun.shadow_normal_bias = SUN_SHADOW_NORMAL_BIAS
	sun.shadow_blur = SUN_SHADOW_BLUR
	add_child(sun)

	# @AI:VAR ground plane; tile_uv_scale keeps one texture tile per GROUND_TILE_METRES
	var ground := MeshInstance3D.new()
	ground.name = "Ground"
	var plane := PlaneMesh.new()
	plane.size = Vector2(GROUND_SIZE, GROUND_SIZE)
	ground.mesh = plane
	var ground_mat := ProceduralTextures.ground_material()
	ground_mat.set_shader_parameter("tile_uv_scale", GROUND_SIZE / ProceduralTextures.GROUND_TILE_METRES)
	ground.material_override = ground_mat
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ground)

	# @AI:VAR camera seeded off-centre so demo network fills the frame
	camera_rig = CameraRig.new()
	camera_rig.name = "CameraRig"
	camera_rig.target = camera_start_target
	camera_rig.distance = camera_start_distance
	add_child(camera_rig)


# @AI:FN <=main.gd:_process ; widen the shadow range with the orbit radius
# @AI:WHY a frozen SUN_SHADOW_DISTANCE would clip the casters away as soon as the camera zooms past it, which pops every shadow at once
func _sync_shadow_range() -> void:
	if _sun == null or camera_rig == null:
		return
	var want := clampf(camera_rig.distance * SUN_SHADOW_DISTANCE_PER_ZOOM, SUN_SHADOW_DISTANCE, SUN_SHADOW_DISTANCE_MAX)
	if absf(want - _sun.directional_shadow_max_distance) < SUN_SHADOW_DISTANCE_STEP:
		return
	_sun.directional_shadow_max_distance = want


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
	var bend_a := graph.add_node(Vector3(70.0, 0.0, 20.0))
	var bend_b := graph.add_node(Vector3(70.0, 0.0, 50.0))
	var curve_a := graph.add_node(Vector3(-25.0, 0.0, -70.0))
	var curve_b := graph.add_node(Vector3(-55.0, 0.0, -70.0))
	var curve_c := graph.add_node(Vector3(-70.0, 0.0, -45.0))
	# @AI:VAR add_edge deep-copies the lane group so per-edge edits stay isolated
	graph.add_edge(north, center, _road_defaults)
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
	_selected_node = -1
	_selected_edge = -1
	_selected_lane = -1
	_selected_arms.clear()
	_dragging_arm.clear()
	_drag_member = -1
	_dragging_member = -1
	_member_grab = Vector3.ZERO
	_cross_first_edge = -1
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
	_selected_lane = index
	_sync_lane_highlight()


# @AI:FN <=lane select/add/remove/reverse/clear ; persistent 3D band follows the HUD lane
func _sync_lane_highlight() -> void:
	if builder != null:
		builder.set_selected_lane(_selected_lane)


# @AI:FN <=hud.lane_forward_changed -> RoadGraph.set_lane_forward
func _on_lane_forward_changed(index: int, forward: bool) -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.forward")
		return
	graph.set_lane_forward(_selected_edge, index, forward)
	_end_edit("lane.forward")


# @AI:FN <=hud.lane_width_changed -> RoadGraph.set_lane_width ; locked width follows delta
func _on_lane_width_changed(index: int, width: float) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		Log.warn("lane width ignored: no selected edge", "main_base", "_on_lane_width_changed")
		_end_edit("lane.width")
		return
	var edge := graph.edges[_selected_edge]
	if index < 0 or index >= edge.lane_group.lanes.size():
		Log.warn("lane width ignored: edge=%d index=%d out of range" % [_selected_edge, index], "main_base", "_on_lane_width_changed")
		_end_edit("lane.width")
		return
	var previous := edge.lane_group.lanes[index].width
	graph.set_lane_width(_selected_edge, index, width)
	_apply_lane_width_delta(edge, width - previous)
	_end_edit("lane.width")


# @AI:FN <=hud.lane_kind_changed -> RoadGraph.set_lane_kind ; drives tint layers
func _on_lane_kind_changed(index: int, kind: int) -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.kind")
		return
	graph.set_lane_kind(_selected_edge, index, kind)
	_end_edit("lane.kind")


# @AI:FN <=hud.lane_setback_changed -> RoadGraph.set_lane_setback ; manual stop-line retreat
func _on_lane_setback_changed(index: int, value: float) -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.setback")
		return
	graph.set_lane_setback(_selected_edge, index, value)
	_end_edit("lane.setback")


# @AI:FN <=hud.lane_arrow_changed -> RoadGraph.set_lane_arrow ; guidance arrow shape
func _on_lane_arrow_changed(index: int, arrow: int) -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.arrow")
		return
	graph.set_lane_arrow(_selected_edge, index, arrow)
	_end_edit("lane.arrow")
	# @AI:WHY upstream lanes inherit the arrow: a manual edit must walk back over every deg-2 transition
	_propagate_guide_arrows_upstream([Vector2i(_selected_edge, index)])


# @AI:BLOCK tags=guide.propagation,lane.arrow,transition
# @AI:VAR reverse propagation re-entry lock: arrow writes during the walk never start a second walk
var _guide_propagating := false


# @AI:FN <=_on_lane_arrow_changed, main_input.gd:_guide_pick_click, main_input.gd:_on_junction_guide_clear_requested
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


# @AI:FN <=_propagate_guide_arrows_upstream ; empty here, main_input.gd recomputes from the target lane
func _refresh_guide_lane_arrow(_nid: int, _in_edge: int, _in_lane: int) -> void:
	pass


# @AI:FN <=hud.lane_arrow_size_changed -> RoadGraph.set_lane_arrow_size ; manual size class
func _on_lane_arrow_size_changed(index: int, size: int) -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.arrow.size")
		return
	graph.set_lane_arrow_size(_selected_edge, index, size)
	_end_edit("lane.arrow.size")


# @AI:FN <=hud.lane_group_reverse_requested -> RoadGraph.reverse_lane_group ; mirror the stack
# @AI:WHY resync the lane mirror here: the HUD owns a copy, a graph-only flip leaves it stale
func _on_lane_group_reverse_requested() -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.reverse")
		return
	graph.reverse_lane_group(_selected_edge)
	if graph.edges.has(_selected_edge):
		var edge := graph.edges[_selected_edge]
		var group := edge.lane_group
		var count := group.lane_count()
		if count == 0:
			_selected_lane = -1
		elif _selected_lane >= 0:
			# @AI:WHY mirrored index: the selected lane moved to the opposite end of the stack
			_selected_lane = count - 1 - mini(_selected_lane, count - 1)
		hud.set_lanes(group, _selected_lane)
		_sync_lane_highlight()
		hud.set_bike_setbacks(edge.bike_setback_left, edge.bike_setback_right)
		# @AI:WHY re-mirrored maps: the slot rows must show the paint that moved with its lane
		hud.set_markings(edge.marking_forms, edge.marking_patterns, edge.marking_colors, count, graph.junction_degree(edge.a) >= 3, graph.junction_degree(edge.b) >= 3)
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
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.speed")
		return
	graph.set_lane_speed(_selected_edge, index, speed)
	_end_edit("lane.speed")


# @AI:FN <=hud.lane_speeds_changed -> RoadGraph.set_lane_speeds ; whole group mode
func _on_lane_speeds_changed(speeds: PackedInt32Array) -> void:
	_begin_edit()
	if _selected_edge == -1:
		_end_edit("lane.speeds")
		return
	graph.set_lane_speeds(_selected_edge, speeds)
	_end_edit("lane.speeds")


# @AI:FN <=hud.lane_offset_changed -> RoadGraph.set_lane_offset
func _on_lane_offset_changed(value: float) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_end_edit("lane.offset")
		return
	graph.set_lane_offset(_selected_edge, value)
	_end_edit("lane.offset")


# @AI:FN <=lane add/remove/width/preset ; sum of lane widths, feeds the locked delta
func _lane_total_width(edge: RoadEdge) -> float:
	var total := 0.0
	for lane in edge.lane_group.lanes:
		total += lane.width
	return total


# @AI:FN <=lane ops ; locked road width follows the lane delta exactly
# @AI:WHY additive: margins outside the lanes must survive every lane edit
func _apply_lane_width_delta(edge: RoadEdge, delta: float) -> void:
	if not hud.is_lane_width_locked() or is_zero_approx(delta):
		return
	Log.debug("locked road width follows lane delta=%.3f edge_width=%.3f" % [delta, edge.width], "main_base", "_apply_lane_width_delta")
	graph.set_edge_param(_selected_edge, RoadEdge.Param.WIDTH, edge.width + delta)
	hud.set_road_width(edge.width)


# @AI:FN <=hud.marking_form_changed -> RoadGraph.set_marking_form
func _on_marking_form_changed(slot: int, form: int) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_end_edit("marking.form")
		return
	graph.set_marking_form(_selected_edge, slot, form)
	_end_edit("marking.form")


# @AI:FN <=hud.marking_pattern_changed -> RoadGraph.set_marking_pattern
func _on_marking_pattern_changed(slot: int, pattern: int) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_end_edit("marking.pattern")
		return
	graph.set_marking_pattern(_selected_edge, slot, pattern)
	_end_edit("marking.pattern")


# @AI:FN <=hud.marking_color_changed -> RoadGraph.set_marking_color
func _on_marking_color_changed(slot: int, color: int) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_end_edit("marking.color")
		return
	graph.set_marking_color(_selected_edge, slot, color)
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


# @AI:FN <=_build_junction_markings ; row key of one edge crosswalk slot
func _junction_crosswalk_key(edge_id: int, slot: int) -> String:
	return "x:%d:%d" % [edge_id, slot]


# @AI:FN <=crosswalk handlers, main_ui.gd junction handlers ; "x:<edge>:<slot>" -> [edge, slot]
# @AI:INVARIANT empty array when the key is malformed: callers skip the write
func _parse_crosswalk_key(key: String) -> PackedInt32Array:
	return _parse_int_fields(key, "x:", 2)


# @AI:FN <=_build_junction_markings ; row key of one custom paint link
func _junction_custom_key(id: int) -> String:
	return "c:%d" % id


# @AI:FN <=_build_junction_markings, _junction_marking_key_for ; row key of one transition seam
func _junction_transition_key(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> String:
	return "t:%d:%d:%d:%d:%d" % [nid, edge_a, slot_a, edge_b, slot_b]


# @AI:FN <=junction marking handlers ; "t:" key -> [node, edge_a, slot_a, edge_b, slot_b]
# @AI:INVARIANT empty array when the key is malformed: callers skip the write
func _parse_transition_key(key: String) -> PackedInt32Array:
	return _parse_int_fields(key, "t:", 5)


# @AI:FN <=_parse_crosswalk_key, _parse_transition_key ; shared "<prefix>i:i.." field parser
# @AI:INVARIANT empty array on prefix mismatch or wrong field count
func _parse_int_fields(key: String, prefix: String, field_count: int) -> PackedInt32Array:
	var ids := PackedInt32Array()
	if not key.begins_with(prefix):
		return ids
	var parts := key.substr(prefix.length()).split(":")
	if parts.size() != field_count:
		return ids
	for part in parts:
		ids.append(int(part))
	return ids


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


# @AI:BLOCK tags=input,ray,snap
# @AI:FN <=_process, _unhandled_input ; mouse-position variant of _ground_point_at
func _mouse_ground_point() -> PointHit:
	return _ground_point_at(get_viewport().get_mouse_position())


# @AI:FN <=_process, _unhandled_input ; =>ground_probe.gd:ground_point_at
func _ground_point_at(screen_pos: Vector2) -> PointHit:
	return GroundProbe.ground_point_at(camera_rig.get_camera() if camera_rig != null else null, screen_pos)


# @AI:FN <=_settle_build_point ; =>ground_probe.gd:angle_snap
func _angle_snap(origin: Vector3, point: Vector3) -> Vector3:
	return GroundProbe.angle_snap(origin, point, angle_snap_step_deg, angle_snap_min_length)


# @AI:FN free placement; y forced 0 so all nodes stay planar
func _snap_point(point: Vector3) -> Vector3:
	return GroundProbe.snap_point(point)


# @AI:FN <=_build_target, _process preview, _settle_build_point ; node snap only while auto junction is on
func _snap_target(point: Vector3) -> int:
	return GroundProbe.snap_node(graph, point, node_pick, auto_junction)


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


# @AI:FN <=_settle_build_point ; constraint anchor: the last staged curve point, else the chain origin
func _constraint_origin() -> Vector3:
	if _is_curve_mode() and not _curve_points.is_empty():
		return _curve_points[_curve_points.size() - 1]
	return _chain_origin()


# @AI:FN <=_preview_origin, _settle_build_point ; chain anchor node, else the pending split point
func _chain_origin() -> Vector3:
	if _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
		return graph.nodes[_chain_anchor]
	if _chain_pending_edge != -1:
		return _chain_pending_point
	return Vector3.INF


# @AI:BLOCK tags=build.mode,constraint,transition,preview,replace
# @AI:FN <=main.gd click and _process preview ; one node scan shared by the ghost and the landing
func _resolve_build_point(point: Vector3) -> Vector3:
	return _settle_build_point(point, _snap_target(point))


# @AI:FN <=_resolve_build_point, main.gd:_process preview ; align / angle / spacing locks around the anchor
# @AI:WHY target is pre-resolved: the preview already snapped, a second O(nodes) scan buys nothing
# @AI:WHY node snap wins: an existing node is an explicit target, a constraint must not move it
func _settle_build_point(point: Vector3, target: int) -> Vector3:
	var snapped := _snap_point(point)
	if target != -1 or _build_constraints.hint().is_empty():
		return snapped
	var origin := _constraint_origin()
	if not origin.is_finite():
		return snapped
	# @AI:WHY chain origin only: a curve stage must not change what the shift lock measures against
	var lock_origin := _chain_origin()
	if Input.is_key_pressed(KEY_SHIFT) and lock_origin.is_finite():
		snapped = _snap_point(_angle_snap(lock_origin, snapped))
	return _build_constraints.settle(origin, snapped)


# @AI:FN <=main_input.gd:_curve_click, _connect_transition ; =>chain_builder.gd:cleanup_junction_ends
func _cleanup_junction_ends(from_node: int, to_node: int) -> PackedInt32Array:
	return ChainBuilder.cleanup_junction_ends(graph, _topology, from_node, to_node, _build_width() * 0.5)


# @AI:SCHEMA build_arm: node:int ; edge:int ; point:Vector3 ; dir:Vector3 ; free:bool
# @AI:FN <=main_input.gd:_transition_click ; =>arm_pick.gd:pick_road_arm
func _pick_road_arm(point: Vector3, commit: bool) -> Dictionary:
	return ArmPick.pick_road_arm(graph, builder, _topology, point, commit, node_pick, edge_pick)


# @AI:FN <=main_input.gd:_transition_click ; =>arm_pick.gd:resolve_arm_node
func _resolve_arm_node(arm: Dictionary) -> int:
	return ArmPick.resolve_arm_node(_topology, arm)


# @AI:FN <=hud.road_preset_selected ; cache one template edge copied by every new road
func _set_build_preset(preset: RoadPreset) -> void:
	_build_preset = preset
	_preset_edge = null
	if preset == null:
		return
	var template := RoadEdge.new(0, 0)
	preset.write_to(template)
	_preset_edge = template


# @AI:FN <=main.gd:_process ; sampled ghost points of the active mode, empty = straight
# @AI:WHY the same solvers as the commit: the ghost tail must match the landed curve
func _build_preview_points(from: Vector3, to: Vector3) -> PackedVector3Array:
	if _is_curve_mode():
		if _curve_points.size() < 2:
			return PackedVector3Array()
		var p0 := _curve_points[0]
		if _build_mode == BuildMode.Kind.ARC:
			var quadratic := BuildMode.quadratic_to_cubic(p0, _curve_points[1], to)
			return BuildMode.sample_curve(p0, p0 + quadratic[0], to + quadratic[1], to)
		var ctrl_a := _curve_points[1]
		var ctrl_b := _curve_points[2] if _curve_points.size() >= 3 else to
		return BuildMode.sample_curve(p0, ctrl_a, ctrl_b, to)
	if _build_mode == BuildMode.Kind.TRANSITION and not _transition_first.is_empty():
		var head_dir: Vector3 = _transition_first.get("dir", Vector3.ZERO)
		var chord := to - from
		# @AI:WHY flip a free arm: a mid road arm may point away from the cursor and loop
		if _transition_first.get("free", false) and head_dir.dot(chord) < 0.0:
			head_dir = -head_dir
		# @AI:WHY read the hovered end: the ghost tail must already use the coming road tangent
		var tail_dir := -chord
		var tail_kappa := 0.0
		if builder != null:
			var tail := _pick_road_arm(to, false)
			if not tail.is_empty():
				tail_dir = tail.get("dir", -chord)
				tail_kappa = float(tail.get("kappa", 0.0))
				# @AI:WHY into the connector: a free tail arm may run either way along its road
				if tail.get("free", false) and tail_dir.dot(chord) > 0.0:
					tail_dir = -tail_dir
		var plan := BuildMode.transition_g2(from, to, head_dir, tail_dir, float(_transition_first.get("kappa", 0.0)), tail_kappa)
		var offsets: PackedVector3Array = plan["offsets"]
		return BuildMode.sample_curve(from, from + offsets[0], to + offsets[1], to)
	return PackedVector3Array()


# @AI:FN <=_settle_build_point, _build_preview_points ; true for the two staged curve modes
func _is_curve_mode() -> bool:
	return _build_mode == BuildMode.Kind.ARC or _build_mode == BuildMode.Kind.COMPLEX


# @AI:FN <=main.gd:_process ; lay pooled planes along the sampled curve
# @AI:WHY pooled planes: no per-frame mesh allocation while the cursor moves
func _update_curve_preview(points: PackedVector3Array, width: float) -> void:
	if points.size() < 2:
		_hide_curve_preview()
		return
	var count := points.size() - 1
	while _preview_segments.size() < count:
		var inst := MeshInstance3D.new()
		inst.mesh = _preview.mesh
		inst.material_override = _preview.material_override
		inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(inst)
		_preview_segments.append(inst)
	for i in _preview_segments.size():
		var inst := _preview_segments[i]
		if i >= count:
			inst.visible = false
			continue
		var delta := points[i + 1] - points[i]
		var length := delta.length()
		if length < PREVIEW_MIN_LENGTH:
			inst.visible = false
			continue
		inst.visible = true
		inst.position = (points[i] + points[i + 1]) * 0.5 + Vector3(0.0, PREVIEW_LIFT, 0.0)
		inst.rotation.y = atan2(delta.x, delta.z)
		inst.scale = Vector3(width * PREVIEW_WIDTH_RATIO, 1.0, length)
	_preview.visible = false


# @AI:FN <=_transition_click, _on_tool_changed, _cancel_chain ; drop the curved ghost
func _hide_curve_preview() -> void:
	for inst in _preview_segments:
		inst.visible = false


# @AI:BLOCK tags=build,extend.chain
# @AI:FN <=main_input.gd:_build_click ; =>chain_builder.gd:create_chain
func _create_chain(from_node: int, to_node: int) -> int:
	return _chain_tool().create_chain(from_node, to_node)


# @AI:FN <=_create_chain ; one instance per build, owner callbacks keep the wiring one-way
# @AI:WHY edge_writer: _add_edge stays the single writer of new edges in this part
func _chain_tool() -> ChainBuilder:
	var tool := ChainBuilder.new()
	tool.graph = graph
	tool.topology = _topology
	tool.auto_junction = auto_junction
	tool.half_width = _build_width() * 0.5
	tool.edge_writer = Callable(self, "_add_edge")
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


# @AI:FN <=main_input.gd:_curve_click, _build_target, _attach_fresh_node, _update_preview ; width in use
func _build_width() -> float:
	if _preset_edge != null:
		return _preset_edge.width
	return _road_template.width if _road_template != null else _road_defaults.width
