class_name RoadBuilderBase
extends Node3D

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=scene_part1_foundation|deps=road_graph.gd,road_defaults.gd,road_edge.gd,lane.gd,road_mesh_builder.gd,road_topology.gd,hud.gd,camera_rig.gd,procedural_textures.gd,point_hit.gd,arm_handle_data.gd,junction_arm.gd,paint_mark.gd,undo_history.gd,sidewalk_prop_builder.gd|next=main_ui.gd|risk=4
#@ai:split=part1/3|next=main_ui.gd
#@ai:tags=scene,world,markers,demo,hud.wiring,input.snap,snap.angle,state,undo,redo,history,autosave,dirty,unsaved
# @AI:INVARIANT actions come from ProjectSettings input map
# @AI:INVARIANT first handle drag seeds both manual offsets from current auto controls
# @AI:HAZARD selection ids validated on every graph.changed: deleted ids must not linger
# @AI:INVARIANT arm gizmos exist only for HUD-checked arms of the selected junction (select tool)

# @AI:VAR pick radii; tuned against marker radii in _setup_markers
const DRAG_THRESHOLD_PX := 4.0
# @AI:VAR radial wheel: a right drag past this many pixels opens the tool wheel
const RADIAL_OPEN_THRESHOLD_PX := 26.0
const NODE_PICK := 2.2
const EDGE_PICK := 1.2
const HANDLE_PICK := 2.6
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

# @AI:VAR gizmo layout: slide handle sits past the face so it never overlaps the face edge
const ARM_SLIDE_GAP := 3.2
const ARM_SLIDE_LIMIT := 12.0

# @AI:VAR marker lifts: order must stay node > arm > handle > hover > road surface
const HOVER_LIFT := 0.055
const NODE_MARKER_LIFT := 0.09
const PREVIEW_LIFT := 0.085
const CONTROL_END_LIFT := 0.70
const CONTROL_HANDLE_LIFT := 0.85
const ARM_HANDLE_LIFT := 1.15
const PREVIEW_MIN_LENGTH := 0.5
const PREVIEW_WIDTH_RATIO := 0.96

# @AI:VAR shift constraint: free placements snap to this bearing step around the anchor
const ANGLE_SNAP_STEP_DEG := 15.0
const ANGLE_SNAP_MIN_LENGTH := 2.0

# @AI:VAR gizmo rings: outer-inner drives tube size, every ring lies flat on the asphalt
const RING_RINGS := 48
const RING_SEGMENTS := 10
const RING_GROUND_OFFSET := 0.02
const HOVER_RING_OUTER := 0.85
const HOVER_RING_INNER := 0.74
const HOVER_CORE_RADIUS := 0.12
const HOVER_CORE_HEIGHT := 0.04
const HOVER_SEGMENTS := 24
const NODE_RING_OUTER := 2.70
const NODE_RING_INNER := 2.40
const NODE_CORE_RADIUS := 0.58
const NODE_CORE_LIFT := 1.95
const NODE_DOT_OUTER := 1.55
const NODE_DOT_INNER := 1.35

# @AI:VAR preview plane: unit quad scaled to width x length by main.gd
const PREVIEW_SIZE := Vector2(1.0, 1.0)

# @AI:VAR control cores: 4-sided sphere reads as a faceted diamond, pin ties it to its ground ring
const CONTROL_END_RADIUS := 0.50
const CONTROL_HANDLE_RADIUS := 0.66
const CONTROL_SEGMENTS := 4
const CONTROL_RINGS := 2
const CONTROL_RING_SCALE := 1.7
const CONTROL_RING_WIDTH := 0.30
const CONTROL_PIN_RADIUS := 0.06
const LINK_RADIUS := 0.06
const LINK_LIFT := 0.06
const LINK_ALPHA := 0.45
const LINK_SEGMENTS := 8

# @AI:VAR arm arrows: single headed arrow = outward slide
const ARM_SHAFT_RADIUS := 0.15
const ARM_SHAFT_SEGMENTS := 12
const ARM_HEAD_RADIUS := 0.50
const ARM_HEAD_LENGTH := 0.75
const ARM_HEAD_SEGMENTS := 16
const ARM_SLIDE_LENGTH := 2.6

# @AI:VAR gizmo hover: the pickable parts grow in place, the ground ring never leaves the road
const GIZMO_HOVER_SCALE := 1.18

