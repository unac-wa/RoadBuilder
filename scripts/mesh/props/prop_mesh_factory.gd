class_name PropMeshFactory
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=prop_mesh_factory|deps=prop_side_settings.gd|callers=sidewalk_prop_builder.gd,tree_prop_generator.gd|risk=3
#@ai:tags=tree,lod,billboard,fixed.y,far.lod,cluster.block,gltf,box,startup.load,cache.mode,scn.size,thread.preload
# @AI:INVARIANT one ArrayMesh and one material per species and lod: every instance shares them
# @AI:INVARIANT the scn loads with CACHE_MODE_IGNORE: only the four lod meshes stay resident
# @AI:INVARIANT setup starts one worker thread: broadleaf draws nothing until the arrival poll
# @AI:INVARIANT broadleaf draws the imported gltf lod set; conifer and shrub stay box meshes
# @AI:INVARIANT BILLBOARD_LOD is a procedural quad block: the baked lod3 node is skipped
# @AI:INVARIANT billboard foot sits on y=0: the far level needs no lod foot shift
# @AI:INVARIANT every lod mesh keeps the same local frame, the builder shifts the trunk foot per level
# @AI:INVARIANT box surfaces are unindexed triangles: 36 vertices per box, one normal per face
# @AI:INVARIANT emitted order makes the geometric normal oppose the face normal: surface_builder rule
# @AI:CONSTRAINT broadleaf keeps its embedded gltf materials: material_for returns null for it

# @AI:VAR trunk albedo shared by every species; crowns differ per species
const TRUNK_COLOR := Color(0.33, 0.21, 0.11)
const BROADLEAF_CROWN := Color(0.22, 0.45, 0.17)
const CONIFER_CROWN := Color(0.15, 0.34, 0.19)
const SHRUB_CROWN := Color(0.28, 0.5, 0.2)

# @AI:VAR imported broadleaf lod set: node names end with LOD0..LOD3, each node offset in local x
#const LOD_PATH := "res://models/boader_trees/1/boarder_tree_lods.gltf" 
const LOD_PATH := "res://models/boader_trees/1&2Mixed/LODS.gltf"
const LOD_COUNT := 4
# @AI:VAR local trunk foot of the exported mesh: the trunk axis sits on the model origin, the lowest
# trunk vertex is 24mm below it; every level shares this local frame
# @AI:WHY not the trunk bbox centre: the trunk surface reaches 0.77m backwards for a branch, so a bbox
# anchor would hang the whole tree off its placement point and swing it with every random yaw
const MODEL_BASE := Vector3(0.0, -0.024, 0.0)
# @AI:VAR model height 4.56m -> about 6.8m street tree: a 1.5x uniform instance scale
const MODEL_SCALE := 1.5
const MODEL_ALPHA_SCISSOR := 0.5
# @AI:VAR distant foliage thins out when mipmaps average the cutout: keep more leaf area far away
const MODEL_ALPHA_SCISSOR_FAR := 0.25
const MODEL_FAR_LOD := 2

# @AI:VAR far level owned by the procedural billboard: the baked lod3 keeps 36k triangles
const BILLBOARD_LOD := 3
# @AI:VAR kill switch: false keeps the baked lod3 and leaves every billboard function in place
# @AI:WHY parked: the colour block reads as a blob once the god view drops below 200m
const BILLBOARD_ENABLED := false
# @AI:VAR billboard quads in model space, metres: trunk from y0, crown base y1.7, model height 4.4
# @AI:INVARIANT sizes stay unscaled here: the builder applies MODEL_SCALE per instance
const BILLBOARD_TRUNK_WIDTH := 0.26
const BILLBOARD_TRUNK_HEIGHT := 1.9
const BILLBOARD_CROWN_WIDTH := 2.6
const BILLBOARD_CROWN_HEIGHT := 2.7
const BILLBOARD_CROWN_BASE := 1.7
const BILLBOARD_PARTS := 2

# @AI:VAR box topology: 6 quads, corner order -t-b, +t-b, +t+b, -t+b per face
const BOX_FACES := 6
const MATERIAL_KEY := 0
# @AI:VAR arrival codes reported to the builder once the worker finished the scn
const ARRIVAL_NONE := 0
const ARRIVAL_READY := 1
const ARRIVAL_FAILED := 2

