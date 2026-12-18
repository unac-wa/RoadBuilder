class_name MarkerFactory
extends Node3D

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part1_gizmo|deps=procedural_textures.gd|callers=main.gd:_ready,view/selection_presenter.gd:_rebuild_arm_handles,view/selection_presenter.gd:_rebuild_guide_handles,view/selection_presenter.gd:_update_gizmo_hover|risk=3
#@ai:split=part1/7|next=main_base.gd
#@ai:tags=gizmo,marker,factory,ring,arrow,preview,hover,pole,guide.edit
# @AI:INVARIANT every gizmo mesh is procedural and unlit: no textures, no shadows
# @AI:INVARIANT shared handle meshes/materials are read-only after _setup_markers, never mutated per handle
# @AI:INVARIANT marker lifts keep node > arm > handle > guide dot > hover > road surface
# @AI:CONSTRAINT later parts may call this file; this file must never call them

# @AI:VAR arm slide layout: the handle sits past the face so it never overlaps the face edge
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
const ARM_SLIDE_STOP_WIDTH := 0.12
const ARM_SLIDE_STOP_HEIGHT := 0.18
const ARM_SLIDE_STOP_SEGMENTS := 8
const ARM_SLIDE_BUTTON_SIZE := 0.8
const ARM_SLIDE_BUTTON_DEPTH_RATIO := 0.72
const ARM_SLIDE_INSET_SCALE := 0.70

# @AI:VAR member badge: disc base + raised button under the junction index label
const MEMBER_BASE_RADIUS := 0.48
const MEMBER_BASE_HEIGHT := 0.20
const MEMBER_BASE_SEGMENTS := 8
const MEMBER_BUTTON_RADIUS := 0.40
const MEMBER_BUTTON_HEIGHT := 0.19
const MEMBER_BUTTON_LIFT := 0.14
const MEMBER_LABEL_LIFT := 0.38

# @AI:VAR guide endpoints: small sphere per entry lane while the guide edit mode is armed
const GUIDE_HANDLE_RADIUS := 0.40
const GUIDE_HANDLE_LIFT := 0.35
const GUIDE_SEGMENTS := 10
const GUIDE_RINGS := 6
# @AI:VAR guide hint curve: cubic Bezier, both control handles pull 35% of the chord, 16 samples
const GUIDE_CURVE_HANDLE := 0.35
const GUIDE_CURVE_STEPS := 16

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
const COLOR_GUIDE_POINT := Color(0.85, 0.9, 0.95, 0.85)
const COLOR_GUIDE_POINT_SOURCE := Color(0.25, 0.6, 1.0, 1.0)
const COLOR_GUIDE_POINT_OK := Color(0.45, 0.95, 0.55, 0.95)
const COLOR_GUIDE_POINT_LINKED := Color(1.0, 0.62, 0.2, 0.95)
const COLOR_GUIDE_POINT_BAD := Color(0.55, 0.55, 0.58, 0.35)
# @AI:VAR lane link hints: cyan wire per existing link, yellow wire follows the click source
const COLOR_GUIDE_LINK := Color(0.3, 0.85, 0.95, 0.9)
const COLOR_GUIDE_WIRE := Color(1.0, 0.85, 0.3, 1.0)

# @AI:VAR arm slide + member badge palette: dark inset, warm orange spoke/button, cream label
const COLOR_ARM_INSET := Color("#153039")
const COLOR_MEMBER_SPOKE := Color("#ff9a38")
const COLOR_MEMBER_BASE := Color("#2a2117")
const COLOR_MEMBER_BUTTON := Color("#ff9a38")
const COLOR_MEMBER_LABEL_OUTLINE := Color("#20170f")
const COLOR_MEMBER_LABEL_TEXT := Color("#fff0dc")

# @AI:VAR node dots: every graph node lights up while the split or merge tool is active
const NODE_DOT_LIFT := 0.07
const COLOR_NODE_DOT := Color(0.3, 0.85, 1.0, 0.75)

# @AI:VAR hover/preview/selection markers (created in _setup_markers, never freed)
var _hover_marker: Node3D
var _node_marker: Node3D
# @AI:VAR node dots: mesh+material shared by the single MultiMesh batch built in selection_presenter.gd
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