# @AI:VAR marker palette
const COLOR_HOVER := Color(1.0, 0.88, 0.45, 0.65)
const COLOR_NODE := Color(1.0, 0.72, 0.16, 0.75)
const COLOR_PREVIEW := Color(0.95, 0.9, 0.55, 0.22)
const COLOR_CONTROL_END := Color(0.95, 0.95, 0.85, 1.0)
const COLOR_HANDLE_A := Color(0.25, 0.6, 1.0, 1.0)
const COLOR_HANDLE_B := Color(1.0, 0.35, 0.25, 1.0)
const COLOR_ARM_SLIDE := Color(0.3, 0.85, 0.95, 1.0)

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
const SUN_ANGULAR_DIAMETER := 0.6
const SUN_SHADOW_DISTANCE := 220.0
const SUN_SHADOW_SPLIT_1 := 0.08
const SUN_SHADOW_SPLIT_2 := 0.2
const SUN_SHADOW_SPLIT_3 := 0.5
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
const GROUND_TILE := 8.0
const CAMERA_START_TARGET := Vector3(4.0, 0.0, 4.0)
const CAMERA_START_DISTANCE := 220.0

# @AI:VAR node dots: every graph node lights up while the split or merge tool is active
const NODE_DOT_LIFT := 0.07
const COLOR_NODE_DOT := Color(0.3, 0.85, 1.0, 0.75)

# @AI:VAR dragged bezier end; A/B name the two control points
enum HandleId {
	NONE,
	A,
	B,
}

# @AI:VAR autosave: idle delay after the last edit, reserved slot id far from user slots
const AUTOSAVE_IDLE_MSEC := 45000
const AUTOSAVE_SLOT := 9999
const AUTOSAVE_BASE := "自动保存"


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
	var anchor := Vector3.ZERO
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

# @AI:VAR preserve curves: build never welds nearby nodes, so no existing road is bent
# @AI:WHY default on: a new road must not bend the roads it meets
# @AI:WHY it does not gate the short arm absorb: folding a degenerate sliver bends nothing
var _preserve_curves := true

# @AI:VAR transition first arm: empty = waiting for the first end pick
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

# @AI:VAR hover throttle: the pick pass runs only after input, camera motion or a graph edit
var _hover_dirty := true
var _hover_px := Vector2.INF
var _hover_cam := Transform3D()
var _hover_view := Vector2.ZERO
var _hover_shift := false

# @AI:VAR radial wheel state: press anchor, pending right click, wheel already shown
var _radial_anchor := Vector2.ZERO
var _radial_pending := false
var _radial_shown := false

# @AI:VAR hover/preview/selection markers (created in _setup_markers, never freed)
var _hover_marker: Node3D
var _node_marker: Node3D
# @AI:VAR node dots: pooled instances reused across rebuilds, mesh+material shared
var _node_dots: Array[MeshInstance3D] = []
var _node_dot_mesh: TorusMesh
var _node_dot_mat: Material
var _preview: MeshInstance3D

# @AI:VAR Bezier control markers: ground ring + pin + floating core, white ends, blue/red handles
var _ctrl_end_a: Node3D
var _ctrl_end_b: Node3D
var _ctrl_handle_a: Node3D
var _ctrl_handle_b: Node3D
# @AI:VAR tangent guides: rod on the asphalt from each handle to its own end
var _ctrl_link_a: MeshInstance3D
var _ctrl_link_b: MeshInstance3D
var _ctrl_link_mesh: CylinderMesh
var _dragging_handle: int = HandleId.NONE:
	set(value):
		_dragging_handle = value
		_sync_builder_dragging()

# @AI:VAR junction arm gizmos: checked arms in the HUD, one slide arrow each
var _selected_arms: PackedInt32Array = []
var _arm_handles: Array[Node3D] = []
var _arm_handle_data: Array[ArmHandleData] = []
var _dragging_arm := ArmDrag.new()
var _arm_shaft_mesh: CylinderMesh
var _arm_head_mesh: CylinderMesh
var _arm_mat_slide: Material

# @AI:VAR hovered gizmo: saved scale+material per part, restored when the cursor leaves
var _hover_gizmo: Node3D
var _hover_root_scale := Vector3.ONE
var _hover_parts: Array[Node3D] = []
var _hover_part_scales: Array[Vector3] = []
var _hover_materials: Array[Material] = []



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

	# @AI:VAR ground plane; uv1_scale 8m per tile matches texture grid
	var ground := MeshInstance3D.new()
	ground.name = "Ground"
	var plane := PlaneMesh.new()
	plane.size = Vector2(GROUND_SIZE, GROUND_SIZE)
	ground.mesh = plane
	var ground_mat := ProceduralTextures.ground_material()
	var tiles := GROUND_SIZE / GROUND_TILE
	ground_mat.uv1_scale = Vector3(tiles, tiles, 1.0)
	ground.material_override = ground_mat
	ground.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(ground)

	# @AI:VAR camera seeded off-centre so demo network fills the frame
	camera_rig = CameraRig.new()
	camera_rig.name = "CameraRig"
	camera_rig.target = CAMERA_START_TARGET
	camera_rig.distance = CAMERA_START_DISTANCE
	add_child(camera_rig)