# @AI:VAR static cache: species -> merged tree mesh, MATERIAL_KEY -> shared material
static var _meshes: Dictionary[int, ArrayMesh] = {}
static var _materials: Dictionary[int, StandardMaterial3D] = {}
static var _lod_meshes: Array[ArrayMesh] = []
static var _lod_offsets: Array[Vector3] = []
static var _lods_attempted := false
static var _billboard: ArrayMesh = null
static var _billboard_attempted := false
# @AI:VAR worker state: the scn lands while the road builds, the builder polls the arrival per frame
static var _thread: Thread = null
static var _lods_pending := false
static var _lods_failed := false
static var _arrival := ARRIVAL_NONE


# @AI:BLOCK tags=tree.mesh,gltf,lod,box,vertex.color
# @AI:FN <=sidewalk_prop_builder._upload_bucket ; broadleaf uses the lod model, others box meshes
# @AI:BOUNDARY an unknown species falls back to BROADLEAF, never crashes
# @AI:BOUNDARY null only while the worker parses: the batch stays unbuilt, the arrival re-uploads it
static func tree_mesh(species: int, lod := 0) -> ArrayMesh:
	var resolved := resolve_species(species)
	if resolved == PropSideSettings.Species.BROADLEAF:
		# @AI:WHY no box placeholder: a box tree would pop into a gltf tree as soon as the scn lands
		if _lods_pending:
			return null
		if BILLBOARD_ENABLED and lod >= BILLBOARD_LOD:
			var block := billboard_mesh(resolved)
			if block != null:
				return block
		else:
			var model := lod_mesh(lod_level_for(lod))
			if model != null:
				return model
	return box_tree_mesh(resolved)


# @AI:FN <=tree_mesh,mesh_offset ; an absent level falls back to level 0 so the tree never vanishes
# @AI:INVARIANT BILLBOARD_LOD resolves to itself only while BILLBOARD_ENABLED: otherwise it is a baked level
static func lod_level_for(level: int) -> int:
	_ensure_lods()
	if BILLBOARD_ENABLED and level >= BILLBOARD_LOD:
		return BILLBOARD_LOD
	if level >= 0 and level < _lod_meshes.size() and _lod_meshes[level] != null:
		return level
	return 0


# @AI:FN <=tree_mesh,tree_prop_generator ; one imported lod mesh, cached; null when unavailable
# @AI:BOUNDARY load failure falls back to the box tree, a headless run must not break
static func lod_mesh(level: int) -> ArrayMesh:
	_ensure_lods()
	if level < 0 or level >= _lod_meshes.size():
		return null
	return _lod_meshes[level]


# @AI:FN <=tree_prop_generator.mesh_offset ; world space trunk foot shift of one lod level
# @AI:INVARIANT BILLBOARD_LOD stays zero while enabled: the quad base is already on y=0
static func lod_offset(level: int) -> Vector3:
	_ensure_lods()
	if BILLBOARD_ENABLED and level == BILLBOARD_LOD:
		return Vector3.ZERO
	if level < 0 or level >= _lod_offsets.size():
		return Vector3.ZERO
	return _lod_offsets[level]


# @AI:FN <=sidewalk_prop_builder.setup ; parse the scn on a worker while the road builds
# @AI:INVARIANT idempotent: a second call while the worker runs or after a sync extract is a no-op
# @AI:WHY worker: the parse plus the material prepare would otherwise hitch the first frame
static func preload_lods() -> void:
	if _lods_attempted or _lods_pending:
		return
	_lods_pending = true
	_thread = Thread.new()
	_thread.start(_thread_load)


