class_name RoadBuilderBase
extends Node3D

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=scene_part1_foundation|deps=road_graph.gd,road_defaults.gd,road_edge.gd,lane.gd,road_mesh_builder.gd,road_topology.gd,hud.gd,camera_rig.gd,procedural_textures.gd,point_hit.gd,arm_handle_data.gd,junction_arm.gd,paint_mark.gd|next=main_ui.gd|risk=4
#@ai:split=part1/3|next=main_ui.gd
#@ai:tags=scene,world,markers,demo,hud.wiring,input.snap,state
# @AI:INVARIANT actions come from ProjectSettings input map
# @AI:INVARIANT first handle drag seeds both manual offsets from current auto controls
# @AI:HAZARD selection ids validated on every graph.changed: deleted ids must not linger
# @AI:INVARIANT arm gizmos exist only for HUD-checked arms of the selected junction (select tool)

# @AI:VAR pick radii; tuned against marker radii in _setup_markers
const DRAG_THRESHOLD_PX := 4.0
const NODE_PICK := 3.0
const EDGE_PICK := 1.5
const HANDLE_PICK := 1.4
const CONTROL_HANDLE_PICK := 2.4
const ANCHOR_PICK := 1.2
const MARK_PICK := 0.7
const JUNCTION_PAINT_MARGIN := 4.0
const MIN_RAY_SLOPE := 0.0001

# @AI:VAR build subdivision: a long leg becomes equal collinear edges
const AUTO_SEGMENT_LENGTH := 100.0
const AUTO_SEGMENT_MAX := 64
const AUTO_SEGMENT_NODE_CLEAR := 0.1
# @AI:VAR merge tool: nearest partner search radius around the clicked node
const MERGE_PICK_RADIUS := 3.0

# @AI:VAR gizmo layout: slide handle sits past the face so both handles never overlap
const ARM_SLIDE_GAP := 1.6
const ARM_LATERAL_LIMIT := 7.0
const ARM_SLIDE_LIMIT := 12.0

# @AI:VAR marker lifts: order must stay node > arm > handle > hover > road surface
const HOVER_LIFT := 0.055
const NODE_MARKER_LIFT := 0.09
const PREVIEW_LIFT := 0.085
const CONTROL_END_LIFT := 0.45
const CONTROL_HANDLE_LIFT := 0.55
const ARM_HANDLE_LIFT := 0.75
const PREVIEW_MIN_LENGTH := 0.5
const PREVIEW_WIDTH_RATIO := 0.96

# @AI:VAR marker geometry
const HOVER_RADIUS := 0.75
const HOVER_HEIGHT := 0.04
const HOVER_SEGMENTS := 24
const NODE_RADIUS := 1.55
const NODE_HEIGHT := 0.05
const NODE_SEGMENTS := 32
const PREVIEW_SIZE := Vector3(1.0, 0.04, 1.0)
const CONTROL_END_RADIUS := 0.3
const CONTROL_HANDLE_RADIUS := 0.42
const CONTROL_SEGMENTS := 20
const CONTROL_RINGS := 10
const ARM_RADIUS := 0.55
const ARM_HEIGHT := 1.1
const ARM_SEGMENTS := 16
const ARM_RINGS := 8

# @AI:VAR marker palette
const COLOR_HOVER := Color(1.0, 0.88, 0.45, 0.4)
const COLOR_NODE := Color(1.0, 0.72, 0.16, 0.55)
const COLOR_PREVIEW := Color(0.95, 0.9, 0.55, 0.25)
const COLOR_CONTROL_END := Color(0.95, 0.95, 0.85, 1.0)
const COLOR_HANDLE_A := Color(0.25, 0.6, 1.0, 1.0)
const COLOR_HANDLE_B := Color(1.0, 0.35, 0.25, 1.0)
const COLOR_ARM_LATERAL := Color(1.0, 0.8, 0.25, 1.0)
const COLOR_ARM_SLIDE := Color(0.3, 0.85, 0.95, 1.0)