# @AI:BLOCK tags=markers,gizmo,ring,arrow
# @AI:FN called from _ready only; every gizmo is a ground ring plus a floating core
# @AI:WHY ring+core: the ring reads the pick area on the asphalt, the core reads the type in 3D
func _setup_markers() -> void:
	_hover_marker = Node3D.new()
	_hover_marker.name = "HoverMarker"
	var hover_ring := _make_ring("Ring", HOVER_RING_OUTER, HOVER_RING_INNER, COLOR_HOVER)
	hover_ring.position.y = -HOVER_LIFT + RING_GROUND_OFFSET
	_hover_marker.add_child(hover_ring)
	var hover_core := MeshInstance3D.new()
	hover_core.name = "Core"
	var hover_dot := CylinderMesh.new()
	hover_dot.top_radius = HOVER_CORE_RADIUS
	hover_dot.bottom_radius = HOVER_CORE_RADIUS
	hover_dot.height = HOVER_CORE_HEIGHT
	hover_dot.radial_segments = HOVER_SEGMENTS
	hover_core.mesh = hover_dot
	hover_core.material_override = ProceduralTextures.gizmo_material(COLOR_HOVER)
	hover_core.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_hover_marker.add_child(hover_core)
	_hover_marker.visible = false
	add_child(_hover_marker)

	_node_marker = Node3D.new()
	_node_marker.name = "NodeSelection"
	var node_ring := _make_ring("Ring", NODE_RING_OUTER, NODE_RING_INNER, COLOR_NODE)
	node_ring.position.y = -NODE_MARKER_LIFT + RING_GROUND_OFFSET
	_node_marker.add_child(node_ring)
	var node_core := _make_core("Core", NODE_CORE_RADIUS, COLOR_NODE)
	node_core.position.y = NODE_CORE_LIFT
	_node_marker.add_child(node_core)
	_node_marker.visible = false
	add_child(_node_marker)

	# @AI:VAR dot mesh shared by every pooled node marker, instances are grown on demand
	_node_dot_mesh = TorusMesh.new()
	_node_dot_mesh.outer_radius = NODE_DOT_OUTER
	_node_dot_mesh.inner_radius = NODE_DOT_INNER
	_node_dot_mesh.rings = RING_RINGS
	_node_dot_mesh.ring_segments = RING_SEGMENTS
	_node_dot_mat = ProceduralTextures.gizmo_material(COLOR_NODE_DOT)

	# @AI:VAR preview: unit plane, main.gd scales x to width and z to length
	_preview = MeshInstance3D.new()
	_preview.name = "BuildPreview"
	var preview_mesh := PlaneMesh.new()
	preview_mesh.size = PREVIEW_SIZE
	_preview.mesh = preview_mesh
	_preview.material_override = ProceduralTextures.gizmo_border_material(COLOR_PREVIEW)
	_preview.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_preview.visible = false
	add_child(_preview)

	# @AI:VAR ends white, handle A blue, handle B red (matches HUD hint)
	_ctrl_end_a = _make_control_marker("ControlEndA", CONTROL_END_RADIUS, CONTROL_END_LIFT, COLOR_CONTROL_END)
	_ctrl_end_b = _make_control_marker("ControlEndB", CONTROL_END_RADIUS, CONTROL_END_LIFT, COLOR_CONTROL_END)
	_ctrl_handle_a = _make_control_marker("ControlHandleA", CONTROL_HANDLE_RADIUS, CONTROL_HANDLE_LIFT, COLOR_HANDLE_A)
	_ctrl_handle_b = _make_control_marker("ControlHandleB", CONTROL_HANDLE_RADIUS, CONTROL_HANDLE_LIFT, COLOR_HANDLE_B)

	# @AI:VAR tangent guides: one unit rod shared, aimed by main_ui on every marker refresh
	_ctrl_link_mesh = CylinderMesh.new()
	_ctrl_link_mesh.top_radius = LINK_RADIUS
	_ctrl_link_mesh.bottom_radius = LINK_RADIUS
	_ctrl_link_mesh.height = 1.0
	_ctrl_link_mesh.radial_segments = LINK_SEGMENTS
	_ctrl_link_mesh.rings = 1
	_ctrl_link_a = _make_link("ControlLinkA", COLOR_HANDLE_A)
	_ctrl_link_b = _make_link("ControlLinkB", COLOR_HANDLE_B)

	# @AI:VAR arm gizmo: shared rod + cone, instances are rebuilt per selection
	_arm_shaft_mesh = CylinderMesh.new()
	_arm_shaft_mesh.top_radius = ARM_SHAFT_RADIUS
	_arm_shaft_mesh.bottom_radius = ARM_SHAFT_RADIUS
	_arm_shaft_mesh.height = 1.0
	_arm_shaft_mesh.radial_segments = ARM_SHAFT_SEGMENTS
	_arm_shaft_mesh.rings = 1
	_arm_head_mesh = CylinderMesh.new()
	_arm_head_mesh.top_radius = 0.0
	_arm_head_mesh.bottom_radius = ARM_HEAD_RADIUS
	_arm_head_mesh.height = ARM_HEAD_LENGTH
	_arm_head_mesh.radial_segments = ARM_HEAD_SEGMENTS
	_arm_head_mesh.rings = 1
	_arm_mat_slide = ProceduralTextures.gizmo_material(COLOR_ARM_SLIDE)