# @AI:VAR junction arm gizmos: one slide arrow per checked arm, meshes shared by every handle
var _arm_shaft_mesh: CylinderMesh
var _arm_head_mesh: CylinderMesh
var _arm_mat_slide: Material
# @AI:VAR guide endpoints: one shared sphere mesh + normal/source/connectable/linked/blocked materials
var _guide_dot_mesh: SphereMesh
var _guide_mat: Material
var _guide_mat_source: Material
var _guide_mat_ok: Material
var _guide_mat_linked: Material
var _guide_mat_bad: Material

# @AI:VAR arm slide handle parts: meshes + inset material shared by every rebuilt handle
# @AI:WHY selection refresh frees and rebuilds handles -> share resources, never mutate per instance
var _arm_stop_mesh: CylinderMesh
var _arm_grip_mesh: BoxMesh
var _arm_inset_mesh: BoxMesh
var _arm_inset_mat: Material
# @AI:VAR member badge parts: meshes + spoke/base/button materials shared by every rebuilt handle
var _member_base_mesh: CylinderMesh
var _member_button_mesh: CylinderMesh
var _member_spoke_mat: StandardMaterial3D
var _member_base_mat: Material
var _member_button_mat: Material

# @AI:VAR hovered gizmo: saved scale+material per part, restored when the cursor leaves
var _hover_gizmo: Node3D
var _hover_root_scale := Vector3.ONE
var _hover_parts: Array[Node3D] = []
var _hover_part_scales: Array[Vector3] = []
var _hover_materials: Array[Material] = []



# @AI:BLOCK tags=markers,gizmo,ring,arrow
# @AI:FN <=main.gd:_ready only; every gizmo is a ground ring plus a floating core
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

	# @AI:VAR dot mesh shared by every MultiMesh instance, count is owned by selection_presenter.gd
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

	# @AI:VAR guide endpoints: shared sphere + state materials, one instance per lane
	_guide_dot_mesh = SphereMesh.new()
	_guide_dot_mesh.radius = GUIDE_HANDLE_RADIUS
	_guide_dot_mesh.height = GUIDE_HANDLE_RADIUS * 2.0
	_guide_dot_mesh.radial_segments = GUIDE_SEGMENTS
	_guide_dot_mesh.rings = GUIDE_RINGS
	_guide_mat = ProceduralTextures.gizmo_material(COLOR_GUIDE_POINT)
	_guide_mat_source = ProceduralTextures.gizmo_material(COLOR_GUIDE_POINT_SOURCE)
	_guide_mat_ok = ProceduralTextures.gizmo_material(COLOR_GUIDE_POINT_OK)
	_guide_mat_linked = ProceduralTextures.gizmo_material(COLOR_GUIDE_POINT_LINKED)
	_guide_mat_bad = ProceduralTextures.gizmo_material(COLOR_GUIDE_POINT_BAD)

	# @AI:VAR arm slide handle parts: shared cylinder caps, grip box, inset box + inset material
	_arm_stop_mesh = CylinderMesh.new()
	_arm_stop_mesh.top_radius = ARM_SLIDE_STOP_WIDTH
	_arm_stop_mesh.bottom_radius = ARM_SLIDE_STOP_WIDTH
	_arm_stop_mesh.height = ARM_SLIDE_STOP_HEIGHT
	_arm_stop_mesh.radial_segments = ARM_SLIDE_STOP_SEGMENTS
	_arm_grip_mesh = BoxMesh.new()
	_arm_grip_mesh.size = Vector3(ARM_SLIDE_BUTTON_SIZE, ARM_SLIDE_BUTTON_SIZE, ARM_SLIDE_BUTTON_SIZE * ARM_SLIDE_BUTTON_DEPTH_RATIO)
	_arm_inset_mesh = BoxMesh.new()
	_arm_inset_mesh.size = Vector3(ARM_SLIDE_BUTTON_SIZE * ARM_SLIDE_INSET_SCALE, ARM_SLIDE_BUTTON_SIZE * ARM_SLIDE_INSET_SCALE, ARM_SLIDE_BUTTON_SIZE * ARM_SLIDE_BUTTON_DEPTH_RATIO * ARM_SLIDE_BUTTON_DEPTH_RATIO)
	_arm_inset_mat = ProceduralTextures.gizmo_material(COLOR_ARM_INSET)

	# @AI:VAR member badge parts: shared base/button cylinders + unshaded spoke material
	_member_base_mesh = CylinderMesh.new()
	_member_base_mesh.top_radius = MEMBER_BASE_RADIUS
	_member_base_mesh.bottom_radius = MEMBER_BASE_RADIUS
	_member_base_mesh.height = MEMBER_BASE_HEIGHT
	_member_base_mesh.radial_segments = MEMBER_BASE_SEGMENTS
	_member_button_mesh = CylinderMesh.new()
	_member_button_mesh.top_radius = MEMBER_BUTTON_RADIUS
	_member_button_mesh.bottom_radius = MEMBER_BUTTON_RADIUS
	_member_button_mesh.height = MEMBER_BUTTON_HEIGHT
	_member_button_mesh.radial_segments = MEMBER_BASE_SEGMENTS
	_member_spoke_mat = StandardMaterial3D.new()
	_member_spoke_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_member_spoke_mat.albedo_color = COLOR_MEMBER_SPOKE
	_member_spoke_mat.no_depth_test = true
	_member_spoke_mat.render_priority = 2
	_member_base_mat = ProceduralTextures.gizmo_material(COLOR_MEMBER_BASE)
	_member_button_mat = ProceduralTextures.gizmo_material(COLOR_MEMBER_BUTTON)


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