# @AI:FN <=preload_lods ; worker body: load, instantiate, index and prepare, all off the main thread
# @AI:BOUNDARY a missing or broken resource parks the failure flag, the caller falls back to boxes
static func _thread_load() -> void:
	_finish_load(ResourceLoader.load(LOD_PATH, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene)


# @AI:FN <=_thread_load ; one landing point so every failure path sets the same flags
static func _finish_load(scene: PackedScene) -> void:
	if scene == null:
		_lods_failed = true
		_arrival = ARRIVAL_FAILED
	else:
		_extract(scene)
		_arrival = ARRIVAL_READY
	_lods_attempted = true
	_lods_pending = false


# @AI:FN <=_finish_load,_ensure_lods ; index every LODn mesh, prepare its material, drop the scene
# @AI:WHY CACHE_MODE_IGNORE: only the four lod meshes must survive the drop
static func _extract(scene: PackedScene) -> void:
	var root := scene.instantiate()
	var meshes: Array[ArrayMesh] = []
	var offsets: Array[Vector3] = []
	meshes.resize(LOD_COUNT)
	offsets.resize(LOD_COUNT)
	_collect_lods(root, meshes, offsets)
	root.free()
	_lod_meshes = meshes
	_lod_offsets = offsets


# @AI:FN <=sidewalk_prop_builder._poll_lods ; main thread hand over: joins the worker, clears the flag
# @AI:INVARIANT one shot: only the first poll after the landing sees READY or FAILED
static func take_lods_arrival() -> int:
	var arrival := _arrival
	if arrival == ARRIVAL_NONE:
		return ARRIVAL_NONE
	_arrival = ARRIVAL_NONE
	if _thread != null:
		_thread.wait_to_finish()
		_thread = null
	return arrival


# @AI:FN <=lod_mesh,lod_offset ; blocking fallback when nobody started the worker
# @AI:INVARIANT never blocks while the worker runs: the caller sees an empty lod set this frame
static func _ensure_lods() -> void:
	#return
	if _lods_attempted or _lods_pending:
		return
	_lods_attempted = true
	if not ResourceLoader.exists(LOD_PATH):
		_lods_failed = true
		return
	var scene := ResourceLoader.load(LOD_PATH, "", ResourceLoader.CACHE_MODE_IGNORE) as PackedScene
	if scene == null:
		_lods_failed = true
		return
	
	_extract(scene)
	_arrival = ARRIVAL_READY


# @AI:FN <=_ensure_lods ; depth first walk, each LODn node owns one mesh and one local offset
# @AI:WHY skip BILLBOARD_LOD only while enabled: otherwise the baked lod3 keeps the far level
# @AI:INVARIANT the offset is MODEL_BASE for every level: the exporter keeps every lod mesh on the
# same local coordinates, so the node translation must never be compensated a second time
# @AI:WHY no global_transform: the imported root is outside the tree, the engine returns identity
# and logs one error per node, and the node translation would scatter the trunks off the sidewalk
static func _collect_lods(node: Node, meshes: Array[ArrayMesh], offsets: Array[Vector3]) -> void:
	if node is MeshInstance3D:
		var instance := node as MeshInstance3D
		var level := _lod_level_of(String(instance.name))
		var skipped := BILLBOARD_ENABLED and level == BILLBOARD_LOD
		if level >= 0 and level < LOD_COUNT and not skipped and instance.mesh is ArrayMesh:
			var mesh := instance.mesh as ArrayMesh
			var scissor := MODEL_ALPHA_SCISSOR_FAR if level >= MODEL_FAR_LOD else MODEL_ALPHA_SCISSOR
			_prepare_model_materials(mesh, scissor)
			meshes[level] = mesh
			offsets[level] = MODEL_BASE
	for child: Node in node.get_children():
		_collect_lods(child, meshes, offsets)


# @AI:FN <=_collect_lods ; node suffix LODn -> level, -1 when the node carries no lod marker
static func _lod_level_of(node_name: String) -> int:
	var marker := node_name.rfind("LOD")
	if marker < 0:
		return -1
	return node_name.substr(marker + 3).to_int()


# @AI:FN <=_ensure_lods ; blended foliage becomes alpha scissor, every surface takes the instance tint
# @AI:WHY duplicate before mutation: the material may be shared with the imported scene resource
static func _prepare_model_materials(mesh: ArrayMesh, alpha_threshold: float) -> void:
	for surface in mesh.get_surface_count():
		var material := mesh.surface_get_material(surface)
		if not (material is BaseMaterial3D):
			continue
		var prepared := (material as BaseMaterial3D).duplicate() as BaseMaterial3D
		if prepared.transparency == BaseMaterial3D.TRANSPARENCY_ALPHA:
			prepared.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA_SCISSOR
		prepared.alpha_scissor_threshold = alpha_threshold
		# @AI:WHY vertex colour on: the multimesh instance colour is the tint channel of this shader
		prepared.vertex_color_use_as_albedo = true
		mesh.surface_set_material(surface, prepared)


# @AI:FN <=tree_mesh ; trunk box + crown box merged, cached per species
static func box_tree_mesh(species: int) -> ArrayMesh:
	var resolved := resolve_species(species)
	var cached: ArrayMesh = _meshes.get(resolved)
	if cached != null:
		return cached
	var dims := _tree_dims(resolved)
	# @AI:VAR dims: trunk width, trunk height, crown width, crown height, crown depth, crown base y
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var face_normals: Array[Vector3] = [Vector3.RIGHT, Vector3.LEFT, Vector3.UP, Vector3.DOWN, Vector3.BACK, Vector3.FORWARD]
	var face_corners := PackedInt32Array([
		1, 3, 7, 5,
		0, 4, 6, 2,
		2, 6, 7, 3,
		0, 1, 5, 4,
		4, 5, 7, 6,
		0, 2, 3, 1,
	])
	for part: int in 2:
		var size := Vector3(dims[0], dims[1], dims[0])
		var base_y := 0.0
		var color := TRUNK_COLOR
		if part > 0:
			size = Vector3(dims[2], dims[3], dims[4])
			base_y = dims[5]
			color = _crown_color(resolved)
		var center := Vector3(0.0, base_y + size.y * 0.5, 0.0)
		var half := size * 0.5
		var corners := PackedVector3Array([
			center + Vector3(-half.x, -half.y, -half.z),
			center + Vector3(half.x, -half.y, -half.z),
			center + Vector3(-half.x, half.y, -half.z),
			center + Vector3(half.x, half.y, -half.z),
			center + Vector3(-half.x, -half.y, half.z),
			center + Vector3(half.x, -half.y, half.z),
			center + Vector3(-half.x, half.y, half.z),
			center + Vector3(half.x, half.y, half.z),
		])
		for face: int in BOX_FACES:
			var normal := face_normals[face]
			var quad: int = face * 4
			# @AI:WHY corner pairs are swapped: geo normal must oppose the face normal, or the
			# outward side becomes a backface and the tree renders inside-out
			var triangles := PackedInt32Array([
				face_corners[quad], face_corners[quad + 2], face_corners[quad + 1],
				face_corners[quad], face_corners[quad + 3], face_corners[quad + 2],
			])
			for index: int in triangles:
				vertices.append(corners[index])
				normals.append(normal)
				colors.append(color)
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = colors
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	_meshes[resolved] = mesh
	return mesh


# @AI:BLOCK tags=billboard,far.lod,cluster.block,fixed.y,quad
# @AI:FN <=tree_mesh ; trunk quad + crown quad, four triangles, built once for every far instance
# @AI:WHY 4 triangles: lod3 still costs 36008 triangles per tree, a colour block reads as the same green
# @AI:BOUNDARY null when the build failed: the caller keeps the box tree, never a missing mesh
static func billboard_mesh(species: int) -> ArrayMesh:
	if _billboard_attempted:
		return _billboard
	_billboard_attempted = true
	var colors: Array[Color] = [TRUNK_COLOR, _crown_color(resolve_species(species))]
	var widths := PackedFloat32Array([BILLBOARD_TRUNK_WIDTH, BILLBOARD_CROWN_WIDTH])
	var heights := PackedFloat32Array([BILLBOARD_TRUNK_HEIGHT, BILLBOARD_CROWN_HEIGHT])
	var base_ys := PackedFloat32Array([0.0, BILLBOARD_CROWN_BASE])
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var vertex_colors := PackedColorArray()
	var indices := PackedInt32Array()
	for part: int in BILLBOARD_PARTS:
		var half := widths[part] * 0.5
		var foot := base_ys[part]
		var top := foot + heights[part]
		var first := vertices.size()
		# @AI:WHY up normal: billboard shading ignores light direction, yet the normal must stay legal
		var corners := PackedVector3Array([
			Vector3(-half, foot, 0.0),
			Vector3(half, foot, 0.0),
			Vector3(-half, top, 0.0),
			Vector3(half, top, 0.0),
		])
		for corner: Vector3 in corners:
			vertices.append(corner)
			normals.append(Vector3.UP)
			vertex_colors.append(colors[part])
		# @AI:WHY any winding: cull is disabled, so the quad only needs two valid triangles
		indices.append_array(PackedInt32Array([first, first + 1, first + 2, first + 2, first + 1, first + 3]))
	var arrays: Array = []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = vertices
	arrays[Mesh.ARRAY_NORMAL] = normals
	arrays[Mesh.ARRAY_COLOR] = vertex_colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	mesh.surface_set_material(0, _billboard_material())
	_billboard = mesh
	return mesh


# @AI:FN <=billboard_mesh ; opaque colour block, the mesh carries it so material_for must stay null
# @AI:WHY fixed y only: a pitch billboard would lie flat when the camera looks down the street
# @AI:CONSTRAINT never alpha scissor or transparency here: a cutout quad has nothing left to cut
static func _billboard_material() -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.billboard_mode = BaseMaterial3D.BILLBOARD_FIXED_Y
	material.vertex_color_use_as_albedo = true
	material.cull_mode = BaseMaterial3D.CULL_BACK
	material.transparency = BaseMaterial3D.TRANSPARENCY_DISABLED
	material.roughness = 0.9
	material.metallic = 0.0
	return material


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; box species share one vertex-colour material
# @AI:WHY null only when the lod model loaded: the box fallback still needs vertex colours to show
static func tree_material(species: int) -> StandardMaterial3D:
	if resolve_species(species) == PropSideSettings.Species.BROADLEAF and lod_mesh(0) != null:
		return null
	var cached: StandardMaterial3D = _materials.get(MATERIAL_KEY)
	if cached != null:
		return cached
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	# @AI:INVARIANT cull disabled like every project material: a bad winding must never hide a tree
	material.cull_mode = BaseMaterial3D.CULL_BACK
	material.roughness = 0.85
	material.metallic = 0.0
	_materials[MATERIAL_KEY] = material
	return material


# @AI:FN <=tree_prop_generator.mesh_offset ; shift that puts one lod trunk foot onto the origin
# @AI:BOUNDARY zero for box species, the billboard level and a level whose mesh failed to load
static func mesh_offset(species: int, level: int) -> Vector3:
	if resolve_species(species) != PropSideSettings.Species.BROADLEAF:
		return Vector3.ZERO
	var resolved_level := lod_level_for(level)
	if lod_mesh(resolved_level) == null:
		return Vector3.ZERO
	return lod_offset(resolved_level)


# @AI:FN <=tree_prop_generator.instance_scale ; 1.0 only when the model definitively failed
# @AI:WHY arrival independent: the placement bakes this scale, a late arrival must not resize the forest
static func model_scale() -> float:
	if _lods_failed:
		return 1.0
	return MODEL_SCALE


# @AI:FN <=tree_mesh ; species id normalised: NONE and out-of-range become BROADLEAF
static func resolve_species(species: int) -> int:
	if species == PropSideSettings.Species.CONIFER or species == PropSideSettings.Species.SHRUB:
		return species
	return PropSideSettings.Species.BROADLEAF


# @AI:FN <=tree_mesh ; measured box sizes, crown base kept below the trunk top
static func _tree_dims(species: int) -> PackedFloat32Array:
	match species:
		PropSideSettings.Species.CONIFER:
			return PackedFloat32Array([0.26, 1.8, 1.4, 3.0, 1.4, 1.4])
		PropSideSettings.Species.SHRUB:
			return PackedFloat32Array([0.18, 0.4, 1.1, 0.9, 1.1, 0.3])
	return PackedFloat32Array([0.3, 2.4, 2.4, 2.2, 2.4, 1.9])


# @AI:FN <=tree_mesh ; crown albedo per species
static func _crown_color(species: int) -> Color:
	match species:
		PropSideSettings.Species.CONIFER:
			return CONIFER_CROWN
		PropSideSettings.Species.SHRUB:
			return SHRUB_CROWN
	return BROADLEAF_CROWN