# @AI:BLOCK tags=gizmo,factory
# @AI:FN <=_setup_markers/_make_control_marker ; flat torus reads as a painted ring on the road
func _make_ring(ring_name: String, outer: float, inner: float, color: Color) -> MeshInstance3D:
	var ring := MeshInstance3D.new()
	ring.name = ring_name
	var torus := TorusMesh.new()
	torus.outer_radius = outer
	torus.inner_radius = inner
	torus.rings = RING_RINGS
	torus.ring_segments = RING_SEGMENTS
	ring.mesh = torus
	ring.material_override = ProceduralTextures.gizmo_material(color)
	ring.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return ring


# @AI:FN <=_make_control_marker/_setup_markers ; 4-sided sphere reads as a faceted diamond
func _make_core(core_name: String, radius: float, color: Color) -> MeshInstance3D:
	var core := MeshInstance3D.new()
	core.name = core_name
	var gem := SphereMesh.new()
	gem.radius = radius
	gem.height = radius * 2.0
	gem.radial_segments = CONTROL_SEGMENTS
	gem.rings = CONTROL_RINGS
	core.mesh = gem
	core.material_override = ProceduralTextures.gizmo_material(color)
	core.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return core


# @AI:FN <=_make_control_marker ; thin stem from the ground ring up to the core
func _make_pin(pin_name: String, length: float, color: Color) -> MeshInstance3D:
	var pin := MeshInstance3D.new()
	pin.name = pin_name
	var rod := CylinderMesh.new()
	rod.top_radius = CONTROL_PIN_RADIUS
	rod.bottom_radius = CONTROL_PIN_RADIUS
	rod.height = length
	rod.radial_segments = LINK_SEGMENTS
	rod.rings = 1
	pin.mesh = rod
	pin.material_override = ProceduralTextures.gizmo_material(color)
	pin.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return pin


# @AI:FN <=_setup_markers x4 ; diamond core + ground ring + pin, root sits at the lifted core
# @AI:INVARIANT root position keeps main_ui's "+ lift" contract: children compensate by -lift
func _make_control_marker(marker_name: String, radius: float, lift: float, color: Color) -> Node3D:
	var marker := Node3D.new()
	marker.name = marker_name
	marker.add_child(_make_core("Core", radius, color))
	var ring := _make_ring("Ring", radius * CONTROL_RING_SCALE, radius * (CONTROL_RING_SCALE - CONTROL_RING_WIDTH), color)
	ring.position.y = -lift + RING_GROUND_OFFSET
	marker.add_child(ring)
	# @AI:WHY pin stops at the core tip: a pin ending inside the diamond shows through its facets
	var pin_length := lift - radius + CONTROL_PIN_RADIUS
	var pin := _make_pin("Pin", pin_length, color)
	pin.position.y = -lift + pin_length * 0.5
	marker.add_child(pin)
	marker.visible = false
	add_child(marker)
	return marker


# @AI:FN <=_setup_markers x2 ; shared unit rod, aim and length are written by main_ui
func _make_link(link_name: String, color: Color) -> MeshInstance3D:
	var link := MeshInstance3D.new()
	link.name = link_name
	link.mesh = _ctrl_link_mesh
	link.material_override = ProceduralTextures.gizmo_material(Color(color, LINK_ALPHA))
	link.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	link.visible = false
	add_child(link)
	return link