# @AI:VAR environment: sky palette, sun pose, ground tiling
const SKY_TOP := Color(0.16, 0.26, 0.38)
const SKY_HORIZON := Color(0.56, 0.64, 0.7)
const SKY_GROUND_HORIZON := Color(0.27, 0.3, 0.29)
const SKY_GROUND_BOTTOM := Color(0.08, 0.1, 0.09)
const AMBIENT_ENERGY := 0.5
const SUN_ROTATION := Vector3(-58.0, -35.0, 0.0)
const SUN_COLOR := Color(1.0, 0.96, 0.88)
const SUN_ENERGY := 1.45
const GROUND_SIZE := 900.0
const GROUND_TILE := 8.0
const CAMERA_START_TARGET := Vector3(4.0, 0.0, 4.0)
const CAMERA_START_DISTANCE := 220.0

# @AI:VAR node dots: every graph node lights up while the split or merge tool is active
const NODE_DOT_RADIUS := 0.9
const NODE_DOT_HEIGHT := 0.045
const NODE_DOT_LIFT := 0.07
const COLOR_NODE_DOT := Color(0.3, 0.85, 1.0, 0.75)

# @AI:VAR dragged bezier end; A/B name the two control points
enum HandleId {
	NONE,
	A,
	B,
}


# @AI:FN drag session state; empty edge_id == not dragging
# @AI:INVARIANT anchor is captured at press time: slide never drifts while lateral changes
class ArmDrag extends RefCounted:
	# @AI:FN <=_sync_builder_dragging ; session open/close must reach the mesh builder
	var on_change: Callable = Callable()
	var edge_id: int = -1:
		set(value):
			edge_id = value
			if on_change.is_valid():
				on_change.call()
	var at_b := false
	var kind: int = ArmHandleData.Kind.LATERAL
	var anchor := Vector3.ZERO
	var left := Vector3.ZERO
	var outward := Vector3.ZERO
	var lateral := 0.0
	var slide := 0.0

	# @AI:FN <=main.gd mouse release ; back to idle
	func clear() -> void:
		edge_id = -1

	# @AI:FN <=main.gd:205 ; true while a drag session is live
	func is_active() -> bool:
		return edge_id != -1


# @AI:VAR engine refs created in _ready; null until then (guards in _process/_update_markers)
var graph: RoadGraph
var builder: RoadMeshBuilder
var camera_rig: CameraRig
var hud: RoadHUD

# @AI:VAR defaults applied to new edges and shown when nothing is selected
var _road_defaults := RoadDefaults.new()

# @AI:VAR eyedropper framework: target registry + last absorbed snapshot
var _eyedropper: EyedropperTool

# @AI:VAR absorbed road template: build mode copies it for every new edge
var _road_template: RoadEdge = null

# @AI:VAR graph surgery shared by auto junction, split tool and cross tool
var _topology: RoadTopology

# @AI:VAR auto junction gate: build tool splits crossed roads only while true
var _auto_junction := true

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
var _line_first: Dictionary = {}

# @AI:VAR paint owning the open quick editor; null = popup closed
var _popup_mark: PaintMark = null

# @AI:VAR line tool form: link style written by the HUD dropdown (index == MarkingForm)
var _line_form: int = RoadEdge.MarkingForm.SOLID
var _line_pattern: int = RoadEdge.MarkingPattern.AUTO
var _line_color: int = RoadEdge.MarkingColor.AUTO

# @AI:VAR node drag grab offset: the node keeps its grabbed point under the cursor
var _drag_grab := Vector3.ZERO

# @AI:VAR press pixel + threshold: a click that selects a node must not nudge it
var _press_px := Vector2.ZERO
var _drag_started: bool = false:
	set(value):
		_drag_started = value
		_sync_builder_dragging()

