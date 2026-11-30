class_name PropMeshFactory
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=prop_mesh_factory|deps=prop_side_settings.gd|callers=sidewalk_prop_builder.gd|risk=3
#@ai:tags=prop,mesh,tree,vertex.color,cache,material,box
# @AI:INVARIANT one ArrayMesh and one material per species: every instance shares them
# @AI:INVARIANT trunk base sits at y=0; crown floats above it, so a transform places the tree
# @AI:INVARIANT surfaces are unindexed triangles: 36 vertices per box, one normal per face
# @AI:INVARIANT emitted order makes the geometric normal oppose the face normal: surface_builder rule
# @AI:CONSTRAINT never build a material per instance: the vertex colour drives the albedo

# @AI:VAR trunk albedo shared by every species; crowns differ per species
const TRUNK_COLOR := Color(0.33, 0.21, 0.11)
const BROADLEAF_CROWN := Color(0.22, 0.45, 0.17)
const CONIFER_CROWN := Color(0.15, 0.34, 0.19)
const SHRUB_CROWN := Color(0.28, 0.5, 0.2)

# @AI:VAR box topology: 6 quads, corner order -t-b, +t-b, +t+b, -t+b per face
const BOX_FACES := 6
const MATERIAL_KEY := 0

# @AI:VAR static cache: species -> merged tree mesh, MATERIAL_KEY -> shared material
static var _meshes: Dictionary[int, ArrayMesh] = {}
static var _materials: Dictionary[int, StandardMaterial3D] = {}


# @AI:BLOCK tags=tree.mesh,box,vertex.color
# @AI:FN <=sidewalk_prop_builder._upload_bucket ; trunk box + crown box merged, cached per species
# @AI:BOUNDARY an unknown species falls back to BROADLEAF, never crashes
static func tree_mesh(species: int) -> ArrayMesh:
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


# @AI:FN <=sidewalk_prop_builder._upload_bucket ; one shared material for every species
static func tree_material() -> StandardMaterial3D:
	var cached: StandardMaterial3D = _materials.get(MATERIAL_KEY)
	if cached != null:
		return cached
	var material := StandardMaterial3D.new()
	material.vertex_color_use_as_albedo = true
	# @AI:INVARIANT cull disabled like every project material: a bad winding must never hide a tree
	material.cull_mode = BaseMaterial3D.CULL_DISABLED
	material.roughness = 0.85
	material.metallic = 0.0
	_materials[MATERIAL_KEY] = material
	return material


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