# @AI:BLOCK tags=gizmo,hover,feedback
# @AI:FN <=main_ui.gd:_update_gizmo_hover ; brighten + pop one gizmo under the cursor
# @AI:WHY arms pop by root scale: stretching the rod alone pushes it out of its cone head
func _set_hover_gizmo(target: Node3D, color: Color) -> void:
	if target == _hover_gizmo:
		return
	_clear_hover_gizmo()
	if target == null or not is_instance_valid(target):
		return
	var hover_mat := ProceduralTextures.gizmo_hover_material(color)
	var core := target.get_node_or_null("Core")
	_hover_gizmo = target
	_hover_root_scale = target.scale
	# @AI:WHY core only for markers: a root scale would drag the ground ring under the asphalt
	if core == null:
		target.scale = target.scale * GIZMO_HOVER_SCALE
		_collect_hover_parts(target, hover_mat, false)
	else:
		_collect_hover_parts(core, hover_mat, true)


# @AI:FN <=_set_hover_gizmo ; swaps the material and, for markers, pops the mesh itself
func _collect_hover_parts(node: Node3D, hover_mat: Material, pop: bool) -> void:
	var mesh_part := node as MeshInstance3D
	if mesh_part != null:
		_hover_parts.append(mesh_part)
		_hover_part_scales.append(mesh_part.scale)
		_hover_materials.append(mesh_part.material_override)
		mesh_part.material_override = hover_mat
		if pop:
			mesh_part.scale = mesh_part.scale * GIZMO_HOVER_SCALE
		return
	for child in node.get_children():
		var child_node := child as Node3D
		if child_node != null:
			_collect_hover_parts(child_node, hover_mat, pop)


# @AI:FN <=_set_hover_gizmo ; =>main_ui.gd:_rebuild_arm_handles must call it before free()
func _clear_hover_gizmo() -> void:
	if _hover_gizmo != null and is_instance_valid(_hover_gizmo):
		_hover_gizmo.scale = _hover_root_scale
		for i in _hover_parts.size():
			if is_instance_valid(_hover_parts[i]):
				_hover_parts[i].scale = _hover_part_scales[i]
				_hover_parts[i].material_override = _hover_materials[i]
	_hover_gizmo = null
	_hover_root_scale = Vector3.ONE
	_hover_parts.clear()
	_hover_part_scales.clear()
	_hover_materials.clear()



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
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "lane.forward")
		return
	graph.set_lane_forward(_selected_edge, index, forward)
	_history.commit(graph, "lane.forward")


# @AI:FN <=hud.lane_width_changed -> RoadGraph.set_lane_width ; locked width follows delta
func _on_lane_width_changed(index: int, width: float) -> void:
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		Log.warn("lane width ignored: no selected edge", "main_base", "_on_lane_width_changed")
		_history.commit(graph, "lane.width")
		return
	var edge := graph.edges[_selected_edge]
	if index < 0 or index >= edge.lane_group.lanes.size():
		Log.warn("lane width ignored: edge=%d index=%d out of range" % [_selected_edge, index], "main_base", "_on_lane_width_changed")
		_history.commit(graph, "lane.width")
		return
	var previous := edge.lane_group.lanes[index].width
	graph.set_lane_width(_selected_edge, index, width)
	_apply_lane_width_delta(edge, width - previous)
	_history.commit(graph, "lane.width")


# @AI:FN <=hud.lane_kind_changed -> RoadGraph.set_lane_kind ; drives tint layers
func _on_lane_kind_changed(index: int, kind: int) -> void:
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "lane.kind")
		return
	graph.set_lane_kind(_selected_edge, index, kind)
	_history.commit(graph, "lane.kind")


# @AI:FN <=hud.lane_setback_changed -> RoadGraph.set_lane_setback ; manual stop-line retreat
func _on_lane_setback_changed(index: int, value: float) -> void:
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "lane.setback")
		return
	graph.set_lane_setback(_selected_edge, index, value)
	_history.commit(graph, "lane.setback")


# @AI:FN <=hud.lane_arrow_changed -> RoadGraph.set_lane_arrow ; guidance arrow shape
func _on_lane_arrow_changed(index: int, arrow: int) -> void:
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "lane.arrow")
		return
	graph.set_lane_arrow(_selected_edge, index, arrow)
	_history.commit(graph, "lane.arrow")


# @AI:FN <=hud.lane_arrow_size_changed -> RoadGraph.set_lane_arrow_size ; manual size class
func _on_lane_arrow_size_changed(index: int, size: int) -> void:
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "lane.arrow.size")
		return
	graph.set_lane_arrow_size(_selected_edge, index, size)
	_history.commit(graph, "lane.arrow.size")