# @AI:VAR hover/preview/selection markers (created in _setup_markers, never freed)
var _hover_marker: MeshInstance3D
var _node_marker: MeshInstance3D
# @AI:VAR node dots: pooled instances reused across rebuilds, mesh+material shared
var _node_dots: Array[MeshInstance3D] = []
var _node_dot_mesh: CylinderMesh
var _node_dot_mat: Material
var _preview: MeshInstance3D

# @AI:VAR Bezier control markers: white ends + blue/red handles
var _ctrl_end_a: MeshInstance3D
var _ctrl_end_b: MeshInstance3D
var _ctrl_handle_a: MeshInstance3D
var _ctrl_handle_b: MeshInstance3D
var _dragging_handle: int = HandleId.NONE:
	set(value):
		_dragging_handle = value
		_sync_builder_dragging()

# @AI:VAR junction arm gizmos: checked arms in the HUD, two handles each (lateral/slide)
var _selected_arms: PackedInt32Array = []
var _arm_handles: Array[MeshInstance3D] = []
var _arm_handle_data: Array[ArmHandleData] = []
var _dragging_arm := ArmDrag.new()
var _arm_handle_mesh: Mesh
var _arm_mat_lateral: Material
var _arm_mat_slide: Material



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
	env.tonemap_mode = Environment.TONE_MAPPER_ACES
	world.environment = env
	add_child(world)

	var sun := DirectionalLight3D.new()
	sun.name = "Sun"
	sun.rotation_degrees = SUN_ROTATION
	sun.light_color = SUN_COLOR
	sun.light_energy = SUN_ENERGY
	sun.shadow_enabled = false
	add_child(sun)

	# @AI:VAR ground plane; uv1_scale 8m per tile matches texture grid
	var ground := MeshInstance3D.new()
	ground.name = "Ground"
	var plane := PlaneMesh.new()
	plane.size = Vector2(GROUND_SIZE, GROUND_SIZE)
	ground.mesh = plane
	var ground_mat := ProceduralTextures.ground_material()
	ground_mat.uv1_scale = Vector3(GROUND_SIZE / GROUND_TILE, GROUND_SIZE / GROUND_TILE, 1.0)
	ground.material_override = ground_mat
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ground)

	# @AI:VAR camera seeded off-centre so demo network fills the frame
	camera_rig = CameraRig.new()
	camera_rig.name = "CameraRig"
	camera_rig.target = CAMERA_START_TARGET
	camera_rig.distance = CAMERA_START_DISTANCE
	add_child(camera_rig)