# @AI:FN <=_setup_markers x2 ; shared unit rod, aim and length are written by selection_presenter.gd:_aim_link
func _make_link(link_name: String, color: Color) -> MeshInstance3D:
	var link := MeshInstance3D.new()
	link.name = link_name
	link.mesh = _ctrl_link_mesh
	link.material_override = ProceduralTextures.gizmo_material(Color(color, LINK_ALPHA))
	link.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	link.visible = false
	add_child(link)
	return link


# @AI:FN <=selection_presenter.gd:_rebuild_arm_handles ; single headed arrow pointing away from the junction
# @AI:WHY shared meshes + inset material: handles are rebuilt per selection refresh, never mutated here
func _make_arm_handle(handle_name: String, material: Material, pos: Vector3, dir: Vector3) -> Node3D:
	var handle := Node3D.new()
	handle.name = handle_name
	handle.position = pos
	handle.rotation.y = atan2(dir.x, dir.z)
	_add_arm_rod(handle, 0.0, ARM_SLIDE_LENGTH, material)
	for stop_at in [0.0, ARM_SLIDE_LENGTH]:
		var stop := MeshInstance3D.new()
		stop.name = "RailStop"
		stop.mesh = _arm_stop_mesh
		stop.material_override = material
		stop.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		stop.position = Vector3(0, 0, stop_at)
		handle.add_child(stop)
	var grip := MeshInstance3D.new()
	grip.name = "SlideGrip"
	grip.mesh = _arm_grip_mesh
	grip.material_override = material
	grip.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	grip.position.z = 0.0
	handle.add_child(grip)
	var inset := MeshInstance3D.new()
	inset.name = "SlideButtonInset"
	inset.mesh = _arm_inset_mesh
	inset.material_override = _arm_inset_mat
	inset.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	inset.position.z = -0.01
	handle.add_child(inset)
	var arrow := Node3D.new()
	arrow.name = "DirectionArrow"
	arrow.position.z = ARM_SLIDE_LENGTH
	_add_arm_head(arrow, ARM_HEAD_LENGTH, material)
	handle.add_child(arrow)
	add_child(handle)
	return handle