# @AI:FN <=hud.lane_group_reverse_requested -> RoadGraph.reverse_lane_group ; mirror the stack
# @AI:WHY resync the lane mirror here: the HUD owns a copy, a graph-only flip leaves it stale
func _on_lane_group_reverse_requested() -> void:
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "lane.reverse")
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
		hud.set_markings(edge.marking_forms, edge.marking_patterns, edge.marking_colors, count, graph.degree(edge.a) >= 3, graph.degree(edge.b) >= 3)
	_history.commit(graph, "lane.reverse")


# @AI:FN <=hud.bike_setback_changed -> RoadGraph.set_bike_setback ; side strip retreat
func _on_bike_setback_changed(left: bool, value: float) -> void:
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "bike.setback")
		return
	graph.set_bike_setback(_selected_edge, left, value)
	_history.commit(graph, "bike.setback")


# @AI:FN <=hud.lane_speed_changed -> RoadGraph.set_lane_speed ; 0 = no limit
func _on_lane_speed_changed(index: int, speed: int) -> void:
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "lane.speed")
		return
	graph.set_lane_speed(_selected_edge, index, speed)
	_history.commit(graph, "lane.speed")


# @AI:FN <=hud.lane_speeds_changed -> RoadGraph.set_lane_speeds ; whole group mode
func _on_lane_speeds_changed(speeds: PackedInt32Array) -> void:
	_history.begin(graph)
	if _selected_edge == -1:
		_history.commit(graph, "lane.speeds")
		return
	graph.set_lane_speeds(_selected_edge, speeds)
	_history.commit(graph, "lane.speeds")


# @AI:FN <=hud.lane_offset_changed -> RoadGraph.set_lane_offset
func _on_lane_offset_changed(value: float) -> void:
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_history.commit(graph, "lane.offset")
		return
	graph.set_lane_offset(_selected_edge, value)
	_history.commit(graph, "lane.offset")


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
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_history.commit(graph, "marking.form")
		return
	graph.set_marking_form(_selected_edge, slot, form)
	_history.commit(graph, "marking.form")


# @AI:FN <=hud.marking_pattern_changed -> RoadGraph.set_marking_pattern
func _on_marking_pattern_changed(slot: int, pattern: int) -> void:
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_history.commit(graph, "marking.pattern")
		return
	graph.set_marking_pattern(_selected_edge, slot, pattern)
	_history.commit(graph, "marking.pattern")


# @AI:FN <=hud.marking_color_changed -> RoadGraph.set_marking_color
func _on_marking_color_changed(slot: int, color: int) -> void:
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_history.commit(graph, "marking.color")
		return
	graph.set_marking_color(_selected_edge, slot, color)
	_history.commit(graph, "marking.color")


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
	_history.begin(graph)
	if not graph.edges.has(edge_id):
		_history.commit(graph, "arm.offset")
		return
	graph.set_edge_end_offset(edge_id, at_b, lateral, slide)
	_history.commit(graph, "arm.offset")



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


# @AI:FN <=main.gd:_process preview, _angle_snapped_build_point ; keeps distance, snaps bearing
func _angle_snap(origin: Vector3, point: Vector3) -> Vector3:
	var delta := point - origin
	delta.y = 0.0
	var distance := delta.length()
	if distance < ANGLE_SNAP_MIN_LENGTH:
		return point
	var bearing := atan2(delta.x, delta.z)
	var step := deg_to_rad(ANGLE_SNAP_STEP_DEG)
	var snapped := roundf(bearing / step) * step
	return origin + Vector3(sin(snapped), 0.0, cos(snapped)) * distance


# @AI:FN free placement; y forced 0 so all nodes stay planar
func _snap_point(point: Vector3) -> Vector3:
	return Vector3(point.x, 0.0, point.z)


# @AI:FN <=_build_target, _process preview ; node snap only while auto junction is on
func _snap_target(point: Vector3) -> int:
	if not _auto_junction:
		return -1
	return graph.nearest_node(point, NODE_PICK)


# @AI:FN <=main.gd:_process preview, _handle_left_click build branch ; shift-held bearing lock
# @AI:WHY node snap wins: welding onto an existing node is an explicit intent
func _angle_snapped_build_point(point: Vector3) -> Vector3:
	if not Input.is_key_pressed(KEY_SHIFT):
		return point
	if _snap_target(point) != -1:
		return point
	var origin := Vector3.INF
	if _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
		origin = graph.nodes[_chain_anchor]
	elif _chain_pending_edge != -1:
		origin = _chain_pending_point
	if not origin.is_finite():
		return point
	return _angle_snap(origin, point)