# @AI:BLOCK tags=markers,gizmo
# @AI:FN called from _ready only; flat cylinder/box/sphere markers, y-stacked above road
func _setup_markers() -> void:
	_hover_marker = MeshInstance3D.new()
	_hover_marker.name = "HoverMarker"
	var hover_mesh := CylinderMesh.new()
	hover_mesh.top_radius = HOVER_RADIUS
	hover_mesh.bottom_radius = HOVER_RADIUS
	hover_mesh.height = HOVER_HEIGHT
	hover_mesh.radial_segments = HOVER_SEGMENTS
	_hover_marker.mesh = hover_mesh
	_hover_marker.material_override = ProceduralTextures.marker_material(COLOR_HOVER)
	_hover_marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_hover_marker.visible = false
	add_child(_hover_marker)

	_node_marker = MeshInstance3D.new()
	_node_marker.name = "NodeSelection"
	var node_mesh := CylinderMesh.new()
	node_mesh.top_radius = NODE_RADIUS
	node_mesh.bottom_radius = NODE_RADIUS
	node_mesh.height = NODE_HEIGHT
	node_mesh.radial_segments = NODE_SEGMENTS
	_node_marker.mesh = node_mesh
	_node_marker.material_override = ProceduralTextures.marker_material(COLOR_NODE)
	_node_marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_node_marker.visible = false
	add_child(_node_marker)

	# @AI:VAR dot mesh shared by every pooled node marker, instances are grown on demand
	_node_dot_mesh = CylinderMesh.new()
	_node_dot_mesh.top_radius = NODE_DOT_RADIUS
	_node_dot_mesh.bottom_radius = NODE_DOT_RADIUS
	_node_dot_mesh.height = NODE_DOT_HEIGHT
	_node_dot_mesh.radial_segments = HOVER_SEGMENTS
	_node_dot_mat = ProceduralTextures.marker_material(COLOR_NODE_DOT)

	_preview = MeshInstance3D.new()
	_preview.name = "BuildPreview"
	var preview_mesh := BoxMesh.new()
	preview_mesh.size = PREVIEW_SIZE
	_preview.mesh = preview_mesh
	_preview.material_override = ProceduralTextures.marker_material(COLOR_PREVIEW)
	_preview.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_preview.visible = false
	add_child(_preview)

	# @AI:VAR ends white, handle A blue, handle B red (matches HUD hint)
	_ctrl_end_a = _make_control_marker("ControlEndA", CONTROL_END_RADIUS, COLOR_CONTROL_END)
	_ctrl_end_b = _make_control_marker("ControlEndB", CONTROL_END_RADIUS, COLOR_CONTROL_END)
	_ctrl_handle_a = _make_control_marker("ControlHandleA", CONTROL_HANDLE_RADIUS, COLOR_HANDLE_A)
	_ctrl_handle_b = _make_control_marker("ControlHandleB", CONTROL_HANDLE_RADIUS, COLOR_HANDLE_B)

	# @AI:VAR arm gizmo: shared sphere + colours; instances are rebuilt per selection
	var arm_mesh := SphereMesh.new()
	arm_mesh.radius = ARM_RADIUS
	arm_mesh.height = ARM_HEIGHT
	arm_mesh.radial_segments = ARM_SEGMENTS
	arm_mesh.rings = ARM_RINGS
	_arm_handle_mesh = arm_mesh
	_arm_mat_lateral = ProceduralTextures.marker_material(COLOR_ARM_LATERAL)
	_arm_mat_slide = ProceduralTextures.marker_material(COLOR_ARM_SLIDE)


# @AI:FN <=_setup_markers x4 ; sphere marker factory, starts hidden
func _make_control_marker(marker_name: String, radius: float, color: Color) -> MeshInstance3D:
	var marker := MeshInstance3D.new()
	marker.name = marker_name
	var sphere := SphereMesh.new()
	sphere.radius = radius
	sphere.height = radius * 2.0
	sphere.radial_segments = CONTROL_SEGMENTS
	sphere.rings = CONTROL_RINGS
	marker.mesh = sphere
	marker.material_override = ProceduralTextures.marker_material(color)
	marker.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	marker.visible = false
	add_child(marker)
	return marker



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
# @AI:WHY template wins: the HUD must show what the next road will actually use
func _push_default_params() -> void:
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
	_cross_first_edge = -1
	_line_first = {}
	_popup_mark = null
	if builder != null:
		builder.set_pending_anchor({})
	if hud != null:
		hud.close_marking_popup()
		hud.highlight_marking_row(0)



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


# @AI:FN <=hud.lane_forward_changed -> RoadGraph.set_lane_forward
func _on_lane_forward_changed(index: int, forward: bool) -> void:
	if _selected_edge == -1:
		return
	graph.set_lane_forward(_selected_edge, index, forward)


# @AI:FN <=hud.lane_width_changed -> RoadGraph.set_lane_width ; locked width follows delta
func _on_lane_width_changed(index: int, width: float) -> void:
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		Log.warn("lane width ignored: no selected edge", "main_base", "_on_lane_width_changed")
		return
	var edge := graph.edges[_selected_edge]
	if index < 0 or index >= edge.lane_group.lanes.size():
		Log.warn("lane width ignored: edge=%d index=%d out of range" % [_selected_edge, index], "main_base", "_on_lane_width_changed")
		return
	var previous := edge.lane_group.lanes[index].width
	graph.set_lane_width(_selected_edge, index, width)
	_apply_lane_width_delta(edge, width - previous)