# @AI:FN <=selection_presenter.gd:_rebuild_member_handles ; junction member badge with spoke + index label
# @AI:WHY shared meshes + materials: badge is rebuilt per selection refresh, never mutated here
func _make_member_button(
	handle_name: String,
	ordinal: int,
	pos: Vector3,
	road_direction: Vector3,
	junction_center: Vector3
) -> Node3D:
	var handle := Node3D.new()
	handle.name = handle_name
	handle.position = pos
	var spoke := MeshInstance3D.new()
	spoke.name = "JunctionSpoke"
	var spoke_mesh := ImmediateMesh.new()
	spoke_mesh.surface_begin(Mesh.PRIMITIVE_LINES)
	var button_anchor := Vector3(0, 0.25, 0)
	var road_start := pos + road_direction.normalized() * 22.0
	spoke_mesh.surface_add_vertex(junction_center - pos)
	spoke_mesh.surface_add_vertex(button_anchor)
	spoke_mesh.surface_add_vertex(road_start - pos)
	spoke_mesh.surface_add_vertex(button_anchor)
	spoke_mesh.surface_end()
	spoke.mesh = spoke_mesh
	spoke.material_override = _member_spoke_mat
	spoke.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	handle.add_child(spoke)
	var base := MeshInstance3D.new()
	base.name = "Base"
	base.mesh = _member_base_mesh
	base.material_override = _member_base_mat
	base.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	handle.add_child(base)
	var button := MeshInstance3D.new()
	button.name = "Button"
	button.mesh = _member_button_mesh
	button.material_override = _member_button_mat
	button.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	button.position.y = MEMBER_BUTTON_LIFT
	handle.add_child(button)
	var index := Label3D.new()
	index.name = "Index"
	index.text = str(ordinal + 1)
	index.font_size = 32
	index.outline_size = 8
	index.outline_modulate = COLOR_MEMBER_LABEL_OUTLINE
	index.modulate = COLOR_MEMBER_LABEL_TEXT
	index.pixel_size = 0.008
	index.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	index.no_depth_test = true
	index.position.y = MEMBER_LABEL_LIFT
	index.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	handle.add_child(index)
	add_child(handle)
	return handle


# @AI:FN <=_make_arm_handle ; shared unit rod stretched along local z
func _add_arm_rod(handle: Node3D, from_z: float, to_z: float, material: Material) -> void:
	var rod := MeshInstance3D.new()
	rod.name = "Rod"
	rod.mesh = _arm_shaft_mesh
	rod.material_override = material
	rod.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rod.rotation.x = PI * 0.5
	rod.scale = Vector3(1.0, absf(to_z - from_z), 1.0)
	rod.position.z = (from_z + to_z) * 0.5
	handle.add_child(rod)


# @AI:FN <=_make_arm_handle ; cone tip points to local +z
func _add_arm_head(handle: Node3D, z: float, material: Material) -> void:
	var head := MeshInstance3D.new()
	head.name = "Head"
	head.mesh = _arm_head_mesh
	head.material_override = material
	head.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	head.rotation.x = PI * 0.5
	head.position.z = z
	handle.add_child(head)


# @AI:FN <=selection_presenter.gd:_rebuild_guide_handles ; one small sphere per lane endpoint
# @AI:INVARIANT material is swapped by selection_presenter.gd:_apply_guide_materials, never cloned here
func _make_guide_handle(pos: Vector3) -> MeshInstance3D:
	var dot := MeshInstance3D.new()
	dot.name = "GuidePoint"
	dot.mesh = _guide_dot_mesh
	dot.material_override = _guide_mat
	dot.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	dot.position = pos
	add_child(dot)
	return dot


# @AI:FN <=selection_presenter.gd:_ensure_guide_link ; unshaded vertex-colour line batch for link hints
func _make_guide_link() -> MeshInstance3D:
	var link := MeshInstance3D.new()
	link.name = "GuideLink"
	link.mesh = ImmediateMesh.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.vertex_color_use_as_albedo = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	link.material_override = mat
	link.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	link.visible = false
	add_child(link)
	return link


# @AI:BLOCK tags=gizmo,hover,feedback
# @AI:FN <=selection_presenter.gd:_update_gizmo_hover ; brighten + pop one gizmo under the cursor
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


# @AI:FN <=_set_hover_gizmo, _update_gizmo_hover, selection_presenter.gd:_rebuild_arm_handles ; the latter must call it before free()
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