# @AI:BLOCK tags=build.mode,constraint,transition,preview,replace
# @AI:FN <=main.gd click and _process preview ; shift snap first, constraint settle wins
func _resolve_build_point(point: Vector3) -> Vector3:
	return _settle_build_point(_angle_snapped_build_point(point))


# @AI:FN <=_resolve_build_point ; align / angle / spacing locks around the live anchor
# @AI:WHY node snap wins: an existing node is an explicit target, a constraint must not move it
func _settle_build_point(point: Vector3) -> Vector3:
	var snapped := _snap_point(point)
	if _build_constraints.hint().is_empty() or _snap_target(snapped) != -1:
		return snapped
	var origin := Vector3.INF
	if _is_curve_mode() and not _curve_points.is_empty():
		origin = _curve_points[_curve_points.size() - 1]
	elif _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
		origin = graph.nodes[_chain_anchor]
	elif _chain_pending_edge != -1:
		origin = _chain_pending_point
	if not origin.is_finite():
		return snapped
	return _build_constraints.settle(origin, snapped)


# @AI:FN <=main.gd:_arc_click, main.gd:_connect_transition ; fold short arms into both split ends
# @AI:WHY before the new edge lands: a stub must weld into the junction, never into the new road
# @AI:SCHEMA ends: from:int ; to:int ; empty when a weld swallowed one end
func _cleanup_junction_ends(from_node: int, to_node: int) -> PackedInt32Array:
	var ends: PackedInt32Array = [from_node, to_node]
	# @AI:WHY not gated by _preserve_curves: only arms shorter than the junction body fold here,
	# @AI:WHY that sliver has no curve to protect and would otherwise break the trim
	if _topology == null:
		return ends
	if not graph.nodes.has(from_node) or not graph.nodes.has(to_node):
		return PackedInt32Array()
	var keep: PackedInt32Array = ends.duplicate()
	var planned: Array[Vector3] = []
	var span := graph.nodes[to_node] - graph.nodes[from_node]
	if span.length() > RoadGeometry.EPS:
		planned.append(span.normalized())
		planned.append(-span.normalized())
	var half_width := _build_width() * 0.5
	for nid in ends:
		if not graph.nodes.has(nid):
			continue
		_topology.prune_short_stubs(nid)
		_topology.absorb_short_arms(nid, keep, planned, half_width)
	if not graph.nodes.has(from_node) or not graph.nodes.has(to_node):
		return PackedInt32Array()
	return ends


# @AI:SCHEMA build_arm: node:int ; edge:int ; point:Vector3 ; dir:Vector3 ; free:bool
# @AI:FN <=main.gd:_transition_click ; node under cursor, else the road waiting for a split
# @AI:WHY commit=false on the first pick: a cancelled transition must not touch the graph
# @AI:WHY free=true on a mid road pick: either travel side is valid, so it may be mirrored
func _pick_road_arm(point: Vector3, commit: bool) -> Dictionary:
	if builder == null:
		return {}
	var node_id := graph.nearest_node(point, NODE_PICK)
	if node_id != -1 and graph.degree(node_id) > 0:
		var leave := _node_leave_arm(node_id, point)
		var leave_edge := int(leave.get("edge", -1))
		return {
			"node": node_id,
			"edge": leave_edge,
			"point": graph.nodes[node_id],
			"dir": leave.get("dir", Vector3.ZERO),
			"free": false,
			"kappa": _arm_curvature(node_id, leave_edge, true),
		}
	var edge_id := builder.pick_edge_at(point, EDGE_PICK)
	if edge_id == -1:
		return {}
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null:
		return {}
	var near := _curve_nearest(curve, point)
	var travel: Vector3 = near["dir"]
	var on_curve: Vector3 = near["point"]
	if not commit:
		return {"node": -1, "edge": edge_id, "point": on_curve, "dir": travel, "free": true, "kappa": 0.0}
	var split := _topology.split_for_junction(edge_id, on_curve)
	if split.is_empty():
		return {}
	return {"node": int(split["node"]), "edge": int(split["lower"]), "point": on_curve, "dir": travel, "free": true, "kappa": 0.0}


# @AI:FN <=main.gd:_transition_click ; split a pending arm at confirm time, -1 on failure
func _resolve_arm_node(arm: Dictionary) -> int:
	var node_id := int(arm.get("node", -1))
	if node_id != -1:
		return node_id
	var edge_id := int(arm.get("edge", -1))
	if edge_id == -1:
		return -1
	var split := _topology.split_for_junction(edge_id, arm.get("point", Vector3.ZERO))
	if split.is_empty():
		return -1
	return int(split["node"])