# @AI:FN <=hud.lane_kind_changed -> RoadGraph.set_lane_kind ; drives tint layers
func _on_lane_kind_changed(index: int, kind: int) -> void:
	if _selected_edge == -1:
		return
	graph.set_lane_kind(_selected_edge, index, kind)


# @AI:FN <=hud.lane_setback_changed -> RoadGraph.set_lane_setback ; manual stop-line retreat
func _on_lane_setback_changed(index: int, value: float) -> void:
	if _selected_edge == -1:
		return
	graph.set_lane_setback(_selected_edge, index, value)


# @AI:FN <=hud.bike_setback_changed -> RoadGraph.set_bike_setback ; side strip retreat
func _on_bike_setback_changed(left: bool, value: float) -> void:
	if _selected_edge == -1:
		return
	graph.set_bike_setback(_selected_edge, left, value)


# @AI:FN <=hud.lane_speed_changed -> RoadGraph.set_lane_speed ; 0 = no limit
func _on_lane_speed_changed(index: int, speed: int) -> void:
	if _selected_edge == -1:
		return
	graph.set_lane_speed(_selected_edge, index, speed)


# @AI:FN <=hud.lane_speeds_changed -> RoadGraph.set_lane_speeds ; whole group mode
func _on_lane_speeds_changed(speeds: PackedInt32Array) -> void:
	if _selected_edge == -1:
		return
	graph.set_lane_speeds(_selected_edge, speeds)


# @AI:FN <=hud.lane_offset_changed -> RoadGraph.set_lane_offset
func _on_lane_offset_changed(value: float) -> void:
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	graph.set_lane_offset(_selected_edge, value)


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
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	graph.set_marking_form(_selected_edge, slot, form)


# @AI:FN <=hud.marking_pattern_changed -> RoadGraph.set_marking_pattern
func _on_marking_pattern_changed(slot: int, pattern: int) -> void:
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	graph.set_marking_pattern(_selected_edge, slot, pattern)


# @AI:FN <=hud.marking_color_changed -> RoadGraph.set_marking_color
func _on_marking_color_changed(slot: int, color: int) -> void:
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	graph.set_marking_color(_selected_edge, slot, color)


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
	if not graph.edges.has(edge_id):
		return
	graph.set_edge_end_offset(edge_id, at_b, lateral, slide)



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


# @AI:FN <=crosswalk handlers ; "x:<edge>:<slot>" -> [edge, slot]
# @AI:INVARIANT empty array when the key is malformed: callers skip the write
func _parse_crosswalk_key(key: String) -> PackedInt32Array:
	var ids := PackedInt32Array()
	if not key.begins_with("x:"):
		return ids
	var parts := key.substr(2).split(":")
	if parts.size() != 2:
		return ids
	for part in parts:
		ids.append(int(part))
	return ids


# @AI:FN <=_build_junction_markings ; row key of one custom paint link
func _junction_custom_key(id: int) -> String:
	return "c:%d" % id