# @AI:FN <=_pick_road_arm ; leaving direction + source edge at this node
# @AI:WHY nearest incident road: a junction has several arms, the click aims at one of them
func _node_leave_arm(node_id: int, near: Vector3) -> Dictionary:
	var best := {"dir": Vector3.ZERO, "edge": -1}
	var best_distance := INF
	for eid in graph.incident_edges(node_id):
		var curve: CurveSample = builder.get_edge_curve(eid)
		if curve == null:
			continue
		var hit := _curve_nearest(curve, near)
		var distance := float(hit["distance"])
		if distance >= best_distance:
			continue
		best_distance = distance
		best["edge"] = eid
		if curve.a == node_id:
			best["dir"] = -curve.start_dir
		elif curve.b == node_id:
			best["dir"] = curve.end_dir
	return best


# @AI:FN <=main.gd:_connect_transition ; signed curvature of one road end
# @AI:WHY arriving flips the stored traversal: the road may run a->b while we travel b->a
func _arm_curvature(node_id: int, edge_id: int, arriving: bool) -> float:
	if builder == null or edge_id == -1:
		return 0.0
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null or curve.points.size() < 3:
		return 0.0
	var points := curve.points
	var last := points.size() - 1
	if arriving:
		if curve.a == node_id:
			return _curvature_of(points[2], points[1], points[0])
		return _curvature_of(points[last - 2], points[last - 1], points[last])
	if curve.a == node_id:
		return _curvature_of(points[0], points[1], points[2])
	return _curvature_of(points[last], points[last - 1], points[last - 2])


# @AI:FN <=_arm_curvature ; signed curvature of three points, positive when turning left
func _curvature_of(prev: Vector3, mid: Vector3, next: Vector3) -> float:
	var d1 := mid - prev
	var d2 := next - mid
	d1.y = 0.0
	d2.y = 0.0
	var l1 := d1.length()
	var l2 := d2.length()
	var span := (d1 + d2).length()
	if l1 < RoadGeometry.EPS or l2 < RoadGeometry.EPS or span < RoadGeometry.EPS:
		return 0.0
	return 2.0 * (d1.x * d2.z - d1.z * d2.x) / (l1 * l2 * span)


# @AI:SCHEMA curve_near: point:Vector3 ; dir:Vector3 ; distance:float
# @AI:FN <=_pick_road_arm, _node_leave_arm ; closest centreline point and its travel direction
func _curve_nearest(curve: CurveSample, point: Vector3) -> Dictionary:
	var best_point := curve.points[0]
	var best_dir := Vector3.ZERO
	var best_distance := INF
	for i in range(curve.points.size() - 1):
		var a := curve.points[i]
		var b := curve.points[i + 1]
		var ab := b - a
		var length_squared := maxf(ab.length_squared(), 0.000001)
		var frac := clampf((point - a).dot(ab) / length_squared, 0.0, 1.0)
		var candidate := a + ab * frac
		var distance := point.distance_to(candidate)
		if distance < best_distance:
			best_distance = distance
			best_point = candidate
			best_dir = ab.normalized()
	return {"point": best_point, "dir": best_dir, "distance": best_distance}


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
	# @AI:WHY not gated by _preserve_curves: an arm below the junction reach is degenerate, and
	# @AI:WHY the planned leg already announced where the junction body will sit
	var half_width := _build_width() * 0.5
	for entry in entries:
		_topology.absorb_short_arms(int(entry["node"]), skip, planned, half_width)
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
	# @AI:WHY not gated by _preserve_curves: an arm fully hidden by the junction body is invisible
	# @AI:WHY geometry, dropping it cannot bend any road the user can see
	for nid in chain:
		_topology.absorb_inside_trim(nid, skip)
	if not graph.nodes.has(to_node):
		return from_node if graph.nodes.has(from_node) else -1
	return to_node


# @AI:FN <=_create_chain ; ascending position along the new leg
func _chain_entry_less(a: Dictionary, b: Dictionary) -> bool:
	return float(a["ta"]) < float(b["ta"])


# @AI:FN <=_add_subdivided_edge, _create_chain ; single writer of new edge creation
# @AI:WHY preset branch first: a bar card carries lanes + surface in one template
# @AI:WHY template branch: an absorbed road must reproduce every parameter, not the defaults
func _add_edge(a: int, b: int) -> int:
	if _preset_edge != null:
		return graph.add_edge_from_template(a, b, _preset_edge)
	if _road_template != null:
		return graph.add_edge_from_template(a, b, _road_template)
	return graph.add_edge(a, b, _road_defaults)


# @AI:FN <=_create_chain, _build_target, _attach_fresh_node, _update_preview ; width in use
func _build_width() -> float:
	if _preset_edge != null:
		return _preset_edge.width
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