# @AI:FN <=_build_junction_markings, _junction_marking_key_for ; row key of one transition seam
func _junction_transition_key(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> String:
	return "t:%d:%d:%d:%d:%d" % [nid, edge_a, slot_a, edge_b, slot_b]


# @AI:FN <=junction marking handlers ; "t:" key -> [node, edge_a, slot_a, edge_b, slot_b]
# @AI:INVARIANT empty array when the key is malformed: callers skip the write
func _parse_transition_key(key: String) -> PackedInt32Array:
	var ids := PackedInt32Array()
	if not key.begins_with("t:"):
		return ids
	var parts := key.substr(2).split(":")
	if parts.size() != 5:
		return ids
	for part in parts:
		ids.append(int(part))
	return ids


# @AI:FN <=_build_junction_markings ; true when either link vertex sits on the node
func _link_touches_node(link: Dictionary, nid: int) -> bool:
	return int(link["a"].get("node", -1)) == nid or int(link["b"].get("node", -1)) == nid



# @AI:BLOCK tags=arm.gizmo,pick
# @AI:FN <=_select_click ; nearest arm gizmo within HANDLE_PICK, else null
func _try_pick_arm_handle(point: Vector3) -> ArmHandleData:
	var best: ArmHandleData
	var best_distance := HANDLE_PICK
	for data in _arm_handle_data:
		var distance := RoadGeometry.flat_distance(point, data.position)
		if distance < best_distance:
			best_distance = distance
			best = data
	return best


# @AI:FN <=_select_click ; captures a press-time anchor so slide never drifts
func _begin_arm_drag(data: ArmHandleData) -> void:
	var face := data.face
	_dragging_arm.on_change = _sync_builder_dragging
	_dragging_arm.edge_id = data.edge_id
	_dragging_arm.at_b = data.at_b
	_dragging_arm.kind = data.kind
	_dragging_arm.anchor = face.center - face.left * face.lateral - face.outward * face.slide
	_dragging_arm.left = face.left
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


# @AI:FN <=_process, _unhandled_input ; screen ray -> y=0 plane, miss when parallel/behind
func _ground_point_at(screen_pos: Vector2) -> PointHit:
	if camera_rig == null:
		return PointHit.miss()
	var camera := camera_rig.get_camera()
	if camera == null:
		return PointHit.miss()
	var origin := camera.project_ray_origin(screen_pos)
	var direction := camera.project_ray_normal(screen_pos)
	if absf(direction.y) < MIN_RAY_SLOPE:
		return PointHit.miss()
	var t := -origin.y / direction.y
	if t <= 0.0:
		return PointHit.miss()
	return PointHit.hit(origin + direction * t)


# @AI:FN free placement; y forced 0 so all nodes stay planar
func _snap_point(point: Vector3) -> Vector3:
	return Vector3(point.x, 0.0, point.z)


# @AI:FN <=_build_target, _process preview ; node snap only while auto junction is on
func _snap_target(point: Vector3) -> int:
	if not _auto_junction:
		return -1
	return graph.nearest_node(point, NODE_PICK)


# @AI:FN <=_build_click ; one edge, or a chain that stops at every auto junction
func _create_chain(from_node: int, to_node: int) -> int:
	if not graph.nodes.has(from_node):
		Log.warn("chain rejected: from_node=%d missing" % from_node, "main_base", "_create_chain")
		return to_node if graph.nodes.has(to_node) else -1
	if not graph.nodes.has(to_node):
		Log.warn("chain rejected: to_node=%d missing" % to_node, "main_base", "_create_chain")
		return from_node
	if graph.edge_between(from_node, to_node) != -1:
		Log.debug("chain skipped: edge %d-%d exists" % [from_node, to_node], "main_base", "_create_chain")
		return to_node
	Log.debug("chain start %d -> %d" % [from_node, to_node], "main_base", "_create_chain")
	if not _auto_junction:
		_add_subdivided_edge(from_node, to_node)
		return to_node
	var from_pos := graph.nodes[from_node]
	var to_pos := graph.nodes[to_node]
	var skip: PackedInt32Array = [from_node, to_node]
	var crossings := _topology.segment_crossings(from_pos, to_pos, skip)
	# @AI:VAR chain stops: split nodes + existing nodes the leg runs through
	var entries: Array[Dictionary] = []
	var span := to_pos - from_pos
	var span_squared := maxf(span.length_squared(), 0.000001)
	for nid in _topology.apply_crossings(crossings, skip):
		if not graph.nodes.has(nid):
			continue
		entries.append({"ta": (graph.nodes[nid] - from_pos).dot(span) / span_squared, "node": nid})
	entries.append_array(_topology.node_hits_on_leg(from_pos, to_pos, skip))
	# @AI:VAR planned arm: the new road itself trims the junction, so it joins the reach test
	var planned: Array[Vector3] = []
	var leg_dir := span.normalized()
	if leg_dir.length() > RoadGeometry.EPS:
		planned.append(leg_dir)
		planned.append(-leg_dir)
	# @AI:WHY existing nodes beside the junction get welded before the new legs land
	for entry in entries:
		_topology.absorb_short_arms(int(entry["node"]), skip, planned, _build_width() * 0.5)
	entries.sort_custom(_chain_entry_less)
	var chain: PackedInt32Array = [from_node]
	for entry in entries:
		var nid := int(entry["node"])
		if not graph.nodes.has(nid):
			continue
		if chain[chain.size() - 1] != nid:
			chain.append(nid)
	if chain[chain.size() - 1] != to_node:
		chain.append(to_node)
	for i in range(chain.size() - 1):
		if graph.edge_between(chain[i], chain[i + 1]) == -1:
			_add_subdivided_edge(chain[i], chain[i + 1])
	# @AI:WHY only now the junctions exist: the real trim is known and drives the final weld
	for nid in chain:
		_topology.absorb_inside_trim(nid, skip)
	if not graph.nodes.has(to_node):
		return from_node if graph.nodes.has(from_node) else -1
	return to_node


# @AI:FN <=_create_chain ; ascending position along the new leg
func _chain_entry_less(a: Dictionary, b: Dictionary) -> bool:
	return float(a["ta"]) < float(b["ta"])


# @AI:FN <=_add_subdivided_edge, _create_chain ; single writer of new edge creation
# @AI:WHY template branch: an absorbed road must reproduce every parameter, not the defaults
func _add_edge(a: int, b: int) -> int:
	if _road_template != null:
		return graph.add_edge_from_template(a, b, _road_template)
	return graph.add_edge(a, b, _road_defaults)


# @AI:FN <=_create_chain, _build_target, _attach_fresh_node, _update_preview ; width in use
func _build_width() -> float:
	return _road_template.width if _road_template != null else _road_defaults.width


# @AI:FN <=_create_chain ; cut a long leg into n equal collinear edges
# @AI:WHY interior nodes sit on the straight lerp: deg-2 seams skip their band, paint stays continuous
func _add_subdivided_edge(a: int, b: int) -> void:
	if not graph.nodes.has(a) or not graph.nodes.has(b):
		return
	var from_pos := graph.nodes[a]
	var to_pos := graph.nodes[b]
	if _has_node_on_leg(a, b, from_pos, to_pos):
		Log.debug("subdivide skipped: leg %d-%d already carries a node" % [a, b], "main_base", "_add_subdivided_edge")
		return
	var count := clampi(int(ceil(from_pos.distance_to(to_pos) / AUTO_SEGMENT_LENGTH)), 1, AUTO_SEGMENT_MAX)
	Log.debug("subdivide leg %d-%d segments=%d" % [a, b, count], "main_base", "_add_subdivided_edge")
	var previous := a
	for i in range(1, count):
		var node_id := graph.add_node(from_pos.lerp(to_pos, float(i) / float(count)))
		if _add_edge(previous, node_id) == -1:
			Log.error("subdivide failed: add edge %d-%d" % [previous, node_id], "", "main_base", "_add_subdivided_edge")
			return
		previous = node_id
	_add_edge(previous, b)


# @AI:FN <=_add_subdivided_edge ; true when the leg already carries an interior node
# @AI:WHY a rebuilt road must not stack a second subdivided copy on the same line
func _has_node_on_leg(a: int, b: int, from_pos: Vector3, to_pos: Vector3) -> bool:
	for nid in graph.nodes:
		if nid == a or nid == b:
			continue
		if RoadGeometry.distance_to_segment(graph.nodes[nid], from_pos, to_pos) < AUTO_SEGMENT_NODE_CLEAR:
			return true
	return false
